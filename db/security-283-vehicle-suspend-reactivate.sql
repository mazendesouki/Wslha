-- Phase 4 of the vehicle-ownership spec's admin dashboard section:
-- suspend/reactivate a vehicle. Scoped per explicit direction to the
-- admin-side toggle only -- NOT wired into the live ride/order dispatch
-- pipeline (security-211's unified dispatch engine), which is a
-- separate, higher-risk change saved for if/when it's specifically
-- asked for.
--
-- Deliberately NOT a new driver_applications.status value ('suspended'
-- alongside 'approved'/'pending'/'rejected'): that status is read in
-- dozens of places across this project as "is this driver an approved,
-- registered driver" (dispatch eligibility counts, the vehicle-change-
-- request trigger's "must already be an approved driver" check, the
-- vehicle-history archiving trigger's "old.status = 'approved'"
-- condition from security-279, etc.) -- changing it out from under an
-- actively-approved driver would make every one of those checks
-- silently stop seeing them as approved, well beyond what "suspend
-- this vehicle" should mean. Suspension is orthogonal to approval
-- status: two new nullable columns (suspended_at, suspension_reason)
-- on driver_applications, set only while status stays 'approved'.
--
-- Already applied directly to the live project via the Supabase MCP
-- server. Verified inside a rolled-back transaction: suspending an
-- approved driver sets both columns and leaves status untouched;
-- reactivating clears both; attempting to suspend a non-approved
-- phone, or one already suspended, is correctly rejected; and
-- admin_vehicle_registry_stats/admin_list_vehicle_registry (re-created
-- further down) correctly reclassify a suspended row out of "active"
-- and into "suspended" without double-counting it in the total.

alter table public.driver_applications
  add column if not exists suspended_at timestamptz,
  add column if not exists suspension_reason text;

create or replace function public.admin_suspend_driver_vehicle(
  p_admin_phone text,
  p_admin_password text,
  p_phone text,
  p_reason text
) returns boolean
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare
  v_rows int;
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return false; end if;
  if p_reason is null or trim(p_reason) = '' then
    raise exception 'سبب الإيقاف مطلوب' using errcode = '23514';
  end if;

  update public.driver_applications
     set suspended_at = now(), suspension_reason = trim(p_reason)
   where phone = p_phone and status = 'approved' and suspended_at is null;
  get diagnostics v_rows = row_count;

  if v_rows = 0 then
    raise exception 'مفيش سيارة نشطة بهذا الرقم، أو إنها موقوفة بالفعل' using errcode = '23514';
  end if;
  return true;
end;
$function$;

create or replace function public.admin_reactivate_driver_vehicle(
  p_admin_phone text,
  p_admin_password text,
  p_phone text
) returns boolean
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare
  v_rows int;
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return false; end if;

  update public.driver_applications
     set suspended_at = null, suspension_reason = null
   where phone = p_phone and status = 'approved' and suspended_at is not null;
  get diagnostics v_rows = row_count;

  if v_rows = 0 then
    raise exception 'مفيش سيارة موقوفة بهذا الرقم' using errcode = '23514';
  end if;
  return true;
end;
$function$;

revoke all on function public.admin_suspend_driver_vehicle(text, text, text, text) from public;
grant execute on function public.admin_suspend_driver_vehicle(text, text, text, text) to anon, authenticated;
revoke all on function public.admin_reactivate_driver_vehicle(text, text, text) from public;
grant execute on function public.admin_reactivate_driver_vehicle(text, text, text) to anon, authenticated;

-- Re-point the registry's stats + list RPCs at the real suspension
-- state instead of the security-280 placeholder (suspended hardcoded
-- to 0) / implicit "approved = active" status label.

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
  v_active int; v_previous int; v_pending int; v_rejected int; v_suspended int;
  v_expired int; v_expiring_soon int;
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then
    return null;
  end if;

  select count(*) into v_active from public.driver_applications where status = 'approved' and suspended_at is null;
  select count(*) into v_suspended from public.driver_applications where status = 'approved' and suspended_at is not null;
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
  where status = 'approved' and suspended_at is null and (
    vehicle_reg_expiry < current_date or insurance_expiry < current_date or inspection_expiry < current_date
  );
  select count(*) into v_expiring_soon from public.driver_applications
  where status = 'approved' and suspended_at is null and (
    (vehicle_reg_expiry between current_date and current_date + 30)
    or (insurance_expiry between current_date and current_date + 30)
    or (inspection_expiry between current_date and current_date + 30)
  );

  return jsonb_build_object(
    'total', v_active + v_suspended + v_previous + v_pending + v_rejected,
    'active', v_active,
    'previous', v_previous,
    'pending', v_pending,
    'rejected', v_rejected,
    'suspended', v_suspended,
    'expired_docs', v_expired,
    'expiring_soon_docs', v_expiring_soon
  );
end;
$function$;

drop function if exists public.admin_list_vehicle_registry(text, text, text, text);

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
  record_date         timestamptz,
  vehicle_reg_photo_url text,
  plate_photo_url       text,
  handwritten_photo_url text,
  insurance_photo_url   text,
  inspection_photo_url  text,
  vehicle_front_url     text,
  vehicle_back_url      text,
  vehicle_right_url     text,
  vehicle_left_url      text,
  driver_note           text,
  rejection_reason      text,
  reviewed_by           text,
  reviewed_at           timestamptz,
  suspended_at          timestamptz,
  suspension_reason     text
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
      select
             case when a.suspended_at is not null then 'suspended' else 'active' end as source,
             case when a.suspended_at is not null then 'suspended' else 'active' end as status,
             a.phone as driver_phone, a.full_name as driver_name,
             a.vehicle_model, a.vehicle_category, a.vehicle_year, a.vehicle_color, a.vehicle_reg_number,
             a.vehicle_reg_expiry, a.insurance_expiry, a.inspection_expiry, a.updated_at as record_date,
             a.vehicle_reg_photo_url, a.plate_photo_url, a.handwritten_photo_url,
             a.insurance_photo_url, a.inspection_photo_url,
             a.vehicle_front_url, a.vehicle_back_url, a.vehicle_right_url, a.vehicle_left_url,
             null::text as driver_note, a.rejection_reason, null::text as reviewed_by, null::timestamptz as reviewed_at,
             a.suspended_at, a.suspension_reason
      from public.driver_applications a
      where a.status = 'approved'

      union all
      select 'pending_new', 'pending',
             a.phone, a.full_name,
             a.vehicle_model, a.vehicle_category, a.vehicle_year, a.vehicle_color, a.vehicle_reg_number,
             a.vehicle_reg_expiry, a.insurance_expiry, a.inspection_expiry, a.created_at,
             a.vehicle_reg_photo_url, a.plate_photo_url, a.handwritten_photo_url,
             a.insurance_photo_url, a.inspection_photo_url,
             a.vehicle_front_url, a.vehicle_back_url, a.vehicle_right_url, a.vehicle_left_url,
             null, a.rejection_reason, null, null, null, null
      from public.driver_applications a
      where a.status = 'pending'

      union all
      select 'rejected_new', 'rejected',
             a.phone, a.full_name,
             a.vehicle_model, a.vehicle_category, a.vehicle_year, a.vehicle_color, a.vehicle_reg_number,
             a.vehicle_reg_expiry, a.insurance_expiry, a.inspection_expiry, a.updated_at,
             a.vehicle_reg_photo_url, a.plate_photo_url, a.handwritten_photo_url,
             a.insurance_photo_url, a.inspection_photo_url,
             a.vehicle_front_url, a.vehicle_back_url, a.vehicle_right_url, a.vehicle_left_url,
             null, a.rejection_reason, null, null, null, null
      from public.driver_applications a
      where a.status = 'rejected'

      union all
      select 'pending_replacement', 'pending',
             r.phone, d.full_name,
             r.vehicle_model, r.vehicle_category, r.vehicle_year, r.vehicle_color, r.vehicle_reg_number,
             r.vehicle_reg_expiry, r.insurance_expiry, r.inspection_expiry, r.created_at,
             r.vehicle_reg_photo_url, r.plate_photo_url, r.handwritten_photo_url,
             r.insurance_photo_url, r.inspection_photo_url,
             r.vehicle_front_url, r.vehicle_back_url, r.vehicle_right_url, r.vehicle_left_url,
             r.driver_note, r.rejection_reason, r.reviewed_by, r.reviewed_at, null, null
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
             r.vehicle_reg_expiry, r.insurance_expiry, r.inspection_expiry, r.reviewed_at,
             r.vehicle_reg_photo_url, r.plate_photo_url, r.handwritten_photo_url,
             r.insurance_photo_url, r.inspection_photo_url,
             r.vehicle_front_url, r.vehicle_back_url, r.vehicle_right_url, r.vehicle_left_url,
             r.driver_note, r.rejection_reason, r.reviewed_by, r.reviewed_at, null, null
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
             h.vehicle_reg_expiry, h.insurance_expiry, h.inspection_expiry, h.archived_at,
             h.vehicle_reg_photo_url, h.plate_photo_url, h.handwritten_photo_url,
             h.insurance_photo_url, h.inspection_photo_url,
             h.vehicle_front_url, h.vehicle_back_url, h.vehicle_right_url, h.vehicle_left_url,
             null, null, null, null, null, null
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
