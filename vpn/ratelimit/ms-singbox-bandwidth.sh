#!/usr/bin/env bash
# ms-singbox-bandwidth.sh — per-tier DOWNLOAD shaping for pure-sing-box nodes.
#
# Why: sing-box has no native per-user rate limit, and the old AWG tc (09-ratelimit-setup.sh,
# on awg0) does NOT affect sing-box traffic (it egresses eth0 directly). This restores the
# free=4Mbit / paid=10Mbit tiering for sing-box.
#
# How (download path):
#   sing-box route rules tag each connection's outbound with routing_mark:
#       free users  -> direct-free (routing_mark 1)
#       paid users  -> direct-paid (routing_mark 2)
#       ms-monitor + node's own traffic -> direct (unmarked 0)
#   nft (table inet msbw, output hook) saves SO_MARK -> conntrack mark.
#   eth0 ingress (clsact) restores conntrack mark -> skb mark, then mirror-redirects to ifb0.
#   ifb0 HTB shapes by fwmark: 1 -> FREE_RATE, 2 -> PAID_RATE, else -> unlimited default class.
#
# Shapes DOWNLOAD (internet->node->user), the user-perceived speed. Upload is left unshaped.
# Idempotent; safe to re-run. FAIL-OPEN: if this isn't applied, marks are harmless no-ops and
# everyone is unlimited (never fail-closed / never blocks traffic).
#
# The sing-box route rules + outbounds (the mark SOURCE) are maintained separately by the
# user-reconcile step (ms-usersync), which knows each user's tier from /api/node/users.
set -euo pipefail

# Rates are configurable: env, or /etc/mirrorspeed/bandwidth.env (FREE_RATE=/PAID_RATE=),
# or the systemd unit's EnvironmentFile. Defaults: free 4Mbit, paid 20Mbit.
[ -f /etc/mirrorspeed/bandwidth.env ] && . /etc/mirrorspeed/bandwidth.env
FREE_RATE="${FREE_RATE:-4mbit}"
PAID_RATE="${PAID_RATE:-20mbit}"
WAN="${WAN:-$(ip route show default 2>/dev/null | awk '{print $5; exit}')}"
IFB="${IFB:-ifb0}"
[ -n "$WAN" ] || { echo "[ms-bandwidth] no default-route iface found" >&2; exit 1; }

# DOWNLOAD shaping needs the act_connmark TC action to restore each connection's mark onto
# return (download) packets. Some kernels can't load it (stale modules pending reboot, or
# minimal/custom kernels — seen on ES01 old-kernel + SG01). If unavailable we SKIP shaping
# and stay fail-open (node uncapped, same as before) instead of leaving a failed unit.
SHAPE=1
modprobe ifb numifbs=1 2>/dev/null || true
if ! modprobe act_connmark 2>/dev/null; then
    echo "[ms-bandwidth] WARN: act_connmark unavailable on kernel $(uname -r); DOWNLOAD shaping DISABLED (fail-open, all tiers unlimited)." >&2
    SHAPE=0
fi

if [ "$SHAPE" = 1 ]; then
    ip link add "$IFB" type ifb 2>/dev/null || true
    ip link set "$IFB" up
    # reset (idempotent)
    tc qdisc del dev "$IFB" root 2>/dev/null || true
    tc qdisc del dev "$WAN" clsact 2>/dev/null || true
    # WAN ingress: restore connmark->skb mark, then redirect all ingress to ifb0 for shaping
    tc qdisc add dev "$WAN" clsact
    if tc filter add dev "$WAN" ingress protocol all matchall \
         action connmark \
         action mirred egress redirect dev "$IFB" 2>/dev/null; then
        # ifb0 HTB: per-mark classes
        tc qdisc add dev "$IFB" root handle 1: htb default 30
        tc class add dev "$IFB" parent 1:  classid 1:1  htb rate 1000mbit
        tc class add dev "$IFB" parent 1:1 classid 1:10 htb rate "$FREE_RATE" ceil "$FREE_RATE"
        tc class add dev "$IFB" parent 1:1 classid 1:20 htb rate "$PAID_RATE" ceil "$PAID_RATE"
        tc class add dev "$IFB" parent 1:1 classid 1:30 htb rate 1000mbit ceil 1000mbit
        tc qdisc add dev "$IFB" parent 1:10 handle 10: fq_codel 2>/dev/null || true
        tc qdisc add dev "$IFB" parent 1:20 handle 20: fq_codel 2>/dev/null || true
        tc qdisc add dev "$IFB" parent 1:30 handle 30: fq_codel 2>/dev/null || true
        tc filter add dev "$IFB" parent 1: protocol all handle 1 fw flowid 1:10
        tc filter add dev "$IFB" parent 1: protocol all handle 2 fw flowid 1:20
    else
        echo "[ms-bandwidth] WARN: ingress connmark filter failed on ${WAN}; shaping DISABLED (fail-open)." >&2
        tc qdisc del dev "$WAN" clsact 2>/dev/null || true
        SHAPE=0
    fi
fi

# nft: save SO_MARK (set by sing-box routing_mark) into the conntrack mark on egress.
# Harmless no-op when shaping is disabled; always applied so enabling later needs no reload.
nft delete table inet msbw 2>/dev/null || true
nft -f - <<'NFT'
table inet msbw {
  chain out {
    type route hook output priority mangle; policy accept;
    meta mark != 0x0 ct mark set meta mark
  }
}
NFT

if [ "$SHAPE" = 1 ]; then
    echo "[ms-bandwidth] applied on ${WAN} -> ${IFB}  free=${FREE_RATE} paid=${PAID_RATE}"
else
    echo "[ms-bandwidth] shaping DISABLED on ${WAN} (unsupported kernel); marks are no-ops, all tiers unlimited."
fi
exit 0
