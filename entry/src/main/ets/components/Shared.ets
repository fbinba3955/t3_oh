import { AgentMark } from '../model/Types'
import { uiMaterial } from '@kit.ArkUI'
import deviceInfo from '@ohos.deviceInfo'

// 一次性检查能力。低版本不能在模块初始化或默认参数中读取 API 26 的枚举。
let checkedTitle = false
let titleMaterial: uiMaterial.Material | undefined

/** 只在系统支持光感时创建标题按钮材质，普通内容不应用材质。 */
function homeTitleMaterial(): uiMaterial.Material | undefined {
  if (checkedTitle) return titleMaterial
  checkedTitle = true
  if (deviceInfo.sdkApiVersion < 26) return undefined
  try {
    const supported = uiMaterial.isImmersiveMaterialSupported()
    const state = uiMaterial.getMaterialInfo().state
    if (supported && state !== uiMaterial.MaterialState.DISABLE) {
      titleMaterial = new uiMaterial.ImmersiveMaterial({
        style: uiMaterial.ImmersiveStyle.ULTRA_THIN, colorInvert: false, applyShadow: false,
        interactive: true, lightEffect: { color: '#FFFFFF' }
      })
    }
    console.info('codex-t3材质 支持沉浸光感=' + supported + ' 开关状态=' + state +
      ' 材质档位=' + uiMaterial.getGlobalMaterialLevel() + ' 标题已启用=' + !!titleMaterial)
  } catch {
    console.warn('codex-t3材质 标题材质不可用，使用普通底板')
  }
  return titleMaterial
}

/** 悬浮导航与标题遵循同一系统开关，禁用光感时不创建 HDS 交互材质。 */
export function supportsImmersiveControls(): boolean {
  return homeTitleMaterial() !== undefined
}

/** 与 Flymby 顶栏一样，在前 56 vp 内增强模糊，到顶或下拉回弹时完全透明。 */
export function titleBlurRadius(offset: number): number {
  return Math.round(48 * Math.min(1, Math.max(0, offset) / 56))
}

/** 只模糊从标题后方经过的内容，下缘渐变到清晰，标题和按钮本身不参与模糊。 */
export function titleBlurMask(height: number, viewport: number): LinearGradientBlurOptions {
  // 下缘固定用 16 vp 过渡，避免状态栏或双行标题增高后，底部按钮后方的文字提前变清晰。
  const end = Math.min(1, (height + 16) / Math.max(1, viewport))
  const start = Math.min(end - 0.001, height / Math.max(1, viewport))
  return { fractionStops: [[1, 0], [1, start], [0, end]], direction: GradientDirection.Bottom }
}

/** 普通滚动页共用的透明顶栏，保留各页原有的标题内容和滚动控制器。 */
@ComponentV2
export struct ScrollTitlePage {
  @BuilderParam header: () => void
  @BuilderParam content: () => void
  @Param scroller: Scroller = new Scroller()
  @Param gap: number = 14
  // 分屏时标题可能换行，留白和渐变范围随标题实测高度一起改变。
  @Local private headerHeight: number = 56
  @Local private viewportHeight: number = 600
  @Local private radius: number = 0

  /** 边缘淡出和渐变模糊须分别放在内外层，同一节点上同时使用会导致内容消失。 */
  build() {
    Stack({ alignContent: Alignment.Top }) {
      Column() {
        Scroll(this.scroller) {
          Column() { this.content() }.width('100%').padding({ top: this.headerHeight + this.gap })
        }.width('100%').height('100%').align(Alignment.Top).scrollBar(BarState.Off)
          .fadingEdge(true)
          .onDidScroll(() => {
            const next = titleBlurRadius(this.scroller.currentOffset().yOffset)
            if (next !== this.radius) this.radius = next
          })
          .onReachStart(() => { this.radius = 0 })
      }.width('100%').height('100%')
        .linearGradientBlur(this.radius, titleBlurMask(this.headerHeight, this.viewportHeight))
      Column() { this.header() }.width('100%').hitTestBehavior(HitTestMode.Transparent)
        .onSizeChange((_old: SizeOptions, size: SizeOptions) => {
          if (Number(size.height) > 0) this.headerHeight = Number(size.height)
        })
    }.width('100%').height('100%')
      .onSizeChange((_old: SizeOptions, size: SizeOptions) => { this.viewportHeight = Number(size.height) })
  }
}

/** 自绘 Stack 不属于系统标题区。每栏仅让标题行进入 Navigation，滚动内容与原有返回逻辑独立。 */
@ComponentV2
export struct LuminousTitle {
  @Param barHeight: number = 56
  @BuilderParam content: () => void

  /** 父级已避让状态栏，标题背景透明，材质只加在各个独立控件上。 */
  build() {
    if (homeTitleMaterial()) {
      Navigation() {}
        .mode(NavigationMode.Stack).hideBackButton(true).hideToolBar(true)
        .titleMode(NavigationTitleMode.Mini)
        .title({ builder: this.content, height: this.barHeight }, {
          backgroundColor: Color.Transparent, backgroundBlurStyle: BlurStyle.NONE
        })
        .width('100%').height(this.barHeight).backgroundColor(Color.Transparent)
    } else {
      Row() { this.content() }.width('100%').height(this.barHeight)
    }
  }
}

/** 标题、悬浮栏和普通卡片各选择一种底板，不给内部按钮再次做背景模糊。 */
@ComponentV2
export struct GlassPanel {
  @BuilderParam content: () => void
  @Param radius: number = 22
  @Param floating: boolean = false
  @Param title: boolean = false
  @Param listTitle: boolean = false
  // 主机胶囊静止时只画轮廓，避免系统材质在深色背景上叠灰。
  @Local private pressed: boolean = false

  /** 仅悬浮导航需要模糊下方的列表，输入区与内容分开排版。 */
  build() {
    if (this.title && homeTitleMaterial() !== undefined) {
      Stack() { this.content() }
        .border({ width: this.listTitle ? 0.8 : 0, color: $r('app.color.glassRim'), radius: this.radius })
        .backgroundColor(Color.Transparent)
        .systemMaterial(this.listTitle && !this.pressed ? undefined : homeTitleMaterial())
        .onTouch((event: TouchEvent) => {
          if (this.listTitle && event.type !== TouchType.Move) this.pressed = event.type === TouchType.Down
        })
    } else if (this.floating) {
      Stack() { this.content() }
        .width('100%').height(58).borderRadius(29)
        .backdropBlur(28).backgroundColor($r('app.color.dock'))
        .border({ width: 0.7, color: { top: $r('app.color.specular'), bottom: $r('app.color.dockLine'),
          left: $r('app.color.dockLine'), right: $r('app.color.dockLine') }, radius: 29 }).clip(true)
        .shadow({ radius: 18, color: $r('app.color.glassShadow'), offsetY: 5 })
    } else {
      Stack() { this.content() }
        .borderRadius(this.radius)
        .backgroundColor(this.listTitle ? Color.Transparent :
          this.title ? $r('app.color.titleGlass') : $r('app.color.glassPanel'))
        .border({ width: 1, color: { top: $r('app.color.specular'), bottom: $r('app.color.glassRim'),
          left: $r('app.color.glassRim'), right: $r('app.color.glassRim') }, radius: this.radius })
    }
  }
}

/** 状态栏和标题下的正文逐渐淡出，末端使用与页面同色的透明值，避免深色灰带。 */
@ComponentV2
export struct HeaderFade {
  @Param heightValue: number = 0

  build() {
    Row().width('100%').height(this.heightValue).hitTestBehavior(HitTestMode.None)
      .linearGradient({ direction: GradientDirection.Bottom, colors: [
        [$r('app.color.glassStrong'), 0], [$r('app.color.glassMask'), 0.77], [$r('app.color.glassFade'), 1]
      ] })
  }
}

// 与上游 v0.1.18 一致，按主机声明的驱动匹配图标，深色资源由系统自动选择。
const AGENT_ICONS = new Map<string, Resource>([
  ['codex', $r('app.media.agent_codex')], ['claudeAgent', $r('app.media.agent_claudeagent')],
  ['githubCopilot', $r('app.media.agent_githubcopilot')], ['cursor', $r('app.media.agent_cursor')],
  ['opencode', $r('app.media.agent_opencode')], ['antigravity', $r('app.media.agent_antigravity')],
  ['grok', $r('app.media.agent_grok')], ['kiro', $r('app.media.agent_kiro')],
  ['acpRegistry', $r('app.media.agent_acpregistry')], ['pi', $r('app.media.agent_pi')],
  ['muse', $r('app.media.agent_muse')], ['fx', $r('app.media.agent_fx')],
  ['openrouter', $r('app.media.agent_openrouter')]
])

/** 智能体使用内置的深浅色图标，同驱动的不同实例可附带主机配色及缩写。 */
@ComponentV2
export struct AgentIcon {
  @Param mark: AgentMark | undefined = undefined
  // 会话条目把实例徽标放在驱动图标前，其他页面保留原顺序。
  @Param badgeFirst: boolean = false

  /** 远程 ACP 图标加载失败时回到本地标识。 */
  build() {
    Row({ space: 3 }) {
      if (this.mark?.iconUrl) {
        Image(this.mark?.iconUrl).width(16).height(16).objectFit(ImageFit.Contain)
          .alt($r('app.media.agent_acpregistry')).fillColor($r('app.color.text'))
      } else if (AGENT_ICONS.has(this.mark?.driver ?? '')) {
        Image(AGENT_ICONS.get(this.mark?.driver ?? '')!).width(16).height(16).objectFit(ImageFit.Contain)
      } else {
        SymbolGlyph($r('sys.symbol.robot')).fontSize(16).fontColor([$r('app.color.muted')])
      }
      if (this.mark?.badge) {
        Text(this.mark?.badge).fontSize(9).fontWeight(FontWeight.Bold).fontColor(this.mark?.ink)
          .backgroundColor(this.mark?.accent).padding({ left: 3, right: 3 }).height(14).borderRadius(4).maxLines(1)
      }
    }.reverse(this.badgeFirst)
  }
}

/** 玻璃质感操作入口，提供完整触控区域与无障碍名称。 */
@ComponentV2
export struct IconBtn {
  @Param @Require icon: Resource
  @Param label: string = ''
  @Param accent: boolean = false
  @Param selected: boolean = false
  // 仅 Navigation 中的独立标题按钮设置，普通内容按钮始终走基础样式。
  @Param luminous: boolean = false
  @Param listTitle: boolean = false
  // 仅当前按钮在按压期间启用材质，选中状态由图标和描边单独表达。
  @Local private pressed: boolean = false
  @Param diameter: number = 38
  @Event action: () => void = () => {}

  /** 选中描边位于材质以内，系统改变按钮外缘时仍保留铃铛和面板开关的选中反馈。 */
  @Builder
  private glyph() {
    Stack() {
      SymbolGlyph(this.icon).fontSize(this.diameter * 0.51)
        .fontColor([this.accent && !this.luminous ? Color.White :
          this.selected || this.accent ? $r('app.color.blue') : $r('app.color.text')])
    }.width('100%').height('100%')
      .border({ width: 1, radius: this.diameter / 2, color: this.selected ? $r('app.color.blue') : Color.Transparent })
  }

  /** 系统材质和手工底板互斥。旧系统继续提供按压反馈。 */
  build() {
    if (this.luminous && homeTitleMaterial()) {
      Button({ type: ButtonType.Circle }) { this.glyph() }
        .width(this.diameter).height(this.diameter).padding(0).borderRadius(this.diameter / 2)
        .buttonStyle(ButtonStyleMode.NORMAL).backgroundColor(Color.Transparent)
        .border({ width: this.listTitle && !this.selected ? 0.8 : 0, color: $r('app.color.glassRim'), radius: this.diameter / 2 })
        .systemMaterial(this.listTitle && !this.pressed ? undefined : homeTitleMaterial())
        .onTouch((event: TouchEvent) => {
          if (this.listTitle && event.type !== TouchType.Move) this.pressed = event.type === TouchType.Down
        })
        .accessibilityText(this.label).accessibilitySelected(this.selected).onClick(() => this.action())
    } else {
      Button({ type: ButtonType.Normal }) { this.glyph() }
        .width(this.diameter).height(this.diameter).padding(0).buttonStyle(ButtonStyleMode.NORMAL)
        .backgroundColor(this.listTitle ? Color.Transparent : this.accent && !this.luminous ? $r('app.color.brand') :
          this.selected ? $r('app.color.tint') : $r('app.color.glassButton'))
        .border({ width: this.selected ? 0 : 1, radius: this.diameter / 2,
          color: { top: this.luminous ? $r('app.color.specular') : $r('app.color.glassRim'),
            left: $r('app.color.glassRim'), right: $r('app.color.glassRim'), bottom: $r('app.color.glassRim') } })
        .borderRadius(this.diameter / 2).clip(true)
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
        .accessibilityText(this.label).accessibilitySelected(this.selected).onClick(() => this.action())
    }
  }
}

/** 紧凑按钮，主操作使用固定的蓝底白字。 */
@ComponentV2
export struct Chip {
  @Param label: string = ''
  @Param active: boolean = false
  @Param danger: boolean = false
  @Param disabled: boolean = false
  @Param heightValue: number = 34
  @Event action: () => void = () => {}

  /** 同一高度和圆角的轻量胶囊，主操作和危险操作保留语义色。 */
  build() {
    Button(this.label, { type: ButtonType.Normal }).height(this.heightValue)
      .fontSize(13).fontWeight(FontWeight.Medium).padding({ left: 13, right: 13 }).buttonStyle(ButtonStyleMode.NORMAL)
      .fontColor(this.active ? Color.White : this.danger ? $r('app.color.red') : $r('app.color.text'))
      .backgroundColor(this.active ? $r('app.color.brand') : $r('app.color.glassButton'))
      .border({ width: 0.8, color: $r('app.color.glassRim'), radius: this.heightValue / 2 })
      .borderRadius(this.heightValue / 2).clip(true)
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.97 })
      .enabled(!this.disabled).opacity(this.disabled ? 0.48 : 1).onClick(() => this.action())
  }
}

/** 同一组页面的标题与右侧辅助信息。 */
@ComponentV2
export struct GroupLabel {
  @Param title: string = ''
  @Param note: string = ''

  build() {
    Row({ space: 6 }) {
      Text(this.title).layoutWeight(1).fontSize(13).fontWeight(FontWeight.Medium)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).fontColor($r('app.color.muted'))
      Text(this.note).fontSize(12).fontColor($r('app.color.hint'))
    }.width('100%').padding({ left: 6, right: 6, top: 7, bottom: 1 })
  }
}

/** 项目、消息载入时依据内容区布局显示占位。 */
@ComponentV2
export struct LoadingRows {
  @Param chat: boolean = false
  build() {
    Column({ space: 14 }) {
      ForEach([0,1,2,3], (index: number) => {
        Column({ space: 10 }) {
          Row().width(index % 2 === 0 ? '62%' : '75%').height(13).borderRadius(8).backgroundColor($r('app.color.line'))
          Row().width('90%').height(10).borderRadius(8).backgroundColor($r('app.color.line'))
        }.width(this.chat ? '84%' : '100%').alignItems(HorizontalAlign.Start).padding(18)
        .backgroundColor($r('app.color.panel')).borderRadius(20)
        .alignSelf(this.chat && index % 2 === 0 ? ItemAlign.End : ItemAlign.Start)
      })
    }.width('100%')
  }
}
