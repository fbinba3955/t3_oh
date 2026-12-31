import { common } from '@kit.AbilityKit'
import { vibrator } from '@kit.SensorServiceKit'
import { LengthMetrics } from '@kit.ArkUI'
import { Client, copyChoice, modeLabel, ReadingPosition } from '../model/Client'
import { Detail, Message, PromptSuggestion, QueuedMessage, Thread } from '../model/Types'
import { Chip, GlassPanel, HeaderFade, IconBtn, LoadingRows, LuminousTitle } from '../components/Shared'
import { MessageCard } from '../messages/MessageCard'
import { groupTools, TimelineRows } from '../messages/ToolGroups'
import { Attachments } from '../attachments/Attachments'
import { chooseAttachments, ChatAttachment } from '../attachments/Upload'
import { McpSignIn } from '../attachments/McpSignIn'

/** 仅在显示建议时接管长按，单击和普通编辑状态的选词粘贴交给系统。 */
class SuggestionGesture implements GestureModifier {
  private readonly offer: PromptSuggestion | null
  private readonly accept: (offer: PromptSuggestion) => void

  /** 保存按下时的建议，等待期间切换会话或更新建议时不误填。 */
  constructor(offer: PromptSuggestion | null, accept: (offer: PromptSuggestion) => void) {
    this.offer = offer
    this.accept = accept
  }

  /** 只移除本手势，保留输入框的原生行为。 */
  applyGesture(event: UIGestureEvent): void {
    event.removeGestureByTag('fillSuggestion')
    const offer = this.offer
    if (!offer) return
    event.addGesture(new LongPressGestureHandler({ duration: 500, repeat: false })
      .tag('fillSuggestion').onAction(() => this.accept(offer)), GesturePriority.PRIORITY)
  }
}

/** 会话详情在折叠屏和大屏中直接嵌入中间一列。 */
@ComponentV2
export struct Chat {
  @Param @Require vm: Client
  @Param topInset: number = 0
  // 窗口负责计算手势区的额外间距，键盘打开时该值归零。
  @Param bottomInset: number = 0
  // 目标和子会话入口都可能改变标题高度。仅在尺寸变化时更新列表首屏的留白。
  @Local private headerHeight: number = 58
  @Local private timelineHeight: number = 600
  // 首帧先按单行输入区预留，布局完成后使用包含附件、工具、排队提示和手势间距的实际高度。
  @Local private composerHeight: number = 102
  @Local uploading: boolean = false
  @Local queueOpen: boolean = false
  @Local commands: boolean = false
  @Local extras: boolean = false
  @Local reading: boolean = false
  @Local more: boolean = false
  @Local older: boolean = false
  @Local goalExpanded: boolean = false
  // 只记录本次查看会话时手动打开的工具组，不写入主机消息或本地预览。
  @Local private openedTools: string[] = []
  @Local stopping: boolean = false
  // 侧栏和工作区可单独展开，工具栏应以分给会话的宽度为准。
  @Local private paneWidth: number = 380
  // 只测量输入面板内的整行宽度，不随子按钮收起和展开改变。
  @Local private actionWidth: number = 0
  @Local private shortPage: boolean = false
  // 会话切换复用输入框时，结束上一条会话的编辑状态，仍保留其草稿。
  @Local private editing: boolean = false
  // 接受前仅保留在当前聊天页，不写入草稿和会话缓存。
  @Local private suggestion: PromptSuggestion | null = null
  private cancelSuggestion?: () => void
  private editor: TextAreaController = new TextAreaController()
  private scroller: Scroller = new Scroller()
  private firstVisible: number = 0
  private scrollJob: number = -1
  // 不把当前会话的正文保存在其他会话的阅读记录里。
  private readingKey: string = ''
  private lastMessage?: Message
  // 缓存只有最近的部分消息。切换到实时首屏后重新按消息 ID 定位一次。
  private showingPreview: boolean = false
  // 暂存本次首屏的缓存，用最后一条共有消息区分新增行和补齐的历史。
  private paintedPreview?: Detail
  // 新行在列表中正常占位，先放在左侧屏外，列表上移到末尾后再滑入。
  @Local private enteringFrom: number = -1
  // 只有旧行正在上移时才监听到达末尾，避免贴底校准重复触发滑入。
  private liftingRows: boolean = false
  // 两页完全没有交集时，让旧页先移出可读区域。
  @Local private leavingPreview?: Detail
  @Local private previewOffset: number = 0
  // 切换会话或用户主动滚动后，上一次定位请求不应抢回焦点。
  private scrollVersion: number = 0

  /** 标题、目标和状态共用一次查找，其他会话更新时复用当前会话摘要。 */
  @Computed
  get currentThread(): Thread | undefined {
    return this.vm.active()
  }

  /** 会话运行状态由主机事件决定。 */
  @Computed
  get running(): boolean {
    if (!this.vm.shellLive) return false
    const t = this.currentThread
    return t?.status === 'running' || t?.status === 'waiting'
  }

  /** 以实际会话栏宽度排布模型胶囊，三栏收窄后自动移回副标题。 */
  @Computed
  get wideHeader(): boolean {
    return this.paneWidth >= 520
  }

  /** 手机副标题优先保留模型与推理强度，点按后在选择器查看完整实例。 */
  @Computed
  get shortModel(): string {
    const choice = this.vm.selection
    return choice.model ? choice.model + (choice.effort ? ' · ' + choice.effort : '') : this.vm.modelLabel(choice)
  }

  /** 窄屏使用更短的用量提示，点击仍能查看整组实际用量。 */
  @Computed
  get usage(): string {
    if (this.vm.detail.compacting) return '压缩中'
    const value = this.vm.detail.context || ''
    if (!value) return ''
    const last = value.split(' · ').pop() || value
    return last.endsWith('%') ? last : last + ' tokens'
  }

  /** 仅当服务商报告上下文上限时才有真实占用率，单独的 token 数不绘制进度。 */
  @Computed
  get usagePercent(): number {
    if (this.vm.detail.compacting) return -1
    const percent = /(\d+)%$/.exec(this.vm.detail.context || '')
    return percent ? Math.min(100, Number(percent[1])) : -1
  }

  /** 手动压缩独占当前轮次，自动压缩是否允许补充由主机能力决定。 */
  @Computed
  get queueOnly(): boolean {
    return this.running && (this.vm.detail.compactionBlocksSteering === true ||
      (this.vm.draft.trim().toLowerCase() === '/compact' && this.vm.attachments === '[]'))
  }

  /** 子会话可直接切换，父任务进度不受导航影响。 */
  @Computed
  get childrenThreads(): Thread[] | undefined {
    // 只读取一次会话编号。没有子任务时保持同一个空值，避免每次快照都刷新空列表。
    const id = this.vm.threadId
    if (!id) return undefined
    const children = this.vm.shell.threads.filter(t => t.parentId === id && !t.archived)
    return children.length ? children : undefined
  }

  /** 工作区按检查点读取真实轮次，聊天首屏可能不完整，不能用工具卡数量代替文件数。 */
  @Computed
  get hasChanges(): boolean {
    if (!this.vm.threadId || this.vm.threadId !== this.vm.detail.id) return false
    return !!this.vm.detail.checkpointSequence || this.vm.detail.messages.some(row =>
      !!row.changesJson && row.status !== 'failed' && row.status !== 'cancelled')
  }

  /** 仅调整虚拟列表展示的行，待办定位、未读判断和历史请求仍使用完整时间线。 */
  @Computed
  get timelineRows(): TimelineRows {
    const detail = this.leavingPreview ?? this.vm.detail
    return groupTools(detail.messages, new Set<string>(this.openedTools))
  }

  /** 折叠组复用首行节点，追加工具时仅更新卡片内容。展开后各条按原消息编号独立管理。 */
  private timelineKey(item: Message): string {
    const group = this.timelineRows.groups.get(item.id)
    return this.vm.threadId + ':' + (group && !group.expanded ? group.firstId : item.id)
  }

  /** 在原位置切换整组，连续追加工具调用不改变用户的展开选择。 */
  private toggleToolGroup(id: string): void {
    const groups = this.timelineRows.groups
    const group = groups.get(id)
    if (!group) return
    if (group.expanded) {
      this.openedTools = this.openedTools.filter(key => groups.get(key) !== group)
    } else {
      this.openedTools = this.openedTools.concat(group.firstId)
    }
    // 末尾的组打开后露出新增行，回看历史时不强制回到底部。
    if (!this.reading && group.lastId === this.lastMessage?.id) this.bottom()
  }

  /** 以最后一个共有的可见行定位。折叠工具按整组计算，较早的历史补页不算新增。 */
  private firstIncoming(preview: Detail): number {
    const cached = new Set<string>(preview.messages.map(row => row.id))
    const rows = this.timelineRows.items
    for (let index = rows.length - 1; index >= 0; index--) {
      if (cached.has(rows[index].id)) return index + 1
    }
    return 0
  }

  /** 根据真实行高把旧消息往上推，短列表已有空间时直接滑入。 */
  private makeRoom(preview: Detail, first: number): void {
    const version = this.scrollVersion
    if (!first) {
      // 新消息已超出缓存覆盖范围，不沿用旧页的行号。
      this.leavingPreview = preview
      this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseInOut, onFinish: () => {
        if (version !== this.scrollVersion) return
        this.enteringFrom = 0
        this.leavingPreview = undefined
        this.previewOffset = 0
        this.revealIncoming()
      } }, () => { this.previewOffset = -this.timelineHeight })
      return
    }
    this.enteringFrom = first
    // 实时首屏会在前面补齐历史和加载入口，先把共有行的末尾留在输入框上方。
    const header = Number(this.vm.detail.older)
    this.scroller.scrollToIndex(first - 1 + header, false, ScrollAlign.END)
    this.scrollJob = setTimeout(() => {
      if (this.scroller.isAtEnd()) {
        this.revealIncoming()
        return
      }
      this.liftingRows = true
      // 超长消息和连续更新可能使原目标离开可视区，限制等待时间。
      this.scrollJob = setTimeout(() => this.revealIncoming(), 330)
      this.scroller.scrollToIndex(this.timelineRows.items.length - 1 + header, true, ScrollAlign.END)
    }, 25)
  }

  /** 贴底后仅平移新增行，用户开始回看或切换会话会取消未完成的定位。 */
  private revealIncoming(): void {
    if (this.enteringFrom < 0) return
    this.liftingRows = false
    clearTimeout(this.scrollJob)
    this.scroller.scrollEdge(Edge.Bottom)
    this.scrollJob = setTimeout(() => {
      this.getUIContext().animateTo({ duration: 300, curve: Curve.EaseOut }, () => {
        this.enteringFrom = -1
      })
    }, 25)
  }

  /** 只把新增消息或助手继续生成的正文计作新内容，忽略用量及工具展开等刷新。 */
  @Monitor('vm.detail', 'vm.opening', 'vm.detailLive', 'vm.focusRequest')
  private updateScroll(): void {
    const key = this.vm.readingKey()
    const preview = this.showingPreview && this.vm.detailLive && this.vm.foreground && this.readingKey === key &&
      !this.reading && !this.older && !this.vm.focusRequest ? this.paintedPreview : undefined
    if (this.vm.opening || this.readingKey !== key || (this.showingPreview && this.vm.detailLive)) {
      this.cancelScroll()
      this.readingKey = ''
      this.firstVisible = 0
      this.lastMessage = undefined
      this.reading = false
      this.more = false
    }
    this.showingPreview = !this.vm.detailLive
    if (!key || this.vm.opening || this.vm.detail.id !== this.vm.threadId) return
    const rows = this.vm.detail.messages
    const tail = rows[rows.length - 1]
    const previous = this.lastMessage
    this.lastMessage = tail
    if (this.vm.focusRequest && this.vm.detailLive) {
      // 缓存不含可操作表单。只对本次点击定位一次，避免流式更新时反复抢回滚动位置。
      this.vm.focusRequest = false
      const id = this.vm.active()?.requestId
      const request = rows.find(m => (m.role === 'approval' || m.role === 'question') && (!id || m.id === id))
      if (request && tail) {
        this.cancelScroll()
        this.readingKey = key
        this.more = false
        this.history({ messageId: request.id, offset: 0, tailId: tail.id, tailLength: tail.text.length, more: false }, true)
        return
      }
    }
    if (!this.readingKey) {
      this.readingKey = key
      const saved = this.vm.readingPosition()
      if (saved && (tail || this.vm.detail.older)) {
        // 保留缓存范围以外的锚点，收到主机游标后再尝试补页。
        if (this.showingPreview && !rows.some(row => row.id === saved.messageId)) return
        this.more = saved.more || (!!tail && (tail.id !== saved.tailId ||
          (tail.role === 'assistant' && tail.text.length > saved.tailLength)))
        this.history(saved)
      } else if (tail) {
        const first = preview && preview.id === this.vm.threadId ? this.firstIncoming(preview) : -1
        if (preview && first >= 0 && first < this.timelineRows.items.length) {
          this.makeRoom(preview, first)
        } else {
          this.bottom()
        }
      }
      return
    }
    if (!tail || (this.older && !previous)) return
    const arrived = !previous || tail.id !== previous.id ||
      ((tail.role === 'assistant' || tail.role === 'plan') && tail.text !== previous.text)
    if (!arrived) return
    if (!this.reading) this.bottom()
    else if (!this.more) {
      this.more = true
      const saved = this.vm.readingPosition()
      if (saved) saved.more = true
    }
  }

  /** 切换会话清除选择器，阅读位置在新会话的首屏到达后单独处理。 */
  @Monitor('vm.threadId', 'vm.projectId')
  private reset(): void {
    if (this.editing) this.editor.stopEditing()
    this.commands = false
    this.extras = false
    this.queueOpen = false
    this.goalExpanded = false
    this.openedTools = []
  }

  /** 切回聊天页时可能已经有首屏数据。 */
  aboutToAppear(): void {
    this.watchSuggestion()
    this.updateScroll()
  }

  /** 避免异步滚动作用于已退出的页面。 */
  aboutToDisappear(): void {
    this.cancelSuggestion?.()
    this.cancelSuggestion = undefined
    this.suggestion = null
    this.cancelScroll()
    this.readingKey = ''
  }

  /** 取消排队的底部滚动和历史定位，已发出的历史请求仍由会话层处理。 */
  private cancelScroll(): void {
    clearTimeout(this.scrollJob)
    this.scrollVersion++
    this.paintedPreview = undefined
    this.leavingPreview = undefined
    this.enteringFrom = -1
    this.liftingRows = false
    this.previewOffset = 0
    this.older = false
  }

  /** 以首条可见消息和行内偏移为锚点，列表首行可能是历史加载按钮。 */
  private visiblePosition(): ReadingPosition | undefined {
    const header = Number(this.vm.detail.older)
    const index = Math.max(header, this.firstVisible)
    const row = this.timelineRows.items[index - header]
    if (!row || !this.lastMessage || this.readingKey !== this.vm.readingKey()) return undefined
    const rect = this.scroller.getItemRect(index)
    return { messageId: row.id, offset: rect.y, tailId: this.lastMessage.id,
      tailLength: this.lastMessage.text?.length ?? 0, more: this.more }
  }

  /** 仅在滚动停稳或首行改变时记录，翻页重排期间不覆盖原位置。 */
  private savePosition(): void {
    if (!this.reading || this.older) return
    const position = this.visiblePosition()
    if (position) this.vm.rememberReading(position)
  }

  /** 到达末尾后重新跟随实时内容。 */
  private reachedEnd(): void {
    if (this.older || this.showingPreview || !this.readingKey || this.readingKey !== this.vm.readingKey()) return
    this.reading = false
    this.more = false
    this.vm.rememberReading()
  }

  /** 等待本帧内容高度更新后贴底。缓存过渡期间由新行入场统一校准位置。 */
  private bottom(): void {
    if (this.leavingPreview || this.enteringFrom >= 0) return
    this.cancelScroll()
    this.reachedEnd()
    if (this.showingPreview && !this.vm.detailLive) this.paintedPreview = this.vm.detail
    this.scrollJob = setTimeout(() => {
      if (!this.reading && this.vm.detail.messages.length && this.readingKey === this.vm.readingKey()) {
        this.scroller.scrollEdge(Edge.Bottom)
      }
    }, 25)
  }

  /** 普通阅读最多补一页。待办直达等待标题完成测量，并在请求已被电脑处理时回到消息末尾。 */
  private async history(saved?: ReadingPosition, focusRequest: boolean = false): Promise<void> {
    if (this.older) return
    const anchor = saved ?? this.visiblePosition()
    this.cancelScroll()
    const version = this.scrollVersion
    this.older = true
    this.reading = true
    try {
      if (this.vm.detailLive && this.vm.detail.older && (!saved || !this.vm.detail.messages.some(row => row.id === saved.messageId))) {
        await this.vm.session?.older()
      }
      // 等待 Repeat 收到新增行，再按最新索引定位。
      await new Promise<void>(resolve => { setTimeout(() => resolve(), 25) })
      if (version !== this.scrollVersion || this.readingKey !== this.vm.readingKey()) return
      if (!this.vm.detail.messages.length) return
      // 旧锚点可能落在折叠的工具调用中，补页后按当前可见的最新一条定位。
      const group = anchor ? this.timelineRows.groups.get(anchor.messageId) : undefined
      const visibleId = group && !group.expanded ? group.lastId : anchor?.messageId
      const pos = this.timelineRows.items.findIndex(row => row.id === visibleId)
      if (pos < 0 && focusRequest) this.bottom()
      else if (pos < 0) this.scroller.scrollToIndex(0, false, ScrollAlign.START)
      else if (anchor) {
        const index = pos + Number(this.vm.detail.older)
        const offset = focusRequest ? this.topInset + this.headerHeight + 12 : anchor.offset
        this.scroller.scrollToIndex(index, false, ScrollAlign.START, { extraOffset: LengthMetrics.vp(-offset) })
        // 列表的内边距和虚拟列表重新测量都会影响首行高度，布局后只校准一次。
        await new Promise<void>(resolve => { setTimeout(() => resolve(), 32) })
        if (version !== this.scrollVersion || this.readingKey !== this.vm.readingKey()) return
        const rect = this.scroller.getItemRect(index)
        const drift = rect.y - offset
        console.debug('codex-历史定位 目标行=' + index + ' 预期位置=' + offset + ' 实际位置=' + rect.y + ' 高度=' + rect.height)
        if (rect.height > 0 && Math.abs(drift) > 0.5) this.scroller.scrollBy(0, drift)
      }
    } catch (e) {
      if (version === this.scrollVersion && this.readingKey === this.vm.readingKey()) this.vm.ui.error = (e as Error).message
    } finally {
      if (version === this.scrollVersion) {
        this.older = false
        // 短请求通常已经在末尾，提交后仍跟随主机回复。长表单停在请求开头供用户填写。
        if (focusRequest && this.vm.detail.messages.length && this.scroller.isAtEnd()) this.reachedEnd()
      }
    }
  }

  /** 执行计划前保留原文引用，不覆盖正在编辑的草稿。 */
  private plan(text: string): void {
    if (!text) {
      this.getUIContext().getFocusController().requestFocus('composer')
      return
    }
    if (this.vm.draftLocked || this.vm.sending || this.uploading || this.vm.draft.trim() || this.vm.attachments !== '[]') {
      this.vm.ui.error = '请先处理当前草稿，再确认计划'
      return
    }
    const choice = copyChoice(this.vm.selection)
    choice.plan = false
    this.vm.selectChoice(choice)
    this.vm.setDraft('按这个计划实施。')
    this.vm.send(false,text)
  }

  /** 只允许跳转到已勾选主机的已知会话，消息链接不会发起配对或恢复归档。 */
  private followThread(id: string, environmentId: string): void {
    const peer = this.vm.ui.member(environmentId)
    if (!peer) {
      this.vm.ui.error = '请先选择此会话所属的电脑'
      return
    }
    const target = peer.shell.threads.find((item: Thread) => item.id === id)
    if (!target || target.archived) {
      this.vm.ui.error = target ? '此会话已归档，请在会话列表中恢复' : '当前主机未找到此会话'
      return
    }
    if (peer !== this.vm || id !== this.vm.threadId) peer.open(id)
  }

  /** 停止仅针对当前主机确认的那次运行。 */
  private async stop(): Promise<void> {
    if (this.stopping || !this.vm.canInteract) return
    this.stopping = true
    try {
      await this.vm.session?.stop(this.vm.threadId)
    } catch (e) {
      this.vm.ui.error = (e as Error).message
    } finally {
      this.stopping = false
    }
  }

  /** 异步选取完成后检查当前草稿身份，避免将附件加进另一会话。 */
  private async add(kind: string): Promise<void> {
    const transport = this.vm.transport
    if (!transport || this.uploading || this.vm.draftLocked) return
    const currentDraft = this.vm.captureDraft()
    this.uploading = true
    this.extras = false
    try {
      const json = await chooseAttachments(this.getUIContext().getHostContext() as common.UIAbilityContext, transport,kind)
      if (!currentDraft()) return
      const files = JSON.parse(this.vm.attachments) as ChatAttachment[]
      this.vm.setFiles(JSON.stringify(files.concat(JSON.parse(json) as ChatAttachment[])))
    } catch (e) {
      if (currentDraft()) this.vm.ui.error = (e as Error).message || '附件读取失败'
    } finally {
      this.uploading = false
    }
  }

  /** 主机回传的目标在会话内单独展示，不随时间线翻页消失。 */
  private goalStatus(): string {
    switch (this.currentThread?.goal?.status) {
      case 'active': return this.running ? '进行中' : '已设置'
      case 'paused': return '已暂停'
      case 'blocked': return '受阻'
      case 'usage_limited': return '用量受限'
      case 'budget_limited': return '预算受限'
      case 'complete': return '已完成'
      default: return '目标'
    }
  }

  /** 只展示服务商确实上报的目标用量，不把会话上下文大小当作目标预算。 */
  @Computed
  get goalUsage(): string {
    const goal = this.currentThread?.goal
    if (!goal) return ''
    const parts: string[] = []
    if (goal.timeUsedSeconds !== undefined) {
      const seconds = goal.timeUsedSeconds
      parts.push((seconds >= 60 ? Math.floor(seconds / 60) + ' 分 ' : '') + seconds % 60 + ' 秒')
    }
    if (goal.tokensUsed !== undefined) {
      parts.push(String(goal.tokensUsed) + (goal.tokenBudget != null ? ' / ' + goal.tokenBudget : '') + ' tokens')
    }
    if (goal.checks !== undefined) parts.push('检查 ' + goal.checks + ' 次')
    return parts.join(' · ')
  }

  /** 目标命令会影响当前任务，发送前说明主机将如何处理输入。 */
  @Computed
  get commandHint(): string {
    const text = this.vm.draft.trim()
    const goal = /^\/goal(?:\s|$)/.test(text)
    const compact = text.toLowerCase() === '/compact'
    if (!goal && !compact) return ''
    if (this.vm.attachments !== '[]') return '含附件时会作为普通消息发送'
    const provider = this.vm.selection.provider
    if (!this.vm.session?.slashCommands(provider).includes(compact ? '/compact' : '/goal')) {
      return '当前服务商未声明支持此命令'
    }
    if (compact) return this.running ? '压缩命令会排队，等待当前任务结束' : '压缩当前会话的上下文'
    const argument = text.slice(5).trim().toLowerCase()
    const thread = this.vm.active()
    const driver = thread?.selection.provider === provider ? thread?.goalDriver : undefined
    if (driver === 'antigravity' && ['', 'edit', 'clear', 'pause', 'resume'].includes(argument)) {
      return 'Antigravity 仅支持 /goal 目标内容'
    }
    if (driver === 'claudeAgent' && (argument === 'pause' || argument === 'resume')) {
      return 'Claude 不支持暂停或恢复目标'
    }
    if (driver === 'codex' && /^edit\s/.test(argument)) return '修改目标请直接输入 /goal 新目标内容'
    if (driver === 'codex' && argument === 'pause') {
      return this.running ? '立即补充会停止当前轮次并暂停目标' : '发送后暂停目标，保留当前进度'
    }
    if (driver === 'codex' && argument === 'resume') return '发送后继续执行当前目标'
    if (driver === 'codex' && argument === 'clear') {
      return this.running ? '立即补充会停止当前轮次并清除目标' : '发送后清除目标，保留会话记录'
    }
    if (!argument || argument === 'edit') return '输入 /goal 目标内容可设置或修改目标'
    if (this.running) return '立即发送目标命令可能停止当前任务'
    return ''
  }

  /** 目标控制沿用主机的 /goal 协议，先将命令放进输入框供用户确认。 */
  private goalCommand(action: string): void {
    if (this.vm.draft || this.vm.attachments !== '[]' || this.vm.draftLocked || this.vm.sending) {
      this.vm.ui.error = '请先处理输入框中的消息和附件'
      return
    }
    if (this.vm.active()?.selection.provider !== this.vm.selection.provider) {
      this.vm.ui.error = '请先切回当前目标的服务商实例'
      return
    }
    this.vm.setDraft('/goal ' + action)
    this.goalExpanded = false
    this.getUIContext().getFocusController().requestFocus('composer')
  }

  /** 主机连接和执行状态来自当前会话，空闲时把空间留给项目与模型信息。 */
  @Computed
  get activityLabel(): string {
    if (this.vm.status !== 'online') {
      if (this.vm.status === 'connecting') return '连接中'
      return !this.vm.detailLive && this.vm.detail.messages.length ? '离线预览' : '离线'
    }
    if (!this.vm.canInteract) return '正在同步'
    if (this.currentThread?.status === 'waiting') return '等待操作'
    if (this.currentThread?.status === 'running') return '运行中'
    if (this.currentThread?.status === 'failed') return '执行失败'
    return ''
  }

  /** 修改和清除只填入待确认的目标命令，保持原有发送前检查。 */
  @Builder
  private goalIcon(clear: boolean) {
    Button({ type: ButtonType.Circle }) {
      SymbolGlyph(clear ? $r('sys.symbol.trash') : $r('sys.symbol.square_and_pencil'))
        .fontSize(17).fontColor([clear ? $r('app.color.red') : $r('app.color.text')])
    }.width(34).height(34).backgroundColor(clear ? $r('app.color.dangerBg') : $r('app.color.tile'))
      .border({ width: 0.6, color: clear ? $r('app.color.redLine') : $r('app.color.line') })
      .accessibilityText(clear ? '清除目标' : '修改目标')
      .onClick(() => this.goalCommand(clear ? 'clear' : this.currentThread?.goal?.objective ?? ''))
  }

  /** 活动状态与副标题共用一行，给窄屏上的会话标题留出足够空间。 */
  @Computed
  get activityColor(): Resource {
    if (this.vm.status !== 'online' || this.currentThread?.status === 'waiting') return $r('app.color.orange')
    return this.currentThread?.status === 'failed' ? $r('app.color.red') : $r('app.color.blue')
  }

  /** 右侧已打开工作区时，点击同一个按钮即可收起。 */
  private toggleWorkspace(): void {
    if (this.vm.workspace) this.vm.workspace = false
    else this.vm.inspect()
  }

  /** 只有中屏原先有直达网页的入口，右侧工作区在所有断点都可独立开关。 */
  @Builder
  private workspaceButtons() {
    if (this.vm.ui.width >= 600 && this.vm.ui.width < 840 && this.paneWidth >= 380) {
      IconBtn({ luminous: true, icon: $r('sys.symbol.worldclock'), diameter: 36,
        label: '网页', action: () => this.vm.inspect('', 0, 'web') })
    }
    IconBtn({ luminous: true, icon: $r('sys.symbol.rectangle_righthalf_inset_filled'), diameter: 36,
      label: this.vm.workspace ? '收起工作区' : '工作区', selected: this.vm.workspace,
      action: () => this.toggleWorkspace() })
  }

  /** 紧凑栏优先显示模型和推理强度，点按仍可查看完整实例。 */
  @Builder
  private modelTitle() {
    Row({ space: 4 }) {
      Text(this.paneWidth < 600 ? this.shortModel : this.vm.modelLabel(this.vm.selection))
        .fontSize(12).fontWeight(FontWeight.Medium).fontColor($r('app.color.text'))
        .constraintSize({ maxWidth: this.paneWidth >= 600 ? 210 : 172 })
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      SymbolGlyph($r('sys.symbol.chevron_down')).fontSize(10).fontColor([$r('app.color.muted')])
    }.height(36).padding({ left: 10, right: 9 })
  }

  /** 标题展示会话名，副标题按实际宽度在项目和模型间切换。 */
  @Builder
  private sessionTitle() {
    Column({ space: 2 }) {
      Text(this.currentThread?.title || this.vm.shell.projects.find(p => p.id === this.vm.projectId)?.name || '新会话')
        .width('100%').fontSize(this.paneWidth < 350 ? 15 : 16).fontWeight(FontWeight.Bold)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).fontColor($r('app.color.text'))
      Row({ space: 5 }) {
        Row().width(6).height(6).borderRadius(3).backgroundColor(this.activityColor)
          .shadow({ radius: 4, color: this.activityLabel ? this.activityColor : $r('app.color.blueLine') })
        if (this.activityLabel) {
          Text(this.activityLabel).fontSize(11).fontWeight(FontWeight.Medium).fontColor(this.activityColor).maxLines(1)
          Row().width(1).height(10).backgroundColor($r('app.color.activeLine'))
        }
        if (this.wideHeader) {
          Text((this.vm.ui.members.length > 1 ? this.vm.displayName + ' · ' : '') +
            (this.vm.shell.projects.find(p => p.id === this.vm.projectId)?.name || this.vm.current?.label || '无项目会话') +
            (this.currentThread?.branch ? ' · ' + this.currentThread?.branch : ''))
            .fontSize(11).fontColor($r('app.color.muted')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
        } else {
          Row({ space: 4 }) {
            Text((this.vm.ui.members.length > 1 ? this.vm.displayName + ' · ' : '') + this.shortModel).fontSize(11).fontColor($r('app.color.muted'))
              .flexShrink(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            SymbolGlyph($r('sys.symbol.chevron_down')).fontSize(10).fontColor([$r('app.color.hint')])
          }.layoutWeight(1)
        }
      }.width('100%')
    }.alignItems(HorizontalAlign.Start).width('100%').padding({ left: 11, right: 9, top: 4, bottom: 4 })
      .focusable(true).defaultFocus(true)
      .onClick(() => { this.vm.ui.overlay = 'model' })
  }

  /** 只有标题操作位于系统标题区，正文遮挡和摘要轨独立布局。 */
  @Builder
  private titleRow() {
    Row({ space: 7 }) {
      if (this.vm.ui.width < 600) {
        IconBtn({ luminous: true, icon: $r('sys.symbol.chevron_left'), label: '返回会话列表',
          diameter: 36, action: () => this.vm.leave() })
      } else if (this.vm.ui.width < 840) {
        IconBtn({ luminous: true, icon: $r('sys.symbol.rectangle_lefthalf_inset_filled'), diameter: 36,
          label: this.vm.ui.collapsed ? '展开侧栏' : '收起侧栏', selected: !this.vm.ui.collapsed,
          action: () => this.vm.ui.collapsed = !this.vm.ui.collapsed })
      }
      GlassPanel({ title: true, radius: 22, content: (): void => this.sessionTitle() }).layoutWeight(1)
      if (this.wideHeader) {
        GlassPanel({ title: true, radius: 18, content: (): void => this.modelTitle() })
          .accessibilityText('选择模型，' + this.vm.modelLabel(this.vm.selection))
          .onClick(() => { this.vm.ui.overlay = 'model' })
      }
      this.workspaceButtons()
    }.width('100%').height(58).padding({ left: 12, right: 12 })
  }

  /** 任务、分叉和文件入口共用一行，文件点击后由工作区按真实检查点展示统计。 */
  @Builder
  private shortcut(icon: Resource, label: string, action: () => void) {
    Row({ space: 5 }) {
      SymbolGlyph(icon).fontSize(13).fontColor([$r('app.color.muted')])
      Text(label).fontSize(12).fontWeight(FontWeight.Medium).fontColor($r('app.color.muted'))
        .constraintSize({ maxWidth: Math.min(218, this.paneWidth * 0.46) })
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(10).fontColor([$r('app.color.hint')])
    }.height(29).padding({ left: 10, right: 8 }).borderRadius(15)
      .backgroundColor($r('app.color.glassPanel')).border({ width: 0.7, color: $r('app.color.line') })
      .onClick(action)
  }

  /** 展开只影响当前会话，目标控制始终先填入输入框，让用户确认后发送。 */
  @Builder
  private goalDetails() {
    Column({ space: 6 }) {
      Row({ space: 6 }) {
        Text(this.goalStatus()).fontSize(12).fontWeight(FontWeight.Medium).fontColor($r('app.color.blue'))
        Text(this.goalUsage).fontSize(12).fontColor($r('app.color.muted')).layoutWeight(1)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        IconBtn({ icon: $r('sys.symbol.xmark'), diameter: 28, label: '收起目标', action: () => this.goalExpanded = false })
      }.width('100%')
      Scroll() {
        Column({ space: 4 }) {
          Text(this.currentThread?.goal?.objective ?? '').width('100%').fontSize(14)
            .lineHeight(21).fontColor($r('app.color.text')).copyOption(CopyOptions.LocalDevice)
          if (this.currentThread?.goal?.lastCheck) {
            Text(this.currentThread?.goal?.lastCheck ?? '').fontSize(12).fontColor($r('app.color.muted')).width('100%')
          }
        }.width('100%')
      }.constraintSize({ maxHeight: this.shortPage ? 48 : 104 }).width('100%')
      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
        if (this.currentThread?.goalDriver !== 'antigravity' && this.currentThread?.goalDriver !== 'claudeAgent') {
          if (this.currentThread?.goal?.status === 'active') {
            Chip({ label: '暂停目标', action: () => this.goalCommand('pause') })
          } else if (!this.running && this.currentThread?.goal?.status !== 'complete') {
            Chip({ label: '继续目标', action: () => this.goalCommand('resume') })
          }
        }
        this.goalIcon(false)
        if (this.currentThread?.goalDriver !== 'antigravity') {
          this.goalIcon(true)
        }
      }.width('100%')
    }.width('100%').padding({ left: 14, right: 14, top: 5, bottom: 8 })
      .backgroundColor($r('app.color.panel')).borderRadius(16)
      .border({ width: 0.7, color: $r('app.color.blueLine') })
  }

  /** 长任务标题只占一枚胶囊，其他入口可水平滚动，不再逐项叠加标题高度。 */
  @Builder
  private headerBar() {
    LuminousTitle({ barHeight: 58, content: (): void => this.titleRow() })
    if (this.currentThread?.goal || this.childrenThreads || this.currentThread?.parentId || this.hasChanges) {
      Scroll() {
        Row({ space: 6 }) {
          if (this.currentThread?.goal) {
            Row({ space: 5 }) {
              SymbolGlyph($r('sys.symbol.scope')).fontSize(14).fontColor([$r('app.color.blue')])
              Text('目标 · ' + (this.currentThread?.goal?.objective || this.goalStatus()))
                .fontSize(12).fontWeight(FontWeight.Medium).fontColor($r('app.color.blue'))
                .constraintSize({ maxWidth: Math.min(224, this.paneWidth * 0.45) })
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              SymbolGlyph(this.goalExpanded ? $r('sys.symbol.chevron_up') : $r('sys.symbol.chevron_down'))
                .fontSize(10).fontColor([$r('app.color.blue')])
            }.height(29).padding({ left: 10, right: 8 }).borderRadius(15)
              .backgroundColor($r('app.color.tint')).border({ width: 0.7, color: $r('app.color.blueLine') })
              .onClick(() => this.goalExpanded = !this.goalExpanded)
              .accessibilityDescription(this.goalExpanded ? '收起目标操作' : '展开目标操作')
          }
          if (this.currentThread?.parentId) {
            this.shortcut($r('sys.symbol.arrowshape_turn_up_left'), this.currentThread?.forked ? '返回原会话' : '返回主任务',
              () => this.vm.open(this.currentThread?.parentId ?? ''))
          }
          if (this.hasChanges) {
            this.shortcut($r('sys.symbol.doc_text'), '文件变更', () => this.vm.inspect('', 0, 'diff'))
          }
          if (this.childrenThreads) {
            ForEach(this.childrenThreads, (t: Thread) => {
              this.shortcut($r('sys.symbol.person_2'),
                (t.forked ? '分叉 · ' : t.status === 'running' ? '运行中 · ' : '子任务 · ') + t.title,
                () => this.vm.open(t.id))
            }, (t: Thread) => t.id + t.status + t.title)
          }
        }.padding({ top: 2, bottom: 5, left: 12, right: 12 })
      }.scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off).width('100%').align(Alignment.Start)
    }
    if (this.goalExpanded && this.currentThread?.goal) {
      Column() { this.goalDetails() }.width('100%').padding({ left: 12, right: 12, top: 2 })
    }
  }

  /** 仅在标题下方淡化滚过的文字，键盘或目标卡展开时不超出列表高度。 */
  @Computed
  get fadeEnd(): number {
    return Math.min(1, (this.headerHeight + this.topInset) / Math.max(1, this.timelineHeight))
  }

  /** 输入区占用滚动内容的尾距。极矮窗口中避免首尾偏移之和超出列表高度而被系统清零。 */
  @Computed
  get messageEnd(): number {
    return Math.min(this.composerHeight + 10, Math.max(0, this.timelineHeight - this.topInset - this.headerHeight - 13))
  }

  /** 键盘压缩窗口或输入区变高时，只让正在跟随最新消息的列表重新贴底。 */
  private followEnd(): void {
    if (!this.reading && !this.older && this.readingKey && this.vm.detail.messages.length) this.bottom()
  }

  /** 以稳定消息编号复用表单，实时替换仅更新变动的消息对象。 */
  @Builder
  private timeline() {
    Stack({ alignContent: Alignment.Bottom }) {
      if (this.vm.readingDetailCache) {
        Blank()
      } else if (this.vm.opening) {
        Scroll() { LoadingRows({ chat: true }) }.padding({ top: this.headerHeight + this.topInset + 14,
          left: 14, right: 14, bottom: this.messageEnd }).align(Alignment.Top)
      } else if (!this.vm.detail.messages.length && !this.vm.detail.older) {
        Column({ space: 11 }) {
          Stack() {
            SymbolGlyph($r('sys.symbol.message_on_message')).fontSize(32).fontColor([$r('app.color.blue')])
          }.width(68).height(68).backgroundColor($r('app.color.tint')).borderRadius(23)
            .border({ width: 0.7, color: $r('app.color.blueLine') })
          Text(!this.vm.threadId ? '开始新会话' : this.vm.detailLive ? '这条会话还没有消息' : '本机暂无这条会话的缓存')
            .fontSize(19).fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text'))
          Text(this.vm.cwd() || '无项目会话').fontSize(13).fontColor($r('app.color.hint')).maxLines(3).textAlign(TextAlign.Center)
          Chip({ label: this.vm.modelLabel(this.vm.selection), action: () => this.vm.ui.overlay = 'model' })
        }.width('100%').padding({ left: 18, right: 18, top: this.headerHeight + this.topInset + 18, bottom: this.messageEnd + 8 })
          .height('100%').justifyContent(FlexAlign.Center)
      } else {
        List({ scroller: this.scroller, space: 10 }) {
          if (!this.leavingPreview && this.vm.detail.older) {
            ListItem() {
              Chip({ label: this.older ? '加载中…' : '查看更早的消息', disabled: this.older || !this.vm.detailLive,
                action: () => this.history() })
            }
          }
          Repeat<Message>(this.timelineRows.items).each((row: RepeatItem<Message>) => {
            ListItem() {
              Column({ space: 6 }) {
                MessageCard({ source: row.item, fontSizeValue: this.vm.ui.font, expandedTools: this.vm.ui.expandedTools,
                  modeName: modeLabel(this.vm.selection.mode), latest: row.index === this.timelineRows.items.length - 1,
                  sourceGroup: this.timelineRows.groups.get(row.item.id),
                  onToggleToolGroup: (id: string) => this.toggleToolGroup(id),
                  busy: this.vm.responding || this.vm.sending || !this.vm.canInteract,
                  onRespond: (id: string, decision: string, json: string) => this.vm.answer(id,decision,json),
                  onFile: (path: string,line: number) => this.vm.inspect(path,line),
                  onPlan: (text: string) => this.plan(text),
                  onAgent: (id: string) => this.vm.open(id),
                  onThreadLink: (id: string, env: string) => this.followThread(id, env),
                  onOutput: (id: string,expanded: boolean) => this.vm.session?.watchOutput(this.vm.threadId,id,expanded) })
                if (row.item.attachmentsJson) {
                  Attachments({ json: row.item.attachmentsJson, transport: this.vm.detailLive ? this.vm.transport : null })
                }
                if (row.item.mcpServer && row.item.mcpThreadId === this.vm.threadId) {
                  McpSignIn({ session: this.vm.session, threadId: this.vm.threadId, server: row.item.mcpServer,
                    providerThreadId: row.item.mcpProviderThreadId ?? '', noticeAt: row.item.mcpNoticeAt ?? 0,
                    messageId: row.item.id })
                }
              }.width('100%')
                .translate({ x: this.enteringFrom >= 0 && row.index >= this.enteringFrom ? -this.paneWidth : 0 })
            }
          }).key((m: Message) => this.timelineKey(m)).virtualScroll({ reusable: false })
        }.width('100%').height('100%').constraintSize({ maxWidth: 920 })
          .translate({ y: this.previewOffset })
          .padding({ left: this.paneWidth >= 620 ? 24 : 14, right: this.paneWidth >= 620 ? 24 : 14 })
          .contentStartOffset(this.topInset + this.headerHeight + 12)
          .contentEndOffset(this.messageEnd)
          .onAttach(() => {
            // 首次布局就从末尾展示，避免等待下一帧校准高度时先露出最早一条消息。
            if (!this.reading && !this.older && !this.vm.focusRequest && !this.vm.readingPosition()) {
              this.scroller.scrollEdge(Edge.Bottom)
            }
          })
          .linearGradientBlur(32, { fractionStops: [[1, 0], [1, this.fadeEnd * 0.85], [0, this.fadeEnd]],
            direction: GradientDirection.Bottom })
          .onAreaChange((before: Area, after: Area) => {
            if (Number(before.height) > Number(after.height) && Number(after.height) > 0) this.followEnd()
          })
          .onScrollIndex((start: number) => {
            this.firstVisible = start
            // 新内容超过一屏时，旧行移出后直接定位新末尾，不让空白行继续滚过。
            if (this.liftingRows && start >= this.enteringFrom + Number(this.vm.detail.older)) {
              this.revealIncoming()
            }
            this.savePosition()
          })
          .onScrollStop(() => this.savePosition())
          .onWillScroll((offset: number, state: ScrollState, source: ScrollSource) => {
            if (state === ScrollState.Idle || source === ScrollSource.EDGE_EFFECT ||
              source === ScrollSource.SCROLLER || source === ScrollSource.SCROLLER_ANIMATION) return
            if ((offset < 0 && !this.reading) || this.older) {
              this.cancelScroll()
              this.reading = true
            }
          })
          .onReachEnd(() => {
            if (this.liftingRows) this.revealIncoming()
            this.reachedEnd()
          })
        if (this.more) {
          Chip({ label: '有新消息 ↓', active: true, action: () => this.bottom() }).margin({ bottom: this.messageEnd })
        }
      }
    }.height('100%').width('100%')
  }

  /** 添加附件和引用文件均由用户选择。 */
  @Builder
  private attachmentsBar() {
    if (this.extras && !this.vm.draftLocked) {
      Scroll() {
        Row({ space: 7 }) {
          Chip({ label: '图片', action: () => this.add('photo') })
          Chip({ label: '拍照', action: () => this.add('camera') })
          Chip({ label: '文件', action: () => this.add('file') })
          PasteButton({ text: PasteDescription.PASTE, icon: PasteIconStyle.LINES, buttonType: ButtonType.Capsule })
            .height(34).width(86).fontSize(13).iconColor($r('app.color.text')).fontColor($r('app.color.text'))
            .backgroundColor($r('app.color.surface')).onClick((_e: ClickEvent,r: PasteButtonOnClickResult) => {
              if (r === PasteButtonOnClickResult.SUCCESS) this.add('paste')
            })
        }
      }.scrollable(ScrollDirection.Horizontal).width('100%')
    }
    if (this.commands && !this.vm.draftLocked) {
      Scroll() {
        Row({ space: 7 }) {
          if (!this.vm.session?.slashCommands(this.vm.selection.provider).length) {
            Text('当前服务商暂无快捷命令').fontSize(13).fontColor($r('app.color.muted'))
          }
          ForEach(this.vm.session?.slashCommands(this.vm.selection.provider) ?? [], (cmd: string) => {
            Chip({ label: cmd, action: () => {
              if (this.vm.draftLocked) return
              this.vm.setDraft(cmd + ' ' + this.vm.draft.replace(/^\//, ''))
              this.commands = false
              this.getUIContext().getFocusController().requestFocus('composer')
            } })
          })
        }
      }.scrollable(ScrollDirection.Horizontal).width('100%')
    }
    if (this.uploading) {
      Text('正在上传附件…').fontColor($r('app.color.blue')).fontSize(13)
    }
    if (this.commandHint) {
      Text(this.commandHint).width('100%').fontColor($r('app.color.muted')).fontSize(12)
    }
    if (this.vm.attachments !== '[]') {
      Attachments({ json: this.vm.attachments, editable: !this.vm.draftLocked, transport: this.vm.transport,
        onRemove: (json: string) => this.vm.setFiles(json) })
    }
  }

  /** 队列显示首条待发内容，展开后可上下滚动查看完整队列。 */
  @Builder
  private queueStrip() {
    Column({ space: 5 }) {
      Row({ space: 7 }) {
        SymbolGlyph($r('sys.symbol.clock')).fontSize(13).fontColor([$r('app.color.blue')])
        Text('排队中 (' + this.vm.detail.queue.length + ')').fontSize(12).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.blue'))
        Text(this.queueOpen ? '' : this.vm.detail.queue[0]?.text || '附件消息').layoutWeight(1).maxLines(1)
          .fontSize(12).fontColor($r('app.color.blue')).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.queueOpen ? '收起' : '查看').fontWeight(FontWeight.Bold).fontSize(12).fontColor($r('app.color.blue'))
      }.width('100%').height(29).onClick(() => { this.queueOpen = !this.queueOpen })
      if (this.queueOpen) {
        Scroll() {
          Column({ space: 4 }) {
            ForEach(this.vm.detail.queue, (item: QueuedMessage) => {
              Row({ space: 6 }) {
                Text(item.text || '附件消息').layoutWeight(1).fontSize(13).lineHeight(20)
                  .fontColor($r('app.color.text')).copyOption(CopyOptions.LocalDevice)
                if (item.editable) {
                  IconBtn({ icon: $r('sys.symbol.square_and_pencil'), label: '编辑排队消息', diameter: 30,
                    action: () => {
                      this.editor.stopEditing()
                      this.vm.beginQueueEdit(item)
                    } }).enabled(this.vm.canInteract)
                }
              }.width('100%').alignItems(VerticalAlign.Top)
            }, (item: QueuedMessage) => JSON.stringify([item.runId, item.userMessageId, item.text,
              item.revision, item.provider, item.editable]))
          }.width('100%')
        }.width('100%').constraintSize({ maxHeight: this.shortPage ? 70 : 146 }).margin({ bottom: 6 })
      }
    }.width('100%').padding({ left: 9, right: 9 }).backgroundColor($r('app.color.tint')).borderRadius(11)
      .border({ width: 0.65, color: $r('app.color.blueLine') })
  }

  /** 仅订阅已同步的前台会话，主机未开启建议时保持普通输入。 */
  @Computed
  get suggestionEpoch(): number {
    return this.vm.ui.promptSuggestions && this.vm.foreground && this.vm.canInteract && this.vm.threadId &&
      this.vm.detail.id === this.vm.threadId ? this.vm.shell.suggestionEpoch ?? 0 : 0
  }

  /** 换线、切换会话和关闭开关时取消旧订阅，不随流式消息或每次键入重订。 */
  @Monitor('suggestionEpoch', 'vm.threadId', 'vm.transport')
  private watchSuggestion(): void {
    this.cancelSuggestion?.()
    this.cancelSuggestion = undefined
    this.suggestion = null
    if (!this.suggestionEpoch) return
    this.cancelSuggestion = this.vm.session?.subscribeSuggestion(this.vm.threadId, (offer: PromptSuggestion | null) => {
      this.suggestion = offer
    })
  }

  /** 空格也属于正常输入，只有完全空白且无附件的编辑框可接受建议。 */
  @Computed
  get offered(): PromptSuggestion | null {
    const offer = this.suggestion
    if (!offer || !this.suggestionEpoch || this.vm.draft.length || this.vm.attachments !== '[]' ||
      this.vm.draftLocked || this.vm.sending || this.vm.responding || this.uploading || this.commands ||
      this.vm.detail.queue.length || this.vm.detail.compacting || this.vm.active()?.status !== 'idle') return null
    return this.vm.session?.canSuggest(this.vm.threadId, offer.runId) ? offer : null
  }

  /** 长按和右键只填入草稿，等编辑器收到新文本再移动光标。 */
  private fillSuggestion(offer: PromptSuggestion): void {
    const id = this.vm.threadId
    if (offer !== this.offered || !this.vm.session?.canSuggest(id, offer.runId)) return
    this.vm.setDraft(offer.text)
    this.getUIContext().getFocusController().requestFocus('composer')
    setTimeout(() => {
      if (this.vm.threadId === id && this.vm.draft === offer.text) this.editor.caretPosition(offer.text.length)
    }, 0)
    try {
      vibrator.startVibration({ type: 'time', duration: 35 }, { usage: 'touch' }).catch(() => {})
    } catch {
      // 无振动能力的设备仍可正常编辑。
    }
  }

  /** 编辑区右侧保留权限和用量入口，建议文字只负责展示，点击直接落到输入框。 */
  @Builder
  private inputArea() {
    Row({ space: 7 }) {
      Stack({ alignContent: Alignment.TopStart }) {
        if (this.offered) {
          Column({ space: 3 }) {
            Text(this.offered.text).fontSize(15).fontColor($r('app.color.hint')).maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
            Text('长按填入').fontSize(11).fontColor($r('app.color.muted')).maxLines(1)
              .padding({ left: 6, right: 6, top: 2, bottom: 2 }).borderRadius(8).backgroundColor($r('app.color.tile'))
          }.alignItems(HorizontalAlign.Start).padding({ left: 4, top: 3 }).width('100%').hitTestBehavior(HitTestMode.None)
        }
        TextArea({ text: this.vm.draft, controller: this.editor,
          placeholder: this.offered ? '' : this.running ? '输入补充指令…' : this.paneWidth < 370 ? '发送消息…' :
            this.paneWidth < 490 ? '发送消息、@ 文件或 / 命令' : '发送消息，@ 引用文件，/ 快捷命令' })
          .id('composer').fontSize(15).fontColor($r('app.color.text')).placeholderColor($r('app.color.hint'))
          .backgroundColor(Color.Transparent).padding({ left: 3, right: 0, top: 3, bottom: 4 }).width('100%')
          // 让原生输入框覆盖换行后的提示，长按文字和提示都能填入。
          .height(this.offered ? LayoutPolicy.matchParent : undefined)
          .constraintSize({ minHeight: this.shortPage ? 32 : 38, maxHeight: this.shortPage ? 68 : 126 })
          .enableKeyboardOnFocus(!this.vm.opening).onEditChange((active: boolean) => { this.editing = active })
          .enabled(!this.vm.draftLocked)
          .onChange((text: string) => {
            if (this.vm.draftLocked) return
            this.vm.setDraft(text)
            this.commands = text === '/'
            if (text.endsWith('@') && this.vm.cwd()) this.vm.ui.overlay = 'files'
          })
          .gestureModifier(new SuggestionGesture(this.offered, (offer: PromptSuggestion) => this.fillSuggestion(offer)))
          .onMouse((event: MouseEvent) => {
            if (event.button === MouseButton.Right && event.action === MouseAction.Press && this.offered) {
              event.stopPropagation()
              this.fillSuggestion(this.offered)
            }
          })
      }.layoutWeight(1).height(this.offered ? LayoutPolicy.wrapContent : undefined)
      Row({ space: 8 }) {
        Row({ space: 4 }) {
          SymbolGlyph($r('sys.symbol.person_shield')).fontSize(13)
            .fontColor([this.vm.selection.mode === 'full-access' ? $r('app.color.orange') : $r('app.color.muted')])
          Text(modeLabel(this.vm.selection.mode)).fontSize(11).fontWeight(FontWeight.Medium).maxLines(1)
            .fontColor(this.vm.selection.mode === 'full-access' ? $r('app.color.orange') : $r('app.color.muted'))
        }.height(28).onClick(() => { this.vm.ui.overlay = 'model' }).accessibilityText('切换权限，' + modeLabel(this.vm.selection.mode))
        if (this.usage) {
          Row({ space: 4 }) {
            if (this.usagePercent >= 0) {
              Progress({ value: this.usagePercent, total: 100, type: ProgressType.Ring })
                .width(14).height(14).style({ strokeWidth: 2.5 })
                .color(this.usagePercent >= 90 ? $r('app.color.orange') : $r('app.color.blue'))
                .backgroundColor($r('app.color.activeLine'))
            }
            Text(this.usage).fontSize(11).fontFamily('monospace').fontColor($r('app.color.muted'))
              .maxLines(1).flexShrink(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }.height(28).flexShrink(1)
            .accessibilityText(this.vm.detail.compacting ? '正在压缩上下文' : '上下文 ' + this.vm.detail.context)
            .onClick(() => {
              this.getUIContext().getPromptAction().showToast({
                message: this.vm.detail.compacting ? '正在压缩上下文' : '上下文 ' + this.vm.detail.context
              })
            })
        }
      }.constraintSize({ maxWidth: '48%' }).padding({ right: 2 })
    }.width('100%').alignItems(VerticalAlign.Top)
  }

  /** 极窄栏先收起工具，再缩短右侧的补充文案。 */
  @Computed
  get compactActions(): boolean {
    return this.running && this.actionWidth < 266
  }

  /** 按运行状态预留完整操作组、发送进度和间隙，剩余宽度用于排列左侧工具。 */
  @Computed
  get toolSpace(): number {
    return this.actionWidth - (this.running ? this.queueOnly ? 118 : 190 : 100)
  }

  /** 菜单弹出后仍可能收到主机回执，执行时再确认草稿未锁定。 */
  private useTool(tool: string): void {
    if (this.vm.draftLocked) return
    if (tool === '@') {
      if (this.vm.cwd()) this.vm.ui.overlay = 'files'
    } else if (tool === '/') {
      this.commands = !this.commands
      this.extras = false
    } else if (tool === 'Plan') {
      const next = copyChoice(this.vm.selection)
      next.plan = !next.plan
      this.vm.selectChoice(next)
    } else {
      this.extras = !this.extras
      this.commands = false
    }
  }

  /** 折叠后仍从同一状态读取命令和计划的选中标识。 */
  @Builder
  private moreTools() {
    Menu() {
      if (this.vm.cwd()) {
        MenuItem({ content: '引用文件' }).onClick(() => this.useTool('@'))
      }
      MenuItem({ content: '快捷命令', labelInfo: this.commands ? '✓' : '' })
        .contentFont({ weight: this.commands ? FontWeight.Bold : FontWeight.Regular }).labelFont({ weight: FontWeight.Bold })
        .accessibilitySelected(this.commands).onClick(() => this.useTool('/'))
      MenuItem({ content: '计划模式', labelInfo: this.vm.selection.plan ? '✓' : '' })
        .contentFont({ weight: this.vm.selection.plan ? FontWeight.Bold : FontWeight.Regular }).labelFont({ weight: FontWeight.Bold })
        .accessibilitySelected(this.vm.selection.plan).onClick(() => this.useTool('Plan'))
    }
  }

  /** 工具展开时按剩余空间决定是否显示文件与命令文字。 */
  @Builder
  private miniTool(label: string, icon: Resource, short: string, selected: () => boolean) {
    Button({ type: ButtonType.Capsule }) {
      Row({ space: 4 }) {
        if (short === '/') {
          Text('/').fontFamily('monospace').fontSize(14).fontWeight(FontWeight.Bold)
            .fontColor(selected() ? $r('app.color.blue') : $r('app.color.muted'))
        } else if (short !== 'Plan' || this.toolSpace >= 252) {
          SymbolGlyph(icon).fontSize(short === '@' ? 14 : 16)
            .fontColor([selected() ? $r('app.color.blue') : $r('app.color.muted')])
        }
        if (short === 'Plan' || (short.length > 0 && this.toolSpace >= 226)) {
          Text(short === 'Plan' ? 'Plan' : label).fontSize(12).fontWeight(FontWeight.Medium)
            .fontColor(selected() ? $r('app.color.blue') : $r('app.color.muted'))
        }
      }
    }.height(32).constraintSize({ minWidth: this.compactActions ? 28 : 32 })
      .padding({ left: this.compactActions ? 5 : 8, right: this.compactActions ? 5 : 8 }).borderRadius(16)
      .backgroundColor(selected() ? $r('app.color.tint') : $r('app.color.tile'))
      .border({ width: 0.6, color: selected() ? $r('app.color.blueLine') : $r('app.color.pillLine') })
      .accessibilityText(label + (selected() ? '，已开启' : '')).onClick(() => this.useTool(short))
  }

  /** 附件、引用和命令只展开其中一组，计划模式保留原来的模型及权限选择。 */
  @Builder
  private composeTools() {
    Row({ space: this.compactActions ? 3 : 5 }) {
      this.miniTool('添加附件', $r('sys.symbol.paperclip'), '', () => this.extras)
      if (this.toolSpace < (this.vm.cwd() ? 170 : 135)) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.ellipsis_circle')).fontSize(19)
            .fontColor([this.commands || this.vm.selection.plan ? $r('app.color.blue') : $r('app.color.muted')])
        }.width(32).height(32).padding(0)
          .backgroundColor(this.commands || this.vm.selection.plan ? $r('app.color.tint') : $r('app.color.tile'))
          .border({ width: 0.6, color: this.commands || this.vm.selection.plan ? $r('app.color.blueLine') : $r('app.color.pillLine') })
          .accessibilityText('更多工具').bindMenu(this.moreTools(), { placement: Placement.TopLeft })
      } else {
        if (this.vm.cwd()) {
          this.miniTool('文件', $r('sys.symbol.at'), '@', () => false)
        }
        this.miniTool('命令', $r('sys.symbol.code'), '/', () => this.commands)
        this.miniTool('计划模式', $r('sys.symbol.list_checkmask'), 'Plan', () => this.vm.selection.plan)
      }
    }.enabled(!this.vm.draftLocked).opacity(this.vm.draftLocked ? 0.5 : 1)
  }

  /** 三栏时悬浮键盘可能停在中栏右下角。编辑期间将操作靠近工具组，整屏键盘仍按可用高度排版。 */
  @Computed
  get groupActions(): boolean {
    return this.editing && this.vm.workspace && this.vm.ui.width >= 840 && !this.shortPage
  }

  /** 主操作按当前运行状态切换文案，停止和排队保持独立入口。 */
  @Builder
  private sendActions() {
    Row({ space: this.compactActions ? 3 : 5 }) {
      if (this.running && !this.queueOnly) {
        Button('排队').height(32).padding({ left: this.compactActions ? 6 : 9, right: this.compactActions ? 6 : 9 })
          .fontSize(12).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text')).backgroundColor($r('app.color.tile'))
          .border({ width: 0.6, color: $r('app.color.pillLine') }).enabled(!this.blocked)
          .onClick(() => { this.vm.send(true) })
      }
      Button({ type: ButtonType.Capsule }) {
        Row({ space: 5 }) {
          if (this.vm.sending && this.actionWidth >= 266) {
            LoadingProgress().width(14).height(14).color(Color.White)
          } else if (!this.running) {
            SymbolGlyph($r('sys.symbol.arrow_up')).fontSize(15).fontWeight(FontWeight.Bold)
              .fontColor([this.blocked && !this.vm.sending ? $r('app.color.text') : Color.White])
          }
          Text(this.vm.sending ? '发送中' : this.queueOnly ? '排队' : this.running ? (this.compactActions ? '补充' : '立即补充') : '发送')
            .fontColor(this.blocked && !this.vm.sending ? $r('app.color.text') : Color.White)
            .fontWeight(FontWeight.Bold).fontSize(13).maxLines(1)
        }
      }.height(32).padding({ left: this.compactActions ? 7 : 11, right: this.compactActions ? 7 : 11 })
        .backgroundColor(this.blocked && !this.vm.sending ? $r('app.color.iconBg') : $r('app.color.brand'))
        .border({ width: 0.7, color: this.blocked ? $r('app.color.activeLine') : Color.Transparent })
        .shadow({ radius: 8, color: this.blocked ? Color.Transparent : $r('app.color.glow'), offsetY: 2 }).enabled(!this.blocked)
        .accessibilityText(this.queueOnly ? '排队' : this.running ? '立即补充' : '发送')
        .onClick(() => { this.bottom(); this.vm.send(this.queueOnly) })
      if (this.running) {
        Button('停止').height(32).padding({ left: this.compactActions ? 6 : 9, right: this.compactActions ? 6 : 9 })
          .fontSize(12).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.red')).backgroundColor($r('app.color.dangerBg'))
          .border({ width: 0.6, color: $r('app.color.redLine') }).enabled(!this.stopping && this.vm.canInteract)
          .onClick(() => { this.stop() })
      }
    }.justifyContent(FlexAlign.End)
  }

  /** 输入区与工具共用外层底板，输入期间保留编辑器实例。 */
  @Builder
  private composerContent() {
    Column({ space: 4 }) {
      this.inputArea()
      Row({ space: this.compactActions ? 4 : 8 }) {
        this.composeTools()
        this.sendActions()
      }.width('100%').justifyContent(this.groupActions ? FlexAlign.Start : FlexAlign.SpaceBetween)
        .onSizeChange((_old: SizeOptions, size: SizeOptions) => {
          if (Math.abs(Number(size.width) - this.actionWidth) > 0.5) this.actionWidth = Number(size.width)
        })
    }.width('100%').padding({ left: 8, right: 8, top: 9, bottom: 7 })
  }

  /** 队列只显示主机返回的待发内容，输入区操作保持单行。 */
  @Builder
  private composer() {
    Column({ space: 6 }) {
      if (this.vm.detail.queue.length) {
        this.queueStrip()
      }
      if (this.vm.pending) {
        Row({ space: 5 }) {
          Text('发送待确认，请核对电脑端记录').layoutWeight(1).fontSize(13).fontColor($r('app.color.orange'))
          Chip({ label: '已核对', action: () => this.vm.confirmPending() })
        }.width('100%')
      }
      this.attachmentsBar()
      // 不铺整行底色。只在圆角框内模糊经过的消息，框外仍可看到完整的列表。
      Stack() { this.composerContent() }
        .width('100%').constraintSize({ maxWidth: 892 }).borderRadius(21).clip(true)
        .backgroundColor(Color.Transparent).backdropBlur(26)
        .border({ width: 1, radius: 21, color: { top: $r('app.color.specular'), bottom: $r('app.color.glassRim'),
          left: $r('app.color.glassRim'), right: $r('app.color.glassRim') } })
    }.padding({ left: this.paneWidth < 350 ? 8 : 12, right: this.paneWidth < 350 ? 8 : 12,
      top: 5, bottom: (this.shortPage ? 6 : 10) + this.bottomInset }).width('100%')
      .backgroundColor(Color.Transparent).hitTestBehavior(HitTestMode.Transparent)
      .onSizeChange((_old: SizeOptions, size: SizeOptions) => {
        const height = Number(size.height)
        if (height <= 0 || Math.abs(height - this.composerHeight) < 0.5) return
        this.composerHeight = height
        this.followEnd()
      })
  }

  /** 没有正文和附件时禁止发送。 */
  @Computed
  get blocked(): boolean {
    return this.vm.sending || this.uploading || !this.vm.canInteract || this.vm.draftLocked ||
      (!this.vm.draft.trim() && this.vm.attachments === '[]')
  }

  /** 列表铺满整个聊天栏，标题和输入区分居上下两端，键盘仍由窗口统一避让。 */
  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Stack({ alignContent: Alignment.Top }) {
        this.timeline()
        if (this.vm.detail.messages.length) {
          HeaderFade({ heightValue: this.topInset + this.headerHeight })
        }
        Column() { this.headerBar() }
          .width('100%').position({ x: 0, y: this.topInset })
          .hitTestBehavior(HitTestMode.Transparent)
          .onSizeChange((_old: SizeOptions, size: SizeOptions) => {
            if (Number(size.height) > 0) this.headerHeight = Number(size.height)
          })
      }.width('100%').height('100%')
        .onSizeChange((_old: SizeOptions, size: SizeOptions) => { this.timelineHeight = Number(size.height) })
      this.composer()
    }.width('100%').height(LayoutPolicy.matchParent)
      .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP])
      .onAreaChange((_old: Area, area: Area) => {
        this.paneWidth = Number(area.width)
        this.shortPage = Number(area.height) - this.topInset < 480
      })
  }
}
