import { HostBadge } from '../components/HostBadge'
import { AgentIcon, Chip, GroupLabel, IconBtn, LoadingRows, ScrollTitlePage } from '../components/Shared'
import { Client } from '../model/Client'
import { AgentMark } from '../model/Types'
import { Transport } from '../protocol/Transport'
import { Quota, readQuota, watchLimitSources } from '../workspace/WorkspaceData'
import { readUsage, USAGE_FRESH_MS, UsageEntry, usageRange, UsageRange, UsageReport } from '../workspace/UsageData'
import { UsagePoint, UsageTrend } from './UsageTrend'

/** 一张卡片只显示一个实例或一个外部账号，保留各自的重置窗口。 */
interface LimitGroup {
  id: string
  name: string
  agent?: AgentMark
  items: Quota[]
  lowest: number
}

/** 用量中心共用一张趋势卡，实例限额和历史统计分别加载，任一来源失败仍可浏览另一项。 */
@ComponentV2
export struct Usage {
  @Param @Require vm: Client
  @Local private mode: number = 0
  @Local private duration: number = 7
  @Local private loading: boolean = false
  @Local private error: string = ''
  @Local private limitsLoading: boolean = false
  @Local private limitsError: string = ''
  @Local private limits: Quota[] = []
  @Local private extra: Quota[] = []
  @Local private report: UsageReport | undefined = undefined
  @Local private updatedAt: number = 0
  @Local private cached: boolean = false
  // 按实际可用宽度布局，折叠屏右栏可比手机更窄。
  @Local private columns: number = 1
  // 仅记录平板多列布局下各账号的内容高度，不包含卡片内边距。
  @Local private limitHeights: Map<string, number> = new Map()
  @Local private compact: boolean = false
  // 主机限额和历史统计有各自的请求序号，切换日期不会打断实例额度加载。
  private serial: number = 0
  private limitSerial: number = 0
  private timer: number = -1
  private stop?: () => void
  private scroller: Scroller = new Scroller()

  /** 进入页面并行读取当前主机的额度与汇总。 */
  aboutToAppear(): void {
    this.reload()
  }

  /** 离开时释放配置流。 */
  aboutToDisappear(): void {
    this.serial++
    this.limitSerial++
    clearTimeout(this.timer)
    this.stop?.()
    this.stop = undefined
  }

  /** 离线仍可读取当前主机的统计，但不允许发起请求。 */
  @Computed
  get transport(): Transport | null {
    return this.vm.status === 'online' ? this.vm.transport : null
  }

  /** 从后台恢复时重新确认日期及时区，同时处理原连接断开、切换账号和主机。 */
  @Monitor('vm.transport', 'vm.status', 'vm.current', 'vm.accountName', 'vm.foreground')
  private reload(): void {
    this.stop?.()
    this.stop = undefined
    this.limits = []
    this.extra = []
    this.limitHeights.clear()
    this.report = undefined
    this.loadLimits(false)
    this.load(false)
  }

  /** 仅首次进入和手动刷新时读取实例快照，外部限额继续由配置流推送。 */
  private async loadLimits(refresh: boolean): Promise<void> {
    const ticket = ++this.limitSerial
    const client = this.transport
    this.limitsError = ''
    this.limitsLoading = !!client && this.vm.foreground
    if (!client || !this.vm.foreground) return
    try {
      if (!this.stop) {
        this.stop = watchLimitSources(client, (items: Quota[]) => {
          if (this.vm.foreground && this.transport === client) this.extra = items
        })
      }
      const result = await readQuota(client, refresh)
      if (ticket === this.limitSerial) this.limits = result
    } catch {
      if (ticket === this.limitSerial) this.limitsError = '未能读取主机限额'
    } finally {
      if (ticket === this.limitSerial) this.limitsLoading = false
    }
  }

  /** 只在用量页可见时续期，跨本地午夜即切到新日期，避免用固定 24 小时推算。 */
  private schedule(): void {
    if (!this.vm.foreground || !this.vm.current || (!this.transport && !this.report)) return
    const now = new Date()
    const midnight = new Date(now.getFullYear(), now.getMonth(), now.getDate() + 1).getTime()
    const left = this.updatedAt + USAGE_FRESH_MS - now.getTime()
    const delay = Math.min(midnight - now.getTime(), left > 0 ? left : USAGE_FRESH_MS)
    this.timer = setTimeout(() => this.load(false), Math.max(50, delay))
  }

  /** 主机统计可能耗时，回读或刷新跨越午夜、切换时区时不能写回当前页面。 */
  private current(ticket: number, client: Transport | null, scope: string, range: UsageRange): boolean {
    if (ticket !== this.serial || !this.vm.foreground || client !== this.transport || scope !== this.vm.usageScope()) return false
    if (usageRange(this.duration).key === range.key) return true
    this.load(false)
    return false
  }

  /** 先同步显示内存，再按需读盘。有效期内复用同一份 Token 和费用，手动刷新总是回源。 */
  private async history(ticket: number, client: Transport | null, refresh: boolean): Promise<void> {
    const scope = this.vm.usageScope()
    const range = usageRange(this.duration)
    let saved = this.vm.cache.peekUsage(scope, range)
    this.report = saved?.report
    this.updatedAt = saved?.time ?? 0
    this.cached = !!saved
    if (!scope) return
    if (!saved) {
      saved = await this.vm.cache.loadUsage(scope, range)
      if (!this.current(ticket, client, scope, range)) return
      if (saved) {
        this.report = saved.report
        this.updatedAt = saved.time
        this.cached = true
      }
    }
    if (!client || (!refresh && saved && Date.now() - saved.time < USAGE_FRESH_MS)) return
    const report = await readUsage(client, range, refresh)
    if (!this.current(ticket, client, scope, range)) return
    // 尚未授权、来源失败或正在扫描不能让上次完整的统计退化成零或部分数据。
    if (saved && report.notice && (!report.models.length || !saved.report.notice)) {
      this.error = report.notice
      return
    }
    this.updatedAt = Date.now()
    this.vm.cache.saveUsage(scope, range, report, this.updatedAt)
    this.report = report
    this.cached = false
  }

  /** 每次刷新只覆盖当前主机当前视图，Token 和费用共用一次统计结果。 */
  private async load(refresh: boolean): Promise<void> {
    const ticket = ++this.serial
    clearTimeout(this.timer)
    this.error = ''
    const client = this.transport
    this.loading = this.vm.foreground
    if (!this.vm.foreground) return
    try {
      await this.history(ticket, client, refresh)
    } catch {
      if (ticket === this.serial) this.error = '未能读取用量统计'
    } finally {
      if (ticket === this.serial) {
        this.loading = false
        this.schedule()
      }
    }
  }

  /** 范围未变时，切换数值单位不再扫描主机。 */
  private choose(mode: number, duration: number): void {
    if (mode === this.mode && duration === this.duration) return
    const reload = this.duration !== duration
    this.mode = mode
    this.duration = duration
    if (reload) this.load(false)
    this.scroller.scrollEdge(Edge.Top)
  }

  /** 按实例标识聚合，账号同名时仍保持独立。未知额度不参与剩余值比较。 */
  @Computed
  get groups(): LimitGroup[] {
    const groups = new Map<string, LimitGroup>()
    for (const item of this.limits.concat(this.extra)) {
      const id = item.providerId ?? item.id
      const group = groups.get(id)
      if (group) {
        group.items.push(item)
        if (item.remaining >= 0 && (group.lowest < 0 || item.remaining < group.lowest)) group.lowest = item.remaining
      } else {
        groups.set(id, { id, name: item.name, agent: this.vm.shell.models.find(m => m.provider === id)?.agent,
          items: [item], lowest: item.remaining })
      }
    }
    return Array.from(groups.values())
  }

  /** 未授权和来源异常的提示行不计入限额窗口总数。 */
  @Computed
  get windowCount(): number {
    return this.limits.concat(this.extra).filter(item => item.remaining >= 0).length
  }

  /** 金额仅汇总已计价部分，小额费用不四舍五入成零。 */
  private dollars(cost: number): string {
    return cost > 0 && cost < 0.01 ? '< $0.01' : '$' + cost.toFixed(2)
  }

  /** 保留旧版缓存可读性。缺价且没有可确认的已计价记录时不展示零美元。 */
  @Computed
  get hasPrice(): boolean {
    const data = this.report
    return !!data && (!data.unpriced || data.cost > 0 || data.models.some(item => item.unpricedOnly === false))
  }

  /** 旧统计没有逐条缺价标识，有消耗但无金额且报告过缺价时不当作免费。 */
  private entryHasPrice(entry: UsageEntry): boolean {
    if (entry.unpricedOnly !== undefined) return !entry.unpricedOnly
    return entry.cost > 0 || !entry.tokens || !this.report?.unpriced
  }

  /** 每个时段和各模型的缺价状态单独处理。 */
  private entryValue(entry: UsageEntry): string {
    if (this.mode !== 2) return entry.tokens.toLocaleString()
    return this.entryHasPrice(entry) ? this.dollars(entry.cost) : '未计价'
  }

  /** 模型按所选指标降序，同值时维持主机统计顺序。 */
  @Computed
  get entries(): UsageEntry[] {
    const rows = this.report?.models.slice() ?? []
    if (this.mode === 2) rows.sort((a: UsageEntry, b: UsageEntry) => b.cost - a.cost)
    return rows
  }

  /** 默认用 Token 绘制趋势，费用视图仅显示已知金额，今天不伪造小时数据。 */
  @Computed
  get series(): UsagePoint[] {
    const report = this.report
    if (!report || (this.mode === 2 && !this.hasPrice)) return []
    const rows = this.duration === 1 ? report.hours : report.days
    if (!rows || rows.length < 2) return []
    return rows.map((entry: UsageEntry): UsagePoint => {
      const display = this.entryValue(entry)
      return { label: entry.label, value: this.mode === 2 ? entry.cost : entry.tokens,
        display: this.mode === 2 ? display : display + ' Token', available: this.mode !== 2 || this.entryHasPrice(entry) }
    })
  }

  /** 缓存和主机结果共用一处时间标记，刷新中或失败时仍能查看原数据。 */
  @Computed
  get reportTime(): string {
    const time = new Date(this.updatedAt).toLocaleTimeString()
    if (!this.transport) return '离线 · 缓存于 ' + time
    if (this.loading) return '正在更新 · 缓存于 ' + time
    return (this.cached ? '缓存于 ' : '更新于 ') + time
  }

  /** 宽屏根据实际右栏空间排成两列或三列，不跟随消息刷新测量。 */
  private resize(width: number): void {
    const columns = width >= 988 ? 3 : width >= 668 ? 2 : 1
    if (this.columns !== columns) this.columns = columns
    if (this.compact !== (width < 342)) this.compact = width < 342
  }

  /** 正文卡片只使用半透明底色与细边，不叠加系统材质或磨砂。 */
  @Styles
  private card() {
    .width('100%').padding(15).borderRadius(20).backgroundColor($r('app.color.panel'))
    .border({ width: 0.7, color: $r('app.color.line') })
  }

  /** 页面和时间范围使用同一种分段控件。 */
  @Builder
  private option(label: string, value: number, range: boolean) {
    Text(label).fontSize(13).fontWeight(FontWeight.Medium).height(31).layoutWeight(1)
      .maxLines(1).textAlign(TextAlign.Center).borderRadius(16)
      .fontColor((range ? this.duration : this.mode) !== value ? $r('app.color.muted') :
        range ? $r('app.color.segText') : $r('app.color.blue'))
      .backgroundColor(range && this.duration === value ? $r('app.color.segActive') : Color.Transparent)
      .border({ width: range ? 0 : 0.8, radius: 16,
        color: !range && this.mode === value ? $r('app.color.blueLine') : Color.Transparent })
      .accessibilitySelected((range ? this.duration : this.mode) === value)
      .onClick(() => this.choose(range ? this.mode : value, range ? value : this.duration))
  }

  /** 顶部切换明细类型，历史汇总在三个视图中始终可见。 */
  @Builder
  private modes() {
    Row({ space: 2 }) {
      this.option('限额', 0, false)
      this.option('Token', 1, false)
      this.option('费用', 2, false)
    }.padding(3).width(this.compact ? '100%' : this.columns > 1 ? 230 : 166)
      .backgroundColor(Color.Transparent).border({ width: 0.8, radius: 19, color: $r('app.color.glassRim') })
  }

  /** 主机名称与刷新按钮固定在顶部，极窄的右栏将切换控件移到第二行。 */
  @Builder
  private header() {
    Column({ space: 10 }) {
      Row({ space: 9 }) {
        Column({ space: 3 }) {
          Text(this.columns > 1 ? '用量与限额' : '用量').fontSize(23).fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text'))
          if (this.vm.ui.members.length > 1) {
            HostBadge({ client: this.vm })
          } else {
            Text(this.vm.current?.label ?? '').fontSize(12).fontColor($r('app.color.hint'))
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        if (!this.compact) {
          this.modes()
        }
        IconBtn({ icon: $r('sys.symbol.arrow_clockwise'), label: '刷新用量', diameter: 36, listTitle: true, action: () => {
          this.loadLimits(true)
          this.load(true)
        } }).enabled(!this.loading && !this.limitsLoading && !!this.transport)
      }.width('100%')
      if (this.compact) {
        this.modes()
      }
    }.width('100%').constraintSize({ maxWidth: 1280 }).backgroundColor(Color.Transparent)
      .padding({ top: this.columns > 1 ? 20 : 12 })
  }

  /** 仅在有效窗口上展示阈值颜色，未授权时不画进度。 */
  private remainingColor(value: number): Resource {
    return value <= 0 ? $r('app.color.red') : value < 25 ? $r('app.color.orange') :
      value < 50 ? $r('app.color.blue') : $r('app.color.green')
  }

  /** 所有行按当前最高的账号对齐，移除账号后不再沿用它的高度。 */
  @Computed
  get limitHeight(): number {
    let height = 0
    for (const group of this.groups) {
      height = Math.max(height, this.limitHeights.get(group.id) ?? 0)
    }
    return height
  }

  /** 实例名旁的标记按最低窗口提示，避免将多个周期相加。 */
  @Builder
  private limitRows(group: LimitGroup) {
    Row({ space: 8 }) {
      Stack() {
        if (group.agent) {
          AgentIcon({ mark: group.agent })
        } else {
          SymbolGlyph($r('sys.symbol.histogram')).fontSize(16).fontColor([$r('app.color.violet')])
        }
      }.height(28).constraintSize({ minWidth: 28, maxWidth: 72 }).padding({ left: 6, right: 6 })
        .backgroundColor($r('app.color.tile')).borderRadius(10)
      Text(group.name).fontSize(15).fontWeight(FontWeight.Bold).fontColor($r('app.color.text'))
        .layoutWeight(1).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
      if (group.lowest >= 0) {
        Text(group.lowest === 0 ? '已用完' : group.lowest < 25 ? '偏低' : group.lowest < 50 ? '可用' : '充足')
          .fontSize(11).fontWeight(FontWeight.Medium).fontColor(this.remainingColor(group.lowest))
          .backgroundColor(group.lowest === 0 ? $r('app.color.dangerBg') : group.lowest < 25 ? $r('app.color.warning') :
            group.lowest < 50 ? $r('app.color.tint') : $r('app.color.success'))
          .padding({ left: 8, right: 8, top: 3, bottom: 3 }).borderRadius(12)
      }
    }.width('100%')
    ForEach(group.items, (item: Quota) => {
      Column({ space: 6 }) {
        Row({ space: 8 }) {
          Text(item.label).fontSize(13).fontColor($r('app.color.muted')).layoutWeight(1)
          if (item.remaining >= 0) {
            Text('剩余 ' + item.remaining + '%').fontSize(13).fontWeight(FontWeight.Medium)
              .fontColor(this.remainingColor(item.remaining))
          }
        }.width('100%')
        if (item.remaining >= 0) {
          Progress({ value: item.remaining, total: 100, type: ProgressType.Linear }).width('100%')
            .color(this.remainingColor(item.remaining)).backgroundColor($r('app.color.line')).style({ strokeWidth: 6 })
        }
        if (item.reset) {
          Text(item.reset).fontSize(11).fontColor($r('app.color.hint')).width('100%')
        }
      }.width('100%')
    }, (item: Quota) => item.id)
  }

  /** 平板只拉伸外层，内层始终按实际内容测量，窗口减少时卡片也能缩短。 */
  @Builder
  private limitCard(group: LimitGroup) {
    Column({ space: 12 }) {
      if (this.columns > 1) {
        Stack({ alignContent: Alignment.TopStart }) {
          Column({ space: 12 }) {
            this.limitRows(group)
          }.width('100%').onSizeChange((_old: SizeOptions, size: SizeOptions) => {
            const height = Number(size.height)
            if (height > 0 && this.limitHeights.get(group.id) !== height) {
              this.limitHeights.set(group.id, height)
            }
          })
        }.width('100%').constraintSize({ minHeight: this.limitHeight })
      } else {
        this.limitRows(group)
      }
    }.card()
  }

  /** 实例快照与外部来源独立处理，部分窗口暂时不可用时保留其余卡片。 */
  @Builder
  private cards() {
    GroupLabel({ title: '剩余额度', note: this.windowCount ? this.windowCount + ' 个限额窗口' : '按账号与重置周期' })
    if (this.limitsError) {
      this.note(this.limitsError, true)
    }
    if (this.groups.length) {
      GridRow({ columns: this.columns, gutter: 12 }) {
        ForEach(this.groups, (group: LimitGroup) => {
          GridCol() { this.limitCard(group) }
        }, (group: LimitGroup) => JSON.stringify(group))
      }.width('100%')
    } else if (this.limitsLoading) {
      LoadingRows()
    } else if (!this.limitsError) {
      this.note(this.transport ? '当前主机暂无限额数据' : '重新连接后可查看实时限额', false)
    }
  }

  /** 汇总卡的时间范围可在首次加载及刷新期间直接切换。 */
  @Builder
  private ranges() {
    Row({ space: 2 }) {
      this.option('今天', 1, true)
      this.option('近 7 天', 7, true)
      this.option('近 30 天', 30, true)
    }.padding(3).width(this.compact ? '100%' : this.columns > 1 ? 252 : 206)
      .borderRadius(19).backgroundColor($r('app.color.seg'))
  }

  /** 真实数值较长时只缩小字号，完整保留 Token 整数和美元单位。 */
  @Builder
  private metric(title: string, value: string, accent: boolean) {
    Column({ space: 4 }) {
      Text(title).fontSize(12).fontColor($r('app.color.muted')).maxLines(1)
      Text(value).fontSize(this.columns > 1 ? 31 : 24).fontWeight(FontWeight.Bold)
        .fontColor(accent ? $r('app.color.blue') : $r('app.color.text'))
        .width('100%').maxLines(1).minFontSize(12).maxFontSize(this.columns > 1 ? 31 : 24)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }.alignItems(HorizontalAlign.Start).layoutWeight(1)
  }

  /** 限额视图也呈现消费总额。趋势只在有可绘制的真实时间段时显示。 */
  @Builder
  private summary() {
    Column({ space: 11 }) {
      Row({ space: 8 }) {
        if (!this.compact) {
          Text(this.mode === 2 ? '费用趋势' : 'Token 趋势').fontSize(14).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text')).layoutWeight(1).maxLines(1).minFontSize(11).maxFontSize(14)
        }
        this.ranges()
      }.width('100%')
      if (this.report && this.report.models.length) {
        Row({ space: 12 }) {
          this.metric('Token 总量', this.report.total.toLocaleString(), false)
          this.metric('预估费用 · USD', this.hasPrice ? this.dollars(this.report.cost) : '暂无报价', true)
        }.width('100%')
        if (this.series.length) {
          UsageTrend({ points: this.series })
        }
        if (this.report.unpriced) {
          Text('部分记录缺少价格，预估费用仅汇总已计价记录。').fontSize(12).fontColor($r('app.color.orange'))
        }
      } else if (this.loading) {
        Column({ space: 14 }) {
          Row().height(12).width('75%').backgroundColor($r('app.color.line')).borderRadius(6)
          Row().height(24).width('90%').backgroundColor($r('app.color.line')).borderRadius(8)
          Row().height(72).width('100%').backgroundColor($r('app.color.tile')).borderRadius(12)
        }.width('100%').alignItems(HorizontalAlign.Start)
      } else if (!this.error && !this.report?.notice) {
        Text(this.transport ? '所选时间内暂无用量记录' : '连接主机后即可查看用量')
          .fontSize(13).fontColor($r('app.color.muted')).padding({ top: 10, bottom: 10 })
      }
      if (this.error || this.report?.notice) {
        Text(this.error || this.report?.notice || '').fontSize(13).fontColor($r('app.color.orange'))
      }
      if (this.report && (this.report.models.length || !this.report.notice)) {
        Text(this.reportTime).fontSize(11).fontColor($r('app.color.hint')).width('100%').textAlign(TextAlign.End)
      }
      if (this.error && this.transport) {
        Chip({ label: '重试', action: () => this.load(true) })
      }
    }.width('100%').padding(this.columns > 1 ? 20 : 14).borderRadius(22)
      .backgroundColor($r('app.color.glassStrong')).alignItems(HorizontalAlign.Start)
      .border({ width: 0.7, color: $r('app.color.line') })
  }

  /** 模型名可以换行，数值单独留出空间。 */
  @Builder
  private stat(title: string, value: string) {
    Row({ space: 8 }) {
      Text(title).fontSize(14).fontColor($r('app.color.muted')).layoutWeight(1)
        .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(value).fontSize(14).fontWeight(FontWeight.Medium).fontColor($r('app.color.text'))
    }.width('100%').constraintSize({ minHeight: 28 })
  }

  /** 细分数据不计入总计，宽屏上与模型明细并排展示。 */
  @Builder
  private breakdown() {
    GridRow({ columns: this.columns, gutter: 12 }) {
      if (this.mode === 1 && this.report) {
        GridCol() {
          Column({ space: 9 }) {
            GroupLabel({ title: 'Token 构成' })
            Column({ space: 8 }) {
              this.stat('输入', this.report.input.toLocaleString())
              this.stat('其中缓存读取', this.report.cached.toLocaleString())
              Divider().color($r('app.color.line'))
              this.stat('输出', this.report.output.toLocaleString())
              this.stat('其中推理', this.report.reasoning.toLocaleString())
            }.card()
          }.width('100%')
        }
      }
      GridCol({ span: this.mode === 1 && this.columns > 1 ? this.columns - 1 : this.columns }) {
        Column({ space: 9 }) {
          GroupLabel({ title: '按模型统计', note: this.mode === 1 ? 'Token' : 'USD' })
          Column({ space: 10 }) {
            ForEach(this.entries, (entry: UsageEntry) => {
              this.stat(entry.label, this.entryValue(entry))
            }, (entry: UsageEntry) => entry.label + '/' + this.mode + '/' + this.entryValue(entry))
          }.card()
        }.width('100%')
      }
    }.width('100%')
  }

  /** 实例限额读取失败时可单独重试，不影响当前统计。 */
  @Builder
  private note(label: string, retry: boolean) {
    Row({ space: 12 }) {
      Text(label).fontSize(14).fontColor($r('app.color.muted')).layoutWeight(1)
      if (retry) {
        Chip({ label: '重试', action: () => this.loadLimits(true) })
      }
    }.card()
  }

  /** 三种明细共用一张汇总卡，切换时仍由原滚动控制器回顶。 */
  @Builder
  private reportBody() {
    Column({ space: 12 }) {
      this.summary()
      if (this.mode === 0) {
        this.cards()
      } else if (this.report?.models.length) {
        this.breakdown()
      }
    }.width('100%').constraintSize({ maxWidth: 1280 }).padding({ bottom: this.vm.width < 600 ? 96 : 24 })
  }

  /** 使用实际内容区宽度决定卡片列数。 */
  build() {
    ScrollTitlePage({ scroller: this.scroller, header: (): void => this.header(), content: (): void => this.reportBody() })
      .width('100%').height('100%')
      .padding({ left: this.columns > 1 ? 24 : 14, right: this.columns > 1 ? 24 : 14 })
      .onSizeChange((_old: SizeOptions, size: SizeOptions) => this.resize(Number(size.width)))
  }
}
