import { common } from '@kit.AbilityKit'
import { taskpool, util } from '@kit.ArkTS'
import { fileIo as fs } from '@kit.CoreFileKit'
import { cryptoFramework } from '@kit.CryptoArchitectureKit'
import { Detail, Message, Project, Shell, Thread } from './Types'
import { UsageRange, UsageReport, validUsage } from '../workspace/UsageData'

// 所有账号合计最多保留三个主机列表和十个会话。缓存只用于首屏，七天后直接失效。
const SHELLS = 3
const DETAILS = 10
// 用量独立计数，三个主机各有今天、近七天、近三十天三份汇总。
const USAGE_LIMIT = 9
const LIFETIME = 7 * 24 * 60 * 60 * 1000

export interface CachedUsage {
  time: number
  report: UsageReport
}

interface Preview {
  key: string
  time: number
  shell?: Shell
  detail?: Detail
  usage?: UsageReport
}

/** 目录中只有直连或云端标记和摘要，账号、环境名均不写入文件名。 */
export function cacheKey(scope: string, id?: string): string {
  if (!scope) return ''
  try {
    const md = cryptoFramework.createMd('SHA256')
    const encoder = new util.TextEncoder()
    const base64 = new util.Base64Helper()
    md.updateSync({ data: encoder.encodeInto(scope) })
    const prefix = (scope.startsWith('cloud:') ? 'c.' : 'd.') +
      base64.encodeToStringSync(md.digestSync().data, util.Type.BASIC_URL_SAFE) + '.'
    if (id === undefined) return prefix
    if (!id) return prefix + 'list'
    const thread = cryptoFramework.createMd('SHA256')
    thread.updateSync({ data: encoder.encodeInto(id) })
    return prefix + base64.encodeToStringSync(thread.digestSync().data, util.Type.BASIC_URL_SAFE)
  } catch {
    return ''
  }
}

/** 复用主机摘要，额外区分自然日区间和时区，不与会话文件共用清理前缀。 */
function usageKey(scope: string, range: UsageRange): string {
  const key = cacheKey(scope, range.key)
  return key ? 'u.' + key : ''
}

/** 文件上限先于读取检查，避免损坏的大文件进入解析和跨线程传输。 */
@Concurrent
function readPreview(path: string): Preview {
  if (fs.statSync(path).size > 4 * 1024 * 1024) throw new Error('预览文件过大')
  return JSON.parse(fs.readTextSync(path)) as Preview
}

/** 序列化、原子替换及目录淘汰都在串行工作线程上进行，写入失败不影响联网。 */
@Concurrent
function updatePreviews(root: string, items: Preview[], remove: string[], cutoff: number,
  shellLimit: number, detailLimit: number, usageLimit: number): void {
  if (!fs.accessSync(root)) {
    if (!items.length) return
    fs.mkdirSync(root, true)
  }
  for (const item of items) {
    const path = root + '/' + item.key + '.json'
    const temp = path + '.tmp'
    try {
      const data = new util.TextEncoder().encodeInto(JSON.stringify(item))
      if (data.byteLength > 4 * 1024 * 1024) continue
      const file = fs.openSync(temp, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC)
      try {
        if (fs.writeSync(file.fd, data.buffer) !== data.byteLength) continue
      } finally {
        fs.closeSync(file.fd)
      }
      fs.renameSync(temp, path)
    } catch (error) {
      // 空间不足时保留之前的完整版本，临时文件由下面的目录扫描清除。
      console.warn('codex-t3缓存 阶段=文件写入 错误类型=' + (error as Error).name)
    }
  }
  const times = new Map<string, number>()
  for (const name of fs.listFileSync(root)) {
    const path = root + '/' + name
    try {
      const time = fs.statSync(path).mtime * 1000
      if (remove.some((prefix: string) => name.startsWith(prefix)) || time < cutoff || !name.endsWith('.json')) fs.unlinkSync(path)
      else times.set(name, time)
    } catch {
      // 系统可随时回收缓存。
    }
  }
  // 部分文件系统只提供秒级时间，同一秒内优先保留本次新写的内容。
  for (const item of items) {
    const name = item.key + '.json'
    if (times.has(name)) times.set(name, item.time)
  }
  const files = Array.from(times.keys()).sort((a: string, b: string) => times.get(b)! - times.get(a)!)
  for (const name of files) {
    const keep = name.startsWith('u.') ? usageLimit-- : name.endsWith('.list.json') ? shellLimit-- : detailLimit--
    if (keep <= 0) {
      try { fs.unlinkSync(root + '/' + name) } catch {}
    }
  }
}

// 标题常由第一条提问生成。遇到常见凭据、带参数的地址或内嵌数据，整段不留作预览。
const PRIVATE_TEXT = /password|passwd|authorization|bearer\s|dpop\s|cookie|secret|api[_ -]?key|token\s*["':=]|private key|密码|密钥|令牌|验证码|data:\S+[,;]|https?:\/\/\S*[?@#]|\w@[\w.-]+\.\w|(?:sk-|ghp_|github_pat_)[\w-]{10,}|[\w+=-]{40,}/i

/** 限制预览长度，不在表情字符中间截断。 */
function excerpt(text: string, max: number): string {
  if (typeof text !== 'string' || !text) return ''
  const part = text.slice(0, max)
  if (PRIVATE_TEXT.test(part)) return ''
  if (text.length <= max) return part
  const last = part.charCodeAt(part.length - 1)
  return (last >= 0xD800 && last <= 0xDBFF ? part.slice(0, -1) : part) + '…'
}

/** 工具只在内存显示已结束的标题，不带正文和输出订阅。磁盘只接受两种纯文本角色。 */
function detailPreview(source: Detail, memory: boolean): Detail {
  const messages: Message[] = []
  // 分别限制正文和工具卡，避免一连串工具调用把最近的提问挤出预览。
  let cards = memory ? 16 : 0
  let texts = 24
  let remaining = 24 * 1024
  for (let i = source.messages.length - 1; i >= Math.max(0, source.messages.length - 256); i--) {
    const row = source.messages[i]
    if (typeof row.id !== 'string' || !row.id || row.id.length > 256) continue
    if (row.role === 'tool' && cards && (!row.status ||
      ['completed', 'failed', 'cancelled', 'interrupted'].includes(row.status))) {
      // 倒序生成预览，不能因略去思考、表单等内容而把两段工具拼在一起。
      const next = messages[messages.length - 1]
      if (next?.role === 'tool' && source.messages[i + 1]?.id !== next.id) next.toolGroupBreak = true
      messages.push({ id: row.id, role: 'tool', title: excerpt(row.title ?? '', 120) || '工具调用', text: '',
        status: row.status, exitCode: row.exitCode, toolKind: row.toolKind })
      cards--
      continue
    }
    if (row.role !== 'user' && row.role !== 'assistant') continue
    if (!texts || !remaining || row.questions || row.decisions || row.toolKind || row.outputMode) continue
    const text = excerpt(row.text, Math.min(4096, remaining))
    const item: Message = { id: row.id, role: row.role, text }
    // 消息里的附件仅是名称和主机引用，永远不传给写文件的任务。
    if (memory && row.attachmentsJson && row.attachmentsJson.length <= 8192) item.attachmentsJson = row.attachmentsJson
    if (!text && !item.attachmentsJson) continue
    messages.push(item)
    remaining = Math.max(0, remaining - text.length)
    texts--
  }
  return { id: source.id, messages: messages.reverse(), older: false, queue: [] }
}

/** 只读首屏预览。主机返回的实时会话仍是消息、权限和发送状态的唯一依据。 */
export class ConversationCache {
  private root: string = ''
  // 串行队列保证已经提交的旧写入在删除之前完成，删除之后的读取不会命中旧文件。
  private runner: taskpool.SequenceRunner = new taskpool.SequenceRunner('t3-conversations', taskpool.Priority.LOW)
  private shells = new Map<string, Preview>()
  private details = new Map<string, Preview>()
  private usage = new Map<string, Preview>()
  // 一次主机增量只重建发生变化的行，未变的数千行共用只读快照。
  private rows = new WeakMap<Thread, Thread>()
  private dirty = new Set<string>()
  private timer: number = -1
  // 异步回读期间若同名数据刷新或清除，旧任务不能重新填充内存。
  private reading = new Map<string, number>()
  private nextRead: number = 0

  /** 仅使用应用缓存目录，启动时顺带回收过期文件。 */
  init(context: common.UIAbilityContext): void {
    this.root = context.cacheDir + '/t3-conversations'
    this.update([])
  }

  /** 会话选项仅供首屏预览，发送前等待主机确认。排除工作路径、运行请求和远端图标地址。 */
  private thread(row: Thread): Thread {
    const cached = this.rows.get(row)
    if (cached) return cached
    const item: Thread = {
      id: row.id, project: row.project, title: excerpt(row.title, 180) || '会话', time: row.time,
      archived: !!row.archived, pinned: !!row.pinned, settled: !!row.settled,
      status: ['running', 'waiting', 'failed'].includes(row.status) ? row.status : 'idle',
      activityTime: row.activityTime, parentId: row.parentId, forked: !!row.forked,
      selection: {
        provider: row.selection?.provider ?? '', model: row.selection?.model ?? '', effort: row.selection?.effort ?? '',
        speed: row.selection?.speed,
        mode: row.selection?.mode ?? 'approval-required', plan: row.selection?.plan === true
      }
    }
    if (row.runStatus === 'completed' || row.runStatus === 'interrupted') item.runStatus = row.runStatus
    if (row.agent?.driver) {
      item.agent = { driver: row.agent.driver, badge: row.agent.badge, accent: row.agent.accent, ink: row.agent.ink }
    }
    this.rows.set(row, item)
    return item
  }

  /** 首屏保留名称与自定义标记，不保存电脑目录、图片路径或签名链接。 */
  private shell(source: Shell): Shell {
    const projects = source.projects.slice(0, 512).map((p: Project): Project => {
      return { id: p.id, name: excerpt(p.name, 100) || '项目', scratch: !!p.scratch, cwd: '', projectIcon: p.projectIcon }
    })
    return { projects, threads: source.threads.slice(0, 4096).map((t: Thread) => this.thread(t)), models: [] }
  }

  /** 访问时调整最近使用顺序，淘汰时同时撤回尚未提交的写入。 */
  private remember(item: Preview): void {
    const map = item.usage ? this.usage : item.shell ? this.shells : this.details
    map.delete(item.key)
    map.set(item.key, item)
    if (map.size > (item.usage ? USAGE_LIMIT : item.shell ? SHELLS : DETAILS)) {
      const oldest = Array.from(map.keys())[0]
      map.delete(oldest)
      this.dirty.delete(oldest)
    }
  }

  /** 内存命中不读取文件。 */
  private peek(key: string): Preview | undefined {
    const item = this.shells.get(key) ?? this.details.get(key) ?? this.usage.get(key)
    if (!item || item.time < Date.now() - LIFETIME || item.time > Date.now()) return undefined
    this.remember(item)
    return item
  }

  /** 切换主机时同步取列表。 */
  peekShell(scope: string): Shell | undefined {
    return this.peek(cacheKey(scope, ''))?.shell
  }

  /** 切回最近的会话时同步取内容。 */
  peekDetail(scope: string, id: string): Detail | undefined {
    return id ? this.peek(cacheKey(scope, id))?.detail : undefined
  }

  /** 读取缺失、损坏或已失效均视为未命中，回读时再次只挑选展示字段。 */
  private async load(key: string, id: string, range?: UsageRange): Promise<Preview | undefined> {
    const cached = this.peek(key)
    if (cached || !key || !this.root) return cached
    const ticket = ++this.nextRead
    this.reading.set(key, ticket)
    try {
      const task = new taskpool.Task(readPreview, this.root + '/' + key + '.json')
      const item = await this.runner.execute(task) as Preview
      if (this.reading.get(key) !== ticket || item.key !== key || !Number.isFinite(item.time) ||
        item.time < Date.now() - LIFETIME || item.time > Date.now()) return undefined
      const preview: Preview = { key, time: item.time }
      if (range) {
        if (!item.usage || !validUsage(item.usage, range)) return undefined
        preview.usage = item.usage
      } else if (id && item.detail?.id === id && Array.isArray(item.detail.messages)) {
        preview.detail = detailPreview(item.detail, false)
      } else if (!id && item.shell && Array.isArray(item.shell.threads) && Array.isArray(item.shell.projects)) {
        preview.shell = this.shell(item.shell)
      } else return undefined
      this.remember(preview)
      return preview
    } catch {
      return undefined
    } finally {
      if (this.reading.get(key) === ticket) this.reading.delete(key)
    }
  }

  /** 冷启动时与网络并行读取列表。 */
  async loadShell(scope: string): Promise<Shell | undefined> {
    return (await this.load(cacheKey(scope, ''), ''))?.shell
  }

  /** 只回读指定的会话。 */
  async loadDetail(scope: string, id: string): Promise<Detail | undefined> {
    return id ? (await this.load(cacheKey(scope, id), id))?.detail : undefined
  }

  /** 在 Token 和费用之间切换时直接使用同一时间点的统计。 */
  peekUsage(scope: string, range: UsageRange): CachedUsage | undefined {
    const item = this.peek(usageKey(scope, range))
    return item?.usage ? { time: item.time, report: item.usage } : undefined
  }

  /** 冷启动按当前时区和完整日期范围读取，不能把昨天的统计当成今天。 */
  async loadUsage(scope: string, range: UsageRange): Promise<CachedUsage | undefined> {
    const item = await this.load(usageKey(scope, range), '', range)
    return item?.usage ? { time: item.time, report: item.usage } : undefined
  }

  /** 汇总只在一次请求结束时写入，直接排队落盘，不等待会话流式写入的计时器。 */
  saveUsage(scope: string, range: UsageRange, report: UsageReport, time: number): void {
    const key = usageKey(scope, range)
    if (!key || (report.notice && !report.models.length)) return
    const item: Preview = { key, time, usage: report }
    this.reading.delete(key)
    this.remember(item)
    this.update([item])
  }

  /** 合并流式更新，定时只提交每个列表及会话的最后一份内容。 */
  private save(item: Preview): void {
    if (!item.key) return
    this.reading.delete(item.key)
    this.remember(item)
    this.dirty.add(item.key)
    if (this.timer === -1) this.timer = setTimeout(() => this.flush(), 3000)
  }

  /** 保存实时列表，不持有原始 Shell。 */
  saveShell(scope: string, value: Shell): void {
    this.save({ key: cacheKey(scope, ''), time: Date.now(), shell: this.shell(value) })
  }

  /** 只截取当前会话末尾，不持有翻页历史。 */
  saveDetail(scope: string, value: Detail): void {
    if (value.id) this.save({ key: cacheKey(scope, value.id), time: Date.now(), detail: detailPreview(value, true) })
  }

  /** 定时或退到后台时提交，写入队列中不会包含工具卡或附件。 */
  flush(): void {
    clearTimeout(this.timer)
    this.timer = -1
    const items: Preview[] = []
    this.dirty.forEach((key: string) => {
      const item = this.shells.get(key) ?? this.details.get(key)
      if (item?.detail) items.push({ key, time: item.time, detail: detailPreview(item.detail, false) })
      else if (item?.shell) items.push(item)
    })
    this.dirty.clear()
    if (items.length) this.update(items)
  }

  /** 普通写入不删除文件，清理时只匹配对应的授权或数据类型。 */
  private async update(items: Preview[], remove: string[] = []): Promise<void> {
    if (!this.root) return
    try {
      await this.runner.execute(new taskpool.Task(updatePreviews, this.root, items, remove,
        Date.now() - LIFETIME, SHELLS, DETAILS, USAGE_LIMIT))
    } catch (error) {
      // 文件目录不存在或系统资源紧张时，只保留内存预览。
      console.warn('codex-t3缓存 阶段=提交缓存 错误类型=' + (error as Error).name)
    }
  }

  /** 同步清除内存、未提交写入及回读标记，再按提交顺序删除文件。 */
  private discard(prefixes: string[]): void {
    const keys = Array.from(this.shells.keys()).concat(Array.from(this.details.keys()),
      Array.from(this.usage.keys()), Array.from(this.reading.keys()))
    for (const key of keys) {
      if (!prefixes.some((prefix: string) => key.startsWith(prefix))) continue
      this.shells.delete(key)
      this.details.delete(key)
      this.usage.delete(key)
      this.dirty.delete(key)
      this.reading.delete(key)
    }
    this.update([], prefixes)
  }

  /** 解除配对只清理对应主机和账号。 */
  forget(scope: string): void {
    const prefix = cacheKey(scope)
    if (prefix) this.discard([prefix, 'u.' + prefix])
  }

  /** 删除单条会话不影响同一主机的其他会话。 */
  removeDetail(scope: string, id: string): void {
    const key = cacheKey(scope, id)
    if (id && key) this.discard([key])
  }

  /** 退出云账号时保留本机直连记录。 */
  clearCloud(): void {
    this.discard(['c.', 'u.c.'])
  }

  /** 用量清理不影响会话、草稿和登录状态。 */
  clearUsage(): void {
    this.discard(['u.'])
  }

  /** 清理会话时一并释放列表行复用表，保留独立的用量统计。 */
  clear(): void {
    this.rows = new WeakMap<Thread, Thread>()
    this.discard(['c.', 'd.'])
  }
}
