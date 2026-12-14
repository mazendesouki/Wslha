-- وصّلها — Service area check: Egypt only.
--
-- Real finding while explaining the "driver available now" indicator
-- to the project owner: there is no geographic service-area guard
-- anywhere in dispatch/availability — matching is purely raw distance,
-- with no check that either party is actually in Egypt. Confirmed with
-- live data: the one real driver account currently online (fresh GPS
-- ping, 38 seconds old at the time) is reporting coordinates in
-- Riyadh, Saudi Arabia — almost certainly a test device with real
-- device GPS rather than a mocked Egypt location, but it demonstrates
-- the real gap: if a driver's phone and a customer's phone are
-- anywhere in the world together, this app would happily treat them
-- as a normal nearby match, dispatch included.
--
-- is_within_egypt(): a plain lat/lng bounding box (admin-configurable
-- via app_settings, same pattern as every other threshold in this
-- project), not a precise country polygon — this project has no
-- PostGIS (confirmed: every distance calculation already uses the
-- plain `point <-> point` operator, not geography/geometry types), so
-- a bounding box is the proportionate level of precision here, same
-- spirit as the rest of the codebase. The box (lat 21.5-32.0, lng
-- 24.5-37.0) generously covers all of Egypt including Sinai and the
-- Red Sea coast, with margin — it does not need to be pixel-perfect,
-- only reject coordinates that are clearly in a different country
-- (like the Riyadh case above, where lng 46.8 is ~10° outside the box).
--
-- Applied in two places:
--   - nearby_driver_availability() (security-213): a pickup point
--     outside Egypt returns 'out_of_area' immediately (no point
--     checking driver proximity to a point the service doesn't cover);
--     a driver outside Egypt is never counted as "nearby" regardless
--     of raw distance to an in-Egypt pickup point.
--   - dispatch_find_and_offer() (security-202/211): a pickup point
--     outside Egypt returns false immediately, same as "no pickup
--     coordinates" already does; a candidate driver outside Egypt is
--     excluded from the candidate pool entirely, so no out-of-country
--     stray GPS ping can ever receive a real dispatch offer.
--   - get_available_drivers_count() (security-91, the original
--     city-wide badge fetched before any pickup point is chosen): now
--     also excludes out-of-Egypt driver rows, so the very first number
--     a customer sees is already honest.
--
-- Safe to re-run.
set search_path = public, extensions;

insert into public.app_settings (key, value) values
  ('egypt_bbox_min_lat', '21.5'),
  ('egypt_bbox_max_lat', '32.0'),
  ('egypt_bbox_min_lng', '24.5'),
  ('egypt_bbox_max_lng', '37.0')
on conflict (key) do nothing;

create or replace function public.is_within_egypt(p_lat double precision, p_lng double precision)
returns boolean
language plpgsql
stable
security definer
set search_path to 'public'
as $$
declare
  v_min_lat numeric; v_max_lat numeric; v_min_lng numeric; v_max_lng numeric;
begin
  if p_lat is null or p_lng is null then
    return false;
  end if;

  select coalesce((value)::numeric, 21.5) into v_min_lat from public.app_settings where key = 'egypt_bbox_min_lat';
  select coalesce((value)::numeric, 32.0) into v_max_lat from public.app_settings where key = 'egypt_bbox_max_lat';
  select coalesce((value)::numeric, 24.5) into v_min_lng from public.app_settings where key = 'egypt_bbox_min_lng';
  select coalesce((value)::numeric, 37.0) into v_max_lng from public.app_settings where key = 'egypt_bbox_max_lng';

  return p_lat between coalesce(v_min_lat, 21.5) and coalesce(v_max_lat, 32.0)
     and p_lng between coalesce(v_min_lng, 24.5) and coalesce(v_max_lng, 37.0);
end;
$$;

create or replace function public.get_available_drivers_count()
returns integer
language sql
stable
security definer
set search_path to 'public', 'extensions'
as $function$
  select count(*)::integer
  from public.driver_locations
  where is_online = true
    and ride_id is null
    and current_order_id is null
    and updated_at > now() - interval '10 minutes'
    and public.is_within_egypt(lat, lng);
$function$;

create or replace function public.nearby_driver_availability(p_lat double precision, p_lng double precision, p_radius_km numeric default null)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public'
as $$
declare
  v_radius_km numeric;
  v_medium_min int;
  v_high_min int;
  v_count int;
  v_level text;
begin
  if p_lat is null or p_lng is null then
    return jsonb_build_object('count', 0, 'level', 'none');
  end if;

  if not public.is_within_egypt(p_lat, p_lng) then
    return jsonb_build_object('count', 0, 'level', 'out_of_area');
  end if;

  if p_radius_km is null then
    select coalesce((value)::numeric, 5) into v_radius_km
    from public.app_settings where key = 'driver_availability_radius_km';
  else
    v_radius_km := p_radius_km;
  end if;
  v_radius_km := greatest(coalesce(v_radius_km, 5), 0.5);

  select coalesce((value)::int, 3) into v_medium_min
  from public.app_settings where key = 'driver_availability_medium_min';
  v_medium_min := coalesce(v_medium_min, 3);

  select coalesce((value)::int, 6) into v_high_min
  from public.app_settings where key = 'driver_availability_high_min';
  v_high_min := coalesce(v_high_min, 6);

  select count(*) into v_count
  from public.driver_locations dl
  where dl.is_online = true
    and dl.updated_at > now() - interval '5 minutes'
    and public.is_within_egypt(dl.lat, dl.lng)
    and point(dl.lng, dl.lat) <-> point(p_lng, p_lat) <= v_radius_km / 111.0;

  v_level := case
    when v_count <= 0 then 'none'
    when v_count < v_medium_min then 'low'
    when v_count < v_high_min then 'medium'
    else 'high'
  end;

  return jsonb_build_object('count', v_count, 'level', v_level);
end;
$$;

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
    return false;
  end if;

  if not public.is_within_egypt(p_pickup_lat, p_pickup_lng) then
    return false; -- pickup is outside the service area — nothing to dispatch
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
      and public.is_within_egypt(dl.lat, dl.lng)
      and (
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
    return false;
  end if;

  v_offer_id := 'do-' || extract(epoch from clock_timestamp())::bigint || '-' || substr(md5(random()::text), 1, 6);
  insert into public.dispatch_offers (id, target_type, target_id, driver_phone, expires_at)
  values (v_offer_id, p_target_type, p_target_id, v_driver_phone, now() + interval '25 seconds');

  return true;
end;
$function$;
