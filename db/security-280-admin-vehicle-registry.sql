-- Admin Vehicle Management dashboard -- Phase 1 of the vehicle-ownership
-- spec's section 3 ("ADMIN DASHBOARD – VEHICLE MANAGEMENT"): overview
-- stats + a searchable/filterable registry across every vehicle record
-- in the system, built entirely on the existing tables
-- (driver_applications, driver_vehicle_change_requests,
-- driver_vehicle_history) -- per explicit direction, NOT the spec's own
-- driver_vehicles/vehicle_documents/vehicle_history schema, which would
-- duplicate what these three tables already do.
--
-- Status mapping used throughout (driver_applications.status doubles as
-- both "is this driver approved" and "is their one current vehicle
-- active" -- there's exactly one vehicle per approved driver, enforced
-- by get_my_driver_application()'s existing latest-row convention):
--   active    = driver_applications.status = 'approved'      (their current vehicle)
--   pending   = driver_applications.status = 'pending'        (new driver, first vehicle)
--             | driver_vehicle_change_requests.status = 'pending' (replacement awaiting review)
--   rejected  = driver_applications.status = 'rejected'
--             | driver_vehicle_change_requests.status = 'rejected'
--   previous  = every row in driver_vehicle_history (archived by security-279's trigger)
--   suspended = NOT IMPLEMENTED. No suspension concept exists anywhere in
--     this schema today (checked: no is_suspended/suspended column on
--     driver_applications or any related table) -- introducing one is a
--     real product decision (does suspending a vehicle also block the
--     driver from receiving rides, or just the vehicle record?) that
--     wasn't asked for independently of this spec, so the stats RPC
--     below returns 0 for it and the UI labels it "لم يتم تفعيلها بعد"
--     rather than silently implying the feature exists.
--
-- Already applied directly to the live project via the Supabase MCP
-- server. Verified against the live data (1 approved driver, 0 pending/
-- rejected, 0 history rows at the time) that every count and registry
-- row matched a manual query of the underlying tables.

create or replace function public.admin_vehicle_registry_stats(
  p_admin_phone text,
  p_admin_password text
) returns jsonb
language plpgsql
stable
security definer
set search_path to 'public', 'extensions'
as $function$
declare
  v_active int; v_previous int; v_pending int; v_rejected int;
  v_expired int; v_expiring_soon int;
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then
    return null;
  end if;

  select count(*) into v_active from public.driver_applications where status = 'approved';
  select count(*) into v_previous from public.driver_vehicle_history;
  select
    (select count(*) from public.driver_applications where status = 'pending')
    + (select count(*) from public.driver_vehicle_change_requests where status = 'pending')
  into v_pending;
  select
    (select count(*) from public.driver_applications where status = 'rejected')
    + (select count(*) from public.driver_vehicle_change_requests where status = 'rejected')
  into v_rejected;

  select count(*) into v_expired from public.driver_applications
  where status = 'approved' and (
    vehicle_reg_expiry < current_date or insurance_expiry < current_date or inspection_expiry < current_date
  );
  select count(*) into v_expiring_soon from public.driver_applications
  where status = 'approved' and (
    (vehicle_reg_expiry between current_date and current_date + 30)
    or (insurance_expiry between current_date and current_date + 30)
    or (inspection_expiry between current_date and current_date + 30)
  );

  return jsonb_build_object(
    'total', v_active + v_previous + v_pending + v_rejected,
    'active', v_active,
    'previous', v_previous,
    'pending', v_pending,
    'rejected', v_rejected,
    'suspended', 0,
    'expired_docs', v_expired,
    'expiring_soon_docs', v_expiring_soon
  );
end;
$function$;

revoke all on function public.admin_vehicle_registry_stats(text, text) from public;
grant execute on function public.admin_vehicle_registry_stats(text, text) to anon, authenticated;

-- Searchable/filterable registry across every vehicle record. p_status
-- filters by the normalized status ('active'|'previous'|'pending'|
-- 'rejected'|null for all); p_search matches plate number, vehicle
-- model, driver name, or driver phone (all ILIKE, so partial matches
-- work from any of those fields).
create or replace function public.admin_list_vehicle_registry(
  p_admin_phone text,
  p_admin_password text,
  p_status text default null,
  p_search text default null
) returns table (
  source              text,
  status              text,
  driver_phone        text,
  driver_name         text,
  vehicle_model       text,
  vehicle_category    text,
  vehicle_year        int,
  vehicle_color       text,
  vehicle_reg_number  text,
  vehicle_reg_expiry  date,
  insurance_expiry    date,
  inspection_expiry   date,
  record_date         timestamptz
)
language plpgsql
stable
security definer
set search_path to 'public', 'extensions'
as $function$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then
    return;
  end if;

  return query
    with all_vehicles as (
      select 'active'::text as source, 'active'::text as status,
             a.phone as driver_phone, a.full_name as driver_name,
             a.vehicle_model, a.vehicle_category, a.vehicle_year, a.vehicle_color, a.vehicle_reg_number,
             a.vehicle_reg_expiry, a.insurance_expiry, a.inspection_expiry, a.updated_at as record_date
      from public.driver_applications a
      where a.status = 'approved'

      union all
      select 'pending_new', 'pending',
             a.phone, a.full_name,
             a.vehicle_model, a.vehicle_category, a.vehicle_year, a.vehicle_color, a.vehicle_reg_number,
             a.vehicle_reg_expiry, a.insurance_expiry, a.inspection_expiry, a.created_at
      from public.driver_applications a
      where a.status = 'pending'

      union all
      select 'rejected_new', 'rejected',
             a.phone, a.full_name,
             a.vehicle_model, a.vehicle_category, a.vehicle_year, a.vehicle_color, a.vehicle_reg_number,
             a.vehicle_reg_expiry, a.insurance_expiry, a.inspection_expiry, a.updated_at
      from public.driver_applications a
      where a.status = 'rejected'

      union all
      select 'pending_replacement', 'pending',
             r.phone, d.full_name,
             r.vehicle_model, r.vehicle_category, r.vehicle_year, r.vehicle_color, r.vehicle_reg_number,
             r.vehicle_reg_expiry, r.insurance_expiry, r.inspection_expiry, r.created_at
      from public.driver_vehicle_change_requests r
      left join lateral (
        select da.full_name from public.driver_applications da
        where da.phone in (
          case when r.phone like '+20%' then '0'||substr(r.phone,4) else r.phone end,
          case when r.phone like '0%'   then '+2'||r.phone           else r.phone end
        )
        order by da.created_at desc limit 1
      ) d on true
      where r.status = 'pending'

      union all
      select 'rejected_replacement', 'rejected',
             r.phone, d.full_name,
             r.vehicle_model, r.vehicle_category, r.vehicle_year, r.vehicle_color, r.vehicle_reg_number,
             r.vehicle_reg_expiry, r.insurance_expiry, r.inspection_expiry, r.reviewed_at
      from public.driver_vehicle_change_requests r
      left join lateral (
        select da.full_name from public.driver_applications da
        where da.phone in (
          case when r.phone like '+20%' then '0'||substr(r.phone,4) else r.phone end,
          case when r.phone like '0%'   then '+2'||r.phone           else r.phone end
        )
        order by da.created_at desc limit 1
      ) d on true
      where r.status = 'rejected'

      union all
      select 'previous', 'previous',
             h.phone, d.full_name,
             h.vehicle_model, h.vehicle_category, h.vehicle_year, h.vehicle_color, h.vehicle_reg_number,
             h.vehicle_reg_expiry, h.insurance_expiry, h.inspection_expiry, h.archived_at
      from public.driver_vehicle_history h
      left join lateral (
        select da.full_name from public.driver_applications da
        where da.phone in (
          case when h.phone like '+20%' then '0'||substr(h.phone,4) else h.phone end,
          case when h.phone like '0%'   then '+2'||h.phone           else h.phone end
        )
        order by da.created_at desc limit 1
      ) d on true
    )
    select * from all_vehicles v
    where (p_status is null or p_status = 'all' or v.status = p_status)
      and (
        p_search is null or p_search = '' or
        v.vehicle_reg_number ilike '%'||p_search||'%' or
        v.vehicle_model ilike '%'||p_search||'%' or
        v.driver_name ilike '%'||p_search||'%' or
        v.driver_phone ilike '%'||p_search||'%'
      )
    order by v.record_date desc;
end;
$function$;

revoke all on function public.admin_list_vehicle_registry(text, text, text, text) from public;
grant execute on function public.admin_list_vehicle_registry(text, text, text, text) to anon, authenticated;
