#!/usr/bin/env bash
# 新架构阶段二：节点定期【全量对账】（见 docs/architecture-control-data-plane.md §5）。
# 主动出站向控制面拉取本节点全量有效用户 → 调本地 vpn-api /singbox/users/sync 一次性对齐。
# 由 ms-usersync.timer 周期触发（默认每 10 min + 开机 2 min）。
set -euo pipefail

ENV_FILE="${ENV_FILE:-/opt/mirrorspeed/vpn-api/.env}"
set -a; . "$ENV_FILE"; set +a
: "${VPN_API_SECRET:?missing VPN_API_SECRET in $ENV_FILE}"
PORTAL_URL="${PORTAL_URL:-https://mirrorspeed.com}"
LOCAL="https://127.0.0.1:8443/singbox/users/sync"

TMP="$(mktemp)"; trap 'rm -f "$TMP"' EXIT

# 1) 拉取 desired（全量有效用户）
if ! curl -fsS --max-time 30 -H "X-API-Secret: $VPN_API_SECRET" "$PORTAL_URL/api/node/users" -o "$TMP"; then
  echo "[usersync] fetch FAILED from $PORTAL_URL/api/node/users"; exit 1
fi
CNT="$(python3 -c "import json;print(len(json.load(open('$TMP')).get('users',[])))" 2>/dev/null || echo 0)"
# 安全闸：空集不对账（防 portal 抓取异常把用户清空）
if [ "${CNT:-0}" -lt 1 ]; then echo "[usersync] empty desired ($CNT) -> refuse"; exit 1; fi

# 2) 本地对账（portal 响应体已含 users + prune:true）
RESP="$(curl -fsS --max-time 90 -k -X POST "$LOCAL" \
  -H "X-API-Secret: $VPN_API_SECRET" -H 'content-type: application/json' --data-binary "@$TMP")"
echo "[usersync] desired=$CNT result=$RESP"
