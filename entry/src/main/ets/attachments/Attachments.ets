import { IconBtn } from '../components/Shared'
import { Transport } from '../protocol/Transport'
import { ChatAttachment, discardPending } from './Upload'
import { AttachmentPreview } from './AttachmentPreview'

/** 消息和草稿共用轻量附件条，打开时才申请签名链接和实例化预览器。 */
@ComponentV2
export struct Attachments {
  @Param json: string = '[]'
  @Param transport: Transport | null = null
  @Param editable: boolean = false
  @Event onRemove: (json: string) => void = () => {}
  @Local private selected: ChatAttachment | null = null
  @Local private visible: boolean = false

  /** 历史数据无法解析时只隐藏这一条附件区域。 */
  @Computed
  get files(): ChatAttachment[] {
    try {
      const parsed = JSON.parse(this.json) as ChatAttachment[]
      if (Array.isArray(parsed)) return parsed.filter((item: ChatAttachment) => !!item?.name && !!item?.id)
    } catch (_) {}
    return []
  }

  /** 只允许移除尚未提交的附件。 */
  private remove(item: ChatAttachment): void {
    if (!this.editable) return
    this.onRemove(JSON.stringify(this.files.filter((f: ChatAttachment) => f.id !== item.id)))
    if (this.transport) discardPending(this.transport, item.id)
  }

  /** 用同一个预览入口打开本地草稿引用或已发送的主机文件。 */
  @Builder
  private preview() {
    if (this.transport && this.selected) {
      AttachmentPreview({ transport: this.transport, item: this.selected, onClose: () => { this.visible = false } })
    }
  }

  build() {
    Scroll() {
      Row({ space: 8 }) {
        ForEach(this.files, (item: ChatAttachment) => {
          Row({ space: 5 }) {
            Row({ space: 6 }) {
              SymbolGlyph($r('sys.symbol.paperclip')).fontSize(16).fontColor([$r('app.color.blue')])
              Text(item.name).fontSize(13).fontColor($r('app.color.text')).maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis }).constraintSize({ maxWidth: 172 })
            }.height(38).onClick(() => {
              if (!this.transport) {
                this.getUIContext().getPromptAction().showToast({ message: '请连接电脑后再预览附件' })
                return
              }
              this.selected = item
              this.visible = true
            })
            if (this.editable) {
              IconBtn({ icon: $r('sys.symbol.xmark'), label: '移除附件', diameter: 30, action: () => this.remove(item) })
            }
          }.padding({ left: 10, right: this.editable ? 4 : 10 }).borderRadius(14)
          .backgroundColor($r('app.color.surface')).border({ width: 0.6, color: $r('app.color.line') })
        }, (item: ChatAttachment) => item.id)
      }
    }
    .width('100%').scrollable(ScrollDirection.Horizontal).align(Alignment.Start).scrollBar(BarState.Off)
    .bindContentCover(this.visible, this.preview(), { onDisappear: () => { this.visible = false; this.selected = null } })
  }
}
