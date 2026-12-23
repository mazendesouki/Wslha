-- Add the old (currently-registered) and new (replacement) vehicle's
-- purchase dates to a driver's car-replacement request, per explicit
-- request. Neither exists anywhere on driver_applications today (the
-- original registration flow never asked for a purchase date), so the
-- old car's date has to be typed in by the driver at request time just
-- like the new car's -- there's nothing on file to pull it from.
--
-- Scope: these two dates live only on driver_vehicle_change_requests,
-- for the admin reviewing the request to see. Deliberately NOT copied
-- onto driver_applications on approval -- that table still has no
-- purchase-date column at all, and the old car's date in particular is
-- about a car that's being replaced, not worth carrying forward. If a
-- "when did the driver buy their current car" field is ever wanted on
-- driver_applications itself (e.g. for the original registration flow
-- too), that's a separate, bigger change than this request asked for.
--
-- Already applied directly to the live project via the Supabase MCP
-- server. Verified end-to-end inside a single rolled-back transaction:
-- a submission with both dates set succeeds and the columns round-trip
-- correctly through get_my_driver_vehicle_change_request; a submission
-- with a future new-car purchase date is correctly rejected by the
-- trigger; confirmed via pg_get_function_identity_arguments that
-- submit_driver_vehicle_change_request has exactly one overload after
-- this migration (the old 22-arg signature was explicitly dropped
-- first, not just "replaced", to avoid the overload-duplication bug
-- documented in security-263/-272's own migration history) -- all
-- rolled back afterward, nothing left in any real table.

alter table public.driver_vehicle_change_requests
  add column if not exists old_vehicle_purchase_date date,
  add column if not exists new_vehicle_purchase_date date;

-- Extend the existing insert-time guard with the same "not in the
-- future" sanity check already applied to the expiry-date fields.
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
  if new.old_vehicle_purchase_date is not null and new.old_vehicle_purchase_date > current_date then
    raise exception 'تاريخ شراء السيارة القديمة متقدم عن تاريخ النهاردة' using errcode = '22007';
  end if;
  if new.new_vehicle_purchase_date is not null and new.new_vehicle_purchase_date > current_date then
    raise exception 'تاريخ شراء السيارة الجديدة متقدم عن تاريخ النهاردة' using errcode = '22007';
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

-- CREATE OR REPLACE FUNCTION with a longer argument-type list creates a
-- second overload instead of replacing the old one (same class of bug
-- already caught once in security-263/-272) -- drop the old 22-arg
-- signature explicitly before creating the 24-arg version below.
drop function if exists public.submit_driver_vehicle_change_request(
  text, text, text, int, text, text, text, text, text, date, text, text, text, text, text, text, text, date, text, date, text, text
);

create or replace function public.submit_driver_vehicle_change_request(
  p_phone                      text,
  p_vehicle_model              text,
  p_vehicle_model_id           text,
  p_vehicle_year               int,
  p_vehicle_category           text,
  p_vehicle_color              text,
  p_vehicle_ownership          text,
  p_vehicle_condition          text,
  p_vehicle_reg_number         text,
  p_vehicle_reg_expiry         date,
  p_vehicle_reg_photo_url      text,
  p_plate_photo_url            text,
  p_handwritten_photo_url      text,
  p_vehicle_front_url          text,
  p_vehicle_back_url           text,
  p_vehicle_right_url          text,
  p_vehicle_left_url           text,
  p_insurance_expiry           date default null,
  p_insurance_photo_url        text default null,
  p_inspection_expiry          date default null,
  p_inspection_photo_url       text default null,
  p_driver_note                text default null,
  p_old_vehicle_purchase_date  date default null,
  p_new_vehicle_purchase_date  date default null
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
    driver_note, old_vehicle_purchase_date, new_vehicle_purchase_date
  ) values (
    p_phone, p_vehicle_model, p_vehicle_model_id, p_vehicle_year, p_vehicle_category,
    p_vehicle_color, p_vehicle_ownership, p_vehicle_condition,
    p_vehicle_reg_number, p_vehicle_reg_expiry, p_vehicle_reg_photo_url,
    p_plate_photo_url, p_handwritten_photo_url,
    p_insurance_expiry, p_insurance_photo_url, p_inspection_expiry, p_inspection_photo_url,
    p_vehicle_front_url, p_vehicle_back_url, p_vehicle_right_url, p_vehicle_left_url,
    p_driver_note, p_old_vehicle_purchase_date, p_new_vehicle_purchase_date
  ) returning id into v_id;
  return v_id;
end;
$function$;

revoke all on function public.submit_driver_vehicle_change_request(text, text, text, int, text, text, text, text, text, date, text, text, text, text, text, text, text, date, text, date, text, text, date, date) from public;
grant execute on function public.submit_driver_vehicle_change_request(text, text, text, int, text, text, text, text, text, date, text, text, text, text, text, text, text, date, text, date, text, text, date, date) to anon, authenticated;
