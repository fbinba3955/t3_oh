import { image } from '@kit.ImageKit'
import { Client } from '../model/Client'
import { Project } from '../model/Types'
import { ProjectMark, projectMark, projectPicture } from '../model/ProjectIcons'
import { Transport } from '../protocol/Transport'

/** 项目分组、筛选和新建页共用图标，异步图片只更新当前图标节点。 */
@ComponentV2
export struct ProjectIcon {
  @Param @Require vm: Client
  @Param @Require project: Project
  @Param iconSize: number = 18
  @Local private picture: image.PixelMap | undefined = undefined
  // 切换主机、复用列表条目或销毁时，旧请求失效。
  private version: number = 0
  private previousKey: string = ''

  /** 多机聚合按来源获取连接，不能用当前对话所在电脑代替。 */
  @Computed
  get connection(): Transport | null {
    if (this.project.projectIcon || !this.project.cwd) return null
    const owner = this.project.sourceId ? this.vm.member(this.project.sourceId) : this.vm
    return owner?.status === 'online' && owner.shellLive ? owner.transport : null
  }

  /** 项目名不包含分支或主机前缀，保证各入口配色一致。 */
  @Computed
  get mark(): ProjectMark {
    return projectMark(this.project)
  }

  /** 只跟踪与图标有关的字段，避免多主机合并列表时反复调度相同请求。 */
  @Computed
  get pictureKey(): string {
    return JSON.stringify([this.project.sourceId ?? this.vm.current?.id, this.project.id,
      this.project.cwd, this.project.faviconPath, this.project.projectIcon])
  }

  /** 首屏先显示文字，再用真实图片替换。 */
  aboutToAppear(): void {
    this.load()
  }

  /** 共享的图片仍可能由其他条目使用。 */
  aboutToDisappear(): void {
    this.version++
  }

  /** 连接就绪后再补图，离线时保留已显示的同一项目图片。 */
  @Monitor('pictureKey', 'connection')
  private load(): void {
    const version = ++this.version
    if (this.previousKey !== this.pictureKey) {
      this.picture = undefined
      this.previousKey = this.pictureKey
    }
    if (this.project.projectIcon && !this.mark.lucide) return
    const manager = this.getUIContext().getHostContext()?.resourceManager
    if (!manager) return
    if (!this.connection && !this.project.projectIcon) return
    projectPicture(this.project, this.mark, manager, this.connection).then((picture: image.PixelMap | undefined) => {
      if (version === this.version) this.picture = picture
    })
  }

  /** 图片等比显示，文字图标沿用原版的圆角、字号比例和 15% 底色。 */
  build() {
    Stack() {
      if (this.picture) {
        Image(this.picture).width(this.iconSize).height(this.iconSize).objectFit(ImageFit.Contain)
      } else if (this.mark.emoji) {
        Text(this.mark.text).fontSize(this.iconSize * 0.8).maxLines(1).maxFontScale(1)
      } else {
        Text(this.mark.text).fontFamily('monospace').fontWeight(FontWeight.Bold)
          .fontSize(this.iconSize * (Array.from(this.mark.text).length === 1 ? 0.6 : 0.515625))
          .fontColor(this.mark.color).textAlign(TextAlign.Center).maxLines(1).maxFontScale(1)
          .width(this.iconSize).height(this.iconSize).borderRadius(this.iconSize * 0.25)
          .backgroundColor('#26' + this.mark.color.slice(1))
      }
    }.width(this.iconSize).height(this.iconSize).hitTestBehavior(HitTestMode.None)
  }
}
