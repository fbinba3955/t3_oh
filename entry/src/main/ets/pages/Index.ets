import { GlassPanel, IconBtn, supportsImmersiveControls } from '../components/Shared'
import { Threads } from '../components/Threads'
import { ProjectPicker, ModelPicker, HostSelector, quickHostMenu } from '../components/Pickers'
import { FilePicker } from '../workspace/FilePicker'
import { Workspace } from '../workspace/Workspace'
import { Tasks } from '../tasks/Tasks'
import { Settings } from './Settings'
import { Usage } from './Usage'
import { Chat } from './Chat'
import { QueueEditor } from '../components/QueueEditor'
import { common } from '@kit.AbilityKit'
import { commonEventManager } from '@kit.BasicServicesKit'
import { EntryRoute } from '../model/EntryRoute'
import { privacyState, PrivacyState, requestConsent } from '../model/Privacy'
import { FrameCallback, KeyboardAvoidMode, SymbolGlyphModifier, window } from '@kit.ArkUI'
import { HdsTabs, hdsMaterial } from '@kit.UIDesignKit'
import deviceInfo from '@ohos.deviceInfo'
import { Client } from '../model/Client'
import { routeLabel } from '../protocol/Routes'
import { Thread } from '../model/Types'
import { Pair } from './Pair'

// 首尾选中背景与胶囊内沿的距离，左右和上下始终使用同一数值。
const DOCK_INSET: number = 4
// HDS 固定为图标栏两侧各留 12 vp，移动选中背景时仍按系统图标中心定位。
const HDS_SIDE_INSET: number = 12

/** 在页面切换后的首帧启动选中动画，避免同时给新页面做位移动画。 */
class NavigationFrame extends FrameCallback {
  private readonly move: () => void

  /** 保留下一帧的选中更新。 */
  constructor(move: () => void) {
    super()
    this.move = move
  }

  /** 在布局完成后开始移动，不参与页面本身的切换。 */
  onIdle(_remaining: number): void {
    this.move()
  }
}

@Entry
@ComponentV2
struct Index {
  @Local vm: Client = new Client()
  @Local private privacy: PrivacyState = PrivacyState.Checking
  @Local private requestingConsent: boolean = false
  // 系统事件、回前台和首次查询共用一个启动标志，在异步读取凭据之前置位。
  private initialized: boolean = false
  private privacySubscriber?: commonEventManager.CommonEventSubscriber
  // 安装后应用市场异步登记声明。仅启动阶段短暂重查，超时后用户可手动重试。
  private privacyTimer: number = -1
  private privacyRetries: number = 0
  private pageContext?: common.UIAbilityContext
  // 页面的实际选中立即生效，仅高亮背景和前景色在下一帧过渡。
  @Local private highlightedTab: number = 0
  // 仅手机列表向上滚动时隐藏常驻底栏，聊天详情与弹层由各自的显示条件控制。
  @Local private browsing: boolean = false
  // API 21 没有悬浮 HDS 栏，保留原有的动画与入口。
  private readonly nativeDock: boolean = deviceInfo.sdkApiVersion >= 26 &&
    canIUse('SystemCapability.UIDesign.HDSComponent.Core') && supportsImmersiveControls()
  // 当前工作区优先处理预览、文件夹等内部返回操作，面板销毁后解除关联。
  private workspaceBack?: () => boolean
  // 各栏分别避让手势区。聊天栏只抬高输入框，消息仍可滚动到窗口底边。
  @Local private bottomInset: number = 0
  // 列表延伸到状态栏下方，按钮和文本仍在安全区内。
  @Local private topInset: number = 0
  private mainWindow?: window.Window

  /** 旋转屏幕、切换导航方式或收放键盘后，重新计算底边。 */
  private onAvoidAreaChange = (change: window.AvoidAreaOptions): void => {
    if (change.type === window.AvoidAreaType.TYPE_SYSTEM || change.type === window.AvoidAreaType.TYPE_CUTOUT ||
      change.type === window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR || change.type === window.AvoidAreaType.TYPE_KEYBOARD) {
      this.updateInsets()
    }
  }

  /** 三键导航和挖孔区完整避让。手势区只保留指示条所需的空隙，键盘由 RESIZE 处理。 */
  private updateInsets(): void {
    const win = this.mainWindow
    if (!win) return
    try {
      const ui = this.getUIContext()
      const system = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM)
      const cutout = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_CUTOUT)
      this.topInset = ui.px2vp(Math.max(system.topRect.height, cutout.topRect.height))
      const gesture = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR).bottomRect.height
      const keyboard = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_KEYBOARD).bottomRect.height
      // 给指示条预留半个手势区和 4 vp 间隙，扣除页签、输入框已有的 12 vp。
      const gestureGap = ui.px2vp(gesture) / 2 + 4
      this.bottomInset = keyboard > 0 ? 0 :
        Math.max(ui.px2vp(Math.max(system.bottomRect.height, cutout.bottomRect.height)), gestureGap - 12)
    } catch {
      console.warn('codex-t3窗口 读取底部避让区域失败')
    }
  }

  /** 只扩展背景绘制范围，控件仍在系统安全区内排版，键盘继续压缩可用高度。 */
  @Styles
  private edgeBackground() {
    .expandSafeArea([SafeAreaType.SYSTEM, SafeAreaType.CUTOUT])
  }

  /** 页面独占连接调度，断点切换不销毁。 */
  aboutToAppear(): void {
    // 软键盘展开时缩短列表，保留会话标题、编辑框和发送工具栏。
    this.getUIContext().setKeyboardAvoidMode(KeyboardAvoidMode.RESIZE)
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext
    try {
      this.mainWindow = context.windowStage.getMainWindowSync()
      this.mainWindow.on('avoidAreaChange', this.onAvoidAreaChange)
      this.updateInsets()
    } catch {
      console.warn('codex-t3窗口 注册底部避让监听失败')
    }
    this.pageContext = context
    EntryRoute.checkPrivacy = () => this.checkPrivacy()
    this.watchPrivacy(context)
    this.checkPrivacy()
  }

  /** 只把本实例的签署广播当作重新查询的信号，广播本身不能代替签署记录。 */
  private watchPrivacy(context: common.UIAbilityContext): void {
    try {
      const subscriber = commonEventManager.createSubscriberSync({ events: ['usual.event.PRIVACY_STATE_CHANGED'] })
      this.privacySubscriber = subscriber
      commonEventManager.subscribeToEvent(subscriber, data => {
        if (subscriber !== this.privacySubscriber) return
        const index = data.parameters?.['appIndex'] as number | undefined
        if (index !== undefined && Number(index) !== context.applicationInfo.appIndex) return
        this.checkPrivacy()
      }).then(() => {
        // 订阅建立期间用户可能刚刚完成签署。
        if (subscriber === this.privacySubscriber && !this.initialized) this.checkPrivacy()
      }).catch(() => console.warn('codex-t3隐私 订阅签署事件失败'))
    } catch {
      console.warn('codex-t3隐私 创建签署事件订阅失败')
    }
  }

  /** 运行期间发现需要重签时，先停止旧连接、网络监听和后台任务，再等待新的签署结果。 */
  private checkPrivacy(): boolean {
    const context = this.pageContext
    if (!context) return false
    const state = privacyState()
    if (state === PrivacyState.Unavailable && this.privacy === PrivacyState.Checking && this.privacyRetries < 4) {
      if (this.privacyTimer < 0) {
        this.privacyTimer = setTimeout(() => {
          this.privacyTimer = -1
          this.privacyRetries++
          this.checkPrivacy()
        }, 400 * (this.privacyRetries + 1))
      }
      return false
    }
    clearTimeout(this.privacyTimer)
    this.privacyTimer = -1
    if (state !== this.privacy) console.info('codex-t3隐私 签署检查=' + state)
    this.privacy = state
    if (state !== PrivacyState.Agreed && state !== PrivacyState.LocalDebug) {
      if (this.initialized) {
        const width = this.vm.width
        const visible = this.vm.foreground
        this.initialized = false
        this.vm.dispose()
        this.vm = new Client()
        this.vm.width = width
        this.vm.foreground = visible
      }
      return false
    }
    if (this.initialized) return true
    if (!this.vm.foreground) return false
    this.initialized = true
    const client = this.vm
    client.init(context).catch((err: Error) => {
      if (!this.initialized || this.vm !== client) return
      client.ready = true
      client.error = err.message
    })
    return true
  }

  /** 系统首次弹窗之外，仅在用户点按时再请求系统展示或重新查询。 */
  private async retryPrivacy(): Promise<void> {
    if (this.requestingConsent || !this.pageContext || this.checkPrivacy()) return
    if (this.privacy === PrivacyState.Unavailable) return
    this.requestingConsent = true
    try {
      await requestConsent(this.pageContext)
    } catch {
      console.warn('codex-t3隐私 请求系统签署未完成')
    } finally {
      this.requestingConsent = false
      this.checkPrivacy()
    }
  }

  /** 应用退出释放订阅。 */
  aboutToDisappear(): void {
    clearTimeout(this.privacyTimer)
    this.privacyTimer = -1
    this.pageContext = undefined
    EntryRoute.checkPrivacy = undefined
    if (this.privacySubscriber) {
      try { commonEventManager.unsubscribe(this.privacySubscriber) } catch {}
      this.privacySubscriber = undefined
    }
    try {
      this.mainWindow?.off('avoidAreaChange', this.onAvoidAreaChange)
    } catch {
      console.warn('codex-t3窗口 移除底部避让监听失败')
    }
    if (this.initialized) this.vm.dispose()
    this.initialized = false
  }

  /** 通知只提醒未在当前窗口查看的任务。 */
  onPageShow(): void {
    this.vm.foreground = true
    if (this.checkPrivacy()) this.vm.setForeground(true)
  }

  /** 应用转后台时落盘。 */
  onPageHide(): void {
    if (!this.initialized) {
      this.vm.foreground = false
      return
    }
    this.vm.setForeground(false)
    this.vm.cache.flush()
    this.vm.store.flush()
  }

  /** 确认时列出具体电脑及授权地址，返回或点空白处不会创建任何凭据。 */
  @Monitor('vm.pairOffer')
  private showDirectOffer(): void {
    const peer = this.vm.members.find(p => p.instanceKey === this.vm.pairOffer)
    if (!peer) return
    const routes = this.vm.offerRoutes
    const labels = routes.map(h => routeLabel(h) + ' · ' + h.url).join('\n')
    const answer = (accept: boolean): void => {
      if (this.vm.pairOffer === peer.instanceKey && this.vm.offerRoutes === routes) {
        peer.confirmDirect(accept).catch(() => this.vm.routeTip = '快速直连配对失败，请重新选择线路')
      }
    }
    this.getUIContext().showAlertDialog({
      title: '启用快速直连？',
      message: peer.displayName + '\n' + labels + '\n\n为可用地址分别添加本机授权。下次启动优先直连，电脑可在「共享与访问」撤销授权。',
      primaryButton: { value: '暂不启用', action: () => answer(false) },
      secondaryButton: { value: '授权并启用', action: () => answer(true) },
      cancel: () => answer(false)
    })
  }

  /** 手动刷新关闭菜单后仍给出结果，自动切网不打断阅读。 */
  @Monitor('vm.routeTip')
  private showRouteTip(): void {
    if (this.vm.routeTip) this.getUIContext().getPromptAction().showToast({ message: this.vm.routeTip })
  }

  /** 按视觉层级处理系统返回，不结束主机任务。 */
  onBackPress(): boolean {
    if (this.vm.error) this.vm.error = ''
    else if (this.vm.queueEdit) {
      if (!this.vm.queueEdit.saving && this.vm.queueEdit.text === this.vm.queueEdit.item.text) this.vm.queueEdit = null
      else if (!this.vm.queueEdit.saving) this.getUIContext().getPromptAction().showToast({ message: '请保存或取消本次修改' })
    } else if (this.vm.overlay) {
      this.vm.overlay = ''
      this.vm.link = ''
    } else if (this.vm.target.workspace) {
      if (!this.workspaceBack?.()) this.vm.target.workspace = false
    } else if (this.vm.tab) this.vm.tab = this.activeNav === 2 && this.vm.tab !== 2 ? 2 : 0
    else if (this.vm.width >= 600 && this.vm.width < 840 && !this.showList) this.vm.collapsed = false
    else if (this.vm.target.chat) this.vm.target.leave()
    else return false
    return true
  }

  /** 跨断点沿用已打开的工作区，呈现方式根据实际窗口宽度变化。 */
  private resize(value: number): void {
    if ((this.vm.width < 600) !== (value < 600)) this.browsing = false
    this.vm.width = value
  }

  /** 切换主机由列表同步显隐，异步补齐同一主机的名称时不单独弹出底栏。 */
  @Monitor('vm.target.chat', 'vm.tab')
  private restoreDock(): void {
    if (this.vm.width < 600) this.browsing = false
  }

  /** 离开临时面板时，下次新建仍优先使用最近打开会话的主机。 */
  @Monitor('vm.overlay', 'vm.tab')
  private resetPanelHost(): void {
    this.vm.panelHost = ''
  }

  /** 角标只统计在线电脑已确认的待处理会话。 */
  @Computed
  get waitingCount(): number {
    return this.vm.members.reduce((sum: number, peer: Client) => sum +
      (peer.status === 'online' && peer.shellLive ? peer.shell.threads.filter(t => !t.archived && t.status === 'waiting').length : 0), 0)
  }

  /** 仅从设置可达的页面归属设置，系统返回时也回到设置。 */
  @Computed
  get activeNav(): number {
    if ((this.vm.tab === 1 && !this.vm.showTasks) || (this.vm.tab === 3 && !this.vm.showUsage)) return 2
    return this.vm.tab
  }

  /** 根据当前可见入口确定位置，页面编号不等同于底栏顺序。 */
  @Computed
  get navOrder(): number[] {
    const items = [0]
    if (this.vm.showUsage) items.push(3)
    if (this.vm.showTasks) items.push(1)
    items.push(2)
    return items
  }

  /** 普通胶囊扣除两侧各 0.7 vp 的边框、等宽内边距和页签间隙。 */
  @Computed
  get slotWidth(): number {
    const count = this.navOrder.length
    return (this.navigationWidth - 1.4 - DOCK_INSET * 2 - 3 * (count - 1)) / count
  }

  /** 快速连续点击只向最后选中的页签移动，系统返回与设置跳转使用同一动画。 */
  @Monitor('activeNav')
  private moveSelection(): void {
    const target = this.activeNav
    const ui = this.getUIContext()
    ui.postFrameCallback(new NavigationFrame(() => {
      if (this.activeNav !== target || this.highlightedTab === target) return
      ui.animateTo({ duration: 260, curve: Curve.FastOutSlowIn }, () => {
        this.highlightedTab = target
      })
    }))
  }

  /** 底栏与窄侧栏共用切换逻辑，离开聊天时关闭右侧面板。 */
  private selectTab(index: number): void {
    this.vm.tab = index
    if (index !== 0) this.vm.target.workspace = false
  }

  /** 页签使用上下排列的图标和标题，小侧栏也保留完整文案。 */
  @Builder
  private navItem(index: number, icon: Resource, label: string) {
    Stack({ alignContent: Alignment.TopEnd }) {
      Column({ space: 2 }) {
        SymbolGlyph(icon).fontSize(20).fontWeight(this.highlightedTab === index ? FontWeight.Bold : FontWeight.Medium)
          .fontColor([this.highlightedTab === index ? $r('app.color.blue') : $r('app.color.hint')])
        Text(label).fontWeight(this.highlightedTab === index ? FontWeight.Bold : FontWeight.Medium).fontSize(11)
          .fontColor(this.highlightedTab === index ? $r('app.color.blue') : $r('app.color.hint'))
      }.width('100%').height(48).justifyContent(FlexAlign.Center)
      if (index === 0 && this.waitingCount) {
        Row() { this.waitingBadge() }.margin({ top: 1, right: 9 })
      }
    }.layoutWeight(1).height('100%').borderRadius(29 - DOCK_INSET)
      .accessibilityText(label).accessibilitySelected(this.activeNav === index).onClick(() => this.selectTab(index))
  }

  /** 手势和数字角标由各自的页签响应。 */
  @Builder
  private tabItems() {
    Stack({ alignContent: Alignment.Center }) {
      // 从整栏中心向两侧对称移动，避免逐项取整的误差都留在最后一项。
      Row().width(this.slotWidth).height('100%').borderRadius(29 - DOCK_INSET).backgroundColor($r('app.color.tint'))
        .translate({ x: (Math.max(0, this.navOrder.indexOf(this.highlightedTab)) - (this.navOrder.length - 1) / 2) *
          (this.slotWidth + 3) })
        .hitTestBehavior(HitTestMode.None)
      Row({ space: 3 }) {
        this.navItem(0,$r('sys.symbol.message'),'会话')
        if (this.vm.showUsage) {
          this.navItem(3,$r('sys.symbol.histogram'),'用量')
        }
        if (this.vm.showTasks) {
          this.navItem(1,$r('sys.symbol.list_checkmask'),'任务')
        }
        this.navItem(2,$r('sys.symbol.gearshape'),'设置')
      }.width('100%')
    }.width('100%').height('100%').padding(DOCK_INSET)
  }

  /** md、lg、xl 的会话栏比初始宽度增加四分之一，手机和折叠窄栏保持原有布局。 */
  @Computed
  get threadPanelWidth(): number {
    const width = this.vm.width
    const base = width >= 1320 ? 318 : width >= 1000 ? 276 : width >= 700 ? 248 : 225
    return width >= 600 ? base * 1.25 : base
  }

  /** 手机按可见入口数量伸缩，中屏使用左栏宽度。 */
  @Computed
  get navigationWidth(): number {
    if (this.vm.width >= 600) return this.threadPanelWidth * 0.91
    return Math.min(this.vm.width - 24, 174 + Number(this.vm.showUsage) * 78 + Number(this.vm.showTasks) * 78)
  }

  /** 小屏和中屏使用相同的可见顺序。普通底栏保留原本的滑动选中动画。 */
  @Builder
  private tabs() {
    GlassPanel({ radius: 32, floating: true, content: (): void => this.tabItems() })
      .width(this.navigationWidth)
      .margin({ top: 10, bottom: 12 + (this.vm.width >= 600 ? this.bottomInset : 0) })
  }

  /** 系统悬浮栏只负责导航，实际页面仍由同一份 vm.tab 决定，避免滑过的页面也开启订阅。 */
  private dockStyle(id: number): BottomTabBarStyle {
    const icon = id === 0 ? $r('sys.symbol.message') : id === 3 ? $r('sys.symbol.histogram') :
      id === 1 ? $r('sys.symbol.list_checkmask') : $r('sys.symbol.gearshape')
    return new BottomTabBarStyle({
      normal: new SymbolGlyphModifier(icon).fontColor([$r('app.color.hint')]),
      selected: new SymbolGlyphModifier(icon).fontColor([$r('app.color.blue')])
    }, id === 0 ? '会话' : id === 3 ? '用量' : id === 1 ? '任务' : '设置')
  }

  /** 切换动画的位移与系统页签中心之间的距离一致。 */
  @Computed
  get dockSlot(): number {
    return (this.navigationWidth - HDS_SIDE_INSET * 2) / this.navOrder.length
  }

  /** 隐藏默认渐变遮罩，让列表从悬浮胶囊两侧一直延伸到手势区。 */
  @Builder
  private phoneDock() {
    if (this.nativeDock) {
      Stack({ alignContent: Alignment.TopStart }) {
        HdsTabs({ index: this.navOrder.indexOf(this.activeNav) }) {
          ForEach(this.navOrder, (id: number) => {
            TabContent() {}.tabBar(this.dockStyle(id))
          }, (id: number) => id.toString())
        }
        .vertical(false).barPosition(BarPosition.End).barMode(BarMode.Fixed).barOverlap(true)
        .barFloatingStyle({
          barWidth: { smallWidth: this.navigationWidth, mediumWidth: this.navigationWidth, largeWidth: this.navigationWidth },
          barSideMargin: 0, barBottomMargin: 12, gradientMask: { maskColor: Color.Transparent, maskHeight: 0 },
          lightColor: Color.White, systemMaterialEffect: { materialType: hdsMaterial.MaterialType.IMMERSIVE,
            materialLevel: hdsMaterial.MaterialLevel.EXQUISITE }
        })
        .scrollable(false).animationDuration(260)
        .onTabBarClick((position: number) => {
          if (position >= 0 && position < this.navOrder.length) this.selectTab(this.navOrder[position])
        })
        .width('100%').height('100%').backgroundColor(Color.Transparent)
        // 只补回图标栏多留的左右空间，让首尾圆弧与 56 vp 高的外胶囊同心。
        Row().width(this.dockSlot + 2 * (HDS_SIDE_INSET - DOCK_INSET))
          .height(56 - DOCK_INSET * 2).borderRadius(28 - DOCK_INSET).backgroundColor($r('app.color.tint'))
          .translate({ x: DOCK_INSET + Math.max(0, this.navOrder.indexOf(this.highlightedTab)) * this.dockSlot,
            y: 12 + DOCK_INSET })
          .hitTestBehavior(HitTestMode.None)
        if (this.waitingCount) {
          Row() { this.waitingBadge() }
            .position({ x: this.dockSlot / 2 + 23, y: 12 }).hitTestBehavior(HitTestMode.None)
        }
      }.width(this.navigationWidth).height(80)
    } else {
      this.tabs()
    }
  }

  /** 待审批和待回答合并计数，角标不拦截图标点击。 */
  @Builder
  private waitingBadge() {
    Text(this.waitingCount > 99 ? '99+' : String(this.waitingCount)).fontSize(10)
      .fontWeight(FontWeight.Bold).fontColor(Color.White).backgroundColor('#D97706')
      .height(16).constraintSize({ minWidth: 16 }).textAlign(TextAlign.Center).padding({ left: 4, right: 4 })
      .borderRadius(14).hitTestBehavior(HitTestMode.None)
  }

  /** 宽屏使用图标与圆角选中框。关闭可选项后，设置内部的二级页面仍选中设置。 */
  @Builder
  private railEntry(id: number, icon: Resource, label: string) {
    Stack({ alignContent: Alignment.TopEnd }) {
      Button({ type: ButtonType.Normal }) {
        SymbolGlyph(icon).fontSize(21)
          .fontColor([this.highlightedTab === id ? $r('app.color.blue') : $r('app.color.muted')])
      }.width(40).height(40).padding(0).borderRadius(14)
        .backgroundColor(this.highlightedTab === id ? $r('app.color.tint') : Color.Transparent)
        .border({ width: 1, radius: 14, color: this.highlightedTab === id ? $r('app.color.blueLine') : Color.Transparent })
        .accessibilityText(label).accessibilitySelected(this.activeNav === id)
        .onClick(() => this.selectTab(id))
      if (id === 0 && this.waitingCount) {
        this.waitingBadge()
      }
    }
  }

  /** 导航轨常驻。主机图标兼作快选入口，收起会话列表后也可切换主机和新建。 */
  @Builder
  private rail() {
    Column({ space: 8 }) {
      Image($r('app.media.t3_icon')).width(34).height(34).borderRadius(11)
        .accessibilityText('切换主机').bindMenu(quickHostMenu(this.vm), { placement: Placement.RightTop })
      this.railEntry(0, $r('sys.symbol.message'), '会话')
      if (this.vm.showUsage) {
        this.railEntry(3, $r('sys.symbol.histogram'), '用量')
      }
      if (this.vm.showTasks) {
        this.railEntry(1, $r('sys.symbol.list_checkmask'), '任务')
      }
      if (this.vm.tab === 0) {
        Divider().width(24).color($r('app.color.line'))
        IconBtn({ icon: $r('sys.symbol.rectangle_lefthalf_inset_filled'), diameter: 36,
          label: this.vm.collapsed ? '展开侧栏' : '收起侧栏', action: () => this.vm.collapsed = !this.vm.collapsed })
        if (this.vm.collapsed) {
          IconBtn({ icon: $r('sys.symbol.plus'), label: '新建会话', diameter: 36,
            action: () => this.vm.overlay = 'project' })
        }
      }
      Blank()
      this.railEntry(2, $r('sys.symbol.gearshape'), '设置')
    }.width(54).height('100%').padding({ top: 12, bottom: 14 + this.bottomInset })
      .backgroundColor($r('app.color.rail')).edgeBackground()
    Divider().vertical(true).color($r('app.color.line')).strokeWidth(0.5).edgeBackground()
  }
  /** 同一处处理文件跳转、代码反馈及额度查看。 */
  @Builder
  private inspector(compact: boolean, drawer: boolean = false) {
    Workspace({ vm: this.vm, transport: this.vm.target.transport, threadId: this.vm.target.threadId, cwd: this.vm.target.cwd(),
      compact: compact, drawer: drawer, status: this.vm.target.status, running: this.vm.target.active()?.status === 'running' || this.vm.target.active()?.status === 'waiting',
      checkpointSequence: this.vm.target.detail.id === this.vm.target.threadId ? this.vm.target.detail.checkpointSequence ?? 0 : 0,
      initialTab: this.vm.target.initialTab, filePath: this.vm.target.filePath, lineNumber: this.vm.target.line,
      onBackHandler: (handler?: () => boolean) => { this.workspaceBack = handler },
      onClose: () => this.vm.target.workspace = false,
      onFeedback: (text: string) => {
        // 工作区可以在等待回执期间继续浏览，引用不能写入已提交的草稿。
        if (this.vm.target.draftLocked) {
          this.vm.error = this.vm.target.chat ? '请先确认当前消息的发送结果' : '请先打开会话再引用代码'
          return
        }
        this.vm.target.setDraft((this.vm.target.draft ? this.vm.target.draft + '\n' : '') + text)
        if (this.vm.width < 840) this.vm.target.workspace = false
        this.vm.tab = 0
        this.getUIContext().postFrameCallback(new NavigationFrame(() => {
          if (this.vm.target.chat && this.vm.tab === 0 && !this.vm.overlay) {
            this.getUIContext().getFocusController().requestFocus('composer')
          }
        }))
      }
    })
  }

  /** 首次打开宽屏时提供继续上次工作和新建会话两个真实入口。 */
  @Computed
  get recentThread(): Thread | undefined {
    return this.vm.listShell.threads.reduce<Thread | undefined>((last: Thread | undefined, t: Thread) => {
      if (t.archived || (t.parentId && !t.forked)) return last
      return !last || last.time < t.time ? t : last
    }, undefined)
  }

  /** 欢迎区域与列表使用同一批主机。 */
  @Builder
  private welcome() {
    Column({ space: 13 }) {
      Stack() {
        Row().width(112).height(112).borderRadius(56).backgroundColor($r('app.color.tint'))
        Image($r('app.media.t3_icon')).width(70).height(70)
          .shadow({ radius: 20, color: $r('app.color.shadow'), offsetY: 6 })
      }.margin({ bottom: 6 })
      Text('T3 Code').fontSize(28).fontWeight(FontWeight.Bold).fontColor($r('app.color.text'))
      Text((this.vm.members.length > 1 ? this.vm.members.length + ' 台主机' : this.vm.displayName) +
        '  ·  ' + this.vm.listShell.projects.filter(p => !p.scratch).length + ' 个项目')
        .fontSize(14).fontColor($r('app.color.hint')).maxLines(1)
      Button({ type: ButtonType.Capsule }) {
        Row({ space: 7 }) {
          SymbolGlyph($r('sys.symbol.plus')).fontSize(16).fontColor([Color.White])
          Text('新建会话').fontSize(15).fontWeight(FontWeight.Medium).fontColor(Color.White)
        }
      }.height(44).padding({ left: 24, right: 24 }).backgroundColor($r('app.color.brand'))
        .shadow({ radius: 14, color: $r('app.color.glow'), offsetY: 5 }).margin({ top: 9, bottom: 12 })
        .onClick(() => this.vm.overlay = 'project')
      if (this.recentThread) {
        Row({ space: 12 }) {
          SymbolGlyph($r('sys.symbol.clock')).fontSize(21).fontColor([$r('app.color.blue')])
          Column({ space: 4 }) {
            Text('继续上次的会话').fontSize(12).fontColor($r('app.color.hint'))
            Text(this.recentThread?.title ?? '').fontSize(15).fontColor($r('app.color.text')).maxLines(1)
              .fontWeight(FontWeight.Medium).textOverflow({ overflow: TextOverflow.Ellipsis })
          }.alignItems(HorizontalAlign.Start).layoutWeight(1)
          SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(15).fontColor([$r('app.color.hint')])
        }.width('86%').constraintSize({ maxWidth: 358 }).backgroundColor($r('app.color.glassStrong'))
          .padding(16).borderRadius(20).border({ width: 0.6, color: $r('app.color.line') })
          .onClick(() => { if (this.recentThread) this.vm.openRow(this.recentThread) })
      }
    }.width('100%').height('100%').justifyContent(FlexAlign.Center)
  }

  /** 对话占据中间可用区域，窄屏次级页面覆盖主视图。 */
  @Builder
  private content() {
    if (this.vm.tab === 3 || this.vm.tab === 1) {
      ForEach([this.vm.panelClient], (peer: Client) => {
        if (this.vm.tab === 3) {
          Usage({ vm: peer })
        } else {
          Tasks({ client: peer, transport: peer.status === 'online' ? peer.transport : null, shell: peer.shell,
            detailTasks: peer.chat && peer.threadId === peer.detail.id ? peer.detail.background : undefined,
            scope: peer.usageScope(), host: peer.current?.label ?? '', onOpen: (id: string) => peer.open(id) })
        }
      }, (peer: Client) => peer.instanceKey + peer.current?.id)
    } else if (this.vm.tab === 2) {
      Settings({ vm: this.vm })
    } else if (this.vm.target.chat) {
      ForEach([this.vm.target], (peer: Client) => {
        Chat({ vm: peer, topInset: this.topInset, bottomInset: this.bottomInset })
      }, (peer: Client) => peer.instanceKey + peer.current?.id)
    } else if (this.vm.width >= 600) {
      this.welcome()
    } else {
      Threads({ vm: this.vm, topInset: this.topInset,
        onBrowse: (hidden: boolean) => { this.browsing = hidden } }) {}
    }
  }

  /** 三栏并排时优先保证对话宽度，窄平板按剩余空间适当收窄列表。 */
  @Computed
  get inspectorWidth(): number {
    return Math.max(248, Math.min(492, this.vm.width * (this.vm.width >= 1320 ? 0.29 : 0.31)))
  }

  /** 仅用户打开工作区时让出宽度，关闭后恢复完整的会话栏。 */
  @Computed
  get listWidth(): number {
    if (!this.vm.target.workspace || this.vm.width < 840) return this.threadPanelWidth
    return Math.max(230, Math.min(this.threadPanelWidth, this.vm.width - this.inspectorWidth - 366))
  }

  /** 中屏只有聊天页常驻侧栏开关，其他页面保留左栏内的底部导航。宽屏另有独立导航轨。 */
  @Computed
  get showList(): boolean {
    if (this.vm.width < 840) return !this.vm.target.chat || this.vm.tab !== 0 || !this.vm.collapsed
    return this.vm.tab === 0 && !this.vm.collapsed
  }

  /** 中屏左栏保留底部页签，宽屏启用常驻导航轨，独立页面使用整块主区域。 */
  @Builder
  private split() {
    Row() {
      if (this.vm.width >= 840) {
        this.rail()
      }
      if (this.vm.width >= 600) {
        Column() {
          Threads({ vm: this.vm, topInset: this.topInset, bottomInset: this.vm.width < 840 ? this.bottomInset : 0 }) {
            if (this.vm.width < 840) {
              this.tabs()
            }
          }
        }.width(this.listWidth).height('100%').visibility(this.showList ? Visibility.Visible : Visibility.None)
          .padding({ bottom: this.vm.width >= 840 ? this.bottomInset : 0 }).backgroundColor($r('app.color.canvas')).edgeBackground()
        if (this.showList) {
          Divider().vertical(true).color($r('app.color.line')).strokeWidth(0.65).edgeBackground()
        }
      }
      Stack({ alignContent: Alignment.Bottom }) {
        Column() { this.content() }.width('100%').height('100%')
        if (this.vm.width < 600 && (this.vm.tab !== 0 || (!this.vm.target.chat && !this.browsing))) {
          this.phoneDock()
        }
      }.layoutWeight(1).height('100%')
        .padding({ bottom: this.vm.tab === 0 && this.vm.target.chat ? 0 : this.bottomInset })
      if (this.vm.target.workspace && this.vm.width >= 840 && this.vm.tab === 0) {
        Divider().vertical(true).color($r('app.color.line')).strokeWidth(0.65).edgeBackground()
        Column() { this.inspector(true) }.width(this.inspectorWidth)
          .height('100%').padding({ bottom: this.bottomInset }).backgroundColor($r('app.color.elev')).edgeBackground()
      }
    }.width('100%').layoutWeight(1)
  }

  /** 中屏抽屉覆盖主区域，不挤压对话。只有抽屉外层采样背景，内容保留原滚动状态。 */
  @Builder
  private workspaceDrawer() {
    Stack({ alignContent: Alignment.End }) {
      Row().width('100%').height('100%').backgroundColor('#30000000').edgeBackground()
        .onClick(() => this.vm.target.workspace = false).transition(TransitionEffect.OPACITY.animation({ duration: 140 }))
      Column() { this.inspector(true, true) }
        .width(Math.min(458, this.vm.width * 0.64)).height('calc(100% - 20vp)').margin({ right: 10 })
        .borderRadius(26).clip(true).backdropBlur(28).backgroundColor($r('app.color.glass'))
        .border({ width: 1, radius: 26, color: { top: $r('app.color.specular'), bottom: $r('app.color.glassRim'),
          left: $r('app.color.glassRim'), right: $r('app.color.glassRim') } })
        .shadow({ radius: 20, color: $r('app.color.glassShadow'), offsetY: 6 })
        .transition(TransitionEffect.move(TransitionEdge.END).animation({ duration: 260, curve: Curve.FastOutSlowIn }))
    }.width('100%').height('100%')
  }

  /** 手机进入全屏选择，折叠屏和平板使用居中单层面板。 */
  @Builder
  private picker() {
    Stack() {
      Row().width('100%').height('100%').backgroundColor($r('app.color.glassMask'))
        .backdropBlur(this.vm.width >= 600 ? 34 : 0).edgeBackground().onClick(() => this.vm.overlay = '')
      Column() {
        if (this.vm.overlay === 'project') {
          ForEach([this.vm.panelClient], (peer: Client) => {
            ProjectPicker({ vm: peer })
          }, (peer: Client) => peer.instanceKey + peer.current?.id)
        } else if (this.vm.overlay === 'files') {
          FilePicker({ transport: this.vm.target.transport, cwd: this.vm.target.cwd(), onClose: () => this.vm.overlay = '',
            onPick: (path: string) => {
              if (this.vm.target.draftLocked || this.vm.overlay !== 'files') return
              this.vm.target.setDraft(this.vm.target.draft.replace(/@$/,'') + '@' + path + ' ')
              this.vm.overlay = ''
            } })
        } else {
          ModelPicker({ vm: this.vm.target })
        }
      }.width(this.vm.width < 600 ? '100%' : Math.min(this.vm.width - 56, this.vm.overlay === 'project' ? 704 : 780))
        .height(this.vm.width < 600 ? '100%' : '90%')
        .backgroundColor(this.vm.width < 600 ? $r('app.color.bg') : $r('app.color.glass'))
        .border({ width: this.vm.width < 600 ? 0 : 1, color: $r('app.color.glassRim') })
        .shadow({ radius: this.vm.width < 600 ? 0 : 20, color: this.vm.width < 600 ? Color.Transparent :
          $r('app.color.glassShadow'), offsetY: 9 })
        .borderRadius(this.vm.width < 600 ? 0 : 34).clip(true).edgeBackground()
    }.width('100%').height('100%')
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      // 透明滚动顶栏直接透出画布，仅聊天详情保留原有光晕。
      if (this.vm.target.chat && this.vm.tab === 0 && this.vm.current && this.vm.overlay !== 'hosts') {
        Row().width('100%').height(224).radialGradient({ center: ['50%', '0%'], radius: 215,
          colors: [[$r('app.color.glow'), 0], [Color.Transparent, 1]] })
          .edgeBackground().scale({ x: 1.25, y: 0.68, centerY: 0 }).hitTestBehavior(HitTestMode.None)
      }
      if (this.privacy === PrivacyState.Unsigned || this.privacy === PrivacyState.Updated ||
        this.privacy === PrivacyState.Unavailable) {
        Column({ space: 16 }) {
          Image($r('app.media.t3_icon')).width(56).height(56).borderRadius(15)
          Text(this.privacy === PrivacyState.Unavailable ? '暂时无法获取隐私政策' :
            this.privacy === PrivacyState.Updated ? '隐私政策已更新' : '请先阅读并同意隐私政策')
            .fontSize(18).fontWeight(FontWeight.Medium).fontColor($r('app.color.text')).textAlign(TextAlign.Center)
          Button(this.privacy === PrivacyState.Unavailable ? '重新检查' : '查看隐私政策')
            .enabled(!this.requestingConsent).onClick(() => { this.retryPrivacy() })
        }.width('100%').height('100%').padding(24).justifyContent(FlexAlign.Center)
      } else if (!this.vm.ready) {
        LoadingProgress().width(38).margin({ top: 180 })
      } else if (!this.vm.current || this.vm.overlay === 'hosts') {
        Pair({ vm: this.vm })
      } else {
        Column() {
          this.split()
        }.width('100%').height(LayoutPolicy.matchParent)
          .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.BOTTOM])
        if (this.vm.target.workspace && this.vm.width >= 600 && this.vm.width < 840) {
          this.workspaceDrawer()
        } else if (this.vm.target.workspace && (this.vm.width < 600 || this.vm.tab !== 0)) {
          Column() { this.inspector(false) }.width('100%').height('100%').backgroundColor($r('app.color.bg')).edgeBackground()
        }
        if (this.vm.overlay === 'members') {
          Stack() {
            Row().width('100%').height('100%').backgroundColor($r('app.color.glassMask')).edgeBackground()
              .onClick(() => this.vm.overlay = '')
            HostSelector({ vm: this.vm })
          }.width('100%').height('100%')
        } else if (this.vm.overlay) {
          this.picker()
        }
      }
      if (this.vm.queueEdit && this.vm.ready) {
        QueueEditor({ vm: this.vm, edit: this.vm.queueEdit })
      }
      if (this.vm.error) {
        Text(this.vm.error + '   ×').fontSize(14).fontColor($r('app.color.red')).padding(15)
          .borderRadius(18).backgroundColor($r('app.color.panel')).shadow({ radius: 18, color: '#22000000' })
          .margin(14).onClick(() => this.vm.error = '')
      }
    }.width('100%').height('100%')
      .backgroundColor(this.vm.target.chat && this.vm.tab === 0 ? $r('app.color.bg') : $r('app.color.canvas')).edgeBackground()
    .onAreaChange((_old: Area, area: Area) => this.resize(Number(area.width)))
  }
}
