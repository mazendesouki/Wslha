-- وصّلها — Ride Intelligence, module 4: Dispatch Optimization.
--
-- Real architectural finding (confirmed with the project owner): there
-- are currently TWO independent, simultaneously-running dispatch paths
-- reacting to the same ride/order creation events —
--   1. Postgres triggers (trg_dispatch_new_ride/trg_dispatch_new_order)
--      + a 10-second cron sweep (dispatch_sweep_expired), calling
--      dispatch_find_and_offer() — the quality-aware function built in
--      security-202.
--   2. A separately-deployed Node.js service (server/index.js, running
--      on Render right now) that reacts to the same Supabase realtime
--      events with its OWN plain nearest-distance candidate query and
--      writes directly to dispatch_offers, with no quality-score
--      awareness at all.
--
-- Ride/order assignment safety was never at risk either way —
-- accept_dispatch_offer() atomically requires driver_phone IS NULL, so
-- two drivers can never end up owning the same ride even with two
-- racing dispatchers — but the duplication is real waste (two
-- competing offers to possibly two different drivers for the same
-- target, doubled push traffic, a driver occasionally tapping "accept"
-- on an offer the other engine's winner already took) and it was
-- diluting the quality-aware ranking built in security-202: whichever
-- engine's offer landed first decided who got asked, and the Node
-- service's plain nearest-distance logic had a 50/50-ish shot at
-- winning that race.
--
-- This migration closes one concrete gap in dispatch_find_and_offer()
-- that was discovered specifically BECAUSE of this comparison: the
-- Postgres path has never filtered order candidates by the required
-- vehicle category at all (get_eligible_driver_phones_for_order,
-- security-97, already does this — only the Node service was using
-- it). Not a correctness bug (driver_eligible_for_order inside
-- accept_dispatch_offer still rejects a mismatched driver who tries to
-- accept), but it meant the Postgres path would happily offer a
-- motorcycle-only courier order to a sedan driver first. Verified the
-- new filter read-only before applying: with driver_locations'
-- online/freshness filters relaxed for comparison purposes only, the
-- new candidate set for a real order matched
-- get_eligible_driver_phones_for_order()'s own result exactly
-- (['01010785167', '01143370829'] both ways).
--
-- The companion fix — making server/index.js call this same function
-- as its single source of truth instead of its own duplicate candidate
-- logic, so BOTH the quality-aware ranking and this eligibility fix
-- apply no matter which engine's realtime event fires first — is in
-- the paired server/index.js change in this same commit. That removes
-- the duplication rather than papering over it, without touching the
-- correctness guarantee or removing the Node service's real value
-- (reliable push notification + retry orchestration even when a
-- driver's app isn't foregrounded for Realtime).
--
-- Ride candidates are untouched by this migration (rides never had
-- this eligibility filter in either engine — security-09's own comment
-- already documented that as a known, accepted gap closed only at
-- accept-time, not scope creep to fix here).
--
-- Safe to re-run.
set search_path = public, extensions;

create or replace function public.dispatch_find_and_offer(p_target_type text, p_target_id text, p_pickup_lat double precision, p_pickup_lng double precision)
 returns boolean
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_driver_phone text;
  v_offer_id text;
  v_pool_size int;
begin
  if p_pickup_lat is null or p_pickup_lng is null then
    return false; -- nothing to rank candidates against
  end if;

  select coalesce((value)::int, 3) into v_pool_size
  from public.app_settings where key = 'dispatch_quality_pool_size';
  v_pool_size := greatest(coalesce(v_pool_size, 3), 1);

  with candidates as (
    select dl.driver_phone,
           point(dl.lng, dl.lat) <-> point(p_pickup_lng, p_pickup_lat) as dist
    from public.driver_locations dl
    where dl.is_online = true
      and dl.ride_id is null
      and dl.current_order_id is null
      and dl.updated_at > now() - interval '5 minutes'
      and (
        -- Order candidates only: match security-97's own eligible-
        -- driver logic (get_eligible_driver_phones_for_order), inlined
        -- here rather than calling that function so this stays one
        -- query plan — rides keep their existing (unchanged) behavior.
        p_target_type <> 'order'
        or exists (
          select 1 from (
            select distinct on (phone) phone, vehicle_category
            from public.driver_applications
            where status = 'approved'
            order by phone, created_at desc
          ) da
          where da.phone = dl.driver_phone
            and da.vehicle_category = any(public.required_vehicle_categories_for_order(p_target_id))
        )
      )
      and not exists (
        select 1 from public.dispatch_offers o
        where o.target_type = p_target_type and o.target_id = p_target_id
          and o.driver_phone = dl.driver_phone
      )
    order by dist asc
    limit v_pool_size
  ),
  scored as (
    select c.driver_phone, c.dist,
           (public.driver_performance_score(c.driver_phone) ->> 'score')::numeric as score
    from candidates c
  )
  select s.driver_phone into v_driver_phone
  from scored s
  order by coalesce(s.score, -1) desc, s.dist asc
  limit 1;

  if v_driver_phone is null then
    return false; -- no more candidates — client-side broadcast fallback takes over
  end if;

  v_offer_id := 'do-' || extract(epoch from clock_timestamp())::bigint || '-' || substr(md5(random()::text), 1, 6);
  insert into public.dispatch_offers (id, target_type, target_id, driver_phone, expires_at)
  values (v_offer_id, p_target_type, p_target_id, v_driver_phone, now() + interval '25 seconds');

  return true;
end;
$function$;
