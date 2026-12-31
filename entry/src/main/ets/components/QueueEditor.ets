import { queueCommand } from '../protocol/SessionTimeline'
import { Client, QueueEdit } from '../model/Client'
import { copyLocalText } from '../messages/MessageText'
import { Chip } from './Shared'

/** 独立的排队编辑浮卡。遮罩拦截外部点击，避免误选第二条或丢失修改。 */
@ComponentV2
export struct QueueEditor {
  @Param @Require vm: Client
  @Param @Require edit: QueueEdit

  /** 实时队列优先于上次错误，冲突时仍保留本地输入和复制按钮。 */
  @Computed
  get conflict(): string {
    return this.vm.target.queueIssue(this.edit)
  }

  /** 文本以外的字段始终由主机保留。 */
  @Computed
  get note(): string {
    if (this.edit.saving) return '正在核对队列并保存…'
    if (this.conflict) return this.conflict
    if (this.edit.issue) return this.edit.issue
    if (queueCommand(this.edit.text, this.edit.item.attachmentCount)) return '仅支持编辑普通文本'
    const count = this.edit.item.attachmentCount
    return count ? '保留原模型、排队顺序及 ' + count + ' 个附件' : '保留原模型和排队顺序'
  }

  /** 未改变、空白或命令文本不能提交。 */
  @Computed
  get blocked(): boolean {
    return this.edit.saving || !!this.conflict || !this.edit.text.trim() ||
      queueCommand(this.edit.text, this.edit.item.attachmentCount) || this.edit.text === this.edit.item.text
  }

  /** 中间浮卡限制宽度，小窗口和软键盘挤压时允许内容滚动。 */
  build() {
    Stack() {
      Row().width('100%').height('100%').backgroundColor($r('app.color.glassMask'))
        .hitTestBehavior(HitTestMode.Block)
      Scroll() {
        Column({ space: 12 }) {
          Row({ space: 8 }) {
            Text('编辑排队消息').fontSize(17).fontWeight(FontWeight.Bold).fontColor($r('app.color.text'))
            Text(this.edit.item.model).layoutWeight(1).textAlign(TextAlign.End).fontSize(12)
              .fontColor($r('app.color.muted')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          }.width('100%')
          TextArea({ text: this.edit.text, placeholder: '输入排队消息' })
            .width('100%').constraintSize({ minHeight: 104, maxHeight: 212 }).padding(12).borderRadius(16)
            .backgroundColor($r('app.color.tile')).fontSize(15).fontColor($r('app.color.text'))
            .border({ width: 0.7, color: $r('app.color.line') }).copyOption(CopyOptions.LocalDevice)
            .enabled(!this.edit.saving).onChange((text: string) => {
              if (this.edit.saving) return
              this.edit.text = text
              this.edit.issue = ''
            })
          Text(this.note).width('100%').fontSize(12).fontColor(this.conflict || this.edit.issue ?
            $r('app.color.orange') : $r('app.color.muted'))
          Row({ space: 8 }) {
            Chip({ label: '复制', disabled: !this.edit.text,
              action: () => { copyLocalText(this.getUIContext(), this.edit.text) } })
            Blank()
            Chip({ label: '取消', disabled: this.edit.saving, action: () => {
              if (!this.edit.saving && this.vm.queueEdit === this.edit) this.vm.queueEdit = null
            } })
            Chip({ label: '保存', active: true, disabled: this.blocked,
              action: () => { this.vm.target.saveQueueEdit(this.edit) } })
          }.width('100%')
        }.width('100%').padding(18).backgroundColor($r('app.color.panel'))
          .border({ width: 0.7, color: $r('app.color.glassRim'), radius: 24 })
      }.width('92%').constraintSize({ maxWidth: 510, maxHeight: '92%' })
        .scrollBar(BarState.Off).borderRadius(24).clip(true)
    }.width('100%').height('100%')
  }
}
