import { createAdminClient } from '@/lib/supabase/server'
import { getAuthUser } from '@/lib/auth-jwt'
import { generateWgConf } from '@/lib/wireguard'
import { ensureDeviceCrypto } from '@/lib/device-crypto'
import { lookup as dnsLookup } from 'node:dns/promises'
import { NextRequest, NextResponse } from 'next/server'

// 券商等「必须显示境外」的域名：客户端据此强制走代理(压过智能分流 airlane-cn 的 CN ip_cidr)，
// 否则老虎/富途这类中资券商连到中国 IP 会被判直连 → 暴露国内 IP → 被判「国内网络」禁止下单。
// 线上增删：改 app_config.key='force_proxy_domains'(逗号分隔的域名)即可，无需发版；
// 缺省时用下面这份内置默认(需与客户端 ApiService.defaultForceProxyDomains 保持一致)。
const DEFAULT_FORCE_PROXY_DOMAINS = [
  'tigerfintech.com', 'itigerup.net', 'itiger.com', 'laohu8.com',
  'tigersecurities.com', 'tigerbrokers.com', 'tigertrade.com',
  'futunn.com', 'futu5.com', 'moomoo.com', 'futuhk.com',
]

// 免费节点订阅源（主机 + /cn//noncn/ 路径）。线上改 app_config.key='free_sub'
// (一段 JSON，可只覆盖部分字段)即可换 URL/路径，无需发版；缺省用下面这份内置默认
// (需与客户端 FreeNodeService 的内置默认保持一致)。字段：
//   hosts        依次尝试的主机(含协议与端口)，首个可达者生效
//   cn_prefix    境内路径前缀 / noncn_prefix 境外路径前缀
//   top_file     精选清单文件名 / all_file 整份订阅文件名
// 注意：若换成新的 http 主机，其域名需已在客户端 Android network_security_config
// 的明文白名单内(apex mirrorspeed.com 已含子域)，或改用 https。
const DEFAULT_FREE_SUB = {
  // 裸 IP 优先：域名被 ICP 备案拦截(带域名访问 403/302)，裸 IP 直连正常。
  // 域名保留末位待备案通过后自动可用。换 IP 改本配置(或 app_config.free_sub)即可。
  // 新源（主）：https://sub.aioath.fans:8443，境内外分区路径一致；旧裸 IP 源保留作后备。
  hosts:        ['https://sub.aioath.fans:8443', 'http://8.133.208.44:10611', 'http://106.52.220.196:10611', 'http://freenodes.mirrorspeed.com:10611'],
  cn_prefix:    'cn',
  noncn_prefix: 'noncn',
  top_file:     'clash_top50_geo.yaml',
  all_file:     'subscribe.txt',
}

// 按需建 peer 模型（见 docs/on-demand-provisioning.md）：
//   - 每个设备有一对**全局密钥** + 一个**全局唯一 IP**（跨服务器复用）。
//   - configs 不再在每台服务器预建 peer；只用设备密钥**生成各节点的 WG 配置**返回。
//   - 服务器侧的 peer 由客户端连接前调 /api/mobile/ensure-peer 按需添加。

interface ServerRow {
  id:           string
  name:         string | null   // DB 内部代号(DK01/US01…大写)，用于加速灰度名单匹配
  display_name: string
  flag_emoji:   string | null
  location:     string | null
  endpoint:     string
  port:         number
  public_key:   string
  port_secret:  string | null
  api_url:      string
  awg_jc:       number
  awg_jmin:     number
  awg_jmax:     number
  awg_s1:       number
  awg_s2:       number
  awg_h1:       number
  awg_h2:       number
  awg_h3:       number
  awg_h4:       number
  cf_relay_url: string | null
  active_peers: number | null
  max_peers:    number | null
  load_percent: number | null
  status:       string | null
  // sing-box 迁移(见 docs/singbox-migration.md)
  sb_enabled:   boolean | null
  awg_enabled:  boolean | null
  reality_pbk:  string | null
  reality_sid:  string | null
  reality_sni:  string | null
  reality_port: number | null
  hy2_port:     number | null
  hy2_obfs:     string | null
  hy2_hop_min:  number | null
  hy2_hop_max:  number | null
  ws_path:      string | null
  cf_host:      string | null
  lifecycle_state: string | null   // enrolling/active/draining/retired（见 docs/architecture-control-data-plane.md §4）
}

// 某地区连续失败 ≥ 此轮数 → 对【该地区】隐藏该节点（比告警阈值稍保守，避免抖动误杀）。
const REGION_DOWN_THRESHOLD = 3

// GET /api/mobile/configs?device_id=<optional>
export async function GET(req: NextRequest) {
  const user = await getAuthUser(req)
  if (!user) return NextResponse.json({ error: 'Unauthorized' }, { status: 401 })

  const admin    = createAdminClient()
  const deviceId = req.nextUrl.searchParams.get('device_id')

  // ── 订阅状态（付费订阅 OR 邀请奖励期内均视为付费）────────
  const [{ data: sub }, { data: profile }] = await Promise.all([
    admin.from('subscriptions').select('status').eq('user_id', user.id).eq('status', 'active').maybeSingle(),
    admin.from('profiles').select('referral_bonus_expires_at').eq('id', user.id).single(),
  ])
  const hasActiveBonus = (profile as any)?.referral_bonus_expires_at
    ? new Date((profile as any).referral_bonus_expires_at) > new Date()
    : false
  const isPaidUser = !!sub || hasActiveBonus

  // ── 券商强制代理域名（线上可改：app_config.force_proxy_domains，缺省用内置默认）──
  let forceProxyDomains = DEFAULT_FORCE_PROXY_DOMAINS
  {
    const { data: fpRow } = await admin
      .from('app_config' as any).select('value').eq('key', 'force_proxy_domains').maybeSingle()
    const raw = (fpRow as any)?.value as string | undefined
    if (raw && raw.trim()) {
      const parsed = raw.split(',').map((s: string) => s.trim()).filter(Boolean)
      if (parsed.length) forceProxyDomains = parsed
    }
  }

  // ── 免费节点订阅源（线上可改：app_config.free_sub = JSON；缺省内置默认）──
  let freeSub: Record<string, unknown> = DEFAULT_FREE_SUB
  {
    const { data: fsRow } = await admin
      .from('app_config' as any).select('value').eq('key', 'free_sub').maybeSingle()
    const raw = (fsRow as any)?.value as string | undefined
    if (raw && raw.trim()) {
      try {
        const j = JSON.parse(raw)
        if (j && typeof j === 'object') freeSub = { ...DEFAULT_FREE_SUB, ...j }
      } catch { /* 坏 JSON → 用内置默认 */ }
    }
  }

  // ── 免费额度（付费用户不限制）────────────────────────────
  let dailyQuotaBytes:   number | null = null
  let dailyQuotaSeconds: number | null = null
  if (!isPaidUser) {
    const { data: cfgRows } = await admin
      .from('app_config' as any).select('key, value')
      .in('key', ['free_daily_bytes', 'free_daily_seconds'])
    const m = new Map((cfgRows ?? []).map((r: any) => [r.key, r.value]))
    dailyQuotaBytes   = m.has('free_daily_bytes')   ? parseInt(m.get('free_daily_bytes'), 10)   : 524288000
    dailyQuotaSeconds = m.has('free_daily_seconds') ? parseInt(m.get('free_daily_seconds'), 10) : 3600
  }

  // ── 设备列表 ──────────────────────────────────────────────
  const devQuery = admin.from('vpn_devices').select('id, device_label').eq('user_id', user.id).eq('is_active', true)
  if (deviceId) devQuery.eq('id', deviceId)
  const { data: devicesRaw } = await devQuery
  const devices = (devicesRaw ?? []) as Array<{ id: string; device_label: string }>
  if (!devices.length) {
    return NextResponse.json({ devices: [], force_proxy_domains: forceProxyDomains, free_sub: freeSub, is_paid: isPaidUser, _debug: 'no_devices' })
  }

  // ── 各设备今日用量 / 挂起状态（用于客户端配额提示）──────────
  // 免费用户超过当日额度后，sync-servers 会把 peer 挂起（AllowedIPs=0.0.0.0/32）。
  // 这里聚合每个设备的今日用量与是否被挂起，供客户端展示「今日流量已达上限」提示。
  const today = new Date().toISOString().slice(0, 10)
  const usageByDevice = new Map<string, { bytes: number; suspended: boolean }>()
  if (!isPaidUser) {
    const { data: peerRows } = await (admin.from('vpn_device_peers') as any)
      .select('device_id, daily_bytes, daily_reset_at, is_suspended')
      .in('device_id', devices.map(d => d.id))
      .eq('is_active', true)
    for (const p of (peerRows ?? []) as any[]) {
      const cur = usageByDevice.get(p.device_id) ?? { bytes: 0, suspended: false }
      cur.bytes += (p.daily_reset_at as string) >= today ? (p.daily_bytes ?? 0) : 0
      if (p.is_suspended) cur.suspended = true
      usageByDevice.set(p.device_id, cur)
    }
  }

  // ── 所有活跃服务器（无需 api_secret：configs 不再 provisioning）──
  const { data: serversRaw } = await (admin.from('vpn_servers') as any)
    .select(`id, name, display_name, flag_emoji, location, endpoint, port, public_key, port_secret, api_url,
             awg_jc, awg_jmin, awg_jmax, awg_s1, awg_s2, awg_h1, awg_h2, awg_h3, awg_h4,
             cf_relay_url, active_peers, max_peers, load_percent, status,
             sb_enabled, awg_enabled, reality_pbk, reality_sid, reality_sni, reality_port,
             hy2_port, hy2_obfs, hy2_hop_min, hy2_hop_max, ws_path, cf_host, lifecycle_state`)
    .eq('is_active', true)
    .order('sort_order') as { data: ServerRow[] | null }
  const allServers = (serversRaw ?? []) as ServerRow[]

  // ── 生命周期 + 分区可达性过滤（见 docs/architecture-control-data-plane.md §4 / §4.1）──
  //   1) lifecycle_state 非 active（draining/retired）→ 对【所有】用户隐藏；
  //   2) 分区可达：该用户所在地区若对某节点连续失败 ≥ 阈值 → 只对【该地区】隐藏
  //      （缺数据不隐藏；过滤后若为空则兜底不隐藏，避免误杀导致全黑）。
  //   纯服务端逻辑，老客户端只是"拿到的节点列表变少"，无需发版。
  let servers = allServers.filter(s => (s.lifecycle_state ?? 'active') === 'active')
  {
    const country = (req.headers.get('x-vercel-ip-country') ?? '').toUpperCase()
    const region  = country === 'CN' ? 'cn' : null   // 目前仅有境内(cn)探测视角
    if (region && servers.length) {
      const { data: hs } = await (admin.from('node_health_state') as any)
        .select('server_id, consecutive_fail').eq('region', region)
      const down = new Set<string>(
        ((hs ?? []) as any[])
          .filter(r => (r.consecutive_fail ?? 0) >= REGION_DOWN_THRESHOLD)
          .map(r => r.server_id as string),
      )
      if (down.size) {
        const filtered = servers.filter(s => !down.has(s.id))
        if (filtered.length) servers = filtered   // 兜底：过滤后为空则不隐藏
      }
    }
  }

  // ── 解析每台 endpoint 公网 IP（AllowedIPs carve-out 防 WG-in-WG 环路）──
  const endpointHosts = Array.from(new Set(servers.map(s => s.endpoint).filter(Boolean)))
  const endpointIp = new Map<string, string>()
  await Promise.all(endpointHosts.map(async host => {
    if (/^\d{1,3}(\.\d{1,3}){3}$/.test(host)) { endpointIp.set(host, host); return }
    try { const { address } = await dnsLookup(host, { family: 4 }); endpointIp.set(host, address) } catch { /* keep */ }
  }))

  // ── 入站加速灰度（mux+brutal / hy2 带宽）───────────────────────────────
  // 仅对 app_config.key='singbox_accel' 名单里的节点(按 vpn_servers.name)下发，按 tier 给带宽。
  // 空/缺/坏 → 不下发(= 现状)。金丝雀: {"servers":["DK01"],"mux":{...},"bw":{"free":{...},"paid":{...}}}。
  // 扩面/调参/回退改这行配置即可，无需发版(同 force_proxy_domains 模式)。客户端入站需已对开 mux。
  let accel: { set: Set<string>; mux: any; bw: { up: number; down: number } | null } | null = null
  try {
    const { data: ac } = await (admin.from('app_config') as any)
      .select('value').eq('key', 'singbox_accel').maybeSingle()
    const raw = (ac as any)?.value
    if (typeof raw === 'string' && raw.trim()) {
      const j = JSON.parse(raw)
      const names: string[] = Array.isArray(j.servers) ? j.servers.map((s: any) => String(s)) : []
      if (names.length) {
        const tierBw = isPaidUser ? j.bw?.paid : j.bw?.free
        accel = {
          set: new Set(names),
          mux: j.mux ?? { protocol: 'h2mux', max_connections: 4, min_streams: 4, padding: false },
          bw: (tierBw && tierBw.up > 0 && tierBw.down > 0) ? { up: tierBw.up, down: tierBw.down } : null,
        }
      }
    }
  } catch { /* 配置缺失/坏 → 不下发 */ }

  // ── 逐设备组装：确保设备密钥/IP，再用它生成各节点配置 ──────
  const result = await Promise.all(devices.map(async dev => {
    const crypto = await ensureDeviceCrypto(admin, dev.id)

    const serverConfigs = (!crypto) ? [] : servers.map(srv => {
      const awgParams = (srv.awg_jc > 0) ? {
        jc: srv.awg_jc, jmin: srv.awg_jmin, jmax: srv.awg_jmax,
        s1: srv.awg_s1, s2: srv.awg_s2,
        h1: srv.awg_h1, h2: srv.awg_h2, h3: srv.awg_h3, h4: srv.awg_h4,
      } : undefined

      let relayHost = srv.endpoint
      try { relayHost = new URL(srv.api_url).hostname } catch { /* keep */ }

      // wg_conf：仅 AWG 节点下发(老客户端用)。纯 sing-box 节点(awg_enabled=false)留空，
      // 避免老客户端拿到连不上的 WG 配置。
      const awgOn = srv.awg_enabled !== false && !!srv.public_key
      const wgConf = awgOn ? generateWgConf({
        clientPrivateKey: crypto.privateKey,
        clientIp:         crypto.vpnIp,
        serverPublicKey:  srv.public_key,
        presharedKey:     '',                       // 设备级密钥不带 PSK
        serverEndpoint:   srv.endpoint,
        serverPort:       srv.port,
        awgParams,
        serverPublicIp:   endpointIp.get(srv.endpoint),
      }) : ''

      // singbox：sb_enabled 节点下发(新客户端优先用)。严格对齐客户端 SingboxPremium.fromJson：
      //   uuid/hy2_password 在顶层；键名 hysteria2/reality/ws；参数名 ports/obfs_password/
      //   public_key/short_id/host。老客户端不认识此字段会忽略，继续用 wg_conf。
      // 该节点是否在加速灰度名单内（按 DB name，如 DK01）。
      const useAccel = !!(accel && srv.name && accel.set.has(srv.name))
      const singbox = srv.sb_enabled ? {
        uuid:         crypto.sbUuid,
        hy2_password: crypto.hy2Password,
        hysteria2: (srv.hy2_port) ? {
          server:        relayHost,
          port:          srv.hy2_port,
          ports:         (srv.hy2_hop_min && srv.hy2_hop_max) ? `${srv.hy2_hop_min}-${srv.hy2_hop_max}` : null,
          obfs_password: srv.hy2_obfs ?? null,   // null/空 = 不加混淆
          // ⚠️ 不给 hy2 下发 up_mbps/down_mbps。hysteria2/QUIC 自带丢包自适应 CC；
          // 一旦下发带宽就切成「固定速率 Brutal」——在 GFW 大比例丢包的路径上不退避、
          // 一直对着丢包猛发，goodput 直接塌成 0（现象=连上但流量不通）。Brutal 只放在
          // reality(TCP, kernel tcp-brutal) 这条路上，见下方 multiplex.brutal。
          // （tier 限速改用 tc，见 [[project_bandwidth_cap_broken_singbox]]，不要借 hy2 带宽字段。）
        } : null,
        reality: (srv.reality_pbk) ? {
          server:     relayHost,
          port:       srv.reality_port ?? 443,
          public_key: srv.reality_pbk,
          short_id:   srv.reality_sid ?? '',
          sni:        srv.reality_sni || 'www.microsoft.com',
          // flow 不下发（已去掉 vision flow，兼容性最好）
          // 加速灰度：下发 multiplex(+brutal)。键名对齐客户端 MuxParams.fromJson。节点入站须已对开 mux。
          ...(useAccel ? { multiplex: {
            enabled: true,
            protocol:        accel!.mux.protocol ?? 'h2mux',
            max_connections: accel!.mux.max_connections ?? 4,
            min_streams:     accel!.mux.min_streams ?? 4,
            padding:         accel!.mux.padding ?? false,
            ...(accel!.bw ? { brutal_up_mbps: accel!.bw.up, brutal_down_mbps: accel!.bw.down } : {}),
          } } : {}),
        } : null,
        // ws(超级层)阶段2：cf_host 非空才下发
        ws: (srv.cf_host) ? {
          host: srv.cf_host,
          port: 443,
          path: srv.ws_path ?? '/',
        } : null,
      } : null

      return {
        id:           srv.id,
        display_name: srv.display_name,
        flag_emoji:   srv.flag_emoji   ?? '',
        location:     srv.location     ?? '',
        endpoint:     srv.endpoint,
        relay_host:   relayHost,
        port:         srv.port,
        wg_conf:      wgConf,
        singbox,
        port_secret:  srv.port_secret  ?? null,
        cf_relay_url: srv.cf_relay_url ?? null,
        active_peers: srv.active_peers ?? 0,
        max_peers:    srv.max_peers    ?? 0,
        load_percent: srv.load_percent ?? 0,
        status:       srv.status       ?? 'online',
      }
    })

    const usage = usageByDevice.get(dev.id)
    return {
      id:                  dev.id,
      label:               dev.device_label,
      daily_quota_bytes:   dailyQuotaBytes,
      daily_quota_seconds: dailyQuotaSeconds,
      daily_bytes_used:    usage?.bytes ?? 0,
      // 免费用户超额被挂起 → 客户端据此提示「今日流量已达上限，请明日刷新或升级会员」
      is_suspended:        usage?.suspended ?? false,
      servers:             serverConfigs,
    }
  }))

  const totalServers = result.reduce((s, d) => s + d.servers.length, 0)
  console.log(`[mobile/configs] user=${user.id} devices=${result.length} servers=${totalServers} paid=${isPaidUser} (on-demand)`)
  return NextResponse.json({ devices: result, force_proxy_domains: forceProxyDomains, free_sub: freeSub, is_paid: isPaidUser })
}
