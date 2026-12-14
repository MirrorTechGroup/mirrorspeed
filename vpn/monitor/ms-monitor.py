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
import json
import os
import ssl
import sys
import threading
import time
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

_LOCK = threading.Lock()
# node_name -> {"meta":{...}, "snap":{...}, "ok":bool, "ts":epoch, "err":str, "seen":{user:last_epoch}}
_STATE = {}
_SERVERS = []          # [{name, api_url, api_secret, lifecycle_state}]
_SERVERS_TS = 0.0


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
        "&select=name,api_url,api_secret,lifecycle_state"
    ) or []
    _SERVERS = [r for r in rows if r.get("api_url") and r.get("api_secret")]
    _SERVERS_TS = time.time()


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


def _poll_loop():
    global _SERVERS_TS
    _load_state()
    while True:
        try:
            if time.time() - _SERVERS_TS > SERVERS_REFRESH_SEC or not _SERVERS:
                _refresh_servers()
            srvs = list(_SERVERS)
            if srvs:
                with ThreadPoolExecutor(max_workers=min(12, len(srvs))) as ex:
                    futs = [ex.submit(_poll_one, s) for s in srvs]
                    ok = sum(1 for f in as_completed(futs, timeout=POLL_SEC) if f.result()[1])
                print(f"[monitor] polled {len(srvs)} nodes, ok={ok}", file=sys.stderr)
            _save_state()
        except Exception as e:
            print(f"[monitor] poll loop error: {e}", file=sys.stderr)
        time.sleep(POLL_SEC)


def _build_snapshot():
    now = time.time()
    nodes = []
    agg_online_users, agg_active_users = set(), set()
    agg_conns = 0
    nodes_online = 0
    with _LOCK:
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
            # 聚合用的用户名单(online now 没返回名单,用 active 近似 online 的交集不准;
            # online 聚合用连接数,active 聚合用名单并集)
            agg_active_users.update(active_users)
            nodes.append({
                "name": name,
                "lifecycle_state": (node.get("meta") or {}).get("lifecycle_state"),
                "ok": ok,
                "age_sec": age,
                "err": node.get("err", "") if not ok else "",
                "host": host,
                "singbox": {
                    "available": sb.get("available"),
                    "total_users": sb.get("total_users"),
                    "online_connections": conns,
                    "online_users": sb.get("online_users"),
                    "online_ips": sb.get("online_ips"),
                },
                "active_24h_users": len(active_users),
            })
    return {
        "ts": now,
        "generated_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(now)),
        "poll_sec": POLL_SEC,
        "nodes": nodes,
        "totals": {
            "nodes_total": len(nodes),
            "nodes_online": nodes_online,
            "online_connections": agg_conns,
            "active_24h_users_fleet": len(agg_active_users),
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

    def do_GET(self):
        if self.path == "/healthz":
            self._send(200, {"ok": True})
            return
        if self.path.split("?")[0] == "/snapshot":
            auth = self.headers.get("Authorization", "")
            tok = auth[7:] if auth.startswith("Bearer ") else ""
            if not tok or tok != READ_TOKEN:
                self._send(401, {"error": "unauthorized"})
                return
            self._send(200, _build_snapshot())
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
