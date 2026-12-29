import { Account, HostRow } from './Account'
import { common } from '@kit.AbilityKit'
import { pasteboard } from '@kit.BasicServicesKit'
import { scanBarcode, scanCore } from '@kit.ScanKit'
import { Client } from '../model/Client'
import { Host } from '../protocol/Transport'
import { IconBtn, ScrollTitlePage } from '../components/Shared'

/** 主机配对和切换。扫码由系统处理，客户端不直接持有相机权限。 */
@ComponentV2
export struct Pair {
  @Param @Require vm: Client
  @Local editing: boolean = false

  /** 两栏各保留至少 330 vp，分屏时与手机保持同一阅读顺序。 */
  @Computed
  get wide(): boolean {
    return this.vm.width >= 720
  }

  /** 只在用户点击系统粘贴按钮后读取链接。 */
  private async paste(): Promise<void> {
    this.editing = true
    try {
      const data = await pasteboard.getSystemPasteboard().getData()
      const value = data.getPrimaryText()
      if (value) this.vm.link = value.trim()
      else this.vm.error = '剪贴板里没有配对链接'
    } catch {
      this.vm.error = '请在输入框中手动粘贴配对链接'
    }
  }

  /** 扫描电脑端分享的二维码，取消操作时保留原输入。 */
  private async scan(): Promise<void> {
    try {
      const result = await scanBarcode.startScanForResult(this.getUIContext().getHostContext() as common.UIAbilityContext,
        { scanTypes: [scanCore.ScanType.QR_CODE], enableMultiMode: false, enableAlbum: true })
      this.vm.link = result.originalValue.trim()
      this.editing = true
    } catch (error) {
      if (Number(error.code) !== 1000500002) this.vm.error = '扫码不可用，可切换为粘贴配对链接'
    }
  }

  /** 忘记设备需要额外确认。 */
  private forget(host: Host): void {
    this.getUIContext().showAlertDialog({
      title: '忘记这条线路？', message: host.label + ' · ' + host.url + ' 需要重新配对，其他线路和电脑端数据不受影响。',
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '忘记', fontColor: $r('app.color.red'), action: () => {
        this.vm.remove(host).catch(() => this.vm.error = '无法移除本机凭据')
      } }
    })
  }

  /** 标题和协议版本在窄屏上保持单行。 */
  @Builder
  private heading() {
    Row({ space: 12 }) {
      if (this.vm.current) {
        IconBtn({ icon: $r('sys.symbol.chevron_left'), label: '返回', listTitle: true, action: () => {
          this.vm.overlay = ''
          this.vm.link = ''
        } })
      } else {
        Image($r('app.media.t3_icon')).width(38).height(38).borderRadius(12)
      }
      Text('连接电脑主机').fontSize(this.wide ? 25 : 22).fontWeight(FontWeight.Bold).fontColor($r('app.color.text'))
        .layoutWeight(1).maxLines(1).minFontSize(17).maxFontSize(this.wide ? 25 : 22)
      Text('协议 v2').fontSize(12).fontWeight(FontWeight.Medium).fontColor($r('app.color.muted'))
        .padding({ left: 10, right: 10, top: 5, bottom: 5 }).backgroundColor(Color.Transparent)
        .border({ width: 0.6, color: $r('app.color.line') }).borderRadius(16)
    }.width('100%').constraintSize({ maxWidth: this.wide ? 926 : 500 })
      .padding({ left: 18, right: 18, top: this.wide ? 40 : 16, bottom: this.wide ? 5 : 2 })
  }

  /** 取景框四个圆角复用同一组线条，中心保留扫码图标。 */
  @Builder
  private corner(angle: number) {
    Row().width(23).height(23)
      .border({ width: { top: 2.6, left: 2.6 }, color: $r('app.color.blue'), radius: { topLeft: 13 } })
      .rotate({ angle: angle })
  }

  /** 二维码仅为扫描入口示意，使用系统符号，不生成任何可兑换的二维码。 */
  @Builder
  private scanner() {
    Stack() {
      Row().width(126).height(126).borderRadius(34)
        .linearGradient({ angle: 150, colors: [[$r('app.color.tint'), 0], [$r('app.color.infoBg'), 1]] })
      Row().width(110).height(110).borderRadius(27).backgroundColor($r('app.color.panel'))
        .border({ width: 0.8, style: BorderStyle.Dashed, color: $r('app.color.blueLine') })
      SymbolGlyph($r('sys.symbol.qrcode')).fontSize(70).fontColor([$r('app.color.text')]).opacity(0.88)
      Column() {
        Row() {
          this.corner(0)
          Blank()
          this.corner(90)
        }.width('100%')
        Blank()
        Row() {
          this.corner(270)
          Blank()
          this.corner(180)
        }.width('100%')
      }.width(95).height(95)
      Row().width(114).height(2.4).borderRadius(2)
        .linearGradient({ angle: 90, colors: [[Color.Transparent, 0], [$r('app.color.blue'), 0.16],
          [$r('app.color.info'), 0.84], [Color.Transparent, 1]] })
        .shadow({ radius: 6, color: $r('app.color.blueLine') })
    }.width(126).height(126).accessibilityText('扫描电脑端 T3 Code 二维码').onClick(() => this.scan())
  }

  /** 使用系统粘贴按钮，避免页面启动时请求剪贴板权限。 */
  @Builder
  private scanActions() {
    Row({ space: 10 }) {
      Button({ type: ButtonType.Capsule }) {
        Row({ space: 7 }) {
          SymbolGlyph($r('sys.symbol.line_viewfinder')).fontSize(19).fontColor([Color.White])
          Text('扫码配对').fontSize(15).fontWeight(FontWeight.Medium).fontColor(Color.White)
        }
      }.height(44).layoutWeight(1).backgroundColor($r('app.color.brand'))
        .onClick(() => this.scan())
      PasteButton({ text: PasteDescription.PASTE, icon: PasteIconStyle.LINES, buttonType: ButtonType.Capsule })
        .width('48%').height(44).fontSize(15).iconColor($r('app.color.text')).fontColor($r('app.color.text'))
        .backgroundColor($r('app.color.surface'))
        .onClick((_e: ClickEvent, result: PasteButtonOnClickResult) => {
          if (result === PasteButtonOnClickResult.SUCCESS) this.paste()
          else this.editing = true
        })
    }.width('100%').margin({ top: 3 })
  }

  /** 配对信息始终按密码输入框展示，扫码和粘贴后仍由用户确认连接。 */
  @Builder
  private linkEntry() {
    if (this.editing || this.vm.link) {
      Row({ space: 9 }) {
        SymbolGlyph($r('sys.symbol.link')).fontSize(19).fontColor([$r('app.color.muted')])
        TextInput({ text: this.vm.link, placeholder: '输入完整配对链接' }).type(InputType.Password)
          .layoutWeight(1).height(44).padding(0).fontSize(14).enableAutoFill(false).backgroundColor(Color.Transparent)
          .placeholderColor($r('app.color.hint')).fontColor($r('app.color.text')).onChange((value: string) => this.vm.link = value)
          .onSubmit(() => this.vm.pair())
      }.width('100%').height(46).padding({ left: 14, right: 10 }).backgroundColor($r('app.color.tile'))
        .border({ width: 0.6, color: $r('app.color.line') }).borderRadius(14)
      Button({ type: ButtonType.Capsule }) {
        Row({ space: 7 }) {
          if (this.vm.pairing) {
            LoadingProgress().width(17).height(17).color(Color.White)
          } else {
            SymbolGlyph($r('sys.symbol.desktop')).fontSize(18).fontColor([Color.White])
          }
          Text(this.vm.pairing ? '正在配对…' : '连接主机').fontSize(15).fontWeight(FontWeight.Medium).fontColor(Color.White)
        }
      }.width('100%').height(44)
        .backgroundColor($r('app.color.brand')).enabled(!this.vm.pairing && this.vm.link.trim().length > 0)
        .onClick(() => this.vm.pair())
    } else {
      Row({ space: 6 }) {
        SymbolGlyph($r('sys.symbol.link')).fontSize(16).fontColor([$r('app.color.muted')])
        Text('手动输入配对链接').fontSize(14).fontColor($r('app.color.muted'))
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(12).fontColor([$r('app.color.hint')])
      }.height(38).padding({ left: 8, right: 8 }).onClick(() => this.editing = true)
    }
  }

  /** 压缩窄屏引导文字的宽度，扫描入口和配对操作保持在一个分组。 */
  @Builder
  private directPairing() {
    Column({ space: 10 }) {
      this.scanner()
      Column({ space: 6 }) {
        Text('扫描电脑端 T3 Code 二维码').fontColor($r('app.color.text')).fontSize(17)
          .fontWeight(FontWeight.Bold).textAlign(TextAlign.Center).maxLines(1).minFontSize(14).maxFontSize(17)
        Text('在「设置 → 共享与访问」创建配对链接\n通过局域网或 Tailscale 直连')
          .fontColor($r('app.color.muted')).fontSize(13).lineHeight(20).textAlign(TextAlign.Center)
      }.width('100%')
      this.scanActions()
      this.linkEntry()
    }.width('100%').padding({ top: this.wide ? 24 : 18, bottom: this.editing || this.vm.link ? 16 : 9,
      left: this.wide ? 20 : 16, right: this.wide ? 20 : 16 })
      .backgroundColor($r('app.color.glassStrong')).borderRadius(22)
      .border({ width: 0.7, color: $r('app.color.line') }).shadow({ radius: 12, color: $r('app.color.shadow'), offsetY: 4 })
  }

  /** 宽屏空列表放宽图标与文案间距，手机上保持紧凑单行。 */
  @Builder
  private emptyHosts() {
    Flex({ direction: this.wide ? FlexDirection.Column : FlexDirection.Row, alignItems: ItemAlign.Center }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.desktop')).fontSize(this.wide ? 26 : 22).fontColor([$r('app.color.muted')])
      }.width(this.wide ? 52 : 38).height(this.wide ? 52 : 38).borderRadius(this.wide ? 17 : 12)
        .backgroundColor($r('app.color.tile')).margin({ bottom: this.wide ? 12 : 0, right: this.wide ? 0 : 12 })
      Column({ space: 5 }) {
        Text('暂无已配对的电脑').fontSize(15).fontWeight(FontWeight.Medium).fontColor($r('app.color.text'))
        Text('配对后可在这里切换主机').fontSize(13).fontColor($r('app.color.muted'))
      }.alignItems(this.wide ? HorizontalAlign.Center : HorizontalAlign.Start)
    }.width('100%').padding({ top: this.wide ? 28 : 17, bottom: this.wide ? 28 : 17 })
  }

  /** 仅展示本机保存过的直连记录。空列表不展示虚拟的网络状态。 */
  @Builder
  private savedHosts() {
    Column({ space: 10 }) {
      Row({ space: 7 }) {
        Text('已保存直连线路').fontSize(14).fontWeight(FontWeight.Medium).fontColor($r('app.color.muted'))
        Text(String(this.vm.hosts.length)).fontSize(12).fontWeight(FontWeight.Medium).fontColor($r('app.color.muted'))
          .padding({ left: 7, right: 7, top: 2, bottom: 2 }).backgroundColor($r('app.color.tile')).borderRadius(12)
        Blank()
        if (this.vm.hosts.length) {
          SymbolGlyph($r('sys.symbol.arrow_clockwise')).fontSize(13).fontColor([$r('app.color.hint')])
          Text('自动重连').fontSize(12).fontColor($r('app.color.hint'))
        }
      }.width('100%').padding({ left: 6, right: 6 })
      Column() {
        if (!this.vm.hosts.length) {
          this.emptyHosts()
        }
        ForEach(this.vm.hosts, (host: Host, index: number) => {
          if (index > 0) {
            Divider().strokeWidth(0.6).color($r('app.color.line')).margin({ left: 49 })
          }
          HostRow({ vm: this.vm, host: host, onForget: () => this.forget(host) })
        }, (host: Host) => host.id + host.url + host.label)
      }.width('100%').padding({ left: 14, right: 14 }).backgroundColor($r('app.color.panel'))
        .borderRadius(20).border({ width: 0.6, color: $r('app.color.line') })
    }.width('100%').margin({ top: 3 })
  }

  /** 登录表单和配对操作共用滚动区，保留键盘弹出后的可用高度。 */
  @Builder
  private hostBody() {
    Column({ space: this.wide ? 18 : 14 }) {
      // 账号表单在横竖屏下复用同一节点，调整列数时保留已输入的验证信息。
      GridRow({ columns: this.wide ? 2 : 1, gutter: this.wide ? 18 : 14 }) {
        GridCol() {
          Column({ space: 16 }) {
            Account({ vm: this.vm })
            if (this.wide) {
              this.savedHosts()
            }
          }.width('100%')
        }
        GridCol() { this.directPairing() }
      }.width('100%').alignItems(ItemAlign.Start)
      if (!this.wide) {
        this.savedHosts()
      }
    }.width('100%').constraintSize({ maxWidth: this.wide ? 926 : 500 })
      .padding({ left: 16, right: 16, bottom: 36 })
  }

  /** 标题固定后，返回按钮始终可以直接操作。 */
  build() {
    ScrollTitlePage({ header: (): void => this.heading(), content: (): void => this.hostBody(), gap: this.wide ? 18 : 14 })
  }
}
