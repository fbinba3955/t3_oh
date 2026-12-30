/** 线程间只传普通数据。文件目标与展示文案分开，避免用缩写的标签替代完整路径。 */
export interface TextPart {
  kind: string
  text: string
  path?: string
  line?: number
  threadId?: string
  bareThread?: boolean
  environmentId?: string
}

export interface MarkdownBlock {
  key: string
  kind: string
  level: number
  label: string
  text: string
  parts: TextPart[]
  rows: TextPart[][][]
  widths: number[]
}

// 支持编译器的 :42:3、编辑器的 :L42、仓库链接的 #L42-L50，定位到起始行。
const lineSuffix = /(?:#L|:L?)(\d+)(?:(?:C|:)\d+)?(?:-L?\d+)?$/i

/** 只解析有两个独立标识的 v2 会话链接。链接不负责连接主机或打开外部应用。 */
function threadPart(label: string, target: string): TextPart | undefined {
  const uri = target.replace(/^<(.+)>$/, '$1')
  const match = /^t3-thread:\/\/v2\/([^/?#\s]+)\/([^/?#\s]+)$/i.exec(uri)
  if (!match || !label.trim()) return
  // 应用内链接的会话标识本身可含 %3A。解码会使委派会话与主机列表中的原始 ID 不一致。
  const environmentId = match[1]
  const threadId = match[2]
  for (const id of [environmentId, threadId]) {
    if (id === '.' || id === '..' || /[\\/?#\s\x00-\x1f\x7f]/.test(id)) return
  }
  return { kind: 'thread', text: label, threadId, environmentId }
}

/** 等待工作线程排版时只显示合法的会话名称，防止长地址在首帧撑开消息。 */
export function pendingText(source: string): string {
  if (!/t3-thread:\/\//i.test(source)) return source
  return source.replace(/\[([^\]\n]+)\]\((<?t3-thread:\/\/v2\/[^\s()]+>?)\)/gi,
    (raw: string, label: string, target: string) => threadPart(label, target)?.text || raw)
}

/** 只将本地文件引用交给工作区。保留绝对路径，让当前项目判断是否在工作区内。 */
function filePart(label: string, target: string, explicit: boolean): TextPart | undefined {
  let path = target.replace(/^<(.+)>$/, '$1').replace(/^file:\/\//i, '')
  if (/^[a-z][a-z\d+.-]*:\/\//i.test(path) || path.startsWith('//')) return
  const location = lineSuffix.exec(path)
  if (location) path = path.slice(0, location.index)
  if (!path || /^(?![a-z]:[\\/])[a-z][a-z\d+.-]*:/i.test(path) || /[\r\n?#]/.test(path)) return
  if (!explicit && !location && !/[/\\][^/\\]+\.[\w-]+$/.test(path)) return
  if (!/[/\\]/.test(path) && !/\.[\w-]+$/.test(path) && !/^(Dockerfile|Makefile|LICENSE|README)$/.test(path)) return
  if (path.includes('%')) {
    try {
      path = decodeURIComponent(path)
    } catch {
      // 路径本身也可以包含百分号，保留原文。
    }
  }
  const position = location || lineSuffix.exec(label)
  return { kind: 'file', text: label, path, line: position ? Math.max(1, Number(position[1])) : 1 }
}

/** 仅在普通正文里查找裸会话地址，标点留在原文中，反引号、带标签链接与网址由外层处理。 */
function appendPlain(parts: TextPart[], text: string): void {
  const token = /(?:^|[\s([{<（，。；：“、【"'：,:;\u4e00-\u9fa5])(t3-thread:\/\/v2\/[\w.~:%-]+\/[\w.~:%-]*[\w~%-])(?=$|[\s)\]}>），。；：、！”？】"',;!]|[.?]+(?:\s|$))/gi
  let from = 0
  let match: RegExpExecArray | null
  while ((match = token.exec(text)) !== null) {
    const value = match[1]
    if (/%(?![\da-f]{2})/i.test(value)) continue
    const link = threadPart(value, value)
    if (!link) continue
    const start = token.lastIndex - value.length
    if (start > from) parts.push({ kind: 'plain', text: text.slice(from, start) })
    link.bareThread = true
    parts.push(link)
    from = token.lastIndex
  }
  if (from < text.length) parts.push({ kind: 'plain', text: text.slice(from) })
}

/** 识别行内格式和带行号的裸路径。网址整体保留，避免将其中的路径误认为项目文件。 */
function inline(source: string): TextPart[] {
  const parts: TextPart[] = []
  const token = /`([^`\n]+)`|\[([^\]\n]+)\]\(((?:[^()\n]|\([^()\n]*\))+)\)|https?:\/\/[^\s<>()]+|\*\*([^*\n]+)\*\*|__([^_\n]+)__|~~([^~\n]+)~~|\*([^*\n]+)\*|(?:^|[\s([{（，。；：“])((?:[A-Za-z]:)?[./\\\w@~\-\u4e00-\u9fa5]+\.[\w-]+(?:#L|:L?)\d+(?:(?:C|:)\d+)?(?:-L?\d+)?)/gi
  let from = 0
  let match: RegExpExecArray | null
  while ((match = token.exec(source)) !== null) {
    // 裸引用前的空白或标点仍属于上文。
    const value = match[8] || match[0]
    const start = token.lastIndex - value.length
    if (start > from) appendPlain(parts, source.slice(from, start))
    if (match[1]) {
      parts.push(filePart(match[1], match[1], false) || { kind: 'inline', text: match[1] })
    } else if (match[2]) {
      const label = match[2].replace(/^`(.+)`$/, '$1')
      parts.push(threadPart(label, match[3]) || filePart(label, match[3], true) ||
        { kind: 'plain', text: label + '（' + match[3] + '）' })
    } else if (match[4] || match[5] || match[6] || match[7]) {
      // 强调文字中常包含文件链接，保留链接的点击范围和跳转目标。
      const kind = match[6] ? 'strike' : match[7] ? 'italic' : 'bold'
      for (const child of inline(match[4] || match[5] || match[6] || match[7])) {
        if (child.kind === 'plain') child.kind = kind
        parts.push(child)
      }
    } else {
      parts.push(filePart(value, value, false) || { kind: 'plain', text: value })
    }
    from = token.lastIndex
  }
  if (from < source.length) appendPlain(parts, source.slice(from))
  return parts
}

// 按词法着色，不执行代码。语言未标注时仍能区分常用关键字、字符串、注释和数字。
const keywords = new Set(('abstract as async await break case catch class const continue def default do else enum export ' +
  'extends false final finally fn for from func function if implements import in instanceof interface is let match new ' +
  'nil None null of override package private protected public raise readonly return self static struct super switch this ' +
  'throw throws true try type typeof undefined val var void when while with yield SELECT FROM WHERE AND OR ORDER BY ' +
  'INSERT INTO UPDATE DELETE CREATE TABLE JOIN LIMIT').split(' '))

/** 限制高亮节点数量，超长内容剩余部分按原样显示和复制。 */
function highlight(source: string, language: string): TextPart[] {
  const parts: TextPart[] = []
  const hashComments = /^(sh|shell|bash|zsh|python|py|ruby|rb|yaml|yml|toml|dockerfile)$/i.test(language)
  const token = /\/\/[^\n]*|\/\*[\s\S]*?(?:\*\/|$)|"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|`(?:\\.|[^`\\])*`|#|\b(?:0x[\da-fA-F]+|\d+(?:\.\d+)?|[A-Za-z_$]\w*)\b/g
  let from = 0
  let match: RegExpExecArray | null
  while (parts.length < 480 && (match = token.exec(source)) !== null) {
    let word = match[0]
    let kind = ''
    if (word === '#' && hashComments) {
      const end = source.indexOf('\n', match.index)
      token.lastIndex = end < 0 ? source.length : end
      word = source.slice(match.index, token.lastIndex)
      kind = 'comment'
    } else if (word[0] === '/') kind = 'comment'
    else if (/^["'`]/.test(word)) kind = 'string'
    else if (/^\d/.test(word)) kind = 'number'
    else if (keywords.has(word)) kind = 'keyword'
    else if (source[token.lastIndex] === '(') kind = 'call'
    if (!kind) continue
    if (match.index > from) parts.push({ kind: 'plain', text: source.slice(from, match.index) })
    parts.push({ kind, text: word })
    from = token.lastIndex
  }
  if (from < source.length) parts.push({ kind: 'plain', text: source.slice(from) })
  return parts
}

/** 忽略反引号内的管道符以及转义分隔符，保留首尾空单元格。 */
function cells(line: string): string[] {
  const inner = line.trim().replace(/^\|/, '').replace(/\|$/, '')
  const row: string[] = []
  let value = ''
  let code = false
  for (let i = 0; i < inner.length; i++) {
    const ch = inner[i]
    if (ch === '\\' && inner[i + 1] === '|') {
      value += '|'
      i++
    } else if (ch === '|' && !code) {
      row.push(value.trim())
      value = ''
    } else {
      if (ch === '`') code = !code
      value += ch
    }
  }
  row.push(value.trim())
  return row
}

/** 表头和表体共用列宽，按中文全角字符估算宽度，长文本在单元格内折行。 */
function table(block: MarkdownBlock, rows: string[][]): void {
  const count = rows[0].length
  block.widths = Array(count).fill(5)
  for (const row of rows) {
    const values: TextPart[][] = []
    for (let column = 0; column < count; column++) {
      const text = row[column] || ''
      const parts = inline(text)
      const width = parts.map(part => part.text).join('').replace(/[^\x00-\xff]/g, 'xx').length * 0.58
      block.widths[column] = Math.min(19, Math.max(block.widths[column], width))
      values.push(parts)
    }
    block.rows.push(values)
  }
}

/** 按内容生成稳定键，流式追加只重建变化的块，避免用整段代码作为界面节点标识。 */
function blockKey(start: number, source: string): string {
  let hash = 0
  for (let i = 0; i < source.length; i++) hash = Math.imul(hash, 31) + source.charCodeAt(i) | 0
  return start + '/' + source.length + '/' + hash
}

const fence = /^ {0,3}(`{3,}|~{3,})(.*)$/
const heading = /^ {0,3}(#{1,6})\s+(.+)$/
const bullet = /^(\s*)([-+*]|\d+[.)])\s+(.+)$/
const quote = /^\s*>\s?/
const divider = /^ {0,3}(?:-{3,}|\*{3,}|_{3,})\s*$/

/** 仅在分隔行和表头匹配时开启表格，普通含有管道符的命令保持原样。 */
function startsTable(lines: string[], index: number): boolean {
  if (!lines[index].includes('|') || !lines[index + 1]?.includes('|')) return false
  const separators = cells(lines[index + 1])
  return separators.every(value => /^:?-{3,}:?$/.test(value)) && cells(lines[index]).length === separators.length
}

/** 在工作线程按块解析完整快照，尚未闭合的代码围栏也能随生成进度显示。 */
export function parseMarkdown(source: string): MarkdownBlock[] {
  const lines = source.split(/\r?\n/)
  const blocks: MarkdownBlock[] = []
  let index = 0
  while (index < lines.length) {
    const start = index
    const line = lines[index++]
    if (!line.trim()) continue
    const block: MarkdownBlock = {
      key: '', kind: 'paragraph', label: '', level: 0, text: '', parts: [], rows: [], widths: []
    }
    const opening = fence.exec(line)
    const title = heading.exec(line)
    const item = bullet.exec(line)
    if (opening) {
      block.kind = 'code'
      block.label = opening[2].trim().split(/\s+/)[0]
      const content = index
      while (index < lines.length) {
        const end = fence.exec(lines[index])
        if (end && end[1].startsWith(opening[1]) && !end[2].trim()) break
        index++
      }
      block.text = lines.slice(content, index).join('\n')
      block.parts = highlight(block.text, block.label)
      if (index < lines.length) index++
    } else if (startsTable(lines, start)) {
      block.kind = 'table'
      const rows = [cells(line)]
      index++
      while (index < lines.length && lines[index].includes('|') && !fence.test(lines[index])) {
        rows.push(cells(lines[index++]))
      }
      table(block, rows)
    } else if (title) {
      block.kind = 'heading'
      block.level = title[1].length
      block.parts = inline(title[2].replace(/\s+#+\s*$/, ''))
    } else if (divider.test(line)) {
      block.kind = 'divider'
    } else if (quote.test(line)) {
      block.kind = 'quote'
      while (index < lines.length && quote.test(lines[index])) index++
      block.parts = inline(lines.slice(start, index).map(value => value.replace(quote, '')).join('\n'))
    } else if (item) {
      block.kind = 'list'
      block.level = Math.min(4, Math.floor(item[1].length / 2))
      const task = /^\[([xX ])\]\s+/.exec(item[3])
      block.label = task ? (task[1] === ' ' ? '☐' : '☑') : (item[2].length === 1 ? '•' : item[2])
      block.parts = inline(task ? item[3].slice(task[0].length) : item[3])
    } else {
      while (index < lines.length) {
        const next = lines[index]
        if (!next.trim() || fence.test(next) || heading.test(next) || quote.test(next) ||
          bullet.test(next) || divider.test(next) || startsTable(lines, index)) break
        index++
      }
      block.parts = inline(lines.slice(start, index).join('\n'))
    }
    block.key = blockKey(start, lines.slice(start, index).join('\n'))
    blocks.push(block)
  }
  return blocks
}
