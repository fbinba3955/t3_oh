import http from '@ohos.net.http'
import webSocket from '@ohos.net.webSocket'
import url from '@ohos.url'
import util from '@ohos.util'
import { CloudRelay, proof, RelayError } from './CloudRelay'
import { thumbprint } from './Dpop'

/** 直连主机的 token 由配对获得，云主机列表的 token 始终为空。 */
export interface Host {
  id: string
  // 直连凭据的资产库索引。旧记录沿用环境标识，新增地址各自使用随机索引。
  assetId?: string
  label: string
  url: string
  token: string
  // cloud 表示使用账号的设备绑定授权。主机发布的直连地址也使用该授权，流量不经中继。
  cloud?: boolean
  directKind?: 'lan' | 'tailnet'
  // 快速直连持有可续期的设备凭据，按账号隔离，与扫码配对的 Bearer 分开管理。
  pairedAccount?: string
  expiresAt?: number
  online?: boolean
}

/** 多条候选线路共用撤销标记。隧道只取自 /connect 的 HTTPS 结果。 */
interface CloudBinding {
  session: string
  device: string
  tunnel: string
  renewable: boolean
  revoked: boolean
}

/** 仅在连接内部持有云端签发的会话及其到期时间，不写回主机列表。 */
interface SessionHost extends Host {
  binding?: CloudBinding
  supportsPairing?: boolean
  // 主机描述中的真实名称，仅在环境标识校验通过后提供给首页。
  verifiedLabel?: string
  serverVersion?: string
}

/** 同一条连接上的普通请求与流式订阅都用 Effect RPC 的请求编号关联。 */
interface PendingCall {
  receive?: (data: any) => void
  complete?: (data: any) => void
  fail: (reason: string, rejected?: boolean) => void
  timeout?: number
}

/** 只有主机明确返回业务拒绝才可安全解锁编辑。断线、超时和中断没有确定回执。 */
export class RpcRejected extends Error {
  constructor(reason: string) {
    super(reason)
  }
}

/** 区分可以自动重连的网络错误和需要用户重新授权的永久错误。 */
class ConnectionError extends Error {
  constructor(message: string, readonly status: number = 0, readonly retryable: boolean = true) {
    super(message)
  }
}

/** 保留中继已脱敏的故障说明和重试策略。 */
function connectionFailure(error: unknown): ConnectionError {
  if (error instanceof ConnectionError) return error
  if (error instanceof RelayError) return new ConnectionError(error.message, error.status, error.retryable)
  return new ConnectionError('暂时无法连接电脑')
}

/** 从 T3 Code 直连链接、托管网页链接或者扫码应用链接提取真正的主机与一次性令牌。 */
function pairingTarget(input: string): { base: string; code: string } {
  let text = input.trim()
  if (!text) throw new Error('请输入配对链接')
  try {
    if (/^t3(?:code|nitro)(?:-dev|-preview)?:\/\//i.test(text)) {
      text = new url.URLParams(text.split('?')[1] || '').get('pairingUrl') || ''
    }
    const link = url.URL.parseURL(text)
    const fragment = new url.URLParams(link.hash.replace(/^#/, ''))
    const code = (fragment.get('token') || link.params.get('token') || '').trim()
    const host = link.params.get('host')?.trim()
    const base = host ? url.URL.parseURL(host.includes('://') ? host : 'https://' + host) : link
    const scheme = base.protocol.toLowerCase().replace(/^ws/, 'http')
    if (!/^https?:$/.test(scheme) || !base.hostname || base.username || base.password) {
      throw new Error('Invalid host')
    }
    if (!code) throw new ConnectionError('链接缺少配对码，请从电脑端复制完整链接')
    return { base: scheme + '//' + base.host, code }
  } catch (error) {
    if (error instanceof ConnectionError) throw error
    throw new Error('配对链接格式错误，请使用电脑端生成的链接或二维码')
  }
}

/** 将 HTTP 错误映射成可直接展示且不包含凭据、原始响应或完整地址的提示。 */
function httpError(status: number, path: string): ConnectionError {
  if (status === 401 || (path === '/oauth/token' && status === 400)) {
    return new ConnectionError(path === '/oauth/token' ? '配对码无效或已过期，请重新生成' : '设备授权已失效，请重新配对', status, false)
  }
  if (status === 403) return new ConnectionError('当前设备没有此操作的权限', status, false)
  if (status === 404) return new ConnectionError('主机未提供此接口，请核对地址和版本', status, false)
  return new ConnectionError('主机请求失败（HTTP ' + status + '）', status, status >= 500 || status === 429 || status === 408)
}

/** v0.1.18 配对使用表单，其他读取使用 JSON；对照 HTTP 契约给编排请求附上协议版本。 */
async function request(base: string, path: string, token = '', post = false, form?: string, cloud = false,
  timeout?: number, json = false): Promise<any> {
  if (!path.startsWith('/') || path.startsWith('//')) throw new Error('主机接口路径无效')
  const header: Record<string, string> = { Accept: 'application/json' }
  if (token) header.Authorization = (cloud ? 'DPoP ' : 'Bearer ') + token
  if (cloud) header.DPoP = await proof(post ? 'POST' : 'GET', base + path, token || undefined)
  if (path.startsWith('/api/orchestration/')) header['x-t3-orchestration-protocol'] = '2'
  const client = http.createHttp()
  const options: http.HttpRequestOptions = {
    method: post ? http.RequestMethod.POST : http.RequestMethod.GET,
    header,
    expectDataType: http.HttpDataType.STRING,
    usingCache: false,
    // 不把配对表单或认证请求转交给服务端返回的第三方地址。
    maxRedirects: 0,
    connectTimeout: timeout ?? 10000,
    readTimeout: timeout ?? 20000,
    maxLimit: 32 * 1024 * 1024
  }
  if (form !== undefined) {
    header['Content-Type'] = json ? 'application/json' : 'application/x-www-form-urlencoded'
    options.extraData = form
  }
  try {
    const response = await client.request(base + path, options)
    const status = Number(response.responseCode)
    if (status < 200 || status >= 300) {
      if (cloud && (status === 401 || status === 403 || status === 400)) {
        let reason: any
        try {
          reason = JSON.parse(response.result as string)
        } catch {}
        if (reason?.code === 'connect_approval_pending') {
          throw new ConnectionError('请在电脑端批准当前设备', 403, true)
        }
        if (reason?.dpopFailureReason === 'time_window') throw new ConnectionError('请校准系统时间后重新连接', 0, false)
        if (status === 401 || status === 400) {
          throw new ConnectionError('主机未接受当前云端授权，请重新连接', status, false)
        }
      }
      throw httpError(status, path)
    }
    try {
      return JSON.parse(response.result as string)
    } catch {
      throw new ConnectionError('主机响应格式错误，请确认连接的是 T3 Code 服务', 0, false)
    }
  } catch (error) {
    if (error instanceof ConnectionError) throw error
    throw new ConnectionError('无法访问主机，请检查网络、服务地址和电脑端共享状态')
  } finally {
    client.destroy()
  }
}

/** 直连和 T3 Connect 都声明当前设备为鸿蒙移动端。云端配对还需证明密钥的持有权。 */
async function exchangeHost(base: string, code: string, cloud = false, renew = false,
  accountSession?: string, accountToken?: string): Promise<any> {
  const form = new url.URLParams({
    grant_type: 'urn:ietf:params:oauth:grant-type:token-exchange',
    subject_token: code,
    subject_token_type: renew ? 'urn:ietf:params:oauth:token-type:access_token' : 'urn:t3:params:oauth:token-type:environment-bootstrap',
    requested_token_type: 'urn:ietf:params:oauth:token-type:access_token',
    client_label: 'T3 Code · HarmonyOS',
    client_device_type: 'mobile',
    client_os: 'HarmonyOS'
  })
  if (accountSession) form.append('account_session', accountSession)
  if (accountToken) {
    if (!renew || !cloud || !base.startsWith('https://')) throw new ConnectionError('续期地址无效', 0, false)
    form.append('account_token', accountToken)
  }
  return request(base, '/oauth/token', '', true, form.toString(), cloud)
}

/** 先核对环境和协议版本，防止地址被其他主机复用时误投原主机的凭据。 */
async function describe(base: string, expectedId?: string, timeout?: number): Promise<any> {
  const info = await request(base, '/.well-known/t3/environment', '', false, undefined, false, timeout)
  if (!info?.environmentId || (expectedId && expectedId !== info.environmentId)) {
    throw new ConnectionError('主机身份已变化，请检查地址并重新配对', 0, false)
  }
  if (info.orchestrationProtocolVersion !== 2) {
    throw new ConnectionError('电脑端协议不兼容，请使用编排协议版本 2', 0, false)
  }
  return info
}

/** 账号会话和快速直连均需要设备签名。 */
function signed(host: Host): boolean {
  return !!host.cloud || !!host.pairedAccount
}

/** 同时具备设备绑定和续期能力，才可创建快速直连授权。 */
function supportsDirect(info: any): boolean {
  return info?.capabilities?.sessionKeyPairing === true && info.capabilities.accessTokenRenewal === true
}

/** 仅接受本机密钥绑定的有效授权。 */
function directGrant(host: Host, access: any): Host {
  if (typeof access?.access_token !== 'string' || !access.access_token || access.token_type !== 'DPoP' ||
    !Number.isFinite(access.expires_in) || !(access.expires_in > 0)) {
    throw new ConnectionError('电脑未返回可续期的设备授权', 401, false)
  }
  return { ...host, token: access.access_token, expiresAt: Date.now() + access.expires_in * 1000 }
}

/** 为 RPC 或媒体连接分别获取短期票据；老版本主机可能未区分票据用途。 */
async function issueTicket(host: Host, use: string = 'rpc'): Promise<string> {
  let response: any
  try {
    response = await request(host.url, '/api/auth/websocket-ticket/' + use, host.token, true, undefined, signed(host))
  } catch (error) {
    if (!(error instanceof ConnectionError) || error.status !== 404) throw error
    response = await request(host.url, '/api/auth/websocket-ticket', host.token, true, undefined, signed(host))
  }
  if (!response?.ticket) throw new ConnectionError('主机未返回连接票据')
  return response.ticket
}

/** 只提取服务端错误类别，避免将请求内容回显给界面。 */
function rpcError(exit: any): string {
  const cause = exit?.cause?.[0]
  const category = cause?.error?._tag || cause?._tag || ''
  if (/Authorization|Forbidden|Permission|Scope/.test(category)) return '当前配对权限不足'
  if (category === 'Interrupt') return '请求已被中断'
  return /^[a-zA-Z]+$/.test(category) ? '主机拒绝了请求（' + category + '）' : '主机未能完成请求'
}

/** 单台主机的连接管理。重新上线由业务层从已应用的游标重新订阅，不自动重发写操作。 */
export class Transport {
  private host?: SessionHost
  private relay: CloudRelay | null = null
  private renewal?: number
  // 即使网络请求仍在等待，也不能让旧连接越过授权期限。
  private expiry?: number
  // 只标记下次需要重新取址，正在收发消息的连接不受清单轮换影响。
  private refreshTunnel = false
  private blocked = false
  // 预连接和活跃连接均将续期结果交回原线路的安全存储。
  onRenew?: (host: Host) => Promise<void>
  private socket?: webSocket.WebSocket
  private ready = false
  // 切换主机、手动关闭和每轮重连都会使旧的网络回调失效。
  private generation = 0
  private nextId = 1
  private readonly calls = new Map<string, PendingCall>()
  private retryTimer?: number
  private retryCount = 0
  private heartbeat?: number
  private lastReceived = 0
  private probeTime = 0
  private cancelOpening?: () => void

  /** 上层仅在收到 online 后发起业务请求。 */
  constructor(private onStatus: (state: string, reason: string, verifiedLabel?: string) => void) {}

  /** 只测已知端点的环境查询耗时。直连还要复核授权，云端在真正切换时重新向中继申请票据。 */
  static async measure(host: Host): Promise<number> {
    if (!host.url) return -1
    const start = Date.now()
    try {
      await describe(host.url, host.id, 2300)
      const delay = Math.max(1, Date.now() - start)
      if (!host.cloud && !host.pairedAccount) {
        const session = await request(host.url, '/api/auth/session', host.token, false, undefined, false, 2300)
        if (!session?.authenticated) return -1
      }
      return delay
    } catch {
      return -1
    }
  }

  /** 预连接可能在交接前关闭，只有握手仍有效时才允许接管。 */
  get connected(): boolean {
    return this.ready && !!this.host && this.usable(this.host)
  }

  /** 明确拒绝后禁止自动切路，手动重连仍可重新申请授权。 */
  get recoveryBlocked(): boolean {
    return this.blocked
  }

  /** 清单只提示地址可能变化，不能把清单中的新地址直接作为授权目标。 */
  observeTunnel(row: Host): void {
    const host = this.host
    if (host?.cloud && !host.directKind && host.id === row.id && row.url && host.url !== row.url) {
      this.refreshTunnel = true
    }
  }

  /** 仅使用当前登录、当前设备仍有效的内存授权。独立配对另走主机的续期窗口。 */
  private usable(host: SessionHost): boolean {
    if (!signed(host)) return true
    if (!host.token || !(Number(host.expiresAt) > Date.now())) return false
    const binding = host.binding
    return !host.cloud || (!!binding && !binding.revoked && !!this.relay?.matches(binding.session))
  }

  /** 交接真实连接，不重放握手或写操作。 */
  adopt(handler: (state: string, reason: string, verifiedLabel?: string) => void): void {
    this.onStatus = handler
    handler('online', '', this.host?.verifiedLabel)
  }

  /** 仅在已完成握手的连接中读取版本，老主机缺少字段时由界面显示未知。 */
  get serverVersion(): string {
    const version = this.host?.serverVersion
    return this.ready && typeof version === 'string' ? version.trim().slice(0, 80) : ''
  }

  /** 只返回已校验的主机地址，用于云端列表尚未返回时测速。 */
  get endpoint(): string {
    return this.ready ? this.host?.url ?? '' : ''
  }

  /** 账号切换或退出时立即释放旧的云端连接，直连不受影响。 */
  setRelay(relay: CloudRelay | null): void {
    if (relay !== this.relay && this.host?.cloud) this.close()
    this.relay = relay
  }

  /** 一次性配对码只能消费一次，换取的会话交由调用方单独保存。 */
  static async pair(input: string): Promise<Host> {
    const target = pairingTarget(input)
    const info = await describe(target.base)
    const granted = await exchangeHost(target.base, target.code)
    if (!granted?.access_token || granted.token_type !== 'Bearer') throw new Error('当前配对方式未返回直连授权')
    return { id: info.environmentId, label: info.label || target.base, url: target.base, token: granted.access_token }
  }

  /** 云端与已配对的直连都能用同一设备密钥申请新地址的绑定码。 */
  get canPairDirectly(): boolean {
    return this.connected && !!this.host && signed(this.host) && !!this.host.supportsPairing
  }

  /** 在主机公布的地址兑换一次性配对码，兑换前检查设备绑定能力和环境标识。 */
  async pairDirectly(target: Host, account: string, valid: () => boolean): Promise<Host> {
    const source = this.host
    const gen = this.generation
    if (!this.canPairDirectly || !source || !account || source.id !== target.id || !target.directKind ||
      (source.pairedAccount && source.pairedAccount !== account)) throw new Error('请先连接支持设备绑定的主机')
    const info = await describe(target.url, target.id, 3000)
    if (!supportsDirect(info)) throw new Error('请更新电脑端 T3 Code 后再试')
    const active = (): boolean => gen === this.generation && this.canPairDirectly && valid()
    if (!active()) throw new Error('连接已变化，请重试')
    const issued = await request(source.url, '/api/auth/pairing-token', source.token, true,
      JSON.stringify({ bindToSessionKey: true }), true, 8000, true)
    if (!issued?.credential || !issued.id) throw new Error('主机未签发配对码')
    try {
      if (!active()) throw new Error('连接已变化，请重试')
      const access = await exchangeHost(target.url, issued.credential, true)
      const paired = directGrant({ id: target.id, label: info.label || target.label, url: target.url,
        token: '', directKind: target.directKind, pairedAccount: account }, access)
      if (!active()) throw new Error('连接已变化，请重试')
      return paired
    } catch (error) {
      // 兑换失败时尽力撤销未消费的配对码，不把它写入本机。
      request(source.url, '/api/auth/pairing-links/revoke', source.token, true,
        JSON.stringify({ id: issued.id }), true, 3000, true).catch(() => {})
      throw error
    }
  }

  /** 续期使用同一设备密钥，只访问已核对身份的原地址。 */
  private async renewDirect(host: SessionHost, gen: number): Promise<SessionHost> {
    const access = await exchangeHost(host.url, host.token, true, true)
    if (gen !== this.generation || !this.onRenew) throw new Error('连接已切换')
    const renewed = directGrant(host, access)
    await this.onRenew(renewed)
    return { ...host, token: renewed.token, expiresAt: renewed.expiresAt }
  }

  /** 切换主机先释放上一条连接，避免两个主机共享同一套订阅。 */
  async connect(host: Host, source?: Transport): Promise<void> {
    this.close()
    // 仅复用当前账号、同一环境的内存授权。open 在发送设备签名之前会再次校验目标环境。
    this.host = host.cloud ? { ...host, token: '', expiresAt: undefined } : host
    const live = source?.host
    if (host.cloud && host.url && this.relay && source?.relay === this.relay && live?.cloud &&
        live.id === host.id && !source.blocked && this.usable(live) && live.binding &&
        (host.directKind || host.url === live.binding.tunnel)) {
      this.host = { ...host, token: live.token, expiresAt: live.expiresAt, binding: live.binding }
    }
    try {
      await this.open(this.host)
    } catch (error) {
      // 候选线路收到同一授权的明确拒绝时，原线路也必须停止使用它。已换发的授权不受影响。
      if (live?.binding?.revoked && source?.host?.binding === live.binding && !source.blocked) {
        source.disconnect(new ConnectionError('主机已拒绝当前设备授权，请重新连接', 401, false))
      }
      throw error
    }
  }

  /** 中继只提供一次性凭据。复核主机身份后，才能直接向该主机申请设备绑定会话。 */
  private async authorizeCloud(host: SessionHost, gen: number): Promise<SessionHost> {
    const relay = this.relay
    if (!relay) throw new ConnectionError('请先登录 T3 Connect', 401, false)
    const bootstrap = await relay.bootstrap(host.id).catch(error => {
      // 只有中继未能应答才允许代续期。主机拒绝、账号错误和隧道故障均不走此分支。
      if (error instanceof RelayError && error.outage && host.binding?.renewable && this.usable(host) &&
        gen === this.generation) return undefined
      throw error
    })
    if (!bootstrap) return this.renewAtTunnel(host, gen, relay)
    if (gen !== this.generation) throw new ConnectionError('连接已切换')
    const base = host.directKind ? host.url : bootstrap.base
    const info = await describe(base, host.id)
    if (gen !== this.generation) throw new ConnectionError('连接已切换')
    const renewable = info.capabilities?.connectSessionRenewal === true
    if (!relay.matches(bootstrap.session)) throw new ConnectionError('账号登录已变化', 401, false)
    let access: any
    try {
      access = await exchangeHost(base, bootstrap.credential, true, false, renewable ? bootstrap.session : undefined)
    } catch (error) {
      if (error instanceof ConnectionError && error.status === 403 && error.retryable) {
        throw new ConnectionError(error.message + '，核对码 ' + bootstrap.verificationCode, 403, true)
      }
      throw error
    }
    if (!relay.matches(bootstrap.session)) throw new ConnectionError('账号登录已变化', 401, false)
    return { ...directGrant(host, access), url: base,
      binding: { session: bootstrap.session, device: bootstrap.device, tunnel: bootstrap.base, renewable, revoked: false },
      serverVersion: info.serverVersion, supportsPairing: supportsDirect(info), verifiedLabel: typeof info.label === 'string' ? info.label.trim() : undefined }
  }

  /** 只向原 HTTPS 隧道出示普通账号证明。即使当前走局域网，续期也不向局域网发送证明。 */
  private async renewAtTunnel(host: SessionHost, gen: number, relay: CloudRelay): Promise<SessionHost> {
    const binding = host.binding
    if (!binding?.renewable || !binding.tunnel.startsWith('https://') || binding.device !== await thumbprint()) {
      throw new ConnectionError('设备绑定已变化，请重新连接', 401, false)
    }
    const info = await describe(binding.tunnel, host.id, 5000)
    if (info.capabilities?.connectSessionRenewal !== true) throw new ConnectionError('请等待 T3 Connect 恢复')
    // 网络请求之间重新检查，退出登录、取消探测或其他线路收到拒绝时立即作废。
    const check = (): void => {
      if (gen !== this.generation || !this.usable(host)) throw new ConnectionError('原授权已失效', 401, false)
    }
    check()
    const proofToken = await relay.proveSession(binding.session)
    check()
    const access = await exchangeHost(binding.tunnel, host.token, true, true, undefined, proofToken)
    check()
    return { ...host, ...directGrant(host, access) }
  }

  /** 到期前分别向电脑或中继续期，网络暂时不可用时保留仍有效的连接。 */
  private scheduleRenewal(host: SessionHost, gen: number, retry = false): void {
    if (!signed(host) || !host.expiresAt) return
    const remaining = host.expiresAt - Date.now()
    clearTimeout(this.expiry)
    this.expiry = setTimeout(() => {
      if (gen === this.generation && this.host === host) this.disconnect(new ConnectionError('授权到期，正在重新验证'))
    }, Math.max(0, remaining))
    const delay = retry ? 10000 : Math.max(1000, remaining - 60000)
    if (remaining <= delay) return
    this.renewal = setTimeout(async () => {
      if (gen !== this.generation || !this.usable(host)) return
      try {
        const updated = host.pairedAccount ? await this.renewDirect(host, gen) : await this.authorizeCloud(host, gen)
        if (gen !== this.generation) return
        this.host = updated
        this.refreshTunnel = false
        if (updated.url !== host.url) {
          this.disconnect(new ConnectionError('主机隧道地址已更新，正在重新连接'))
          return
        }
        this.scheduleRenewal(updated, gen)
      } catch (error) {
        if (gen !== this.generation) return
        const failure = connectionFailure(error)
        if (failure.retryable && failure.status !== 403 && this.usable(host)) {
          this.scheduleRenewal(host, gen, true)
        } else this.disconnect(failure)
      }
    }, delay)
  }

  /** 短暂掉线时优先复用本次登录有效的云端授权，仍需校验主机并申请新的连接票据。 */
  private async open(target: SessionHost): Promise<void> {
    const gen = ++this.generation
    const reuse = target.cloud && !this.refreshTunnel && this.usable(target)
    this.onStatus('connecting', this.retryCount ? '正在重新连接' : '正在连接')
    try {
      let host: SessionHost
      if (target.cloud && !reuse) host = await this.authorizeCloud(target, gen)
      else {
        const info = await describe(target.url, target.id)
        host = { ...target, serverVersion: info.serverVersion, supportsPairing: supportsDirect(info) }
        if (gen !== this.generation) return
        if (reuse && host.binding?.device !== await thumbprint()) throw new ConnectionError('设备绑定已变化', 401, false)
        if (target.pairedAccount && !this.usable(target)) {
          host = await this.renewDirect(host, gen)
        }
      }
      if (gen !== this.generation) return
      this.refreshTunnel = false
      this.blocked = false
      this.host = host
      if (!this.usable(host)) throw new ConnectionError('授权到期，正在重新验证')
      const session = await request(host.url, '/api/auth/session', host.token, false, undefined, signed(host))
      if (gen !== this.generation) return
      if (!session?.authenticated) {
        if (host.cloud) throw new ConnectionError('主机未确认当前云端授权', 401, false)
        throw httpError(401, '/api/auth/session')
      }
      if (!this.usable(host)) throw new ConnectionError('授权到期，正在重新验证')
      const ticket = await issueTicket(host)
      if (gen !== this.generation) return
      let endpoint = host.url.replace(/^http/, 'ws') + '/ws?orchestrationProtocol=2&ackWindow=1&frameParts=1&wsTicket=' + encodeURIComponent(ticket)
      if (signed(host)) {
        // RPC 升级请求的授权对象是短期票据，服务端校验的是 HTTPS GET /ws。
        endpoint += '&dpop=' + encodeURIComponent(await proof('GET', host.url + '/ws', ticket))
        if (gen !== this.generation) return
      }
      await this.openSocket(endpoint, gen)
      if (gen === this.generation) this.scheduleRenewal(host, gen)
    } catch (error) {
      if (gen !== this.generation) return
      const failure = connectionFailure(error)
      if (target.pairedAccount && failure.status === 401) {
        const expired = new ConnectionError('快速直连授权已失效，请重新配对', 401, false)
        this.disconnect(expired)
        throw expired
      }
      if (target.cloud && !target.directKind && (failure.retryable || (reuse && failure.status === 404))) {
        // 旧隧道失联时下一轮重新取址。保留未过期的授权供同环境已发现的直连校验。
        this.refreshTunnel = true
        if (failure.status === 404) {
          this.disconnect(new ConnectionError('正在刷新主机隧道地址', 404))
          return
        }
      }
      this.disconnect(failure)
      throw failure
    }
  }

  /** 等待真正的握手成功事件；connect 返回 true 仅代表系统接受了连接请求。 */
  private openSocket(endpoint: string, gen: number): Promise<void> {
    const socket = webSocket.createWebSocket()
    this.socket = socket
    // 主机将大消息拆成以记录分隔符为前缀的多个 WebSocket 文本帧。
    const pieces: string[] = []
    const decoder = util.TextDecoder.create('utf-8')
    return new Promise<void>((resolve, reject) => {
      let opened = false
      const timeout = setTimeout(() => fail('连接电脑超时'), 15000)
      this.cancelOpening = () => {
        clearTimeout(timeout)
        reject(new ConnectionError('连接已关闭'))
      }
      /** 握手前由 open 处理异常，握手后才由套接字事件启动新一轮重连。 */
      const fail = (reason: string) => {
        if (gen !== this.generation) return
        clearTimeout(timeout)
        if (opened) this.disconnect(new ConnectionError(reason))
        else reject(new ConnectionError(reason))
      }
      socket.on('open', error => {
        if (gen !== this.generation || opened) return
        if (error) return fail('连接握手失败')
        if (!this.host || !this.usable(this.host)) return fail('当前授权已失效')
        clearTimeout(timeout)
        this.cancelOpening = undefined
        opened = true
        this.ready = true
        this.startHeartbeat()
        resolve()
        this.onStatus('online', '', this.host?.verifiedLabel)
      })
      socket.on('message', (error, data) => {
        if (gen !== this.generation) return
        if (error) return fail('接收消息失败')
        this.lastReceived = Date.now()
        this.probeTime = 0
        const frame = typeof data === 'string' ? data : decoder.decodeToString(new Uint8Array(data))
        if (frame.startsWith('\u001e')) {
          pieces.push(frame.slice(1))
          return
        }
        pieces.push(frame)
        let message: any
        try {
          message = JSON.parse(pieces.join(''))
        } catch {
          fail('主机返回了无法解析的消息')
          return
        }
        pieces.length = 0
        if (Array.isArray(message)) message.forEach(item => this.receive(item))
        else this.receive(message)
      })
      socket.on('error', () => fail('暂时无法连接电脑'))
      socket.on('close', () => fail('电脑连接已断开'))
      socket.connect(endpoint).then(started => {
        if (!started) fail('启动连接失败')
      }).catch(() => fail('启动连接失败'))
    })
  }

  /** 仅在持续空闲时探测，避免应用从后台恢复时因定时器延迟而直接判定掉线。 */
  private startHeartbeat(): void {
    this.lastReceived = Date.now()
    this.probeTime = 0
    this.heartbeat = setInterval(() => {
      const now = Date.now()
      if (this.probeTime && now - this.probeTime > 15000) {
        this.disconnect(new ConnectionError('主机响应超时'))
      } else if (!this.probeTime && now - this.lastReceived >= 15000) {
        this.probeTime = now
        this.send({ _tag: 'Ping' })
      }
    }, 5000)
  }

  /** 释放当前会话并采用有上限的指数退避，授权失效时停止重试。 */
  private disconnect(error: ConnectionError): void {
    const host = this.host
    this.blocked = !error.retryable || error.status === 403 || error.status === 429 || error.status === 404
    if (host?.binding && (!error.retryable || error.status === 403)) {
      if (error.status === 401 || error.status === 403) host.binding.revoked = true
      this.host = { ...host, token: '', expiresAt: undefined, binding: undefined }
    }
    this.release(error.message)
    const gen = this.generation
    const notice = host && error.retryable ? error.message + '，将自动重连' : error.message
    this.onStatus(error.status === 401 ? 'expired' : 'offline', notice)
    if (!host || !error.retryable || gen !== this.generation) return
    const delay = Math.min(30000, 1000 * Math.pow(2, this.retryCount++))
    this.retryTimer = setTimeout(() => {
      if (gen !== this.generation) return
      this.retryTimer = undefined
      if (this.host) this.open(this.host).catch(() => {})
    }, delay)
  }

  /** 首次列表加载成功或已有列表恢复订阅后再清零，避免反复握手成功却每秒重试快照。 */
  shellReady(): void {
    if (this.ready) this.retryCount = 0
  }

  /** 只有暂时性故障才安排重连，恢复前台不应重新连接已被主机拒绝的设备。 */
  get retryPending(): boolean {
    return this.retryTimer !== undefined
  }

  /** 关闭主机时取消重试、清理待请求和定时器。 */
  close(): void {
    this.host = undefined
    this.refreshTunnel = false
    this.blocked = false
    this.retryCount = 0
    this.release('连接已关闭')
  }

  /** 旧连接的数据不再投递，普通调用明确失败；流订阅由上层根据连接状态统一重建。 */
  private release(reason: string): void {
    this.generation++
    this.ready = false
    clearTimeout(this.retryTimer)
    this.retryTimer = undefined
    clearTimeout(this.renewal)
    clearTimeout(this.expiry)
    clearInterval(this.heartbeat)
    this.cancelOpening?.()
    this.cancelOpening = undefined
    const old = this.socket
    this.socket = undefined
    if (old) old.close().catch(() => {})
    this.calls.forEach(call => {
      clearTimeout(call.timeout)
      if (!call.receive) call.fail(reason)
    })
    this.calls.clear()
  }

  /** 只有首次列表快照是建立订阅的前提，普通分页和详情失败不影响整条连接。 */
  async get(path: string, initialShell = false): Promise<any> {
    const host = this.host
    if (!host || !this.connected) throw new Error('主机尚未连接')
    const gen = this.generation
    try {
      const data = await request(host.url, path, host.token, false, undefined, signed(host))
      if (gen !== this.generation) throw new Error('连接已切换')
      return data
    } catch (error) {
      if (gen === this.generation && host === this.host && error instanceof ConnectionError) {
        if (initialShell) {
          // 只恢复网络中断、限流与临时服务错误，授权、格式及协议问题留给用户处理。
          const retryable = error.status === 408 || (error.retryable && error.status !== 501 && error.status !== 505)
          this.disconnect(new ConnectionError(error.message, error.status, retryable))
        } else if (error.status === 401) {
          this.disconnect(error)
        }
      }
      throw error
    }
  }

  /** 签名资源和上传路径由主机签发，仅允许在该主机的资源服务下使用。 */
  assetUrl(relativeUrl: string): string {
    if (!this.connected || !this.host) throw new Error('主机尚未连接')
    if (!/^\/api\/(assets|attachments\/upload)\//.test(relativeUrl)) throw new Error('附件地址无效')
    return this.host.url + relativeUrl
  }

  /** 同一主机的预览独立申请 media 票据，不能将 RPC 票据用于预览。 */
  async mediaSocket(path: string): Promise<string> {
    const host = this.host
    const gen = this.generation
    if (!host || !this.connected) throw new Error('主机尚未连接')
    if (!path.startsWith('/api/')) throw new Error('预览路径无效')
    const ticket = await issueTicket(host, 'media')
    if (gen !== this.generation) throw new Error('连接已切换')
    return host.url.replace(/^http/, 'ws') + path + (path.includes('?') ? '&' : '?') + 'wsTicket=' + encodeURIComponent(ticket)
  }

  /** 发出单次 RPC。无法确认执行结果时只向上层报告，不重发命令。 */
  rpc(method: string, payload: any): Promise<any> {
    return new Promise((resolve, reject) => {
      this.dispatch(method, payload, { complete: resolve,
        fail: (reason, rejected) => reject(rejected ? new RpcRejected(reason) : new Error(reason)) })
    })
  }

  /** 订阅只在当前连接内有效，返回的取消函数可重复执行。 */
  subscribe(method: string, payload: any, onData: (data: any) => void, onError: (reason: string) => void): () => void {
    const id = this.dispatch(method, payload, { receive: onData, fail: onError })
    return () => {
      if (this.calls.delete(id)) this.send({ _tag: 'Interrupt', requestId: id })
    }
  }

  /** 以唯一请求标识分发 Effect RPC，流式订阅没有固定总时长。 */
  private dispatch(method: string, payload: any, call: PendingCall): string {
    const id = String(this.nextId++)
    if (!this.connected) {
      call.fail('主机尚未连接')
      return id
    }
    this.calls.set(id, call)
    if (call.complete) {
      call.timeout = setTimeout(() => {
        if (!this.calls.delete(id)) return
        this.send({ _tag: 'Interrupt', requestId: id })
        call.fail('请求超时，执行结果待确认')
      }, 30000)
    }
    this.send({ _tag: 'Request', id, tag: method, payload, headers: [] })
    return id
  }

  /** 套接字写失败后放弃整条连接，以免遗漏消息确认却继续等待服务端数据。 */
  private send(frame: object): void {
    const socket = this.socket
    if (!this.ready || !socket) return
    const failure = () => {
      if (this.socket === socket) this.disconnect(new ConnectionError('网络发送失败'))
    }
    socket.send(JSON.stringify(frame)).then(sent => {
      if (!sent) failure()
    }).catch(failure)
  }

  /** 按请求分发结果；流分块只确认一次，避免后续消息因为背压而停发。 */
  private receive(frame: any): void {
    if (frame?._tag === 'Pong') return
    if (frame?._tag === 'Ping') return this.send({ _tag: 'Pong' })
    if (frame?._tag === 'Defect' || frame?._tag === 'ClientProtocolError') {
      this.disconnect(new ConnectionError('主机通信协议错误'))
      return
    }
    const id = String(frame?.requestId)
    const call = this.calls.get(id)
    if (!call) return
    if (frame._tag === 'Chunk') {
      try {
        for (const value of frame.values) {
          if (!this.calls.has(id)) return
          call.receive?.(value)
        }
        this.send({ _tag: 'Ack', requestId: id })
      } catch {
        this.calls.delete(id)
        this.send({ _tag: 'Interrupt', requestId: id })
        call.fail('解析订阅数据失败')
      }
    } else if (frame._tag === 'Exit') {
      this.calls.delete(id)
      clearTimeout(call.timeout)
      if (frame.exit?._tag !== 'Success') {
        const causes = frame.exit?.cause
        const rejected = Array.isArray(causes) && causes.length > 0 && causes.every(cause => cause?._tag === 'Fail')
        call.fail(rpcError(frame.exit), rejected)
      } else if (call.complete) call.complete(frame.exit.value)
      else call.fail('主机已结束订阅')
    }
  }
}
