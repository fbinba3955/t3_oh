import { FrameCallback } from '@kit.ArkUI'
import { Chip } from '../components/Shared'
import { Message } from '../model/Types'
import { MarkdownBody } from './MarkdownBody'
import { CopyButton, CodeBox } from './MessageText'
import { RequestCard } from './RequestCard'
import { ToolGroup } from './ToolGroups'

/** 动画期间卡片和右侧计数共用同一次更新，避免状态错位。 */
interface ToolPreview {
  item: Message
  group: ToolGroup
}

/** 先完成本帧文字替换，再单独对新标题做淡入。 */
class PreviewFrame extends FrameCallback {
  private readonly start: () => void

  /** 只为当前工具预览安排一次回调。 */
  constructor(start: () => void) {
    super()
    this.start = start
  }

  /** 布局完成后启动动画，避免旧状态和新退出码同时可见。 */
  onIdle(_remaining: number): void {
    this.start()
  }
}

/** 工作区只接收主机提供的当前路径。删除记录保留旧路径，避免打开已移除的文件。 */
interface FileChange {
  path: string
  action: string
  oldPath?: string
  line: number
}

/** 单条时间线消息。表单与折叠状态由各自的消息持有，外层只负责路由和提交。 */
@ComponentV2
export struct MessageCard {
  @Param @Require source: Message
  @Param fontSizeValue: number = 16
  @Param expandedTools: boolean = false
  // 整组显隐由会话页控制，当前命令的输出仍由本卡片独立展开。
  @Param sourceGroup: ToolGroup | undefined = undefined
  @Event onToggleToolGroup: (id: string) => void = () => {}
  @Param modeName: string = ''
  @Param latest: boolean = false
  @Param busy: boolean = false
  @Event onRespond: (id: string, decision: string, answersJson: string) => void = () => {}
  @Event onFile: (path: string, line: number) => void = () => {}
  @Event onPlan: (text: string) => void = () => {}
  @Event onAgent: (id: string) => void = () => {}
  @Event onThreadLink: (id: string, environmentId: string) => void = () => {}
  @Event onOutput: (itemId: string, expanded: boolean) => void = () => {}

  @Local private expanded: boolean = false
  @Local private showCopy: boolean = false
  @Local private hovering: boolean = false
  // 复制操作在原消息旁短暂出现，不挤压原来的阅读位置。
  private copyTimer: number = -1
  // 仅在换消息或修改显示偏好时重新应用默认值，流式追加保留手动折叠状态。
  private currentId: string = ''
  private previousDefault: boolean = false
  // 记录已经通知会话页订阅的命令，正文每次追加时不重新订阅。
  private outputId: string = ''
  private outputMode: string = ''
  // 只追踪标题和状态，输出正文按流更新时不重播动画。
  private lastPreview: string = ''
  // 动画期间固定当前显示，后续更新保留在实时入参中，结束后只读取最新值。
  @Local private preview: ToolPreview | undefined = undefined
  @Local private previewMotion: number = 0

  /** 仅播放折叠预览时固定显示内容，其余消息直接跟随主机更新。 */
  @Computed
  get item(): Message {
    return this.preview?.item ?? this.source
  }

  /** 胶囊计数与显示中的工具同步。 */
  @Computed
  get toolGroup(): ToolGroup | undefined {
    return this.preview?.group ?? this.sourceGroup
  }

  /** 初次显示时读取全局的工具展开偏好。 */
  aboutToAppear(): void {
    this.updateExpansion()
    this.lastPreview = this.previewKey()
  }

  /** 消息离开列表后停止接收这条命令的实时输出。 */
  aboutToDisappear(): void {
    clearTimeout(this.copyTimer)
    this.preview = undefined
    this.previewMotion = 0
    this.syncOutput(false)
  }

  /** 首条工具变成折叠组时也有前一个预览，手动展开和收起不触发切换动效。 */
  private previewKey(): string {
    if (this.source.role !== 'tool' || this.sourceGroup?.expanded) return ''
    return JSON.stringify([this.source.id, this.source.title, this.source.status, this.source.exitCode,
      this.source.changeCount, this.sourceGroup?.extra, this.sourceGroup?.failed, this.sourceGroup?.running])
  }

  /** 新的预览轻微上移并淡入，只改变当前行的绘制，不改变列表测量高度。 */
  @Monitor('source', 'sourceGroup')
  private animatePreview(): void {
    if (!this.sourceGroup || this.sourceGroup.expanded) {
      this.preview = undefined
      this.previewMotion = 0
      this.lastPreview = this.previewKey()
      return
    }
    if (this.preview) return
    const previous = this.lastPreview
    this.lastPreview = this.previewKey()
    if (!previous || !this.lastPreview || previous === this.lastPreview) return
    const frame: ToolPreview = { item: this.source, group: this.sourceGroup }
    this.preview = frame
    this.previewMotion = 1
    const ui = this.getUIContext()
    ui.postFrameCallback(new PreviewFrame(() => {
      if (this.preview !== frame) return
      ui.animateTo({ duration: 280, curve: Curve.EaseOut, onFinish: () => {
        // 展开、切换会话或离开页面后忽略旧回调。
        if (this.preview !== frame) return
        this.preview = undefined
        this.animatePreview()
      } }, () => { this.previewMotion = 0 })
    }))
  }

  /** 单击消息可显示整条复制，鼠标悬停或最新回复可直接点击。 */
  private revealCopy(): void {
    clearTimeout(this.copyTimer)
    this.showCopy = true
    this.copyTimer = setTimeout(() => { this.showCopy = false }, 4500)
  }

  /** 命令结算时可能由订阅改为回查。即使行编号相同，也要切换读取方式。 */
  private syncOutput(expanded: boolean): void {
    const mode = expanded ? this.item.outputMode || '' : ''
    const nextId = mode ? this.item.id : ''
    if (nextId === this.outputId && mode === this.outputMode) return
    const previous = this.outputId
    this.outputId = nextId
    this.outputMode = mode
    if (previous) this.onOutput(previous, false)
    if (nextId) this.onOutput(nextId, true)
  }

  /** 列表复用节点时隔离不同消息的交互状态。 */
  @Monitor('item', 'expandedTools')
  private updateExpansion(): void {
    if (this.currentId !== this.item.id || this.previousDefault !== this.expandedTools) {
      this.showCopy = false
      this.hovering = false
      this.currentId = this.item.id
      this.previousDefault = this.expandedTools
      this.expanded = this.expandedTools
    }
    this.syncOutput(this.expanded)
  }

  /** 文件交给工作区，会话链接同时上报环境和会话编号，由外层核对当前主机。 */
  @Builder
  private markdown() {
    MarkdownBody({
      messageId: this.item.id, source: this.item.text, streaming: this.item.streaming === true,
      fontSizeValue: this.fontSizeValue,
      onFile: (path: string, line: number) => this.onFile(path, line),
      onThreadLink: (id: string, environmentId: string) => this.onThreadLink(id, environmentId)
    })
  }

  /** 复制按钮与用户气泡并排，避免每条短消息下方都留一行空白。 */
  @Builder
  private userBubble() {
    Row({ space: 5 }) {
      CopyButton({ source: this.item.text })
        .visibility(this.showCopy || this.hovering ? Visibility.Visible : Visibility.Hidden)
      Text(this.item.text).fontSize(this.fontSizeValue).lineHeight(this.fontSizeValue * 1.45)
        .fontColor(Color.White).wordBreak(WordBreak.BREAK_WORD)
        .copyOption(CopyOptions.LocalDevice).textSelectable(TextSelectableMode.SELECTABLE_FOCUSABLE)
        .padding({ top: 8, bottom: 8, left: 13, right: 13 })
        .linearGradient({ angle: 135, colors: [[$r('app.color.bubbleStart'), 0], [$r('app.color.bubbleEnd'), 1]] })
        .border({ width: 1, color: { top: $r('app.color.bubbleRim'), bottom: Color.Transparent,
          left: Color.Transparent, right: Color.Transparent } })
        .borderRadius({ topLeft: 18, topRight: 18, bottomLeft: 18, bottomRight: 6 })
        .shadow({ radius: 8, color: $r('app.color.shadow'), offsetY: 3 })
        .constraintSize({ maxWidth: '86%' }).flexShrink(1)
    }.width('100%').alignItems(VerticalAlign.Center).justifyContent(FlexAlign.End)
      .onClick(() => this.revealCopy()).onHover((inside: boolean) => { this.hovering = inside })
      .accessibilityDescription('点按显示整条复制')
  }

  /** 同一工具卡可携带多个文件。传输层构造的数据只在消息替换时解析一次。 */
  @Computed
  get changes(): FileChange[] {
    return this.item.changesJson ? JSON.parse(this.item.changesJson) as FileChange[] : []
  }

  /** 复制时保留每个文件的完整路径，视觉上由单独的文件列表承载。 */
  @Computed
  get fileBody(): string {
    if (!this.changes.length) return ''
    let offset = 0
    for (let i = 0; i < this.changes.length; i++) {
      const newline = this.item.text.indexOf('\n', offset)
      if (newline < 0) return ''
      offset = newline + 1
    }
    return this.item.text.slice(offset)
  }

  /** 使用明确的协议状态。尤其不能将已停止、等待或未返回退出码的命令显示为成功。 */
  @Computed
  get toolState(): string {
    if (this.item.status === 'failed') return '失败'
    if (this.item.status === 'cancelled') return '已取消'
    if (this.item.status === 'interrupted') return '已停止'
    if (this.item.status === 'running') return '运行中'
    if (this.item.status === 'waiting') return '等待中'
    if (this.item.status === 'pending') return '待执行'
    if (this.item.toolKind === 'subagent') {
      if (this.item.status === 'idle') return '空闲'
      if (this.item.status === 'completed') return '已完成'
    }
    return ''
  }

  /** 仅显示当前操作仍有对应文件的跳转入口，删除、失败和撤销记录只展示原文。 */
  private canOpen(file: FileChange): boolean {
    return file.action !== '删除' && this.item.status !== 'failed' && this.item.status !== 'cancelled'
  }

  /** 单文件摘要点击定位首个改动，批量记录展开后逐行查看及定位。 */
  @Builder
  private fileLink(file: FileChange, brief: boolean) {
    Row({ space: 6 }) {
      Text(file.action).fontSize(11).fontWeight(FontWeight.Medium)
        .fontColor(file.action === '删除' ? $r('app.color.red') : this.item.status === 'completed' ?
          $r('app.color.green') : $r('app.color.muted'))
        .padding({ left: 7, right: 7, top: 3, bottom: 3 }).borderRadius(11)
        .backgroundColor(file.action === '删除' ? $r('app.color.dangerBg') : this.item.status === 'completed' ?
          $r('app.color.success') : $r('app.color.tile'))
        .border({ width: 0.6, color: file.action === '删除' ? $r('app.color.redLine') : this.item.status === 'completed' ?
          $r('app.color.greenLine') : $r('app.color.line') })
      Row() {
        Text(brief ? (file.path.split(/[\\/]/).pop() || file.path) + (file.line ? ':L' + file.line : '') :
          (file.oldPath ? file.oldPath + ' → ' : '') + file.path)
          .fontFamily('monospace').fontSize(12).fontWeight(FontWeight.Medium)
          .fontColor(this.canOpen(file) ? $r('app.color.blue') : $r('app.color.muted'))
          .maxLines(brief ? 1 : 6).textOverflow({ overflow: TextOverflow.Ellipsis })
          .padding({ left: 6, right: 6, top: 3, bottom: 3 }).borderRadius(6)
          .backgroundColor(this.canOpen(file) ? $r('app.color.tint') : Color.Transparent)
          .accessibilityText((this.canOpen(file) ? '打开文件 ' : '') + file.path)
          .onClick(() => {
            if (this.canOpen(file)) this.onFile(file.path, file.line || 1)
            else if (brief) this.expanded = !this.expanded
          })
      }.layoutWeight(1)
    }.width('100%')
  }

  /** 省略了正文、提供子会话或只携带文件的卡片同样可以展开。 */
  @Computed
  get expandable(): boolean {
    return !!(this.item.text || this.item.command || this.item.outputMode || this.item.agentThreadId)
  }

  /** 不同工具以独立图标区分，标题仍完整沿用服务端的原文。 */
  private toolIcon(): Resource {
    if (this.item.command) return $r('sys.symbol.code')
    if (this.item.title === '搜索') return $r('sys.symbol.magnifyingglass')
    if (this.item.toolKind === 'file_change') return $r('sys.symbol.doc_text')
    if (this.item.title === '任务进度') return $r('sys.symbol.list_checkmask')
    if (this.item.toolKind === 'subagent') return $r('sys.symbol.person_2')
    return $r('sys.symbol.wrench_and_screwdriver_fill')
  }

  /** 折叠期间提示未展示的失败项，展开后每条仍显示自己的状态。 */
  @Computed
  get hiddenFailure(): boolean {
    return !!this.toolGroup && !this.toolGroup.expanded && this.toolGroup.failed > 0
  }

  /** 左侧命令与右侧展开按钮共用同一套底色、细边和圆角。 */
  @Styles
  private toolSurface() {
    .backgroundColor($r('app.color.matte')).border({ width: 0.7, color: $r('app.color.line') })
    .borderRadius(this.expanded ? 15 : 12)
  }

  /** 计数和收起入口独立响应点击，隐藏的运行、失败状态仅通过图标提示。 */
  @Builder
  private groupButton() {
    if (this.toolGroup && (!this.toolGroup.expanded || this.item.id === this.toolGroup.firstId ||
      (this.toolGroup.extra >= 3 && this.item.id === this.toolGroup.lastId))) {
      Button({ type: ButtonType.Normal }) {
        Row({ space: 4 }) {
          if (!this.toolGroup?.expanded && this.toolGroup?.running) {
            LoadingProgress().width(12).height(12).color($r('app.color.blue'))
          }
          if (this.hiddenFailure) {
            SymbolGlyph($r('sys.symbol.exclamationmark_circle')).fontSize(13).fontColor([$r('app.color.red')])
          }
          Text(this.toolGroup?.expanded ? '收起' : '+' + this.toolGroup?.extra)
            .fontSize(Math.max(13, this.fontSizeValue - 2)).fontWeight(FontWeight.Medium).fontColor($r('app.color.text'))
          SymbolGlyph(this.toolGroup?.expanded ? $r('sys.symbol.chevron_up') : $r('sys.symbol.chevron_down')).fontSize(12)
            .fontColor([$r('app.color.hint')])
        }.constraintSize({ minHeight: 25 })
      }.height(LayoutPolicy.wrapContent).constraintSize({ minWidth: 54 })
        .padding({ top: 6, bottom: 6, left: 11, right: 11 })
        .buttonStyle(ButtonStyleMode.NORMAL).toolSurface()
        .accessibilityText(this.toolGroup.expanded ? '收起这组工具和命令' : '展开其余 ' + this.toolGroup.extra + ' 条工具和命令' +
          (this.toolGroup.failed ? '，其中 ' + this.toolGroup.failed + ' 条失败' : '') +
          (this.toolGroup.running ? '，仍有任务在执行' : ''))
        .onClick(() => this.onToggleToolGroup(this.item.id))
    }
  }

  /** 标题优先显示明确的退出码或执行状态。多文件条目给出实际文件数量。 */
  @Builder
  private toolTitle() {
    if (this.item.role === 'thinking') {
      Row().width(7).height(7).borderRadius(4).backgroundColor($r('app.color.blue'))
        .shadow({ radius: 6, color: $r('app.color.blueLine') })
      Text('思考摘要').fontSize(13).fontWeight(FontWeight.Medium).fontColor($r('app.color.muted'))
      Text(this.expanded ? '' : this.item.text.slice(0, 90).trim()).fontSize(13)
        .fontColor($r('app.color.hint')).layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
    } else if (this.changes.length === 1) {
      Row() { this.fileLink(this.changes[0], true) }.layoutWeight(1)
    } else {
      Stack() {
        SymbolGlyph(this.toolIcon()).fontSize(15)
          .fontColor([this.item.toolKind === 'subagent' ? $r('app.color.violet') : $r('app.color.muted')])
      }.width(24).height(24).borderRadius(8)
        .backgroundColor(this.item.toolKind === 'subagent' ? $r('app.color.violetBg') : $r('app.color.tile'))
      Text(this.changes.length > 1 ? '文件变更 · ' + this.changes.length + ' 个文件' : this.item.title || '工具调用')
        .fontSize(Math.max(13, this.fontSizeValue - 2)).fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text')).layoutWeight(1).maxLines(this.expanded ? 8 : 2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    if (this.item.exitCode !== undefined) {
      Text('exit ' + this.item.exitCode).fontSize(11).fontFamily('monospace').fontWeight(FontWeight.Medium)
        .fontColor(this.item.exitCode === 0 ? $r('app.color.green') : $r('app.color.red'))
        .padding({ top: 3, bottom: 3, left: 7, right: 7 }).borderRadius(11)
        .backgroundColor(this.item.exitCode === 0 ? $r('app.color.success') : $r('app.color.dangerBg'))
        .border({ width: 0.6, color: this.item.exitCode === 0 ? $r('app.color.greenLine') : $r('app.color.redLine') })
    } else if (this.toolState) {
      Text(this.toolState).fontSize(11).fontWeight(FontWeight.Medium)
        .fontColor(this.item.status === 'failed' ? $r('app.color.red') : this.item.status === 'running' ? $r('app.color.blue') :
          this.item.status === 'completed' ? $r('app.color.green') : $r('app.color.muted'))
        .padding({ top: 3, bottom: 3, left: 7, right: 7 }).borderRadius(11)
        .backgroundColor(this.item.status === 'failed' ? $r('app.color.dangerBg') :
          this.item.status === 'running' ? $r('app.color.tint') :
          this.item.status === 'completed' ? $r('app.color.success') : $r('app.color.tile'))
    } else if (this.item.changeCount) {
      Text(this.item.changeCount).fontFamily('monospace').fontSize(11).fontColor($r('app.color.green'))
    }
  }

  /** 详情区只展示服务商的摘要、子任务结果和命令输出。未返回原文时说明省略原因。 */
  @Builder
  private details() {
    if (this.changes.length) {
      ForEach(this.changes, (file: FileChange) => {
        this.fileLink(file, false)
      }, (file: FileChange, index: number) => index + '/' + file.path + '/' + file.action + '/' + file.line + '/' + file.oldPath)
      if (this.fileBody) {
        CodeBox({ source: this.fileBody, embedded: true, fontSizeValue: this.fontSizeValue })
      }
    } else if (this.item.text) {
      if (this.item.role === 'thinking' || this.item.toolKind === 'subagent') {
        this.markdown()
      } else {
        CodeBox({ source: this.item.text, embedded: true, fontSizeValue: this.fontSizeValue })
      }
    } else if (this.item.command && !this.item.outputMode) {
      Text('暂无命令输出').fontSize(13).fontColor($r('app.color.hint'))
    }
    if (this.item.outputMode === 'fetch') {
      Text(this.item.detailHint || '仅显示部分内容，展开时会向主机请求原文')
        .fontSize(12).fontColor($r('app.color.hint'))
    }
    if (this.item.savedOutputPath) {
      Text('查看主机保存的完整输出').fontColor($r('app.color.blue')).fontSize(13).padding({ top: 4, bottom: 4 })
        .onClick(() => { if (this.item.savedOutputPath) this.onFile(this.item.savedOutputPath, 1) })
    } else if (this.item.savedOutputPath === null) {
      Text('主机只返回了输出预览，完整文件不可用').fontSize(12).fontColor($r('app.color.hint'))
    }
    if (this.item.agentThreadId) {
      Chip({ label: '查看子会话', action: () => { if (this.item.agentThreadId) this.onAgent(this.item.agentThreadId) } })
    }
  }

  /** 折叠时不构建长输出。展开时单独订阅此命令，复制按钮直接放在标题一侧。 */
  @Builder
  private toolCard() {
    Column({ space: 6 }) {
      Row({ space: 6 }) {
        this.toolTitle()
        if (this.expanded && this.item.text) {
          CopyButton({ source: this.item.text, label: this.item.role === 'thinking' ? '复制摘要' : '复制输出' })
        }
        if (this.expandable) {
          SymbolGlyph(this.expanded ? $r('sys.symbol.chevron_down') : $r('sys.symbol.chevron_right')).fontSize(12)
            .fontColor([$r('app.color.hint')]).padding({ top: 6, bottom: 6, left: 2, right: 2 })
        }
      }.width('100%').constraintSize({ minHeight: 25 })
        .opacity(1 - this.previewMotion * 0.55).translate({ y: 5 * this.previewMotion })
        .accessibilityDescription(this.expanded ? '收起' : '展开')
        .onClick(() => {
          if (!this.expandable) return
          this.expanded = !this.expanded
          this.syncOutput(this.expanded)
        })
      if (this.expanded) {
        this.details()
      }
    }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      .padding({ top: this.item.role === 'thinking' ? 4 : 6, bottom: this.expanded ? 10 : this.item.role === 'thinking' ? 4 : 6,
        left: 11, right: 10 })
      .toolSurface()
  }

  /** 批准时回传原始计划，补充意见用空字符串通知会话页聚焦输入框。 */
  @Builder
  private planCard() {
    Column({ space: 10 }) {
      Row({ space: 6 }) {
        SymbolGlyph($r('sys.symbol.list_checkmask')).fontSize(18).fontColor([$r('app.color.blue')])
        Text(this.item.title || '执行计划').fontSize(this.fontSizeValue).fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.blue')).layoutWeight(1)
        CopyButton({ source: this.item.text })
      }.width('100%')
      this.markdown()
      Row({ space: 8 }) {
        Chip({
          label: '批准并执行', active: true, disabled: this.busy || !this.item.text.trim(),
          heightValue: 38, action: () => this.onPlan(this.item.text)
        })
        Chip({ label: '补充意见', heightValue: 38, action: () => this.onPlan('') })
      }
    }.width('100%').alignItems(HorizontalAlign.Start).padding(14)
    .backgroundColor($r('app.color.matte')).border({ width: 0.8, color: $r('app.color.blueLine') }).borderRadius(18)
  }

  /** 系统通知和运行错误也可复制整条原文，审批和敏感输入仍由专门的表单处理。 */
  @Builder
  private notice() {
    Row({ space: 4 }) {
      Text(this.item.text || this.item.title || '').fontSize(this.fontSizeValue - 2).layoutWeight(1)
        .fontColor($r('app.color.muted')).lineHeight(this.fontSizeValue * 1.4)
        .copyOption(CopyOptions.LocalDevice).textSelectable(TextSelectableMode.SELECTABLE_FOCUSABLE)
      CopyButton({ source: this.item.text || this.item.title || '' })
        .visibility(this.showCopy || this.hovering ? Visibility.Visible : Visibility.Hidden)
    }.width('100%').alignItems(VerticalAlign.Top)
      .onClick(() => this.revealCopy()).onHover((inside: boolean) => { this.hovering = inside })
      .accessibilityDescription('点按显示整条复制')
  }

  /** 使用消息角色分发，只有主机仍在等待的请求才能显示可操作卡片。 */
  build() {
    Column({ space: 3 }) {
      if (this.item.role === 'user') {
        if (this.item.text) {
          this.userBubble()
        }
      } else if (this.item.role === 'assistant') {
        if (this.item.text) {
          Row({ space: 4 }) {
            Column() { this.markdown() }.layoutWeight(1)
            CopyButton({ source: this.item.text })
              .visibility(this.latest || this.showCopy || this.hovering ? Visibility.Visible : Visibility.Hidden)
          }.width('100%').alignItems(VerticalAlign.Top).padding({ top: 2, bottom: 2 })
            .onClick(() => this.revealCopy()).onHover((inside: boolean) => { this.hovering = inside })
            .accessibilityDescription('点按显示整条复制')
        }
      } else if (this.item.role === 'thinking' || this.item.role === 'tool') {
        Row({ space: 8 }) {
          this.toolCard()
          this.groupButton()
        }.width('100%').alignItems(VerticalAlign.Top)
      } else if (this.item.role === 'question' || this.item.role === 'approval') {
        RequestCard({
          item: this.item, busy: this.busy, fontSizeValue: this.fontSizeValue, modeName: this.modeName,
          onRespond: (id: string, decision: string, answersJson: string) => this.onRespond(id, decision, answersJson)
        })
      } else if (this.item.role === 'plan') {
        this.planCard()
      } else {
        this.notice()
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
