import { ColorMetrics } from '@kit.ArkUI'

/** 一项对应一个真实时间段，缺价时保留标签和空位。 */
export interface UsagePoint {
  label: string
  value: number
  display: string
  available: boolean
}

/** 轻量折线面积图。只收到当前指标的快照，不监听主机限额流或会话消息。 */
@ComponentV2
export struct UsageTrend {
  @Param @Require points: UsagePoint[]
  @Local private selected: number = -1
  private context: CanvasRenderingContext2D = new CanvasRenderingContext2D(new RenderingContextSettings(true))
  private ready: boolean = false

  /** 默认突出峰值，可轻点折线查看单个时间段的精确数值。 */
  @Computed
  get peakIndex(): number {
    let index = -1
    for (let i = 0; i < this.points.length; i++) {
      if (this.points[i].available && (index < 0 || this.points[i].value > this.points[index].value)) index = i
    }
    return index
  }

  /** 键盘、读屏和触屏共用同一份可读数值。 */
  @Computed
  get pointLabel(): string {
    const item = this.points[this.selected >= 0 ? this.selected : this.peakIndex]
    return item ? (this.selected < 0 ? '峰值  ' : '') + item.label + '  ·  ' + item.display : ''
  }

  /** 切时间范围或指标后取消上次定位，避免索引串位。 */
  @Monitor('points')
  private updateSeries(): void {
    this.selected = -1
    this.draw()
  }

  /** 直线连接相邻时段，缺失价格处断开，渐变区域始终从真实零点开始。 */
  private draw(): void {
    if (!this.ready) return
    const ctx = this.context
    const width = ctx.width
    const height = ctx.height
    ctx.clearRect(0, 0, width, height)
    if (width <= 16 || height <= 16 || this.points.length < 2 || this.peakIndex < 0) return
    const peak = this.points[this.peakIndex].value
    const bottom = height - 7
    const step = (width - 14) / (this.points.length - 1)
    const color = ColorMetrics.resourceColor($r('app.color.blue')).color
    const fill = ctx.createLinearGradient(0, 0, 0, bottom)
    fill.addColorStop(0, 'rgba(56,189,248,0.34)')
    fill.addColorStop(1, 'rgba(10,89,247,0.01)')
    ctx.save()
    ctx.lineJoin = 'round'
    ctx.lineCap = 'round'
    ctx.lineWidth = 2.2
    ctx.strokeStyle = color
    ctx.shadowColor = 'rgba(56,155,255,0.42)'
    let first = -1
    for (let i = 0; i < this.points.length; i++) {
      const point = this.points[i]
      if (!point.available) continue
      const x = 7 + i * step
      const y = bottom - (peak > 0 ? point.value / peak : 0) * (bottom - 8)
      if (first < 0) {
        first = i
        ctx.beginPath()
        ctx.moveTo(x, y)
      } else {
        ctx.lineTo(x, y)
      }
      if (this.points[i + 1]?.available) continue
      if (first === i) {
        // 两侧均缺价的孤立点不能与其他时段连线。
        ctx.fillStyle = color
        ctx.beginPath()
        ctx.arc(x, y, 2.5, 0, Math.PI * 2)
        ctx.fill()
      } else {
        ctx.shadowBlur = 5
        ctx.stroke()
        ctx.shadowBlur = 0
        ctx.lineTo(x, bottom)
        ctx.lineTo(7 + first * step, bottom)
        ctx.closePath()
        ctx.fillStyle = fill
        ctx.fill()
      }
      first = -1
    }
    const index = this.selected >= 0 ? this.selected : this.peakIndex
    const focus = this.points[index]
    if (focus?.available) {
      const x = 7 + index * step
      const y = bottom - (peak > 0 ? focus.value / peak : 0) * (bottom - 8)
      ctx.fillStyle = color
      ctx.beginPath()
      ctx.arc(x, y, 3.7, 0, Math.PI * 2)
      ctx.fill()
      ctx.strokeStyle = ColorMetrics.resourceColor($r('app.color.panel')).color
      ctx.lineWidth = 1.5
      ctx.stroke()
    }
    ctx.restore()
  }

  /** 使用画布本地坐标取最近的时间点，点击同一处恢复默认峰值。 */
  private inspect(x: number): void {
    if (!this.ready || this.context.width <= 16) return
    const last = this.points.length - 1
    const index = Math.max(0, Math.min(last, Math.round((x - 7) * last / (this.context.width - 14))))
    this.selected = this.selected === index ? -1 : index
    this.draw()
  }

  /** 画布重新布局时按真实可用宽度重绘。 */
  build() {
    Column({ space: 3 }) {
      Text(this.pointLabel).width('100%').textAlign(TextAlign.End).fontSize(11).fontColor($r('app.color.muted'))
      Canvas(this.context).width('100%').height(86)
        .onReady(() => {
          this.ready = true
          this.draw()
        })
        .onClick((event: ClickEvent) => this.inspect(event.x))
        .accessibilityText(this.points.map((p: UsagePoint) => p.label + ' ' + p.display).join('，'))
      Row() {
        Text(this.points[0]?.label ?? '').fontSize(11).fontColor($r('app.color.hint'))
        Blank()
        Text(this.points[this.points.length - 1]?.label ?? '').fontSize(11).fontColor($r('app.color.hint'))
      }.width('100%')
    }.width('100%')
  }
}
