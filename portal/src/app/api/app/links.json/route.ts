import { createAdminClient } from '@/lib/supabase/server'
import { NextResponse } from 'next/server'

export const dynamic = 'force-dynamic'

// GET /api/app/links.json — 客户端「相关资源」外链下发。
// 改链接不用发版：往 app_config 写一行
//   key='app_links', value='{"version":2,"links":[{"key":"github","url":"...","label":"GitHub"}, ...]}'
// 客户端按 App 版本固化缓存：每次启动只在「版本号变化或首次安装」时拉取一次，
// 其余时间用本地固化值（见 client/lib/services/app_links_service.dart）。
const DEFAULTS = {
  version: 1,
  links: [
    { key: 'github',   url: 'https://github.com/MirrorTechGroup', label: 'GitHub' },
    { key: 'telegram', url: 'https://t.me/mirrorspeed',           label: 'Telegram' },
    { key: 'x',        url: 'https://x.com/MirrorspeedVPN',       label: 'X · @MirrorspeedVPN' },
    { key: 'airlane',  url: 'https://www.airlane.cloud',          label: 'airlane.cloud' },
    { key: 'poolvip',  url: 'https://poolvip.airlane.cloud',      label: 'poolvip' },
  ],
}

export async function GET() {
  let payload: any = DEFAULTS
  try {
    const admin = createAdminClient()
    const { data } = await admin
      .from('app_config' as any)
      .select('value')
      .eq('key', 'app_links')
      .maybeSingle()
    const raw = (data as any)?.value
    if (raw) {
      const parsed = JSON.parse(raw)
      if (Array.isArray(parsed?.links) && parsed.links.length > 0) payload = parsed
    }
  } catch { /* 数据库/解析异常 → 回落内置默认 */ }

  return NextResponse.json(payload, {
    headers: { 'Cache-Control': 'public, s-maxage=300, stale-while-revalidate=600' },
  })
}
