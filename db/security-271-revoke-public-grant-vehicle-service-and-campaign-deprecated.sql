-- security-271: close the "forgot to revoke PUBLIC" gap (same bug security-270
-- fixed for 5 admin_list_vehicle_service_logs overloads) on two more function
-- families.
--
-- Every `create function` grants EXECUTE to PUBLIC by default, and
-- anon/authenticated inherit through PUBLIC implicitly. Each of the migrations
-- below ran `revoke all on function ... from anon, authenticated;` without
-- also revoking from `public`, so the revoke was a silent no-op — confirmed
-- live via has_function_privilege() returning true for anon/authenticated/
-- public on all 12 functions here.
--
-- Family 1 (REAL AUTH BYPASS — no password/role check at all):
--   log_vehicle_service_deprecated_v1..v4, update_vehicle_service_log_deprecated_v1..v3
--   (renamed-off overloads from security-138/140/142/150). These never called
--   _check_admin() or any equivalent — their only "gate" is supplying a
--   p_driver_phone that matches a row in driver_applications. Any caller who
--   knows (or enumerates) a driver's phone number could call these directly
--   via the anon key to insert/modify that driver's vehicle_service_logs rows.
--   Confirmed zero live callers anywhere in src/, flutter_app/ app code.
--
-- Family 2 (dead redundant surface, not a bypass — these DO call
-- _check_admin(), same category as security-270's original 5):
--   admin_create_campaign_deprecated_v1/v2, admin_create_email_campaign_deprecated_v1/v2
--   (from security-139), admin_list_vehicle_service_logs_v2_deprecated (from security-140).

revoke all on function public.log_vehicle_service_deprecated_v1(text, text, text, numeric, numeric, numeric, text, timestamptz) from public, anon, authenticated;
revoke all on function public.log_vehicle_service_deprecated_v2(text, text, text, numeric, numeric, numeric, text, timestamptz, numeric) from public, anon, authenticated;
revoke all on function public.log_vehicle_service_deprecated_v3(text, text, text, numeric, numeric, numeric, text, timestamptz, numeric, numeric, numeric) from public, anon, authenticated;
revoke all on function public.log_vehicle_service_deprecated_v4(text, text, text, numeric, numeric, numeric, text, timestamptz, numeric, numeric, numeric, text[]) from public, anon, authenticated;

revoke all on function public.update_vehicle_service_log_deprecated_v1(text, uuid, text, text, numeric, numeric, numeric, text, timestamptz, numeric) from public, anon, authenticated;
revoke all on function public.update_vehicle_service_log_deprecated_v2(text, uuid, text, text, numeric, numeric, numeric, text, timestamptz, numeric, numeric, numeric) from public, anon, authenticated;
revoke all on function public.update_vehicle_service_log_deprecated_v3(text, uuid, text, text, numeric, numeric, numeric, text, timestamptz, numeric, numeric, numeric, text[]) from public, anon, authenticated;

revoke all on function public.admin_create_campaign_deprecated_v1(text, text, text, text, text, text, timestamptz) from public, anon, authenticated;
revoke all on function public.admin_create_campaign_deprecated_v2(text, text, text, text, text, text, timestamptz, boolean) from public, anon, authenticated;
revoke all on function public.admin_create_email_campaign_deprecated_v1(text, text, text, text, text, timestamptz) from public, anon, authenticated;
revoke all on function public.admin_create_email_campaign_deprecated_v2(text, text, text, text, text, timestamptz, text) from public, anon, authenticated;
revoke all on function public.admin_list_vehicle_service_logs_v2_deprecated(text, text, text, text, integer) from public, anon, authenticated;
