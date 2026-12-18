#!/usr/bin/env bash
# 04-singbox-setup.sh — sing-box 多协议服务端(阶段1:hy2 + vless-reality)
# 适用：全新干净主机试点(如 us02.dedione.mirrorspeed.com)，不与旧 nginx/AWG 混部。
# 对应 docs/singbox-migration.md。
#
# 做了什么：
#   - 安装 sing-box + certbot
#   - certbot 签 hy2 的 TLS 证书(standalone/80)
#   - 生成 Reality 密钥对/short_id、hy2 obfs 密码、一个「测试用户」凭证
#   - 写 sing-box 服务端配置：hysteria2(UDP) + vless+reality(TCP 443)
#   - iptables 把 UDP 30000-49999 DNAT 到 hy2 固定端口(端口跳跃)
#   - 放行防火墙、起 systemd 服务
#   - 打印需要写回 Supabase vpn_servers 的参数 + 一个可直接测试的客户端信息
#
# 用法(root)：
#   sudo DOMAIN=us02.dedione.mirrorspeed.com EMAIL=admin@mirrorspeed.com bash 04-singbox-setup.sh
# 可选覆盖：REALITY_SNI(默认 www.microsoft.com) HY2_PORT(默认 18443)
#   NODE_NAME=<vpn_servers.name>  → 结尾生成的 SQL 自动填好 WHERE，直接粘贴即可
#   存量节点升级(推荐,老客户端零影响)：
#     NGINX_FALLBACK=1 HOP_MIN=50000 HOP_MAX=60000 NODE_NAME=german01 \
#       DOMAIN=<该节点域名> bash vpn/04-singbox-setup.sh
#     (Reality 占 443 并把非 Reality 流量回落给本机 nginx → 老客户端健康探测/强力/vpn-api 照常)
set -euo pipefail
[[ $EUID -ne 0 ]] && { echo "请用 root 运行：sudo bash $0"; exit 1; }

DOMAIN="${DOMAIN:?必须设置 DOMAIN，如 us02.dedione.mirrorspeed.com}"
EMAIL="${EMAIL:-admin@mirrorspeed.com}"
REALITY_SNI="${REALITY_SNI:-www.microsoft.com}"   # 伪装目标(国内可达、TLS1.3、非自有大站)
HS_SERVER="${REALITY_SNI}"; HS_PORT=443           # Reality handshake/fallback 目标(默认外部大站)
# Reality 监听端口。干净节点默认 443;存量节点为不碰 nginx(保老客户端健康探测/强力/vpn-api)，
# 传 REALITY_PORT=8444 之类的非 443 端口，并【不要】传 STOP_NGINX。
REALITY_PORT="${REALITY_PORT:-443}"
HY2_PORT="${HY2_PORT:-18443}"                      # hy2 固定监听 UDP 端口
# 端口跳跃范围。干净节点默认 30000-49999；存量节点(AWG 已占 30000-49999)升级时
# 必须传不重叠的范围，如 HOP_MIN=50000 HOP_MAX=60000，否则与 AWG 端口跳跃撞车。
HOP_MIN="${HOP_MIN:-30000}"; HOP_MAX="${HOP_MAX:-49999}"
SB_CONF="/etc/sing-box/config.json"

echo "==> [1/8] 安装 sing-box + certbot ..."
apt-get update -qq
apt-get install -y curl ca-certificates nftables certbot >/dev/null
# 官方仓库装 sing-box(stable)
if ! command -v sing-box >/dev/null; then
  bash <(curl -fsSL https://sing-box.app/install.sh) || {
    echo "✗ sing-box 官方安装脚本失败，请手动安装后重跑"; exit 1; }
fi
echo "    sing-box: $(sing-box version | head -1)"

echo "==> [2/8] 准备 hy2 的 TLS 证书..."
# Reality 不需要证书；hy2 需要。存量节点一般已有 *.mirrorspeed.com 证书 → 直接复用，
# 不再 certbot(certbot standalone 需 DNS 指向本机 + 80 可达，存量节点常不满足)。
if [[ ! -d "/etc/letsencrypt/live/${DOMAIN}" ]]; then
  FOUND=$(ls /etc/letsencrypt/live/ 2>/dev/null | grep 'mirrorspeed\.com' | head -1)
  if [[ -n "$FOUND" ]]; then
    echo "    传入 DOMAIN=${DOMAIN} 无证书，自动复用本机已有证书: ${FOUND}"
    DOMAIN="$FOUND"
  else
    echo "    本机无现成证书，certbot standalone 申请(需 DNS 指向本机 + 80 对公网开放)..."
    certbot certonly --standalone -d "${DOMAIN}" --email "${EMAIL}" \
      --agree-tos -n --preferred-challenges http-01
  fi
fi
CERT="/etc/letsencrypt/live/${DOMAIN}/fullchain.pem"
KEY="/etc/letsencrypt/live/${DOMAIN}/privkey.pem"
# 证书续期后自动重启 sing-box(hy2 读的是文件)
mkdir -p /etc/letsencrypt/renewal-hooks/deploy
cat > /etc/letsencrypt/renewal-hooks/deploy/restart-singbox.sh <<'HOOK'
#!/bin/bash
systemctl restart sing-box 2>/dev/null || true
HOOK
chmod +x /etc/letsencrypt/renewal-hooks/deploy/restart-singbox.sh

# 存量节点升级(NGINX_FALLBACK=1):一步到位、老客户端零影响。
# 把 nginx 从公网 443 挪到本机 127.0.0.1:8080;Reality 占 443,并把「非 Reality 的流量」
# (老客户端健康探测 / wstunnel 强力 / vpn-api 这些普通 HTTPS)透明回落给本机 nginx。
# 于是:新客户端走 Reality；老客户端经 Reality 回落到 nginx,健康探测/强力/vpn-api 全部照常。
# vpn-api、api_url、api_secret 都不用改。
if [[ "${NGINX_FALLBACK:-0}" == "1" ]]; then
  echo "==> [2.5/8] NGINX_FALLBACK:nginx 443 → 127.0.0.1:8080，Reality 回落给它(老客户端零影响)..."
  # -R 跟随 sites-enabled 里的符号链接;|| true 防止 grep 无匹配时触发 set -e 无声退出
  SITE=$(grep -Rl 'listen 443 ssl' /etc/nginx/sites-enabled/ /etc/nginx/conf.d/ /etc/nginx/nginx.conf 2>/dev/null | head -1 || true)
  if [[ -z "$SITE" ]]; then
    # 幂等:上次可能已把 443→8080(重跑本脚本，或先前误用别的域名跑过)。已有 8080 回落即视为就绪，
    # 跳过搬迁，继续往下用 HK01/本节点参数重写 sing-box 配置(覆盖旧 reality 密钥/SNI)。
    if grep -Rlq 'listen 127.0.0.1:8080 ssl' /etc/nginx/sites-enabled/ /etc/nginx/conf.d/ /etc/nginx/nginx.conf 2>/dev/null; then
      echo "    nginx 已在 127.0.0.1:8080(上次已搬迁)，跳过搬迁。"
    else
      echo "✗ 未找到 nginx 的 443 配置,无法回落。确认本机有 nginx 且监听 443。"; exit 1
    fi
  else
    SITE=$(readlink -f "$SITE")   # sites-enabled 多为符号链接,解析成真实文件(sites-available)再改
    echo "    改写 nginx 配置文件: ${SITE}"
    sed -i 's/listen 443 ssl[^;]*;/listen 127.0.0.1:8080 ssl;/' "$SITE"
    sed -i '/listen \[::\]:443 ssl/d' "$SITE"
    nginx -t && systemctl reload nginx || { echo "✗ nginx 改 8080 后校验失败,看 nginx -t"; exit 1; }
    echo "    nginx 已在 127.0.0.1:8080;Reality(443)将把非认证流量回落给它。"
  fi
  HS_SERVER="127.0.0.1"; HS_PORT=8080
  REALITY_SNI="${DOMAIN}"   # 回落给本机 nginx → 用本节点自己的证书 → SNI 用本域名
fi

echo "==> [3/8] 生成 Reality 密钥 / short_id / hy2 obfs / 测试凭证 ..."
RK=$(sing-box generate reality-keypair)
REALITY_PRIV=$(echo "$RK" | awk '/PrivateKey/{print $2}')
REALITY_PBK=$(echo "$RK"  | awk '/PublicKey/{print $2}')
REALITY_SID=$(sing-box generate rand --hex 8)
# obfs 用 hex(URL 安全,避免 /+= 在分享链接里被编码搞挂)
HY2_OBFS=$(sing-box generate rand --hex 16 2>/dev/null || openssl rand -hex 16)
# 测试用户(供你先用 sing-box/v2ray 客户端验证；正式按用户发凭证由 vpn-api 负责)
TEST_UUID=$(sing-box generate uuid)
TEST_HY2PW=$(sing-box generate rand --base64 12 2>/dev/null || openssl rand -base64 12)
# clash_api(仅 127.0.0.1)：vpn-api /node/snapshot 据此数实时在线;secret 由 vpn-api 从本配置自取。
CLASH_SECRET=$(sing-box generate rand --hex 16 2>/dev/null || openssl rand -hex 16)

echo "==> [4/8] 写 sing-box 服务端配置 ${SB_CONF} ..."
mkdir -p /etc/sing-box
cat > "${SB_CONF}" <<JSON
{
  "log": { "level": "warn", "timestamp": true },
  "inbounds": [
    {
      "type": "hysteria2",
      "tag": "hy2-in",
      "listen": "::",
      "listen_port": ${HY2_PORT},
      "users": [ { "name": "test", "password": "${TEST_HY2PW}" } ],
      "obfs": { "type": "salamander", "password": "${HY2_OBFS}" },
      "tls": {
        "enabled": true,
        "alpn": ["h3"],
        "certificate_path": "${CERT}",
        "key_path": "${KEY}"
      }
    },
    {
      "type": "vless",
      "tag": "reality-in",
      "listen": "::",
      "listen_port": ${REALITY_PORT},
      "users": [ { "name": "test", "uuid": "${TEST_UUID}" } ],
      "tls": {
        "enabled": true,
        "server_name": "${REALITY_SNI}",
        "reality": {
          "enabled": true,
          "handshake": { "server": "${HS_SERVER}", "server_port": ${HS_PORT} },
          "private_key": "${REALITY_PRIV}",
          "short_id": ["${REALITY_SID}"]
        }
      }
    }
  ],
  "outbounds": [ { "type": "direct", "tag": "direct" } ],
  "experimental": {
    "clash_api": { "external_controller": "127.0.0.1:9090", "secret": "${CLASH_SECRET}" }
  }
}
JSON
sing-box check -c "${SB_CONF}" && echo "    配置校验通过"

echo "==> [5/8] nftables：UDP ${HOP_MIN}-${HOP_MAX} 重定向到 hy2 ${HY2_PORT}(端口跳跃)..."
# 独立 table(inet ms_singbox)，不碰现有/将来的 05-nftables 主规则集。
# redirect = 本机 DNAT；客户端在 30000-49999 间跳跃，统一重定向到固定监听端口。
# 【多 IP 网卡坑】裸 redirect 改投「网卡主地址」；若客户端拨入的是本机次地址，
# 回包源地址与 conntrack 记录失配 → 不做反向 NAT → 回包源端口不变 → 客户端 NAT 丢包，
# 表现为「快速模式已连接但无流量」(ES01 双公网 IP 实踩)。域名 A 记录是本机地址时
# 用显式 dnat 到该地址；公网 IP 不在本机的 NAT 后置机型(FRA01)仍用 redirect。
DNAT_IP=$(dig +short "${DOMAIN}" A 2>/dev/null | tail -1 || true)
if [[ -n "${DNAT_IP}" ]] && ip -4 addr show | grep -q "inet ${DNAT_IP}/"; then
    HOP_NAT_RULE="udp dport ${HOP_MIN}-${HOP_MAX} dnat ip to ${DNAT_IP}:${HY2_PORT}"
    echo "    显式 dnat ip to ${DNAT_IP}:${HY2_PORT}（多公网 IP 防 un-nat 失配）"
else
    HOP_NAT_RULE="udp dport ${HOP_MIN}-${HOP_MAX} redirect to :${HY2_PORT}"
fi
cat > /etc/sing-box/nftables.nft <<NFT
table inet ms_singbox {
    chain prerouting {
        type nat hook prerouting priority -100; policy accept;
        ${HOP_NAT_RULE}
    }
}
NFT
nft -f /etc/sing-box/nftables.nft
# 持久化：开机加载(不写 /etc/nftables.conf，避免与主规则集冲突)
cat > /etc/systemd/system/ms-singbox-nft.service <<'UNIT'
[Unit]
Description=MirrorSpeed sing-box nftables (hy2 port-hopping redirect)
After=network.target nftables.service
Wants=nftables.service
# nftables 一重启(其 /etc/nftables.conf 带 flush ruleset，会清掉本重定向)就跟着重跑本服务，
# 自动把 hy2 端口跳跃重定向补回——否则重跑 05/重载防火墙后快速模式连上却没数据、几十秒断一次。
PartOf=nftables.service
[Service]
Type=oneshot
ExecStart=/usr/sbin/nft -f /etc/sing-box/nftables.nft
RemainAfterExit=yes
[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable ms-singbox-nft.service >/dev/null 2>&1 || true

echo "==> [6/8] 放行防火墙 ..."
if command -v ufw >/dev/null && ufw status | grep -q active; then
  ufw allow 80/tcp >/dev/null; ufw allow ${REALITY_PORT}/tcp >/dev/null
  ufw allow ${HOP_MIN}:${HOP_MAX}/udp >/dev/null; ufw allow ${HY2_PORT}/udp >/dev/null
fi

echo "==> [7/8] 起 systemd 服务 ..."
systemctl enable sing-box >/dev/null 2>&1 || true
systemctl restart sing-box
sleep 2
systemctl is-active --quiet sing-box && echo "    sing-box 运行中" || { echo "✗ sing-box 未起来，看 journalctl -u sing-box"; exit 1; }

# 重启 vpn-api,确保 git pull 下来的合并版 main.py(带 /peers/ensure + /singbox/user/*)已加载。
# 【坑1】旧 main.py 没有 /peers/ensure → portal 调它得 405 → 短路 → singbox 凭证永不下发。
# 【坑2】存量节点的 vpn-api 多是老配置(07 脚本:uvicorn 明文 http + 只绑 127.0.0.1)，而
#        api_url=https://域名:8443 是直连 → portal 连不上(000)。这里用 drop-in 强制改成
#        「直接 TLS + 绑 0.0.0.0」，幂等(SG01 踩过:健康/ensure 全 000,就是这个原因)。
if systemctl cat vpn-api >/dev/null 2>&1; then   # 用 cat 判存在：避免 `list-unit-files|grep -q` 在 pipefail 下因 SIGPIPE(141) 误判为不存在而跳过本步
  echo "==> [7.5/8] 修正并重启 vpn-api(直连 TLS + 加载按需下发端点) ..."
  if [[ -f "$CERT" && -f "$KEY" ]]; then
    mkdir -p /etc/systemd/system/vpn-api.service.d
    cat > /etc/systemd/system/vpn-api.service.d/tls.conf <<DROPIN
[Service]
ExecStart=
ExecStart=/opt/mirrorspeed/vpn-api/venv/bin/uvicorn main:app --host 0.0.0.0 --port 8443 --ssl-certfile ${CERT} --ssl-keyfile ${KEY}
DROPIN
    systemctl daemon-reload
    echo "    已写入 vpn-api TLS drop-in(0.0.0.0:8443 + ${DOMAIN} 证书)"
  else
    echo "    WARN: 未找到 ${DOMAIN} 证书，跳过 vpn-api TLS 修正(portal 直连 8443 需 TLS)"
  fi
  systemctl restart vpn-api && sleep 2
  if systemctl is-active --quiet vpn-api; then
    CODE=$(curl -sk -o /dev/null -w '%{http_code}' -X POST https://127.0.0.1:8443/peers/ensure \
             -H 'content-type: application/json' -d '{}' 2>/dev/null || echo 000)
    if [[ "$CODE" == "405" ]]; then
      echo "    ✗ vpn-api 返回 405：/peers/ensure 缺失(main.py 不是合并版)。git pull 到含该端点的版本后重跑。"
    elif [[ "$CODE" == "000" ]]; then
      echo "    ✗ vpn-api 连不上(000)：多半 TLS/绑定没生效，看 journalctl -u vpn-api 与 ss -ltnp|grep 8443。"
    else
      echo "    vpn-api 运行中，直连 TLS /peers/ensure 就绪(HTTP ${CODE}，401/403/422 均正常)"
    fi
  else
    echo "    ✗ vpn-api 未起来，看 journalctl -u vpn-api"
  fi
fi

# [7.8/8] 阶段二:装节点全量对账 agent(ms-usersync.timer,每10min) + clash_api/snapshot 监控冒烟。
# 幂等;失败不致命(不影响 VPN 连接,可稍后单独重跑 12-usersync-setup.sh)。
USERSYNC_SH="$(cd "$(dirname "$0")" && pwd)/12-usersync-setup.sh"
if [[ -f "$USERSYNC_SH" ]]; then
  PORTAL_URL="${PORTAL_URL:-}" bash "$USERSYNC_SH" || echo "    WARN: 对账 agent 安装失败,稍后重跑 bash vpn/12-usersync-setup.sh"
else
  echo "    WARN: 12-usersync-setup.sh 缺失,跳过阶段二对账 agent(git pull 后重跑)"
fi

# 自动读本机 vpn-api 的真实 api_secret(避免手填占位符)；NODE_NAME 为 vpn_servers.name。
API_SECRET=$(grep -m1 '^VPN_API_SECRET=' /opt/mirrorspeed/vpn-api/.env 2>/dev/null | cut -d= -f2-)
NODE_NAME="${NODE_NAME:-<填该节点在 vpn_servers 的 name>}"
# portal 一律直连 vpn-api 的 8443(无尾斜杠,与 us02 一致)。
# 【坑】不要用经 nginx 的 https://域名/vpn-api —— nginx 以 http 反代 https 的 8443 会 502,
# 导致 portal 的 /peers/ensure 失败 → 短路 → singbox 凭证永不下发 → 新客户端"已连接上不了网"。
API_URL="https://${DOMAIN}:8443"
if [[ -n "$API_SECRET" ]]; then
  API_LINES="  api_url      = '${API_URL}',
  api_secret   = '${API_SECRET}',"
else
  API_LINES="  api_url      = '${API_URL}',  -- vpn-api 未读到 .env,api_secret 请自行核对与节点一致"
fi

echo "==> [8/8] 完成。下面是【可直接粘贴到 Supabase SQL】的语句(值已全部填好)："
cat <<OUT

══════════ 存量节点升级 → 直接粘贴执行(未传 NODE_NAME 时改一下 WHERE 的 name) ══════════
UPDATE vpn_servers SET
  sb_enabled   = true,
${API_LINES}
  reality_pbk  = '${REALITY_PBK}',
  reality_sid  = '${REALITY_SID}',
  reality_sni  = '${REALITY_SNI}',
  reality_port = ${REALITY_PORT},
  hy2_port     = ${HY2_PORT},
  hy2_obfs     = '${HY2_OBFS}',
  hy2_hop_min  = ${HOP_MIN},
  hy2_hop_max  = ${HOP_MAX}
WHERE name = '${NODE_NAME}';
-- awg_enabled 不动(存量节点保持 true，老客户端「快速」还要用)

══════════ 若该节点在 vpn_servers 还没有行 → 改用 INSERT(人类字段按需改) ══════════
INSERT INTO vpn_servers
  (name, display_name, country_code, flag_emoji, location, is_active, sort_order,
   endpoint, port, public_key, api_url, api_secret,
   sb_enabled, awg_enabled,
   reality_pbk, reality_sid, reality_sni, reality_port,
   hy2_port, hy2_obfs, hy2_hop_min, hy2_hop_max)
VALUES
  ('${NODE_NAME}', '改成展示名', 'US', '🇺🇸', 'Location', true, 100,
   '${DOMAIN}', 443, '', '${API_URL}', '${API_SECRET}',
   true, false,
   '${REALITY_PBK}', '${REALITY_SID}', '${REALITY_SNI}', ${REALITY_PORT},
   ${HY2_PORT}, '${HY2_OBFS}', ${HOP_MIN}, ${HOP_MAX});

── 测试用户(手动验证用；正式由 vpn-api 自动发) VLESS UUID=${TEST_UUID}  hy2 pwd=${TEST_HY2PW}
提示：以上含密钥/密码，复制到安全处，别提交进 git。
OUT
