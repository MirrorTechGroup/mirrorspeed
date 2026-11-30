// Cookie 同意：欧盟/欧洲经济区 + 英国 + 瑞士的访客需要先同意才设置分析 Cookie。
//
// 两层机制，缺一不可：
//   1. Google Consent Mode 的 region 参数 —— 真正的拦截层。Google 按访客 IP
//      自行判定地区，在这些地区默认 analytics_storage=denied，GTM 不会写 _ga。
//      这一层不依赖我们的前端代码，即使横幅渲染失败也不会违规。
//   2. 本文件里的国家码清单 —— 只决定「要不要把横幅显示出来」。
//      判定来自 /api/geo（Vercel 边缘节点按 IP 注入国家码，同源、无第三方）。
//
// 为什么不用服务端判定来决定是否渲染横幅：营销页是静态预渲染的，根布局一旦读
// 请求头就会让全站退出静态渲染（详见 scripts/fix-html-lang.mjs 的说明）。

/** 欧盟 27 国 + 冰岛/列支敦士登/挪威（EEA）+ 英国 + 瑞士 */
export const CONSENT_REQUIRED_COUNTRIES = [
  // EU 27
  'AT', 'BE', 'BG', 'HR', 'CY', 'CZ', 'DK', 'EE', 'FI', 'FR',
  'DE', 'GR', 'HU', 'IE', 'IT', 'LV', 'LT', 'LU', 'MT', 'NL',
  'PL', 'PT', 'RO', 'SK', 'SI', 'ES', 'SE',
  // EEA 其余成员
  'IS', 'LI', 'NO',
  // 英国（UK GDPR / PECR）、瑞士（FADP）
  'GB', 'CH',
] as const

/** localStorage 键名。值为 'granted' | 'denied'。 */
export const CONSENT_KEY = 'ms_consent_analytics'

/**
 * 注入 <head> 的内联脚本：声明 dataLayer，设置 Consent Mode 默认值，
 * 并立刻回放访客此前的选择。必须在 gtm.js 之前同步执行。
 */
export function consentBootstrapScript(): string {
  const regions = JSON.stringify(CONSENT_REQUIRED_COUNTRIES)
  return `
window.dataLayer=window.dataLayer||[];
function gtag(){dataLayer.push(arguments)}
// 欧盟/EEA/英国/瑞士：默认拒绝，等访客在横幅上做选择。
// wait_for_update 让 GTM 等 500ms，避免回头客的"已同意"还没回放就先丢事件。
gtag('consent','default',{'ad_storage':'denied','ad_user_data':'denied','ad_personalization':'denied','analytics_storage':'denied','region':${regions},'wait_for_update':500});
// 其余地区：允许统计。本站不投广告，广告类一律保持 denied。
gtag('consent','default',{'ad_storage':'denied','ad_user_data':'denied','ad_personalization':'denied','analytics_storage':'granted'});
// 回放已保存的选择：回头客不会再看到横幅，也不该因此丢掉统计。
try{var c=localStorage.getItem('${CONSENT_KEY}');if(c==='granted'||c==='denied'){gtag('consent','update',{'analytics_storage':c})}}catch(e){}
gtag('js',new Date());
`.trim()
}
