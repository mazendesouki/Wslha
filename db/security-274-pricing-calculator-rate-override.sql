-- Adds an optional, preview-only per-km rate override to
-- compute_ride_fare()/preview_ride_fare() (db/security-272), so the admin
-- pricing calculator (src/pages/admin.astro) can let an admin type a
-- hypothetical "what if the per-km rate were X" value and see the real
-- formula's output for it, without saving anything or touching what any
-- real customer is charged.
--
-- Already applied directly to the live project via the Supabase MCP
-- server (matching this repo's existing convention). Two migrations were
-- run; this file documents the final, corrected state:
--
--   1. First attempt: `create or replace function compute_ride_fare(...,
--      p_rate_per_km_override numeric default null)` -- adding a new
--      trailing defaulted parameter to an existing function.
--
--      This was WRONG in a way that only showed up by checking pg_proc
--      afterward: CREATE OR REPLACE FUNCTION can only replace a function
--      with the exact same argument-type list; appending a parameter
--      changes that list, so Postgres silently created a SECOND, distinct
--      overload instead of replacing the first one. guard_ride_fare()'s
--      existing 7-argument call kept resolving to the untouched OLD
--      7-arg overload (exact-arity match beats default-fill), leaving
--      the new 8-arg body as dead, forkable duplicate logic -- exactly
--      the "two diverging pricing implementations" problem Phase 2's
--      extraction (security-272) existed to eliminate.
--
--   2. Fix: dropped both old 7-arg overloads (compute_ride_fare and
--      preview_ride_fare), leaving exactly one function of each name (the
--      8-arg version, override defaulting to null). Confirmed via
--      pg_proc that only one overload of each remains, confirmed grants
--      (anon, authenticated) survived on the surviving functions, and
--      re-verified guard_ride_fare() end-to-end with the session-local
--      temp-table-shadowing technique (a temp table literally named
--      `rides`, only guard_ride_fare() attached, inside a transaction
--      that's rolled back) -- a real INSERT produced fare = 40 for a
--      local/sedan/3km ride, identical to compute_ride_fare()'s own
--      output with no override and identical to the pre-change value,
--      proving zero behavior change for every real ride.
--
-- The override, once correctly wired, replaces v_rate_local/v_rate_external
-- (the per-km rate the real formula would otherwise read from
-- app_settings via _pricing_setting_num) with the caller-supplied value,
-- for that one request only -- nothing is written back to app_settings.

create or replace function public.compute_ride_fare(
  p_vehicle_model text,
  p_vehicle_year int,
  p_ride_type text,
  p_distance_km double precision,
  p_to_area text,
  p_stops jsonb,
  p_airport_quality_tier text,
  p_rate_per_km_override numeric default null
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

  if p_rate_per_km_override is not null then
    v_rate_local := p_rate_per_km_override;
    v_rate_external := p_rate_per_km_override;
  else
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
  end if;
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

revoke all on function public.compute_ride_fare(text, int, text, double precision, text, jsonb, text, numeric) from public;
grant execute on function public.compute_ride_fare(text, int, text, double precision, text, jsonb, text, numeric) to anon, authenticated;

create or replace function public.preview_ride_fare(
  p_vehicle_model text,
  p_vehicle_year int,
  p_ride_type text,
  p_distance_km double precision,
  p_to_area text,
  p_stops jsonb default '[]'::jsonb,
  p_airport_quality_tier text default null,
  p_rate_per_km_override numeric default null
) returns numeric
language sql
stable
security definer
set search_path to 'public', 'extensions'
as $function$
  select public.compute_ride_fare(p_vehicle_model, p_vehicle_year, p_ride_type, p_distance_km, p_to_area, p_stops, p_airport_quality_tier, p_rate_per_km_override);
$function$;

revoke all on function public.preview_ride_fare(text, int, text, double precision, text, jsonb, text, numeric) from public;
grant execute on function public.preview_ride_fare(text, int, text, double precision, text, jsonb, text, numeric) to anon, authenticated;

-- Old 7-arg overloads -- dropped so exactly one signature of each
-- function exists (see explanation above).
drop function if exists public.compute_ride_fare(text, int, text, double precision, text, jsonb, text);
drop function if exists public.preview_ride_fare(text, int, text, double precision, text, jsonb, text);
