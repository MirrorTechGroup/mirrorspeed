import { createAdminClient } from '@/lib/supabase/server'
import { getAuthUser } from '@/lib/auth-jwt'
import { ensureDeviceCrypto } from '@/lib/device-crypto'
import { NextRequest, NextResponse } from 'next/server'

// POST /api/mobile/ensure-peer
// Body: { device_id?: string, server_ids?: string[] }
//
// 按需在目标服务器上添加该设备的 peer（不预建、不生成密钥）。
// 客户端连接某节点前调用（单台）；打开节点列表时批量预热（全部）。幂等。

const RELAY_BASE  = process.env.MONITOR_URL || ''        // Oracle 收集器基址,如 https://cms.mirrorspeed.com
const RELAY_TOKEN = process.env.MONITOR_READ_TOKEN || ''

// 节点下发优先【经 Oracle 中转】(固定出口 IP → 便于把节点 :8443 收口到只放 Oracle,消除
// 公网共享密钥面,见 project_us02_secret_leak / #1-C)。Oracle 不可达时回退直连节点,保证
// 过渡期开通不中断。返回 {ok, detail?}。
async function ensureOnNode(
  srv: { id: string; api_url: string; api_secret: string | null },
  path: '/singbox/user/ensure' | '/peers/ensure',
  payload: Record<string, unknown>,
): Promise<{ ok: boolean; detail?: string }> {
  if (RELAY_BASE && RELAY_TOKEN) {
    try {
      const r = await fetch(`${RELAY_BASE.replace(/\/$/, '')}/node/relay`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${RELAY_TOKEN}` },
        body: JSON.stringify({ server_id: srv.id, path, payload }),
        signal: AbortSignal.timeout(12000),
      })
      if (r.ok) return { ok: true }
      // Oracle 可达但节点返回错误 → 不回退直连(直连同样会失败),如实报
      const t = await r.text().catch(() => '')
      return { ok: false, detail: `relay ${r.status}: ${t.slice(0, 120)}` }
    } catch { /* Oracle 不可达 → 回退直连 */ }
  }
  if (!srv.api_url || !srv.api_secret) return { ok: false, detail: 'no api' }
  try {
    const r = await fetch(`${srv.api_url}${path}`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', 'X-API-Secret': srv.api_secret },
      body: JSON.stringify(payload),
      signal: AbortSignal.timeout(8000),
    })
    if (!r.ok) { const t = await r.text(); return { ok: false, detail: `direct ${r.status}: ${t.slice(0, 100)}` } }
    return { ok: true }
  } catch (e: any) {
    return { ok: false, detail: `direct ${String(e?.message ?? e)}` }
  }
}

export async function POST(req: NextRequest) {
  const user = await getAuthUser(req)
  if (!user) return NextResponse.json({ error: 'Unauthorized' }, { status: 401 })

  let body: { device_id?: string; server_ids?: string[]; singbox_only?: boolean } = {}
  try { body = await req.json() } catch { /* empty body ok */ }

  const admin = createAdminClient()

  // ── 设备（指定或该用户全部活跃设备）─────────────────────────
  const devQuery = admin.from('vpn_devices').select('id').eq('user_id', user.id).eq('is_active', true)
  if (body.device_id) devQuery.eq('id', body.device_id)
  const { data: devicesRaw } = await devQuery
  let devices = (devicesRaw ?? []) as Array<{ id: string }>
  if (!devices.length) return NextResponse.json({ error: 'No device' }, { status: 404 })

  // 配额挂起的设备不重建 peer：否则 vpn-api 的自愈会把 0.0.0.0 改回真实 IP，绕过封禁。
  // 付费用户永不挂起，无需过滤；恢复由 sync-servers 配额任务负责。
  const { data: sub } = await admin
    .from('subscriptions').select('id').eq('user_id', user.id).eq('status', 'active').maybeSingle()
  if (!sub) {
    const { data: suspRows } = await (admin.from('vpn_device_peers') as any)
      .select('device_id').eq('is_suspended', true).in('device_id', devices.map(d => d.id))
    const suspended = new Set<string>(((suspRows ?? []) as any[]).map(r => r.device_id))
    if (suspended.size) devices = devices.filter(d => !suspended.has(d.id))
    if (!devices.length) {
      return NextResponse.json({ ensured: 0, total: 0, suspended: true })
    }
  }

  // ── 目标服务器（指定或全部活跃）─────────────────────────────
  let srvQuery = (admin.from('vpn_servers') as any)
    .select('id, api_url, api_secret, sb_enabled, awg_enabled').eq('is_active', true)
  if (body.server_ids?.length) srvQuery = srvQuery.in('id', body.server_ids)
  const { data: serversRaw } = await srvQuery
  const servers = (serversRaw ?? []) as Array<{
    id: string; api_url: string; api_secret: string | null
    sb_enabled: boolean | null; awg_enabled: boolean | null
  }>

  const results: Array<{ device_id: string; server_id: string; ok: boolean; detail?: string }> = []

  for (const dev of devices) {
    const crypto = await ensureDeviceCrypto(admin, dev.id)
    if (!crypto) { results.push({ device_id: dev.id, server_id: '*', ok: false, detail: 'crypto failed' }); continue }
    const ipNoMask = crypto.vpnIp.split('/')[0]

    await Promise.all(servers.map(async srv => {
      if (!srv.api_url || !srv.api_secret) {
        results.push({ device_id: dev.id, server_id: srv.id, ok: false, detail: 'no api' }); return
      }
      // 节点下发优先经 Oracle 中转(见 ensureOnNode),Oracle 不可达回退直连。
      // 1a) AWG(存量节点；纯 sing-box awg_enabled=false 跳过；singbox_only 新客户端也跳过,免等 ~8s)。
      if (srv.awg_enabled !== false && !body.singbox_only) {
        const r = await ensureOnNode(srv, '/peers/ensure',
          { public_key: crypto.publicKey, vpn_ip: ipNoMask, peer_name: `ms-${dev.id}` })
        if (!r.ok) {
          results.push({ device_id: dev.id, server_id: srv.id, ok: false, detail: `awg ${r.detail}` })
          return
        }
      }

      // 1b) sing-box：按用户发 UUID/hy2 密码(sb_enabled 节点)
      if (srv.sb_enabled) {
        const r = await ensureOnNode(srv, '/singbox/user/ensure',
          { name: `ms-${dev.id}`, uuid: crypto.sbUuid, hy2_password: crypto.hy2Password })
        if (!r.ok) {
          results.push({ device_id: dev.id, server_id: srv.id, ok: false, detail: `sb ${r.detail}` })
          return
        }
      }

      // 2) 台账（ratelimit / GC 用）：幂等 upsert（不受并发插入竞态影响）
      await (admin.from('vpn_device_peers') as any).upsert({
        device_id:         dev.id,
        server_id:         srv.id,
        user_id:           user.id,
        peer_name:         `ms-${dev.id}`,
        public_key:        crypto.publicKey,
        private_key_enc:   crypto.privateKeyEnc,
        preshared_key_enc: '',
        vpn_ip:            crypto.vpnIp,
        is_active:         true,
        provisioned:       true,
        last_seen_at:      new Date().toISOString(),
      }, {
        onConflict: 'device_id,server_id',
      })
      results.push({ device_id: dev.id, server_id: srv.id, ok: true })
    }))
  }

  const okCount = results.filter(r => r.ok).length
  return NextResponse.json({ ensured: okCount, total: results.length, results })
}
