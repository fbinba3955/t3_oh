import { HostList } from './HostList'
import { common, ConfigurationConstant } from '@kit.AbilityKit'
import { util } from '@kit.ArkTS'
import { CloudAccount } from '../protocol/CloudAccount'
import { CloudRelay } from '../protocol/CloudRelay'
import { Host, Transport } from '../protocol/Transport'
import { probeRoutes, reportedRoutes, RouteAttempt, routeKey, routeLabel, RouteNetwork, routesFor } from '../protocol/Routes'
import { Session } from '../protocol/Session'
import { Shell, Detail, Selection, Thread, ModelChoice, SendIds } from './Types'
import { Store } from './Store'
import { cacheKey, ConversationCache } from './ConversationCache'
import { EntryRoute } from './EntryRoute'
import { Notify } from './Notify'
import { BackgroundSync } from './BackgroundSync'

/** 只记消息标识、行内偏移和末条进度，不在阅读记录中保留消息正文。 */
export interface ReadingPosition {
  messageId: string
  offset: number
  tailId: string
  tailLength: number
  more: boolean
}

/** 新会话从需要审批的权限起步。 */
export function defaults(): Selection {
  return { provider: '', model: '', mode: 'approval-required', effort: '', plan: false }
}

/** 避免弹窗尚未确认时修改正在使用的设置。 */
export function copyChoice(value: Selection): Selection {
  return { provider: value.provider, model: value.model, mode: value.mode, effort: value.effort,
    speed: value.speed, plan: value.plan }
}

/** 只有实例和模型都一致时，才可以独立合并推理等级与速度。 */
function sameModel(a: Selection, b: Selection): boolean {
  return a.provider === b.provider && a.model === b.model
}

/** 协议、缓存与弹窗创建对象的字段顺序不同，不能用 JSON 字符串比较。 */
function sameChoice(a: Selection, b: Selection): boolean {
  return sameModel(a, b) && a.effort === b.effort && a.speed === b.speed && a.mode === b.mode && a.plan === b.plan
}

/** 同时记录确认时的电脑配置，只保留用户实际修改且电脑尚未更新的选项。 */
interface ChoiceEdit {
  base: Selection
  choice: Selection
}

/** 协议值只在发送时使用，界面统一显示权限含义。 */
export function modeLabel(mode: string): string {
  if (mode === 'auto-accept-edits') return '自动接受编辑'
  if (mode === 'auto') return '自动执行'
  if (mode === 'full-access') return '完整访问'
  return '需要审批'
}

/** 当前主机的 UI 状态。窗口宽度变化时沿用已有连接和输入。 */
@ObservedV2
export class Client {
  @Trace width: number = 360
  // 固定页面编号，隐藏可选入口时不改变当前页和各入口的含义。
  @Trace tab: number = 0
  @Trace showUsage: boolean = true
  @Trace showTasks: boolean = false
  @Trace overlay: string = ''
  @Trace ready: boolean = false
  @Trace hosts: Host[] = []
  @Trace cloudHosts: Host[] = []
  // 只随当前登录和环境保留，退出账号时清空。与手动配对的长期授权分开。
  @Trace private discovered: Host[] = []
  @Trace accountName: string = ''
  @Trace syncing: boolean = false
  @Trace cloudError: string = ''
  @Trace current: Host | null = null
  // 延迟只描述最近一次探测，未连接的线路不持久化在线状态。
  @Trace routeDelays: Map<string, number> = new Map()
  @Trace refreshingRoutes: boolean = false
  @Trace routeTip: string = ''
  private network: RouteNetwork = new RouteNetwork()
  private attempt: RouteAttempt = new RouteAttempt()
  private routeRevision: number = 0
  private routeTimer: number = -1
  private checkOnResume: boolean = false
  @Trace status: string = 'offline'
  @Trace reason: string = ''
  @Trace error: string = ''
  @Trace pairing: boolean = false
  @Trace link: string = ''
  @Trace shell: Shell = { projects: [], threads: [], models: [] }
  @Trace detail: Detail = { id: '', messages: [], queue: [], older: false }
  // 后台继续消费订阅，但不让每份快照都触发 ArkUI 依赖更新。每类最多保留一份。
  private backgroundShell?: Shell
  private backgroundDetail?: Detail
  private mergedUpdates: number = 0
  @Trace loading: boolean = false
  @Trace opening: boolean = false
  // 读本机文件时先保持页面框架；收到主机快照后，迟到的缓存不得再覆盖。
  @Trace readingListCache: boolean = false
  @Trace readingDetailCache: boolean = false
  @Trace shellLive: boolean = false
  @Trace detailLive: boolean = false
  cache: ConversationCache = new ConversationCache()
  // 仍然串行发送，但只锁住等待本次回执的草稿，允许切换后编辑另一会话。
  @Trace private sendingKey: string = ''
  // 附件挑选期间可能重新进入编辑页并完成了一次发送，旧结果不可追加到下一条。
  private sendVersion: number = 0
  @Trace pending: string = ''
  @Trace responding: boolean = false
  @Trace chat: boolean = false
  @Trace threadId: string = ''
  // 只有从待办直达条进入时，才让实时首屏优先定位审批或提问。
  @Trace focusRequest: boolean = false
  @Trace projectId: string = ''
  @Trace draft: string = ''
  @Trace draftFlags: Map<string, boolean> = new Map()
  @Trace attachments: string = '[]'
  @Trace selection: Selection = defaults()
  // 只在打开会话时读取一次，流式消息更新不访问本地偏好。
  private choiceEdit?: ChoiceEdit
  @Trace workspace: boolean = false
  @Trace filePath: string = ''
  @Trace line: number = 0
  @Trace initialTab: string = ''
  @Trace collapsed: boolean = false
  @Trace byProject: boolean = true
  @Trace byActivity: boolean = false
  // 会话页的铃铛独立于常规分组、排序和通知偏好，所有主机共用本机选择。
  @Trace latestFirst: boolean = false
  @Trace expandedTools: boolean = false
  // 空白处理默认不传参数，由主机分别决定工作区和检查点的行为。
  @Trace diffWhitespace: string = 'host'
  @Trace foldDiff: boolean = false
  @Trace colorDiff: boolean = true
  // 只控制本机是否接收下一句建议，不改电脑上其他客户端的偏好。
  @Trace promptSuggestions: boolean = false
  @Trace font: number = 16
  @Trace theme: number = -1
  @Trace flags: boolean[] = [false,false,false,false]
  @Trace diagnostics: string[] = []
  @Trace transport: Transport | null = null
  session: Session | null = null
  store: Store = new Store()
  account: CloudAccount = new CloudAccount((value: string) => this.store.saveAccount(value))
  private relay: CloudRelay = new CloudRelay(() => this.account.jwt())
  private cloudGeneration: number = 0
  notify: Notify = new Notify()
  // 设备级选择，和四种消息提醒独立。未授权时不主动弹出通知申请。
  @Trace keepAlive: boolean = false
  private backgroundSync?: BackgroundSync
  private context?: common.UIAbilityContext
  // 页面销毁或需要重新签署时，旧实例的异步读取不能再次发起连接。
  private disposed: boolean = false
  private generation: number = 0
  private linkThread: string = ''
  private requested: number = 0
  @Trace foreground: boolean = true
  // 按最近阅读顺序保留 32 个位置，无需订阅列表刷新或写入磁盘。
  private positions: Map<string, ReadingPosition> = new Map()

  // 主窗口独占生命周期和页面偏好。附加实例只启动本机的网络连接与订阅。
  // 重新建立同名主机时也必须重建旧表单和回调。
  readonly instanceKey: string = util.generateRandomUUID()
  @Trace private owner: Client | undefined = undefined
  @Trace private peers: Client[] = []
  @Trace private selectedIds: string[] = []
  @Trace private focusId: string = ''
  @Trace multiMode: boolean = false
  private projection: HostList = new HostList()

  /** 页面级操作（导航、弹层、外观）始终由同一个窗口处理。 */
  get ui(): Client {
    return this.owner ?? this
  }

  /** 使用环境 ID 去重，授权和地址仍由原有线路管理维护。 */
  @Computed
  get computers(): Host[] {
    const hosts = new Map<string, Host>()
    for (const host of this.hosts.concat(this.cloudHosts)) hosts.set(host.id, host)
    if (this.current) hosts.set(this.current.id, this.current)
    return Array.from(hosts.values())
  }

  /** 列表与通知仅访问已选的连接。 */
  @Computed
  get members(): Client[] {
    return this.current ? [this as Client].concat(this.peers) : []
  }

  /** 详情、文件及发送使用同一实例。切换详情不会断开其他电脑。 */
  @Computed
  get target(): Client {
    return this.peers.find(p => p.current?.id === this.focusId) ?? this
  }

  // 新建、用量和任务面板临时指定数据源，和正在查看的会话分开。
  @Trace panelHost: string = ''

  /** 未指定时默认上次打开会话的主机。 */
  @Computed
  get panelClient(): Client {
    return this.member(this.panelHost) ?? this.target
  }

  /** 同名主机在菜单和来源标签使用相同的简称。 */
  @Computed
  get displayName(): string {
    return this.current ? this.ui.hostLabel(this.current) : '未连接'
  }

  /** 已选电脑展示实际线路，选择其他主机不改变它的连接。 */
  @Computed
  get connectionHint(): string {
    if (this.status === 'online' && this.current) return routeLabel(this.current)
    if (this.status === 'connecting') return '连接中'
    return this.status === 'expired' ? '授权失效' : '离线'
  }

  /** 增减单台主机，不允许取消最后一台。 */
  toggleMember(id: string): void {
    const ids = this.selectedIds.includes(id) ? this.selectedIds.filter(value => value !== id) :
      this.selectedIds.concat(id)
    this.chooseHosts(ids, true)
  }

  /** 聚合行仅用于展示，打开时定位原始会话。 */
  openRow(row: Thread, pending: boolean = false): void {
    const peer = row.sourceId ? this.member(row.sourceId) : this
    const id = row.originalId ?? row.id
    if (peer?.shell.threads.some(item => item.id === id)) peer.open(id, '', pending)
  }

  /** 根据来源查找所属连接。连接已移除时不能退回到另一台主机。 */
  member(id: string): Client | undefined {
    return this.members.find(p => p.current?.id === id)
  }

  /** 同名主机用环境标识末尾区分。 */
  hostLabel(host: Host): string {
    return this.computers.some(h => h.label === host.label && h.id !== host.id) ?
      host.label + ' · ' + host.id.slice(-5) : host.label
  }

  /** 只在多选时生成组合键，单机仍复用原有快照。 */
  @Computed
  get projectedShell(): Shell {
    const host = this.current
    if (!host || !this.ui.peers.length) return this.shell
    return this.projection.project(this.shell, host.id, this.ui.hostLabel(host))
  }

  /** 合并的是列表视图，模型目录、工作区与会话详情始终留在各自主机。 */
  @Computed
  get listShell(): Shell {
    if (!this.peers.length) return this.shell
    const result: Shell = { projects: [], threads: [], models: [] }
    for (const peer of this.members) {
      const source = peer.projectedShell
      result.projects = result.projects.concat(source.projects)
      result.threads = result.threads.concat(source.threads)
    }
    return result
  }

  /** 切换详情时只释放之前的详情订阅，输入内容已按主机持久化。 */
  private focus(client: Client): boolean {
    if (!client.current || client.disposed || this.member(client.current.id) !== client) return false
    const previous = this.target
    if (previous !== client && previous.chat) previous.leave()
    this.panelHost = ''
    this.focusId = client.current.id
    if (this.multiMode && this.store.get('multiFocus') !== this.focusId) this.store.put('multiFocus', this.focusId)
    return true
  }

  /** 仅保存环境标识，账号或本机授权变化时重新对照可用主机。 */
  private saveMembers(): void {
    this.store.put('multiHosts', this.multiMode ? JSON.stringify(this.selectedIds) : '')
    this.store.put('multiFocus', this.multiMode ? this.focusId : '')
    this.store.flush()
  }

  /** 使用已恢复的授权清单重新建立连接，不从偏好保存或读取任何令牌。 */
  private restoreMembers(): void {
    const raw = this.store.get('multiHosts')
    if (!raw) return
    try {
      const ids = JSON.parse(raw) as string[]
      if (!Array.isArray(ids) || !ids.length || !ids.every(id => typeof id === 'string')) return
      this.selectedIds = ids
      this.multiMode = true
      this.focusId = this.store.get('multiFocus')
    } catch {
      this.store.put('multiHosts', '')
    }
  }

  /** 取消选中或退出登录时，作废所有在途回调，不影响窗口级监听。 */
  private retire(): void {
    this.disposed = true
    this.disconnect()
  }

  /** 已有连接保留，只有新增电脑才创建独立的 Transport、Session 和线路探测。 */
  private reconcileMembers(): void {
    if (this.owner || this.disposed) return
    const next: Client[] = []
    if (this.multiMode && this.current) {
      for (const host of this.computers) {
        if (host.id === this.current.id || !this.selectedIds.includes(host.id)) continue
        const existing = this.peers.find(p => p.current?.id === host.id)
        const peer = existing ?? new Client()
        peer.owner = this
        peer.store = this.store
        peer.cache = this.cache
        peer.accountName = this.accountName
        peer.relay = this.relay
        const routesChanged = peer.hosts !== this.hosts || peer.cloudHosts !== this.cloudHosts
        if (existing && routesChanged) peer.cancelRoutes()
        peer.hosts = this.hosts
        peer.cloudHosts = this.cloudHosts
        peer.foreground = this.foreground
        const active = peer.current
        const removed = active && (active.cloud ? !this.cloudHosts.some(h => h.id === active.id) :
          !this.hosts.some(h => routeKey(h) === routeKey(active)))
        if (!active || removed) {
          if (removed) peer.disconnect()
          peer.switchHost(host)
          peer.scheduleRoutes()
        } else if (routesChanged) {
          if (!this.cloudHosts.some(h => h.id === host.id)) peer.discovered = []
          if (peer.status !== 'online') peer.scheduleRoutes()
        }
        next.push(peer)
      }
    }
    for (const old of this.peers) {
      if (!next.includes(old)) old.retire()
    }
    if (next.length !== this.peers.length || next.some((p, i) => p !== this.peers[i])) this.peers = next
    this.updateBackground()
  }

  /** 勾选变更一次性提交。删除主连接时优先保留当前正在查看的电脑。 */
  chooseHosts(ids: string[], multi: boolean): void {
    const available = this.computers.filter(h => ids.includes(h.id))
    const primary = available.find(h => h.id === this.current?.id) ??
      available.find(h => h.id === this.target.current?.id) ?? available[0]
    if (!primary) {
      this.error = '请至少选择一台仍可用的主机'
      return
    }
    this.multiMode = multi
    this.selectedIds = multi ? ids : []
    if (!ids.includes(this.focusId) || !multi) this.focusId = primary.id
    this.saveMembers()
    this.overlay = ''
    if (primary.id !== this.current?.id) {
      // 移除首台主机或退出融合模式时，继续查看仍被选中的详情。
      const retained = this.member(primary.id)
      const resume = retained?.chat === true
      const thread = retained?.threadId ?? ''
      const project = retained?.projectId ?? ''
      this.switchHost(retained?.current ?? primary)
      if (resume) this.open(thread, project)
      this.scheduleRoutes()
    } else this.reconcileMembers()
  }

  /** 只在已确认解绑时删除选择。云端查询超时不代表用户取消了勾选。 */
  private pruneMembers(removed: string[]): void {
    if (!this.multiMode || !removed.length) return
    const remaining = this.selectedIds.filter(id => !removed.includes(id))
    if (remaining.length === this.selectedIds.length) return
    this.selectedIds = remaining
    if (!remaining.includes(this.focusId)) {
      if (this.overlay === 'model' || this.overlay === 'files' || this.overlay === 'defaults') this.overlay = ''
      this.focusId = remaining[0] ?? ''
    }
    this.multiMode = remaining.length > 0
    this.saveMembers()
  }

  /** 主授权被移除时优先恢复同环境的其他授权，其次使用还在选中范围的电脑。 */
  private fallbackHost(id: string): Host | undefined {
    const hosts = this.hosts.concat(this.cloudHosts)
    return hosts.find(h => h.id === id) ?? hosts.find(h => h.id === this.focusId && this.selectedIds.includes(h.id)) ??
      hosts.find(h => this.selectedIds.includes(h.id))
  }

  /** 线路刷新分别运行，某一台电脑不可用不阻塞其他主机。 */
  async refreshMembers(): Promise<void> {
    const clients = this.members
    await Promise.all(clients.map(p => p.refreshRoutes(false)))
    if (!this.disposed) this.routeTip = this.members.filter(p => p.status === 'online').length +
      ' / ' + this.members.length + ' 台主机在线'
  }

  /** 复用唯一的系统长时任务，任意已选主机取得快照后即可启用。 */
  private updateBackground(): void {
    const root = this.ui
    if (!root.disposed) root.backgroundSync?.setActive(root.keepAlive &&
      root.members.some(peer => peer.shellLive && peer.status === 'online'))
  }

  /** 列表只用于预览，发送、停止和审批都要等对应会话的实时首屏。 */
  @Computed
  get canInteract(): boolean {
    return this.status === 'online' && this.shellLive && (!this.threadId || this.detailLive)
  }

  /** 直连授权和云账号分开清理，账号切换后不复用同一主机的旧内容。 */
  private cacheScope(host: Host): string {
    return host.cloud ? 'cloud:' + JSON.stringify([this.accountName, host.id]) : 'direct:' + host.id
  }

  /** 同一环境的各条线路共用最近一次已完成握手的版本和时间。 */
  hostVersion(id: string): string {
    const key = cacheKey('version:' + id)
    const saved = key ? this.store.get('version_' + key) : ''
    const live = this.ui.member(id)?.status === 'online'
    if (!saved) return '版本未知 · 暂无连接记录'
    return (live ? '' : '缓存 · ') + saved
  }

  /** 仅记住最近一台云主机的显示名称，按账号及环境摘要匹配，不保存连接地址或授权。 */
  private rememberCloudTitle(host: Host): void {
    const key = cacheKey(this.cacheScope(host))
    if (!key || !host.label.trim()) return
    if (this.store.get('cloudTitleScope') === key && this.store.get('cloudTitle') === host.label) return
    this.store.put('cloudTitleScope', key)
    this.store.put('cloudTitle', host.label)
  }

  /** 用量和会话按同一个授权范围隔离，退出云账号时不再提供旧主机的范围。 */
  usageScope(): string {
    if (!this.current || (this.current.cloud && !this.accountName)) return ''
    return this.cacheScope(this.current)
  }

  /** 主机确认删除后同时丢弃本机预览，不删除该设备的其他会话。 */
  forgetDetail(id: string): void {
    if (this.current) this.cache.removeDetail(this.cacheScope(this.current), id)
    const key = this.choiceKey(id)
    if (key) this.store.put(key, '')
  }

  /** 切回主机时同步命中内存；冷启动读取文件与联网并行，不触发通知或草稿确认。 */
  private restoreList(scope: string, gen: number): void {
    const cached = this.cache.peekShell(scope)
    this.shell = cached ?? { projects: [], threads: [], models: [] }
    this.readingListCache = !cached
    if (cached) return
    this.cache.loadShell(scope).then((preview?: Shell) => {
      if (preview && gen === this.generation && !this.shellLive) {
        this.shell = preview
        console.debug('codex-t3缓存 阶段=列表 来源=本机文件')
      }
    }).catch(() => {
      // 缓存可由系统回收，继续等待主机快照。
    }).finally(() => {
      if (gen === this.generation) this.readingListCache = false
    })
  }

  /** 回读只对本次打开生效。无论缓存命中与否，实时首屏都由 Session 独立获取。 */
  private restoreDetail(id: string, ticket: number): void {
    this.detailLive = false
    this.readingDetailCache = false
    this.opening = false
    if (!id || !this.current) {
      this.detail = { id, messages: [], queue: [], older: false }
      return
    }
    const scope = this.cacheScope(this.current)
    const cached = this.cache.peekDetail(scope, id)
    this.detail = cached ?? { id, messages: [], queue: [], older: false }
    if (cached) {
      console.debug('codex-t3缓存 阶段=会话 来源=内存')
      return
    }
    this.opening = true
    this.readingDetailCache = true
    this.cache.loadDetail(scope, id).then((preview?: Detail) => {
      if (ticket !== this.requested || this.detailLive || preview?.id !== id) return
      this.detail = preview
      this.opening = false
      console.debug('codex-t3缓存 阶段=会话 来源=本机文件')
    }).catch(() => {
      // 文件缺失时，只有仍在请求主机的会话需要骨架屏。
    }).finally(() => {
      if (ticket !== this.requested) return
      this.readingDetailCache = false
      if (this.status === 'offline' || this.status === 'expired') this.opening = false
    })
  }

  /** 使用环境和会话共同定位，直连和中继连接到同一环境时共享位置。 */
  readingKey(): string {
    return this.current && this.threadId ? JSON.stringify([this.current.id, this.threadId]) : ''
  }

  /** 页面重建时仅恢复当前环境的阅读位置。 */
  readingPosition(): ReadingPosition | undefined {
    return this.positions.get(this.readingKey())
  }

  /** 回到底部即取消锚点，下次进入时继续跟随最新消息。 */
  rememberReading(position?: ReadingPosition): void {
    const key = this.readingKey()
    if (!key) return
    this.positions.delete(key)
    if (!position) return
    this.positions.set(key, position)
    if (this.positions.size > 32) this.positions.delete(Array.from(this.positions.keys())[0])
  }

  /** 初次展示时装载偏好和主机索引。 */
  async init(context: common.UIAbilityContext): Promise<void> {
    this.context = context
    this.store.init(context)
    this.keepAlive = this.store.get('keepAlive') === '1'
    this.backgroundSync = new BackgroundSync(context, () => this.foreground, async (active: () => boolean) => {
      const checks = this.members.map(async (peer: Client): Promise<boolean> => {
        if (!peer.session || !peer.shellLive || peer.status !== 'online') return false
        try { return await peer.session.checkBackgroundShell(active) } catch { return false }
      })
      return (await Promise.all(checks)).some(ok => ok)
    }, (message: string) => {
      this.setKeepAlive(false)
      this.log(message)
      this.error = message
    })
    this.cache.init(context)
    this.font = Number(this.store.get('font', '16'))
    this.byActivity = this.store.get('sort') === 'activity'
    this.byProject = this.store.get('group') !== 'flat'
    this.latestFirst = this.store.get('latestFirst') === '1'
    this.showUsage = this.store.get('showUsage', '1') === '1'
    this.showTasks = this.store.get('showTasks') === '1'
    this.expandedTools = this.store.get('tools') === 'open'
    this.diffWhitespace = this.store.get('diffWhitespace', 'host')
    this.foldDiff = this.store.get('foldDiff') === '1'
    this.colorDiff = this.store.get('colorDiff', '1') === '1'
    this.promptSuggestions = this.store.get('promptSuggestions') === '1'
    this.flags = JSON.parse(this.store.get('flags', '[false,false,false,false]')) as boolean[]
    this.theme = Number(this.store.get('theme', '-1'))
    this.applyTheme(this.theme)
    this.hosts = await this.store.load()
    if (this.disposed) return
    try {
      const account = await this.store.account()
      if (this.disposed) return
      this.accountName = this.account.restore(account)
    } catch {
      this.cloudError = '无法恢复账号授权，请重新登录'
    }
    if (this.disposed) return
    this.restoreMembers()
    EntryRoute.route = () => this.handleRoute()
    this.network.start(() => {
      if (this.foreground) this.members.forEach(peer => peer.scheduleRoutes())
      else this.checkOnResume = true
    })
    EntryRoute.resume = () => {
      if (this.checkOnResume || this.members.some(p => p.status === 'offline' && p.transport?.retryPending)) {
        this.checkOnResume = false
        this.members.forEach(peer => peer.scheduleRoutes())
      }
    }
    // 普通冷启动先恢复上次的环境。云端地址和凭据仍由中继按环境标识重新签发。
    const savedId = this.store.get('current')
    const restoringCloud = !!this.accountName && this.store.get('viaCloud') === '1'
    if (restoringCloud && savedId && !EntryRoute.pending) {
      const host: Host = { id: savedId, label: '云端主机', cloud: true, url: '', token: '' }
      const key = cacheKey(this.cacheScope(host))
      if (key && key === this.store.get('cloudTitleScope')) host.label = this.store.get('cloudTitle') || host.label
      this.switchHost(host)
      this.scheduleRoutes()
      this.ready = true
      this.syncCloud()
      return
    }
    // 外部配对链接优先展示确认页，通知需从对应的主机清单定位会话。
    if (this.accountName && EntryRoute.pending && !EntryRoute.pending.startsWith('t3code://pair?')) {
      await this.syncCloud()
    } else if (this.accountName) this.syncCloud()
    if (this.disposed) return
    if (EntryRoute.pending) this.handleRoute()
    this.ready = true
    if (!this.current && restoringCloud && !this.link) {
      const cloud = this.cloudHosts.find(h => h.id === savedId)
      if (cloud) this.switchHost(cloud)
      else this.overlay = 'hosts'
      return
    }
    if (!this.current && this.hosts.length > 0 && !this.link) {
      const last = this.store.get('currentRoute')
      this.switchHost(this.hosts.find(h => h.id === savedId && h.assetId === last) ??
        this.hosts.find(h => h.id === savedId) ?? this.hosts[0])
      this.scheduleRoutes()
    }
  }

  /** 仅对已成功返回的完整账号清单对账。主机离线仍在清单中，不能当作解绑。 */
  private reconcileCloud(result: Host[]): void {
    const ids = new Set(result.map((host: Host) => host.id))
    const active = this.current
    const removed = this.cloudHosts.filter(host => !ids.has(host.id))
    if (active?.cloud && !ids.has(active.id) && !removed.some(host => host.id === active.id)) {
      removed.push(active)
    }
    this.cloudHosts = result
    this.pruneMembers(this.selectedIds.filter(id => !ids.has(id) && !this.hosts.some(h => h.id === id)))
    for (const host of removed) {
      const scope = this.cacheScope(host)
      this.cache.forget(scope)
      if (this.store.get('cloudTitleScope') === cacheKey(scope)) {
        this.store.put('cloudTitleScope', '')
        this.store.put('cloudTitle', '')
      }
    }
    if (!active || ids.has(active.id)) return
    // 当前也可能是独立配对，取消同环境的云线路探测，保留配对连接和它的凭据。
    if (!active.cloud && !this.discovered.length && !removed.some(host => host.id === active.id)) return
    this.cancelRoutes()
    this.discovered = []
    this.routeDelays.clear()
    this.routeTip = ''
    if (!active.cloud) return
    const fallback = this.multiMode ? this.fallbackHost(active.id) : undefined
    if (fallback) {
      this.switchHost(fallback)
      this.scheduleRoutes()
      return
    }
    this.disconnect()
    this.store.put('current', '')
    this.store.put('currentRoute', '')
    this.store.put('viaCloud', '')
    this.linkThread = ''
    this.loading = false
    this.responding = false
    this.overlay = 'hosts'
    this.cloudError = '当前电脑已从 T3 Connect 解绑，请重新选择主机'
  }

  /** 登录后按官方账号的环境清单显示云端主机，保留独立的局域网配对。 */
  async syncCloud(): Promise<void> {
    if (this.disposed || this.syncing || !this.accountName) return
    const account = this.accountName
    const gen = ++this.cloudGeneration
    this.syncing = true
    this.cloudError = ''
    try {
      const result = await this.relay.list()
      if (gen !== this.cloudGeneration || account !== this.accountName) return
      this.reconcileCloud(result)
      this.reconcileMembers()
      // 主机列表较晚返回时仅补齐当前云主机信息，不重复连接，也不切回用户已经离开的主机。
      if (this.current?.cloud && !this.current.directKind) {
        const host = result.find(item => item.id === this.current?.id)
        if (host && (!this.current.url || this.current.label !== host.label)) {
          this.current = host
          this.rememberCloudTitle(host)
        }
      }
      if (this.current && (this.status === 'offline' || this.status === 'expired') && this.routes.length > 1) {
        this.scheduleRoutes(true)
      }
    } catch (error) {
      if (gen === this.cloudGeneration) this.cloudError = (error as Error).message
    } finally {
      if (gen === this.cloudGeneration) this.syncing = false
    }
  }

  /** 退出中继账号时撤销当前设备的登录，保留本地配对和草稿。 */
  async signOut(): Promise<void> {
    this.cancelRoutes()
    this.cloudGeneration++
    this.pruneMembers(this.selectedIds.filter(id => !this.hosts.some(h => h.id === id)))
    this.cache.clearCloud()
    this.store.put('cloudTitleScope', '')
    this.store.put('cloudTitle', '')
    this.syncing = false
    this.cloudError = ''
    this.cloudHosts = []
    this.discovered = []
    this.accountName = ''
    this.relay = new CloudRelay(() => this.account.jwt())
    if (this.current?.cloud) {
      const fallback = this.multiMode ? this.fallbackHost(this.current.id) : undefined
      if (fallback) {
        this.switchHost(fallback)
        this.scheduleRoutes()
      } else {
        this.disconnect()
        this.store.put('viaCloud', '')
        this.store.put('current', '')
      }
    }
    this.reconcileMembers()
    await this.account.logout()
  }

  /** 有连接时立即生效，尚未连接时在取得实时会话后启动。 */
  setKeepAlive(enabled: boolean): void {
    if (this.disposed) return
    this.keepAlive = enabled
    this.store.put('keepAlive', enabled ? '1' : '')
    this.updateBackground()
  }

  /** 回到前台只发布最终快照。通知、缓存和发送确认已经在订阅回调中处理。 */
  private publishBackgroundUpdates(): void {
    if (this.backgroundShell) this.shell = this.backgroundShell
    if (this.backgroundDetail && this.backgroundDetail.id === this.threadId) this.detail = this.backgroundDetail
    if (this.mergedUpdates) {
      console.info('codex-t3恢复 后台合并次数=' + this.mergedUpdates + ' 已更新列表=' + !!this.backgroundShell +
        ' 已更新详情=' + !!this.backgroundDetail + ' 当前聊天页=' + this.chat)
    }
    this.clearBackgroundUpdates()
  }

  /** 主机变更或授权失效后，旧连接的快照不能进入新页面。 */
  private clearBackgroundUpdates(): void {
    this.backgroundShell = undefined
    this.backgroundDetail = undefined
    this.mergedUpdates = 0
  }

  /** 进入后台后才需要运行锁，回到前台时释放。 */
  setForeground(visible: boolean): void {
    this.foreground = visible
    for (const peer of this.peers) peer.setForeground(visible)
    if (visible) this.publishBackgroundUpdates()
    this.backgroundSync?.visibilityChanged()
    if (visible && !this.owner) this.updateBackground()
  }

  /** 只在页面退出时解除应用级回调。 */
  dispose(): void {
    this.disposed = true
    for (const peer of this.peers) peer.retire()
    this.peers = []
    this.clearBackgroundUpdates()
    this.backgroundSync?.setActive(false)
    this.network.stop()
    this.cancelRoutes()
    this.cloudGeneration++
    this.generation++
    this.requested++
    this.session?.close()
    this.transport?.close()
    this.cache.flush()
    this.store.flush()
    EntryRoute.route = undefined
    EntryRoute.resume = undefined
  }

  /** 处理外部配对与通知跳转，链接先展示给用户确认。 */
  private handleRoute(): void {
    const route = EntryRoute.pending
    EntryRoute.pending = ''
    if (route.startsWith('t3code://pair?')) {
      this.link = route
      this.overlay = 'hosts'
      return
    }
    try {
      const ids = JSON.parse(route) as string[]
      const available = ids[2] === 'cloud' ? this.cloudHosts : this.hosts
      const host = available.find(h => h.id === ids[0])
      if (!host) return
      this.overlay = ''
      const peer = this.member(host.id)
      if (peer) peer.open(ids[1])
      else {
        this.switchHost(host)
        this.linkThread = ids[1]
      }
    } catch {
      this.error = '无法定位会话'
    }
  }

  /** 设置页和工作区共用本机偏好，不写入电脑配置。 */
  setDiffWhitespace(mode: string): void {
    this.diffWhitespace = mode
    this.store.put('diffWhitespace', mode)
  }

  /** 切换系统资源集，组件通过颜色资源更新。 */
  applyTheme(mode: number): void {
    this.theme = mode
    this.context?.getApplicationContext().setColorMode(mode as ConfigurationConstant.ColorMode)
    this.store.put('theme', String(mode))
  }

  /** 只记录连接阶段和错误类别。 */
  private log(value: string): void {
    this.diagnostics = [new Date().toLocaleTimeString() + '  ' + value, ...this.diagnostics.slice(0,39)]
  }

  /** 配对成功才替换现有连接，失败不影响当前主机。 */
  async pair(): Promise<void> {
    if (this.pairing || !this.link.trim()) return
    this.pairing = true
    this.error = ''
    try {
      const host = await Transport.pair(this.link)
      this.link = ''
      try {
        const old = this.hosts.find(item => routeKey(item) === routeKey(host))
        if (old) host.assetId = old.assetId ?? old.id
        await this.store.save(host)
        this.hosts = [host, ...this.hosts.filter(item => routeKey(item) !== routeKey(host))]
        this.store.put('hosts', JSON.stringify(this.hosts.map(item => item.assetId ?? item.id)))
        this.store.flush()
      } catch {
        this.error = '系统凭据保存失败，本次仅临时连接'
      }
      this.switchHost(host)
    } catch (e) {
      this.error = (e as Error).message
      this.log('配对未完成')
    } finally {
      this.pairing = false
    }
  }

  /** 删除手机端配对信息，不操作远端项目。 */
  async remove(host: Host): Promise<void> {
    await this.store.forget(host.assetId ?? host.id)
    this.cancelRoutes()
    this.hosts = this.hosts.filter(row => routeKey(row) !== routeKey(host))
    if (!this.hosts.some(row => row.id === host.id)) this.cache.forget(this.cacheScope(host))
    this.store.put('hosts', JSON.stringify(this.hosts.map(item => item.assetId ?? item.id)))
    if (!this.hosts.concat(this.cloudHosts).some(h => h.id === host.id)) this.pruneMembers([host.id])
    this.reconcileMembers()
    if (!this.isCurrentRoute(host)) return
    const next = this.fallbackHost(host.id)
    if (next) {
      this.switchHost(next)
      this.scheduleRoutes()
      return
    }
    this.disconnect()
    if (this.hosts.length) this.switchHost(this.hosts[0])
  }

  /** 移除活动授权后使所有旧回调失效。 */
  private disconnect(): void {
    this.clearBackgroundUpdates()
    this.backgroundSync?.setActive(false)
    this.cancelRoutes()
    this.generation++
    this.requested++
    this.sendingKey = ''
    this.session?.close()
    this.transport?.close()
    this.current = null
    if (!this.owner) this.reconcileMembers()
    this.transport = null
    this.session = null
    this.status = 'offline'
    this.chat = false
    this.shellLive = false
    this.detailLive = false
    this.readingListCache = false
    this.readingDetailCache = false
    this.opening = false
    this.shell = { projects: [], threads: [], models: [] }
    this.detail = { id: '', messages: [], queue: [], older: false }
    this.threadId = ''
    this.focusRequest = false
    this.projectId = ''
    this.draft = ''
    this.attachments = '[]'
    this.workspace = false
    this.notify.reset()
  }

  /** 新增线路时自动探测。重连返回同一组地址时，尊重用户刚刚手选的线路。 */
  private learnRoutes(endpoints: Object[], automatic: boolean): void {
    if (!this.current?.cloud) return
    const next = reportedRoutes(this.current, endpoints)
    const previous = this.discovered.map(routeKey).sort()
    if (JSON.stringify(next.map(routeKey).sort()) === JSON.stringify(previous)) return
    this.discovered = next
    console.info('codex-t3线路 主机发布直连数=' + next.length + ' 尾网数=' + next.filter(h => h.directKind === 'tailnet').length)
    if (automatic && next.length) this.scheduleRoutes()
  }

  /** 合并当前环境的手动配对、账号直连与云端入口，同一地址只列一次。 */
  @Computed
  get routes(): Host[] {
    if (!this.current) return []
    const learned = this.discovered.filter(h => !this.hosts.some(saved => routeKey(saved) === routeKey(h)))
    return routesFor(this.current, this.hosts.concat(learned), this.cloudHosts)
  }

  /** 主机标识相同的多条直连地址仍需分别标识选中状态。 */
  isCurrentRoute(host: Host): boolean {
    return !!this.current && routeKey(host) === routeKey(this.current)
  }

  /** 手动选择的线路立即生效，不改动其他主机的连接方式。 */
  selectHost(host: Host): void {
    // 菜单打开期间可能发生解绑，不能用旧菜单里的对象重新连接。
    if (host.cloud && !this.routes.concat(this.cloudHosts).some(row => row.cloud && routeKey(row) === routeKey(host))) return
    if (!host.cloud && !this.hosts.some(row => routeKey(row) === routeKey(host))) return
    if (this.multiMode && this.current && this.current.id !== host.id) {
      if (!this.member(host.id)) this.toggleMember(host.id)
      const peer = this.member(host.id)
      if (!peer || !this.focus(peer)) return
      this.overlay = ''
      if (!peer.isCurrentRoute(host)) peer.refreshRoutes(true, host)
      else if (peer.status !== 'online') peer.switchHost(host)
      return
    }
    if (this.current?.id === host.id && !this.isCurrentRoute(host)) {
      this.refreshRoutes(true, host)
    } else if (this.isCurrentRoute(host) && this.status === 'online') {
      this.overlay = ''
    } else {
      this.switchHost(host)
    }
  }

  /** 退出账号、切换主机和删除地址时使旧探测失效。 */
  private cancelRoutes(): void {
    this.routeRevision++
    clearTimeout(this.routeTimer)
    this.attempt.cancel()
    this.refreshingRoutes = false
  }

  /** 网络变化、冷启动和断线共用选路。断线时先检查其他线路，原连接仍按原间隔重试。 */
  private scheduleRoutes(failed: boolean = false): void {
    if (!this.current || (failed && this.routes.length < 2)) return
    clearTimeout(this.routeTimer)
    this.routeTimer = setTimeout(() => {
      if (failed && this.status === 'online') return
      if (this.refreshingRoutes || this.sending || this.responding) {
        this.scheduleRoutes(failed)
        return
      }
      this.refreshRoutes(false, undefined, failed)
    }, failed ? 300 : 550)
  }

  /** 并行测量，同类线路按耗时尝试。只在候选握手成功后交接，旧连接不会因刷新被提前关闭。 */
  async refreshRoutes(manual: boolean = true, selected?: Host, failed: boolean = false): Promise<void> {
    const current = this.current
    if (!current || (this.refreshingRoutes && !selected)) return
    this.cancelRoutes()
    const revision = this.routeRevision
    this.refreshingRoutes = true
    if (manual) this.routeTip = ''
    try {
      if (!selected && !failed && current.cloud && this.status === 'online' && this.session) {
        const endpoints = await this.session.discoverRoutes()
        if (revision !== this.routeRevision) return
        if (endpoints) this.learnRoutes(endpoints, false)
      }
      const routes = selected ? [selected] : this.routes
      const results = await probeRoutes(routes)
      if (revision !== this.routeRevision) return
      for (const result of results) {
        // 云主机清单尚未到达时没有测速地址，此时不显示失败。
        if (result.host.url) this.routeDelays.set(routeKey(result.host), result.delay)
      }
      for (const result of results) {
        const host = result.host
        const active = this.isCurrentRoute(host)
        if (active && failed) continue
        if (active && (this.status === 'online' || this.status === 'connecting') &&
          (result.delay >= 0 || routes.length === 1 || (host.cloud && !host.directKind))) {
          if (manual) this.routeTip = '当前线路 · ' + routeLabel(host) +
            (result.delay >= 0 ? ' · ' + result.delay + ' ms' : ' · 暂未测得延迟')
          return
        }
        // 托管地址可能已轮换。云端最终通过官方中继重新授权，不能只凭旧地址探测失败将它排除。
        if ((!host.cloud || host.directKind) && result.delay < 0) continue
        if (active && this.status === 'connecting') continue
        const ready = await this.attempt.open(host, this.relay, this.transport ?? undefined)
        if (revision !== this.routeRevision) {
          ready?.close()
          return
        }
        if (!ready?.connected) {
          this.routeDelays.set(routeKey(host), -1)
          continue
        }
        if (this.sending || this.responding || (failed && this.status === 'online')) {
          ready.close()
          if (manual) this.routeTip = '操作进行中，已保留当前线路'
          if (!manual && (this.sending || this.responding)) this.scheduleRoutes(failed)
          return
        }
        this.switchHost(host, ready)
        if (selected && this.overlay === 'hosts') this.overlay = ''
        if (manual) this.routeTip = '已连接 · ' + routeLabel(host) + (result.delay > 0 ? ' · ' + result.delay + ' ms' : '')
        return
      }
      if (manual) this.routeTip = this.status === 'online' ? '未找到可用的新线路，保留当前连接' : '暂时没有可用线路'
    } finally {
      if (revision === this.routeRevision) this.refreshingRoutes = false
    }
  }

  /** 同一台电脑切换线路保留会话和草稿，只有切换环境才重置页面。 */
  switchHost(host: Host, ready?: Transport): void {
    if (this.disposed) {
      ready?.close()
      return
    }
    this.cancelRoutes()
    const scope = this.cacheScope(host)
    const same = this.current?.id === host.id
    if (!this.owner && !same && this.multiMode) {
      // 首台电脑变化时回收对应的附加连接，避免同一个环境同时订阅两次。
      const promoted = this.member(host.id)
      if (promoted) {
        promoted.retire()
        this.peers = this.peers.filter(p => p !== promoted)
      }
      if (this.current && this.focusId !== host.id) {
        if (this.target.chat) this.target.leave()
        this.focusId = host.id
        this.store.put('multiFocus', host.id)
      }
      if (!this.selectedIds.includes(host.id)) {
        this.selectedIds = this.selectedIds.concat(host.id)
        this.saveMembers()
      }
    }
    if (same) this.publishBackgroundUpdates()
    else this.clearBackgroundUpdates()
    const previousChoice = same && this.choiceEdit ? this.choiceKey(this.threadId) : ''
    const gen = ++this.generation
    this.session?.close()
    this.transport?.close()
    if (!same || !ready) this.overlay = ''
    if (!same) this.linkThread = ''
    this.requested++
    // 原连接关闭时尚未收到回执，当前草稿继续按已保存的发送标识锁定。
    const interrupted = same && this.chat && this.sendingKey === this.draftKey()
    this.sendingKey = ''
    if (interrupted) this.restoreDraft()
    this.responding = false
    this.shellLive = false
    this.detailLive = false
    this.readingDetailCache = false
    this.opening = false
    if (!same || this.readingListCache) this.restoreList(scope, gen)
    if (!same) {
      this.discovered = []
      this.routeDelays.clear()
      this.threadId = ''
      this.focusRequest = false
      this.projectId = ''
      this.chat = false
      this.workspace = false
      this.detail = { id: '', messages: [], queue: [], older: false }
      this.tab = 0
      this.notify.reset()
    }
    this.current = host
    if (previousChoice && this.choiceEdit && previousChoice !== this.choiceKey(this.threadId)) {
      this.saveChoice(this.choiceEdit.base, this.choiceEdit.choice)
      this.store.put(previousChoice, '')
    }
    if (!this.owner) {
      this.store.put('current', host.id)
      this.store.put('viaCloud', host.cloud ? '1' : '')
      this.store.put('currentRoute', host.assetId ?? '')
      if (!same) this.reconcileMembers()
    }
    if (!this.owner && host.cloud && host.url) this.rememberCloudTitle(host)
    this.loading = true
    const onStatus = (status: string, reason: string, verifiedLabel?: string): void => {
      if (gen !== this.generation) return
      this.status = status
      if (status === 'expired') this.updateBackground()
      this.reason = reason
      this.log(routeLabel(host) + ' · ' + (status === 'online' ? '主机已连接' : host.cloud ? '云端连接状态 ' + status : reason || status))
      if (status === 'online') {
        const versionKey = cacheKey('version:' + host.id)
        const version = this.transport?.serverVersion
        if (versionKey) this.store.put('version_' + versionKey,
          (version ? 'T3 Code ' + version : '版本未知') + ' · 连接于 ' + new Date().toLocaleString('zh-CN'))
        // 首次升级没有名称缓存时，复用连接时已校验的主机信息，无需等其他主机完成探测。
        if (this.current?.cloud && this.transport?.endpoint) {
          this.current = { id: host.id, cloud: true, directKind: host.directKind, label: verifiedLabel || this.current.label,
            url: this.transport.endpoint, token: '' }
          if (!this.owner) this.rememberCloudTitle(this.current)
          // 冷启动时真实地址来自握手，补测一次，避免已在线的云主机始终没有延迟。
          const key = routeKey(this.current)
          if ((this.routeDelays.get(key) ?? -1) < 0) {
            Transport.measure(this.current).then((delay: number) => {
              if (gen === this.generation && delay > 0 && !this.refreshingRoutes) this.routeDelays.set(key, delay)
            })
          }
        }
        this.refresh(gen)
      } else {
        if (status === 'offline' || status === 'expired') this.scheduleRoutes(true)
        this.loading = status === 'connecting'
        if (!this.loading) this.opening = false
      }
    }
    const transport = ready ?? new Transport(onStatus)
    if (host.cloud) transport.setRelay(this.relay)
    this.transport = transport
    this.session = new Session(transport, (value: Shell) => {
      if (gen !== this.generation) return
      const root = this.ui
      this.notify.update(host.id, this.foreground && this.chat && root.tab === 0 ? this.threadId : '',
        value.threads, root.flags, host.cloud === true, root.peers.length && this.current ? root.hostLabel(this.current) : '')
      // 后台连续切换模型也要逐次比较，不能用退后台时的旧选择覆盖电脑端配置。
      const id = this.threadId
      const previous = (this.backgroundShell ?? this.shell).threads.find(item => item.id === id)
      const next = value.threads.find(item => item.id === id)
      if (!this.shellLive && next) this.projectId = next.project
      // 先从缓存打开时，首份实时配置必须参与合并，不能把预览占位值当作用户修改。
      if (next && (!this.shellLive || !previous || !sameChoice(previous.selection, next.selection))) {
        this.syncChoice(next.selection)
      }
      if (this.foreground) {
        this.shell = value
      } else {
        this.backgroundShell = value
        this.mergedUpdates++
      }
      this.shellLive = true
      if (root.keepAlive && this.foreground) this.updateBackground()
      this.readingListCache = false
      this.cache.saveShell(scope, value)
      this.loading = false
      if (this.chat && !this.threadId && this.pending) this.resumeLaunch()
    }, (value: Detail) => {
      if (gen !== this.generation || value.id !== this.threadId) return
      if (this.foreground) {
        this.detail = value
      } else {
        this.backgroundDetail = value
        this.mergedUpdates++
      }
      this.detailLive = true
      this.readingDetailCache = false
      this.cache.saveDetail(scope, value)
      if (this.pending) this.matchSent(this.draftKey())
      if (this.launchKey) this.matchSent(this.launchKey)
      this.opening = false
    }, (reason: string) => {
      if (gen !== this.generation) return
      // 连接断开已有状态栏提示，取消在途读取时无需再弹出相同错误。
      if (this.status === 'online' && this.ui.target === this) this.ui.error = reason
      this.opening = false
      this.loading = false
    }, (endpoints: Object[]) => {
      if (gen === this.generation) this.learnRoutes(endpoints, true)
    }, async (id: string, read: () => Promise<Detail | undefined>): Promise<void> => {
      // 仅补已打开过的会话。缓存对象变化表示已刷新、删除或清空，迟到的快照必须丢弃。
      if (gen !== this.generation || this.status !== 'online' || id === this.threadId) return
      const previous = await this.cache.loadDetail(scope, id)
      if (!previous || gen !== this.generation || id === this.threadId) return
      const detail = await read()
      if (!detail || gen !== this.generation || this.status !== 'online' || id === this.threadId ||
        this.usageScope() !== scope || this.cache.peekDetail(scope, id) !== previous) return
      this.cache.saveDetail(scope, detail)
      this.cache.flush()
    })
    if (ready) {
      ready.adopt(onStatus)
      return
    }
    transport.connect(host).catch(() => {
      if (gen === this.generation) this.loading = false
    })
  }

  /** 等列表就绪后再恢复会话，避免跨主机误跳转。 */
  private async refresh(gen: number): Promise<void> {
    // 连接建立后用户可能已经从本机列表点开了另一会话，避免二次请求相同首屏。
    const ticket = this.requested
    try {
      await this.session?.start()
      if (gen !== this.generation) return
      this.loading = false
      if (this.linkThread) {
        const target = this.linkThread
        this.linkThread = ''
        this.open(target)
      } else if (ticket === this.requested && this.chat && this.threadId) {
        await this.session?.open(this.threadId)
      }
    } catch (e) {
      if (gen === this.generation) {
        if (this.status === 'online' && this.ui.target === this) this.ui.error = (e as Error).message
        this.loading = false
        if (ticket === this.requested) this.opening = false
      }
    }
  }

  /** 为每个环境和会话分别持久化输入。 */
  private draftKey(): string {
    return 'draft_' + this.current?.id + '_' + (this.threadId || 'new_' + this.projectId)
  }

  /** 当前连接同一时刻仍只发一条消息。 */
  @Computed
  get sending(): boolean {
    return this.sendingKey !== ''
  }

  /** 输入、文件引用和附件共用同一把锁，待确认的内容只能核对后再编辑。 */
  @Computed
  get draftLocked(): boolean {
    return !this.chat || !!this.pending || this.sendingKey === this.draftKey()
  }

  /** 异步选择附件后须仍在同一次打开的会话，切走再切回也丢弃旧结果。 */
  captureDraft(): () => boolean {
    const ticket = this.requested
    const version = this.sendVersion
    return () => ticket === this.requested && version === this.sendVersion && !this.draftLocked
  }

  /** 大段草稿分块另存，避免超出轻量偏好单值大小限制。 */
  setDraft(text: string): void {
    if (this.draftLocked) return
    const changed = !!this.draft !== !!text
    this.draft = text
    this.store.putLong(this.draftKey(), text)
    if (changed) this.refreshDraftFlag(this.draftKey())
  }

  /** 按主机和会话恢复未发送的草稿。 */
  private restoreDraft(): void {
    const key = this.draftKey()
    this.draft = this.store.getLong(key)
    this.pending = this.sendingKey !== key && this.store.get(key + '_pending') ? '待确认' : ''
    this.attachments = this.store.getLong(key + '_files', '[]')
  }

  /** 附件元数据按草稿隔离。 */
  setFiles(json: string): void {
    if (this.draftLocked) return
    const changed = (this.attachments === '[]') !== (json === '[]')
    this.attachments = json
    this.store.putLong(this.draftKey() + '_files', json === '[]' ? '' : json)
    if (changed) this.refreshDraftFlag(this.draftKey())
  }

  /** 仅更新发生变化的会话，不对整个列表订阅输入框内容。 */
  private refreshDraftFlag(key: string): void {
    this.draftFlags.set(key, !!this.store.get(key) || !!this.store.get(key + '_files'))
  }

  /** 会话列表只查草稿分块索引。输入从空变有或从有变空时才更新可见标记。 */
  hasDraft(id: string): boolean {
    const key = 'draft_' + this.current?.id + '_' + id
    return this.draftFlags.get(key) ?? (!!this.store.get(key) || !!this.store.get(key + '_files'))
  }

  /** 项目下有独立工作树的会话使用自己的实际路径。 */
  cwd(): string {
    return this.active()?.worktreePath || this.shell.projects.find(p => p.id === this.projectId)?.cwd || ''
  }

  /** 读取当前会话摘要。 */
  active(): Thread | undefined {
    const id = this.threadId
    return id ? this.shell.threads.find(t => t.id === id) : undefined
  }

  /** 根据具体实例确认模型显示名称。 */
  modelLabel(selection: Selection): string {
    const model = this.shell.models.find(m => m.provider === selection.provider && m.model === selection.model)
    return [model?.label || selection.provider, selection.model, selection.effort].filter(v => v.length > 0).join(' · ') || '选择模型'
  }

  /** 默认模型与权限按主机保存。 */
  defaultSelection(): Selection {
    const config = this.store.get('default_' + this.current?.id)
    if (config) return JSON.parse(config) as Selection
    const first: ModelChoice | undefined = this.shell.models[0]
    const result = defaults()
    if (first) {
      result.provider = first.provider
      result.model = first.model
    }
    return result
  }

  /** 使用与会话缓存相同的账号、主机和会话范围，不写入新会话默认设置。 */
  private choiceKey(id: string): string {
    const key = id ? cacheKey(this.usageScope(), id) : ''
    return key ? 'choice_' + key : ''
  }

  /** 读取已确认但尚未同步的选择，损坏的本机偏好不影响打开会话。 */
  private readChoice(id: string): ChoiceEdit | undefined {
    const key = this.choiceKey(id)
    const raw = key ? this.store.get(key) : ''
    if (!raw) return undefined
    try {
      const edit = JSON.parse(raw) as ChoiceEdit
      if (edit?.base && edit.choice) return edit
    } catch {
      // 无法恢复时回到电脑提供的配置。
    }
    this.store.put(key, '')
    return undefined
  }

  /** 仅保存当前会话与电脑的差异。回到原选项或电脑已确认后清除本地记录。 */
  private saveChoice(base: Selection, choice: Selection): void {
    const key = this.choiceKey(this.threadId)
    if (!key) return
    this.choiceEdit = sameChoice(base, choice) ? undefined : { base: copyChoice(base), choice: copyChoice(choice) }
    this.store.put(key, this.choiceEdit ? JSON.stringify(this.choiceEdit) : '')
    this.store.flush()
  }

  /** 确认选择或切换计划模式时立即记住，不依赖随后是否发送消息。 */
  selectChoice(choice: Selection): void {
    const base = this.choiceEdit?.base ?? this.active()?.selection
    if (base && !sameChoice(this.selection, choice)) this.saveChoice(base, choice)
    this.selection = copyChoice(choice)
  }

  /** 电脑改动的字段以实时快照为准，其他字段保留本机尚未发送的调整。 */
  private syncChoice(remote: Selection): void {
    const edit = this.choiceEdit
    const next = copyChoice(remote)
    if (edit) {
      if (sameModel(edit.base, remote)) {
        if (sameModel(edit.base, edit.choice)) {
          if (edit.base.effort === remote.effort) next.effort = edit.choice.effort
          if (edit.base.speed === remote.speed) next.speed = edit.choice.speed
        } else if (edit.base.effort === remote.effort && edit.base.speed === remote.speed) {
          // 本地换过模型时整组恢复，不能将旧实例的档位套在新模型上。
          next.provider = edit.choice.provider
          next.model = edit.choice.model
          next.effort = edit.choice.effort
          next.speed = edit.choice.speed
        }
      }
      if (edit.base.mode === remote.mode) next.mode = edit.choice.mode
      if (edit.base.plan === remote.plan) next.plan = edit.choice.plan
      if (!sameChoice(edit.base, remote)) this.saveChoice(remote, next)
    }
    if (!sameChoice(this.selection, next)) this.selection = next
  }

  /** 保持同一份详情状态，切换断点时不触发第二次拉取。 */
  open(id: string, project: string = '', focusRequest: boolean = false): void {
    if (!this.ui.focus(this)) return
    // 通知跳转和断线找回新会话可能早于 onPageShow，需要先取到最新的项目与模型。
    if (this.backgroundShell) {
      this.shell = this.backgroundShell
      this.backgroundShell = undefined
    }
    this.focusRequest = focusRequest
    // 平板从同一会话的待办条定位时，保留正在填写的表单、草稿及原订阅。
    if (focusRequest && this.chat && id === this.threadId && this.detailLive) {
      this.ui.overlay = ''
      this.workspace = false
      this.ui.tab = 0
      return
    }
    this.backgroundDetail = undefined
    const ticket = ++this.requested
    this.ui.tab = 0
    this.ui.overlay = ''
    this.chat = true
    // 进入或切换会话时留出完整的聊天宽度，用户可按需打开工作区。
    this.workspace = false
    this.initialTab = ''
    this.filePath = ''
    this.threadId = id
    const item = this.active()
    this.projectId = item?.project ?? project
    this.choiceEdit = this.readChoice(id)
    if (item && this.shellLive) this.syncChoice(item.selection)
    else if (id) this.selection = copyChoice(this.choiceEdit?.choice ?? item?.selection ?? defaults())
    else this.selection = this.defaultSelection()
    this.launchKey = ''
    this.restoreDraft()
    if (!id && this.pending && this.resumeLaunch()) return
    if (id) {
      const key = 'draft_' + this.current?.id + '_new_' + this.projectId
      if (this.savedIds(key)?.threadId === id) this.launchKey = key
    }
    this.restoreDetail(id, ticket)
    // 离线点击只展示本机内容并释放上次订阅。连接恢复时 refresh 会接回当前会话。
    this.session?.open(this.status === 'online' ? id : '').catch((e: Error) => {
      if (ticket === this.requested) {
        this.opening = false
        this.ui.error = e.message
      }
    })
  }

  /** 返回列表并撤销当前详情订阅，主机上的任务继续执行。 */
  leave(): void {
    this.backgroundDetail = undefined
    this.requested++
    this.chat = false
    this.opening = false
    this.readingDetailCache = false
    this.detailLive = false
    this.workspace = false
    this.threadId = ''
    this.focusRequest = false
    this.session?.open('').catch(() => {})
  }

  /** 从工作区定位代码或查看额度。 */
  inspect(path: string = '', line: number = 0, tab: string = ''): void {
    this.filePath = path
    this.line = line
    this.initialTab = tab
    this.workspace = true
  }

  // 新会话的首条消息使用项目草稿，只有看见同一消息标识才能清理它。
  private launchKey: string = ''

  /** 兼容早期只标记待确认的草稿。 */
  private savedIds(key: string): SendIds | undefined {
    const raw = this.store.get(key + '_pending')
    if (!raw.startsWith('{')) return undefined
    try {
      return JSON.parse(raw) as SendIds
    } catch {
      return undefined
    }
  }

  /** 断线时新建请求的回执可能丢失，按预先分配的会话标识找回。 */
  private resumeLaunch(): boolean {
    if (!this.shellLive) return false
    const key = this.draftKey()
    const launch = this.savedIds(key)
    if (!launch || !(this.backgroundShell ?? this.shell).threads.some(t => t.id === launch.threadId)) return false
    this.open(launch.threadId, this.projectId)
    this.launchKey = key
    return true
  }

  /** 网络恢复后从服务端回放记录核实消息，决不自动重发。 */
  private matchSent(key: string): void {
    const ids = this.savedIds(key)
    if (ids && ids.threadId === this.threadId && this.session?.hasMessage(ids.messageId)) {
      this.clearSent(key)
      if (this.launchKey === key) this.launchKey = ''
    }
  }

  /** 仅清除这一次发送对应的内容，避免影响新打开的会话。 */
  private clearSent(key: string): void {
    this.store.putLong(key, '')
    this.store.putLong(key + '_files', '')
    this.store.put(key + '_pending', '')
    this.refreshDraftFlag(key)
    if (this.chat && this.draftKey() === key) {
      this.pending = ''
      this.draft = ''
      this.attachments = '[]'
    }
  }

  /** 手动核对后再解除发送锁，绝不自动重放未确认命令。 */
  confirmPending(): void {
    if (this.sendingKey === this.draftKey()) return
    this.pending = ''
    this.store.put(this.draftKey() + '_pending', '')
  }

  /** 按当前运行状态由协议层区分补充、排队及新任务。 */
  async send(queue: boolean = false, planText: string = ''): Promise<void> {
    if (!this.session || this.sending || !this.canInteract || this.draftLocked) return
    const text = this.draft.trim()
    if (!text && this.attachments === '[]') return
    if (!this.shell.models.some(m => m.provider === this.selection.provider && m.model === this.selection.model)) {
      this.ui.error = '请选择可用的服务商实例和模型'
      this.ui.overlay = 'model'
      return
    }
    const gen = this.generation
    const ticket = this.requested
    const key = this.draftKey()
    this.sendVersion++
    this.sendingKey = key
    const ids: SendIds = { threadId: this.threadId || util.generateRandomUUID(),
      messageId: util.generateRandomUUID(), commandId: util.generateRandomUUID() }
    const marker = JSON.stringify(ids)
    this.store.put(key + '_pending', marker)
    this.store.flush()
    try {
      const id = await this.session.send(this.threadId, this.projectId, text, this.selection, queue, this.attachments, planText, ids)
      if (this.store.get(key + '_pending') === marker) this.clearSent(key)
      if (ticket !== this.requested) return
      if (id !== this.threadId) this.open(id, this.projectId)
    } catch (e) {
      const reason = (e as Error).message
      const uncertain = this.status !== 'online' || /超时|中断|断开|待确认/.test(reason)
      if (this.store.get(key + '_pending') !== marker) return
      if (!uncertain) this.store.put(key + '_pending', '')
      if (!this.chat || key !== this.draftKey()) return
      this.pending = uncertain ? '待确认' : ''
      if (uncertain) {
        if (!this.threadId && this.resumeLaunch()) return
        this.matchSent(key)
        if (!this.pending) return
      }
      this.ui.error = reason
    } finally {
      if (gen === this.generation) this.sendingKey = ''
    }
  }

  /** 主机收到审批决定后再解除忙碌状态。 */
  async answer(id: string, decision: string, json: string): Promise<void> {
    if (!this.session || this.responding || !this.canInteract) return
    const gen = this.generation
    this.responding = true
    try {
      await this.session.respond(this.threadId, id, decision, json)
    } catch (e) {
      if (gen === this.generation && this.ui.target === this) this.ui.error = (e as Error).message
    } finally {
      if (gen === this.generation) this.responding = false
    }
  }
}
