# AGENTS.md — MirrorSpeed VPN 工程手册

> 给在本仓库工作的 AI agent / 新同学的「先读这一篇」。涵盖：模块地图、架构数据流、
> 如何部署、如何发包、如何调优、开发注意事项与踩过的坑。
> 细节文档在 `docs/`，本文件是索引 + 不写在代码里的约定。

---

## 0. 产品与命名约定（硬性）

- 商业 VPN。英文名 **MirrorSpeed VPN**，中文壳「**镜速加速器**」。
- 仓库：`github.com/MirrorTechGroup/mirrorspeed`，**主分支 `main`**（不是 master）。
- **对外一切**（服务名、目录、日志、二进制、UI）统一用 **MirrorSpeed**，不出现 `awg`/`amneziawg`。
- **中文壳不出现「VPN」字样**（合规），用「加速器」。
- git 提交署名：`Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>`。
- 工作习惯：**改完代码立即 commit+push 到 main，不等用户问**（见 memory `feedback_always_commit`）。

---

## 1. 模块地图

| 目录 | 技术栈 | 职责 | 部署在哪 |
|---|---|---|---|
| `client/` | Flutter (Dart) | Android/Windows/iOS/macOS 客户端 | 用户设备 |
| `portal/` | Next.js 14 + TypeScript | 官网 + 移动端 API + 计费 + 博客 + cron | **Vercel**（推 main 自动部署）|
| `vpn/` | Bash + Python | 单节点部署脚本（01→11）+ 控制机同步程序 | 每台 VPS（Ubuntu 22.04/24.04）|
| `vpn-api/` | FastAPI (Python) | 每节点管理 API（peer/singbox 下发、状态）| 每台 VPS，`:8443` TLS |
| `portal/supabase/migrations/` | SQL | 数据库 schema/RLS/RPC | **Supabase**（Postgres）|
| `blog.mirrorspeed.com/` | WordPress 主题 (PHP) | `mirrorspeed-blog` 主题源码 | **Hostinger**（wp-admin 在线编辑/上传）|
| `docs/` | Markdown | 架构/迁移/排障文档 | — |

### 1.1 client/lib 子模块
- `providers/`：`vpn_provider.dart`（优质节点连接状态机，核心）、`shared_node_provider.dart`（免费机场）、`auth_provider.dart`。
- `vpn/`：`proxy_core_engine.dart`（sing-box 引擎，MethodChannel `mirrorspeed/singbox`）、`singbox_config.dart`（生成 sing-box 配置：路由/DNS/分流）、`singbox_windows_runner.dart`（桌面子进程）、`vpn_engine.dart`（接口 + `VpnStage`/`EngineKind`）。
- `models/`：`singbox_premium.dart`（优质节点协议参数契约）、`server_config.dart`、`free_node.dart`。
- `services/`：`api_service.dart`（调 portal，带域名 failover）、`ad_service.dart`（AdMob）、`iap_service.dart`（内购）、`app_proxy_store.dart`（分应用）、`port_hopping.dart`、`ws_relay_service.dart`、`free_node_service.dart`、`desktop_tray.dart`。
- 原生 sing-box：`packages/singbox_flutter/`（插件）、`android/.../kotlin/.../`（VpnService）、`ios_macos_native/SingboxTunnel/`（NEPacketTunnelProvider）。
- 智能分流资源：`assets/routes/cn_cidr.txt`（约 106 条 CN CIDR，非 Apple 用）；Apple 用打包的 `.srs` rule_set。

### 1.2 portal API 路由（`portal/src/app/api/`）
- 移动端：`mobile/configs`（下发节点+凭证）、`mobile/ensure-peer`（按需 provision）、`mobile/device`、`mobile/referral`。
- 计费：`billing/*`、`webhooks/stripe`、`iap/apple/*`。
- 展示/下载：`servers`、`releases/latest`、`download`、`announcement`、`geo`。
- 管理：`admin/*`、`blog/*`、`refund`、`support`。
- **cron**（见 §5）：`cron/check-subscriptions`、`cron/gc-peers`、`cron/gc-refund-blobs`、`cron/collect-stats`。

### 1.3 节点脚本（`vpn/`，2026-12-19 大清理后）
**唯一安装入口 = `setup-node.sh`**（收敛安装器，fresh/existing 两模式，内置全部步骤）。
幸存文件：`ratelimit/`（限速）、`node-usersync.sh`+`ms-usersync.{service,timer}`（每 10min 对账）、
`11-sync-servers-setup.sh`+`sync-servers/`（CMS 状态回写 agent）、`monitor/`（CMS 监控）。
**已删除**（勿从 git 历史复活）：`install.sh` + `01~12` 编号脚本、`fix-cert/fix-subnet-acl/reset-peers`、
`vpn/vpn-api/`（旧分叉 main.py，缺 `users/sync`）、`vpn/free-nodes/`、`vpn/docker/`。

### 1.4 ⚠️ AWG 已全面弃用（2026-12，脚本已于 12-19 删除）
**所有节点/客户端只用 sing-box**。AWG 时代的安装/管理脚本（install.sh、03-amneziawg、
04-wstunnel、08-port-hopping、06-peer-manager、09-ratelimit 等）**已从仓库物理删除**；
存量机上 awg0/相关残骸"留着无害"（2026-12-15 决策）。
限速唯一方案 = `vpn/ratelimit/ms-singbox-bandwidth.sh`（TC+HTB/ifb0，见 §2 限速节）。

### 1.5 节点 SSH：一律经 CMS 跳板（硬性）
**所有 SSH 到 VPS 的操作必须经 CMS 控制机跳转**——节点 SSH 已按源 IP 收口，
本机直连会被防火墙 timeout。**不要尝试直连节点**。
- 本机 → CMS：`ssh -i ~/.ssh/oracle_cms.key -p 42122 mirrorspeedcms@141.147.9.60`
  （key 位置：`~/.ssh/oracle_cms.key`；mirrorspeedcms 有 NOPASSWD sudo；CMS sshd 在 **42122** 非标端口）
- CMS → 节点：CMS 上 `~/.ssh/config` 已配好 10 台 Host 别名（`ssh JP01` 直达），
  用 `~/.ssh/fleet_jump` key；`/usr/local/bin/ms-ssh` 是带序号的交互菜单。
- 特殊账户：FRA01=ubuntu(sudo 免密)、DK01=administrator(sudo 免密)、
  ES01=goalkeeper(sudo 密码 `)OKM@1qaz`)、SG02=root@:22022、其余 root。
- 批量操作模板：`ssh -i ~/.ssh/oracle_cms.key -p 42122 mirrorspeedcms@141.147.9.60 'bash -s' <<'REMOTE' ... ssh NODE 'cmd' ... REMOTE`

---

## 2. 架构数据流（必须理解）

**三种协议 / 三个模式**（优质节点，sing-box）：
| 模式 | 协议 | 端口 | 抗封锁 |
|---|---|---|---|
| 快速 | Hysteria2 (UDP/QUIC, salamander obfs) | 监听 UDP 18443，客户端在 50000-60000 跳跃(nft 重定向到 18443) | 高(QUIC 国内偶被限速) |
| 强力 | VLESS + Reality (TCP) | **标准 443**，与 nginx 共用(Reality 回落) | 最高(伪装成普通 HTTPS) |
| 超级 | VLESS+WS+TLS 经 Cloudflare | 443/CF | 阶段 2，未开 |

**AWG 已弃用，全部 sing-box**（见 §1.4）：存量双栈机上 awg0 残骸无害留置，但新装机只开
sing-box。后端按 `vpn_servers.awg_enabled`/`sb_enabled` 下发：sb 节点拿 `singbox` 块。

**限速（唯一方案 = TC+HTB，`vpn/ratelimit/ms-singbox-bandwidth.sh`）**：
**每用户限速，绝不做整档聚合**。vpn-api `_sync_tier_routing` 给每个用户建独立 outbound
`u-free-<name>`/`u-paid-<name>`，mark=`0x1100|slot`(免费)/`0x2200|slot`(付费)，
slot=crc32(用户名)&0xFF → nft `inet msbw` 存 connmark → WAN clsact ingress 双链：
**主=`matchall action connmark`（恢复完整 mark 含 slot→skb）+ `mirred`→ifb0**；
**备选（act_connmark 缺失内核，SG01/ES01）= `protocol ip [+ipv6] matchall action ct`
→ 512 条 `flower ct_mark` 逐值匹配 + `skbedit` 原值盖章(保 slot) → `mirred`→ifb0**
（⚠️ 只许挂 ip/ipv6 过滤器，`protocol all` 的 act_ct 会杀 ARP/VLAN 帧 → 整机断网，见 §7.14）。
→ ifb0 HTB：fw `0x1100/0xFF00`→1:2(免费父类,rate=LINK 仅容器)、`0x2200/0xFF00`→1:3(付费父类)，
父类下 `flow hash keys mark divisor 256` 散列进 256 个叶桶（1:100+/1:300+，叶限速=DB 值）。
**限速值=每用户独享**：DB `ratelimit_*_mbit`（mbit≤0=不限速），RPC `get_ratelimit_config`。
撞桶（两用户 slot 相同）才共享一桶。**只限下行**。
`ms-singbox-bandwidth.timer` 每 5min 重跑：自愈 + 拉 DB 新值。
fail-open：`act_connmark`/`act_ct` 都缺则不限速（act_connmark 在部分 5.15 内核静默 EINVAL——SG01/ES01）。
⚠️ `struct_ok` 检查必须用 `grep -c` 不用 `-q`（512 类大输出早退 SIGPIPE→tc 死→假重建）。

**Reality 占 443 + nginx 回落**（`NGINX_FALLBACK=1`）：nginx 从公网 443 挪到 `127.0.0.1:8080`，
Reality 占 443 并把「非 Reality 流量」（老客户端健康探测 / wstunnel 强力 / 普通 HTTPS）透明回落给
本机 nginx → 老客户端零影响。

**按需 provision（on-demand）**：
1. 客户端连接前/打开节点列表时调 portal `POST /api/mobile/ensure-peer`。
2. portal（Vercel 服务端）从 DB 读节点 `api_url`+`api_secret`，**直连节点 `https://<域名>:8443`**：
   - `awg_enabled!==false` → `POST /peers/ensure`（幂等，推 client 公钥，不生成密钥）；
   - `sb_enabled` → `POST /singbox/user/ensure`（把设备 UUID+hy2 密码写进 `/etc/sing-box/config.json` 的 users 并 reload）。
3. 设备密钥由 portal `device-crypto.ts` 的 `ensureDeviceCrypto` 生成（每设备一份全局 WG 密钥对 + `sb_uuid` + `hy2_password`，存 `vpn_devices`）。
4. **顺序坑**：ensure-peer 先 AWG 后 singbox，AWG 失败会 `return` 短路 singbox（见 §7）。

---

## 3. 部署

### 3.1 节点安装/收敛（全新 + 存量同一条命令）
```bash
# VPS 上(Ubuntu 22.04/24.04，需 sudo)
cd /opt/mirrorspeed && git pull
DOMAIN=<节点域名> bash vpn/setup-node.sh
```
内置全部步骤（内核调优/sing-box/vpn-api/限速/对账/防火墙），无需编排编号脚本。
**完整流程 + 全部踩坑见 [docs/node-setup.md](docs/node-setup.md)（节点安装唯一入口）。**

**DB name 必须大写精确匹配**：`US01 / FRA01 / ES01 / DE02 / HK01 / JP01 / SG01`（us02 小写，已开通）。
域名映射：german01→FRA01、spain01→ES01（域名是 `mirrorquant.com`）。
**远程下发文件到节点**：节点 repo 有 git "dubious ownership" 问题且 SSH 收口，
用 stdin 直传而非 git pull：`ssh CMS "ssh NODE 'sudo -n tee /opt/mirrorspeed/<文件>'" < 本地文件`
（注意 `sudo -S` 会吃掉 stdin——要 `cat > /tmp/x` 再 `sudo cp`，别 `sudo -S tee`）。

### 3.3 portal（Vercel）
推 `main` 自动部署。改了 `mobile/*`、`device-crypto` 等**务必确认 Vercel 实际部署版本 ≥ 该提交**
（排查 provision 问题时先看 vpn-api 日志有没有 Vercel 来的 POST）。

### 3.4 数据库（Supabase）
迁移在 `portal/supabase/migrations/`，按文件名顺序在 Supabase SQL Editor 执行。
sing-box 相关：`20261003_singbox_migration.sql`（vpn_servers 加 sb_enabled/awg_enabled/reality_*/hy2_*/ws_*）、
`20261004_singbox_device_creds.sql`（vpn_devices 加 sb_uuid/hy2_password_enc）。

### 3.5 控制机状态同步（替代 Vercel 高频 cron）
仅在**一台**机器装（需 Supabase service_role key，权限 600）：
```bash
SUPABASE_SERVICE_KEY='<service_role>' bash vpn/11-sync-servers-setup.sh
```
每 60s 探所有 active 节点 `/stats /health /peers`，回写状态、同步流量、暂停/恢复超额免费用户。
程序：`vpn/sync-servers/ms-sync-servers.py`、排障 `ms-diagnose.py`。

---

## 4. 发包（client）

- **正式发布**（Windows 上）：`client/release.ps1 <版本>`。读 `$env:MS_SUPABASE_ANON`、`$env:MS_CRON_SECRET`，
  注入 dart-define（SUPABASE_URL/ANON_KEY/API_BASE），产 **split-per-abi APK + AAB + Windows zip**，
  bump 版本、打 tag、建 GitHub Release、刷新 CN 镜像。参数：`-SkipAndroid`/`-SkipWindows`/`-DryRun`/`-WindowsOnly`。
  密钥存 `client/.release-secrets.local`（gitignore；见 memory `reference_ms_release_secrets`）。
- **iOS/macOS**：用户在 Mac 上打（`feat/ios-macos` → main）。
- **测试包**（不发布、不打 tag）：在 `client/` 下
  ```bash
  set -a; source .release-secrets.local; set +a
  flutter build apk --release --split-per-abi --no-tree-shake-icons \
    --dart-define=SUPABASE_URL="$SUPABASE_URL" --dart-define=SUPABASE_ANON_KEY="$SUPABASE_ANON_KEY" \
    --dart-define=API_BASE="$API_BASE"
  ```
  产物在 `client/build/app/outputs/flutter-apk/`（arm64 真机装 `app-arm64-v8a-release.apk`）。
  **⚠️ `source` 和 `flutter build` 必须在同一条命令/同一 shell 里**——分开执行 dart-define
  会传空串，SUPABASE_URL 编不进包 → 所有 Supabase 调用全挂（Google 登录报
  `Failed to open /auth/v1/authorize?... ShellExecute error code 2`）。Windows 包同理。
  验包：`grep -aoE '[a-z0-9]+\.supabase\.co' <app.so|libapp.so>` 应输出真实项目域名。
  **测试包一律用正式广告位，不传 `AD_TEST`**（用户明确要求；`kAdTestMode` 开关仅留作
  将来区分广告库存问题的诊断手段，默认不用）。
- 当前 `pubspec.yaml` 版本 `3.1.1`（release.ps1 每次发包自动 bump build 号，测试包手动改 +N）。
- **签名**：`client/android/key.properties` + `android/app/mirrorspeed-release.jks`（已配，release 自动签名）。

---

## 5. 自动程序 / cron

- **Vercel cron**（`portal/vercel.json`）：
  - `check-subscriptions` 每天 02:00；`gc-peers` 每天 03:30（清理孤儿/陈旧 peer）；`gc-refund-blobs` 每天 04:00。
  - 鉴权用 `CRON_SECRET`。
- **控制机 cron**（§3.5）：`collect-stats` 类的高频节点探测已从 Vercel 搬到自建 `11-sync-servers`，省 Vercel 开销。

---

## 6. 调优

- **连接提速**：连接前的 `ensurePeer` 已改为**后台非阻塞**（`vpn_provider.connect`）——它往返 Vercel 数秒、
  且列表页已预热 provision，阻塞在关键路径上纯浪费。计时日志：logcat 搜 `配置就绪耗时`/`引擎 start 返回`。
  若仍慢，候选：并行化配置构建、DNS 冷启动（首个域名解析等代理 DNS 建起）、tun `stack: system`（替 gvisor）。
- **分流颗粒度**（`singbox_config.dart`）：sing-box 规则引擎按 域名(domain_suffix)/IP(ip_cidr)/进程(process_name)/
  rule_set 组合匹配，远细于 AWG 的纯 AllowedIPs。广告域名强制走代理（解决国内直连 AdMob 被墙）。
  **sing-box 1.12+ 删了内置 geoip/geosite**：Apple 用打包 `.srs`（域名+IP 级），安卓/Windows 用 `cn_cidr.txt`（仅 IP 级）。
- **端口跳跃**：hy2 范围避开 AWG 的 30000-49999，用 50000-60000；sing-box `server_ports` 用冒号 `"50000:60000"`。

---

## 7. 开发注意事项 / 已知坑（高频，排查先看这里）

1. **`vpn_servers.name` 区分大小写**，且 ≠ 域名前缀。SQL `WHERE name` / 脚本 `NODE_NAME` 必须用大写 DB name，
   否则 UPDATE 0 行、`sb_enabled` 不变、新客户端连不上。见 memory `project_vpn_servers_name_casing`。
2. **两份 `main.py` 曾分裂**：`vpn/vpn-api/main.py`（07 部署源）与 `vpn-api/main.py`（顶层）。已合并统一，
   两份都须含 `/peers/ensure`+`/peers/remove`+`/singbox/user/ensure|remove`。改动两份保持一致。
   见 memory `project_vpnapi_two_mainpy`。
3. **存量节点 `api_url` 用 `https://<域名>:8443`（无尾斜杠，直连 vpn-api）**，不要经 nginx 的 `/vpn-api`
   （nginx 以 http 反代 https 的 8443 会 502 → portal provision 失败 → 新客户端"已连接上不了网"）。
4. **`git pull` 后必须 `systemctl restart vpn-api`**，否则跑旧代码（缺 `/peers/ensure` → 405 → 短路 singbox 下发）。
5. **Reality 参数每次跑 04 都会重新生成**，只用最后一次打印的 SQL，别混用旧 `reality_pbk`。
6. **hy2_obfs 必须下发真实值**（服务端强制 salamander obfs），SQL 里不能是 NULL。
7. **"已连接但上不了网"** 的两类根因：① Reality 握手失败 `processed invalid connection`=pbk/short_id/SNI 不符；
   ② 握手过但 `unknown UUID`/hy2 密码不符=设备凭证没 provision（查 vpn-api 日志有没有 Vercel 的 `POST /singbox/user/ensure` 200）。
8. **防火墙**（`table inet enterprise-fw` policy drop）要放行 `tcp 8443`、`udp 18443`、`udp 50000-60000`；
   04 的 `ufw` 分支对 nftables 节点无效。
9. **证书**：hy2 需 TLS 证书；04 自动复用本机 `*.mirrorspeed.com` LE 证书。各节点用**自己的**域名，别照抄示例。
10. **设备凭证只由 portal 自动下发**，别手动加 sing-box 用户（手动加的测试用户确认正常后可删）。
11. **提交 & 署名**：改完即 commit+push main；署名见 §0。
12. **博客站 blog.mirrorspeed.com**（Hostinger 共享主机，无 SSH）：wp-admin 走密码登录 + REST API（需 `X-WP-Nonce`，从 admin 页 `wpApiSettings.nonce` 提取，会过期要重新拿）。
    采集链：**WPeMatico 激活中**（REST /wp/v2/plugins 不列它，以 plugins.php 为准）。两个 campaign：
    - **id=164「MirrorSpeed CN」**：拉 `decemberpei.cyou/rssbox/wechat-*.xml`（16 个公众号源），**该 feed 的 description 只有标题、无正文**；
    - **id=57「MirrorSpeed EN」**：4 个活源 feedburner/TheHackersNews、krebsonsecurity、blog.torproject.org、xz.aliyun.com；已摘 3 死源（threatpost 最后条目 2022-08、restoreprivacy 2024-11、evilcos.me 2017-10）。campaign 配置存 post meta `campaign_data`（数组，`campaign_feeds` 子键）；每 feed 另有 `_lasthash_<规范化url>` meta 去重。改 feed 用一次性 snippet id=32（已停用，备份在 option `ms_feedfix_backup_57`）。
    线上修复（Code Snippets，源码副本都在主题 `functions.php`）：
    - **id=5** `mirrorspeed_wechat_fulltext`：`wp_insert_post_data` 抓 `mp.weixin.qq.com` 原文抽 `#js_content` 写回 `.feed-content` + 填摘要；
    - **id=6** `wp_head` 输出 `referrer no-referrer`（mmbiz 微信图防盗链，带 Referer 返回占位图）；
    - **id=34→43（v9.0，激活）** 采集后处理：含 weixin 链接的文章 → `pll_set_post_language('zh')` + 中文分类「公众号精选」、首图 sideload 为本地特色图、回填 excerpt、调度 Groq 翻译——**增量式**（`openai/gpt-oss-120b`，key 池在 snippet 顶部 `MS_GROQ_API_KEYS` 数组（多 key 轮转））：免费档 TPM=8000，一次全量必 429 → 状态存 `_ms_t_state` meta，每次 cron tick 按 40s 时间预算连续翻块（1800 字/块、块间 2s），429 按 Groq 报的 try-again 时长拉黑该 key（transient ms_groq_dead_N）立即换下一个，全死睡到最近恢复时刻，翻完才发英文版+互链。`pll_get_post` 链接可能指向已删文章 → guard 用 `get_post()` 存在检查。存量 `ms_fix_zh_batch` 分批改归中文；
      - v8.4+：发布 EN 版前检测标题仍含 CJK → 用 `src_title` 重译，失败不发（不再回退中文标题）；英文 slug 由英文标题生成；
      - v8.7-8.9 管理员修复端点（`/wp-admin/?...`，admin_init 只认 wp-admin 上下文，前台 GET 会被 LiteSpeed 缓存吃掉）：`?ms_rtlist=1` 列 CJK 标题 EN 帖、`?ms_retitle=now` 批量重翻、`?ms_fixlang=now` 80/轮回写误标 zh、`?ms_setlang=<eid>&z=<zid>` 修回 en + 重建语言组。**REST `POST /wp/v2/posts/{id}` 只改 title+slug 会把 Polylang 语言重置为 zh**——改完必须 ms_setlang 修回；
      - **v9.0 主题分类路由**：8 对 zh/en 分类（security/ai/privacy/deepdive/tutorial/industry/tech ×2 + 公众号精选↔Curated Feeds），`ms_topic_cat_ids(key)` 幂等建对 + `pll_save_term_translations`；`ms_topic_key` 按标题+正文前 3000 字关键词打分（全 0 → tech 兜底）。微信 zh 帖 = [公众号精选, zh_topic]，EN 翻译 = [Curated Feeds, en_topic]，EN feed 帖 = [en_topic]。`?ms_recat=now` 60/轮回填存量（2052 篇已跑完）；feed 带入的 ~90 个垃圾分类（公司名/邮箱/CVE 号）已 REST DELETE 清光；
    - **id=9（已停用）** SEO meta：og/twitter card/canonical/shortlink/Article JSON-LD——Rank Math 免费版跑完 Setup Wizard 后已接管全部 meta 输出（含 sitemap_index.xml、GSC、分析器），**两者不能同时开（meta 双份）**，源码留作备用；
    - **id=24 seo-extras**：补 RM 免费版缺口——图片 alt 兜底（附件 alt→父文章标题）、`auto_update_plugin` 全开、幂等写 tagline/`rank-math-options-titles` 首页 title+desc/LiteSpeed `optm-css_min`+`optm-js_min`；
    - **id=27 ms-content-cleaner-v2（激活中）**：采集文清洗+SEO 补强——`wp_insert_post_data` 导入即剥 `feed-hidden-info` 隐藏元数据块（WPeMatico campaign 模板带入 post_content，display:none 像 cloaking）+正文 h1→h2（修双 H1）+英文长标题短 slug（前6词）；`the_content` 尾部双语 ms-vpn-cta 产品内联块；`admin_init ?ms_boost_clean=1`（`&reset=1` 重置游标）管理员内联批处理 200篇/请求 + `ms_content_clean_batch` WP-Cron 30篇/tick 兜底（`$wpdb` 直写防重触发 id=17 翻译钩子）。★raw post_content 里 hidden-info 块是纯 `\r\n` 换行无 `<p>`（`<p>` 是 wpautop 渲染加的）→ 正则锚「采集任务ID」后 `(</p>)?` 可选 + div 深度感知兜底；
    - **id=30 ms-tdiag-v3（激活中）**：翻译管线诊断——`/wp-admin/?ms_t_diag=<id>` 看 `_ms_t_state`+下个 tick，`?ms_t_kick=<id>` 同步跑一次 handler（绕 cron），`?ms_t_probe=<id>` 把当前待翻 chunk 原样发 Groq 看真实 HTTP 码/错误体；
    - **Groq 真瓶颈是 TPD 日额度**：免费档 tokens-per-day=200,000/天（不限每分钟那么紧），一篇 65KB 文章 ~61 块×~2k tokens≈122k tokens——一天最多翻 1-2 篇长文；打满后全队列 429（"try again in Xs"=窗口滑动后自动恢复）。要提速：加第二个 Groq key 轮换，或升付费档；
    - **已停用**：id=25（v1 正则要 `</p>` 对 raw 全失配）、id=26（v1 boost）、id=28/29（tdiag v1/v2）；
    - **WPeMatico campaign 模板坑**：campaign 164 的 Post Template 带了 feed meta 页脚（Feed地址/图标/采集任务ID），以 hidden div 写进每篇 post_content——id=27 已管道+存量双清（~1663 篇全扫完）；存量清洗走 `?ms_boost_clean=1` 内联批，别靠 wp-cron 驱动（WPeMatico 重任务挤占 cron 锁）；
    - **id=23 pll-disable-browser-lang v6**：修「zh 访客点 English → / 被 Polylang 302 弹回 /zh/」——根因是 `polylang.browser=1` 浏览器语言检测（cookie+Accept-Language 双输入）。filter 拦不住（PLL 在 plugins_loaded 早期读完 option 缓存）→ **幂等 update_option 把 browser 持久改 0**。勿用 `wp_redirect` 返 false 兜底（PLL 调完 exit → 200 空页面白屏）。
    **Polylang 默认语言是 English**（1671 篇曾全落英文「未分类」id=13；zh 首页 `/zh/`）。**Rank Math 免费版已跑完 Setup Wizard 接管 SEO**（meta/sitemap_index.xml/GSC/分析器），id=9 停用留作备用；WP 自带 `wp-sitemap.xml` 301 到 RM 的 `sitemap_index.xml`。
    **WAF**：theme-editor.php 的 PHP POST 403；Code Snippets REST **POST 新建能过、PUT 改代码被拦（小 JSON 如 `{"active":true}` 可过）** → 改 snippet = 新建 + 停旧的。LiteSpeed 缓存在跑，改后要 touch 文章触发清缓存。
13. **「快速模式已连接但不通」第三类根因——多公网 IP 网卡上的裸 `redirect`**（ES01 实踩 2026-12-18）：
    裸 `udp dport ... redirect to :PORT` 会把包 DNAT 到**网卡主地址**。若客户端拨入的是本机**次地址**，
    回包源地址与 conntrack 记录的回复元组不匹配 → 内核不做反向 NAT → 回包源端口保持真实端口
    （不是客户端拨的跳跃口）→ 客户端侧 NAT 丢包 → QUIC 握手超时。表现：直连 hy2 端口通、跳跃段全死。
    **修：显式 `dnat ip to <域名A记录>:端口`**（域名 IP 是本机地址时）。04-singbox/setup-node/08-port-hopping
    已打补丁。排查顺序：直连 :18443 通不通 → tcpdump 看回包 sport 是否还原为跳跃口 → `conntrack -L` 看回复元组。
    ES01 的 `goalkeeper` sudo 密码在运维处索取；`/etc/nftables.conf` 需含 `include "/etc/sing-box/nftables.nft"`（防 flush 冲表）。
14. **tc ingress 跑在 conntrack 之前 → `flower ct_mark` 裸用永远匹配不上**（DK01 实踩 2026-12-19）：
    clsact ingress 在 `__netif_receive_skb` 阶段执行，早于 PREROUTING 的 conntrack(-200)，
    skb `_nfct` 为空；flower 的 `ct_*` 只读 `_nfct` 指针、**不查表**。症状：规则装得上、
    计数器永远 0、限速静默失效。`act_connmark` 自带表查询能工作，但它**在部分 5.15 内核
    `finit_module` 静默 EINVAL**（vermagic/文件均正常、零 dmesg——供应商缺陷）。
    **⚠️ `protocol all` + act_ct = 杀机**（2026-12-19 事故，1~17min 延迟发作、需机房控制台）：
    `tcf_ct_skb_nf_family` 只认 IPv4/IPv6，ARP/VLAN/LLDP 等一切非 IP 以太帧走 `goto drop`
    → ARP 应答被杀 → 网关邻居表饿死 → 全端口 L2 断网（死亡延迟=ARP 缓存余量，故无规律）。
    US01/us02/SG01/DE02/HK01 五台实踩下线。**act_ct 只允许挂在 `protocol ip`/`protocol ipv6`
    过滤器上**（非 IP 帧不进 action，drop 路径无执行机会）——脚本现以此形态作为
    act_connmark 缺失内核（SG01/ES01）的备选链，SG01 实测端到端命中且稳定存活。
    验证：`python3` socket `SO_MARK=36`（⚠️ 不是 25——25 是 SO_BINDTODEVICE）发包 →
    `tc -s filter/class` 计数应涨；`conntrack` CLI 部分节点未装，`apt install conntrack`。
15. **限速 fail-open 是静默的**：msbw 表被 `flush ruleset` 清掉 / tc 结构缺失时，
    限速放开但监控看不出来，只有带宽爆才发现 → timer 每 5min 自愈；长期解 = `/node/snapshot`
    加 shaping 状态上报（**待做**）。
16. **节点侧操作两坑**（12-19 实踩）：① 节点 repo `git fetch` 报 `dubious ownership`
    （repo 属 root、SSH 用户不同）→ 下发文件走 stdin 直传，别依赖节点 git；
    ② `sudo -S` 从 stdin 读密码会把剩下的 stdin 当密码/数据吃掉——**写文件必须
    `cat > /tmp/x` 再 `sudo cp`**，`echo pw | sudo -S tee file` 会把文件截成 0。
17. **`git add -A` 会把仓库里未跟踪的工作垃圾（.env.vercel、blog 调试文件、ES01 密码脚本）
    一起提交**：GitHub push protection 会拦含密钥的 push（已拦过一次）。提交只 add 具体文件。
18. **「相关资源」外链（profile 页 5 图标）由 portal 下发**，端点 `/api/app/links.json`。
    改链接不改代码：往 Supabase `app_config` 表写一行
    `key='app_links', value='{"version":N,"links":[{"key":"github","url":"...","label":"GitHub"},...]}'`
    （`ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value`；**links 数组必须写全**，
    漏掉的项客户端不显示）。无该行时回落 `api/app/links.json/route.ts` 内置 DEFAULTS。
    客户端 `AppLinksService` 按 `kAppVersion` 固化缓存：仅首次安装/版本升级拉一次，
    失败回落旧缓存→内置默认。图标映射在 `profile_screen._ResourcesSection`
    （github/telegram/x=SVG 染色，airlane/poolvip=PNG 官网 favicon，未知 key=link 兜底）。

---

## 8. 进度与待办

**已完成**：免费机场(sing-box libbox)、优质节点 sing-box 迁移、存量节点双栈升级、按需 provision 全链路、
连接提速（ensurePeer 非阻塞）、**TC+HTB 限速统一部署 10/10 + DB 驱动限速值 + act_ct 链端到端验证**（2026-12-19）、
Android 默认 gVisor tun 栈（system 栈在部分设备静默丢包且不可探测）。

**待办**：① 超级层（VLESS+WS over Cloudflare）阶段 2；② iOS 真机验证（Mac）；③ 首连延迟进一步优化；
④ Google Play Billing；⑤ `/node/snapshot` 上报 shaping 状态（限速哑火可视化）；⑥ 到期移除节点 awg0 残骸。

> 相关文档：**`docs/node-setup.md`（节点安装/升级/运维唯一入口，含踩坑）**、
> `docs/singbox-migration.md`（迁移总方案/设计背景）、`docs/on-demand-provisioning.md`、
> `docs/troubleshooting-connectivity.md`。
