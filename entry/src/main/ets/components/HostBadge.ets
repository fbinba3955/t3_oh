import { Client } from '../model/Client'

/** 只切换当前面板的数据源，取消新建或返回会话时不改变原有详情。 */
@ComponentV2
export struct HostBadge {
  @Param @Require client: Client
  @Param locked: boolean = false

  /** 只允许在已选的电脑中切换，离线主机仍可查看本机缓存。 */
  @Builder
  private choices() {
    Menu() {
      ForEach(this.client.ui.members, (peer: Client) => {
        MenuItem({ content: peer.displayName, labelInfo: peer === this.client ? '✓' : peer.connectionHint })
          .accessibilitySelected(peer === this.client)
          .onClick(() => {
            if (!this.locked && peer.current && this.client.ui.member(peer.current.id) === peer) {
              this.client.ui.panelHost = peer.current.id
            }
          })
      }, (peer: Client) => peer.current?.id ?? '')
    }
  }

  build() {
    Row({ space: 5 }) {
      Row().width(7).height(7).borderRadius(4)
        .backgroundColor(this.client.status === 'online' ? $r('app.color.green') : $r('app.color.orange'))
      Text(this.client.displayName).fontSize(12).fontWeight(FontWeight.Medium).fontColor($r('app.color.text'))
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).flexShrink(1)
      SymbolGlyph($r('sys.symbol.chevron_down')).fontSize(10).fontColor([$r('app.color.muted')])
    }.constraintSize({ maxWidth: this.client.ui.width < 600 ? 124 : 186 }).height(30)
      .padding({ left: 10, right: 10 }).border({ width: 0.7, color: $r('app.color.line'), radius: 15 })
      .backgroundColor($r('app.color.tile')).enabled(!this.locked).accessibilityText('切换主机')
      .bindMenu(this.choices(), { placement: Placement.BottomRight })
  }
}
