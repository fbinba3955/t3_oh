import { Client } from '../model/Client'
import { FolderEntry } from '../model/Types'
import { Chip, IconBtn } from './Shared'

/** 电脑可能使用 POSIX、盘符或网络共享路径。根目录没有再往上的入口。 */
function parentFolder(path: string): string {
  const base = path.replace(/[\\/]+$/, '')
  if (!base || /^[A-Za-z]:$/.test(base) || /^\\\\[^\\]+\\[^\\]+$/.test(base)) return ''
  const end = Math.max(base.lastIndexOf('/'), base.lastIndexOf('\\'))
  return base.slice(0, end + 1)
}

/** 仅在用户点击“浏览”时挂载。选中结果只回填路径，创建项目仍由上一级确认。 */
@ComponentV2
export struct HostFolderPicker {
  @Param @Require vm: Client
  @Param startPath: string = ''
  @Event onFinish: (path: string) => void = () => {}
  @Local folder: string = ''
  @Local entries: FolderEntry[] = []
  @Local filter: string = ''
  @Local loading: boolean = false
  @Local failure: string = ''
  // 关闭选择面板后忽略未完成的请求。重试使用失败时的目标路径。
  private request: number = 0
  private target: string = ''

  /** 默认打开当前已填写的目录，空白路径由电脑解析到主目录。 */
  aboutToAppear(): void {
    this.load(this.startPath.trim())
  }

  /** 面板关闭后清除在途请求对页面的影响。 */
  aboutToDisappear(): void {
    this.request++
  }

  /** 只在本层过滤，输入搜索词不会在电脑上发起递归搜索。以点开头时显示隐藏目录。 */
  @Computed
  get visible(): FolderEntry[] {
    const query = this.filter.trim().toLowerCase()
    return this.entries.filter(entry => (!entry.name.startsWith('.') || query.startsWith('.')) &&
      entry.name.toLowerCase().includes(query))
  }

  /** 读取成功后再更新当前位置，打开受限目录失败时保留上次可用的列表。 */
  private async load(path: string): Promise<void> {
    const session = this.vm.session
    if (this.loading) return
    this.target = path
    if (!session || this.vm.status !== 'online') {
      this.failure = '请先连接电脑'
      return
    }
    const ticket = ++this.request
    this.loading = true
    this.failure = ''
    try {
      const result = await session.browseFolders(path)
      if (this.vm.session !== session || ticket !== this.request) return
      this.folder = result.parentPath
      this.entries = result.entries
      this.filter = ''
    } catch (error) {
      if (this.vm.session === session && ticket === this.request) {
        this.failure = '无法打开该目录，请检查电脑上的路径和读取权限。'
      }
    } finally {
      if (ticket === this.request) this.loading = false
    }
  }

  build() {
    Column({ space: 12 }) {
      Row({ space: 9 }) {
        IconBtn({ icon: $r('sys.symbol.chevron_left'), label: '返回添加项目', action: () => this.onFinish('') })
        Text('选择电脑目录').fontWeight(FontWeight.Bold).fontSize(20).fontColor($r('app.color.text')).layoutWeight(1)
        Chip({ label: '主目录', disabled: this.loading, action: () => this.load('') })
      }.width('100%')
      Column({ space: 6 }) {
        Text(this.vm.current?.label ?? '电脑').fontSize(13).fontColor($r('app.color.muted')).maxLines(1)
        Text(this.folder || this.startPath || '~').fontSize(14).fontColor($r('app.color.text'))
          .maxLines(3).textOverflow({ overflow: TextOverflow.Ellipsis }).copyOption(CopyOptions.LocalDevice)
      }.width('100%').alignItems(HorizontalAlign.Start).padding(14).backgroundColor($r('app.color.panel')).borderRadius(16)
      if (this.failure) {
        Row({ space: 8 }) {
          Text(this.failure).fontSize(13).fontColor($r('app.color.red')).layoutWeight(1)
          Chip({ label: '重试', action: () => this.load(this.target) })
        }.width('100%')
      }
      Row({ space: 8 }) {
        Chip({ label: '上一级', disabled: this.loading || !parentFolder(this.folder),
          action: () => this.load(parentFolder(this.folder)) })
        Search({ value: this.filter, placeholder: '筛选目录，输入 . 显示隐藏项' })
          .height(42).layoutWeight(1).backgroundColor($r('app.color.surface')).fontColor($r('app.color.text'))
          .onChange((text: string) => this.filter = text)
      }.width('100%')
      if (this.loading) {
        Stack() { LoadingProgress().width(36).height(36) }.width('100%').layoutWeight(1)
      } else if (!this.visible.length) {
        Stack() {
          Text(!this.folder ? '可返回手动填写路径' : this.filter ? '没有匹配的目录' : '没有可见的子目录')
            .fontSize(14).fontColor($r('app.color.hint'))
        }.width('100%').layoutWeight(1)
      } else {
        List({ space: 6 }) {
          Repeat<FolderEntry>(this.visible).each((row: RepeatItem<FolderEntry>) => {
            ListItem() {
              Row({ space: 12 }) {
                SymbolGlyph($r('sys.symbol.folder')).fontSize(20).fontColor([$r('app.color.blue')])
                Text(row.item.name).layoutWeight(1).fontSize(15).fontColor($r('app.color.text')).maxLines(2)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(16).fontColor([$r('app.color.hint')])
              }.width('100%').padding(14).borderRadius(15).backgroundColor($r('app.color.panel'))
                .onClick(() => this.load(row.item.fullPath))
            }
          }).key((entry: FolderEntry) => entry.fullPath).virtualScroll({ reusable: false })
        }.width('100%').layoutWeight(1)
      }
      Button('选择当前目录').width('100%').height(46).fontSize(15).backgroundColor($r('app.color.brand'))
        .enabled(!!this.folder && !this.loading && this.vm.status === 'online').onClick(() => this.onFinish(this.folder))
    }.padding(18).width('100%').height('100%')
  }
}
