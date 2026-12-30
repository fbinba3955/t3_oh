import util from '@ohos.util'
import type { BackgroundSummary, Shell } from '../model/Types'
import type { Transport } from '../protocol/Transport'

/** 只展示主机已投影的任务摘要，不获取后台命令的参数、输出或令牌。 */
export interface Activity {
  key: string
  threadId: string
  title: string
  detail: string
  waiting: boolean
  awaited?: boolean
  startedAt: number
}

export interface Activities {
  background: Activity[]
  threads: Activity[]
}

/** 一个后台任务可能同时出现在父子会话的投影中。按来源去重，优先打开对应的本机子会话。 */
export function activities(shell: Shell, detailTasks?: BackgroundSummary): Activities {
  const threads = new Map(shell.threads.map(thread => [thread.id, thread]))
  const projects = new Map(shell.projects.map(project => [project.id, project.name]))
  const background = new Map<string, Activity>()
  const active: Activity[] = []
  const kinds: Record<string, string> = { command: '后台命令', subagent: '子任务', monitor: '监控' }
  for (const thread of shell.threads) {
    if (thread.archived) continue
    // 当前会话有活跃轮次或正在排队时，主机可能只在详情中保留早先轮次的后台工作。
    let tasks = thread.pendingBackgroundTasks ?? []
    if (detailTasks && detailTasks.threadId === thread.id && !tasks.length &&
      (thread.activeRunId || thread.runStatus === 'queued')) tasks = detailTasks.tasks
    for (const task of tasks) {
      const source = threads.get(task.sourceThreadId ?? '') ?? thread
      const target = threads.get(task.childThreadId ?? '') ?? source
      const key = (task.sourceThreadId || thread.id) + ':' + task.taskId
      const kind = kinds[task.kind] || '后台任务'
      background.set(key, {
        key, threadId: target.id, title: task.description || target.title,
        detail: kind + ' · ' + source.title, waiting: !!task.needsUserAction,
        awaited: task.awaited || task.kind === 'subagent' || task.kind === 'background_task',
        // 后台摘要没有独立开始时间，不能用会话最后发言时间冒充任务时长。
        startedAt: 0
      })
    }
    if (thread.status !== 'running' && thread.status !== 'waiting') continue
    // 活跃的子会话以父任务为来源，已经分叉的普通会话仍显示项目名。
    const parent = thread.parentId && !thread.forked ? threads.get(thread.parentId) : undefined
    active.push({
      key: thread.id, threadId: thread.id, title: thread.title,
      detail: parent ? '子任务 · ' + parent.title : projects.get(thread.project) || '项目会话',
      waiting: thread.status === 'waiting', startedAt: thread.activityRunStartedAt || 0
    })
  }
  const items = Array.from(background.values()).sort((a, b) => Number(b.waiting) - Number(a.waiting))
  return { background: items, threads: active }
}

/** 仅在主机提供了本轮实际开始时间时显示耗时。 */
export function activityLabel(item: Activity, now: number): string {
  if (item.waiting) return '待处理'
  if (item.awaited) return '等待完成'
  if (!item.startedAt || item.startedAt > now) return '运行中'
  const seconds = Math.floor((now - item.startedAt) / 1000)
  if (seconds < 60) return '运行中 · ' + seconds + ' 秒'
  if (seconds < 3600) return '运行中 · ' + Math.floor(seconds / 60) + ' 分'
  return '运行中 · ' + Math.floor(seconds / 3600) + ' 小时'
}

interface Schedule {
  type: string
  timeOfDay?: string
  weekdays?: number[]
  everyMs?: number
  runAt?: string
}

interface TaskModel {
  instanceId: string
  model: string
}

export interface ScheduledTask {
  id: string
  title: string
  prompt: string
  enabled: boolean
  projectId: string
  threadId: string | null
  threadMode?: string
  schedule: Schedule
  workspaceStrategy: { type: string }
  modelSelection: TaskModel
  runtimeMode: string
  interactionMode: string
  creationSource: string
  updatedAt: string
  nextRunAt: string | null
  // 主机派发成功时，智能体仍可能排队或执行中。
  lastRunAt?: string | null
  lastRunStatus?: string
  lastRunQueued?: boolean
  lastRunInProgress?: boolean
  blockedByPolicy?: string
}

export interface TaskSnapshot {
  tasks: ScheduledTask[]
  timeZone?: string
}

/** 行内容变化才替换对应节点，键中不包含执行指令和回调配置。 */
export function taskRowKey(task: ScheduledTask, index: number): string {
  return JSON.stringify([index, task.id, task.title, task.enabled, task.schedule.type, task.nextRunAt, task.blockedByPolicy,
    task.updatedAt, task.lastRunAt, task.lastRunStatus, task.lastRunQueued, task.lastRunInProgress])
}

/** 订阅每次返回该主机的完整任务列表，包括主机使用的 IANA 时区。 */
export function watchTasks(client: Transport, receive: (snapshot: TaskSnapshot) => void,
  fail: (reason: string) => void): () => void {
  return client.subscribe('scheduledTasks.subscribe', {}, (snapshot: TaskSnapshot) => {
    if (!Array.isArray(snapshot.tasks)) throw new Error('任务列表格式错误')
    receive(snapshot)
  }, fail)
}

/** 已触发的单次任务没有下次时间，直接展示主机本次执行进度。 */
export function nextRun(task: ScheduledTask, zone: string): string {
  if (task.schedule.type === 'once' && !task.nextRunAt && task.lastRunStatus && task.lastRunStatus !== 'never') {
    let state = '执行中'
    if (task.lastRunStatus === 'failed') state = '执行失败'
    if (task.lastRunStatus === 'succeeded') {
      state = task.lastRunQueued ? '排队中' : task.lastRunInProgress ? '执行中' : '已执行'
    }
    const last = Date.parse(task.lastRunAt ?? '')
    return Number.isFinite(last) ? runTime(last, zone, state) : state
  }
  if (!task.enabled) return '已暂停 · 仅主机调度'
  if (task.blockedByPolicy) return '主机策略已阻止执行'
  if (task.schedule.type === 'webhook') return '等待 Webhook 触发'
  const value = Date.parse(task.nextRunAt ?? '')
  return Number.isFinite(value) ? runTime(value, zone, '下次') : '主机尚未安排下次执行'
}

/** 按主机时区格式化绝对时刻。时区缺失或设备无法识别时明确标为 UTC。 */
function runTime(value: number, zone: string, label: string): string {
  const date = new Date(value)
  if (zone) {
    try {
      const time = date.toLocaleString('zh-CN', {
        timeZone: zone, year: 'numeric', month: '2-digit', day: '2-digit',
        hour: '2-digit', minute: '2-digit', hour12: false
      })
      return zone + ' · ' + label + ' ' + time
    } catch {
      // 设备时区库可能落后于主机。
    }
  }
  return 'UTC · ' + label + ' ' + date.toISOString().slice(0, 16).replace('T', ' ')
}

/** 用本机时间编辑一次性任务，提交时再转成含时区的 ISO 时间。 */
export function localRunTime(runAt?: string): string {
  const date = runAt ? new Date(runAt) : new Date(Date.now() + 3600000)
  const local = new Date(date.getTime() - date.getTimezoneOffset() * 60000)
  return local.toISOString().slice(0, 16).replace('T', ' ')
}

export interface TaskDraft {
  title: string
  prompt: string
  enabled: boolean
  projectId: string
  provider: string
  model: string
  kind: string
  time: string
  weekdays: number[]
  minutes: string
  once: string
  openedOnce: string
}

/** 以主机原值保留手机未编辑的精度和 Webhook 配置，避免只改标题也重置调度。 */
function scheduleFor(draft: TaskDraft, original?: Schedule): Schedule {
  if (original?.type === 'webhook') return original
  if (draft.kind === 'interval') {
    const minutes = draft.minutes.trim()
    if (original?.type === 'interval' && original.everyMs && original.everyMs >= 60000 &&
      minutes === String(original.everyMs / 60000)) {
      return original
    }
    const everyMs = Number(minutes) * 60000
    if (!/^\d+$/.test(minutes) || everyMs < 60000 || !Number.isSafeInteger(everyMs)) {
      throw new Error('间隔请填写至少 1 分钟的整数')
    }
    return { type: 'interval', everyMs }
  }
  if (draft.kind === 'once') {
    const text = draft.once.trim()
    if (original?.runAt && text === draft.openedOnce) return original
    const date = new Date(text.replace(' ', 'T'))
    if (!Number.isFinite(date.getTime()) || localRunTime(date.toISOString()) !== text) {
      throw new Error('请输入有效的手机日期和时间，如 2027-01-31 09:00')
    }
    if (draft.enabled && date.getTime() <= Date.now()) throw new Error('请选择未来的执行时间')
    return { type: 'once', runAt: date.toISOString() }
  }
  if (draft.kind !== 'fixed_time') throw new Error('请在电脑端编辑此触发类型')
  const timeOfDay = draft.time.trim()
  if (!/^([01]?\d|2[0-3]):[0-5]\d$/.test(timeOfDay)) throw new Error('请输入 24 小时时间，如 09:30')
  if (!draft.weekdays.length) throw new Error('至少选择一个执行日')
  if (draft.weekdays.length === 7) return { type: 'fixed_time', timeOfDay }
  return { type: 'fixed_time', timeOfDay, weekdays: draft.weekdays.slice().sort((a, b) => a - b) }
}

/** 同一份新建草稿重试使用同一个命令编号，防止网络超时后重复创建。 */
export function newCommandId(): string {
  return util.generateRandomUUID(true)
}

/** 编辑时保留绑定会话、发送方式、门控脚本、工作区和未修改的模型选项。 */
export async function saveTask(client: Transport, draft: TaskDraft, original: ScheduledTask | null,
  commandId: string, shell: Shell): Promise<void> {
  const title = draft.title.trim()
  const prompt = draft.prompt.trim()
  if (!title || !prompt) throw new Error('请填写任务名称和执行指令')
  if (prompt.length > 120000) throw new Error('执行指令不能超过 120000 个字符')
  if (!shell.projects.some(project => project.id === draft.projectId)) throw new Error('请选择有效项目')
  const old = original?.modelSelection
  const same = old && old.instanceId === draft.provider && old.model === draft.model
  if (!same && !shell.models.some(item => item.provider === draft.provider && item.model === draft.model)) {
    throw new Error('请选择主机上的可用模型')
  }
  const modelSelection = same ? old : { instanceId: draft.provider, model: draft.model }
  const schedule = scheduleFor(draft, original?.schedule)
  // 编辑不传 threadId，主机可保留表单打开后才建立的会话绑定。
  await client.rpc('scheduledTasks.upsert', {
    ...(original ? { id: original.id, requireExisting: true } : { commandId, threadMode: 'new_thread' }),
    title, prompt, enabled: draft.enabled, projectId: draft.projectId, schedule, modelSelection,
    creationSource: original?.creationSource ?? 'mobile',
    workspaceStrategy: original?.workspaceStrategy ?? { type: 'root' },
    runtimeMode: original?.runtimeMode ?? 'approval-required',
    interactionMode: original?.interactionMode ?? 'default'
  })
}

/** 开关单独提交，避免覆盖另一端刚编辑的任务。 */
export async function setTaskEnabled(client: Transport, id: string, enabled: boolean): Promise<void> {
  await client.rpc('scheduledTasks.setEnabled', { id, enabled })
}

/** 仅在用户确认后删除指定任务，列表状态由主机订阅更新。 */
export async function deleteTask(client: Transport, id: string): Promise<void> {
  await client.rpc('scheduledTasks.delete', { id })
}
