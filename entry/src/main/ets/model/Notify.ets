import { notificationManager } from '@kit.NotificationKit'
import { common, wantAgent } from '@kit.AbilityKit'
import { Thread } from './Types'

/** 只通知已观察到的状态变化，避免首次同步把历史会话全部推一次。 */
export class Notify {
  private states = new Map<string, string>()
  private static nextId = Date.now() % 100000000

  /** 通知权限由用户在开关处主动开启。 */
  async enable(context: common.UIAbilityContext): Promise<boolean> {
    try {
      if (!(await notificationManager.isNotificationEnabled())) {
        await notificationManager.requestEnableNotification(context)
      }
      return await notificationManager.isNotificationEnabled()
    } catch {
      return false
    }
  }

  /** 切换环境后重新建立本次连接的基线。 */
  reset(): void {
    this.states.clear()
  }

  /** 只对对应线程的完成、异常和等待状态发送本地通知。 */
  update(hostId: string, current: string, threads: Thread[], flags: boolean[], cloud: boolean, hostName: string): void {
    for (const thread of threads) {
      const last = this.states.get(thread.id)
      // 连续两次提问之间可能没有运行态更新，按请求标识区分。
      const state = thread.status === 'waiting' ? 'waiting_' + thread.requestId : thread.status
      this.states.set(thread.id, state)
      if (!last || current === thread.id || thread.archived || last === state) continue
      let label = ''
      if (thread.runStatus === 'completed' && thread.status === 'idle' && last === 'running' && flags[0]) label = '任务已完成'
      if (thread.status === 'failed' && flags[1]) label = '任务执行失败'
      if (thread.status === 'waiting') {
        const question = thread.requestKind === 'user_input'
        if (question && flags[3]) label = '等待你的回答'
        if (!question && flags[2]) label = '等待你的审批'
      }
      if (label) this.publish(hostId, thread, hostName ? hostName + ' · ' + label : label, cloud).catch(() => {
        console.warn('T3 Code 本地通知发送失败')
      })
    }
  }

  /** 通知只携带定位标识，打开后从主机核实当前状态。 */
  private async publish(hostId: string, thread: Thread, label: string, cloud: boolean): Promise<void> {
    const id = ++Notify.nextId
    const target = await wantAgent.getWantAgent({
      wants: [{ bundleName: 'com.fly.t3oh', abilityName: 'EntryAbility',
        parameters: { t3Open: JSON.stringify([hostId, thread.id, cloud ? 'cloud' : 'direct']) } }],
      operationType: wantAgent.OperationType.START_ABILITY,
      requestCode: id,
      wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
    })
    await notificationManager.publish({
      id, wantAgent: target,
      content: { notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
        normal: { title: label, text: thread.title } }
    })
  }
}
