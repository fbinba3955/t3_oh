import { Client } from '../model/Client'
import { HostBadge } from '../components/HostBadge'
import { Transport } from '../protocol/Transport'
import { BackgroundSummary, Shell, ModelChoice, Project, Thread } from '../model/Types'
import { Chip, GlassPanel, LoadingRows, ScrollTitlePage } from '../components/Shared'
import {
  activities, Activities, Activity, activityLabel, deleteTask, localRunTime, newCommandId, nextRun,
  saveTask, ScheduledTask, setTaskEnabled, TaskDraft, taskRowKey, TaskSnapshot, watchTasks
} from './TaskData'

/** 任务随当前主机切换。离开页面只取消订阅，不中断主机上的任务。 */
@ComponentV2
export struct Tasks {
  @Param @Require client: Client
  @Param transport: Transport | null = null
  @Param shell: Shell = { projects: [], threads: [], models: [] }
  @Param detailTasks: BackgroundSummary | undefined = undefined
  @Param host: string = ''
  @Param scope: string = ''
  @Event onOpen: (id: string) => void = () => {}

  @Local private work: Activities = { background: [], threads: [] }
  // 折叠屏的侧栏也会改变任务区域宽度，按可用空间决定是否并排。
  @Local private wide: boolean = false
  @Local private now: number = Date.now()
  @Local private snapshot: TaskSnapshot = { tasks: [] }
  @Local private loading: boolean = false
  @Local private streamError: string = ''
  @Local private actionError: string = ''
  @Local private switching: string = ''
  @Local private editing: boolean = false
  @Local private saving: boolean = false
  @Local private confirmDelete: boolean = false
  @Local private formError: string = ''
  // 保留打开时的任务版本，以便保存前识别电脑端同期修改。
  @Local private original: ScheduledTask | null = null
  @Local private title: string = ''
  @Local private prompt: string = ''
  @Local private formEnabled: boolean = true
  @Local private projectId: string = ''
  @Local private provider: string = ''
  @Local private model: string = ''
  @Local private kind: string = 'fixed_time'
  @Local private time: string = ''
  @Local private weekdays: number[] = []
  @Local private minutes: string = ''
  @Local private once: string = ''

  // 用打开表单时的授权范围和时间文本判断是否仍在编辑同一任务。
  private editScope: string = ''
  private openedOnce: string = ''
  private commandId: string = ''
  private timer: number = -1
  private unsubscribe: (() => void) | undefined = undefined
  // 旧主机迟到的订阅和写入结果均不可修改当前页面。
  private epoch: number = 0
  private week: string[] = ['日', '一', '二', '三', '四', '五', '六']

  /** 首次进入同步会话与定时任务。 */
  aboutToAppear(): void {
    this.readActivities()
    this.connect()
  }

  /** 销毁页面时释放主机订阅及本地计时器。 */
  aboutToDisappear(): void {
    this.epoch++
    this.unsubscribe?.()
    clearInterval(this.timer)
    this.timer = -1
  }

  /** 复用外层会话订阅，只在需要显示运行时长时更新时钟。 */
  @Monitor('shell', 'transport', 'detailTasks')
  private readActivities(): void {
    this.work = this.transport ? activities(this.shell, this.detailTasks) : { background: [], threads: [] }
    const timed = this.work.threads.some((item: Activity) => !item.waiting && item.startedAt > 0)
    if (timed && this.timer === -1) {
      this.now = Date.now()
      this.timer = setInterval(() => { this.now = Date.now() }, 1000)
    } else if (!timed && this.timer !== -1) {
      clearInterval(this.timer)
      this.timer = -1
    }
  }

  /** 重连时读取主机完整快照，避免重放上次未确认的写入。 */
  @Monitor('transport', 'scope')
  private connect(): void {
    const epoch = ++this.epoch
    this.unsubscribe?.()
    this.unsubscribe = undefined
    this.snapshot = { tasks: [] }
    if (!this.editing || !this.scope || this.scope !== this.editScope) {
      this.editing = false
      this.original = null
      this.title = ''
      this.prompt = ''
      this.formError = ''
    } else if (this.saving) {
      this.formError = '连接中断，提交结果未知，请核对主机任务后再操作'
    }
    this.confirmDelete = false
    this.saving = false
    this.switching = ''
    this.actionError = ''
    const client = this.transport
    this.loading = client !== null
    this.streamError = client ? '' : '主机尚未连接'
    if (!client) return
    this.unsubscribe = watchTasks(client, (snapshot: TaskSnapshot) => {
      if (epoch !== this.epoch) return
      this.loading = false
      this.snapshot = snapshot
      if (this.editing && this.original) {
        const conflict = this.taskConflict(this.original)
        if (conflict) this.formError = conflict
      }
    }, (reason: string) => {
      if (epoch !== this.epoch) return
      this.loading = false
      this.streamError = reason
    })
  }

  /** 请求期间隐藏本地开关，完成后根据订阅值重建，失败时自动恢复主机原值。 */
  private async switchTask(task: ScheduledTask, enabled: boolean): Promise<void> {
    const client = this.transport
    if (!client || this.switching || enabled === task.enabled) return
    const epoch = this.epoch
    this.switching = task.id
    this.actionError = ''
    try {
      await setTaskEnabled(client, task.id, enabled)
    } catch (error) {
      if (epoch === this.epoch) this.actionError = (error as Error).message
    } finally {
      if (epoch === this.epoch) this.switching = ''
    }
  }

  /** 按编号读取最新任务，防止列表复用时编辑旧的指令或模型配置。 */
  private edit(id: string): void {
    if (this.switching || this.loading || this.streamError || this.saving) return
    const task = this.snapshot.tasks.find((entry: ScheduledTask) => entry.id === id)
    if (id && !task) return
    this.editScope = this.scope
    this.original = task ?? null
    this.commandId = task ? '' : newCommandId()
    this.title = task?.title ?? ''
    this.prompt = task?.prompt ?? ''
    this.formEnabled = task?.enabled ?? true
    this.projectId = task?.projectId ?? this.shell.projects[0]?.id ?? ''
    this.provider = task?.modelSelection.instanceId ?? this.shell.models[0]?.provider ?? ''
    this.model = task?.modelSelection.model ?? this.shell.models[0]?.model ?? ''
    this.kind = task?.schedule.type ?? 'fixed_time'
    this.time = task?.schedule.timeOfDay ?? '09:00'
    const days = task?.schedule.weekdays
    this.weekdays = days && days.length > 0 ? days : [0, 1, 2, 3, 4, 5, 6]
    // 主机可读取旧短周期，但写入时要求至少一分钟。保存前需明确确认旧值的变更。
    this.minutes = String(Math.max(60000, task?.schedule.everyMs ?? 3600000) / 60000)
    this.openedOnce = localRunTime(task?.schedule.runAt)
    this.once = this.openedOnce
    this.confirmDelete = false
    this.actionError = ''
    this.formError = ''
    this.editing = true
  }

  /** 重连后及提交前均核对打开时的原始版本，不把新快照覆写到草稿上。 */
  private taskConflict(task: ScheduledTask): string {
    const current = this.snapshot.tasks.find((entry: ScheduledTask) => entry.id === task.id)
    if (!current) return '任务已在主机上删除'
    return current.updatedAt === task.updatedAt ? '' : '任务已在主机上修改，请重新打开后编辑'
  }

  /** 旧任务不能原样写回短周期，明确提示保存后的执行间隔，取消时不修改主机。 */
  private save(): void {
    const interval = this.original?.schedule.everyMs
    if (!interval || interval >= 60000 || this.kind !== 'interval' || this.minutes.trim() !== '1') {
      this.submit(false)
      return
    }
    const epoch = this.epoch
    const task = this.original
    this.getUIContext().showAlertDialog({
      title: '将任务间隔调整为 1 分钟？',
      message: '原间隔为 ' + interval / 1000 + ' 秒。主机要求保存时至少为 1 分钟，取消将保留原任务。',
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '调整并保存', action: () => {
        if (epoch === this.epoch && task === this.original) this.submit(false)
      } }
    })
  }

  /** 提交时校验主机版本。失败保留用户输入，新建重试沿用同一命令编号。 */
  private async submit(remove: boolean): Promise<void> {
    const client = this.transport
    const task = this.original
    if (!client || this.loading || !this.editing || this.editScope !== this.scope ||
      this.saving || this.streamError || (remove && (!task || !this.confirmDelete))) return
    if (task) {
      this.formError = this.taskConflict(task)
      if (this.formError) return
    }
    const epoch = this.epoch
    this.saving = true
    this.formError = ''
    try {
      if (remove && task) {
        await deleteTask(client, task.id)
      } else {
        const draft: TaskDraft = {
          title: this.title, prompt: this.prompt, enabled: this.formEnabled, projectId: this.projectId,
          provider: this.provider, model: this.model, kind: this.kind, time: this.time,
          weekdays: this.weekdays, minutes: this.minutes, once: this.once, openedOnce: this.openedOnce
        }
        await saveTask(client, draft, task, this.commandId, this.shell)
      }
      if (epoch === this.epoch) this.editing = false
    } catch (error) {
      if (epoch === this.epoch) this.formError = (error as Error).message
    } finally {
      if (epoch === this.epoch) this.saving = false
    }
  }

  /** 选择器按实例和模型共同定位，避免同名模型切换账号。 */
  private modelIndex(): number {
    return this.shell.models.findIndex((item: ModelChoice) => item.provider === this.provider && item.model === this.model)
  }

  /** 服务商名称后保留实例编号，便于区分同名服务商。 */
  private modelName(item: ModelChoice): string {
    return (item.label === item.provider ? item.label : item.label + ' (' + item.provider + ')') + ' · ' + item.model
  }

  /** 切换执行日，周日对应协议中的 0。 */
  private toggleDay(day: number): void {
    this.weekdays = this.weekdays.includes(day) ? this.weekdays.filter((value: number) => value !== day) :
      this.weekdays.concat([day])
  }

  /** 图标与空状态采用相同的分组色，待用户处理的工作单独强调。 */
  @Builder
  private taskIcon(icon: Resource, color: Resource, background: Resource) {
    Stack() {
      SymbolGlyph(icon).fontSize(19).fontColor([color])
    }.width(38).height(38).borderRadius(13).backgroundColor(background)
  }

  /** 子任务与活跃会话共享样式，点击交给上层路由打开来源。 */
  @Builder
  private activityCard(item: Activity, background: boolean) {
    Row({ space: 11 }) {
      if (item.waiting) {
        this.taskIcon($r('sys.symbol.exclamationmark_circle'), $r('app.color.orange'), $r('app.color.warning'))
      } else if (background) {
        this.taskIcon($r('sys.symbol.bolt'), $r('app.color.info'), $r('app.color.infoBg'))
      } else {
        this.taskIcon($r('sys.symbol.message_on_message'), $r('app.color.blue'), $r('app.color.tint'))
      }
      Column({ space: 5 }) {
        Text(item.title).fontSize(15).fontWeight(FontWeight.Bold).fontColor($r('app.color.text'))
          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(item.detail).fontSize(12).fontColor($r('app.color.hint'))
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      Row({ space: 5 }) {
        Row().width(6).height(6).borderRadius(3)
          .backgroundColor(item.waiting ? $r('app.color.orange') : $r('app.color.blue'))
        Text(activityLabel(item, this.now)).fontSize(11).fontWeight(FontWeight.Medium).maxLines(1)
          .fontColor(item.waiting ? $r('app.color.orange') : $r('app.color.blue'))
      }.backgroundColor(item.waiting ? $r('app.color.warning') : $r('app.color.tint'))
        .border({ width: 0.6, color: item.waiting ? $r('app.color.orangeLine') : $r('app.color.blueLine') })
        .padding({ left: 9, right: 9, top: 4, bottom: 4 }).borderRadius(16)
    }.width('100%').padding(14).borderRadius(18).backgroundColor($r('app.color.panel'))
      .border({ width: 0.6, color: item.waiting ? $r('app.color.orangeLine') : $r('app.color.line') })
      .onClick(() => this.onOpen(item.threadId))
  }

  /** 用图标和操作提示说明各类任务来自哪里，未连接时只提示先连接主机。 */
  @Builder
  private empty(icon: Resource, color: Resource, background: Resource, title: string, note: string) {
    Row({ space: 13 }) {
      this.taskIcon(icon, color, background)
      Column({ space: 5 }) {
        Text(title).fontSize(15).fontWeight(FontWeight.Medium).fontColor($r('app.color.text'))
        Text(this.transport ? note : '请先连接主机').fontSize(12).lineHeight(18).fontColor($r('app.color.hint'))
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
    }.width('100%').padding(15).backgroundColor($r('app.color.panel')).borderRadius(18)
      .border({ width: 0.5, color: $r('app.color.line') })
  }

  /** 点击标题编辑，开关单独响应，防止误触时同时打开表单。 */
  @Builder
  private scheduleRow(task: ScheduledTask) {
    Row({ space: 11 }) {
      if (task.blockedByPolicy || task.lastRunStatus === 'failed') {
        this.taskIcon($r('sys.symbol.exclamationmark_circle'), $r('app.color.orange'), $r('app.color.warning'))
      } else {
        this.taskIcon($r('sys.symbol.clock'), task.enabled ? $r('app.color.violet') : $r('app.color.hint'),
          task.enabled ? $r('app.color.violetBg') : $r('app.color.tile'))
      }
      Column({ space: 5 }) {
        Text(task.title).fontSize(15).fontColor(task.enabled ? $r('app.color.text') : $r('app.color.muted'))
          .fontWeight(FontWeight.Bold)
          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(nextRun(task, this.snapshot.timeZone ?? '')).fontSize(12).lineHeight(18)
          .fontColor(task.blockedByPolicy || (task.schedule.type === 'once' && task.lastRunStatus === 'failed') ?
            $r('app.color.orange') : $r('app.color.hint'))
      }.alignItems(HorizontalAlign.Start).layoutWeight(1).padding({ top: 14, bottom: 14 })
        .onClick(() => this.edit(task.id))
      if (this.switching === task.id) {
        LoadingProgress().width(30).height(30).margin({ left: 10, right: 10 }).color($r('app.color.brand'))
      } else {
        Toggle({ type: ToggleType.Switch, isOn: task.enabled })
          .accessibilityText(task.title).enabled(!this.switching)
          .onChange((value: boolean) => { this.switchTask(task, value) })
      }
    }.width('100%').padding({ left: 14, right: 10 })
  }

  /** 主机调度列表独立加载，错误不影响上方的会话入口。 */
  @Builder
  private schedules() {
    Row() {
      Text('主机定时任务').fontSize(15).fontWeight(FontWeight.Medium).fontColor($r('app.color.muted'))
        .layoutWeight(1)
      Button({ type: ButtonType.Capsule }) {
        Row({ space: 4 }) {
          SymbolGlyph($r('sys.symbol.plus')).fontSize(13).fontColor([$r('app.color.blue')])
          Text('新建').fontSize(13).fontWeight(FontWeight.Medium).fontColor($r('app.color.blue'))
        }
      }.height(33).padding({ left: 12, right: 12 }).backgroundColor($r('app.color.tint'))
        .enabled(!this.loading && !this.streamError && !this.switching).onClick(() => this.edit(''))
    }.width('100%').height(34).padding({ left: 5, right: 2 })
    if (this.loading) {
      LoadingRows()
    } else if (this.streamError) {
      Row({ space: 10 }) {
        Text(this.streamError).fontSize(14).fontColor($r('app.color.muted')).layoutWeight(1)
        if (this.transport) {
          Chip({ label: '重试', action: () => this.connect() })
        }
      }.width('100%').padding(16).borderRadius(18).backgroundColor($r('app.color.panel'))
    } else {
      if (this.actionError) {
        Text(this.actionError).fontSize(13).fontColor($r('app.color.red')).width('100%')
      }
      if (this.snapshot.tasks.length > 0) {
        Column() {
          ForEach(this.snapshot.tasks, (task: ScheduledTask, index: number) => {
            if (index > 0) {
              Divider().color($r('app.color.line')).strokeWidth(0.5).margin({ left: 63, right: 14 })
            }
            this.scheduleRow(task)
          }, (task: ScheduledTask, index: number) => taskRowKey(task, index))
        }.width('100%').backgroundColor($r('app.color.panel')).borderRadius(18)
          .border({ width: 0.5, color: $r('app.color.line') })
      } else {
        this.empty($r('sys.symbol.clock'), $r('app.color.violet'), $r('app.color.violetBg'),
          '还没有定时任务', '点「新建」让电脑定时执行任务')
      }
    }
  }

  /** 标题与主机、时区分开对齐，长名称不会挤压输入区域。 */
  @Builder
  private fieldLabel(icon: Resource, title: string, note: string) {
    Row({ space: 7 }) {
      SymbolGlyph(icon).fontSize(15).fontColor([$r('app.color.muted')])
      Text(title).fontSize(14).fontWeight(FontWeight.Medium).fontColor($r('app.color.text'))
      Text(note).layoutWeight(1).textAlign(TextAlign.End).fontSize(12).fontColor($r('app.color.hint'))
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
    }.height(22).width('100%')
  }

  /** 已绑定的任务继续使用原项目和工作区，新建时可选择主机项目。 */
  @Builder
  private destination() {
    this.fieldLabel($r('sys.symbol.folder'), '项目', '')
    if (this.original) {
      Text(this.shell.projects.find((item: Project) => item.id === this.projectId)?.name ?? this.projectId)
        .width('100%').padding(12).fontSize(15).fontColor($r('app.color.text'))
        .backgroundColor($r('app.color.surface')).borderRadius(14)
    } else if (this.shell.projects.length) {
      Select(this.shell.projects.map((item: Project): SelectOption => { return { value: item.name } }))
        .selected(this.shell.projects.findIndex((item: Project) => item.id === this.projectId))
        .value(this.shell.projects.find((item: Project) => item.id === this.projectId)?.name ?? '请选择项目')
        .width('100%').font({ size: 15 }).fontColor($r('app.color.text')).backgroundColor($r('app.color.surface'))
        .onSelect((index: number) => { this.projectId = this.shell.projects[index].id })
      Text('在项目根目录新建会话，需审批的操作会等待确认。')
        .width('100%').fontSize(12).fontColor($r('app.color.muted'))
    } else {
      Text('主机上暂无可用项目').width('100%').fontSize(14).fontColor($r('app.color.muted'))
    }
    Divider().strokeWidth(0.5).color($r('app.color.line')).margin({ top: 3, bottom: 3 })
    this.fieldLabel($r('sys.symbol.message_on_message'), this.original?.threadId ? '绑定会话' : '服务商与模型', '')
    if (this.original?.threadId) {
      Text(this.shell.threads.find((item: Thread) => item.id === this.original?.threadId)?.title ?? '原会话')
        .width('100%').fontSize(15).fontColor($r('app.color.text'))
      Text('执行时沿用该会话的模型与权限').width('100%').fontSize(12).fontColor($r('app.color.muted'))
    } else if (this.shell.models.length) {
      Select(this.shell.models.map((item: ModelChoice): SelectOption => { return { value: this.modelName(item) } }))
        .selected(this.modelIndex())
        .value(this.modelIndex() >= 0 ? this.modelName(this.shell.models[this.modelIndex()]) :
          this.model ? this.provider + ' · ' + this.model + '（未列出）' : '请选择模型')
        .width('100%').font({ size: 15 }).fontColor($r('app.color.text')).backgroundColor($r('app.color.surface'))
        .onSelect((index: number) => {
          const selected = this.shell.models[index]
          this.provider = selected.provider
          this.model = selected.model
        })
    } else {
      Text(this.model ? this.provider + ' · ' + this.model : '主机上暂无可用模型')
        .width('100%').fontSize(14).fontColor($r('app.color.muted'))
    }
  }

  /** 三种计划等宽排布，切换时只改变选中背景。 */
  @Builder
  private scheduleOption(value: string, title: string) {
    Text(title).layoutWeight(1).textAlign(TextAlign.Center).height(34).borderRadius(17)
      .fontSize(13).fontWeight(FontWeight.Medium)
      .fontColor(this.kind === value ? $r('app.color.segText') : $r('app.color.muted'))
      .backgroundColor(this.kind === value ? $r('app.color.segActive') : Color.Transparent)
      .onClick(() => { this.kind = value })
  }

  /** 固定时间由主机按当地日历解释，间隔和单次执行各使用自己的输入格式。 */
  @Builder
  private timing() {
    this.fieldLabel($r('sys.symbol.clock'), '执行计划', this.snapshot.timeZone || '主机时区未上报')
    if (this.kind === 'webhook') {
      Text('Webhook 触发，沿用主机上的触发配置').fontSize(14).fontColor($r('app.color.muted')).width('100%')
    } else {
      Row({ space: 2 }) {
        this.scheduleOption('fixed_time', '固定时间')
        this.scheduleOption('interval', '间隔')
        this.scheduleOption('once', '仅一次')
      }.width('100%').padding(3).borderRadius(20).backgroundColor($r('app.color.seg'))
      if (this.kind === 'fixed_time') {
        Row({ space: 5 }) {
          ForEach(this.week, (label: string, day: number) => {
            Button(label, { type: ButtonType.Capsule }).layoutWeight(1).height(38).padding(0).fontSize(14)
              .fontColor(this.weekdays.includes(day) ? Color.White : $r('app.color.text'))
              .backgroundColor(this.weekdays.includes(day) ? $r('app.color.brand') : $r('app.color.surface'))
              .accessibilityText('周' + label + (this.weekdays.includes(day) ? ' 已选' : ' 未选'))
              .onClick(() => this.toggleDay(day))
          }, (label: string) => label)
        }.width('100%')
        Row({ space: 10 }) {
          Text('主机时间').fontSize(14).fontColor($r('app.color.muted'))
          TextInput({ text: this.time, placeholder: '09:00' }).layoutWeight(1).fontSize(15)
            .fontColor($r('app.color.text')).backgroundColor($r('app.color.surface')).maxLength(5)
            .onChange((value: string) => { this.time = value })
        }.width('100%')
      } else if (this.kind === 'interval') {
        Row({ space: 10 }) {
          Text('每隔').fontSize(14).fontColor($r('app.color.muted'))
          TextInput({ text: this.minutes, placeholder: '60' }).layoutWeight(1).fontSize(15).type(InputType.Number)
            .fontColor($r('app.color.text')).backgroundColor($r('app.color.surface'))
            .onChange((value: string) => { this.minutes = value })
          Text('分钟').fontSize(14).fontColor($r('app.color.muted'))
        }.width('100%')
        if (this.original?.schedule.everyMs && this.original.schedule.everyMs < 60000) {
          Text('原任务间隔不足 1 分钟，保存时需调整为至少 1 分钟。')
            .fontSize(12).fontColor($r('app.color.muted')).width('100%')
        }
      } else if (this.kind === 'once') {
        Text('手机时间（年-月-日 时:分）').width('100%').fontSize(13).fontColor($r('app.color.muted'))
        TextInput({ text: this.once, placeholder: '2027-01-31 09:00' }).fontSize(15)
          .fontColor($r('app.color.text')).backgroundColor($r('app.color.surface'))
          .onChange((value: string) => { this.once = value })
      }
    }
    Divider().strokeWidth(0.5).color($r('app.color.line'))
    Row() {
      Text('启用任务').fontSize(15).fontColor($r('app.color.text')).layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: this.formEnabled }).accessibilityText('启用任务')
        .onChange((value: boolean) => { this.formEnabled = value })
    }.width('100%').padding({ left: 2, right: 2 })
  }

  /** 新建和编辑共用表单，删除只在确认后发出，错误与保存按钮保持可见。 */
  @Builder
  private editor() {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        Chip({ label: '取消', disabled: this.saving, action: () => { this.editing = false } })
        Text(this.original ? '编辑定时任务' : '新建定时任务').layoutWeight(1).textAlign(TextAlign.Center)
          .fontSize(17).fontWeight(FontWeight.Bold).fontColor($r('app.color.text')).maxLines(1)
        Chip({ label: this.saving ? '提交中' : '保存', active: true,
          disabled: this.loading || this.saving || this.confirmDelete || !!this.streamError, action: () => this.save() })
      }.width('100%').constraintSize({ maxWidth: 620 })
      if (this.formError || this.streamError) {
        Text(this.streamError || this.formError).width('100%').fontSize(13).fontColor($r('app.color.red'))
      }
      Scroll() {
        Column({ space: 13 }) {
          Column({ space: 10 }) {
            this.fieldLabel($r('sys.symbol.doc_text'), '任务名称', this.host)
            TextInput({ text: this.title, placeholder: '例如 每日依赖巡检' }).fontSize(15).borderRadius(13)
              .fontColor($r('app.color.text')).backgroundColor($r('app.color.surface'))
              .onChange((value: string) => { this.title = value })
            this.fieldLabel($r('sys.symbol.code'), '执行指令', '')
            TextArea({ text: this.prompt, placeholder: '描述每次执行时要完成的工作' }).height(104).fontSize(15)
              .fontColor($r('app.color.text')).backgroundColor($r('app.color.surface')).borderRadius(13)
              .onChange((value: string) => { this.prompt = value })
          }.width('100%').padding(15).borderRadius(19).backgroundColor($r('app.color.panel'))
            .border({ width: 0.6, color: $r('app.color.line') })
          Column({ space: 12 }) { this.timing() }
            .width('100%').padding(15).borderRadius(19).backgroundColor($r('app.color.panel'))
            .border({ width: 0.6, color: $r('app.color.line') })
          Column({ space: 10 }) { this.destination() }
            .width('100%').padding(15).borderRadius(19).backgroundColor($r('app.color.panel'))
            .border({ width: 0.6, color: $r('app.color.line') })
          if (this.original) {
            Divider().color($r('app.color.line')).margin({ top: 8, bottom: 5 })
            if (this.confirmDelete) {
              Text('确定从主机删除此任务？删除后无法恢复。')
                .width('100%').fontSize(14).fontColor($r('app.color.red'))
              Row({ space: 10 }) {
                Chip({ label: '保留任务', action: () => { this.confirmDelete = false } })
                Chip({ label: '确认删除', danger: true, disabled: this.loading || !!this.streamError, action: () => { this.submit(true) } })
              }
            } else {
              Chip({ label: '删除任务', danger: true, action: () => { this.confirmDelete = true } })
            }
          }
        }.width('100%').padding({ bottom: 26, top: 4 }).enabled(!this.saving)
      }.width('100%').constraintSize({ maxWidth: 620 }).layoutWeight(1).scrollBar(BarState.Off)
    }.width('100%').height('100%').padding(16)
  }

  /** 会话和后台工作共用组头。数量贴近标题，保持与定时任务操作区相同的高度。 */
  @Builder
  private workGroup(background: boolean) {
    Column({ space: 9 }) {
      Row({ space: 8 }) {
        Text(background ? '后台运行中' : '活跃会话').fontSize(15).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.muted'))
        Text((background ? this.work.background.length : this.work.threads.length) + ' 项')
          .fontSize(11).fontColor($r('app.color.muted')).backgroundColor($r('app.color.tile'))
          .padding({ left: 8, right: 8, top: 3, bottom: 3 }).borderRadius(11)
      }.height(34).width('100%').padding({ left: 5 })
      if (background ? this.work.background.length > 0 : this.work.threads.length > 0) {
        ForEach(background ? this.work.background : this.work.threads, (item: Activity) => {
          this.activityCard(item, background)
        }, (item: Activity) => JSON.stringify(item))
      } else if (background) {
        this.empty($r('sys.symbol.bolt'), $r('app.color.info'), $r('app.color.infoBg'),
          '暂无后台任务', '后台命令和子任务会显示在这里')
      } else {
        this.empty($r('sys.symbol.message_on_message'), $r('app.color.blue'), $r('app.color.tint'),
          '暂无活跃会话', '运行中或等待你处理的会话会显示在这里')
      }
    }.width('100%')
  }

  /** 宽屏左侧聚合实时工作，右侧管理调度。窄屏保留原有的三组阅读顺序。 */
  @Builder
  private taskGroups() {
    if (this.wide) {
      Row({ space: 20 }) {
        Column({ space: 19 }) {
          this.workGroup(true)
          this.workGroup(false)
        }.layoutWeight(1)
        Column({ space: 9 }) { this.schedules() }.layoutWeight(1)
      }.width('100%').alignItems(VerticalAlign.Top)
    } else {
      this.workGroup(true)
      Column({ space: 9 }) { this.schedules() }.width('100%')
      this.workGroup(false)
    }
    if (this.work.background.length || this.work.threads.length) {
      Row({ space: 6 }) {
        SymbolGlyph($r('sys.symbol.info_circle')).fontSize(13).fontColor([$r('app.color.hint')])
        Text('退出手机客户端不会中断主机任务').fontSize(12).fontColor($r('app.color.hint'))
      }.width('100%').justifyContent(FlexAlign.Center)
    }
  }

  /** 滚动时保留主机状态，标题区域不绘制额外的背景。 */
  @Builder
  private header() {
    Row({ space: 12 }) {
      Text('主机任务').layoutWeight(1).fontSize(this.wide ? 24 : 22).fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text'))
      if (this.client.ui.members.length > 1) {
        HostBadge({ client: this.client, locked: this.editing || !!this.switching })
      } else {
        GlassPanel({ radius: 18, listTitle: true }) {
          Row({ space: 7 }) {
            Row().width(8).height(8).borderRadius(4)
              .backgroundColor(this.transport ? $r('app.color.green') : $r('app.color.hint'))
            Text(this.host || '未连接').fontSize(13).fontWeight(FontWeight.Medium).fontColor($r('app.color.text'))
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).constraintSize({ maxWidth: this.wide ? 260 : 116 })
          }.padding({ left: 13, right: 13, top: 8, bottom: 8 })
        }
      }
    }.width('100%').constraintSize({ maxWidth: 1200 }).padding({ left: 4, right: 4, top: this.wide ? 22 : 14 })
  }

  /** 三个任务分组保留原有滚动尾距。 */
  @Builder
  private taskBody() {
    Column({ space: 17 }) { this.taskGroups() }.width('100%').constraintSize({ maxWidth: 1200 })
      .padding({ bottom: this.wide ? 24 : 96 })
  }

  /** 编辑表单独立于任务列表的滚动状态。 */
  build() {
    ScrollTitlePage({ header: (): void => this.header(), content: (): void => this.taskBody() })
      .width('100%').height('100%').padding({ left: this.wide ? 26 : 15, right: this.wide ? 26 : 15 })
      .onAreaChange((_old: Area, area: Area) => { this.wide = Number(area.width) >= 740 })
      .bindSheet(this.editing, this.editor(), {
        height: SheetSize.LARGE, width: this.wide ? 524 : undefined, showClose: false, dragBar: false, backgroundColor: $r('app.color.bg'),
        onWillDismiss: (action: DismissSheetAction) => {
          if (!this.saving) action.dismiss()
        },
        onDisappear: () => { this.editing = false }
      })
  }
}
