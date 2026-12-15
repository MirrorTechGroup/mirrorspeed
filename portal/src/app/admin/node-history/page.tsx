'use client'

import { useCallback, useEffect, useState } from 'react'
import {
  CartesianGrid, Legend, Line, LineChart, ResponsiveContainer, Tooltip, XAxis, YAxis,
} from 'recharts'

// 每节点近 N 天分时指标。数据按需从 Oracle ms-monitor /history 拉（资源/在线本地库 + 扫描按需查 Supabase）。
// 打开本页/切换节点时才请求一次，不轮询，省 Vercel/Supabase。

interface ResPoint {
  t: number; cpu: number | null; mem: number | null; disk: number | null; load1: number | null
  rx: number | null; tx: number | null; conns: number | null; users: number | null
  ips: number | null; paid: number | null; free: number | null; up: number | null
}
interface ScanPoint { t: number; latency_ms: number | null; loss_pct: number | null; alive: number | null }

const RANGES = [
  { label: '24 小时', hours: 24, bucket: 900 },
  { label: '3 天', hours: 72, bucket: 1800 },
  { label: '7 天', hours: 168, bucket: 3600 },
  { label: '14 天', hours: 336, bucket: 7200 },
]

export default function NodeHistoryPage() {
  const [nodes, setNodes] = useState<string[]>([])
  const [node, setNode] = useState('')
  const [rangeIdx, setRangeIdx] = useState(2) // 默认 7 天
  const [res, setRes] = useState<ResPoint[]>([])
  const [scan, setScan] = useState<ScanPoint[]>([])
  const [err, setErr] = useState('')
  const [loading, setLoading] = useState(false)

  // 节点清单：取 Oracle 快照里的节点名
  useEffect(() => {
    (async () => {
      try {
        const r = await fetch('/api/admin/monitor', { cache: 'no-store' })
        if (!r.ok) { setErr(r.status === 403 ? '需要管理员权限' : `节点列表加载失败 (${r.status})`); return }
        const j = await r.json()
        const names: string[] = (j?.snapshot?.nodes ?? []).map((n: any) => n.name).filter(Boolean).sort()
        setNodes(names)
        if (names.length && !node) setNode(names[0])
      } catch (e: any) { setErr(String(e?.message ?? e)) }
    })()
  }, []) // eslint-disable-line react-hooks/exhaustive-deps

  const load = useCallback(async () => {
    if (!node) return
    setLoading(true); setErr('')
    const { hours, bucket } = RANGES[rangeIdx]
    try {
      const r = await fetch(`/api/admin/node-history?node=${encodeURIComponent(node)}&hours=${hours}&bucket=${bucket}`, { cache: 'no-store' })
      const j = await r.json()
      if (!r.ok) { setErr(j?.error || `加载失败 (${r.status})`); setRes([]); setScan([]) }
      else { setRes(j.resource ?? []); setScan(j.scanner ?? []) }
    } catch (e: any) { setErr(String(e?.message ?? e)) }
    setLoading(false)
  }, [node, rangeIdx])

  useEffect(() => { load() }, [load])

  const fmtT = (t: number) => {
    const d = new Date(t * 1000)
    return `${d.getMonth() + 1}/${d.getDate()} ${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`
  }
  const hasScan = scan.some(p => p.latency_ms != null || p.loss_pct != null || p.alive != null)

  const Chart = ({ title, data, lines, unit }: {
    title: string; data: any[]; unit?: string
    lines: { key: string; name: string; color: string }[]
  }) => (
    <div style={{ marginTop: 20 }}>
      <h3 style={{ fontSize: 14, fontWeight: 600, margin: '0 0 6px' }}>{title}{unit ? ` (${unit})` : ''}</h3>
      <div style={{ width: '100%', height: 220 }}>
        <ResponsiveContainer>
          <LineChart data={data} margin={{ top: 4, right: 16, bottom: 4, left: -8 }}>
            <CartesianGrid strokeDasharray="3 3" stroke="#eee" />
            <XAxis dataKey="t" tickFormatter={fmtT} tick={{ fontSize: 11 }} minTickGap={40} />
            <YAxis tick={{ fontSize: 11 }} />
            <Tooltip labelFormatter={(t) => fmtT(Number(t))} />
            <Legend wrapperStyle={{ fontSize: 12 }} />
            {lines.map(l => (
              <Line key={l.key} type="monotone" dataKey={l.key} name={l.name} stroke={l.color}
                    dot={false} strokeWidth={1.6} connectNulls isAnimationActive={false} />
            ))}
          </LineChart>
        </ResponsiveContainer>
      </div>
    </div>
  )

  return (
    <div style={{ padding: 24, fontFamily: 'system-ui, sans-serif', maxWidth: 1100, margin: '0 auto' }}>
      <h1 style={{ fontSize: 22, fontWeight: 700 }}>节点分时指标（近 7/14 天）</h1>
      <p style={{ color: '#666', fontSize: 13 }}>
        数据按需从 Oracle 控制机本地时序库读取（扫描延迟/丢包按需查 Supabase）；打开或切换时才请求一次，不轮询。
      </p>

      <div style={{ display: 'flex', gap: 16, flexWrap: 'wrap', alignItems: 'center', marginTop: 12 }}>
        <label style={{ fontSize: 13 }}>
          节点：{' '}
          <select value={node} onChange={e => setNode(e.target.value)} style={{ padding: '4px 8px', fontSize: 13 }}>
            {nodes.length === 0 && <option value="">（加载中…）</option>}
            {nodes.map(n => <option key={n} value={n}>{n}</option>)}
          </select>
        </label>
        <div style={{ display: 'flex', gap: 6 }}>
          {RANGES.map((r, i) => (
            <button key={r.label} onClick={() => setRangeIdx(i)}
              style={{
                padding: '4px 10px', fontSize: 13, cursor: 'pointer', borderRadius: 6,
                border: '1px solid ' + (i === rangeIdx ? '#2563eb' : '#ccc'),
                background: i === rangeIdx ? '#2563eb' : '#fff', color: i === rangeIdx ? '#fff' : '#333',
              }}>{r.label}</button>
          ))}
        </div>
        <button onClick={load} style={{ padding: '4px 10px', fontSize: 13, cursor: 'pointer', borderRadius: 6, border: '1px solid #ccc', background: '#fff' }}>
          刷新
        </button>
        {loading && <span style={{ fontSize: 13, color: '#888' }}>加载中…</span>}
      </div>

      {err && <p style={{ color: '#c00', marginTop: 12 }}>{err}</p>}

      {!err && res.length === 0 && !loading && (
        <p style={{ color: '#888', marginTop: 16 }}>暂无数据（Oracle 的时序库刚建、或该节点还没攒够样本，稍后再看）。</p>
      )}

      {res.length > 0 && (
        <>
          <Chart title="资源占用" unit="%" data={res} lines={[
            { key: 'cpu', name: 'CPU', color: '#ef4444' },
            { key: 'mem', name: '内存', color: '#3b82f6' },
            { key: 'disk', name: '磁盘', color: '#a855f7' },
          ]} />
          <Chart title="带宽" unit="Mbps" data={res} lines={[
            { key: 'rx', name: '下行', color: '#10b981' },
            { key: 'tx', name: '上行', color: '#f59e0b' },
          ]} />
          <Chart title="在线" data={res} lines={[
            { key: 'conns', name: '连接数', color: '#6366f1' },
            { key: 'users', name: '在线用户', color: '#0ea5e9' },
            { key: 'paid', name: '付费IP', color: '#16a34a' },
            { key: 'free', name: '免费IP', color: '#9ca3af' },
          ]} />
          {hasScan && (
            <>
              <Chart title="境内扫描延迟" unit="ms" data={scan} lines={[
                { key: 'latency_ms', name: '延迟', color: '#e11d48' },
              ]} />
              <Chart title="境内丢包 / 可用率" data={scan} lines={[
                { key: 'loss_pct', name: '丢包%', color: '#f97316' },
                { key: 'alive', name: '可用率(0-1)', color: '#22c55e' },
              ]} />
            </>
          )}
        </>
      )}
    </div>
  )
}
