/** 主机提供的实例标识样式，模型选择与历史会话共用。 */
export interface AgentMark {
  driver: string
  badge: string
  accent: string
  ink: string
  iconUrl?: string
}

/** 显示名称可以本地化，提交时使用服务商提供的档位标识。 */
export interface SpeedTier {
  id: string
  label: string
}
export interface ModelSpeed {
  options: SpeedTier[]
  current: string
  // 部分实例仅提供布尔型 fastMode，不能向它提交 serviceTier。
  toggle: boolean
}

// 同一主机上的模型按服务商实例区分，不能按显示名称合并。
export interface ModelChoice {
  agent?: AgentMark
  provider: string
  label: string
  model: string
  efforts: string[]
  speed?: ModelSpeed
}
export interface Selection {
  provider: string
  model: string
  effort: string
  // 未明确选择时沿用主机设置，兼容旧会话和本地默认配置。
  speed?: string
  mode: string
  plan: boolean
}
/** 发送前持久化这三个标识，断线恢复时以实际会话消息核对是否送达。 */
export interface SendIds {
  threadId: string
  messageId: string
  commandId: string
}
/** 电脑端为项目指定的标记，优先于目录中自动发现的图片。 */
export type ProjectIconOverride =
  { kind: 'emoji', emoji: string } |
  { kind: 'monogram', text: string, color: string } |
  { kind: 'lucide', name: string, color: string }

export interface Project {
  sourceId?: string
  // 多主机列表的展示名带主机前缀，自动缩写和配色始终按原名生成。
  sourceName?: string
  projectIcon?: ProjectIconOverride
  faviconPath?: string
  // 临时会话的目录由主机维护，新建页只显示专用入口。
  scratch?: boolean
  id: string
  name: string
  cwd: string
}
/** 浏览结果来自所连电脑，路径和分隔符均按电脑的操作系统解释。 */
export interface FolderEntry {
  name: string
  fullPath: string
}
export interface FolderListing {
  parentPath: string
  entries: FolderEntry[]
}
export interface BackgroundTask {
  taskId: string
  kind: string
  description?: string
  childThreadId?: string
  sourceThreadId?: string
  needsUserAction?: boolean
  awaited?: boolean
}
/** 活跃轮次期间会话列表可能省略后台任务，详情仅补充所属会话。 */
export interface BackgroundSummary {
  threadId: string
  tasks: BackgroundTask[]
}
/** 当前服务商报告的持续目标，状态以服务端为准。 */
export interface ThreadGoal {
  objective: string
  status: string
  timeUsedSeconds?: number
  tokensUsed?: number
  tokenBudget?: number | null
  checks?: number
  lastCheck?: string
}
export interface Thread {
  // 仅融合列表携带来源信息，原始 ID 用于本机草稿、复制和协议调用。
  sourceId?: string
  sourceLabel?: string
  originalId?: string
  agent?: AgentMark
  goal?: ThreadGoal
  goalDriver?: string
  runStatus?: string
  activeRunId?: string
  branch?: string
  agentCount?: number
  planReady?: boolean
  id: string
  project: string
  title: string
  time: number
  status: string // running / waiting / idle / failed
  archived: boolean
  // 主机的「搞定」标记独立于归档和单轮执行结果。
  settled?: boolean
  requestKind?: string
  requestId?: string
  pendingBackgroundTasks?: BackgroundTask[]
  activityRunStartedAt?: number
  pinned?: boolean
  activityTime?: number
  worktreePath?: string
  parentId?: string
  // 主机同时为分叉会话和子智能体提供父会话，展示时需区分两者。
  forked?: boolean
  selection: Selection
}
export interface Shell {
  projects: Project[]
  threads: Thread[]
  models: ModelChoice[]
  // 当前连接确认支持建议后提供，重连后需重新订阅。
  suggestionEpoch?: number
}
/** 仅用于当前会话的输入提示，未接受时不写入草稿或缓存。 */
export interface PromptSuggestion {
  runId: string
  text: string
}
/** 展示名可能重复，选择与提交始终使用服务商的原始选项值。 */
export interface QuestionOption {
  label: string
  value: string
  description?: string
  preview?: string
}
export interface Question {
  id: string
  text: string
  header?: string
  initialAnswer?: string
  options: QuestionOption[]
  multi: boolean
  secret: boolean
  required?: boolean
  allowCustomAnswer?: boolean
  minSelections?: number
  maxSelections?: number
}
export interface Message {
  id: string
  role: string // user / assistant / tool / thinking / approval / question / plan / system
  text: string
  streaming?: boolean
  title?: string
  command?: boolean
  // 工具卡按协议类型和状态呈现，不能从可能已本地化的标题判断。
  toolKind?: string
  // 仅用于内存预览。被省略的消息仍会分隔前后两组工具。
  toolGroupBreak?: boolean
  status?: string
  exitCode?: number
  savedOutputPath?: string | null
  // 运行中订阅命令流，结算后仅在内容被省略时读取一次完整条目。
  outputMode?: 'stream' | 'fetch'
  detailHint?: string
  agentThreadId?: string
  changesJson?: string
  changeCount?: string
  decisions?: string[]
  questions?: Question[]
  // 提供方进程已无法接收答复，保留题目和提示，但不可再次提交。
  cannotRespond?: boolean
  attachmentsJson?: string
  mcpServer?: string
  mcpThreadId?: string
  mcpProviderThreadId?: string
  mcpNoticeAt?: number
}
/** 排队编辑绑定主机轮次与原消息，文字相同或队列重排时仍能精确定位。 */
export interface QueuedMessage {
  threadId: string
  runId: string
  userMessageId: string
  status: string
  text: string
  model: string
  provider: string
  attachmentCount: number
  revision: string
  editable: boolean
}

export interface Detail {
  id: string
  messages: Message[]
  older: boolean
  queue: QueuedMessage[]
  context?: string
  compacting?: boolean
  compactionBlocksSteering?: boolean
  // 最近一次检查点事件的序号，仅用于通知当前工作区。
  checkpointSequence?: number
  background?: BackgroundSummary
}
