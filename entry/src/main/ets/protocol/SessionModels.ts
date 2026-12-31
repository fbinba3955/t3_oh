import type { AgentMark, ModelChoice, ModelSpeed, Selection, SpeedTier, Thread } from '../model/Types'

/** 时间戳来自 HTTP 或 RPC，同一项目的顺序只跟随用户发言，不随生成中的回答抖动。 */
function messageTime(thread: any): number {
  // 新主机显式返回 null 代表从未有本人发言，不能把自动唤醒或代理消息当作本人发言。
  const at = (thread.latestUserAuthoredMessageAt === undefined ? thread.latestUserMessageAt :
    thread.latestUserAuthoredMessageAt) ?? thread.createdAt
  return typeof at === 'number' ? at : Date.parse(at) || 0
}

/** 转成手机列表的四种状态，待处理的交互始终优先。 */
function statusOf(thread: any): string {
  if (thread.pendingRuntimeRequest || thread.status === 'waiting') return 'waiting'
  if (thread.activeRunId || thread.activityRunStatus || ['preparing', 'starting', 'running', 'queued'].includes(thread.status)) {
    return 'running'
  }
  return thread.status === 'failed' ? 'failed' : 'idle'
}

/** 保留当前会话中未在手机上编辑的参数，例如服务商的上下文选项。 */
function optionsOf(selection: any): any[] {
  const options = selection?.options ?? []
  if (Array.isArray(options)) return options
  return Object.keys(options).map(id => ({ id, value: options[id] }))
}

/** 速度优先使用主机公开的完整档位，只有快速开关的实例按布尔值读写。 */
function modelSpeed(descriptors: any[]): ModelSpeed | undefined {
  const tier = descriptors.find(d => d.id === 'serviceTier' && d.type === 'select' && d.options?.length)
  if (tier) {
    const options: SpeedTier[] = tier.options.map((item: any) => ({ id: item.id, label: item.label || item.id }))
    const current = tier.options.find((item: any) => item.id === tier.currentValue) ??
      tier.options.find((item: any) => item.isDefault) ?? tier.options.find((item: any) => item.id === 'default')
    return { options, current: current?.id ?? '', toggle: false }
  }
  const toggle = descriptors.find(d => d.id === 'fastMode' && d.type === 'boolean')
  if (toggle) {
    return { options: [{ id: 'default', label: 'Standard' }, { id: 'fast', label: 'Fast' }],
      current: toggle.currentValue === true ? 'fast' : 'default', toggle: true }
  }
  return undefined
}

/** Codex 新旧主机对快速档分别使用 priority 和 fast，优先匹配实例实际声明的标识。 */
function speedId(speed: ModelSpeed, value: string): string {
  if (speed.options.some(item => item.id === value)) return value
  if (value === 'fast' || value === 'priority') {
    return speed.options.find(item => item.id === 'fast' || item.id === 'priority' || item.label === 'Fast')?.id ?? value
  }
  return value
}

/** 未指定档位的会话保留继承状态，避免把当前主机默认值固定到会话。 */
function selectedSpeed(options: any[], speed?: ModelSpeed): string | undefined {
  const tier = options.find(item => item.id === 'serviceTier')?.value
  const fast = options.find(item => item.id === 'fastMode')?.value
  const value = typeof tier === 'string' ? tier : typeof fast === 'boolean' ? (fast ? 'fast' : 'default') : undefined
  return value && speed ? speedId(speed, value) : value
}

/** 同一驱动有多个实例时，用主机配置的短标签或名称首字区分。仅允许官方 ACP 图标源。 */
function agentMark(provider: any, providers: any[]): AgentMark {
  const driver = provider.driver
  const accent = /^#[0-9a-f]{6}$/i.test(provider.accentColor ?? '') ? provider.accentColor : ''
  const shared = providers.some(item => item.enabled && item.instanceId !== provider.instanceId &&
    item.driver === driver && item.acpRegistryAgentId === provider.acpRegistryAgentId)
  const label = String(provider.displayName || provider.instanceId).trim()
  const words = label.split(/[\s._-]+/).filter(Boolean)
  const initials = words.length > 1 ? Array.from(words[0])[0] + Array.from(words[words.length - 1])[0] : label
  const badge = shared || accent || provider.badgeLabel ?
    Array.from(String(provider.badgeLabel || initials)).slice(0, 2).join('').toUpperCase() : ''
  // 用实例底色的相对亮度选择黑白文字。
  const channels = [1, 3, 5].map(start => {
    const v = parseInt((accent || '#495260').slice(start, start + 2), 16) / 255
    return v <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4
  })
  const light = channels[0] * 0.2126 + channels[1] * 0.7152 + channels[2] * 0.0722
  const iconUrl = driver === 'acpRegistry' && /^https:\/\/cdn\.agentclientprotocol\.com\/registry\/v1\/latest\/[a-z0-9._-]+\.svg$/.test(provider.iconUrl) ?
    provider.iconUrl : undefined
  return { driver, badge, accent: accent || '#495260', ink: light > 0.179 ? '#000000' : '#FFFFFF', iconUrl }
}

/** 不同服务商的推理等级键不同。用实例与模型共同定位，避免同名的 Codex 账号串用。 */
export class SessionModels {
  choices: ModelChoice[] = []
  // 普通订阅只替换有变更的行。引用没变化的会话沿用显示数据，避免重算其他会话的模型及权限。
  private cached = new WeakMap<object, Thread>()
  private descriptors = new Map<string, any>()
  private speeds = new Map<string, ModelSpeed>()
  private providers = new Map<string, any>()
  // 每次服务商配置更新只计算一次，同一实例的会话和模型共用图标描述。
  private marks = new Map<string, AgentMark>()

  /** 从服务端真实可用的提供商构造列表。 */
  update(config: any): void {
    this.cached = new WeakMap()
    this.descriptors.clear()
    this.speeds.clear()
    this.providers.clear()
    this.marks.clear()
    this.choices = []
    for (const provider of config.providers ?? []) {
      const agent = agentMark(provider, config.providers)
      this.marks.set(provider.instanceId, agent)
      if (!provider.enabled || provider.status === 'disabled' || provider.availability === 'unavailable') continue
      const id = provider.instanceId
      this.providers.set(id, provider)
      const models = [...provider.models].sort((a, b) => Number(!!b.isDefault) - Number(!!a.isDefault))
      for (const model of models) {
        const descriptors = model.capabilities?.optionDescriptors ?? []
        const descriptor = descriptors.find((d: any) => d.type === 'select' &&
          (d.role === 'reasoning' || ['reasoningEffort', 'effort', 'thinkingLevel'].includes(d.id)))
        const key = id + '\n' + model.slug
        const speed = modelSpeed(descriptors)
        if (descriptor) this.descriptors.set(key, descriptor)
        if (speed) this.speeds.set(key, speed)
        this.choices.push({
          provider: id, label: provider.displayName || id, model: model.slug, agent, speed,
          efforts: descriptor ? descriptor.options.map((entry: any) => entry.id) : []
        })
      }
    }
  }

  /** 压缩按主机命令目录展示。目标还可由主机原生适配器或当前会话能力提供。 */
  commands(id: string, supportsGoals: boolean): string[] {
    const provider = this.providers.get(id)
    const commands = provider?.slashCommands ?? []
    const names = new Set<string>()
    if (provider?.driver === 'codex' || provider?.driver === 'claudeAgent' || supportsGoals) names.add('/goal')
    for (const command of commands) names.add(command.name.startsWith('/') ? command.name : '/' + command.name)
    return Array.from(names)
  }

  /** 从会话读取实际模型与权限，未知权限时不提升权限。 */
  thread(row: any): Thread {
    const previous = this.cached.get(row)
    if (previous) return previous
    const selection = row.modelSelection ?? {}
    const provider = selection.instanceId ?? row.providerInstanceId
    const key = provider + '\n' + selection.model
    const descriptor = this.descriptors.get(key)
    const options = optionsOf(selection)
    const effort = options.find(entry => descriptor ? entry.id === descriptor.id :
      ['reasoningEffort', 'effort', 'thinkingLevel'].includes(entry.id))
    const result: Thread = {
      id: row.id, project: row.projectId, title: row.title || '新会话', time: messageTime(row),
      status: statusOf(row), runStatus: row.status, activeRunId: row.activeRunId ?? undefined, branch: row.branch ?? undefined,
      agentCount: row.runningSubagentCount, planReady: row.hasActionableProposedPlan, archived: !!row.archivedAt,
      settled: row.settledOverride === 'settled',
      requestKind: row.pendingRuntimeRequest?.kind, requestId: row.pendingRuntimeRequest?.id,
      goal: row.goal || undefined, goalDriver: this.providers.get(provider)?.driver,
      agent: this.marks.get(row.runtime?.providerInstanceId ?? provider),
      pendingBackgroundTasks: row.pendingBackgroundTasks,
      activityRunStartedAt: typeof row.activityRunStartedAt === 'number' ? row.activityRunStartedAt :
        Date.parse(row.activityRunStartedAt) || undefined,
      pinned: !!row.pinnedAt, parentId: row.lineage?.parentThreadId || undefined,
      forked: row.lineage?.relationshipToParent === 'fork',
      worktreePath: row.worktreePath || undefined,
      activityTime: typeof row.updatedAt === 'number' ? row.updatedAt : Date.parse(row.updatedAt) || 0,
      selection: {
        provider, model: selection.model ?? '', effort: effort?.value ?? '',
        speed: selectedSpeed(options, this.speeds.get(key)),
        mode: row.runtimeMode ?? 'approval-required', plan: row.interactionMode === 'plan'
      }
    }
    this.cached.set(row, result)
    return result
  }

  /** 只使用主机提供的实例和能力，不用模型名猜测服务商。 */
  encode(choice: Selection, previous: any): any {
    if (!choice.provider || !choice.model) throw new Error('请先选择可用的服务商和模型')
    const same = previous?.instanceId === choice.provider && previous.model === choice.model
    const instance = this.providers.get(choice.provider)
    if (!same && !this.choices.some(item => item.provider === choice.provider && item.model === choice.model)) {
      throw new Error('当前主机未提供所选模型，请重新选择')
    }
    if (instance?.supportedRuntimeModes?.length && !instance.supportedRuntimeModes.includes(choice.mode)) {
      throw new Error('该服务商不支持所选权限模式')
    }
    const key = choice.provider + '\n' + choice.model
    const descriptor = this.descriptors.get(key)
    const speed = this.speeds.get(key)
    let options = same ? optionsOf(previous).filter(entry => entry.id !== descriptor?.id) : []
    // 切回原模型时未指定速度代表恢复主机默认值，不能继续透传之前的快速档。
    const previousSpeed = selectedSpeed(options, speed)
    if (choice.speed !== previousSpeed && (speed || choice.speed)) {
      options = options.filter(entry => entry.id !== 'serviceTier' && entry.id !== 'fastMode')
      if (choice.speed) {
        const id = speed ? speedId(speed, choice.speed) : choice.speed
        if (!speed || !speed.options.some(item => item.id === id)) {
          throw new Error('该模型不支持所选速度，请重新选择')
        }
        options.push(speed.toggle ? { id: 'fastMode', value: id === 'fast' } : { id: 'serviceTier', value: id })
      }
    }
    if (choice.effort && descriptor) {
      if (!descriptor.options.some((entry: any) => entry.id === choice.effort)) {
        throw new Error('该模型不支持所选推理等级')
      }
      options.push({ id: descriptor.id, value: choice.effort })
    } else if (choice.effort && !same) {
      throw new Error('该模型没有提供推理等级配置')
    }
    return { instanceId: choice.provider, model: choice.model, options }
  }
}
