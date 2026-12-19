#!/usr/bin/env bash
# setup-node.sh — MirrorSpeed 纯 sing-box 节点收敛安装脚本（替代 install.sh + 01/04/05/07/12 + ratelimit）
#
# 把历史十几个脚本收敛成一个【幂等】脚本。只装纯 sing-box 链路（reality + hy2 + 端口跳变），
# 不装 AWG / nginx / wstunnel。内置：内核/网络调优、sing-box 核心、管理 API(:8443)、
# nftables 加固(含 :8443 仅放 Oracle 收口)、分级限速、全量对账 agent、证书续期钩子。
#
# 架构见 docs/architecture-control-data-plane.md 与 docs/node-setup-convergence.md。
#
# ┌─ 前置条件（fresh 模式开跑前必须满足，否则多半卡在 certbot）───────────────┐
# │ 1. DNS A 记录已生效：--domain 指向本机公网 IP。certbot standalone 用 http-01  │
# │    验证，DNS 未指向本机会签发失败。脚本会探测，不符【只告警不拦】。          │
# │ 2. 全新 Ubuntu/Debian，root；:80 与 :443 空闲（纯净机默认就空；certbot 用     │
# │    :80，sing-box reality 占 :443）。残留 nginx/AWG/占用 443 会冲突。          │
# │ 3. 能出站访问 Supabase/Oracle(cms.mirrorspeed.com)/sing-box.app（装包+对账）。│
# │ 4. 仓库克隆到 /opt/mirrorspeed（ms-usersync/bandwidth 单元按此路径写死）。     │
# │ 关于 :8443：默认 --lockdown on → 入站只放 Oracle(141.147.9.60)+本机。注册到   │
# │    DB 后 Vercel 经 Oracle 中转下发(#4)，无需公网直连；SSH 端口自动探测放行(非 :22 如 22022 也安全)。    │
# │ 跑完：把打印的 INSERT SQL 贴到 Supabase 执行 → 本机 systemctl start           │
# │    ms-usersync.service 做首轮对账（注册前上游不认本节点密钥，首轮失败正常）。 │
# └──────────────────────────────────────────────────────────────────────────┘
#
# ┌─ mux + brutal 前置（强力模式 / 抗 GFW 丢包限速）──────────────────────────┐
# │ • smux / yamux / h2mux（多路复用）是 sing-box 用户态内置，【不需要任何额外包】。│
# │ • brutal（固定速率拥塞控制，无视丢包）需要内核模块 `brutal`（DKMS 编译）。     │
# │   客户端【和】服务端两端都要装；服务端缺模块时，带 brutal 的客户端会在         │
# │   "enable TCP Brutal: setsockopt ... TCP_CONGESTION brutal: no such file" 处    │
# │   连接失败（这正是 DK01 强力模式连不上的根因）。                                │
# │ • 本脚本 step 2 会自动装 brutal 模块（失败只告警不拦，退化为纯 mux 可用）。     │
# │ • 内核升级后需对新内核重编 DKMS；reboot 前后请复查 `modinfo brutal`。           │
# └──────────────────────────────────────────────────────────────────────────┘
#
# ┌─ SSH 收口（--ssh-lockdown，默认 off）─────────────────────────────────────┐
# │ on 时防火墙 SSH 端口只放 CMS/Oracle 跳板机(--oracle-ip)+ --ssh-allow 额外 IP，│
# │ 其余源在 nft 层直接 drop（握手前丢包，真正省 CPU、挡爆破）。                    │
# │ ⚠ 开启前必须先确保跳板机能 ProxyJump 进本节点，否则防火墙一生效即锁死全队！     │
# │   默认 off = 原行为（SSH 对世界开放 + 5/min 限速），fresh 直连装机不会自锁。    │
# └──────────────────────────────────────────────────────────────────────────┘
#
# 用法（root）：仓库需克隆到 /opt/mirrorspeed（单元文件按此路径写死）：
#   git clone <repo> /opt/mirrorspeed
#   # 全新装机：
#   sudo bash /opt/mirrorspeed/vpn/setup-node.sh --mode fresh \
#        --domain de03.tx.mirrorspeed.com --name DE03 --country DE \
#        --location Frankfurt --display "德国 法兰克福 03" --sort 30 --email admin@mirrorspeed.com
#   # 存量节点回填（不重生 reality 密钥、不动用户、只补收敛项）：
#   sudo bash /opt/mirrorspeed/vpn/setup-node.sh --mode existing --name DE02
#
# 关键开关：
#   --lockdown on|off   :8443 是否只放 Oracle(+本机)。默认 on（#1-C 已完成，中转层在 Oracle）。
#   --oracle-ip IP      Oracle 控制机 IP（白名单来源）。默认 141.147.9.60。
#   --hop-min/--hop-max hy2 端口跳变段。默认 50000/60000（全网标准段）。
set -euo pipefail

[[ $EUID -ne 0 ]] && { echo "ERROR: 必须以 root 执行（sudo bash $0 ...）"; exit 1; }

# ── 默认值 ────────────────────────────────────────────────────────────────
MODE=""                 # fresh | existing
DOMAIN="" NODE_NAME="" COUNTRY="XX" LOCATION="Unknown" DISPLAY="" SORT="99"
EMAIL="admin@mirrorspeed.com"
REALITY_SNI="www.microsoft.com"
REALITY_PORT=443 HY2_PORT=18443
HOP_MIN=50000 HOP_MAX=60000
ORACLE_IP="141.147.9.60"
LOCKDOWN="on"
SSH_LOCKDOWN="off"     # on → SSH 端口只放 ORACLE_IP + SSH_ALLOW（见头部说明，开前须先通 ProxyJump）
SSH_ALLOW=""           # 额外放行 SSH 的源 IP，逗号分隔（break-glass / 第二台跳板机）
PORTAL_URL="https://mirrorspeed.com"
ORACLE_USERS_URLS="https://cms.mirrorspeed.com/node/users"
FREE_RATE="4mbit" PAID_RATE="20mbit"

SB_CONF="/etc/sing-box/config.json"
VPNAPI_DIR="/opt/mirrorspeed/vpn-api"
VENV_DIR="${VPNAPI_DIR}/venv"
ENV_FILE="${VPNAPI_DIR}/.env"
REPO_ROOT="/opt/mirrorspeed"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

C_G='\033[0;32m'; C_Y='\033[1;33m'; C_R='\033[0;31m'; C_C='\033[0;36m'; C_N='\033[0m'
info(){ echo -e "${C_G}[INFO]${C_N} $*"; }
warn(){ echo -e "${C_Y}[WARN]${C_N} $*"; }
err(){  echo -e "${C_R}[ERR ]${C_N} $*" >&2; }
step(){ echo; echo -e "${C_G}━━━ $* ━━━${C_N}"; }
# 仓库就在 /opt/mirrorspeed 时，资源文件的 src 与规范 dest 是同一文件，cp 会报 "same file" 并在
# set -e 下中断。cp_safe：同一文件(inode -ef)则跳过，否则正常复制。
cp_safe(){ if [ -e "$1" ] && [ -e "$2" ] && [ "$1" -ef "$2" ]; then :; else cp "$1" "$2"; fi; }

# ── 解析参数 ──────────────────────────────────────────────────────────────
while [[ $# -gt 0 ]]; do
  case "$1" in
    --mode) MODE="$2"; shift 2;;
    --domain) DOMAIN="$2"; shift 2;;
    --name) NODE_NAME="$2"; shift 2;;
    --country) COUNTRY="${2^^}"; shift 2;;
    --location) LOCATION="$2"; shift 2;;
    --display) DISPLAY="$2"; shift 2;;
    --sort) SORT="$2"; shift 2;;
    --email) EMAIL="$2"; shift 2;;
    --sni) REALITY_SNI="$2"; shift 2;;
    --hop-min) HOP_MIN="$2"; shift 2;;
    --hop-max) HOP_MAX="$2"; shift 2;;
    --oracle-ip) ORACLE_IP="$2"; shift 2;;
    --lockdown) LOCKDOWN="$2"; shift 2;;
    --ssh-lockdown) SSH_LOCKDOWN="$2"; shift 2;;
    --ssh-allow) SSH_ALLOW="$2"; shift 2;;
    --portal-url) PORTAL_URL="$2"; shift 2;;
    --free-rate) FREE_RATE="$2"; shift 2;;
    --paid-rate) PAID_RATE="$2"; shift 2;;
    -h|--help) grep -E '^#( |$)' "$0" | sed 's/^# \{0,1\}//'; exit 0;;
    *) err "未知参数: $1"; exit 1;;
  esac
done

[[ "$MODE" == "fresh" || "$MODE" == "existing" ]] || { err "必须指定 --mode fresh|existing"; exit 1; }
DISPLAY="${DISPLAY:-$NODE_NAME}"

# 由国家码生成国旗 emoji
emoji_from_cc(){ local cc="${1^^}"; [[ "$cc" =~ ^[A-Z][A-Z]$ && "$cc" != "XX" ]] || { printf '🏳️'; return; }
  python3 - "$cc" <<'PY'
import sys; cc=sys.argv[1]
sys.stdout.buffer.write(''.join(chr(0x1F1E6+ord(c)-ord('A')) for c in cc).encode())
PY
}

# ════════════════════════════════════════════════════════════════════════
step "0/10 preflight"
# ════════════════════════════════════════════════════════════════════════
OS_ID=$(. /etc/os-release; echo "$ID")
[[ "$OS_ID" == "ubuntu" || "$OS_ID" == "debian" ]] || { err "仅支持 Ubuntu/Debian，当前 $OS_ID"; exit 1; }
# IONOS/OVH 镜像常残留 cdrom 源，apt 会报错
grep -q '^deb.*cdrom' /etc/apt/sources.list 2>/dev/null && sed -i '/^deb.*cdrom/d' /etc/apt/sources.list || true
info "安装依赖 ..."
apt-get update -qq
apt-get install -y -qq curl ca-certificates jq python3 python3-venv python3-pip nftables certbot openssl iproute2 >/dev/null

# 仓库必须在 /opt/mirrorspeed（单元文件按此路径写死）
if [[ "$SCRIPT_DIR" != "$REPO_ROOT/vpn" ]]; then
  warn "脚本不在 $REPO_ROOT/vpn（当前 $SCRIPT_DIR）。单元文件按 /opt/mirrorspeed 写死路径，"
  warn "将把所需资源复制到规范路径；建议仓库克隆到 $REPO_ROOT。"
fi

# fresh 模式校验域名 + DNS
if [[ "$MODE" == "fresh" ]]; then
  [[ -n "$DOMAIN" && -n "$NODE_NAME" ]] || { err "fresh 模式必须 --domain 和 --name"; exit 1; }
  SERVER_IP=$(curl -fsSL --max-time 5 https://ipv4.icanhazip.com 2>/dev/null || curl -fsSL --max-time 5 https://api.ipify.org 2>/dev/null || echo "")
  DOMAIN_IP=$(getent hosts "$DOMAIN" | awk '{print $1; exit}' || echo "")
  if [[ -n "$SERVER_IP" && "$SERVER_IP" != "$DOMAIN_IP" ]]; then
    warn "DNS 未指向本机：$DOMAIN → ${DOMAIN_IP:-无}，本机 → $SERVER_IP。certbot 可能失败。"
  else
    info "DNS OK：$DOMAIN → $SERVER_IP"
  fi
  # :80/:443 占用探测（前置条件 2）——残留 nginx/其他占用会与 certbot(:80)/reality(:443) 冲突
  for p in 80 443; do
    if ss -tlnp 2>/dev/null | grep -q ":${p} "; then
      warn "端口 ${p} 已被占用（$(ss -tlnp 2>/dev/null | grep ":${p} " | grep -oE 'users:\(\("[^"]+' | head -1 | sed 's/.*"//'))：certbot(:80)/reality(:443) 可能冲突，确认是纯净机。"
    fi
  done
fi

# existing 模式：域名可从现有证书/配置推断
if [[ "$MODE" == "existing" && -z "$DOMAIN" ]]; then
  DOMAIN=$(ls /etc/letsencrypt/live/ 2>/dev/null | grep -E 'mirrorspeed\.com|mirrorquant\.com' | head -1 || true)
  [[ -n "$DOMAIN" ]] && info "existing：自动识别域名 $DOMAIN" || warn "existing：未识别到域名（证书模块会跳过）"
fi
WAN_IF=$(ip -4 route show default | awk '{print $5; exit}')
[[ -n "$WAN_IF" ]] || { err "无法确定 WAN 网卡"; exit 1; }
info "WAN 网卡=$WAN_IF  模式=$MODE  lockdown=$LOCKDOWN  oracle=$ORACLE_IP  hop=${HOP_MIN}-${HOP_MAX}"

# ════════════════════════════════════════════════════════════════════════
step "1/10 内核 / 网络 / conntrack 调优"
# ════════════════════════════════════════════════════════════════════════
MEM_MB=$(awk '/MemTotal/{print int($2/1024)}' /proc/meminfo)
CT_MAX=$(( MEM_MB * 256 )); (( CT_MAX < 65536 )) && CT_MAX=65536; (( CT_MAX > 1048576 )) && CT_MAX=1048576
CT_HASH=$(( CT_MAX / 4 ))
cat > /etc/sysctl.d/99-mirrorspeed.conf <<EOF
net.ipv4.ip_forward = 1
net.ipv6.conf.all.forwarding = 1
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
net.ipv4.tcp_fastopen = 3
net.ipv4.tcp_window_scaling = 1
net.ipv4.tcp_mtu_probing = 1
net.ipv4.tcp_tw_reuse = 1
net.ipv4.tcp_syncookies = 1
net.ipv4.tcp_keepalive_time = 600
net.core.rmem_max = 134217728
net.core.wmem_max = 134217728
net.ipv4.tcp_rmem = 4096 87380 134217728
net.ipv4.tcp_wmem = 4096 65536 134217728
net.ipv4.udp_rmem_min = 16384
net.ipv4.udp_wmem_min = 16384
net.core.netdev_max_backlog = 32768
fs.file-max = 1048576
net.core.somaxconn = 65535
net.ipv4.tcp_max_syn_backlog = 65535
net.ipv4.ip_local_port_range = 1024 65535
net.netfilter.nf_conntrack_max = ${CT_MAX}
net.ipv4.conf.all.log_martians = 0
EOF
# conntrack hashsize（低内存机默认过小→丢包，见 project_node_hardening_conntrack_ddos）
modprobe nf_conntrack 2>/dev/null || true
echo "options nf_conntrack hashsize=${CT_HASH}" > /etc/modprobe.d/nf_conntrack.conf
[[ -w /sys/module/nf_conntrack/parameters/hashsize ]] && echo "$CT_HASH" > /sys/module/nf_conntrack/parameters/hashsize 2>/dev/null || true
sysctl --system >/dev/null 2>&1 || true
# 文件描述符 + journald 限额
mkdir -p /etc/systemd/system.conf.d /etc/systemd/journald.conf.d
cat > /etc/systemd/system.conf.d/99-limits.conf <<'EOF'
[Manager]
DefaultLimitNOFILE=1048576
DefaultLimitNPROC=65535
EOF
cat > /etc/systemd/journald.conf.d/99-mirrorspeed.conf <<'EOF'
[Journal]
SystemMaxUse=100M
RuntimeMaxUse=50M
Compress=yes
EOF
systemctl restart systemd-journald 2>/dev/null || true
# CPU governor performance（有则设）
command -v cpupower >/dev/null 2>&1 && cpupower frequency-set -g performance >/dev/null 2>&1 || true
info "sysctl 已加载：bbr/fq, conntrack_max=${CT_MAX}, hashsize=${CT_HASH}, nofile=1048576（部分参数 reboot 后全量生效）"

# ════════════════════════════════════════════════════════════════════════
step "2/10 安装 sing-box + 证书"
# ════════════════════════════════════════════════════════════════════════
if ! command -v sing-box >/dev/null; then
  info "安装 sing-box（官方 stable）..."
  bash <(curl -fsSL https://sing-box.app/install.sh) || { err "sing-box 安装失败"; exit 1; }
fi
info "sing-box: $(sing-box version | head -1)"

# ── tcp-brutal 内核模块（强力模式 brutal 拥塞控制）──────────────────────────
# mux(smux/yamux/h2mux) 是用户态内置无需装；brutal 需内核模块。服务端缺模块时带
# brutal 的客户端连接会失败（setsockopt TCP_CONGESTION brutal: no such file）。
# 失败只告警不拦（退化为纯 mux 仍可用），避免个别内核 DKMS 编译失败阻断整机安装。
if modinfo brutal >/dev/null 2>&1 || [[ -d /sys/module/brutal ]]; then
  info "tcp-brutal 模块已就绪（$(modinfo -F version brutal 2>/dev/null || echo '已加载')）"
else
  info "安装 tcp-brutal 内核模块（DKMS）..."
  if bash <(curl -fsSL https://tcp.hy2.sh/) >/dev/null 2>&1 && modprobe brutal 2>/dev/null; then
    echo brutal > /etc/modules-load.d/tcp-brutal.conf
    info "tcp-brutal 安装并加载成功，已设开机自载"
  else
    warn "tcp-brutal 安装/加载失败（内核=$(uname -r)）——强力模式将退化为纯 mux 无 brutal。"
    warn "  修复：确认 linux-headers-\$(uname -r) 可装；内核刚升级需先 reboot 再重跑本脚本。"
  fi
fi

CERT="" KEY=""
if [[ -n "$DOMAIN" ]]; then
  if [[ -d "/etc/letsencrypt/live/$DOMAIN" ]]; then
    info "复用已有证书 /etc/letsencrypt/live/$DOMAIN"
  elif [[ "$MODE" == "fresh" ]]; then
    info "certbot standalone 签发 $DOMAIN（需 DNS 指向本机 + :80 可达）..."
    certbot certonly --standalone -d "$DOMAIN" --email "$EMAIL" --agree-tos -n \
      --preferred-challenges http || { err "certbot 失败：确认 DNS 已生效且 :80 未被占用"; exit 1; }
  else
    FOUND=$(ls /etc/letsencrypt/live/ 2>/dev/null | grep -E 'mirrorspeed\.com|mirrorquant\.com' | head -1 || true)
    [[ -n "$FOUND" ]] && { DOMAIN="$FOUND"; info "existing：复用本机证书 $FOUND"; }
  fi
  CERT="/etc/letsencrypt/live/$DOMAIN/fullchain.pem"
  KEY="/etc/letsencrypt/live/$DOMAIN/privkey.pem"
fi
# 续期钩子：续期后重启 sing-box + vpn-api（hy2/vpn-api 读证书文件）
mkdir -p /etc/letsencrypt/renewal-hooks/deploy
cat > /etc/letsencrypt/renewal-hooks/deploy/restart-mirrorspeed.sh <<'HOOK'
#!/bin/bash
systemctl restart sing-box 2>/dev/null || true
systemctl restart vpn-api 2>/dev/null || true
HOOK
chmod +x /etc/letsencrypt/renewal-hooks/deploy/restart-mirrorspeed.sh

# ════════════════════════════════════════════════════════════════════════
step "3/10 sing-box 核心配置（reality + hy2 + 端口跳变 + clash_api）"
# ════════════════════════════════════════════════════════════════════════
mkdir -p /etc/sing-box
if [[ "$MODE" == "existing" && -f "$SB_CONF" ]]; then
  warn "existing 模式：检测到已有 $SB_CONF —— 【不重写】（绝不重生 reality 密钥 / 不动用户）。"
  # 仅读少量参数用于端口跳变/防火墙对齐；reality 密钥一律沿用 DB 现值，不输出 SQL。
  # 注意 jq 优先级：'.inbounds[]|select(..).listen_port // D' 会对【每个】inbound 应用 // 回退，
  # 多 inbound 时非匹配项也吐出 D → "443\n443"，带进 nft 会语法炸。用 [...][0] 先取数组首元素，
  # 回退只应用一次，保证单行输出。
  REALITY_PORT=$(jq -r '[.inbounds[]|select(.type=="vless").listen_port][0] // 443' "$SB_CONF" 2>/dev/null || echo 443)
  HY2_PORT=$(jq -r '[.inbounds[]|select(.type=="hysteria2").listen_port][0] // 18443' "$SB_CONF" 2>/dev/null || echo 18443)
else
  [[ -n "$CERT" && -f "$CERT" ]] || { err "无可用证书（$CERT），无法配置 hy2 TLS"; exit 1; }
  info "生成 reality 密钥对 / short_id / hy2 obfs / 测试凭证 ..."
  RK=$(sing-box generate reality-keypair)
  REALITY_PRIV=$(echo "$RK" | awk '/PrivateKey/{print $2}')
  REALITY_PBK=$(echo "$RK"  | awk '/PublicKey/{print $2}')
  REALITY_SID=$(sing-box generate rand --hex 8)
  HY2_OBFS=$(sing-box generate rand --hex 16 2>/dev/null || openssl rand -hex 16)
  TEST_UUID=$(sing-box generate uuid)
  TEST_HY2PW=$(sing-box generate rand --base64 12 2>/dev/null || openssl rand -base64 12)
  CLASH_SECRET=$(sing-box generate rand --hex 16 2>/dev/null || openssl rand -hex 16)
  cat > "$SB_CONF" <<JSON
{
  "log": { "level": "warn", "timestamp": true },
  "inbounds": [
    {
      "type": "hysteria2", "tag": "hy2-in",
      "listen": "::", "listen_port": ${HY2_PORT},
      "users": [ { "name": "test", "password": "${TEST_HY2PW}" } ],
      "obfs": { "type": "salamander", "password": "${HY2_OBFS}" },
      "tls": { "enabled": true, "alpn": ["h3"], "certificate_path": "${CERT}", "key_path": "${KEY}" }
    },
    {
      "type": "vless", "tag": "reality-in",
      "listen": "::", "listen_port": ${REALITY_PORT},
      "users": [ { "name": "test", "uuid": "${TEST_UUID}" } ],
      "multiplex": { "enabled": true, "padding": false, "brutal": { "enabled": true, "up_mbps": 100, "down_mbps": 100 } },
      "tls": {
        "enabled": true, "server_name": "${REALITY_SNI}",
        "reality": {
          "enabled": true,
          "handshake": { "server": "${REALITY_SNI}", "server_port": 443 },
          "private_key": "${REALITY_PRIV}", "short_id": ["${REALITY_SID}"]
        }
      }
    }
  ],
  "outbounds": [ { "type": "direct", "tag": "direct" } ],
  "experimental": {
    "clash_api": { "external_controller": "127.0.0.1:9090", "secret": "${CLASH_SECRET}" },
    "cache_file": { "enabled": true, "path": "cache.db" }
  }
}
JSON
  # 注：Layer-2「在线精确到用户名」需加 experimental.v2ray_api(StatsService)，属单独一轮，这里先不开。
  sing-box check -c "$SB_CONF" && info "sing-box 配置校验通过"
  systemctl enable sing-box >/dev/null 2>&1 || true
  systemctl restart sing-box; sleep 2
  systemctl is-active --quiet sing-box && info "sing-box 运行中" || { err "sing-box 未起来：journalctl -u sing-box"; exit 1; }
fi

# ════════════════════════════════════════════════════════════════════════
step "4/10 管理 API vpn-api(:8443, per-node 密钥, 直连 TLS)"
# ════════════════════════════════════════════════════════════════════════
# 注意：用仓库根的合并版 $REPO_ROOT/vpn-api/main.py（含 /singbox/users/sync + /node/snapshot），
# 不是 $SCRIPT_DIR/vpn-api/main.py（旧分叉，缺 users/sync，会让全量对账的本地 POST 404）。
# clone 到 /opt/mirrorspeed 时该文件本就在 $VPNAPI_DIR，cp_safe 同文件自动跳过。
MAIN_SRC="$REPO_ROOT/vpn-api/main.py"
[[ -f "$MAIN_SRC" ]] || { err "缺少 $MAIN_SRC（git pull 到含合并版 main.py 的版本）"; exit 1; }
grep -q 'singbox/users/sync' "$MAIN_SRC" || { err "$MAIN_SRC 缺 /singbox/users/sync 路由（分叉了？）"; exit 1; }
mkdir -p "$VPNAPI_DIR"
cp_safe "$MAIN_SRC" "$VPNAPI_DIR/main.py"; chmod 644 "$VPNAPI_DIR/main.py"
[[ -d "$VENV_DIR" ]] || python3 -m venv "$VENV_DIR"
"$VENV_DIR/bin/pip" install --quiet --upgrade pip >/dev/null 2>&1 || true
"$VENV_DIR/bin/pip" install --quiet fastapi "uvicorn[standard]" python-dotenv psutil

# 密钥：fresh 生成；existing 保留现有 .env 的（绝不换，换了要同步改 DB）
if [[ "$MODE" == "existing" && -f "$ENV_FILE" ]] && grep -q '^VPN_API_SECRET=' "$ENV_FILE"; then
  VPN_API_SECRET=$(grep -m1 '^VPN_API_SECRET=' "$ENV_FILE" | cut -d= -f2-)
  info "existing：保留现有 VPN_API_SECRET（不轮换）"
else
  VPN_API_SECRET="${VPN_API_SECRET:-$(openssl rand -hex 32)}"
fi
# 写 .env（含 PORTAL_URL + ORACLE_USERS_URLS，node-usersync 会读）
cat > "$ENV_FILE" <<EOF
VPN_API_SECRET=${VPN_API_SECRET}
PORTAL_URL=${PORTAL_URL}
ORACLE_USERS_URLS=${ORACLE_USERS_URLS}
EOF
chmod 600 "$ENV_FILE"

if [[ -n "$CERT" && -f "$CERT" ]]; then
  UVICORN="--host 0.0.0.0 --port 8443 --ssl-certfile ${CERT} --ssl-keyfile ${KEY}"
  LDESC="0.0.0.0:8443 TLS($DOMAIN)"
else
  warn "无证书，vpn-api 暂以 http://127.0.0.1:8443 启动（补证书后重跑本脚本）"
  UVICORN="--host 127.0.0.1 --port 8443"; LDESC="127.0.0.1:8443 http(临时)"
fi
cat > /etc/systemd/system/vpn-api.service <<UNIT
[Unit]
Description=MirrorSpeed VPN Management API
After=network.target
[Service]
Type=simple
User=root
WorkingDirectory=${VPNAPI_DIR}
EnvironmentFile=${ENV_FILE}
ExecStart=${VENV_DIR}/bin/uvicorn main:app ${UVICORN}
Restart=always
RestartSec=3
[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable --now vpn-api >/dev/null 2>&1 || true
systemctl restart vpn-api; sleep 2
systemctl is-active --quiet vpn-api && info "vpn-api 运行中（$LDESC）" || { err "vpn-api 未起来：journalctl -u vpn-api"; exit 1; }

# ════════════════════════════════════════════════════════════════════════
step "5/10 nftables 防火墙加固（enterprise-fw，含 :8443 收口）"
# ════════════════════════════════════════════════════════════════════════
# :8443 规则：lockdown=on 时仅放 Oracle IP（本机经 iif lo accept 已覆盖）；off 时放开但限速防爆破。
if [[ "$LOCKDOWN" == "on" ]]; then
  RULE_8443="tcp dport 8443 ip saddr ${ORACLE_IP} ct state new accept   # vpn-api: 仅 Oracle 141.147.9.60(本机走 iif lo)"
else
  RULE_8443="tcp dport 8443 ct state new limit rate 30/minute burst 20 packets accept   # vpn-api: 开放+限速防爆破"
fi
# SSH 端口自动探测：取 sshd 实际监听端口 + 当前会话端口（SSH_CONNECTION 第4段）。
# 关键：非 :22 节点（如 SG02=22022）若只放 :22，policy drop 会在防火墙生效后把 SSH 锁死。
SSH_PORTS=$( { sshd -T 2>/dev/null | awk '/^port /{print $2}'; printf '%s\n' "${SSH_CONNECTION##* }"; } | grep -E '^[0-9]+$' | sort -un )
[[ -z "$SSH_PORTS" ]] && SSH_PORTS=22
# SSH 收口：on 时只放 CMS/Oracle 跳板机 + --ssh-allow（握手前 drop，省 CPU 挡爆破）；
# off 时对世界开放 + 5/min 限速（原行为，fresh 直连装机不自锁）。
if [[ "$SSH_LOCKDOWN" == "on" ]]; then
  SSH_SADDR="$ORACLE_IP"; [[ -n "$SSH_ALLOW" ]] && SSH_SADDR="${SSH_SADDR}, ${SSH_ALLOW}"
  SSH_MATCH="ip saddr { ${SSH_SADDR} } ct state new accept"
  warn "SSH 收口已开：仅放行 { ${SSH_SADDR} }。确认跳板机能 ProxyJump 进本机，否则防火墙生效即锁死！"
else
  SSH_MATCH="ct state new limit rate 5/minute burst 10 packets accept"
fi
SSH_RULES=""
for _p in $SSH_PORTS; do
  SSH_RULES="${SSH_RULES}        tcp dport ${_p} ${SSH_MATCH}
"
done
info "SSH 放行端口（自动探测）：$(echo $SSH_PORTS | tr '\n' ' ')  收口=${SSH_LOCKDOWN}"

cat > /etc/nftables.conf <<NFT
#!/usr/sbin/nft -f
flush ruleset

table inet enterprise-fw {
    set tcp443_connlimit { type ipv4_addr; flags dynamic; }

    chain input {
        type filter hook input priority filter; policy drop;

        iif lo accept
        ct state established,related accept
        ct state invalid drop

        ip  protocol icmp icmp type { echo-request, echo-reply, destination-unreachable, time-exceeded } accept
        ip6 nexthdr ipv6-icmp accept

        # SSH 运维（自动探测端口，限速防爆破）
${SSH_RULES}

        # HTTP 80（certbot 续期 http-01；standalone 续期窗口要用）
        tcp dport 80 ct state new accept

        # Reality 443（per-IP 并发上限 100，宽松，避免误伤 CGNAT；重度洪水另由 ms_ddos 处理）
        tcp dport ${REALITY_PORT} ct state new add @tcp443_connlimit { ip saddr ct count over 100 } drop
        tcp dport ${REALITY_PORT} ct state new accept

        # 管理 API :8443（收口）
        ${RULE_8443}

        # hy2 固定监听 + 端口跳变段（经 ms_singbox 的 nat redirect 汇聚到 :${HY2_PORT}）
        udp dport ${HY2_PORT} accept
        udp dport ${HOP_MIN}-${HOP_MAX} accept

        drop
    }

    chain forward {
        type filter hook forward priority filter; policy drop;
        ct state established,related accept
    }

    chain output {
        type filter hook output priority filter; policy accept;
    }
}

# hy2 端口跳变 redirect（表 ms_singbox，见 step 6）。直接 include 进主 conf：
# 这样将来任何 reload（lockdown 翻转 / 手动 nft -f）即便带 flush ruleset，也会
# 连同本表一起重建——根治「flush 冲掉 ms_singbox 后无人补回 → hy2 快速模式全线
# 不通」的历史事故（ms-singbox-nft.service 只在开机/手动 restart 时补，挡不住中途 reload）。
include "/etc/sing-box/nftables.nft"
NFT
# include 的目标文件在 step 6 才写；首次校验/加载时先放占位空文件，避免 nft 报「文件不存在」。
mkdir -p /etc/sing-box
[ -f /etc/sing-box/nftables.nft ] || printf '#!/usr/sbin/nft -f\n' > /etc/sing-box/nftables.nft
nft -c -f /etc/nftables.conf && info "nftables 语法校验通过"
nft -f /etc/nftables.conf
systemctl enable --now nftables >/dev/null 2>&1 || true

# ════════════════════════════════════════════════════════════════════════
step "6/10 hy2 端口跳变 nat redirect（独立表 ms_singbox，幂等）"
# ════════════════════════════════════════════════════════════════════════
# 开头 add+delete 预建空表再删，保证 nft -f 幂等：单独 restart ms-singbox-nft 不会重复累加 redirect。
# 【多 IP 网卡坑】裸 redirect 改投「网卡主地址」；若客户端拨入的是本机次地址，
# 回包源地址与 conntrack 记录失配 → 不做反向 NAT → 回包源端口不变 → 客户端 NAT 丢包，
# 表现为「快速模式已连接但无流量」(ES01 双公网 IP 实踩)。域名 A 记录是本机地址时
# 用显式 dnat 到该地址；公网 IP 不在本机的 NAT 后置机型仍用 redirect。
DNAT_IP=$(dig +short "${DOMAIN}" A 2>/dev/null | tail -1 || true)
if [[ -n "${DNAT_IP}" ]] && ip -4 addr show | grep -q "inet ${DNAT_IP}/"; then
    HOP_NAT_RULE="udp dport ${HOP_MIN}-${HOP_MAX} dnat ip to ${DNAT_IP}:${HY2_PORT}"
    info "显式 dnat ip to ${DNAT_IP}:${HY2_PORT}（多公网 IP 防 un-nat 失配）"
else
    HOP_NAT_RULE="udp dport ${HOP_MIN}-${HOP_MAX} redirect to :${HY2_PORT}"
fi
cat > /etc/sing-box/nftables.nft <<NFT
#!/usr/sbin/nft -f
add table inet ms_singbox
delete table inet ms_singbox
table inet ms_singbox {
    chain prerouting {
        type nat hook prerouting priority -100; policy accept;
        ${HOP_NAT_RULE}
    }
}
NFT
nft -f /etc/sing-box/nftables.nft
cat > /etc/systemd/system/ms-singbox-nft.service <<'UNIT'
[Unit]
Description=MirrorSpeed sing-box nftables (hy2 port-hopping redirect)
After=network.target nftables.service
Wants=nftables.service
PartOf=nftables.service
[Service]
Type=oneshot
ExecStart=/usr/sbin/nft -f /etc/sing-box/nftables.nft
RemainAfterExit=yes
[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable --now ms-singbox-nft >/dev/null 2>&1 || true
info "端口跳变 ${HOP_MIN}-${HOP_MAX} → :${HY2_PORT} 已就绪"

# ════════════════════════════════════════════════════════════════════════
step "7/10 分级限速（ms-singbox-bandwidth，fail-open）"
# ════════════════════════════════════════════════════════════════════════
cp_safe "$SCRIPT_DIR/ratelimit/ms-singbox-bandwidth.sh" "$REPO_ROOT/ms-singbox-bandwidth.sh"
chmod +x "$REPO_ROOT/ms-singbox-bandwidth.sh"
install -m0644 "$SCRIPT_DIR/ratelimit/ms-singbox-bandwidth.service" /etc/systemd/system/ms-singbox-bandwidth.service
install -m0644 "$SCRIPT_DIR/ratelimit/ms-singbox-bandwidth.timer"   /etc/systemd/system/ms-singbox-bandwidth.timer
mkdir -p /etc/mirrorspeed
cat > /etc/mirrorspeed/bandwidth.env <<EOF
FREE_RATE=${FREE_RATE}
PAID_RATE=${PAID_RATE}
EOF
systemctl daemon-reload
systemctl enable --now ms-singbox-bandwidth.timer >/dev/null 2>&1 || true
systemctl restart ms-singbox-bandwidth 2>/dev/null || true
info "限速：DB 驱动(get_ratelimit_config)，当前 free=${FREE_RATE} paid=${PAID_RATE}（act_connmark 不可用则 fail-open 不限速）"
# ── 清掉老 AWG 限速（ms-ratelimit.timer on awg0）：TC+HTB 是唯一限速方案 ──
if systemctl list-unit-files ms-ratelimit.timer 2>/dev/null | grep -q ms-ratelimit; then
  systemctl disable --now ms-ratelimit.timer >/dev/null 2>&1 || true
  systemctl stop ms-ratelimit.service >/dev/null 2>&1 || true
  rm -f /etc/systemd/system/ms-ratelimit.{service,timer} /usr/local/bin/ms-ratelimit-sync.py /etc/mirrorspeed/ratelimit.env
  systemctl daemon-reload
  iptables -t mangle -D POSTROUTING -o awg0 -m set --match-set ms_free dst -j MARK --set-mark 0x1 2>/dev/null || true
  iptables -t mangle -D POSTROUTING -o awg0 -m set --match-set ms_paid dst -j MARK --set-mark 0x2 2>/dev/null || true
  tc qdisc del dev awg0 root 2>/dev/null || true
  ipset destroy ms_free 2>/dev/null || true; ipset destroy ms_paid 2>/dev/null || true
  info "已移除老 AWG 限速（ms-ratelimit + awg0 HTB + ipset）"
fi

# ════════════════════════════════════════════════════════════════════════
step "8/10 全量对账 agent（ms-usersync.timer，每 10min 从 Oracle 拉名单）"
# ════════════════════════════════════════════════════════════════════════
mkdir -p "$REPO_ROOT/vpn"
cp_safe "$SCRIPT_DIR/node-usersync.sh" "$REPO_ROOT/vpn/node-usersync.sh"; chmod +x "$REPO_ROOT/vpn/node-usersync.sh"
install -m0644 "$SCRIPT_DIR/ms-usersync.service" /etc/systemd/system/ms-usersync.service
install -m0644 "$SCRIPT_DIR/ms-usersync.timer"   /etc/systemd/system/ms-usersync.timer
systemctl daemon-reload
systemctl enable --now ms-usersync.timer >/dev/null 2>&1 || true
info "触发首次对账（注册到 DB 之前上游不认本节点密钥，首轮可能失败，属正常）..."
systemctl start ms-usersync.service 2>/dev/null || true
sleep 2
journalctl -u ms-usersync.service -n 4 --no-pager 2>/dev/null | sed 's/^/    /' || true

# ════════════════════════════════════════════════════════════════════════
step "9/10 重载端口跳变 + 限速（防 enterprise-fw 的 flush ruleset 清掉它们）"
# ════════════════════════════════════════════════════════════════════════
# /etc/nftables.conf 带 flush ruleset，上面 enable nftables 已清掉 ms_singbox/msbw → 补回。
systemctl restart ms-singbox-nft 2>/dev/null || true
systemctl restart ms-singbox-bandwidth 2>/dev/null || true
nft list table inet ms_singbox >/dev/null 2>&1 && info "ms_singbox redirect 已恢复" || warn "ms_singbox 未恢复，检查 ms-singbox-nft"

# ════════════════════════════════════════════════════════════════════════
step "10/10 自检 + 注册信息"
# ════════════════════════════════════════════════════════════════════════
P=0;F=0; chk(){ local l="$1"; shift; if "$@" &>/dev/null; then info "PASS $l"; P=$((P+1)); else err "FAIL $l"; F=$((F+1)); fi; }
chk "sing-box 运行"        systemctl is-active --quiet sing-box
chk "vpn-api 运行"         systemctl is-active --quiet vpn-api
chk "vpn-api 合并版(users/sync)" bash -c "grep -q 'singbox/users/sync' '$VPNAPI_DIR/main.py'"
chk "nftables 已加载"      bash -c 'nft list table inet enterprise-fw >/dev/null'
chk "ms_singbox redirect"  bash -c 'nft list table inet ms_singbox >/dev/null'
chk "BBR"                  bash -c '[[ $(sysctl -n net.ipv4.tcp_congestion_control) == bbr ]]'
chk "ms-usersync.timer"    systemctl is-active --quiet ms-usersync.timer
chk "vpn-api 本地可达"     bash -c 'curl -sk --max-time 5 -o /dev/null https://127.0.0.1:8443/healthz || curl -sk --max-time 5 -o /dev/null https://127.0.0.1:8443/health'
if [[ "$LOCKDOWN" == "on" ]]; then
  info "注意：:8443 已收口到仅 Oracle($ORACLE_IP)+本机。注册到 DB 后，Vercel 经 Oracle 中转下发，不走公网直连。"
fi

FLAG=$(emoji_from_cc "$COUNTRY")
API_URL="https://${DOMAIN}:8443"
echo
if [[ "$MODE" == "fresh" ]]; then
# 把注册 SQL 持久化到文件（含密钥，chmod600）。ssh 中途断开/终端编码炸了也能回取：
#   sudo cat $VPNAPI_DIR/.register.sql    （勿提交 git / 勿贴进公开渠道）
REG_SQL="$VPNAPI_DIR/.register.sql"
cat > "$REG_SQL" <<SQLOUT
INSERT INTO vpn_servers
  (name, display_name, country_code, flag_emoji, location, is_active, sort_order,
   endpoint, port, public_key, api_url, api_secret,
   sb_enabled, awg_enabled,
   reality_pbk, reality_sid, reality_sni, reality_port,
   hy2_port, hy2_obfs, hy2_hop_min, hy2_hop_max)
VALUES
  ('${NODE_NAME}', '${DISPLAY}', '${COUNTRY}', '${FLAG}', '${LOCATION}', true, ${SORT},
   '${DOMAIN}', ${REALITY_PORT}, '', '${API_URL}', '${VPN_API_SECRET}',
   true, false,
   '${REALITY_PBK}', '${REALITY_SID}', '${REALITY_SNI}', ${REALITY_PORT},
   ${HY2_PORT}, '${HY2_OBFS}', ${HOP_MIN}, ${HOP_MAX});
SQLOUT
chmod 600 "$REG_SQL"
info "注册 SQL 已写入 $REG_SQL（含密钥，chmod600）。回取：sudo cat $REG_SQL"
# stdout 只打印脱敏版（api_secret / 测试凭证 以占位符代替）。真值只在 $REG_SQL 里，避免被 ssh
# 流式日志/终端记录捕获。要粘进 Supabase 的完整 SQL 从文件取：sudo cat $REG_SQL
cat <<OUT
╔══════════════════ 注册到 Portal（完整 SQL 在节点：sudo cat $REG_SQL）══════════════════╗
INSERT INTO vpn_servers
  (name, display_name, country_code, flag_emoji, location, is_active, sort_order,
   endpoint, port, public_key, api_url, api_secret,
   sb_enabled, awg_enabled,
   reality_pbk, reality_sid, reality_sni, reality_port,
   hy2_port, hy2_obfs, hy2_hop_min, hy2_hop_max)
VALUES
  ('${NODE_NAME}', '${DISPLAY}', '${COUNTRY}', '${FLAG}', '${LOCATION}', true, ${SORT},
   '${DOMAIN}', ${REALITY_PORT}, '', '${API_URL}', '<API_SECRET — 见 '"$REG_SQL"'>',
   true, false,
   '${REALITY_PBK}', '${REALITY_SID}', '${REALITY_SNI}', ${REALITY_PORT},
   ${HY2_PORT}, '<HY2_OBFS — 见 '"$REG_SQL"'>', ${HOP_MIN}, ${HOP_MAX});
╚════════════════════════════════════════════════════════════════════════════════╝

  测试凭证（手动验证用，含密钥 → 不打印到 stdout；需要时查：VLESS UUID 在 /etc/sing-box/config.json，hy2 测试密码同）
  自检：${P} 通过 / ${F} 失败
  ⚠ $REG_SQL 含密钥：复制到安全处、勿提交 git、勿贴进公开渠道。
OUT
else
cat <<OUT
  existing 回填完成（reality 密钥/用户未动）。自检：${P} 通过 / ${F} 失败。
  若 DB 里本节点 api_url 不是 ${API_URL}（:8443 直连、无尾斜杠），请核对修正。
OUT
fi

[[ $F -gt 0 ]] && { err "$F 项自检失败，见上方日志"; exit 1; }
info "完成。注册到 DB 后在本机跑一次：systemctl start ms-usersync.service && journalctl -u ms-usersync -n6 --no-pager"
exit 0
