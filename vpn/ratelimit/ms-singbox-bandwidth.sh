#!/usr/bin/env bash
# ms-singbox-bandwidth.sh — PER-USER DOWNLOAD shaping for sing-box nodes (the ONLY ratelimit).
#
# Semantics: per-user buckets ONLY — 每个免费用户独享 FREE_RATE、每个付费用户独享 PAID_RATE。
# 绝不做整档聚合限速（免费/付费父类 rate=LINK，只是容器；限速全部发生在 256 个按 mark
# 散列的叶子桶里）。撞桶（两用户 mark 低位相同）才共享一个叶桶，可接受。
#
# Rates: read from Supabase RPC get_ratelimit_config (app_config ratelimit_*_mbit).
#   Fallback chain: DB → last-good cache → /etc/mirrorspeed/bandwidth.env → defaults.
#   mbit<=0 means "unlimited" for that tier (falls back to LINK rate).
#
# How (download path):
#   vpn-api route rules tag each connection's outbound with a PER-USER routing_mark:
#       free user  -> u-free-<name>  (routing_mark = 0x1100|slot)
#       paid user  -> u-paid-<name>  (routing_mark = 0x2200|slot)
#       slot = crc32(username)&0xFF；exempt/ms-monitor/节点自身 -> direct (unmarked)
#   nft (table inet msbw, output hook) saves SO_MARK -> conntrack mark (全 32 位含 slot)。
#   eth0 ingress (clsact):
#       connmark 模式: matchall -> action connmark 恢复完整 ct mark(含 slot) 到 skb -> mirred -> ifb0
#       ct+flower 降级(内核缺 act_connmark): act_ct 关联 conntrack + 512 条 flower
#           逐 mark 精确匹配 + skbedit 原值盖章(保 slot) -> mirred -> ifb0
#   ifb0 HTB: fw 0x1100/0xFF00 -> 1:2 免费父类; fw 0x2200/0xFF00 -> 1:3 付费父类;
#       父类下 flow hash keys mark divisor 256 -> 256 个叶桶(1:100+/1:300+)。
#   旧版 mark 0x1/0x2(滚动升级期) 不匹配任何过滤器 -> default 类不限速(fail-open)。
#
# Idempotent + self-healing: safe to re-run any time. A systemd timer runs it periodically
# so a `flush ruleset` wiping table inet msbw (known to happen via nftables.service reloads)
# is recreated within minutes, and DB rate changes propagate without a node redeploy.
# FAIL-OPEN: if the filter chain can't be installed we skip shaping entirely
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
FREE_RATE="${FREE_RATE:-5mbit}"                            # env 或默认（每用户叶桶速率）
PAID_RATE="${PAID_RATE:-15mbit}"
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
want_sig="v5:${FREE_RATE},${PAID_RATE},${SUPER_RATE},${LINK_MBIT},${WAN},${IFB}"
have_sig="$(cat "$SIG" 2>/dev/null || true)"
struct_ok() {
    # 用 grep -c 而非 -q：-q 早退触发 SIGPIPE 杀掉大输出的 tc（512 类清单），
    # pipefail 下判失败→每次跑都假重建（HK01 实踩）。
    [ "$(tc qdisc show dev "$IFB" 2>/dev/null | grep -c "htb 1:")" -ge 1 ] \
        && [ "$(tc qdisc show dev "$WAN" 2>/dev/null | grep -c clsact)" -ge 1 ] \
        && [ "$(tc class show dev "$IFB" 2>/dev/null | grep -cE "htb 1:100[ :]")" -ge 1 ] \
        && [ "$(tc filter show dev "$IFB" parent 1:2 2>/dev/null | grep -c "flow")" -ge 1 ] \
        && [ "$(tc filter show dev "$WAN" ingress 2>/dev/null | grep -cE "ct_mark|connmark")" -ge 1 ]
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
# 每用户 mark → skbedit 原值盖章 + mirred 重定向（ct+flower 降级用；512 条逐值匹配保 slot）。
mark_filters() {  # <proto>
    local proto="$1" ok=1 m fm
    for m in $(seq 0 255); do
        for base in 4352 8704; do   # 0x1100 / 0x2200
            fm=$(printf '0x%x' $((base + m)))
            tc filter add dev "$WAN" ingress protocol "$proto" pref 20 flower ct_mark "$fm" \
                 action skbedit mark "$fm" \
                 action mirred egress redirect dev "$IFB" 2>/dev/null || { ok=0; break 2; }
        done
    done
    [ "$ok" = 1 ]
}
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
        && mark_filters ip; then
            FILT_OK=1; MODE="ct+flower(ip-only,per-user)"
            if tc filter add dev "$WAN" ingress protocol ipv6 pref 10 matchall \
                 action ct continue 2>/dev/null; then
                mark_filters ipv6 || true
            fi
        fi
    fi
fi
if [ "$FILT_OK" = 1 ]; then
    tc qdisc add dev "$IFB" root handle 1: htb default 30
    tc class add dev "$IFB" parent 1:  classid 1:1  htb rate "${LINK_MBIT}mbit"
    # 父类只作容器（rate=LINK，无聚合上限）——限速全部发生在 256 个每用户叶桶。
    tc class add dev "$IFB" parent 1:1 classid 1:2  htb rate "${LINK_MBIT}mbit" ceil "${LINK_MBIT}mbit"   # 免费父类
    tc class add dev "$IFB" parent 1:1 classid 1:3  htb rate "${LINK_MBIT}mbit" ceil "${LINK_MBIT}mbit"   # 付费父类
    tc class add dev "$IFB" parent 1:1 classid 1:30 htb rate "$SUPER_RATE" ceil "$SUPER_RATE"             # default(未打标/exempt)
    for m in $(seq 0 255); do
        tc class add dev "$IFB" parent 1:2 classid "1:$(printf '%x' $((0x100+m)))" htb rate "$FREE_RATE" ceil "$FREE_RATE"
        tc class add dev "$IFB" parent 1:3 classid "1:$(printf '%x' $((0x300+m)))" htb rate "$PAID_RATE" ceil "$PAID_RATE"
    done
    tc qdisc add dev "$IFB" parent 1:30 handle 30: fq_codel 2>/dev/null || true
    # 档位路由：mark 高位区分 tier（低位留给 slot/哈希）
    tc filter add dev "$IFB" parent 1: protocol all handle 0x1100/0xFF00 fw flowid 1:2
    tc filter add dev "$IFB" parent 1: protocol all handle 0x2200/0xFF00 fw flowid 1:3
    # 父类内按 mark 散列进 256 个叶桶（同一用户恒定同桶；必须显式 handle，否则 EINVAL）
    tc filter add dev "$IFB" parent 1:2 handle 11 protocol all flow hash keys mark divisor 256 baseclass 1:100
    tc filter add dev "$IFB" parent 1:3 handle 12 protocol all flow hash keys mark divisor 256 baseclass 1:300
    echo "$want_sig" > "$SIG"
    echo "[ms-bandwidth] applied PER-USER on ${WAN} -> ${IFB}  free=${FREE_RATE}/user paid=${PAID_RATE}/user super=${SUPER_RATE} (source: $([ -n "$DB_JSON" ] && echo db || echo cache/env); mode: ${MODE})"
else
    echo "[ms-bandwidth] WARN: ingress filter install failed on ${WAN}; shaping DISABLED (fail-open)." >&2
    tc qdisc del dev "$WAN" clsact 2>/dev/null || true
    SHAPE=0
fi

[ "$SHAPE" = 0 ] && rm -f "$SIG" && \
    echo "[ms-bandwidth] shaping DISABLED on ${WAN} (marks saved but no shaping); all tiers unlimited."
exit 0
