import { common, wantAgent } from '@kit.AbilityKit'
import { backgroundTaskManager } from '@kit.BackgroundTasksKit'
import { runningLock } from '@kit.BasicServicesKit'
import { notificationManager } from '@kit.NotificationKit'

// 与 Flymby 扫描一致，每 30 秒检查一次，运行锁最长持有 10 分钟，提前 2 分钟续期。
const SYNC_INTERVAL = 30000
const HOLD_MS = 10 * 60 * 1000
const RENEW_MS = 8 * 60 * 1000

/** 仅管理当前窗口的一份会话同步任务，断开时不影响电脑端正在执行的任务。 */
export class BackgroundSync {
  private taskId: number = -1
  private notificationId: number = -1
  private lock?: runningLock.RunningLock
  private renewAt: number = 0
  private timer: number = -1
  private busy: boolean = false
  private checks: number = 0
  private failures: number = 0
  // 序列号使关闭前已发出的请求失效，启动与停止串行，避免快速开关留下旧任务。
  private revision: number = 0
  private requested: boolean = false
  private operations: Promise<void> = Promise.resolve()
  private publishing?: Promise<void>
  private context: common.UIAbilityContext
  private foreground: () => boolean
  private check: (active: () => boolean) => Promise<boolean>
  private failed: (message: string) => void

  /** 每轮都向当前连接取数据，不保留旧主机地址、授权或会话名称。 */
  constructor(context: common.UIAbilityContext, foreground: () => boolean,
    check: (active: () => boolean) => Promise<boolean>, failed: (message: string) => void) {
    this.context = context
    this.foreground = foreground
    this.check = check
    this.failed = failed
  }

  /** 系统或用户撤销实况窗时不自动重新申请。 */
  private cancelled = (info: backgroundTaskManager.ContinuousTaskCancelInfo): void => {
    if (this.taskId < 0 || info.id !== this.taskId) return
    console.warn('codex-t3后台 系统取消原因=' + info.reason)
    this.taskId = -1
    this.fail('系统已停止后台同步，可在设置中重新开启')
  }

  /** 只在连接可用且用户允许时启动，关停立即阻止下一轮请求。 */
  setActive(enabled: boolean): void {
    if (this.requested === enabled) return
    this.requested = enabled
    const revision = ++this.revision
    if (this.timer >= 0) clearInterval(this.timer)
    this.timer = -1
    this.operations = this.operations.then(async (): Promise<void> => {
      await this.release()
      if (!enabled || revision !== this.revision) return
      try {
        await this.start(revision)
      } catch (error) {
        if (revision !== this.revision) return
        console.warn('codex-t3后台 申请失败=' + (error as Error).message)
        this.fail('后台保活启动失败，请检查系统通知和后台运行权限')
      }
    })
  }

  /** 申请数据传输长时任务，沿用系统分配的通知编号和点击返回应用的入口。 */
  private async start(revision: number): Promise<void> {
    if (!await notificationManager.isNotificationEnabled()) {
      if (revision === this.revision) this.fail('后台保活需要允许系统通知')
      return
    }
    const agent = await wantAgent.getWantAgent({
      wants: [{ bundleName: this.context.abilityInfo.bundleName, abilityName: this.context.abilityInfo.name }],
      operationType: wantAgent.OperationType.START_ABILITY,
      requestCode: 930521,
      wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
    })
    if (revision !== this.revision) return
    const request = new backgroundTaskManager.ContinuousTaskRequest()
    request.backgroundTaskModes = [backgroundTaskManager.BackgroundTaskMode.MODE_DATA_TRANSFER]
    request.backgroundTaskSubmodes = [backgroundTaskManager.BackgroundTaskSubmode.SUBMODE_LIVE_VIEW_NOTIFICATION]
    request.wantAgent = agent
    request.combinedTaskNotification = false
    backgroundTaskManager.on('continuousTaskCancel', this.cancelled)
    const result = await backgroundTaskManager.startBackgroundRunning(this.context, request)
    this.taskId = result.continuousTaskId ?? -1
    this.notificationId = result.notificationId
    if (revision !== this.revision) return
    if (this.taskId < 0 || this.notificationId < 0) throw new Error('系统未返回有效任务编号')
    this.checks = 0
    this.failures = 0
    await this.publish('已连接，正在接收会话更新')
    if (revision !== this.revision) return
    if (runningLock.isSupported(runningLock.RunningLockType.BACKGROUND)) {
      this.lock = await runningLock.create('com.fly.t3oh.sync', runningLock.RunningLockType.BACKGROUND)
    }
    if (revision !== this.revision) return
    this.visibilityChanged()
    this.timer = setInterval(() => { void this.tick(revision) }, SYNC_INTERVAL)
    console.info('codex-t3后台 同步已启动 任务编号=' + this.taskId)
  }

  /** 前台复用实时订阅，不持有熄屏运行锁。后台期间按时续期，短暂失败下轮重试。 */
  visibilityChanged(): void {
    if (!this.lock) return
    try {
      if (this.foreground()) {
        if (this.renewAt) {
          this.lock.unhold()
          console.info('codex-t3后台 返回前台后持锁=' + this.lock.isHolding())
        }
        this.renewAt = 0
      } else if (Date.now() >= this.renewAt) {
        this.lock.hold(HOLD_MS)
        const held = this.lock.isHolding()
        this.renewAt = held ? Date.now() + RENEW_MS : 0
        console.info('codex-t3后台 进入后台后持锁=' + held)
      }
    } catch {
      console.warn('codex-t3后台 更新运行锁失败')
    }
  }

  /** 慢请求不叠加，允许短暂切网。连续三次无法同步时停止占用系统资源。 */
  private async tick(revision: number): Promise<void> {
    if (revision !== this.revision || this.busy || this.foreground()) return
    this.visibilityChanged()
    this.busy = true
    try {
      const active = (): boolean => revision === this.revision && !this.foreground()
      let ok = false
      try { ok = await this.check(active) } catch {}
      if (!active()) return
      if (ok) {
        this.failures = 0
        this.checks++
        console.info('codex-t3后台 会话同步次数=' + this.checks)
      } else if (++this.failures >= 3) {
        this.fail('连续三次未能同步，后台保活已停止')
        return
      }
      await this.publish(ok ? '已完成 ' + this.checks + ' 次后台同步' : '等待主机恢复连接')
    } catch {
      if (revision === this.revision) this.fail('无法更新实况窗，后台保活已停止')
    } finally {
      this.busy = false
    }
  }

  /** 持续订阅没有预定总量，仅显示实际完成次数，不构造百分比。 */
  private async publish(text: string): Promise<void> {
    const title = 'T3 Code · 会话同步'
    const request: notificationManager.NotificationRequest = {
      id: this.notificationId, notificationSlotType: notificationManager.SlotType.LIVE_VIEW,
      template: { name: 'downloadTemplate', data: { title: title, fileName: text, progressValue: 0 } },
      content: {
        notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_SYSTEM_LIVE_VIEW,
        systemLiveView: { typeCode: 8, title: title, text: text }
      }
    }
    this.publishing = notificationManager.publish(request)
    try { await this.publishing } finally { this.publishing = undefined }
  }

  /** 系统中止和主动关闭共用释放路径，错误反馈交给设置页。 */
  private fail(message: string): void {
    this.setActive(false)
    this.failed(message)
  }

  /** 先解除监听和运行锁，等最后一次通知提交后只结束本应用申请的任务。 */
  private async release(): Promise<void> {
    try { backgroundTaskManager.off('continuousTaskCancel', this.cancelled) } catch {}
    if (this.lock && this.renewAt) {
      try { this.lock.unhold() } catch {}
    }
    this.lock = undefined
    this.renewAt = 0
    if (this.publishing) {
      try { await this.publishing } catch {}
    }
    const id = this.taskId
    this.taskId = -1
    this.notificationId = -1
    if (id < 0) return
    try {
      await backgroundTaskManager.stopBackgroundRunning(this.context, id)
      console.info('codex-t3后台 同步已停止 任务编号=' + id)
    } catch {
      console.warn('codex-t3后台 释放长时任务失败 任务编号=' + id)
    }
  }
}
