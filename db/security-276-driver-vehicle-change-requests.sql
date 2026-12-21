-- New feature: a driver can submit a replacement vehicle (new car to swap
-- in for their currently-registered one), reviewed by an admin before it
-- takes effect -- mirroring how the original driver_applications approval
-- flow works, and the item-substitution feature's request/review/apply
-- shape (the closest existing precedent in this codebase).
--
-- Deliberately a SEPARATE table from driver_applications, not a new row
-- inserted into it: driver_applications has no status filter in
-- get_my_driver_application() (it just takes the single latest row by
-- created_at, regardless of status) -- every other part of the app that
-- calls that RPC implicitly assumes "latest row = my one, settled
-- profile." Inserting a second, pending driver_applications row for an
-- already-approved driver would make that assumption false and could
-- silently break other code that was never written to expect two rows.
-- Keeping change-requests in their own table leaves driver_applications'
-- existing one-row-per-approved-driver shape completely undisturbed, and
-- approval becomes a plain UPDATE of the vehicle_* columns on the
-- driver's existing approved row -- which naturally re-fires the
-- existing guard_driver_vehicle_integrity (license/reg-number uniqueness,
-- expiry, minimum-year) and sync_driver_modern_tag triggers exactly as it
-- would for any other vehicle edit, with no new trigger logic needed for
-- that part.
--
-- Scope: vehicle-only fields (model/year/category/plate/registration/
-- insurance/inspection/photos). Deliberately excludes the driver's own
-- identity documents (national ID, license number/expiry/photo, good-
-- conduct cert, driver selfie) since those don't change when swapping
-- cars -- only the vehicle itself is being replaced.
--
-- Already applied directly to the live project via the Supabase MCP
-- server (matching this repo's existing convention). Verified end-to-end
-- inside a single rolled-back transaction before being used by any real
-- data: a valid submission succeeds; a second pending request for the
-- same phone is blocked; a plate number already used by another
-- non-rejected driver_applications row is blocked; a phone with no
-- approved driver_applications row is blocked; and simulating the
-- approval UPDATE on a real approved driver's row correctly applied the
-- new vehicle fields and the existing sync_driver_modern_tag trigger
-- correctly recalculated is_modern for the new model year -- all rolled
-- back afterward, nothing left in any real table.

create table if not exists public.driver_vehicle_change_requests (
  id                      uuid primary key default gen_random_uuid(),
  phone                   text not null,
  status                  text not null default 'pending' check (status in ('pending', 'approved', 'rejected')),

  vehicle_model           text,
  vehicle_model_id        text references public.vehicle_rates(id),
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
  created_at              timestamptz not null default now()
);

create index if not exists driver_vehicle_change_requests_phone_idx
  on public.driver_vehicle_change_requests (phone, created_at desc);
create index if not exists driver_vehicle_change_requests_status_idx
  on public.driver_vehicle_change_requests (status, created_at);

alter table public.driver_vehicle_change_requests enable row level security;
-- No direct client policies -- every read/write goes through the
-- security-definer RPCs below, same convention as driver_applications.

-- Insert-time validation, mirroring guard_driver_vehicle_integrity's
-- checks (expiry, minimum model year, reg-number uniqueness) plus two
-- checks specific to this being a *change request* rather than a fresh
-- application: the phone must already be an approved driver, and only
-- one pending request may be in flight at a time.
create or replace function public._guard_vehicle_change_request()
returns trigger
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare
  v_local text;
  v_intl  text;
  v_min_year int;
begin
  v_local := case when new.phone like '+20%' then '0'||substr(new.phone,4) else new.phone end;
  v_intl  := case when new.phone like '0%'   then '+2'||new.phone           else new.phone end;

  if not exists (
    select 1 from public.driver_applications
    where phone in (v_local, v_intl) and status = 'approved'
  ) then
    raise exception 'لازم تكون سائق معتمد الأول عشان تقدر تطلب تغيير سيارتك' using errcode = '42501';
  end if;

  if exists (
    select 1 from public.driver_vehicle_change_requests
    where phone in (v_local, v_intl) and status = 'pending' and id <> new.id
  ) then
    raise exception 'في طلب تغيير سيارة قيد المراجعة بالفعل — استنى رد الإدارة عليه الأول' using errcode = '23514';
  end if;

  if new.vehicle_reg_expiry is not null and new.vehicle_reg_expiry < current_date then
    raise exception 'رخصة السيارة الجديدة منتهية الصلاحية — أدخل تاريخاً سارياً' using errcode = '22007';
  end if;
  if new.insurance_expiry is not null and new.insurance_expiry < current_date then
    raise exception 'تأمين السيارة الجديدة منتهي الصلاحية — أدخل تاريخاً سارياً' using errcode = '22007';
  end if;
  if new.inspection_expiry is not null and new.inspection_expiry < current_date then
    raise exception 'فحص السيارة الجديدة منتهي الصلاحية — أدخل تاريخاً سارياً' using errcode = '22007';
  end if;

  if new.vehicle_year is not null
     and coalesce(new.vehicle_category, '') not in ('motorcycle', 'cargo', 'box_truck', 'flatbed') then
    v_min_year := public.get_min_vehicle_year();
    if new.vehicle_year < v_min_year then
      raise exception 'لازم تكون السيارة الجديدة موديل % أو أحدث — خدمتنا للسيارات الحديثة فقط', v_min_year using errcode = '23514';
    end if;
  end if;

  if new.vehicle_reg_number is not null then
    perform pg_advisory_xact_lock(hashtextextended('vehicle_change_reg_number:' || new.vehicle_reg_number, 0));
    if exists (
      select 1 from public.driver_applications
      where vehicle_reg_number = new.vehicle_reg_number and status <> 'rejected'
    ) or exists (
      select 1 from public.driver_vehicle_change_requests
      where vehicle_reg_number = new.vehicle_reg_number and status = 'pending' and id <> new.id
    ) then
      raise exception 'رقم اللوحة ده مسجّل بالفعل لسيارة تانية' using errcode = '23505';
    end if;
  end if;

  return new;
end;
$function$;

drop trigger if exists trg_guard_vehicle_change_request on public.driver_vehicle_change_requests;
create trigger trg_guard_vehicle_change_request
  before insert on public.driver_vehicle_change_requests
  for each row execute function public._guard_vehicle_change_request();

-- Driver submits a replacement vehicle. Returns the new request's id.
create or replace function public.submit_driver_vehicle_change_request(
  p_phone                 text,
  p_vehicle_model         text,
  p_vehicle_model_id      text,
  p_vehicle_year          int,
  p_vehicle_category      text,
  p_vehicle_color         text,
  p_vehicle_ownership     text,
  p_vehicle_condition     text,
  p_vehicle_reg_number    text,
  p_vehicle_reg_expiry    date,
  p_vehicle_reg_photo_url text,
  p_plate_photo_url       text,
  p_handwritten_photo_url text,
  p_vehicle_front_url     text,
  p_vehicle_back_url      text,
  p_vehicle_right_url     text,
  p_vehicle_left_url      text,
  p_insurance_expiry      date default null,
  p_insurance_photo_url   text default null,
  p_inspection_expiry     date default null,
  p_inspection_photo_url  text default null,
  p_driver_note           text default null
) returns uuid
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare
  v_id uuid;
begin
  insert into public.driver_vehicle_change_requests (
    phone, vehicle_model, vehicle_model_id, vehicle_year, vehicle_category,
    vehicle_color, vehicle_ownership, vehicle_condition,
    vehicle_reg_number, vehicle_reg_expiry, vehicle_reg_photo_url,
    plate_photo_url, handwritten_photo_url,
    insurance_expiry, insurance_photo_url, inspection_expiry, inspection_photo_url,
    vehicle_front_url, vehicle_back_url, vehicle_right_url, vehicle_left_url,
    driver_note
  ) values (
    p_phone, p_vehicle_model, p_vehicle_model_id, p_vehicle_year, p_vehicle_category,
    p_vehicle_color, p_vehicle_ownership, p_vehicle_condition,
    p_vehicle_reg_number, p_vehicle_reg_expiry, p_vehicle_reg_photo_url,
    p_plate_photo_url, p_handwritten_photo_url,
    p_insurance_expiry, p_insurance_photo_url, p_inspection_expiry, p_inspection_photo_url,
    p_vehicle_front_url, p_vehicle_back_url, p_vehicle_right_url, p_vehicle_left_url,
    p_driver_note
  ) returning id into v_id;
  return v_id;
end;
$function$;

-- A driver's own latest request (any status), so the driver app/web can
-- show "pending review" / "rejected: <reason>" / nothing if none exists.
create or replace function public.get_my_driver_vehicle_change_request(p_phone text)
returns setof driver_vehicle_change_requests
language sql
stable
security definer
set search_path to 'public', 'extensions'
as $function$
  select * from public.driver_vehicle_change_requests
  where phone = p_phone
  order by created_at desc
  limit 1;
$function$;

-- Admin list, password-gated like every other admin_* RPC in this project.
create or replace function public.admin_list_vehicle_change_requests(
  p_admin_phone text,
  p_admin_password text,
  p_status text default 'pending'
) returns setof driver_vehicle_change_requests
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then
    return;
  end if;
  if p_status is null or p_status = 'all' then
    return query select * from public.driver_vehicle_change_requests order by created_at desc;
  else
    return query select * from public.driver_vehicle_change_requests where status = p_status order by created_at desc;
  end if;
end;
$function$;

-- Admin approves/rejects a request. Approving applies the new vehicle
-- fields directly onto the driver's existing approved driver_applications
-- row (a plain UPDATE, so guard_driver_vehicle_integrity and
-- sync_driver_modern_tag fire exactly as they would for any other vehicle
-- edit -- no duplicated validation logic).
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

    update public.driver_applications set
      vehicle_model         = v_req.vehicle_model,
      vehicle_model_id      = v_req.vehicle_model_id,
      vehicle_year          = v_req.vehicle_year,
      vehicle_category      = v_req.vehicle_category,
      vehicle_color         = v_req.vehicle_color,
      vehicle_ownership     = v_req.vehicle_ownership,
      vehicle_condition     = v_req.vehicle_condition,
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

revoke all on function public.submit_driver_vehicle_change_request(text, text, text, int, text, text, text, text, text, date, text, text, text, text, text, text, text, date, text, date, text, text) from public;
grant execute on function public.submit_driver_vehicle_change_request(text, text, text, int, text, text, text, text, text, date, text, text, text, text, text, text, text, date, text, date, text, text) to anon, authenticated;

revoke all on function public.get_my_driver_vehicle_change_request(text) from public;
grant execute on function public.get_my_driver_vehicle_change_request(text) to anon, authenticated;

revoke all on function public.admin_list_vehicle_change_requests(text, text, text) from public;
grant execute on function public.admin_list_vehicle_change_requests(text, text, text) to anon, authenticated;

revoke all on function public.admin_review_vehicle_change_request(text, text, uuid, text, text) from public;
grant execute on function public.admin_review_vehicle_change_request(text, text, uuid, text, text) to anon, authenticated;
