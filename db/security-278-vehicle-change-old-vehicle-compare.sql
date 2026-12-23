-- Show the driver's OLD/current vehicle (category, model, year, plate
-- number, color) alongside the NEW one in the admin review card for a
-- car-replacement request, per explicit request -- the admin review
-- previously showed only the proposed new vehicle's fields, with
-- nothing to compare it against.
--
-- admin_list_vehicle_change_requests previously `returns setof
-- driver_vehicle_change_requests` (a plain passthrough of the request
-- row). To add the five joined old-vehicle columns it has to become
-- `returns table (...)` instead -- Postgres refuses to change a
-- function's return type via CREATE OR REPLACE, so the old signature
-- is explicitly dropped first (same precaution as security-277's own
-- migration, just for a return-type change instead of an added
-- parameter).
--
-- The old vehicle comes from a LEFT JOIN LATERAL against
-- driver_applications, matched on phone (both local/international
-- forms, same normalization used by the request table's own insert
-- trigger) and status = 'approved', picking the most recent if more
-- than one ever existed. LEFT (not inner) so a request still renders
-- even in the edge case where the driver's approved row can't be
-- found for some reason -- the old-vehicle columns just come back null
-- and the UI falls back to an em dash, same as every other optional
-- field already does.
--
-- Already applied directly to the live project via the Supabase MCP
-- server. Verified against the one real request in the table
-- (approved, phone 01010785167): the joined old_vehicle_* columns
-- matched that driver's actual driver_applications row exactly.

drop function if exists public.admin_list_vehicle_change_requests(text, text, text);

create or replace function public.admin_list_vehicle_change_requests(
  p_admin_phone text,
  p_admin_password text,
  p_status text default 'pending'
) returns table (
  id                      uuid,
  phone                   text,
  status                  text,
  vehicle_model           text,
  vehicle_model_id        text,
  vehicle_year            int,
  vehicle_category        text,
  vehicle_color           text,
  vehicle_ownership       text,
  vehicle_condition       text,
  vehicle_reg_number      text,
  vehicle_reg_expiry      date,
  vehicle_reg_photo_url   text,
  plate_photo_url         text,
  handwritten_photo_url   text,
  insurance_expiry        date,
  insurance_photo_url     text,
  inspection_expiry       date,
  inspection_photo_url    text,
  vehicle_front_url       text,
  vehicle_back_url        text,
  vehicle_right_url       text,
  vehicle_left_url        text,
  driver_note             text,
  rejection_reason        text,
  reviewed_by             text,
  reviewed_at             timestamptz,
  created_at              timestamptz,
  old_vehicle_purchase_date date,
  new_vehicle_purchase_date date,
  old_vehicle_category    text,
  old_vehicle_model       text,
  old_vehicle_year        int,
  old_vehicle_reg_number  text,
  old_vehicle_color       text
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
    select
      r.id, r.phone, r.status,
      r.vehicle_model, r.vehicle_model_id, r.vehicle_year, r.vehicle_category, r.vehicle_color,
      r.vehicle_ownership, r.vehicle_condition,
      r.vehicle_reg_number, r.vehicle_reg_expiry, r.vehicle_reg_photo_url,
      r.plate_photo_url, r.handwritten_photo_url,
      r.insurance_expiry, r.insurance_photo_url, r.inspection_expiry, r.inspection_photo_url,
      r.vehicle_front_url, r.vehicle_back_url, r.vehicle_right_url, r.vehicle_left_url,
      r.driver_note, r.rejection_reason, r.reviewed_by, r.reviewed_at, r.created_at,
      r.old_vehicle_purchase_date, r.new_vehicle_purchase_date,
      a.vehicle_category, a.vehicle_model, a.vehicle_year, a.vehicle_reg_number, a.vehicle_color
    from public.driver_vehicle_change_requests r
    left join lateral (
      select da.vehicle_category, da.vehicle_model, da.vehicle_year, da.vehicle_reg_number, da.vehicle_color
      from public.driver_applications da
      where da.status = 'approved'
        and da.phone in (
          case when r.phone like '+20%' then '0'||substr(r.phone,4) else r.phone end,
          case when r.phone like '0%'   then '+2'||r.phone           else r.phone end
        )
      order by da.created_at desc
      limit 1
    ) a on true
    where p_status is null or p_status = 'all' or r.status = p_status
    order by r.created_at desc;
end;
$function$;

revoke all on function public.admin_list_vehicle_change_requests(text, text, text) from public;
grant execute on function public.admin_list_vehicle_change_requests(text, text, text) to anon, authenticated;
