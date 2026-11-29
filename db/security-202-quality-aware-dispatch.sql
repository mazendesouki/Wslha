-- وصّلها — Ride Intelligence, module 2: quality-aware Smart Driver
-- Matching, building on Driver Intelligence module 1
-- (driver_performance_score, security-199/201).
--
-- Previous behavior: dispatch_find_and_offer() offered the single
-- nearest eligible driver, full stop — no notion of driver quality at
-- all. Changed behavior: among the `dispatch_quality_pool_size` (default
-- 3) NEAREST eligible drivers only, prefer whichever one has the higher
-- performance score; a driver with no score yet (new, or below
-- driver_performance_score's own minimum-sample floor) is never
-- penalized below a scored one's bar — they just rank by distance alone,
-- same as every driver did before this change existed.
--
-- Deliberately bounded to a small nearby pool, not "best score in the
-- whole city": re-ranking a wider net would trade away real pickup ETA
-- for a quality gain the customer would feel mostly as a longer wait.
-- Bounding to the nearest few candidates keeps the extra pickup distance
-- small by construction while still rewarding consistently well-rated
-- drivers over time. Configurable via app_settings
-- (dispatch_quality_pool_size) rather than hardcoded, matching the
-- project's existing convention (no_show_grace_minutes, driver_score_*,
-- etc.) — an admin can set it to 1 to fully disable this (reverts to
-- the exact prior nearest-only behavior) without a code deploy.
--
-- Verified read-only against live data before applying for real: (1) a
-- scored driver (77.3) correctly outranks an unscored one even when the
-- unscored one is strictly closer (tested at distance 0 vs ~0.00024);
-- (2) when nobody in the pool has a score yet, ranking falls through to
-- pure nearest-first, identical to the prior behavior; (3) with zero
-- eligible online+fresh drivers (today's real driver_locations data is
-- hours old), the function still safely returns false, same as before.
insert into public.app_settings (key, value) values
  ('dispatch_quality_pool_size', '3')
on conflict (key) do nothing;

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
  -- coalesce(score, -1): an unscored driver never outranks a scored one
  -- (real scores are 0-100), but ties with every other unscored driver,
  -- so the pool falls through to pure nearest-first when nobody in it
  -- has a score yet — identical to this function's behavior before this
  -- migration.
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
