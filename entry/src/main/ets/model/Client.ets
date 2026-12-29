import { common, ConfigurationConstant } from '@kit.AbilityKit'
import { util } from '@kit.ArkTS'
import { CloudAccount } from '../protocol/CloudAccount'
import { CloudRelay } from '../protocol/CloudRelay'
import { Host, Transport } from '../protocol/Transport'
import { Session } from '../protocol/Session'
import { Shell, Detail, Selection, Thread, ModelChoice, SendIds } from './Types'
import { Store } from './Store'
import { EntryRoute } from './EntryRoute'
import { Notify } from './Notify'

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
  return { provider: value.provider, model: value.model, mode: value.mode, effort: value.effort, plan: value.plan }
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
  @Trace accountName: string = ''
  @Trace syncing: boolean = false
  @Trace cloudError: string = ''
  @Trace current: Host | null = null
  @Trace status: string = 'offline'
  @Trace reason: string = ''
  @Trace error: string = ''
  @Trace pairing: boolean = false
  @Trace link: string = ''
  @Trace shell: Shell = { projects: [], threads: [], models: [] }
  @Trace detail: Detail = { id: '', messages: [], queue: [], older: false }
  @Trace loading: boolean = false
  @Trace opening: boolean = false
  // 仍然串行发送，但只锁住等待本次回执的草稿，允许切换后编辑另一会话。
  @Trace private sendingKey: string = ''
  // 附件挑选期间可能重新进入编辑页并完成了一次发送，旧结果不可追加到下一条。
  private sendVersion: number = 0
  @Trace pending: string = ''
  @Trace responding: boolean = false
  @Trace chat: boolean = false
  @Trace threadId: string = ''
  @Trace projectId: string = ''
  @Trace draft: string = ''
  @Trace draftFlags: Map<string, boolean> = new Map()
  @Trace attachments: string = '[]'
  @Trace selection: Selection = defaults()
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
  private context?: common.UIAbilityContext
  private generation: number = 0
  private linkThread: string = ''
  private requested: number = 0
  foreground: boolean = true
  // 按最近阅读顺序保留 32 个位置，无需订阅列表刷新或写入磁盘。
  private positions: Map<string, ReadingPosition> = new Map()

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
    this.font = Number(this.store.get('font', '16'))
    this.byActivity = this.store.get('sort') === 'activity'
    this.byProject = this.store.get('group') !== 'flat'
    this.latestFirst = this.store.get('latestFirst') === '1'
    this.showUsage = this.store.get('showUsage', '1') === '1'
    this.showTasks = this.store.get('showTasks') === '1'
    this.expandedTools = this.store.get('tools') === 'open'
    this.flags = JSON.parse(this.store.get('flags', '[false,false,false,false]')) as boolean[]
    this.theme = Number(this.store.get('theme', '-1'))
    this.applyTheme(this.theme)
    this.hosts = await this.store.load()
    try {
      this.accountName = this.account.restore(await this.store.account())
    } catch {
      this.cloudError = '无法恢复账号授权，请重新登录'
    }
    EntryRoute.route = () => this.handleRoute()
    EntryRoute.resume = () => {
      if (this.current && this.status === 'offline' && this.transport?.retryPending) this.switchHost(this.current)
    }
    // 普通冷启动先恢复上次的环境。云端地址和凭据仍由中继按环境标识重新签发。
    const savedId = this.store.get('current')
    const restoringCloud = !!this.accountName && this.store.get('viaCloud') === '1'
    if (restoringCloud && savedId && !EntryRoute.pending) {
      this.switchHost({ id: savedId, label: 'T3 Connect', cloud: true, url: '', token: '' })
      this.ready = true
      this.syncCloud()
      return
    }
    // 外部配对链接优先展示确认页，通知需从对应的主机清单定位会话。
    if (this.accountName && EntryRoute.pending && !EntryRoute.pending.startsWith('t3code://pair?')) {
      await this.syncCloud()
    } else if (this.accountName) this.syncCloud()
    if (EntryRoute.pending) this.handleRoute()
    this.ready = true
    if (!this.current && restoringCloud && !this.link) {
      const cloud = this.cloudHosts.find(h => h.id === savedId)
      if (cloud) this.switchHost(cloud)
      else this.overlay = 'hosts'
      return
    }
    if (!this.current && this.hosts.length > 0 && !this.link) {
      this.switchHost(this.hosts.find(h => h.id === savedId) ?? this.hosts[0])
    }
  }

  /** 登录后按官方账号的环境清单显示云端主机，保留独立的局域网配对。 */
  async syncCloud(): Promise<void> {
    if (this.syncing || !this.accountName) return
    const gen = ++this.cloudGeneration
    this.syncing = true
    this.cloudError = ''
    try {
      const result = await this.relay.list()
      if (gen !== this.cloudGeneration) return
      this.cloudHosts = result
      // 主机列表较晚返回时仅补齐当前云主机信息，不重复连接，也不切回用户已经离开的主机。
      if (this.current?.cloud && !this.current.url) {
        const host = result.find(item => item.id === this.current?.id)
        if (host) this.current = host
      }
    } catch (error) {
      if (gen === this.cloudGeneration) this.cloudError = (error as Error).message
    } finally {
      if (gen === this.cloudGeneration) this.syncing = false
    }
  }

  /** 退出中继账号时撤销当前设备的登录，保留本地配对和草稿。 */
  async signOut(): Promise<void> {
    this.cloudGeneration++
    this.syncing = false
    this.cloudError = ''
    this.cloudHosts = []
    this.accountName = ''
    if (this.current?.cloud) {
      this.disconnect()
      this.store.put('viaCloud', '')
      this.store.put('current', '')
    }
    this.relay = new CloudRelay(() => this.account.jwt())
    await this.account.logout()
  }

  /** 只在页面退出时解除应用级回调。 */
  dispose(): void {
    this.cloudGeneration++
    this.generation++
    this.session?.close()
    this.transport?.close()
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
      if (host.id === this.current?.id && !!host.cloud === !!this.current?.cloud && this.status === 'online') this.open(ids[1])
      else {
        this.switchHost(host)
        this.linkThread = ids[1]
      }
    } catch {
      this.error = '无法定位会话'
    }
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
        await this.store.save(host)
        this.hosts = [host, ...this.hosts.filter(item => item.id !== host.id)]
        this.store.put('hosts', JSON.stringify(this.hosts.map(item => item.id)))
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
    await this.store.forget(host.id)
    this.hosts = this.hosts.filter(row => row.id !== host.id)
    this.store.put('hosts', JSON.stringify(this.hosts.map(item => item.id)))
    if (this.current?.id !== host.id || this.current?.cloud) return
    this.disconnect()
    if (this.hosts.length) this.switchHost(this.hosts[0])
  }

  /** 移除活动授权后使所有旧回调失效。 */
  private disconnect(): void {
    this.generation++
    this.requested++
    this.sendingKey = ''
    this.session?.close()
    this.transport?.close()
    this.current = null
    this.transport = null
    this.session = null
    this.status = 'offline'
    this.chat = false
    this.shell = { projects: [], threads: [], models: [] }
    this.detail = { id: '', messages: [], queue: [], older: false }
    this.threadId = ''
    this.projectId = ''
    this.draft = ''
    this.attachments = '[]'
    this.workspace = false
    this.notify.reset()
  }

  /** 主机切换后丢弃旧连接的迟到回调。重连复用当前会话与草稿。 */
  switchHost(host: Host): void {
    const same = this.current?.id === host.id
    const gen = ++this.generation
    this.session?.close()
    this.transport?.close()
    this.overlay = ''
    this.linkThread = ''
    this.requested++
    // 原连接关闭时尚未收到回执，当前草稿继续按已保存的发送标识锁定。
    const interrupted = same && this.chat && this.sendingKey === this.draftKey()
    this.sendingKey = ''
    if (interrupted) this.restoreDraft()
    this.responding = false
    if (!same) {
      this.threadId = ''
      this.projectId = ''
      this.chat = false
      this.workspace = false
      this.shell = { projects: [], threads: [], models: [] }
      this.detail = { id: '', messages: [], queue: [], older: false }
      this.tab = 0
      this.notify.reset()
    }
    this.current = host
    this.store.put('current', host.id)
    this.store.put('viaCloud', host.cloud ? '1' : '')
    this.loading = true
    const transport = new Transport((status: string, reason: string) => {
      if (gen !== this.generation) return
      this.status = status
      this.reason = reason
      this.log(status === 'online' ? '主机已连接' : host.cloud ? '云端连接状态 ' + status : reason || status)
      if (status === 'online') this.refresh(gen)
      else this.loading = status === 'connecting'
    })
    if (host.cloud) transport.setRelay(this.relay)
    this.transport = transport
    this.session = new Session(transport, (value: Shell) => {
      if (gen !== this.generation) return
      this.notify.update(host.id, this.foreground && this.chat && this.tab === 0 ? this.threadId : '', value.threads, this.flags, host.cloud === true)
      const previous = this.active()
      const next = value.threads.find(item => item.id === this.threadId)
      if (next && (!previous || JSON.stringify(previous.selection) === JSON.stringify(this.selection)) &&
        JSON.stringify(next.selection) !== JSON.stringify(this.selection)) this.selection = copyChoice(next.selection)
      this.shell = value
      this.loading = false
      if (this.chat && !this.threadId && this.pending) this.resumeLaunch()
    }, (value: Detail) => {
      if (gen !== this.generation || value.id !== this.threadId) return
      this.detail = value
      if (this.pending) this.matchSent(this.draftKey())
      if (this.launchKey) this.matchSent(this.launchKey)
      this.opening = false
    }, (reason: string) => {
      if (gen !== this.generation) return
      // 连接断开已有状态栏提示，取消在途读取时无需再弹出相同错误。
      if (this.status === 'online') this.error = reason
      this.opening = false
      this.loading = false
    })
    transport.connect(host).catch(() => {
      if (gen === this.generation) this.loading = false
    })
  }

  /** 等列表就绪后再恢复会话，避免跨主机误跳转。 */
  private async refresh(gen: number): Promise<void> {
    try {
      await this.session?.start()
      if (gen !== this.generation) return
      this.loading = false
      if (this.linkThread) {
        const target = this.linkThread
        this.linkThread = ''
        this.open(target)
      } else if (this.chat && this.threadId) {
        await this.session?.open(this.threadId)
      }
    } catch (e) {
      if (gen === this.generation) {
        if (this.status === 'online') this.error = (e as Error).message
        this.loading = false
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
    return this.shell.threads.find(t => t.id === this.threadId)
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

  /** 保持同一份详情状态，切换断点时不触发第二次拉取。 */
  open(id: string, project: string = ''): void {
    const ticket = ++this.requested
    this.tab = 0
    this.overlay = ''
    this.chat = true
    // 进入或切换会话时留出完整的聊天宽度，用户可按需打开工作区。
    this.workspace = false
    this.initialTab = ''
    this.filePath = ''
    this.threadId = id
    const item = this.active()
    this.projectId = item?.project ?? project
    this.selection = item ? copyChoice(item.selection) : id ? this.selection : this.defaultSelection()
    this.launchKey = ''
    this.restoreDraft()
    if (!id && this.pending && this.resumeLaunch()) return
    if (id) {
      const key = 'draft_' + this.current?.id + '_new_' + this.projectId
      if (this.savedIds(key)?.threadId === id) this.launchKey = key
    }
    this.detail = { id: id, messages: [], queue: [], older: false }
    this.opening = !!id
    this.session?.open(id).catch((e: Error) => {
      if (ticket === this.requested) {
        this.opening = false
        this.error = e.message
      }
    })
  }

  /** 返回列表并撤销当前详情订阅，主机上的任务继续执行。 */
  leave(): void {
    this.requested++
    this.chat = false
    this.workspace = false
    this.threadId = ''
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
    const key = this.draftKey()
    const launch = this.savedIds(key)
    if (!launch || !this.shell.threads.some(t => t.id === launch.threadId)) return false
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
    if (!this.session || this.sending || this.status !== 'online' || this.draftLocked) return
    const text = this.draft.trim()
    if (!text && this.attachments === '[]') return
    if (!this.shell.models.some(m => m.provider === this.selection.provider && m.model === this.selection.model)) {
      this.error = '请选择可用的服务商实例和模型'
      this.overlay = 'model'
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
      this.error = reason
    } finally {
      if (gen === this.generation) this.sendingKey = ''
    }
  }

  /** 主机收到审批决定后再解除忙碌状态。 */
  async answer(id: string, decision: string, json: string): Promise<void> {
    if (!this.session || this.responding || this.status !== 'online') return
    const gen = this.generation
    this.responding = true
    try {
      await this.session.respond(this.threadId, id, decision, json)
    } catch (e) {
      if (gen === this.generation) this.error = (e as Error).message
    } finally {
      if (gen === this.generation) this.responding = false
    }
  }
}
