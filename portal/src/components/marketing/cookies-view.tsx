'use client'

import { LandingChrome } from '@/components/landing/LandingPage'
import { useI18n }    from '@/lib/i18n'

const CONTACT = 'https://mirrorspeed.com/support'

const SECTIONS_EN = [
  { h: "What Are Cookies?", p: "Cookies are small text files stored on your device when you visit a website. They help the site remember information about your visit, such as your login session. MirrorSpeed uses cookies sparingly and only where necessary." },
  { h: "Cookies We Use", p: "We use only strictly necessary cookies to operate the Service:\n\n• Authentication cookies (sb-*): Set by Supabase to maintain your login session. These are essential for you to stay logged in and access your dashboard. They expire when you log out or after 60 days of inactivity.\n\n• CSRF protection tokens: Short-lived tokens that protect form submissions from cross-site request forgery attacks.\n\n• Analytics cookies (_ga, _ga_*): Set by Google Analytics, which we load through Google Tag Manager, to count visits and see which pages people find useful. They record the pages viewed, an approximate location derived from your IP address, and your device type. They do not identify you by name and are not used for advertising. They expire after 2 years.\n\nWe do not use advertising cookies, tracking pixels, or any third-party marketing cookies." },
  { h: "Cookies We Do NOT Use", p: "MirrorSpeed does not use: Facebook Pixel, advertising networks, remarketing cookies, A/B testing tools, or any advertising-related tracking. We do not sell or share analytics data with advertisers, and we do not build a profile of you across other websites. The only measurement we run is Google Analytics, described above, and it is limited to how this website itself is used." },
  { h: "Your Choice (EU, EEA, UK and Switzerland)", p: "If you are visiting from the EU, the EEA, the UK or Switzerland, analytics cookies are switched off until you choose. A banner appears on your first visit and nothing is measured until you accept. If you decline, or simply ignore the banner, no analytics cookies are ever set and the site works exactly the same. Your choice is remembered in your own browser, so you are only asked once; clearing site data makes the banner appear again. Outside those regions analytics is on by default, and you can still opt out with the browser add-on linked below." },
  { h: "Local Storage", p: "In addition to cookies, we use browser localStorage to remember your language preference (key: ms-lang). This data never leaves your device and is not transmitted to our servers." },
  { h: "Managing Cookies", p: "Blocking analytics cookies does not affect the Service in any way — everything keeps working. Blocking authentication cookies will prevent you from logging in. Most browsers also offer a \"Do Not Track\" or tracking-prevention setting, and Google publishes a Google Analytics opt-out add-on at https://tools.google.com/dlpage/gaoptout. You can manage cookies through your browser settings:\n\n• Chrome: Settings → Privacy and Security → Cookies\n• Firefox: Settings → Privacy & Security → Cookies and Site Data\n• Safari: Preferences → Privacy → Manage Website Data\n• Edge: Settings → Cookies and Site Permissions" },
  { h: "Third-Party Services", p: "Our payment processor Stripe may set cookies during the checkout process to prevent fraud and ensure payment security. Google Tag Manager and Google Analytics set the analytics cookies described above. These cookies are governed by Stripe's and Google's own policies; we do not control them." },
  { h: "Updates to This Policy", p: "We may update this Cookie Policy from time to time. Any changes will be posted on this page with an updated date." },
  { h: "Contact", p: `For questions about our use of cookies, contact us at ${CONTACT}.` },
]

const SECTIONS_ZH = [
  { h: "什么是 Cookie？", p: "Cookie 是您访问网站时存储在设备上的小型文本文件。它们帮助网站记住您访问的信息，例如您的登录会话。MirrorSpeed 仅在必要时才使用 Cookie。" },
  { h: "我们使用的 Cookie", p: "我们仅使用运营服务所需的严格必要 Cookie：\n\n• 身份验证 Cookie（sb-*）：由 Supabase 设置，用于维护您的登录会话。这些对于保持登录状态和访问仪表盘至关重要。在您退出登录或 60 天不活动后过期。\n\n• CSRF 保护令牌：保护表单提交免受跨站请求伪造攻击的短期令牌。\n\n• 分析 Cookie（_ga、_ga_*）：由 Google Analytics 设置（我们通过 Google 跟踪代码管理器加载），用于统计访问量、了解哪些页面对访客有用。它们记录浏览过的页面、由 IP 推断的大致地区以及设备类型，不会以姓名识别你，也不用于广告投放。有效期 2 年。\n\n我们不使用广告 Cookie、跟踪像素或任何第三方营销 Cookie。" },
  { h: "我们不使用的 Cookie", p: "MirrorSpeed 不使用：Facebook Pixel、广告网络、再营销 Cookie、A/B 测试工具，以及任何与广告相关的跟踪。我们不会把分析数据出售或提供给广告商，也不会跨网站为你建立画像。我们唯一使用的统计工具是上文说明的 Google Analytics，范围仅限于本网站自身的使用情况。" },
  { h: "你的选择（欧盟、EEA、英国与瑞士）", p: "如果你来自欧盟、欧洲经济区、英国或瑞士，分析 Cookie 在你做出选择之前处于关闭状态。首次访问时会出现一个横幅，在你点击「同意」之前我们不进行任何统计。如果你选择拒绝、或者直接忽略横幅，我们不会设置任何分析 Cookie，网站功能完全不受影响。你的选择保存在你自己的浏览器中，因此只会询问一次；清除站点数据后横幅会再次出现。其他地区默认开启统计，你仍可通过下文的浏览器插件停用。" },
  { h: "本地存储", p: "除 Cookie 外，我们使用浏览器 localStorage 记住您的语言偏好（键：ms-lang）。此数据永远不会离开您的设备，也不会传输到我们的服务器。" },
  { h: "管理 Cookie", p: "阻止分析 Cookie 完全不影响服务使用，一切功能照常；阻止身份验证 Cookie 则会导致无法登录。多数浏览器还提供「请勿跟踪」或跟踪防护选项，Google 也提供 Analytics 停用插件：https://tools.google.com/dlpage/gaoptout 。您可以通过浏览器设置管理 Cookie：\n\n• Chrome：设置 → 隐私和安全 → Cookie\n• Firefox：设置 → 隐私与安全 → Cookie 和站点数据\n• Safari：偏好设置 → 隐私 → 管理网站数据\n• Edge：设置 → Cookie 和站点权限" },
  { h: "第三方服务", p: "我们的支付处理商 Stripe 可能在结账过程中设置 Cookie 以防止欺诈并确保支付安全。这些 Cookie 受 Stripe Cookie 政策的管辖。我们无法控制或访问这些 Cookie。" },
  { h: "政策更新", p: "我们可能会不时更新本 Cookie 政策。任何变更都将发布在本页面上，并注明更新日期。" },
  { h: "联系方式", p: `如对我们使用 Cookie 有疑问，请联系我们：${CONTACT}。` },
]

export default function CookiesView() {
  const { lang } = useI18n()
  const isZh = lang === 'zh'
  const SECTIONS = isZh ? SECTIONS_ZH : SECTIONS_EN

  return (
    <LandingChrome forcedLang={isZh ? 'zh' : 'en'}>
      <main className="px-6 pb-24">
        <article className="max-w-3xl mx-auto">
          <div className="text-center mb-14">
            <span className="font-mono text-xs text-accent-cyan tracking-widest uppercase mb-3 inline-block">
              // {isZh ? 'Cookie' : 'Cookies'}
            </span>
            <p className="text-[11px] font-mono uppercase tracking-widest text-app-muted mb-3">
              {isZh ? '最后更新：2026 年 5 月 28 日' : 'Last updated: May 28, 2026'}
            </p>
            <h1 className="font-heading text-4xl md:text-6xl font-black tracking-tighter mb-6">
              <span className="text-gradient-cyan">{isZh ? 'Cookie 政策' : 'Cookie Policy'}</span>
            </h1>
            <p className="text-app-secondary text-lg max-w-2xl mx-auto">
              {isZh
                ? '我们信奉隐私优先的网络。MirrorSpeed 仅使用必要 Cookie——没有跟踪器、没有广告、没有分析。'
                : 'We believe in a privacy-first web. MirrorSpeed uses only essential cookies — no trackers, no ads, no profiling.'}
            </p>
          </div>
          <div className="space-y-4">
            {SECTIONS.map((s, i) => (
              <section key={i} className="glass-panel rounded-2xl p-6">
                <h2 className="text-lg font-bold mb-3 text-app-primary">{s.h}</h2>
                <p className="text-sm text-app-secondary leading-relaxed whitespace-pre-line">{s.p}</p>
              </section>
            ))}
          </div>
        </article>
      </main>
    </LandingChrome>
  )
}
