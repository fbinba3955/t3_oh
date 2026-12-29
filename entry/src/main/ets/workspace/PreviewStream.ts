import { image } from '@kit.ImageKit'
import webSocket from '@ohos.net.webSocket'
import type { Transport } from '../protocol/Transport'

/** 导航记录由主机 Chromium 提供，不能按手机发出的点击次数推算。 */
export interface PageLocation {
  url: string
  canGoBack: boolean
  canGoForward: boolean
  error: string
}

/** 远端网页的原生对话框和下拉菜单不会被画入 JPEG。 */
export interface PageDialog {
  type: string
  message: string
  defaultValue: string
  dialogId?: string
  authChallengeId?: string
}

export interface PageOption {
  label: string
  disabled: boolean
}

export interface PageMenu {
  id: string
  options: PageOption[]
  selectedIndex: number
}

/** 主机 Chromium 的 JPEG 画面流。只管理本面板通过 preview.open 新建的标签。 */
export class PreviewStream {
  private socket?: webSocket.WebSocket
  private tabId = ''
  private stopped = false
  private controlled = false
  private decoding = false
  private pending?: ArrayBuffer
  // Chromium 启动或票据协商失败时，不能一直显示连接中。
  private firstFrameTimer = -1
  // 首次握手和唯一一次重试共用同一标签及 30 秒首帧期限。
  private retryTimer = -1
  private currentFrame?: image.PixelMap
  private unsubscribe?: () => void
  private menuId = ''
  // 首次列表和实时通知可能乱序，只接收当前标签更新的导航信息。
  private revision = -1

  /** 每个预览绑定单一主机和会话。 */
  constructor(private readonly client: Transport, private readonly threadId: string,
    private readonly frame: (pixel: image.PixelMap) => void,
    private readonly viewport: (width: number, height: number) => void,
    private readonly control: (state: string, dialog: PageDialog | null) => void,
    private readonly fail: (reason: string) => void,
    private readonly location: (page: PageLocation) => void,
    private readonly menu: (data: PageMenu | null) => void) {}

  /** 主机对导航失败单独发出 failed 事件，只向界面返回明确的失败类别。 */
  private reportPage(data: any, revision: number, failed = false): void {
    if (this.stopped || data?.threadId !== this.threadId || data.tabId !== this.tabId || revision <= this.revision) return
    const status = failed ? data : data.navStatus
    if (!status?.url || status._tag === 'Idle') return
    this.revision = revision
    let error = ''
    if (failed || status._tag === 'LoadFailed') {
      if (status.code === -102) error = '站点拒绝连接，请检查电脑上的开发服务和端口'
      else if (status.code === -105) error = '电脑无法解析此站点的域名'
      else error = '主机浏览器加载失败，请检查网址或刷新页面'
    }
    this.location({ url: status.url, canGoBack: !!data.canGoBack, canGoForward: !!data.canGoForward, error })
  }

  /** 订阅建立后回读一次，覆盖打开和完成订阅之间发生的跳转。 */
  private watchPage(): void {
    this.unsubscribe = this.client.subscribe('subscribePreviewEvents', {}, event => {
      if (this.stopped || event.threadId !== this.threadId || event.tabId !== this.tabId) return
      if (event.type === 'closed') {
        this.tabId = ''
        this.fail('电脑上的预览标签已关闭')
      } else if (event.type === 'failed') this.reportPage(event, event.revision, true)
      else if (event.snapshot) this.reportPage(event.snapshot, event.revision)
    }, () => {})
    this.client.rpc('preview.list', { threadId: this.threadId }).then(result => {
      if (this.stopped) return
      const page = result.sessions.find((item: { tabId: string }) => item.tabId === this.tabId)
      if (page) this.reportPage(page, result.revision)
    }).catch(() => {})
  }

  /** URL 交由电脑浏览器解析，手机不解析电脑 localhost。 */
  async open(address: string): Promise<void> {
    this.firstFrameTimer = setTimeout(() => {
      if (!this.stopped) this.fail('主机未返回画面，可检查电脑端浏览器后重试')
    }, 30000)
    const page = await this.client.rpc('preview.open', {
      threadId: this.threadId, url: address, runtime: 'server', reveal: false,
      viewport: { _tag: 'freeform', width: 390, height: 670 }
    })
    if (!page?.tabId || page.threadId !== this.threadId) throw new Error('电脑未返回当前会话的浏览器标签')
    this.tabId = page.tabId
    if (this.stopped) {
      this.releaseTab()
      return
    }
    this.reportPage(page, 0)
    if (this.stopped) return
    this.watchPage()
    await this.connectMedia(false)
  }

  /** 主机冷启动 Chromium 可能延迟 WebSocket 升级。只重取媒体票据，不重建标签或重放输入。 */
  private async connectMedia(retry: boolean): Promise<void> {
    const endpoint = await this.client.mediaSocket('/api/preview-stream/ws?threadId=' +
      encodeURIComponent(this.threadId) + '&tabId=' + encodeURIComponent(this.tabId) + '&maxWidth=1170&maxHeight=2010')
    if (this.stopped) return
    const ws = webSocket.createWebSocket()
    this.socket = ws
    const startedAt = Date.now()
    let opened = false
    /** error 和 close 可能连续到达，留出时间让明确的拒绝或迟到的握手成功取消重试。 */
    const failed = (reason: string, code: number, message = ''): void => {
      if (this.stopped || this.socket !== ws) return
      const transient = [0, 200, 408, 502, 503, 504, 1006, 1011, 1012, 1013, 1014, 2302999].includes(code)
      const denied = /\b(400|401|403|404|407|4401|4403|4404|4500|4503)\b|unauthorized|forbidden|certificate|permission|denied|not allowed|rejected/i.test(message)
      const again = !opened && !retry && transient && !denied
      if (again && this.retryTimer !== -1) return
      // 错误原文可能包含媒体票据或地址，诊断只保留数字和受控的阶段信息。
      console.warn('codex-t3预览 阶段=' + (opened ? '已连接' : '握手') + ' 次数=' + (retry ? 2 : 1) +
        ' 错误码=' + code + ' 耗时毫秒=' + (Date.now() - startedAt) + ' 将重试=' + again)
      if (!again) {
        clearTimeout(this.retryTimer)
        this.fail(reason)
        return
      }
      this.retryTimer = setTimeout(() => {
        this.retryTimer = -1
        if (this.stopped || this.socket !== ws || opened) return
        this.socket = undefined
        ws.close().catch(() => {})
        this.connectMedia(true).catch(() => {
          if (!this.stopped) this.fail('无法重新连接预览，请检查主机与授权')
        })
      }, 750)
    }
    ws.on('message', (error, payload) => {
      if (this.stopped || this.socket !== ws) return
      if (error) return this.fail('接收预览画面失败，请重新打开')
      if (!opened) {
        opened = true
        clearTimeout(this.retryTimer)
        this.retryTimer = -1
      }
      // 主机用零字节二进制帧测延迟，HarmonyOS 可能以 undefined 回调。探测帧也必须确认，但不解码。
      if (typeof payload !== 'string' || !payload.length) {
        this.send({ type: 'ack' })
        if (payload instanceof ArrayBuffer && payload.byteLength > 0) {
          this.pending = payload
          if (!this.decoding) this.paint()
        }
        return
      }
      try {
        const event = JSON.parse(payload)
        if (event.type === 'control') {
          this.controlled = event.canOperate && event.controller === 'you'
          this.control(event.canOperate ? event.controller : 'readonly', this.controlled ? event.dialog ?? null : null)
          if (!this.controlled) {
            this.menuId = ''
            this.menu(null)
          }
        } else if (event.type === 'selectMenu' && this.controlled && event.id && Array.isArray(event.options)) {
          this.menuId = event.id
          this.menu(event)
        } else if (event.type === 'selectMenuClosed' && event.id === this.menuId) {
          this.menuId = ''
          this.menu(null)
        } else if (event.type === 'viewport' && event.width > 0 && event.height > 0) {
          this.viewport(event.width, event.height)
        } else if (event.type === 'hostSetup') {
          this.fail(event.need === 'sandbox' ? '请在电脑上配置 Chromium 沙箱后重试' : '请在电脑上安装 Chromium 运行依赖后重试')
        } else if (event.type === 'unavailable') {
          this.fail('浏览器尚未安装或不可用，请检查电脑端预览环境')
        }
      } catch {
        this.fail('主机浏览器返回了无法识别的状态')
      }
    })
    ws.on('close', (error, result) => failed('预览连接已断开，请重新打开',
      Number(result?.code || error?.code || 0), (error?.message || '') + ' ' + (result?.reason || '')))
    ws.on('error', error => failed('预览连接失败，请检查主机与授权', Number(error?.code || 0), error?.message))
    ws.on('open', () => {
      // 关闭发生在异步握手期间时，系统可能尚不允许 close，握手成功后再确认关闭。
      if (this.stopped || this.socket !== ws) {
        ws.close().catch(() => {})
        return
      }
      opened = true
      clearTimeout(this.retryTimer)
      this.retryTimer = -1
      if (retry) console.info('codex-t3预览 阶段=重试握手成功 耗时毫秒=' + (Date.now() - startedAt))
    })
    try {
      if (!await ws.connect(endpoint)) failed('无法启动网页连接', 0)
    } catch (error) {
      const cause = error as { code?: number; message?: string }
      failed('无法启动网页连接', Number(cause?.code || 0), cause?.message)
    }
  }

  /** 手机解码落后时只保留最新一帧，避免为已过时的画面排队。 */
  private async paint(): Promise<void> {
    this.decoding = true
    try {
      while (!this.stopped && this.pending) {
        const source = image.createImageSource(this.pending)
        this.pending = undefined
        try {
          const pixel = await source.createPixelMap()
          if (this.stopped) await pixel.release()
          else {
            clearTimeout(this.firstFrameTimer)
            const previous = this.currentFrame
            this.currentFrame = pixel
            this.frame(pixel)
            // 让前一帧完成绘制，再释放原生像素缓冲区。
            if (previous) setTimeout(() => { previous.release().catch(() => {}) }, 80)
          }
        } finally {
          await source.release()
        }
      }
    } catch {
      if (!this.stopped) this.fail('预览画面解码失败')
    } finally {
      this.decoding = false
    }
  }

  /** 发送流控制和输入，只有主机授予控制权后才能操作页面。 */
  private send(event: { type: string; [key: string]: unknown }): void {
    const ws = this.socket
    if (!ws || this.stopped || this.retryTimer !== -1) return
    if (!this.controlled && event.type !== 'takeControl' && event.type !== 'ack') return
    ws.send(JSON.stringify(event)).catch(() => false).then(sent => {
      if (!sent && !this.stopped && this.socket === ws) this.fail('预览连接已中断')
    })
  }

  /** 获取或释放控制权。 */
  toggle(): void {
    this.send({ type: this.controlled ? 'releaseControl' : 'takeControl' })
  }

  /** 将轻触转换为同一位置的鼠标按下和松开。 */
  tap(x: number, y: number): void {
    this.send({ type: 'mouse', action: 'move', x, y, button: 'none', buttons: 0, clickCount: 0, modifiers: 0 })
    this.send({ type: 'mouse', action: 'down', x, y, button: 'left', buttons: 1, clickCount: 1, modifiers: 0 })
    this.send({ type: 'mouse', action: 'up', x, y, button: 'left', buttons: 0, clickCount: 1, modifiers: 0 })
  }

  /** 浮点坐标均使用电脑端浏览器的 CSS 像素。 */
  scroll(x: number, y: number, deltaX: number, deltaY: number): void {
    this.send({ type: 'wheel', x, y, deltaX, deltaY, modifiers: 0 })
  }

  /** 输入法提交完整文本，避免逐个发送拼音按键。 */
  input(text: string): void {
    this.send({ type: 'text', text })
  }

  /** 保留当前标签及其页面历史，地址由电脑端按官方规则解析。 */
  navigate(address: string): void {
    this.send({ type: 'navigate', url: address })
  }

  /** 选项使用原始索引，禁用项保留占位但不发送。 */
  choose(menu: PageMenu, index: number): void {
    if (this.menuId !== menu.id || !menu.options[index] || menu.options[index].disabled) return
    this.menuId = ''
    this.send({ type: 'selectMenu', id: menu.id, index })
  }

  /** 只应答当前网页的对话框，不在预览中收集站点认证信息。 */
  answer(dialog: PageDialog, accept: boolean, text: string): void {
    if (accept && dialog.type === 'auth') return
    this.send({ type: 'dialog', accept, promptText: dialog.type === 'prompt' ? text : undefined,
      authChallengeId: dialog.authChallengeId })
  }

  /** Enter 按下还要传入回车字符，让表单提交和文本域换行都能生效。 */
  action(key: string): void {
    if (key === 'back') this.send({ type: 'history', delta: -1 })
    else if (key === 'forward') this.send({ type: 'history', delta: 1 })
    else if (key === 'reload') this.send({ type: 'reload' })
    else {
      const keyCode = key === 'Enter' ? 13 : key === 'Tab' ? 9 : 8
      this.send({ type: 'key', action: 'down', key, code: key, keyCode, modifiers: 0,
        text: key === 'Enter' ? '\r' : undefined })
      this.send({ type: 'key', action: 'up', key, code: key, keyCode, modifiers: 0 })
    }
  }

  /** 只关闭已经由当前用户在当前会话打开的具体标签。 */
  private releaseTab(): void {
    if (!this.tabId) return
    const tabId = this.tabId
    this.tabId = ''
    this.client.rpc('preview.close', { threadId: this.threadId, tabId }).catch(() => {})
  }

  /** 忽略迟到的媒体票据或解码结果，并断开独立画面流。 */
  close(): void {
    if (this.stopped) return
    this.stopped = true
    this.unsubscribe?.()
    this.unsubscribe = undefined
    this.controlled = false
    clearTimeout(this.firstFrameTimer)
    clearTimeout(this.retryTimer)
    this.currentFrame?.release().catch(() => {})
    this.currentFrame = undefined
    this.pending = undefined
    this.socket?.close().catch(() => {})
    this.socket = undefined
    this.releaseTab()
  }
}
