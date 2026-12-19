# vpn/ — 节点侧脚本

> **唯一安装入口：`setup-node.sh`**（纯 sing-box 收敛安装，一台节点跑一个脚本）。
> 历史多脚本管线（install.sh + 01~12 编号脚本、AWG/wstunnel/nginx 时代）已于 2026-12-19 移除。

## 文件清单

| 文件 | 作用 | 部署在 |
|---|---|---|
| `setup-node.sh` | 节点收敛安装：内核调优、sing-box(hy2+Reality+回落)、vpn-api、限速、对账、防火墙 | 每台 VPS |
| `ratelimit/ms-singbox-bandwidth.{sh,service,timer}` | 唯一限速方案：sing-box routing_mark → nft ct mark → act_ct → flower → ifb0 HTB；限速值读 DB | 每台 VPS |
| `node-usersync.sh` + `ms-usersync.{service,timer}` | 每 10min 从控制机拉用户名单，全量对账写 sing-box config | 每台 VPS |
| `11-sync-servers-setup.sh` | 安装 `sync-servers/` 状态同步 agent（每 60s 探节点回写 DB） | **仅 CMS** |
| `sync-servers/` | ms-sync-servers.py / ms-diagnose.py | CMS |
| `monitor/` | ms-monitor.py（CMS 监控面板/只读快照 API）+ backfill-node.sh | CMS |

## 部署

```bash
# VPS 上（Ubuntu 22.04/24.04，需 sudo）
cd /opt/mirrorspeed && git pull
DOMAIN=<节点域名> bash vpn/setup-node.sh
```

详细流程、回滚、排障：**`docs/node-setup.md`（唯一权威入口）**。

## 注意

- `vpn-api` 源码在仓库**顶层** `vpn-api/`（合并版，含 `/singbox/users/sync` 与 `/node/snapshot`）；
  `vpn/` 目录下旧分叉已删除，别从 git 历史里捞回来用。
- 节点 SSH 收口：端口 22 只对 CMS 源 IP 开放，所有运维一律 `ProxyJump` 经 CMS
  （`mirrorspeedcms@141.147.9.60:42122`，见 AGENTS.md §7）。
