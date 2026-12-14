#!/usr/bin/env bash
# 阶段二 reconcile agent 安装：装 ms-usersync.timer（每 10min 全量对账，主动出站拉控制面）
# + clash_api/snapshot 监控冒烟。幂等。由 04-singbox-setup.sh 末尾自动调用，也可单独重跑：
#   sudo [PORTAL_URL=https://mirrorspeed.com] bash vpn/12-usersync-setup.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="/opt/mirrorspeed/vpn-api/.env"

echo "==> [usersync] 安装节点全量对账 agent (ms-usersync.timer) ..."
chmod +x "$SCRIPT_DIR/node-usersync.sh"

# PORTAL_URL 写入 .env（若缺）；node-usersync.sh 从 .env 读，默认 https://mirrorspeed.com
if [[ -f "$ENV_FILE" ]] && ! grep -q '^PORTAL_URL=' "$ENV_FILE"; then
  echo "PORTAL_URL=${PORTAL_URL:-https://mirrorspeed.com}" >> "$ENV_FILE"
  echo "    写入 PORTAL_URL=${PORTAL_URL:-https://mirrorspeed.com} -> $ENV_FILE"
fi

install -m0644 "$SCRIPT_DIR/ms-usersync.service" /etc/systemd/system/ms-usersync.service
install -m0644 "$SCRIPT_DIR/ms-usersync.timer"   /etc/systemd/system/ms-usersync.timer
systemctl daemon-reload
systemctl enable --now ms-usersync.timer >/dev/null 2>&1 || true
echo "    ms-usersync.timer = $(systemctl is-active ms-usersync.timer)"

# 首次对账自检（vpn-api 需已在跑；失败不致命，timer 10min 后会重试）
echo "==> [usersync] 触发首次对账自检 ..."
systemctl start ms-usersync.service 2>/dev/null || true
sleep 2
journalctl -u ms-usersync.service -n 4 --no-pager 2>/dev/null | sed 's/^/    /' || true

# clash_api / snapshot 冒烟（阶段二监控依赖；未开 clash_api 时 available=false 但主机指标仍在）
SECRET="$(grep -m1 '^VPN_API_SECRET=' "$ENV_FILE" 2>/dev/null | cut -d= -f2- || true)"
if [[ -n "${SECRET:-}" ]]; then
  AVAIL="$(curl -sk --max-time 6 https://127.0.0.1:8443/node/snapshot -H "X-API-Secret: $SECRET" 2>/dev/null \
            | python3 -c "import sys,json;print(json.load(sys.stdin)['singbox'].get('available'))" 2>/dev/null || echo '?')"
  echo "    /node/snapshot singbox.available=$AVAIL（监控就绪）"
fi
echo "==> [usersync] 完成。"
