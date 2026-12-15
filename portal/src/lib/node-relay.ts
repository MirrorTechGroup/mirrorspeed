// 节点 :8443 管理调用统一走这里:优先【经 Oracle 中转】(固定出口 IP → 便于把节点 :8443
// 收口到只放 Oracle,消除公网共享密钥面,见 project_us02_secret_leak / #4),Oracle 不可达
// 时回退直连节点(过渡期不中断)。零新密钥:复用 Vercel 本就有的 MONITOR_URL + MONITOR_READ_TOKEN。
const RELAY_BASE  = process.env.MONITOR_URL || ''        // 如 https://cms.mirrorspeed.com
const RELAY_TOKEN = process.env.MONITOR_READ_TOKEN || ''

export type NodeSrv = { id: string; api_url: string | null; api_secret: string | null }
export type RelayResult = { ok: boolean; status: number; body: string; detail?: string }

export function relayConfigured(): boolean { return !!(RELAY_BASE && RELAY_TOKEN) }

export async function relayToNode(
  srv: NodeSrv,
  method: 'GET' | 'POST' | 'DELETE',
  path: string,
  payload?: Record<string, unknown>,
  timeoutMs = 12000,
): Promise<RelayResult> {
  // 1) 经 Oracle 中转
  if (RELAY_BASE && RELAY_TOKEN && srv.id) {
    try {
      const r = await fetch(`${RELAY_BASE.replace(/\/$/, '')}/node/relay`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${RELAY_TOKEN}` },
        body: JSON.stringify({ server_id: srv.id, method, path, payload: payload ?? {} }),
        signal: AbortSignal.timeout(timeoutMs),
      })
      const j: any = await r.json().catch(() => ({}))
      if (r.ok && j?.ok) {
        return { ok: true, status: j.node_status ?? 200, body: typeof j.body === 'string' ? j.body : '' }
      }
      // Oracle 可达但节点报错 → 如实返回(不回退直连,直连同样会失败)
      return { ok: false, status: j?.node_status ?? r.status, body: typeof j?.body === 'string' ? j.body : '', detail: `relay ${r.status}` }
    } catch { /* Oracle 不可达 → 回退直连 */ }
  }
  // 2) 回退:直连节点
  if (!srv.api_url || !srv.api_secret) return { ok: false, status: 0, body: '', detail: 'no api' }
  try {
    const headers: Record<string, string> = { 'X-API-Secret': srv.api_secret }
    let body: string | undefined
    if (method !== 'GET' && method !== 'DELETE') { headers['Content-Type'] = 'application/json'; body = JSON.stringify(payload ?? {}) }
    const r = await fetch(`${srv.api_url}${path}`, { method, headers, body, signal: AbortSignal.timeout(Math.min(timeoutMs, 8000)) })
    const txt = await r.text().catch(() => '')
    return { ok: r.ok, status: r.status, body: txt, detail: r.ok ? undefined : `direct ${r.status}` }
  } catch (e: any) {
    return { ok: false, status: 0, body: '', detail: `direct ${String(e?.message ?? e)}` }
  }
}
