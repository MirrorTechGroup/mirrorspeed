#!/usr/bin/env bash
# 新架构阶段二：节点定期【全量对账】（见 docs/architecture-control-data-plane.md §5）。
# 主动出站拉本节点全量有效用户 → 调本地 vpn-api /singbox/users/sync 一次性对齐。
# 由 ms-usersync.timer 周期触发（默认每 10 min + 开机 2 min）。
#
# 上游优先级(消除单点 + 省 Supabase/Vercel egress)：
#   Oracle 中转(可多台,ORACLE_USERS_URLS 逗号分隔) → Vercel 兜底(PORTAL_URL/api/node/users)。
#   Oracle 把 portal 的全量名单拉 1 次缓存后扇给所有节点,故 Supabase 只被拉 1 次而非每节点各拉。
#   带 ETag：名单没变 Oracle 回 304，本轮直接跳过(近乎零传输、零本地改动)。
#   任一上游活着即可对账；全挂才失败。鉴权一律用节点自己的 X-API-Secret。
set -euo pipefail

ENV_FILE="${ENV_FILE:-/opt/mirrorspeed/vpn-api/.env}"
set -a; . "$ENV_FILE"; set +a
: "${VPN_API_SECRET:?missing VPN_API_SECRET in $ENV_FILE}"
PORTAL_URL="${PORTAL_URL:-https://mirrorspeed.com}"
LOCAL="https://127.0.0.1:8443/singbox/users/sync"
ETAG_FILE="${ETAG_FILE:-/var/lib/ms-usersync/etag}"
mkdir -p "$(dirname "$ETAG_FILE")"
PREV_ETAG="$(cat "$ETAG_FILE" 2>/dev/null || true)"

# 上游列表：Oracle(们) 在前，Vercel 兜底在后
UPSTREAMS="${ORACLE_USERS_URLS:+${ORACLE_USERS_URLS},}${PORTAL_URL}/api/node/users"

TMP="$(mktemp)"; HDR="$(mktemp)"; trap 'rm -f "$TMP" "$HDR"' EXIT

fetched=0; SRC=""; CNT=0; NEWETAG=""
IFS=',' read -ra URLS <<< "$UPSTREAMS"
for U in "${URLS[@]}"; do
  [ -n "$U" ] || continue
  # --connect-timeout 6:某条 A 记录(中转机)死了时快速跳到下一条 IP / 下一个上游,不白等
  args=(-sS --connect-timeout 6 --max-time 30 -o "$TMP" -D "$HDR" -w '%{http_code}'
        -H "X-API-Secret: $VPN_API_SECRET")
  [ -n "$PREV_ETAG" ] && args+=(-H "If-None-Match: \"$PREV_ETAG\"")
  code="$(curl "${args[@]}" "$U" 2>/dev/null || echo 000)"
  if [ "$code" = "304" ]; then
    echo "[usersync] $U -> 304 not-modified; nothing to do"; exit 0
  fi
  if [ "$code" = "200" ]; then
    CNT="$(python3 -c "import json;print(len(json.load(open('$TMP')).get('users',[])))" 2>/dev/null || echo 0)"
    if [ "${CNT:-0}" -lt 1 ]; then echo "[usersync] $U empty($CNT) -> try next"; continue; fi
    # ETag 归一化(去 W/ 弱标记、引号、空白、回车)。末尾 || true：Vercel 兜底无 ETag 时 grep 退出 1，
    # 在 set -e + pipefail 下会让这个赋值直接中断整个脚本（在 fetched=1 之前），导致 Oracle 挂、
    # 回退 Vercel 时每台节点对账全崩。用 || true 吞掉“无 ETag”这种正常情况。
    NEWETAG="$( { grep -i '^etag:' "$HDR" | tail -1 | sed -E 's/^[^:]*: *//; s/\r//; s#^W/##; s/"//g; s/ //g'; } || true )"
    fetched=1; SRC="$U"; break
  fi
  echo "[usersync] $U -> HTTP $code -> try next"
done

[ "$fetched" = 1 ] || { echo "[usersync] all upstreams failed"; exit 1; }
# 安全闸：空集不对账（上面已挡 count<1，这里是双保险）
[ "${CNT:-0}" -ge 1 ] || { echo "[usersync] empty desired -> refuse"; exit 1; }

RESP="$(curl -fsS --max-time 90 -k -X POST "$LOCAL" \
  -H "X-API-Secret: $VPN_API_SECRET" -H 'content-type: application/json' --data-binary "@$TMP")"
echo "[usersync] src=$SRC count=$CNT result=$RESP"

# 记录本次 ETag(仅当上游给了)；Vercel 兜底无 ETag 则保留旧值,下轮仍可命中 Oracle 的 304
[ -n "${NEWETAG:-}" ] && printf '%s' "$NEWETAG" > "$ETAG_FILE" || true
