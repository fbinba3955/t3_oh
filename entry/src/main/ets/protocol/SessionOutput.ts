/** 实时命令输出只给展开的卡片保留一段尾部，避免刷屏时无限增长。 */
const tailLimit = 64 * 1024

/** 处理主机返回的终端文本，过滤颜色控制码，支持横跨数据帧的进度条和回车。 */
export class SessionOutput {
  private tail = ''
  private escape = ''
  private truncated = false

  /** 实时窗口限制长度，历史明文则保留主机返回的完整正文。 */
  constructor(private readonly limit: number = tailLimit) {}

  /** replace 用于初始和最终结果，append 只拼进新增片段。 */
  apply(frame: any): string {
    if (frame.kind === 'replace') {
      this.tail = ''
      this.escape = ''
      this.truncated = false
    }
    const text = this.escape + frame.text
    // 终端链接和窗口标题使用 OSC，链接本身与颜色控制字均不作为用户输出显示。
    const partial = text.match(/(?:\x1b(?:\[[0-?]*[ -/]*|\][^\x07\x1b]{0,2048}\x1b?)?|\r)$/)?.[0] || ''
    this.escape = frame.running ? partial : ''
    const clean = text.substring(0, text.length - partial.length)
      .replace(/\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)/g, '')
      .replace(/\x1b\[[0-?]*[ -/]*[@-~]/g, '')
      .replace(/\r\n/g, '\n')
    if (clean.includes('\r')) {
      let offset = 0
      for (let at = clean.indexOf('\r'); at !== -1; at = clean.indexOf('\r', offset)) {
        this.tail += clean.slice(offset, at)
        this.tail = this.tail.slice(0, this.tail.lastIndexOf('\n') + 1)
        offset = at + 1
      }
      this.tail += clean.slice(offset)
    } else {
      this.tail += clean
    }
    this.truncated = this.truncated || frame.truncated || this.tail.length > this.limit
    if (this.tail.length > this.limit) this.tail = this.tail.slice(-this.limit)
    return this.truncated ? '… 已省略较早的输出 …\n' + this.tail : this.tail
  }
}

/** 完整命令也可能含进度重绘和控制码。普通纯文本保持零额外拷贝。 */
export function storedOutput(text?: string): string {
  if (!text || !/[\r\x1b]/.test(text)) return text || ''
  return new SessionOutput(text.length).apply({ kind: 'replace', text, running: false, truncated: false })
}
