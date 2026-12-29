import { hvigor } from '@ohos/hvigor'
import { appTasks, OhosHapContext, OhosPluginId } from '@ohos/hvigor-ohos-plugin'

// AGC 已生成的《T3oh 隐私政策》公开链接，仅用于上架前的真机调试。
const debugPrivacyStatement = 'https://agreement-drcn.hispace.dbankcloud.cn/index.html?lang=zh&agreementId=2116017234886280576'

/** 在构建内存中预置系统隐私弹窗，发布包继续由应用市场下发当前协议。 */
hvigor.nodesEvaluated(() => {
  const entry = hvigor.getRootNode().getSubNodeByName('entry')
  const context = entry?.getContext(OhosPluginId.OHOS_HAP_PLUGIN) as OhosHapContext | undefined
  if (context?.getBuildMode() !== 'debug') return
  const manifest = context.getModuleJsonOpt()
  manifest.module.metadata = [
    ...(manifest.module.metadata ?? []),
    { name: 'appgallery_privacy_hosted', value: '1' },
    { name: 'appgallery_privacy_link_privacy_statement', value: debugPrivacyStatement }
  ]
  context.setModuleJsonOpt(manifest)
})

export default { system: appTasks, plugins: [] }
