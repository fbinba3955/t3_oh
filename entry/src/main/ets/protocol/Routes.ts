import { connection } from '@kit.NetworkKit'
import url from '@ohos.url'
import { Host, Transport } from './Transport'
import { CloudRelay } from './CloudRelay'

/** 同一环境的云地址可能轮换，直连则必须区分各自配对的地址。 */
export function routeKey(host: Host): string {
  return host.cloud && !host.directKind ? 'cloud:' + host.id : 'direct:' + host.id + ':' + host.url
}

/** 只给能从配对地址识别的线路标注网络类型，普通公网或自定义域名保留直连名称。 */
export function routeLabel(host: Host): string {
  if (host.directKind) return host.directKind === 'tailnet' ? 'Tailscale' : '局域网'
  if (host.cloud) return 'T3 Connect'
  try {
    const name = url.URL.parseURL(host.url).hostname.toLowerCase().replace(/^\[|\]$|\.$/g, '')
    if (/^100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.\d+\.\d+$/.test(name) ||
      name.endsWith('.ts.net') || name.startsWith('fd7a:115c:a1e0:')) return 'Tailscale'
    if (/^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.|169\.254\.|f[cd][\da-f]{2}:|fe[89ab][\da-f]:)/.test(name) ||
      name.endsWith('.local')) return '局域网'
  } catch {
    // 旧地址无法解析时仍可在连接管理中单独移除。
  }
  return '直连'
}

/** 网络类型优先于耗时；普通直连不抢占已配对的内网和 Tailscale。 */
function priority(host: Host): number {
  const name = routeLabel(host)
  return name === '局域网' ? 0 : name === 'Tailscale' ? 1 : host.cloud ? 3 : 2
}

/** 仅接收已认证主机发布的局域网和尾网地址。地址不包含账号凭据，也不推测设备 IP。 */
export function reportedRoutes(host: Host, endpoints: unknown): Host[] {
  if (!host.cloud || !Array.isArray(endpoints)) return []
  const routes = new Map<string, Host>()
  for (const endpoint of endpoints) {
    if (typeof endpoint?.httpBaseUrl !== 'string') continue
    try {
      const base = url.URL.parseURL(endpoint.httpBaseUrl)
      if (!['http:', 'https:'].includes(base.protocol) || !base.hostname || base.username || base.password) continue
      const address = base.protocol + '//' + base.host
      const item: Host = { id: host.id, label: host.label, url: address, token: '', cloud: true }
      const kind = routeLabel({ ...item, cloud: false })
      if (kind !== '局域网' && kind !== 'Tailscale') continue
      item.directKind = endpoint.kind === 'tailnet' || kind === 'Tailscale' ? 'tailnet' : 'lan'
      routes.set(address, item)
    } catch {
      // 旧版主机可能上报不可解析的接口，不影响同一环境的其他线路。
    }
  }
  return Array.from(routes.values())
}

/** 只在当前环境内挑选，不能根据同名电脑推断身份。 */
export function routesFor(current: Host, direct: Host[], cloud: Host[]): Host[] {
  // 以现有连接的最新隧道地址和授权为准，同一地址重新配对后不再使用旧凭据。
  const entries = direct.concat(cloud).filter(h => h.id === current.id && routeKey(h) !== routeKey(current))
  entries.push(current)
  return entries.sort((a, b) => priority(a) - priority(b))
}

export interface RouteResult {
  host: Host
  delay: number
}

/** 同时检测所有候选线路，计时只包含环境查询，不把登录时间计入网络延迟。 */
export async function probeRoutes(routes: Host[]): Promise<RouteResult[]> {
  const results = await Promise.all(routes.map(async (host): Promise<RouteResult> => {
    return { host, delay: await Transport.measure(host) }
  }))
  return results.sort((a, b) => priority(a.host) - priority(b.host) || a.delay - b.delay)
}

/** 新线路单独完成认证和 WebSocket 握手。失败时取消候选连接的重试，不影响当前线路。 */
export class RouteAttempt {
  private candidate?: Transport

  /** 取消尚未交接的连接，避免切换主机后迟到的结果接管页面。 */
  cancel(): void {
    this.candidate?.close()
    this.candidate = undefined
  }

  /** 成功后将连接所有权交给调用方，不触发任何消息写入。 */
  async open(host: Host, relay: CloudRelay, source?: Transport): Promise<Transport | undefined> {
    const candidate = new Transport(() => {})
    this.candidate = candidate
    if (host.cloud) candidate.setRelay(relay)
    let timer: number | undefined
    try {
      const timeout = new Promise<void>((_, reject) => {
        timer = setTimeout(() => reject(new Error('线路连接超时')), host.cloud ? 25000 : 6500)
      })
      await Promise.race([candidate.connect(host, source), timeout])
      if (candidate.connected && this.candidate === candidate) return candidate
    } catch {
      // 探测结果仅用于选路，候选地址、凭据或握手错误不回显到用户界面。
    } finally {
      clearTimeout(timer)
      if (this.candidate === candidate) this.candidate = undefined
    }
    candidate.close()
    return undefined
  }
}

/** 合并 Wi-Fi、蜂窝和 VPN 的连续变化，地址只在内存中用于判重。 */
export class RouteNetwork {
  private listener?: connection.NetConnection
  private timer?: number
  private signature = ''
  private revision = 0

  /** 获取当前默认网络及其他可用接口，忽略纯信号强度变化。 */
  private async read(): Promise<string> {
    try {
      const active = await connection.getDefaultNet()
      const nets = await connection.getAllNets()
      const keys = await Promise.all(nets.map(async (net) => {
        const link = await connection.getConnectionProperties(net)
        return net.netId + ':' + link.linkAddresses.map(item => item.address.address).sort().join(',')
      }))
      return active.netId + '|' + keys.sort().join('|')
    } catch {
      return ''
    }
  }

  /** 注册一次网络监听，初次回调不重复触发冷启动选路。 */
  start(change: () => void): void {
    try {
      const watcher = connection.createNetConnection()
      this.listener = watcher
      const update = (): void => {
        const revision = ++this.revision
        clearTimeout(this.timer)
        this.timer = setTimeout(async () => {
          const next = await this.read()
          if (revision !== this.revision || watcher !== this.listener) return
          const changed = !next || (!!this.signature && this.signature !== next)
          if (next) this.signature = next
          if (changed) change()
        }, 750)
      }
      watcher.on('netAvailable', update)
      watcher.on('netLost', update)
      watcher.on('netConnectionPropertiesChange', update)
      watcher.register(error => {
        if (!error && watcher === this.listener) update()
      })
    } catch {
      // 不支持网络回调的平台仍可手动刷新，并沿用连接自身的断线重试。
    }
  }

  /** 窗口销毁后停止监听和延迟检查。 */
  stop(): void {
    this.revision++
    clearTimeout(this.timer)
    this.listener?.unregister(() => {})
    this.listener = undefined
  }
}
