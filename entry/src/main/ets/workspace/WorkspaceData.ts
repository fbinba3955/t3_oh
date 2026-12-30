import type { Transport } from '../protocol/Transport'

export interface FileEntry {
  path: string
  kind: string
  ignored?: boolean
}

export interface FileEntries {
  entries: FileEntry[]
  truncated: boolean
}

export interface FileBody {
  contents: string
  truncated: boolean
  byteLength: number
}

export interface Quota {
  id: string
  // 同一实例下的限额窗口在用量页合并到一张卡片。
  providerId?: string
  name: string
  label: string
  remaining: number
  reset: string
}

interface Provider {
  instanceId: string
  displayName?: string
  driver: string
  enabled: boolean
  usageLimits?: {
    windows: { id: string; label: string; usedPercent: number; resetsAt?: string }[]
    needsUsageAccess?: boolean
    unavailable?: { reason: string }
  }
}

interface Projection {
  runs: { id: string; status: string }[]
  checkpoints: { runId: string | null; status: string; appRunOrdinal: number | null }[]
}

interface Changes {
  diff: string
  repositories?: { relativePath: string; diff: string }[]
}

interface LocalStatus {
  refName: string | null
  isRepo: boolean
  workingTree: { fileCount?: number; files: { path: string }[] }
}

/** 仅订阅本地状态，避免为只读面板触发远端 PR 查询。 */
export function watchGit(client: Transport, cwd: string, update: (status: string) => void): () => void {
  return client.subscribe('subscribeVcsStatus', { cwd, includeRemote: false, omitWorkingTreeFiles: true },
    (event: { local?: LocalStatus }) => {
      const local = event.local
      if (!local) return
      const count = local.workingTree.fileCount ?? local.workingTree.files.length
      update(local.isRepo ? (local.refName || '分离 HEAD') + ' · ' + count + ' 个未提交' : '非 Git 仓库')
    }, () => update('Git 状态不可用'))
}

/** 服务端按完整项目相对路径返回文件。输入查询后改用主机索引，避免递归枚举目录。 */
export async function readDirectory(client: Transport, cwd: string, directoryPath: string, query: string): Promise<FileEntries> {
  if (query.trim()) {
    return client.rpc('projects.searchEntries', { cwd, query: query.trim(), kind: 'file', limit: 150 })
  }
  const result: FileEntries = await client.rpc('projects.listEntries', { cwd, directoryPath })
  result.entries.sort((a, b) => a.kind === b.kind ? a.path.localeCompare(b.path, 'zh-CN') : a.kind === 'directory' ? -1 : 1)
  return result
}

/** 预览只读取文本，允许展示主机返回的截断标记。 */
export function readFile(client: Transport, cwd: string, relativePath: string): Promise<FileBody> {
  return client.rpc('projects.readFile', { cwd, relativePath })
}

/** 单独申请可下载的签名，避免 projects.readFile 的 1 MiB 预览限制。 */
export async function fileDownloadUrl(client: Transport, cwd: string, threadId: string, path: string): Promise<string> {
  const resource = threadId ? { _tag: 'media-file', threadId, path, disposition: 'attachment', hostOnly: true } :
    { _tag: 'draft-workspace-file', cwd, path, disposition: 'attachment' }
  const result = await client.rpc('assets.createUrl', { resource })
  return client.assetUrl(result.relativeUrl)
}

/** 与主机 CheckpointDiffQuery 对齐，限已结束且有轮次的快照；多仓库去掉重复序号。 */
export async function readTurns(client: Transport, threadId: string): Promise<number[]> {
  const projection: Projection = await client.rpc('orchestration.getThreadProjection',
    { threadId, fields: ['checkpoints', 'runs'], omitCheckpointFiles: true })
  const settled = new Set(projection.runs.filter(run =>
    ['completed', 'interrupted', 'cancelled', 'failed'].includes(run.status)).map(run => run.id))
  const turns = new Set<number>()
  for (const checkpoint of projection.checkpoints) {
    if (checkpoint.runId && settled.has(checkpoint.runId) && checkpoint.appRunOrdinal &&
        (checkpoint.status === 'ready' || checkpoint.status === 'missing')) {
      turns.add(checkpoint.appRunOrdinal)
    }
  }
  return Array.from(turns).sort((a, b) => b - a)
}

/** 统一以扁平行展示，长补丁只为屏幕内条目创建 ArkUI 节点。 */
export interface DiffRow {
  kind: string
  path: string
  number: number
  text: string
  additions: number
  deletions: number
}

/** Git 在带空格、中文或制表符的路径中使用带引号的 C 风格转义。 */
function pathName(value: string): string {
  const path = value.split('\t')[0]
  if (!path.startsWith('"')) return path.replace(/^[ab]\//, '')
  try {
    const quoted = path.replace(/(?:\\[0-7]{3})+/g, (bytes: string) => {
      const encoded = bytes.replace(/\\([0-7]{3})/g, (_: string, octal: string) =>
        '%' + parseInt(octal, 8).toString(16).padStart(2, '0'))
      return decodeURIComponent(encoded)
    })
    return JSON.parse(quoted).replace(/^[ab]\//, '')
  } catch {
    return path
  }
}

/** 解析标准 unified diff，删除行标记旧文件行号；其余标记新文件行号。 */
async function appendPatch(rows: DiffRow[], patch: string, prefix: string): Promise<void> {
  const truncated = patch.endsWith('\n\n[truncated]')
  const lines = (truncated ? patch.slice(0, -13) : patch).split('\n')
  let header: DiffRow | undefined
  let oldLine = 0
  let newLine = 0
  let inHunk = false
  for (let i = 0; i < lines.length; i++) {
    // 对特别长的补丁分批让出 UI 线程。
    if (i > 0 && i % 1500 === 0) await new Promise<void>(resolve => setTimeout(resolve, 0))
    const line = lines[i]
    if (line.startsWith('diff --git ')) {
      const path = line.slice(11).split(/ "?b\//).pop() || ''
      header = { path: prefix + pathName(path.replace(/"$/, '')), text: '', kind: 'file', number: 0, additions: 0, deletions: 0 }
      rows.push(header)
      inHunk = false
      continue
    }
    if (!header) continue
    if (line.startsWith('@@ ')) {
      const match = /^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@/.exec(line)
      if (!match) continue
      oldLine = Number(match[1])
      newLine = Number(match[2])
      inHunk = true
      rows.push({ path: header.path, text: line, kind: 'hunk', number: 0, additions: 0, deletions: 0 })
    } else if (!inHunk) {
      if (line.startsWith('--- ') || line.startsWith('+++ ')) {
        const path = pathName(line.slice(4))
        if (path !== '/dev/null') header.path = prefix + path
      } else if (line.startsWith('Binary files ') || line.startsWith('GIT binary patch')) {
        header.text = '二进制文件'
      } else if (line.startsWith('rename from ')) {
        header.text = '原路径 ' + prefix + line.slice(12)
      } else if (line.startsWith('rename to ')) {
        header.path = prefix + line.slice(10)
      }
    } else if (line[0] === '-' || line[0] === '+' || line[0] === ' ') {
      const deletion = line[0] === '-'
      const addition = line[0] === '+'
      if (addition) header.additions++
      if (deletion) header.deletions++
      rows.push({ path: header.path, text: line, kind: deletion ? 'del' : addition ? 'add' : 'context',
        number: deletion ? oldLine : newLine, additions: 0, deletions: 0 })
      if (!addition) oldLine++
      if (!deletion) newLine++
    }
  }
  if (truncated) rows.push({ path: '', text: '主机只返回了部分改动', kind: 'hunk', number: 0, additions: 0, deletions: 0 })
}

/** “本轮”对比相邻检查点，“累计”从会话起点到所选轮次，“工作区”展示当前未提交改动。 */
export async function readDiff(client: Transport, threadId: string, cwd: string, scope: number,
  toTurnCount: number, whitespace: string): Promise<DiffRow[]> {
  // 跟随主机时省略字段，显式显示空白时必须传 false。
  const options = whitespace === 'ignore' || whitespace === 'show' ? { ignoreWhitespace: whitespace === 'ignore' } : {}
  const rows: DiffRow[] = []
  if (scope === 2) {
    const preview: { sources: { diff: string; truncated: boolean }[] } = await client.rpc('review.getDiffPreview',
      { cwd, sourceKind: 'working-tree', ...options })
    for (const source of preview.sources) {
      await appendPatch(rows, source.diff + (source.truncated ? '\n\n[truncated]' : ''), '')
    }
    return rows
  }
  const data: Changes = scope === 0 && toTurnCount > 1 ?
    await client.rpc('orchestration.getTurnDiff', { threadId, fromTurnCount: toTurnCount - 1, toTurnCount, ...options }) :
    await client.rpc('orchestration.getFullThreadDiff', { threadId, toTurnCount, ...options })
  await appendPatch(rows, data.diff, '')
  for (const repo of data.repositories ?? []) {
    await appendPatch(rows, repo.diff, repo.relativePath ? repo.relativePath + '/' : '')
  }
  return rows
}

/** 实例和时间窗口分别列出，不将同一模型下的多个账号合并。 */
export async function readQuota(client: Transport, refresh: boolean): Promise<Quota[]> {
  if (refresh) await client.rpc('server.refreshProviders', { fresh: true, limitsOnly: true, omitProviders: true })
  const config: { providers: Provider[] } = await client.rpc('server.getConfig', {})
  const data: Quota[] = []
  for (const provider of config.providers) {
    if (!provider.enabled) continue
    const limits = provider.usageLimits
    const name = provider.displayName || provider.instanceId
    if (!limits?.windows.length) {
      data.push({ id: provider.instanceId, providerId: provider.instanceId, name, label: limits?.needsUsageAccess ? '需要在主机授权读取用量' : '主机暂无额度数据',
        remaining: -1, reset: '' })
      continue
    }
    for (const window of limits.windows) {
      data.push({ id: provider.instanceId + '/' + window.id, providerId: provider.instanceId, name, label: window.label,
        remaining: Math.round((100 - window.usedPercent) * 10) / 10,
        reset: window.resetsAt ? new Date(window.resetsAt).toLocaleString() + ' 重置' : '' })
    }
  }
  return data
}

/** 外部限额只读取展示所需字段，不传递登录邮箱、工作区、凭据指纹或接口地址。 */
interface LimitWindow {
  label: string
  usedPercent: number
  resetsAt?: string
  overageAllowed?: boolean
}

interface LimitSource {
  kind: 'cliproxy' | 'http'
  label: string
  accounts: { driver: string; usageLimits: { windows: LimitWindow[]; needsUsageAccess?: boolean } }[]
  quotaAccounts?: { label: string; windows: LimitWindow[] }[]
  error?: string
  unreadProviders?: string[]
}

/** 外部名称可能由账号文件名或接口地址生成，含身份、链接或授权串时改用通用名称。 */
function quotaLabel(value: string, fallback: string): string {
  const label = value?.trim()
  return !label || /@|:\/\/|\.json$|bearer\s|(?:token|api[_-]?key)\s*[:=]|[\w-]{32,}/i.test(label) ? fallback : label
}

/** 来源事件每次都包含完整列表。行号仅作本页标识，避免把账号文件名放入视图的键。 */
function sourceQuotas(sources: LimitSource[]): Quota[] {
  const items: Quota[] = []
  sources.forEach((source, index) => {
    if (source.kind !== 'http' && source.kind !== 'cliproxy') return
    const key = 'limit-source:' + index
    const name = quotaLabel(source.label, source.kind === 'http' ? 'HTTP 用量' : 'CLIProxy')
    // 两类来源的窗口层级不同，账号即便同名也分别展示。
    const accounts = source.kind === 'http' ? (source.quotaAccounts ?? []).map(account => ({
      title: quotaLabel(account.label, '账号'), windows: account.windows, needsAccess: false
    })) : (source.accounts ?? []).map(account => ({
      title: quotaLabel(account.driver, '账号'), windows: account.usageLimits.windows,
      needsAccess: account.usageLimits.needsUsageAccess === true
    }))
    if (source.error || !accounts.length) {
      const label = source.error ? '用量来源读取失败' : source.unreadProviders?.length ? '暂不支持该来源的服务商' : '来源暂无额度数据'
      items.push({ id: key, name, label, remaining: -1, reset: '' })
    }
    accounts.forEach((account, position) => {
      const id = key + '/' + position
      const title = name + ' · ' + account.title + (accounts.length > 1 ? ' ' + (position + 1) : '')
      if (!account.windows.length) {
        items.push({ id, name: title, label: account.needsAccess ? '需要在主机授权读取用量' : '账号暂无额度数据',
          remaining: -1, reset: '' })
      }
      account.windows.forEach((window, i) => {
        items.push({ id: id + '/' + i, providerId: id, name: title,
          label: quotaLabel(window.label, '额度窗口') + (window.overageAllowed ? ' · 可超额计费' : ''),
          remaining: Math.round((100 - window.usedPercent) * 10) / 10,
          reset: window.resetsAt ? new Date(window.resetsAt).toLocaleString() + ' 重置' : '' })
      })
    })
  })
  return items
}

/** 额外来源只在配置流中下发。忽略主机实例快照，旧主机不支持时仍由 readQuota 展示原有额度。 */
export function watchLimitSources(client: Transport, update: (items: Quota[]) => void): () => void {
  return client.subscribe('subscribeServerConfig', {
    usageLimitSources: true, omitKeybindings: true, checkStampDeltas: true,
    workspaceSnapshotsOnDemand: true, providerCatalogsOnDemand: true, providerCatalogDigests: true
  }, (event: { type: string; payload: { sources?: LimitSource[] } }) => {
    if (event.type === 'usageLimitSourcesUpdated') update(sourceQuotas(event.payload.sources ?? []))
  }, () => update([]))
}
