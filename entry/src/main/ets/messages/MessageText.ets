import { pasteboard } from '@kit.BasicServicesKit'
import { UIContext } from '@kit.ArkUI'
import { TextPart } from './Markdown'

/** 消息和会话信息均按原文复制，仅允许本机读取。 */
export async function copyLocalText(context: UIContext, source: string): Promise<void> {
  if (!source) return
  const prompt = context.getPromptAction()
  try {
    const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, source)
    const property = data.getProperty()
    property.shareOption = pasteboard.ShareOption.LOCALDEVICE
    data.setProperty(property)
    await pasteboard.getSystemPasteboard().setData(data)
    prompt.showToast({ message: '已复制' })
  } catch {
    prompt.showToast({ message: '复制失败，请重试' })
  }
}

/** 整条消息与代码块共用复制入口，只写入用户主动选择的原文。 */
@ComponentV2
export struct CopyButton {
  @Param @Require source: string
  @Param label: string = '复制整条消息'

  /** 使用鸿蒙系统复制图标，按钮保留比图标更大的触控区域。 */
  build() {
    Button({ type: ButtonType.Circle }) {
      SymbolGlyph($r('sys.symbol.doc_text_on_doc_text')).fontSize(15).fontColor([$r('app.color.hint')])
    }.width(29).height(29).backgroundColor(Color.Transparent).accessibilityText(this.label)
      .enabled(this.source.length > 0).onClick(() => copyLocalText(this.getUIContext(), this.source))
  }
}

/** 保持代码与命令输出的原始排版，横向滚动时标题和复制按钮固定。 */
@ComponentV2
export struct CodeBox {
  @Param @Require source: string
  @Param language: string = ''
  @Param parts: TextPart[] = []
  @Param fontSizeValue: number = 16
  // 工具卡已带标题与复制按钮，不再在代码区重复绘制。
  @Param embedded: boolean = false

  /** 词法类型在工作线程生成，实际用色跟随系统明暗主题。 */
  private tokenColor(kind: string): Resource {
    switch (kind) {
      case 'keyword': return $r('app.color.blue')
      case 'string': return $r('app.color.green')
      case 'comment': return $r('app.color.hint')
      case 'number': return $r('app.color.orange')
      case 'call': return $r('app.color.red')
      default: return $r('app.color.text')
    }
  }

  /** 工具日志直接用单个原生文本，避免逐行创建节点。 */
  build() {
    Column({ space: 3 }) {
      if (!this.embedded) {
        Row({ space: 6 }) {
          SymbolGlyph($r('sys.symbol.code')).fontSize(14).fontColor([$r('app.color.hint')])
          Text(this.language || '代码').layoutWeight(1).fontSize(12).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.muted')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          CopyButton({ source: this.source, label: '复制代码' })
        }.width('100%').padding({ left: 11, right: 4, top: 2, bottom: 2 })
          .backgroundColor($r('app.color.tile'))
      }
      Scroll() {
        Text() {
          if (this.parts.length > 0) {
            ForEach(this.parts, (part: TextPart) => {
              Span(part.text).fontColor(this.tokenColor(part.kind))
            }, (_part: TextPart, index: number) => index.toString())
          } else {
            Span(this.source)
          }
        }.fontFamily('monospace').fontSize(this.fontSizeValue - 2).lineHeight(this.fontSizeValue * 1.4)
        .fontColor($r('app.color.text')).copyOption(CopyOptions.LocalDevice)
        .textSelectable(TextSelectableMode.SELECTABLE_FOCUSABLE)
        .padding({ left: 10, right: 10, top: this.embedded ? 7 : 5, bottom: this.embedded ? 7 : 10 })
      }.width('100%').align(Alignment.TopStart).scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Auto).edgeEffect(EdgeEffect.None)
    }.width('100%').backgroundColor($r('app.color.code'))
    .borderRadius(11).clip(true).border({ width: 0.6, color: $r('app.color.line') })
  }
}
