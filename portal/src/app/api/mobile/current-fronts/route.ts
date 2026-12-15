import { createAdminClient } from '@/lib/supabase/server'
import { NextResponse } from 'next/server'

export const dynamic = 'force-dynamic'
export const runtime  = 'nodejs'

// GET /api/mobile/current-fronts  —— 入口发现机制：返回当前有效的备用引导前置域名清单。
// 客户端【连上节点后经隧道】拉取并持久化，插到编译期内置的 kApiBases 前面；即便主/兜底
// 域名在公网被 GFW 封，隧道一旦建立就能更新"回家路"。见 project_censorship_resilience_plan。
//
// 线上增删无需发版：改 app_config.key='mobile_fronts'（逗号分隔的 https URL）即可。
// 缺省用下面这份内置默认（含用户自有占位域名 vps.mirrorsend.com）。
// 公开可读：只返回公网域名、无任何密钥。将来换成挂大 CDN 的可抛弃前置。
const DEFAULT_FRONTS = [
  'https://portal.mirrorspeed.com',
  'https://mirrorspeed.eu.cc',
  'https://vps.mirrorsend.com',
]

function sanitize(list: string[]): string[] {
  const seen = new Set<string>()
  const out: string[] = []
  for (const raw of list) {
    const u = raw.trim()
    if (!u || seen.has(u)) continue
    try {
      const parsed = new URL(u)
      if (parsed.protocol !== 'https:' || !parsed.hostname) continue
    } catch { continue }
    seen.add(u)
    out.push(u)
  }
  return out
}

export async function GET() {
  let fronts = DEFAULT_FRONTS
  try {
    const admin = createAdminClient()
    const { data } = await admin.from('app_config').select('value').eq('key', 'mobile_fronts').single()
    const raw = (data as any)?.value
    if (typeof raw === 'string' && raw.trim()) {
      const parsed = sanitize(raw.split(','))
      if (parsed.length) fronts = parsed
    }
  } catch {/* 读失败用内置默认 */}

  return NextResponse.json(
    { fronts: sanitize(fronts) },
    { headers: { 'Cache-Control': 'public, max-age=300' } },
  )
}
