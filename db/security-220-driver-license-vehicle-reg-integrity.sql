-- وصّلها — Extend the national-ID duplicate-prevention + expiry-validity
-- mechanism to driver registration: driver's license number, vehicle
-- registration ("plate license") number, and their expiry dates. Also adds
-- a vehicle_condition (new/used) field, distinct from the pre-existing
-- vehicle_ownership (owned/rented/borrowed) field.
--
-- Checked before building:
--   - driver_applications.id is TEXT (not uuid) — comparisons below use
--     plain text equality, no cast needed.
--   - Zero existing duplicate license_number or vehicle_reg_number values
--     among non-rejected applications (status <> 'rejected', same
--     exclusion rule as national_id) — unique indexes apply cleanly.
--   - Two existing APPROVED applications already have license_expiry /
--     vehicle_reg_expiry dates in the past (real-world license lapse after
--     approval — not a data bug). An expiry guard that fired on every
--     UPDATE would permanently lock those rows out of any future edit
--     (status change, admin correction, etc.), which is not what was
--     asked for. So the expiry check below only runs on INSERT, or on
--     UPDATE when the expiry date itself is being changed — it blocks
--     setting/registering an expired date, without retroactively freezing
--     rows whose license has since lapsed in real life.
--
-- Safe to re-run.
set search_path = public, extensions;

-- 1) New vehicle_condition field (جديدة / مستعملة) — distinct from the
--    existing vehicle_ownership (owned/rented/borrowed).
alter table public.driver_applications
  add column if not exists vehicle_condition text;

alter table public.driver_applications
  drop constraint if exists driver_applications_vehicle_condition_check;
alter table public.driver_applications
  add constraint driver_applications_vehicle_condition_check
  check (vehicle_condition is null or vehicle_condition in ('new', 'used'));

-- 2) Real partial unique indexes — same shape and same rejected-application
--    exclusion as security-219's national-ID indexes. These alone prevent
--    two non-rejected applications from ever sharing a license_number or
--    vehicle_reg_number, enforced by Postgres itself.
create unique index if not exists driver_applications_license_number_uidx
  on public.driver_applications (license_number)
  where license_number is not null and status <> 'rejected';

create unique index if not exists driver_applications_vehicle_reg_number_uidx
  on public.driver_applications (vehicle_reg_number)
  where vehicle_reg_number is not null and status <> 'rejected';

-- 3) Live "already registered" check RPCs — same shape as
--    check_national_id_availability, used by driver.astro for an inline
--    check as the applicant types (mirrors the existing نات_id UX).
create or replace function public.check_license_number_availability(p_value text)
returns boolean
language sql
security definer
set search_path to 'public'
as $$
  select not exists (
    select 1 from public.driver_applications
    where license_number = p_value and status <> 'rejected'
  );
$$;

create or replace function public.check_vehicle_reg_availability(p_value text)
returns boolean
language sql
security definer
set search_path to 'public'
as $$
  select not exists (
    select 1 from public.driver_applications
    where vehicle_reg_number = p_value and status <> 'rejected'
  );
$$;

grant execute on function public.check_license_number_availability(text) to anon, authenticated;
grant execute on function public.check_vehicle_reg_availability(text) to anon, authenticated;

-- 4) Trigger: advisory-lock-hardened uniqueness re-check (closes the same
--    check-then-insert race window as guard_national_id_unique) + a
--    server-side expiry guard, since today both were enforceable only
--    client-side in driver.astro's JS (direct API calls could bypass it).
create or replace function public.guard_driver_vehicle_integrity()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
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

drop trigger if exists trg_guard_driver_vehicle_integrity on public.driver_applications;
create trigger trg_guard_driver_vehicle_integrity
  before insert or update on public.driver_applications
  for each row execute function public.guard_driver_vehicle_integrity();
