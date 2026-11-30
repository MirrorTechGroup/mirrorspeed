'use client'

import { useEffect, useState } from 'react'
import { CONSENT_KEY, CONSENT_REQUIRED_COUNTRIES } from '@/lib/consent'

// Cookie 同意横幅。只对欧盟/EEA/英国/瑞士访客显示（见 lib/consent.ts）。
//
// 真正阻止分析 Cookie 的是 Consent Mode 的默认值，不是这个组件；这里只负责
// 把选择权呈现给访客，并在同意后调用 consent update。即便本组件加载失败，
// 欧盟访客也仍处于「拒绝」状态，不会违规。
//
// 不用 useI18n：本组件挂在根布局，而 I18nProvider 只包住营销页；登录页与
// 控制台同样会设 Cookie，横幅必须全站可用。语言改为自行判断。

const TEXT = {
  en: {
    body: 'We use Google Analytics to count visits and see which pages are useful. No advertising cookies, and nothing is shared with advertisers.',
    accept: 'Accept',
    decline: 'Decline',
    more: 'Cookie policy',
    policyHref: '/cookies',
  },
  zh: {
    body: '我们使用 Google Analytics 统计访问量、了解哪些页面对访客有用。不使用广告 Cookie，也不会把数据提供给广告商。',
    accept: '同意',
    decline: '拒绝',
    more: 'Cookie 政策',
    policyHref: '/cn/cookies',
  },
}

function detectLang(): 'en' | 'zh' {
  try {
    const saved = localStorage.getItem('ms_lang') || localStorage.getItem('ms-lang')
    if (saved === 'zh') return 'zh'
    if (saved) return 'en'
  } catch { /* 隐私模式下 localStorage 可能抛错 */ }
  if (typeof document !== 'undefined' && document.documentElement.lang.startsWith('zh')) return 'zh'
  if (typeof navigator !== 'undefined' && navigator.language?.toLowerCase().startsWith('zh')) return 'zh'
  return 'en'
}

export default function CookieConsent() {
  const [show, setShow] = useState(false)
  const [lang, setLang] = useState<'en' | 'zh'>('en')

  useEffect(() => {
    let cancelled = false

    // 已经选过就不再打扰（选择由 head 里的内联脚本回放给 GTM）
    try {
      const saved = localStorage.getItem(CONSENT_KEY)
      if (saved === 'granted' || saved === 'denied') return
    } catch {
      return   // 读不到 localStorage 就存不下选择，弹了也没意义
    }

    // 地区判定交给同源接口：Vercel 边缘节点按 IP 注入国家码，不经第三方。
    // 判定失败时不显示横幅 —— 此时 Consent Mode 仍按 Google 自己的地区判定
    // 拦着欧盟访客，不会出现「没同意却写了 Cookie」。
    fetch('/api/geo', { cache: 'no-store' })
      .then(r => (r.ok ? r.json() : null))
      .then(d => {
        if (cancelled) return
        const country = (d?.country ?? '').toUpperCase()
        if ((CONSENT_REQUIRED_COUNTRIES as readonly string[]).includes(country)) {
          setLang(detectLang())
          setShow(true)
        }
      })
      .catch(() => { /* 静默失败 */ })

    return () => { cancelled = true }
  }, [])

  if (!show) return null
  const t = TEXT[lang]

  const choose = (value: 'granted' | 'denied') => {
    try { localStorage.setItem(CONSENT_KEY, value) } catch { /* ignore */ }
    const w = window as unknown as { dataLayer?: unknown[] }
    // 用 dataLayer.push 而不是 gtag()：gtag 是 head 内联脚本里的函数声明，
    // 打包后的模块作用域里取不到。两者等价。
    w.dataLayer?.push(['consent', 'update', { analytics_storage: value }])
    setShow(false)
  }

  return (
    <div
      role="dialog"
      aria-label={lang === 'zh' ? 'Cookie 同意' : 'Cookie consent'}
      className="fixed inset-x-0 bottom-0 z-[100] p-4 sm:p-5"
    >
      <div className="glass-panel mx-auto flex max-w-3xl flex-col gap-3 rounded-2xl p-4 ring-1 ring-white/10 sm:flex-row sm:items-center sm:gap-4 sm:p-5">
        <p className="flex-1 text-xs leading-relaxed text-app-secondary">
          {t.body}{' '}
          <a href={t.policyHref} className="text-accent-cyan hover:underline">
            {t.more}
          </a>
        </p>
        <div className="flex shrink-0 gap-2">
          <button
            onClick={() => choose('denied')}
            className="glass rounded-full px-4 py-2 text-xs font-semibold text-app-primary hover:bg-app-tertiary"
          >
            {t.decline}
          </button>
          <button
            onClick={() => choose('granted')}
            className="rounded-full px-4 py-2 text-xs font-bold"
            style={{ background: 'linear-gradient(135deg, var(--accent-cyan) 0%, #0080ff 100%)', color: '#000' }}
          >
            {t.accept}
          </button>
        </div>
      </div>
    </div>
  )
}
