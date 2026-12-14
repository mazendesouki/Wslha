-- وصّلها — Per-extra-stop fee for multi-stop local/external rides.
--
-- rides.stops (db/security-29) has existed for a while as a jsonb array
-- of intermediate waypoints (NOT including the final destination — see
-- ride_repository.dart's createRide: `stops: waypoints` where waypoints
-- is `points.sublist(1, points.length - 1)`, origin and final destination
-- both excluded). Until now guard_ride_fare() never looked at this column
-- at all — a multi-stop ride cost exactly what a direct ride of the same
-- total distance would cost, by deliberate original design (see that
-- migration's own comment). The app's own UI even told the customer this
-- explicitly: "🛑 مشوار متعدد النقاط ... الأجرة إجمالي كل المراحل" /
-- "the fare covers all legs" (no extra charge).
--
-- Per explicit product-owner request, that's changing: each stop beyond
-- the direct trip now adds a flat, admin-configurable fee
-- (multistop_extra_stop_fee, same _pricing_setting_num mechanism as every
-- other pricing knob — default 10 ج.م, matching the scale of this app's
-- other small flat fees). Added the same place fuel_cost already is (flat
-- additive term, outside the quality-tier/surge multiplier, before the
-- min-fare floor comparison) — not a percentage, so it shouldn't scale
-- with the chosen quality tier.
create or replace function public.guard_ride_fare()
 returns trigger
 language plpgsql
 security definer
 set search_path to 'public', 'extensions'
as $function$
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
  v_tier_pct      numeric;
  v_stop_count    int;
  v_stop_fee      numeric;
begin
  select category, km_per_liter into v_category, v_km_per_liter
    from public.vehicle_rates where id = new.vehicle_model;
  if v_category is null then
    v_category := 'sedan';
  end if;

  v_mult := least(1.35, greatest(0.8, 1 + (coalesce(new.vehicle_year, 2022) - 2021) * 0.035));
  v_fuel_price := public._pricing_setting_num('fuel_price_per_liter', 13.5, 0);

  v_tier_pct := 0;
  if new.airport_quality_tier is not null and new.airport_quality_tier <> 'regular' then
    select price_pct into v_tier_pct
    from public.quality_tiers
    where id = new.airport_quality_tier and is_active;
  end if;
  v_tier_mult := 1 + coalesce(v_tier_pct, 0) / 100;

  v_stop_count := coalesce(jsonb_array_length(new.stops), 0);
  v_stop_fee := v_stop_count * public._pricing_setting_num('multistop_extra_stop_fee', 10, 0);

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

    v_raw := ((v_local_base + v_tiered * v_effrate) * coalesce(v_zone.factor, 1) + coalesce(v_zone.surcharge, 0)) * v_tier_mult + v_fuel_cost + v_stop_fee;
    new.fare := ceil(greatest(v_raw, v_local_min * v_tier_mult) / 5) * 5;

  elsif new.ride_type = 'external' then
    v_effrate := v_rate_external * v_mult;
    v_km := coalesce(new.distance_km, 0);
    v_fuel_cost := case when v_km_per_liter > 0 then (v_km / v_km_per_liter) * v_fuel_price else 0 end;
    v_raw := (v_external_base + v_km * v_effrate) * v_tier_mult + v_fuel_cost + v_stop_fee;
    new.fare := ceil(greatest(v_raw, v_external_min * v_tier_mult) / 5) * 5;
  end if;
  return new;
end;
$function$;
