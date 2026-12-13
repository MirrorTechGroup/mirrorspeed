-- 节点健康监控（境内验证机每 30min 对优质节点测速 → 上报后台）。
-- 见 airportscanner/premium_monitor.py + /api/monitor/{targets,report}。

-- 时序：每次每节点每协议一行测速结果。
create table if not exists public.node_health_checks (
  id         bigint generated always as identity primary key,
  server_id  uuid not null references public.vpn_servers(id) on delete cascade,
  region     text not null default 'cn',   -- 验证机地域标签（哪条线路测的）
  protocol   text not null,                -- 'reality' | 'hy2'
  alive      boolean not null,
  latency_ms numeric,                      -- 平均延迟（毫秒）
  loss_pct   numeric,                      -- 丢包率 %
  down_mbps  numeric,                      -- 下行带宽 Mbps
  up_mbps    numeric,                      -- 上行带宽 Mbps
  exit_ip    text,                         -- 实际出口 IP（核对是否真走该节点）
  checked_at timestamptz not null default now()
);
create index if not exists idx_nhc_server_time on public.node_health_checks (server_id, checked_at desc);
create index if not exists idx_nhc_time        on public.node_health_checks (checked_at desc);

-- 每（节点 × 地域）的连续失败状态，用于"连续 N 次不通才告警 + 节流"。
create table if not exists public.node_health_state (
  server_id        uuid not null references public.vpn_servers(id) on delete cascade,
  region           text not null default 'cn',
  consecutive_fail integer not null default 0,   -- 连续多少轮该节点所有协议都不通
  last_ok_at       timestamptz,
  last_fail_at     timestamptz,
  last_alert_at    timestamptz,                  -- 上次发告警邮件时间（节流用）
  updated_at       timestamptz not null default now(),
  primary key (server_id, region)
);

comment on table public.node_health_checks is '境内验证机对优质节点的测速时序结果';
comment on table public.node_health_state  is '每节点×地域的连续失败状态与告警节流';
