-- security-270: close a gap found during a full dead-code audit — several
-- superseded admin RPCs still had live anon/authenticated execute grants
-- that were never revoked when they were replaced:
--
--   admin_list_vehicle_service_logs (unsuffixed v1) -> superseded by
--     admin_list_vehicle_service_logs_v3 (security-140), which was itself
--     superseded by _v4_deprecated (security-224) and _v5_deprecated
--     (security-226) — but every rename-and-replace along the way revoked
--     the PREVIOUS name except these four, which kept running on
--     Postgres's default/inherited grant.
--   is_admin() -> zero callers anywhere: no client RPC call, no internal
--     `select public.is_admin()` from another function, no RLS policy
--     references it. Fully superseded by the _check_admin(phone, password)
--     pattern every admin RPC in this app actually uses.
--
-- Verified live before writing this migration (has_function_privilege):
-- all five were still callable by anon and authenticated. Checked the
-- vehicle-service-logs family's actual bodies: all route through the same
-- rate-limited _check_admin() gate as the current function, so this was
-- never an auth bypass — just redundant dead surface area with no reason
-- to stay reachable. Not dropping the functions themselves (matches this
-- project's own established _deprecated_vN convention: keep the
-- definition, close the grant), in case anything still references them
-- that a full-repo audit missed.
-- آمن لإعادة التشغيل — safe to re-run.

-- Must also revoke from PUBLIC explicitly — every new Postgres function
-- grants EXECUTE to PUBLIC by default, and anon/authenticated inherit
-- through it, so revoking from just the two named roles is a no-op while
-- that default grant is still in place (confirmed live: the first version
-- of this migration revoked anon/authenticated alone and
-- has_function_privilege still returned true for both afterward).
revoke all on function public.admin_list_vehicle_service_logs(text, text, text, text, int) from public, anon, authenticated;
revoke all on function public.admin_list_vehicle_service_logs_v3(text, text, text, text, int) from public, anon, authenticated;
revoke all on function public.admin_list_vehicle_service_logs_v4_deprecated(text, text, text, text, int) from public, anon, authenticated;
revoke all on function public.admin_list_vehicle_service_logs_v5_deprecated(text, text, text, text, text, int) from public, anon, authenticated;
revoke all on function public.is_admin() from public, anon, authenticated;
