import { image } from '@kit.ImageKit'
import { Transport } from '../protocol/Transport'
import { Chip } from '../components/Shared'
import { PageDialog, PageLocation, PageMenu, PageOption, PreviewStream } from './PreviewStream'

/** 使用官方主机浏览器预览电脑上的本地站点，适用于内网和私有网络。 */
@ComponentV2
export struct RemotePreview {
  @Param @Require transport: Transport
  @Param threadId: string = ''
  @Local private address: string = ''
  @Local private input: string = ''
  @Local private error: string = ''
  @Local private control: string = ''
  @Local private connecting: boolean = false
  @Local private back: boolean = false
  @Local private forward: boolean = false
  @Local private editing: boolean = false
  @Local private menu: PageMenu | null = null
  @Local private dialog: PageDialog | null = null
  @Local private reply: string = ''
  // 编辑网址期间暂存主机实际地址，避免重定向打断输入。
  private currentUrl: string = ''
  @Local private frame: image.PixelMap | undefined = undefined
  private stream: PreviewStream | undefined = undefined
  private pageWidth: number = 390
  private pageHeight: number = 670
  private boxWidth: number = 0
  private boxHeight: number = 0
  private pressed: boolean = false
  private lastX: number = 0
  private lastY: number = 0
  private scrolled: boolean = false

  /** 面板关闭时只退出本机打开的预览标签。 */
  aboutToDisappear(): void {
    this.reset()
  }

  /** 切主机或会话时清空原画面与输入。 */
  @Monitor('threadId', 'transport')
  private contextChanged(): void {
    this.reset()
    this.address = ''
    this.error = ''
  }

  /** 释放独立媒体连接，不影响会话 RPC。 */
  private reset(): void {
    this.stream?.close()
    this.stream = undefined
    this.frame = undefined
    this.connecting = false
    this.back = false
    this.forward = false
    this.editing = false
    this.menu = null
    this.dialog = null
    this.reply = ''
    this.currentUrl = ''
    this.control = ''
    this.input = ''
    this.pressed = false
  }

  /** 创建远端浏览器，取消时未完成的异步请求由旧连接自行清理。 */
  private async open(): Promise<void> {
    const address = this.address.trim()
    if (!address || !this.threadId || this.connecting) return
    if (address.length > 2048 || (/^[a-z][\w+.-]*:\/\//i.test(address) && !/^https?:\/\//i.test(address))) {
      this.error = '请输入有效的 HTTP 或 HTTPS 地址'
      return
    }
    if (this.stream) {
      if (this.control === 'you') {
        this.editing = false
        this.error = ''
        this.stream.navigate(address)
      }
      return
    }
    this.reset()
    this.error = ''
    this.connecting = true
    const stream = new PreviewStream(this.transport, this.threadId,
      (pixel: image.PixelMap) => {
        this.frame = pixel
        this.connecting = false
      },
      (w: number, h: number) => {
        this.pageWidth = w
        this.pageHeight = h
      },
      (control: string, dialog: PageDialog | null) => {
        this.control = control
        if (control !== 'you') {
          this.input = ''
          this.pressed = false
          this.editing = false
          if (this.currentUrl) this.address = this.currentUrl
        }
        if (!dialog || this.dialog?.dialogId !== dialog.dialogId || this.dialog?.message !== dialog.message) {
          this.reply = dialog?.defaultValue || ''
        }
        this.dialog = dialog
      },
      (message: string) => {
        this.error = message
        this.reset()
      },
      (page: PageLocation) => {
        this.back = page.canGoBack
        this.forward = page.canGoForward
        if (page.url !== this.currentUrl) this.input = ''
        this.currentUrl = page.url
        if (!this.editing) this.address = page.url
        this.error = page.error
        if (page.error && !this.frame) this.reset()
      },
      (menu: PageMenu | null) => { this.menu = menu })
    this.stream = stream
    try {
      await stream.open(address)
    } catch (e) {
      if (this.stream === stream) {
        this.error = (e as Error).message || '打开失败，请检查电脑端的浏览器预览环境'
        this.reset()
      }
    }
  }

  /** 扣除 ImageFit.Contain 留白，将手势映射到主机视口。 */
  private touch(event: TouchEvent): void {
    if (this.control !== 'you' || this.dialog || this.menu || !event.changedTouches.length) return
    if (event.type === TouchType.Cancel || event.touches.length > 1) {
      this.pressed = false
      return
    }
    const scale = Math.min(this.boxWidth / this.pageWidth, this.boxHeight / this.pageHeight)
    if (!scale) return
    const point = event.changedTouches[0]
    const x = (point.x - (this.boxWidth - this.pageWidth * scale) / 2) / scale
    const y = (point.y - (this.boxHeight - this.pageHeight * scale) / 2) / scale
    if (x < 0 || y < 0 || x >= this.pageWidth || y >= this.pageHeight) {
      this.pressed = false
      return
    }
    if (event.type === TouchType.Down) {
      this.lastX = x
      this.lastY = y
      this.pressed = true
      this.scrolled = false
    } else if (this.pressed && (event.type === TouchType.Move || event.type === TouchType.Up)) {
      // 以屏幕位移判断是否发生拖动，横向滑动表格也不会在松手时误点。
      const dx = this.lastX - x
      const dy = this.lastY - y
      if (!this.scrolled && Math.hypot(dx, dy) * scale < 5) {
        if (event.type === TouchType.Up) {
          this.stream?.tap(x, y)
          this.pressed = false
        }
        return
      }
      this.scrolled = true
      if (dx || dy) this.stream?.scroll(x, y, dx, dy)
      this.lastX = x
      this.lastY = y
      if (event.type === TouchType.Up) this.pressed = false
    }
  }

  /** 明确区分智能体占用、只读和可操作状态。 */
  private label(): string {
    if (this.control === 'you') return '操作中'
    if (this.control === 'agent') return 'AI 操作中'
    if (this.control === 'another-viewer') return '其他设备操作中'
    return '仅查看'
  }

  /** 这些按钮只向当前预览发送操作，不接管手机的系统返回键。 */
  @Builder
  private browserKey(icon: Resource, label: string, action: string, enabled: () => boolean) {
    Button({ type: ButtonType.Circle }) {
      SymbolGlyph(icon).fontSize(16).fontColor([$r('app.color.text')])
    }.width(33).height(33).backgroundColor($r('app.color.tile')).accessibilityText(label)
      .enabled(enabled()).opacity(enabled() ? 1 : 0.36).onClick(() => this.stream?.action(action))
  }

  /** 只在点击发送或提交输入法文字时向主机插入文字，空输入的回车直接发送按键。 */
  private sendText(): void {
    if (this.control !== 'you') return
    if (this.input) this.stream?.input(this.input)
    else this.stream?.action('Enter')
    this.input = ''
  }

  /** Chromium 的原生选择器不出现在画面流里，使用服务端的选项和原索引。 */
  @Builder
  private choices(menu: PageMenu) {
    List() {
      ForEach(menu.options, (option: PageOption, index: number) => {
        ListItem() {
          Row({ space: 6 }) {
            Text(option.label).fontSize(14).layoutWeight(1).fontColor($r('app.color.text'))
              .fontWeight(index === menu.selectedIndex ? FontWeight.Bold : FontWeight.Regular)
            if (index === menu.selectedIndex) {
              SymbolGlyph($r('sys.symbol.checkmark')).fontSize(15).fontColor([$r('app.color.text')])
            }
          }.width('100%').padding(10).opacity(option.disabled ? 0.4 : 1).enabled(!option.disabled)
            .onClick(() => {
              if (menu.id !== this.menu?.id) return
              this.stream?.choose(menu, index)
              this.menu = null
            })
        }
      }, (_option: PageOption, index: number) => menu.id + ':' + index)
    }.width('100%').height(Math.min(146, menu.options.length * 40)).backgroundColor($r('app.color.panel'))
      .borderRadius(14).clip(true)
    Chip({ label: '取消选择', action: () => this.menu = null })
  }

  /** 提示来自访问的网站。只有当前控制者点击按钮后才向网页发送回答。 */
  @Builder
  private prompt(dialog: PageDialog) {
    Column({ space: 8 }) {
      Text('网页提示').fontColor($r('app.color.muted')).fontSize(12).width('100%')
      Text(dialog.type === 'auth' ? '此网页需要浏览器身份验证，请在电脑端处理。' : dialog.message)
        .fontColor($r('app.color.text')).fontSize(14).maxLines(4).width('100%').textOverflow({ overflow: TextOverflow.Ellipsis })
      if (dialog.type === 'prompt') {
        TextInput({ text: this.reply, placeholder: '回复网页' }).height(36).fontSize(14).enableAutoFill(false)
          .onChange((value: string) => this.reply = value)
      }
      Row({ space: 8 }) {
        Chip({ label: '取消', action: () => this.stream?.answer(dialog, false, '') })
        if (dialog.type !== 'auth') {
          Chip({ label: '确定', active: true, action: () => this.stream?.answer(dialog, true, this.reply) })
        }
      }
    }.width('100%').padding(12).backgroundColor($r('app.color.panel')).borderRadius(14)
  }

  /** 获取控制权后显示操作栏，所有输入指向主机当前聚焦的元素。 */
  @Builder
  private controls() {
    Row({ space: 6 }) {
      Text(this.label()).fontSize(12).fontColor($r('app.color.muted')).layoutWeight(1).maxLines(1)
      if (this.control === 'you') {
        this.browserKey($r('sys.symbol.chevron_left'), '后退', 'back', () => this.back)
        this.browserKey($r('sys.symbol.chevron_right'), '前进', 'forward', () => this.forward)
        this.browserKey($r('sys.symbol.arrow_clockwise'), '刷新', 'reload', () => true)
      }
      if (this.control && this.control !== 'readonly') {
        Chip({ label: this.control === 'you' ? '释放' : '接管', active: this.control !== 'you',
          action: () => this.stream?.toggle() })
      }
    }.width('100%')
    if (this.control === 'you' && this.dialog) {
      this.prompt(this.dialog)
    } else if (this.control === 'you' && this.menu) {
      this.choices(this.menu)
    } else if (this.control === 'you') {
      Row({ space: 4 }) {
        TextInput({ text: this.input, placeholder: '输入文字' }).layoutWeight(1).height(36).fontSize(13)
          .maxLength(10000).enableAutoFill(false).backgroundColor($r('app.color.panel')).fontColor($r('app.color.text'))
          .onChange((value: string) => { this.input = value }).onSubmit(() => this.sendText())
        Chip({ label: '发送', disabled: !this.input.length, action: () => this.sendText() })
        this.browserKey($r('sys.symbol.delete_left'), '退格', 'Backspace', () => true)
        this.browserKey($r('sys.symbol.arrow_right_to_line'), '切换焦点', 'Tab', () => true)
        this.browserKey($r('sys.symbol.arrowshape_turn_up_left'), '回车', 'Enter', () => true)
      }.width('100%')
    }
  }

  /** 页面使用原生图片渲染，网页脚本和开发站点均运行在主机。 */
  build() {
    Column({ space: 8 }) {
      if (this.threadId) {
        Row({ space: 6 }) {
          TextInput({ text: this.address, placeholder: 'localhost:5173' }).height(38).fontSize(14)
            .type(InputType.URL).enableAutoFill(false).maxLength(2048)
            .layoutWeight(1).backgroundColor($r('app.color.panel')).fontColor($r('app.color.text'))
            .enabled(!this.connecting && (!this.frame || this.control === 'you'))
            .onChange((value: string) => {
              this.address = value
              this.editing = !!this.frame && value !== this.currentUrl
            })
            .onSubmit(() => { this.open() })
          if (this.frame || this.connecting) {
            if (this.editing && this.control === 'you') {
              Chip({ label: '前往', active: true, disabled: !this.address.trim(), action: () => { this.open() } })
            }
            Chip({ label: '关闭', action: () => this.reset() })
          } else {
            Chip({ label: '打开', active: true, disabled: !this.address.trim(), action: () => { this.open() } })
          }
        }.width('100%')
        if (this.frame) {
          if (this.error) {
            Text(this.error).fontSize(13).fontColor($r('app.color.orange')).width('100%')
          }
          Image(this.frame).width('100%').layoutWeight(1).borderRadius(12).backgroundColor($r('app.color.panel'))
            .objectFit(ImageFit.Contain).onTouch((event: TouchEvent) => this.touch(event))
            .onAreaChange((old: Area, area: Area) => {
              this.boxWidth = Number(area.width)
              this.boxHeight = Number(area.height)
            })
          this.controls()
        } else if (this.connecting && this.dialog && this.control === 'you') {
          this.prompt(this.dialog)
        } else if (this.connecting) {
          LoadingProgress().width(30).height(30)
          Text('正在连接电脑上的浏览器…').fontSize(13).fontColor($r('app.color.muted'))
        } else {
          Text(this.error || '在电脑端浏览器打开网址。可直接使用开发站点的 localhost 地址。')
            .fontSize(13).fontColor($r('app.color.muted')).lineHeight(21).padding(16)
            .width('100%').backgroundColor($r('app.color.panel')).borderRadius(16)
        }
      } else {
        Text('请先打开会话').fontSize(14).fontColor($r('app.color.muted'))
      }
    }.width('100%')
  }
}
