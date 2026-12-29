import { Transport } from '../protocol/Transport'
import { FileEntry, readDirectory } from './WorkspaceData'
import { Chip, IconBtn } from '../components/Shared'

/** 从主机选择已有项目文件插入会话，只回传相对路径。 */
@ComponentV2
export struct FilePicker {
  @Param transport: Transport | null = null
  @Param cwd: string = ''
  @Event onPick: (path: string) => void = () => {}
  @Event onClose: () => void = () => {}
  @Local private query: string = ''
  @Local private directory: string = ''
  @Local private entries: FileEntry[] = []
  @Local private note: string = ''
  @Local private pending: boolean = false
  // 输入期间取消上一轮待发请求，已发出的旧响应由序号拦截。
  private timer: number = -1
  private epoch: number = 0

  /** 默认列出根目录，空关键字时支持逐级选择。 */
  aboutToAppear(): void {
    this.reload()
  }

  /** 离开弹层时不再发出等待中的查询。 */
  aboutToDisappear(): void {
    this.epoch++
    clearTimeout(this.timer)
  }

  /** 项目发生变化时返回新工作区根目录。 */
  @Monitor('transport', 'cwd')
  private reset(): void {
    this.directory = ''
    this.query = ''
    this.reload()
  }

  /** 复用工作区文件查询，不读取文件正文或发送上传请求。 */
  private async reload(): Promise<void> {
    const epoch = ++this.epoch
    clearTimeout(this.timer)
    this.note = ''
    this.entries = []
    const client = this.transport
    if (!client || !this.cwd) {
      this.pending = false
      this.note = '请先连接主机并选择项目'
      return
    }
    this.pending = true
    try {
      const result = await readDirectory(client, this.cwd, this.directory, this.query)
      if (this.epoch !== epoch) return
      this.entries = result.entries
      if (result.truncated) this.note = '仅显示部分结果，请缩小搜索范围'
      else if (!this.entries.length) this.note = this.query ? '没有匹配的文件' : '目录为空'
    } catch (e) {
      if (this.epoch === epoch) this.note = (e as Error).message || '无法读取主机文件'
    } finally {
      if (this.epoch === epoch) this.pending = false
    }
  }

  /** 目录点击后进入下一级，文件交给输入框处理。 */
  private choose(item: FileEntry): void {
    if (item.kind === 'file') this.onPick(item.path)
    else {
      this.directory = item.path
      this.reload()
    }
  }

  /** 匹配列表同时展示文件名与相对路径，区分不同模块中的同名文件。 */
  @Builder
  private row(entry: FileEntry) {
    Row({ space: 10 }) {
      if (entry.kind === 'directory') {
        SymbolGlyph($r('sys.symbol.folder')).fontSize(19).fontColor([$r('app.color.blue')])
      } else {
        Text('@').fontSize(17).width(19).fontColor($r('app.color.muted'))
      }
      Column({ space: 3 }) {
        Text(entry.path.split('/').pop() || entry.path).fontColor($r('app.color.text')).fontSize(14)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.query && entry.path.includes('/')) {
          Text(entry.path).fontSize(12).fontColor($r('app.color.hint')).maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      SymbolGlyph(entry.kind === 'directory' ? $r('sys.symbol.chevron_right') : $r('sys.symbol.plus')).fontSize(16)
        .fontColor([$r('app.color.muted')])
    }.width('100%').padding(12).onClick(() => this.choose(entry))
  }

  /** 选择器本身包含标题和关闭按钮，可直接放入会话弹层。 */
  build() {
    Column({ space: 10 }) {
      Row() {
        Text('引用项目文件').fontSize(18).fontWeight(FontWeight.Bold).fontColor($r('app.color.text')).layoutWeight(1)
        IconBtn({ icon: $r('sys.symbol.xmark'), label: '关闭', action: () => this.onClose() })
      }.width('100%')
      TextInput({ text: this.query, placeholder: '输入文件名搜索整个项目' }).height(40).maxLength(256)
        .fontSize(14).fontColor($r('app.color.text')).backgroundColor($r('app.color.surface'))
        .onChange((value: string) => {
          this.query = value
          this.epoch++
          this.pending = true
          clearTimeout(this.timer)
          this.timer = setTimeout((): void => { this.reload() }, 240)
        })
        .onSubmit(() => { this.reload() })
      if (this.directory && !this.query) {
        Row({ space: 6 }) {
          Chip({ label: '上一级', action: () => {
            this.directory = this.directory.split('/').slice(0, -1).join('/')
            this.reload()
          } })
          Text(this.directory).layoutWeight(1).fontSize(12).fontColor($r('app.color.muted')).maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }.width('100%')
      }
      if (this.pending) {
        LoadingProgress().width(30).height(30)
      } else {
        if (this.note) {
          Text(this.note).fontSize(13).fontColor($r('app.color.muted'))
        }
        List() {
          Repeat<FileEntry>(this.entries).each((entry: RepeatItem<FileEntry>) => {
            ListItem() { this.row(entry.item) }
          }).key((item: FileEntry) => item.kind + ':' + item.path).virtualScroll({ reusable: false })
        }.layoutWeight(1).width('100%').divider({ strokeWidth: 0.5, color: $r('app.color.line'), startMargin: 40 })
      }
    }.width('100%').height('100%').padding(16)
  }
}
