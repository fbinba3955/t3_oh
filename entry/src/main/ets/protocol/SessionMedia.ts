/** 电脑端 Markdown 链接的媒体内容按路径请求，普通代码链接交由工作区处理。 */
const mediaTypes: Record<string, string> = {
  png: 'image/png', jpg: 'image/jpeg', jpeg: 'image/jpeg', gif: 'image/gif', webp: 'image/webp',
  bmp: 'image/bmp', svg: 'image/svg+xml', mp4: 'video/mp4', mov: 'video/quicktime',
  m4v: 'video/mp4', webm: 'video/webm', pdf: 'application/pdf', html: 'text/html', htm: 'text/html'
}

/** 合并协议附件和助手回复中出现的本机图片、文档、视频，不自动访问第三方 URL。 */
export function mediaJson(row: any): string | undefined {
  const files = [...(row.attachments ?? [])]
  if (row.type === 'assistant_message' && !row.streaming && row.text?.includes('](')) {
    const links = /\]\(<?((?:file:\/\/)?\/[^\n)>]+)>?\)/g
    const seen = new Set<string>()
    let match: RegExpExecArray | null
    while ((match = links.exec(row.text)) !== null) {
      let path = match[1].replace(/^file:\/\//, '')
      if (path.startsWith('//')) continue
      try { path = decodeURIComponent(path) } catch { continue }
      const name = path.substring(path.lastIndexOf('/') + 1)
      const extension = name.substring(name.lastIndexOf('.') + 1).toLowerCase()
      const mimeType = mediaTypes[extension]
      if (!Object.prototype.hasOwnProperty.call(mediaTypes, extension) || seen.has(path)) continue
      seen.add(path)
      files.push({ type: mimeType.startsWith('image/') ? 'image' : 'file', threadId: row.threadId, path,
        name, id: row.id + '-' + files.length, mimeType, sizeBytes: 0 })
    }
  }
  return files.length ? JSON.stringify(files) : undefined
}

/** html_render 可能经由 MCP 结构化对象、文本块或命令结果传回，保留主机提供的附件 ID。 */
function htmlReference(data: any, depth: number = 0): any {
  if (!data || depth > 5 || data.isError || data.is_error || data.error) return undefined
  if (typeof data === 'string') {
    if (data.length > 16384) return undefined
    try { return htmlReference(JSON.parse(data), depth + 1) } catch { return undefined }
  }
  if (Array.isArray(data)) {
    for (const block of data.slice(0, 16)) {
      const result = htmlReference(block?.text, depth + 1)
      if (result) return result
    }
    return undefined
  }
  if (typeof data.htmlRender?.attachmentId === 'string') return data.htmlRender
  const nested = data.structuredContent ?? data.content ?? data.text
  if (nested) return htmlReference(nested, depth + 1)
  if (typeof data.output === 'string') {
    return htmlReference(data.output.split('\nCommand output:\n').pop(), depth + 1)
  }
  return undefined
}

/** HTML 与文件附件使用同一个打开入口，消息体不混入整页源码。 */
export function htmlJson(row: any): string | undefined {
  if (!row.toolName?.endsWith('html_render')) return undefined
  const html = htmlReference(row.output)
  if (!html) return undefined
  return JSON.stringify([{ id: html.attachmentId, type: 'file', name: (html.title || 'HTML') + '.html',
    mimeType: 'text/html', sizeBytes: 0 }])
}
