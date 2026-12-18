import { createAdminClient, getUser } from '@/lib/supabase/server'
import { NextResponse } from 'next/server'

export const dynamic = 'force-dynamic'
export const runtime  = 'nodejs'

// GET /api/admin/monitor[?users=1]
// 新架构监控数据源：单次拉取 Oracle 控制机的只读快照（主机资源 + sing-box 在线 +
// 用户/套餐汇总 + 防白嫖偏差），取代原来 Vercel 扇出抓每台节点 + 读 Supabase。
// 统计全在 Oracle 本地算好，这里只中转一次 → 省 Vercel/Supabase。仅 role='admin' 可访问。

async function requireAdmin() {
  const user = await getUser()
  if (!user) return { ok: false as const, status: 401 }
  const admin = createAdminClient()
  const { data: profile } = await admin.from('profiles').select('role').eq('id', user.id).single()
  if ((profile as any)?.role !== 'admin') return { ok: false as const, status: 403 }
  return { ok: true as const }
}

export async function GET(req: Request) {
  const gate = await requireAdmin()
  if (!gate.ok) return NextResponse.json({ error: 'Forbidden' }, { status: gate.status })

  const base  = process.env.MONITOR_URL
  const token = process.env.MONITOR_READ_TOKEN
  if (!base || !token) {
    return NextResponse.json({ error: 'MONITOR_URL / MONITOR_READ_TOKEN not configured' }, { status: 503 })
  }
  const withUsers = new URL(req.url).searchParams.get('users') === '1'
  const headers = { Authorization: `Bearer ${token}` }

  try {
    const snapRes = await fetch(`${base.replace(/\/$/, '')}/snapshot`, { headers, cache: 'no-store' })
    if (!snapRes.ok) {
      return NextResponse.json({ error: `monitor /snapshot ${snapRes.status}` }, { status: 502 })
    }
    const snapshot = await snapRes.json()
    // 合并各节点综合质量分：cron collect-stats 写入 vpn_servers.load_percent
    // （加权健康分：CPU/内存/在线 + 境内扫描延迟/丢包，0–100 越大越忙），
    // 前端按 5 档展示（与 App loadTier5 同口径）。
    try {
      const admin = createAdminClient()
      const { data: loads } = await admin.from('vpn_servers').select('name, load_percent')
      const loadByName = new Map<string, number | null>(
        ((loads ?? []) as { name: string; load_percent: number | null }[])
          .map(r => [r.name, r.load_percent]))
      for (const n of (snapshot?.nodes ?? []) as { name: string; load_percent?: number | null }[]) {
        n.load_percent = loadByName.get(n.name) ?? null
      }
    } catch { /* 分数缺失不阻塞快照 */ }
    let users: unknown = null
    if (withUsers) {
      const uRes = await fetch(`${base.replace(/\/$/, '')}/users`, { headers, cache: 'no-store' })
      if (uRes.ok) users = await uRes.json()
    }
    return NextResponse.json({ snapshot, users })
  } catch (e: any) {
    return NextResponse.json({ error: String(e?.message || e) }, { status: 502 })
  }
}
