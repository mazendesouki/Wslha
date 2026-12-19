-- architecture-audit-2026-12-17.md §6.3/Phase 2.
--
-- Extracts guard_ride_fare()'s fare math into a pure, side-effect-free
-- function (compute_ride_fare), has guard_ride_fare() call it instead of
-- inlining the formula a second time, and exposes it to clients as a
-- read-only preview RPC (preview_ride_fare) -- so a future Flutter/web
-- change can call one canonical implementation for a fare preview instead
-- of maintaining separate Dart/TS ports of the pricing formula (the exact
-- "client preview vs. server truth" drift class documented in
-- fare_calculator.dart's own comments, and already observed once in
-- production).
--
-- Already applied directly to the live project via the Supabase MCP server
-- (this file is the tracked-history record, matching this repo's existing
-- convention for every other db/security-*.sql migration). Before
-- deploying, compute_ride_fare() was verified to be a byte-for-byte
-- faithful extraction of the *live* guard_ride_fare() body (pulled via
-- pg_get_functiondef, not from any migration file) by:
--   1. Replaying 15 recent 'local' rides and 10 recent 'external' rides
--      through compute_ride_fare() and comparing to their stored fare --
--      most matched exactly; the few that didn't were all rides using
--      admin-configurable quality-tier pricing, confirmed to be pricing
--      *settings drift since those rides were created*, not a logic bug.
--   2. Proving that conclusively: creating a temp table with ONLY
--      guard_ride_fare() attached as a trigger (bypassing every unrelated
--      business-rule trigger on the real rides table), inserting rows with
--      the exact inputs from two of the mismatching historical rides (one
--      'local', one 'external'), and confirming the *live* trigger's own
--      output matched compute_ride_fare()'s output exactly in both cases
--      -- proving the mismatches were settings drift, not extraction bugs.
--   3. Re-running the same check immediately after guard_ride_fare() was
--      updated to call compute_ride_fare(), confirming identical output.
-- No application behavior changes for existing ride types; airport rides
-- (which already have no server-side fare recompute) are unaffected.

create or replace function public.compute_ride_fare(
  p_vehicle_model text,
  p_vehicle_year int,
  p_ride_type text,
  p_distance_km double precision,
  p_to_area text,
  p_stops jsonb,
  p_airport_quality_tier text
) returns numeric
language plpgsql
stable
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
  v_fare          numeric;
begin
  select category, km_per_liter into v_category, v_km_per_liter
    from public.vehicle_rates where id = p_vehicle_model;
  if v_category is null then
    v_category := 'sedan';
  end if;

  v_mult := least(1.35, greatest(0.8, 1 + (coalesce(p_vehicle_year, 2022) - 2021) * 0.035));
  v_fuel_price := public._pricing_setting_num('fuel_price_per_liter', 13.5, 0);

  v_tier_pct := 0;
  if p_airport_quality_tier is not null and p_airport_quality_tier <> 'regular' then
    select price_pct into v_tier_pct
    from public.quality_tiers
    where id = p_airport_quality_tier and is_active;
  end if;
  v_tier_mult := 1 + coalesce(v_tier_pct, 0) / 100;

  v_stop_count := coalesce(jsonb_array_length(p_stops), 0);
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

  if p_ride_type is null or p_ride_type = 'local' then
    v_effrate := v_rate_local * v_mult;

    v_km := coalesce(p_distance_km, 0);
    v_tiered := least(v_km, 3) * 1.15
              + least(greatest(v_km - 3, 0), 7) * 1.0
              + greatest(v_km - 10, 0) * 0.9;

    select * into v_zone from public.fare_zones z
     where p_to_area is not null and exists (
       select 1 from unnest(z.keywords) k where p_to_area ilike '%' || k || '%'
     )
     limit 1;

    v_fuel_cost := case when v_km_per_liter > 0 then (v_km / v_km_per_liter) * v_fuel_price else 0 end;

    v_raw := ((v_local_base + v_tiered * v_effrate) * coalesce(v_zone.factor, 1) + coalesce(v_zone.surcharge, 0)) * v_tier_mult + v_fuel_cost + v_stop_fee;
    v_fare := ceil(greatest(v_raw, v_local_min * v_tier_mult) / 5) * 5;

  elsif p_ride_type = 'external' then
    v_effrate := v_rate_external * v_mult;
    v_km := coalesce(p_distance_km, 0);
    v_fuel_cost := case when v_km_per_liter > 0 then (v_km / v_km_per_liter) * v_fuel_price else 0 end;
    v_raw := (v_external_base + v_km * v_effrate) * v_tier_mult + v_fuel_cost + v_stop_fee;
    v_fare := ceil(greatest(v_raw, v_external_min * v_tier_mult) / 5) * 5;
  else
    return null;
  end if;

  return v_fare;
end;
$function$;

revoke all on function public.compute_ride_fare(text, int, text, double precision, text, jsonb, text) from public;
grant execute on function public.compute_ride_fare(text, int, text, double precision, text, jsonb, text) to anon, authenticated;

-- guard_ride_fare() now delegates to compute_ride_fare() instead of
-- inlining the same formula a second time. Same branches as before
-- (null/'local'/'external' computed; anything else, e.g. 'airport', left
-- untouched exactly as before).
create or replace function public.guard_ride_fare()
returns trigger
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
begin
  if new.ride_type is null or new.ride_type in ('local', 'external') then
    new.fare := public.compute_ride_fare(
      new.vehicle_model,
      new.vehicle_year,
      new.ride_type,
      new.distance_km,
      new.to_area,
      new.stops,
      new.airport_quality_tier
    );
  end if;
  return new;
end;
$function$;

-- Read-only client-facing preview over the same computation.
create or replace function public.preview_ride_fare(
  p_vehicle_model text,
  p_vehicle_year int,
  p_ride_type text,
  p_distance_km double precision,
  p_to_area text,
  p_stops jsonb default '[]'::jsonb,
  p_airport_quality_tier text default null
) returns numeric
language sql
stable
security definer
set search_path to 'public', 'extensions'
as $function$
  select public.compute_ride_fare(p_vehicle_model, p_vehicle_year, p_ride_type, p_distance_km, p_to_area, p_stops, p_airport_quality_tier);
$function$;

revoke all on function public.preview_ride_fare(text, int, text, double precision, text, jsonb, text) from public;
grant execute on function public.preview_ride_fare(text, int, text, double precision, text, jsonb, text) to anon, authenticated;
