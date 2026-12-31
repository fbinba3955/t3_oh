import type { Project, Shell, Thread } from './Types'

/** 聚合列表使用组合键，协议、草稿和缓存始终使用主机原始标识。 */
export function listKey(host: string, id: string): string {
  return JSON.stringify([host, id])
}

/** 只生成界面投影。保留未变更行的引用，不将跨主机 ID 写回单机快照。 */
export class HostList {
  private rows = new WeakMap<Thread, Thread>()

  /** 每台电脑独立维护投影，重命名后重新生成该电脑的来源标签。 */
  project(shell: Shell, host: string, label: string): Shell {
    const projects: Project[] = shell.projects.map(p => ({
      ...p, id: listKey(host, p.id), name: label + ' · ' + p.name, sourceId: host, sourceName: p.name
    }))
    const threads = shell.threads.map(t => {
      const cached = this.rows.get(t)
      if (cached?.sourceId === host && cached.sourceLabel === label) return cached
      const row: Thread = {
        ...t, id: listKey(host, t.id), sourceId: host, sourceLabel: label, originalId: t.id,
        project: listKey(host, t.project), parentId: t.parentId ? listKey(host, t.parentId) : undefined
      }
      this.rows.set(t, row)
      return row
    })
    return { projects, threads, models: [] }
  }
}
