#!/usr/bin/env python3
"""MirrorSpeed 监控采集器(控制机 / Oracle 承载)。

三平面架构监控的 Oracle 侧(见 docs/architecture-control-data-plane.md)。目的:把节点监控
统计【全部收在 Oracle 本地】,admin 后台按需拉取 —— 不写 Supabase、不占 Vercel 额度。

职责:
  1. 后台线程每 POLL_SEC 并发拉各 active 节点的 vpn-api `GET /node/snapshot`
     (主机 cpu/mem/disk/net + sing-box 在线),存进程内 + 落盘 STATE_FILE。
  2. 维护每节点「24h 在线用户」滚动集合(online_users 名单 → {user: last_seen});
     节点无状态,24h 窗口在这里算。
  3. 只读 HTTP 接口(绑 127.0.0.1,Caddy 反代 + LE 终止 TLS):
       GET /healthz           → 200 ok(无需 token)
       GET /snapshot          → 需 Authorization: Bearer <MONITOR_READ_TOKEN>
                                 返回逐节点 + 全队列聚合快照。

纯标准库(urllib + http.server),与 ms-sync-servers.py 一致,Oracle 上零 pip 依赖。
配置:/etc/mirrorspeed/sync-servers.env(复用 SUPABASE_URL/SUPABASE_SERVICE_KEY)
      + MONITOR_READ_TOKEN(只读接口 token)。可选 MONITOR_LISTEN/MONITOR_POLL_SEC。
"""
import hashlib
import json
import os
import ssl
import sys
import sqlite3
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor, as_completed
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

CONF = os.getenv("MS_MONITOR_CONF", "/etc/mirrorspeed/sync-servers.env")


def _load_env(path):
    env = {}
    try:
        with open(path) as f:
            for line in f:
                line = line.strip()
                if not line or line.startswith("#") or "=" not in line:
                    continue
                k, v = line.split("=", 1)
                env[k.strip()] = v.strip().strip('"').strip("'")
    except OSError as e:
        print(f"[monitor] cannot read {path}: {e}", file=sys.stderr)
    return env


ENV = _load_env(CONF)
SUPABASE_URL = (ENV.get("SUPABASE_URL") or os.getenv("SUPABASE_URL") or "").rstrip("/")
SERVICE_KEY = ENV.get("SUPABASE_SERVICE_KEY") or os.getenv("SUPABASE_SERVICE_KEY") or ""
READ_TOKEN = ENV.get("MONITOR_READ_TOKEN") or os.getenv("MONITOR_READ_TOKEN") or ""
LISTEN = ENV.get("MONITOR_LISTEN") or os.getenv("MONITOR_LISTEN") or "127.0.0.1:8900"
POLL_SEC = int(ENV.get("MONITOR_POLL_SEC") or os.getenv("MONITOR_POLL_SEC") or "90")
SERVERS_REFRESH_SEC = int(ENV.get("MONITOR_SERVERS_REFRESH_SEC") or "300")
STATE_FILE = ENV.get("MONITOR_STATE_FILE") or os.getenv("MONITOR_STATE_FILE") or "/var/lib/ms-monitor/state.json"
ACTIVE_WINDOW = 86400  # 24h
# 本地时序库(每 POLL_SEC 落一行/节点),供 /history 按需只读。全在 Oracle 本地,不碰 Supabase。
HISTORY_DB = ENV.get("MONITOR_HISTORY_DB") or os.getenv("MONITOR_HISTORY_DB") or "/var/lib/ms-monitor/history.db"
HISTORY_RETAIN_DAYS = int(ENV.get("MONITOR_HISTORY_RETAIN_DAYS") or os.getenv("MONITOR_HISTORY_RETAIN_DAYS") or "14")

if not SUPABASE_URL or not SERVICE_KEY:
    print("[monitor] SUPABASE_URL / SUPABASE_SERVICE_KEY missing in conf", file=sys.stderr)
    sys.exit(2)
if not READ_TOKEN:
    print("[monitor] MONITOR_READ_TOKEN missing in conf (read API would be open) -> refuse", file=sys.stderr)
    sys.exit(2)

# vpn-api 用各节点自签/LE 证书直连 8443;节点证书链不一定在 Oracle 信任库 -> 不校验链(仅内网信任的运维探测)。
_NOVERIFY = ssl.create_default_context()
_NOVERIFY.check_hostname = False
_NOVERIFY.verify_mode = ssl.CERT_NONE

USERS_REFRESH_SEC = int(ENV.get("MONITOR_USERS_REFRESH_SEC") or os.getenv("MONITOR_USERS_REFRESH_SEC") or "900")  # 注册汇总变化慢,15min 足够(实时在线来自 90s 节点轮询),省 Supabase egress

# ── 名单分发(Oracle 当中转):本机拉 1 次 portal /api/node/users(已解密全量),缓存后扇给各节点。
# 省掉"每节点各自直连 Supabase/Vercel 拉全表"的 N 倍 egress。节点带 ETag,没变回 304 近乎零传输。
PORTAL_USERS_URL = ENV.get("PORTAL_USERS_URL") or os.getenv("PORTAL_USERS_URL") or "https://mirrorspeed.com/api/node/users"
PORTAL_USERS_SECRET = ENV.get("PORTAL_USERS_SECRET") or os.getenv("PORTAL_USERS_SECRET") or ""  # 一个有效节点 X-API-Secret,供本机拉 Vercel
USERLIST_REFRESH_SEC = int(ENV.get("MONITOR_USERLIST_REFRESH_SEC") or os.getenv("MONITOR_USERLIST_REFRESH_SEC") or "600")

_LOCK = threading.Lock()
# node_name -> {"meta":{...}, "snap":{...}, "ok":bool, "ts":epoch, "err":str, "seen":{user:last_epoch}}
_STATE = {}
_SERVERS = []          # [{name, api_url, api_secret, lifecycle_state}]
_SERVERS_TS = 0.0
# App 端公开的节点质量表(GET /nodes;字段同 portal /api/servers 公开口径)。
# load_percent 由 ms-sync-servers 每 60s 写 vpn_servers,这里每轮同步一次,
# 让 App 高频刷新忙闲档位全部走自建 cms,不占 Vercel/Supabase 额度。
_NODES_PUBLIC = {"ts": 0.0, "nodes": []}
# 用户/套餐汇总(Oracle 直接查 Supabase,不经 Vercel)。
_USERS = {"summary": {}, "list": [], "ts": 0.0, "err": ""}
_USERS_TS = 0.0
# 全量名单缓存(代理 portal /api/node/users 的原始响应体 + ETag),供 GET /node/users 分发。
_USERLIST = {"body": b"", "etag": "", "ts": 0.0, "err": "", "count": 0}
_USERLIST_TS = 0.0


def _http_json(url, headers=None, timeout=8, insecure=False):
    req = urllib.request.Request(url, headers=headers or {})
    ctx = _NOVERIFY if insecure else None
    with urllib.request.urlopen(req, timeout=timeout, context=ctx) as r:
        return json.loads(r.read().decode("utf-8", "replace"))


def _supabase_get(path_and_query):
    url = f"{SUPABASE_URL}/rest/v1/{path_and_query}"
    return _http_json(url, {"apikey": SERVICE_KEY, "Authorization": f"Bearer {SERVICE_KEY}"}, timeout=15)


def _refresh_servers():
    global _SERVERS, _SERVERS_TS
    rows = _supabase_get(
        "vpn_servers?is_active=eq.true&sb_enabled=eq.true"
        "&select=id,name,api_url,api_secret,lifecycle_state"
    ) or []
    _SERVERS = [r for r in rows if r.get("api_url") and r.get("api_secret")]
    _SERVERS_TS = time.time()


def _refresh_nodes_public():
    """每 POLL_SEC 刷一次公开质量表(load_percent 分钟级新鲜度);失败保留上一轮。"""
    global _NODES_PUBLIC
    try:
        rows = _supabase_get(
            "vpn_servers?is_active=eq.true&sb_enabled=eq.true"
            "&select=id,name,display_name,flag_emoji,location,endpoint,status,load_percent"
        ) or []
        _NODES_PUBLIC = {
            "ts": time.time(),
            "nodes": [{
                "id":           r.get("id"),
                "name":         r.get("name"),
                "display_name": r.get("display_name"),
                "flag_emoji":   r.get("flag_emoji"),
                "location":     r.get("location"),
                "endpoint":     r.get("endpoint"),
                "status":       r.get("status"),
                "load_percent": r.get("load_percent"),
            } for r in rows],
        }
    except Exception as e:
        print(f"[monitor] nodes-public refresh failed: {e}", file=sys.stderr)


def _supabase_paged(base):
    """分页读全表(PostgREST 默认上限 1000/次)。base 不含 limit/offset。"""
    out, off, step = [], 0, 1000
    while True:
        sep = "&" if "?" in base else "?"
        rows = _supabase_get(f"{base}{sep}limit={step}&offset={off}") or []
        out.extend(rows)
        if len(rows) < step:
            break
        off += step
    return out


def _refresh_users():
    """从 Supabase 汇总已配置设备 + 套餐(付费=有 status='active' 且未过期的订阅)。
    产出:总数/免费/付费 + 清单(deviceId, tier)。全在 Oracle 本地,admin 按需拉。"""
    global _USERS, _USERS_TS
    try:
        now_iso = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        subs = _supabase_paged(
            "subscriptions?status=eq.active&select=user_id,expires_at"
        )
        paid_uids = set()
        for s in subs:
            exp = s.get("expires_at")
            if not exp or exp > now_iso:
                if s.get("user_id"):
                    paid_uids.add(s["user_id"])
        devs = _supabase_paged("vpn_devices?sb_uuid=not.is.null&select=id,user_id")
        lst, free, paid = [], 0, 0
        for d in devs:
            tier = "paid" if d.get("user_id") in paid_uids else "free"
            if tier == "paid":
                paid += 1
            else:
                free += 1
            lst.append({"device_id": d["id"], "user_id": d.get("user_id"), "tier": tier})
        with _LOCK:
            _USERS = {
                "summary": {"total_devices": len(devs), "free": free, "paid": paid,
                            "paid_users": len(paid_uids)},
                "list": lst,
                "ts": time.time(),
                "err": "",
            }
        _USERS_TS = time.time()
    except Exception as e:
        with _LOCK:
            _USERS["err"] = str(e)[:200]
        _USERS_TS = time.time()
        print(f"[monitor] refresh_users error: {e}", file=sys.stderr)


def _refresh_userlist():
    """代理拉取 portal /api/node/users(已解密全量名单)并缓存 body+ETag。失败保留上一次好数据。
    让 Supabase/Vercel 只被本机拉 1 次,而不是每节点各拉一次。"""
    global _USERLIST, _USERLIST_TS
    # 拉 Vercel 需要一个有效节点 X-API-Secret：优先 env，否则复用已缓存的任一节点 api_secret
    sec = PORTAL_USERS_SECRET
    if not sec:
        with _LOCK:
            sec = next((s.get("api_secret") for s in _SERVERS if s.get("api_secret")), "")
    if not sec:
        return
    try:
        req = urllib.request.Request(PORTAL_USERS_URL, headers={"X-API-Secret": sec})
        with urllib.request.urlopen(req, timeout=30) as r:
            body = r.read()
        obj = json.loads(body.decode("utf-8", "replace"))
        cnt = len(obj.get("users") or [])
        if cnt < 1:                      # 安全闸:空集不缓存(防上游抓取异常把名单清空)
            raise ValueError(f"empty userlist (count={cnt})")
        etag = hashlib.sha256(body).hexdigest()[:32]
        with _LOCK:
            _USERLIST = {"body": body, "etag": etag, "ts": time.time(), "err": "", "count": cnt}
        _USERLIST_TS = time.time()
    except Exception as e:
        with _LOCK:
            _USERLIST["err"] = str(e)[:200]
        _USERLIST_TS = time.time()
        print(f"[monitor] refresh_userlist error: {e}", file=sys.stderr)


# Oracle 当控制面中转:Vercel 把"对某节点的管理调用"发到这里,Oracle 用自己缓存的节点
# api_secret 转发到节点 :8443。这样节点 :8443 只需对 Oracle 固定 IP 开放(#1-C 收口),不再
# 暴露公网共享密钥给动态 Vercel IP(US02 泄露的病根)。只允许白名单(method,path),防通用 SSRF。
_RELAY_MAX_BODY = 4 * 1024 * 1024  # GET /peers 全量 ~数千条,给够


def _relay_allowed(method, path):
    if method == "GET":
        return path in ("/stats", "/peers")
    if method == "POST":
        return path in ("/singbox/user/ensure", "/peers/ensure", "/peers",
                        "/peers/remove", "/singbox/user/remove")
    if method == "DELETE":
        return path.startswith("/peers/") and ".." not in path   # /peers/<peer_name>
    return False


def _relay_to_node(server_id, method, path, payload):
    """按 server_id 找节点,带该节点 api_secret 以 method 转发到 api_url+path(CERT_NONE,同采集器)。
    回传节点完整 body(GET /stats、/peers 的数据调用方要用)。"""
    with _LOCK:
        srv = next((s for s in _SERVERS if s.get("id") == server_id), None)
    if not srv:
        return 404, {"ok": False, "error": "unknown server_id"}
    if not srv.get("api_url") or not srv.get("api_secret"):
        return 502, {"ok": False, "error": "server missing api_url/secret"}
    url = srv["api_url"].rstrip("/") + path
    headers = {"X-API-Secret": srv["api_secret"]}
    data = None
    if method in ("POST", "PUT", "PATCH"):
        headers["Content-Type"] = "application/json"
        data = json.dumps(payload or {}).encode()
    req = urllib.request.Request(url, data=data, method=method, headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=12, context=_NOVERIFY) as r:
            return r.status, {"ok": True, "node_status": r.status,
                              "body": r.read(_RELAY_MAX_BODY).decode("utf-8", "replace")}
    except urllib.error.HTTPError as e:
        return 502, {"ok": False, "node_status": e.code,
                     "body": e.read(2000).decode("utf-8", "replace")}
    except Exception as e:
        return 502, {"ok": False, "error": str(e)[:200]}


def _valid_node_secret(sec):
    """节点拉名单的鉴权:X-API-Secret 必须是某台节点在 DB 里的 api_secret(复用已缓存的 _SERVERS)。"""
    if not sec:
        return False
    with _LOCK:
        return any(sec == s.get("api_secret") for s in _SERVERS)


def _load_state():
    try:
        with open(STATE_FILE) as f:
            data = json.load(f)
        for name, node in (data.get("nodes") or {}).items():
            _STATE[name] = {
                "meta": node.get("meta", {}),
                "snap": node.get("snap"),
                "ok": bool(node.get("ok")),
                "ts": float(node.get("ts") or 0),
                "err": node.get("err", ""),
                "seen": {u: float(t) for u, t in (node.get("seen") or {}).items()},
            }
        print(f"[monitor] state loaded: {len(_STATE)} nodes", file=sys.stderr)
    except FileNotFoundError:
        pass
    except Exception as e:
        print(f"[monitor] state load failed: {e}", file=sys.stderr)


def _save_state():
    os.makedirs(os.path.dirname(STATE_FILE), exist_ok=True)
    tmp = STATE_FILE + ".tmp"
    with _LOCK:
        out = {"saved_at": time.time(), "nodes": _STATE}
    with open(tmp, "w") as f:
        json.dump(out, f)
    os.replace(tmp, STATE_FILE)


# ── 本地时序(SQLite) ─────────────────────────────────────────────────────────
# 每 POLL_SEC 把各节点当前指标落一行;/history 按需读(没人查就不读)。纯 Oracle 本地,零 Supabase 背景负载。
_HLOCK = threading.Lock()


def _history_conn():
    os.makedirs(os.path.dirname(HISTORY_DB), exist_ok=True)
    c = sqlite3.connect(HISTORY_DB, timeout=10)
    c.execute("PRAGMA journal_mode=WAL")
    c.execute("PRAGMA synchronous=NORMAL")
    return c


def _history_init():
    try:
        with _history_conn() as c:
            c.execute("""create table if not exists samples(
                ts integer not null, node text not null, ok integer not null,
                cpu real, mem real, disk real, load1 real, rx real, tx real,
                conns integer, users integer, ips integer, paid integer, free integer)""")
            c.execute("create index if not exists idx_samples_node_ts on samples(node, ts)")
            c.execute("create index if not exists idx_samples_ts on samples(ts)")
        print(f"[monitor] history db ready: {HISTORY_DB} (retain {HISTORY_RETAIN_DAYS}d)", file=sys.stderr)
    except Exception as e:
        print(f"[monitor] history init failed: {e}", file=sys.stderr)


def _history_write(now):
    def _i(x):
        try: return int(x)
        except Exception: return None
    def _f(x):
        try: return round(float(x), 2)
        except Exception: return None
    rows = []
    with _LOCK:
        for name, node in _STATE.items():
            snap = node.get("snap") or {}
            host = snap.get("host") or {}
            sb = snap.get("singbox") or {}
            obt = sb.get("online_by_tier") or {}
            rows.append((int(now), name, 1 if node.get("ok") else 0,
                _f(host.get("cpu_percent")), _f(host.get("mem_percent")), _f(host.get("disk_percent")),
                _f(host.get("load_1m")), _f(host.get("net_rx_mbps")), _f(host.get("net_tx_mbps")),
                _i(sb.get("online_connections")), _i(sb.get("online_users")), _i(sb.get("online_ips")),
                _i((obt.get("paid") or {}).get("ips")), _i((obt.get("free") or {}).get("ips"))))
    if not rows:
        return
    try:
        with _HLOCK, _history_conn() as c:
            c.executemany("insert into samples(ts,node,ok,cpu,mem,disk,load1,rx,tx,conns,users,ips,paid,free) "
                          "values(?,?,?,?,?,?,?,?,?,?,?,?,?,?)", rows)
    except Exception as e:
        print(f"[monitor] history write failed: {e}", file=sys.stderr)


def _history_prune(now):
    try:
        with _HLOCK, _history_conn() as c:
            c.execute("delete from samples where ts < ?", (int(now - HISTORY_RETAIN_DAYS * 86400),))
    except Exception as e:
        print(f"[monitor] history prune failed: {e}", file=sys.stderr)


def _history_query(node, hours, bucket):
    since = int(time.time() - hours * 3600)
    bucket = max(60, min(bucket, 86400))
    out = []
    def rd(x, n=1): return None if x is None else round(x, n)
    try:
        with _history_conn() as c:
            cur = c.execute(
                "select (ts/?)*? as b, avg(cpu),avg(mem),avg(disk),avg(load1),avg(rx),avg(tx),"
                "avg(conns),avg(users),avg(ips),avg(paid),avg(free),avg(ok) "
                "from samples where node=? and ts>=? group by b order by b",
                (bucket, bucket, node, since))
            for r in cur.fetchall():
                out.append({"t": int(r[0]), "cpu": rd(r[1]), "mem": rd(r[2]), "disk": rd(r[3]),
                            "load1": rd(r[4]), "rx": rd(r[5], 2), "tx": rd(r[6], 2),
                            "conns": rd(r[7]), "users": rd(r[8]), "ips": rd(r[9]),
                            "paid": rd(r[10]), "free": rd(r[11]), "up": rd(r[12], 2)})
    except Exception as e:
        print(f"[monitor] history query failed: {e}", file=sys.stderr)
    return out


def _history_scanner(node, hours, bucket):
    # 扫描探针(latency/loss/alive)来自 Supabase node_health_checks,仅 /history 被调用时按需查。
    sid = None
    with _LOCK:
        for s in _SERVERS:
            if s.get("name") == node:
                sid = s.get("id"); break
    if not sid:
        return []
    import calendar
    since = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - hours * 3600))
    try:
        rows = _supabase_get(f"/rest/v1/node_health_checks?server_id=eq.{sid}&checked_at=gte.{since}"
                             f"&select=checked_at,protocol,alive,latency_ms,loss_pct&order=checked_at.asc")
    except Exception as e:
        print(f"[monitor] scanner query failed: {e}", file=sys.stderr)
        return []
    bucket = max(60, min(bucket, 86400))
    agg = {}
    for r in rows or []:
        try:
            t = calendar.timegm(time.strptime((r.get("checked_at") or "")[:19], "%Y-%m-%dT%H:%M:%S"))
        except Exception:
            continue
        a = agg.setdefault((t // bucket) * bucket, {"lat": [], "loss": [], "alive": []})
        if r.get("latency_ms") is not None and r.get("alive"):
            a["lat"].append(float(r["latency_ms"]))
        if r.get("loss_pct") is not None:
            a["loss"].append(float(r["loss_pct"]))
        a["alive"].append(1 if r.get("alive") else 0)
    out = []
    for b in sorted(agg):
        a = agg[b]
        out.append({"t": b,
                    "latency_ms": round(sum(a["lat"]) / len(a["lat"]), 1) if a["lat"] else None,
                    "loss_pct": round(sum(a["loss"]) / len(a["loss"]), 2) if a["loss"] else None,
                    "alive": round(sum(a["alive"]) / len(a["alive"]), 2) if a["alive"] else None})
    return out


def _poll_one(srv):
    name = srv["name"]
    api = srv["api_url"].rstrip("/")
    try:
        snap = _http_json(f"{api}/node/snapshot", {"X-API-Secret": srv["api_secret"]},
                          timeout=8, insecure=True)
        now = time.time()
        users = (snap.get("singbox") or {}).get("users") or []
        with _LOCK:
            node = _STATE.setdefault(name, {"seen": {}})
            node["meta"] = {"api_url": api, "lifecycle_state": srv.get("lifecycle_state")}
            node["snap"] = snap
            node["ok"] = True
            node["ts"] = now
            node["err"] = ""
            seen = node.setdefault("seen", {})
            for u in users:
                seen[u] = now
            # prune 24h 外
            cutoff = now - ACTIVE_WINDOW
            node["seen"] = {u: t for u, t in seen.items() if t >= cutoff}
        return name, True, ""
    except Exception as e:
        with _LOCK:
            node = _STATE.setdefault(name, {"seen": {}})
            node["meta"] = {"api_url": api, "lifecycle_state": srv.get("lifecycle_state")}
            node["ok"] = False
            node["ts"] = time.time()
            node["err"] = str(e)[:200]
        return name, False, str(e)[:120]


_LAST_PRUNE = 0.0


def _poll_loop():
    global _SERVERS_TS, _USERS_TS, _USERLIST_TS
    _load_state()
    _history_init()
    while True:
        try:
            if time.time() - _SERVERS_TS > SERVERS_REFRESH_SEC or not _SERVERS:
                _refresh_servers()
            if time.time() - _USERS_TS > USERS_REFRESH_SEC or not _USERS.get("ts"):
                _refresh_users()
            if time.time() - _USERLIST_TS > USERLIST_REFRESH_SEC or not _USERLIST.get("ts"):
                _refresh_userlist()   # 自带闸:拿不到可用节点 secret 时直接返回
            _refresh_nodes_public()
            srvs = list(_SERVERS)
            if srvs:
                with ThreadPoolExecutor(max_workers=min(12, len(srvs))) as ex:
                    futs = [ex.submit(_poll_one, s) for s in srvs]
                    ok = sum(1 for f in as_completed(futs, timeout=POLL_SEC) if f.result()[1])
                print(f"[monitor] polled {len(srvs)} nodes, ok={ok}", file=sys.stderr)
            _save_state()
            now = time.time()
            _history_write(now)
            global _LAST_PRUNE
            if now - _LAST_PRUNE > 3600:      # 每小时清一次过期时序
                _history_prune(now)
                _LAST_PRUNE = now
        except Exception as e:
            print(f"[monitor] poll loop error: {e}", file=sys.stderr)
        time.sleep(POLL_SEC)


def _build_snapshot():
    now = time.time()
    nodes = []
    agg_online_users, agg_active_users = set(), set()
    agg_conns = 0
    agg_tier = {"free": {"conns": 0, "ips": 0}, "paid": {"conns": 0, "ips": 0}, "other": {"conns": 0, "ips": 0}}
    nodes_online = 0
    with _LOCK:
        users_summary = dict(_USERS.get("summary") or {})
        users_ts = _USERS.get("ts")
        users_err = _USERS.get("err", "")
        # 每台节点应有用户数 = 已配置设备数 + 1(ms-monitor)。节点为全量不分片,各节点应一致。
        expected = (users_summary.get("total_devices") or 0) + 1 if users_summary else None
        for name, node in sorted(_STATE.items()):
            snap = node.get("snap") or {}
            host = snap.get("host") or {}
            sb = snap.get("singbox") or {}
            seen = node.get("seen") or {}
            cutoff = now - ACTIVE_WINDOW
            active_users = [u for u, t in seen.items() if t >= cutoff]
            ok = bool(node.get("ok"))
            age = round(now - float(node.get("ts") or 0), 1)
            if ok and age < 300:
                nodes_online += 1
            conns = int(sb.get("online_connections") or 0)
            agg_conns += conns
            agg_active_users.update(active_users)
            obt = sb.get("online_by_tier") or {}
            for _t in agg_tier:
                _e = obt.get(_t) or {}
                agg_tier[_t]["conns"] += int(_e.get("conns") or 0)
                agg_tier[_t]["ips"] += int(_e.get("ips") or 0)   # 跨节点近似(同用户多节点会重复计)
            # 防白嫖偏差:节点实际 sing-box 用户数 - 应有数。>0 = 有外来注入(bsbb 之流)。
            node_total = sb.get("total_users")
            drift = (node_total - expected) if (node_total is not None and expected is not None) else None
            nodes.append({
                "name": name,
                "lifecycle_state": (node.get("meta") or {}).get("lifecycle_state"),
                "ok": ok,
                "age_sec": age,
                "err": node.get("err", "") if not ok else "",
                "host": host,
                "singbox": {
                    "available": sb.get("available"),
                    "total_users": node_total,
                    "nonms_users": sb.get("nonms_users"),   # 非 ms- = 外来注入(白嫖硬信号)
                    "online_connections": conns,
                    "online_users": sb.get("online_users"),
                    "online_ips": sb.get("online_ips"),
                    "online_by_tier": sb.get("online_by_tier"),  # {free/paid/other:{conns,ips}}
                },
                "active_24h_users": len(active_users),
                "expected_users": expected,
                "user_drift": drift,            # 总数偏差(含 reconcile 保留的 stale ms-,信息性)
            })
    return {
        "ts": now,
        "generated_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(now)),
        "poll_sec": POLL_SEC,
        "nodes": nodes,
        "users": {
            **users_summary,
            "age_sec": round(now - float(users_ts), 1) if users_ts else None,
            "err": users_err,
        },
        "totals": {
            "nodes_total": len(nodes),
            "nodes_online": nodes_online,
            "online_connections": agg_conns,
            "online_by_tier": agg_tier,     # 全队在线按 tier(free/paid/other)拆:conns + ips(近似)
            "active_24h_users_fleet": len(agg_active_users),
            "suspect_injection_nodes": sum(1 for n in nodes if ((n.get("singbox") or {}).get("nonms_users") or 0) > 0),
        },
    }


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *a):  # 静音默认访问日志
        pass

    def _send(self, code, obj):
        body = json.dumps(obj).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _authed(self):
        auth = self.headers.get("Authorization", "")
        tok = auth[7:] if auth.startswith("Bearer ") else ""
        return bool(tok) and tok == READ_TOKEN

    def do_GET(self):
        path = self.path.split("?")[0]
        if path == "/healthz":
            self._send(200, {"ok": True})
            return
        if path == "/nodes":
            # 公开只读(App 端忙闲档位高频刷新;数据同官网 /api/servers 公开口径,不含密钥)
            self._send(200, dict(_NODES_PUBLIC))
            return
        if path == "/node/users":
            # 节点拉全量名单(Oracle 当中转)。鉴权=节点自己的 X-API-Secret;支持 ETag/304。
            if not _valid_node_secret(self.headers.get("X-API-Secret", "")):
                self._send(401, {"error": "unauthorized"})
                return
            with _LOCK:
                body = _USERLIST.get("body") or b""
                etag = _USERLIST.get("etag") or ""
                err = _USERLIST.get("err") or ""
            if not body:
                self._send(503, {"error": "userlist not ready", "detail": err})
                return
            inm = self.headers.get("If-None-Match", "").strip()
            if inm.startswith("W/"):          # Caddy 的 gzip 会把 ETag 弱化成 W/"...",归一化
                inm = inm[2:]
            inm = inm.strip('"')
            if inm and inm == etag:
                self.send_response(304)
                self.send_header("ETag", f'"{etag}"')
                self.end_headers()
                return
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("ETag", f'"{etag}"')
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if path in ("/snapshot", "/users"):
            if not self._authed():
                self._send(401, {"error": "unauthorized"})
                return
            if path == "/snapshot":
                self._send(200, _build_snapshot())
            else:  # /users 全量清单(可能数千条,admin 按需拉)
                with _LOCK:
                    self._send(200, {
                        "summary": dict(_USERS.get("summary") or {}),
                        "ts": _USERS.get("ts"),
                        "err": _USERS.get("err", ""),
                        "users": list(_USERS.get("list") or []),
                    })
            return
        if path == "/history":
            # 每节点近 N 小时分时时序(资源/在线 来自 Oracle 本地库;扫描 latency/loss 按需查 Supabase)。
            # 鉴权=MONITOR_READ_TOKEN。仅被调用时才读,没人查就不读。
            if not self._authed():
                self._send(401, {"error": "unauthorized"})
                return
            q = urllib.parse.parse_qs(self.path.split("?", 1)[1] if "?" in self.path else "")
            node = (q.get("node") or [""])[0]
            if not node:
                self._send(400, {"error": "node required (?node=JP01)"})
                return
            try:
                hours = min(max(int((q.get("hours") or ["168"])[0] or 168), 1), 336)
                bucket = int((q.get("bucket") or ["900"])[0] or 900)
            except ValueError:
                self._send(400, {"error": "bad hours/bucket"})
                return
            include = (q.get("include") or ["all"])[0]
            resp = {"node": node, "hours": hours, "bucket_sec": max(60, min(bucket, 86400)),
                    "resource": _history_query(node, hours, bucket)}
            if include in ("all", "scanner"):
                resp["scanner"] = _history_scanner(node, hours, bucket)
            self._send(200, resp)
            return
        self._send(404, {"error": "not found"})

    def do_POST(self):
        path = self.path.split("?")[0]
        if path == "/node/relay":
            # 控制面中转:Vercel(持 MONITOR_READ_TOKEN)把下发动作发来,Oracle 转给节点 :8443。
            if not self._authed():
                self._send(401, {"error": "unauthorized"})
                return
            try:
                ln = int(self.headers.get("Content-Length") or 0)
                req = json.loads(self.rfile.read(ln).decode("utf-8", "replace")) if ln else {}
            except Exception:
                self._send(400, {"error": "bad json"})
                return
            sid = req.get("server_id")
            method = (req.get("method") or "POST").upper()
            npath, payload = req.get("path"), req.get("payload") or {}
            if not sid:
                self._send(400, {"error": "server_id required"})
                return
            if not _relay_allowed(method, npath or ""):
                self._send(400, {"error": f"not allowed: {method} {npath}"})
                return
            code, obj = _relay_to_node(sid, method, npath, payload)
            self._send(code, obj)
            return
        self._send(404, {"error": "not found"})


def main():
    threading.Thread(target=_poll_loop, daemon=True).start()
    host, _, port = LISTEN.partition(":")
    srv = ThreadingHTTPServer((host, int(port or "8900")), Handler)
    print(f"[monitor] read API on {LISTEN}, poll every {POLL_SEC}s, state {STATE_FILE}", file=sys.stderr)
    srv.serve_forever()


if __name__ == "__main__":
    main()
