import { mediaJson, htmlJson } from './SessionMedia'
import { storedOutput } from './SessionOutput'
import type { BackgroundSummary, BackgroundTask, Detail, Message, Question, QueuedMessage } from '../model/Types'

/** 沿用上游命令判定，保留以绝对路径开头的普通消息。 */
export function queueCommand(text: string, attachmentCount: number): boolean {
  return !attachmentCount && /^\/[\w:-]+(?:\s|$)/u.test(text.trim())
}

/** 仅允许普通用户排队文本。任务、来宾、通知、计划和自动续跑仍只读。 */
function queueItem(run: any, msg: any): QueuedMessage {
  const text = msg?.text ?? ''
  const editable = run.status === 'queued' && !run.startedAt && !!run.id && !!run.userMessageId &&
    msg?.id === run.userMessageId && msg.threadId === run.threadId && (!msg.runId || msg.runId === run.id) &&
    msg.role === 'user' && msg.createdBy === 'user' && ['web', 'mobile'].includes(msg.creationSource) &&
    !msg.streaming && !msg.notification && !msg.scheduledTaskId && !msg.context?.guest && !msg.delegatedCompletion &&
    !msg.senderThreadId && !msg.linkedSender && !msg.workflowScript && !msg.askingProviderThreadId && !msg.idleCompaction &&
    !run.sourcePlanRef && !run.delegatedTaskId && !run.delegatedCompletion && !run.outputSchema &&
    !run.restartContinuationOfRunId && !run.manualContinuationOfRunId && !run.usageLimitContinuationOfRunId &&
    !!text.trim() && !queueCommand(text, msg.attachments?.length ?? 0)
  return {
    threadId: run.threadId, runId: run.id, userMessageId: run.userMessageId, status: run.status, text,
    model: run.modelSelection?.model ?? '', provider: run.providerInstanceId ?? run.modelSelection?.instanceId ?? '',
    attachmentCount: msg?.attachments?.length ?? 0, editable,
    // 不含排队位置，前一条开跑时仍可编辑本条。模型、附件和正文均以原消息为准。
    revision: JSON.stringify([msg?.updatedAt, run.modelSelection?.model, msg?.attachments?.map((a: any) => a.id)])
  }
}

/** 主机尚无原子版本条件，提交前同时核对最近投影和实时订阅。 */
export function sameQueuedMessage(original: QueuedMessage, live?: QueuedMessage): boolean {
  return original.editable && !!live?.editable && live.status === 'queued' && live.threadId === original.threadId &&
    live.runId === original.runId && live.userMessageId === original.userMessageId && live.text === original.text &&
    live.revision === original.revision && live.provider === original.provider
}

/** 命令、工具及报错在阅读区只展示内容，不自动执行。 */
function asText(value: any): string {
  if (typeof value === 'string') return value
  if (value == null) return ''
  return JSON.stringify(value, null, 2)
}

/** 凭据请求单独处理。敏感字段不进普通消息，也不使用聊天接口回答。 */
function secretQuestions(item: any): Question[] {
  const fields = item.fields ?? [{ name: 'secret', label: item.label }]
  return fields.map((field: any) => ({
    id: field.name, text: field.label, secret: true, required: !field.optional, options: [], multi: false
  }))
}

/** 仅未提供 value 时才使用标签，显式值的空串和首尾空格都属于选项标识。 */
function optionValue(option: any): string {
  return option.value ?? option.label.trim()
}

/** 旧版主机未提供上限。只接受多选题的有效正整数限制。 */
function selectionLimit(q: any): number | undefined {
  return q.multiSelect === true && Number.isSafeInteger(q.maxSelections) && q.maxSelections > 0 ?
    q.maxSelections : undefined
}

/** 题头和选项说明有助于分辨同名题目和选项。 */
function userQuestions(item: any): Question[] {
  return item.questions.map((q: any) => ({
    id: q.id, text: q.question, header: q.header, initialAnswer: q.initialAnswer,
    secret: false, multi: q.multiSelect === true,
    required: q.required, minSelections: q.minSelections, maxSelections: selectionLimit(q),
    allowCustomAnswer: q.allowCustomAnswer,
    options: q.options.map((opt: any) => ({
      label: opt.label, value: optionValue(opt), description: opt.description, preview: opt.preview
    }))
  }))
}

/** 表单用数组表示勾选项，字符串表示自定义回答，即使输入恰好与选项同名也不改变含义。 */
function userAnswers(item: any, form: Record<string, string | string[]>): Record<string, string | string[]> {
  const answers: Record<string, string | string[]> = Object.create(null)
  for (const q of item.questions) {
    const raw = form[q.id]
    const mustSelect = q.multiSelect && q.required === true && q.minSelections !== undefined
    if (typeof raw === 'string' && q.allowCustomAnswer !== false && !mustSelect) {
      const custom = q.initialAnswer === undefined ? raw.trim() : raw
      if (custom || q.initialAnswer !== undefined) {
        answers[q.id] = custom
        continue
      }
    }
    if (q.required === false && !q.options.length) {
      answers[q.id] = ''
      continue
    }
    // 重连后按最新选项再次校验，不能把失效的选项当成自由输入发送。
    const values = Array.isArray(raw) ? Array.from(new Set(raw)) : []
    const available = new Set(q.options.map(optionValue))
    if (values.some(value => !available.has(value))) throw new Error('选项已变化，请重新选择')
    if (q.multiSelect) {
      const count = q.minSelections ?? 1
      if ((values.length || q.required) && values.length < count) throw new Error('请至少选择 ' + count + ' 项')
      const limit = selectionLimit(q)
      if (limit && values.length > limit) throw new Error('请最多选择 ' + limit + ' 项')
      answers[q.id] = values
    } else if (values.length) {
      answers[q.id] = values[0]
    } else if (q.required !== false) {
      throw new Error('请完成问题：' + q.question)
    }
  }
  return answers
}

/** 凭据只在提交瞬间构造，不保存在会话快照。 */
function secretAnswer(item: any, form: Record<string, string[]>): any {
  const values: Record<string, string> = Object.create(null)
  for (const field of item.fields ?? [{ name: 'secret', label: item.label }]) {
    const value = form[field.name]?.[0]
    if (value) values[field.name] = value
    else if (!field.optional) throw new Error('请填写' + field.label)
  }
  return item.fields ? { type: 'save', values } : { type: 'save', secret: values.secret }
}

/** 按主机标记判断是否需要取完整详情。过期工具结果不再向主机请求。 */
function needsDetail(row: any): boolean {
  switch (row?.type) {
    case 'reasoning': return row.textOmitted === true
    case 'subagent': return row.promptOmitted === true || row.resultOmitted === true
    case 'command_execution':
    case 'dynamic_tool': return row.outputOmitted === true && !row.outputExpired
    default: return false
  }
}

/** 标记为执行中的命令才允许使用独立的增量输出流。 */
function liveCommand(row: any): boolean {
  return row?.type === 'command_execution' && ['pending', 'running', 'waiting'].includes(row.status)
}

/** 预览可能把换行压成空格并以省略号结尾，只有前缀仍相符才可复用已收到的完整文本。 */
function previewMatches(preview: string | null, value: string | null): boolean {
  if (!value) return false
  const prefix = (preview || '').replace(/…$/, '').replace(/\s+/g, ' ').trim()
  return value.replace(/\s+/g, ' ').trim().startsWith(prefix)
}

/** 子任务记录和时间线条目会互相省略正文。保留各自版本，只在显示时选取完整字段。 */
function agentView(item: any, agent: any): any {
  if (!agent || agent.threadId !== item.threadId) return item
  const newest = agent.updatedAt >= item.updatedAt
  const merged = { ...item, title: agent.title || item.title, childThreadId: agent.childThreadId || item.childThreadId }
  if (newest) {
    merged.status = agent.status === 'idle' && agent.parked ? 'waiting' : agent.status
    merged.progress = agent.progress ?? item.progress
  }
  for (const key of ['prompt', 'result']) {
    const omitted = key + 'Omitted'
    if (!agent[omitted] && agent[key] != null && (newest || item[omitted] && previewMatches(item[key], agent[key]))) {
      merged[key] = agent[key]
      merged[omitted] = false
    } else if (newest && agent[omitted] && (item[omitted] || !previewMatches(agent[key], item[key]))) {
      merged[key] = agent[key] || item[key]
      merged[omitted] = true
    }
  }
  return merged
}

/** 文件类型优先采用服务商的逐文件操作；仅未提供操作时根据补丁头判断创建和删除。 */
function fileOperation(operation: string | undefined, patch: string): string {
  switch (operation?.toLowerCase()) {
    case 'create':
    case 'add': return '新增'
    case 'delete':
    case 'remove': return '删除'
    case 'rename':
    case 'move': return '移动'
    case 'modify':
    case 'update':
    case 'edit': return '修改'
  }
  if (/^(--- \/dev\/null|new file mode )/m.test(patch)) return '新增'
  if (/^(\+\+\+ \/dev\/null|deleted file mode )/m.test(patch)) return '删除'
  if (/^rename from /m.test(patch)) return '移动'
  return '变更'
}

/** 找到新文件中第一处实际改动。只在存在带起始行号的标准补丁时指定行。 */
function changedLine(patch: string): number {
  const hunk = /^@@ -\d+(?:,\d+)? \+(\d+)(?:,\d+)? @@[^\n]*\n/m.exec(patch)
  if (!hunk) return 0
  let line = Number(hunk[1])
  let offset = hunk.index + hunk[0].length
  while (patch[offset] === ' ') {
    const end = patch.indexOf('\n', offset)
    if (end < 0) break
    offset = end + 1
    line++
  }
  return Math.max(1, line)
}

/** 主机可提供批量变更、统一补丁或两段原文，不用标题猜测文件路径和增删数。 */
function fileMessage(row: any): Message {
  const patch = row.diffStr || ''
  const available = row.status !== 'failed' && row.status !== 'cancelled'
  const source = row.changes?.length ? row.changes : [{ path: row.fileName, operation: row.operation }]
  const files = source.map((item: any) => {
    // 批量文件共享一份补丁时，不将第一个文件的行号套用到其他路径。
    const own = source.length === 1 && available ? patch : ''
    const action = fileOperation(item.operation || row.operation, own)
    return { path: item.path, action, oldPath: item.oldPath, line: action === '删除' ? 0 : changedLine(own) }
  })
  const lines = files.map((file: any) => file.action + '  ' + (file.oldPath ? file.oldPath + ' → ' : '') + file.path)
  if (patch) lines.push(patch)
  else {
    if (row.oldStr !== undefined) lines.push('原文\n' + row.oldStr)
    if (row.newStr !== undefined) lines.push('新内容\n' + row.newStr)
  }
  const counts: string[] = []
  if (available && row.additions != null) counts.push('+' + row.additions)
  if (available && row.deletions != null) counts.push('−' + row.deletions)
  // 少数服务商只返回补丁。只统计较小的完整标准补丁，排除文件头和元数据。
  if (available && !counts.length && patch.length <= 65536 && !patch.includes('[truncated]')) {
    let additions = 0
    let deletions = 0
    let inside = false
    for (const line of patch.split('\n')) {
      if (line.startsWith('diff --git ')) inside = false
      if (line.startsWith('@@ ')) inside = true
      if (!inside) continue
      if (line.startsWith('+')) additions++
      else if (line.startsWith('-')) deletions++
    }
    if (additions + deletions) counts.push('+' + additions, '−' + deletions)
  }
  return { id: row.id, role: 'tool', title: row.title || '文件变更', toolKind: row.type, status: row.status,
    text: lines.join('\n'), changesJson: JSON.stringify(files), changeCount: counts.join('  ') }
}

/** 压缩开始和结束是同一条时间线记录，只有完成后才展示压缩结果。 */
function compactionText(row: any): string {
  let title = '等待压缩上下文'
  switch (row.status) {
    case 'running': title = '正在压缩上下文…'; break
    case 'failed': title = '上下文压缩失败'; break
    case 'cancelled': title = '已取消上下文压缩'; break
    case 'interrupted': title = '已停止上下文压缩'; break
    case 'completed':
      title = '已压缩上下文'
      if (row.beforeTokenCount != null && row.afterTokenCount != null) {
        title += ' · ' + row.beforeTokenCount + ' → ' + row.afterTokenCount + ' tokens'
      }
      break
  }
  return row.summary ? title + '\n' + row.summary : title
}

/** 用量和压缩事件的时间可能分别来自 ISO 字符串和毫秒时间戳。 */
function usageTime(value: string | number): number {
  return typeof value === 'number' ? value : Date.parse(value) || 0
}

/** 一条执行记录对应一行展示内容。只有当前会话还在等待的请求可操作。 */
function renderItem(row: any, pending: boolean, cannotRespond: boolean): Message | undefined {
  const id = row.id
  const title = row.title
  switch (row.type) {
    case 'assistant_message':
    case 'user_message': {
      const text = row.text
      const attachmentsJson = mediaJson(row)
      return { id, role: row.type === 'assistant_message' ? 'assistant' : 'user', text, attachmentsJson, streaming: row.streaming === true }
    }
    case 'reasoning':
      if (!row.text?.trim() && !row.textOmitted && !row.streaming) return undefined
      return { id, role: 'thinking', text: row.text || '', status: row.status,
        outputMode: needsDetail(row) ? 'fetch' : undefined }
    case 'proposed_plan': return { id, role: 'plan', text: row.markdown, title: '执行计划' }
    case 'todo_list': return { id, role: 'tool', title: '任务进度', text: row.steps.map((s: any) =>
      (s.status === 'completed' ? '✓ ' : s.status === 'running' ? '› ' : '○ ') + s.text).join('\n') }
    case 'user_input_request':
      if (!pending && !cannotRespond) return undefined
      return { id: row.requestId, role: 'question', title: cannotRespond ? '问题无法继续作答' : '需要你的回答',
        text: title || '', questions: userQuestions(row), cannotRespond }
    case 'secret_request':
      if (row.secretStatus !== 'pending') return undefined
      return { id, role: 'question', title: row.label, text: row.reason, questions: secretQuestions(row) }
    case 'approval_request':
      if (!pending) return undefined
      return { id: row.requestId, role: 'approval', title: title || '请求授权',
        decisions: row.options?.map((option: any) => option.decision),
        text: [row.prompt, row.reason, row.appName].filter(Boolean).join('\n') || row.requestKind }
    case 'command_execution': return { id, role: 'tool', command: true, title: row.description || title || '执行命令',
      toolKind: row.type, status: row.status, exitCode: row.exitCode, savedOutputPath: row.savedOutputPath,
      outputMode: liveCommand(row) ? (row.streamEnded ? undefined : 'stream') : needsDetail(row) ? 'fetch' : undefined,
      text: [row.input, row.streamEnded !== undefined ? row.output : storedOutput(row.output),
        row.exitCode != null ? '退出码 ' + row.exitCode : ''].filter(Boolean).join('\n') }
    case 'dynamic_tool': {
      const attachmentsJson = htmlJson(row)
      if (attachmentsJson) return { id, role: 'assistant', text: title || 'HTML 预览', attachmentsJson }
      return { id, role: 'tool', title: title || row.toolName || '工具调用', toolKind: row.type, status: row.status,
        outputMode: needsDetail(row) ? 'fetch' : undefined,
        text: [asText(row.input), row.outputExpired ? '输出已过期' : asText(row.output)].filter(Boolean).join('\n') }
    }
    case 'file_change': return fileMessage(row)
    case 'file_search':
    case 'web_search': return { id, role: 'tool', title: title || '搜索',
      text: [row.pattern || row.patterns?.join('、'), asText(row.results)].filter(Boolean).join('\n') }
    case 'subagent': return { id, role: 'tool', title: title || '子智能体', toolKind: row.type,
      agentThreadId: row.childThreadId || undefined, status: row.status,
      outputMode: needsDetail(row) ? 'fetch' : undefined,
      text: [row.prompt && '任务\n' + row.prompt, row.progress && '进度\n' + row.progress,
        row.result && '结果\n' + row.result].filter(Boolean).join('\n\n') }
    case 'error': return { id, role: 'system', text: row.failure?.message || title || '执行失败' }
    case 'system_notice': {
      if (!row.mcpSignIn) return { id, role: 'system', text: row.message }
      // 授权必须回到发出这条通知的会话和服务商线程，使用电脑时间判断该通知是否已处理。
      const noticeTime = row.startedAt ?? row.updatedAt
      return { id, role: 'system', text: row.message, mcpServer: row.mcpSignIn.server,
        mcpThreadId: row.threadId, mcpProviderThreadId: row.providerThreadId || undefined,
        mcpNoticeAt: typeof noticeTime === 'number' ? noticeTime : Date.parse(noticeTime) }
    }
    // 停止请求和结果由主机分别上报。等待确认期间只展示请求，收到结果后只保留结果。
    case 'run_interrupt_request': return { id, role: 'system', text: row.unresponsiveAt ? '主机尚未确认停止' : '正在停止…' }
    case 'run_interrupt_result': {
      // 目标命令会中止当前轮次，后续是否已暂停或清除仍以主机回传的目标为准。
      if (row.message === 'Stopped to apply /goal') return { id, role: 'system', text: '已停止当前轮次以处理目标指令' }
      return { id, role: 'system', text: row.message === 'Stopped by user' ? '已手动停止' : row.message }
    }
    case 'compaction': return { id, role: 'system', text: compactionText(row), status: row.status }
    default: return title ? { id, role: 'system', text: title } : undefined
  }
}

/** 当前会话已加载的有限时间线。历史记录按可见行顺序拼接，流式消息按稳定标识替换。 */
export class SessionTimeline {
  cursor = ''
  sequence = 0
  logId?: string
  ready = false
  providerThreadId = ''
  private providerThreads = new Map<string, any>()
  // 原生目标与压缩期间补充消息的能力按会话区分，同一驱动下的不同实例也可能不同。
  private turnCapabilities = new Map<string, any>()
  // 一轮执行可含多次尝试，回滚时需排除所有相关的上下文用量。
  private attemptRuns = new Map<string, string>()
  private usageByTurn = new Map<string, any>()
  private rows = new Map<string, any>()
  // 只有本会话的行共享序号。分叉继承的记录按快照位置保留，不和新会话的序号混排。
  private newestOrdinal = -1
  // 主机有时在轮次状态已经结束后才写入检查点。
  private checkpointSequence = 0
  private runs = new Map<string, any>()
  // 原始投影还含不展示在聊天中的任务。只保留任务条目与识别前台工作所需的原生编号。
  private workRows = new Map<string, any>()
  private lastBackground?: BackgroundSummary
  private backgroundChanged = true
  private requests = new Map<string, any>()
  private requestRows = new Map<string, any>()
  private messages = new Map<string, any>()
  // 单独的子智能体事件可先于或晚于对应时间线条目到达。
  private agents = new Map<string, any>()
  // 只保存仍未结算的命令尾部，避免运行状态事件覆盖用户正在看的输出。
  private liveOutputs = new Map<string, { text: string; running: boolean; path?: string | null }>()
  private rendered = new Map<string, Message>()
  private readonly planRows = new Map<string, any>()
  private actionablePlan = ''

  /** 每次切换会话都用新的容器，旧主机的后返回结果无法污染当前会话。 */
  constructor(readonly id: string) {}

  /** 初始和服务端强制回退的投影，均保留自己的事件日志位置。 */
  reset(snapshot: any): void {
    const data = snapshot.projection
    if (!data || data.thread.id !== this.id) throw new Error('主机返回的会话与请求不一致')
    this.providerThreadId = data.thread.activeProviderThreadId || ''
    this.providerThreads.clear()
    for (const provider of data.providerThreads) this.providerThreads.set(provider.id, provider)
    this.turnCapabilities.clear()
    for (const session of data.providerSessions) this.turnCapabilities.set(session.id, session.capabilities.turns)
    this.attemptRuns.clear()
    for (const attempt of data.attempts) this.attemptRuns.set(attempt.id, attempt.runId)
    this.usageByTurn.clear()
    for (const turn of data.providerTurns) this.recordUsage(turn)
    this.rows.clear()
    this.newestOrdinal = -1
    this.runs.clear()
    this.workRows.clear()
    this.backgroundChanged = true
    this.requests.clear()
    this.requestRows.clear()
    this.planRows.clear()
    this.actionablePlan = ''
    this.messages.clear()
    this.agents.clear()
    this.liveOutputs.clear()
    this.rendered.clear()
    this.cursor = snapshot.historyCursor || ''
    this.sequence = snapshot.snapshotSequence
    this.logId = snapshot.eventLogId
    for (const run of data.runs) this.runs.set(run.id, run)
    for (const req of data.runtimeRequests) this.requests.set(req.id, req)
    for (const msg of data.messages) this.messages.set(msg.id, msg)
    for (const agent of data.subagents ?? []) this.agents.set(agent.id, agent)
    for (const row of data.visibleTurnItems) this.put(row.item, row.visibility === 'inherited')
    for (const row of data.turnItems) {
      this.trackWork(row)
      if (row.type === 'user_message' && this.runs.get(row.runId)?.status === 'queued' && !this.rows.has(row.id)) {
        this.updateRow(row)
      }
    }
    this.ready = true
  }

  /** 在最前面插入旧页。服务端翻页时可能与直播重叠，保留更新的版本。 */
  prepend(page: any): void {
    const original = this.rows
    this.rows = new Map()
    for (const agent of page.subagents ?? []) {
      if (!this.agents.has(agent.id)) this.agents.set(agent.id, agent)
    }
    for (const msg of page.messages ?? []) {
      if (!this.messages.has(msg.id)) this.messages.set(msg.id, msg)
    }
    for (const row of page.items) {
      if (!original.has(row.item.id)) this.put(row.item, true)
    }
    for (const [id, item] of original) this.rows.set(id, item)
    this.cursor = page.nextCursor || ''
  }

  /** 排队或追加的消息可以先有记录、后有可见行，也可能只出现在旧页的用户行。 */
  hasMessage(id: string): boolean {
    if (!id || !this.ready) return false
    if (this.messages.has(id)) return true
    for (const row of this.rows.values()) {
      if (row.type === 'user_message' && row.messageId === id) return true
    }
    return false
  }

  /** 记录可回答请求的真实编号，历史及分叉继承的请求不能代替当前线程发起审批。 */
  private put(row: any, history: boolean): void {
    if (history && (row.type === 'secret_request' || row.type === 'approval_request' || row.type === 'user_input_request')) return
    this.rows.set(row.id, row)
    if (row.threadId === this.id && row.ordinal > this.newestOrdinal) this.newestOrdinal = row.ordinal
    this.rendered.delete(row.id)
    if (row.type === 'proposed_plan' && !history) this.planRows.set(row.planId, row)
    if (row.requestId || row.type === 'secret_request') this.requestRows.set(row.requestId || row.id, row)
  }

  /** 队列提升或补充消息可能改变行号。仅在插到已有行之前时重排行，其余流式更新原位替换。 */
  private updateRow(row: any): void {
    const existing = this.rows.get(row.id)
    if (row.type === 'reasoning' && row.textOmitted && existing?.type === 'reasoning' &&
      !existing.textOmitted && previewMatches(row.text, existing.text)) {
      row = { ...row, text: existing.text }
    }
    if (row.type === 'command_execution' && !liveCommand(row) && !row.outputOmitted) {
      const path = this.liveOutputs.get(row.id)?.path
      if (row.savedOutputPath === undefined && path !== undefined) row = { ...row, savedOutputPath: path }
      this.liveOutputs.delete(row.id)
    }
    if (existing?.ordinal === row.ordinal || (!existing && row.ordinal > this.newestOrdinal)) {
      this.put(row, false)
      return
    }
    const original = this.rows
    this.rows = new Map()
    let inserted = false
    for (const [id, item] of original) {
      if (id === row.id) continue
      if (!inserted && item.threadId === this.id &&
        (item.ordinal > row.ordinal || (item.ordinal === row.ordinal && id.localeCompare(row.id) > 0))) {
        this.put(row, false)
        inserted = true
      }
      this.rows.set(id, item)
    }
    if (!inserted) this.put(row, false)
  }

  /** 仅允许执行主机仍标记为可操作的最新计划。旧计划继续作为 Markdown 保留。 */
  setActionablePlan(enabled: boolean): boolean {
    let id = ''
    if (enabled) {
      for (const plan of this.planRows.values()) {
        if (!plan.streaming && plan.markdown.trim()) id = plan.planId
      }
    }
    if (this.actionablePlan === id) return false
    const old = this.planRows.get(this.actionablePlan)
    const current = this.planRows.get(id)
    if (old) this.rendered.delete(old.id)
    if (current) this.rendered.delete(current.id)
    this.actionablePlan = id
    return true
  }

  /** 计划确认不能误发给已在电脑端改写的下一份计划。 */
  planId(text: string): string {
    const row = this.planRows.get(this.actionablePlan)
    if (!row || row.markdown !== text) throw new Error('计划已更新，请重新核对')
    return row.planId
  }

  /** 主机只向真正订阅的用户推送命令执行中的实时输出。 */
  runningCommand(id: string): boolean {
    return liveCommand(this.rows.get(id)) && this.liveOutputs.get(id)?.running !== false
  }

  /** 合并单独的命令流和子智能体记录，主机持久化的最终命令结果始终优先。 */
  private displayRow(row: any): any {
    if (row?.type === 'subagent') return agentView(row, this.agents.get(row.subagentId))
    if (row?.type === 'command_execution') {
      const output = this.liveOutputs.get(row.id)
      if (output && (liveCommand(row) || row.outputOmitted)) {
        return { ...row, output: output.text, streamEnded: !output.running,
          savedOutputPath: output.path !== undefined ? output.path : row.savedOutputPath }
      }
    }
    return row
  }

  /** 展开时优先使用本地已有的完整内容，缺少推理、子任务正文或工具结果才回查。 */
  missingOutput(id: string): boolean {
    return needsDetail(this.displayRow(this.rows.get(id)))
  }

  /** 仅补齐原条目仍省略的字段，不覆盖回查期间收到的进度和状态。 */
  restoreOutput(id: string, item: any): boolean {
    if (!this.missingOutput(id)) return false
    const original = this.rows.get(id)
    if (!item || needsDetail(item)) {
      const current = this.rendered.get(id)
      if (!current) return false
      this.rendered.set(id, { ...current, detailHint: '主机未返回完整内容，可重新展开重试' })
      return true
    }
    if (item.id !== id || item.threadId !== original.threadId || item.type !== original.type) return false
    if (item.updatedAt < original.updatedAt) return false
    if (item.type === 'reasoning') {
      this.rows.set(id, { ...original, text: item.text, textOmitted: false })
    } else if (item.type === 'subagent') {
      if (original.subagentId !== item.subagentId) return false
      const visible = this.displayRow(original)
      this.rows.set(id, { ...original, prompt: visible.promptOmitted ? item.prompt : visible.prompt,
        result: visible.resultOmitted ? item.result : visible.result, promptOmitted: false, resultOmitted: false })
    } else {
      const path = this.liveOutputs.get(id)?.path
      this.liveOutputs.delete(id)
      this.rows.set(id, { ...original, output: item.output, outputOmitted: false, outputExpired: item.outputExpired,
        savedOutputPath: item.savedOutputPath !== undefined ? item.savedOutputPath :
          original.savedOutputPath !== undefined ? original.savedOutputPath : path,
        exitCode: item.exitCode ?? original.exitCode })
    }
    this.rendered.delete(id)
    return true
  }

  /** 跨流到达顺序不固定，不能用迟到的尾部覆盖完整结算结果。 */
  setOutput(id: string, output: string, running = true, savedOutputPath?: string | null): void {
    const row = this.rows.get(id)
    if (row?.type !== 'command_execution' || (!liveCommand(row) && !row.outputOmitted)) return
    this.liveOutputs.set(id, { text: output, running, path: savedOutputPath })
    this.rendered.delete(id)
  }

  /** 仅接收本会话的投影及事件，历史页或分叉继承的任务不参与实时状态。 */
  private trackWork(row: any): void {
    if (row.threadId !== this.id) return
    const nativeId = row.nativeItemRef?.nativeId
    const task = ['command_execution', 'dynamic_tool', 'subagent'].includes(row.type) &&
      ['pending', 'running', 'waiting'].includes(row.status) &&
      !(row.type === 'dynamic_tool' && row.input?.persistent === true)
    if (!task && !nativeId) {
      if (this.workRows.delete(row.id)) this.backgroundChanged = true
      return
    }
    const old = this.workRows.get(row.id)
    if (!task && old && !old.type && old.nativeItemRef.nativeId === nativeId && old.runId === row.runId) return
    this.backgroundChanged = true
    if (task) this.workRows.set(row.id, row)
    else this.workRows.set(row.id, { runId: row.runId, nativeItemRef: { nativeId } })
  }

  /** 活跃轮次期间只补充早先轮次未结束的任务，前台工具和已经回滚的工作不计入后台。 */
  private backgroundWork(): BackgroundSummary | undefined {
    if (!this.backgroundChanged) return this.lastBackground
    this.backgroundChanged = false
    const previousSummary = this.lastBackground
    this.lastBackground = undefined
    const live = new Set<string>()
    let latest: any
    for (const run of this.runs.values()) {
      if (['queued', 'preparing', 'starting', 'running'].includes(run.status)) live.add(run.id)
      else if (!latest || run.ordinal > latest.ordinal) latest = run
    }
    if (!latest || latest.status === 'rolled_back' || (!live.size && latest.status !== 'waiting')) return undefined
    const foreground = new Set<string>()
    const pending = new Map<string, BackgroundTask>()
    const children = new Map<string, string>()
    for (const item of this.workRows.values()) {
      const nativeId = item.nativeItemRef?.nativeId
      if (live.has(item.runId)) {
        if (nativeId) foreground.add(nativeId)
        if (item.origin === 'app_owned' && item.subagentId) foreground.add(item.subagentId)
        continue
      }
      if (!item.type || this.runs.get(item.runId)?.status === 'rolled_back') continue
      const row = item.type === 'subagent' ? agentView(item, this.agents.get(item.subagentId)) : item
      if (!['pending', 'running', 'waiting'].includes(row.status)) continue
      const taskId = (row.origin === 'app_owned' && row.subagentId) || nativeId || row.id
      const kind = row.type === 'subagent' ? 'subagent' : row.type === 'command_execution' ?
        (row.monitor ? 'monitor' : 'command') : 'background_task'
      if (row.remoteChild) children.set(taskId, row.remoteChild.environmentId + ':' + row.remoteChild.threadId)
      pending.set(taskId, { taskId, kind, childThreadId: row.childThreadId || undefined,
        description: row.title || row.description || row.toolName || undefined })
    }
    // 服务商的任务摘要优先，保留本地子会话入口；不把命令正文和执行结果复制到任务页。
    for (const provider of this.providerThreads.values()) {
      if (this.providerThreadId && provider.id !== this.providerThreadId) continue
      for (const task of provider.pendingBackgroundTasks ?? []) {
        if (!task.taskId || foreground.has(task.taskId) || live.has(task.runId) ||
          this.runs.get(task.runId)?.status === 'rolled_back') continue
        const previous = pending.get(task.taskId)
        pending.set(task.taskId, { taskId: task.taskId, kind: task.kind, sourceThreadId: task.sourceThreadId,
          childThreadId: task.childThreadId || previous?.childThreadId, description: task.description || previous?.description,
          needsUserAction: task.needsUserAction, awaited: task.awaited })
      }
    }
    if (!pending.size) return undefined
    // 同一个子会话的后续指令只算一个任务，流式文本变化不触发任务页刷新。
    const seen = new Set<string>()
    const tasks = Array.from(pending.values()).filter(task => {
      const child = task.childThreadId || children.get(task.taskId)
      if (!child) return true
      if (seen.has(child)) return false
      seen.add(child)
      return true
    })
    this.lastBackground = previousSummary && JSON.stringify(previousSummary.tasks) === JSON.stringify(tasks)
      ? previousSummary : { threadId: this.id, tasks }
    return this.lastBackground
  }

  /** 只向当前实例提供它实际声明的目标能力。 */
  supportsGoals(instanceId: string): boolean {
    const provider = this.providerThreads.get(this.providerThreadId)
    return provider?.providerInstanceId === instanceId &&
      this.turnCapabilities.get(provider.providerSessionId)?.supportsNativeGoals === true
  }

  /** 结束帧可能省略用量，只有 OpenCode 明确改为提供单轮累计值时才撤下旧报告。 */
  private recordUsage(turn: any): void {
    if (turn.tokenUsage) {
      this.usageByTurn.delete(turn.id)
      this.usageByTurn.set(turn.id, turn)
    } else if (turn.nativeTurnRef?.driver === 'opencode' && turn.completedAt != null && turn.turnTokenUsage) {
      this.usageByTurn.delete(turn.id)
    }
  }

  /** 优先采用当前服务商最新的有效报告。若压缩晚于报告，旧用量已失效。 */
  private contextUsage(provider: any, compaction: any): string {
    let latest: any
    for (const turn of this.usageByTurn.values()) {
      if (provider && turn.providerThreadId !== provider.id) continue
      const runId = this.attemptRuns.get(turn.runAttemptId)
      if (runId && this.runs.get(runId)?.status === 'rolled_back') continue
      if (!latest || usageTime(turn.tokenUsage.updatedAt) >= usageTime(latest.updatedAt)) latest = turn.tokenUsage
    }
    const usage = latest ?? provider?.contextUsage
    let used = usage?.usedTokens
    let limit = usage?.maxTokens
    if (compaction && (!usage || usageTime(compaction.completedAt ?? compaction.updatedAt) >
      usageTime(latest?.updatedAt ?? provider.updatedAt))) {
      used = compaction.afterTokenCount
      limit = limit ?? provider?.contextUsage?.maxTokens
    }
    if (used == null) return ''
    if (!limit) return String(used)
    return used + ' / ' + limit + ' · ' + Math.min(100, Math.round(100 * used / limit)) + '%'
  }

  /** 请求完整 turn-item 事件，不声明客户端尚未实现的文本差量能力。 */
  apply(frame: any): boolean {
    if (frame.kind === 'snapshot') {
      this.reset(frame)
      return true
    }
    if (frame.kind === 'synchronized') {
      if (frame.eventLogId) this.logId = frame.eventLogId
      return false
    }
    if (frame.kind !== 'event' || frame.sequence <= this.sequence) return false
    const event = frame.event
    const payload = event.payload
    this.sequence = frame.sequence
    if (event.threadId !== this.id) return false
    if (event.type.startsWith('thread.') && payload?.id === this.id && 'activeProviderThreadId' in payload) {
      if (this.providerThreadId !== (payload.activeProviderThreadId || '')) this.backgroundChanged = true
      this.providerThreadId = payload.activeProviderThreadId || ''
      return true
    }
    switch (event.type) {
      case 'checkpoint.captured':
        this.checkpointSequence = frame.sequence
        break
      case 'provider-session.attached':
      case 'provider-session.updated': this.turnCapabilities.set(payload.id, payload.capabilities.turns); break
      case 'provider-session.detached': this.turnCapabilities.delete(payload.providerSessionId); break
      case 'run-attempt.created':
      case 'run-attempt.updated': this.attemptRuns.set(payload.id, payload.runId); break
      case 'provider-turn.updated': this.recordUsage(payload); break
      case 'provider-thread.updated':
        this.providerThreads.set(payload.id, payload)
        this.backgroundChanged = true
        break
      case 'message.updated': this.messages.set(payload.id, payload); break
      case 'turn-item.updated': this.trackWork(payload); this.updateRow(payload); break
      case 'subagent.updated': {
        this.backgroundChanged = true
        const previous = this.agents.get(payload.id)
        const agent = { ...payload }
        if (previous) {
          for (const key of ['prompt', 'result']) {
            const omitted = key + 'Omitted'
            if (agent[omitted] && !previous[omitted] && previewMatches(agent[key], previous[key])) {
              agent[key] = previous[key]
              agent[omitted] = false
            }
          }
        }
        this.agents.set(agent.id, agent)
        for (const row of this.rows.values()) {
          if (row.subagentId === agent.id) this.rendered.delete(row.id)
        }
        break
      }
      case 'run.created':
      case 'run.updated':
        this.runs.set(payload.id, payload)
        this.backgroundChanged = true
        break
      case 'runtime-request.updated': {
        this.requests.set(payload.id, payload)
        const card = this.requestRows.get(payload.id)
        if (card) this.rendered.delete(card.id)
        break
      }
      default: return false
    }
    return true
  }

  /** 详情事件可能先于列表到达，新一轮开始后不再接受上一轮的建议。 */
  isLatestCompletedRun(runId: string): boolean {
    const source = this.runs.get(runId)
    if (source?.status !== 'completed') return false
    for (const run of this.runs.values()) {
      if (run.ordinal > source.ordinal && run.status !== 'rolled_back' &&
        !(run.status === 'cancelled' && run.startedAt === null)) return false
    }
    return true
  }

  /** 单独检查待编辑轮次，不用校验快照覆盖当前时间线或阅读位置。 */
  canEditQueue(original: QueuedMessage, snapshot?: any): boolean {
    if (!this.ready || original.threadId !== this.id) return false
    const data = snapshot?.projection
    if (snapshot && data?.thread?.id !== this.id) return false
    const run = data ? data.runs.find((r: any) => r.id === original.runId) : this.runs.get(original.runId)
    const msg = data ? data.messages.find((m: any) => m.id === original.userMessageId) :
      this.messages.get(original.userMessageId)
    return !!run && !!msg && sameQueuedMessage(original, queueItem(run, msg))
  }

  /** 以服务端队列为准，已排队的文字不在会话中再显示一次。 */
  detail(): Detail {
    const messages: Message[] = []
    // 同一消息从排队提升为补充时，服务端可能同时保留两个展示行，按消息编号去重。
    const seenMessages = new Set<string>()
    const waiting = Array.from(this.runs.values()).filter(run => run.status === 'queued')
      .sort((a, b) => (a.queuePosition ?? a.ordinal) - (b.queuePosition ?? b.ordinal))
    const queued = new Set(waiting.map(run => run.userMessageId))
    const queue = waiting.map(run => queueItem(run, this.messages.get(run.userMessageId)))
    // 主动发起的 /compact 在首条压缩事件抵达前也只能排队。自动压缩则由服务商能力决定。
    const provider = this.providerThreads.get(this.providerThreadId)
    const active = Array.from(this.runs.values()).find(run =>
      ['preparing', 'starting', 'running', 'waiting'].includes(run.status))
    let prompt = this.messages.get(active?.userMessageId)
    let latestCompaction: any
    let compactRunning = false
    let compactEnded = false
    // 以轮次为单位合并停止事件，保留失败或超时的诊断。
    const stopped = new Set<string>()
    for (const item of this.rows.values()) {
      if (item.type === 'run_interrupt_result' && item.runId) stopped.add(item.runId)
    }
    for (const row of this.rows.values()) {
      if (row.type === 'run_interrupt_request' && stopped.has(row.runId)) continue
      const run = this.runs.get(row.runId)
      if (run?.status === 'rolled_back' || (row.type === 'user_message' && row.inputIntent === 'queued_turn' &&
        (queued.has(row.messageId) || run?.status === 'cancelled' && !run.startedAt))) continue
      if (active && row.type === 'user_message' && row.messageId === active.userMessageId) prompt = row
      if (row.type === 'compaction' && (!provider || !row.providerThreadId || row.providerThreadId === provider.id)) {
        if (row.status === 'completed') latestCompaction = row
        if (active && row.runId === active.id) {
          if (row.status === 'running') compactRunning = true
          if (['completed', 'failed', 'interrupted', 'cancelled'].includes(row.status)) compactEnded = true
        }
      }
      if (row.messageId) {
        if (seenMessages.has(row.messageId)) continue
        seenMessages.add(row.messageId)
      }
      let message = this.rendered.get(row.id)
      if (!message) {
        const req = this.requests.get(row.requestId)
        const cannotRespond = req?.status === 'pending' && req.responseCapability?.type === 'not_resumable'
        message = renderItem(this.displayRow(row), req?.status === 'pending' && !cannotRespond, cannotRespond)
        if (message?.role === 'plan' && row.planId !== this.actionablePlan) message.role = 'assistant'
        if (message) this.rendered.set(row.id, message)
      }
      if (message) messages.push(message)
    }
    const context = this.contextUsage(provider, latestCompaction)
    const command = prompt?.attachments?.length ? '' : prompt?.text?.trim().toLowerCase() || ''
    const explicit = command === '/compact' && !compactEnded
    const allowSteer = this.turnCapabilities.get(provider?.providerSessionId)?.activeSteeringDuringCompaction === true
    const compactionBlocksSteering = explicit || (compactRunning && (!allowSteer || /^\/compact(?:\s|$)/.test(command)))
    return { id: this.id, messages, older: !!this.cursor, queue, context, background: this.backgroundWork(),
      checkpointSequence: this.checkpointSequence, compacting: explicit || compactRunning, compactionBlocksSteering }
  }

  /** 组装答复，防止其他设备处理后手机仍向已结束的请求提交内容。 */
  response(requestId: string, decision: string, answersJson: string): any {
    const row = this.requestRows.get(requestId)
    const form = answersJson ? JSON.parse(answersJson) : {}
    if (row?.type === 'secret_request' && row.secretStatus === 'pending') {
      const answer = decision === 'decline' ? { type: 'decline' } : secretAnswer(row, form)
      return { turnItemId: row.id, answer }
    }
    const req = this.requests.get(requestId)
    if (!row || req?.status !== 'pending' || req.responseCapability?.type === 'not_resumable') {
      throw new Error('请求已经过期或已在其他设备处理')
    }
    if (row.type === 'approval_request') {
      if (!decision || (row.options?.length && !row.options.some((opt: any) => opt.decision === decision))) {
        throw new Error('此请求不支持所选审批方式')
      }
      return { requestId, decision }
    }
    return { requestId, answers: userAnswers(row, form) }
  }
}
