import { common } from '@kit.AbilityKit'
import { Chip } from '../components/Shared'
import { McpAuthorization, Session } from '../protocol/Session'
import { LengthMetrics } from '@kit.ArkUI'

/** 对话消息中的 MCP 授权。服务器在电脑端，浏览器跳转后的本机地址需要交回原会话。 */
@ComponentV2
export struct McpSignIn {
  @Param session: Session | null = null
  @Param threadId: string = ''
  @Param server: string = ''
  @Param providerThreadId: string = ''
  @Param messageId: string = ''
  @Param noticeAt: number = 0
  @Local private waiting: boolean = false
  @Local private completed: boolean = false
  @Local private busy: boolean = false
  @Local private submitting: boolean = false
  @Local private callback: string = ''
  @Local private notice: string = ''
  // 每次切换会话都使之前的浏览器登录请求失效。
  private generation: number = 0
  // 列表重新挂载时可以找回授权页面，已粘贴的回调内容不随之保留。
  private auth?: McpAuthorization
  private unsubscribe?: () => void

  /** 重新挂载历史通知时，从当前主机读取本次连接中已完成的授权。 */
  aboutToAppear(): void {
    this.bindNotice()
  }

  /** 同一服务在上次授权之后发出的新通知需要独立处理。 */
  @Monitor('session', 'threadId', 'server', 'providerThreadId', 'noticeAt', 'messageId')
  private bindNotice(): void {
    this.unsubscribe?.()
    this.reset()
    const session = this.session
    if (!session) return
    this.auth = session.pendingMcp(this.threadId, this.providerThreadId, this.server, this.messageId)
    this.waiting = !!this.auth
    this.unsubscribe = session.watchMcp(this.threadId, this.server, (when: number) => {
      if (this.noticeAt > 0 && this.noticeAt <= when) {
        this.auth?.cancel()
        this.reset()
        this.completed = true
      }
    })
  }

  /** 重用消息行时丢弃上一主机和会话的临时授权信息。 */
  reset(): void {
    this.generation++
    this.auth = undefined
    this.waiting = false
    this.completed = false
    this.busy = false
    this.submitting = false
    this.callback = ''
    this.notice = ''
  }

  /** 用户已关闭对话时不再打开浏览器。 */
  aboutToDisappear(): void {
    this.unsubscribe?.()
    this.unsubscribe = undefined
    this.reset()
  }

  /** 只打开主机此次返回的网页，不在消息中显示鉴权地址。 */
  private async start(): Promise<void> {
    if (!this.session || this.busy) return
    const current = ++this.generation
    this.busy = true
    this.notice = ''
    try {
      const auth = await this.session.startMcp(this.threadId, this.providerThreadId, this.server, this.messageId)
      if (current !== this.generation) return
      if (!auth) {
        this.completed = true
        return
      }
      this.auth = auth
      this.waiting = true
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext
      await context.startAbility({ action: 'ohos.want.action.viewData', entities: ['entity.system.browsable'], uri: auth.url })
    } catch (_) {
      if (current === this.generation) this.notice = '未能打开授权页，请检查连接或回到电脑完成登录。'
    } finally {
      if (current === this.generation) this.busy = false
    }
  }

  /** 回调只交给当前电脑，提交后立即从输入框移除，不写入日志和会话草稿。 */
  private async finish(): Promise<void> {
    const auth = this.auth
    if (!auth || !this.session || !this.callback.trim() || this.busy) return
    const current = this.generation
    const value = this.callback.trim()
    this.callback = ''
    this.busy = true
    this.submitting = true
    this.notice = ''
    try {
      await auth.complete(value)
      if (current === this.generation) {
        this.auth = undefined
        this.waiting = false
        this.completed = true
      }
    } catch (_) {
      if (current === this.generation) this.notice = '登录未完成，请检查回调地址。请求过期时请取消后重新授权。'
    } finally {
      if (current === this.generation) {
        this.busy = false
        this.submitting = false
      }
    }
  }

  build() {
    Column({ space: 8 }) {
      if (this.completed) {
        Text(this.server + ' 已授权').fontColor($r('app.color.green')).fontSize(14)
      } else if (!this.providerThreadId) {
        Text('请回到电脑上的原会话完成 ' + this.server + ' 授权。').fontColor($r('app.color.muted')).fontSize(13)
      } else if (this.waiting) {
        Text('浏览器授权后，复制最终跳转的完整地址并粘贴到这里。即使显示无法访问，仍可复制该地址。')
          .fontColor($r('app.color.muted')).fontSize(13)
        TextInput({ text: this.callback, placeholder: '粘贴回调地址' })
          .type(InputType.Password).showPasswordIcon(false).enableAutoFill(false).maxLength(16384)
          .fontSize(14).backgroundColor($r('app.color.surface'))
          .onChange(value => { this.callback = value })
        Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
          Chip({ label: this.submitting ? '提交中' : '完成授权', active: true, disabled: this.busy || !this.callback.trim(),
            action: () => { this.finish() } })
          Chip({ label: this.busy && !this.submitting ? '正在打开' : '重开授权页', disabled: this.busy, action: () => { this.start() } })
          Chip({ label: '取消', disabled: this.busy, action: () => {
            this.auth?.cancel()
            this.reset()
          } })
        }
      } else {
        Chip({ label: this.busy ? '正在打开' : '授权 ' + this.server, active: true, disabled: this.busy || !this.session,
          action: () => { this.start() } })
      }
      if (this.notice) {
        Text(this.notice).fontSize(13).fontColor($r('app.color.red'))
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
