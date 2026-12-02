import { createAdminClient, createServerSupabaseClient } from '@/lib/supabase/server'
import { createClient } from '@supabase/supabase-js'
import { stripe } from '@/lib/stripe'
import { NextRequest, NextResponse } from 'next/server'
import type { Database } from '@/types/database.types'

// DELETE /api/account — 永久删除当前用户的账号（Apple Guideline 5.1.1(v) 要求 App 内可删）
//
// 两种鉴权都支持：移动端 Bearer(Supabase JWT)，网页端 cookie 会话。
//
// 顺序很重要：**先摘节点上的凭证，再删库**。反过来的话 vpn_devices 一级联删除，
// 就再也查不到该用哪个 public_key / name 去节点上摘，节点上会永久残留可用凭证
// —— 账号没了但别人仍能用那套 UUID/密码连 VPN。
//
// 节点侧失败不阻塞删除（用 allSettled）：节点可能临时宕机，而用户的删除请求不能卡住。
// 残留的孤儿 peer 由 cron/gc-peers 兜底清理。

async function resolveUser(req: NextRequest) {
  const auth  = req.headers.get('authorization') ?? ''
  const token = auth.startsWith('Bearer ') ? auth.slice(7) : null
  if (token) {
    const sb = createClient<Database>(
      process.env.NEXT_PUBLIC_SUPABASE_URL!,
      process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!,
      { auth: { autoRefreshToken: false, persistSession: false } },
    )
    const { data: { user } } = await sb.auth.getUser(token)
    return user
  }
  const sb = await createServerSupabaseClient()
  const { data: { user } } = await sb.auth.getUser()
  return user
}

export async function DELETE(req: NextRequest) {
  const user = await resolveUser(req)
  if (!user) return NextResponse.json({ error: 'Unauthorized' }, { status: 401 })

  const admin = createAdminClient()
  const uid   = user.id

  // ── 1) 取回「摘凭证」需要的全部信息（必须在删库之前）──────────────
  const { data: devicesRaw } = await (admin.from('vpn_devices') as any)
    .select('id, public_key')
    .eq('user_id', uid)
  const devices = (devicesRaw ?? []) as Array<{ id: string; public_key: string | null }>

  // sb_enabled / awg_enabled 不在 generated types 里（database.types.ts 未重新生成），
  // 与 mobile/ensure-peer 一致用 as any + 手写结果类型。
  const { data: serversRaw } = await (admin.from('vpn_servers') as any)
    .select('id, api_url, api_secret, awg_enabled, sb_enabled')
    .eq('is_active', true)
  const servers = (serversRaw ?? []) as Array<{
    id: string; api_url: string; api_secret: string | null
    awg_enabled: boolean | null; sb_enabled: boolean | null
  }>

  const { data: legacyPeersRaw } = await (admin.from('vpn_device_peers') as any)
    .select('peer_name, server:vpn_servers(api_url, api_secret)')
    .eq('user_id', uid)
  const legacyPeers = (legacyPeersRaw ?? []) as Array<{
    peer_name: string | null
    server: { api_url: string; api_secret: string | null } | null
  }>

  // ── 2) 节点侧：摘 AWG peer + sing-box 用户 ────────────────────────
  const nodeTasks: Promise<unknown>[] = []

  for (const srv of servers) {
    if (!srv.api_url || !srv.api_secret) continue
    const headers = { 'Content-Type': 'application/json', 'X-API-Secret': srv.api_secret }

    for (const dev of devices) {
      // AWG：按公钥移除（ensure-peer 建的那条）
      if (srv.awg_enabled !== false && dev.public_key) {
        nodeTasks.push(fetch(`${srv.api_url}/peers/remove`, {
          method: 'POST', headers,
          body: JSON.stringify({ public_key: dev.public_key }),
          signal: AbortSignal.timeout(8000),
        }))
      }
      // sing-box：按用户名移除（与 ensure 时同名 ms-<deviceId>）
      if (srv.sb_enabled) {
        nodeTasks.push(fetch(`${srv.api_url}/singbox/user/remove`, {
          method: 'POST', headers,
          body: JSON.stringify({ name: `ms-${dev.id}` }),
          signal: AbortSignal.timeout(8000),
        }))
      }
    }
  }

  // 历史台账里按 peer_name 建的 peer（老版本 /api/devices 路径）
  for (const p of legacyPeers) {
    const apiUrl = p.server?.api_url
    const secret = p.server?.api_secret
    if (!apiUrl || !secret || !p.peer_name) continue
    nodeTasks.push(fetch(`${apiUrl}/peers/${encodeURIComponent(p.peer_name)}`, {
      method: 'DELETE', headers: { 'X-API-Secret': secret },
      signal: AbortSignal.timeout(8000),
    }))
  }

  const nodeResults = await Promise.allSettled(nodeTasks)
  const nodeFailed  = nodeResults.filter(r => r.status === 'rejected').length

  // ── 3) 释放内网 IP 回池（ip_pool.device_id 置空，供后续设备复用）──
  await Promise.allSettled(
    devices.map(d => (admin as any).rpc('release_device_ip', { p_device_id: d.id })),
  )

  // ── 4) Stripe：取消所有订阅，避免账号删了还在扣费 ────────────────
  const { data: subs } = await admin
    .from('subscriptions')
    .select('stripe_subscription_id')
    .eq('user_id', uid)
    .not('stripe_subscription_id', 'is', null)

  const stripeResults = await Promise.allSettled(
    (subs ?? [])
      .map(s => s.stripe_subscription_id!)
      .map(id => stripe.subscriptions.cancel(id)),
  )
  const stripeFailed = stripeResults.filter(r => r.status === 'rejected').length
  if (stripeFailed) {
    // 订阅取消不了就不能删账号：否则用户被持续扣费且再也无法登录自助取消。
    console.error('[account DELETE] stripe cancel failed', stripeResults)
    return NextResponse.json(
      { error: 'subscription_cancel_failed',
        message: '订阅取消失败，账号未删除。请联系客服处理后重试。' },
      { status: 502 },
    )
  }

  // Apple IAP 的自动续订只能由用户在「设置 → 订阅」里取消，我们无法代为取消。
  // 这里不阻塞删除，仅在响应里提示客户端告知用户（见 apple_subscription_notice）。
  const { data: appleSub } = await admin
    .from('subscriptions')
    .select('id')
    .eq('user_id', uid)
    .eq('status', 'active')
    .is('stripe_subscription_id', null)
    .maybeSingle()

  // ── 5) 审计（user_id 会在下一步被 SET NULL，仅留事实）─────────────
  await admin.from('audit_log').insert({
    user_id: uid,
    action:  'account_deleted',
    detail:  { devices: devices.length, node_calls_failed: nodeFailed },
  })

  // ── 6) 删 auth 用户 → profiles 级联 → 订阅/设备/台账全清 ──────────
  const { error: delErr } = await admin.auth.admin.deleteUser(uid)
  if (delErr) {
    console.error('[account DELETE] deleteUser failed', delErr)
    return NextResponse.json(
      { error: 'delete_failed', message: delErr.message },
      { status: 500 },
    )
  }

  return NextResponse.json({
    success: true,
    node_calls_failed: nodeFailed,
    apple_subscription_notice: !!appleSub,
  })
}
