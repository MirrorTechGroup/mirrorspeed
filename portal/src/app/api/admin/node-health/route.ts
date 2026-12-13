import { createAdminClient, getUser } from '@/lib/supabase/server'
import { NextResponse } from 'next/server'

export const dynamic = 'force-dynamic'
export const runtime  = 'nodejs'

// GET /api/admin/node-health
// 后台查看优质节点健康：每(节点×地域×协议)最近一次测速 + 连续失败状态。仅 admin。

async function requireAdmin() {
  const user = await getUser()
  if (!user) return { ok: false as const, status: 401 }
  const admin = createAdminClient()
  const { data: profile } = await admin.from('profiles').select('role').eq('id', user.id).single()
  if ((profile as any)?.role !== 'admin') return { ok: false as const, status: 403 }
  return { ok: true as const, admin }
}

export async function GET() {
  const gate = await requireAdmin()
  if (!gate.ok) return NextResponse.json({ error: 'Forbidden' }, { status: gate.status })
  const admin = gate.admin

  const since = new Date(Date.now() - 2 * 60 * 60 * 1000).toISOString()
  const [{ data: servers }, { data: checks }, { data: states }] = await Promise.all([
    admin.from('vpn_servers').select('id, display_name, name, endpoint, flag_emoji, is_active').order('sort_order'),
    (admin.from('node_health_checks') as any)
      .select('server_id, region, protocol, alive, latency_ms, loss_pct, down_mbps, up_mbps, exit_ip, checked_at')
      .gte('checked_at', since).order('checked_at', { ascending: false }).limit(2000),
    (admin.from('node_health_state') as any)
      .select('server_id, region, consecutive_fail, last_ok_at, last_fail_at, last_alert_at'),
  ])

  const nameById = new Map<string, any>()
  for (const s of (servers ?? []) as any[]) nameById.set(s.id, s)

  // 每(server,region,protocol)最近一次
  const latest = new Map<string, any>()
  for (const c of (checks ?? []) as any[]) {
    const k = `${c.server_id}|${c.region}|${c.protocol}`
    if (!latest.has(k)) latest.set(k, c)   // checks 已按时间降序，首个即最新
  }

  const stateByKey = new Map<string, any>()
  for (const s of (states ?? []) as any[]) stateByKey.set(`${s.server_id}|${s.region}`, s)

  // 按节点聚合输出
  const out = ((servers ?? []) as any[]).map((srv: any) => {
    const protos: any[] = []
    for (const [k, c] of latest) {
      if (c.server_id !== srv.id) continue
      protos.push(c)
    }
    const regions = Array.from(new Set(protos.map(p => p.region)))
    const stateList = regions.map(r => ({ region: r, ...(stateByKey.get(`${srv.id}|${r}`) ?? {}) }))
    return {
      server_id: srv.id,
      name: srv.display_name || srv.name || srv.endpoint,
      flag: srv.flag_emoji ?? '',
      is_active: srv.is_active,
      checks: protos,     // 各协议/地域最近一次
      state: stateList,   // 各地域连续失败状态
    }
  })

  return NextResponse.json({ servers: out, fetched_at: new Date().toISOString() })
}
