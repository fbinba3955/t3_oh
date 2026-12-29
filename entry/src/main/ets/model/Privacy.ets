import { common } from '@kit.AbilityKit'
import { privacyManager } from '@kit.AppGalleryKit'
import { BusinessError, deviceInfo } from '@kit.BasicServicesKit'
import { url } from '@kit.ArkTS'
import BuildProfile from 'BuildProfile'

// 覆盖安装后应用市场可能还在导入预置链接，真机收到此错误时仍需等待。
const NOT_MANAGED = 1006700003

/** 仅不支持托管调试的模拟器保留本地开发入口，真机与发布包均须核对签署记录。 */
function withoutService(): PrivacyState {
  return BuildProfile.DEBUG && deviceInfo.productModel === 'emulator' ? PrivacyState.LocalDebug : PrivacyState.Unavailable
}

export enum PrivacyState {
  Checking,
  Agreed,
  LocalDebug,
  Unsigned,
  Updated,
  Unavailable
}

/** 每次都查询应用市场的当前声明，不在本地保存用户同意标记或政策链接。 */
function statement(info: privacyManager.AppPrivacyMgmtInfo): privacyManager.AppPrivacyLink | undefined {
  return info.privacyInfo.find(item => item.type === privacyManager.AppPrivacyLinkType.PRIVACY_STATEMENT_LINK)
}

/** 签署结果必须对应当前隐私声明，用户协议或旧版本的同意不能放行。 */
export function privacyState(): PrivacyState {
  if (!canIUse('SystemCapability.AppGalleryService.PrivacyManager')) {
    return withoutService()
  }
  let hasRecord = false
  try {
    const results = privacyManager.getAppPrivacyResult()
    hasRecord = results.length > 0
    const info = privacyManager.getAppPrivacyMgmtInfo()
    if (info.type === privacyManager.AppPrivacyMgmtType.UNSUPPORTED) {
      return hasRecord ? PrivacyState.Unavailable : withoutService()
    }
    const policy = statement(info)
    if (!policy || info.type !== privacyManager.AppPrivacyMgmtType.FULL_MODE) return PrivacyState.Unavailable
    const records = results.filter(item => item.type === privacyManager.AppPrivacyType.PRIVACY_AGREEMENT)
    const current = records.find(item => item.id === policy.id && item.versionCode === policy.versionCode)
    if (!current) return records.length ? PrivacyState.Updated : PrivacyState.Unsigned
    if (current.result === privacyManager.AppPrivacyResultType.FULL_MODE_AGREED) return PrivacyState.Agreed
    return current.result === privacyManager.AppPrivacyResultType.REQUIRE_RESIGNING_VERSION_UPDATE ?
      PrivacyState.Updated : PrivacyState.Unsigned
  } catch (error) {
    const code = (error as BusinessError).code
    if (!hasRecord && code === NOT_MANAGED) return withoutService()
    console.warn('codex-t3隐私 查询签署状态失败 错误码=' + code)
    return PrivacyState.Unavailable
  }
}

/** 只在用户主动重试时拉起系统标准弹窗。首次展示由应用市场负责。 */
export async function requestConsent(context: common.UIAbilityContext): Promise<void> {
  await privacyManager.requestAppPrivacyConsent(context)
}

/** 在点击时读取托管地址，仅交给系统处理有效的网页链接。 */
export async function openStatement(context: common.UIAbilityContext): Promise<void> {
  const info = privacyManager.getAppPrivacyMgmtInfo()
  const link = statement(info)?.url.trim()
  if (!link) throw new Error('未提供隐私政策链接')
  const target = url.URL.parseURL(link)
  if (!['https:', 'http:'].includes(target.protocol) || !target.hostname || target.username || target.password) {
    throw new Error('隐私政策链接无效')
  }
  await context.startAbility({ action: 'ohos.want.action.viewData', entities: ['entity.system.browsable'], uri: link })
}
