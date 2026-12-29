import { AgentMark } from '../model/Types'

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
    }
  }
}

/** 玻璃质感操作入口，提供完整触控区域与无障碍名称。 */
@ComponentV2
export struct IconBtn {
  @Param @Require icon: Resource
  @Param label: string = ''
  @Param accent: boolean = false
  @Param diameter: number = 38
  @Event action: () => void = () => {}

  build() {
    Button({ type: ButtonType.Circle }) {
      SymbolGlyph(this.icon).fontSize(this.diameter * 0.51)
        .fontColor([this.accent ? Color.White : $r('app.color.text')])
    }.width(this.diameter).height(this.diameter)
    .backgroundColor(this.accent ? $r('app.color.brand') : $r('app.color.tile'))
    .shadow({ radius: this.accent ? 9 : 0, color: $r('app.color.shadow'), offsetY: 3 })
    .border({ width: 0.6, color: $r('app.color.line') })
    .accessibilityText(this.label).onClick(() => this.action())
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

  build() {
    Button(this.label, { type: ButtonType.Capsule }).height(this.heightValue)
      .fontSize(13).fontWeight(FontWeight.Medium)
      .padding({ left: 13, right: 13 })
      .fontColor(this.active ? Color.White : this.danger ? $r('app.color.red') : $r('app.color.text'))
      .backgroundColor(this.active ? $r('app.color.brand') : $r('app.color.surface'))
      .enabled(!this.disabled).opacity(this.disabled ? 0.48 : 1)
      .onClick(() => this.action())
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
