import { preferences } from '@kit.ArkData'
import { asset } from '@kit.AssetStoreKit'
import { common } from '@kit.AbilityKit'
import { util } from '@kit.ArkTS'
import { Host } from '../protocol/Transport'

/** 主机授权独立存放在系统资产库，普通偏好中只保存主机索引。 */
export class Store {
  private db?: preferences.Preferences
  private timer: number = -1

  /** 初始化一次设备本地偏好。 */
  init(context: common.UIAbilityContext): void {
    this.db = preferences.getPreferencesSync(context, { name: 't3Client' })
  }

  /** 返回带默认值的配置。 */
  get(key: string, fallback: string = ''): string {
    return (this.db?.getSync(key, fallback) as string) ?? fallback
  }

  /** 按序恢复草稿。原先直接写入的附件 JSON 可直接读取，缺块时不向调用方返回半截内容。 */
  getLong(key: string, fallback: string = ''): string {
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

  /** 只更新发生变化的文本块，缩短或清空草稿时同步删除多余的块。 */
  putLong(key: string, value: string): void {
    const index = this.get(key)
    const oldCount = /^\d+$/.test(index) ? Number(index) : 0
    let count = 0
    let start = 0
    while (start < value.length) {
      // 保持之前的 1800 个 UTF-16 码元分块，遇到 emoji 等代理对时把整个字符留给下一块。
      let end = Math.min(start + 1800, value.length)
      const last = value.charCodeAt(end - 1)
      if (end < value.length && last >= 0xD800 && last <= 0xDBFF) end--
      const part = value.slice(start, end)
      const partKey = key + '_' + count
      if (this.get(partKey) !== part) this.put(partKey, part)
      start = end
      count++
    }
    for (let i = count; i < oldCount; i++) this.put(key + '_' + i, '')
    const next = count > 0 ? String(count) : ''
    if (next !== index) this.put(key, next)
  }

  /** 合并连续输入触发的写入，避免每个字符刷盘。 */
  put(key: string, value: string): void {
    if (this.db === undefined) return
    if (!value) this.db.deleteSync(key)
    else this.db.putSync(key, value)
    clearTimeout(this.timer)
    this.timer = setTimeout(() => this.flush(), 250)
  }

  /** 退到后台或离开页面时把待写数据落盘。 */
  flush(): void {
    clearTimeout(this.timer)
    this.db?.flush()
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
