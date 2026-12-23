-- Driver-facing read of their own vehicle history (driver_vehicle_
-- history, security-279), for the Flutter "سياراتي وسجل المركبات"
-- screen's Previous Vehicles section. admin_get_driver_vehicle_history
-- is admin-password-gated and wrong for this -- a driver reading their
-- own rows needs no admin credential, same split already established
-- between get_my_driver_vehicle_change_request (driver-facing, phone
-- only) and admin_list_vehicle_change_requests (admin-gated).
--
-- Already applied directly to the live project via the Supabase MCP
-- server. Verified against the one real approved driver with an entry
-- in driver_vehicle_history (created via the rolled-back tests in
-- security-279's own verification) that this returns the same rows the
-- admin RPC does for that phone, ordered newest-first.

create or replace function public.get_my_driver_vehicle_history(p_phone text)
returns setof driver_vehicle_history
language sql
stable
security definer
set search_path to 'public', 'extensions'
as $function$
  select * from public.driver_vehicle_history
  where phone in (
    case when p_phone like '+20%' then '0'||substr(p_phone,4) else p_phone end,
    case when p_phone like '0%'   then '+2'||p_phone           else p_phone end
  )
  order by archived_at desc;
$function$;

revoke all on function public.get_my_driver_vehicle_history(text) from public;
grant execute on function public.get_my_driver_vehicle_history(text) to anon, authenticated;
