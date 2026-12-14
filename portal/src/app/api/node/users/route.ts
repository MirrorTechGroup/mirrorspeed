import { createAdminClient } from '@/lib/supabase/server'
import { decryptKey } from '@/lib/clash'
import { NextRequest, NextResponse } from 'next/server'

export const dynamic = 'force-dynamic'
export const runtime  = 'nodejs'

// GET /api/node/users
// 新架构阶段二（见 docs/architecture-control-data-plane.md §5）：
// 节点 agent 主动出站拉取【本节点全量有效用户】，再本地对账(/singbox/users/sync)。
// 鉴权：X-API-Secret = 该节点的 vpn_servers.api_secret（节点凭自身密钥识别自己）。
// 返回：{ users: [{ name:"ms-<deviceId>", uuid, hy2_password, tier }], count, tiers }
//   tier: 'free'|'paid'|'exempt'（paid=有未过期 active 订阅；exempt=监控探针，不限速）。
//   —— 含监控用户 ms-monitor（若配了 MONITOR_SB_UUID/MONITOR_HY2_PASSWORD）。
// 说明：这些凭据节点本来就持有（全局模型），导出不比现状多泄露；仍应保证 api_secret 强随机+定期轮换。

export async function GET(req: NextRequest) {
  const secret = req.headers.get('x-api-secret') || ''
  if (!secret) return NextResponse.json({ error: 'Unauthorized' }, { status: 401 })

  const admin = createAdminClient()

  // 凭 api_secret 识别节点
  const { data: srv } = await (admin.from('vpn_servers') as any)
    .select('id, display_name, sb_enabled, lifecycle_state')
    .eq('api_secret', secret)
    .maybeSingle()
  if (!srv) return NextResponse.json({ error: 'Unauthorized' }, { status: 401 })
  if (!srv.sb_enabled) return NextResponse.json({ users: [], count: 0, note: 'node not sb_enabled' })

  // tier ∈ 'free' | 'paid' | 'exempt'（exempt=监控探针，带宽不限速）。
  // 节点据此做分级限速(route auth_user→mark→tc)与在线按 tier 统计(Layer 2)。
  // 旧版 reconcile 会忽略多出来的 tier 字段，向后兼容。
  type U = { name: string; uuid: string; hy2_password: string; tier: 'free' | 'paid' | 'exempt' }
  const users: U[] = []

  // 付费用户集合：subscriptions.status='active' 且 (expires_at 为空 或 > now)
  const nowIso = new Date().toISOString()
  const paidUids = new Set<string>()
  for (let offset = 0; ; offset += 1000) {
    const { data: subs } = await (admin.from('subscriptions') as any)
      .select('user_id, expires_at')
      .eq('status', 'active')
      .range(offset, offset + 999)
    const batch = (subs ?? []) as Array<{ user_id: string | null; expires_at: string | null }>
    for (const s of batch) {
      if (!s.user_id) continue
      if (s.expires_at && s.expires_at <= nowIso) continue
      paidUids.add(s.user_id)
    }
    if (batch.length < 1000) break
  }

  // 监控用户（像真实客户端一样常驻，别被对账误删）—— 限速豁免
  const MON_UUID = process.env.MONITOR_SB_UUID
  const MON_HY2  = process.env.MONITOR_HY2_PASSWORD
  if (MON_UUID && MON_HY2) users.push({ name: 'ms-monitor', uuid: MON_UUID, hy2_password: MON_HY2, tier: 'exempt' })

  // 全量【已配置凭据】设备（有 sb_uuid 即含,不按 is_active 过滤)。分页读,解密 hy2。
  // 为何不按 is_active:该标记不可靠(可能对订阅仍有效的设备 stale-false),曾用它过滤导致误删真实用户
  //（纯 sing-box 节点 ensure-peer 的 AWG-first-return bug 又无法自愈重配)。故 export 给全集,
  // 由节点 reconcile 只清外来注入(非 ms-);真正的撤销走订阅感知的显式 remove(阶段三)。
  const PAGE = 1000
  for (let offset = 0; ; offset += PAGE) {
    const { data: rows, error } = await (admin.from('vpn_devices') as any)
      .select('id, user_id, sb_uuid, hy2_password_enc')
      .not('sb_uuid', 'is', null)
      .range(offset, offset + PAGE - 1)
    if (error) return NextResponse.json({ error: 'db error', detail: error.message }, { status: 500 })
    const batch = (rows ?? []) as Array<{ id: string; user_id: string | null; sb_uuid: string | null; hy2_password_enc: string | null }>
    for (const d of batch) {
      if (!d.sb_uuid || !d.hy2_password_enc) continue
      let hy2 = ''
      try { hy2 = decryptKey(d.hy2_password_enc) } catch { continue }  // 解密失败跳过，不下发坏凭据
      if (!hy2) continue
      const tier = d.user_id && paidUids.has(d.user_id) ? 'paid' : 'free'
      users.push({ name: `ms-${d.id}`, uuid: d.sb_uuid, hy2_password: hy2, tier })
    }
    if (batch.length < PAGE) break
  }

  const tiers = { free: 0, paid: 0, exempt: 0 }
  for (const u of users) tiers[u.tier]++
  return NextResponse.json(
    { users, count: users.length, tiers, prune: true },
    { headers: { 'Cache-Control': 'no-store, max-age=0' } },
  )
}
