import { common } from '@kit.AbilityKit'
import { picker } from '@kit.CoreFileKit'
import { taskpool } from '@kit.ArkTS'
import { downloadWorkspaceAsset } from './Download'
import { Client } from '../model/Client'
import { Transport } from '../protocol/Transport'
import { DiffRow, FileEntry, Quota, readDirectory, readDiff, fileDownloadUrl, readFile, readQuota, readTurns, watchGit } from './WorkspaceData'
import { ChatAttachment } from '../attachments/Upload'
import { AttachmentPreview } from '../attachments/AttachmentPreview'
import { RemotePreview } from './RemotePreview'
import { IconBtn } from '../components/Shared'

/** 独立工作区。手机和折叠屏以全页打开，平板可嵌入会话右侧。 */
@ComponentV2
export struct Workspace {
  @Param @Require vm: Client
  @Param transport: Transport | null = null
  @Param threadId: string = ''
  @Param cwd: string = ''
  @Param status: string = 'online'
  @Param running: boolean = false
  @Param checkpointSequence: number = 0
  @Param compact: boolean = false
  // md 抽屉点选即回填引用。手机和宽屏仍先选中，再按按钮确认。
  @Param drawer: boolean = false
  @Param initialTab: string = ''
  @Param filePath: string = ''
  @Param lineNumber: number = 0
  @Event onClose: () => void = () => {}
  @Event onBackHandler: (handler?: () => boolean) => void = () => {}
  @Event onFeedback: (text: string) => void = () => {}

  @Local private tab: number = 0
  @Local private scope: number = 0
  @Local private git: string = ''
  @Local private busy: boolean = false
  @Local private error: string = ''
  @Local private notice: string = ''
  @Local private turns: number[] = []
  @Local private turn: number = 0
  // 保留主机原始补丁，折叠仅影响列表的可见行，不重新编号。
  private patch: DiffRow[] = []
  @Local private rows: DiffRow[] = []
  @Local private folded: Set<string> = new Set()
  @Local private changingWhitespace: boolean = false
  private diffScroller: Scroller = new Scroller()
  private firstRow: number = 0
  private rowRevision: number = 0
  // 只统计主机实际返回的 Diff，不将工作区的未提交数量当作本轮文件数。
  @Local private changedFiles: number = 0
  @Local private added: number = 0
  @Local private removed: number = 0
  @Local private selected: number = -1
  @Local private directory: string = ''
  @Local private query: string = ''
  @Local private entries: FileEntry[] = []
  @Local private file: string = ''
  @Local private media: ChatAttachment | null = null
  @Local private lines: string[] = []
  @Local private highlight: number = 0
  @Local private saving: boolean = false
  @Local private quota: Quota[] = []

  private tabs: string[] = ['Diff', '文件', '网页', '用量']
  private tabIcons: Resource[] = [$r('sys.symbol.code'), $r('sys.symbol.folder'),
    $r('sys.symbol.worldclock'), $r('sys.symbol.histogram')]
  private ranges: string[] = ['本轮', '累计', '工作区']
  private codeScroller: Scroller = new Scroller()
  private unsubscribe: (() => void) | undefined = undefined
  private searchTimer: number = -1
  // 合并相邻的轮次结束、检查点落库事件，不轮询主机。
  private diffTimer: number = -1
  // 切换主机、目录或筛选项后，原请求只允许自行结束。
  private epoch: number = 0

  /** 工作区标题只显示末级目录，文件页可查看实际路径。 */
  @Computed
  get project(): string {
    return this.cwd.replace(/[\\/]+$/, '').split(/[\\/]/).pop() || ''
  }

  /** watchGit 只在主机确认仓库状态后附加计数，未收到或读取失败均不当作零。 */
  @Computed
  get uncommitted(): number {
    const match = / · (\d+) 个未提交$/.exec(this.git)
    return match ? Number(match[1]) : -1
  }

  /** 原样保留分支名、分离 HEAD 或不可用提示。 */
  @Computed
  get refName(): string {
    return this.git.replace(/ · \d+ 个未提交$/, '')
  }

  /** 单独标注已检查的范围。没有检查点时不虚构轮次。 */
  @Computed
  get rangeName(): string {
    if (this.scope === 2) return '工作区'
    if (this.turn <= 0) return this.ranges[this.scope]
    return (this.scope === 1 ? '累计至第 ' : '第 ') + this.turn + ' 轮'
  }

  /** 启动当前项目状态订阅。 */
  aboutToAppear(): void {
    this.onBackHandler(() => this.back())
    this.openContext()
  }

  /** 面板销毁后终止订阅与延迟搜索。 */
  aboutToDisappear(): void {
    this.onBackHandler()
    this.epoch++
    clearTimeout(this.diffTimer)
    this.unsubscribe?.()
    clearTimeout(this.searchTimer)
  }

  /** 新主机或会话禁止沿用之前的代码、行号和 Git 状态。 */
  @Monitor('transport', 'threadId', 'cwd', 'filePath', 'lineNumber', 'initialTab')
  private openContext(): void {
    this.unsubscribe?.()
    this.unsubscribe = undefined
    this.git = ''
    this.tab = this.initialTab === 'quota' ? 3 : this.filePath ? 1 : this.initialTab === 'web' ? 2 :
      this.initialTab === 'files' ? 1 : 0
    this.scope = this.threadId ? 0 : 2
    this.media = null
    this.file = this.filePath
    this.highlight = this.lineNumber
    this.directory = ''
    this.query = ''
    this.turn = 0
    this.turns = []
    this.entries = []
    this.rows = []
    this.lines = []
    this.quota = []
    if (this.status === 'online') this.watchStatus()
    this.load()
  }

  /** 网络恢复时重新订阅 Git；离线期间终止过期回调，不再提交查阅请求。 */
  @Monitor('status')
  private onNetworkChange(): void {
    if (this.status === 'online') this.watchStatus()
    else {
      this.unsubscribe?.()
      this.unsubscribe = undefined
      this.git = ''
    }
    this.turns = []
    this.load()
  }

  /** 对话结束时刷新当前轮次，保留用户已选的历史轮次及尚未引用的代码行。 */
  @Monitor('running', 'checkpointSequence')
  private onRunChange(): void {
    clearTimeout(this.diffTimer)
    if (this.running || this.status !== 'online') return
    if (this.tab !== 0 || this.scope === 2) this.turns = []
    if (this.tab !== 0 || this.selected >= 0) return
    this.diffTimer = setTimeout(() => {
      if (this.tab === 0 && this.selected < 0 && !this.running && this.status === 'online') this.load(true)
    }, 250)
  }

  /** 独立处理 Git 读取权限，避免无 Git 权限时影响文件和用量。 */
  private watchStatus(): void {
    this.unsubscribe?.()
    const client = this.transport
    const cwd = this.cwd
    if (!client || !cwd) return
    try {
      this.unsubscribe = watchGit(client, cwd, (text: string) => {
        if (client === this.transport && cwd === this.cwd) this.git = text
      })
    } catch {
      this.git = 'Git 状态不可用'
    }
  }

  /** 从主机投影读取真实轮次，不按客户端可见消息数推算。 */
  private async loadChanges(client: Transport, epoch: number, refresh: boolean): Promise<void> {
    if (this.scope !== 2) {
      if (this.turns.length === 0 || refresh) {
        const turns = await readTurns(client, this.threadId)
        if (epoch !== this.epoch) return
        if (this.turn === this.turns[0] || !turns.includes(this.turn)) this.turn = turns[0] || 0
        this.turns = turns
      }
      if (!this.turn) {
        this.notice = '尚无已完成轮次的检查点，可切换至工作区'
        return
      }
    }
    const changes = await readDiff(client, this.threadId, this.cwd, this.scope, this.turn, this.vm.diffWhitespace)
    if (epoch !== this.epoch) return
    this.applyPatch(changes, false)
  }

  /** 统计始终覆盖完整补丁。切换空白策略时沿用已经手动展开和折叠的文件。 */
  private applyPatch(changes: DiffRow[], keep: boolean): void {
    const folded = new Set<string>()
    const existing = new Set<string>()
    if (keep) {
      for (const row of this.patch) {
        if (row.kind === 'file') existing.add(row.path)
      }
    }
    let count = 0
    let added = 0
    let removed = 0
    for (const change of changes) {
      if (change.kind !== 'file') continue
      if (existing.has(change.path) ? this.folded.has(change.path) : this.vm.foldDiff) folded.add(change.path)
      count++
      added += change.additions
      removed += change.deletions
    }
    this.changedFiles = count
    this.added = added
    this.removed = removed
    this.patch = changes
    this.notice = changes.length ? '' : this.rangeName + '没有代码改动'
    this.showFiles(folded, keep)
  }

  /** 选中项仅对原列表位置有效，重排前撤销。优先回到同文件的原行，否则定位文件头。 */
  private showFiles(folded: Set<string>, keep: boolean): void {
    const anchor = keep ? this.rows[this.firstRow] : undefined
    this.selected = -1
    this.folded = folded
    const revision = ++this.rowRevision
    this.rows = folded.size ? this.patch.filter(row => row.kind === 'file' || !folded.has(row.path)) : this.patch
    if (!anchor || !this.rows.length) return
    let index = this.rows.findIndex(row => row.path === anchor.path && row.kind === anchor.kind &&
      row.number === anchor.number && row.text === anchor.text)
    if (index < 0) index = this.rows.findIndex(row => row.kind === 'file' && row.path === anchor.path)
    const target = index < 0 ? Math.min(this.firstRow, this.rows.length - 1) : index
    const epoch = this.epoch
    setTimeout(() => {
      if (epoch === this.epoch && revision === this.rowRevision) {
        this.diffScroller.scrollToIndex(target, false, ScrollAlign.START)
      }
    }, 16)
  }

  /** 单文件切换只更新本次打开的折叠状态。 */
  private toggleFile(path: string): void {
    const folded = new Set(this.folded)
    if (folded.has(path)) folded.delete(path)
    else folded.add(path)
    this.showFiles(folded, true)
  }

  /** 先取新补丁再提交偏好。失败保持旧模式和内容，切换环境、轮次后忽略旧响应。 */
  private async changeWhitespace(mode: string): Promise<void> {
    const client = this.transport
    if (!client || this.tab !== 0 || this.status !== 'online' || this.busy || this.changingWhitespace ||
      mode === this.vm.diffWhitespace) return
    if (this.scope === 2 ? !this.cwd : !this.turn) {
      this.vm.setDiffWhitespace(mode)
      return
    }
    const epoch = this.epoch
    this.changingWhitespace = true
    this.selected = -1
    try {
      const changes = await readDiff(client, this.threadId, this.cwd, this.scope, this.turn, mode)
      if (epoch !== this.epoch) return
      this.vm.setDiffWhitespace(mode)
      this.error = ''
      this.applyPatch(changes, true)
    } catch {
      if (epoch === this.epoch) {
        if (this.error) this.error = '空白设置未生效，请重新加载差异'
        else this.notice = '空白设置未生效，已保留原有差异'
      }
    } finally {
      if (epoch === this.epoch) this.changingWhitespace = false
    }
  }

  /** 返回目录时保留原搜索词；从消息链接打开文件时自动定位。 */
  private async loadFiles(client: Transport, epoch: number): Promise<void> {
    if (this.file) {
      if (this.supportsPreview() && !/\.html?$/i.test(this.file)) {
        this.notice = '可在预览中查看此文件或下载到手机'
        this.preview()
        return
      }
      const body = await readFile(client, this.cwd, this.file)
      if (epoch !== this.epoch) return
      this.lines = body.contents.split(/\r?\n/)
      if (body.truncated) this.notice = '文件较大，主机仅返回部分内容'
      if (!body.contents.length) this.notice = '空文件'
      if (this.highlight > this.lines.length) this.notice = '目标行不在返回内容中'
      return
    }
    const result = await readDirectory(client, this.cwd, this.directory, this.query)
    if (epoch !== this.epoch) return
    this.entries = result.entries
    if (!result.entries.length) this.notice = this.query ? '没有匹配的文件' : '目录为空'
    if (result.truncated) this.notice = '仅显示部分结果，请输入更精确的文件名'
  }

  /** 每次只请求当前选项卡，保留读文件失败时的原始字节下载入口。 */
  private async load(refresh: boolean = false): Promise<void> {
    clearTimeout(this.diffTimer)
    const epoch = ++this.epoch
    clearTimeout(this.searchTimer)
    this.error = ''
    this.notice = ''
    this.selected = -1
    this.changingWhitespace = false
    this.firstRow = 0
    this.patch = []
    this.rows = []
    this.lines = []
    this.entries = []
    this.quota = []
    this.busy = false
    const client = this.transport
    if (!client || this.status !== 'online') {
      this.media = null
      this.notice = '请先连接主机'
      return
    }
    if (this.tab === 2) return
    if (this.tab === 0 && this.scope !== 2 && !this.threadId) {
      this.notice = '请先打开会话'
      return
    }
    if (!this.cwd && (this.tab === 1 || (this.tab === 0 && this.scope === 2))) {
      this.notice = '请先选择项目目录'
      return
    }
    this.busy = true
    try {
      if (this.tab === 0) {
        await this.loadChanges(client, epoch, refresh)
      } else if (this.tab === 1) {
        await this.loadFiles(client, epoch)
      } else if (this.tab === 3) {
        const quota = await readQuota(client, refresh)
        if (epoch !== this.epoch) return
        this.quota = quota
        if (!quota.length) this.notice = '主机没有启用的服务商'
      }
    } catch (e) {
      if (epoch === this.epoch) this.error = (e as Error).message || '读取失败，请重试'
    } finally {
      if (epoch === this.epoch) this.busy = false
    }
  }

  /** 只对当前输入的最后一次修改发请求。 */
  private search(value: string): void {
    this.query = value
    this.epoch++
    this.busy = true
    clearTimeout(this.searchTimer)
    this.searchTimer = setTimeout((): void => { this.load() }, 300)
  }

  /** 选定目的地后再申请临时签名，避免用户选目录时资源地址过期。 */
  private async download(): Promise<void> {
    const client = this.transport
    const file = this.file
    const epoch = this.epoch
    if (!client || !file || this.saving) return
    this.saving = true
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext
      const options = new picker.DocumentSaveOptions()
      options.newFileNames = [file.split(/[\\/]/).pop() || 'download']
      const uris = await new picker.DocumentViewPicker(context).save(options)
      if (!uris.length || epoch !== this.epoch) return
      const url = await fileDownloadUrl(client, this.cwd, this.threadId, file)
      if (epoch !== this.epoch) return
      const cache = context.cacheDir + '/workspace-' + Date.now() + '.part'
      await taskpool.execute(new taskpool.Task(downloadWorkspaceAsset, url, cache, uris[0]), taskpool.Priority.LOW)
      if (epoch === this.epoch) this.getUIContext().getPromptAction().showToast({ message: '已保存到手机' })
    } catch {
      if (epoch === this.epoch) this.getUIContext().getPromptAction().showToast({ message: '文件未保存，请检查主机连接和保存位置' })
    } finally {
      this.saving = false
    }
  }

  /** 将所选行和轮次带入输入框，由用户确认后发送。 */
  private quoteRow(): void {
    const row = this.rows[this.selected]
    if (!row || !row.number) return
    const scope = this.scope === 2 ? '工作区未提交改动' :
      (this.scope === 1 ? '累计至第 ' : '第 ') + this.turn + ' 轮'
    this.onFeedback('[' + scope + ' · ' + row.path + ' · ' + (row.kind === 'del' ? '原文件 ' : '') +
      'L' + row.number + ']\n' + row.text + '\n')
    this.selected = -1
  }

  /** 仅为会话内的受支持文件提供媒体预览，源码仍可通过文件页直接查看。 */
  private supportsPreview(): boolean {
    return !!this.threadId && /\.(png|jpe?g|webp|gif|bmp|heic|avif|mp4|mov|m4v|webm|mkv|pdf|html?)$/i.test(this.file)
  }

  /** 使用和对话内附件相同的主机签名与系统查看器。 */
  private preview(): void {
    if (!this.supportsPreview()) return
    this.media = { id: this.file, name: this.file.split('/').pop() || this.file, mimeType: '',
      sizeBytes: 0, type: 'file', threadId: this.threadId, path: this.file }
  }

  /** 媒体文件直接打开预览，关闭时返回来源目录。HTML 由源文件页主动打开，返回后保留代码。 */
  private closePreview(): void {
    this.media = null
    if (this.file && !/\.html?$/i.test(this.file)) this.up()
  }

  /** 系统返回先退出预览和文件浏览层级，根目录才交给页面关闭工作区。 */
  private back(): boolean {
    if (this.media) this.closePreview()
    else if (this.tab === 1 && (this.file || this.query || this.directory)) this.up()
    else return false
    return true
  }

  /** 返回目录或上一级，搜索结果优先返回搜索列表。 */
  private up(): void {
    if (this.file) {
      this.file = ''
      this.highlight = 0
    } else if (this.query) {
      this.query = ''
    } else {
      this.directory = this.directory.split('/').slice(0, -1).join('/')
    }
    this.load()
  }

  /** 打开项目相对路径。 */
  private openEntry(entry: FileEntry): void {
    if (entry.kind === 'directory') {
      this.directory = entry.path
    } else {
      this.file = entry.path
      this.highlight = 0
    }
    this.load()
  }

  /** 切换筛选后继续使用原有的加载、失效与选中行清理逻辑。 */
  private switchView(index: number, isScope: boolean): void {
    if ((isScope ? this.scope : this.tab) === index) return
    if (isScope) this.scope = index
    else this.tab = index
    this.load()
  }

  /** 选中分段为浅色底，右侧窄栏省略一级图标，保证每个标签都有足够宽度。 */
  @Builder
  private segments(values: string[], isScope: boolean) {
    Row({ space: 2 }) {
      ForEach(values, (value: string, index: number) => {
        Row({ space: 5 }) {
          if (!isScope && !this.compact) {
            SymbolGlyph(this.tabIcons[index]).fontSize(16)
              .fontColor([this.tab === index ? $r('app.color.segText') : $r('app.color.muted')])
          }
          Text(value).fontSize(isScope ? 13 : 14).maxLines(1).minFontSize(11).maxFontSize(isScope ? 13 : 14)
            .fontWeight(index === (isScope ? this.scope : this.tab) ? FontWeight.Bold : FontWeight.Medium)
            .fontColor(index === (isScope ? this.scope : this.tab) ? $r('app.color.segText') : $r('app.color.muted'))
        }.height(isScope ? 29 : 35).layoutWeight(1).justifyContent(FlexAlign.Center).borderRadius(18)
          .backgroundColor(index === (isScope ? this.scope : this.tab) ? $r('app.color.segActive') : Color.Transparent)
          .shadow({ radius: 4, color: index === (isScope ? this.scope : this.tab) ? $r('app.color.shadow') : Color.Transparent, offsetY: 1 })
          .accessibilityText(value).accessibilitySelected(index === (isScope ? this.scope : this.tab))
          .onClick(() => this.switchView(index, isScope))
      }, (value: string) => value)
    }.padding(3).width('100%').borderRadius(22).backgroundColor($r('app.color.seg'))
  }

  /** 真实 Git 分支与未提交数分开展示，长分支名不压缩右侧计数。 */
  @Builder
  private gitStatus() {
    Row({ space: 5 }) {
      if (this.uncommitted >= 0) {
        SymbolGlyph($r('sys.symbol.connection')).fontSize(13).fontColor([$r('app.color.hint')])
      }
      Text(this.refName).fontColor($r('app.color.muted')).fontSize(12)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).flexShrink(1)
      if (this.uncommitted >= 0) {
        Text(this.uncommitted > 0 ? this.uncommitted + ' 个未提交' : '无未提交')
          .fontSize(11).fontWeight(FontWeight.Medium).maxLines(1)
          .fontColor(this.uncommitted > 0 ? $r('app.color.orange') : $r('app.color.green'))
          .padding({ left: 7, right: 7, top: 2, bottom: 2 })
          .backgroundColor(this.uncommitted > 0 ? $r('app.color.warning') : $r('app.color.success'))
          .border({ width: 0.5, color: this.uncommitted > 0 ? $r('app.color.orangeLine') : $r('app.color.greenLine') })
          .borderRadius(12)
      }
    }.width('100%').justifyContent(FlexAlign.Center)
  }

  /** 空白策略作用于工作区、本轮和累计三种范围。 */
  @Builder
  private whitespaceOption(mode: string, title: string) {
    MenuItem({ content: title, labelInfo: this.vm.diffWhitespace === mode ? '✓' : '' })
      .contentFont({ weight: this.vm.diffWhitespace === mode ? FontWeight.Bold : FontWeight.Regular })
      .labelFont({ weight: this.vm.diffWhitespace === mode ? FontWeight.Bold : FontWeight.Regular })
      .accessibilitySelected(this.vm.diffWhitespace === mode)
      .onClick(() => this.changeWhitespace(mode))
  }

  /** 在工作区直接调整空白策略，无需退出当前会话。 */
  @Builder
  private diffMenu() {
    Menu() {
      MenuItemGroup({ header: '空白变化' }) {
        this.whitespaceOption('host', '跟随主机')
        this.whitespaceOption('ignore', '忽略空白')
        this.whitespaceOption('show', '显示空白')
      }
    }
  }

  /** 返回和刷新放在标题两侧，网页页签由预览自身处理刷新。 */
  @Builder
  private header() {
    Row({ space: 8 }) {
      IconBtn({ icon: this.compact ? $r('sys.symbol.xmark') : $r('sys.symbol.chevron_left'),
        label: this.compact ? '收起工作区' : '返回', diameter: this.compact ? 34 : 38, action: () => this.onClose() })
      Column({ space: 3 }) {
        Text(this.project ? '工作区 · ' + this.project : '工作区').fontColor($r('app.color.text'))
          .fontSize(this.compact ? 15 : 17).fontWeight(FontWeight.Bold).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.git) {
          this.gitStatus()
        }
      }.layoutWeight(1)
      if (this.tab === 0) {
        if (this.changingWhitespace) {
          LoadingProgress().width(30).height(30).color($r('app.color.muted'))
        } else {
          Row() {
            SymbolGlyph($r('sys.symbol.ellipsis_circle')).fontSize(20).fontColor([$r('app.color.text')])
          }.width(34).height(34).justifyContent(FlexAlign.Center).accessibilityText('差异显示设置')
            .enabled(!this.busy && this.status === 'online').bindMenu(this.diffMenu(), { placement: Placement.BottomRight })
        }
      }
      if (this.tab !== 2) {
        IconBtn({ icon: $r('sys.symbol.arrow_clockwise'), label: '刷新', diameter: this.compact ? 34 : 38,
          action: () => {
            this.watchStatus()
            this.load(true)
          } })
      } else {
        Row().width(this.compact ? 34 : 38)
      }
    }.width('100%').constraintSize({ minHeight: 44 })
    this.segments(this.tabs, false)
  }

  /** 轮次和范围放入同一行，窄栏优先保证范围切换完整可见。 */
  @Builder
  private diffTools() {
    Row({ space: 8 }) {
      if (this.scope !== 2 && this.turns.length) {
        Select(this.turns.map((turn: number): SelectOption => ({ value: '第 ' + turn + ' 轮' })))
          .font({ size: 13, weight: FontWeight.Medium }).selected(this.turns.indexOf(this.turn))
          .value('第' + this.turn + '轮').space(5).padding({ left: 10, right: 10 })
          .fontColor($r('app.color.text')).backgroundColor($r('app.color.chip'))
          .height(35).width(this.compact ? 100 : 106).borderRadius(18).border({ width: 0.6, color: $r('app.color.line') })
          .onSelect((index: number) => {
            this.turn = this.turns[index]
            this.load()
          })
      } else {
        Text('对比范围').fontSize(13).fontColor($r('app.color.muted')).padding({ left: 6 })
          .width(this.compact ? 76 : 106)
      }
      Column() {
        this.segments(this.ranges, true)
      }.layoutWeight(1)
    }.width('100%')
    if (!this.busy && this.rows.length > 0) {
      Row({ space: 8 }) {
        Text(this.changedFiles + ' 个文件').fontSize(13).fontColor($r('app.color.text')).fontWeight(FontWeight.Medium)
        Text('+' + this.added).fontSize(12).fontColor($r('app.color.green')).fontWeight(FontWeight.Bold)
        Text('−' + this.removed).fontSize(12).fontColor($r('app.color.red')).fontWeight(FontWeight.Bold)
        Blank()
        Text(this.threadId ? (this.drawer ? '点行填入草稿' : '点选行引用') : '只读').fontSize(12).fontColor($r('app.color.hint'))
      }.width('100%').padding({ left: 4, right: 4 })
    }
  }

  /** 缩进与代码行对齐；旧文件的被删行与新增行使用不同色系。 */
  @Builder
  private diffRow(row: DiffRow, index: number) {
    if (row.kind === 'file') {
      Row({ space: 6 }) {
        SymbolGlyph(this.folded.has(row.path) ? $r('sys.symbol.chevron_right') : $r('sys.symbol.chevron_down'))
          .fontSize(13).fontColor([$r('app.color.muted')])
        Column({ space: 2 }) {
          Text(row.path).fontSize(13).fontColor($r('app.color.text')).fontWeight(FontWeight.Bold)
            .wordBreak(WordBreak.BREAK_ALL)
          if (row.text) {
            Text(row.text).fontSize(11).fontColor($r('app.color.hint'))
          }
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        Text('+' + row.additions).fontSize(12).fontColor($r('app.color.green'))
        Text('−' + row.deletions).fontSize(12).fontColor($r('app.color.red'))
      }.width('100%').padding(12).backgroundColor($r('app.color.panel'))
        .accessibilityText((this.folded.has(row.path) ? '展开 ' : '折叠 ') + row.path)
        .onClick(() => this.toggleFile(row.path))
    } else {
      Row({ space: 6 }) {
        if (row.number > 0) {
          Text(row.number.toString()).fontSize(11).fontColor($r('app.color.hint'))
            .fontFamily('monospace').constraintSize({ minWidth: 25 }).textAlign(TextAlign.End)
        }
        Text(row.text).fontSize(12).lineHeight(19).fontFamily('monospace').layoutWeight(1)
          .fontColor(row.kind === 'hunk' ? $r('app.color.muted') :
            this.vm.colorDiff && row.kind === 'add' ? $r('app.color.green') :
            this.vm.colorDiff && row.kind === 'del' ? $r('app.color.red') : $r('app.color.text'))
          .wordBreak(WordBreak.BREAK_ALL)
      }.width('100%').alignItems(VerticalAlign.Top).padding({ left: 6, right: 6, top: 4, bottom: 4 })
        .backgroundColor(row.kind === 'hunk' ? $r('app.color.tile') :
          this.vm.colorDiff && row.kind === 'add' ? $r('app.color.success') :
          this.vm.colorDiff && row.kind === 'del' ? $r('app.color.dangerBg') : Color.Transparent)
        .border({ width: 1, color: this.selected === index ? $r('app.color.blue') : Color.Transparent })
        .onClick(() => {
          if (!row.number || !this.threadId || this.changingWhitespace) return
          if (this.drawer) {
            // 删除行只有旧文件的行号，沿用带原文和轮次的引用，避免跳到新文件的错误位置。
            if (row.kind === 'del') {
              this.selected = index
              this.quoteRow()
            } else {
              this.onFeedback('@' + row.path + ':L' + row.number + ' ')
            }
          } else {
            this.selected = this.selected === index ? -1 : index
          }
        })
    }
  }

  /** 差异行和反馈入口共用当前选中行，滚动不丢定位。 */
  @Builder
  private diffList() {
    List({ scroller: this.diffScroller }) {
      Repeat<DiffRow>(this.rows)
        .each((row: RepeatItem<DiffRow>) => {
          ListItem() { this.diffRow(row.item, row.index) }
        })
        .key((row: DiffRow, index: number): string => this.rowRevision + ':' + index)
        .virtualScroll({ reusable: false })
    }.width('100%').layoutWeight(1).borderRadius(16).backgroundColor($r('app.color.code')).clip(true)
      .border({ width: 0.5, color: $r('app.color.line') })
      .onScrollIndex((start: number) => { this.firstRow = Math.max(0, start) })
    if (this.selected >= 0 && this.selected < this.rows.length) {
      Row({ space: 6 }) {
        SymbolGlyph($r('sys.symbol.message')).fontSize(18).fontColor([$r('app.color.blue')])
        Text('已选 L' + this.rows[this.selected].number).layoutWeight(1).fontSize(13).fontColor($r('app.color.blue'))
        Button('引用到对话').fontSize(13).fontColor(Color.White).height(34).backgroundColor($r('app.color.brand'))
          .onClick(() => this.quoteRow())
      }.width('100%').padding({ left: 12, right: 8, top: 8, bottom: 8 }).borderRadius(18)
        .backgroundColor($r('app.color.tint')).border({ width: 0.6, color: $r('app.color.blueLine') })
    }
  }

  /** 当前目录与文件名分两行展示，避免长路径遮住文件名。 */
  @Computed
  get pathTitle(): string {
    if (this.file) return this.file.split(/[\\/]/).pop() || this.file
    if (this.query.trim()) return '搜索结果'
    return this.directory.split('/').pop() || this.project || '项目目录'
  }

  /** 从消息链接直接打开的文件也保留主机传来的路径。 */
  @Computed
  get pathDetail(): string {
    if (this.file) return this.file === this.pathTitle ? this.cwd : this.file
    if (this.query.trim()) return '整个项目'
    return this.directory || this.cwd
  }

  /** 搜索框和目录导航独立，返回时恢复之前的搜索范围。 */
  @Builder
  private fileTools() {
    if (!this.file) {
      Row({ space: 9 }) {
        SymbolGlyph($r('sys.symbol.magnifyingglass')).fontSize(17).fontColor([$r('app.color.hint')])
        TextInput({ text: this.query, placeholder: '搜索项目文件名' }).layoutWeight(1).height(38).padding(0)
          .fontSize(14).maxLength(256).backgroundColor(Color.Transparent)
          .fontColor($r('app.color.text')).placeholderColor($r('app.color.hint'))
          .onChange((value: string) => this.search(value))
        if (this.query) {
          SymbolGlyph($r('sys.symbol.xmark_circle_fill')).fontSize(18).fontColor([$r('app.color.hint')])
            .padding(5).accessibilityText('清空搜索').onClick(() => this.up())
        }
      }.height(42).width('100%').padding({ left: 14, right: 8 }).backgroundColor($r('app.color.glassStrong'))
        .borderRadius(19).border({ width: 0.6, color: $r('app.color.line') })
    }
    Row({ space: 8 }) {
      if (this.directory || this.file || this.query) {
        IconBtn({ icon: $r('sys.symbol.chevron_left'), diameter: 33,
          label: this.file ? '文件列表' : this.query ? '退出搜索' : '上一级', action: () => this.up() })
      } else {
        SymbolGlyph($r('sys.symbol.folder')).fontSize(20).fontColor([$r('app.color.blue')])
      }
      Column({ space: 3 }) {
        Text(this.pathTitle).fontSize(15).fontWeight(FontWeight.Medium).fontColor($r('app.color.text'))
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.pathDetail) {
          Text(this.pathDetail).fontSize(12).fontColor($r('app.color.hint')).maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis }).copyOption(CopyOptions.LocalDevice)
        }
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      if (this.file) {
        if (this.supportsPreview()) {
          IconBtn({ icon: $r('sys.symbol.eye'), diameter: 34, label: '预览', action: () => this.preview() })
        }
        if (this.saving) {
          LoadingProgress().width(34).height(34).color($r('app.color.blue')).accessibilityText('保存中')
        } else {
          IconBtn({ icon: $r('sys.symbol.arrow_down_to_line'), diameter: 34, label: '下载',
            action: () => { this.download() } })
        }
      } else if (!this.busy && !this.error && this.entries.length > 0) {
        Text(this.entries.length + ' 项').fontSize(12).fontColor($r('app.color.muted'))
          .padding({ left: 9, right: 9, top: 4, bottom: 4 }).backgroundColor($r('app.color.tile')).borderRadius(14)
      }
    }.width('100%').padding({ left: 3, right: 3 })
  }

  /** 只读文件按行虚拟滚动，打开消息中的链接后将目标行移到中部。 */
  @Builder
  private fileBody() {
    List({ scroller: this.codeScroller }) {
      Repeat<string>(this.lines)
        .each((row: RepeatItem<string>) => {
          ListItem() {
            Row({ space: 8 }) {
              Text(String(row.index + 1)).fontFamily('monospace').fontSize(11).fontColor($r('app.color.hint'))
                .constraintSize({ minWidth: 28 }).textAlign(TextAlign.End)
              Text(row.item).fontFamily('monospace').fontSize(12).lineHeight(19).wordBreak(WordBreak.BREAK_ALL)
                .fontColor($r('app.color.text')).layoutWeight(1).copyOption(CopyOptions.LocalDevice)
            }.width('100%').alignItems(VerticalAlign.Top).padding({ left: 6, right: 6, top: 2, bottom: 2 })
              .backgroundColor(row.index + 1 === this.highlight ? $r('app.color.tint') : Color.Transparent)
          }
        })
        .key((line: string, index: number): string => this.epoch + ':' + index)
        .virtualScroll({ reusable: false })
    }.layoutWeight(1).width('100%').backgroundColor($r('app.color.code')).borderRadius(12).clip(true)
      .onAreaChange((oldArea: Area, newArea: Area) => {
        if (!Number(oldArea.height) && Number(newArea.height) && this.highlight > 0 && this.highlight <= this.lines.length) {
          this.codeScroller.scrollToIndex(this.highlight - 1, false, ScrollAlign.CENTER)
        }
      })
  }

  /** 文件类型只影响图标，打开时依旧以主机返回的文件和目录类型为准。 */
  private fileIcon(entry: FileEntry): Resource {
    if (entry.kind === 'directory') return $r('sys.symbol.folder_fill')
    if (/\.(png|jpe?g|webp|gif|bmp|heic|avif)$/i.test(entry.path)) return $r('sys.symbol.picture')
    if (/\.(mp4|mov|m4v|webm|mkv)$/i.test(entry.path)) return $r('sys.symbol.film')
    if (/\.(ets|tsx?|jsx?|css|html?|py|c|cpp|java|go|swift|rs|json5?)$/i.test(entry.path)) return $r('sys.symbol.code')
    return $r('sys.symbol.doc_text')
  }

  /** 文件树逐级进入，搜索时同时显示文件名和相对路径，区分同名文件。 */
  @Builder
  private fileList() {
    List() {
      Repeat<FileEntry>(this.entries).each((row: RepeatItem<FileEntry>) => {
        ListItem() {
          Row({ space: 10 }) {
            Stack() {
              SymbolGlyph(this.fileIcon(row.item)).fontSize(18)
                .fontColor([row.item.kind === 'directory' ? $r('app.color.blue') : $r('app.color.muted')])
            }.width(32).height(32).borderRadius(10)
              .backgroundColor(row.item.kind === 'directory' ? $r('app.color.tint') : $r('app.color.tile'))
            Column({ space: 4 }) {
              Text(row.item.path.split('/').pop() || row.item.path).fontSize(14)
                .fontWeight(row.item.kind === 'directory' ? FontWeight.Medium : FontWeight.Regular)
                .fontColor(row.item.ignored ? $r('app.color.hint') : $r('app.color.text'))
                .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
              if (this.query && row.item.path.includes('/')) {
                Text(row.item.path).fontSize(12).fontColor($r('app.color.hint')).maxLines(2)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
            }.layoutWeight(1).alignItems(HorizontalAlign.Start)
            SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(13).fontColor([$r('app.color.hint')])
          }.width('100%').padding({ left: 13, right: 13, top: 10, bottom: 10 }).onClick(() => this.openEntry(row.item))
        }
      }).key((entry: FileEntry): string => entry.kind + ':' + entry.path).virtualScroll({ reusable: false })
    }.layoutWeight(1).width('100%').backgroundColor($r('app.color.glassStrong')).clip(true).borderRadius(18)
      .border({ width: 0.6, color: $r('app.color.line') })
      .divider({ strokeWidth: 0.5, color: $r('app.color.line'), startMargin: 54, endMargin: 13 })
  }

  /** 同一服务商的不同用量窗口分别展示，授权不足时不绘制虚假的零值进度条。 */
  @Builder
  private quotaList() {
    Row() {
      Text('模型用量').fontSize(16).fontWeight(FontWeight.Bold).fontColor($r('app.color.text'))
      Blank()
      Text('剩余额度').fontSize(12).fontColor($r('app.color.hint'))
    }.width('100%').padding({ left: 5, right: 5, top: 4 })
    List({ space: 11 }) {
      ForEach(this.quota, (item: Quota) => {
        ListItem() {
          Column({ space: 12 }) {
            Row({ space: 10 }) {
              Stack() {
                SymbolGlyph($r('sys.symbol.histogram')).fontSize(19).fontColor([$r('app.color.violet')])
              }.width(34).height(34).backgroundColor($r('app.color.violetBg')).borderRadius(11)
              Column({ space: 4 }) {
                Text(item.name).fontSize(15).fontWeight(FontWeight.Bold).fontColor($r('app.color.text'))
                  .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(item.label).fontSize(13).fontColor($r('app.color.muted'))
              }.layoutWeight(1).alignItems(HorizontalAlign.Start)
              if (item.remaining >= 0) {
                Text(item.remaining + '%').fontSize(18).fontWeight(FontWeight.Bold)
                  .fontColor(item.remaining < 25 ? $r('app.color.orange') : $r('app.color.green'))
              }
            }.width('100%')
            if (item.remaining >= 0) {
              Progress({ value: item.remaining, total: 100, type: ProgressType.Linear }).width('100%')
                .color(item.remaining < 25 ? $r('app.color.orange') : $r('app.color.green'))
                .backgroundColor($r('app.color.line')).style({ strokeWidth: 7 })
            }
            if (item.reset) {
              Row({ space: 5 }) {
                SymbolGlyph($r('sys.symbol.clock')).fontSize(13).fontColor([$r('app.color.hint')])
                Text(item.reset).fontSize(12).fontColor($r('app.color.muted')).layoutWeight(1)
              }.width('100%')
            }
          }.width('100%').padding(15).backgroundColor($r('app.color.glassStrong')).borderRadius(20)
            .border({ width: 0.6, color: $r('app.color.line') })
        }
      }, (item: Quota) => item.id + item.name + item.label + item.remaining + item.reset)
    }.layoutWeight(1).width('100%')
  }

  /** 仅在用户选择切换后请求其他范围，保留原先的轮次选择。 */
  @Builder
  private emptyChanges() {
    Column({ space: 11 }) {
      Stack() {
        SymbolGlyph(this.scope === 2 && this.uncommitted > 0 ? $r('sys.symbol.info_circle') : $r('sys.symbol.code'))
          .fontSize(26).fontColor([$r('app.color.blue')])
      }.width(52).height(52).borderRadius(18).backgroundColor($r('app.color.tint'))
        .border({ width: 0.65, color: $r('app.color.blueLine') }).margin({ bottom: 3 })
      Text(this.scope === 2 && this.uncommitted > 0 ? '暂无可预览的差异' :
        this.scope !== 2 && !this.turn ? '暂无已完成的检查点' : this.notice)
        .fontSize(16).fontWeight(FontWeight.Bold).fontColor($r('app.color.text')).textAlign(TextAlign.Center)
      if (this.scope !== 2 && this.uncommitted > 0) {
        Text('工作区有 ' + this.uncommitted + ' 个文件尚未提交').fontSize(13)
          .fontColor($r('app.color.hint')).textAlign(TextAlign.Center)
        Button({ type: ButtonType.Capsule }) {
          Row({ space: 6 }) {
            Text('查看工作区改动').fontSize(13).fontWeight(FontWeight.Medium).fontColor($r('app.color.blue'))
            SymbolGlyph($r('sys.symbol.arrow_right')).fontSize(14).fontColor([$r('app.color.blue')])
          }
        }.height(37).padding({ left: 15, right: 15 }).backgroundColor($r('app.color.tint')).margin({ top: 4 })
          .onClick(() => this.switchView(2, true))
      } else {
        if (this.scope === 2 && this.uncommitted > 0) {
          Text('主机没有返回这些文件的差异').fontSize(13).fontColor($r('app.color.muted')).textAlign(TextAlign.Center)
        }
        if (this.cwd) {
          Button('浏览项目文件').fontSize(13).fontColor($r('app.color.blue')).backgroundColor($r('app.color.tint'))
            .height(37).onClick(() => this.switchView(1, false))
        }
      }
    }.width('100%').padding({ top: 18, bottom: 18, left: 12, right: 12 })
  }

  /** 空内容使用剩余空间居中，小高度横屏可以滚动查看。 */
  @Builder
  private emptyBody() {
    Scroll() {
      Column({ space: 16 }) {
        if (this.tab === 0 && this.transport && this.status === 'online' &&
          (this.scope === 2 ? !!this.cwd : !!this.threadId)) {
          this.emptyChanges()
        } else {
          Stack() {
            SymbolGlyph(this.tab === 1 && this.query ? $r('sys.symbol.magnifyingglass') : this.tabIcons[this.tab])
              .fontSize(32).fontColor([$r('app.color.muted')])
          }.width(68).height(68).backgroundColor($r('app.color.tile')).borderRadius(22)
          Text(this.notice).fontSize(15).fontWeight(FontWeight.Medium).fontColor($r('app.color.muted'))
            .textAlign(TextAlign.Center)
          if (this.tab === 1 && !this.file && this.query) {
            Button('清空搜索').fontSize(14).height(38).fontColor($r('app.color.blue'))
              .backgroundColor($r('app.color.tint')).onClick(() => this.up())
          }
        }
      }.width('100%').constraintSize({ maxWidth: 420 }).padding({ top: 12, bottom: 32 })
    }.width('100%').layoutWeight(1).align(Alignment.Center).scrollBar(BarState.Off)
  }

  /** 非文本文件和媒体成果单独打开，关闭后回到所在目录。 */
  build() {
    if (this.media && this.transport && this.status === 'online') {
      AttachmentPreview({ item: this.media, transport: this.transport, onClose: () => this.closePreview() })
    } else {
      this.body()
    }
  }

  /** 输入、请求与空内容各有独立状态，避免展示上一主机的数据。 */
  @Builder
  private body() {
    Column({ space: 10 }) {
      this.header()
      if (this.tab === 0) {
        this.diffTools()
      } else if (this.tab === 1) {
        this.fileTools()
      }
      if (this.busy) {
        Column({ space: 8 }) {
          ForEach([1, 2, 3, 4, 5], (index: number) => {
            Row().height(index === 1 ? 40 : 26).width(index % 2 === 1 ? '100%' : '82%')
              .borderRadius(10).backgroundColor($r('app.color.panel'))
          })
        }.width('100%').layoutWeight(1).alignItems(HorizontalAlign.Start)
      } else if (this.error) {
        Column({ space: 12 }) {
          SymbolGlyph($r('sys.symbol.exclamationmark_circle')).fontSize(32).fontColor([$r('app.color.orange')])
          Text(this.error).fontSize(13).fontColor($r('app.color.muted')).textAlign(TextAlign.Center)
            .maxLines(5).textOverflow({ overflow: TextOverflow.Ellipsis })
          Button('重新加载').height(36).fontSize(14).backgroundColor($r('app.color.brand')).onClick(() => this.load())
        }.layoutWeight(1).width('100%').justifyContent(FlexAlign.Center)
      } else {
        if (this.notice && ((this.tab === 0 && this.rows.length > 0) ||
          (this.tab === 1 && (this.lines.length > 0 || this.entries.length > 0)))) {
          Row({ space: 6 }) {
            SymbolGlyph($r('sys.symbol.info_circle')).fontSize(15).fontColor([$r('app.color.info')])
            Text(this.notice).fontSize(13).fontColor($r('app.color.info')).layoutWeight(1)
          }.width('100%').padding(9).backgroundColor($r('app.color.infoBg')).borderRadius(12)
        }
        if (this.tab === 0 && this.rows.length > 0) {
          this.diffList()
        } else if (this.tab === 1 && this.file && this.lines.length > 0) {
          this.fileBody()
        } else if (this.tab === 1 && !this.file && this.entries.length > 0) {
          this.fileList()
        } else if (this.tab === 2 && this.transport && this.status === 'online') {
          RemotePreview({ transport: this.transport, threadId: this.threadId }).layoutWeight(1)
        } else if (this.tab === 3 && this.quota.length > 0) {
          this.quotaList()
        } else {
          this.emptyBody()
        }
      }
    }.width('100%').height('100%').padding(this.compact ? 10 : 14)
      .backgroundColor(this.drawer ? Color.Transparent : this.compact ? $r('app.color.elev') : $r('app.color.bg'))
  }
}
