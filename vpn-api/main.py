"""
MirrorSpeed VPN Management API — AmneziaWG (bare-metal) edition
Runs on the VPN server directly (not in Docker).

Endpoints:
  GET  /health                      — no auth
  GET  /stats                       — auth required
  GET  /peers                       — auth required
  POST /peers                       — auth required, body: {peer_name: str}
  DELETE /peers/{peer_name}         — auth required
  PATCH /peers/{peer_name}/status   — auth required, body: {active: bool}

Auth: X-API-Secret header

Differences vs docker/vpn/main.py:
  - Uses `awg` / `awg-quick` commands instead of `wg` / `wg-quick`
  - Config lives at /etc/amnezia/amneziawg/awg0.conf (not /etc/wireguard/wg0.conf)
  - Default interface name is awg0
"""

import os
import re
import subprocess
import time
import threading
import zlib
from datetime import datetime, timezone
from pathlib import Path
from typing import Optional

import psutil
from fastapi import FastAPI, HTTPException, Security, status
from fastapi.security import APIKeyHeader
from pydantic import BaseModel, Field

app = FastAPI(title="MirrorSpeed VPN API", docs_url=None, redoc_url=None)

# ── Auth ──────────────────────────────────────────────────────────────────
API_SECRET = os.getenv("VPN_API_SECRET", "")
api_key_header = APIKeyHeader(name="X-API-Secret", auto_error=True)


def verify_api_key(key: str = Security(api_key_header)) -> str:
    if not API_SECRET or key != API_SECRET:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Invalid API secret")
    return key


# ── Constants ─────────────────────────────────────────────────────────────
WG_IFACE = os.getenv("WG_INTERFACE", "awg0")
# AmneziaWG keys/meta live in /etc/wireguard; conf lives in /etc/amnezia/amneziawg/
WG_DIR = Path("/etc/wireguard")
AWG_CONF_DIR = Path("/etc/amnezia/amneziawg")
WG_CONF = AWG_CONF_DIR / f"{WG_IFACE}.conf"
WG_SUBNET_PREFIX = "10.200.0."  # .1 is server; peers get .2 – .254

_conf_lock = threading.Lock()

# ── Bandwidth sampler ─────────────────────────────────────────────────────
# Detect WAN interface (the one with the default route)
def _detect_wan_if() -> str:
    try:
        result = subprocess.run(
            ["ip", "-4", "route", "ls"],
            capture_output=True, text=True, check=False
        )
        for line in result.stdout.splitlines():
            parts = line.split()
            if parts and parts[0] == "default":
                idx = parts.index("dev") + 1 if "dev" in parts else -1
                if idx > 0:
                    return parts[idx]
    except Exception:
        pass
    return "eth0"


_wan_if = _detect_wan_if()
_bw_lock = threading.Lock()
_bw_prev = psutil.net_io_counters(pernic=True).get(_wan_if)
_bw_prev_ts = time.monotonic()
_bw_mbps_tx = 0.0
_bw_mbps_rx = 0.0


def _bw_sampler():
    global _bw_prev, _bw_prev_ts, _bw_mbps_tx, _bw_mbps_rx
    while True:
        time.sleep(5)
        cur = psutil.net_io_counters(pernic=True).get(_wan_if)
        now = time.monotonic()
        if cur and _bw_prev:
            dt = now - _bw_prev_ts
            if dt > 0:
                tx = (cur.bytes_sent - _bw_prev.bytes_sent) * 8 / dt / 1e6
                rx = (cur.bytes_recv - _bw_prev.bytes_recv) * 8 / dt / 1e6
                with _bw_lock:
                    _bw_mbps_tx = max(0.0, tx)
                    _bw_mbps_rx = max(0.0, rx)
        _bw_prev = cur
        _bw_prev_ts = now


threading.Thread(target=_bw_sampler, daemon=True).start()


# ── Config helpers ────────────────────────────────────────────────────────

def parse_peers_from_conf() -> list[dict]:
    """
    Parse [Peer] sections from awg0.conf.
    Each peer block may be preceded by a comment: # Peer: <name> | IP: ...
    Also handles: # Name = <peer_name> style comments.
    Returns list of dicts with keys: name, public_key, preshared_key, allowed_ips
    """
    if not WG_CONF.exists():
        return []

    text = WG_CONF.read_text()
    # Split on [Peer] boundaries; first chunk is [Interface]
    raw_blocks = re.split(r"(?=\[Peer\])", text)

    peers = []
    for block in raw_blocks:
        if not block.strip().startswith("[Peer]"):
            continue

        name = ""
        public_key = ""
        preshared_key = ""
        allowed_ips = ""

        for line in block.splitlines():
            line = line.strip()
            # 06-peer-manager.sh writes: # Peer: <name> | IP: ...
            m = re.match(r"^#\s*Peer:\s*(\S+)", line)
            if m:
                name = m.group(1).strip()
                continue
            # docker/vpn/main.py writes: # Name = foo
            m2 = re.match(r"^#\s*Name\s*=\s*(.+)$", line)
            if m2:
                name = m2.group(1).strip()
                continue
            if line.startswith("PublicKey"):
                public_key = line.split("=", 1)[1].strip()
            elif line.startswith("PresharedKey"):
                preshared_key = line.split("=", 1)[1].strip()
            elif line.startswith("AllowedIPs"):
                allowed_ips = line.split("=", 1)[1].strip()

        if public_key:
            peers.append({
                "name": name,
                "public_key": public_key,
                "preshared_key": preshared_key,
                "allowed_ips": allowed_ips,
            })

    return peers


def get_live_stats() -> dict[str, dict]:
    """
    Run `awg show awg0 dump` and return dict keyed by public_key with runtime stats.
    Output columns: public_key, preshared_key, endpoint, allowed_ips,
                    last_handshake, rx_bytes, tx_bytes, keepalive
    """
    try:
        result = subprocess.run(
            ["awg", "show", WG_IFACE, "dump"],
            capture_output=True, text=True, check=False
        )
    except FileNotFoundError:
        # 纯 sing-box 干净节点(如 us02)无 awg 二进制 → 无 WG 运行态，返回空。
        return {}
    stats = {}
    if result.returncode != 0:
        return stats

    lines = result.stdout.strip().splitlines()
    for line in lines[1:]:  # skip interface line
        parts = line.split("\t")
        if len(parts) < 8:
            continue
        pub_key, _psk, endpoint, allowed_ips, last_hs, rx, tx, _keepalive = parts[:8]
        stats[pub_key] = {
            "endpoint": endpoint if endpoint != "(none)" else None,
            "allowed_ips": allowed_ips,
            "last_handshake": (
                # 输出 UTC（带时区），避免下游(浏览器/Portal)按本地时区误解析成"未来时间"
                datetime.fromtimestamp(int(last_hs), tz=timezone.utc).isoformat()
                if last_hs != "0" else None
            ),
            "rx_bytes": int(rx),
            "tx_bytes": int(tx),
        }
    return stats


def next_vpn_ip() -> str:
    """Find the next free IP in 10.200.0.X (skip .0, .1, .255)."""
    peers = parse_peers_from_conf()
    used_ips: set[str] = set()
    for p in peers:
        # AllowedIPs may be "10.200.0.X/32" or "0.0.0.0/32" (disabled)
        for cidr in p["allowed_ips"].split(","):
            cidr = cidr.strip()
            if cidr.startswith(WG_SUBNET_PREFIX):
                ip = cidr.split("/")[0]
                used_ips.add(ip)

    for i in range(2, 255):
        candidate = f"{WG_SUBNET_PREFIX}{i}"
        if candidate not in used_ips:
            return candidate

    raise HTTPException(status_code=507, detail="No free VPN IPs available in subnet")


def syncconf():
    """Hot-reload AmneziaWG config without dropping existing peers."""
    result = subprocess.run(
        ["bash", "-c", f"awg syncconf {WG_IFACE} <(awg-quick strip {WG_IFACE})"],
        capture_output=True, text=True, check=False
    )
    if result.returncode != 0:
        raise HTTPException(
            status_code=500,
            detail=f"awg syncconf failed: {result.stderr.strip()}"
        )


# ── 增量 peer 操作（O(1)，面向上万级在线规模）──────────────────────────────
# 不再"整文件重写 + awg syncconf 全量重载"（O(n)、且持锁串行）。
# 改用 `awg set`：单个 peer 增量增删，运行态即时生效；conf 仅作重启持久化。
# 已知公钥集合常驻内存（单 worker + _conf_lock），免去每次连接解析整份配置。
_known_pubkeys: set[str] = set()


def _load_known_pubkeys() -> None:
    try:
        for p in parse_peers_from_conf():
            if p.get("public_key"):
                _known_pubkeys.add(p["public_key"])
    except Exception:
        pass


def awg_apply_peer(public_key: str, allowed_ip: str, preshared_key: str = "") -> None:
    """运行态增量添加/更新单个 peer（幂等：已存在则更新其 allowed-ips，自带自愈）。"""
    cmd = ["awg", "set", WG_IFACE, "peer", public_key, "allowed-ips", f"{allowed_ip}/32"]
    psk_file = None
    try:
        if preshared_key:
            import tempfile, os
            fd, psk_file = tempfile.mkstemp(prefix="awgpsk_")
            with os.fdopen(fd, "w") as f:
                f.write(preshared_key)
            cmd += ["preshared-key", psk_file]
        r = subprocess.run(cmd, capture_output=True, text=True)
        if r.returncode != 0:
            raise HTTPException(status_code=500, detail=f"awg set failed: {r.stderr.strip()}")
    finally:
        if psk_file:
            try:
                import os
                os.unlink(psk_file)
            except OSError:
                pass


def awg_remove_peer(public_key: str) -> None:
    """运行态增量移除单个 peer。"""
    subprocess.run(["awg", "set", WG_IFACE, "peer", public_key, "remove"],
                   capture_output=True, text=True)


@app.on_event("startup")
def _startup_load_pubkeys() -> None:
    _load_known_pubkeys()


def append_peer_to_conf(name: str, public_key: str, preshared_key: str, vpn_ip: str):
    """Append a new [Peer] block to awg0.conf."""
    block = (
        f"\n# Name = {name}\n"
        f"[Peer]\n"
        f"PublicKey    = {public_key}\n"
        f"PresharedKey = {preshared_key}\n"
        f"AllowedIPs   = {vpn_ip}/32\n"
    )
    with open(WG_CONF, "a") as f:
        f.write(block)


def remove_peer_from_conf(public_key: str) -> bool:
    """
    Remove the [Peer] block matching public_key from awg0.conf.
    Returns True if a block was found and removed.
    """
    text = WG_CONF.read_text()
    # Split preserving [Peer] headers
    blocks = re.split(r"(?=\[Peer\])", text)

    new_blocks = []
    removed = False
    for block in blocks:
        if block.strip().startswith("[Peer]") and f"PublicKey    = {public_key}" in block:
            # Also match with varying spacing
            if re.search(r"PublicKey\s*=\s*" + re.escape(public_key), block):
                removed = True
                continue
        new_blocks.append(block)

    if removed:
        WG_CONF.write_text("".join(new_blocks))

    return removed


def validate_peer_name(name: str):
    if not re.fullmatch(r"[a-zA-Z0-9_-]{1,64}", name):
        raise HTTPException(status_code=400, detail=f"Invalid peer name: {name!r}")


def count_active_peers() -> int:
    """Count peers with a handshake in the last 5 minutes."""
    stats = get_live_stats()
    now_ts = time.time()
    active = 0
    for info in stats.values():
        hs = info.get("last_handshake")
        if hs:
            try:
                hs_ts = datetime.fromisoformat(hs).timestamp()
                if now_ts - hs_ts < 300:
                    active += 1
            except Exception:
                pass
    return active


# ── Models ────────────────────────────────────────────────────────────────

class CreatePeerRequest(BaseModel):
    peer_name: str = Field(..., min_length=1, max_length=64)


class PeerResponse(BaseModel):
    peer_name: str
    public_key: str
    private_key: str
    preshared_key: str
    vpn_ip: str


class PeerStatusResponse(BaseModel):
    peer_name: str
    public_key: str
    vpn_ip: str
    active: bool
    last_handshake: Optional[str]
    tx_bytes: int
    rx_bytes: int
    endpoint: Optional[str] = None   # 客户端来源：真实公网IP=直连(快速)；127.0.0.1=wstunnel(强力)


class SetActiveRequest(BaseModel):
    active: bool


class ServerStats(BaseModel):
    status: str           # 'online' | 'degraded'
    active_peers: int
    total_peers: int
    cpu_percent: float
    mem_percent: float
    bw_tx_mbps: float
    bw_rx_mbps: float
    load_1m: float
    uptime_seconds: int
    timestamp: str


# ── On-demand provisioning（按需建 peer）──────────────────────────────────────
# 设备自带密钥对 + 全局唯一 IP（由 Portal 集中分配），服务器只需"接受"该公钥。
class EnsurePeerRequest(BaseModel):
    public_key:    str = Field(..., min_length=40, max_length=64)
    vpn_ip:        str = Field(..., min_length=7,  max_length=18)  # 10.200.x.y[/32]
    peer_name:     str = Field("",  max_length=64)
    preshared_key: str = Field("",  max_length=64)


class RemovePeerRequest(BaseModel):
    public_key: str = Field(..., min_length=40, max_length=64)


# ── Endpoints ─────────────────────────────────────────────────────────────

@app.get("/health")
def health():
    """Lightweight health check — no auth required."""
    # AWG 可能不存在(纯 sing-box 干净节点，如 us02)。缺 awg 不代表节点不健康——
    # 此时以 sing-box 服务状态为准，别 500、也别误报 wg down(否则 sync 据此把节点标 offline)。
    try:
        awg = subprocess.run(["awg", "show", WG_IFACE], capture_output=True, check=False)
        up = awg.returncode == 0
    except FileNotFoundError:
        sb = subprocess.run(["systemctl", "is-active", "sing-box"],
                            capture_output=True, text=True, check=False)
        up = sb.stdout.strip() == "active"
    return {
        "status": "ok" if up else "degraded",
        "wg_status": "up" if up else "down",
        "timestamp": datetime.utcnow().isoformat() + "Z",
    }


@app.get("/stats", response_model=ServerStats)
def get_stats(_key: str = Security(verify_api_key)):
    """Server stats snapshot for portal dashboard."""
    try:
        cpu = psutil.cpu_percent(interval=1)
        mem = psutil.virtual_memory().percent
        load = psutil.getloadavg()[0]
        uptime = int(time.time() - psutil.boot_time())

        with _bw_lock:
            tx_mbps = _bw_mbps_tx
            rx_mbps = _bw_mbps_rx

        with _conf_lock:
            peers = parse_peers_from_conf()
            total_peers = len(peers)

        active_peers = count_active_peers()

        cpu_count = psutil.cpu_count() or 1
        srv_status = "degraded" if (cpu > 90 or load > cpu_count * 2) else "online"

        return ServerStats(
            status=srv_status,
            active_peers=active_peers,
            total_peers=total_peers,
            cpu_percent=round(cpu, 1),
            mem_percent=round(mem, 1),
            bw_tx_mbps=round(tx_mbps, 2),
            bw_rx_mbps=round(rx_mbps, 2),
            load_1m=round(load, 2),
            uptime_seconds=uptime,
            timestamp=datetime.utcnow().isoformat() + "Z",
        )
    except Exception as e:
        raise HTTPException(status_code=500, detail=str(e))


@app.get("/peers", response_model=list[PeerStatusResponse])
def list_peers(_key: str = Security(verify_api_key)):
    """List all configured peers with live AmneziaWG stats."""
    with _conf_lock:
        peers = parse_peers_from_conf()

    live = get_live_stats()
    result = []

    for p in peers:
        runtime = live.get(p["public_key"], {})
        allowed = p["allowed_ips"]
        # A peer is "active" if its AllowedIPs is not the block sentinel 0.0.0.0/32
        is_active = not allowed.startswith("0.0.0.0")
        # Normalise vpn_ip: prefer the 10.200.0.x address from AllowedIPs
        vpn_ip = allowed
        for cidr in allowed.split(","):
            cidr = cidr.strip()
            if cidr.startswith(WG_SUBNET_PREFIX):
                vpn_ip = cidr
                break

        result.append(PeerStatusResponse(
            peer_name=p["name"] or p["public_key"][:12],
            public_key=p["public_key"],
            vpn_ip=vpn_ip,
            active=is_active,
            last_handshake=runtime.get("last_handshake"),
            rx_bytes=runtime.get("rx_bytes", 0),
            tx_bytes=runtime.get("tx_bytes", 0),
            endpoint=runtime.get("endpoint"),
        ))

    return result


@app.post("/peers", response_model=PeerResponse, status_code=201)
def create_peer(req: CreatePeerRequest, _key: str = Security(verify_api_key)):
    """Create a new AmneziaWG peer and return its keys + VPN IP."""
    validate_peer_name(req.peer_name)

    with _conf_lock:
        # Check for duplicate name
        existing = parse_peers_from_conf()
        for p in existing:
            if p["name"] == req.peer_name:
                raise HTTPException(
                    status_code=409,
                    detail=f"Peer {req.peer_name!r} already exists"
                )

        # Generate keys using awg
        private_key = subprocess.run(
            ["awg", "genkey"], capture_output=True, text=True, check=True
        ).stdout.strip()

        public_key = subprocess.run(
            ["awg", "pubkey"], input=private_key,
            capture_output=True, text=True, check=True
        ).stdout.strip()

        preshared_key = subprocess.run(
            ["awg", "genpsk"], capture_output=True, text=True, check=True
        ).stdout.strip()

        vpn_ip = next_vpn_ip()

        append_peer_to_conf(
            name=req.peer_name,
            public_key=public_key,
            preshared_key=preshared_key,
            vpn_ip=vpn_ip,
        )
        awg_apply_peer(public_key, vpn_ip, preshared_key)   # 运行态即时生效（O(1)）
        _known_pubkeys.add(public_key)

    return PeerResponse(
        peer_name=req.peer_name,
        public_key=public_key,
        private_key=private_key,
        preshared_key=preshared_key,
        vpn_ip=f"{vpn_ip}/32",
    )


@app.post("/peers/ensure", status_code=200)
def ensure_peer(req: EnsurePeerRequest, _key: str = Security(verify_api_key)):
    """
    幂等地确保某设备在本机有 peer（On-demand provisioning 快路径）。
    设备自带密钥对/IP，本接口**不生成密钥**，只把公钥+IP 加进 awg0.conf。
    已存在则直接返回。客户端连接前 / 节点列表预热时调用。
    """
    ip = req.vpn_ip.split("/")[0]
    if not re.fullmatch(r"10\.200\.\d{1,3}\.\d{1,3}", ip):
        raise HTTPException(status_code=400, detail=f"Invalid vpn_ip: {req.vpn_ip!r}")

    name = req.peer_name or f"ms-{req.public_key[:12]}"
    with _conf_lock:
        # 1) 运行态即时生效（O(1)，幂等 + 自愈：awg set 会把该 peer 的 allowed-ips 改成正确值）。
        awg_apply_peer(req.public_key, ip, req.preshared_key or "")

        # 2) 持久化（仅供重启恢复）：conf 里没有该公钥才追加；不解析/重写整份配置。
        if req.public_key not in _known_pubkeys:
            block = f"\n# Name = {name}\n[Peer]\nPublicKey    = {req.public_key}\n"
            if req.preshared_key:
                block += f"PresharedKey = {req.preshared_key}\n"
            block += f"AllowedIPs   = {ip}/32\n"
            with open(WG_CONF, "a") as f:
                f.write(block)
            _known_pubkeys.add(req.public_key)

    return {"status": "ok", "vpn_ip": f"{ip}/32"}


@app.post("/peers/remove", status_code=200)
def remove_peer_by_key(req: RemovePeerRequest, _key: str = Security(verify_api_key)):
    """按公钥移除 peer（闲置回收 GC 用）。幂等：不存在也返回 200。"""
    with _conf_lock:
        awg_remove_peer(req.public_key)              # 运行态即时移除（O(1)）
        removed = remove_peer_from_conf(req.public_key)  # 清理持久化配置
        _known_pubkeys.discard(req.public_key)
    return {"status": "removed" if removed else "absent"}


@app.delete("/peers/{peer_name}", status_code=204)
def delete_peer(peer_name: str, _key: str = Security(verify_api_key)):
    """Remove a peer from AmneziaWG config and hot-reload."""
    validate_peer_name(peer_name)

    with _conf_lock:
        peers = parse_peers_from_conf()
        target = next((p for p in peers if p["name"] == peer_name), None)
        if target is None:
            raise HTTPException(status_code=404, detail=f"Peer {peer_name!r} not found")

        awg_remove_peer(target["public_key"])        # 运行态即时移除（O(1)）
        removed = remove_peer_from_conf(target["public_key"])
        _known_pubkeys.discard(target["public_key"])
        if not removed:
            raise HTTPException(status_code=500, detail="Failed to remove peer from config")


@app.patch("/peers/{peer_name}/status", status_code=204)
def set_peer_status(peer_name: str, req: SetActiveRequest, _key: str = Security(verify_api_key)):
    """
    Enable or disable a peer.
    - active=False: set AllowedIPs to 0.0.0.0/32 (blocks all traffic routing)
    - active=True:  restore AllowedIPs to original vpn_ip/32
    """
    validate_peer_name(peer_name)

    with _conf_lock:
        peers = parse_peers_from_conf()
        target = next((p for p in peers if p["name"] == peer_name), None)
        if target is None:
            raise HTTPException(status_code=404, detail=f"Peer {peer_name!r} not found")

        pub_key = target["public_key"]
        current_allowed = target["allowed_ips"]

        if req.active:
            # Restore original VPN IP — find it from the awg0.conf comment block if blocked
            # The original IP was stored; if currently 0.0.0.0/32, we need to recover it.
            # We store it as a comment "# OrigIP = x.x.x.x" when disabling.
            text = WG_CONF.read_text()
            # Try to find OrigIP comment in the peer block
            orig_ip = None
            blocks = re.split(r"(?=\[Peer\])", text)
            for block in blocks:
                if re.search(r"PublicKey\s*=\s*" + re.escape(pub_key), block):
                    m = re.search(r"#\s*OrigIP\s*=\s*([\d.]+)", block)
                    if m:
                        orig_ip = m.group(1)
                    break

            if orig_ip is None:
                # Already active or OrigIP not recorded — nothing to restore
                if not current_allowed.startswith("0.0.0.0"):
                    return  # already active
                raise HTTPException(
                    status_code=409,
                    detail="Cannot restore: original IP not recorded. Delete and recreate the peer."
                )

            # Replace AllowedIPs and remove OrigIP comment in the block
            new_text = re.sub(
                r"(# Name = " + re.escape(peer_name) + r"\n\[Peer\].*?AllowedIPs\s*=\s*)[\d./]+",
                lambda m: m.group(1) + f"{orig_ip}/32",
                text,
                flags=re.DOTALL,
            )
            new_text = re.sub(r"# OrigIP = [\d.]+\n", "", new_text)
            WG_CONF.write_text(new_text)
            awg_apply_peer(pub_key, orig_ip)             # 运行态即时恢复（O(1)）

        else:
            # Disable: record original IP as comment, set AllowedIPs to 0.0.0.0/32
            if current_allowed.startswith("0.0.0.0"):
                return  # already disabled

            # Extract the actual VPN IP
            orig_ip = None
            for cidr in current_allowed.split(","):
                cidr = cidr.strip()
                if cidr.startswith(WG_SUBNET_PREFIX):
                    orig_ip = cidr.split("/")[0]
                    break

            if orig_ip is None:
                raise HTTPException(status_code=500, detail="Cannot determine peer VPN IP")

            text = WG_CONF.read_text()
            # Insert OrigIP comment and update AllowedIPs
            new_text = re.sub(
                r"(# Name = " + re.escape(peer_name) + r"\n)",
                lambda m: m.group(1) + f"# OrigIP = {orig_ip}\n",
                text,
            )
            new_text = re.sub(
                r"(# Name = " + re.escape(peer_name) + r"\n(?:# OrigIP = [\d.]+\n)?\[Peer\].*?AllowedIPs\s*=\s*)[\d./]+",
                lambda m: m.group(1) + "0.0.0.0/32",
                new_text,
                flags=re.DOTALL,
            )
            WG_CONF.write_text(new_text)
            awg_apply_peer(pub_key, "0.0.0.0")           # 运行态即时挂起（O(1)）


# ══════════════════════════════════════════════════════════════════════════
# sing-box 按用户发/删凭证：改 /etc/sing-box/config.json 各 inbound 的 users 后 reload。
# 幂等：已存在且一致则不改、不 reload（避免无谓抖动）。与上面的 AWG 接口并存(双栈节点)。
# ══════════════════════════════════════════════════════════════════════════
import json as _json

SB_CONF  = Path(os.getenv("SB_CONFIG", "/etc/sing-box/config.json"))
_sb_lock = threading.Lock()

def _sb_load() -> dict:
    if not SB_CONF.exists():
        raise HTTPException(status_code=501, detail="sing-box not configured on this node")
    return _json.loads(SB_CONF.read_text())

def _sb_save_reload(cfg: dict) -> None:
    tmp = SB_CONF.with_suffix(".json.tmp")
    tmp.write_text(_json.dumps(cfg, indent=2))
    os.replace(tmp, SB_CONF)
    # 优先 reload（SIGHUP，官方 unit 带 ExecReload）；失败再 restart 兜底。
    r = subprocess.run(["systemctl", "reload", "sing-box"], capture_output=True, text=True)
    if r.returncode != 0:
        subprocess.run(["systemctl", "restart", "sing-box"], capture_output=True, text=True)

class SingboxUserRequest(BaseModel):
    name:         str = Field(..., pattern=r"[a-zA-Z0-9_\-]{1,64}")
    uuid:         str = Field(..., min_length=1)   # VLESS(reality/ws 共用)
    hy2_password: str = Field(..., min_length=1)   # Hysteria2

class SingboxUserRemove(BaseModel):
    name: str = Field(..., pattern=r"[a-zA-Z0-9_\-]{1,64}")

@app.post("/singbox/user/ensure", status_code=200)
def singbox_user_ensure(req: SingboxUserRequest, _key: str = Security(verify_api_key)):
    """按用户把凭证写进各 inbound：vless(reality/ws)=uuid，hysteria2=password。幂等。"""
    with _sb_lock:
        cfg = _sb_load()
        changed = False
        for ib in cfg.get("inbounds", []):
            t = ib.get("type")
            if t not in ("vless", "trojan", "hysteria2"):
                continue
            users = ib.setdefault("users", [])
            cur = next((u for u in users if u.get("name") == req.name), None)
            if t in ("vless", "trojan"):
                if cur is None:
                    users.append({"name": req.name, "uuid": req.uuid}); changed = True
                elif cur.get("uuid") != req.uuid:
                    cur["uuid"] = req.uuid; changed = True
            else:  # hysteria2
                if cur is None:
                    users.append({"name": req.name, "password": req.hy2_password}); changed = True
                elif cur.get("password") != req.hy2_password:
                    cur["password"] = req.hy2_password; changed = True
        if changed:
            _sb_save_reload(cfg)
    return {"ok": True, "changed": changed}

@app.post("/singbox/user/remove", status_code=200)
def singbox_user_remove(req: SingboxUserRemove, _key: str = Security(verify_api_key)):
    """从所有 inbound 移除该用户（退订/封禁）。幂等。"""
    with _sb_lock:
        cfg = _sb_load()
        changed = False
        for ib in cfg.get("inbounds", []):
            users = ib.get("users")
            if not isinstance(users, list):
                continue
            kept = [u for u in users if u.get("name") != req.name]
            if len(kept) != len(users):
                ib["users"] = kept; changed = True
        if changed:
            _sb_save_reload(cfg)
    return {"ok": True, "changed": changed}


# ══════════════════════════════════════════════════════════════════════════
# 新架构阶段二：全量对账(见 docs/architecture-control-data-plane.md §5)。
# 控制面(portal)给出该节点【全量有效用户】，节点一次性 add/update/prune 后只 reload 一次。
# 以控制面为准：多删(不在 desired 且不在 keep-list) + 少补；bsbb-* 等外来注入会被自动清掉。
# 安全：desired 为空且 prune 时拒绝(避免 portal 抓取失败把用户清空)。
# keep-list：永不删除的系统用户名(默认含监控 ms-monitor，即使 portal 漏发也不误删)。
# ══════════════════════════════════════════════════════════════════════════
SB_SYNC_KEEP = set(n for n in os.getenv("SB_SYNC_KEEP", "ms-monitor").split(",") if n.strip())

class SingboxSyncUser(BaseModel):
    name:         str = Field(..., pattern=r"[a-zA-Z0-9_\-]{1,64}")
    uuid:         str = Field(..., min_length=1)
    hy2_password: str = Field(..., min_length=1)
    tier:         str = "free"   # free | paid | exempt —— 驱动每用户限速(route auth_user→独占 routing_mark)

class SingboxSyncRequest(BaseModel):
    users: list[SingboxSyncUser]
    prune: bool = True

# ── 每用户限速打标(配合 ms-singbox-bandwidth.sh 的 per-user 哈希桶)──
# 每个用户一个 direct outbound，routing_mark = 0x1100|slot(免费)/0x2200|slot(付费)，
# slot=crc32(用户名)&0xFF —— 同一用户恒定同 mark，不同用户进不同 tc 桶
# (撞桶=两人共享一桶)。exempt/节点自身→direct 不打标(不限速)。
# 只按用户限速，绝不做整档聚合桶。幂等：名单/mark 不变则不改 config。
def _user_slot(name: str) -> int:
    return zlib.crc32(name.encode()) & 0xFF

def _sync_tier_routing(cfg: dict, desired: dict) -> bool:
    changed = False
    obs = cfg.setdefault("outbounds", [])
    have = {o.get("tag"): o for o in obs}
    if "direct" not in have:
        obs.append({"type": "direct", "tag": "direct"}); changed = True

    # 期望的每用户 outbound(tag->mark) + auth_user 规则
    want_obs = {}
    rules = []
    for name, u in sorted(desired.items()):
        tier = getattr(u, "tier", "free")
        if tier == "exempt":
            rules.append({"auth_user": [name], "outbound": "direct"})
            continue
        base = 0x2200 if tier == "paid" else 0x1100
        tag = f"u-{tier}-{name}"
        want_obs[tag] = base | _user_slot(name)
        rules.append({"auth_user": [name], "outbound": tag})

    # 清除非期望的 u-* outbound（含旧 direct-free/direct-paid 共享档退役）
    for o in list(obs):
        tag = o.get("tag") or ""
        if (tag.startswith("u-") and tag not in want_obs) or tag in ("direct-free", "direct-paid"):
            obs.remove(o); changed = True
    have = {o.get("tag"): o for o in obs}
    for tag, mark in want_obs.items():
        o = have.get(tag)
        if o is None:
            obs.append({"type": "direct", "tag": tag, "routing_mark": mark}); changed = True
        elif o.get("type") != "direct" or o.get("routing_mark") != mark:
            o["type"] = "direct"; o["routing_mark"] = mark; changed = True

    route = cfg.setdefault("route", {})
    old = route.get("rules", []) or []
    def _is_mine(r: dict) -> bool:
        ob = r.get("outbound") or ""
        if ob.startswith("u-") or ob in ("direct-free", "direct-paid"):
            return True
        return ob == "direct" and bool(r.get("auth_user"))
    others = [r for r in old if not _is_mine(r)]
    new_rules = rules + others
    if old != new_rules:
        route["rules"] = new_rules; changed = True
    if not route.get("final"):
        route["final"] = "direct"; changed = True
    return changed


@app.post("/singbox/users/sync", status_code=200)
def singbox_users_sync(req: SingboxSyncRequest, _key: str = Security(verify_api_key)):
    """全量对账：令各 inbound 的 users 与 desired 一致（keep-list 除外）。只 reload 一次。
    同时按 tier 维护每用户限速打标规则(u-free-<name>/u-paid-<name> outbound)。"""
    if req.prune and not req.users:
        raise HTTPException(status_code=400, detail="refusing to prune with empty desired set")
    desired = {u.name: u for u in req.users}
    added = updated = removed = 0
    paid_n = sum(1 for u in req.users if getattr(u, "tier", "free") == "paid")
    with _sb_lock:
        cfg = _sb_load()
        changed = False
        for ib in cfg.get("inbounds", []):
            t = ib.get("type")
            if t not in ("vless", "trojan", "hysteria2"):
                continue
            users = ib.setdefault("users", [])
            byname = {u.get("name"): u for u in users}
            for name, u in desired.items():
                cur = byname.get(name)
                if t in ("vless", "trojan"):
                    if cur is None:
                        users.append({"name": name, "uuid": u.uuid}); added += 1; changed = True
                    elif cur.get("uuid") != u.uuid:
                        cur["uuid"] = u.uuid; updated += 1; changed = True
                else:  # hysteria2
                    if cur is None:
                        users.append({"name": name, "password": u.hy2_password}); added += 1; changed = True
                    elif cur.get("password") != u.hy2_password:
                        cur["password"] = u.hy2_password; updated += 1; changed = True
            if req.prune:
                # 安全:绝不删 ms- 设备(即使暂不在 desired——export 可能瞬时不全),只清外来注入(如 bsbb-*)。
                # 真正的撤销走订阅感知的显式 /singbox/user/remove(阶段三),不靠全量对账推断。
                def _keep(u):
                    nm = str(u.get("name") or "")
                    return nm in desired or nm in SB_SYNC_KEEP or nm.startswith("ms-")
                kept = [u for u in users if _keep(u)]
                if len(kept) != len(users):
                    removed += len(users) - len(kept); ib["users"] = kept; changed = True
        # 分级限速:按 tier 维护 route 打标规则(与用户对账合并,只 reload 一次)
        if _sync_tier_routing(cfg, desired):
            changed = True
        if changed:
            _sb_save_reload(cfg)
    return {"ok": True, "changed": changed, "desired": len(desired),
            "added": added, "updated": updated, "removed": removed, "paid": paid_n}


# ══════════════════════════════════════════════════════════════════════════
# 节点快照：主机资源(CPU/内存/磁盘/网卡上下行/负载) + sing-box 在线(clash_api)。
# 供 Oracle 控制机采集器每 1–2min 拉取、本地存快照(不写 Supabase,省免费额度)。
# clash_api 的 external_controller/secret 直接从 /etc/sing-box/config.json 读,无需额外配置;
# 未开 clash_api 的旧节点:singbox.available=false,主机指标照常返回。
# "24h 活跃"由 Oracle 侧对 online_users 名单滚动累计,节点无需存历史。
# ══════════════════════════════════════════════════════════════════════════
def _clash_conf():
    try:
        c = (_sb_load().get("experimental", {}) or {}).get("clash_api") or {}
        ec = c.get("external_controller")
        return (ec, c.get("secret") or "") if ec else None
    except Exception:
        return None

def _singbox_online() -> dict:
    conf = _clash_conf()
    if not conf:
        return {"available": False, "reason": "clash_api not enabled"}
    ec, secret = conf
    base = ec if str(ec).startswith("http") else f"http://{ec}"
    import urllib.request
    req = urllib.request.Request(base.rstrip("/") + "/connections")
    if secret:
        req.add_header("Authorization", f"Bearer {secret}")
    try:
        with urllib.request.urlopen(req, timeout=5) as r:
            data = _json.loads(r.read())
    except Exception as e:
        return {"available": False, "error": str(e)[:160]}
    conns = data.get("connections") or []
    users, ips = set(), set()
    # Layer 2: 按 tier 拆在线。连接的 outbound chain 带 u-free-<name>/u-paid-<name>
    # (每用户限速 route 打标；旧共享档 direct-free/direct-paid 兼容期内也认),
    # 据此把【在线连接/在线IP】拆成 free/paid/other(节点自身+exempt+未路由)。clash 不给用户名,
    # 故按 tier 统计(名单维度=非 ms- 注入由 nonms_users 另行告警;精确到用户名需 v2ray_api gRPC,待办)。
    t_conns = {"free": 0, "paid": 0, "other": 0}
    t_ips = {"free": set(), "paid": set(), "other": set()}
    for c in conns:
        md = c.get("metadata") or {}
        if md.get("user"):
            users.add(md["user"])
        ip = md.get("sourceIP")
        if ip:
            ips.add(ip)
        chains = [str(ch) for ch in (c.get("chains") or [])]
        tier = "free" if any(ch.startswith("u-free-") for ch in chains) or "direct-free" in chains else \
               "paid" if any(ch.startswith("u-paid-") for ch in chains) or "direct-paid" in chains else "other"
        t_conns[tier] += 1
        if ip:
            t_ips[tier].add(ip)
    return {
        "available": True,
        "online_connections": len(conns),
        "online_users": len(users),
        "online_ips": len(ips),
        "online_by_tier": {k: {"conns": t_conns[k], "ips": len(t_ips[k])} for k in t_conns},
        "users": sorted(users),                 # 名单给 Oracle 累计 24h 活跃
        "upload_total": data.get("uploadTotal", 0),
        "download_total": data.get("downloadTotal", 0),
    }

def _singbox_user_count() -> int:
    try:
        for ib in _sb_load().get("inbounds", []):
            if ib.get("type") == "vless":
                return len(ib.get("users", []))
    except Exception:
        pass
    return 0

def _singbox_user_breakdown() -> dict:
    """vless 用户数拆分:total / 非 ms-(=外来注入,防白嫖硬信号)。"""
    total = nonms = 0
    try:
        for ib in _sb_load().get("inbounds", []):
            if ib.get("type") == "vless":
                for u in ib.get("users", []):
                    total += 1
                    if not str(u.get("name") or "").startswith("ms-"):
                        nonms += 1
                break
    except Exception:
        pass
    return {"total_users": total, "nonms_users": nonms}

@app.get("/node/snapshot")
def node_snapshot(_key: str = Security(verify_api_key)):
    """主机资源 + sing-box 在线 快照(Oracle 采集器用)。"""
    try:
        cpu = psutil.cpu_percent(interval=0.5)
        vm = psutil.virtual_memory()
        du = psutil.disk_usage("/")
        load = psutil.getloadavg()[0]
        with _bw_lock:
            tx, rx = _bw_mbps_tx, _bw_mbps_rx
        host = {
            "cpu_percent":    round(cpu, 1),
            "mem_percent":    round(vm.percent, 1),
            "mem_used_mb":    round(vm.used / 1048576),
            "mem_total_mb":   round(vm.total / 1048576),
            "disk_percent":   round(du.percent, 1),
            "net_tx_mbps":    round(tx, 2),
            "net_rx_mbps":    round(rx, 2),
            "load_1m":        round(load, 2),
            "cpu_count":      psutil.cpu_count() or 1,
            "uptime_seconds": int(time.time() - psutil.boot_time()),
        }
        return {
            "ts": datetime.utcnow().isoformat() + "Z",
            "host": host,
            "singbox": {**_singbox_online(), **_singbox_user_breakdown()},
        }
    except Exception as e:
        raise HTTPException(status_code=500, detail=str(e))
