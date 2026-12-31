import { image } from '@kit.ImageKit'
import { resourceManager } from '@kit.LocalizationKit'
import { util } from '@kit.ArkTS'
import { http } from '@kit.NetworkKit'
import type { Project } from './Types'
import type { Transport } from '../protocol/Transport'

// 保持 T3 Code v0.1.18 ProjectIconColor 的顺序，跨设备按同一个项目名取色。
const colors: Record<string, string> = {
  gray: '#6b7280', red: '#ef4444', orange: '#f97316', amber: '#f59e0b', yellow: '#eab308',
  lime: '#84cc16', green: '#22c55e', emerald: '#10b981', teal: '#14b8a6', cyan: '#06b6d4',
  sky: '#0ea5e9', blue: '#3b82f6', indigo: '#6366f1', violet: '#8b5cf6', purple: '#a855f7',
  fuchsia: '#d946ef', pink: '#ec4899', rose: '#f43f5e'
}
const palette = Object.values(colors)

export interface ProjectMark {
  text: string
  color: string
  emoji: boolean
  lucide: string
}

/** 中日韩名称保留一个字。其余名称优先保留首词里的数字，再取末词首字母或单词尾字母。 */
function initials(name: string): string {
  const words = name.match(/[\p{L}\p{N}][\p{L}\p{N}\p{M}]*/gu)
  if (!words) return 'PR'
  const glyphs = words[0].match(/\P{M}\p{M}*/gu) ?? []
  const first = glyphs[0] || 'P'
  if (/^[\p{sc=Han}\p{sc=Hiragana}\p{sc=Katakana}\p{sc=Hangul}]/u.test(first)) return first
  const second = glyphs.slice(1).find(g => /\p{N}/u.test(g)) ||
    (words.length > 1 ? words[words.length - 1].match(/^\P{M}\p{M}*/u)?.[0] : glyphs[glyphs.length - 1]) || first
  return [first, second].map(g => g.toUpperCase().match(/^\P{M}\p{M}*/u)?.[0] || g).join('')
}

/** 自定义标记优先。目录图片等待加载或读取失败时，同步提供稳定的文字图标。 */
export function projectMark(project: Project): ProjectMark {
  const icon = project.projectIcon
  if (icon?.kind === 'emoji') return { text: icon.emoji, color: '', emoji: true, lucide: '' }
  const name = (project.sourceName ?? project.name).normalize('NFKC').trim()
  let index = 0
  for (const glyph of Array.from(name.toLowerCase() || 'project')) {
    index = (index * 31 + (glyph.codePointAt(0) ?? 0)) % palette.length
  }
  return {
    text: icon?.kind === 'monogram' ? icon.text : initials(name),
    color: icon && Object.prototype.hasOwnProperty.call(colors, icon.color) ? colors[icon.color] : palette[index],
    emoji: false, lucide: icon?.kind === 'lucide' ? icon.name : ''
  }
}

/** 鸿蒙 SVG 解码要求显式宽高。只有 viewBox 的站点图标按原始比例补齐尺寸。 */
function sizedSvg(bytes: ArrayBuffer): ArrayBuffer {
  const svg = util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(bytes))
  const tag = svg.match(/<svg\b[^>]*>/i)?.[0]
  if (!tag || (/\swidth\s*=/i.test(tag) && /\sheight\s*=/i.test(tag))) return bytes
  const box = tag.match(/\sviewBox\s*=\s*["']([^"']+)["']/i)?.[1].trim().split(/[\s,]+/).map(Number)
  if (!box || box.length !== 4 || !(box[2] > 0 && box[3] > 0)) return bytes
  const scale = 108 / Math.max(box[2], box[3])
  const width = Math.max(1, Math.round(box[2] * scale))
  const height = Math.max(1, Math.round(box[3] * scale))
  const sized = tag.replace(/\s(width|height)\s*=\s*["'][^"']*["']/gi, '')
    .replace(/^<svg/i, '<svg width="' + width + '" height="' + height + '"')
  return new util.TextEncoder().encodeInto(svg.replace(tag, () => sized)).buffer
}

/** 按最长边缩放到 36 vp 的三倍像素，只保留缩略图供多个列表共用。 */
async function thumbnail(bytes: ArrayBuffer, svg = false): Promise<image.PixelMap> {
  const source = image.createImageSource(svg ? sizedSvg(bytes) : bytes)
  try {
    const { size } = await source.getImageInfo()
    const scale = 108 / Math.max(size.width, size.height, 1)
    return await source.createPixelMap({ desiredSize: {
      width: Math.max(1, Math.round(size.width * scale)), height: Math.max(1, Math.round(size.height * scale))
    } })
  } finally {
    await source.release()
  }
}

// 矢量路径取自桌面端 lucide-react 0.564.0 的 iconNode，包含旧名称别名，仅在有自定义图标时读取。
let vectors: Promise<Record<string, string>> | undefined

/** 与桌面端一样将短横线名称还原为 Lucide 导出名，仅从随包资源取图。 */
async function drawLucide(manager: resourceManager.ResourceManager, mark: ProjectMark): Promise<image.PixelMap | undefined> {
  if (!vectors) {
    try {
      vectors = manager.getRawFileContent('lucide.json').then(bytes =>
        JSON.parse(util.TextDecoder.create('utf-8').decodeToString(bytes)))
      await vectors
    } catch {
      vectors = undefined
      return undefined
    }
  }
  const name = mark.lucide.split('-').map(word => word.charAt(0).toUpperCase() + word.slice(1)).join('')
  const body = (await vectors)[name]
  if (!body) return undefined
  const svg = '<svg xmlns="http://www.w3.org/2000/svg" width="108" height="108" viewBox="0 0 24 24" ' +
    'fill="none" stroke="' + mark.color + '" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">' +
    body.replace(/currentColor/g, mark.color) + '</svg>'
  return thumbnail(new util.TextEncoder().encodeInto(svg).buffer)
}

/** 由项目所属主机发现图标。缺图标记无需发起下载，签名地址不写入缓存。 */
async function fetchIcon(client: Transport, project: Project): Promise<image.PixelMap | undefined> {
  const resource = { _tag: 'project-favicon', cwd: project.cwd, path: project.faviconPath || undefined }
  const { relativeUrl } = await client.rpc('assets.createUrl', { resource })
  if (/\/project-favicon-missing([?#]|$)/.test(relativeUrl)) return undefined
  if (/^data:image\/[\w.+-]+;base64,/i.test(relativeUrl)) {
    const bytes = await new util.Base64Helper().decode(relativeUrl.slice(relativeUrl.indexOf(',') + 1))
    return thumbnail(bytes.buffer, relativeUrl.startsWith('data:image/svg+xml'))
  }
  const url = client.assetUrl(relativeUrl)
  const request = http.createHttp()
  try {
    const result = await request.request(url, {
      method: http.RequestMethod.GET, expectDataType: http.HttpDataType.ARRAY_BUFFER, usingCache: false,
      maxRedirects: 0, maxLimit: 5 * 1024 * 1024, connectTimeout: 8000, readTimeout: 10000
    })
    if (result.responseCode !== 200 || !(result.result instanceof ArrayBuffer)) throw new Error('项目图标不可用')
    return await thumbnail(result.result, /\.svg([?#]|$)/i.test(relativeUrl))
  } catch {
    throw new Error('项目图标不可用')
  } finally {
    request.destroy()
  }
}

// 滚动经过大量项目时限制同时进行的取图和解码，给会话请求留出空间。
const waiting: Array<() => void> = []
let available = 4

/** 缓存命中时跳过队列，每个不同目录只占用一个名额。 */
async function queuedIcon(client: Transport, project: Project): Promise<image.PixelMap | undefined> {
  if (available > 0) available--
  else await new Promise<void>(resume => waiting.push(resume))
  try {
    return await fetchIcon(client, project)
  } finally {
    const resume = waiting.shift()
    if (resume) resume()
    else available++
  }
}

interface IconEntry {
  expires: number
  picture: Promise<image.PixelMap | undefined>
}

// 每条连接单独缓存，断开后可随连接回收。同一主机下多个会话和面板共用在途请求。
const hostIcons = new WeakMap<Transport, Map<string, IconEntry>>()
const localIcons = new Map<string, IconEntry>()

/** 缓存最近使用的图标和缺图结果，临时网络错误只短暂保留。 */
export function projectPicture(project: Project, mark: ProjectMark, manager: resourceManager.ResourceManager,
  client: Transport | null): Promise<image.PixelMap | undefined> {
  let cache = localIcons
  let key = mark.lucide + mark.color
  if (!mark.lucide) {
    if (project.projectIcon || !client || !project.cwd || project.scratch) return Promise.resolve(undefined)
    cache = hostIcons.get(client) ?? new Map<string, IconEntry>()
    hostIcons.set(client, cache)
    key = JSON.stringify([project.cwd, project.faviconPath])
  }
  const previous = cache.get(key)
  cache.delete(key)
  if (previous && previous.expires > Date.now()) {
    cache.set(key, previous)
    return previous.picture
  }
  const picture = mark.lucide ? drawLucide(manager, mark) : queuedIcon(client!, project)
  const entry: IconEntry = {
    expires: Date.now() + 30 * 60 * 1000,
    picture: picture.catch(() => {
      entry.expires = Date.now() + 15000
      return undefined
    })
  }
  if (cache.size >= 96) cache.delete(cache.keys().next().value)
  cache.set(key, entry)
  return entry.picture
}
