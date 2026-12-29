import { UIAbility, Want, Configuration, ConfigurationConstant } from '@kit.AbilityKit'
import { window } from '@kit.ArkUI'
import { deviceInfo } from '@kit.BasicServicesKit'
import { EntryRoute } from './model/EntryRoute'

export default class EntryAbility extends UIAbility {
  // 只对当前主窗口设置系统栏，窗口销毁后不再接收主题更新。
  private mainWindow?: window.Window

  /** 启动时先接收路由，页面初始化时再恢复用户选择的主题。 */
  onCreate(want: Want): void {
    EntryRoute.receive(want)
  }

  /** 从系统通知、扫码链接返回时沿用现有连接。 */
  onNewWant(want: Want): void {
    EntryRoute.receive(want)
  }

  /** 保留 ArkUI 的系统避让，页面按区域单独扩展背景。 */
  onWindowStageCreate(stage: window.WindowStage): void {
    try {
      this.mainWindow = stage.getMainWindowSync()
    } catch {
      console.warn('codex-t3窗口 获取主窗口失败')
    }
    stage.loadContent('pages/Index').catch(() => console.error('codex-t3窗口 首页加载失败'))
    this.updateBars(this.context.config.colorMode)
  }

  /** 应用指定主题和跟随系统时都按生效的颜色模式刷新图标。 */
  onConfigurationUpdate(config: Configuration): void {
    this.updateBars(config.colorMode)
  }

  /** 系统栏使用透明底色，前景与应用主题保持对比。 */
  private async updateBars(mode?: ConfigurationConstant.ColorMode): Promise<void> {
    // 二合一设备由系统管理窗口栏，不支持手机和平板的系统栏配色接口。
    if (!this.mainWindow || deviceInfo.deviceType === '2in1') return
    const ink = mode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK ? '#FFFFFFFF' : '#FF000000'
    try {
      await this.mainWindow.setWindowSystemBarProperties({
        statusBarColor: '#00000000', navigationBarColor: '#00000000',
        statusBarContentColor: ink, navigationBarContentColor: ink
      })
    } catch {
      console.warn('codex-t3窗口 系统栏配色设置失败')
    }
  }

  /** 窗口重建时由新实例重新配置系统栏。 */
  onWindowStageDestroy(): void {
    this.mainWindow = undefined
  }

  /** 回到前台时重新检查网络和待处理请求。 */
  onForeground(): void {
    if (EntryRoute.checkPrivacy?.()) EntryRoute.resume?.()
  }
}
