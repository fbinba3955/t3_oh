import { IconBtn } from '../components/Shared'
import { Threads } from '../components/Threads'
import { ProjectPicker, ModelPicker } from '../components/Pickers'
import { FilePicker } from '../workspace/FilePicker'
import { Workspace } from '../workspace/Workspace'
import { Tasks } from '../tasks/Tasks'
import { Settings } from './Settings'
import { Usage } from './Usage'
import { Chat } from './Chat'
import { common } from '@kit.AbilityKit'
import { KeyboardAvoidMode, window } from '@kit.ArkUI'
import { Client } from '../model/Client'
import { Thread } from '../model/Types'
import { Pair } from './Pair'

@Entry
@ComponentV2
struct Index {
  @Local vm: Client = new Client()
  // 当前工作区优先处理预览、文件夹等内部返回操作，面板销毁后解除关联。
  private workspaceBack?: () => boolean
  // 主界面底部已经有页签外边距和输入区内边距，只补足尚需避让的空间。
  @Local private bottomInset: number = 0
  private mainWindow?: window.Window

  /** 旋转屏幕、切换导航方式或收放键盘后，重新计算底边。 */
  private onAvoidAreaChange = (change: window.AvoidAreaOptions): void => {
    if (change.type === window.AvoidAreaType.TYPE_SYSTEM || change.type === window.AvoidAreaType.TYPE_CUTOUT ||
      change.type === window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR || change.type === window.AvoidAreaType.TYPE_KEYBOARD) {
      this.updateBottomInset()
    }
  }

  /** 三键导航和挖孔区完整避让。手势区只保留指示条所需的空隙，键盘由 RESIZE 处理。 */
  private updateBottomInset(): void {
    const win = this.mainWindow
    if (!win) return
    try {
      const ui = this.getUIContext()
      const system = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM).bottomRect.height
      const cutout = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_CUTOUT).bottomRect.height
      const gesture = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR).bottomRect.height
      const keyboard = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_KEYBOARD).bottomRect.height
      // 给指示条预留半个手势区和 4 vp 间隙，扣除页签、输入框已有的 12 vp。
      const gestureGap = ui.px2vp(gesture) / 2 + 4
      this.bottomInset = keyboard > 0 ? 0 : Math.max(ui.px2vp(Math.max(system, cutout)), gestureGap - 12)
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
      this.updateBottomInset()
    } catch {
      console.warn('codex-t3窗口 注册底部避让监听失败')
    }
    this.vm.init(context).catch((err: Error) => {
      this.vm.ready = true
      this.vm.error = err.message
    })
  }

  /** 应用退出释放订阅。 */
  aboutToDisappear(): void {
    try {
      this.mainWindow?.off('avoidAreaChange', this.onAvoidAreaChange)
    } catch {
      console.warn('codex-t3窗口 移除底部避让监听失败')
    }
    this.vm.dispose()
  }

  /** 通知只提醒未在当前窗口查看的任务。 */
  onPageShow(): void {
    this.vm.foreground = true
  }

  /** 应用转后台时落盘。 */
  onPageHide(): void {
    this.vm.foreground = false
    this.vm.store.flush()
  }

  /** 按视觉层级处理系统返回，不结束主机任务。 */
  onBackPress(): boolean {
    if (this.vm.error) this.vm.error = ''
    else if (this.vm.overlay) {
      this.vm.overlay = ''
      this.vm.link = ''
    } else if (this.vm.workspace) {
      if (!this.workspaceBack?.()) this.vm.workspace = false
    } else if (this.vm.tab) this.vm.tab = this.activeNav === 2 && this.vm.tab !== 2 ? 2 : 0
    else if (this.vm.chat) this.vm.leave()
    else return false
    return true
  }

  /** 屏幕变宽不自动打开工作区，收窄时避免面板遮住会话。 */
  private resize(value: number): void {
    if (this.vm.width >= 840 && value < 840 && this.vm.chat) this.vm.workspace = false
    this.vm.width = value
  }

  /** 角标只统计当前电脑未归档的待处理会话。 */
  @Computed
  get waitingCount(): number {
    return this.vm.shell.threads.filter(t => !t.archived && t.status === 'waiting').length
  }

  /** 仅从设置可达的页面归属设置，系统返回时也回到设置。 */
  @Computed
  get activeNav(): number {
    if ((this.vm.tab === 1 && !this.vm.showTasks) || (this.vm.tab === 3 && !this.vm.showUsage)) return 2
    return this.vm.tab
  }

  /** 底栏与窄侧栏共用切换逻辑，离开聊天时关闭右侧面板。 */
  private selectTab(index: number): void {
    this.vm.tab = index
    if (index !== 0) this.vm.workspace = false
  }

  /** 页签使用上下排列的图标和标题，小侧栏也保留完整文案。 */
  @Builder
  private navItem(index: number, icon: Resource, label: string) {
    Stack({ alignContent: Alignment.TopEnd }) {
      Column({ space: 2 }) {
        SymbolGlyph(icon).fontSize(20).fontWeight(this.activeNav === index ? FontWeight.Bold : FontWeight.Medium)
          .fontColor([this.activeNav === index ? $r('app.color.blue') : $r('app.color.hint')])
        Text(label).fontWeight(this.activeNav === index ? FontWeight.Bold : FontWeight.Medium).fontSize(11)
          .fontColor(this.activeNav === index ? $r('app.color.blue') : $r('app.color.hint'))
      }.width('100%').height(48).justifyContent(FlexAlign.Center)
      if (index === 0 && this.waitingCount) {
        Text(this.waitingCount > 99 ? '99+' : String(this.waitingCount)).fontSize(10)
          .fontWeight(FontWeight.Bold).fontColor(Color.White).backgroundColor('#E77905')
          .height(16).constraintSize({ minWidth: 16 }).textAlign(TextAlign.Center).padding({ left: 4, right: 4 })
          .margin({ top: 1, right: 9 }).borderRadius(14)
      }
    }.layoutWeight(1).height(48).borderRadius(26)
      .backgroundColor(this.activeNav === index ? $r('app.color.tint') : Color.Transparent)
      .accessibilityText(label).accessibilitySelected(this.activeNav === index).onClick(() => this.selectTab(index))
  }

  /** 仅在胶囊外壳使用透光背景，边框和阴影随系统主题切换。 */
  @Builder
  private tabs() {
    Row({ space: 3 }) {
      this.navItem(0,$r('sys.symbol.message'),'会话')
      if (this.vm.showUsage) {
        this.navItem(3,$r('sys.symbol.histogram'),'用量')
      }
      if (this.vm.showTasks) {
        this.navItem(1,$r('sys.symbol.list_checkmask'),'任务')
      }
      this.navItem(2,$r('sys.symbol.gearshape'),'设置')
    }.width(this.vm.width < 600 ? Math.min(this.vm.width - 24, 174 + Number(this.vm.showUsage) * 78 +
      Number(this.vm.showTasks) * 78) : '91%').constraintSize({ maxWidth: this.vm.showUsage && this.vm.showTasks ? 330 : 280 })
      .padding({ top: 5, bottom: 5, left: 6, right: 6 }).backgroundColor($r('app.color.dock'))
      .backdropBlur(24).border({ width: 0.8, color: $r('app.color.dockLine') })
      .borderRadius(32).margin({ top: 10, bottom: 12 }).shadow({ radius: 23, color: $r('app.color.shadow'), offsetY: 7 })
  }

  /** 宽屏收起侧栏后保留常用入口。 */
  @Builder
  private rail() {
    Column({ space: 17 }) {
      IconBtn({ icon: $r('sys.symbol.rectangle_lefthalf_inset_filled'), label: '展开侧栏', action: () => this.vm.collapsed = false })
      IconBtn({ icon: $r('sys.symbol.plus'), label: '新建会话', accent: true, action: () => this.vm.overlay = 'project' })
      IconBtn({ icon: $r('sys.symbol.desktop'), label: '主机', action: () => this.vm.overlay = 'hosts' })
      Blank()
      IconBtn({ icon: $r('sys.symbol.message'), label: '会话', action: () => this.selectTab(0) })
      if (this.vm.showUsage) {
        IconBtn({ icon: $r('sys.symbol.histogram'), label: '用量', action: () => this.selectTab(3) })
      }
      if (this.vm.showTasks) {
        IconBtn({ icon: $r('sys.symbol.list_checkmask'), label: '任务', action: () => this.selectTab(1) })
      }
      IconBtn({ icon: $r('sys.symbol.gearshape'), label: '设置', action: () => this.selectTab(2) })
    }.width(62).height('100%').padding({ top: 13, bottom: 15 })
      .backgroundColor($r('app.color.elev')).edgeBackground()
  }

  /** 同一处处理文件跳转、代码反馈及额度查看。 */
  @Builder
  private inspector(compact: boolean) {
    Workspace({ transport: this.vm.transport, threadId: this.vm.threadId, cwd: this.vm.cwd(),
      compact: compact, status: this.vm.status, running: this.vm.active()?.status === 'running' || this.vm.active()?.status === 'waiting',
      checkpointSequence: this.vm.detail.id === this.vm.threadId ? this.vm.detail.checkpointSequence ?? 0 : 0,
      initialTab: this.vm.initialTab, filePath: this.vm.filePath, lineNumber: this.vm.line,
      onBackHandler: (handler?: () => boolean) => { this.workspaceBack = handler },
      onClose: () => this.vm.workspace = false,
      onFeedback: (text: string) => {
        // 工作区可以在等待回执期间继续浏览，引用不能写入已提交的草稿。
        if (this.vm.draftLocked) {
          this.vm.error = this.vm.chat ? '请先确认当前消息的发送结果' : '请先打开会话再引用代码'
          return
        }
        this.vm.setDraft((this.vm.draft ? this.vm.draft + '\n' : '') + text)
        if (this.vm.width < 840) this.vm.workspace = false
        this.vm.tab = 0
        this.getUIContext().getFocusController().requestFocus('composer')
      }
    })
  }

  /** 首次打开宽屏时提供继续上次工作和新建会话两个真实入口。 */
  @Computed
  get recentThread(): Thread | undefined {
    return this.vm.shell.threads.reduce<Thread | undefined>((last: Thread | undefined, t: Thread) => {
      if (t.archived || (t.parentId && !t.forked)) return last
      return !last || last.time < t.time ? t : last
    }, undefined)
  }

  /** 欢迎区域只展示当前主机的数据。 */
  @Builder
  private welcome() {
    Column({ space: 13 }) {
      Stack() {
        Row().width(112).height(112).borderRadius(56).backgroundColor($r('app.color.tint'))
        Image($r('app.media.t3_icon')).width(70).height(70)
          .shadow({ radius: 20, color: $r('app.color.shadow'), offsetY: 6 })
      }.margin({ bottom: 6 })
      Text('T3 Code').fontSize(28).fontWeight(FontWeight.Bold).fontColor($r('app.color.text'))
      Text(this.vm.loading ? this.vm.current?.label ?? '' :
        (this.vm.current?.label ?? '') + '  ·  ' + this.vm.shell.projects.filter(p => !p.scratch).length + ' 个项目')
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
          .onClick(() => { if (this.recentThread) this.vm.open(this.recentThread.id) })
      }
    }.width('100%').height('100%').justifyContent(FlexAlign.Center)
  }

  /** 对话占据中间可用区域，窄屏次级页面覆盖主视图。 */
  @Builder
  private content() {
    if (this.vm.tab === 3) {
      Usage({ transport: this.vm.status === 'online' ? this.vm.transport : null, host: this.vm.current?.label ?? '',
        models: this.vm.shell.models })
    } else if (this.vm.tab === 1) {
      Tasks({ transport: this.vm.status === 'online' ? this.vm.transport : null, shell: this.vm.shell,
        detailTasks: this.vm.chat && this.vm.threadId === this.vm.detail.id ? this.vm.detail.background : undefined,
        host: this.vm.current?.label ?? '', onOpen: (id: string) => this.vm.open(id) })
    } else if (this.vm.tab === 2) {
      Settings({ vm: this.vm })
    } else if (this.vm.chat) {
      Chat({ vm: this.vm })
    } else if (this.vm.width >= 600) {
      this.welcome()
    } else {
      Threads({ vm: this.vm })
    }
  }

  /** 600、840、1320 vp 分别切换双栏、三栏和加宽侧栏。 */
  @Builder
  private split() {
    Row() {
      if (this.vm.width >= 600) {
        if (this.vm.collapsed && this.vm.width >= 840) {
          this.rail()
        } else {
          Column() {
            Threads({ vm: this.vm }).layoutWeight(1)
            this.tabs()
          }.width(this.vm.width >= 1320 ? 318 : this.vm.width >= 1000 ? 276 : this.vm.width >= 700 ? 248 : 225)
            .height('100%').backgroundColor($r('app.color.elev')).edgeBackground()
        }
        Divider().vertical(true).color($r('app.color.line')).strokeWidth(0.65).edgeBackground()
      }
      Column() {
        Column() { this.content() }.width('100%').layoutWeight(1)
        if (this.vm.width < 600 && (!this.vm.chat || this.vm.tab !== 0)) {
          this.tabs()
        }
      }.layoutWeight(1).height('100%')
      if (this.vm.workspace && this.vm.width >= 840 && this.vm.tab === 0) {
        Divider().vertical(true).color($r('app.color.line')).strokeWidth(0.65).edgeBackground()
        Column() { this.inspector(true) }.width(this.vm.width >= 1320 ? '29%' : '31%')
          .height('100%').backgroundColor($r('app.color.elev')).edgeBackground()
      }
    }.width('100%').layoutWeight(1)
  }

  /** 手机进入全屏选择，折叠屏和平板使用居中单层面板。 */
  @Builder
  private picker() {
    Stack() {
      Row().width('100%').height('100%').backgroundColor('#65000000').edgeBackground().onClick(() => this.vm.overlay = '')
      Column() {
        if (this.vm.overlay === 'project') {
          ProjectPicker({ vm: this.vm })
        } else if (this.vm.overlay === 'files') {
          FilePicker({ transport: this.vm.transport, cwd: this.vm.cwd(), onClose: () => this.vm.overlay = '',
            onPick: (path: string) => {
              if (this.vm.draftLocked || this.vm.overlay !== 'files') return
              this.vm.setDraft(this.vm.draft.replace(/@$/,'') + '@' + path + ' ')
              this.vm.overlay = ''
            } })
        } else {
          ModelPicker({ vm: this.vm })
        }
      }.width(this.vm.width < 600 ? '100%' : Math.min(this.vm.width - 56, this.vm.overlay === 'project' ? 704 : 780))
        .height(this.vm.width < 600 ? '100%' : '90%').backgroundColor($r('app.color.bg'))
        .border({ width: this.vm.width < 600 ? 0 : 0.9, color: $r('app.color.activeLine') })
        .borderRadius(this.vm.width < 600 ? 0 : 28).clip(true).edgeBackground()
    }.width('100%').height('100%')
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      // 渐变覆盖完整半径，越过状态栏后自然淡出，避免在列表上方形成水平截线。
      Row().width('100%').height(224).radialGradient({ center: ['50%', '0%'], radius: 215,
        colors: [[$r('app.color.glow'), 0], [Color.Transparent, 1]] })
        .edgeBackground().scale({ x: 1.25, y: 0.68, centerY: 0 }).hitTestBehavior(HitTestMode.None)
      if (!this.vm.ready) {
        LoadingProgress().width(38).margin({ top: 180 })
      } else if (!this.vm.current || this.vm.overlay === 'hosts') {
        Pair({ vm: this.vm })
      } else {
        Column() {
          this.split()
        }.width('100%').height(LayoutPolicy.matchParent)
          .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.BOTTOM])
          .padding({ bottom: this.bottomInset })
        if (this.vm.workspace && (this.vm.width < 840 || this.vm.tab !== 0)) {
          Column() { this.inspector(false) }.width('100%').height('100%').backgroundColor($r('app.color.bg')).edgeBackground()
        }
        if (this.vm.overlay) {
          this.picker()
        }
      }
      if (this.vm.error) {
        Text(this.vm.error + '   ×').fontSize(14).fontColor($r('app.color.red')).padding(15)
          .borderRadius(18).backgroundColor($r('app.color.panel')).shadow({ radius: 18, color: '#22000000' })
          .margin(14).onClick(() => this.vm.error = '')
      }
    }.width('100%').height('100%').backgroundColor($r('app.color.bg')).edgeBackground()
    .onAreaChange((_old: Area, area: Area) => this.resize(Number(area.width)))
  }
}
