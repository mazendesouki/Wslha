-- وصّلها — Fare-tier picker fix, part 1+2 of 3 (part 3 is the Flutter
-- picker restyle, same commit).
--
-- BUG FOUND: security-55/58/60/61 added a quality-tier price multiplier
-- (regular=1.0/clean=1.15/ac=1.25/modern=1.35, reusing the existing
-- airport_quality_tier column for local/external rides too — see
-- security-55's doc comment) to guard_ride_fare(). security-179's later
-- rewrite (adding fuel-cost + vehicle_model pricing) replaced the whole
-- function body from an older base and silently dropped that
-- multiplier — confirmed via pg_get_functiondef against the live
-- function, which has no v_tier_mult at all today. Since then, every
-- local/external ride has been charged as if it were 'regular'
-- regardless of the tier the customer actually picked (and paid for in
-- the Flutter-side preview), even though:
--   - the column is still populated correctly (ride_repository.dart
--     still writes airport_quality_tier for local/external rides), and
--   - accept_dispatch_offer() still rejects a driver whose car doesn't
--     match the ride's tier.
-- Only the actual charged amount stopped reflecting the tier.
--
-- FIX 1 (guard_ride_fare): re-add v_tier_mult, applied to exactly the
-- same terms security-61 multiplied (base+tiered-distance part, scaled
-- by zone factor/surcharge, floor raised the same way) — the new
-- v_fuel_cost term (security-179) is left as a separate additive
-- pass-through, same as it already is, so this change doesn't also
-- silently start taxing fuel cost by the tier. With tier='regular'
-- (the default/no-preference case), v_tier_mult=1.0 everywhere, so
-- untiered fares are mathematically unchanged — verified below via a
-- rolled-back transaction before this was applied for real.
--
-- FIX 2 (dispatch_find_and_offer): a driver whose car doesn't match a
-- ride's tier could still receive the offer (and only get rejected
-- after tapping accept) — the function only pre-filters by vehicle
-- category, and only for orders (p_target_type = 'order'), never for a
-- ride's tier. Adds the same pre-filter pattern for rides: when the
-- ride has a non-regular airport_quality_tier, only candidates whose
-- driver_applications row has the matching has_ac/is_clean/is_modern
-- flag are considered. 'regular'/null stays unfiltered at offer time
-- (deliberately, same reasoning as security-202's bounded-pool
-- choice) — accept_dispatch_offer() already enforces the exact-match
-- rule for 'regular' too, so correctness doesn't depend on this; this
-- is purely about not wasting an offer/driver-ping on a mismatched car
-- for the three distinguishable tiers.
--
-- Safe to re-run (CREATE OR REPLACE, identical signatures both times).
set search_path = public, extensions;

create or replace function public.guard_ride_fare()
returns trigger
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_category     text;
  v_km_per_liter numeric;
  v_mult         numeric;
  v_effrate      numeric;
  v_km           numeric;
  v_tiered       numeric;
  v_zone         record;
  v_raw          numeric;
  v_fuel_cost    numeric;
  v_fuel_price   numeric;
  v_rate_local    numeric;
  v_rate_external numeric;
  v_local_base    numeric;
  v_local_min     numeric;
  v_external_base numeric;
  v_external_min  numeric;
  v_tier_mult     numeric;
begin
  select category, km_per_liter into v_category, v_km_per_liter
    from public.vehicle_rates where id = new.vehicle_model;
  if v_category is null then
    v_category := 'sedan';
  end if;

  v_mult := least(1.35, greatest(0.8, 1 + (coalesce(new.vehicle_year, 2022) - 2021) * 0.035));
  v_fuel_price := public._pricing_setting_num('fuel_price_per_liter', 13.5, 0);

  -- نفس القيم بالظبط في security-61 و airport_fare.dart's qualityMultiplier —
  -- لازم يفضلوا متطابقين، أي تغيير هنا لازم يتغيّر هناك كمان.
  v_tier_mult := case coalesce(new.airport_quality_tier, 'regular')
    when 'ac'     then 1.25
    when 'clean'  then 1.15
    when 'modern' then 1.35
    else 1.0
  end;

  v_rate_local := case v_category
    when 'suv' then public._pricing_setting_num('local_rate_suv', 10.4, 0)
    when 'van' then public._pricing_setting_num('local_rate_van', 11.2, 0)
    else             public._pricing_setting_num('local_rate_sedan', 8, 0)
  end;
  v_rate_external := case v_category
    when 'suv' then public._pricing_setting_num('external_rate_suv', 9.1, 0)
    when 'van' then public._pricing_setting_num('external_rate_van', 9.8, 0)
    else             public._pricing_setting_num('external_rate_sedan', 7, 0)
  end;
  v_local_base    := public._pricing_setting_num('local_base_fee', 25, 0);
  v_local_min     := public._pricing_setting_num('local_min_fare', 40, 0);
  v_external_base := public._pricing_setting_num('external_base_fee', 50, 0);
  v_external_min  := public._pricing_setting_num('external_min_fare', 150, 0);

  if new.ride_type is null or new.ride_type = 'local' then
    v_effrate := v_rate_local * v_mult;

    v_km := coalesce(new.distance_km, 0);
    v_tiered := least(v_km, 3) * 1.15
              + least(greatest(v_km - 3, 0), 7) * 1.0
              + greatest(v_km - 10, 0) * 0.9;

    select * into v_zone from public.fare_zones z
     where new.to_area is not null and exists (
       select 1 from unnest(z.keywords) k where new.to_area ilike '%' || k || '%'
     )
     limit 1;

    v_fuel_cost := case when v_km_per_liter > 0 then (v_km / v_km_per_liter) * v_fuel_price else 0 end;

    v_raw := ((v_local_base + v_tiered * v_effrate) * coalesce(v_zone.factor, 1) + coalesce(v_zone.surcharge, 0)) * v_tier_mult + v_fuel_cost;
    new.fare := ceil(greatest(v_raw, v_local_min * v_tier_mult) / 5) * 5;

  elsif new.ride_type = 'external' then
    v_effrate := v_rate_external * v_mult;
    v_km := coalesce(new.distance_km, 0);
    v_fuel_cost := case when v_km_per_liter > 0 then (v_km / v_km_per_liter) * v_fuel_price else 0 end;
    v_raw := (v_external_base + v_km * v_effrate) * v_tier_mult + v_fuel_cost;
    new.fare := ceil(greatest(v_raw, v_external_min * v_tier_mult) / 5) * 5;
  end if;
  -- ride_type='airport': يُحسب في الواجهة — بلا إعادة حساب هنا حالياً.
  return new;
end;
$$;

create or replace function public.dispatch_find_and_offer(p_target_type text, p_target_id text, p_pickup_lat double precision, p_pickup_lng double precision)
returns boolean
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  v_driver_phone text;
  v_offer_id text;
  v_pool_size int;
  v_required_tier text;
begin
  if p_pickup_lat is null or p_pickup_lng is null then
    return false;
  end if;

  if not public.is_within_egypt(p_pickup_lat, p_pickup_lng) then
    return false;
  end if;

  select coalesce((value)::int, 3) into v_pool_size
  from public.app_settings where key = 'dispatch_quality_pool_size';
  v_pool_size := greatest(coalesce(v_pool_size, 3), 1);

  if p_target_type = 'ride' then
    select airport_quality_tier into v_required_tier from public.rides where id::text = p_target_id;
  end if;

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
      and (
        v_required_tier is null or v_required_tier = 'regular'
        or exists (
          select 1 from (
            select distinct on (phone) phone, has_ac, is_clean, is_modern
            from public.driver_applications
            where status = 'approved'
            order by phone, created_at desc
          ) dta
          where dta.phone = dl.driver_phone
            and case v_required_tier
                  when 'ac' then coalesce(dta.has_ac, false)
                  when 'clean' then coalesce(dta.is_clean, false)
                  when 'modern' then coalesce(dta.is_modern, false)
                  else true
                end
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
$$;
