import { common, ConfigurationConstant } from '@kit.AbilityKit'
import { fileIo as fs } from '@kit.CoreFileKit'
import { notificationManager } from '@kit.NotificationKit'
import { Client, modeLabel } from '../model/Client'
import { openStatement } from '../model/Privacy'
import { routeLabel } from '../protocol/Routes'
import { Chip, GroupLabel, ScrollTitlePage } from '../components/Shared'

// 只处理应用加载之前遗留的下载中间文件和 PDF 预览缓存，跳过本次仍可能在用的文件。
const OPENED_AT = Date.now()

/** 设备偏好与主机默认配置分组展示，横屏时按实际内容区宽度分栏。 */
@ComponentV2
export struct Settings {
  @Param @Require vm: Client
  @Local private paneWidth: number = 0
  @Local private expanded: boolean = false
  @Local private permission: boolean = false
  @Local private enabling: boolean = false
  @Local private requestingSync: boolean = false
  @Local private clearing: boolean = false
  @Local private bytes: number = 0
  @Local private cacheCount: number = 0
  @Local private cacheLabel: string = '正在统计'
  @Local private model: string = ''
  @Local private mode: string = ''

  /** 页面每次打开时，读取当前主机的默认值和系统实际的通知授权。 */
  aboutToAppear(): void {
    this.updateDefaults()
    this.readPermission()
    this.inspectCache(false)
  }

  /** 只刷新默认设置的展示值，不覆盖正在运行的会话选择。 */
  @Monitor('vm.target.current', 'vm.overlay', 'vm.target.loading')
  private updateDefaults(): void {
    const selected = this.vm.target.defaultSelection()
    this.model = this.vm.target.modelLabel(selected)
    this.mode = modeLabel(selected.mode) + (selected.plan ? ' · 计划模式' : '')
  }

  /** 权限可能在系统设置中被单独关闭。 */
  private async readPermission(): Promise<void> {
    try {
      this.permission = await notificationManager.isNotificationEnabled()
    } catch {
      this.permission = false
    }
  }

  /** 首次主动开启某类提醒时再向系统申请授权，取消授权时撤销该开关。 */
  private async setReminder(index: number, value: boolean): Promise<void> {
    const next = this.vm.flags.slice()
    next[index] = value
    this.vm.flags = next
    if (value) {
      this.enabling = true
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext
      this.permission = await this.vm.notify.enable(context)
      this.enabling = false
      if (!this.permission) {
        const restored = next.slice()
        restored[index] = false
        this.vm.flags = restored
        this.vm.error = '请在系统设置中允许 T3 Code 发送通知'
      }
    }
    this.vm.store.put('flags', JSON.stringify(this.vm.flags))
  }

  /** 字号只影响消息与代码展示；列表、设置行继续使用系统字体。 */
  private changeFont(size: number): void {
    this.vm.font = size
    this.vm.store.put('font', String(size))
  }

  /** 主题值与系统枚举一一对应。 */
  private setTheme(value: number): void {
    const previous = this.vm.theme
    try {
      this.vm.applyTheme(value)
    } catch {
      this.vm.theme = previous
      this.vm.error = '无法切换当前窗口的颜色模式'
    }
  }

  /** 只扫描本应用的缓存根目录，不递归、不访问配对、草稿及用户另存的文件。 */
  private async inspectCache(remove: boolean): Promise<void> {
    if (this.clearing) return
    this.clearing = true
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext
    const root = context.cacheDir
    try {
      const names = await fs.listFile(root)
      let size = 0
      let count = 0
      for (const name of names) {
        const match = /^(?:workspace-(\d+)\.part|t3-preview-(\d+)\.pdf)$/.exec(name)
        if (!match || Number(match[1] || match[2]) >= OPENED_AT) continue
        const file = root + '/' + name
        try {
          const stat = await fs.stat(file)
          if (!stat.isFile()) continue
          if (remove) {
            await fs.unlink(file)
          } else {
            size += stat.size
            count++
          }
        } catch {
          if (remove) count++
        }
      }
      this.bytes = size
      this.cacheCount = count
      this.cacheLabel = count === 0 ? '暂无可清理文件' : remove ? '部分文件暂时无法清理' :
        this.bytes >= 1048576 ? (this.bytes / 1048576).toFixed(1) + ' MB' : Math.ceil(this.bytes / 1024) + ' KB'
      if (remove && count === 0) this.getUIContext().getPromptAction().showToast({ message: '已清理临时文件' })
    } catch {
      this.cacheLabel = '无法读取缓存目录'
    } finally {
      this.clearing = false
    }
  }

  /** 统计在线项目与服务商只读取当前连接，切换后原主机信息不会继续显示。 */
  private connectionLabel(): string {
    if (this.vm.target.status === 'online' && this.vm.target.current) return routeLabel(this.vm.target.current) + ' · ' + this.vm.target.shell.projects.filter(p => !p.scratch).length + ' 个项目'
    if (this.vm.target.status === 'connecting') return '连接中'
    if (this.vm.target.status === 'expired') return '授权失效'
    return '已断开'
  }

  /** 设置项使用普通分组背景，只有主机概览保留通透底色。 */
  @Styles
  private panel() {
    .width('100%').padding({ left: 15, right: 15 }).borderRadius(20)
    .backgroundColor($r('app.color.matte')).border({ width: 0.6, color: $r('app.color.line') })
  }

  /** 固定符号占位，让不同字形的标题和分割线对齐。 */
  @Builder
  private badge(icon: Resource, color: Resource, bg: Resource) {
    Stack() {
      SymbolGlyph(icon).fontSize(18).fontColor([color])
    }.height(32).width(32).borderRadius(10).backgroundColor(bg)
  }

  /** 可复用的设置标题与说明。 */
  @Builder
  private label(title: () => string, note: () => string) {
    Column({ space: 3 }) {
      Text(title()).fontSize(15).fontWeight(FontWeight.Medium).fontColor($r('app.color.text'))
      if (note()) {
        Text(note()).fontSize(12).fontColor($r('app.color.muted')).lineHeight(18)
          .maxLines(3).textOverflow({ overflow: TextOverflow.Ellipsis })
      }
    }.layoutWeight(1).alignItems(HorizontalAlign.Start)
  }

  /** 分隔线从文字左缘开始，不穿过行首图标。 */
  @Builder
  private line() {
    Divider().color($r('app.color.line')).strokeWidth(0.5).margin({ left: 43 })
  }

  /** 可进入的设置行使用右侧箭头。 */
  @Builder
  private link(icon: Resource, color: Resource, bg: Resource, title: string, subtitle: () => string, callback: () => void) {
    Row({ space: 11 }) {
      this.badge(icon, color, bg)
      this.label(() => title, subtitle)
      SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([$r('app.color.hint')])
    }.width('100%').padding({ top: 13, bottom: 13 }).onClick(callback)
  }

  /** 开关沿用系统轨道与滑块颜色。 */
  @Builder
  private switchLine(icon: Resource, title: string, value: () => boolean, action: (on: boolean) => void) {
    Row({ space: 11 }) {
      Stack() {
        SymbolGlyph(icon).fontSize(19).fontColor([$r('app.color.muted')])
      }.width(32).height(32)
      Text(title).fontSize(15).fontColor($r('app.color.text')).layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: value() }).onChange(action).accessibilityText(title)
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.95 })
    }.width('100%').constraintSize({ minHeight: 52 })
  }

  /** 各台电脑共用本机选线偏好，线路开关不删除配对。 */
  @Builder
  private routeOptions() {
    GroupLabel({ title: '连接与线路', note: '本机偏好' })
    Column() {
      this.switchLine($r('sys.symbol.sort'), '优先使用直连', () => this.vm.preferDirect,
        (on: boolean) => this.vm.changeRoutes('preferDirect', on))
      this.line()
      this.switchLine($r('sys.symbol.wifi'), '使用局域网', () => this.vm.allowLan,
        (on: boolean) => this.vm.changeRoutes('allowLan', on))
      this.line()
      this.switchLine($r('sys.symbol.link'), '使用 Tailscale', () => this.vm.allowTailnet,
        (on: boolean) => this.vm.changeRoutes('allowTailnet', on))
      this.line()
      this.switchLine($r('sys.symbol.cloud'), '允许 T3 Connect 备用连接', () => this.vm.allowCloud,
        (on: boolean) => this.vm.changeRoutes('allowCloud', on))
      this.line()
      this.switchLine($r('sys.symbol.arrow_clockwise'), '自动检测网络变化', () => this.vm.autoNetwork,
        (on: boolean) => this.vm.changeRoutes('autoNetwork', on))
      Text('启动时同时尝试已配对的局域网和 Tailscale，先连上就使用。关闭备用连接后，仅使用独立配对的线路。')
        .fontSize(12).lineHeight(18).fontColor($r('app.color.muted')).width('100%').padding({ bottom: 12 })
    }.panel()
  }

  /** 隐藏底栏入口后，仍可从设置查看主机用量与任务。 */
  @Builder
  private overview() {
    Column({ space: 10 }) {
      Column({ space: 16 }) {
        Row({ space: 12 }) {
          Image($r('app.media.t3_icon')).width(46).height(46).borderRadius(14)
          Column({ space: 5 }) {
            Text(this.vm.target.current?.label || '未连接主机').fontSize(18).fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text')).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
            Row({ space: 6 }) {
              Row().width(7).height(7).borderRadius(4)
                .backgroundColor(this.vm.target.status === 'online' ? $r('app.color.green') : $r('app.color.orange'))
              Text(this.connectionLabel()).fontSize(13).layoutWeight(1)
                .fontColor(this.vm.target.status === 'online' ? $r('app.color.green') : $r('app.color.orange'))
            }.width('100%')
            if (this.vm.target.current) {
              Text(this.vm.target.hostVersion(this.vm.target.current.id)).fontSize(12).fontColor($r('app.color.muted'))
                .maxLines(3).textOverflow({ overflow: TextOverflow.Ellipsis })
            }
          }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        }.width('100%')
        if (this.vm.target.reason && this.vm.target.status !== 'connecting' && this.vm.target.status !== 'online') {
          Text(this.vm.target.reason).width('100%').fontSize(13).fontColor($r('app.color.muted'))
        }
        Row({ space: 8 }) {
          Button({ type: ButtonType.Capsule }) {
            Row({ space: 5 }) {
              SymbolGlyph($r('sys.symbol.desktop')).fontSize(16).fontColor([$r('app.color.blue')])
              Text('主机管理').fontSize(14).fontWeight(FontWeight.Medium).fontColor($r('app.color.blue'))
            }
          }.height(38).layoutWeight(1).backgroundColor($r('app.color.tint'))
            .onClick(() => { this.vm.overlay = 'hosts' })
          Button({ type: ButtonType.Capsule }) {
            Row({ space: 5 }) {
              SymbolGlyph($r('sys.symbol.arrow_clockwise')).fontSize(15).fontColor([$r('app.color.text')])
              Text('重新连接').fontSize(14).fontWeight(FontWeight.Medium).fontColor($r('app.color.text'))
            }
          }.height(38).layoutWeight(1).backgroundColor($r('app.color.tile'))
            .enabled(!!this.vm.target.current && this.vm.target.status !== 'connecting')
            .onClick(() => { if (this.vm.target.current) this.vm.target.switchHost(this.vm.target.current) })
        }.width('100%')
      }.width('100%').padding(16).backgroundColor($r('app.color.glassStrong')).borderRadius(22)
        .border({ color: $r('app.color.line'), width: 0.7 }).shadow({ radius: 10, color: $r('app.color.shadow'), offsetY: 4 })
      Column() {
        this.link($r('sys.symbol.histogram'), $r('app.color.info'), $r('app.color.infoBg'), '模型用量',
          () => '查看限额、Token 和费用', () => { this.vm.tab = 3 })
        this.line()
        this.link($r('sys.symbol.list_checkmask'), $r('app.color.violet'), $r('app.color.violetBg'), '主机任务',
          () => '查看后台活动与定时任务', () => { this.vm.tab = 1 })
      }.panel()
      this.routeOptions()
      GroupLabel({ title: '新会话默认值', note: '当前主机' })
      Column() {
        this.link($r('sys.symbol.message'), $r('app.color.blue'), $r('app.color.tint'), '服务商与模型',
          () => this.model, () => { this.vm.overlay = 'defaults' })
        this.line()
        this.link($r('sys.symbol.checkmark_shield'), $r('app.color.orange'), $r('app.color.warning'), '默认权限模式',
          () => this.mode, () => { this.vm.overlay = 'defaults' })
      }.panel()
      if (this.paneWidth >= 720) {
        this.maintenance()
        this.signature()
      }
    }.width('100%')
  }

  /** 颜色模式分段按钮，当前值始终从设备设置读取。 */
  @Builder
  private themeOption(title: string, value: number) {
    Text(title).layoutWeight(1).height(34).textAlign(TextAlign.Center).borderRadius(18).fontSize(13)
      .fontWeight(this.vm.theme === value ? FontWeight.Bold : FontWeight.Medium)
      .fontColor(this.vm.theme === value ? $r('app.color.segText') : $r('app.color.muted'))
      .backgroundColor(this.vm.theme === value ? $r('app.color.segActive') : Color.Transparent)
      .accessibilitySelected(this.vm.theme === value).onClick(() => this.setTheme(value))
  }

  /** 外观选项与本机会话列表偏好共享 vm 中的同一份状态。 */
  @Builder
  private appearance() {
    GroupLabel({ title: '外观与展示', note: '本机偏好' })
    Column() {
      Row({ space: 3 }) {
        this.themeOption('跟随系统', ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET)
        this.themeOption('浅色', ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT)
        this.themeOption('深色', ConfigurationConstant.ColorMode.COLOR_MODE_DARK)
      }.padding(3).borderRadius(20).backgroundColor($r('app.color.seg')).margin({ top: 15, bottom: 3 }).width('100%')
      Row({ space: 11 }) {
        this.badge($r('sys.symbol.textformat_size_square'), $r('app.color.violet'), $r('app.color.violetBg'))
        Text('消息字号').fontSize(this.vm.font).fontColor($r('app.color.text')).layoutWeight(1)
          .minFontSize(12).maxFontSize(this.vm.font).maxLines(1)
        Row({ space: 4 }) {
          Chip({ label: '−', disabled: this.vm.font <= 12, action: () => this.changeFont(this.vm.font - 1) })
          Text(this.vm.font.toString()).fontSize(15).fontWeight(FontWeight.Medium).fontColor($r('app.color.text'))
            .width(26).textAlign(TextAlign.Center)
          Chip({ label: '+', disabled: this.vm.font >= 24, action: () => this.changeFont(this.vm.font + 1) })
        }
      }.width('100%').height(58)
      this.line()
      this.switchLine($r('sys.symbol.folder'), '按项目分组', () => this.vm.byProject, (on: boolean) => {
        this.vm.byProject = on
        this.vm.store.put('group', on ? 'project' : 'flat')
      })
      this.line()
      this.switchLine($r('sys.symbol.sort'), '按最近活动排序', () => this.vm.byActivity, (on: boolean) => {
        this.vm.byActivity = on
        this.vm.store.put('sort', on ? 'activity' : 'message')
      })
      this.line()
      this.switchLine($r('sys.symbol.code'), '默认展开工具输出', () => this.vm.expandedTools, (on: boolean) => {
        this.vm.expandedTools = on
        this.vm.store.put('tools', on ? 'open' : 'closed')
      })
      this.line()
      this.switchLine($r('sys.symbol.message'), '下一句建议', () => this.vm.promptSuggestions, (on: boolean) => {
        this.vm.promptSuggestions = on
        this.vm.store.put('promptSuggestions', on ? '1' : '0')
      })
      Text('主机提供建议时，在空输入框内显示。长按或右键填入，单击正常输入。')
        .fontSize(12).lineHeight(18).fontColor($r('app.color.muted')).width('100%')
        .padding({ left: 43, right: 6, bottom: 12 })
    }.panel()
    GroupLabel({ title: '代码差异', note: '本机偏好' })
    Column() {
      Row({ space: 11 }) {
        Stack() {
          SymbolGlyph($r('sys.symbol.code')).fontSize(19).fontColor([$r('app.color.muted')])
        }.width(32).height(32)
        Text('空白变化').fontSize(15).fontColor($r('app.color.text')).layoutWeight(1)
        Select([{ value: '跟随主机' }, { value: '忽略空白' }, { value: '显示空白' }])
          .selected(this.vm.diffWhitespace === 'ignore' ? 1 : this.vm.diffWhitespace === 'show' ? 2 : 0)
          .value(this.vm.diffWhitespace === 'ignore' ? '忽略空白' : this.vm.diffWhitespace === 'show' ? '显示空白' : '跟随主机')
          .font({ size: 13 }).fontColor($r('app.color.text')).backgroundColor($r('app.color.chip'))
          .onSelect((index: number) => this.vm.setDiffWhitespace(['host', 'ignore', 'show'][index]))
      }.width('100%').constraintSize({ minHeight: 52 })
      this.line()
      this.switchLine($r('sys.symbol.folder'), '默认折叠差异文件', () => this.vm.foldDiff, (on: boolean) => {
        this.vm.foldDiff = on
        this.vm.store.put('foldDiff', on ? '1' : '0')
      })
      this.line()
      this.switchLine($r('sys.symbol.code'), '彩色标记增删行', () => this.vm.colorDiff, (on: boolean) => {
        this.vm.colorDiff = on
        this.vm.store.put('colorDiff', on ? '1' : '0')
      })
    }.panel()
    GroupLabel({ title: '底栏显示', note: '会话和设置始终显示' })
    Column() {
      this.switchLine($r('sys.symbol.histogram'), '用量', () => this.vm.showUsage, (on: boolean) => {
        this.vm.showUsage = on
        this.vm.store.put('showUsage', on ? '1' : '0')
      })
      this.line()
      this.switchLine($r('sys.symbol.list_checkmask'), '任务', () => this.vm.showTasks, (on: boolean) => {
        this.vm.showTasks = on
        this.vm.store.put('showTasks', on ? '1' : '0')
      })
    }.panel()
  }

  /** 后台数据传输需要展示实况窗，只有用户主动开启时申请通知授权。 */
  private async changeKeepAlive(on: boolean): Promise<void> {
    if (!on) {
      this.vm.setKeepAlive(false)
      return
    }
    this.enabling = true
    this.requestingSync = true
    this.permission = await this.vm.notify.enable(this.getUIContext().getHostContext() as common.UIAbilityContext)
    this.enabling = false
    this.vm.setKeepAlive(this.permission)
    this.requestingSync = false
    if (!this.permission) this.vm.error = '请在系统设置中允许 T3 Code 发送通知'
  }

  /** 四种事件独立保存，不把连接在线时的通知描述成退出后的推送。 */
  @Builder
  private notifications() {
    GroupLabel({ title: '在线通知', note: this.permission ? '系统已授权' : '需系统授权' })
    Column() {
      this.switchLine($r('sys.symbol.arrow_clockwise'), '后台保活', () => this.requestingSync || this.vm.keepAlive,
        (on: boolean) => { this.changeKeepAlive(on) })
      Text('连接后显示实况窗。退到后台每 30 秒同步一次会话列表，会增加耗电和流量，列表越大流量越多。')
        .fontSize(12).lineHeight(18).fontColor($r('app.color.muted')).width('100%')
        .padding({ left: 43, right: 6, bottom: 12 })
      this.line()
      this.switchLine($r('sys.symbol.checkmark_circle'), '任务完成', () => this.vm.flags[0], (on: boolean) => { this.setReminder(0, on) })
      this.line()
      this.switchLine($r('sys.symbol.exclamationmark_circle'), '任务失败', () => this.vm.flags[1], (on: boolean) => { this.setReminder(1, on) })
      this.line()
      this.switchLine($r('sys.symbol.person_shield'), '等待审批', () => this.vm.flags[2], (on: boolean) => { this.setReminder(2, on) })
      this.line()
      this.switchLine($r('sys.symbol.questionmark_circle'), '等待回答', () => this.vm.flags[3], (on: boolean) => { this.setReminder(3, on) })
    }.enabled(!this.enabling).panel()
  }

  /** 分别清理会话、用量和下载临时文件，保留配对、用户草稿和当前会话。 */
  @Builder
  private maintenance() {
    GroupLabel({ title: '缓存与诊断' })
    Column() {
      Row({ space: 11 }) {
        this.badge($r('sys.symbol.message'), $r('app.color.muted'), $r('app.color.tile'))
        this.label(() => '会话缓存', () => '仅清理本机列表和正文预览，保留草稿')
        Chip({ label: '清理', action: () => {
          this.vm.cache.clear()
          this.getUIContext().getPromptAction().showToast({ message: '已清理本机会话缓存' })
        } })
      }.width('100%').padding({ top: 14, bottom: 14 })
      this.line()
      Row({ space: 11 }) {
        this.badge($r('sys.symbol.histogram'), $r('app.color.muted'), $r('app.color.tile'))
        this.label(() => '用量缓存', () => '仅清理本机的 Token 和费用统计')
        Chip({ label: '清理', action: () => {
          this.vm.cache.clearUsage()
          this.getUIContext().getPromptAction().showToast({ message: '已清理本机用量缓存' })
        } })
      }.width('100%').padding({ top: 14, bottom: 14 })
      this.line()
      Row({ space: 11 }) {
        this.badge($r('sys.symbol.trash'), $r('app.color.muted'), $r('app.color.tile'))
        this.label(() => '预览与下载缓存', () => this.cacheLabel + ' · 保留配对与草稿')
        Chip({ label: this.clearing ? '统计中' : '清理', disabled: this.clearing || this.cacheCount === 0,
          action: () => { this.inspectCache(true) } })
      }.width('100%').padding({ top: 14, bottom: 14 })
      this.line()
      Row({ space: 11 }) {
        this.badge($r('sys.symbol.doc_text'), $r('app.color.muted'), $r('app.color.tile'))
        this.label(() => '连接日志', () => '本次运行的连接与恢复记录')
        SymbolGlyph(this.expanded ? $r('sys.symbol.chevron_down') : $r('sys.symbol.chevron_right')).fontSize(14)
          .fontColor([$r('app.color.hint')])
      }.width('100%').padding({ top: 14, bottom: 14 }).onClick(() => { this.expanded = !this.expanded })
      if (this.expanded) {
        Column({ space: 8 }) {
          if (!this.vm.diagnostics.length) {
            Text('暂无连接记录').fontColor($r('app.color.hint')).fontSize(13)
          }
          ForEach(this.vm.diagnostics, (entry: string) => {
            Text(entry).fontFamily('monospace').fontSize(12).lineHeight(18).fontColor($r('app.color.muted'))
              .copyOption(CopyOptions.LocalDevice)
          }, (entry: string, index: number) => index + ':' + entry)
        }.padding(12).width('100%').alignItems(HorizontalAlign.Start)
          .backgroundColor($r('app.color.code')).borderRadius(14).margin({ bottom: 14 })
      }
    }.panel()
  }

  /** 链接不可用时留在设置页，避免展示过期版本。 */
  private async showPrivacy(): Promise<void> {
    try {
      await openStatement(this.getUIContext().getHostContext() as common.UIAbilityContext)
    } catch {
      this.getUIContext().getPromptAction().showToast({ message: '隐私政策链接暂不可用，请稍后重试' })
    }
  }

  /** 宽窄屏共享同一个隐私政策入口和编排协议版本。 */
  @Builder
  private signature() {
    Column() {
      Row({ space: 11 }) {
        this.badge($r('sys.symbol.person_shield'), $r('app.color.muted'), $r('app.color.tile'))
        Text('隐私政策').fontSize(15).fontColor($r('app.color.text')).layoutWeight(1)
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([$r('app.color.hint')])
      }.width('100%').constraintSize({ minHeight: 56 }).onClick(() => { this.showPrivacy() })
    }.panel()
    Text('T3 Code  ·  HarmonyOS  ·  编排协议 v2').fontSize(12).fontColor($r('app.color.hint')).padding(8)
  }

  /** 宽屏把主机配置和诊断归到概览列，设备偏好与通知单独一列。 */
  @Builder
  private options() {
    Column({ space: 10 }) {
      this.appearance()
      this.notifications()
      if (this.paneWidth < 720) {
        this.maintenance()
        this.signature()
      }
    }.width('100%')
  }

  /** 与下方分组共用最大宽度，滚动时标题的位置保持不变。 */
  @Builder
  private header() {
    Text('设置').fontSize(24).fontWeight(FontWeight.Bold).fontColor($r('app.color.text'))
      .width('100%').constraintSize({ maxWidth: 1240 }).padding({ left: 20, top: 16 })
  }

  /** 按实际分配宽度切换为左概览、右设置分组，支持平板分屏和折叠屏。 */
  @Builder
  private settingsBody() {
    Column({ space: 12 }) {
      if (this.paneWidth >= 720) {
        Row({ space: 18 }) {
          Column() { this.overview() }.width('47%')
          Column() { this.options() }.layoutWeight(1)
        }.alignItems(VerticalAlign.Top).width('100%')
      } else {
        this.overview()
        this.options()
      }
    }.width('100%').constraintSize({ maxWidth: 1240 })
      .padding({ left: 16, right: 16, bottom: this.vm.width < 600 ? 108 : 24 })
  }

  /** 页面滚动只改变标题下方的模糊范围。 */
  build() {
    ScrollTitlePage({ header: (): void => this.header(), content: (): void => this.settingsBody(), gap: 12 })
      .width('100%').height('100%')
      .onAreaChange((_old: Area, area: Area) => { this.paneWidth = Number(area.width) })
  }
}
