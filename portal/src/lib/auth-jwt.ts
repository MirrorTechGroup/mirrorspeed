import { createClient } from '@supabase/supabase-js'
import { createHmac, timingSafeEqual } from 'node:crypto'
import type { NextRequest } from 'next/server'

// 移动端鉴权:优先「本地验 JWT」(零 Auth 请求);任何失败都回退 supabase.auth.getUser。
//
// 动机:configs/ensure-peer/device/referral 这些热路径原先每次都调 getUser(token),
// 会打到 Supabase Auth 服务并在库里查 sessions/users/identities/mfa 等多条 → Log Ingestion 爆表。
// Supabase 的 access_token 是 HS256(旧版共享密钥)签名的 JWT,本地用 SUPABASE_JWT_SECRET
// 验签即可拿到 sub(user id),无需任何网络/DB 请求。
//
// 安全:fail-open 仅针对「基础设施不可用」(没配密钥、非对称签名项目),验签本身 fail-closed
// (签名不符 / 过期一律不放行),所以绝不会误放行伪造 token;最坏情况就是退回原来的 getUser 行为。
// 代价:本地验签不查吊销,登出/封禁的 token 在过期前(通常 ≤1h)仍可用 —— 对拉配置接口可接受。

// 冷启动时打一行,便于确认本地验签是否已激活(配好 SUPABASE_JWT_SECRET 后此 warn 消失)。
if (!process.env.SUPABASE_JWT_SECRET) {
  console.warn('[auth-jwt] SUPABASE_JWT_SECRET 未配置 → 热路径回退 supabase.auth.getUser(每次请求打 Supabase Auth)。配置后可零 Auth 请求。')
} else {
  console.log('[auth-jwt] 本地 JWT 验签已激活(HS256),热路径不再调用 supabase.auth.getUser。')
}

function b64urlToBuf(s: string): Buffer {
  const t = s.replace(/-/g, '+').replace(/_/g, '/')
  const pad = t.length % 4 ? 4 - (t.length % 4) : 0
  return Buffer.from(t + '='.repeat(pad), 'base64')
}

function verifyLocal(token: string): { id: string } | null {
  const secret = process.env.SUPABASE_JWT_SECRET
  if (!secret) return null                         // 未配密钥 → 回退 getUser
  const parts = token.split('.')
  if (parts.length !== 3) return null
  let header: { alg?: string }
  try { header = JSON.parse(b64urlToBuf(parts[0]).toString('utf8')) } catch { return null }
  if (header.alg !== 'HS256') return null          // 非对称签名项目 → 回退 getUser
  const expected = createHmac('sha256', secret).update(`${parts[0]}.${parts[1]}`).digest()
  const given = b64urlToBuf(parts[2])
  if (expected.length !== given.length || !timingSafeEqual(expected, given)) return null
  let payload: { sub?: string; exp?: number }
  try { payload = JSON.parse(b64urlToBuf(parts[1]).toString('utf8')) } catch { return null }
  if (!payload.sub) return null
  if (payload.exp && Math.floor(Date.now() / 1000) >= payload.exp) return null  // 过期不放行
  return { id: String(payload.sub) }
}

function tokenFrom(req: NextRequest): string | null {
  const auth = req.headers.get('authorization') ?? ''
  return auth.startsWith('Bearer ') ? auth.slice(7) : null
}

/** 返回 { id } 或 null。热路径仅需 user.id。 */
export async function getAuthUser(req: NextRequest): Promise<{ id: string } | null> {
  const token = tokenFrom(req)
  if (!token) return null

  const local = verifyLocal(token)
  if (local) return local

  // 回退:原有 getUser 行为(密钥未配 / 非对称签名 / 本地验签不过时)
  const supabase = createClient(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!,
    { global: { headers: { Authorization: `Bearer ${token}` } },
      auth: { autoRefreshToken: false, persistSession: false } },
  )
  const { data: { user } } = await supabase.auth.getUser(token)
  return user ? { id: user.id } : null
}
