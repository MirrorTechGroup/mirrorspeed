-- 新架构阶段一：节点生命周期状态（见 docs/architecture-control-data-plane.md §4）
-- lifecycle_state 表达【运营意图】（全局）：
--   enrolling → active → draining → retired
--   - active            ：正常对用户可见
--   - draining/retired  ：对【所有】用户隐藏（/api/mobile/configs 不再下发）
-- 注意：它【不是】"某地区用不了"的开关——按地区封锁(如 GFW)走分区健康
--       (node_health_state)，只对该地区隐藏，见 configs 的分区可达性过滤。

alter table public.vpn_servers
  add column if not exists lifecycle_state text not null default 'active';

do $$
begin
  if not exists (
    select 1 from pg_constraint where conname = 'vpn_servers_lifecycle_state_chk'
  ) then
    alter table public.vpn_servers
      add constraint vpn_servers_lifecycle_state_chk
      check (lifecycle_state in ('enrolling','active','draining','retired'));
  end if;
end $$;

-- 回填：已停用(is_active=false)的历史节点标记为 retired；其余保持 active。
update public.vpn_servers set lifecycle_state = 'retired'
  where is_active = false and lifecycle_state = 'active';

comment on column public.vpn_servers.lifecycle_state is
  '运营生命周期(全局)：enrolling/active/draining/retired；draining/retired 对所有用户隐藏。地区级封锁走 node_health_state，不改此列。';
