import { LengthMetrics } from '@kit.ArkUI'
import { Message, Question, QuestionOption } from '../model/Types'

// 逐题分页，长选项列表不会把下一题和提交入口推到数屏之外。
const OPTIONS_PER_PAGE = 5

/** 单题状态仅保留在当前请求的组件内。选项与自定义文本可来回切换，提交时二者互斥。 */
@ObservedV2
class AnswerField {
  @Trace question: Question
  @Trace selected: string[] = []
  @Trace typed: string = ''
  @Trace custom: boolean = false
  @Trace page: number = 0

  /** 仅普通题接收主机预填的答案，敏感输入始终从空值开始。 */
  constructor(question: Question) {
    this.question = question
    this.custom = question.secret || (this.canCustomize() && (!question.options.length || question.initialAnswer !== undefined))
    if (this.custom && !question.secret) this.typed = question.initialAnswer ?? ''
  }

  /** 服务端更新题目文案或可选项时，仅移除已失效的选项。 */
  update(question: Question): void {
    this.question = question
    this.selected = this.selected.filter(value => question.options.some(option => option.value === value))
    this.page = Math.min(this.page, this.pageCount() - 1)
    if (!question.multi && this.selected.length > 1) this.selected = this.selected.slice(0, 1)
    if (!this.canCustomize()) this.custom = false
    else if (question.secret || !question.options.length) this.custom = true
  }

  /** 跨页选项共享同一份勾选结果。 */
  pageCount(): number {
    return Math.max(1, Math.ceil(this.question.options.length / OPTIONS_PER_PAGE))
  }

  /** 服务商明确要求勾选时，即使只需一项也不可用自由输入代替。 */
  canCustomize(): boolean {
    const q = this.question
    return q.allowCustomAnswer !== false && !(q.multi && q.required === true && q.minSelections !== undefined)
  }

  /** 选填多选允许不选，只有勾选后才需要满足最少选项数量。 */
  minimum(): number {
    const q = this.question
    if (!q.multi) return q.required === false ? 0 : 1
    if (this.custom) return q.required ? 1 : 0
    return q.required || this.selected.length ? q.minSelections ?? 1 : 0
  }

  /** 重连后上限可能降低，保留已有选择，让用户决定取消哪些选项。 */
  limit(): number | undefined {
    return this.question.multi && !this.custom ? this.question.maxSelections : undefined
  }

  /** 同一选项再次点击可取消，单选切换会替换上一项。 */
  choose(option: string): void {
    if (this.custom) {
      this.custom = false
      this.selected = [option]
    } else if (this.selected.includes(option)) {
      this.selected = this.selected.filter(value => value !== option)
    } else {
      this.selected = this.question.multi ? this.selected.concat([option]) : [option]
    }
  }

  /** 选择标记和选项背景使用同一个判断，切换自定义输入时不保留两个高亮。 */
  active(value: string, custom: boolean): boolean {
    return custom ? this.custom : !this.custom && this.selected.includes(value)
  }

  /** 敏感值及带预填内容的回答保留原始空格，其余普通输入忽略首尾空白。 */
  values(): string[] {
    if (!this.custom) return this.selected
    if (this.question.initialAnswer !== undefined) return [this.typed]
    const value = this.question.secret ? this.typed : this.typed.trim()
    return value ? [value] : []
  }

  /** 给题目补充可选状态和选择数量限制。 */
  hint(): string {
    let hint = this.question.secret ? '敏感信息' : !this.question.options.length ? '自由输入' :
      this.question.multi ? '多选' : '单选'
    if (this.question.multi && !this.custom && (this.question.minSelections ?? 0) > 1) {
      hint += (this.question.required ? ' · 至少选 ' : ' · 可空或至少选 ') + this.question.minSelections + ' 项'
    } else if (this.question.multi ? !this.question.required : this.question.required === false) hint += ' · 选填'
    const limit = this.limit()
    if (limit) hint += ' · 最多选 ' + limit + ' 项'
    return hint
  }
}

/** 审批和提问都按原请求编号答复，主机撤下请求前不在本地伪造成功状态。 */
@ComponentV2
export struct RequestCard {
  @Param @Require item: Message
  @Param busy: boolean = false
  @Param fontSizeValue: number = 16
  @Param modeName: string = ''
  @Event onRespond: (id: string, decision: string, answersJson: string) => void = () => {}

  @Local private fields: AnswerField[] = []
  @Local private validation: string = ''
  @Local private submitted: boolean = false
  // 仅请求切换才清空输入，不以时间线刷新次数或对象引用判断。
  private requestId: string = ''
  // 自由输入用独立开关区分，不与值相同的正式选项混淆。
  private readonly customOption: QuestionOption = { label: '自行填写', value: '' }

  /** 准备当前请求的输入字段。 */
  aboutToAppear(): void {
    this.syncRequest()
  }

  /** 销毁或切换请求时清除所有敏感输入。 */
  aboutToDisappear(): void {
    this.clearSecrets()
  }

  /** 同一请求收到新快照时按题号复用原字段，用户当前编辑的输入框不重建。 */
  @Monitor('item')
  private syncRequest(): void {
    if (this.requestId !== this.item.id) {
      this.clearSecrets()
      this.requestId = this.item.id
      this.fields = []
      this.validation = ''
      this.submitted = false
    }
    const previous = this.fields
    this.fields = (this.item.questions || []).map((q: Question): AnswerField => {
      const field = previous.find(value => value.question.id === q.id && value.question.secret === q.secret)
      if (!field) return new AnswerField(q)
      field.update(q)
      return field
    })
  }

  /** 由外层控制请求完成或失败，仍然存在的待处理请求可在失败后重新作答。 */
  @Monitor('busy')
  private responseChanged(): void {
    if (!this.busy) this.submitted = false
  }

  /** 凭据不进入编辑器草稿、复制按钮和日志。 */
  private clearSecrets(): void {
    for (const field of this.fields) {
      if (field.question.secret) field.typed = ''
    }
  }

  /** 敏感请求单独使用密码框和拒绝入口。 */
  private isSecret(): boolean {
    return this.fields.some(field => field.question.secret)
  }

  /** 若主机只允许部分审批操作，隐藏其余入口。 */
  private supports(decision: string): boolean {
    const allowed = this.item.decisions
    return !allowed?.length || allowed.includes(decision)
  }

  /** 校验当前请求后一次性提交，等待阶段禁止重复点击。 */
  private submit(decision: string): void {
    if (this.busy || this.submitted || this.item.cannotRespond || this.requestId !== this.item.id) return
    if (this.item.role === 'approval' && !this.supports(decision)) return
    let json = ''
    if (!decision) {
      const answers: Record<string, string | string[]> = {}
      for (const field of this.fields) {
        const values = field.values()
        const count = field.minimum()
        if (values.length < count) {
          const prefix = this.fields.length > 1 ? '第 ' + (this.fields.indexOf(field) + 1) + ' 题，' : ''
          this.validation = prefix + field.question.text + (count > 1 ? '，请至少选择 ' + count + ' 项' : '，请先作答')
          return
        }
        const limit = field.limit()
        if (limit && values.length > limit) {
          this.validation = field.question.text + '，最多选择 ' + limit + ' 项，请取消多余选项'
          return
        }
        answers[field.question.id] = field.custom && !field.question.secret ? values[0] ?? '' : values
      }
      json = JSON.stringify(answers)
    }
    this.validation = ''
    this.submitted = true
    this.clearSecrets()
    this.onRespond(this.requestId, decision, json)
  }

  /** 单选用圆点，多选用方框，整行都可以点击。 */
  @Builder
  private option(field: AnswerField, option: QuestionOption, custom: boolean) {
    Row({ space: 10 }) {
      Stack() {
        if (field.active(option.value, custom)) {
          if (field.question.multi && !custom) {
            SymbolGlyph($r('sys.symbol.checkmark')).fontSize(16).fontColor([$r('app.color.blue')])
          } else {
            Row().width(10).height(10).borderRadius(5).backgroundColor($r('app.color.blue'))
          }
        }
      }.width(19).height(19).borderRadius(field.question.multi && !custom ? 5 : 10)
      .border({ width: 1.2, color: field.active(option.value, custom) ? $r('app.color.blue') : $r('app.color.hint') })
      Column({ space: 3 }) {
        Text(option.label).fontSize(this.fontSizeValue - 1).fontColor($r('app.color.text'))
          .lineHeight(this.fontSizeValue * 1.38)
        if (option.description && option.description !== option.label) {
          Text(option.description).fontSize(this.fontSizeValue - 3).fontColor($r('app.color.muted'))
            .lineHeight(this.fontSizeValue * 1.2)
        }
        if (option.preview) {
          Text(option.preview).fontSize(this.fontSizeValue - 3).fontColor($r('app.color.muted'))
            .padding(7).backgroundColor($r('app.color.code')).borderRadius(7).wordBreak(WordBreak.BREAK_WORD)
        }
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
    }.width('100%').padding({ left: 11, right: 11, top: 9, bottom: 9 }).borderRadius(12)
    .backgroundColor(field.active(option.value, custom) ? $r('app.color.tint') : $r('app.color.tile'))
    .border({ width: 0.65, color: field.active(option.value, custom) ? $r('app.color.blueLine') : $r('app.color.line') })
    .enabled(!this.submitted && !this.busy && !this.item.cannotRespond)
    .onClick(() => {
      this.validation = ''
      const limit = field.limit()
      if (custom) field.custom = !field.custom
      else if (limit && field.selected.length >= limit && !field.selected.includes(option.value)) {
        this.validation = '最多选择 ' + limit + ' 项，请先取消已选项'
      } else field.choose(option.value)
    })
  }

  /** 每次只切换当前题的选项页，页数和已选总数均按本题计算。 */
  @Builder
  private optionPages(field: AnswerField) {
    Row({ space: 8 }) {
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(14).fontColor([$r('app.color.text')])
      }.width(32).height(32).backgroundColor($r('app.color.tile')).accessibilityText('上一页选项')
        .enabled(field.page > 0).onClick(() => { field.page-- })
      Text((field.page + 1) + ' / ' + field.pageCount() + ' 页 · 已选 ' + (field.custom ? 0 : field.selected.length) + ' 项')
        .layoutWeight(1).fontSize(12).fontColor($r('app.color.muted')).textAlign(TextAlign.Center)
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([$r('app.color.text')])
      }.width(32).height(32).backgroundColor($r('app.color.tile')).accessibilityText('下一页选项')
        .enabled(field.page + 1 < field.pageCount()).onClick(() => { field.page++ })
    }.width('100%')
  }

  /** 敏感值使用系统密码键盘，关闭自动填充和复制。普通答案支持多行文本。 */
  @Builder
  private question(field: AnswerField, index: number) {
    Column({ space: 6 }) {
      Row({ space: 8 }) {
        Text((this.fields.length > 1 ? (index + 1) + '. ' : '') + field.question.text)
          .fontSize(this.fontSizeValue).fontWeight(FontWeight.Medium).layoutWeight(1)
          .fontColor($r('app.color.text')).copyOption(CopyOptions.LocalDevice)
        Text(field.hint()).fontSize(11).fontColor(field.question.secret ? $r('app.color.orange') : $r('app.color.muted'))
          .backgroundColor(field.question.secret ? $r('app.color.warning') : $r('app.color.tile')).borderRadius(8)
          .padding({ top: 3, bottom: 3, left: 6, right: 6 }).constraintSize({ maxWidth: '44%' })
      }.width('100%').margin({ bottom: 2 })
      if (field.question.header && field.question.header !== field.question.text &&
        field.question.header.trim().toLowerCase() !== 'question') {
        Text(field.question.header).fontSize(12).fontColor($r('app.color.muted')).copyOption(CopyOptions.LocalDevice)
      }
      if (field.question.secret) {
        TextInput({ text: field.typed, placeholder: '请输入' + field.question.text })
          .type(InputType.Password).showPasswordIcon(false).enableAutoFill(false).copyOption(CopyOptions.None)
          .enableKeyboardOnFocus(false).placeholderColor($r('app.color.hint'))
          .fontColor($r('app.color.text')).fontSize(this.fontSizeValue).backgroundColor($r('app.color.code'))
          .border({ width: 0.7, color: $r('app.color.activeLine') })
          .width('100%').height(46).borderRadius(12).enabled(!this.submitted && !this.busy)
          .onChange((text: string) => {
            field.typed = text
            this.validation = ''
          })
      } else {
        ForEach(field.question.options.slice(field.page * OPTIONS_PER_PAGE, (field.page + 1) * OPTIONS_PER_PAGE),
          (option: QuestionOption) => {
            this.option(field, option, false)
          }, (option: QuestionOption, offset: number) => offset + '/' + JSON.stringify(option))
        if (field.pageCount() > 1) {
          this.optionPages(field)
        }
        if (!this.item.cannotRespond && field.question.options.length > 0 && field.canCustomize()) {
          this.option(field, this.customOption, true)
        }
        if (!this.item.cannotRespond && field.custom && field.canCustomize()) {
          TextArea({ text: field.typed, placeholder: '输入你的回答' })
            .enableKeyboardOnFocus(false).placeholderColor($r('app.color.hint'))
            .fontColor($r('app.color.text')).fontSize(this.fontSizeValue).backgroundColor($r('app.color.code'))
            .border({ width: 0.7, color: $r('app.color.activeLine') })
            .width('100%').constraintSize({ minHeight: 70 }).maxLines(6).borderRadius(12)
            .enabled(!this.submitted && !this.busy)
            .onChange((text: string) => {
              field.typed = text
              this.validation = ''
            })
        }
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  /** 允许本次与提交回答占据剩余宽度，单独标示会话级授权与拒绝。 */
  @Builder
  private decisionButton(label: string, decision: string) {
    Button({ type: ButtonType.Capsule }) {
      Row({ space: 5 }) {
        if (decision === 'accept' || !decision) {
          SymbolGlyph($r('sys.symbol.checkmark')).fontSize(14).fontWeight(FontWeight.Bold).fontColor([Color.White])
        }
        Text(label).fontSize(13).fontWeight(decision === 'accept' || !decision ? FontWeight.Bold : FontWeight.Medium)
          .fontColor(decision === 'decline' ? $r('app.color.red') :
            decision === 'acceptForSession' ? $r('app.color.text') : Color.White)
      }
    }.height(37).padding({ left: 10, right: 10 }).flexShrink(0)
      .flexGrow(decision === 'accept' || !decision ? 1 : 0).accessibilityText(label)
      .backgroundColor(decision === 'decline' ? $r('app.color.dangerBg') :
        decision === 'acceptForSession' ? $r('app.color.tile') : $r('app.color.brand'))
      .border({ width: 0.7, color: decision === 'decline' ? $r('app.color.redLine') :
        decision === 'acceptForSession' ? $r('app.color.activeLine') : Color.Transparent })
      .enabled(!this.busy && !this.submitted).onClick(() => this.submit(decision))
  }

  /** 审批内容按原文展示，避免命令中的 Markdown 符号改变实际可见内容。 */
  @Builder
  private approval() {
    Row({ space: 8 }) {
      Row({ space: 5 }) {
        SymbolGlyph($r('sys.symbol.exclamationmark_shield_fill')).fontSize(14).fontColor([$r('app.color.orange')])
        Text('需要审批').fontSize(12).fontWeight(FontWeight.Medium).fontColor($r('app.color.orange'))
      }.padding({ left: 9, right: 9, top: 4, bottom: 4 }).backgroundColor($r('app.color.warning')).borderRadius(13)
        .border({ width: 0.6, color: $r('app.color.orangeLine') })
      if (this.modeName) {
        Text('权限 · ' + this.modeName).fontSize(11).fontColor($r('app.color.muted')).textAlign(TextAlign.End)
          .layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      }
    }.width('100%')
    Text(this.item.title || '请求授权').fontSize(this.fontSizeValue).fontWeight(FontWeight.Medium)
      .lineHeight(this.fontSizeValue * 1.42).fontColor($r('app.color.text')).copyOption(CopyOptions.LocalDevice)
    if (this.item.text && this.item.text !== this.item.title) {
      Text(this.item.text).width('100%').fontSize(this.fontSizeValue - 2).fontFamily('monospace')
        .lineHeight(this.fontSizeValue * 1.38).fontColor($r('app.color.muted'))
        .padding({ top: 8, bottom: 8, left: 10, right: 10 })
        .backgroundColor($r('app.color.code')).borderRadius(10).copyOption(CopyOptions.LocalDevice)
        .wordBreak(WordBreak.BREAK_ALL).border({ width: 0.6, color: $r('app.color.line') })
        .textSelectable(TextSelectableMode.SELECTABLE_FOCUSABLE)
    }
    if (!this.submitted) {
      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(7), cross: LengthMetrics.vp(7) } }) {
        if (this.supports('accept')) {
          this.decisionButton('允许本次', 'accept')
        }
        if (this.supports('acceptForSession')) {
          this.decisionButton('本会话允许', 'acceptForSession')
        }
        if (this.supports('decline')) {
          this.decisionButton('拒绝', 'decline')
        }
      }.width('100%')
      if (!this.supports('accept') && !this.supports('acceptForSession') && !this.supports('decline')) {
        Text('请在电脑端处理此审批').fontSize(13).fontColor($r('app.color.muted'))
      }
    }
  }

  /** 多题共用一次提交，校验失败只提示当前缺失项，不清空其他问题。 */
  @Builder
  private questions() {
    Row({ space: 7 }) {
      Stack() {
        SymbolGlyph(this.isSecret() ? $r('sys.symbol.lock_fill') : $r('sys.symbol.questionmark_circle')).fontSize(17)
          .fontColor([this.isSecret() ? $r('app.color.orange') : $r('app.color.blue')])
      }.width(28).height(28).borderRadius(9)
        .backgroundColor(this.isSecret() ? $r('app.color.warning') : $r('app.color.tint'))
      Text(this.item.title || '需要你的回答').fontSize(this.fontSizeValue).fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text')).copyOption(CopyOptions.LocalDevice).layoutWeight(1)
    }.width('100%')
    if (this.item.text && this.item.text !== this.item.title) {
      Text(this.item.text).fontSize(this.fontSizeValue - 1).fontColor($r('app.color.muted'))
        .copyOption(CopyOptions.LocalDevice)
    }
    if (this.isSecret()) {
      Text('敏感信息仅用于本次提交，不存入草稿或日志。').fontSize(13).fontColor($r('app.color.orange'))
    }
    if (this.item.cannotRespond) {
      Text('提供方已无法接收本次回答，请停止或重新发起任务。').fontSize(13).fontColor($r('app.color.orange'))
    }
    ForEach(this.fields, (field: AnswerField, index: number) => {
      this.question(field, index)
    }, (field: AnswerField) => this.item.id + '/' + field.question.secret + '/' + field.question.id)
    if (this.validation) {
      Text(this.validation).fontSize(13).fontColor($r('app.color.red'))
    }
    if (!this.item.cannotRespond && !this.submitted && this.fields.length > 0) {
      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(7), cross: LengthMetrics.vp(7) } }) {
        this.decisionButton(this.isSecret() ? '提交' : '提交回答', '')
        if (this.isSecret()) {
          this.decisionButton('拒绝提供', 'decline')
        }
      }.width('100%')
    }
  }

  /** 审批和敏感输入沿用警示色。只让请求卡本身透出背景，内部输入及操作不再模糊。 */
  @Computed
  get requestRim(): Resource {
    return this.item.role === 'approval' || this.isSecret() ? $r('app.color.orangeLine') : $r('app.color.blueLine')
  }

  /** 只有发起提交的卡片显示等待提示，其余请求只临时禁用操作。 */
  build() {
    Column({ space: 8 }) {
      if (this.item.role === 'approval') {
        this.approval()
      } else {
        this.questions()
      }
      if (this.submitted) {
        Row({ space: 8 }) {
          LoadingProgress().width(17).height(17).color($r('app.color.blue'))
          Text('已提交，等待主机确认').fontSize(14).fontColor($r('app.color.muted'))
        }.height(38)
      }
    }.width('100%').alignItems(HorizontalAlign.Start).padding(12).backgroundColor($r('app.color.glassPanel'))
      .border({ width: 1, color: { top: $r('app.color.specular'), left: this.requestRim,
        right: this.requestRim, bottom: this.requestRim } })
      .borderRadius(18).shadow({ radius: 9, color: $r('app.color.shadow'), offsetY: 3 })
  }
}
