import { Client } from '../model/Client'
import { Thread, Project } from '../model/Types'
import { IconBtn, Chip, LoadingRows, AgentIcon } from './Shared'

/** 分组标题和会话共用虚拟列表，避免一个项目包含大量会话时一次绘制。 */
class RowItem {
  id: string = ''
  title: string = ''
  count: number = 0
  first: boolean = false
  last: boolean = false
  // 平铺列表不展示项目组头，在每条会话内显示所属项目。
  projectName: string = ''
  thread?: Thread

  /** threadRow 按值接收参数。展示字段变化时只重建对应行，避免菜单引用上一个会话。 */
  key(byActivity: boolean): string {
    const t = this.thread
    if (!t) return JSON.stringify(['group', this.id, this.title, String(this.count)])
    return JSON.stringify(['thread', this.id, t.project, this.projectName, t.title, t.status, String(t.archived), String(t.pinned),
      t.parentId ?? '', String(t.forked), t.runStatus ?? '', t.requestKind ?? '', String(t.agentCount), String(t.planReady),
      t.goal?.status ?? '', String(this.first), String(this.last), String(byActivity ? t.activityTime ?? t.time : t.time),
      t.agent?.driver, t.agent?.accent, t.agent?.badge, t.agent?.iconUrl, t.selection.provider, t.selection.model, t.selection.effort])
  }
}

/** 最新模式只在运行状态和用户发言时间变化时调整顺序，同一时刻用会话标识稳定排序。 */
function latestOrder(a: Thread, b: Thread): number {
  const aRunning = a.status === 'running'
  const bRunning = b.status === 'running'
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
  @Local query: string = ''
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
  private listScroller: Scroller = new Scroller()

  /** 云端列表补回设备名称时，保持用户已输入的搜索和选择。 */
  @Computed
  get hostKey(): string {
    return (this.vm.current?.cloud ? 'cloud:' : 'direct:') + (this.vm.current?.id ?? '')
  }

  /** 主机变化后清除旧项目的选择。 */
  @Monitor('hostKey')
  private reset(): void {
    this.menuId = ''
    this.selected = []
    this.batch = false
    this.renaming = ''
    this.query = ''
    this.filter = 0
    this.archive = false
    this.folded = []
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

  /** 两种视图共用搜索和状态筛选，最新模式跳过置顶区与项目分组。 */
  @Computed
  get rows(): RowItem[] {
    const projects = new Map<string, string>()
    this.vm.shell.projects.forEach((p: Project) => projects.set(p.id, p.name))
    const needle = this.query.toLowerCase().trim()
    const activity = this.useActivityTime
    const list = this.vm.shell.threads.filter((t: Thread) => {
      if (t.archived !== this.archive) return false
      if (!this.archive && this.filter === 1 && t.status !== 'running') return false
      if (!this.archive && this.filter === 2 && t.status !== 'waiting') return false
      return !needle || (t.title + ' ' + (projects.get(t.project) ?? '')).toLowerCase().includes(needle)
    })
    if (this.latest) {
      return list.sort(latestOrder).map((t: Thread, index: number) => {
        const item = new RowItem()
        item.id = t.id
        item.thread = t
        item.projectName = projects.get(t.project) || '无项目'
        item.first = index === 0
        item.last = index === list.length - 1
        return item
      })
    }
    const groups = new Map<string, Thread[]>()
    list.sort((a: Thread, b: Thread) => {
      if (!!a.pinned !== !!b.pinned) return a.pinned ? -1 : 1
      return activity ? (b.activityTime ?? b.time) - (a.activityTime ?? a.time) : b.time - a.time
    })
    for (const t of list) {
      const key = t.pinned ? 'pinned' : this.vm.byProject ? t.project : 'all'
      if (!groups.has(key)) groups.set(key, [])
      groups.get(key)?.push(t)
    }
    const result: RowItem[] = []
    groups.forEach((items: Thread[], key: string) => {
      const header = new RowItem()
      header.id = 'group-' + key
      header.title = key === 'pinned' ? '已置顶' : key === 'all' ? '全部会话' : projects.get(key) ?? '其他项目'
      if (key !== 'all' && key !== 'pinned' && items[0].branch && items.every(t => t.branch === items[0].branch)) {
        header.title += ' · ' + items[0].branch
      }
      header.count = items.length
      result.push(header)
      if (!this.folded.includes(header.id)) {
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

  /** 处理归档、恢复和分叉，保留失败项供核对。 */
  private async manage(id: string, action: string): Promise<void> {
    const session = this.vm.session
    if (!session || this.busy) return
    this.busy = true
    try {
      if (action === 'fork') {
        const next = await session.fork(id)
        if (this.vm.session === session) this.vm.open(next)
      } else {
        await session.manage(id, action, this.newTitle)
        if (session !== this.vm.session) return
        this.renaming = ''
        if (id === this.vm.threadId && ['archive', 'delete'].includes(action)) this.vm.leave()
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
    const session = this.vm.session
    for (const id of this.selected) {
      if (session !== this.vm.session) return
      await this.manage(id, 'archive')
    }
    this.batch = this.selected.length > 0
  }

  /** 只有显式删除才请求主机永久移除。 */
  private confirmDelete(t: Thread): void {
    this.getUIContext().showAlertDialog({ title: '删除这条会话？', message: t.title + ' 将从电脑和手机中删除。',
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '删除', fontColor: $r('app.color.red'), action: () => this.manage(t.id, 'delete') } })
  }

  /** 选中和打开分开处理，批量模式不会切换右侧内容。 */
  private select(t: Thread): void {
    if (this.batch) {
      this.selected = this.selected.includes(t.id) ? this.selected.filter(id => id !== t.id) : this.selected.concat(t.id)
    } else if (t.archived) {
      this.manage(t.id, 'restore')
    } else {
      this.vm.open(t.id)
    }
  }

  /** 共享点击菜单、右键和长按菜单。 */
  @Builder
  private actions(t: Thread) {
    Menu() {
      if (!t.archived) {
        MenuItem({ content: t.pinned ? '取消置顶' : '置顶' }).onClick(() => this.manage(t.id, t.pinned ? 'unpin' : 'pin'))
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

  /** 顶部筛选项与归档入口。 */
  @Builder
  private filters() {
    Menu() {
      ForEach(['全部会话','运行中','等待操作','已归档'], (label: string, index: number) => {
        MenuItem({ content: label }).onClick(() => {
          this.archive = index === 3
          this.filter = index === 3 ? 0 : index
          this.batch = false
          this.selected = []
        })
      })
      if (!this.latest) {
        MenuItem({ content: this.vm.byActivity ? '按发送时间排序' : '按活动时间排序' }).onClick(() => {
          this.vm.byActivity = !this.vm.byActivity
          this.vm.store.put('sort', this.vm.byActivity ? 'activity' : 'message')
        })
      }
    }
  }

  /** 选中的分段直接绑定排序设置，外部偏好变化也会刷新。 */
  @Builder
  private orderOption(activity: boolean) {
    Text(activity ? '活动' : '最近消息').fontSize(12).fontWeight(FontWeight.Medium)
      .fontColor(this.vm.byActivity === activity ? $r('app.color.segText') : $r('app.color.hint'))
      .height(29).padding({ left: 10, right: 10 }).borderRadius(20)
      .backgroundColor(this.vm.byActivity === activity ? $r('app.color.segActive') : Color.Transparent)
      .onClick(() => {
        this.vm.byActivity = activity
        this.vm.store.put('sort', activity ? 'activity' : 'message')
      })
  }

  /** 主机切换按钮始终显示连接方式，离线时优先说明当前状态。 */
  @Computed
  get connectionLabel(): string {
    if (this.vm.status === 'connecting') return '连接中'
    if (this.vm.status === 'expired') return '授权失效'
    if (this.vm.status !== 'online') return '离线'
    return this.vm.current?.cloud ? '云端中继' : '直连'
  }

  /** 连接灯和文字同时呈现状态，窄屏也可辨认。 */
  @Builder
  private connectionDot() {
    Row().width(7).height(7).borderRadius(4)
      .backgroundColor(this.vm.status === 'online' ? $r('app.color.green') : $r('app.color.orange'))
      .shadow({ radius: 5, color: this.vm.status === 'online' ? $r('app.color.green') : $r('app.color.orange') })
  }

  /** 侧栏保留主机身份和状态两行，手机改用更轻的切换胶囊。 */
  @Builder
  private hostButton() {
    if (this.vm.width >= 600) {
      Row({ space: 9 }) {
        Image($r('app.media.t3_icon')).width(33).height(33).borderRadius(10)
          .shadow({ radius: 9, color: $r('app.color.glow'), offsetY: 3 })
        Column({ space: 2 }) {
          Row({ space: 4 }) {
            Text(this.vm.current?.label ?? '连接主机').fontSize(15).fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).flexShrink(1)
            SymbolGlyph($r('sys.symbol.chevron_down')).fontSize(11).fontColor([$r('app.color.hint')])
          }.width('100%')
          Row({ space: 6 }) {
            this.connectionDot()
            Text(this.connectionLabel).fontSize(11).fontColor($r('app.color.muted')).maxLines(1)
          }
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      }.layoutWeight(1).height(44).onClick(() => this.vm.overlay = 'hosts')
    } else {
      Row({ space: 7 }) {
        this.connectionDot()
        Text(this.vm.current?.label ?? '连接主机').fontSize(15).fontWeight(FontWeight.Bold)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).fontColor($r('app.color.text')).flexShrink(1)
        Text('· ' + this.connectionLabel).fontSize(13).fontColor($r('app.color.muted')).fontWeight(FontWeight.Medium)
        SymbolGlyph($r('sys.symbol.chevron_down')).fontSize(12).fontColor([$r('app.color.muted')])
      }.height(39).padding({ left: 14, right: 12 }).flexShrink(1).borderRadius(24)
        .backgroundColor($r('app.color.chip')).border({ width: 0.75, color: $r('app.color.pillLine') })
        .shadow({ radius: 10, offsetY: 3, color: $r('app.color.shadow') })
        .onClick(() => this.vm.overlay = 'hosts')
      Blank(0)
    }
  }

  /** 铃铛和分类按钮等大，开启时同时高亮图标、底色和细边框。 */
  @Builder
  private latestButton() {
    Button({ type: ButtonType.Circle }) {
      SymbolGlyph($r('sys.symbol.bell')).fontSize(18)
        .fontColor([this.latest ? $r('app.color.blue') : $r('app.color.muted')])
    }.width(35).height(35).backgroundColor(this.latest ? $r('app.color.tint') : $r('app.color.tile'))
      .border({ width: 0.6, color: this.latest ? $r('app.color.blue') : $r('app.color.line') })
      .accessibilityText('最新排序，运行中优先').accessibilitySelected(this.latest)
      .onClick(() => this.toggleLatest())
  }

  /** 搜索与筛选留在固定区域，滚动列表时仍可切换主机。 */
  @Builder
  private listHeader() {
    Row({ space: this.vm.width >= 600 ? 6 : 9 }) {
      this.hostButton()
      if (this.vm.width >= 840) {
        IconBtn({ icon: $r('sys.symbol.rectangle_lefthalf_inset_filled'), label: '折叠侧栏', diameter: 32,
          action: () => this.vm.collapsed = true })
      }
      IconBtn({ icon: $r('sys.symbol.checkmark_square_on_square'), label: '批量管理', diameter: this.vm.width >= 600 ? 32 : 38, action: () => {
        this.batch = !this.batch
        this.selected = []
        this.archive = false
      } })
      IconBtn({ icon: $r('sys.symbol.plus'), label: '新建会话', diameter: this.vm.width >= 600 ? 35 : 39, accent: true, action: () => this.vm.overlay = 'project' })
    }.width('100%').margin({ bottom: 4 })
    Row({ space: 7 }) {
      Search({ value: this.query, placeholder: this.vm.width < 600 && (this.latest || this.vm.width >= 404) ?
        '搜索会话或项目' : '搜索会话' })
        .layoutWeight(1).height(38).borderRadius(15).border({ width: 0.55, color: $r('app.color.line') })
        .backgroundColor($r('app.color.tile')).textFont({ size: 14 }).placeholderFont({ size: 13 })
        .placeholderColor($r('app.color.hint')).fontColor($r('app.color.text'))
        .searchIcon({ size: 16, color: $r('app.color.hint') })
        .onChange((text: string) => this.query = text)
      if (!this.latest && this.vm.width >= 366 && this.vm.width < 600) {
        Row({ space: 1 }) {
          this.orderOption(false)
          this.orderOption(true)
        }.padding(3).backgroundColor($r('app.color.seg')).borderRadius(22)
      }
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.sort')).fontSize(18).fontColor([$r('app.color.muted')])
      }.width(35).height(35).backgroundColor($r('app.color.tile')).accessibilityText('筛选和排序')
        .border({ width: 0.6, color: $r('app.color.line') }).bindMenu(this.filters())
      if (!this.archive) {
        this.latestButton()
      }
    }.width('100%')
  }

  /** 状态图标与交互卡的语义一致，普通会话用首字符区分。 */
  @Builder
  private avatar(t: Thread) {
    Stack() {
      if (this.batch) {
        SymbolGlyph(this.selected.includes(t.id) ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.circle'))
          .fontSize(21).fontColor([this.selected.includes(t.id) ? $r('app.color.blue') : $r('app.color.hint')])
      } else if (t.status === 'waiting') {
        SymbolGlyph(t.requestKind === 'user_input' ? $r('sys.symbol.questionmark_circle') : $r('sys.symbol.bolt'))
          .fontSize(20).fontColor([$r('app.color.orange')])
      } else if (t.status === 'failed') {
        SymbolGlyph($r('sys.symbol.exclamationmark_circle')).fontSize(20).fontColor([$r('app.color.red')])
      } else if (t.parentId) {
        SymbolGlyph(t.forked ? $r('sys.symbol.connection') : $r('sys.symbol.person_2')).fontSize(18).fontColor([$r('app.color.violet')])
      } else if (t.pinned) {
        SymbolGlyph($r('sys.symbol.pin_fill')).fontSize(18).fontColor([$r('app.color.blue')])
      } else {
        Text(Array.from(t.title.trim())[0]?.toUpperCase() || 'T').fontSize(16).fontWeight(FontWeight.Bold)
          .fontColor(t.status === 'running' ? $r('app.color.info') : $r('app.color.blue'))
      }
    }.width(34).height(34).borderRadius(12).margin({ top: 1 })
      .backgroundColor(t.status === 'waiting' ? $r('app.color.warning') : t.status === 'failed' ? $r('app.color.dangerBg') :
        t.status === 'running' ? $r('app.color.infoBg') : t.parentId ? $r('app.color.violetBg') : $r('app.color.tint'))
  }

  /** 用主机状态区分已完成、中断和未开始的会话。 */
  private statusText(t: Thread): string {
    if (t.archived) return '恢复会话'
    if (t.status === 'waiting') return t.requestKind === 'user_input' ? '待回答' :
      t.requestKind === 'secret' ? '待填写' : '待审批'
    if (t.status === 'running') return '运行中'
    if (t.status === 'failed') return '失败'
    if (t.runStatus === 'interrupted') return '已停止'
    if (t.runStatus === 'completed') return '已完成'
    return '已就绪'
  }

  /** 项目、草稿和子任务共用一行，不占用底部模型名称的空间。 */
  @Builder
  private metadata(t: Thread, projectName: string) {
    Row({ space: 5 }) {
      if (projectName) {
        SymbolGlyph($r('sys.symbol.folder')).fontSize(12).fontColor([$r('app.color.hint')])
        Text(projectName).fontSize(12).fontColor($r('app.color.hint')).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
      }
      if (this.vm.hasDraft(t.id)) {
        Text('草稿').fontSize(11).fontColor($r('app.color.muted')).padding({ left: 8, right: 8 })
          .height(20).borderRadius(11).backgroundColor($r('app.color.tile'))
      }
      if (t.agentCount || t.parentId || t.planReady || t.goal?.status === 'active') {
        Text(t.agentCount ? t.agentCount + ' 个子任务' : t.planReady ? '待确认计划' : t.forked ? '分叉会话' : t.parentId ? '子任务' : '目标进行中')
          .fontSize(11).fontColor($r('app.color.violet')).padding({ left: 7, right: 7 }).height(20).borderRadius(11)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).backgroundColor($r('app.color.violetBg')).flexShrink(1)
      }
    }.width('100%')
  }

  /** 执行状态靠左，智能体与模型靠右。完整实例名与推理档位保留在无障碍说明中。 */
  @Builder
  private badges(t: Thread) {
    Row({ space: 5 }) {
      Text(this.statusText(t)).fontSize(11).fontWeight(FontWeight.Medium)
        .fontColor(t.status === 'waiting' ? $r('app.color.orange') : t.status === 'running' ?
          $r('app.color.blue') : t.status === 'failed' ? $r('app.color.red') : $r('app.color.green'))
        .padding({ left: 8, right: 8 }).height(20).borderRadius(11)
        .backgroundColor(t.status === 'waiting' ? $r('app.color.warning') : t.status === 'running' ?
          $r('app.color.tint') : t.status === 'failed' ? $r('app.color.dangerBg') : $r('app.color.success'))
        .border({ width: 0.55, color: t.status === 'waiting' ? $r('app.color.orangeLine') : t.status === 'running' ?
          $r('app.color.blueLine') : t.status === 'failed' ? $r('app.color.redLine') : $r('app.color.greenLine') })
      Row({ space: 5 }) {
        AgentIcon({ mark: t.agent })
        Text(t.selection.model || '默认模型').fontSize(12).fontColor($r('app.color.hint')).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis }).flexShrink(1)
      }.layoutWeight(1).justifyContent(FlexAlign.End).accessibilityGroup(true)
        .accessibilityText(this.vm.modelLabel(t.selection))
    }.width('100%')
  }

  /** 同组会话共享卡片外沿。只有当前行与批量选中行显示细边框。 */
  @Builder
  private threadRow(t: Thread, row: RowItem) {
    Row({ space: 10 }) {
      if (this.batch || this.vm.width < 600 || this.vm.width >= 1320) {
        this.avatar(t)
      }
      Column({ space: 5 }) {
        Row({ space: 7 }) {
          Text(t.title).fontSize(this.vm.width < 600 ? 16 : 14).fontWeight(FontWeight.Bold).layoutWeight(1)
            .fontColor($r('app.color.text')).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(elapsed(this.useActivityTime ? (t.activityTime ?? t.time) : t.time)).fontSize(11).fontColor($r('app.color.hint'))
        }.width('100%').alignItems(VerticalAlign.Top)
        if (row.projectName || this.vm.hasDraft(t.id) || t.agentCount || t.parentId || t.planReady || t.goal?.status === 'active') {
          this.metadata(t, row.projectName)
        }
        this.badges(t)
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
    }.width('100%').padding({ top: this.vm.width < 600 ? 14 : 11, bottom: this.vm.width < 600 ? 14 : 11,
      left: 13, right: 13 }).alignItems(VerticalAlign.Top)
      .backgroundColor(this.vm.chat && t.id === this.vm.threadId || this.selected.includes(t.id) ?
        $r('app.color.activeBg') : $r('app.color.glassStrong'))
      .borderWidth({ left: 0.65, right: 0.65, top: row.first ? 0.65 : 0, bottom: 0.65 })
      .borderColor(this.vm.chat && t.id === this.vm.threadId || this.selected.includes(t.id) ?
        $r('app.color.activeLine') : $r('app.color.line'))
      .borderRadius({ topLeft: row.first ? 19 : 0, topRight: row.first ? 19 : 0, bottomLeft: row.last ? 19 : 0, bottomRight: row.last ? 19 : 0 })
      .onClick(() => this.select(t))
      .accessibilityDescription(this.batch ? '选择会话' : '长按或右键打开会话操作')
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

  build() {
    Column({ space: 10 }) {
      this.listHeader()
      if (this.batch) {
        Row() {
          Chip({ label: '取消', action: () => { this.batch = false; this.selected = [] } })
          Blank()
          Chip({ label: '归档所选 (' + this.selected.length + ')', active: true, disabled: !this.selected.length || this.busy,
            action: () => this.batchArchive() })
        }.width('100%')
      }
      if (this.archive || this.filter > 0) {
        Chip({ label: (this.archive ? '已归档' : this.filter === 1 ? '运行中' : '等待操作') + '  ×', action: () => {
          this.filter = 0
          this.archive = false
        } })
      }
      if (this.renaming) {
        Row({ space: 4 }) {
          TextInput({ text: this.newTitle }).layoutWeight(1).onChange((s: string) => this.newTitle = s)
          Chip({ label: '保存', active: true, action: () => this.manage(this.renaming,'rename') })
          IconBtn({ icon: $r('sys.symbol.xmark'), label: '取消', action: () => this.renaming = '' })
        }
      }
      if ((this.vm.loading || this.vm.status === 'connecting') && !this.rows.length) {
        LoadingRows()
        Blank()
      } else if (!this.vm.shell.threads.length && this.vm.status !== 'online') {
        Column({ space: 12 }) {
          Text(this.vm.reason || '与电脑的连接已断开').fontSize(13).fontColor($r('app.color.muted')).textAlign(TextAlign.Center)
          Chip({ label: this.vm.status === 'expired' ? '主机管理' : '重试', action: () => {
            if (this.vm.status === 'expired') this.vm.overlay = 'hosts'
            else if (this.vm.current) this.vm.switchHost(this.vm.current)
          } })
        }.width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
      } else if (!this.rows.length) {
        Column({ space: 14 }) {
          Stack() {
            SymbolGlyph(this.query ? $r('sys.symbol.magnifyingglass') : $r('sys.symbol.message_on_message'))
              .fontSize(32).fontColor([$r('app.color.blue')])
          }.height(70).width(70).borderRadius(24).backgroundColor($r('app.color.tint'))
            .border({ width: 0.6, color: $r('app.color.blueLine') })
          Text(this.query || this.archive || this.filter ? '没有匹配的会话' : '还没有会话')
            .fontColor($r('app.color.text')).fontWeight(FontWeight.Medium).fontSize(17)
          if (!this.query && !this.archive && !this.filter) {
            Text('选择电脑上的项目，或直接提问').fontSize(13).fontColor($r('app.color.hint'))
            Chip({ label: '＋ 新建会话', heightValue: 40, active: true, action: () => this.vm.overlay = 'project' })
          } else {
            Chip({ label: '显示全部会话', action: () => { this.query = ''; this.archive = false; this.filter = 0 } })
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
                  SymbolGlyph(row.item.id === 'group-pinned' ? $r('sys.symbol.pin_fill') : $r('sys.symbol.folder'))
                    .fontSize(15).fontColor([row.item.id === 'group-pinned' ? $r('app.color.blue') : $r('app.color.muted')])
                  Text(row.item.title).fontColor($r('app.color.muted')).fontSize(13).fontWeight(FontWeight.Medium)
                    .layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text(row.item.count + ' 条').fontSize(12).fontColor($r('app.color.hint'))
                  SymbolGlyph(this.folded.includes(row.item.id) ? $r('sys.symbol.chevron_right') : $r('sys.symbol.chevron_down'))
                    .fontSize(12).fontColor([$r('app.color.hint')])
                }.width('100%').padding({ left: 4, right: 6, top: 14, bottom: 9 }).onClick(() => {
                  const id = row.item.id
                  this.folded = this.folded.includes(id) ? this.folded.filter(k => k !== id) : this.folded.concat(id)
                })
              }
            }
          }).key((row: RowItem) => row.key(this.useActivityTime)).virtualScroll({ reusable: false })
        }.width('100%').layoutWeight(1).scrollBar(BarState.Off)
      }
    }.width('100%').height('100%').padding({ left: this.vm.width < 600 ? 16 : 12, right: this.vm.width < 600 ? 16 : 12, top: 14 })
  }
}
