import { createAdminClient, getUser } from '@/lib/supabase/server'
import { relayToNode } from '@/lib/node-relay'
import { NextResponse } from 'next/server'

const sj = (s: string) => { try { return JSON.parse(s) } catch { return null } }

export const dynamic = 'force-dynamic'
export const runtime  = 'nodejs'

// GET /api/admin/servers-overview
// 管理后台数据源：实时拉取每台 active 服务器的 /stats + /peers，并为每个 peer
// 标注归属（设备标签 + 用户邮箱）。仅 profiles.role='admin' 可访问。

async function requireAdmin() {
  const user = await getUser()
  if (!user) return { ok: false as const, status: 401 }
  const admin = createAdminClient()
  const { data: profile } = await admin.from('profiles').select('role').eq('id', user.id).single()
  if ((profile as any)?.role !== 'admin') return { ok: false as const, status: 403 }
  return { ok: true as const, admin }
}

export async function GET(req: Request) {
  const gate = await requireAdmin()
  if (!gate.ok) return NextResponse.json({ error: 'Forbidden' }, { status: gate.status })
  const admin = gate.admin

  const mode = new URL(req.url).searchParams.get('mode') ?? 'live'

  // ── quick 模式：只读数据库快照，不实时拉服务器，秒回 ───────────────
  // 用于后台首屏立即渲染；实时明细由前端随后以 live 模式补全。
  if (mode === 'quick') {
    const { data: servers } = await admin.from('vpn_servers')
      .select('id, name, display_name, location, flag_emoji, endpoint, status, last_checked_at, active_peers, load_percent, max_peers')
      .eq('is_active', true).order('sort_order')
    const result = (servers ?? []).map((srv: any) => ({
      id: srv.id, name: srv.name, display_name: srv.display_name, location: srv.location,
      flag_emoji: srv.flag_emoji, endpoint: srv.endpoint,
      db_status: srv.status, last_checked_at: srv.last_checked_at, max_peers: srv.max_peers,
      online: srv.status !== 'offline',
      stats: null,
      peers: [],
      summary: { online: srv.active_peers ?? 0, fast: 0, relay: 0, fast_pct: 0 },
      pending: true,   // 前端据此显示"实时数据加载中"
    }))
    return NextResponse.json({ servers: result, fetched_at: new Date().toISOString(), quick: true })
  }

  // 归属映射：public_key → {device_id, email, tier}
  const [{ data: devs }, { data: profiles }, { data: servers }, { data: subs }, { data: cfg }] = await Promise.all([
    (admin.from('vpn_devices') as any).select('id, public_key, user_id').not('public_key', 'is', null),
    admin.from('profiles').select('id, email'),
    admin.from('vpn_servers')
      .select('id, name, display_name, location, flag_emoji, endpoint, api_url, api_secret, status, last_checked_at, active_peers, load_percent, max_peers')
      .eq('is_active', true).order('sort_order'),
    admin.from('subscriptions').select('user_id').eq('status', 'active'),
    admin.from('app_config' as any).select('value').eq('key', 'super_user_ids').maybeSingle(),
  ])
  const emailById = new Map<string, string>((profiles ?? []).map((p: any) => [p.id, p.email]))
  const paidSet = new Set<string>(((subs ?? []) as any[]).map(s => s.user_id))
  let superSet = new Set<string>()
  try { superSet = new Set(JSON.parse((cfg as any)?.value ?? '[]')) } catch { /* ignore */ }
  const tierOf = (uid: string) => superSet.has(uid) ? '超级' : (paidSet.has(uid) ? '付费' : '免费')

  const ownerByKey = new Map<string, { device_id: string; email: string; tier: string }>()
  for (const d of (devs ?? []) as any[]) {
    ownerByKey.set(d.public_key, {
      device_id: (d.id ?? '').slice(0, 8),
      email: emailById.get(d.user_id) ?? '',
      tier: tierOf(d.user_id),
    })
  }

  const result = await Promise.all((servers ?? []).map(async (srv: any) => {
    const base: any = {
      id: srv.id, name: srv.name, display_name: srv.display_name, location: srv.location,
      flag_emoji: srv.flag_emoji, endpoint: srv.endpoint,
      db_status: srv.status, last_checked_at: srv.last_checked_at,
      max_peers: srv.max_peers,
    }
    if (!srv.api_url || !srv.api_secret) return { ...base, online: false, error: 'no api', peers: [] }
    try {
      const [statsR, peersR] = await Promise.all([
        relayToNode(srv, 'GET', '/stats', undefined, 6000),
        relayToNode(srv, 'GET', '/peers', undefined, 6000),
      ])
      const stats = statsR.ok ? sj(statsR.body) : null
      const peersRaw = (peersR.ok ? sj(peersR.body) : null) ?? []
      const now = Date.now()
      let fast = 0, relay = 0
      let paidOn = 0, freeOn = 0, superOn = 0
      let active24 = 0, active24Paid = 0
      const peers = (peersRaw as any[]).map(p => {
        const owner = ownerByKey.get(p.public_key)
        const hs = p.last_handshake ? Date.parse(p.last_handshake) : NaN
        const age = now - hs   // 距上次握手的毫秒数
        // 在线 = 最近 3 分钟内握手；并拒绝"未来时间"(age<0，时区错位的脏数据)避免误判在线
        const online = !Number.isNaN(hs) && age >= -60_000 && age < 180_000
        // 模式判定：中继(强力)= endpoint 为回环(wstunnel)；否则直连(快速)
        const ep = (p.endpoint ?? '') as string
        const isRelay = ep.startsWith('127.0.0.1') || ep.startsWith('::1') || ep.startsWith('[::1]')
        let mode: 'fast' | 'relay' | 'offline' = 'offline'
        if (online && ep) { mode = isRelay ? 'relay' : 'fast'; if (isRelay) relay++; else fast++ }
        // 在线用户按套餐分类（tier 为中文：付费/免费/超级）
        if (online) {
          const t = owner?.tier
          if (t === '付费') paidOn++
          else if (t === '超级') superOn++
          else freeOn++
        }
        // 24 小时活跃 = 最近 24h 内有过握手
        if (!Number.isNaN(hs) && age >= -60_000 && age < 86_400_000) {
          active24++
          if (owner?.tier === '付费' || owner?.tier === '超级') active24Paid++
        }
        return {
          vpn_ip: p.vpn_ip,
          online, mode,
          device_id: owner?.device_id ?? '—',
          email: owner?.email ?? '(未知/孤儿)',
          tier: owner?.tier ?? '—',
        }
      })
      const onlineCount = fast + relay
      const paidLike = paidOn + superOn
      const summary = {
        online: onlineCount, fast, relay,
        fast_pct: onlineCount > 0 ? Math.round(fast / onlineCount * 100) : 0,
        paid: paidOn, free: freeOn, super: superOn,
        paid_pct: onlineCount > 0 ? Math.round(paidLike / onlineCount * 100) : 0,
        active_24h: active24, active_24h_paid: active24Paid,
      }
      // 明细表：在线的排前面
      peers.sort((a, b) => Number(b.online) - Number(a.online))
      return { ...base, online: true, stats, peers, summary }
    } catch (e: any) {
      return { ...base, online: false, error: String(e?.message ?? e), peers: [] }
    }
  }))

  return NextResponse.json({ servers: result, fetched_at: new Date().toISOString() })
}
