#!/usr/bin/env python3
"""
ms-sync-servers.py — 节点状态同步 + 流量计量 + 免费额度封禁

从 Vercel 的 /api/cron/sync-servers 移植而来（每分钟跑一次的 cron 在 Vercel 上
是最大的一块开销：1440 次/天 × 探测 7 台 × 3 接口 + 读写 Supabase）。
现改为在「控制机」上由 systemd timer 驱动，直连 Supabase，不再经过 Vercel。

职责（与原实现保持一致）：
  1. 并发探测每台 active 服务器的 /stats /health /peers，写回 vpn_servers 状态
  2. 同步每个 peer 的今日流量用量（vpn_device_peers.daily_bytes）
  3. 评估各设备额度，对超额免费用户暂停 peer、次日或回落后恢复

依赖：仅 Python 标准库（urllib + concurrent.futures），无需 pip 安装。
配置：/etc/mirrorspeed/sync-servers.env（root 600），需 SUPABASE_URL + SUPABASE_SERVICE_KEY
"""

import json
import sys
import urllib.error
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone

CONF = '/etc/mirrorspeed/sync-servers.env'

ENV = {}
try:
    with open(CONF) as f:
        for line in f:
            line = line.strip()
            if line and not line.startswith('#') and '=' in line:
                k, v = line.split('=', 1)
                ENV[k] = v.strip().strip('"')
except OSError as e:
    print(f'[sync] cannot read {CONF}: {e}', file=sys.stderr)
    sys.exit(1)

SUPABASE_URL = ENV.get('SUPABASE_URL', '').rstrip('/')
SERVICE_KEY  = ENV.get('SUPABASE_SERVICE_KEY', '')
SERVER_TIMEOUT = int(ENV.get('SERVER_TIMEOUT', '8'))

if not SUPABASE_URL or not SERVICE_KEY:
    print('[sync] SUPABASE_URL / SUPABASE_SERVICE_KEY missing', file=sys.stderr)
    sys.exit(1)

# 免费额度(free_daily_bytes)的读取与判定已下沉到 RPC get_quota_actions，此处不再需要


def today_utc() -> str:
    return datetime.now(timezone.utc).strftime('%Y-%m-%d')


def now_iso() -> str:
    return datetime.now(timezone.utc).isoformat()


# ── Supabase (PostgREST) ────────────────────────────────────────────────────
def sb(method: str, path_and_query: str, body=None, timeout: int = 15):
    """path_and_query 例如 'vpn_servers?is_active=eq.true&select=id,name'"""
    url = f'{SUPABASE_URL}/rest/v1/{path_and_query}'
    data = json.dumps(body).encode() if body is not None else None
    headers = {
        'apikey':        SERVICE_KEY,
        'Authorization': f'Bearer {SERVICE_KEY}',
        'Content-Type':  'application/json',
    }
    # 写操作不要回传数据（省 egress）；但 RPC 调用必须拿到返回体
    if method in ('PATCH', 'POST') and not path_and_query.startswith('rpc/'):
        headers['Prefer'] = 'return=minimal'
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    with urllib.request.urlopen(req, timeout=timeout) as r:
        raw = r.read()
        if not raw:
            return None
        try:
            return json.loads(raw)
        except ValueError:
            return None


# ── 目标服务器 API ──────────────────────────────────────────────────────────
def api_get(url: str, secret: str = None, timeout: int = None):
    headers = {'X-API-Secret': secret} if secret else {}
    req = urllib.request.Request(url, headers=headers)
    with urllib.request.urlopen(req, timeout=timeout or SERVER_TIMEOUT) as r:
        return json.load(r)


def set_peer_active(api_url: str, peer_name: str, active: bool, secret: str) -> str:
    """暂停/恢复某个 peer（失败不抛出，仅记日志）。
    返回状态供调用方据此自愈：
      'ok'    下发成功
      'gone'  节点返回 404 = 该 peer 在节点上已不存在（僵尸行，应停止再碰它）
      'error' 其它失败（超时/网络/5xx）——临时错误，下轮重试
    """
    try:
        req = urllib.request.Request(
            f'{api_url.rstrip("/")}/peers/{urllib.parse.quote(peer_name)}/status',
            data=json.dumps({'active': active}).encode(),
            headers={'Content-Type': 'application/json', 'X-API-Secret': secret},
            method='PATCH',
        )
        urllib.request.urlopen(req, timeout=5).close()
        return 'ok'
    except urllib.error.HTTPError as e:
        if e.code == 404:
            return 'gone'
        print(f'[quota] setPeerActive({peer_name}, {active}) failed: {e}', file=sys.stderr)
        return 'error'
    except Exception as e:
        print(f'[quota] setPeerActive({peer_name}, {active}) failed: {e}', file=sys.stderr)
        return 'error'


# ── 综合质量分(load_percent, 0-100,越大越忙)─────────────────────────────────
# R 资源分(权重合计1.0)：CPU .30 / 内存 .20 / 在线连接数 .20 / 带宽流量 .15 / 注册用户数 .15
# Q 实测分：境内探针 node_health_checks 最近1h延迟/丢包/可用性(死节点=100)
# load = 0.6*Q + 0.4*R(有探针) 或 R(无探针)——与 App 端 5 档色一致口径
ONLINE_CAP = 150      # 在线连接软上限
BW_CAP     = 300.0    # 带宽软上限 Mbps

def _clamp(x: float) -> float:
    return max(0.0, min(100.0, x))


def fetch_scan_map() -> dict:
    """读最近1h境内探针结果 → {server_id: {alive, lat, loss}}，失败返回空表。"""
    since = datetime.fromtimestamp(
        datetime.now(timezone.utc).timestamp() - 3600, timezone.utc).isoformat()
    try:
        checks = sb('GET',
            'node_health_checks?checked_at=gte.' + urllib.parse.quote(since)
            + '&select=server_id,alive,latency_ms,loss_pct') or []
    except Exception:
        return {}
    scan = {}
    for c in checks:
        s = scan.setdefault(c['server_id'], {'alive': False, 'lat': None, 'loss': None})
        if c.get('alive'):
            s['alive'] = True
            if c.get('latency_ms') is not None:
                s['lat'] = c['latency_ms'] if s['lat'] is None else min(s['lat'], c['latency_ms'])
        if c.get('loss_pct') is not None:
            s['loss'] = c['loss_pct'] if s['loss'] is None else (s['loss'] + c['loss_pct']) / 2
    return scan


def quality_score(stats: dict, peers: list, snap: dict, max_peers: int, scan: dict, sid: str) -> int:
    sbx = (snap or {}).get('singbox') or {}
    conns = (stats.get('active_peers') or 0) + (sbx.get('online_connections') or 0)
    # 双栈节点同一批设备会在 AWG/sing-box 各注册一份,取大者避免重复计数
    users = max(stats.get('total_peers') or len(peers or []), sbx.get('total_users') or 0)
    bw    = (stats.get('bw_tx_mbps') or 0) + (stats.get('bw_rx_mbps') or 0)
    R = (0.30 * _clamp(stats.get('cpu_percent') or 0)
       + 0.20 * _clamp(stats.get('mem_percent') or 0)
       + 0.20 * _clamp(conns / ONLINE_CAP * 100)
       + 0.15 * _clamp(bw / BW_CAP * 100)
       + 0.15 * _clamp(users / max_peers * 100))
    sc = scan.get(sid)
    if not sc:
        return round(_clamp(R))
    Q = 100.0 if not sc['alive'] else _clamp(
        0.65 * _clamp((sc['lat'] or 0) / 350 * 100)
      + 0.35 * _clamp((sc['loss'] or 0) / 20 * 100))
    return round(_clamp(0.6 * Q + 0.4 * R))


# ── 1) 探测单台服务器并写回状态 ─────────────────────────────────────────────
def sync_one(server: dict, scan: dict = None) -> dict:
    sid     = server['id']
    name    = server.get('name') or sid
    api_url = (server.get('api_url') or '').rstrip('/')
    secret  = server.get('api_secret')
    t0 = datetime.now(timezone.utc)

    try:
        if not secret:
            raise RuntimeError('missing api_secret')

        stats  = api_get(f'{api_url}/stats', secret)
        # /health 真正执行 `awg show`——唯一能发现「隧道已死」的信号
        try:
            health = api_get(f'{api_url}/health')
        except Exception:
            health = None
        try:
            peers = api_get(f'{api_url}/peers', secret)
        except Exception:
            peers = []
        # sing-box 在线/用户数(/node/snapshot);老节点 vpn-api 无此接口则 None
        try:
            snap = api_get(f'{api_url}/node/snapshot', secret)
        except Exception:
            snap = None

        latency_ms = int((datetime.now(timezone.utc) - t0).total_seconds() * 1000)

        max_peers = server.get('max_peers') or 200
        load_pct  = quality_score(stats, peers, snap, max_peers, scan or {}, sid)

        # 状态判定只看真实健康度，与「控制机→节点」的地理距离无关（不用延迟判 degraded）
        status = stats.get('status', 'online')
        if stats.get('cpu_percent', 0) > 90 or stats.get('mem_percent', 0) > 90:
            status = 'degraded'
        if health and health.get('wg_status') == 'down':
            status = 'offline'      # 隧道死了：必须踢出选路

        sb('PATCH', f'vpn_servers?id=eq.{sid}', {
            'status':          status,
            'latency_ms':      latency_ms,
            'active_peers':    stats.get('active_peers', 0),
            'load_percent':    min(100, load_pct),
            'cpu_percent':     stats.get('cpu_percent'),
            'mem_percent':     stats.get('mem_percent'),
            'bandwidth_mbps':  (stats.get('bw_tx_mbps', 0) or 0) + (stats.get('bw_rx_mbps', 0) or 0),
            'last_checked_at': now_iso(),
        })

        if peers:
            sync_peer_usage(sid, peers)

        return {'server': name, 'ok': True, 'status': status}

    except Exception as e:
        # 探测失败要区分两种情况，避免把「能用的节点」误标 offline 踢出选路：
        #   · 节点真的挂了（连无鉴权的 /health 都不通）         → offline
        #   · 只是带鉴权的 /stats 探不到（api_secret 过时/错、
        #     控制机侧限流等），但 /health 仍报 wg=up            → degraded（保留可用）
        # 后者常见于「节点重装换了密钥但数据库 vpn_servers.api_secret 没更新」。
        fallback = 'offline'
        try:
            h = api_get(f'{api_url}/health') if api_url else None
            if h and h.get('wg_status') == 'up':
                fallback = 'degraded'
        except Exception:
            pass
        try:
            patch = {
                'status':          fallback,
                'latency_ms':      None,
                'last_checked_at': now_iso(),
            }
            if fallback == 'offline':
                patch['load_percent'] = 100  # 节点死了=质量最差档
            sb('PATCH', f'vpn_servers?id=eq.{sid}', patch)
        except Exception:
            pass
        return {'server': name, 'ok': False, 'status': fallback, 'error': str(e)}


# ── 2) 同步单台服务器上各 peer 的今日流量 ───────────────────────────────────
def sync_peer_usage(server_id: str, wg_peers: list) -> None:
    """
    只拉 WG 实际上报的那些 peer（用 in.() 过滤），而不是该服务器的全部 peer 行——
    后者每 60s × 7 台是 Supabase egress 的大头之一。
    """
    today = today_utc()
    names = [wp.get('peer_name') for wp in wg_peers if wp.get('peer_name')]
    if not names:
        return
    # peer_name 由服务端限定为 [A-Za-z0-9_-]，直接内联到 in.() 是安全的
    name_filter = ','.join(f'"{n}"' for n in names)
    db_peers = sb('GET',
        f'vpn_device_peers?server_id=eq.{server_id}&is_active=eq.true'
        f'&peer_name=in.({name_filter})'
        f'&select=id,peer_name,last_total_bytes,daily_bytes,daily_reset_at') or []
    if not db_peers:
        return
    by_name = {p['peer_name']: p for p in db_peers}

    for wp in wg_peers:
        dp = by_name.get(wp.get('peer_name'))
        if not dp:
            continue
        current_total = (wp.get('rx_bytes', 0) or 0) + (wp.get('tx_bytes', 0) or 0)
        last_total    = dp.get('last_total_bytes') or 0
        # WireGuard 重启后计数归零：此时 current < last，直接以 current 作为增量
        delta = current_total - last_total if current_total >= last_total else current_total

        is_new_day = (dp.get('daily_reset_at') or '') < today

        # 跳过"无变化"的 peer：既没有新流量(delta==0)、也不是跨天重置 →
        # 这个 PATCH 只会把完全相同的值写回去，纯浪费。绝大多数 peer 长期闲置、
        # 0 流量却每 60s 被写一遍，是 Supabase egress/日志的最大来源（曾占 ~97%
        # 的 PostgREST 请求）。只在"有新流量"或"跨天需重置 daily_bytes"时才写。
        if delta == 0 and not is_new_day:
            continue

        if is_new_day:
            new_daily, new_reset = delta, today
        else:
            new_daily, new_reset = (dp.get('daily_bytes') or 0) + delta, dp.get('daily_reset_at')

        sb('PATCH', f'vpn_device_peers?id=eq.{dp["id"]}', {
            'last_total_bytes': current_total,
            'daily_bytes':      new_daily,
            'daily_reset_at':   new_reset,
        })


# ── 3) 额度评估：超额免费用户暂停，付费/次日/回落则恢复 ─────────────────────
def enforce_quotas(servers: list) -> dict:
    """
    判定全部下沉到数据库（RPC get_quota_actions）：库内聚合当日用量 + 付费状态，
    只回「需要变更状态的 peer」——绝大多数轮次是两个空数组。

    为什么这么做：原先每 60s 把 vpn_device_peers 全表（带 device join）拉回本地算，
    约 100KB+/次 × 1440 次/天 ≈ 4GB/月，仅此一项就能吃光 Supabase 免费额度(5GB)。
    """
    actions = sb('POST', 'rpc/get_quota_actions', {}) or {}
    to_resume  = actions.get('resume')  or []
    to_suspend = actions.get('suspend') or []
    if not to_resume and not to_suspend:
        return {'suspended': 0, 'resumed': 0}

    api_of = {s['id']: {'url': (s.get('api_url') or '').rstrip('/'), 'secret': s.get('api_secret')}
              for s in servers}

    def apply(items, active: bool) -> int:
        n = 0
        for p in items:
            srv = api_of.get(p.get('server_id'))
            if not srv or not srv['secret']:
                continue
            res = set_peer_active(srv['url'], p['peer_name'], active, srv['secret'])
            if res == 'gone':
                # 自愈：节点权威地回 404 = 此 peer 在节点上已不存在（gc 过的僵尸行）。
                # 标 provisioned=false，下轮 get_quota_actions 不再挑中它，终止无效的
                # suspend/resume 反复横跳（曾每轮 9×节点调用+PATCH）。
                sb('PATCH', f'vpn_device_peers?id=eq.{p["id"]}', {'provisioned': False})
                continue
            if res != 'ok':
                continue   # 临时错误(超时等)：本轮不动 DB，下轮再试
            sb('PATCH', f'vpn_device_peers?id=eq.{p["id"]}', {'is_suspended': not active})
            n += 1
        return n

    resumed   = apply(to_resume,  True)
    suspended = apply(to_suspend, False)
    return {'suspended': suspended, 'resumed': resumed}


def main() -> None:
    try:
        servers = sb('GET',
            'vpn_servers?is_active=eq.true&select=id,name,api_url,api_secret,max_peers') or []
    except Exception as e:
        print(f'[sync] cannot load servers: {e}', file=sys.stderr)
        sys.exit(1)

    if not servers:
        print('[sync] no active servers')
        return

    scan = fetch_scan_map()
    with ThreadPoolExecutor(max_workers=min(16, len(servers))) as ex:
        results = list(ex.map(lambda s: sync_one(s, scan), servers))

    ok   = [r for r in results if r['ok']]
    bad  = [r for r in results if not r['ok']]
    try:
        q = enforce_quotas(servers)
    except Exception as e:
        print(f'[quota] failed: {e}', file=sys.stderr)
        q = {'suspended': 0, 'resumed': 0}

    print(f'[sync] ok={len(ok)} failed={len(bad)} '
          f'| suspended={q["suspended"]} resumed={q["resumed"]}'
          + (' | failures: ' + ', '.join(f"{b['server']}({b['error']})" for b in bad) if bad else ''))


if __name__ == '__main__':
    main()
