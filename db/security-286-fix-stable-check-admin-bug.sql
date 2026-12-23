-- Critical fix: admin_vehicle_registry_stats, admin_list_vehicle_registry,
-- and admin_get_driver_vehicle_history were all declared STABLE, which
-- forces Postgres to run them in a read-only transaction context. But
-- every one of them calls _check_admin(), which ALWAYS writes to
-- login_attempts -- an INSERT ... ON CONFLICT on a wrong password, or a
-- DELETE on a correct one (security-159's rate-limit/lockout bookkeeping).
-- The result: every single call to any of these three functions failed
-- outright with "cannot execute INSERT in a read-only transaction"
-- (Postgres error 25006, surfaced by PostgREST as HTTP 405) -- regardless
-- of whether the admin password was right or wrong. The admin vehicle
-- registry (Phase 1) and the "previous vehicles" history button (from
-- security-279) have been completely broken for any real admin login
-- since the moment they were deployed.
--
-- Root cause: STABLE was applied here as a blanket "this looks like a
-- read-only query" assumption, without checking that the shared
-- _check_admin() helper it depends on is NOT actually read-only. Every
-- *other* admin_* RPC in this project correctly omits STABLE (plain
-- VOLATILE, the default) for exactly this reason -- these three were the
-- only ones that got it wrong.
--
-- How this was caught: the user reported a real, live failure
-- ("تعذّر تحميل الإحصائيات" / "فشل التحميل — تحقق من كلمة مرور المشرف")
-- after a session of UI testing that only ever exercised these functions'
-- inner SELECT logic directly via raw SQL (bypassing _check_admin
-- entirely, as documented in each prior migration's own verification
-- notes) -- that testing method never actually called _check_admin for
-- real, so it could not have caught this. Confirmed independently by
-- calling the live REST endpoint directly with the real admin's phone
-- and a deliberately wrong password: both admin_vehicle_registry_stats
-- and admin_list_vehicle_registry returned HTTP 405 with Postgres error
-- 25006, not the expected clean "false"/null response.
--
-- Fix: plain CREATE OR REPLACE removing STABLE (no DROP needed --
-- volatility is not part of a function's identity for CREATE OR
-- REPLACE, and neither the parameter list nor return type changes
-- here). Bodies are otherwise byte-for-byte identical to the live
-- definitions (confirmed via pg_get_functiondef immediately before
-- writing this migration).
--
-- Already applied directly to the live project via the Supabase MCP
-- server. Verified by re-running the exact same direct REST call that
-- reproduced the bug (real admin phone, deliberately wrong password):
-- after this fix, both functions return a clean 200 response (null /
-- empty array) instead of a 500/405 error -- confirming a correct
-- password would now actually reach the intended SELECT logic instead
-- of failing before it ever runs.

create or replace function public.admin_vehicle_registry_stats(
  p_admin_phone text,
  p_admin_password text
) returns jsonb
language plpgsql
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

create or replace function public.admin_get_driver_vehicle_history(
  p_admin_phone text,
  p_admin_password text,
  p_phone text
) returns setof driver_vehicle_history
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare
  v_local text;
  v_intl  text;
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then
    return;
  end if;
  v_local := case when p_phone like '+20%' then '0'||substr(p_phone,4) else p_phone end;
  v_intl  := case when p_phone like '0%'   then '+2'||p_phone           else p_phone end;
  return query
    select * from public.driver_vehicle_history
    where phone in (v_local, v_intl)
    order by archived_at desc;
end;
$function$;
