import util from '@ohos.util'
import type { Transport } from './Transport'
import type { Detail, FolderListing, Project, PromptSuggestion, QueuedMessage, Selection, SendIds, Shell } from '../model/Types'
import { SessionModels } from './SessionModels'
import { SessionTimeline, queueCommand } from './SessionTimeline'
import { SessionOutput } from './SessionOutput'

/** 授权页仅在当前会话中复用。用户粘贴的回调地址不会缓存在对象内。 */
export interface McpAuthorization {
  url: string
  cancel: () => void
  complete: (callbackUrl: string) => Promise<void>
}

/** 将主机目录和项目名称保留在同一份映射里，项目标识只在所属主机内有效。 */
function projectOf(row: any): Project {
  return { id: row.id, name: row.title, cwd: row.workspaceRoot, scratch: row.isScratch,
    projectIcon: row.projectIcon ?? undefined, faviconPath: row.faviconPath || undefined }
}

/** API 每次返回的错误都带有可读的消息，避免把原始请求内容写入诊断页。 */
function reason(error: unknown): string {
  return error instanceof Error ? error.message : '无法读取服务器数据'
}

/** 同一个主机上的项目、会话和模型。列表和当前详情分别跟踪服务端事件日志。 */
export class Session {
  private readonly models = new SessionModels()
  // 配置和项目快照可以任意顺序返回，发布列表时再识别临时会话。
  private scratchRoot = ''
  private readonly projects = new Map<string, Project>()
  private readonly threads = new Map<string, any>()
  private readonly archived = new Map<string, any>()
  // 每次重新连接都会使旧连接在途的请求失效。
  private epoch = 0
  // 只跟踪运行中的编号，完成后串行补齐已缓存的会话，不创建详情订阅。
  private running = new Set<string>()
  // 每个会话只排队一次，队列上限与本机会话缓存容量一致。
  private completed = new Map<string, string>()
  private filling = false
  private shellSequence = 0
  private shellLog?: string
  private shellReady = false
  private cancelShell?: () => void
  private cancelThread?: () => void
  // 旧主机未声明该能力时不发起订阅。发送成功到新轮次到达之间也不能重用旧建议。
  private promptSuggestionsEnabled = false
  private sentOverRun = ''
  private timeline?: SessionTimeline
  private loadingOlder?: SessionTimeline
  private shellTimer?: number
  private detailTimer?: number
  private archiveTimer?: number
  private archiveGeneration = 0
  // 同一台电脑上同一会话、同一服务的多张通知共享授权时间，不保留回调和访问令牌。
  private readonly mcpSignedAt = new Map<string, number>()
  private readonly mcpListeners = new Set<(key: string, when: number) => void>()
  // 长列表可能回收屏幕外的授权卡。只在当前会话保留待操作的网页，关闭时释放。
  private readonly mcpPending = new Map<string, McpAuthorization>()
  private readonly expandedCommands = new Set<string>()
  private readonly commandStreams = new Map<string, () => void>()

  /** 业务层注入独立连接，切换主机时连同模型和订阅一起释放。 */
  constructor(private readonly transport: Transport, private readonly onShell: (value: Shell) => void,
    private readonly onDetail: (value: Detail) => void, private readonly onError: (reason: string) => void,
    private readonly onRoutes: (endpoints: object[]) => void,
    private readonly onCompleted: (id: string, read: () => Promise<Detail | undefined>) => Promise<void>) {}

  /** 切网时原连接可能已无响应，最多等待两秒再用之前学到的地址。 */
  async discoverRoutes(): Promise<object[] | undefined> {
    let timer: number | undefined
    try {
      const timeout = new Promise<undefined>(resolve => { timer = setTimeout(() => resolve(undefined), 2000) })
      const config = await Promise.race([this.transport.rpc('server.getConfig', {}), timeout])
      return Array.isArray(config?.directEndpoints) ? config.directEndpoints : undefined
    } catch {
      return undefined
    } finally {
      clearTimeout(timer)
    }
  }

  /** 合并同一批订阅事件，避免长回复反复重建列表。 */
  private refreshShell(): void {
    if (this.shellTimer !== undefined) return
    this.shellTimer = setTimeout(() => this.publishShell(), 60)
  }

  /** 首次连接或新建会话需要立即恢复用户选中的项目与模型。 */
  private publishShell(): void {
    clearTimeout(this.shellTimer)
    this.shellTimer = undefined
    const view = this.timeline
    if (view?.setActionablePlan(this.threads.get(view.id)?.hasActionableProposedPlan)) this.refreshDetail(view)
    // 在生成列表时同时检测完成事件，避免每帧额外遍历全部会话和归档。
    const running = new Set<string>()
    const threads = Array.from(this.threads.values()).map(row => {
      const thread = this.models.thread(row)
      if (thread.archived) return thread
      const id = thread.id
      if (thread.status === 'running' || thread.status === 'waiting') {
        running.add(id)
        this.completed.delete(id)
      } else if (thread.status === 'idle' && thread.runStatus === 'completed' && this.running.has(id) &&
        row.latestRunId && view?.id !== id && this.completed.size < 10) {
        this.completed.set(id, row.latestRunId)
      }
      return thread
    })
    this.running = running
    for (const row of this.archived.values()) {
      if (!this.threads.has(row.id)) threads.push(this.models.thread(row))
    }
    const projects = Array.from(this.projects.values()).map(project => {
      if (!project.scratch && (!this.scratchRoot || project.cwd !== this.scratchRoot)) return project
      return { ...project, name: '无项目', scratch: true }
    })
    this.onShell({ projects, threads, models: this.models.choices,
      suggestionEpoch: this.promptSuggestionsEnabled ? this.epoch : undefined })
    if (!this.filling && this.completed.size) this.fillCompleted()
  }

  /** 先由缓存层确认本机有旧详情，再取一次有限快照。单条失败保留原预览。 */
  private async fillCompleted(): Promise<void> {
    this.filling = true
    try {
      for (const [id, runId] of this.completed) {
        this.completed.delete(id)
        const row = this.threads.get(id)
        const epoch = this.epoch
        if (!row || row.status !== 'completed' || row.latestRunId !== runId || this.timeline?.id === id) continue
        try {
          await this.onCompleted(id, async () => {
            if (epoch !== this.epoch || this.threads.get(id) !== row || this.timeline?.id === id) return
            const snapshot = await this.transport.get('/api/orchestration/threads/' + encodeURIComponent(id) + '/bounded')
            if (epoch !== this.epoch || this.threads.get(id) !== row || this.timeline?.id === id) return
            // 独立投影不改变当前详情的游标。旧轮次、已回退或已开始下一轮的结果均不写入。
            const view = new SessionTimeline(id)
            view.reset(snapshot)
            const thread = snapshot.projection.thread
            if (thread.archivedAt || thread.deletedAt || !view.isLatestCompletedRun(runId)) return
            const detail = view.detail()
            if (detail.messages.some(message => message.streaming) ||
              !detail.messages.some(message => message.role === 'assistant' && message.text)) return
            return detail
          })
        } catch {
          // 离线缓存失败不影响当前会话，也不在后台循环重试。
        }
      }
    } finally {
      this.filling = false
    }
  }

  /** 合并连续的流式文本，同时检查当前阅读对象，避免跳转后刷到另一条会话。 */
  private refreshDetail(view: SessionTimeline): void {
    if (this.detailTimer !== undefined) return
    this.detailTimer = setTimeout(() => this.publishDetail(view), 40)
  }

  /** 翻页和首屏必须在调用返回前交付消息，便于界面按实际插入的行数恢复阅读位置。 */
  private publishDetail(view: SessionTimeline): void {
    if (this.timeline !== view) return
    clearTimeout(this.detailTimer)
    this.detailTimer = undefined
    view.setActionablePlan(this.threads.get(view.id)?.hasActionableProposedPlan)
    this.onDetail(view.detail())
  }

  /** 直连或恢复网络后启动，已取得的快照只从自己的事件游标接续。 */
  async start(): Promise<void> {
    const epoch = ++this.epoch
    this.promptSuggestionsEnabled = false
    this.completed.clear()
    this.cancelShell?.()
    this.cancelThread?.()
    this.releaseOutputs(false)
    this.loadingOlder = undefined
    const config = this.transport.rpc('server.getConfig', {}).then(value => {
      if (epoch !== this.epoch) return
      this.scratchRoot = value.scratchWorkspaceRoot ?? ''
      this.promptSuggestionsEnabled = value.settings?.promptSuggestionsEnabled === true
      if (Array.isArray(value.directEndpoints)) this.onRoutes(value.directEndpoints)
      this.models.update(value)
      if (this.shellReady) this.refreshShell()
    }).catch((error: unknown) => {
      if (epoch === this.epoch) this.onError(reason(error))
    })
    const view = this.timeline
    if (!this.shellReady) {
      const snapshot = await this.transport.get('/api/orchestration/shell', true)
      if (epoch !== this.epoch) return
      this.loadShell(snapshot)
    }
    this.watchShell(epoch)
    this.transport.shellReady()
    this.loadArchive(epoch)
    if (view && view === this.timeline) await this.watchThread(view, epoch)
    if (view && view === this.timeline && epoch === this.epoch) {
      for (const itemId of this.expandedCommands) this.watchOutput(view.id, itemId, true)
    }
    await config
    if (epoch === this.epoch && this.shellTimer !== undefined) this.publishShell()
  }

  /** 后台定期核对主机游标。订阅落后才从当前游标补订，避免覆盖更新的事件或重复刷新列表。 */
  async checkBackgroundShell(active: () => boolean): Promise<boolean> {
    if (!this.shellReady) return false
    const epoch = this.epoch
    const snapshot = await this.transport.get('/api/orchestration/shell')
    if (epoch !== this.epoch || !active() || typeof snapshot?.snapshotSequence !== 'number') return false
    if (snapshot.eventLogId !== this.shellLog || snapshot.snapshotSequence > this.shellSequence) {
      this.cancelShell?.()
      this.watchShell(epoch)
    }
    return true
  }

  /** 仅停止此主机的订阅及通知，不向主机发中断任务指令。 */
  close(): void {
    ++this.epoch
    this.completed.clear()
    this.running.clear()
    this.cancelShell?.()
    this.cancelThread?.()
    this.releaseOutputs(true)
    clearTimeout(this.shellTimer)
    clearTimeout(this.detailTimer)
    clearTimeout(this.archiveTimer)
    this.shellTimer = undefined
    this.detailTimer = undefined
    this.timeline = undefined
    this.loadingOlder = undefined
    this.mcpSignedAt.clear()
    this.mcpListeners.clear()
    this.mcpPending.clear()
  }

  /** 处理完整项目列表快照。归档列表另有查询，不与活动会话混用游标。 */
  private loadShell(snapshot: any): void {
    this.projects.clear()
    this.threads.clear()
    this.shellSequence = snapshot.snapshotSequence
    this.shellLog = snapshot.eventLogId
    for (const project of snapshot.projects) this.projects.set(project.id, projectOf(project))
    for (const thread of snapshot.threads) this.threads.set(thread.id, thread)
    for (const row of snapshot.archivedThreads ?? []) this.archived.set(row.id, row)
    this.shellReady = true
    this.refreshShell()
  }

  /** 归档页是独立的快照，批量归档时合并短时间内的刷新。 */
  private loadArchive(epoch: number): void {
    const generation = ++this.archiveGeneration
    clearTimeout(this.archiveTimer)
    this.archiveTimer = setTimeout(() => {
      if (epoch !== this.epoch) return
      this.transport.rpc('orchestration.getArchivedShellSnapshot', {}).then(result => {
        if (epoch !== this.epoch || generation !== this.archiveGeneration) return
        this.archived.clear()
        for (const project of result.projects) {
          if (!this.projects.has(project.id)) this.projects.set(project.id, projectOf(project))
        }
        for (const row of result.threads) this.archived.set(row.id, row)
        this.refreshShell()
      }).catch((error: unknown) => {
        if (epoch === this.epoch) this.onError('归档读取失败，' + reason(error))
      })
    }, 250)
  }

  /** 服务端默认发送完整行。序号是全局序号，未订阅的事件造成的跳号不表示丢包。 */
  private watchShell(epoch: number): void {
    const resume = { afterSequence: this.shellSequence, eventLogId: this.shellLog, requestCompletionMarker: true }
    this.cancelShell = this.transport.subscribe('orchestration.subscribeShell', resume, frame => {
      if (epoch !== this.epoch) return
      if (frame.kind === 'snapshot') {
        // 仓库身份补充帧也叫 snapshot，但其会话数组为空。名称和路径由完整快照与项目事件维护。
        if (frame.resolvedRepositoryIdentityRoots !== undefined) return
        this.loadShell(frame.snapshot)
        this.loadArchive(epoch)
        return
      }
      if (frame.kind === 'synchronized') {
        if (frame.eventLogId) this.shellLog = frame.eventLogId
        this.shellSequence = Math.max(this.shellSequence, frame.throughSequence ?? 0)
        return
      }
      if (frame.sequence <= this.shellSequence) return
      this.shellSequence = frame.sequence
      switch (frame.kind) {
        case 'project.updated': this.projects.set(frame.project.id, projectOf(frame.project)); break
        case 'project.removed': this.projects.delete(frame.projectId); break
        case 'thread.updated':
          if (frame.location === 'archive') {
            this.archived.set(frame.thread.id, frame.thread)
            this.threads.delete(frame.thread.id)
          } else {
            this.threads.set(frame.thread.id, frame.thread)
            this.archived.delete(frame.thread.id)
          }
          break
        case 'thread.removed':
          this.threads.delete(frame.threadId)
          this.archived.delete(frame.threadId)
          this.loadArchive(epoch)
          break
        default: return
      }
      this.refreshShell()
    }, error => {
      if (epoch === this.epoch) this.onError(error)
    })
  }

  /** 切换详情只替换该条流，列表和其他任务继续运行。 */
  async open(id: string): Promise<void> {
    if (this.timeline?.id === id && this.timeline.ready && this.cancelThread) {
      this.onDetail(this.timeline.detail())
      return
    }
    this.cancelThread?.()
    this.releaseOutputs(true)
    this.cancelThread = undefined
    clearTimeout(this.detailTimer)
    this.detailTimer = undefined
    this.mcpPending.clear()
    this.timeline = id ? new SessionTimeline(id) : undefined
    if (this.timeline) await this.watchThread(this.timeline, this.epoch)
  }

  /** 先读取有限首屏，再按序号续订，服务端无法回放时自动返回 snapshot。 */
  private async watchThread(view: SessionTimeline, epoch: number): Promise<void> {
    if (!view.ready) {
      const snapshot = await this.transport.get('/api/orchestration/threads/' + encodeURIComponent(view.id) + '/bounded')
      if (epoch !== this.epoch || this.timeline !== view) return
      view.reset(snapshot)
      this.publishDetail(view)
    }
    const resume = {
      threadId: view.id, eventLogId: view.logId, afterSequence: view.sequence,
      acceptBoundedSnapshot: true, requestCompletionMarker: true
    }
    this.cancelThread = this.transport.subscribe('orchestration.subscribeThread', resume, frame => {
      if (epoch === this.epoch && this.timeline === view && view.apply(frame)) this.refreshDetail(view)
    }, error => {
      if (epoch === this.epoch && this.timeline === view) {
        this.cancelThread = undefined
        this.onError(error)
      }
    })
  }

  /** 建议独立于消息流，主机撤回、断线或不支持时静默恢复普通输入框。 */
  subscribeSuggestion(threadId: string, receive: (offer: PromptSuggestion | null) => void): () => void {
    const epoch = this.epoch
    const view = this.timeline
    if (!this.promptSuggestionsEnabled || !view?.ready || view.id !== threadId) return () => {}
    const update = (value: unknown) => {
      if (this.epoch !== epoch || this.timeline !== view) return
      const offer = value as PromptSuggestion | null
      receive(typeof offer?.runId === 'string' && typeof offer.text === 'string' && offer.text.trim() ?
        { runId: offer.runId, text: offer.text } : null)
    }
    return this.transport.subscribe('orchestration.subscribePromptSuggestion', { threadId }, update, () => update(null))
  }

  /** 展示和填入前都核对实时主机记录，避免两条订阅乱序时套用旧建议。 */
  canSuggest(threadId: string, runId: string): boolean {
    const row = this.threads.get(threadId)
    return this.promptSuggestionsEnabled && !!runId && runId !== this.sentOverRun && row?.latestRunId === runId &&
      !row.activeRunId && !row.pendingRuntimeRequest && this.timeline?.id === threadId && this.timeline.isLatestCompletedRun(runId)
  }

  /** 关闭当前会话的输出流，重连时只恢复原来展开的命令卡。 */
  private releaseOutputs(clear: boolean): void {
    for (const cancel of this.commandStreams.values()) cancel()
    this.commandStreams.clear()
    if (clear) this.expandedCommands.clear()
  }

  /** 仅在命令运行期间且用户展开卡片时，额外订阅高频输出。 */
  watchOutput(threadId: string, itemId: string, expanded: boolean): void {
    const view = this.timeline
    if (!view || view.id !== threadId) return
    if (!expanded) {
      this.commandStreams.get(itemId)?.()
      this.commandStreams.delete(itemId)
      this.expandedCommands.delete(itemId)
      return
    }
    if (this.commandStreams.has(itemId)) return
    const epoch = this.epoch
    if (!view.runningCommand(itemId)) {
      if (!view.missingOutput(itemId)) return
      this.expandedCommands.add(itemId)
      this.transport.rpc('orchestration.getTurnItem', { threadId, itemId }).then(result => {
        if (view !== this.timeline || epoch !== this.epoch) return
        this.expandedCommands.delete(itemId)
        if (view.restoreOutput(itemId, result.item)) this.refreshDetail(view)
      }).catch((error: unknown) => {
        if (view === this.timeline && epoch === this.epoch && this.expandedCommands.delete(itemId)) {
          this.onError('无法读取完整内容，' + reason(error))
        }
      })
      return
    }
    this.expandedCommands.add(itemId)
    const output = new SessionOutput()
    const cancel = this.transport.subscribe('orchestration.subscribeCommandOutput', { threadId, itemId }, frame => {
      if (view !== this.timeline || epoch !== this.epoch) return
      view.setOutput(itemId, output.apply(frame), frame.running, frame.savedOutputPath)
      this.refreshDetail(view)
      if (!frame.running) this.watchOutput(threadId, itemId, false)
    }, () => {
      if (view === this.timeline && epoch === this.epoch) this.commandStreams.delete(itemId)
    })
    this.commandStreams.set(itemId, cancel)
  }

  /** 历史游标由服务端生成，不能与实时事件序号混用。 */
  async older(): Promise<void> {
    const view = this.timeline
    if (!view?.cursor || view === this.loadingOlder) return
    const cursor = view.cursor
    const epoch = this.epoch
    this.loadingOlder = view
    try {
      const path = '/api/orchestration/threads/' + encodeURIComponent(view.id) + '/history?cursor=' + encodeURIComponent(cursor)
      const page = await this.transport.get(path)
      if (epoch !== this.epoch || this.timeline !== view || cursor !== view.cursor) return
      view.prepend(page)
      this.publishDetail(view)
    } finally {
      if (this.loadingOlder === view && epoch === this.epoch) this.loadingOlder = undefined
    }
  }

  /** 只用服务端已返回的消息核对送达，不能仅凭文本判断。 */
  hasMessage(id: string): boolean {
    return this.timeline?.hasMessage(id) === true
  }

  /** 发送时使用本地登记的消息命令编号，其余操作（包括修改权限）各自生成独立的编号。 */
  private async dispatch(type: string, fields: any, commandId: string = util.generateRandomUUID()): Promise<void> {
    await this.transport.rpc('orchestration.dispatchCommand', { ...fields, type, commandId })
  }

  /** 对比点击与发送时的真实轮次，避免把原定的补充发给下一轮。 */
  captureRun(threadId: string): () => boolean {
    const epoch = this.epoch
    const runId = this.threads.get(threadId)?.activeRunId
    return () => epoch === this.epoch && runId === this.threads.get(threadId)?.activeRunId
  }

  /** 新建会话和首条消息原子提交。已有会话的追加与排队严格区分。 */
  async send(threadId: string, projectId: string, text: string, selection: Selection, queue: boolean,
    attachmentsJson: string = '[]', planText: string = '', ids?: SendIds, beforeDispatch?: () => void): Promise<string> {
    const epoch = this.epoch
    if (ids && (!ids.messageId || !ids.commandId || !ids.threadId || (threadId && ids.threadId !== threadId))) {
      throw new Error('待发送消息的会话标识不一致，请重新核对')
    }
    const row = this.threads.get(threadId)
    if (planText && (!row?.hasActionableProposedPlan || this.timeline?.id !== threadId)) {
      throw new Error('该计划已失效，请重新核对')
    }
    const planId = planText ? this.timeline?.planId(planText) : undefined
    if (threadId && !row) throw new Error('请先打开或恢复此会话')
    const modelSelection = this.models.encode(selection, row?.modelSelection)
    const interactionMode = selection.plan ? 'plan' : 'default'
    const runtimeMode = selection.mode
    const message = { messageId: ids?.messageId ?? util.generateRandomUUID(), text, attachments: JSON.parse(attachmentsJson) }
    if (!text.trim() && !message.attachments.length) throw new Error('请填写消息内容')
    if (!threadId) {
      if (!projectId) projectId = (await this.transport.rpc('projects.ensureScratch', {})).projectId
      if (epoch !== this.epoch) throw new Error('连接已变化，请重新确认项目')
      beforeDispatch?.()
      const result = await this.transport.rpc('orchestration.launchThread', {
        commandId: ids?.commandId ?? util.generateRandomUUID(), creationSource: 'mobile',
        threadId: ids?.threadId ?? util.generateRandomUUID(),
        projectId, title: text.trim().slice(0, 60).trim() || '新会话', generateTitle: true,
        modelSelection, runtimeMode, interactionMode, workspaceStrategy: { type: 'root' }, initialMessage: message
      })
      if (this.epoch === epoch && this.threads.has(result.threadId)) this.publishShell()
      return result.threadId
    }
    const runId = row.activeRunId
    if (row.runtimeMode !== runtimeMode) await this.dispatch('thread.runtime-mode.set', { threadId, runtimeMode })
    if (this.epoch !== epoch) throw new Error('连接已变化，请重新确认会话')
    if (row.interactionMode !== interactionMode) await this.dispatch('thread.interaction-mode.set', { threadId, interactionMode })
    if (this.epoch !== epoch || this.threads.get(threadId)?.activeRunId !== runId) {
      throw new Error('执行状态已变化，请核对后再发送')
    }
    const dispatchMode = queue ? { type: 'queue_after_active' } :
      runId ? { type: 'steer_active', targetRunId: runId } : { type: 'start_immediately' }
    beforeDispatch?.()
    await this.dispatch('message.dispatch', {
      ...message, threadId, createdBy: 'user', creationSource: 'mobile', modelSelection, dispatchMode,
      ...(planId ? { sourcePlanRef: { threadId, planId } } : {}),
      ...(queue ? { explicitQueue: true } : {})
    }, ids?.commandId)
    this.sentOverRun = row.latestRunId ?? ''
    return threadId
  }

  /** 只提交文本，省略模型、上下文和附件字段以保留原值。未拿到回执时不自动重发。 */
  async editQueued(original: QueuedMessage, text: string, current: () => boolean, onDispatch: () => void): Promise<void> {
    const view = this.timeline
    const epoch = this.epoch
    if (!text.trim() || queueCommand(text, original.attachmentCount) || text === original.text) {
      throw new Error('请输入修改后的普通文本')
    }
    if (!view?.canEditQueue(original)) throw new Error('排队消息已变化，请核对后重新编辑')
    const snapshot = await this.transport.get('/api/orchestration/threads/' + encodeURIComponent(view.id) + '/bounded')
    if (!snapshot?.projection || !current() || epoch !== this.epoch || view !== this.timeline ||
      !view.canEditQueue(original, snapshot) || !view.canEditQueue(original)) {
      throw new Error('会话或排队消息已变化，未提交修改')
    }
    const commandId = util.generateRandomUUID()
    onDispatch()
    await this.dispatch('queued-run.edit', { threadId: original.threadId, runId: original.runId, text }, commandId)
  }

  /** 限定在目标运行实例，防止中断之后刚开始的下一轮。 */
  async stop(threadId: string): Promise<void> {
    const runId = this.threads.get(threadId)?.activeRunId
    if (!runId) throw new Error('没有可以停止的运行任务')
    await this.dispatch('run.interrupt', { threadId, runId, holdQueue: true })
  }

  /** 对审批、交互问题和敏感凭据分别走官方契约。 */
  async respond(threadId: string, requestId: string, decision: string, answersJson: string): Promise<void> {
    if (this.timeline?.id !== threadId) throw new Error('请在原会话中处理此请求')
    const response = this.timeline.response(requestId, decision, answersJson)
    if (response.turnItemId) {
      await this.transport.rpc('secrets.answerRequest', { threadId, ...response })
    } else {
      await this.dispatch('runtime-request.respond', { threadId, ...response, createdBy: 'user', creationSource: 'mobile' })
    }
  }

  /** 手机端仅提供已选择的管理动作。 */
  async manage(threadId: string, action: string, value: string): Promise<void> {
    if (action === 'rename') {
      if (!value.trim()) throw new Error('请输入会话标题')
      return this.dispatch('thread.metadata.update', { threadId, title: value.trim() })
    }
    // 用户手动撤销时主机要求携带原因，之后由列表订阅同步各端的最新标记。
    if (action === 'unsettle') return this.dispatch('thread.unsettle', { threadId, reason: 'user' })
    const actions: Record<string, string> = {
      archive: 'thread.archive', restore: 'thread.unarchive', delete: 'thread.delete',
      pin: 'thread.pin', unpin: 'thread.unpin', settle: 'thread.settle'
    }
    if (!Object.prototype.hasOwnProperty.call(actions, action)) throw new Error('此操作不受支持')
    const epoch = this.epoch
    await this.dispatch(actions[action], { threadId })
    if (epoch === this.epoch && ['archive', 'restore', 'delete'].includes(action)) this.loadArchive(epoch)
  }

  /** 从最近一个已经稳定的轮次建立分叉。 */
  async fork(threadId: string): Promise<string> {
    const targetThreadId = util.generateRandomUUID()
    await this.dispatch('thread.fork', {
      sourceThreadId: threadId, targetThreadId, sourcePoint: { type: 'latest_stable' },
      createdBy: 'user', creationSource: 'mobile'
    })
    return targetThreadId
  }

  /** 无项目时用 filesystem.browse。目录末尾需带分隔符，否则主机会把末段当成筛选前缀。 */
  async browseFolders(path: string): Promise<FolderListing> {
    let partialPath = path || '~'
    if (partialPath !== '~' && !/[\\/]$/.test(partialPath)) {
      partialPath += /^[a-zA-Z]:|^\\\\/.test(partialPath) ? '\\' : '/'
    }
    return this.transport.rpc('filesystem.browse', { partialPath })
  }

  /** 添加电脑上已有的目录，不在主机上自动创建路径。 */
  async addProject(path: string): Promise<string> {
    const workspaceRoot = path.trim()
    if (!workspaceRoot) throw new Error('请选择主机上的项目目录')
    const title = workspaceRoot.split(/[\\/]/).filter(Boolean).pop() || workspaceRoot
    const result = await this.transport.rpc('projects.mutate', {
      type: 'project.create', commandId: util.generateRandomUUID(), projectId: util.generateRandomUUID(),
      title, workspaceRoot, createWorkspaceRootIfMissing: false
    })
    return result.id
  }

  /** 由当前服务商实例决定可用的快捷命令。 */
  slashCommands(provider: string): string[] {
    return this.models.commands(provider, this.timeline?.supportsGoals(provider) === true)
  }

  /** 按官方客户端的环境时间同步同一服务的已授权通知，历史列表重新挂载时仍可恢复。 */
  watchMcp(threadId: string, server: string, onSigned: (when: number) => void): () => void {
    const key = JSON.stringify([threadId, server])
    const listener = (changed: string, when: number) => {
      if (changed === key) onSigned(when)
    }
    this.mcpListeners.add(listener)
    const existing = this.mcpSignedAt.get(key)
    if (existing) onSigned(existing)
    return () => { this.mcpListeners.delete(listener) }
  }

  /** 主机时间不与手机时钟混用。后续新发出的通知仍需重新授权。 */
  private markMcpSigned(threadId: string, server: string, signedInAt: string | null): void {
    if (!signedInAt) return
    const key = JSON.stringify([threadId, server])
    const when = Date.parse(signedInAt)
    if (!Number.isFinite(when) || when <= (this.mcpSignedAt.get(key) ?? 0)) return
    this.mcpSignedAt.set(key, when)
    for (const listener of this.mcpListeners) listener(key, when)
  }

  /** 仅允许原会话内同一条通知重新接管浏览器授权。 */
  pendingMcp(threadId: string, providerThreadId: string, server: string, messageId: string): McpAuthorization | undefined {
    if (!messageId || this.timeline?.id !== threadId) return undefined
    return this.mcpPending.get(JSON.stringify([threadId, providerThreadId, server, messageId]))
  }

  /** 每次启动独立绑定发出通知的线程。同名服务的不同授权卡不能覆盖彼此的回调。 */
  async startMcp(threadId: string, providerThreadId: string, server: string, messageId: string): Promise<McpAuthorization | null> {
    const view = this.timeline
    if (!messageId || !providerThreadId || !view || view.id !== threadId) throw new Error('请在原会话中完成授权')
    const key = JSON.stringify([threadId, providerThreadId, server, messageId])
    const pending = this.mcpPending.get(key)
    if (pending) return pending
    const target = { threadId, providerThreadId, server }
    const result = await this.transport.rpc('provider.mcpSignIn.start', target)
    if (view !== this.timeline) throw new Error('会话已变化，请重新授权')
    if (result.authorizationUrl === null) {
      this.markMcpSigned(threadId, server, result.signedInAt)
      return null
    }
    // 保留原会话引用，允许切回浏览器后同一主机断线重连，换主机或关闭会话则立即失效。
    if (!/^https?:\/\//i.test(result.authorizationUrl)) throw new Error('授权地址无效')
    const auth: McpAuthorization = {
      url: result.authorizationUrl,
      cancel: () => {
        if (this.mcpPending.get(key) === auth) this.mcpPending.delete(key)
      },
      complete: async (callbackUrl: string) => {
        if (view !== this.timeline || this.mcpPending.get(key) !== auth) throw new Error('此登录请求已过期')
        const response = await this.transport.rpc('provider.mcpSignIn.complete', { ...target, callbackUrl })
        auth.cancel()
        if (view === this.timeline) this.markMcpSigned(threadId, server, response.signedInAt)
      }
    }
    this.mcpPending.set(key, auth)
    return auth
  }
}
