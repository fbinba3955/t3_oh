import { common } from '@kit.AbilityKit'
import { LengthMetrics } from '@kit.ArkUI'
import { Client, copyChoice, modeLabel, ReadingPosition } from '../model/Client'
import { Message, Thread } from '../model/Types'
import { Chip, IconBtn, LoadingRows } from '../components/Shared'
import { MessageCard } from '../messages/MessageCard'
import { Attachments } from '../attachments/Attachments'
import { chooseAttachments, ChatAttachment } from '../attachments/Upload'
import { McpSignIn } from '../attachments/McpSignIn'

/** 会话详情在折叠屏和大屏中直接嵌入中间一列。 */
@ComponentV2
export struct Chat {
  @Param @Require vm: Client
  @Local uploading: boolean = false
  @Local queueOpen: boolean = false
  @Local commands: boolean = false
  @Local extras: boolean = false
  @Local reading: boolean = false
  @Local more: boolean = false
  @Local older: boolean = false
  @Local goalExpanded: boolean = false
  @Local stopping: boolean = false
  // 侧栏和工作区可单独展开，工具栏应以分给会话的宽度为准。
  @Local private paneWidth: number = 380
  @Local private shortPage: boolean = false
  // 会话切换复用输入框时，结束上一条会话的编辑状态，仍保留其草稿。
  @Local private editing: boolean = false
  private editor: TextAreaController = new TextAreaController()
  private scroller: Scroller = new Scroller()
  private firstVisible: number = 0
  private scrollJob: number = -1
  // 不把当前会话的正文保存在其他会话的阅读记录里。
  private readingKey: string = ''
  private lastMessage?: Message
  // 切换会话或用户主动滚动后，上一次定位请求不应抢回焦点。
  private scrollVersion: number = 0

  /** 会话运行状态由主机事件决定。 */
  @Computed
  get running(): boolean {
    const t = this.vm.active()
    return t?.status === 'running' || t?.status === 'waiting'
  }

  /** 宽屏有独立的工作栏，留出足够空间后才把模型选择放到标题右侧。 */
  @Computed
  get wideHeader(): boolean {
    return this.vm.width >= 840 && this.paneWidth >= 452
  }

  /** 窄屏使用更短的用量提示，点击仍能查看整组实际用量。 */
  @Computed
  get usage(): string {
    if (this.vm.detail.compacting) return '压缩中…'
    const value = this.vm.detail.context || ''
    if (!value) return ''
    const last = value.split(' · ').pop() || value
    return this.paneWidth >= 510 ? '上下文 ' + value : last.endsWith('%') ? '上下文 ' + last : last + ' tokens'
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
  get childrenThreads(): Thread[] {
    return this.vm.shell.threads.filter(t => t.parentId === this.vm.threadId && !t.archived)
  }

  /** 只把新增消息或助手继续生成的正文计作新内容，忽略用量及工具展开等刷新。 */
  @Monitor('vm.detail', 'vm.opening')
  private updateScroll(): void {
    const key = this.vm.readingKey()
    if (this.vm.opening || this.readingKey !== key) {
      this.cancelScroll()
      this.readingKey = ''
      this.firstVisible = 0
      this.lastMessage = undefined
      this.reading = false
      this.more = false
    }
    if (!key || this.vm.opening || this.vm.detail.id !== this.vm.threadId) return
    const rows = this.vm.detail.messages
    const tail = rows[rows.length - 1]
    const previous = this.lastMessage
    this.lastMessage = tail
    if (!this.readingKey) {
      this.readingKey = key
      const saved = this.vm.readingPosition()
      if (saved && (tail || this.vm.detail.older)) {
        this.more = saved.more || (!!tail && (tail.id !== saved.tailId ||
          (tail.role === 'assistant' && tail.text.length > saved.tailLength)))
        this.history(saved)
      } else if (tail) this.bottom()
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
  }

  /** 切回聊天页时可能已经有首屏数据。 */
  aboutToAppear(): void {
    this.updateScroll()
  }

  /** 避免异步滚动作用于已退出的页面。 */
  aboutToDisappear(): void {
    this.cancelScroll()
    this.readingKey = ''
  }

  /** 取消排队的底部滚动和历史定位，已发出的历史请求仍由会话层处理。 */
  private cancelScroll(): void {
    clearTimeout(this.scrollJob)
    this.scrollVersion++
    this.older = false
  }

  /** 以首条可见消息和行内偏移为锚点，列表首行可能是历史加载按钮。 */
  private visiblePosition(): ReadingPosition | undefined {
    const header = Number(this.vm.detail.older)
    const index = Math.max(header, this.firstVisible)
    const row = this.vm.detail.messages[index - header]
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
    if (this.older || !this.readingKey || this.readingKey !== this.vm.readingKey()) return
    this.reading = false
    this.more = false
    this.vm.rememberReading()
  }

  /** 等待本帧内容高度更新后滚到末尾。 */
  private bottom(): void {
    this.cancelScroll()
    this.reachedEnd()
    this.scrollJob = setTimeout(() => {
      if (!this.reading && this.vm.detail.messages.length && this.readingKey === this.vm.readingKey()) {
        this.scroller.scrollEdge(Edge.Bottom)
      }
    }, 25)
  }

  /** 重进会话最多补一页，仍未命中时停在已加载的最早处，留给用户手动继续翻页。 */
  private async history(saved?: ReadingPosition): Promise<void> {
    if (this.older) return
    const anchor = saved ?? this.visiblePosition()
    this.cancelScroll()
    const version = this.scrollVersion
    this.older = true
    this.reading = true
    try {
      if (this.vm.detail.older && (!saved || !this.vm.detail.messages.some(row => row.id === saved.messageId))) {
        await this.vm.session?.older()
      }
      // 等待 Repeat 收到新增行，再按最新索引定位。
      await new Promise<void>(resolve => { setTimeout(() => resolve(), 25) })
      if (version !== this.scrollVersion || this.readingKey !== this.vm.readingKey()) return
      if (!this.vm.detail.messages.length) return
      const pos = this.vm.detail.messages.findIndex(row => row.id === anchor?.messageId)
      if (pos < 0) this.scroller.scrollToIndex(0, false, ScrollAlign.START)
      else if (anchor) {
        const index = pos + Number(this.vm.detail.older)
        this.scroller.scrollToIndex(index, false, ScrollAlign.START, { extraOffset: LengthMetrics.vp(-anchor.offset) })
        // 列表的内边距和虚拟列表重新测量都会影响首行高度，布局后只校准一次。
        await new Promise<void>(resolve => { setTimeout(() => resolve(), 32) })
        if (version !== this.scrollVersion || this.readingKey !== this.vm.readingKey()) return
        const rect = this.scroller.getItemRect(index)
        const drift = rect.y - anchor.offset
        console.debug('codex-历史定位 目标行=' + index + ' 预期位置=' + anchor.offset + ' 实际位置=' + rect.y + ' 高度=' + rect.height)
        if (rect.height > 0 && Math.abs(drift) > 0.5) this.scroller.scrollBy(0, drift)
      }
    } catch (e) {
      if (version === this.scrollVersion && this.readingKey === this.vm.readingKey()) this.vm.error = (e as Error).message
    } finally {
      if (version === this.scrollVersion) this.older = false
    }
  }

  /** 执行计划前保留原文引用，不覆盖正在编辑的草稿。 */
  private plan(text: string): void {
    if (!text) {
      this.getUIContext().getFocusController().requestFocus('composer')
      return
    }
    if (this.vm.draftLocked || this.vm.sending || this.uploading || this.vm.draft.trim() || this.vm.attachments !== '[]') {
      this.vm.error = '请先处理当前草稿，再确认计划'
      return
    }
    const choice = copyChoice(this.vm.selection)
    choice.plan = false
    this.vm.selection = choice
    this.vm.setDraft('按这个计划实施。')
    this.vm.send(false,text)
  }

  /** 消息链接只在当前已授权的主机内定位，不根据正文自动切换设备或恢复归档。 */
  private followThread(id: string, environmentId: string): void {
    if (this.vm.current?.id !== environmentId) {
      this.vm.error = '此会话位于另一台电脑，请先切换主机'
      return
    }
    const target = this.vm.shell.threads.find((item: Thread) => item.id === id)
    if (!target || target.archived) {
      this.vm.error = target ? '此会话已归档，请在会话列表中恢复' : '当前主机未找到此会话'
      return
    }
    if (id !== this.vm.threadId) this.vm.open(id)
  }

  /** 停止仅针对当前主机确认的那次运行。 */
  private async stop(): Promise<void> {
    if (this.stopping) return
    this.stopping = true
    try {
      await this.vm.session?.stop(this.vm.threadId)
    } catch (e) {
      this.vm.error = (e as Error).message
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
      if (currentDraft()) this.vm.error = (e as Error).message || '附件读取失败'
    } finally {
      this.uploading = false
    }
  }

  /** 主机回传的目标在会话内单独展示，不随时间线翻页消失。 */
  private goalStatus(): string {
    switch (this.vm.active()?.goal?.status) {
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
    const goal = this.vm.active()?.goal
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
      this.vm.error = '请先处理输入框中的消息和附件'
      return
    }
    if (this.vm.active()?.selection.provider !== this.vm.selection.provider) {
      this.vm.error = '请先切回当前目标的服务商实例'
      return
    }
    this.vm.setDraft('/goal ' + action)
    this.goalExpanded = false
    this.getUIContext().getFocusController().requestFocus('composer')
  }

  /** 主机连接和执行状态来自当前会话，空闲时把空间留给项目与模型信息。 */
  @Computed
  get activityLabel(): string {
    if (this.vm.status !== 'online') return this.vm.status === 'connecting' ? '连接中' : '离线'
    if (this.vm.active()?.status === 'waiting') return '等待操作'
    if (this.vm.active()?.status === 'running') return '运行中'
    if (this.vm.active()?.status === 'failed') return '执行失败'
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
      .onClick(() => this.goalCommand(clear ? 'clear' : this.vm.active()?.goal?.objective ?? ''))
  }

  /** 活动状态与副标题共用一行，给窄屏上的会话标题留出足够空间。 */
  @Computed
  get activityColor(): Resource {
    if (this.vm.status !== 'online' || this.vm.active()?.status === 'waiting') return $r('app.color.orange')
    return this.vm.active()?.status === 'failed' ? $r('app.color.red') : $r('app.color.blue')
  }

  /** 右侧已打开工作区时，点击同一个按钮即可收起。 */
  private toggleWorkspace(): void {
    if (this.vm.workspace) this.vm.workspace = false
    else this.vm.inspect()
  }

  /** 窄屏显示文字入口，折叠屏直达常用面板，宽屏保留独立的侧栏按钮。 */
  @Builder
  private workspaceButtons() {
    if (this.vm.width >= 600 && this.vm.width < 840 && this.paneWidth >= 380) {
      Row({ space: 1 }) {
        Text('对话').fontSize(12).height(28).padding({ left: 10, right: 10 }).fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.segText')).backgroundColor($r('app.color.segActive')).borderRadius(16)
        Text('Diff').fontColor($r('app.color.muted')).fontSize(12).height(30).padding({ left: 10, right: 10 })
          .onClick(() => this.vm.inspect())
        Text('网页').fontColor($r('app.color.muted')).fontSize(12).height(30).padding({ left: 9, right: 9 })
          .onClick(() => this.vm.inspect('', 0, 'web'))
      }.padding(3).backgroundColor($r('app.color.seg')).borderRadius(20)
    } else if (this.vm.width >= 840 || this.paneWidth < 332) {
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.rectangle_righthalf_inset_filled')).fontSize(18)
          .fontColor([this.vm.workspace ? $r('app.color.blue') : $r('app.color.text')])
      }.width(36).height(36).backgroundColor(this.vm.workspace ? $r('app.color.tint') : $r('app.color.iconBg'))
        .border({ width: 0.7, color: this.vm.workspace ? $r('app.color.blueLine') : $r('app.color.line') })
        .accessibilityText(this.vm.workspace ? '收起工作区' : '工作区').onClick(() => this.toggleWorkspace())
    } else {
      Button({ type: ButtonType.Capsule }) {
        Row({ space: 5 }) {
          SymbolGlyph($r('sys.symbol.doc_text')).fontSize(14).fontColor([$r('app.color.text')])
          Text('工作区').fontSize(13).fontWeight(FontWeight.Medium).fontColor($r('app.color.text'))
        }
      }.height(34).padding({ left: 11, right: 12 }).backgroundColor($r('app.color.chip'))
        .shadow({ radius: 6, color: $r('app.color.shadow'), offsetY: 2 })
        .border({ width: 0.7, color: $r('app.color.pillLine') }).onClick(() => this.toggleWorkspace())
    }
  }

  /** 模型入口与窄屏标题共用切换逻辑，长模型名只在胶囊内省略。 */
  @Builder
  private modelMenu() {
    Row({ space: 5 }) {
      Text(this.vm.modelLabel(this.vm.selection)).fontSize(12).fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text')).constraintSize({ maxWidth: this.paneWidth >= 600 ? 210 : 136 })
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      SymbolGlyph($r('sys.symbol.chevron_down')).fontSize(11).fontColor([$r('app.color.muted')])
    }.height(32).padding({ left: 11, right: 10 }).borderRadius(16).backgroundColor($r('app.color.tile'))
      .border({ width: 0.7, color: $r('app.color.activeLine') }).onClick(() => { this.vm.overlay = 'model' })
  }

  /** 标题展示会话名，副标题按实际宽度在项目和模型间切换。 */
  @Builder
  private sessionTitle() {
    Column({ space: 3 }) {
      Text(this.vm.active()?.title || this.vm.shell.projects.find(p => p.id === this.vm.projectId)?.name || '新会话')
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
          Text(this.vm.shell.projects.find(p => p.id === this.vm.projectId)?.name || this.vm.current?.label || '无项目会话')
            .fontSize(12).fontColor($r('app.color.hint')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
        } else {
          Row({ space: 4 }) {
            Text(this.vm.modelLabel(this.vm.selection)).fontSize(12).fontColor($r('app.color.hint'))
              .constraintSize({ maxWidth: '85%' }).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            SymbolGlyph($r('sys.symbol.chevron_down')).fontSize(10).fontColor([$r('app.color.hint')])
          }.layoutWeight(1)
        }
      }.width('100%')
    }.alignItems(HorizontalAlign.Start).layoutWeight(1).focusable(true).defaultFocus(true)
      .onClick(() => { this.vm.overlay = 'model' })
  }

  /** 任务间导航靠左排列，长标题限制在当前栏内，滚动后仍可打开每条子会话。 */
  @Builder
  private threadShortcut(id: string, label: string, isParent: boolean) {
    Row({ space: 5 }) {
      SymbolGlyph(isParent ? $r('sys.symbol.arrowshape_turn_up_left') : $r('sys.symbol.person_2'))
        .fontSize(14).fontColor([$r('app.color.muted')])
      Text(label).fontSize(12).fontWeight(FontWeight.Medium).fontColor($r('app.color.muted'))
        .constraintSize({ maxWidth: Math.max(64, Math.min(260, this.paneWidth - 92)) })
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(10).fontColor([$r('app.color.hint')])
    }.height(29).padding({ left: 10, right: 8 }).borderRadius(10)
      .backgroundColor($r('app.color.tile')).border({ width: 0.6, color: $r('app.color.line') })
      .onClick(() => this.vm.open(id))
  }

  /** 操作菜单与正文独立，流式内容不会触发输入框重建。 */
  @Builder
  private headerBar() {
    Row({ space: 9 }) {
      if (this.vm.width < 600) {
        IconBtn({ icon: $r('sys.symbol.chevron_left'), label: '返回会话列表', diameter: 36, action: () => this.vm.leave() })
      }
      this.sessionTitle()
      if (this.wideHeader) {
        this.modelMenu()
      }
      this.workspaceButtons()
    }.width('100%').padding({ left: 14, right: 14, top: 9, bottom: 9 })
    Divider().color($r('app.color.line')).strokeWidth(0.6)
    if (this.vm.active()?.goal) {
      Column({ space: 8 }) {
        Row({ space: 8 }) {
          Text('目标 · ' + this.goalStatus()).fontSize(12).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.blue')).backgroundColor($r('app.color.surface'))
            .padding({ left: 9, right: 9, top: 4, bottom: 4 }).borderRadius(12)
          Text(this.goalExpanded ? this.goalUsage : (this.vm.active()?.goal?.objective ?? ''))
            .layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            .fontSize(this.goalExpanded ? 12 : 13)
            .fontColor(this.goalExpanded ? $r('app.color.muted') : $r('app.color.text'))
          SymbolGlyph(this.goalExpanded ? $r('sys.symbol.chevron_up') : $r('sys.symbol.chevron_down'))
            .fontSize(12).fontColor([$r('app.color.muted')])
        }.width('100%').onClick(() => this.goalExpanded = !this.goalExpanded)
          .accessibilityDescription(this.goalExpanded ? '收起目标操作' : '展开目标操作')
        if (this.goalExpanded) {
          // 长目标允许单独滚动阅读，给消息和软键盘保留空间。
          Scroll() {
            Text(this.vm.active()?.goal?.objective ?? '').width('100%').fontSize(14)
              .lineHeight(21).fontColor($r('app.color.text')).copyOption(CopyOptions.LocalDevice)
          }.constraintSize({ maxHeight: this.shortPage ? 48 : 104 }).width('100%')
          if (this.vm.active()?.goal?.lastCheck) {
            Text(this.vm.active()?.goal?.lastCheck ?? '').fontSize(12).fontColor($r('app.color.muted'))
              .width('100%').maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
            if (this.vm.active()?.goalDriver !== 'antigravity' && this.vm.active()?.goalDriver !== 'claudeAgent') {
              if (this.vm.active()?.goal?.status === 'active') {
                Chip({ label: '暂停目标', action: () => this.goalCommand('pause') })
              } else if (!this.running && this.vm.active()?.goal?.status !== 'complete') {
                Chip({ label: '继续目标', action: () => this.goalCommand('resume') })
              }
            }
            this.goalIcon(false)
            if (this.vm.active()?.goalDriver !== 'antigravity') {
              this.goalIcon(true)
            }
          }.width('100%')
        }
      }.padding({ left: 15, right: 15, top: 9, bottom: 7 }).backgroundColor($r('app.color.tint')).width('100%')
    }
    if (this.childrenThreads.length || this.vm.active()?.parentId) {
      Scroll() {
        Row({ space: 6 }) {
          if (this.vm.active()?.parentId) {
            this.threadShortcut(this.vm.active()?.parentId ?? '', this.vm.active()?.forked ? '返回原会话' : '返回主任务', true)
          }
          ForEach(this.childrenThreads, (t: Thread) => {
            this.threadShortcut(t.id, (t.forked ? '分叉 · ' : t.status === 'running' ? '运行中 · ' : '子任务 · ') + t.title, false)
          }, (t: Thread) => t.id + t.status + t.title)
        }.padding({ top: 8, bottom: 2, left: 14, right: 14 })
      }.scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off).width('100%').align(Alignment.Start)
    }
  }

  /** 以稳定消息编号复用表单，实时替换仅更新变动的消息对象。 */
  @Builder
  private timeline() {
    Stack({ alignContent: Alignment.Bottom }) {
      if (this.vm.opening) {
        Scroll() { LoadingRows({ chat: true }) }.padding(14).align(Alignment.Top)
      } else if (!this.vm.detail.messages.length && !this.vm.detail.older) {
        Column({ space: 11 }) {
          Stack() {
            SymbolGlyph($r('sys.symbol.message_on_message')).fontSize(32).fontColor([$r('app.color.blue')])
          }.width(68).height(68).backgroundColor($r('app.color.tint')).borderRadius(23)
            .border({ width: 0.7, color: $r('app.color.blueLine') })
          Text(this.vm.threadId ? '这条会话还没有消息' : '开始新会话').fontSize(19).fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text'))
          Text(this.vm.cwd() || '无项目会话').fontSize(13).fontColor($r('app.color.hint')).maxLines(3).textAlign(TextAlign.Center)
          Chip({ label: this.vm.modelLabel(this.vm.selection), action: () => this.vm.overlay = 'model' })
        }.width('100%').padding(18).height('100%').justifyContent(FlexAlign.Center)
      } else {
        List({ scroller: this.scroller, space: 10 }) {
          if (this.vm.detail.older) {
            ListItem() {
              Chip({ label: this.older ? '加载中…' : '查看更早的消息', disabled: this.older, action: () => this.history() })
            }
          }
          Repeat<Message>(this.vm.detail.messages).each((row: RepeatItem<Message>) => {
            ListItem() {
              Column({ space: 6 }) {
                MessageCard({ item: row.item, fontSizeValue: this.vm.font, expandedTools: this.vm.expandedTools,
                  modeName: modeLabel(this.vm.selection.mode), latest: row.index === this.vm.detail.messages.length - 1,
                  busy: this.vm.responding || this.vm.sending || this.vm.status !== 'online',
                  onRespond: (id: string, decision: string, json: string) => this.vm.answer(id,decision,json),
                  onFile: (path: string,line: number) => this.vm.inspect(path,line),
                  onPlan: (text: string) => this.plan(text),
                  onAgent: (id: string) => this.vm.open(id),
                  onThreadLink: (id: string, env: string) => this.followThread(id, env),
                  onOutput: (id: string,expanded: boolean) => this.vm.session?.watchOutput(this.vm.threadId,id,expanded) })
                if (row.item.attachmentsJson) {
                  Attachments({ json: row.item.attachmentsJson, transport: this.vm.transport })
                }
                if (row.item.mcpServer && row.item.mcpThreadId === this.vm.threadId) {
                  McpSignIn({ session: this.vm.session, threadId: this.vm.threadId, server: row.item.mcpServer,
                    providerThreadId: row.item.mcpProviderThreadId ?? '', noticeAt: row.item.mcpNoticeAt ?? 0,
                    messageId: row.item.id })
                }
              }.width('100%')
            }
          }).key((m: Message) => this.vm.threadId + ':' + m.id).virtualScroll({ reusable: false })
        }.width('100%').height('100%').constraintSize({ maxWidth: 920 })
          .padding({ left: this.paneWidth >= 620 ? 24 : 14, right: this.paneWidth >= 620 ? 24 : 14,
            top: 12, bottom: 14 })
          .onAreaChange((before: Area, after: Area) => {
            // 键盘、换行的工具栏都会缩短列表。跟随最新消息时让最后一行保持可见，浏览历史时不打断。
            if (Number(before.height) > Number(after.height) && Number(after.height) > 0 &&
              !this.reading && !this.older && this.readingKey && this.vm.detail.messages.length) this.bottom()
          })
          .onScrollIndex((start: number) => {
            this.firstVisible = start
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
          .onReachEnd(() => this.reachedEnd())
        if (this.more) {
          Chip({ label: '有新消息 ↓', active: true, action: () => this.bottom() }).margin({ bottom: 10 })
        }
      }
    }.layoutWeight(1).width('100%')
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
        Text(this.queueOpen ? '' : this.vm.detail.queue[0]).layoutWeight(1).maxLines(1)
          .fontSize(12).fontColor($r('app.color.blue')).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.queueOpen ? '收起' : '查看').fontWeight(FontWeight.Bold).fontSize(12).fontColor($r('app.color.blue'))
      }.width('100%').height(29).onClick(() => { this.queueOpen = !this.queueOpen })
      if (this.queueOpen) {
        Scroll() {
          Text(this.vm.detail.queue.join('\n')).width('100%').fontSize(13).lineHeight(20)
            .fontColor($r('app.color.text')).copyOption(CopyOptions.LocalDevice)
        }.width('100%').constraintSize({ maxHeight: this.shortPage ? 42 : 110 }).margin({ bottom: 6 })
      }
    }.width('100%').padding({ left: 9, right: 9 }).backgroundColor($r('app.color.tint')).borderRadius(11)
      .border({ width: 0.65, color: $r('app.color.blueLine') })
  }

  /** 编辑区右上角始终可切换权限，短用量点击后查看主机提供的完整计数。 */
  @Builder
  private inputArea() {
    Row({ space: 7 }) {
      TextArea({ text: this.vm.draft, controller: this.editor,
        placeholder: this.running ? '输入补充指令…' : this.paneWidth < 335 ? '发送消息…' :
          this.paneWidth < 425 ? '发送消息，@ 文件，/ 命令' : '发送消息，@ 引用文件，/ 快捷命令' })
        .id('composer').fontSize(15).fontColor($r('app.color.text')).placeholderColor($r('app.color.hint'))
        .backgroundColor(Color.Transparent).padding({ left: 3, right: 0, top: 3, bottom: 4 }).layoutWeight(1)
        .constraintSize({ minHeight: this.shortPage ? 28 : 34, maxHeight: this.shortPage ? 68 : 126 })
        .enableKeyboardOnFocus(!this.vm.opening).onEditChange((active: boolean) => { this.editing = active })
        .enabled(!this.vm.draftLocked)
        .onChange((text: string) => {
          if (this.vm.draftLocked) return
          this.vm.setDraft(text)
          this.commands = text === '/'
          if (text.endsWith('@') && this.vm.cwd()) this.vm.overlay = 'files'
        })
      Column({ space: 2 }) {
        Row({ space: 4 }) {
          SymbolGlyph($r('sys.symbol.person_shield')).fontSize(13)
            .fontColor([this.vm.selection.mode === 'full-access' ? $r('app.color.orange') : $r('app.color.muted')])
          Text(modeLabel(this.vm.selection.mode)).fontSize(11).fontWeight(FontWeight.Medium)
            .fontColor(this.vm.selection.mode === 'full-access' ? $r('app.color.orange') : $r('app.color.muted'))
        }.height(22).onClick(() => { this.vm.overlay = 'model' }).accessibilityText('切换权限，' + modeLabel(this.vm.selection.mode))
        if (this.usage) {
          Row({ space: 5 }) {
            if (this.usagePercent >= 0) {
              Progress({ value: this.usagePercent, total: 100, type: ProgressType.Ring })
                .width(13).height(13).style({ strokeWidth: 2 })
                .color(this.usagePercent >= 90 ? $r('app.color.orange') : $r('app.color.blue'))
                .backgroundColor($r('app.color.activeLine'))
            }
            Text(this.paneWidth < 360 && this.usagePercent >= 0 ? this.usagePercent + '%' : this.usage)
              .fontSize(11).fontColor($r('app.color.hint')).maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }.accessibilityText(this.vm.detail.compacting ? '正在压缩上下文' : '上下文 ' + this.vm.detail.context)
            .onClick(() => {
              this.getUIContext().getPromptAction().showToast({
                message: this.vm.detail.compacting ? '正在压缩上下文' : '上下文 ' + this.vm.detail.context
              })
            })
        }
      }.alignItems(HorizontalAlign.End).constraintSize({ maxWidth: '40%' }).padding({ right: 2 })
    }.width('100%').alignItems(VerticalAlign.Top)
  }

  /** 适配中栏变窄的情况，收起文字后仍保留工具图标、完整读屏说明与点按范围。 */
  @Builder
  private miniTool(label: string, icon: Resource, short: string, selected: () => boolean, action: () => void) {
    Button({ type: ButtonType.Capsule }) {
      Row({ space: 4 }) {
        if (short === '/') {
          Text('/').fontFamily('monospace').fontSize(14).fontWeight(FontWeight.Bold)
            .fontColor(selected() ? $r('app.color.blue') : $r('app.color.muted'))
        } else if (short !== 'Plan' || this.paneWidth < 348 || this.paneWidth >= (this.running ? 508 : 420)) {
          SymbolGlyph(icon).fontSize(short === '@' ? 14 : 16)
            .fontColor([selected() ? $r('app.color.blue') : $r('app.color.muted')])
        }
        if (short === 'Plan' ? this.paneWidth >= 348 : (short.length > 0 && this.paneWidth >= (this.running ? 482 : 356))) {
          Text(short === 'Plan' ? 'Plan' : label).fontSize(12).fontWeight(FontWeight.Medium)
            .fontColor(selected() ? $r('app.color.blue') : $r('app.color.muted'))
        }
      }
    }.height(32).constraintSize({ minWidth: 32 }).padding({ left: 8, right: 8 }).borderRadius(16)
      .backgroundColor(selected() ? $r('app.color.tint') : $r('app.color.tile'))
      .border({ width: 0.6, color: selected() ? $r('app.color.blueLine') : $r('app.color.pillLine') })
      .accessibilityText(label + (selected() ? '，已开启' : '')).onClick(action)
  }

  /** 附件、引用和命令只展开其中一组，计划模式保留原来的模型及权限选择。 */
  @Builder
  private composeTools() {
    Row({ space: 5 }) {
      this.miniTool('添加附件', $r('sys.symbol.paperclip'), '', () => this.extras, () => {
        this.extras = !this.extras
        this.commands = false
      })
      if (this.vm.cwd()) {
        this.miniTool('文件', $r('sys.symbol.at'), '@', () => false, () => { this.vm.overlay = 'files' })
      }
      this.miniTool('命令', $r('sys.symbol.code'), '/', () => this.commands, () => {
        this.commands = !this.commands
        this.extras = false
      })
      this.miniTool('计划模式', $r('sys.symbol.list_checkmask'), 'Plan', () => this.vm.selection.plan, () => {
        const next = copyChoice(this.vm.selection)
        next.plan = !next.plan
        this.vm.selection = next
      })
    }.enabled(!this.vm.draftLocked).opacity(this.vm.draftLocked ? 0.5 : 1)
  }

  /** 三栏时悬浮键盘可能停在中栏右下角。编辑期间将操作靠近工具组，整屏键盘仍按可用高度排版。 */
  @Computed
  get groupActions(): boolean {
    return this.editing && this.vm.workspace && this.vm.width >= 840 && !this.shortPage
  }

  /** 主操作按当前运行状态切换文案，停止和排队保持独立入口。 */
  @Builder
  private sendActions() {
    Row({ space: 5 }) {
      if (this.running && !this.queueOnly) {
        Button('排队').height(33).padding({ left: 9, right: 9 }).fontSize(12).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text')).backgroundColor($r('app.color.tile'))
          .border({ width: 0.6, color: $r('app.color.pillLine') }).enabled(!this.blocked)
          .onClick(() => { this.vm.send(true) })
      }
      Button({ type: ButtonType.Capsule }) {
        Row({ space: 5 }) {
          if (this.vm.sending && this.paneWidth >= 380) {
            LoadingProgress().width(14).height(14).color(Color.White)
          } else if (!this.running) {
            SymbolGlyph($r('sys.symbol.arrow_up')).fontSize(15).fontWeight(FontWeight.Bold)
              .fontColor([this.blocked && !this.vm.sending ? $r('app.color.text') : Color.White])
          }
          Text(this.vm.sending ? '发送中' : this.queueOnly ? '排队' : this.running ? (this.paneWidth < 395 || this.groupActions ? '补充' : '立即补充') : '发送')
            .fontColor(this.blocked && !this.vm.sending ? $r('app.color.text') : Color.White)
            .fontWeight(FontWeight.Bold).fontSize(13)
        }
      }.height(34).padding({ left: this.running ? 10 : 13, right: this.running ? 10 : 13 })
        .backgroundColor(this.blocked && !this.vm.sending ? $r('app.color.iconBg') : $r('app.color.brand'))
        .border({ width: 0.7, color: this.blocked ? $r('app.color.activeLine') : Color.Transparent })
        .shadow({ radius: this.blocked ? 0 : 8, color: $r('app.color.glow'), offsetY: 2 }).enabled(!this.blocked)
        .accessibilityText(this.queueOnly ? '排队' : this.running ? '立即补充' : '发送')
        .onClick(() => { this.bottom(); this.vm.send(this.queueOnly) })
      if (this.running) {
        Button('停止').height(33).padding({ left: 9, right: 9 }).fontSize(12).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.red')).backgroundColor($r('app.color.dangerBg'))
          .border({ width: 0.6, color: $r('app.color.redLine') }).enabled(!this.stopping && this.vm.status === 'online')
          .onClick(() => { this.stop() })
      }
    }.justifyContent(FlexAlign.End)
  }

  /** 排队、补充和停止分开呈现。宽度不足时换行，避免把常用操作藏在滚动区。 */
  @Builder
  private composer() {
    Divider().color($r('app.color.line')).strokeWidth(0.6)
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
      Column({ space: 7 }) {
        this.inputArea()
        // 换行 Flex 内的 flexGrow 可能以整栏宽度计算剩余空间，把发送按钮挤到工作区后方。
        if (this.paneWidth < (this.running ? 376 : 280)) {
          Row() { this.composeTools() }.width('100%')
          Row() { this.sendActions() }.width('100%').justifyContent(FlexAlign.End)
        } else {
          Row({ space: 8 }) {
            this.composeTools()
            this.sendActions()
          }.width('100%').justifyContent(this.groupActions ? FlexAlign.Start : FlexAlign.SpaceBetween)
        }
      }.width('100%').constraintSize({ maxWidth: 892 }).backgroundColor($r('app.color.tile'))
        .padding({ left: 10, right: 10, top: 7, bottom: 9 }).borderRadius(17)
        .border({ width: 1, color: this.editing ? $r('app.color.blueLine') : $r('app.color.activeLine') })
        .shadow({ radius: this.editing ? 10 : 6, color: this.editing ? $r('app.color.glow') : $r('app.color.shadow'), offsetY: 2 })
    }.padding({ left: this.paneWidth < 350 ? 8 : 12, right: this.paneWidth < 350 ? 8 : 12,
      top: 8, bottom: this.shortPage ? 6 : 12 }).width('100%')
      // 让输入区底色延伸到手势条下方，键盘升起时仍以键盘上沿为界。
      .backgroundColor($r('app.color.glass')).expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
  }

  /** 没有正文和附件时禁止发送。 */
  @Computed
  get blocked(): boolean {
    return this.vm.sending || this.uploading || this.vm.status !== 'online' || this.vm.draftLocked ||
      (!this.vm.draft.trim() && this.vm.attachments === '[]')
  }

  /** 旋转、折叠或显示键盘时复用同一个编辑器，并按聊天栏实际大小调整。 */
  build() {
    Column() {
      this.headerBar()
      this.timeline()
      this.composer()
    }.width('100%').height('100%').onAreaChange((_old: Area, area: Area) => {
      this.paneWidth = Number(area.width)
      this.shortPage = Number(area.height) < 480
    })
  }
}
