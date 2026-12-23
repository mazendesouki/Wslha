-- Vehicle ownership rule, per explicit product spec:
--   - Every vehicle belongs exclusively to its registered driver.
--   - Vehicle records are permanently associated with the driver's account.
--   - Vehicle ownership/records must never transfer between driver accounts.
--   - On a vehicle replacement: archive the previous vehicle under the
--     same driver, register the replacement under that driver, preserve
--     all previous vehicle documents and history, and require admin
--     approval before activation.
--   - The system maintains complete ownership and vehicle history
--     independently for each driver.
--
-- What was ALREADY true before this migration (verified, not re-built):
--   - "No transfer between drivers": _guard_vehicle_change_request's
--     plate-uniqueness check (security-276) already blocks a reg_number
--     that's in use by any non-rejected driver_applications row OR any
--     pending driver_vehicle_change_requests row, for the insert-time
--     race as well as the steady state -- a plate already tied to driver
--     A can never be accepted into a pending request for driver B.
--   - "Admin approval before activation": admin_review_vehicle_change_
--     request is the only code path that ever writes new vehicle_*
--     values onto a driver_applications row; nothing applies a pending
--     request's data automatically.
--   - "Permanently associated with the driver's account": every vehicle
--     field lives on driver_applications/driver_vehicle_change_requests
--     keyed by phone, with no code path that reassigns a row's phone.
--
-- What was MISSING (the actual gap this migration closes): "archive the
-- previous vehicle" + "preserve all previous vehicle documents and
-- history". admin_review_vehicle_change_request's approval branch does
-- a plain UPDATE of driver_applications' vehicle_* columns -- the
-- driver's previous vehicle (documents included) was simply overwritten
-- and gone, with nothing kept anywhere.
--
-- Fix: a new driver_vehicle_history table + a trigger on
-- driver_applications itself (not just inside the one RPC) that
-- archives the OLD row's complete vehicle_* snapshot whenever its
-- vehicle_reg_number changes while the row is 'approved' -- a plate
-- change is the authoritative signal that this is a genuine vehicle
-- swap (a different physical vehicle always has a different plate),
-- not a minor correction to an existing vehicle's details. Firing from
-- a table-level trigger, rather than only from inside
-- admin_review_vehicle_change_request, means the guarantee holds for
-- ANY future code path that ever updates a driver's vehicle -- not just
-- this one feature -- matching the spec's "the system must maintain
-- complete history", not "this one RPC must".
--
-- Traceability: admin_review_vehicle_change_request sets a
-- transaction-local session variable with the request's id right
-- before its UPDATE; the trigger reads it (gracefully null if unset,
-- e.g. a direct admin edit outside this flow) so each archived vehicle
-- can be traced back to the request that replaced it, without
-- duplicating the archive-insert logic in two places.
--
-- Already applied directly to the live project via the Supabase MCP
-- server. Verified inside a single rolled-back transaction: updating a
-- real approved driver's vehicle_reg_number correctly archived their
-- prior complete vehicle_* snapshot (every field, including
-- vehicle_purchase_date -- confirmed present on driver_applications,
-- unlike what security-277's own comment assumed) into
-- driver_vehicle_history before the overwrite; a second update that
-- left vehicle_reg_number unchanged correctly archived nothing; and
-- simulating admin_review_vehicle_change_request's approval path (with
-- the session variable set) correctly linked the archived row to the
-- request id -- all rolled back afterward, nothing left in any real
-- table.

create table if not exists public.driver_vehicle_history (
  id                      uuid primary key default gen_random_uuid(),
  phone                   text not null,

  vehicle_model           text,
  vehicle_model_id        text,
  vehicle_year            int,
  vehicle_category        text,
  vehicle_color           text,
  vehicle_ownership       text,
  vehicle_condition       text,
  vehicle_purchase_date   date,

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

  replaced_by_request_id  uuid references public.driver_vehicle_change_requests(id),
  archived_at             timestamptz not null default now()
);

create index if not exists driver_vehicle_history_phone_idx
  on public.driver_vehicle_history (phone, archived_at desc);

alter table public.driver_vehicle_history enable row level security;
-- No direct client policies -- read only via the admin RPC below, same
-- convention as driver_applications/driver_vehicle_change_requests.

create or replace function public._archive_driver_vehicle_history()
returns trigger
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
begin
  if old.status = 'approved'
     and old.vehicle_reg_number is not null
     and old.vehicle_reg_number is distinct from new.vehicle_reg_number then
    insert into public.driver_vehicle_history (
      phone, vehicle_model, vehicle_model_id, vehicle_year, vehicle_category, vehicle_color,
      vehicle_ownership, vehicle_condition, vehicle_purchase_date,
      vehicle_reg_number, vehicle_reg_expiry, vehicle_reg_photo_url,
      plate_photo_url, handwritten_photo_url,
      insurance_expiry, insurance_photo_url, inspection_expiry, inspection_photo_url,
      vehicle_front_url, vehicle_back_url, vehicle_right_url, vehicle_left_url,
      replaced_by_request_id
    ) values (
      old.phone, old.vehicle_model, old.vehicle_model_id, old.vehicle_year, old.vehicle_category, old.vehicle_color,
      old.vehicle_ownership, old.vehicle_condition, old.vehicle_purchase_date,
      old.vehicle_reg_number, old.vehicle_reg_expiry, old.vehicle_reg_photo_url,
      old.plate_photo_url, old.handwritten_photo_url,
      old.insurance_expiry, old.insurance_photo_url, old.inspection_expiry, old.inspection_photo_url,
      old.vehicle_front_url, old.vehicle_back_url, old.vehicle_right_url, old.vehicle_left_url,
      nullif(current_setting('wslha.vehicle_change_request_id', true), '')::uuid
    );
  end if;
  return new;
end;
$function$;

drop trigger if exists trg_archive_driver_vehicle_history on public.driver_applications;
create trigger trg_archive_driver_vehicle_history
  before update on public.driver_applications
  for each row execute function public._archive_driver_vehicle_history();

-- admin_review_vehicle_change_request: set the request id in a
-- transaction-local session variable right before the approval UPDATE,
-- so the trigger above can stamp replaced_by_request_id without this
-- function needing its own duplicate archive-insert logic.
create or replace function public.admin_review_vehicle_change_request(
  p_admin_phone text,
  p_admin_password text,
  p_request_id uuid,
  p_status text,
  p_reason text default null
) returns boolean
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare
  v_req public.driver_vehicle_change_requests;
  v_local text;
  v_intl  text;
  v_rows  int;
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return false; end if;
  if p_status not in ('approved', 'rejected') then
    raise exception 'invalid status: %', p_status;
  end if;

  select * into v_req from public.driver_vehicle_change_requests
   where id = p_request_id and status = 'pending'
   for update;
  if v_req.id is null then
    return false;
  end if;

  if p_status = 'approved' then
    v_local := case when v_req.phone like '+20%' then '0'||substr(v_req.phone,4) else v_req.phone end;
    v_intl  := case when v_req.phone like '0%'   then '+2'||v_req.phone           else v_req.phone end;

    perform set_config('wslha.vehicle_change_request_id', p_request_id::text, true);

    update public.driver_applications set
      vehicle_model         = v_req.vehicle_model,
      vehicle_model_id      = v_req.vehicle_model_id,
      vehicle_year          = v_req.vehicle_year,
      vehicle_category      = v_req.vehicle_category,
      vehicle_color         = v_req.vehicle_color,
      vehicle_ownership     = v_req.vehicle_ownership,
      vehicle_condition     = v_req.vehicle_condition,
      vehicle_purchase_date = v_req.new_vehicle_purchase_date,
      vehicle_reg_number    = v_req.vehicle_reg_number,
      vehicle_reg_expiry    = v_req.vehicle_reg_expiry,
      vehicle_reg_photo_url = v_req.vehicle_reg_photo_url,
      plate_photo_url       = v_req.plate_photo_url,
      handwritten_photo_url = v_req.handwritten_photo_url,
      insurance_expiry      = v_req.insurance_expiry,
      insurance_photo_url   = v_req.insurance_photo_url,
      inspection_expiry     = v_req.inspection_expiry,
      inspection_photo_url  = v_req.inspection_photo_url,
      vehicle_front_url     = v_req.vehicle_front_url,
      vehicle_back_url      = v_req.vehicle_back_url,
      vehicle_right_url     = v_req.vehicle_right_url,
      vehicle_left_url      = v_req.vehicle_left_url,
      updated_at            = now()
    where phone in (v_local, v_intl) and status = 'approved';
    get diagnostics v_rows = row_count;

    if v_rows = 0 then
      raise exception 'الراكب/السائق مش معتمد حاليًا — مينفعش يتوافق على تغيير سيارة ليه';
    end if;
  end if;

  update public.driver_vehicle_change_requests set
    status = p_status,
    rejection_reason = case when p_status = 'rejected' then p_reason else null end,
    reviewed_by = p_admin_phone,
    reviewed_at = now()
  where id = p_request_id;

  return true;
end;
$function$;

-- Admin-facing read of a driver's full vehicle history, password-gated
-- like every other admin_* RPC in this project.
create or replace function public.admin_get_driver_vehicle_history(
  p_admin_phone text,
  p_admin_password text,
  p_phone text
) returns setof driver_vehicle_history
language plpgsql
stable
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

revoke all on function public.admin_get_driver_vehicle_history(text, text, text) from public;
grant execute on function public.admin_get_driver_vehicle_history(text, text, text) to anon, authenticated;
