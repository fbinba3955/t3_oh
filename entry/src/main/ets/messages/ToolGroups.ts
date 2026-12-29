import { Message } from '../model/Types'

/** 折叠时显示最新一条，失败数和运行提示只统计前面被隐藏的工具调用。 */
export interface ToolGroup {
  firstId: string
  lastId: string
  extra: number
  expanded: boolean
  failed: number
  running: boolean
}

/** 可见行沿用原消息对象，历史锚点可通过任一成员找回所属分组。 */
export interface TimelineRows {
  items: Message[]
  groups: Map<string, ToolGroup>
}

/** 只合并相邻的工具行，正文、思考、审批以及预览中被略去的消息一律分隔。 */
function continuesGroup(next: Message | undefined): boolean {
  return next?.role === 'tool' && !next.toolGroupBreak
}

/** 命令也属于工具。补页时组首可能前移，原来展开的成员仍能标识这一组。 */
export function groupTools(messages: Message[], opened: Set<string>): TimelineRows {
  const items: Message[] = []
  const groups = new Map<string, ToolGroup>()
  for (let i = 0; i < messages.length; i++) {
    const first = messages[i]
    if (first.role !== 'tool' || !continuesGroup(messages[i + 1])) {
      items.push(first)
      continue
    }
    const start = i
    const group: ToolGroup = {
      firstId: first.id, lastId: first.id, extra: 0, expanded: opened.has(first.id), failed: 0, running: false
    }
    groups.set(first.id, group)
    while (continuesGroup(messages[i + 1])) {
      const hidden = messages[i]
      if (hidden.status === 'failed' || (hidden.exitCode != null && hidden.exitCode !== 0)) group.failed++
      if (hidden.status === 'running' || hidden.status === 'pending' || hidden.status === 'waiting') group.running = true
      const next = messages[++i]
      groups.set(next.id, group)
      group.lastId = next.id
      group.extra++
      if (opened.has(next.id)) group.expanded = true
    }
    if (group.expanded) {
      for (let index = start; index <= i; index++) items.push(messages[index])
    } else {
      items.push(messages[i])
    }
  }
  return { items, groups }
}
