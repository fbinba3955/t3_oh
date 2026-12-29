import { AgentIcon, Chip, GroupLabel, IconBtn, LoadingRows } from '../components/Shared'
import { AgentMark, ModelChoice } from '../model/Types'
import { Transport } from '../protocol/Transport'
import { Quota, readQuota, watchLimitSources } from '../workspace/WorkspaceData'
import { readUsage, UsageEntry, UsageReport } from '../workspace/UsageData'

/** 一张卡片只显示一个实例或一个外部账号，保留各自的重置窗口。 */
interface LimitGroup {
  id: string
  name: string
  agent?: AgentMark
  items: Quota[]
}

/** 当前主机的订阅限额与历史消耗。只有打开 Token 或费用时才请求历史统计。 */
@ComponentV2
export struct Usage {
  @Param transport: Transport | null = null
  @Param host: string = ''
  @Param models: ModelChoice[] = []
  @Local private mode: number = 0
  @Local private duration: number = 7
  @Local private loading: boolean = false
  @Local private error: string = ''
  @Local private limits: Quota[] = []
  @Local private extra: Quota[] = []
  @Local private report: UsageReport | undefined = undefined
  @Local private wide: boolean = false
  // 切换主机、日期或限额页时丢弃旧请求，离开页面后不保留外部来源订阅。
  private serial: number = 0
  private stop?: () => void
  private scroller: Scroller = new Scroller()

  /** 进入页面只读取当前标签的数据。 */
  aboutToAppear(): void {
    this.reload()
  }

  /** 离开时释放配置流。 */
  aboutToDisappear(): void {
    this.serial++
    this.stop?.()
  }

  /** 重连时重新读取，避免短暂展示上一台主机的结果。 */
  @Monitor('transport')
  private reload(): void {
    this.limits = []
    this.extra = []
    this.report = undefined
    this.load(false)
  }

  /** 每次刷新只覆盖当前主机当前视图，Token 和费用共用一次统计结果。 */
  private async load(refresh: boolean): Promise<void> {
    const ticket = ++this.serial
    this.stop?.()
    this.stop = undefined
    this.error = ''
    const client = this.transport
    this.loading = !!client
    if (!client) return
    try {
      if (this.mode === 0) {
        this.stop = watchLimitSources(client, (items: Quota[]) => {
          if (ticket === this.serial) this.extra = items
        })
        const result = await readQuota(client, refresh)
        if (ticket === this.serial) this.limits = result
      } else {
        const result = await readUsage(client, this.duration, refresh)
        if (ticket === this.serial) this.report = result
      }
    } catch {
      if (ticket === this.serial) this.error = this.mode === 0 ? '未能读取主机限额' : '未能读取用量统计'
    } finally {
      if (ticket === this.serial) this.loading = false
    }
  }

  /** 范围未变时，切换数值单位不再扫描主机。 */
  private choose(mode: number, duration: number): void {
    if (mode === this.mode && duration === this.duration) return
    const reload = mode === 0 || this.mode === 0 || this.duration !== duration
    this.mode = mode
    this.duration = duration
    if (reload) this.load(false)
    this.scroller.scrollEdge(Edge.Top)
  }

  /** 按实例标识聚合，账号同名时仍保持独立。 */
  @Computed
  get groups(): LimitGroup[] {
    const groups = new Map<string, LimitGroup>()
    for (const item of this.limits.concat(this.extra)) {
      const id = item.providerId ?? item.id
      const group = groups.get(id)
      if (group) group.items.push(item)
      else groups.set(id, { id, name: item.name, agent: this.models.find(m => m.provider === id)?.agent, items: [item] })
    }
    return Array.from(groups.values())
  }

  /** 金额只显示主机计价部分，Token 保留整数。 */
  private value(tokens: number, cost: number): string {
    if (this.mode !== 2) return tokens.toLocaleString()
    return cost > 0 && cost < 0.01 ? '< $0.01' : '$' + cost.toFixed(2)
  }

  /** 模型按所选指标降序，同值时维持主机统计顺序。 */
  @Computed
  get entries(): UsageEntry[] {
    const rows = this.report?.models.slice() ?? []
    if (this.mode === 2) rows.sort((a: UsageEntry, b: UsageEntry) => b.cost - a.cost)
    return rows
  }

  /** 图表按当前时间段的最大值缩放，空日保持空白。 */
  @Computed
  get peak(): number {
    return this.report?.days.reduce((max: number, e: UsageEntry) =>
      Math.max(max, this.mode === 2 ? e.cost : e.tokens), 0) ?? 0
  }

  /** 页面和时间范围使用同一种分段控件。 */
  @Builder
  private option(label: string, value: number, range: boolean) {
    Text(label).fontSize(13).fontWeight(FontWeight.Medium).height(34).layoutWeight(1)
      .textAlign(TextAlign.Center).borderRadius(17)
      .fontColor((range ? this.duration : this.mode) === value ? $r('app.color.segText') : $r('app.color.muted'))
      .backgroundColor((range ? this.duration : this.mode) === value ? $r('app.color.segActive') : Color.Transparent)
      .accessibilitySelected((range ? this.duration : this.mode) === value)
      .onClick(() => this.choose(range ? this.mode : value, range ? value : this.duration))
  }

  /** 标题固定在内容上方，主机名过长时不挤压刷新按钮。 */
  @Builder
  private header() {
    Row({ space: 12 }) {
      Text('用量').fontSize(24).fontWeight(FontWeight.Bold).fontColor($r('app.color.text'))
      Text(this.host).fontSize(13).fontColor($r('app.color.hint')).layoutWeight(1)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).textAlign(TextAlign.End)
      IconBtn({ icon: $r('sys.symbol.arrow_clockwise'), label: '刷新用量', diameter: 36,
        action: () => { if (!this.loading) this.load(true) } }).enabled(!this.loading && !!this.transport)
    }.width('100%').constraintSize({ maxWidth: 900 })
    Row({ space: 3 }) {
      this.option('限额', 0, false)
      this.option('Token', 1, false)
      this.option('费用', 2, false)
    }.padding(3).width('100%').constraintSize({ maxWidth: 900 }).borderRadius(22).backgroundColor($r('app.color.seg'))
  }

  /** 重置时间紧随对应窗口，未授权时保留说明，不绘制零值进度。 */
  @Builder
  private limitCard(group: LimitGroup) {
    Column({ space: 14 }) {
      Row({ space: 10 }) {
        Stack() {
          if (group.agent) {
            AgentIcon({ mark: group.agent })
          } else {
            SymbolGlyph($r('sys.symbol.histogram')).fontSize(18).fontColor([$r('app.color.violet')])
          }
        }.height(32).constraintSize({ minWidth: 32 }).padding({ left: 7, right: 7 })
          .backgroundColor($r('app.color.tile')).borderRadius(11)
        Text(group.name).fontSize(16).fontWeight(FontWeight.Bold).fontColor($r('app.color.text'))
          .layoutWeight(1).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
      }.width('100%')
      ForEach(group.items, (item: Quota) => {
        Column({ space: 7 }) {
          Row({ space: 10 }) {
            Text(item.label).fontSize(14).fontColor($r('app.color.muted')).layoutWeight(1)
            if (item.remaining >= 0) {
              Text(item.remaining + '%').fontSize(16).fontWeight(FontWeight.Bold)
                .fontColor(item.remaining < 25 ? $r('app.color.orange') : $r('app.color.green'))
            }
          }.width('100%')
          if (item.remaining >= 0) {
            Progress({ value: item.remaining, total: 100, type: ProgressType.Linear }).width('100%')
              .color(item.remaining < 25 ? $r('app.color.orange') : $r('app.color.green'))
              .backgroundColor($r('app.color.line')).style({ strokeWidth: 6 })
          }
          if (item.reset) {
            Text(item.reset).fontSize(12).fontColor($r('app.color.hint')).width('100%')
          }
        }.width('100%')
      }, (item: Quota) => item.id)
    }.width('100%').padding(16).borderRadius(20).backgroundColor($r('app.color.glassStrong'))
      .border({ width: 0.6, color: $r('app.color.line') })
  }

  /** 小屏单列，平板在有足够可用宽度时再并排。 */
  @Builder
  private cards() {
    GroupLabel({ title: '剩余额度', note: '按账号与重置周期' })
    GridRow({ columns: this.wide ? 2 : 1, gutter: 12 }) {
      ForEach(this.groups, (group: LimitGroup) => {
        GridCol() { this.limitCard(group) }
      }, (group: LimitGroup) => JSON.stringify(group))
    }.width('100%')
  }

  /** 每日趋势保留没有记录的日期，读屏时提供完整数值。 */
  @Builder
  private trend(data: UsageReport) {
    Row({ space: this.duration === 7 ? 9 : 3 }) {
      ForEach(data.days, (entry: UsageEntry) => {
        Column() {
          Row().width('100%').constraintSize({ maxWidth: 44 })
            .height(100 * (this.mode === 2 ? entry.cost : entry.tokens) / this.peak)
            .borderRadius(5).backgroundColor(this.mode === 2 ? $r('app.color.violet') : $r('app.color.blue'))
        }.height(100).layoutWeight(1).justifyContent(FlexAlign.End)
          .accessibilityText(entry.label + ' ' + this.value(entry.tokens,entry.cost))
      }, (entry: UsageEntry) => entry.label + this.mode + entry.tokens + '/' + entry.cost)
    }.width('100%').margin({ top: 6 })
    Row() {
      Text(data.days[0].label).fontSize(12).fontColor($r('app.color.hint'))
      Blank()
      Text(data.days[data.days.length - 1].label).fontSize(12).fontColor($r('app.color.hint'))
    }.width('100%')
  }

  /** 明细行右侧留足数值空间，模型名可换行。 */
  @Builder
  private stat(title: string, value: string) {
    Row({ space: 8 }) {
      Text(title).fontSize(14).fontColor($r('app.color.muted')).layoutWeight(1)
        .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(value).fontSize(14).fontWeight(FontWeight.Medium).fontColor($r('app.color.text'))
    }.width('100%').constraintSize({ minHeight: 28 })
  }

  /** 消耗总数不重复累加缓存与推理，费用以主机返回的美元值展示。 */
  @Builder
  private summary(data: UsageReport) {
    Column({ space: 8 }) {
      Text(this.mode === 1 ? '处理的 Token' : '预估费用 · USD').fontSize(14).fontColor($r('app.color.muted'))
      Text(this.value(data.total, data.cost)).fontSize(32).fontWeight(FontWeight.Bold).fontColor($r('app.color.text'))
        .maxLines(1).minFontSize(20).maxFontSize(32)
      if (this.duration > 1 && this.peak > 0 && data.days.length) {
        this.trend(data)
      }
      if (this.mode === 1) {
        Divider().color($r('app.color.line')).margin({ top: 6, bottom: 4 })
        this.stat('输入', data.input.toLocaleString())
        this.stat('其中缓存读取', data.cached.toLocaleString())
        this.stat('输出', data.output.toLocaleString())
        this.stat('其中推理', data.reasoning.toLocaleString())
      } else if (data.unpriced) {
        Text('部分记录缺少价格，仅汇总已计价的记录。').fontSize(13).fontColor($r('app.color.orange'))
      }
    }.width('100%').padding(18).borderRadius(20).backgroundColor($r('app.color.glassStrong'))
      .alignItems(HorizontalAlign.Start).border({ width: 0.6, color: $r('app.color.line') })
    GroupLabel({ title: '按模型统计', note: this.mode === 1 ? 'Token' : 'USD' })
    Column({ space: 10 }) {
      ForEach(this.entries, (entry: UsageEntry) => {
        this.stat(entry.label, this.value(entry.tokens, entry.cost))
      }, (entry: UsageEntry) => entry.label + '/' + this.mode + '/' + this.value(entry.tokens, entry.cost))
    }.width('100%').padding(16).borderRadius(20).backgroundColor($r('app.color.glassStrong'))
      .border({ width: 0.6, color: $r('app.color.line') })
  }

  /** 断线、空数据和读取失败分别反馈，避免把未知值显示成零。 */
  @Builder
  private note(label: string, retry: boolean) {
    Row({ space: 12 }) {
      Text(label).fontSize(14).fontColor($r('app.color.muted')).layoutWeight(1)
      if (retry) {
        Chip({ label: '重试', action: () => this.load(true) })
      }
    }.width('100%').padding(17).borderRadius(18).backgroundColor($r('app.color.panel'))
  }

  /** 时间范围在加载时仍可操作。 */
  build() {
    Column({ space: 14 }) {
      this.header()
      Scroll(this.scroller) {
        Column({ space: 12 }) {
          if (this.mode !== 0) {
            Row({ space: 3 }) {
              this.option('今天', 1, true)
              this.option('近 7 天', 7, true)
              this.option('近 30 天', 30, true)
            }.width('100%').constraintSize({ maxWidth: 380 }).padding(3).borderRadius(22).backgroundColor($r('app.color.seg'))
          }
          if (!this.transport) {
            this.note('连接主机后即可查看用量', false)
          } else if (this.loading) {
            LoadingRows()
          } else if (this.error) {
            this.note(this.error, true)
          } else if (this.mode === 0) {
            if (this.groups.length) {
              this.cards()
            } else {
              this.note('当前主机暂无限额数据', false)
            }
          } else if (this.report) {
            if (this.report.notice) {
              this.note(this.report.notice, false)
            }
            if (this.report.models.length) {
              this.summary(this.report)
            } else if (!this.report.notice) {
              this.note('所选时间内暂无用量记录', false)
            }
          }
        }.width('100%').padding({ bottom: 24 })
      }.width('100%').constraintSize({ maxWidth: 900 }).layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Off)
    }.width('100%').height('100%')
      .padding({ left: this.wide ? 24 : 16, right: this.wide ? 24 : 16, top: this.wide ? 20 : 14 })
      .onAreaChange((_old: Area, area: Area) => { this.wide = Number(area.width) >= 668 })
  }
}
