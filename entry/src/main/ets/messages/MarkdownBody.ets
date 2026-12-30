import { taskpool } from '@kit.ArkTS'
import { MarkdownBlock, TextPart, pendingText } from './Markdown'
import { parseMessage } from './MarkdownTask'
import { CodeBox } from './MessageText'

/** Markdown 只生成原生组件，不执行内嵌网页、脚本或命令。 */
@ComponentV2
export struct MarkdownBody {
  @Param @Require messageId: string
  @Param @Require source: string
  @Param streaming: boolean = false
  @Param fontSizeValue: number = 16
  @Event onFile: (path: string, line: number) => void = () => {}
  @Event onThreadLink: (id: string, environmentId: string) => void = () => {}
  @Local private blocks: MarkdownBlock[] = []
  // 流式正文末尾的地址尚可能继续追加，只有排版跟上且生成结束后才允许点击。
  @Local private renderedLength: number = 0
  // 每个消息至多一个后台解析任务，解析期间收到的多帧合并到下一次。
  private parsing: boolean = false
  private visible: boolean = false
  private lastId: string = ''

  /** 首次渲染先展示可选原文，后台结果到达后才替换为富文本。 */
  aboutToAppear(): void {
    this.visible = true
    this.updateContent()
  }

  /** 已回收的消息不再接收任务回调。 */
  aboutToDisappear(): void {
    this.visible = false
  }

  /** 换消息时清理旧结果，同一消息的流式更新沿用已有排版。 */
  @Monitor('source', 'messageId')
  private updateContent(): void {
    if (this.lastId !== this.messageId) {
      this.lastId = this.messageId
      this.blocks = []
    }
    if (this.visible && !this.parsing) this.renderSnapshot()
  }

  /** 允许追加中的中间帧先显示，避免生成速度高于解析速度时始终空白。 */
  private async renderSnapshot(): Promise<void> {
    const id = this.messageId
    const snapshot = this.source
    this.parsing = true
    try {
      const blocks = await taskpool.execute(parseMessage, snapshot) as MarkdownBlock[]
      if (this.visible && id === this.messageId && this.source.startsWith(snapshot)) {
        this.renderedLength = snapshot.length
        this.blocks = blocks
      }
    } catch {
      // 后台任务不可用时保留完整原文及选择复制功能。
      if (this.visible && id === this.messageId) this.blocks = []
    } finally {
      this.parsing = false
      if (this.visible && (id !== this.messageId || snapshot !== this.source)) this.renderSnapshot()
    }
  }

  /** 统一表格、正文和标题的字号缩放。 */
  private textSize(kind: string, level: number): number {
    if (kind === 'heading') return this.fontSizeValue + Math.max(1, 9 - level * 2)
    return kind === 'cell' || kind === 'header' ? this.fontSizeValue - 1 : this.fontSizeValue
  }

  /** 每个段落使用一个可选文本，保留跨样式选区与文件跳转。 */
  @Builder
  private richText(parts: TextPart[], kind: string, level: number) {
    Text() {
      ForEach(parts, (part: TextPart) => {
        if (part.bareThread && (this.streaming || this.renderedLength !== this.source.length)) {
          Span(part.text)
        } else if (part.kind === 'thread') {
          Span(part.text).fontColor($r('app.color.blue')).fontWeight(FontWeight.Medium)
            .textBackgroundStyle({ color: $r('app.color.tint'), radius: 5 })
            .accessibilityText('打开会话 ' + part.text)
            .onClick(() => {
              if (part.threadId && part.environmentId) this.onThreadLink(part.threadId, part.environmentId)
            })
        } else if (part.kind === 'file') {
          Span(part.text).fontColor($r('app.color.blue')).fontFamily('monospace')
            .fontSize(this.textSize(kind, level) - 1).fontWeight(FontWeight.Medium)
            .textBackgroundStyle({ color: $r('app.color.tint'), radius: 5 })
            .accessibilityText('打开文件 ' + part.text)
            .onClick(() => this.onFile(part.path || '', part.line || 1))
        } else if (part.kind === 'inline') {
          Span(part.text).fontFamily('monospace').fontSize(this.textSize(kind, level) - 1)
            .textBackgroundStyle({ color: $r('app.color.code'), radius: 4 })
        } else if (part.kind === 'bold') {
          Span(part.text).fontWeight(FontWeight.Bold)
        } else if (part.kind === 'italic') {
          Span(part.text).fontStyle(FontStyle.Italic)
        } else if (part.kind === 'strike') {
          Span(part.text).decoration({ type: TextDecorationType.LineThrough })
        } else {
          Span(part.text)
        }
      }, (_part: TextPart, index: number) => index.toString())
    }.width('100%').fontSize(this.textSize(kind, level)).lineHeight(this.textSize(kind, level) * 1.5)
    .fontColor(kind === 'quote' ? $r('app.color.muted') : $r('app.color.text'))
    .fontWeight(kind === 'heading' || kind === 'header' ? FontWeight.Bold : FontWeight.Normal)
    .copyOption(CopyOptions.LocalDevice).textSelectable(TextSelectableMode.SELECTABLE_FOCUSABLE)
  }

  /** 表格逐行对齐，列较多时仅表格区域允许横向滑动。 */
  @Builder
  private table(block: MarkdownBlock) {
    Scroll() {
      Column() {
        ForEach(block.rows, (row: TextPart[][], rowIndex: number) => {
          Row() {
            ForEach(row, (parts: TextPart[], column: number) => {
              Column() {
                this.richText(parts, rowIndex === 0 ? 'header' : 'cell', 0)
              }.width(block.widths[column] * this.fontSizeValue + 20).padding(9)
            }, (_cell: TextPart[], column: number) => column.toString())
          }.alignItems(VerticalAlign.Top)
          .backgroundColor(rowIndex === 0 ? $r('app.color.surface') : $r('app.color.panel'))
          .border({ width: { bottom: 0.6 }, color: $r('app.color.line') })
        }, (_row: TextPart[][], index: number) => index.toString())
      }
    }.width('100%').align(Alignment.TopStart).scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Auto)
    .borderRadius(10).clip(true).border({ width: 0.6, color: $r('app.color.line') })
  }

  /** 按块使用独立排版，列表换行后仍与第一行正文对齐。 */
  @Builder
  private blockView(block: MarkdownBlock) {
    if (block.kind === 'code') {
      CodeBox({
        source: block.text, language: block.label, parts: block.parts, fontSizeValue: this.fontSizeValue
      })
    } else if (block.kind === 'table') {
      this.table(block)
    } else if (block.kind === 'divider') {
      Divider().color($r('app.color.line')).margin({ top: 2, bottom: 2 })
    } else if (block.kind === 'quote') {
      Column() {
        this.richText(block.parts, block.kind, block.level)
      }.width('100%').padding({ left: 12, right: 6, top: 4, bottom: 4 })
      .border({ width: { left: 3 }, color: $r('app.color.line') })
    } else if (block.kind === 'list') {
      Row({ space: 8 }) {
        Text(block.label).fontSize(this.fontSizeValue).lineHeight(this.fontSizeValue * 1.5)
          .fontColor($r('app.color.muted')).fontWeight(FontWeight.Medium)
        Column() {
          this.richText(block.parts, block.kind, block.level)
        }.layoutWeight(1)
      }.width('100%').alignItems(VerticalAlign.Top).padding({ left: 4 + block.level * 14 })
    } else {
      this.richText(block.parts, block.kind, block.level)
    }
  }

  /** 内容键由工作线程生成，前面未变的块可复用已有节点与滚动位置。 */
  build() {
    Column({ space: 8 }) {
      if (this.blocks.length > 0) {
        ForEach(this.blocks, (block: MarkdownBlock) => {
          this.blockView(block)
        }, (block: MarkdownBlock) => block.key)
      } else {
        Text(pendingText(this.source)).width('100%').fontColor($r('app.color.text')).fontSize(this.fontSizeValue)
          .lineHeight(this.fontSizeValue * 1.5)
          .copyOption(CopyOptions.LocalDevice).textSelectable(TextSelectableMode.SELECTABLE_FOCUSABLE)
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
