#!/usr/bin/env bash
# 存量节点【非破坏性】补齐监控 —— 在不改 reality 密钥/用户的前提下,给老节点加上:
#   ① clash_api(注入现有 config.json,保留全部用户与密钥) ② 带 /node/snapshot 的 vpn-api
#   ③ 阶段二对账 agent(如未装)
# ⚠️ 不要用「重跑 04-singbox-setup.sh」来补 —— 04 每次都【重新生成 reality 密钥】会断掉所有存量客户端。
#   sudo bash vpn/monitor/backfill-node.sh
set -euo pipefail
SB_CONF=/etc/sing-box/config.json
REPO=/opt/mirrorspeed
cd "$REPO"

echo "==> [1/4] 注入 clash_api 到现有 sing-box 配置(保留用户/密钥,幂等) ..."
python3 - <<'PY'
import json, secrets
p = "/etc/sing-box/config.json"
c = json.load(open(p))
exp = c.setdefault("experimental", {})
if "clash_api" not in exp:
    exp["clash_api"] = {"external_controller": "127.0.0.1:9090", "secret": secrets.token_hex(16)}
    json.dump(c, open(p, "w"), indent=2)
    print("   clash_api injected")
else:
    print("   clash_api already present")
PY
sing-box check -c "$SB_CONF" && systemctl reload sing-box && echo "   sing-box reloaded (不断连)"

echo "==> [2/4] 部署带 /node/snapshot 的 vpn-api + 监控脚本(origin 无关:fetch URL + checkout) ..."
git fetch -q https://github.com/MirrorTechGroup/mirrorspeed main
git checkout FETCH_HEAD -- \
  vpn-api/main.py \
  vpn/12-usersync-setup.sh vpn/node-usersync.sh vpn/ms-usersync.service vpn/ms-usersync.timer
systemctl restart vpn-api; sleep 2
echo "   vpn-api = $(systemctl is-active vpn-api)"

echo "==> [3/4] 安装/刷新阶段二对账 agent(幂等) ..."
bash "$REPO/vpn/12-usersync-setup.sh" || echo "   WARN: usersync setup 失败(非致命)"

echo "==> [4/4] 验证 /node/snapshot ..."
SECRET=$(grep -m1 '^VPN_API_SECRET=' "$REPO/vpn-api/.env" | cut -d= -f2-)
curl -sk --max-time 6 https://127.0.0.1:8443/node/snapshot -H "X-API-Secret: $SECRET" \
  | python3 -c "import sys,json;d=json.load(sys.stdin);print('   snapshot singbox:',json.dumps(d['singbox'],ensure_ascii=False))" \
  || echo "   ✗ snapshot 失败,看 journalctl -u vpn-api"
echo "==> 完成。"
