import { ProjectIcon } from './ProjectIcon'
import { HostBadge } from './HostBadge'
import { Client, copyChoice, defaults, modeLabel } from '../model/Client'
import { ModelChoice, Project, Selection, SpeedTier } from '../model/Types'
import { Host } from '../protocol/Transport'
import { routeKey, routeLabel } from '../protocol/Routes'
import { Quota, readQuota } from '../workspace/WorkspaceData'
import { IconBtn, Chip, AgentIcon } from './Shared'
import { HostFolderPicker } from './HostFolderPicker'

/** 同一类型配对过多个地址时增加地址说明，主机令牌始终不进入菜单。 */
function routeName(vm: Client, host: Host): string {
  const name = routeLabel(host)
  const matching = vm.routes.concat(vm.directChoices).filter(row => routeLabel(row) === name)
  return matching.some(row => routeKey(row) !== routeKey(host)) ? name + ' · ' + host.url : name
}

/** 只显示真实检测结果，未测速的线路不填充延迟。 */
function routeHint(vm: Client, host: Host): string {
  const delay = vm.routeDelays.get(routeKey(host))
  const hint = delay === undefined ? '' : delay < 0 ? '未测通' : delay + ' ms'
  return [!host.cloud ? '已配对' : '', hint, vm.isCurrentRoute(host) ? '✓' : ''].filter(s => !!s).join('  ')
}

/** 菜单右侧用同色对号标记当前连接，重复点击不打断正在运行的会话。 */
@Builder
function hostChoice(vm: Client, host: Host) {
  MenuItem({ content: host.id === vm.current?.id ? routeName(vm, host) :
    host.cloud ? host.label : host.label + ' · ' + routeLabel(host), labelInfo: routeHint(vm, host) })
    .contentFont({ weight: vm.isCurrentRoute(host) ? FontWeight.Bold : FontWeight.Regular })
    .labelFont({ weight: vm.isCurrentRoute(host) ? FontWeight.Bold : FontWeight.Regular })
    .accessibilitySelected(vm.isCurrentRoute(host))
    .onClick(() => vm.selectHost(host))
}

/** 直接配对单独提供操作，点击线路本身仍只做切换。 */
@Builder
function pairingItems(peer: Client) {
  ForEach(peer.directChoices, (host: Host) => {
    MenuItem({ content: routeName(peer, host),
      labelInfo: peer.pairingDirect ? '配对中…' : peer.canBindRoute ? '直接配对' : '扫码配对' })
      .enabled(!peer.pairingDirect).onClick(() => peer.offerDirect(host))
  }, (host: Host) => 'pair:' + routeKey(host))
}

/** 同一主机可分别通过直连和云端访问。菜单末项始终保留完整配对与管理入口。 */
@Builder
export function quickHostMenu(vm: Client) {
  Menu() {
    MenuItem({ content: '多主机模式', labelInfo: vm.multiMode ? '已选 ' + vm.members.length + ' 台  ›' : '选择电脑  ›' })
      .onClick(() => vm.overlay = 'members')
    if (vm.multiMode) {
      MenuItemGroup({ header: '已选主机 · 点击切回单台' }) {
        ForEach(vm.members, (peer: Client) => {
          MenuItem({ content: peer.displayName, labelInfo: peer.connectionHint })
            .onClick(() => { if (peer.current) vm.chooseHosts([peer.current.id], false) })
        }, (peer: Client) => peer.instanceKey + peer.current?.id)
        MenuItem({ content: '刷新全部线路', startIcon: $r('sys.symbol.arrow_clockwise') })
          .enabled(!vm.members.some(peer => peer.refreshingRoutes)).onClick(() => vm.refreshMembers())
        if (vm.cloudError && !vm.syncing) {
          MenuItem({ content: '重新加载云主机' }).onClick(() => vm.syncCloud())
        }
      }
      ForEach(vm.members, (peer: Client) => {
        if (peer.routes.length > 1 || peer.directChoices.length) {
          MenuItemGroup({ header: peer.displayName + ' · 线路' }) {
            ForEach(peer.routes, (host: Host) => {
              hostChoice(peer, host)
            }, (host: Host) => routeKey(host) + routeHint(peer, host))
            pairingItems(peer)
          }
        }
      }, (peer: Client) => 'direct:' + peer.instanceKey)
    } else {
      if (vm.current) {
        MenuItemGroup({ header: '当前主机 · ' + vm.current.label }) {
          ForEach(vm.routes, (host: Host) => {
            hostChoice(vm, host)
          }, (host: Host) => routeKey(host) + routeHint(vm, host))
          pairingItems(vm)
          MenuItem({ content: vm.refreshingRoutes ? '正在检测线路…' : '刷新线路',
            startIcon: $r('sys.symbol.arrow_clockwise') })
            .enabled(!vm.refreshingRoutes).onClick(() => vm.refreshRoutes())
        }
      }
      if (vm.hosts.some(host => host.id !== vm.current?.id)) {
        MenuItemGroup({ header: '直连' }) {
          ForEach(vm.hosts.filter(h => h.id !== vm.current?.id), (host: Host) => {
            hostChoice(vm, host)
          }, (host: Host) => routeKey(host) + host.label)
        }
      }
      if (vm.allowCloud && (vm.cloudHosts.some(host => host.id !== vm.current?.id) || vm.cloudError)) {
        MenuItemGroup({ header: vm.syncing ? '云端中继 · 同步中' : '云端中继' }) {
          ForEach(vm.cloudHosts.filter(h => h.id !== vm.current?.id), (host: Host) => {
            hostChoice(vm, host)
          }, (host: Host) => host.id + host.label)
          if (vm.cloudError && !vm.syncing) {
            MenuItem({ content: '重新加载云主机' }).onClick(() => vm.syncCloud())
          }
        }
      }
    }
    MenuItemGroup() {
      MenuItem({ content: '连接电脑主机' }).onClick(() => vm.overlay = 'hosts')
    }
  }.onAppear(() => {
    // 云主机清单与会话独立连接，首次读取失败时只在打开快选时补取一次。
    if (vm.cloudError && !vm.cloudHosts.length && !vm.syncing) vm.syncCloud()
  })
}

/** 选中态由调用方实时读取。行被列表保留时也能立即更新圆点。 */
@Builder
function selectionDot(selected: () => boolean) {
  Stack() {
    if (selected()) {
      Row().width(6).height(6).borderRadius(3).backgroundColor(Color.White)
    }
  }.width(18).height(18).borderRadius(9)
    .backgroundColor(selected() ? $r('app.color.brand') : Color.Transparent)
    .border({ width: 1.2, color: selected() ? $r('app.color.blue') : $r('app.color.activeLine') })
}

/** 多选期间只编辑本地草稿，确认后才增减主机连接。 */
@ComponentV2
export struct HostSelector {
  @Param @Require vm: Client
  @Local private selected: string[] = []

  /** 预选已连接的环境，同一电脑的多条线路只列一次。 */
  aboutToAppear(): void {
    this.selected = this.vm.members.map(peer => peer.current?.id ?? '')
  }

  /** 主机列表异步变化时，不提交已经解绑的主机。 */
  @Computed
  get chosen(): string[] {
    return this.vm.computers.filter(h => this.selected.includes(h.id)).map(h => h.id)
  }

  /** 可以先清空再重选，提交前至少需要一台电脑。 */
  private toggle(id: string): void {
    this.selected = this.selected.includes(id) ? this.selected.filter(value => value !== id) : this.selected.concat(id)
  }

  /** 只给已连接的主机标注实际线路。 */
  @Builder
  private device(host: Host) {
    Row({ space: 11 }) {
      SymbolGlyph($r('sys.symbol.desktop')).fontSize(20)
        .fontColor([this.selected.includes(host.id) ? $r('app.color.blue') : $r('app.color.muted')])
      Column({ space: 3 }) {
        Text(this.vm.hostLabel(host)).fontSize(15).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.vm.member(host.id)?.connectionHint ?? (host.online === false ? '离线' : '自动选择线路'))
          .fontSize(12).fontColor($r('app.color.hint'))
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      selectionDot(() => this.selected.includes(host.id))
    }.width('100%').height(60).padding({ left: 14, right: 14 })
      .backgroundColor(this.selected.includes(host.id) ? $r('app.color.tint') : $r('app.color.panel'))
      .border({ radius: 17, width: 0.8, color: this.selected.includes(host.id) ? $r('app.color.blueLine') : $r('app.color.line') })
      .accessibilityGroup(true).accessibilitySelected(this.selected.includes(host.id))
      .onClick(() => this.toggle(host.id))
  }

  build() {
    Column({ space: 14 }) {
      Row({ space: 10 }) {
        Column({ space: 5 }) {
          Text('多主机模式').fontSize(20).fontWeight(FontWeight.Bold).fontColor($r('app.color.text'))
          Text('合并显示所选电脑的会话').fontSize(13).fontColor($r('app.color.muted'))
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        IconBtn({ icon: $r('sys.symbol.xmark'), label: '取消', diameter: 34, action: () => this.vm.overlay = '' })
      }.width('100%')
      List({ space: 8 }) {
        ForEach(this.vm.computers, (host: Host) => {
          ListItem() { this.device(host) }
        }, (host: Host) => JSON.stringify([host.id, host.label, host.online]))
      }.width('100%').height(this.vm.computers.length * 68 - 8).flexShrink(1).scrollBar(BarState.Auto)
      Row({ space: 10 }) {
        Chip({ label: '取消', heightValue: 44, action: () => this.vm.overlay = '' })
        Button('确认选择 · ' + this.chosen.length + ' 台').fontSize(15).fontColor(Color.White)
          .backgroundColor($r('app.color.brand')).height(44).layoutWeight(1).enabled(this.chosen.length > 0)
          .onClick(() => this.vm.chooseHosts(this.chosen, this.chosen.length > 1))
      }.width('100%')
    }.width('90%').constraintSize({ maxWidth: 430, maxHeight: '80%' }).padding(18)
      .backgroundColor($r('app.color.elev')).borderRadius(26)
      .border({ width: 0.7, color: $r('app.color.glassRim') })
      .shadow({ radius: 24, color: $r('app.color.glassShadow'), offsetY: 8 })
  }
}

/** 以现有会话状态统计项目，无需为每个项目额外读取 Git 或文件目录。 */
class ProjectCount {
  total: number = 0
  active: number = 0
}

/** 新建会话时选择电脑端已有目录，或者临时提问。 */
@ComponentV2
export struct ProjectPicker {
  @Param @Require vm: Client
  @Local query: string = ''
  @Local selected: string = ''
  @Local adding: boolean = false
  @Local browsing: boolean = false
  @Local adjusting: boolean = false
  @Local busy: boolean = false
  @Local path: string = ''
  @Local private shortPanel: boolean = false
  @Local private preset: Selection | undefined = undefined

  /** 从正在查看的项目继续新建，未打开会话时默认支持无项目开始。 */
  aboutToAppear(): void {
    if (this.vm.shell.projects.some(p => !p.scratch && p.id === this.vm.projectId)) this.selected = this.vm.projectId
  }

  /** 搜索只控制项目列表，不会覆盖已经选择的目录。 */
  @Computed
  get matches(): Project[] {
    const query = this.query.trim().toLowerCase()
    return this.vm.shell.projects.filter(p => !p.scratch && (p.name + ' ' + p.cwd).toLowerCase().includes(query))
  }

  /** 单独获取已选项目，目录在另一端被移除后禁止使用失效的 ID。 */
  @Computed
  get project(): Project | undefined {
    return this.vm.shell.projects.find(p => p.id === this.selected)
  }

  /** 各项目只统计未归档会话，等待操作也视为活跃。 */
  @Computed
  get counts(): Map<string, ProjectCount> {
    const result = new Map<string, ProjectCount>()
    for (const thread of this.vm.shell.threads) {
      if (thread.archived) continue
      const count = result.get(thread.project) ?? new ProjectCount()
      count.total++
      if (thread.status === 'running' || thread.status === 'waiting') count.active++
      result.set(thread.project, count)
    }
    return result
  }

  /** 展示使用中的会话数，全部空闲时展示总数。 */
  private countText(id: string): string {
    const count = this.counts.get(id)
    return count?.active ? count.active + ' 活跃' : (count?.total ?? 0) + ' 会话'
  }

  /** 设置页中的默认模型是本次配置的起点，临时调整只留在选择面板中。 */
  @Computed
  get settings(): Selection {
    return this.preset ?? this.vm.defaultSelection()
  }

  /** 先由客户端恢复该项目草稿，不覆盖因待确认消息自动恢复的原有会话。 */
  private start(id: string): void {
    this.vm.open('', id)
    if (this.preset && !this.vm.threadId && this.vm.projectId === id) this.vm.selection = copyChoice(this.preset)
  }

  /** 明确确认后再创建项目，已添加的目录直接复用。 */
  private async add(): Promise<void> {
    const session = this.vm.session
    if (!session || this.busy || !this.path.trim()) return
    this.busy = true
    try {
      const known = this.vm.shell.projects.find(p => p.cwd === this.path.trim())
      const id = known?.id ?? await session.addProject(this.path)
      if (this.vm.session === session && this.vm.ui.overlay === 'project') this.start(id)
    } catch (e) {
      if (this.vm.session === session) this.vm.ui.error = (e as Error).message
    } finally {
      this.busy = false
    }
  }

  /** 当前电脑、连接方式和在线状态取自主机连接。 */
  @Builder
  private header() {
    Row({ space: 10 }) {
      IconBtn({ icon: $r('sys.symbol.xmark'), label: '关闭', action: () => this.vm.ui.overlay = '' })
      Text(this.adding ? '添加目录' : this.vm.ui.width >= 600 ? '新建会话 · 选择项目' : '新建会话')
        .fontColor($r('app.color.text')).fontWeight(FontWeight.Bold).fontSize(20)
        .layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      if (this.vm.ui.members.length > 1) {
        HostBadge({ client: this.vm, locked: this.busy || this.adding })
      } else {
        Row({ space: 6 }) {
          Row().width(8).height(8).borderRadius(4)
            .backgroundColor(this.vm.status === 'online' ? $r('app.color.green') : $r('app.color.orange'))
          Text(this.vm.current?.label ?? '电脑').fontSize(12).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            .constraintSize({ maxWidth: this.vm.ui.width < 380 ? 60 : 116 })
          Text(this.vm.status === 'online' && this.vm.current ? routeLabel(this.vm.current) : '离线')
            .fontSize(11).fontColor($r('app.color.muted'))
        }.padding({ left: 10, right: 10, top: 7, bottom: 7 }).borderRadius(18).backgroundColor($r('app.color.glass'))
          .border({ width: 0.7, color: $r('app.color.line') }).shadow({ radius: 7, offsetY: 2, color: $r('app.color.shadow') })
      }
    }.width('100%')
  }

  /** 窄屏展示项目图标及路径，宽屏两个项目并排，保留目录末尾用于区分同名项目。 */
  @Builder
  private projectRow(id: string, name: string, path: string, project?: Project) {
    Row({ space: 10 }) {
      if (project) {
        ProjectIcon({ vm: this.vm, project, iconSize: 36 })
      } else {
        Stack() {
          SymbolGlyph($r('sys.symbol.message')).fontSize(20).fontColor([$r('app.color.info')])
        }.width(36).height(36).borderRadius(12).backgroundColor($r('app.color.infoBg'))
      }
      Column({ space: 5 }) {
        Row({ space: 6 }) {
          Text(name).fontSize(15).fontWeight(FontWeight.Bold).fontColor($r('app.color.text'))
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
          if (id) {
            Text(this.countText(id)).fontSize(11).fontWeight(FontWeight.Medium)
              .fontColor(this.counts.get(id)?.active ? $r('app.color.green') : $r('app.color.muted'))
              .padding({ left: 7, right: 7, top: 3, bottom: 3 }).borderRadius(10)
              .backgroundColor(this.counts.get(id)?.active ? $r('app.color.success') : $r('app.color.surface'))
          }
        }.width('100%')
        Text(path).fontSize(12).fontColor($r('app.color.hint')).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis }).ellipsisMode(EllipsisMode.START)
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      selectionDot(() => this.selected === id)
    }.width('100%').padding(12).borderRadius(17)
      .backgroundColor(this.selected === id ? $r('app.color.tint') : $r('app.color.panel'))
      .border({ width: 0.8, color: this.selected === id ? $r('app.color.blue') : $r('app.color.line') })
      .onClick(() => this.selected = id)
  }

  /** 首次点击浏览才请求电脑目录，手动输入路径也可以直接提交。 */
  @Builder
  private addDirectory() {
    Column({ space: 12 }) {
      Row({ space: 10 }) {
        SymbolGlyph($r('sys.symbol.folder')).fontSize(24).fontColor([$r('app.color.blue')])
        Column({ space: 4 }) {
          Text('选择已有目录').fontSize(16).fontWeight(FontWeight.Bold).fontColor($r('app.color.text'))
          Text('使用电脑上的绝对路径').fontSize(12).fontColor($r('app.color.muted'))
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        Chip({ label: '浏览', disabled: this.busy, action: () => this.browsing = true })
      }.width('100%')
      TextInput({ text: this.path, placeholder: '输入或浏览电脑目录' }).fontColor($r('app.color.text'))
        .backgroundColor($r('app.color.surface')).enabled(!this.busy).onChange((value: string) => this.path = value)
        .onSubmit(() => this.add())
      if (this.path.trim()) {
        Text(this.path).fontSize(13).fontColor($r('app.color.muted')).copyOption(CopyOptions.LocalDevice)
      }
    }.width('100%').padding(16).alignItems(HorizontalAlign.Start).borderRadius(18)
      .border({ width: 0.7, color: $r('app.color.line') }).backgroundColor($r('app.color.panel'))
  }

  /** 单独保留路径入口，支持不用目录浏览直接添加。 */
  @Builder
  private projectSearch() {
    Search({ value: this.query, placeholder: '搜索电脑上的项目名或路径' }).height(44).width('100%')
      .fontColor($r('app.color.text')).backgroundColor($r('app.color.surface')).borderRadius(15)
      .border({ width: 0.7, color: $r('app.color.line') }).onChange((q: string) => this.query = q)
  }

  /** 目录入口始终可见，新项目和原有项目使用同一个确认区。 */
  @Builder
  private projectList() {
    this.projectRow('', '无项目直接开始', '适合临时提问或方案讨论')
    Row() {
      Text('已有项目 · ' + this.matches.length).layoutWeight(1).fontSize(14).fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.muted'))
      Row({ space: 4 }) {
        SymbolGlyph($r('sys.symbol.plus')).fontSize(13).fontColor([$r('app.color.blue')])
        Text('添加目录').fontSize(14).fontWeight(FontWeight.Medium).fontColor($r('app.color.blue'))
      }.padding(5).onClick(() => this.adding = true)
    }.width('100%').padding({ left: 3 })
    if (this.matches.length) {
      List({ space: 8 }) {
        ForEach(this.matches, (p: Project) => {
          ListItem() { this.projectRow(p.id, p.name, p.cwd, p) }
        }, (p: Project) => JSON.stringify(p))
      }.lanes(this.vm.ui.width >= 700 && this.matches.length > 1 ? 2 : 1, 9).width('100%').layoutWeight(this.shortPanel ? 0 : 1)
        .height(this.shortPanel ? Math.min(228, Math.ceil(this.matches.length / (this.vm.ui.width >= 700 && this.matches.length > 1 ? 2 : 1)) * 78) : '100%')
        .nestedScroll({ scrollForward: NestedScrollMode.SELF_FIRST, scrollBackward: NestedScrollMode.SELF_FIRST })
    } else {
      Stack() {
        Text(this.query.trim() ? '没有匹配的项目' : '还没有项目，可以从电脑添加目录')
          .fontSize(14).fontColor($r('app.color.hint'))
      }.width('100%').layoutWeight(this.shortPanel ? 0 : 1).height(this.shortPanel ? 56 : '100%')
    }
    Row({ space: 10 }) {
      SymbolGlyph($r('sys.symbol.folder')).fontSize(20).fontColor([$r('app.color.muted')])
      Text('添加电脑上的目录').layoutWeight(1).fontSize(14).fontColor($r('app.color.text'))
      Chip({ label: '浏览目录', action: () => {
        this.adding = true
        this.browsing = true
      } })
    }.width('100%').padding({ left: 14, right: 10, top: 8, bottom: 8 }).borderRadius(16)
      .backgroundColor($r('app.color.panel')).border({ width: 0.7, color: $r('app.color.line') })
  }

  /** 开始会话前展示本次生效的模型、推理和权限。 */
  @Builder
  private footer() {
    Column({ space: 11 }) {
      Divider().color($r('app.color.line')).strokeWidth(0.7)
      Row({ space: 10 }) {
        SymbolGlyph($r('sys.symbol.gearshape')).fontSize(19).fontColor([$r('app.color.muted')])
        Column({ space: 4 }) {
          Text(this.vm.modelLabel(this.settings)).fontColor($r('app.color.text')).fontSize(13).fontWeight(FontWeight.Medium)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(modeLabel(this.settings.mode) + (this.settings.plan ? ' · 计划模式' : ''))
            .fontSize(12).fontColor($r('app.color.muted'))
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        Text('调整').fontSize(13).fontWeight(FontWeight.Medium).fontColor($r('app.color.blue'))
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([$r('app.color.blue')])
      }.width('100%').padding({ left: 4, right: 4, top: 2, bottom: 2 }).enabled(!this.busy).onClick(() => this.adjusting = true)
      Row({ space: 9 }) {
        if (this.adding || this.vm.ui.width >= 600) {
          Chip({ label: '取消', heightValue: 46, disabled: this.busy, action: () => {
            if (this.adding) this.adding = false
            else this.vm.ui.overlay = ''
          } })
        }
        Button(this.adding ? '添加并开始' : this.project ? '在 ' + this.project.name + ' 中开始新会话' : '开始新会话')
          .backgroundColor($r('app.color.brand')).fontColor(Color.White).fontSize(16).height(46).layoutWeight(1)
          .enabled(!this.busy && (this.adding ? !!this.path.trim() && this.vm.status === 'online' :
            !this.selected || !!this.project))
          .onClick(() => {
            if (this.adding) this.add()
            else this.start(this.selected)
          })
      }.width('100%')
    }.width('100%')
  }

  build() {
    if (this.browsing) {
      HostFolderPicker({ vm: this.vm, startPath: this.path, onFinish: (path: string) => {
        if (path) this.path = path
        this.browsing = false
      } })
    } else if (this.adjusting) {
      ModelPicker({ vm: this.vm, draft: this.settings, onFinish: (choice?: Selection) => {
        if (choice) this.preset = choice
        this.adjusting = false
      } })
    } else {
      Column({ space: 11 }) {
        this.header()
        if (this.adding) {
          Scroll() { this.addDirectory() }.width('100%').layoutWeight(1).align(Alignment.Top)
        } else {
          this.projectSearch()
          if (this.shortPanel) {
            Scroll() {
              Column({ space: 10 }) { this.projectList() }.width('100%')
            }.width('100%').layoutWeight(1).align(Alignment.Top)
          } else {
            this.projectList()
          }
        }
        this.footer()
      }.padding(17).width('100%').height('100%').onAreaChange((_old: Area, area: Area) => {
        // 横屏或键盘弹出时整组项目可滚动，搜索框和开始按钮保持可见。
        this.shortPanel = Number(area.height) < 530
      })
    }
  }
}

/** 选项原值提交给主机，显示时保留提供商对非标准档位的命名。 */
function effortLabel(effort: string): string {
  if (!effort) return '默认'
  if (effort === 'xhigh') return 'XHigh'
  return effort.charAt(0).toUpperCase() + effort.slice(1)
}

/** 仅翻译已知速度名称，主机新增的档位沿用其原始名称。 */
function speedLabel(item: SpeedTier): string {
  if (item.id === 'default' || item.label === 'Standard') return '标准'
  if (item.id === 'fast' || item.id === 'priority' || item.label === 'Fast') return '快速'
  if (item.id === 'ultrafast' || item.label === 'Ultrafast') return '极速'
  return item.label
}

/** 权限文案说明执行差异，不把某一服务商的行为承诺给其他实例。 */
function modeHint(mode: string): string {
  if (mode === 'auto-accept-edits') return '允许直接修改文件'
  if (mode === 'auto') return '按策略自动审批'
  if (mode === 'full-access') return '可改文件和运行命令'
  return '关键操作前询问'
}

/** 只有点击确认才更新模型选项，避免误切权限或串用另一个服务商的配置。 */
@ComponentV2
export struct ModelPicker {
  @Param @Require vm: Client
  @Param draft: Selection | undefined = undefined
  @Event onFinish: (choice?: Selection) => void = () => {}
  @Local choice: Selection = defaults()
  @Local private asDefault: boolean = false
  @Local private quota: Quota[] = []
  // 弹窗可能与屏幕宽度不同，按实际空间为权限、推理及模型列表分配位置。
  @Local private fourModes: boolean = false
  @Local private visibleModels: number = 3
  private modes: string[] = ['approval-required','auto-accept-edits','auto','full-access']

  /** 当前会话、项目选择中的草稿及新会话默认配置各自独立。 */
  aboutToAppear(): void {
    this.asDefault = this.vm.ui.overlay === 'defaults'
    this.choice = this.asDefault ? this.vm.defaultSelection() : copyChoice(this.draft ?? this.vm.selection)
    this.loadQuota()
  }

  /** 只读取当前主机已提供的额度。没有用量时仍可选择模型。 */
  private async loadQuota(): Promise<void> {
    const transport = this.vm.transport
    if (!transport || this.vm.status !== 'online') return
    try {
      const quota = await readQuota(transport, false)
      if (transport === this.vm.transport) this.quota = quota
    } catch {
      // 额度未授权或不可用时，仅展示实例标识，不阻断已加载的模型列表。
    }
  }

  /** 按实例聚合，不合并不同账号。 */
  @Computed
  get providers(): ModelChoice[] {
    const seen = new Set<string>()
    return this.vm.shell.models.filter((item: ModelChoice) => {
      if (seen.has(item.provider)) return false
      seen.add(item.provider)
      return true
    })
  }

  /** 沿用实例首个额度窗口，缺少数据时不展示百分比。 */
  private remaining(provider: string): number {
    return this.quota.find(item => item.providerId === provider)?.remaining ?? -1
  }

  /** 选择服务商时联动刷新右侧可选模型。 */
  @Computed
  get models(): ModelChoice[] {
    return this.vm.shell.models.filter(m => m.provider === this.choice.provider)
  }

  /** 当前模型决定可选推理等级与速度。 */
  @Computed
  get model(): ModelChoice | undefined {
    return this.models.find(m => m.model === this.choice.model)
  }

  /** 项目选择器中的配置面板空间更窄，保留手机的两列实例和单列模型。 */
  @Computed
  get split(): boolean {
    return this.vm.ui.width >= 720 && !this.draft
  }

  /** 切换模型或实例后重新使用主机默认档位，重复点击当前模型保留选择。 */
  private choose(m: ModelChoice): void {
    if (this.choice.provider === m.provider && this.choice.model === m.model) return
    this.choice = { provider: m.provider, model: m.model, effort: '', mode: this.choice.mode, plan: this.choice.plan }
  }

  /** 从项目页进入会回到项目选择，其他入口关闭弹层。 */
  private close(result?: Selection): void {
    if (this.draft) this.onFinish(result)
    else this.vm.ui.overlay = ''
  }

  /** 确认后只写入勾选的作用范围，默认值按当前电脑分开保存。 */
  private apply(): void {
    if (!this.model) return
    if (this.asDefault) {
      this.vm.store.put('default_' + this.vm.current?.id, JSON.stringify(this.choice))
    } else if (!this.draft) {
      this.vm.selectChoice(this.choice)
    }
    this.close(copyChoice(this.choice))
  }

  /** 具体的模型参数通过不可变对象触发刷新。 */
  private change(field: string, value: string): void {
    const next = copyChoice(this.choice)
    if (field === 'mode') next.mode = value
    else if (field === 'effort') next.effort = value
    else if (field === 'speed') next.speed = value
    else next.plan = !next.plan
    this.choice = next
  }

  /** 文字段复用时从选择器读取当前状态，保持实时选中效果。 */
  @Builder
  private segment(text: string, selected: () => boolean, change: () => void) {
    Text(text).fontSize(13).fontWeight(FontWeight.Medium).maxLines(1)
      .fontColor(selected() ? $r('app.color.segText') : $r('app.color.muted'))
      .padding({ left: 9, right: 9, top: 7, bottom: 7 }).borderRadius(17)
      .backgroundColor(selected() ? $r('app.color.segActive') : Color.Transparent)
      .shadow({ radius: selected() ? 4 : 0, offsetY: 1, color: selected() ? $r('app.color.shadow') : Color.Transparent })
      .onClick(change)
  }

  /** 窄屏在标题下方切换作用范围，设置页只编辑主机默认值。 */
  @Builder
  private scope() {
    Row({ space: 2 }) {
      this.segment(this.draft ? '仅本次会话' : '仅当前会话', () => !this.asDefault, () => this.asDefault = false)
      this.segment('设为新会话默认', () => this.asDefault, () => this.asDefault = true)
    }.padding(3).borderRadius(21).backgroundColor($r('app.color.seg'))
  }

  /** 显示主机信息，避免把当前电脑的实例误认作另一台电脑的账号。 */
  @Builder
  private header() {
    Row({ space: 10 }) {
      Column({ space: 4 }) {
        Text(this.vm.ui.overlay === 'defaults' ? '默认模型与权限' : '模型与执行控制')
          .fontColor($r('app.color.text')).fontWeight(FontWeight.Bold).fontSize(20)
        Text((this.vm.current?.label ?? '当前主机') + ' · ' + this.providers.length + ' 个服务商实例')
          .fontColor($r('app.color.hint')).fontSize(12).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      if (this.split && this.vm.ui.overlay !== 'defaults') {
        this.scope()
      }
      IconBtn({ icon: $r('sys.symbol.xmark'), label: '关闭', action: () => this.close() })
    }.width('100%')
    if (!this.split && this.vm.ui.overlay !== 'defaults') {
      this.scope()
    }
  }

  /** 分组名称与次要说明分层，长实例名称限制在一行内。 */
  @Builder
  private section(title: string, note: () => string) {
    Row({ space: 8 }) {
      Text(title).fontSize(14).fontWeight(FontWeight.Medium).fontColor($r('app.color.muted'))
      Text(note()).layoutWeight(1).textAlign(TextAlign.End).fontSize(12).fontColor($r('app.color.hint'))
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
    }.width('100%').padding({ left: 3, right: 3, top: 3 })
  }

  /** 同名服务商保留实例标识，剩余额度以三色百分比提示。 */
  @Builder
  private provider(m: ModelChoice) {
    Column({ space: 6 }) {
      Row({ space: 5 }) {
        AgentIcon({ mark: m.agent })
        Text(m.label).fontSize(14).fontWeight(FontWeight.Bold).maxLines(1).layoutWeight(1)
          .fontColor($r('app.color.text')).textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.remaining(m.provider) >= 0) {
          Text(this.remaining(m.provider) + '%').fontSize(11).fontWeight(FontWeight.Medium)
            .fontColor(this.remaining(m.provider) < 20 ? $r('app.color.red') :
              this.remaining(m.provider) <= 50 ? $r('app.color.orange') : $r('app.color.green'))
            .padding({ left: 6, right: 6, top: 2, bottom: 2 }).borderRadius(12)
            .backgroundColor(this.remaining(m.provider) < 20 ? $r('app.color.dangerBg') :
              this.remaining(m.provider) <= 50 ? $r('app.color.warning') : $r('app.color.success'))
        }
      }.width('100%')
      Row({ space: 5 }) {
        SymbolGlyph($r('sys.symbol.person')).fontSize(12).fontColor([$r('app.color.hint')])
        Text(m.provider).fontSize(12).fontColor($r('app.color.muted')).maxLines(1).layoutWeight(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }.width('100%')
    }.width('100%').alignItems(HorizontalAlign.Start).padding(10).borderRadius(16)
      .backgroundColor(this.choice.provider === m.provider ? $r('app.color.tint') : $r('app.color.panel'))
      .border({ width: 0.8, color: this.choice.provider === m.provider ? $r('app.color.blue') : $r('app.color.line') })
      .onClick(() => {
        if (this.choice.provider !== m.provider || !this.model) this.choose(m)
      })
  }

  /** 宽屏单列置于左侧，窄屏两列节省纵向空间。 */
  @Builder
  private instances() {
    Column({ space: 8 }) {
      this.section('服务商实例', () => this.split ? '' : '按账号区分')
      GridRow({ columns: this.split || this.vm.ui.width < 340 ? 1 : 2, gutter: 8 }) {
        ForEach(this.providers, (m: ModelChoice) => {
          GridCol() { this.provider(m) }
        }, (m: ModelChoice) => m.provider + '|' + m.label + '|' + m.model + '|' + JSON.stringify(m.agent))
      }.width('100%')
      if (!this.providers.length) {
        Text('主机还没有可用模型，请在电脑上检查服务商配置。').fontColor($r('app.color.hint')).fontSize(14)
      }
    }.width('100%')
  }

  /** 模型行只显示名称，档位在列表下方独立选择。 */
  @Builder
  private modelRow(m: ModelChoice) {
    Row({ space: 8 }) {
      Text(m.model).fontSize(15).fontWeight(FontWeight.Medium).fontColor($r('app.color.text')).maxLines(1)
        .layoutWeight(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      selectionDot(() => this.choice.model === m.model && this.choice.provider === m.provider)
    }.padding({ left: 13, right: 13 }).width('100%').height(44).borderRadius(15)
      .backgroundColor(this.choice.model === m.model ? $r('app.color.tint') : $r('app.color.panel'))
      .border({ width: 0.8, color: this.choice.model === m.model ? $r('app.color.blue') : $r('app.color.line') })
      .onClick(() => this.choose(m))
  }

  /** 权限名称与执行差异并排比较，明确标记完整访问的实际行为。 */
  @Builder
  private permission(mode: string) {
    Column({ space: 4 }) {
      Text(modeLabel(mode)).fontSize(this.fourModes ? 13 : 14).fontWeight(FontWeight.Medium)
        .fontColor(this.choice.mode === mode ? $r('app.color.blue') : $r('app.color.text'))
      Text(modeHint(mode)).fontSize(11).maxLines(2).textAlign(TextAlign.Center)
        .fontColor(mode === 'full-access' ? $r('app.color.orange') : $r('app.color.hint'))
    }.padding({ top: 8, bottom: 8, left: 5, right: 5 }).width('100%').borderRadius(14)
      .constraintSize({ minHeight: this.fourModes ? 69 : 56 }).justifyContent(FlexAlign.Center)
      .backgroundColor(this.choice.mode === mode ? $r('app.color.tint') : $r('app.color.panel'))
      .border({ width: 0.8, color: this.choice.mode === mode ? $r('app.color.blue') : $r('app.color.line') })
      .onClick(() => this.change('mode', mode))
  }

  /** 宽屏将计划开关放在实例下方，窄屏按原顺序置于权限之后。 */
  @Builder
  private planMode() {
    Row({ space: 9 }) {
      Column({ space: 4 }) {
        Row({ space: 6 }) {
          SymbolGlyph($r('sys.symbol.list_checkmask')).fontSize(15).fontColor([$r('app.color.muted')])
          Text('计划模式').fontSize(14).fontWeight(FontWeight.Medium).fontColor($r('app.color.text'))
        }
        Text('先制定计划，确认后再执行').fontSize(12).fontColor($r('app.color.hint'))
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      Toggle({ type: ToggleType.Switch, isOn: this.choice.plan }).accessibilityText('计划模式').onChange((v: boolean) => {
        if (v !== this.choice.plan) this.change('plan', '')
      })
    }.width('100%').padding(12).borderRadius(16).backgroundColor($r('app.color.panel'))
      .border({ width: 0.7, color: $r('app.color.line') })
  }

  /** 单行横滑，首次打开时让已选的高推理档位也在可视区内。 */
  @Builder
  private effortBar() {
    List({ space: 2, initialIndex: (this.model?.efforts.indexOf(this.choice.effort) ?? -1) + 1 }) {
      ForEach([''].concat(this.model?.efforts ?? []), (effort: string) => {
        ListItem() {
          this.segment(effortLabel(effort), () => this.choice.effort === effort, () => this.change('effort', effort))
        }
      }, (effort: string) => 'effort-' + effort)
    }.listDirection(Axis.Horizontal).alignListItem(ListItemAlign.Center).scrollBar(BarState.Off)
      .width('100%').height(40).padding(3).backgroundColor($r('app.color.seg')).borderRadius(20)
  }

  /** 未单独指定速度时展示主机当前档位，选中后按原始标识提交。 */
  @Builder
  private speedBar() {
    Scroll() {
      Row({ space: 2 }) {
        ForEach(this.model?.speed?.options ?? [], (item: SpeedTier) => {
          this.segment(speedLabel(item), () => (this.choice.speed ?? this.model?.speed?.current) === item.id,
            () => this.change('speed', item.id))
        }, (item: SpeedTier) => item.id + '|' + item.label)
      }.padding(3)
    }.scrollable(ScrollDirection.Horizontal).align(Alignment.Start).scrollBar(BarState.Off)
      .width('100%').height(40).backgroundColor($r('app.color.seg')).borderRadius(20)
  }

  /** 选择器只展示当前服务商实际提供的模型与档位。 */
  @Builder
  private controls() {
    Column({ space: 9 }) {
      this.section('可用模型', () => (this.model?.label || this.choice.provider) + ' · ' + this.models.length)
      if (this.models.length) {
        List({ space: 6, initialIndex: Math.max(0, this.models.findIndex(m => m.model === this.choice.model)) }) {
          ForEach(this.models, (m: ModelChoice) => {
            ListItem() { this.modelRow(m) }
          }, (m: ModelChoice) => m.provider + '/' + m.model)
        }.width('100%').height(Math.min(this.visibleModels, this.models.length) * 50 - 6).scrollBar(BarState.Auto)
          .nestedScroll({ scrollForward: NestedScrollMode.SELF_FIRST, scrollBackward: NestedScrollMode.SELF_FIRST })
      }
      if (!this.model && this.choice.model) {
        Text('原模型暂不可用，请重新选择实例和模型').fontSize(13).fontColor($r('app.color.orange'))
      }
      if (this.model?.efforts?.length) {
        this.section('推理等级', () => '')
        this.effortBar()
      }
      if (this.model?.speed?.options.length) {
        this.section('速度', () => '')
        this.speedBar()
      }
      this.section('权限模式', () => '切换实例时保留当前权限')
      GridRow({ columns: this.fourModes ? 4 : 2, gutter: 7 }) {
        ForEach(this.modes, (mode: string) => {
          GridCol() { this.permission(mode) }
        }, (mode: string) => mode)
      }.width('100%')
      if (!this.split) {
        this.planMode()
      }
    }.width('100%')
  }

  build() {
    Column({ space: 13 }) {
      this.header()
      Divider().color($r('app.color.line')).strokeWidth(0.7)
      if (this.split) {
        Row({ space: 16 }) {
          Scroll() {
            Column({ space: 16 }) {
              this.instances()
              this.planMode()
            }.width('100%')
          }.width('32%').height('100%').align(Alignment.Top).scrollBar(BarState.Off)
          Scroll() { this.controls() }.layoutWeight(1).height('100%').align(Alignment.Top).scrollBar(BarState.Off)
        }.layoutWeight(1).width('100%')
      } else {
        Scroll() {
          Column({ space: 11 }) {
            this.instances()
            this.controls()
          }.width('100%')
        }.layoutWeight(1).width('100%').align(Alignment.Top).scrollBar(BarState.Off)
      }
      Row({ space: 10 }) {
        if (this.split) {
          Column({ space: 3 }) {
            Text(this.vm.modelLabel(this.choice)).maxLines(1).fontSize(13).fontWeight(FontWeight.Medium)
              .textOverflow({ overflow: TextOverflow.Ellipsis }).fontColor($r('app.color.text'))
            Text(modeLabel(this.choice.mode) + (this.choice.plan ? ' · 计划模式' : '')).fontSize(12)
              .fontColor(this.choice.mode === 'full-access' ? $r('app.color.orange') : $r('app.color.hint'))
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        }
        Chip({ label: '取消', heightValue: 46, action: () => this.close() })
        Button(this.asDefault ? '保存为默认配置' : '确认选择').backgroundColor($r('app.color.brand'))
          .fontColor(Color.White).height(46).fontSize(16).width(this.split ? 175 : '100%')
          .layoutWeight(this.split ? 0 : 1).enabled(!!this.model).onClick(() => this.apply())
      }.width('100%').padding({ top: 11 }).border({ width: { top: 0.6 }, color: $r('app.color.line') })
    }.width('100%').height('100%').padding(17).onAreaChange((_old: Area, area: Area) => {
      // 固定完整行数，尽量同时显示推理和权限；列表本身仍能滚动访问所有模型。
      const height = Number(area.height)
      this.fourModes = this.split && Number(area.width) >= 750
      this.visibleModels = this.split ? (height < (this.fourModes ? 555 : 633) ? 2 : height >= 730 ? 5 : 3) :
        (height < 675 ? 2 : 3)
    })
  }
}
