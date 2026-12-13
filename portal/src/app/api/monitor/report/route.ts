import { createAdminClient } from '@/lib/supabase/server'
import { sendEmail } from '@/lib/email'
import { NextRequest, NextResponse } from 'next/server'

export const dynamic = 'force-dynamic'
export const runtime  = 'nodejs'

// POST /api/monitor/report
// 境内验证机上报一轮测速结果。鉴权：Authorization: Bearer <MONITOR_TOKEN>。
// Body: { region?: string, results: Array<{
//   server_id, protocol('reality'|'hy2'), alive, latency_ms?, loss_pct?, down_mbps?, up_mbps?, exit_ip?, name? }> }
//
// 逻辑：① 全部写入 node_health_checks；② 按节点聚合"本轮是否所有协议都不通"；
//   ③ 更新 node_health_state 连续失败计数；连续 >= FAIL_THRESHOLD 轮不通且距上次告警 > 节流窗口
//   → 发邮件给 support；节点恢复则清零并(若之前已告警)发恢复邮件。

const FAIL_THRESHOLD   = 2                       // 连续几轮不通才告警
const ALERT_COOLDOWN_MS = 24 * 60 * 60 * 1000    // 同节点两封告警最小间隔 24h（每天最多提醒一次）
const SUPPORT_EMAIL = process.env.SUPPORT_EMAIL || 'support@mirrorspeed.com'

interface ResultItem {
  server_id: string; protocol: string; alive: boolean
  latency_ms?: number; loss_pct?: number; down_mbps?: number; up_mbps?: number
  exit_ip?: string; name?: string
}

function authorized(req: NextRequest): boolean {
  const tok = process.env.MONITOR_TOKEN
  if (!tok) return false
  return req.headers.get('authorization') === `Bearer ${tok}`
}

export async function POST(req: NextRequest) {
  if (!authorized(req)) return NextResponse.json({ error: 'Unauthorized' }, { status: 401 })

  let body: { region?: string; results?: ResultItem[] } = {}
  try { body = await req.json() } catch { return NextResponse.json({ error: 'bad json' }, { status: 400 }) }
  const region  = (body.region || 'cn').slice(0, 32)
  const results = Array.isArray(body.results) ? body.results : []
  if (!results.length) return NextResponse.json({ error: 'no results' }, { status: 400 })

  const admin = createAdminClient()
  const now = new Date()

  // ① 写时序
  const rows = results
    .filter(r => r.server_id && r.protocol)
    .map(r => ({
      server_id: r.server_id, region, protocol: r.protocol,
      alive: !!r.alive,
      latency_ms: r.latency_ms ?? null, loss_pct: r.loss_pct ?? null,
      down_mbps: r.down_mbps ?? null, up_mbps: r.up_mbps ?? null,
      exit_ip: r.exit_ip ?? null, checked_at: now.toISOString(),
    }))
  if (rows.length) await (admin.from('node_health_checks') as any).insert(rows)

  // ② 按节点聚合：本轮该节点是否"全挂"（所有协议都 alive=false）
  const byServer = new Map<string, { anyAlive: boolean; name: string }>()
  for (const r of results) {
    if (!r.server_id) continue
    const cur = byServer.get(r.server_id) ?? { anyAlive: false, name: r.name || r.server_id }
    if (r.alive) cur.anyAlive = true
    if (r.name) cur.name = r.name
    byServer.set(r.server_id, cur)
  }
  const serverIds = Array.from(byServer.keys())

  // 读现有状态
  const { data: stateRows } = await (admin.from('node_health_state') as any)
    .select('server_id, consecutive_fail, last_alert_at')
    .eq('region', region).in('server_id', serverIds)
  const prevState = new Map<string, { consecutive_fail: number; last_alert_at: string | null }>()
  for (const s of (stateRows ?? []) as any[]) {
    prevState.set(s.server_id, { consecutive_fail: s.consecutive_fail ?? 0, last_alert_at: s.last_alert_at })
  }

  const alerts: Array<{ name: string; fails: number }> = []
  const recovered: string[] = []
  const upserts: any[] = []

  for (const sid of serverIds) {
    const agg  = byServer.get(sid)!
    const prev = prevState.get(sid) ?? { consecutive_fail: 0, last_alert_at: null }
    if (agg.anyAlive) {
      if (prev.consecutive_fail >= FAIL_THRESHOLD) recovered.push(agg.name)
      upserts.push({
        server_id: sid, region, consecutive_fail: 0,
        last_ok_at: now.toISOString(), updated_at: now.toISOString(),
      })
    } else {
      const fails = prev.consecutive_fail + 1
      const cooled = !prev.last_alert_at || (now.getTime() - new Date(prev.last_alert_at).getTime() > ALERT_COOLDOWN_MS)
      const doAlert = fails >= FAIL_THRESHOLD && cooled
      if (doAlert) alerts.push({ name: agg.name, fails })
      upserts.push({
        server_id: sid, region, consecutive_fail: fails,
        last_fail_at: now.toISOString(),
        ...(doAlert ? { last_alert_at: now.toISOString() } : {}),
        updated_at: now.toISOString(),
      })
    }
  }

  if (upserts.length) {
    await (admin.from('node_health_state') as any).upsert(upserts, { onConflict: 'server_id,region' })
  }

  // ③ 告警邮件（down + recovery）
  for (const a of alerts) {
    await sendEmail({
      to: SUPPORT_EMAIL,
      subject: `[MirrorSpeed] 节点不可用告警：${a.name}（${region} 连续 ${a.fails} 轮不通）`,
      html: `<p>境内验证机(<b>${region}</b>)连续 <b>${a.fails}</b> 轮测速,节点 <b>${a.name}</b> 的 reality 与 hy2 <b>全部不通</b>。</p>
             <p>该节点 IP 可能被封/路由劣化,请检查并考虑换 IP。时间:${now.toISOString()}</p>`,
    }).catch(() => { /* 告警失败不影响上报落库 */ })
  }
  for (const name of recovered) {
    await sendEmail({
      to: SUPPORT_EMAIL,
      subject: `[MirrorSpeed] 节点已恢复：${name}（${region}）`,
      html: `<p>节点 <b>${name}</b> 在 <b>${region}</b> 已恢复可用(测速通过)。时间:${now.toISOString()}</p>`,
    }).catch(() => { /* ignore */ })
  }

  return NextResponse.json({
    ok: true, inserted: rows.length, servers: serverIds.length,
    alerted: alerts.length, recovered: recovered.length,
  })
}
