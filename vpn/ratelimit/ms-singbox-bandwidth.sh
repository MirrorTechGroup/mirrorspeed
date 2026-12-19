#!/usr/bin/env bash
# ms-singbox-bandwidth.sh — per-tier DOWNLOAD shaping for sing-box nodes (the ONLY ratelimit).
#
# Why: sing-box has no native per-user rate limit. Shaping is per-TIER shared buckets
# (not per-user): all free users share FREE_RATE, all paid users share PAID_RATE.
#
# Rates: read from Supabase RPC get_ratelimit_config (app_config ratelimit_*_mbit).
#   Fallback chain: DB → last-good cache → /etc/mirrorspeed/bandwidth.env → defaults.
#   mbit<=0 means "unlimited" for that tier (falls back to LINK rate).
#
# How (download path):
#   sing-box route rules tag each connection's outbound with routing_mark:
#       free users  -> direct-free (routing_mark 1)
#       paid users  -> direct-paid (routing_mark 2)
#       ms-monitor + node's own traffic -> direct (unmarked 0 -> super/default class)
#   nft (table inet msbw, output hook) saves SO_MARK -> conntrack mark.
#   eth0 ingress (clsact): flower matches conntrack mark, skbedit re-stamps skb mark,
#   then mirred redirects to ifb0 — NO act_connmark needed (that module is broken on
#   some provider kernels: SG01/ES01 5.15.x insmod → silent EINVAL).
#   ifb0 HTB shapes by fwmark: 1 -> FREE_RATE, 2 -> PAID_RATE, else -> SUPER_RATE/default.
#   Unmarked traffic is NOT redirected — it bypasses ifb0 entirely (zero overhead).
#
# Idempotent + self-healing: safe to re-run any time. A systemd timer runs it periodically
# so a `flush ruleset` wiping table inet msbw (known to happen via nftables.service reloads)
# is recreated within minutes, and DB rate changes propagate without a node redeploy.
# FAIL-OPEN: if the flower/mirred chain can't be installed we skip shaping entirely
# (marks are no-ops, everyone unlimited) rather than failing closed.
set -euo pipefail

SUPABASE_URL="${SUPABASE_URL:-https://yqckjzfwibklwokialac.supabase.co}"
SUPABASE_ANON="${SUPABASE_ANON:-eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InlxY2tqemZ3aWJrbHdva2lhbGFjIiwicm9sZSI6ImFub24iLCJpYXQiOjE3NzkxOTY1MzcsImV4cCI6MjA5NDc3MjUzN30.NDxrGI6mgVMjgJvBchTkOCcT_ldiEEWtpJkFOhFGYNA}"
mkdir -p /etc/mirrorspeed
DB_CACHE=/etc/mirrorspeed/bandwidth.db.json
SIG=/run/ms-bandwidth.sig
LINK_MBIT="${LINK_MBIT:-1000}"

[ -f /etc/mirrorspeed/bandwidth.env ] && . /etc/mirrorspeed/bandwidth.env
WAN="${WAN:-$(ip route show default 2>/dev/null | awk '{print $5; exit}')}"
IFB="${IFB:-ifb0}"
[ -n "$WAN" ] || { echo "[ms-bandwidth] no default-route iface found" >&2; exit 1; }

# ── 限速值优先级：Supabase RPC → 上次成功缓存 → bandwidth.env → 内置默认 ──
# DB 侧语义：mbit<=0 = 该档不限速（用 LINK 速率顶替）。
mbit_to_rate() { # <int mbit> -> "Nmbit" or LINK rate when <=0
    local m="${1:-0}"
    if [ "$m" -gt 0 ] 2>/dev/null; then echo "${m}mbit"; else echo "${LINK_MBIT}mbit"; fi
}
DB_RATES=""
DB_JSON="$(curl -fsS --max-time 10 -X POST "${SUPABASE_URL}/rest/v1/rpc/get_ratelimit_config" \
    -H "apikey: ${SUPABASE_ANON}" -H "Authorization: Bearer ${SUPABASE_ANON}" \
    -H "Content-Type: application/json" -d '{}' 2>/dev/null || true)"
if [ -n "$DB_JSON" ]; then
    DB_RATES="$(printf '%s' "$DB_JSON" | python3 -c \
        'import json,sys; d=json.load(sys.stdin); print(d.get("free_mbit",0), d.get("paid_mbit",0), d.get("super_mbit",0))' 2>/dev/null || true)"
    [ -n "$DB_RATES" ] && { umask 077; printf '%s' "$DB_JSON" > "$DB_CACHE"; }
fi
if [ -z "$DB_RATES" ] && [ -f "$DB_CACHE" ]; then          # DB 挂了 → 上次成功值
    DB_JSON="$(cat "$DB_CACHE")"
    DB_RATES="$(python3 -c \
        'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("free_mbit",0), d.get("paid_mbit",0), d.get("super_mbit",0))' "$DB_CACHE" 2>/dev/null || true)"
fi
if [ -n "$DB_RATES" ]; then                                # DB/缓存有效 → 覆盖 env
    read -r _f _p _s <<< "$DB_RATES"
    FREE_RATE="$(mbit_to_rate "$_f")"
    PAID_RATE="$(mbit_to_rate "$_p")"
    SUPER_RATE="$(mbit_to_rate "$_s")"
fi
FREE_RATE="${FREE_RATE:-4mbit}"                            # env 或默认
PAID_RATE="${PAID_RATE:-10mbit}"
SUPER_RATE="${SUPER_RATE:-${LINK_MBIT}mbit}"

# ── nft: save SO_MARK -> conntrack mark（无条件确保；被 flush 自动重建）──
nft delete table inet msbw 2>/dev/null || true
nft -f - <<'NFT'
table inet msbw {
  chain out {
    type route hook output priority mangle; policy accept;
    meta mark != 0x0 ct mark set meta mark
  }
}
NFT

# ── 期望状态签名：变了/结构缺了才重建 tc ──
want_sig="v4:${FREE_RATE},${PAID_RATE},${SUPER_RATE},${LINK_MBIT},${WAN},${IFB}"
have_sig="$(cat "$SIG" 2>/dev/null || true)"
struct_ok() {
    tc qdisc show dev "$IFB" 2>/dev/null | grep -q "htb 1:" \
        && tc qdisc show dev "$WAN" 2>/dev/null | grep -q clsact \
        && tc filter show dev "$IFB" parent 1: 2>/dev/null | grep -q "handle 2 fw" \
        && tc filter show dev "$WAN" parent ffff: 2>/dev/null | grep -qE "ct_mark 2|connmark"
}

if [ "$want_sig" = "$have_sig" ] && struct_ok; then
    echo "[ms-bandwidth] unchanged: free=${FREE_RATE} paid=${PAID_RATE} super=${SUPER_RATE} on ${WAN} (sig match, structures ok)"
    exit 0
fi

# ── 整形：优先 act_connmark（自带 conntrack 表查询，恢复 connmark→skb mark）→ mirred → ifb0 ──
# act_connmark 缺失时降级 act_ct+flower：act_ct 先查 conntrack 表把 _nfct 挂到 skb 上，
# flower 的 ct_mark 才能命中（tc ingress 跑在 conntrack 之前，_nfct 为空，ct_mark 裸用永远匹配不上）。
# ⚠️ act_ct 过滤器**只允许 protocol ip/ipv6**——act_ct 对非 IPv4/IPv6 帧（ARP/VLAN/LLDP）
#    走 UNSPEC→drop 路径：杀 ARP 应答 → 邻居表饿死 → 整机断网（1~17min 延迟发作，
#    2026-12-19 US01/us02/SG01/DE02/HK01 实踩下线）。protocol all 的 act_ct 永远禁用。
SHAPE=1
modprobe ifb numifbs=1 2>/dev/null || true
modprobe cls_flower act_skbedit act_mirred 2>/dev/null || true
HAVE_CONNMARK=0; HAVE_CT=0
modprobe act_connmark 2>/dev/null && HAVE_CONNMARK=1
modprobe act_ct 2>/dev/null && HAVE_CT=1
if [ "$HAVE_CONNMARK" = 0 ] && [ "$HAVE_CT" = 0 ]; then
    echo "[ms-bandwidth] WARN: act_connmark/act_ct both unavailable on kernel $(uname -r); DOWNLOAD shaping DISABLED (fail-open, all tiers unlimited)." >&2
    SHAPE=0
fi

ip link add "$IFB" type ifb 2>/dev/null || true
ip link set "$IFB" up
tc qdisc del dev "$IFB" root 2>/dev/null || true
tc qdisc del dev "$WAN" clsact 2>/dev/null || true
tc qdisc add dev "$WAN" clsact
# 未打标流量也绕行 ifb0，但落进 default 类（速率=super 档），等价不限速。
FILT_OK=0
MODE=""
if [ "$SHAPE" = 1 ]; then
    if [ "$HAVE_CONNMARK" = 1 ]; then
        # 未打标流量也绕行 ifb0，但落进 default 类（速率=super 档），等价不限速。
        tc filter add dev "$WAN" ingress protocol all matchall \
             action connmark \
             action mirred egress redirect dev "$IFB" 2>/dev/null \
        && FILT_OK=1 && MODE="connmark"
    elif [ "$HAVE_CT" = 1 ]; then
        # ⚠️ 严格只挂 ip/ipv6（见上方注释）：ARP/VLAN 等非 IP 帧直接绕过 act_ct。
        # IPv6 过滤器整体可选——部分内核 protocol ipv6 挂不上（SG01 5.15 实测报
        # "Filter with specified priority/protocol not found"），IPv6 流量即不整形，不影响 IPv4。
        if tc filter add dev "$WAN" ingress protocol ip pref 10 matchall \
             action ct continue 2>/dev/null \
        && tc filter add dev "$WAN" ingress protocol ip pref 20 flower ct_mark 0x1 \
             action skbedit mark 0x1 \
             action mirred egress redirect dev "$IFB" 2>/dev/null \
        && tc filter add dev "$WAN" ingress protocol ip pref 20 flower ct_mark 0x2 \
             action skbedit mark 0x2 \
             action mirred egress redirect dev "$IFB" 2>/dev/null; then
            FILT_OK=1; MODE="ct+flower(ip-only)"
            if tc filter add dev "$WAN" ingress protocol ipv6 pref 10 matchall \
                 action ct continue 2>/dev/null; then
                tc filter add dev "$WAN" ingress protocol ipv6 pref 20 flower ct_mark 0x1 \
                     action skbedit mark 0x1 \
                     action mirred egress redirect dev "$IFB" 2>/dev/null || true
                tc filter add dev "$WAN" ingress protocol ipv6 pref 20 flower ct_mark 0x2 \
                     action skbedit mark 0x2 \
                     action mirred egress redirect dev "$IFB" 2>/dev/null || true
            fi
        fi
    fi
fi
if [ "$FILT_OK" = 1 ]; then
    tc qdisc add dev "$IFB" root handle 1: htb default 30
    tc class add dev "$IFB" parent 1:  classid 1:1  htb rate "${LINK_MBIT}mbit"
    tc class add dev "$IFB" parent 1:1 classid 1:10 htb rate "$FREE_RATE" ceil "$FREE_RATE"
    tc class add dev "$IFB" parent 1:1 classid 1:20 htb rate "$PAID_RATE" ceil "$PAID_RATE"
    tc class add dev "$IFB" parent 1:1 classid 1:30 htb rate "$SUPER_RATE" ceil "$SUPER_RATE"
    for h in 10 20 30; do
        tc qdisc add dev "$IFB" parent 1:${h} handle ${h}: fq_codel 2>/dev/null || true
    done
    tc filter add dev "$IFB" parent 1: protocol all handle 1 fw flowid 1:10
    tc filter add dev "$IFB" parent 1: protocol all handle 2 fw flowid 1:20
    echo "$want_sig" > "$SIG"
    echo "[ms-bandwidth] applied on ${WAN} -> ${IFB}  free=${FREE_RATE} paid=${PAID_RATE} super=${SUPER_RATE} (source: $([ -n "$DB_JSON" ] && echo db || echo cache/env); mode: ${MODE})"
else
    echo "[ms-bandwidth] WARN: ingress filter install failed on ${WAN}; shaping DISABLED (fail-open)." >&2
    tc qdisc del dev "$WAN" clsact 2>/dev/null || true
    SHAPE=0
fi

[ "$SHAPE" = 0 ] && rm -f "$SIG" && \
    echo "[ms-bandwidth] shaping DISABLED on ${WAN} (marks saved but no shaping); all tiers unlimited."
exit 0
