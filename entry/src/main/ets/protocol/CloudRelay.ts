import http from '@ohos.net.http'
import url from '@ohos.url'
import { createProof, thumbprint } from './Dpop'
import type { Host } from './Transport'
import type { CloudAccount } from './CloudAccount'

// v0.1.18 公开配置。签发给中继的账号令牌只发往这个固定的 HTTPS 服务。
const RELAY = 'https://relay.t3.codes'
const ACCESS_TYPE = 'urn:ietf:params:oauth:token-type:access_token'
const CONNECT_SCOPE = 'environment:connect'
const DISCOVERY_SCOPE = 'environment:connect environment:status'

/** 中继返回的一次性凭据只能由同一把设备密钥在指定环境兑换。 */
export interface Bootstrap {
  base: string
  session: string
  device: string
  credential: string
  verificationCode: string
}

/** 区分登录失效、永久拒绝和临时网络问题。错误对象不保留原始请求或响应。 */
export class RelayError extends Error {
  // 限流、等待审批等也可以重试，但不能用它们触发主机代续期。
  constructor(message: string, readonly status = 0, readonly retryable = false, readonly outage = false) {
    super(message)
  }
}

/** 官方 connectDeviceVerificationCode，以本机公钥指纹生成两端展示的核对码。 */
function deviceCode(key: string): string {
  const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_'
  const codes = '23456789ABCDEFGHJKLMNPQRSTUVWXYZ'
  let text = ''
  for (const char of key.slice(0, 8)) text += codes[alphabet.indexOf(char) % codes.length]
  return text.slice(0, 4) + '-' + text.slice(4)
}

/** 官方托管隧道的 HTTPS 和 WSS 同源，固定使用 /ws。 */
function endpointBase(endpoint: any): string {
  try {
    const target = url.URL.parseURL(endpoint.httpBaseUrl)
    const ws = url.URL.parseURL(endpoint.wsBaseUrl)
    if (target.protocol === 'https:' && target.hostname && !target.username && !target.password &&
      !target.search && !target.hash && target.pathname === '/' &&
      ws.protocol === 'wss:' && ws.host === target.host && !ws.username && !ws.password &&
      !ws.search && !ws.hash && (ws.pathname === '/' || ws.pathname === '/ws')) {
      return 'https://' + target.host
    }
  } catch {}
  throw new RelayError('T3 Connect 返回的主机地址无效，请刷新主机列表')
}

/** 只显示受控提示，区分中继授权错误与隧道离线。 */
function relayFailure(status: number, result: any): RelayError {
  if (result?.dpopFailureReason === 'time_window') return new RelayError('请校准系统时间后重新连接')
  if (result?.reason === 'invalid_dpop') return new RelayError('中继未接受当前设备的授权证明')
  if (status === 401) return new RelayError('T3 Connect 登录已失效，请重新登录', status)
  if (status === 403) {
    if (result?.reason === 'managed_endpoint_allocation_not_ready') {
      return new RelayError('主机隧道尚未就绪，稍后重试', status, true)
    }
    return new RelayError('当前账号无权连接此主机，请确认主机已关联并启用 T3 Connect', status)
  }
  if (result?.endpointFailure === 'tunnel_down' || result?.endpointFailure === 'origin_unreachable') {
    return new RelayError('主机离线，请检查电脑端的 T3 Connect 连接', status, true)
  }
  // 已知的中继自身故障与无业务响应的网关错误。未知拒绝不能当作断网。
  const outage = result?._tag === 'RelayInternalError' || result?._tag === 'RelayEnvironmentLinkUnavailableError' ||
    (!result?._tag && !result?.reason && !result?.endpointFailure && (status === 408 || status >= 500))
  return new RelayError('T3 Connect 请求失败（HTTP ' + status + '）', status, outage || status >= 500 || status === 429, outage)
}

/** 发起官方中继请求，不缓存、不追随重定向。状态接口使用无请求体的 POST。 */
async function relayRequest(path: string, headers: Record<string, string>, body?: string): Promise<any> {
  const client = http.createHttp()
  try {
    const options: http.HttpRequestOptions = {
      method: body === undefined ? http.RequestMethod.GET : http.RequestMethod.POST,
      header: { Accept: 'application/json', 'User-Agent': 'T3 Code (HarmonyOS)', ...headers },
      expectDataType: http.HttpDataType.STRING,
      usingCache: false,
      maxRedirects: 0,
      connectTimeout: 10000,
      readTimeout: 20000
    }
    if (body) options.extraData = body
    const response = await client.request(RELAY + path, options)
    let result: any
    try {
      result = JSON.parse(response.result as string)
    } catch {}
    const status = Number(response.responseCode)
    if (status < 200 || status >= 300) throw relayFailure(status, result)
    if (!result) throw new RelayError('T3 Connect 返回的数据无法识别')
    return result
  } catch (error) {
    if (error instanceof RelayError) throw error
    throw new RelayError('暂时无法访问 T3 Connect，请检查网络连接', 0, true, true)
  } finally {
    client.destroy()
  }
}

/** 不向界面传递签名库的原始异常。每次请求签发新的证明，禁止跨地址复用。 */
export async function proof(method: string, target: string, token?: string): Promise<string> {
  try {
    return await createProof(method, target, token)
  } catch {
    throw new RelayError('设备签名失败，请解锁设备后重试')
  }
}

/** 以公开移动端协议标识换取绑定本机密钥的短期令牌，只申请本次需要的权限。 */
async function exchange(jwt: string, scope: string): Promise<string> {
  const path = '/v1/client/dpop-token'
  const form = new url.URLParams({
    grant_type: 'urn:ietf:params:oauth:grant-type:token-exchange',
    subject_token: jwt,
    subject_token_type: 'urn:ietf:params:oauth:token-type:jwt',
    requested_token_type: ACCESS_TYPE,
    resource: RELAY,
    scope,
    client_id: 't3-mobile'
  })
  const data = await relayRequest(path, {
    DPoP: await proof('POST', RELAY + path),
    'Content-Type': 'application/x-www-form-urlencoded'
  }, form.toString())
  if (!data.access_token || data.token_type !== 'DPoP' || data.issued_token_type !== ACCESS_TYPE ||
    !(data.expires_in > 0) || String(data.scope).trim().split(/\s+/).sort().join(' ') !== scope) {
    throw new RelayError('T3 Connect 未授予所需权限')
  }
  return data.access_token
}

/** 查询状态和申请连接均以绑定设备的令牌发起，不向主机传递中继令牌。 */
async function environmentRequest(id: string, token: string, key?: string): Promise<any> {
  const path = '/v1/environments/' + encodeURIComponent(id) + (key ? '/connect' : '/status')
  const result = await relayRequest(path, {
    Authorization: 'DPoP ' + token,
    DPoP: await proof('POST', RELAY + path, token),
    'Content-Type': 'application/json'
  }, key ? JSON.stringify({ clientKeyThumbprint: key }) : '')
  if (result.environmentId !== id || (result.descriptor && result.descriptor.environmentId !== id)) {
    throw new RelayError('T3 Connect 返回了其他主机的信息，已停止连接')
  }
  return result
}

/** 账号登录由上层负责。每轮发现或连接均获取当前账号凭据，避免跨账号复用授权。 */
export class CloudRelay {
  // 仅用于识别先发后至的主机清单，不持久化地址、会话或证明。
  revision = 0

  /** 同一登录的多台电脑共享账号，每次获取令牌都检查原登录。 */
  constructor(private readonly account: CloudAccount) {}

  /** 已退出或切换登录时，不再允许使用原授权。 */
  matches(session: string): boolean {
    return !!session && this.account.sessionId === session
  }

  /** 主机代续期需要原登录的实时证明，和发给中继的模板令牌分开。 */
  async proveSession(session: string): Promise<string> {
    try {
      return await this.account.proveSession(session)
    } catch (error) {
      if ((error as { retryable?: boolean })?.retryable) throw new RelayError('暂时无法确认登录状态', 0, true)
      throw new RelayError('账号登录已失效，请重新登录', 401)
    }
  }

  /** 不把授权组件可能包含敏感信息的原始错误写入连接日志。 */
  private async jwt(): Promise<string> {
    try {
      const token = await this.account.jwt()
      if (token) return token
    } catch (error) {
      if ((error as { retryable?: boolean })?.retryable) {
        throw new RelayError('暂时无法取得账号授权，稍后重试', 0, true)
      }
    }
    throw new RelayError('无法获取 T3 Connect 账号授权，请重新登录', 401)
  }

  /** 列表仅携带环境标识和地址。某台主机查询超时时保留列表中的记录，状态为未知。 */
  async list(checkStatus = true): Promise<Host[]> {
    const jwt = await this.jwt()
    const data = await relayRequest('/v1/environments', { Authorization: 'Bearer ' + jwt })
    if (!Array.isArray(data.environments)) throw new RelayError('T3 Connect 主机列表格式错误')
    const hosts: Host[] = data.environments.map((row: any) => {
      if (typeof row?.environmentId !== 'string' || !row.environmentId.trim() ||
        typeof row.label !== 'string' || !row.label.trim()) throw new RelayError('T3 Connect 主机信息不完整')
      return { id: row.environmentId, label: row.label, url: endpointBase(row.endpoint), token: '', cloud: true }
    })
    if (!hosts.length || !checkStatus) return hosts
    let token: string
    try {
      token = await exchange(jwt, DISCOVERY_SCOPE)
    } catch (error) {
      // 列表已经过账号鉴权，健康检查暂时不可用时仍允许查看主机并手动重试。
      if (error instanceof RelayError && error.retryable) return hosts
      throw error
    }
    // 限制同时发出的健康检查数量，避免大量主机占用所有网络连接。
    for (let offset = 0; offset < hosts.length; offset += 5) {
      await Promise.all(hosts.slice(offset, offset + 5).map(async (host, index) => {
        try {
          const status = await environmentRequest(host.id, token)
          const endpoint = data.environments[offset + index].endpoint
          if (endpointBase(status.endpoint) !== host.url || status.endpoint.providerKind !== endpoint.providerKind) return
          if (status.status === 'online' || status.status === 'offline') host.online = status.status === 'online'
          if (status.descriptor?.label) host.label = status.descriptor.label
        } catch (error) {
          if (error instanceof RelayError && error.status === 401) throw error
        }
      }))
    }
    return hosts
  }

  /** 始终采用中继当次返回的托管地址，用户保存的地址可能在隧道重启后发生变化。 */
  async bootstrap(id: string): Promise<Bootstrap> {
    const session = this.account.sessionId
    const token = await exchange(await this.jwt(), CONNECT_SCOPE)
    const key = await thumbprint()
    const result = await environmentRequest(id, token, key)
    if (!result.credential) throw new RelayError('T3 Connect 没有签发主机连接凭据')
    if (!this.matches(session)) throw new RelayError('账号登录已变化', 401)
    const base = endpointBase(result.endpoint)
    this.revision++
    return { base, session, device: key, credential: result.credential, verificationCode: deviceCode(key) }
  }
}
