import { createAdminClient } from '@/lib/supabase/server'
import { NextRequest, NextResponse } from 'next/server'

export const dynamic = 'force-dynamic'
export const runtime  = 'nodejs'

// GET /api/monitor/targets
// 境内验证机拉"优质节点测速目标"。鉴权：Authorization: Bearer <MONITOR_TOKEN>。
//
// 顺手把一份固定的【监控凭据】(MONITOR_SB_UUID / MONITOR_HY2_PASSWORD) 幂等 ensure 到每个
// sb_enabled 节点(复用 vpn-api 的 /singbox/user/ensure)，这样监控像真实客户端一样能连，
// 新节点自动覆盖，无需单独 provisioning。返回每节点的 reality/hy2 参数 + 这份监控凭据。

interface Row {
  id: string; display_name: string | null; name: string | null
  endpoint: string; api_url: string | null; api_secret: string | null
  sb_enabled: boolean | null
  reality_pbk: string | null; reality_sid: string | null; reality_sni: string | null; reality_port: number | null
  hy2_port: number | null; hy2_obfs: string | null; hy2_hop_min: number | null; hy2_hop_max: number | null
}

function authorized(req: NextRequest): boolean {
  const tok = process.env.MONITOR_TOKEN
  if (!tok) return false
  return req.headers.get('authorization') === `Bearer ${tok}`
}

export async function GET(req: NextRequest) {
  if (!authorized(req)) return NextResponse.json({ error: 'Unauthorized' }, { status: 401 })

  const MON_UUID = process.env.MONITOR_SB_UUID
  const MON_HY2  = process.env.MONITOR_HY2_PASSWORD
  if (!MON_UUID || !MON_HY2) {
    return NextResponse.json({ error: 'MONITOR_SB_UUID / MONITOR_HY2_PASSWORD not configured' }, { status: 500 })
  }

  const admin = createAdminClient()
  const { data: rows } = await (admin.from('vpn_servers') as any)
    .select(`id, display_name, name, endpoint, api_url, api_secret, sb_enabled,
             reality_pbk, reality_sid, reality_sni, reality_port,
             hy2_port, hy2_obfs, hy2_hop_min, hy2_hop_max`)
    .eq('is_active', true)
    .eq('sb_enabled', true)
    .order('sort_order') as { data: Row[] | null }
  const servers = (rows ?? []) as Row[]

  const targets = await Promise.all(servers.map(async srv => {
    // relay_host：优先 api_url 主机名，回退 endpoint（与 /mobile/configs 一致）
    let relayHost = srv.endpoint
    try { if (srv.api_url) relayHost = new URL(srv.api_url).hostname } catch { /* keep */ }

    // 幂等把监控凭据 ensure 到节点（best-effort，失败不阻断，标记 ensured=false）
    let ensured = false
    if (srv.api_url && srv.api_secret) {
      try {
        const resp = await fetch(`${srv.api_url}/singbox/user/ensure`, {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', 'X-API-Secret': srv.api_secret },
          body: JSON.stringify({ name: 'ms-monitor', uuid: MON_UUID, hy2_password: MON_HY2 }),
          signal: AbortSignal.timeout(8000),
        })
        ensured = resp.ok
      } catch { /* leave ensured=false */ }
    }

    return {
      server_id: srv.id,
      name: srv.display_name || srv.name || srv.endpoint,
      relay_host: relayHost,
      ensured,
      reality: srv.reality_pbk ? {
        port: srv.reality_port ?? 443,
        public_key: srv.reality_pbk,
        short_id: srv.reality_sid ?? '',
        sni: srv.reality_sni || 'www.microsoft.com',
      } : null,
      hy2: srv.hy2_port ? {
        port: srv.hy2_port,
        obfs_password: srv.hy2_obfs ?? null,
        hop_min: srv.hy2_hop_min ?? null,
        hop_max: srv.hy2_hop_max ?? null,
      } : null,
    }
  }))

  return NextResponse.json({
    monitor: { uuid: MON_UUID, hy2_password: MON_HY2 },
    targets,
    count: targets.length,
  })
}
