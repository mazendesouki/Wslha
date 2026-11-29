-- وصّلها — Egypt-only service area check, applied at ride creation
-- itself (not just availability/dispatch — security-217).
--
-- security-217 made the "driver available" indicator and dispatch
-- matching both Egypt-aware, but a ride with an out-of-Egypt pickup
-- point could still be created — it would just silently never find a
-- driver. This closes that gap server-side with a BEFORE INSERT
-- trigger (same pattern as the existing trg_guard_ride_service_control,
-- which blocks a ride when its service type is admin-disabled) — every
-- ride creation path (local, external, airport; web or Flutter) goes
-- through one insert into `rides`, so one trigger covers all of them,
-- not just the two Flutter screens this session touched.
--
-- Reuses is_within_egypt() (security-217) — same admin-configurable
-- bounding box, not a separate check.
--
-- Scoped to `rides` only, not `orders` — merchant orders are anchored
-- to a registered store's own address, already effectively "in Egypt"
-- in practice, and were not part of the reported concern (a driver
-- showing as available when opening the app from outside Egypt).
--
-- Safe to re-run.
set search_path = public, extensions;

create or replace function public._guard_ride_service_area()
returns trigger
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
begin
  if new.from_lat is not null and new.from_lng is not null
     and not public.is_within_egypt(new.from_lat, new.from_lng) then
    raise exception 'pickup_outside_service_area';
  end if;
  return new;
end;
$function$;

drop trigger if exists trg_guard_ride_service_area on public.rides;
create trigger trg_guard_ride_service_area
  before insert on public.rides
  for each row execute function public._guard_ride_service_area();
