import { window } from '@kit.ArkUI'
import { common } from '@kit.AbilityKit'
import { util } from '@kit.ArkTS'
import { webview } from '@kit.ArkWeb'
import { fileIo as fs, picker } from '@kit.CoreFileKit'
import { http } from '@kit.NetworkKit'
import { pdfService, pdfViewManager, PdfView } from '@kit.PDFKit'
import { Chip, IconBtn } from '../components/Shared'
import { Transport } from '../protocol/Transport'
import { ChatAttachment } from './Upload'

interface AssetResource {
  _tag: string
  attachmentId?: string
  fileName?: string
  mimeType?: string
  disposition?: string
  threadId?: string
  path?: string
}
interface AssetRequest {
  resource: AssetResource
}
interface AssetResponse {
  relativeUrl: string
}

/** 只在真正打开或保存时申请带有效期的链接，不将链接持久化到会话。 */
async function resolveAsset(client: Transport, item: ChatAttachment): Promise<string> {
  const request: AssetRequest = {
    resource: { _tag: 'attachment', attachmentId: item.id, fileName: item.name,
      mimeType: item.mimeType, disposition: 'inline' }
  }
  if (item.path && item.threadId) {
    request.resource = { _tag: 'media-file', threadId: item.threadId, path: item.path }
  }
  const result = await client.rpc('assets.createUrl', request) as AssetResponse
  return client.assetUrl(result.relativeUrl)
}

/** PDF、隔离的 HTML 预览和手动保存由原生侧下载。 */
async function fetchBytes(address: string): Promise<ArrayBuffer> {
  const request = http.createHttp()
  try {
    const response = await request.request(address, {
      method: http.RequestMethod.GET, expectDataType: http.HttpDataType.ARRAY_BUFFER,
      usingCache: false, maxRedirects: 0, maxLimit: 50 * 1024 * 1024, readTimeout: 90000
    })
    if (response.responseCode !== 200 || !(response.result instanceof ArrayBuffer)) {
      throw new Error('无法下载此附件')
    }
    return response.result as ArrayBuffer
  } finally {
    request.destroy()
  }
}

/** 写入用户选择的位置，或 PDFKit 使用的临时文件。 */
async function writeBytes(destination: string, data: ArrayBuffer): Promise<void> {
  const file = await fs.open(destination, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC)
  try {
    if (await fs.write(file.fd, data) !== data.byteLength) throw new Error('文件未保存完整')
  } finally {
    await fs.close(file)
  }
}

/** 预览组件随全屏浮层创建及释放，防止多个聊天气泡持续持有文档与播放器。 */
@ComponentV2
export struct AttachmentPreview {
  @Param @Require item: ChatAttachment
  @Param @Require transport: Transport
  @Event onClose: () => void = () => {}
  @Local private source: string = ''
  @Local private errorText: string = ''
  @Local private saving: boolean = false
  @Local private zoom: number = 1
  @Local private x: number = 0
  @Local private y: number = 0
  private lastZoom: number = 1
  private originX: number = 0
  private originY: number = 0
  private web: webview.WebviewController = new webview.WebviewController()
  private pdf: pdfViewManager.PdfController = new pdfViewManager.PdfController()
  private pdfPath: string = ''
  @Local private topInset: number = 0
  @Local private bottomInset: number = 0
  private active: boolean = false
  private pdfLoaded: boolean = false

  /** 用户从消息中打开的媒体文件可能只有扩展名，按类型和扩展名共同选择查看器。 */
  private kind(): string {
    const mime = this.item.mimeType.toLowerCase()
    const name = this.item.name.toLowerCase()
    if (mime.startsWith('image/') || /\.(png|jpe?g|webp|gif|bmp|heic|avif)$/.test(name)) return 'image'
    if (mime.startsWith('video/') || /\.(mp4|mov|m4v|webm|mkv)$/.test(name)) return 'video'
    if (mime === 'application/pdf' || name.endsWith('.pdf')) return 'pdf'
    if (mime.startsWith('text/html') || /\.html?$/.test(name)) return 'html'
    return 'file'
  }

  /** 全屏浮层延伸到状态栏和导航区，给关闭按钮及播放进度条留出可点击的空间。 */
  private insets(): void {
    const ui = this.getUIContext()
    try {
      const context = ui.getHostContext() as common.UIAbilityContext
      const win = context.windowStage.getMainWindowSync()
      this.topInset = ui.px2vp(win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM).topRect.height)
      this.bottomInset = ui.px2vp(win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR).bottomRect.height)
    } catch {
      this.topInset = 32
      this.bottomInset = 20
    }
  }

  /** 每次重新打开都使用新的签名，避免读取过期地址。 */
  aboutToAppear(): void {
    this.active = true
    this.insets()
    this.load()
  }

  /** 清理仅用于本次预览的 PDF 临时文件，不删除用户保存的文档。 */
  private releaseDocument(): void {
    if (this.pdfLoaded) {
      this.pdfLoaded = false
      this.pdf.releaseDocument()
    }
    if (this.pdfPath) {
      fs.unlink(this.pdfPath).catch(() => {})
      this.pdfPath = ''
    }
  }

  /** 关闭后忽略仍在进行中的下载，等原生文档完成加载再释放。 */
  aboutToDisappear(): void {
    this.active = false
    if (this.pdfLoaded) this.releaseDocument()
  }

  /** 仅对 PDF 先落盘，以兼容低于 API 26 的设备。 */
  private async load(): Promise<void> {
    this.errorText = ''
    this.source = ''
    try {
      const address = await resolveAsset(this.transport, this.item)
      if (!this.active) return
      if (this.kind() === 'html') {
        // 让网页只读取文档字节，签名地址不进入浏览器地址、历史、来源或脚本上下文。
        const bytes = await fetchBytes(address)
        if (!this.active) return
        const encoded = await new util.Base64Helper().encodeToString(new Uint8Array(bytes))
        if (this.active) this.source = encoded
        return
      }
      if (this.kind() === 'pdf') {
        const context = this.getUIContext().getHostContext() as common.UIAbilityContext
        const data = await fetchBytes(address)
        if (!this.active) return
        this.pdfPath = context.cacheDir + '/t3-preview-' + Date.now() + '.pdf'
        await writeBytes(this.pdfPath, data)
        const result = await this.pdf.loadDocument(this.pdfPath)
        if (result !== pdfService.ParseResult.PARSE_SUCCESS) throw new Error('PDF 无法打开')
        this.pdfLoaded = true
      }
      if (this.active) this.source = address
      else this.releaseDocument()
    } catch (_) {
      this.releaseDocument()
      if (this.active) this.errorText = '无法打开附件，请确认文件仍在电脑上且连接可用'
    }
  }

  /** 通过系统保存选择器写入选定文件，不持久保存任何签名 URL。 */
  private async save(): Promise<void> {
    if (this.saving) return
    this.saving = true
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext
      const options = new picker.DocumentSaveOptions()
      options.newFileNames = [this.item.name]
      const paths = await new picker.DocumentViewPicker(context).save(options)
      if (!paths.length || !this.active) return
      const data = await fetchBytes(await resolveAsset(this.transport, this.item))
      await writeBytes(paths[0], data)
      if (this.active) this.getUIContext().getPromptAction().showToast({ message: '已保存' })
    } catch (_) {
      if (this.active) this.getUIContext().getPromptAction().showToast({ message: '保存失败，请检查文件大小和网络连接' })
    } finally {
      this.saving = false
    }
  }

  /** 支持系统长按和右键复制图片，双指缩放或双击复位，缩放后可平移。 */
  @Builder
  private picture() {
    Stack() {
      Image(this.source).width('100%').height('100%').objectFit(ImageFit.Contain)
        .copyOption(CopyOptions.LocalDevice)
        .scale({ x: this.zoom, y: this.zoom }).translate({ x: this.x, y: this.y })
        .onError(() => { this.errorText = '图片无法加载' })
    }
    .width('100%').height('100%').clip(true)
    .gesture(GestureGroup(GestureMode.Parallel,
      PinchGesture().onActionStart(() => { this.lastZoom = this.zoom })
        .onActionUpdate(event => {
          this.zoom = Math.max(1, Math.min(this.lastZoom * event.scale, 8))
          if (this.zoom === 1) { this.x = 0; this.y = 0 }
        }),
      PanGesture().onActionStart(() => { this.originX = this.x; this.originY = this.y })
        .onActionUpdate(event => {
          if (this.zoom > 1) {
            this.x = this.originX + event.offsetX
            this.y = this.originY + event.offsetY
          }
        }),
      TapGesture({ count: 2 }).onAction(() => {
        this.zoom = this.zoom > 1 ? 1 : 2
        this.x = 0
        this.y = 0
      })
    ))
  }

  build() {
    Column() {
      Row({ space: 10 }) {
        IconBtn({ icon: $r('sys.symbol.xmark'), label: '关闭附件', action: () => this.onClose() })
        Text(this.item.name).fontSize(16).fontWeight(FontWeight.Medium).fontColor($r('app.color.text'))
          .layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Chip({ label: this.saving ? '保存中' : '保存', disabled: this.saving, action: () => { this.save() } })
      }.width('100%').padding(14)
      Stack() {
        if (this.errorText) {
          Column({ space: 14 }) {
            Text(this.errorText).fontColor($r('app.color.muted')).fontSize(14)
            Chip({ label: '重试', action: () => { this.load() } })
          }.padding(20)
        } else if (!this.source) {
          LoadingProgress().width(36).height(36)
        } else if (this.kind() === 'image') {
          this.picture()
        } else if (this.kind() === 'video') {
          Video({ src: this.source }).controls(true).objectFit(ImageFit.Contain)
            .width('100%').height('100%').onError(() => { this.errorText = '无法播放此视频' })
        } else if (this.kind() === 'pdf') {
          PdfView({ controller: this.pdf, pageLayout: pdfService.PageLayout.LAYOUT_SINGLE,
            pageFit: pdfService.PageFit.FIT_WIDTH, isContinuous: true, showScroll: true })
            .width('100%').height('100%')
        } else if (this.kind() === 'html') {
          // 直接以已下载的内容创建页面，避免 about:blank 在控制器回调后覆盖首帧。
          Web({ src: 'data:text/html;charset=utf-8;base64,' + this.source, controller: this.web, incognitoMode: true })
            .fileAccess(false).blockNetwork(true).javaScriptAccess(true)
            .onErrorReceive((event) => {
              if (event?.request.isMainFrame()) this.errorText = 'HTML 内容加载失败，可先保存到本机'
            })
            .width('100%').height('100%')
        } else {
          Text('此类型暂不支持预览，可保存到本机查看').fontColor($r('app.color.muted')).fontSize(14)
        }
      }.width('100%').layoutWeight(1)
    }.width('100%').height('100%').padding({ top: this.topInset, bottom: this.bottomInset })
      .backgroundColor($r('app.color.bg')).onAreaChange(() => this.insets())
  }
}
