import { preferences } from '@kit.ArkData'
import { asset } from '@kit.AssetStoreKit'
import { common } from '@kit.AbilityKit'
import { util } from '@kit.ArkTS'
import { Host } from '../protocol/Transport'

/** 一次保存同一份正文、附件和发送标记，避免切换会话后只恢复其中一部分。 */
export interface DraftSnapshot {
  text: string
  files: string
  marker: string
  preparing?: boolean
  sent?: boolean
}

/** 主机授权独立存放在系统资产库，普通偏好中只保存主机索引。 */
export class Store {
  private db?: preferences.Preferences
  private timer: number = -1

  // 所有主机共用这份待写内容。写失败或页面切换后仍可读取最新输入。
  private dirty = new Map<string, DraftSnapshot>()
  private writes: Promise<void> = Promise.resolve()
  private retryTimer: number = -1
  private lastWarning: number = 0
  private closed: boolean = false
  onSaveError?: (message: string) => void

  /** 初始化一次设备本地偏好。 */
  init(context: common.UIAbilityContext): void {
    this.db = preferences.getPreferencesSync(context, { name: 't3Client' })
  }

  /** 返回带默认值的配置。 */
  get(key: string, fallback: string = ''): string {
    return (this.db?.getSync(key, fallback) as string) ?? fallback
  }

  /** 按序恢复草稿。原先直接写入的附件 JSON 可直接读取，缺块时不向调用方返回半截内容。 */
  private getLong(key: string, fallback: string = ''): string {
    const index = this.get(key)
    if (!index) return fallback
    if (!/^\d+$/.test(index)) return index
    const count = Number(index)
    const chunks: string[] = []
    for (let i = 0; i < count; i++) {
      const chunk = this.get(key + '_' + i)
      if (!chunk) return fallback
      chunks.push(chunk)
    }
    return count > 0 ? chunks.join('') : fallback
  }

  /** 内存版本优先，包括清理失败时已确认发送的空草稿。 */
  draft(key: string): DraftSnapshot {
    return this.dirty.get(key) ?? {
      text: this.getLong(key), files: this.getLong(key + '_files', '[]'), marker: this.marker(key)
    }
  }

  /** 只读取索引，避免列表滚动时组装每个会话的长文本。 */
  hasDraft(key: string): boolean {
    const row = this.dirty.get(key)
    return row ? !!row.text || row.files !== '[]' : !!this.get(key) || !!this.get(key + '_files')
  }

  /** 发送回执必须与这次保存的标识一致。 */
  marker(key: string): string {
    return this.dirty.get(key)?.marker ?? this.get(key + '_pending')
  }

  /** 输入只替换待写版本。防抖回调不捕获旧正文，确认发送后不能把它写回来。 */
  stageDraft(key: string, text: string, files: string, sent: boolean = false): void {
    this.dirty.set(key, { text, files, marker: '', sent })
    this.schedule()
  }

  /** 预写标记只由本次发送提交。任何失败都恢复为可编辑草稿，重试仅保存本地内容。 */
  async prepareSend(key: string, text: string, files: string, marker: string): Promise<boolean> {
    if (this.marker(key)) return false
    const draft: DraftSnapshot = { text, files, marker, preparing: true }
    this.dirty.set(key, draft)
    try {
      await this.serialize(key, draft)
      return this.marker(key) === marker
    } catch {
      if (this.dirty.get(key) === draft) this.stageDraft(key, text, files)
      return false
    }
  }

  /** 记录实际修改前的值。同步写入中途异常时，本轮分块不会混入下次偏好保存。 */
  private change(key: string, value: string, undo: Map<string, string>): void {
    const old = this.get(key)
    if (old === value) return
    undo.set(key, old)
    if (value) this.db!.putSync(key, value)
    else this.db!.deleteSync(key)
  }

  /** 沿用原分块索引，按 UTF-16 代理对边界切分长草稿和附件 JSON。 */
  private putLong(key: string, value: string, undo: Map<string, string>): void {
    const index = this.get(key)
    const oldCount = /^\d+$/.test(index) ? Number(index) : 0
    let count = 0
    let start = 0
    while (start < value.length) {
      let end = Math.min(start + 1800, value.length)
      const last = value.charCodeAt(end - 1)
      if (end < value.length && last >= 0xD800 && last <= 0xDBFF) end--
      this.change(key + '_' + count, value.slice(start, end), undo)
      start = end
      count++
    }
    for (let i = count; i < oldCount; i++) this.change(key + '_' + i, '', undo)
    this.change(key, count ? String(count) : '', undo)
  }

  /** 所有刷盘串行执行。前次失败不阻塞后续重试，发送方仍能收到自身的失败。 */
  private serialize(key?: string, draft?: DraftSnapshot): Promise<void> {
    const write = this.writes.then(() => this.persist(key, draft))
    this.writes = write.catch(() => {})
    return write
  }

  /** 落盘后只移除已确认的版本，等待期间的新输入继续留在待写表中。 */
  private async persist(key?: string, draft?: DraftSnapshot): Promise<void> {
    const db = this.db
    if (!db) throw new Error('本机存储尚未就绪')
    const batch = new Map<string, DraftSnapshot>()
    if (key && draft) {
      if (this.dirty.get(key) !== draft) throw new Error('草稿已变化')
      batch.set(key, draft)
    } else {
      this.dirty.forEach((value, id) => {
        if (!value.preparing) batch.set(id, value)
      })
    }
    const undo = new Map<string, string>()
    try {
      batch.forEach((row, id) => {
        this.putLong(id, row.text, undo)
        this.putLong(id + '_files', row.files === '[]' ? '' : row.files, undo)
        this.change(id + '_pending', row.marker, undo)
      })
      await db.flush()
      batch.forEach((row, id) => {
        if (this.dirty.get(id) === row) this.dirty.delete(id)
      })
    } catch {
      undo.forEach((value, id) => {
        try {
          if (value) db.putSync(id, value)
          else db.deleteSync(id)
        } catch {
          // 存储仍不可写时，保留内存版本供恢复后再次提交。
        }
      })
      throw new Error('草稿保存失败')
    }
  }

  /** 合并连续输入和偏好更新，只延后普通保存。 */
  private schedule(): void {
    clearTimeout(this.timer)
    this.timer = setTimeout(() => this.flush(), 250)
  }

  /** 普通偏好仍同步更新，异步刷盘与草稿写入共用顺序。 */
  put(key: string, value: string): void {
    if (this.db === undefined) return
    if (!value) this.db.deleteSync(key)
    else this.db.putSync(key, value)
    this.schedule()
  }

  /** 离开页面时立即安排刷盘。失败只重试本地写入，提醒合并，避免持续打断输入。 */
  flush(): void {
    clearTimeout(this.timer)
    if (!this.db) return
    this.serialize().catch(() => {
      if (this.closed) return
      let sent = false
      let editing = false
      this.dirty.forEach(row => {
        if (row.sent) sent = true
        else if (!row.preparing) editing = true
      })
      if (Date.now() - this.lastWarning > 15000) {
        this.lastWarning = Date.now()
        this.onSaveError?.(editing ? '草稿未保存到本机，已保留当前输入，稍后自动重试' :
          sent ? '消息已发送，本机记录清理失败，将自动重试清理' : '本机设置保存失败，请检查存储空间')
      }
      if ((editing || sent) && this.retryTimer === -1) {
        this.retryTimer = setTimeout(() => {
          this.retryTimer = -1
          if (this.dirty.size) this.flush()
        }, 5000)
      }
    })
  }

  /** 窗口销毁时最后刷盘一次，旧实例不再定时重试，避免覆盖新窗口的修改。 */
  close(): void {
    this.closed = true
    this.onSaveError = undefined
    clearTimeout(this.retryTimer)
    this.flush()
  }

  /** 以稳定环境标识查找对应的访问令牌。 */
  private query(id: string): asset.AssetMap {
    const data: asset.AssetMap = new Map()
    data.set(asset.Tag.ALIAS, new util.TextEncoder().encodeInto('t3_' + id))
    return data
  }

  /** 账号与逐台配对的主机分开存储，普通偏好仅记录是否曾登录。 */
  async account(): Promise<string> {
    if (!this.get('signedIn')) return ''
    const data = this.query('account_session')
    data.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL)
    const records = await asset.query(data)
    if (!records.length) return ''
    const bytes = records[0].get(asset.Tag.SECRET) as Uint8Array
    return new util.TextDecoder().decodeWithStream(bytes)
  }

  /** 退出只删除 T3 账号会话，保留独立配对的电脑。 */
  async saveAccount(value: string): Promise<void> {
    if (value) await this.saveSecret('account_session', value)
    else if (this.get('signedIn')) await this.forget('account_session')
    this.put('signedIn', value ? '1' : '')
    this.flush()
  }

  /** 相同地址重新配对只替换自身。新地址不用环境标识作索引，避免覆盖其他线路。 */
  async save(host: Host): Promise<void> {
    if (!host.assetId) host.assetId = 'route_' + util.generateRandomUUID()
    await this.saveSecret(host.assetId, JSON.stringify(host))
  }

  /** 客户端授权仅在本机首次解锁后可用。 */
  private async saveSecret(id: string, value: string): Promise<void> {
    const data = this.query(id)
    data.set(asset.Tag.SECRET, new util.TextEncoder().encodeInto(value))
    data.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED)
    data.set(asset.Tag.CONFLICT_RESOLUTION, asset.ConflictResolution.OVERWRITE)
    await asset.add(data)
  }

  /** 逐台读取，单个失效凭据不影响其余主机。 */
  async load(): Promise<Host[]> {
    const ids = JSON.parse(this.get('hosts', '[]')) as string[]
    const result: Host[] = []
    for (const id of ids) {
      const data = this.query(id)
      data.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL)
      try {
        const records = await asset.query(data)
        if (records.length === 0) continue
        const bytes = records[0].get(asset.Tag.SECRET) as Uint8Array
        const host = JSON.parse(new util.TextDecoder().decodeWithStream(bytes)) as Host
        host.assetId = id
        result.push(host)
      } catch {
        console.warn('T3 Code 无法读取已保存的主机凭据')
      }
    }
    return result
  }

  /** 仅清理本机配对信息，不删除主机端的内容。 */
  async forget(id: string): Promise<void> {
    await asset.remove(this.query(id))
  }
}
