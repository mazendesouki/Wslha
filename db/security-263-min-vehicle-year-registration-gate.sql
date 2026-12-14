-- وصّلها — "modern car service" requested: driver registration itself
-- should require the vehicle's model year to be at least a given minimum
-- (admin-configurable from the control panel, not hardcoded), not just the
-- existing self-declared "modern" quality tier (driver_quality_tags,
-- db/security-251) a driver could toggle on regardless of their actual
-- car's age.
--
-- driver_applications.vehicle_year already existed (required, integer) —
-- src/pages/driver.astro already collects it with a client-side-only
-- sanity check (2000-2030, no minimum-for-modern logic at all). That check
-- was never enforced server-side, so a direct REST call (driver.astro
-- PATCH/POSTs the table directly, no RPC in between) could submit any
-- year. This adds the real gate:
--
--   1) app_settings.min_vehicle_year (default 2020) — same admin_set_setting
--      pattern already used for every other numeric setting.
--   2) get_min_vehicle_year() — public read, so driver.astro can show the
--      real current threshold instead of a stale hardcoded number.
--   3) guard_driver_vehicle_integrity() (db/security-220) extended with the
--      year check, rather than a second trigger — keeps every
--      driver_applications integrity rule in one place. Exempts
--      motorcycle/cargo/box_truck/flatbed (same exemption list
--      accept_dispatch_offer already uses for "delivery-only vehicle" —
--      "modern car service" is about passenger cars, not delivery bikes/
--      trucks). Only re-checked on INSERT, or on UPDATE when vehicle_year
--      or vehicle_category itself changes — same reasoning this file's
--      existing expiry check already documents: a blanket per-UPDATE guard
--      would permanently lock out any already-approved driver whose car
--      predates this feature from ever editing their profile again, for
--      any unrelated reason.
--
-- Safe to re-run.
set search_path = public, extensions;

insert into public.app_settings (key, value) values
  ('min_vehicle_year', '2020')
on conflict (key) do nothing;

create or replace function public.get_min_vehicle_year()
returns int
language sql
stable
security definer
set search_path = public, extensions
as $$
  select coalesce(nullif((select value from public.app_settings where key = 'min_vehicle_year'), '')::int, 2020);
$$;
grant execute on function public.get_min_vehicle_year() to anon, authenticated;

create or replace function public.guard_driver_vehicle_integrity()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_min_year int;
begin
  -- Expiry: only re-validated on INSERT, or when the expiry date itself is
  -- being changed on UPDATE — see header note on why.
  if (tg_op = 'INSERT' or new.license_expiry is distinct from old.license_expiry)
     and new.license_expiry is not null and new.license_expiry < current_date then
    raise exception 'رخصة القيادة منتهية الصلاحية — أدخل تاريخاً سارياً' using errcode = '22007';
  end if;

  if (tg_op = 'INSERT' or new.vehicle_reg_expiry is distinct from old.vehicle_reg_expiry)
     and new.vehicle_reg_expiry is not null and new.vehicle_reg_expiry < current_date then
    raise exception 'رخصة السيارة منتهية الصلاحية — أدخل تاريخاً سارياً' using errcode = '22007';
  end if;

  -- Minimum model year ("modern car service") — only re-checked on INSERT,
  -- or on UPDATE when vehicle_year/vehicle_category themselves change, for
  -- the same reason the expiry checks above are scoped this way. Delivery-
  -- only vehicles (motorcycle/cargo/box_truck/flatbed) are exempt — this is
  -- about passenger cars.
  if (tg_op = 'INSERT' or new.vehicle_year is distinct from old.vehicle_year or new.vehicle_category is distinct from old.vehicle_category)
     and new.vehicle_year is not null
     and coalesce(new.vehicle_category, '') not in ('motorcycle', 'cargo', 'box_truck', 'flatbed') then
    v_min_year := public.get_min_vehicle_year();
    if new.vehicle_year < v_min_year then
      raise exception 'لازم تكون السيارة موديل % أو أحدث — خدمتنا للسيارات الحديثة فقط', v_min_year using errcode = '23514';
    end if;
  end if;

  -- Uniqueness: advisory lock closes the race window, the exists() check
  -- gives a friendly Arabic message before the unique index itself would
  -- raise a bare 23505.
  if new.license_number is not null then
    perform pg_advisory_xact_lock(hashtextextended('license_number:' || new.license_number, 0));
    if exists (
      select 1 from public.driver_applications
      where license_number = new.license_number
        and status <> 'rejected'
        and id <> new.id
    ) then
      raise exception 'رقم رخصة القيادة مسجّل بالفعل' using errcode = '23505';
    end if;
  end if;

  if new.vehicle_reg_number is not null then
    perform pg_advisory_xact_lock(hashtextextended('vehicle_reg_number:' || new.vehicle_reg_number, 0));
    if exists (
      select 1 from public.driver_applications
      where vehicle_reg_number = new.vehicle_reg_number
        and status <> 'rejected'
        and id <> new.id
    ) then
      raise exception 'رقم رخصة السيارة مسجّل بالفعل' using errcode = '23505';
    end if;
  end if;

  return new;
end;
$function$;
