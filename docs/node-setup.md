# 节点安装 / 运维（唯一入口）

> 这是**节点部署的单一权威文档**。新建节点、存量节点升级、控制机、验证、踩坑都在这里。
> 设计背景（为什么迁 sing-box、三层协议）见 [singbox-migration.md](singbox-migration.md)；
> 连通性排障见 [troubleshooting-connectivity.md](troubleshooting-connectivity.md)；
> 按需发 peer 的原理见 [on-demand-provisioning.md](on-demand-provisioning.md)。

## 架构速记

- **新客户端（3.x，纯 sing-box）** 连优质节点走 sing-box 三层：
  - 快速 = **Hysteria2**（UDP 18443 + 端口跳跃）
  - 强力 = **VLESS + Reality**（TCP 443，偷大站 TLS 握手，免证书）
  - 超级 = VLESS + WS + TLS（经 Cloudflare，阶段2，暂未铺）
- **AWG 已全面弃用（2026-12）**，所有节点/客户端只用 sing-box；AWG 时代脚本
  （`install.sh` / `01~12` 编号脚本 / `04-singbox-setup.sh` / `06-peer-manager` /
  `fix-*` / `reset-peers`）已于 **2026-12-19 从仓库删除**，节点侧残骸留置无害。
  **唯一安装/收敛入口 = `vpn/setup-node.sh`**（新装与存量同一命令，幂等）。
- 设备凭证（VLESS UUID + hy2 密码 / 或 AWG 公钥）由 portal `ensure-peer` **自动下发**，
  **不要手动加用户**。
- vpn-api 对外 **HTTPS :8443 直连**（不走 nginx 的 `/vpn-api`，否则 502）；
  `api_url = https://<域名>:8443`（**不带尾斜杠**）。

---

## 场景 A：新建节点 / 存量收敛（同一条命令）

适用全新主机或存量机器收敛到当前架构。Reality 直接占 443，hy2 走 UDP 18443，端口跳跃 50000-60000。

```bash
cd /opt/mirrorspeed && git pull
sudo DOMAIN=<该节点域名> bash vpn/setup-node.sh
# 例：DOMAIN=us02.dedione.mirrorspeed.com
```
脚本 10 步内置：内核/网络调优 → sing-box（hy2 + vless-reality + clash_api 127.0.0.1:9090）
→ 端口跳跃 nft → vpn-api（直连 TLS :8443 + drop-in 修正）→ 防火墙放行 →
限速（ms-singbox-bandwidth，DB 驱动）→ 全量对账 agent（`ms-usersync.timer`，每 10min）
→ 冒烟 + 打印 UPDATE SQL。

> 监控：`GET /node/snapshot`（节点 vpn-api）= 主机资源 + sing-box 在线（经本地 clash_api），
> CMS 采集、admin 后台读取。只补监控/对账而不想动配置时用
> `sudo bash vpn/monitor/backfill-node.sh`（非破坏性）。

> ⚠️ **节点上别依赖 `git pull` 收代码**：repo 属 root、SSH 运维用户不同会
> `dubious ownership` 拒抓；远程下发文件用 stdin 直传
> （`ssh CMS "ssh NODE 'sudo -n tee <路径>'" < 本地文件`；`sudo -S` 会吃 stdin，
> 要 `cat >/tmp/x` 再 `sudo cp`）。

把打印的 **UPDATE** 贴进 Supabase（**只跑 UPDATE，不要跑它下面的 INSERT**——行已存在，INSERT 会多插重复）。
⚠️ **`reality_sni` 必须是纯域名**（如 `'www.microsoft.com'`）——复制时若被转成 markdown 链接
`[www.microsoft.com](...)` 要改回来，否则 Reality 握手废。

**纯 sing-box 节点必须用含本修复的 vpn-api**：早期 `/health`、`/stats` 无条件跑 `awg show`，
节点没装 awg 时会 `FileNotFoundError → 500`，导致 sync 把节点标 offline、选路里消失。
已修（缺 awg 时按 sing-box 状态上报）。装前 `git pull` 到含该修复的版本即可。

---

## 场景 B（历史）：存量 AWG 节点 → 双栈升级

**已于 2026-12 全部完成**，当时走 `04-singbox-setup.sh`（已删）+ nginx 回落。
存量节点如需收敛到当前结构，直接跑 `setup-node.sh`（幂等，不动客户端凭证）。

### DB `name` 大小写对照（**WHERE / NODE_NAME 必须用大写 DB name**）

| 服务端域名 | DB name |
|---|---|
| us01.dedione.mirrorspeed.com | `US01` |
| us02.dedione.mirrorspeed.com | `us02` ⚠️小写 |
| german01.tx.mirrorspeed.com | `FRA01` |
| spain01.ionos.mirrorquant.com | `ES01` |
| de02.nube.mirrorspeed.com | `DE02` |
| hk01.nube.mirrorspeed.com | `HK01` |
| jp01.ultahost.mirrorspeed.com | `JP01` |
| sg01.ultahost.mirrorspeed.com | `SG01` |

> UPDATE 确认命中（Supabase 对无 RETURNING 的 UPDATE 一律显示 “Success. No rows returned”，
> **不代表 0 行**）：
> ```sql
> SELECT name, endpoint, sb_enabled, reality_sni FROM vpn_servers WHERE name='<大写DB name>';
> ```
> 看到 `sb_enabled=true` 即成功。若 `name` 大小写/取值与 WHERE 不符才是真没命中。

---

## 场景 C：控制机（节点状态 / 用量 / 配额同步）

**只装在一台**（当前 = **FRA01 / VM01-FRA-DE**）。需要 Supabase service_role key。

```bash
cd /opt/mirrorspeed && git pull
sudo bash vpn/11-sync-servers-setup.sh   # service key 从 /etc/mirrorspeed/sync-servers.env 读
```
- 频率：节点同步每 **2min**（`ms-sync-servers.timer`）。
- 限速（**每台节点**各自跑一份）：唯一方案 = `ms-singbox-bandwidth`（TC+HTB/ifb0，
  限速值从 Supabase `get_ratelimit_config` 读；`ms-singbox-bandwidth.timer` 每 5min 自愈+拉新值）。
  ~~`09-ratelimit-setup.sh`（awg0）已弃用随 AWG 一起下线~~。

---

## 验证清单

```bash
# 节点本机：
ss -ltnp | grep -E ':443|:18443|:8443'        # 443=sing-box, 18443=hy2, 8443=vpn-api
curl -m5 -sS -o /dev/null -w '%{http_code}\n' https://<域名>:8443/health          # 200
curl -sk -X POST https://127.0.0.1:8443/peers/ensure -H 'content-type: application/json' -d '{}'  # 401/403/422，绝不能 405/000

# 控制机(FRA01)：
journalctl -u ms-sync-servers.service -n 6 --no-pager   # 该节点不再出现在 failures
# DB：
#   SELECT name, status FROM vpn_servers WHERE name='<大写DB name>';  → online
```
最后：**新版客户端**退出重开，连该节点，快速/强力都应真正上网（连时 vpn-api 自动
`ensure-peer` + `singbox/user/ensure` 下发凭证）。

---

## 踩坑总结（排查时逐条对照）

1. **DB name 大小写 / 取值不一致**：`WHERE name='US02'` 匹配不到小写 `us02` → UPDATE 0 行 →
   `reality_pbk`/`hy2_obfs`/`sb_enabled` 全没写进去 → 新客户端连上但上不了网。**建议 WHERE 一律用
   `endpoint`**（`WHERE endpoint='us02.dedione.mirrorspeed.com'`），绕开大小写坑。
   - **Supabase 结果面板会把域名显示成 markdown 链接**（别信显示）；核实真实值用 `select length(col), col`：
     纯 `www.microsoft.com` 的 len=17。SELECT 的 "no rows" = 真 0 行（UPDATE 的 "no rows" 不是）。
   - **安装脚本重跑会换 reality 密钥 + hy2 obfs** → 重跑后必须用**最后一次**打印的 SQL 重新同步
     `reality_pbk`/`hy2_obfs`，否则 pbk 对不上、obfs=null → 症状「已连接但上下行 0、反复断连」。
2. **reality_sni 被 markdown 污染**：复制 SQL 时裸域名被转成 `[www.microsoft.com](...)` → SNI 错 → Reality 废。贴纯域名。
3. **Reality 握手失败 `processed invalid connection`**：pbk/short_id/SNI 对不上。每跑一次安装脚本都**重新生成** reality 密钥，必须用**最后一次**的 SQL。
4. **hy2_obfs 下发成 NULL**：服务端无条件启 salamander obfs，DB 给 NULL → 快速握手被丢。脚本已输出真实 obfs 值。
5. **纯 sing-box 节点 /health、/stats 返回 500**：vpn-api 无条件跑 `awg show`，节点没 awg → FileNotFoundError。已修（缺 awg 按 sing-box 状态上报）；`git pull` + 重启 vpn-api。
6. **已连但上不了网（unknown UUID / hy2 密码不符）**：凭证没下发。两因：
   - `api_url` 走了 nginx `/vpn-api`（http 反代 https:8443 → 502）→ 改 `https://<域名>:8443` 直连；
   - vpn-api 两份 main.py 曾分裂（一份有 `/peers/ensure` 无 singbox）→ 已合并成顶层 `vpn-api/main.py`
     一份（`vpn/` 内旧分叉已删），**git pull 后必须重启 vpn-api**。
7. **防火墙**：存量节点 `table inet enterprise-fw`（policy drop），需放行 `tcp 8443`、`udp 18443`、`udp 50000-60000`（setup-node 已含；手动节点确认放行）。
8. **证书**：hy2 需 TLS；脚本自动复用本机 `*.mirrorspeed.com` LE 证书。用每台**自己**的域名，别照抄示例域名。
9. **vpn-api 老配置（明文 http + 仅 127.0.0.1）→ curl 全 000**：早期装的节点 `ExecStart` 是 `--host 127.0.0.1`（明文、仅本机），靠 nginx 反代；新模型要求直连 TLS、绑 0.0.0.0。setup-node 已用 drop-in 自动修正。手动修：
   ```bash
   mkdir -p /etc/systemd/system/vpn-api.service.d && cat > /etc/systemd/system/vpn-api.service.d/tls.conf <<EOF
   [Service]
   ExecStart=
   ExecStart=/opt/mirrorspeed/vpn-api/venv/bin/uvicorn main:app --host 0.0.0.0 --port 8443 --ssl-certfile /etc/letsencrypt/live/<域名>/fullchain.pem --ssl-keyfile /etc/letsencrypt/live/<域名>/privkey.pem
   EOF
   systemctl daemon-reload && systemctl restart vpn-api
   ```
10. **nginx 443 配置查找**：`sites-enabled` 多是符号链接，`grep -r` 不跟随 → 脚本 `set -e` 无声停在早期步骤。已改 `grep -R` + `readlink -f`。
11. **证书续期（双栈节点）**：443=sing-box 使 webroot 自动续期失败（重定向到 443→404）；用 `certbot --standalone`（临时停 nginx）续。
12. **限速装了但计数全零 = tc ingress 先于 conntrack**（DK01 实踩 2026-12-19）：flower `ct_mark`
    只读 skb `_nfct` 不查表，必须前置 `matchall action ct continue`（act_ct 查表挂 _nfct）。
    `act_connmark` 在部分 5.15 内核 finit_module 静默 EINVAL（SG01/ES01；act_ct 正常）。
    验证：`python3` socket `SO_MARK=1/2` 发包 → `tc -s filter/class` 计数应涨（`apt install conntrack`
    后 `conntrack -L` 可看到 mark=1/2 条目）。
