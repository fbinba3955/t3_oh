import { listKey } from '../model/HostList'
import { Client } from '../model/Client'
import { Thread, Project } from '../model/Types'
import { IconBtn, Chip, LoadingRows, AgentIcon, GlassPanel, LuminousTitle, titleBlurMask, titleBlurRadius } from './Shared'
import { ProjectIcon } from './ProjectIcon'
import { quickHostMenu } from './Pickers'
import { routeLabel } from '../protocol/Routes'
import { copyLocalText } from '../messages/MessageText'

// 归档是独立列表，其余选项均在当前项目和排序之内筛选。
const THREAD_FILTERS: string[] = ['全部会话', '运行中', '等待操作', '已搞定', '置顶']
// 快捷分组和菜单使用同一筛选项，置顶状态始终来自主机。
const PINNED_FILTER: number = 4
// 中屏左栏导航占用 58 vp，另含上方 10 vp 间距和下方 12 vp 边距。
const SIDEBAR_DOCK_SPACE: number = 58 + 10 + 12
// v0.1.18 ProviderRequestKind 为审批类型，未识别的运行中请求只计入待办总数。
const APPROVAL_KINDS: string[] = ['command', 'file-read', 'file-change', 'mcp-elicitation', 'permission']

/** 分组标题和会话共用虚拟列表，避免一个项目包含大量会话时一次绘制。 */
class RowItem {
  id: string = ''
  title: string = ''
  count: number = 0
  first: boolean = false
  last: boolean = false
  // 平铺列表不展示项目组头，在每条会话内显示所属项目。
  projectName: string = ''
  project?: Project
  thread?: Thread

  /** threadRow 按值接收参数。展示字段变化时只重建对应行，避免菜单引用上一个会话。 */
  key(byActivity: boolean): string {
    const t = this.thread
    if (!t) return JSON.stringify(['group', this.id, this.title, String(this.count), this.project])
    return JSON.stringify(['thread', this.id, t.sourceLabel, t.project, this.projectName, this.project, t.title, t.status, String(t.archived), String(t.pinned), !!t.settled,
      t.branch, t.worktreePath, t.parentId ?? '', String(t.forked), t.runStatus ?? '', t.requestKind ?? '', String(t.agentCount), String(t.planReady),
      t.goal?.status ?? '', String(this.first), String(this.last), String(byActivity ? t.activityTime ?? t.time : t.time),
      t.agent?.driver, t.agent?.accent, t.agent?.badge, t.agent?.iconUrl, t.selection.provider, t.selection.model, t.selection.effort])
  }
}

/** 最新模式只在运行状态和用户发言时间变化时调整顺序，同一时刻用会话标识稳定排序。 */
function latestOrder(a: Thread, b: Thread, live: Set<string>): number {
  const aRunning = a.status === 'running' && (!a.sourceId || live.has(a.sourceId))
  const bRunning = b.status === 'running' && (!b.sourceId || live.has(b.sourceId))
  if (aRunning !== bRunning) return aRunning ? -1 : 1
  if (a.time !== b.time) return b.time - a.time
  return a.id === b.id ? 0 : a.id < b.id ? -1 : 1
}

/** 从主机的用户发言时间计算简短相对时间。 */
function elapsed(time: number): string {
  const mins = Math.max(0, Math.floor((Date.now() - time) / 60000))
  if (!time) return ''
  if (mins < 1) return '刚刚'
  if (mins < 60) return mins + ' 分钟前'
  if (mins < 1440) return Math.floor(mins / 60) + ' 小时前'
  return Math.floor(mins / 1440) + ' 天前'
}

/** 手机首页和多栏设备侧栏共享相同的筛选与排序。 */
@ComponentV2
export struct Threads {
  @Param @Require vm: Client
  @Param topInset: number = 0
  // 中屏左栏把系统底部避让放在滚动内容末尾，悬浮底栏下方仍可绘制会话。
  @Param bottomInset: number = 0
  // 复用首页的导航，收起时把上下两处空间都交给会话列表。
  @BuilderParam navigation: () => void
  // 手机的导航由外层承载，仅同步显隐状态，不逐帧刷新页面。
  @Event onBrowse: (hidden: boolean) => void = () => {}
  @Local private browsing: boolean = false
  // 按栏内实际宽度给主机名留出空间，窄栏优先收起连接方式。
  @Local private hostWidth: number = 160
  // 只在越过阈值时更新界面，忽略滑动中的轻微抖动。
  private travel: number = 0
  // onDidScroll 提供实际位移，来源由同一帧的 onWillScroll 提供。
  private scrollSource: ScrollSource = ScrollSource.SCROLLER
  private searching: boolean = false
  // 列表只略超出一屏时维持原布局，避免扩大可视区后回到顶部，触发反复收放。
  private shortList: boolean = false
  @Local query: string = ''
  // undefined 查看全部，空串汇总无项目会话，其他值始终按主机项目 ID 精确匹配。
  @Local private projectFilter: string | undefined = undefined
  @Local private projectSheetOpen: boolean = false
  // 长按和右键共用菜单，单击仍打开项目选择面板。
  @Local private projectMenuOpen: boolean = false
  @Local private projectQuery: string = ''
  @Local archive: boolean = false
  @Local batch: boolean = false
  @Local selected: string[] = []
  @Local folded: string[] = []
  @Local filter: number = 0
  @Local renaming: string = ''
  @Local newTitle: string = ''
  @Local busy: boolean = false
  @Local menuId: string = ''
  // 手动切换排序时回到列表开头，日常订阅刷新不打断滚动。
  private listScroller: ListScroller = new ListScroller()
  // 只对滚到悬浮标题下的列表项应用渐变，工具栏展开后列表不与标题重叠。
  @Local private listHeight: number = 600
  @Local private titleBlur: number = 0

  /** 只有工具显隐实际变化时才同步手机底栏。 */
  @Monitor('browsing')
  private browseChanged(): void {
    this.onBrowse(this.browsing)
  }

  /** 云端列表补回设备名称时，保持用户已输入的搜索和选择。 */
  @Computed
  get hostKey(): string {
    return JSON.stringify(this.vm.members.map(p => p.current?.id))
  }

  /** 主机变化后清除旧项目的选择。 */
  @Monitor('hostKey')
  private reset(): void {
    this.showControls()
    this.menuId = ''
    this.selected = []
    this.batch = false
    this.renaming = ''
    this.query = ''
    this.projectFilter = undefined
    this.projectSheetOpen = false
    this.projectMenuOpen = false
    this.projectQuery = ''
    this.filter = 0
    this.archive = false
    this.folded = []
  }

  /** 进入编辑、切换页面或列表变空时保留搜索和底栏入口。 */
  @Monitor('batch', 'renaming', 'vm.tab', 'vm.target.threadId', 'hasRows', 'projectFilter', 'archive', 'filter')
  private showControls(): void {
    this.travel = 0
    this.browsing = false
  }

  /** 只监听有无内容，主机刷新单行时不打断浏览。 */
  @Computed
  get hasRows(): boolean {
    return this.rows.length > 0
  }

  /** 浏览缓存列表时收起连接进度，仍保留能操作的重试和授权入口。 */
  @Computed
  get showConnectionBar(): boolean {
    return !!this.connectionLabel && (!this.browsing || this.vm.status === 'offline' || this.vm.status === 'expired')
  }

  /** 有固定的操作入口或分类标签时，为这些控件保留标题下方的位置。 */
  @Computed
  get underTitle(): boolean {
    return this.browsing && !this.showConnectionBar && !this.archive && !this.filter
  }

  /** 向上浏览时收起工具，反向小幅滚动就能恢复。布局调整和回弹不参与累计。 */
  private scrollList(offset: number, state: ScrollState): void {
    const radius = titleBlurRadius(this.listScroller.currentOffset().yOffset)
    if (radius !== this.titleBlur) this.titleBlur = radius
    // 下拉越过顶部再松手时，弹簧回位也会产生正位移，不能当作一次上滑。
    if (this.scrollSource === ScrollSource.EDGE_EFFECT) {
      this.travel = 0
      return
    }
    if (state === ScrollState.Idle || !offset || this.batch || this.renaming || this.searching || this.projectSheetOpen) return
    if (this.browsing && state === ScrollState.Fling && offset < 0) return
    this.travel = this.browsing ? Math.min(0, this.travel + offset) : Math.max(0, this.travel + offset)
    const hideDistance = 16
    if (this.travel < hideDistance && this.travel > -10) return
    const hide = this.travel > 0
    this.travel = 0
    // 顶部恢复控件后，标题占位的变化也可能回报正位移。真正滚出顶部后才允许再次收起。
    if (hide && (this.shortList || this.listScroller.isAtEnd() || this.listScroller.currentOffset().yOffset < hideDistance)) return
    console.debug('codex-t3列表 收起工具=' + hide + ' 来源=' + this.scrollSource + ' 状态=' + state +
      ' 本帧距离=' + offset + ' 纵向偏移=' + this.listScroller.currentOffset().yOffset)
    this.getUIContext().animateTo({ duration: 175, curve: Curve.EaseOut }, () => {
      this.browsing = hide
    })
  }

  /** 子任务从主会话进入，分叉仍是独立会话。归档页保留单独恢复子任务的入口。 */
  @Computed
  get listThreads(): Thread[] {
    const archive = this.archive
    return this.vm.listShell.threads.filter(t => t.archived === archive && (archive || !t.parentId || !!t.forked))
  }

  /** 打开多层子任务时，侧栏沿父级高亮所属会话，遇到独立分叉停止回溯。 */
  @Computed
  get selectedThreadId(): string {
    const target = this.vm.target
    if (!target.chat) return ''
    let current = target.active()
    const visited = new Set<string>()
    while (current && current.parentId && !current.forked && !visited.has(current.id)) {
      visited.add(current.id)
      const parent = current.parentId
      current = target.shell.threads.find(t => t.id === parent)
    }
    const id = current?.id ?? target.threadId
    return this.vm.members.length > 1 ? listKey(target.current?.id ?? '', id) : id
  }

  /** 多机模式统计所选环境，单机模式保留原有已保存环境总数。 */
  @Computed
  get totalLabel(): string {
    if (this.vm.multiMode) {
      return '共 ' + this.listThreads.length + ' 个会话 · ' + this.projectsById.size + ' 个项目 · ' +
        this.vm.members.length + ' 个环境'
    }
    const environments = new Set<string>()
    for (const host of this.vm.hosts.concat(this.vm.cloudHosts)) {
      if (host.id) environments.add(host.id)
    }
    if (this.vm.current?.id) environments.add(this.vm.current.id)
    const projects = this.projectsById.size
    const threads = this.listThreads.length
    return '共 ' + threads + ' 个会话 · ' + projects + ' 个项目 · ' + environments.size + ' 个环境'
  }

  /** 末尾独占一行，留出手势区距离，分组折叠和搜索都不改变总数。 */
  @Builder
  private listEnd() {
    Column({ space: 7 }) {
      Row({ space: 10 }) {
        Divider().width(32).strokeWidth(1).color($r('app.color.line'))
        Text('到底了').fontSize(13).fontWeight(FontWeight.Medium).fontColor($r('app.color.muted'))
        Divider().width(32).strokeWidth(1).color($r('app.color.line'))
      }
      if (this.projectFilter !== undefined || this.query.trim() || this.filter ||
        (this.latest && this.searchResults.length < this.listThreads.length)) {
        Text('匹配 ' + this.projectCount(this.projectFilter) + ' 个会话').fontSize(12).fontColor($r('app.color.muted'))
      }
      Text(this.totalLabel).fontSize(12).fontColor($r('app.color.hint')).textAlign(TextAlign.Center)
        .width('100%').minFontSize(10).maxFontSize(12).maxLines(2)
    }.width('100%').padding({ top: 28, bottom: !this.browsing && this.vm.width < 600 ? 110 : 36 })
  }

  /** 归档列表保持独立，退出归档后自动恢复铃铛模式。 */
  @Computed
  get latest(): boolean {
    return this.vm.latestFirst && !this.archive
  }

  /** 列表排序、相对时间与虚拟列表的更新依据始终使用同一时间。 */
  @Computed
  get useActivityTime(): boolean {
    return !this.latest && this.vm.byActivity
  }

  /** 仅切换本机视图，保留原有分组、折叠记录、选中项和搜索条件。 */
  private toggleLatest(): void {
    if (this.rows.length) this.listScroller.scrollEdge(Edge.Top)
    this.vm.latestFirst = !this.vm.latestFirst
    this.vm.store.put('latestFirst', this.vm.latestFirst ? '1' : '0')
  }

  /** 主机临时目录与没有关联目录的会话统一归入“无项目”。 */
  @Computed
  get projectsById(): Map<string, Project> {
    const projects = new Map<string, Project>()
    for (const project of this.vm.listShell.projects) {
      if (!project.scratch) projects.set(project.id, project)
    }
    return projects
  }

  /** 最新隐藏已搞定会话，显式筛选「已搞定」时仍可查看和撤销。列表与项目计数共用候选集。 */
  @Computed
  get searchResults(): Thread[] {
    const needle = this.query.toLowerCase().trim()
    const hideSettled = this.latest && this.filter !== 3
    if (!needle && !hideSettled) return this.listThreads
    const projects = this.projectsById
    return this.listThreads.filter(t => (!hideSettled || !t.settled) &&
      (!needle || ((t.sourceLabel ?? '') + ' ' + t.title + ' ' + (projects.get(t.project)?.name ?? '无项目')).toLowerCase().includes(needle)))
  }

  /** 多机列表只用实时状态做运行和待办筛选，离线预览仍可以按时间浏览。 */
  @Computed
  get liveHosts(): Set<string> {
    return new Set(this.vm.members.filter(p => p.status === 'online' && p.shellLive).map(p => p.current?.id ?? ''))
  }

  /** 项目面板的计数跟随当前状态筛选。 */
  @Computed
  get matchingThreads(): Thread[] {
    const results = this.searchResults
    if (this.archive) return results
    switch (this.filter) {
      case 1: return results.filter(t => t.status === 'running' && (!t.sourceId || this.liveHosts.has(t.sourceId)))
      case 2: return results.filter(t => t.status === 'waiting' && (!t.sourceId || this.liveHosts.has(t.sourceId)))
      case 3: return results.filter(t => !!t.settled)
      case PINNED_FILTER: return results.filter(t => !!t.pinned)
      default: return results
    }
  }

  /** 快捷分组独立计数，均跟随项目、搜索和最新模式的可见范围。 */
  @Computed
  get stateCounts(): number[] {
    const counts = new Array<number>(THREAD_FILTERS.length).fill(0)
    const projects = this.projectsById
    const project = this.projectFilter
    const latest = this.latest
    for (const t of this.searchResults) {
      if (latest && t.settled) continue
      if (project !== undefined && (projects.has(t.project) ? t.project : '') !== project) continue
      if (t.pinned) counts[PINNED_FILTER]++
      if (!t.sourceId || this.liveHosts.has(t.sourceId)) {
        if (t.status === 'running') counts[1]++
        if (t.status === 'waiting') counts[2]++
      }
    }
    return counts
  }

  /** 先按原始归属筛选再拆分置顶区，最新视图与分组视图显示同一批会话。 */
  @Computed
  get rows(): RowItem[] {
    const projects = this.projectsById
    const activity = this.useActivityTime
    const id = this.projectFilter
    const list = id === undefined ? this.matchingThreads.slice() :
      this.matchingThreads.filter(t => (projects.has(t.project) ? t.project : '') === id)
    if (this.latest) {
      const live = this.liveHosts
      list.sort((a: Thread, b: Thread) => latestOrder(a, b, live))
    } else {
      list.sort((a: Thread, b: Thread) => {
        if (!!a.pinned !== !!b.pinned) return a.pinned ? -1 : 1
        return activity ? (b.activityTime ?? b.time) - (a.activityTime ?? a.time) : b.time - a.time
      })
    }
    // 单独查看置顶时直接展示会话与项目名，不受普通列表中置顶区折叠状态的影响。
    if (this.latest || this.filter === PINNED_FILTER) {
      return list.map((t: Thread, index: number) => {
        const item = new RowItem()
        item.id = t.id
        item.thread = t
        item.project = projects.get(t.project)
        item.projectName = item.project?.name || '无项目'
        item.first = index === 0
        item.last = index === list.length - 1
        return item
      })
    }
    const groups = new Map<string, Thread[]>()
    // 置顶独立汇总。普通项目按主机分区，同名项目和临时会话也不能混到一起。
    const devices = new Map<string, string[]>()
    for (const t of list) {
      const host = this.vm.byProject && !t.pinned ? t.sourceId ?? '' : ''
      const project = projects.has(t.project) ? t.project : host ? listKey(host, '') : ''
      const key = t.pinned ? 'pinned' : this.vm.byProject ? project : 'all'
      if (!groups.has(key)) {
        groups.set(key, [])
        if (!devices.has(host)) devices.set(host, [])
        devices.get(host)?.push(key)
      }
      groups.get(key)?.push(t)
    }
    const result: RowItem[] = []
    devices.forEach((keys: string[], host: string) => {
      const label = groups.get(keys[0])?.[0]?.sourceLabel ?? ''
      if (host) {
        const device = new RowItem()
        device.id = 'device-' + host
        device.title = label
        device.count = keys.reduce((n: number, key: string) => n + (groups.get(key)?.length ?? 0), 0)
        result.push(device)
        if (this.folded.includes(device.id)) return
      }
      for (const key of keys) {
        const items = groups.get(key) ?? []
        const header = new RowItem()
        header.id = 'group-' + key
        if (key !== 'pinned' && key !== 'all') header.project = projects.get(key)
        header.title = key === 'pinned' ? '已置顶' : key === 'all' ? '全部会话' : header.project?.name ?? '无项目'
        if (host && header.title.startsWith(label + ' · ')) header.title = header.title.slice(label.length + 3)
        if (key !== 'all' && key !== 'pinned' && items[0].branch && items.every(t => t.branch === items[0].branch)) {
          header.title += ' · ' + items[0].branch
        }
        header.count = items.length
        result.push(header)
        if (this.folded.includes(header.id)) continue
        for (const t of items) {
          const item = new RowItem()
          item.id = t.id
          item.thread = t
          item.first = t === items[0]
          item.last = t === items[items.length - 1]
          result.push(item)
        }
      }
    })
    return result
  }

  /** 来源已被取消时不允许把操作转交给其他电脑。 */
  private ownerOf(t: Thread): Client | undefined {
    return t.sourceId ? this.vm.member(t.sourceId) : this.vm
  }

  /** 离线缓存可浏览，写入和待办状态必须来自该电脑的实时快照。 */
  private online(t: Thread): boolean {
    return this.liveHosts.has(t.sourceId ?? this.vm.current?.id ?? '')
  }

  /** 搞定和撤销仅更新主机标记，保持当前会话打开。归档或删除后才退出详情。 */
  private async manage(id: string, action: string): Promise<void> {
    const row = this.vm.listShell.threads.find(item => item.id === id)
    if (!row || this.busy) return
    const peer = this.ownerOf(row)
    const session = peer?.session
    const raw = row.originalId ?? id
    if (!peer || !session || !this.online(row)) {
      this.vm.error = '等待主机同步后再管理会话'
      return
    }
    this.busy = true
    try {
      if (action === 'fork') {
        const next = await session.fork(raw)
        if (peer.session === session) peer.open(next)
      } else {
        await session.manage(raw, action, this.newTitle)
        if (session !== peer.session) return
        if (action === 'delete') peer.forgetDetail(raw)
        this.renaming = ''
        if (raw === peer.threadId && ['archive', 'delete'].includes(action)) peer.leave()
      }
      this.selected = this.selected.filter(value => value !== id)
    } catch (e) {
      this.vm.error = (e as Error).message
    } finally {
      this.busy = false
    }
  }

  /** 归档顺序执行以控制对主机的写入压力。 */
  private async batchArchive(): Promise<void> {
    const hosts = this.hostKey
    for (const id of this.selected) {
      if (hosts !== this.hostKey) return
      await this.manage(id, 'archive')
    }
    this.batch = this.selected.length > 0
  }

  /** 只有显式删除才请求主机永久移除。 */
  private confirmDelete(t: Thread): void {
    const owner = this.ownerOf(t)?.current?.id
    this.getUIContext().showAlertDialog({ title: '删除这条会话？', message: (t.sourceLabel ? t.sourceLabel + ' · ' : '') + t.title + ' 将从电脑和手机中删除。',
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '删除', fontColor: $r('app.color.red'), action: () => {
        if (owner && this.ownerOf(t)?.current?.id === owner) this.manage(t.id, 'delete')
      } } })
  }

  /** 选中和打开分开处理，批量模式不会切换右侧内容。 */
  private select(t: Thread): void {
    if (this.batch) {
      this.selected = this.selected.includes(t.id) ? this.selected.filter(id => id !== t.id) : this.selected.concat(t.id)
    } else if (t.archived) {
      this.manage(t.id, 'restore')
    } else {
      this.vm.openRow(t)
    }
  }

  /** 运行中和等待操作时禁止标记搞定，已有标记随时可撤销。 */
  private canSettle(t: Thread): boolean {
    return !!t.settled || (t.status !== 'running' && t.status !== 'waiting')
  }

  /** 从当前行取工作树，普通会话沿用所属项目的工作目录。 */
  private threadPath(t: Thread): string {
    return t.worktreePath || this.vm.listShell.projects.find(project => project.id === t.project)?.cwd || ''
  }

  /** 只复制选中的字段，选完收回当前行。 */
  private copyField(value: string): void {
    this.listScroller.closeAllSwipeActions()
    copyLocalText(this.getUIContext(), value)
  }

  /** 主机没有提供分支或路径时保留菜单项并置灰。 */
  @Builder
  private copyMenu(t: Thread) {
    Menu() {
      MenuItem({ content: '会话 ID' }).onClick(() => this.copyField(t.originalId ?? t.id))
      MenuItem({ content: '分支' }).enabled(!!t.branch).onClick(() => this.copyField(t.branch ?? ''))
      MenuItem({ content: '路径' }).enabled(!!this.threadPath(t)).onClick(() => this.copyField(this.threadPath(t)))
    }
  }

  /** 右滑只露出图钉，点击才同步置顶状态。 */
  @Builder
  private pinAction(t: Thread) {
    Row() {
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph(t.pinned ? $r('sys.symbol.pin_slash') : $r('sys.symbol.pin_fill'))
          .fontSize(20).fontColor([$r('app.color.blue')])
      }.width(42).height(42).backgroundColor($r('app.color.tint'))
        .accessibilityText(t.pinned ? '取消置顶' : '置顶').enabled(!this.busy)
        .onClick(() => {
          this.listScroller.closeAllSwipeActions()
          this.manage(t.id, t.pinned ? 'unpin' : 'pin')
        })
    }.padding({ right: 9 })
  }

  /** 左滑从内到外依次为复制、搞定，已搞定时可撤销。 */
  @Builder
  private threadActions(t: Thread) {
    Row({ space: 8 }) {
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.doc_text_on_doc_text')).fontSize(20).fontColor([$r('app.color.text')])
      }.width(42).height(42).backgroundColor($r('app.color.panel'))
        .accessibilityText('复制会话信息').bindMenu(this.copyMenu(t))
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph(t.settled ? $r('sys.symbol.arrow_counterclockwise') : $r('sys.symbol.checkmark'))
          .fontSize(20).fontColor([$r('app.color.green')])
      }.width(42).height(42).backgroundColor($r('app.color.success'))
        .accessibilityText(t.settled ? '撤销搞定' : '搞定').enabled(!this.busy && this.canSettle(t))
        .onClick(() => {
          this.listScroller.closeAllSwipeActions()
          this.manage(t.id, t.settled ? 'unsettle' : 'settle')
        })
    }.padding({ left: 9 })
  }

  /** 分组标题、批量选择和归档列表保留原手势，滑到底也不自动执行操作。 */
  private swipeOptions(t?: Thread): SwipeActionOptions {
    if (!t || t.archived || this.batch) return {}
    return {
      start: () => { this.pinAction(t) },
      end: () => { this.threadActions(t) },
      edgeEffect: SwipeEdgeEffect.None
    }
  }

  /** 长按与右键共用管理菜单，侧滑操作不在这里重复展示。 */
  @Builder
  private actions(t: Thread) {
    Menu() {
      if (!t.archived) {
        MenuItem({ content: '重命名' }).onClick(() => {
          this.renaming = t.id
          this.newTitle = t.title
        })
        MenuItem({ content: '从最近轮次分叉' }).onClick(() => this.manage(t.id, 'fork'))
      }
      MenuItem({ content: t.archived ? '恢复会话' : '归档会话' })
        .onClick(() => this.manage(t.id, t.archived ? 'restore' : 'archive'))
      MenuItem({ content: '删除会话' }).contentFontColor($r('app.color.red')).onClick(() => this.confirmDelete(t))
    }
  }

  /** 项目被移除、会话搞定或取消置顶时，不批量操作已隐藏的条目。 */
  @Monitor('vm.listShell', 'latest')
  private checkSelection(): void {
    if (this.projectFilter && !this.projectsById.has(this.projectFilter)) {
      this.projectFilter = undefined
      this.selected = []
    }
    if (this.batch && (this.latest || this.filter === PINNED_FILTER) && this.selected.length) {
      const visible = new Set(this.rows.map(row => row.id))
      const remaining = this.selected.filter(id => visible.has(id))
      if (remaining.length !== this.selected.length) this.selected = remaining
    }
  }

  /** 项目清单来自主机，空目录也能选择。输入路径可定位同名项目。 */
  @Computed
  get projectOptions(): Project[] {
    const keyword = this.projectQuery.trim().toLowerCase()
    return this.vm.listShell.projects.filter(p => !p.scratch &&
      (!keyword || (p.name + ' ' + p.cwd).toLowerCase().includes(keyword)))
  }

  /** 每次只遍历一次候选会话，计数不受已折叠分组和置顶位置影响。 */
  @Computed
  get projectCounts(): Map<string, number> {
    const counts = new Map<string, number>()
    const projects = this.projectsById
    for (const thread of this.matchingThreads) {
      const id = projects.has(thread.project) ? thread.project : ''
      counts.set(id, (counts.get(id) ?? 0) + 1)
    }
    return counts
  }

  /** 全部项目包含无项目会话，单个项目没有匹配项时明确显示零条。 */
  private projectCount(id: string | undefined): number {
    return id === undefined ? this.matchingThreads.length : this.projectCounts.get(id) ?? 0
  }

  /** 连接与项目筛选共用一行。收到首份快照后直接显示项目。 */
  @Computed
  get connectionLabel(): string {
    if (this.vm.members.length > 1) return ''
    if (this.vm.status === 'connecting') return '连接中'
    if (this.vm.status === 'expired') return '授权失效'
    if (this.vm.status !== 'online') return '离线'
    return this.vm.loading && !this.vm.listShell.projects.length && !this.vm.listShell.threads.length ? '正在加载项目' : ''
  }

  /** 掉线时收起选择面板，保留当前条件，重连后仍能回到已选项目。 */
  @Monitor('vm.status')
  private connectionChanged(): void {
    if (this.vm.members.length === 1 && this.vm.status !== 'online') {
      this.projectSheetOpen = false
      if (this.vm.status !== 'connecting') this.showControls()
    }
  }

  /** 按 ID 读取当前名称，跟随主机重命名。 */
  @Computed
  get projectLabel(): string {
    if (this.projectFilter === undefined) return '全部项目'
    return this.projectsById.get(this.projectFilter)?.name ?? '无项目'
  }

  /** 切换项目时展开相关分组，防止折叠的置顶区遮住匹配结果。 */
  private chooseProject(id: string | undefined): void {
    this.projectSheetOpen = false
    if (id === this.projectFilter) return
    if (this.rows.length) this.listScroller.scrollEdge(Edge.Top)
    this.projectFilter = id
    this.selected = []
    if (id !== undefined && !this.latest && this.filter !== PINNED_FILTER) {
      const host = this.vm.listShell.projects.find(p => p.id === id)?.sourceId
      this.folded = this.folded.filter(key => key !== 'group-pinned' && key !== 'group-' + (this.vm.byProject ? id : 'all') &&
        (!key.startsWith('device-') || (!!host && key !== 'device-' + host)) &&
        (id !== '' || !this.vm.members.some(p => key === 'group-' + listKey(p.current?.id ?? '', ''))))
    }
  }

  /** 路径同时展示两端，选中状态只改变细描边。 */
  @Builder
  private projectOption(id: string | undefined, name: string, path: string, project?: Project) {
    Row({ space: 11 }) {
      if (project) {
        ProjectIcon({ vm: this.vm, project, iconSize: 24 })
      } else {
        SymbolGlyph(id === '' ? $r('sys.symbol.message') : $r('sys.symbol.folder'))
          .fontSize(18).fontColor([$r('app.color.muted')])
      }
      Column({ space: 3 }) {
        Text(name).fontSize(15).fontColor($r('app.color.text')).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (path) {
          Text(path).fontSize(12).fontColor($r('app.color.muted')).maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis }).ellipsisMode(EllipsisMode.CENTER)
        }
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      Text(this.projectCount(id) + ' 条').fontSize(12).fontColor($r('app.color.muted')).maxLines(1)
    }.width('100%').padding({ left: 14, right: 14, top: 12, bottom: 12 }).borderRadius(17)
      .backgroundColor($r('app.color.tile'))
      .border({ width: 0.8, color: this.projectFilter === id ? $r('app.color.text') : $r('app.color.line') })
      .accessibilitySelected(this.projectFilter === id).onClick(() => this.chooseProject(id))
  }

  /** 项目搜索仅过滤面板，关闭面板不改变会话搜索词。 */
  @Builder
  private projectPicker() {
    Column({ space: 12 }) {
      Row({ space: 8 }) {
        Text('筛选项目').fontSize(19).fontWeight(FontWeight.Bold).fontColor($r('app.color.text'))
        Text(this.projectsById.size + ' 个项目').fontSize(13).fontColor($r('app.color.muted'))
        Blank()
        IconBtn({ icon: $r('sys.symbol.xmark'), label: '关闭', diameter: 34, action: () => this.projectSheetOpen = false })
      }.width('100%')
      Search({ value: this.projectQuery, placeholder: '搜索项目名称或路径' })
        .width('100%').height(42).borderRadius(16).backgroundColor($r('app.color.tile'))
        .border({ width: 0.7, color: $r('app.color.line') }).fontColor($r('app.color.text'))
        .placeholderColor($r('app.color.hint')).onChange((text: string) => this.projectQuery = text)
      List({ space: 8 }) {
        if ('全部项目'.includes(this.projectQuery.trim())) {
          ListItem() { this.projectOption(undefined, '全部项目', '') }
        }
        if ('无项目'.includes(this.projectQuery.trim())) {
          ListItem() { this.projectOption('', '无项目', '') }
        }
        ForEach(this.projectOptions, (p: Project) => {
          ListItem() { this.projectOption(p.id, p.name, p.cwd, p) }
        }, (p: Project) => JSON.stringify(p))
        if (!this.projectOptions.length && !'无项目'.includes(this.projectQuery.trim()) &&
          !'全部项目'.includes(this.projectQuery.trim())) {
          ListItem() {
            Text('没有匹配的项目').width('100%').height(88).textAlign(TextAlign.Center)
              .fontSize(14).fontColor($r('app.color.muted'))
          }
        }
      }.width('100%').layoutWeight(1).scrollBar(BarState.Auto)
    }.width('100%').height('100%').padding({ top: 16, left: 18, right: 18, bottom: 18 })
  }

  /** 窄屏从底部选择，宽屏居中显示，项目面板沿用普通磨砂背景。 */
  private projectSheetOptions(): SheetOptions {
    const wide = this.vm.width >= 600
    return {
      preferType: wide ? SheetType.CENTER : SheetType.BOTTOM, height: wide ? 520 : '72%',
      width: wide ? 460 : '100%', showClose: false, dragBar: !wide,
      backgroundColor: $r('app.color.glassPanel'), blurStyle: BlurStyle.Regular,
      maskColor: $r('app.color.glassMask'), onDisappear: () => this.projectSheetOpen = false
    }
  }

  /** 连接期间只展示进度，离线与授权失效时在同一位置提供恢复入口。 */
  @Builder
  private connectionBar() {
    Row({ space: 7 }) {
      if (this.vm.status === 'connecting' || this.vm.status === 'online') {
        LoadingProgress().width(15).height(15).color($r('app.color.muted'))
      } else {
        SymbolGlyph($r('sys.symbol.exclamationmark_circle')).fontSize(15).fontColor([$r('app.color.orange')])
      }
      Text(this.connectionLabel).fontSize(13).fontColor($r('app.color.text')).layoutWeight(1).maxLines(1)
      if (this.vm.status === 'expired' || this.vm.status === 'offline') {
        Text(this.vm.status === 'expired' ? '主机管理' : '重试').fontSize(12).fontColor($r('app.color.text'))
        SymbolGlyph(this.vm.status === 'expired' ? $r('sys.symbol.chevron_right') : $r('sys.symbol.arrow_clockwise'))
          .fontSize(13).fontColor([$r('app.color.muted')])
      }
    }.width('100%').height(32).padding({ left: 12, right: 12 }).borderRadius(16)
      .backgroundColor(Color.Transparent)
      .border({ width: 0.7, color: $r('app.color.glassRim') })
      .accessibilityGroup(true).enabled(this.vm.status === 'expired' || this.vm.status === 'offline')
      .onClick(() => {
        if (this.vm.status === 'expired') this.vm.overlay = 'hosts'
        else if (this.vm.status === 'offline' && this.vm.current) this.vm.switchHost(this.vm.current)
      })
  }

  /** 仅在按项目分组的「全部项目」入口提供批量展开和收起。 */
  @Computed
  get canFoldProjects(): boolean {
    return !this.latest && this.vm.byProject && this.projectFilter === undefined && this.filter !== PINNED_FILTER
  }

  /** 「已置顶」和「无项目」跟随所有项目一起展开或收起，保留非分组模式的折叠状态。 */
  private setProjectsFolded(fold: boolean): void {
    this.projectMenuOpen = false
    if (!this.canFoldProjects) return
    const next = this.folded.filter(key => key === 'group-all')
    if (fold) {
      next.push('group-pinned', 'group-')
      for (const id of this.projectsById.keys()) next.push('group-' + id)
      if (this.vm.members.length > 1) {
        for (const p of this.vm.members) next.push('device-' + p.current?.id, 'group-' + listKey(p.current?.id ?? '', ''))
      }
    }
    this.folded = next
  }

  /** 与项目筛选共用锚点，不改变搜索词、状态筛选和置顶设置。 */
  @Builder
  private projectGroupMenu() {
    Menu() {
      MenuItem({ content: '展开所有项目' }).onClick(() => this.setProjectsFolded(false))
      MenuItem({ content: '收起所有项目' }).onClick(() => this.setProjectsFolded(true))
    }
  }

  /** 当前项目保留原来的选择、计数和单独清除操作。 */
  @Builder
  private projectChip() {
    Row() {
      Row({ space: 5 }) {
        if (this.projectFilter && this.projectsById.has(this.projectFilter)) {
          ProjectIcon({ vm: this.vm, project: this.projectsById.get(this.projectFilter)!, iconSize: 16 })
        }
        Text(this.projectLabel).fontSize(12).fontWeight(FontWeight.Medium).fontColor($r('app.color.blue')).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis }).constraintSize({ maxWidth: this.vm.width < 600 ? 104 : 88 })
        Text(String(this.projectCount(this.projectFilter))).fontSize(11).fontColor($r('app.color.muted')).maxLines(1)
        SymbolGlyph($r('sys.symbol.chevron_down')).fontSize(10).fontColor([$r('app.color.blue')])
      }.height(30).padding({ left: 10, right: this.projectFilter === undefined ? 10 : 1 })
        .accessibilityDescription(this.canFoldProjects ? '筛选项目，长按或右键展开或收起所有项目' : '筛选项目')
        .onClick(() => {
          if (this.projectMenuOpen) return
          this.projectQuery = ''
          this.projectSheetOpen = true
        }).bindSheet(this.projectSheetOpen, this.projectPicker(), this.projectSheetOptions())
        .bindMenu(this.projectMenuOpen, this.projectGroupMenu(), {
          placement: Placement.BottomLeft,
          onDisappear: () => { this.projectMenuOpen = false }
        })
        .gesture(LongPressGesture({ repeat: false }).onAction(() => {
          if (this.canFoldProjects) this.projectMenuOpen = true
        }))
        .onMouse((event: MouseEvent) => {
          if (this.canFoldProjects && event.button === MouseButton.Right && event.action === MouseAction.Press) {
            this.projectMenuOpen = true
            event.stopPropagation()
          }
        })
      if (this.projectFilter !== undefined) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.xmark')).fontSize(12).fontColor([$r('app.color.muted')])
        }.width(30).height(30).padding(0).backgroundColor(Color.Transparent)
          .accessibilityText('清除项目筛选').onClick(() => this.chooseProject(undefined))
      }
    }.height(32).borderRadius(16).border({ width: 0.8, color: $r('app.color.blueLine') })
  }

  /** 同一状态再次点选即取消。窄栏可横向滚动，完整项目面板随时可用。 */
  @Builder
  private stateChip(index: number) {
    Row({ space: 4 }) {
      if (index === PINNED_FILTER) {
        SymbolGlyph($r('sys.symbol.pin_fill')).fontSize(13)
          .fontColor([this.filter === index ? $r('app.color.blue') : $r('app.color.muted')])
      }
      Text(THREAD_FILTERS[index] + ' · ' + this.stateCounts[index]).fontSize(12).maxLines(1)
        .fontColor(this.filter === index ? $r('app.color.blue') : $r('app.color.muted'))
    }.height(32).padding({ left: 10, right: 10 }).borderRadius(16).accessibilityGroup(true)
      .border({ width: 0.8, color: this.filter === index ? $r('app.color.blueLine') : $r('app.color.glassRim') })
      .accessibilitySelected(this.filter === index).onClick(() => this.changeFilter(this.filter === index ? 0 : index))
  }

  /** 项目和快捷筛选只画细轮廓，标题与列表之间直接透出页面背景。 */
  @Builder
  private projectBar() {
    Scroll() {
      Row({ space: 6 }) {
        this.projectChip()
        if (!this.archive && !this.batch) {
          this.stateChip(PINNED_FILTER)
          this.stateChip(1)
          this.stateChip(2)
        }
        if (this.projectFilter !== '') {
          Text('无项目').fontSize(12).fontColor($r('app.color.muted')).height(32).padding({ left: 10, right: 10 })
            .borderRadius(16).border({ width: 0.8, color: $r('app.color.glassRim') }).onClick(() => this.chooseProject(''))
        }
      }
    }.width('100%').align(Alignment.Start).scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off)
  }

  /** 切换筛选时清除跨列表的批量选择，保留项目、搜索词和最新排序。 */
  private changeFilter(index: number, archive: boolean = false): void {
    this.archive = archive
    this.filter = index
    this.batch = false
    this.selected = []
  }

  /** 顶部筛选项与归档入口。 */
  @Builder
  private filters() {
    Menu() {
      ForEach(THREAD_FILTERS, (label: string, index: number) => {
        MenuItem({ content: label }).onClick(() => this.changeFilter(index))
      })
      MenuItem({ content: '已归档' }).onClick(() => this.changeFilter(0, true))
      MenuItem({ content: this.batch ? '退出批量管理' : '批量管理' }).onClick(() => {
        this.batch = !this.batch
        this.selected = []
        this.archive = false
      })
      if (!this.latest) {
        MenuItem({ content: this.vm.byActivity ? '按发送时间排序' : '按活动时间排序' }).onClick(() => {
          this.vm.byActivity = !this.vm.byActivity
          this.vm.store.put('sort', this.vm.byActivity ? 'activity' : 'message')
        })
      }
    }
  }

  /** 先给状态点、线路和下拉箭头留位，只有长主机名可以省略。 */
  @Computed
  get titleRoute(): string {
    const host = this.vm.current
    if (this.vm.members.length > 1) return this.hostWidth >= 166 ?
      this.vm.members.filter(p => p.status === 'online').length + ' 在线' : ''
    if (!host || this.vm.status !== 'online' || this.hostWidth < 156) return ''
    return this.hostWidth < 180 && host.cloud && !host.directKind ? '中继' : routeLabel(host)
  }

  /** 胶囊内边距、状态点、箭头和两处间距共 52 vp，线路另留一处间距。 */
  @Computed
  get hostNameWidth(): number {
    const route = this.titleRoute
    const ui = this.getUIContext()
    const routeWidth = route ? Math.ceil(ui.px2vp(ui.getMeasureUtils().measureText({
      textContent: route, fontSize: 11
    }))) + 6 : 0
    // 较长的胶囊与右侧铃铛再留 8 vp 空隙。
    return Math.max(18, this.hostWidth - 52 - routeWidth - 8)
  }

  /** 线路和完整的主机名始终可从快选菜单查看。 */
  @Builder
  private hostContent() {
    Row({ space: 6 }) {
      Row().width(7).height(7).borderRadius(4)
        .backgroundColor(this.vm.members.every(p => p.status === 'online') ? $r('app.color.green') : $r('app.color.orange'))
        .shadow({ radius: 5, color: this.vm.members.every(p => p.status === 'online') ? $r('app.color.green') : $r('app.color.orange') })
      Text(this.vm.members.length > 1 ? this.vm.members.length + ' 台主机' : this.vm.current?.label ?? '连接主机').fontSize(this.vm.width < 600 ? 17 : 15)
        .fontWeight(FontWeight.Bold).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        .fontColor($r('app.color.text')).constraintSize({ maxWidth: this.hostNameWidth }).flexShrink(1)
      if (this.titleRoute) {
        Text(this.titleRoute).fontSize(11).fontColor($r('app.color.muted')).maxLines(1)
      }
      SymbolGlyph($r('sys.symbol.chevron_down')).fontSize(10).fontColor([$r('app.color.muted')])
    }.height(40).padding({ left: 12, right: 11 })
  }

  /** 主机名称按实际宽度收缩，快选的点击区域不侵占右侧按钮。 */
  @Builder
  private hostButton() {
    Row() {
      GlassPanel({ title: true, listTitle: true, radius: 20, content: (): void => this.hostContent() })
        .height(40).constraintSize({ maxWidth: '100%' })
        .accessibilityDescription('切换主机').bindMenu(quickHostMenu(this.vm), { placement: Placement.BottomLeft })
    }.layoutWeight(1).onSizeChange((_old: SizeOptions, size: SizeOptions) => {
      const available = Number(size.width)
      if (available > 0) this.hostWidth = available
    })
  }

  /** 只把主机、最新和新建入口放进系统标题区域，待办与搜索仍由列表控制。 */
  @Builder
  private titleRow() {
    Row({ space: this.vm.width >= 600 ? 6 : 8 }) {
      this.hostButton()
      if (!this.archive) {
        IconBtn({ icon: $r('sys.symbol.bell'), label: '最新排序，运行中优先', diameter: this.vm.width < 600 ? 40 : 36,
          luminous: true, listTitle: true, selected: this.latest, action: () => this.toggleLatest() })
      }
      IconBtn({ icon: $r('sys.symbol.plus'), label: '新建会话', diameter: this.vm.width < 600 ? 40 : 36,
        luminous: true, listTitle: true, accent: true, action: () => this.vm.overlay = 'project' })
    }.width('100%').height(56).backgroundColor(Color.Transparent)
      .padding({ left: this.vm.width < 600 ? 16 : 12, right: this.vm.width < 600 ? 16 : 12 })
  }

  /** 待办按实时会话统计，不受关键词、折叠和项目筛选限制，缓存不产生待办入口。 */
  @Computed
  get pendingThreads(): Thread[] {
    return this.vm.listShell.threads.filter(t => !t.archived && t.status === 'waiting' && this.online(t))
      .sort((a: Thread, b: Thread) => (b.activityTime ?? b.time) - (a.activityTime ?? a.time))
  }

  /** 主机只给出每个会话当前待处理的请求，未知种类不计作审批。 */
  @Computed
  get pendingLabel(): string {
    const waiting = this.pendingThreads
    const approvals = waiting.filter(t => APPROVAL_KINDS.includes(t.requestKind ?? '')).length
    const questions = waiting.filter(t => t.requestKind === 'user_input').length
    const fields = waiting.filter(t => t.requestKind === 'secret').length
    const parts = [waiting.length + ' 项待办']
    if (approvals) parts.push(approvals + ' 审批')
    if (questions) parts.push(questions + ' 提问')
    if (fields) parts.push(fields + ' 待填写')
    return parts.join(' · ')
  }

  /** 已在其他客户端处理的请求不再跳转。只定位请求卡片，由用户确认后再提交。 */
  private openPending(id: string): void {
    const row = this.pendingThreads.find(t => t.id === id)
    if (row) this.vm.openRow(row, true)
  }

  /** 多条待办可从右侧菜单直接选择，正文始终直达当前展示的会话。 */
  @Builder
  private pendingMenu() {
    Menu() {
      ForEach(this.pendingThreads, (t: Thread) => {
        MenuItem({ content: this.statusText(t) + ' · ' + (t.sourceLabel ? t.sourceLabel + ' · ' : '') + t.title }).onClick(() => this.openPending(t.id))
      }, (t: Thread) => JSON.stringify([t.id, t.title, t.requestKind]))
    }
  }

  /** 待办条保持透明，仅使用状态点和细轮廓提示。 */
  @Builder
  private pendingBar() {
    Row({ space: 6 }) {
      Row({ space: 8 }) {
        Row().width(7).height(7).borderRadius(4).backgroundColor($r('app.color.orange'))
          .shadow({ radius: 5, color: $r('app.color.orange') })
        Column({ space: 2 }) {
          Text(this.pendingLabel).fontSize(13).fontWeight(FontWeight.Medium).fontColor($r('app.color.text'))
            .minFontSize(11).maxFontSize(13).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text((this.pendingThreads[0]?.sourceLabel ? this.pendingThreads[0].sourceLabel + ' · ' : '') + (this.pendingThreads[0]?.title ?? '')).fontSize(12).fontColor($r('app.color.muted'))
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        Text('处理').fontSize(12).fontColor($r('app.color.orange')).fontWeight(FontWeight.Medium)
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(11).fontColor([$r('app.color.orange')])
      }.layoutWeight(1).padding({ top: 7, bottom: 7 }).accessibilityGroup(true)
        .onClick(() => this.openPending(this.pendingThreads[0]?.id ?? ''))
      if (this.pendingThreads.length > 1) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.chevron_down')).fontSize(12).fontColor([$r('app.color.muted')])
        }.width(32).height(32).padding(0).backgroundColor(Color.Transparent)
          .accessibilityText('选择其他待办').bindMenu(this.pendingMenu())
      }
    }.width('100%').padding({ left: 12, right: this.pendingThreads.length > 1 ? 4 : 12 })
      .border({ width: 0.8, radius: 14, color: $r('app.color.orangeLine') })
  }

  /** 搜索框和筛选按钮共用透明底，普通排序与批量操作在同一菜单中。 */
  @Builder
  private searchBar() {
    Row({ space: 7 }) {
      Search({ value: this.query, placeholder: '搜索会话或项目' })
        .layoutWeight(1).height(38).margin(0).borderRadius(12)
        .backgroundColor(Color.Transparent).border({ width: 0.8, color: $r('app.color.glassRim') })
        .textFont({ size: 14 }).placeholderFont({ size: 13 })
        .placeholderColor($r('app.color.hint')).fontColor($r('app.color.text'))
        .searchIcon({ size: 16, color: $r('app.color.hint') })
        .onFocus(() => this.searching = true)
        .onBlur(() => this.searching = false)
        .onChange((text: string) => this.query = text)
      Button({ type: ButtonType.Normal }) {
        SymbolGlyph($r('sys.symbol.sort')).fontSize(19).fontColor([this.filter || this.archive || this.batch ?
          $r('app.color.blue') : $r('app.color.text')])
      }.width(38).height(38).padding(0).buttonStyle(ButtonStyleMode.NORMAL)
        .backgroundColor(Color.Transparent).border({ width: 0.8, color: $r('app.color.glassRim'), radius: 12 })
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
        .accessibilityText('筛选和排序，批量管理').bindMenu(this.filters())
    }.width('100%')
  }

  /** 仅显示主机已确认的运行、等待和失败状态点。 */
  private liveStatus(t: Thread): boolean {
    return this.online(t) && !t.archived &&
      (t.status === 'waiting' || t.status === 'running' || t.status === 'failed')
  }

  /** 提问与审批使用不同语义色，区分需要输入和需要确认的操作。 */
  private statusColor(t: Thread): Resource {
    if (!this.liveStatus(t)) return $r('app.color.hint')
    if (t.status === 'waiting') return t.requestKind === 'user_input' ? $r('app.color.info') : $r('app.color.orange')
    return t.status === 'failed' ? $r('app.color.red') : $r('app.color.blue')
  }

  /** 用主机状态区分已完成、中断和未开始的会话。 */
  private statusText(t: Thread): string {
    if (t.archived) return '恢复会话'
    if (!this.liveStatus(t) && (t.status === 'running' || t.status === 'waiting')) return '待同步'
    if (t.status === 'waiting') return t.requestKind === 'user_input' ? '待提问' :
      t.requestKind === 'secret' ? '待填写' : APPROVAL_KINDS.includes(t.requestKind ?? '') ? '待审批' : '待处理'
    if (t.status === 'running') return '运行中'
    if (t.status === 'failed') return '失败'
    if (t.runStatus === 'interrupted') return '已停止'
    if (t.runStatus === 'completed') return '已完成'
    return '已就绪'
  }

  /** 项目与子任务信息单独排版，没有内容时省去这一行。 */
  private metadata(t: Thread, projectName: string): string {
    const parts: string[] = []
    if (t.agentCount) parts.push(t.agentCount + ' 个子任务运行中')
    else if (t.planReady) parts.push('待确认计划')
    else if (t.parentId) parts.push(t.forked ? '分叉会话' : '子任务')
    else if (t.goal?.status === 'active') parts.push('目标进行中')
    if (projectName) parts.push(t.sourceLabel && projectName.startsWith(t.sourceLabel + ' · ') ?
      projectName.slice(t.sourceLabel.length + 3) : projectName)
    return parts.join(' · ')
  }

  /** 搞定属于会话标记，与普通轮次已完成、归档分开显示。 */
  @Builder
  private statusBadge(t: Thread, settled: boolean) {
    Text(settled ? '已搞定' : this.statusText(t)).fontSize(11).fontWeight(FontWeight.Medium).maxLines(1)
      .fontColor(settled || !this.liveStatus(t) ? $r('app.color.muted') : this.statusColor(t))
      .padding({ left: 6, right: 6 }).height(19).borderRadius(10)
      .backgroundColor(settled || !this.liveStatus(t) ? $r('app.color.tile') : t.status === 'waiting' ?
        (t.requestKind === 'user_input' ? $r('app.color.infoBg') : $r('app.color.warning')) :
        t.status === 'running' ? $r('app.color.tint') : $r('app.color.dangerBg'))
      .border({ width: 0.6, color: settled || !this.liveStatus(t) ? $r('app.color.pillLine') : t.status === 'waiting' ?
        (t.requestKind === 'user_input' ? $r('app.color.blueLine') : $r('app.color.orangeLine')) :
        t.status === 'running' ? $r('app.color.blueLine') : $r('app.color.redLine') })
  }

  /** 底行先给状态和草稿留位，智能体与模型整组靠右，长模型名只在剩余宽度内省略。 */
  @Builder
  private badges(t: Thread, projectName: string, project?: Project) {
    if (t.sourceLabel || this.metadata(t, projectName)) {
      Row({ space: 6 }) {
        if (t.sourceLabel) {
          Text(t.sourceLabel + (this.online(t) ? '' : this.ownerOf(t)?.status === 'online' ? ' · 同步中' :
            ' · ' + (this.ownerOf(t)?.connectionHint ?? '离线'))).fontSize(11).maxLines(1)
            .fontColor(this.online(t) ? $r('app.color.muted') : $r('app.color.orange'))
            .backgroundColor($r('app.color.tile')).padding({ left: 6, right: 6 }).height(18).borderRadius(9)
            .constraintSize({ maxWidth: '60%' }).textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        if (project) {
          ProjectIcon({ vm: this.vm, project, iconSize: 14 })
        }
        Text(this.metadata(t, projectName)).fontSize(11).fontColor($r('app.color.hint'))
          .layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      }.width('100%')
    }
    Row({ space: 4 }) {
      if (t.archived || t.settled || t.status !== 'idle') {
        this.statusBadge(t, !!t.settled && !t.archived && t.status !== 'running' && t.status !== 'waiting')
      } else if (!this.metadata(t, projectName)) {
        Text(this.statusText(t)).fontSize(11).fontColor($r('app.color.hint')).maxLines(1)
      }
      if (this.ownerOf(t)?.hasDraft(t.originalId ?? t.id)) {
        Text('草稿').fontSize(11).fontColor($r('app.color.muted')).padding({ left: 6, right: 6 }).maxLines(1)
          .height(19).borderRadius(10).backgroundColor($r('app.color.tile'))
      }
      Row({ space: 4 }) {
        AgentIcon({ mark: t.agent, badgeFirst: true })
        Text(t.selection.model || '默认模型').fontSize(11).fontColor($r('app.color.hint')).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis }).flexShrink(1)
      }.layoutWeight(1).justifyContent(FlexAlign.End).accessibilityGroup(true)
        .accessibilityText(this.ownerOf(t)?.modelLabel(t.selection) ?? '')
    }.width('100%').constraintSize({ minHeight: 19 })
  }

  /** 状态点随时间在右上角居中对齐，仅批量选择时在左侧为勾选框留位。 */
  @Builder
  private threadRow(t: Thread, row: RowItem) {
    Row({ space: 8 }) {
      if (this.batch) {
        SymbolGlyph(this.selected.includes(t.id) ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.circle'))
          .fontSize(20).fontColor([this.selected.includes(t.id) ? $r('app.color.blue') : $r('app.color.hint')])
      }
      Column({ space: 4 }) {
        Row({ space: 6 }) {
          Text(t.title).fontSize(this.vm.width < 600 ? 15 : 14).fontWeight(FontWeight.Medium).layoutWeight(1)
            .fontColor($r('app.color.text')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          Row({ space: 5 }) {
            if (!this.batch && this.liveStatus(t)) {
              Row().width(7).height(7).borderRadius(4).backgroundColor(this.statusColor(t))
                .shadow({ radius: 5, color: this.statusColor(t) })
            }
            Text(elapsed(this.useActivityTime ? (t.activityTime ?? t.time) : t.time)).fontSize(11).fontColor($r('app.color.hint'))
          }.alignItems(VerticalAlign.Center)
        }.width('100%').alignItems(VerticalAlign.Top)
        this.badges(t, row.projectName, row.project)
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
    }.width('100%').padding({ top: 9, bottom: 9, left: 11, right: 11 }).alignItems(VerticalAlign.Top)
      .backgroundColor(t.id === this.selectedThreadId || this.selected.includes(t.id) ?
        $r('app.color.tint') : $r('app.color.panel'))
      .borderWidth({ left: 0.65, right: 0.65, top: row.first ? 0.65 : 0, bottom: 0.65 })
      .borderColor(t.id === this.selectedThreadId || this.selected.includes(t.id) ?
        $r('app.color.blueLine') : $r('app.color.line'))
      .borderRadius({ topLeft: row.first ? 17 : 0, topRight: row.first ? 17 : 0, bottomLeft: row.last ? 17 : 0, bottomRight: row.last ? 17 : 0 })
      .onClick(() => this.select(t))
      .accessibilityDescription(this.batch ? '选择会话' : this.statusText(t) + '，长按或右键打开会话操作')
      .bindMenu(this.menuId === t.id, this.actions(t), {
        placement: Placement.BottomRight,
        onDisappear: () => { if (this.menuId === t.id) this.menuId = '' }
      })
      .gesture(LongPressGesture({ repeat: false }).onAction(() => {
        if (!this.batch) this.menuId = t.id
      }))
      .onMouse((event: MouseEvent) => {
        if (!this.batch && event.button === MouseButton.Right && event.action === MouseAction.Press) {
          this.menuId = t.id
          event.stopPropagation()
        }
      })
  }

  /** 列表保持同一个滚动控制器，工具的显隐不重建会话行。 */
  @Builder
  private threadList() {
    Column({ space: 8 }) {
      if (!this.browsing) {
        if (!this.batch && !this.renaming && !this.archive && this.pendingThreads.length > 0) {
          this.pendingBar()
        }
        this.searchBar()
      }
      if (this.showConnectionBar) {
        this.connectionBar()
      } else if (!this.browsing) {
        this.projectBar()
      }
      if (this.batch) {
        Row() {
          Chip({ label: '取消', action: () => { this.batch = false; this.selected = [] } })
          Blank()
          Chip({ label: '归档所选 (' + this.selected.length + ')', active: true, disabled: !this.selected.length || this.busy,
            action: () => this.batchArchive() })
        }.width('100%')
      }
      if (this.archive || this.filter === 3 || (this.filter > 0 && (this.browsing || this.batch || this.connectionLabel))) {
        Text((this.archive ? '已归档' : THREAD_FILTERS[this.filter]) + '  ×').fontSize(12).fontColor($r('app.color.blue'))
          .height(32).padding({ left: 10, right: 10 }).borderRadius(16).border({ width: 0.8, color: $r('app.color.blueLine') })
          .onClick(() => { this.filter = 0; this.archive = false })
      }
      if (this.renaming) {
        Row({ space: 4 }) {
          TextInput({ text: this.newTitle }).layoutWeight(1).onChange((s: string) => this.newTitle = s)
          Chip({ label: '保存', active: true, action: () => this.manage(this.renaming,'rename') })
          IconBtn({ icon: $r('sys.symbol.xmark'), label: '取消', action: () => this.renaming = '' })
        }
      }
      if (this.vm.readingListCache && !this.vm.listShell.threads.length) {
        Blank()
      } else if ((this.vm.loading || this.vm.status === 'connecting') && !this.vm.listShell.threads.length &&
        !this.vm.listShell.projects.length && !this.vm.shellLive) {
        LoadingRows()
        Blank()
      } else if (!this.vm.listShell.threads.length && !this.vm.members.some(p => p.status === 'online')) {
        Column({ space: 12 }) {
          Text(this.vm.reason || '与电脑的连接已断开').fontSize(13).fontColor($r('app.color.muted')).textAlign(TextAlign.Center)
        }.width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
      } else if (!this.rows.length) {
        Column({ space: 14 }) {
          Stack() {
            SymbolGlyph(this.projectFilter !== undefined || this.query ? $r('sys.symbol.magnifyingglass') : $r('sys.symbol.message_on_message'))
              .fontSize(32).fontColor([$r('app.color.blue')])
          }.height(70).width(70).borderRadius(24).backgroundColor($r('app.color.tint'))
            .border({ width: 0.6, color: $r('app.color.blueLine') })
          Text(this.projectFilter !== undefined || this.query || this.archive || this.filter ? '没有匹配的会话' :
            this.latest && this.listThreads.length ? '会话都已搞定' : '还没有会话')
            .fontColor($r('app.color.text')).fontWeight(FontWeight.Medium).fontSize(17)
          if (this.projectFilter === undefined && !this.query && !this.archive && !this.filter) {
            Text(this.latest && this.listThreads.length ? '可在筛选菜单中查看「已搞定」' : '选择电脑上的项目，或直接提问')
              .fontSize(13).fontColor($r('app.color.hint'))
            Chip({ label: '＋ 新建会话', heightValue: 40, active: true, action: () => this.vm.overlay = 'project' })
          } else {
            Chip({ label: '显示全部会话', action: () => {
              this.chooseProject(undefined)
              this.query = ''
              this.archive = false
              this.filter = 0
            } })
          }
        }.width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
      } else {
        List({ scroller: this.listScroller }) {
          Repeat<RowItem>(this.rows).each((row: RepeatItem<RowItem>) => {
            ListItem() {
              if (row.item.thread) {
                this.threadRow(row.item.thread!, row.item)
              } else {
                Row({ space: 5 }) {
                  if (row.item.project) {
                    ProjectIcon({ vm: this.vm, project: row.item.project!, iconSize: 18 })
                  } else {
                    SymbolGlyph(row.item.id.startsWith('device-') ? $r('sys.symbol.desktop') : row.item.id === 'group-pinned' ?
                      $r('sys.symbol.pin_fill') : row.item.id === 'group-all' ? $r('sys.symbol.folder') : $r('sys.symbol.message'))
                      .fontSize(15).fontColor([row.item.id === 'group-pinned' ? $r('app.color.blue') : $r('app.color.muted')])
                  }
                  Text(row.item.title).fontColor($r('app.color.muted')).fontSize(13).fontWeight(FontWeight.Medium)
                    .layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text(row.item.count + ' 条').fontSize(12).fontColor($r('app.color.hint'))
                  SymbolGlyph(this.folded.includes(row.item.id) ? $r('sys.symbol.chevron_right') : $r('sys.symbol.chevron_down'))
                    .fontSize(12).fontColor([$r('app.color.hint')])
                }.width('100%').padding({ left: this.vm.members.length > 1 && row.item.id.startsWith('group-') &&
                  row.item.id !== 'group-pinned' && row.item.id !== 'group-all' ? 16 : 4, right: 6, top: 10, bottom: 7 }).onClick(() => {
                  const id = row.item.id
                  this.folded = this.folded.includes(id) ? this.folded.filter(k => k !== id) : this.folded.concat(id)
                })
              }
            }.swipeAction(this.swipeOptions(row.item.thread))
          }).key((row: RowItem) => row.key(this.useActivityTime)).virtualScroll({ reusable: false })
          ListItem() { this.listEnd() }
        }.width('100%').layoutWeight(1).scrollBar(BarState.Off)
          // 首行仍让出标题高度，滚动时可从按钮下方经过，但不能与系统时间、电量重叠。
          .contentStartOffset(this.underTitle ? 64 : 0)
          .contentEndOffset(this.bottomInset +
            (!this.browsing && this.vm.width >= 600 && this.vm.width < 840 ? SIDEBAR_DOCK_SPACE : 0))
          .fadingEdge(this.underTitle)
          .onScrollIndex((first: number, last: number) => {
            this.shortList = first <= 1 && last >= this.rows.length - 1
          })
          .onWillScroll((_offset: number, _state: ScrollState, source: ScrollSource) => {
            this.scrollSource = source
          })
          .onDidScroll((offset: number, state: ScrollState) => this.scrollList(offset, state))
          .onScrollStop(() => {
            this.travel = 0
            console.debug('codex-t3列表 短列表=' + this.shortList + ' 已收起=' + this.browsing +
              ' 纵向偏移=' + this.listScroller.currentOffset().yOffset + ' 到达末尾=' + this.listScroller.isAtEnd())
          })
          .onReachStart(() => {
            this.titleBlur = 0
            console.debug('codex-t3列表 到达顶部 已收起=' + this.browsing + ' 来源=' + this.scrollSource)
            this.showControls()
          })
      }
    }.width('100%').height('100%').padding({ left: this.vm.width < 600 ? 16 : 12,
      right: this.vm.width < 600 ? 16 : 12, top: this.topInset + (this.underTitle ? 0 : 64) })
      .onSizeChange((_old: SizeOptions, size: SizeOptions) => { this.listHeight = Number(size.height) })
      .linearGradientBlur(this.underTitle ? this.titleBlur : 0, titleBlurMask(this.topInset + 56, this.listHeight))
  }

  /** 底栏收起后不预留占位，列表一直延伸到系统手势区。 */
  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      this.threadList()
      LuminousTitle({ barHeight: 56, content: (): void => this.titleRow() })
        .position({ x: 0, y: this.topInset }).hitTestBehavior(HitTestMode.Transparent)
      if (!this.browsing) {
        this.navigation()
      }
    }.width('100%').height(LayoutPolicy.matchParent)
      .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP])
  }
}
