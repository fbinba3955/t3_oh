import { Want } from '@kit.AbilityKit'

/** 冷启动先保存一次路由，页面初始化后消费。外部链接必须由用户确认。 */
export class EntryRoute {
  static pending: string = ''
  // 页面就绪前只保存入口，热启动也先核对当前政策。
  static checkPrivacy?: () => boolean
  static resume?: () => void
  static route?: () => void

  /** 通知只能定位到已配对主机，不从外部接收执行命令。 */
  static receive(want: Want): void {
    if (want.uri?.startsWith('t3code://pair?')) {
      EntryRoute.pending = want.uri
    } else if (typeof want.parameters?.['t3Open'] === 'string') {
      EntryRoute.pending = want.parameters['t3Open'] as string
    } else {
      return
    }
    if (EntryRoute.checkPrivacy?.()) EntryRoute.route?.()
  }
}
