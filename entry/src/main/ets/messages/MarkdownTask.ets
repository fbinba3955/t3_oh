import { MarkdownBlock, parseMarkdown } from './Markdown'

/** 任务只接收消息正文，工作线程无需加载任何 ArkUI 组件。 */
@Concurrent
export function parseMessage(source: string): MarkdownBlock[] {
  return parseMarkdown(source)
}
