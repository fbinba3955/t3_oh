import { i18n } from '@kit.LocalizationKit'
import type { Transport } from '../protocol/Transport'

export interface UsageEntry {
  label: string
  tokens: number
  cost: number
  // 全部记录都没有价格时，图上保留空缺，避免把未知费用画成零。
  unpricedOnly?: boolean
}

export interface UsageReport {
  total: number
  input: number
  output: number
  cached: number
  reasoning: number
  cost: number
  unpriced: boolean
  days: UsageEntry[]
  // 今天可附带小时统计。旧缓存或主机只返回按天汇总时仍能看到总计和模型明细。
  hours?: UsageEntry[]
  models: UsageEntry[]
  notice: string
}

// 限额、Token 和费用共用主机的一份统计，缓存和 RPC 必须使用同一时区及日期边界。
export const USAGE_FRESH_MS = 60000
export interface UsageRange {
  dates: string[]
  timeZone: string
  key: string
}

// 只读取汇总所需字段，主机返回的目录、实例标识和原始诊断信息不传给界面。
interface UsageSummary {
  buckets: {
    day: string
    hourStart?: string
    provider: string
    model: string
    totals: {
      uncachedInputTokens: number
      cachedInputTokens: number
      cacheCreationTokens: number
      outputTokens: number
      reasoningTokens: number
    }
    costUsd: number
    costSource: string
    unpricedRecords: number
    unpricedTokens?: number
  }[]
  sources: { status: string; refreshing?: boolean }[]
  accessRequests?: unknown[]
}

const providers: Record<string, string> = {
  claude: 'Claude Code', codex: 'Codex', cursor: 'Cursor', grok: 'Grok', opencode: 'OpenCode',
  antigravity: 'Antigravity', pi: 'Pi', muse: 'Muse Code', githubCopilot: 'GitHub Copilot'
}

/** 按设备本地日期枚举自然日，用日历加减跨越夏令时、月末和年末。 */
export function usageRange(days: number): UsageRange {
  const today = new Date()
  const timeZone = i18n.getTimeZone().getID()
  const dates: string[] = []
  const duration = days === 1 || days === 30 ? days : 7
  for (let offset = duration - 1; offset >= 0; offset--) {
    const day = Date.UTC(today.getFullYear(), today.getMonth(), today.getDate() - offset)
    dates.push(new Date(day).toISOString().slice(0, 10))
  }
  return { dates, timeZone, key: JSON.stringify([dates[0], dates[dates.length - 1], timeZone]) }
}

/** 回读与主机响应共用检查，避免损坏的数值或日期数量覆盖可用统计。 */
export function validUsage(report: UsageReport, range: UsageRange): boolean {
  if (!Array.isArray(report.days) || report.days.length !== range.dates.length ||
    !Array.isArray(report.models) || typeof report.notice !== 'string' || typeof report.unpriced !== 'boolean') return false
  if (report.hours !== undefined && (!Array.isArray(report.hours) || report.hours.length > 24 || range.dates.length !== 1)) return false
  const values = [report.total, report.input, report.output, report.cached, report.reasoning, report.cost]
  return values.every(n => Number.isFinite(n) && n >= 0) &&
    report.days.concat(report.models, report.hours ?? []).every(row => !!row && typeof row.label === 'string' &&
      (row.unpricedOnly === undefined || typeof row.unpricedOnly === 'boolean') &&
      Number.isFinite(row.tokens) && row.tokens >= 0 && Number.isFinite(row.cost) && row.cost >= 0)
}

/** 区分尚未授权、来源不可用与正常空窗口，不展示主机错误原文。 */
function usageNotice(summary: UsageSummary, hasData: boolean): string {
  const sources = summary.sources
  if (summary.accessRequests?.length) {
    return (hasData ? '仅显示已授权的部分用量。' : '') + '请在电脑端授权 T3 Code 读取服务商用量。'
  }
  if (!hasData && sources.length && sources.every(s => s.status === 'missing' || s.status === 'failed')) {
    return '所有用量来源均不可用，请在电脑端检查。'
  }
  if (sources.some(s => s.status !== 'ok')) return '部分用量来源未能完整读取，统计可能不全。'
  if (sources.some(s => s.refreshing)) return '主机正在更新用量，请稍后刷新。'
  return ''
}

/** 日期、小时和模型共享相同的计价口径。没有记录的时段仍保留零值。 */
function accumulate(entry: UsageEntry, tokens: number, cost: number, unpriced: boolean): void {
  entry.tokens += tokens
  entry.cost += cost
  entry.unpricedOnly = entry.unpricedOnly !== false && unpriced
}

/** 读取当前主机最近 1、7 或 30 个自然日的用量。费用按主机返回的美元数值累计。 */
export async function readUsage(client: Transport, range: UsageRange, refresh: boolean): Promise<UsageReport> {
  const dates = range.dates
  // 上游小时聚合需要精确的起止时刻，最长 24 小时。夏令时回拨的长日优先保住全天总额。
  const start = new Date(dates[0] + 'T00:00:00').getTime()
  const end = Date.now()
  const hourMs = 3600000
  const hourly = dates.length === 1 && end > start && end - start <= 24 * hourMs
  let summary: UsageSummary
  try {
    summary = await client.rpc('server.getUsageSummary', {
      sinceDay: dates[0], untilDay: dates[dates.length - 1], timeZone: range.timeZone,
      resolution: hourly ? 'hour' : 'day', awaitRefresh: true, maxStaleMs: refresh ? 0 : USAGE_FRESH_MS,
      sinceTime: hourly ? new Date(start).toISOString() : undefined,
      untilTime: hourly ? new Date(end).toISOString() : undefined
    })
  } catch {
    throw new Error('暂时无法读取用量，请检查主机连接后重试。')
  }
  if (!Array.isArray(summary?.buckets) || !Array.isArray(summary.sources)) {
    throw new Error('主机未返回有效的用量汇总。')
  }

  // 预填零值保证没有记录的日期仍占据正确的位置。
  const daily = new Map<string, UsageEntry>()
  for (const date of dates) {
    const label = Number(date.slice(5, 7)) + '/' + Number(date.slice(8))
    daily.set(date, { label, tokens: 0, cost: 0 })
  }
  // 不绘制今天尚未到达的小时。如果主机缺少小时维度，整张图退回按日汇总。
  const hours = new Map<number, UsageEntry>()
  if (hourly) {
    for (let time = start; time < end; time += hourMs) {
      const local = new Date(time)
      const label = local.getHours().toString().padStart(2, '0') + ':' + local.getMinutes().toString().padStart(2, '0')
      hours.set(time, { label, tokens: 0, cost: 0 })
    }
  }
  const models = new Map<string, UsageEntry>()
  const report: UsageReport = {
    total: 0, input: 0, output: 0, cached: 0, reasoning: 0, cost: 0, unpriced: false,
    days: Array.from(daily.values()), models: [], notice: ''
  }
  for (const bucket of summary.buckets) {
    const day = daily.get(bucket.day)
    if (!day) continue
    // 缓存读取和写入均属输入，推理已计入输出，两个细分指标不再计入总量。
    const t = bucket.totals
    const input = t.uncachedInputTokens + t.cachedInputTokens + t.cacheCreationTokens
    const tokens = input + t.outputTokens
    const cost = bucket.costUsd
    report.input += input
    report.output += t.outputTokens
    report.cached += t.cachedInputTokens
    report.reasoning += t.reasoningTokens
    report.total += tokens
    report.cost += cost
    if (bucket.costSource === 'unpriced' || bucket.unpricedRecords > 0 || (bucket.unpricedTokens ?? 0) > 0) {
      report.unpriced = true
    }
    const unpriced = bucket.costSource === 'unpriced'
    accumulate(day, tokens, cost, unpriced)
    if (hours.size) {
      const hour = hours.get(Date.parse(bucket.hourStart ?? ''))
      if (hour) accumulate(hour, tokens, cost, unpriced)
      else hours.clear()
    }
    // 不同服务商的同名模型独立统计，展示名不参与分组。
    const key = JSON.stringify([bucket.provider, bucket.model])
    let model = models.get(key)
    if (!model) {
      const label = (providers[bucket.provider] ?? '其他') + ' · ' + bucket.model
      model = { label, tokens: 0, cost: 0 }
      models.set(key, model)
    }
    accumulate(model, tokens, cost, unpriced)
  }
  if (hours.size) report.hours = Array.from(hours.values())
  report.models = Array.from(models.values()).sort((a, b) => b.tokens - a.tokens || b.cost - a.cost ||
    a.label.localeCompare(b.label))
  report.notice = usageNotice(summary, report.models.length > 0)
  if (!validUsage(report, range)) throw new Error('主机返回的用量数据无效。')
  return report
}
