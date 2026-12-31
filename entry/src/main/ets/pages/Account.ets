import { Client } from '../model/Client'
import { Host } from '../protocol/Transport'
import { routeLabel } from '../protocol/Routes'

/** 账号只针对 T3 Connect，允许不登录直接与电脑配对。 */
@ComponentV2
export struct Account {
  @Require @Param vm: Client
  @Local expanded: boolean = false
  @Local passwordMode: boolean = false
  @Local email: string = ''
  @Local password: string = ''
  @Local code: string = ''
  @Local prompt: string = ''
  @Local busy: boolean = false
  @Local warning: string = ''

  /** 账号验证与云主机同步分别报告结果。验证码、密码只在当前输入阶段存在。 */
  private async submit(resend: boolean = false): Promise<void> {
    if (this.busy) return
    this.busy = true
    this.warning = ''
    this.vm.cloudError = ''
    try {
      const account = this.vm.account
      const result = resend ? await account.prepare() : this.prompt ? await account.verify(this.code) :
        await account.login(this.email, this.passwordMode ? this.password : '')
      this.prompt = result
      if (!result) {
        this.vm.accountName = this.email.trim()
        this.expanded = false
        this.email = ''
        await this.vm.syncCloud()
      }
    } catch (e) {
      this.warning = (e as Error).message
    } finally {
      this.code = ''
      this.password = ''
      this.busy = false
    }
  }

  /** 切换验证方式时清空当前页的敏感内容。 */
  private reset(): void {
    this.password = ''
    this.code = ''
    this.prompt = ''
    this.warning = ''
  }

  /** 本机退出前确认，避免中断正在使用的云连接。 */
  private leave(): void {
    this.getUIContext().showAlertDialog({
      title: '退出 T3 账号？', message: '本机会移除云连接和通过该账号创建的快速直连，手动扫码或粘贴链接的配对会保留。',
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '退出', fontColor: $r('app.color.red'), action: () => {
        this.busy = true
        this.reset()
        this.vm.signOut().catch(() => {
          this.warning = '退出时未能确认授权已撤销，请检查网络或在官方账号页查看设备。'
        }).finally(() => this.busy = false)
      } }
    })
  }

  /** 登录方式等宽，选中项沿用 Flymby 灰底上的浅色分段。 */
  @Builder
  private mode(password: boolean, icon: Resource, label: string) {
    Row({ space: 5 }) {
      SymbolGlyph(icon).fontSize(15)
        .fontColor([this.passwordMode === password ? $r('app.color.segText') : $r('app.color.muted')])
      Text(label).fontSize(13).fontWeight(this.passwordMode === password ? FontWeight.Bold : FontWeight.Medium)
        .fontColor(this.passwordMode === password ? $r('app.color.segText') : $r('app.color.muted')).maxLines(1)
    }.height(34).layoutWeight(1).justifyContent(FlexAlign.Center)
      .backgroundColor(this.passwordMode === password ? $r('app.color.segActive') : Color.Transparent)
      .borderRadius(17).accessibilityText(label).accessibilitySelected(this.passwordMode === password)
      .onClick(() => { this.reset(); this.passwordMode = password })
  }

  /** 输入框只使用普通底色，玻璃效果保留在外层。 */
  @Styles
  private field() {
    .width('100%').height(46).padding({ left: 14, right: 10 })
    .backgroundColor($r('app.color.tile')).borderRadius(14)
    .border({ width: 0.6, color: $r('app.color.line') })
  }

  /** 邮箱、密钥和验证码均由系统符号指示用途。 */
  @Builder
  private fieldIcon(icon: Resource) {
    SymbolGlyph(icon).fontSize(18).fontColor([$r('app.color.muted')]).margin({ right: 10 })
  }

  /** 分段选择后仅展示需要的字段，避免 Google 用户填写第三方密码。 */
  @Builder
  private credentials() {
    Row({ space: 4 }) {
      this.mode(false, $r('sys.symbol.envelope'), '邮箱验证码')
      this.mode(true, $r('sys.symbol.key_horizontal'), '账号密码')
    }.width('100%').padding(3).backgroundColor($r('app.color.seg')).borderRadius(20).enabled(!this.busy)
    Row() {
      this.fieldIcon($r('sys.symbol.person'))
      TextInput({ text: this.email, placeholder: 'T3 账号邮箱' }).type(InputType.Email)
        .fontSize(15).fontColor($r('app.color.text')).placeholderColor($r('app.color.hint'))
        .layoutWeight(1).height(44).padding(0).backgroundColor(Color.Transparent)
        .enabled(!this.busy).onChange((value: string) => this.email = value)
    }.field()
    if (this.passwordMode) {
      Row() {
        this.fieldIcon($r('sys.symbol.lock'))
        TextInput({ text: this.password, placeholder: 'T3 账号密码' }).type(InputType.Password).enableAutoFill(false)
          .fontSize(15).fontColor($r('app.color.text')).placeholderColor($r('app.color.hint'))
          .layoutWeight(1).height(44).padding(0).backgroundColor(Color.Transparent)
          .enabled(!this.busy).onChange((value: string) => this.password = value)
          .onSubmit(() => { if (this.password && this.email.trim()) this.submit() })
      }.field()
    }
    Row({ space: 6 }) {
      SymbolGlyph(this.passwordMode ? $r('sys.symbol.checkmark_shield') : $r('sys.symbol.info_circle'))
        .fontSize(15).fontColor([$r('app.color.hint')]).margin({ top: 2 })
      Text(this.passwordMode ? '仅输入 T3 密码，勿用 Google 密码。' : '通过 Google 登录的账号可尝试同一邮箱。')
        .fontSize(13).lineHeight(19).fontColor($r('app.color.muted')).layoutWeight(1)
    }.width('100%').alignItems(VerticalAlign.Top).padding({ left: 3, right: 3 })
  }

  /** 保留验证服务返回的提示，动态口令不显示重发入口。 */
  @Builder
  private verification() {
    Text(this.prompt).fontSize(15).fontWeight(FontWeight.Medium).fontColor($r('app.color.text')).width('100%')
    Row() {
      this.fieldIcon($r('sys.symbol.key_horizontal'))
      TextInput({ text: this.code, placeholder: '验证码' }).type(InputType.Number).maxLength(10)
        .enableAutoFill(false).layoutWeight(1).height(44).fontSize(16).padding(0).backgroundColor(Color.Transparent)
        .fontColor($r('app.color.text')).placeholderColor($r('app.color.hint')).onChange((value: string) => this.code = value)
        .onSubmit(() => { if (this.code) this.submit() })
    }.field()
    Row() {
      Row({ space: 5 }) {
        SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(12).fontColor([$r('app.color.muted')])
        Text('返回登录').fontSize(14).fontColor($r('app.color.muted'))
      }.height(34).onClick(() => this.reset())
      Blank()
      if (!this.prompt.includes('动态口令')) {
        Row({ space: 5 }) {
          SymbolGlyph($r('sys.symbol.arrow_clockwise')).fontSize(15).fontColor([$r('app.color.blue')])
          Text('重新发送').fontSize(14).fontColor($r('app.color.blue'))
        }.height(34).onClick(() => this.submit(true))
      }
    }.width('100%').enabled(!this.busy)
  }

  /** 按验证阶段切换提交按钮文字与系统图标。 */
  @Builder
  private loginForm() {
    if (this.prompt) {
      this.verification()
    } else {
      this.credentials()
    }
    Button({ type: ButtonType.Capsule }) {
      Row({ space: 8 }) {
        if (this.busy) {
          LoadingProgress().width(17).height(17).color(Color.White)
        } else {
          SymbolGlyph(this.prompt ? $r('sys.symbol.checkmark_shield') :
            this.passwordMode ? $r('sys.symbol.person') : $r('sys.symbol.envelope'))
            .fontColor([Color.White]).fontSize(17)
        }
        Text(this.busy ? '正在验证…' : this.prompt ? '验证并登录' : this.passwordMode ? '登录' : '发送验证码')
          .fontColor(Color.White).fontWeight(FontWeight.Medium).fontSize(15)
      }
    }.height(44).width('100%').backgroundColor($r('app.color.brand'))
      .enabled(!this.busy && (this.prompt ? !!this.code : !!this.email.trim() && (!this.passwordMode || !!this.password)))
      .onClick(() => this.submit())
  }

  /** 仅在账号实际登录后展示同步、主机列表和退出入口。 */
  @Builder
  private computers() {
    Column() {
      if (this.vm.syncing) {
        Row({ space: 9 }) {
          LoadingProgress().width(17).height(17).color($r('app.color.blue'))
          Text('正在同步云主机…').fontSize(14).fontColor($r('app.color.muted'))
        }.height(42).width('100%')
      } else if (!this.vm.cloudError && !this.vm.cloudHosts.length) {
        Text('请在电脑端启用 T3 Connect，再刷新主机。')
          .fontSize(13).lineHeight(20).fontColor($r('app.color.muted')).width('100%').margin({ top: 4, bottom: 8 })
      }
      ForEach(this.vm.cloudHosts, (host: Host, index: number) => {
        if (index > 0) {
          Divider().strokeWidth(0.6).color($r('app.color.line')).margin({ left: 49 })
        }
        HostRow({ vm: this.vm, host: host })
      }, (host: Host) => host.id + host.url + host.label + String(host.online))
      Row({ space: 12 }) {
        Row({ space: 5 }) {
          SymbolGlyph($r('sys.symbol.arrow_clockwise')).fontSize(15).fontColor([$r('app.color.blue')])
          Text('刷新主机').fontSize(14).fontWeight(FontWeight.Medium).fontColor($r('app.color.blue'))
        }.height(36).padding({ left: 12, right: 12 }).borderRadius(18).backgroundColor($r('app.color.tint'))
          .enabled(!this.vm.syncing).opacity(this.vm.syncing ? 0.5 : 1).onClick(() => this.vm.syncCloud())
        Blank()
        Row({ space: 5 }) {
          SymbolGlyph($r('sys.symbol.arrow_right_and_square')).fontSize(16).fontColor([$r('app.color.muted')])
          Text('退出账号').fontSize(14).fontColor($r('app.color.muted'))
        }.height(36).padding({ right: 4 }).onClick(() => this.leave())
      }.width('100%').margin({ top: 6 })
    }.width('100%')
  }

  /** 账号与直连彼此独立，收起登录表单后仍能直接扫码。 */
  @Builder
  private accountHeader() {
    Row({ space: 10 }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.cloud_fill')).fontSize(24).fontColor([$r('app.color.blue')])
      }.width(42).height(42).borderRadius(14).backgroundColor($r('app.color.tint'))
      Column({ space: 4 }) {
        Text('T3 Connect').fontColor($r('app.color.text')).fontSize(17).fontWeight(FontWeight.Bold)
          .maxLines(1).minFontSize(14).maxFontSize(17)
        Text(this.vm.accountName || '登录后同步云主机').fontSize(13).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis }).fontColor($r('app.color.muted'))
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      if (!this.vm.accountName) {
        Button({ type: ButtonType.Capsule }) {
          Row({ space: 4 }) {
            SymbolGlyph(this.expanded ? $r('sys.symbol.chevron_up') : $r('sys.symbol.person'))
              .fontSize(15).fontWeight(FontWeight.Medium)
              .fontColor([this.expanded ? $r('app.color.muted') : $r('app.color.blue')])
            Text(this.expanded ? '收起' : '登录').fontSize(14).fontWeight(FontWeight.Medium)
              .fontColor(this.expanded ? $r('app.color.muted') : $r('app.color.blue'))
          }
        }.height(36).padding({ left: 13, right: 13 }).enabled(!this.busy)
          .backgroundColor(this.expanded ? $r('app.color.tile') : $r('app.color.tint'))
          .onClick(() => {
            this.expanded = !this.expanded
            this.reset()
          })
      } else {
        Text('云主机 ' + this.vm.cloudHosts.length).fontSize(12).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.muted')).padding({ left: 10, right: 10, top: 6, bottom: 6 })
          .backgroundColor($r('app.color.tile')).borderRadius(16)
      }
    }.width('100%')
  }

  build() {
    Column({ space: 12 }) {
      this.accountHeader()
      if (this.vm.accountName || this.expanded) {
        if (this.vm.accountName) {
          Divider().strokeWidth(0.6).color($r('app.color.line'))
          this.computers()
        } else {
          this.loginForm()
        }
      }
      if (this.warning || this.vm.cloudError) {
        Row({ space: 7 }) {
          SymbolGlyph($r('sys.symbol.exclamationmark_circle')).fontSize(16).fontColor([$r('app.color.red')])
          Text(this.warning || this.vm.cloudError).fontSize(14).lineHeight(20).fontColor($r('app.color.red')).layoutWeight(1)
        }.width('100%').padding({ left: 11, right: 11, top: 9, bottom: 9 })
          .backgroundColor($r('app.color.dangerBg')).borderRadius(12)
      }
    }.width('100%').padding(16).backgroundColor($r('app.color.glassStrong')).borderRadius(22)
      .border({ width: 0.7, color: $r('app.color.line') }).shadow({ radius: 12, color: $r('app.color.shadow'), offsetY: 4 })
  }
}

/** 让云端和本地主机行保持一致，按实际连接路径判断当前设备。 */
@ComponentV2
export struct HostRow {
  @Require @Param vm: Client
  @Require @Param host: Host
  @Event onForget: () => void = () => {}

  /** 主机管理同时标明所有已选电脑正在使用的线路。 */
  @Computed
  get connectedHost(): Client | undefined {
    return this.vm.member(this.host.id)
  }

  /** 同一台电脑可能同时支持云连接与直连，不能只比较主机编号。 */
  private current(): boolean {
    // 云端发现的局域网与尾网地址归属同一条账号记录。
    if (this.host.cloud) return this.connectedHost?.current?.cloud === true
    return this.connectedHost?.isCurrentRoute(this.host) === true
  }

  /** 已连接的当前主机返回会话，其他主机沿用原本的切换动作。 */
  private select(): void {
    if (this.current() && this.connectedHost?.status === 'online') this.vm.overlay = ''
    else this.vm.selectHost(this.host)
  }

  /** 只有云主机提供健康检查，直连设备仅展示已保存地址。 */
  private subtitle(): string {
    if (this.current() && this.connectedHost?.current) {
      const state = this.connectedHost?.status === 'connecting' ? '连接中' : this.connectedHost?.status === 'expired' ? '授权已失效' :
        this.connectedHost?.status === 'online' ? '在线' : '未连接'
      return routeLabel(this.connectedHost?.current) + ' · ' + state + (this.host.cloud ? '' : ' · ' + this.host.url)
    }
    if (!this.host.cloud) return routeLabel(this.host) + ' · ' + this.host.url
    return 'T3 Connect · ' + (this.host.online === undefined ? '状态未知' : this.host.online ? '在线' : '离线')
  }

  build() {
    Row({ space: 8 }) {
      Row({ space: 11 }) {
        Stack() {
          SymbolGlyph(this.host.cloud ? $r('sys.symbol.cloud') : $r('sys.symbol.desktop')).fontSize(21)
            .fontColor([this.current() && this.connectedHost?.status === 'online' ? $r('app.color.green') : $r('app.color.blue')])
        }.width(38).height(38).borderRadius(13)
          .backgroundColor(this.current() && this.connectedHost?.status === 'online' ? $r('app.color.success') : $r('app.color.tint'))
        Column({ space: 4 }) {
          Text(this.host.label).fontSize(15).fontWeight(FontWeight.Bold).fontColor($r('app.color.text'))
            .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.subtitle()).fontSize(12).fontColor($r('app.color.muted'))
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.vm.hostVersion(this.host.id)).fontSize(11).fontColor($r('app.color.muted'))
            .maxLines(3).textOverflow({ overflow: TextOverflow.Ellipsis })
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        if (this.current() && this.connectedHost?.status === 'online') {
          Row({ space: 5 }) {
            Row().width(6).height(6).borderRadius(3).backgroundColor($r('app.color.green'))
            Text(this.vm.members.length > 1 ? '已选' : '当前').fontSize(12).fontColor($r('app.color.green')).fontWeight(FontWeight.Medium)
          }.padding({ left: 9, right: 9, top: 5, bottom: 5 }).backgroundColor($r('app.color.success')).borderRadius(16)
            .border({ width: 0.6, color: $r('app.color.greenLine') })
        } else {
          Text(this.current() ? '重连' : this.host.cloud ? '连接' : '切换').fontSize(13)
            .fontWeight(FontWeight.Medium).fontColor($r('app.color.blue'))
            .padding({ left: 12, right: 12, top: 7, bottom: 7 }).backgroundColor($r('app.color.tint')).borderRadius(16)
        }
      }.layoutWeight(1).padding({ top: 13, bottom: 13 }).onClick(() => this.select())
      if (!this.host.cloud) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.trash')).fontSize(16).fontColor([$r('app.color.muted')])
        }.width(36).height(36).backgroundColor($r('app.color.tile'))
          .accessibilityText('忘记此线路').onClick(() => this.onForget())
      }
    }.width('100%')
  }
}
