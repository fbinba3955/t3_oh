import http from '@ohos.net.http'
import url from '@ohos.url'

// 官方 .env.example 的 Clerk 公开域名与 T3 Connect JWT 模板。登录请求只能指向这个域名。
const api = 'https://clerk.t3.codes/v1/client'
const nativeQuery = '?_is_native=true&__clerk_api_version=2025-11-10'
const relayTemplate = 't3-relay'

/** 后续步骤仅保存挑战标识及类型，不保存密码或验证码。 */
interface Challenge {
  id: string
  phase: string
  strategy: string
  factor?: string
}
interface AccountState {
  auth: string
  session: string
  email: string
}

/** 只展示可识别的错误类型，原始响应可能携带邮箱、客户端或令牌。 */
function loginError(status: number, code: string): Error {
  if (status === 429 || code.includes('too_many')) return Object.assign(new Error('请求过于频繁，请稍后再试'), { retryable: true })
  if (status >= 500) return Object.assign(new Error('登录服务暂时不可用，请稍后再试'), { retryable: true })
  if (code.includes('password_incorrect') || code.includes('identifier_not_found') ||
    code.includes('invalid_credentials')) return new Error('邮箱或 T3 密码不正确，也可以改用邮箱验证码')
  if (code.includes('identifier') || code.includes('email_address_invalid') || code.includes('param_format_invalid')) return new Error('请核对 T3 账号的邮箱地址')
  if (code.includes('verification') || code.includes('code_incorrect')) return new Error('验证码错误或已过期')
  if (code.includes('strategy') || code.includes('factor')) return new Error('此账号不支持所选的验证方式，请切换登录方式')
  if (code.includes('captcha')) return new Error('服务要求完成人机验证，请先通过官方客户端登录')
  if (code.includes('locked')) return new Error('账号暂时锁定，请稍后再试')
  if (status === 401 || code.includes('session')) return new Error('T3 账号登录已过期，请退出后重新登录')
  if (status === 403) return new Error('T3 登录服务拒绝了当前设备的请求')
  return new Error('T3 登录服务请求失败（HTTP ' + status + '）')
}

/** 使用 Clerk 前端 Native API 完成现有账号的登录，客户端授权由系统资产库保管。 */
export class CloudAccount {
  private state: AccountState = { auth: '', session: '', email: '' }
  private challenge?: Challenge
  private refresh?: Promise<string>
  private version = 0

  constructor(private readonly persist: (value: string) => Promise<void>) {}

  /** 只有已完成验证的会话可恢复。 */
  restore(value: string): string {
    if (!value) return ''
    const saved: AccountState = JSON.parse(value)
    if (saved.auth && saved.session && saved.email) this.state = saved
    return this.state.email
  }

  /** Native API 在响应头更新客户端凭据，凭据不经过 WebView、URL 或 Cookie 共享。 */
  private async request(path: string, form: Record<string, string> = {}, get = false): Promise<any> {
    const client = http.createHttp()
    const version = this.version
    const headers: Record<string, string> = { Accept: 'application/json', 'Content-Type': 'application/x-www-form-urlencoded' }
    if (this.state.auth) headers.Authorization = this.state.auth
    try {
      const options: http.HttpRequestOptions = {
        method: get ? http.RequestMethod.GET : http.RequestMethod.POST, header: headers,
        usingCache: false, maxRedirects: 0, connectTimeout: 10000, readTimeout: 15000,
        expectDataType: http.HttpDataType.STRING, maxLimit: 1024 * 1024
      }
      if (!get && Object.keys(form).length) options.extraData = new url.URLParams(form).toString()
      const result = await client.request(api + path + nativeQuery, options).catch((err: {code?:number}) => {
        console.warn('codex-t3登录 请求阶段=' + (path.endsWith(relayTemplate) ? '中继授权' : '账号验证') + ' 网络错误码=' + Number(err.code))
        throw Object.assign(new Error('无法连接 T3 登录服务，请检查网络和系统时间'), { retryable: true })
      })
      if (this.version !== version) throw new Error('登录已取消')
      const head = result.header as Record<string, string>
      const auth = head['authorization'] || head['Authorization']
      if (auth && auth !== this.state.auth) {
        this.state.auth = auth
        if (this.state.session) await this.persist(JSON.stringify(this.state))
      }
      const status = Number(result.responseCode)
      let body: any
      try {
        body = JSON.parse(result.result as string)
      } catch {
        throw loginError(status, '')
      }
      if (status < 200 || status >= 300 || body.errors?.length) {
        console.warn('codex-t3登录 请求阶段=' + (path.endsWith(relayTemplate) ? '中继授权' : '账号验证') + ' 响应码=' + status)
        throw loginError(status, body.errors?.[0]?.code || '')
      }
      return body.response ?? body
    } finally {
      client.destroy()
    }
  }

  /** 发起登录。空密码代表用户明确选择了邮箱验证码登录。 */
  async login(email: string, password: string): Promise<string> {
    if (this.state.session) throw new Error('请先退出当前账号')
    if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email.trim())) throw new Error('请输入有效的 T3 账号邮箱')
    this.state.email = email.trim()
    this.challenge = undefined
    if (!this.state.auth) await this.request('', {}, true)
    if (!this.state.auth) throw new Error('未收到 T3 原生客户端授权，请稍后再试')
    const params: Record<string, string> = { identifier: this.state.email }
    if (password.length) {
      params.strategy = 'password'
      params.password = password
    }
    return this.advance(await this.request('/sign_ins', params))
  }

  /** 按服务端返回的步骤选择邮箱、动态口令或手机二次验证。 */
  private async advance(signIn: any): Promise<string> {
    if (signIn.status === 'complete' && signIn.created_session_id) {
      this.state.session = signIn.created_session_id
      this.challenge = undefined
      try {
        await this.persist(JSON.stringify(this.state))
      } catch {
        await this.logout().catch(() => {})
        throw new Error('无法安全保存登录状态，请检查设备凭据存储')
      }
      return ''
    }
    const first = signIn.status === 'needs_first_factor'
    if (!first && signIn.status !== 'needs_second_factor' && signIn.status !== 'needs_client_trust') {
      throw new Error('还需在 T3 官方客户端完成账号验证')
    }
    const factors: any[] = (first ? signIn.supported_first_factors : signIn.supported_second_factors) ?? []
    const factor = factors.find(f => f.strategy === 'email_code') ||
      (!first && (factors.find(f => f.strategy === 'totp') || factors.find(f => f.strategy === 'phone_code')))
    if (!factor) throw new Error('账号未启用可用的验证码方式，请使用 T3 密码或在官方客户端设置验证方式')
    this.challenge = { id: signIn.id, phase: first ? 'first' : 'second', strategy: factor.strategy,
      factor: factor.email_address_id || factor.phone_number_id }
    return this.prepare()
  }

  /** 仅在发起登录或用户手动要求重发时发送验证码。 */
  async prepare(): Promise<string> {
    const step = this.challenge
    if (!step) throw new Error('请重新发起登录')
    if (step.strategy === 'totp') return '请输入身份验证器中的动态口令'
    const params: Record<string, string> = { strategy: step.strategy }
    const email = step.strategy === 'email_code'
    if (step.factor) params[email ? 'email_address_id' : 'phone_number_id'] = step.factor
    await this.request('/sign_ins/' + encodeURIComponent(step.id) + '/prepare_' + step.phase + '_factor', params)
    return email ? '请输入邮箱收到的验证码' : '请输入手机收到的验证码'
  }

  /** 每次都让服务端判断是否仍有其他认证步骤。 */
  async verify(code: string): Promise<string> {
    const step = this.challenge
    if (!step) throw new Error('请重新发起登录')
    return this.advance(await this.request('/sign_ins/' + encodeURIComponent(step.id) +
      '/attempt_' + step.phase + '_factor', { strategy: step.strategy, code: code.trim() }))
  }

  /** 只标识当前这次登录。同一邮箱重新登录也不能给旧会话续期。 */
  get sessionId(): string {
    return this.state.session
  }

  /** 用普通会话接口实时证明登录仍有效，不复用中继模板令牌，也不保存证明。 */
  async proveSession(session: string): Promise<string> {
    if (!session || this.state.session !== session) throw new Error('登录已切换')
    const body = await this.request('/sessions/' + encodeURIComponent(session) + '/tokens')
    if (this.state.session !== session || typeof body?.jwt !== 'string' || !body.jwt.trim()) {
      throw new Error('无法确认当前登录')
    }
    return body.jwt
  }

  /** 多个并发中继请求只向 Clerk 申请一次短期 JWT。 */
  async jwt(): Promise<string> {
    if (!this.state.session) throw new Error('请先登录 T3 账号')
    if (!this.refresh) {
      this.refresh = this.request('/sessions/' + encodeURIComponent(this.state.session) + '/tokens/' + relayTemplate)
        .then(body => {
          if (!body.jwt) throw new Error('未取得 T3 Connect 授权')
          return body.jwt as string
        }).finally(() => { this.refresh = undefined })
    }
    return this.refresh
  }

  /** 只结束本机创建的会话，网络失败也清除本机凭据。 */
  async logout(): Promise<void> {
    this.version++
    this.challenge = undefined
    const session = this.state.session
    try {
      if (session) await this.request('/sessions/' + encodeURIComponent(session) + '/remove')
    } finally {
      this.state = { auth: '', session: '', email: '' }
      await this.persist('')
    }
  }
}
