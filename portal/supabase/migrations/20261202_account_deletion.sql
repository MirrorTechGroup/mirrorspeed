-- Migration 20261202: 支持「App 内删除账号」(Apple Guideline 5.1.1(v))
--
-- 删除账号走 auth.admin.deleteUser(uid) → auth.users 行被删 → profiles ON DELETE CASCADE
-- → subscriptions / vpn_devices / vpn_device_peers 一并级联清掉。
--
-- 但两张表挡住了这条路，且各有原因不能简单级联删：
--   • payments.user_id  NOT NULL + 无 ON DELETE 动作(= NO ACTION) → 有付款记录的用户
--     根本删不掉(外键报错)。而隐私政策承诺「付款记录按财务法规保留 7 年」，不能跟着删。
--   • audit_log.user_id 同样无 ON DELETE 动作 → 有审计记录的用户删不掉。
--
-- 解法：两张表都改成 ON DELETE SET NULL —— 账号硬删除，财务/审计记录留库但**脱敏**
-- (不再关联到任何自然人)，既满足苹果的「真删除」，也满足留存义务与 GDPR 的最小化原则。

-- ── payments：user_id 允许为空 + SET NULL ──────────────────────────────
alter table public.payments alter column user_id drop not null;

alter table public.payments
  drop constraint if exists payments_user_id_fkey;
alter table public.payments
  add  constraint payments_user_id_fkey
       foreign key (user_id) references public.profiles(id) on delete set null;

comment on column public.payments.user_id is
  '账号删除后置 NULL：付款记录按财务法规保留 7 年，但脱敏不再关联自然人';

-- ── audit_log：SET NULL(该列本就可空) ─────────────────────────────────
alter table public.audit_log
  drop constraint if exists audit_log_user_id_fkey;
alter table public.audit_log
  add  constraint audit_log_user_id_fkey
       foreign key (user_id) references public.profiles(id) on delete set null;

comment on column public.audit_log.user_id is
  '账号删除后置 NULL：保留审计事实，脱敏不再关联自然人';
