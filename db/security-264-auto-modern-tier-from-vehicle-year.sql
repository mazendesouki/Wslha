-- وصّلها — The customer-facing "Modern Car" (موديل حديث) quality tier
-- currently comes from a self-declared driver_quality_tags ('modern') tag
-- a driver toggles themselves (set_driver_quality_tag,
-- driver_profile_screen.dart) — same honesty-only pattern as 'ac'/'clean',
-- a deliberate earlier decision (security-59/251) made because none of
-- the three could be verified automatically at the time.
--
-- Unlike AC/cleanliness, vehicle model year is no longer unverifiable —
-- security-263 already stores and enforces a real vehicle_year on every
-- driver_applications row, admin-configurable via
-- app_settings.min_vehicle_year (default 2020). "Modern Car" requires
-- drivers' vehicles to be that model year or newer, so it stops being
-- self-toggleable and is kept in sync automatically instead:
--
--   1) sync_driver_modern_tag() — a new AFTER INSERT OR UPDATE trigger on
--      driver_applications (kept separate from
--      guard_driver_vehicle_integrity, which stays validation-only; this
--      one does a cross-table write, a distinct concern). Mirrors that
--      trigger's own change-detection (only re-evaluates on INSERT, or
--      when vehicle_year/vehicle_category themselves change) and writes/
--      removes the ('modern') row in driver_quality_tags to match
--      vehicle_year >= get_min_vehicle_year(), same delivery-vehicle
--      exemption (motorcycle/cargo/box_truck/flatbed) as the registration
--      gate — this is about passenger cars.
--   2) set_driver_quality_tag() now rejects p_tier_id = 'modern' outright
--      — closes the only client-side path (driver_profile_screen.dart's
--      generic per-tier Switch) that let a driver self-toggle it
--      regardless of their actual car.
--   3) One-time backfill against each driver's current latest application
--      (same "distinct on (phone) ... order by phone, created_at desc"
--      shape security-251's original backfill used) — a driver who
--      dishonestly self-declared 'modern' with an old car loses the tag
--      immediately; one who qualifies but never declared it gains it,
--      rather than both waiting for their next unrelated profile edit.
--
-- accept_dispatch_offer/accept_airport_ride/accept_missed_request/
-- dispatch_find_and_offer already read driver_quality_tags generically by
-- tier_id (security-251) — none of them need to change; this only changes
-- how the ('modern') row gets written.
--
-- Safe to re-run.
set search_path = public, extensions;

create or replace function public.sync_driver_modern_tag()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_eligible boolean;
begin
  if tg_op = 'INSERT' or new.vehicle_year is distinct from old.vehicle_year or new.vehicle_category is distinct from old.vehicle_category then
    v_eligible := new.vehicle_year is not null
      and coalesce(new.vehicle_category, '') not in ('motorcycle', 'cargo', 'box_truck', 'flatbed')
      and new.vehicle_year >= public.get_min_vehicle_year();

    if v_eligible then
      insert into public.driver_quality_tags (driver_phone, tier_id) values (new.phone, 'modern')
      on conflict do nothing;
    else
      delete from public.driver_quality_tags where driver_phone = new.phone and tier_id = 'modern';
    end if;
  end if;

  return new;
end;
$function$;

drop trigger if exists trg_sync_driver_modern_tag on public.driver_applications;
create trigger trg_sync_driver_modern_tag
  after insert or update on public.driver_applications
  for each row execute function public.sync_driver_modern_tag();

create or replace function public.set_driver_quality_tag(p_phone text, p_tier_id text, p_enabled boolean)
returns boolean
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
begin
  if p_tier_id = 'modern' then
    raise exception 'modern_tier_is_automatic' using errcode = '42501';
  end if;

  if not exists (select 1 from public.quality_tiers where id = p_tier_id and is_active) then
    raise exception 'invalid_tier';
  end if;

  if p_enabled then
    insert into public.driver_quality_tags (driver_phone, tier_id) values (p_phone, p_tier_id)
    on conflict do nothing;
  else
    delete from public.driver_quality_tags where driver_phone = p_phone and tier_id = p_tier_id;
  end if;

  return true;
end;
$function$;

-- One-time backfill: resolve each phone's single latest application, then
-- add/remove the 'modern' tag to match it exactly.
with latest_apps as (
  select distinct on (phone) phone, vehicle_year, vehicle_category
  from public.driver_applications
  order by phone, created_at desc
),
modern_eligible as (
  select phone from latest_apps
  where vehicle_year is not null
    and coalesce(vehicle_category, '') not in ('motorcycle', 'cargo', 'box_truck', 'flatbed')
    and vehicle_year >= public.get_min_vehicle_year()
)
insert into public.driver_quality_tags (driver_phone, tier_id)
select phone, 'modern' from modern_eligible
on conflict do nothing;

with latest_apps as (
  select distinct on (phone) phone, vehicle_year, vehicle_category
  from public.driver_applications
  order by phone, created_at desc
),
modern_ineligible as (
  select phone from latest_apps
  where vehicle_year is null
    or coalesce(vehicle_category, '') in ('motorcycle', 'cargo', 'box_truck', 'flatbed')
    or vehicle_year < public.get_min_vehicle_year()
)
delete from public.driver_quality_tags dqt
using modern_ineligible mi
where dqt.tier_id = 'modern' and dqt.driver_phone = mi.phone;
