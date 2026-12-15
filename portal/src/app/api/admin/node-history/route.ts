import { createAdminClient, getUser } from '@/lib/supabase/server'
import { NextResponse } from 'next/server'

export const dynamic = 'force-dynamic'
export const runtime  = 'nodejs'

// GET /api/admin/node-history?node=JP01&hours=168&bucket=900[&include=all|scanner|none]
// 按需代理 Oracle ms-monitor 的 /history（时序全在 Oracle 本地库 + 扫描按需查 Supabase）。
// MONITOR_READ_TOKEN 留在服务端，不下发浏览器。仅 role='admin' 可访问；只有管理员打开页面时才触发。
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

  const sp = new URL(req.url).searchParams
  const node = (sp.get('node') || '').trim()
  if (!node) return NextResponse.json({ error: 'node required' }, { status: 400 })
  const hours  = String(Math.min(Math.max(parseInt(sp.get('hours') || '168') || 168, 1), 336))
  const bucket = String(Math.min(Math.max(parseInt(sp.get('bucket') || '900') || 900, 60), 86400))
  const include = ['all', 'scanner', 'none'].includes(sp.get('include') || '') ? sp.get('include')! : 'all'

  const qs = new URLSearchParams({ node, hours, bucket, include }).toString()
  try {
    const r = await fetch(`${base.replace(/\/$/, '')}/history?${qs}`, {
      headers: { Authorization: `Bearer ${token}` }, cache: 'no-store',
    })
    if (!r.ok) return NextResponse.json({ error: `monitor /history ${r.status}` }, { status: 502 })
    return NextResponse.json(await r.json())
  } catch (e: any) {
    return NextResponse.json({ error: String(e?.message || e) }, { status: 502 })
  }
}
