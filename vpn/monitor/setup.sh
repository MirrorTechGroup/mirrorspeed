#!/usr/bin/env bash
# MirrorSpeed 监控采集器部署(控制机 / Oracle)。幂等。
#   sudo [MONITOR_DOMAIN=cms.mirrorspeed.com] bash vpn/monitor/setup.sh
#
# 装:① ms-monitor.service(采集器 + 127.0.0.1:8900 只读接口)
#     ② Caddy 前置(自动 LE,反代 8900,对外 443)
# 前置:/etc/mirrorspeed/sync-servers.env 已有 SUPABASE_URL + SUPABASE_SERVICE_KEY(控制机场景 C 已配)。
# 对外可达还需:DNS A 记录 MONITOR_DOMAIN → 本机公网 IP,且云防火墙(VCN)放行 443/tcp。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="/etc/mirrorspeed/sync-servers.env"
DOMAIN="${MONITOR_DOMAIN:-cms.mirrorspeed.com}"

[[ $EUID -eq 0 ]] || { echo "需 root"; exit 1; }
[[ -f "$ENV_FILE" ]] || { echo "✗ $ENV_FILE 不存在(先按场景 C 配好 SUPABASE_URL/SUPABASE_SERVICE_KEY)"; exit 1; }

echo "==> [1/4] 确保 MONITOR_READ_TOKEN(只读接口 token) ..."
if ! grep -q '^MONITOR_READ_TOKEN=' "$ENV_FILE"; then
  TOK="$(openssl rand -hex 32)"
  umask 077; printf 'MONITOR_READ_TOKEN=%s\n' "$TOK" >> "$ENV_FILE"
  echo "    已生成并写入 $ENV_FILE(长度 ${#TOK});admin 侧需用同一 token(见下方提示)。"
else
  echo "    已存在,复用。"
fi
TOK="$(grep -m1 '^MONITOR_READ_TOKEN=' "$ENV_FILE" | cut -d= -f2-)"

echo "==> [2/4] 安装 ms-monitor.service(采集器) ..."
install -m0644 "$SCRIPT_DIR/ms-monitor.service" /etc/systemd/system/ms-monitor.service
systemctl daemon-reload
systemctl enable --now ms-monitor.service
sleep 2
systemctl is-active --quiet ms-monitor.service && echo "    ms-monitor = active" \
  || { echo "✗ ms-monitor 未起,看 journalctl -u ms-monitor"; journalctl -u ms-monitor -n 15 --no-pager; exit 1; }
echo "    本地冒烟:$(curl -s --max-time 5 http://127.0.0.1:8900/healthz || echo FAIL)"

echo "==> [3/4] 安装 / 配置 Caddy(自动 LE,反代 8900) ..."
if ! command -v caddy >/dev/null 2>&1; then
  apt-get install -y -q debian-keyring debian-archive-keyring apt-transport-https curl gnupg >/dev/null
  curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/gpg.key' | gpg --batch --yes --dearmor -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
  curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt' > /etc/apt/sources.list.d/caddy-stable.list
  apt-get update -q >/dev/null && apt-get install -y -q caddy >/dev/null
  echo "    Caddy 已安装"
fi
sed "s/cms\.mirrorspeed\.com/${DOMAIN}/g" "$SCRIPT_DIR/Caddyfile" > /etc/caddy/Caddyfile
systemctl reload caddy 2>/dev/null || systemctl restart caddy
echo "    Caddy 已载入(域名 ${DOMAIN});若 DNS/VCN 已就绪,它会自动签 LE 证书。"

echo "==> [4/4] 完成。"
cat <<OUT

════════════════════════════════════════════════════════════════════
监控采集器就绪。还需(云侧,手动一次):
  • DNS: A 记录  ${DOMAIN}  →  $(curl -s --max-time 5 ifconfig.me 2>/dev/null || echo '<本机公网IP>')
  • 防火墙(Oracle VCN Security List): 放行 入站 443/tcp
就绪后验证(本机或任意外网):
  curl -s https://${DOMAIN}/healthz
  curl -s https://${DOMAIN}/snapshot -H "Authorization: Bearer \$MONITOR_READ_TOKEN"
admin(Vercel)侧需配置环境变量:
  MONITOR_URL=https://${DOMAIN}
  MONITOR_READ_TOKEN=<与 $ENV_FILE 中同一个>
════════════════════════════════════════════════════════════════════
OUT
