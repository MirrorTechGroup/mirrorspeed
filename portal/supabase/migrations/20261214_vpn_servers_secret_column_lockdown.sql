-- 20261214_vpn_servers_secret_column_lockdown.sql
--
-- SECURITY FIX (白嫖根因): the public anon key (hardcoded in the public repo)
-- could read vpn_servers.api_secret for every node via PostgREST
--   GET /rest/v1/vpn_servers?select=name,api_secret
-- i.e. every node's management secret was world-readable. Anyone could then call
-- a node's authed write endpoints (/singbox/user/ensure, /peers/ensure) and inject
-- freeloader users. Confirmed 2026-12-14 by reading 3 nodes' secrets with the anon key.
--
-- Root cause: anon/authenticated held table-wide SELECT on vpn_servers (incl. the
-- api_secret / port_secret columns). The client never needs those columns: the public
-- server list (/api/servers) selects only display columns, and every api_secret read is
-- server-side via the service_role (which bypasses these grants).
--
-- Fix: revoke table-wide SELECT from anon+authenticated, then re-grant SELECT on every
-- column EXCEPT api_secret and port_secret. service_role is unaffected (full privileges),
-- so all server-side portal routes keep working. Zero client impact.
--
-- NOTE: Postgres column privileges require revoking the table-level grant first, then
-- granting the explicit allow-list (a table-level SELECT grant implicitly covers all columns).

BEGIN;

REVOKE SELECT ON public.vpn_servers FROM anon, authenticated;

GRANT SELECT (
  id, name, display_name, location, country_code, flag_emoji, endpoint, port,
  public_key, api_url, status, latency_ms, active_peers, max_peers, load_percent,
  cpu_percent, mem_percent, bandwidth_mbps, last_checked_at, sort_order, is_active,
  created_at, awg_jc, awg_jmin, awg_jmax, awg_s1, awg_s2, awg_h1, awg_h2, awg_h3, awg_h4,
  cf_relay_url, sb_enabled, reality_pbk, reality_sid, reality_sni, reality_port,
  hy2_port, hy2_obfs, hy2_hop_min, hy2_hop_max, ws_path, cf_host, awg_enabled,
  lifecycle_state
) ON public.vpn_servers TO anon, authenticated;

-- Note: because anon/authenticated now hold column-level (not table-level) SELECT,
-- any column ADDED to vpn_servers later is NOT auto-exposed to these roles — it must be
-- added to the GRANT list above explicitly. New secret-ish columns are safe by default.

COMMIT;

-- ── Verification (run as anon, e.g. with the public anon key) ──────────────────
--   GET /rest/v1/vpn_servers?select=api_secret   -> 42501 permission denied  (GOOD)
--   GET /rest/v1/vpn_servers?select=name,endpoint -> 200 rows                 (still works)
-- After this lands, rotate all node api_secret values (node .env + vpn_servers row),
-- since the old secrets were public.
