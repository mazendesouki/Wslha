-- Phase 2 of the admin Vehicle Management dashboard: a "Vehicle
-- Details" drill-down for each row in the registry built in
-- security-280 -- complete vehicle info, driver info, photos/
-- documents, and (for a replacement request) the review outcome.
--
-- Rather than a second RPC round-trip per row, admin_list_vehicle_
-- registry's own return columns are extended with every document URL
-- and the note/rejection-reason fields, all already available on the
-- three source tables (confirmed via information_schema -- driver_
-- applications, driver_vehicle_change_requests and driver_vehicle_
-- history all share the same document-column names:
-- vehicle_reg_photo_url, plate_photo_url, handwritten_photo_url,
-- insurance_photo_url, inspection_photo_url, vehicle_front/back/right/
-- left_url). driver_vehicle_history has no reviewed_by/reviewed_at
-- (it's an archive of a vehicle that WAS approved, not a request under
-- review) and driver_applications has no reviewed_by column at all --
-- both come back null there, same as any other inapplicable optional
-- field elsewhere in this project's admin views.
--
-- Postgres won't let CREATE OR REPLACE change a function's return
-- type, so the prior (security-280) signature is dropped first -- same
-- precaution as every other return-type change in this feature's own
-- migration history.
--
-- Already applied directly to the live project via the Supabase MCP
-- server. Verified the extended SELECT runs and returns the expected
-- document columns against live data (bypassing the admin-password
-- gate for a read-only check, same verification method already used
-- for this RPC's union logic in security-280).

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
  reviewed_at           timestamptz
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
             a.vehicle_reg_expiry, a.insurance_expiry, a.inspection_expiry, a.updated_at as record_date,
             a.vehicle_reg_photo_url, a.plate_photo_url, a.handwritten_photo_url,
             a.insurance_photo_url, a.inspection_photo_url,
             a.vehicle_front_url, a.vehicle_back_url, a.vehicle_right_url, a.vehicle_left_url,
             null::text as driver_note, a.rejection_reason, null::text as reviewed_by, null::timestamptz as reviewed_at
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
             null, a.rejection_reason, null, null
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
             null, a.rejection_reason, null, null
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
             r.driver_note, r.rejection_reason, r.reviewed_by, r.reviewed_at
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
             r.driver_note, r.rejection_reason, r.reviewed_by, r.reviewed_at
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
             null, null, null, null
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
