import { common } from '@kit.AbilityKit'
import { uniformTypeDescriptor } from '@kit.ArkData'
import { pasteboard } from '@kit.BasicServicesKit'
import { camera, cameraPicker } from '@kit.CameraKit'
import { fileIo as fs, fileUri, picker } from '@kit.CoreFileKit'
import { image } from '@kit.ImageKit'
import { photoAccessHelper } from '@kit.MediaLibraryKit'
import { http } from '@kit.NetworkKit'
import { Transport } from '../protocol/Transport'

// 图像遵循主机的硬上限，普通文件采用官方常规上限，避免手机一次读入超大文件。
const MAX_IMAGE = 10 * 1024 * 1024
const MAX_FILE = 50 * 1024 * 1024

/** 已保存到主机的附件在消息中只传引用，不携带手机本地路径或上传链接。 */
export interface ChatAttachment {
  id: string
  type: string
  name: string
  mimeType: string
  sizeBytes: number
  threadId?: string
  path?: string
}

interface LocalFile {
  name: string
  mimeType: string
  data: ArrayBuffer
}

interface UploadRequest {
  type: string
  name: string
  mimeType: string
  sizeBytes: number
}

interface UploadGrant {
  attachmentId: string
  relativeUrl: string
}

interface DeleteRequest {
  attachmentId: string
}

/** 只将官方图片协议支持的四种格式作为图片发送。 */
function isChatImage(mime: string): boolean {
  return ['image/png', 'image/jpeg', 'image/gif', 'image/webp'].includes(mime)
}

/** 选择器未提供类型时，按原文件扩展名查询系统类型。 */
function fileType(name: string): string {
  const dot = name.lastIndexOf('.')
  if (dot >= 0) {
    try {
      const type = uniformTypeDescriptor.getUniformDataTypeByFilenameExtension(name.slice(dot).toLowerCase())
      return uniformTypeDescriptor.getTypeDescriptor(type).mimeTypes[0] || 'application/octet-stream'
    } catch (_) {}
  }
  return 'application/octet-stream'
}

/** 将相机或剪贴板大图和 HEIF 等非通用格式转换为适合手机传输的 JPEG。 */
async function compressedPhoto(source: image.ImageSource, name: string): Promise<LocalFile> {
  const packer = image.createImagePacker()
  let pixels: image.PixelMap | undefined
  try {
    const info = await source.getImageInfo()
    const scale = Math.min(1, 2560 / Math.max(info.size.width, info.size.height))
    pixels = await source.createPixelMap({ desiredSize: {
      width: Math.max(1, Math.round(info.size.width * scale)),
      height: Math.max(1, Math.round(info.size.height * scale))
    } })
    // 重编码会移除 EXIF 信息，先把拍摄方向应用到像素本身。
    const orientation = await source.getImageProperty(image.PropertyKey.ORIENTATION).catch(() => '')
    if (['Top-right', 'Left-top', 'Right-bottom'].includes(orientation)) await pixels.flip(true, false)
    if (orientation === 'Bottom-left') await pixels.flip(false, true)
    if (orientation === 'Right-top' || orientation === 'Right-bottom') await pixels.rotate(90)
    if (orientation === 'Bottom-right') await pixels.rotate(180)
    if (orientation === 'Left-bottom' || orientation === 'Left-top') await pixels.rotate(270)
    const data = await packer.packToData(pixels, { format: 'image/jpeg', quality: 90 })
    return { name: name.replace(/\.[^.]+$/, '') + '.jpg', data, mimeType: 'image/jpeg' }
  } finally {
    await pixels?.release()
    await source.release()
    await packer.release()
  }
}

/** 使用系统选择器授予的文件描述符读入数据，不申请整个相册或文件系统权限。 */
async function readFile(uri: string, photo: boolean): Promise<LocalFile> {
  const file = await fs.open(uri, fs.OpenMode.READ_ONLY)
  try {
    const name = new fileUri.FileUri(uri).name || '附件'
    const mimeType = fileType(name)
    const size = (await fs.stat(file.fd)).size
    if (!size) throw new Error('不能上传空文件')
    if (photo && (!isChatImage(mimeType) || size > MAX_IMAGE)) {
      return await compressedPhoto(image.createImageSource(file.fd), name)
    }
    if (size > MAX_FILE) throw new Error('请选择 50 MB 以内的文件')
    if (isChatImage(mimeType) && size > MAX_IMAGE) throw new Error('超过 10 MB 的图片请从相册选择，客户端会压缩后上传')
    const data = new ArrayBuffer(size)
    if (await fs.read(file.fd, data) !== size) throw new Error('文件未完整读取，请重新选择')
    return { name, mimeType, data }
  } finally {
    await fs.close(file)
  }
}

/** 仅由系统安全粘贴按钮触发，不主动监听用户剪贴板。 */
async function pastedImage(): Promise<LocalFile> {
  const clipboard = await pasteboard.getSystemPasteboard().getData()
  if (!clipboard.hasType(pasteboard.MIMETYPE_PIXELMAP)) {
    const uri = clipboard.getPrimaryUri()
    if (uri?.startsWith('file://')) return readFile(uri, true)
    throw new Error('剪贴板中没有可用的图片')
  }
  const pixels = clipboard.getPrimaryPixelMap()
  const packer = image.createImagePacker()
  let data: ArrayBuffer
  try {
    data = await packer.packToData(pixels, { format: 'image/png', quality: 100 })
  } finally {
    await packer.release()
    await pixels.release()
  }
  // 普通截图保持无损，超过主机限制才按相册图片的尺寸重编码。
  const name = '截图-' + Date.now() + '.png'
  if (data.byteLength > MAX_IMAGE) return compressedPhoto(image.createImageSource(data), name)
  return { data, mimeType: 'image/png', name }
}

/** 一次选择一个文件，可以连续多次添加。取消选取时保留已有草稿。 */
async function pickFile(context: common.UIAbilityContext, kind: string): Promise<LocalFile | null> {
  if (kind === 'paste') return pastedImage()
  if (kind === 'camera') {
    const profile: cameraPicker.PickerProfile = { cameraPosition: camera.CameraPosition.CAMERA_POSITION_BACK }
    const result = await cameraPicker.pick(context, [cameraPicker.PickerMediaType.PHOTO], profile)
    if (result.resultCode !== 0 || !result.resultUri) return null
    return readFile(result.resultUri, true)
  }
  if (kind === 'photo') {
    const options = new photoAccessHelper.PhotoSelectOptions()
    options.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE
    options.maxSelectNumber = 1
    const selection = await new photoAccessHelper.PhotoViewPicker().select(options)
    return selection.photoUris.length ? readFile(selection.photoUris[0], true) : null
  }
  const options = new picker.DocumentSelectOptions()
  options.maxSelectNumber = 1
  const files = await new picker.DocumentViewPicker(context).select(options)
  return files.length ? readFile(files[0], false) : null
}

/** 上传失败或主动移除草稿附件时释放主机上的临时对象，不能用于历史消息。 */
export async function discardPending(transport: Transport, id: string): Promise<void> {
  const payload: DeleteRequest = { attachmentId: id }
  try {
    await transport.rpc('attachments.delete', payload)
  } catch (_) {
    // 删除失败不覆盖原始错误，未引用的上传交由主机回收。
  }
}

/** 申请单文件上传 URL，再 POST 原始二进制。取得成功应答后才把引用交给输入框。 */
export async function chooseAttachments(context: common.UIAbilityContext, transport: Transport, kind: string): Promise<string> {
  const file = await pickFile(context, kind)
  if (!file) return '[]'
  const type = isChatImage(file.mimeType) ? 'image' : 'file'
  const bytes = file.data.byteLength
  if (!bytes || (type === 'image' && bytes > MAX_IMAGE)) throw new Error('请使用 10 MB 以内的图片')
  const request: UploadRequest = { type, name: file.name, mimeType: file.mimeType, sizeBytes: bytes }
  const grant = await transport.rpc('attachments.createUploadUrl', request) as UploadGrant
  const client = http.createHttp()
  try {
    const response = await client.request(transport.assetUrl(grant.relativeUrl), {
      method: http.RequestMethod.POST,
      header: { 'Content-Type': file.mimeType },
      extraData: file.data,
      usingCache: false,
      maxRedirects: 0,
      connectTimeout: 10000,
      readTimeout: 120000
    })
    if (response.responseCode < 200 || response.responseCode >= 300) {
      throw new Error('主机拒绝上传（HTTP ' + response.responseCode + '）')
    }
    const item: ChatAttachment = { id: grant.attachmentId, name: file.name, mimeType: file.mimeType, type, sizeBytes: bytes }
    return JSON.stringify([item])
  } catch (error) {
    discardPending(transport, grant.attachmentId)
    throw error as Error
  } finally {
    client.destroy()
  }
}
