# 节点安装脚本 —— 现状清单 + 收敛方案（待审）

> 目的：把 `vpn/` 下十几个历史脚本收敛成**一个幂等的 `setup-node.sh`**，支持
> 全新装机 / 存量回填两种模式，内置：sing-box 核心 + 高性能(hy2 Brutal / smux) +
> 内核/网卡/CPU/内存调优 + 快速连接 + 精简上报通道 + 分级限速 + 对账 agent。
> **本文件是给 lonzo 审阅的方案，不是最终脚本。** 审完再写 `setup-node.sh`。

---

## 1. 现状清单（`vpn/*.sh`）

| 脚本 | 作用 | 架构归属 | 收敛去向 |
|---|---|---|---|
| `install.sh` | 交互式总编排（DNS 校验、生成 per-node 密钥、按序跑子脚本） | 通用 | **重写**为 setup-node.sh 主体 |
| `01-system-tune.sh` | sysctl：BBR+fq、128MB 缓冲、somaxconn、fastopen、mtu_probing | 核心 | **合并**→ 模块「内核/网络调优」 |
| `10-system-optimize.sh` | 进一步系统优化（file-max/ulimit/CPU 等） | 核心 | **合并**→ 同上 |
| `04-singbox-setup.sh` | sing-box 服务端（hy2 + vless-reality）+ clash_api | 核心 | **合并**→ 模块「sing-box 核心」 |
| `05-nftables-setup.sh` | nftables 防火墙策略 | 核心 | **合并**→ 模块「防火墙加固」 |
| `07-vpnapi-setup.sh` | vpn-api（FastAPI :8443），per-node 密钥 | 核心 | **合并**→ 模块「管理 API」 |
| `08-port-hopping-setup.sh` | **AWG** 时间派生端口跳变(HMAC-time → iptables DNAT→51820) | **遗留** | **弃用**（这是 AWG 的,不是 hy2 的；hy2 跳变在 04,见下 §2.10 核实结论） |
| `12-usersync-setup.sh` + `node-usersync.sh` | 阶段二全量对账 agent（拉 tier、维护用户 + 限速打标） | 核心 | **合并**→ 模块「对账 agent」 |
| `ratelimit/ms-singbox-bandwidth.sh` (+.service) | 分级下行限速（tc/ifb/nft，free4M/paid20M） | 核心(新) | **合并**→ 模块「分级限速」 |
| `monitor/backfill-node.sh` | 存量节点回填（注入 clash_api + 新 main.py + usersync） | 核心(新) | **并入** setup-node.sh 的「存量模式」 |
| `monitor/setup.sh` | Oracle 采集器安装（非节点侧） | 控制面 | 保留（Oracle 专用，不进 setup-node.sh） |
| `02-nginx-setup.sh` | Nginx TLS 前置 + 静态站 + 路径分流 | **遗留(AWG期)** | **弃用**（纯 sing-box reality 直接吃 443，无需 nginx） |
| `03-amneziawg-setup.sh` | AmneziaWG 核心隧道 | **遗留** | **弃用**（新节点不装 AWG） |
| `04-wstunnel-setup.sh` | WG-over-WS-over-TLS 封装 | **遗留** | **弃用** |
| `06-peer-manager.sh` | AWG peer 管理 | **遗留** | **弃用** |
| `09-ratelimit-setup.sh` | AWG 上的 tc 限速（挂 awg0） | **遗留** | **弃用**（对 sing-box 无效，已被 ms-singbox-bandwidth 取代） |
| `11-sync-servers-setup.sh` | 节点每 2min 回写 vpn_servers.status 到 Supabase | 过渡 | **见 §4 开放决策**（与 Oracle 采集器职责重叠） |
| `fix-cert.sh` | 续期节点管理域名证书（443 冲突处理） | 核心 | **并入** setup-node.sh「证书」模块 + 保留独立工具 |
| `fix-subnet-acl.sh` / `reset-peers.sh` | AWG 网段 ACL / 清 peer | **遗留** | **弃用** |

**结论**：核心 9 个、遗留 8 个(08 归入遗留——它是 AWG 的端口跳变，非 hy2)。新节点是**纯 sing-box**，整条 AWG/nginx/wstunnel 链全部不装。

---

## 2. 目标 `setup-node.sh` 模块（建议顺序）

```
setup-node.sh  --mode fresh|existing  [--country DE --name FRA01 ...]
```

1. **preflight**：OS 校验(Ubuntu/Debian)、apt cdrom 清理、依赖(curl/jq/python3/nft/tc)、（fresh 才）DNS 校验。
2. **内核/网卡/CPU/内存调优**（合并 01+10）：
   - net：BBR + fq、rmem/wmem 128MB、udp_mem、somaxconn 65535、tcp_fastopen=3、mtu_probing、syn_backlog。
   - **conntrack 扩容**（低内存机默认过小→丢包，见 [[节点加固记忆]]）：nf_conntrack_max 按内存推算 + hashsize。
   - **网卡**：多队列(RPS/RFS/XPS)、offload（gro/gso/tso）按网卡能力。
   - **CPU**：governor=performance。**内存**：vm.swappiness 低、（可选）禁 THP。
   - file-max / ulimit nofile 1048576（systemd LimitNOFILE）。
3. **sing-box 核心**（04）：
   - vless-reality（443）+ hysteria2（18443 + 端口跳变段）。
   - **fresh 才生成 reality 密钥对**；**existing 绝不重生**（会废掉所有客户端——血泪坑）。
   - `experimental.clash_api`（127.0.0.1:9090，随机 secret）——快照在线数据源。
   - `experimental.v2ray_api` stats（127.0.0.1）——**Layer 2 在线精确到用户名**（见 §3）。
   - cache_file（持久 cache，加速冷启）。
   - **hy2 端口跳变(已核实线上生效)**:hy2 监听单口 `18443`,nft 把整段 `UDP HOP_MIN-HOP_MAX` **redirect 到 :18443**(承载 unit `ms-singbox-nft.service`,active+enabled);DB 存 `hy2_hop_min/max`→`/api/mobile/configs` 下发 `ports`→客户端 sing-box `server_ports:["min:max"]` 自行在段内跳。这是 hy2 自己的机制,**与 AWG 的 08(时间派生 HMAC)无关**,不需要共享 time-secret。抗"单 UDP 端口限速/封锁";协议级反 DPI 另由 `obfs: salamander`(已启用)负责。
     **统一跳变段(待定死)**:现网不统一——7 台 `50000-60000`、us02 `30000-49999`。`setup-node.sh` 应**定死一个标准段**(建议 `50000-60000`),existing 模式把 us02 对齐。
4. **高性能**：
   - hy2：Brutal 拥塞控制（`ignore_client_bandwidth` 策略 + up/down 协商）——对抗 GFW 丢包限速（见 [[GFW丢包记忆]]）。
   - smux：客户端侧多路复用（服务端 reality 原生支持，无需额外配置；文档化客户端参数）。
5. **防火墙加固**（05 + 新）：基础策略 + **:8443 爆破限速**（new-conn rate-limit）+ 443 洪水防护(ms_ddos，别按单 IP 并发封会误伤 CGNAT)。**:8443 收口白名单仅 Oracle** = 待 #1-B/C 完成后开启（开关）。
6. **管理 API**（07）：vpn-api :8443（FastAPI），per-node 强随机密钥（写 DB api_secret），端点 `/peers/*`(遗留兼容) + `/singbox/*` + `/node/snapshot`。
7. **分级限速**（ms-singbox-bandwidth）：tc/ifb/nft 按 routing_mark 整形，free/paid 速率来自 `/etc/mirrorspeed/bandwidth.env`。
8. **对账 agent**（12）：ms-usersync.timer（每 10min 拉 `/api/node/users`→维护用户 + 按 tier 重建限速打标，仅变化时 reload）。
9. **上报通道**：`/node/snapshot`（已在 vpn-api 内）+ 注册节点到 DB（api_url/secret/reality 参数/lifecycle_state）。**精简**：节点不再直写 Supabase，统一由 Oracle 采集器拉（见 §4）。
10. **证书**：standalone LE 签发/续期管理域名证书（处理 443 与 sing-box 冲突——续期窗口临时让出 443，见 [[证书续期坑记忆]]）。

**幂等 & 安全**：每模块可重入；existing 模式跳过「生成 reality 密钥」「重置用户」等破坏性步骤；所有改动前备份。

---

## 3. Layer 2（在线精确到用户名/tier）如何进脚本

- 需要 sing-box `experimental.v2ray_api`（StatsService，按 inbound-user 累计 up/down 字节）。
- 节点 `/node/snapshot` 增加：读 v2ray stats → 每用户字节增量 → 近 N 分钟有增量=在线；按名字前缀/控制面 tier 映射 → 在线 free/paid 拆分。
- Oracle 采集器聚合，admin 面板展示。
- **一次性**代价：开 v2ray_api 需改 config + 重启 sing-box 一次（随统一脚本或单独一轮）。
- 备选：若 clash_api `/connections` 的 metadata 带 `user` 字段（1.14.x 待实测），可免 v2ray 直接用——**本轮会先实测确认**。

---

## 4. 开放决策（请审阅时拍板）

1. **`11-sync-servers` 去留**：它每 2min 节点直写 `vpn_servers.status`（公开列表 `/api/servers` 要用）。Oracle 采集器已有全部指标。
   - **建议**：节点停止直写 Supabase；由 **Oracle 采集器**把 status/负载**反向写回** Supabase（或 portal 读 Oracle）。彻底去掉节点→Supabase 直连，省额度 + 收口。→ 退役 11。
2. **上行限速**：当前只限下行（用户感知速度）。是否也限上行（eth0 egress 按 mark）？**建议**：暂不，下行足够区分体验。
3. **:8443 收口**（#1-C）：锁成仅 Oracle 可达需要先做 #1-B（Vercel→Oracle 中转，否则断 Vercel 直连）。脚本里留**开关**，默认关，B 做完再开。
4. **hy2 跳变段统一**：标准段定为 `50000-60000`。**✅ 已全量统一(2026-12-15)**：us02 从 `30000-49999` 对齐——改 `/etc/sing-box/nftables.nft` 的 redirect 段 + 改 DB `hy2_hop_min/max`，8 台全 `50000-60000`。(08 的 AWG 时间派生跳变已判遗留弃用。)
   - **坑(待在 setup-node.sh 修)**:`ms-singbox-nft.service` 的 `nft -f /etc/sing-box/nftables.nft` **不 flush**,单独 `systemctl restart ms-singbox-nft` 会**重复添加** redirect 规则。平时靠 nftables.service 的 `flush ruleset` 兜底才不重复;但单独重启本 unit 会累加。**修法**:nftables.nft 开头加 `table inet ms_singbox {}` + `delete table inet ms_singbox`(预建空表再删,保证 delete 不报错)使 `nft -f` 幂等。
5. **AWG 彻底移除(含端口跳变残骸)**：存量节点上的 awg0 / 09-ratelimit / **AWG 端口跳变 DNAT** 残骸是否在 existing 模式里**主动清理**？实测 DE02 仍挂着老的 `udp dport 37459/45543/... redirect to :51820`(08/awg-port-rotate 的死规则)。**建议**:清理(停 awg、删 tc、删这些 DNAT、留 nft 基础 + hy2 的 50000-60000 redirect)，避免混淆。
6. **客户端 AWG 死代码退役**：`client/lib/services/port_hopping.dart`(AWG HMAC 时间派生端口,配 `awg-port-rotate.sh`+`/etc/wireguard/.port-secret`)在纯 sing-box 下已不用；hy2 跳变走 `singbox_premium.dart` 的 `server_ports`。**建议**:随 AWG 一起删(确认无引用后)。

---

## 5. 下一步

审阅通过本方案后：
1. 写 `setup-node.sh`（含上述模块，fresh/existing 两模式，充分幂等 + 备份）。
2. 在一台**全新** VPS 上跑 fresh 全流程验证；再在一台存量节点跑 existing 验证不破坏。
3. 淘汰清单里的遗留脚本（移到 `vpn/legacy/` 或删除）。
