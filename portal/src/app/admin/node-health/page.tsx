'use client'

import { useEffect, useState } from 'react'

interface Check {
  region: string; protocol: string; alive: boolean
  latency_ms: number | null; loss_pct: number | null
  down_mbps: number | null; up_mbps: number | null
  exit_ip: string | null; checked_at: string
}
interface State { region: string; consecutive_fail?: number; last_ok_at?: string | null; last_fail_at?: string | null }
interface ServerHealth {
  server_id: string; name: string; flag: string; is_active: boolean
  checks: Check[]; state: State[]
}

export default function NodeHealthPage() {
  const [servers, setServers] = useState<ServerHealth[]>([])
  const [err, setErr] = useState('')
  const [fetchedAt, setFetchedAt] = useState('')
  const [loading, setLoading] = useState(true)

  async function load() {
    try {
      const r = await fetch('/api/admin/node-health', { cache: 'no-store' })
      if (!r.ok) { setErr(r.status === 403 ? '需要管理员权限' : `加载失败 (${r.status})`); setLoading(false); return }
      const j = await r.json()
      setServers(j.servers ?? []); setFetchedAt(j.fetched_at ?? ''); setErr('')
    } catch (e: any) { setErr(String(e?.message ?? e)) }
    setLoading(false)
  }
  useEffect(() => { load(); const t = setInterval(load, 60000); return () => clearInterval(t) }, [])

  const fmt = (n: number | null | undefined, suffix = '') => (n == null ? '—' : `${n}${suffix}`)
  const ago = (iso?: string | null) => {
    if (!iso) return '—'
    const s = Math.floor((Date.now() - new Date(iso).getTime()) / 1000)
    if (s < 60) return `${s}s前`; if (s < 3600) return `${Math.floor(s / 60)}m前`
    if (s < 86400) return `${Math.floor(s / 3600)}h前`; return `${Math.floor(s / 86400)}d前`
  }

  return (
    <div style={{ padding: 24, fontFamily: 'system-ui, sans-serif', maxWidth: 1100, margin: '0 auto' }}>
      <h1 style={{ fontSize: 22, fontWeight: 700 }}>优质节点健康监控</h1>
      <p style={{ color: '#666', fontSize: 13 }}>
        境内验证机每 30min 对各节点测 reality + hy2。{fetchedAt && `数据更新于 ${ago(fetchedAt)}`}（本页每 60s 刷新）
      </p>
      {err && <p style={{ color: '#c00' }}>{err}</p>}
      {loading ? <p>加载中…</p> : (
        <table style={{ width: '100%', borderCollapse: 'collapse', fontSize: 13, marginTop: 12 }}>
          <thead>
            <tr style={{ textAlign: 'left', borderBottom: '2px solid #ddd' }}>
              <th style={{ padding: 8 }}>节点</th>
              <th style={{ padding: 8 }}>协议/地域</th>
              <th style={{ padding: 8 }}>状态</th>
              <th style={{ padding: 8 }}>延迟</th>
              <th style={{ padding: 8 }}>丢包</th>
              <th style={{ padding: 8 }}>下行</th>
              <th style={{ padding: 8 }}>出口IP</th>
              <th style={{ padding: 8 }}>连续失败</th>
              <th style={{ padding: 8 }}>更新</th>
            </tr>
          </thead>
          <tbody>
            {servers.map(srv => {
              const rows = srv.checks.length ? srv.checks : [null]
              return rows.map((c, i) => {
                const st = c ? srv.state.find(s => s.region === c.region) : undefined
                return (
                  <tr key={`${srv.server_id}-${i}`} style={{ borderBottom: '1px solid #eee' }}>
                    {i === 0 && (
                      <td style={{ padding: 8, fontWeight: 600 }} rowSpan={rows.length}>
                        {srv.flag} {srv.name}{!srv.is_active && ' (停用)'}
                      </td>
                    )}
                    <td style={{ padding: 8 }}>{c ? `${c.protocol} / ${c.region}` : '—'}</td>
                    <td style={{ padding: 8, color: c?.alive ? '#0a0' : '#c00', fontWeight: 600 }}>
                      {c ? (c.alive ? '● 通' : '✕ 不通') : '无数据'}
                    </td>
                    <td style={{ padding: 8 }}>{fmt(c?.latency_ms ?? null, 'ms')}</td>
                    <td style={{ padding: 8 }}>{fmt(c?.loss_pct ?? null, '%')}</td>
                    <td style={{ padding: 8 }}>{fmt(c?.down_mbps ?? null, 'Mbps')}</td>
                    <td style={{ padding: 8, fontFamily: 'monospace', fontSize: 12 }}>{c?.exit_ip ?? '—'}</td>
                    <td style={{ padding: 8, color: (st?.consecutive_fail ?? 0) >= 2 ? '#c00' : '#333' }}>{st?.consecutive_fail ?? 0}</td>
                    <td style={{ padding: 8, color: '#888' }}>{ago(c?.checked_at)}</td>
                  </tr>
                )
              })
            })}
          </tbody>
        </table>
      )}
    </div>
  )
}
