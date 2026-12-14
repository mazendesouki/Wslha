-- وصّلها — Vehicle quality-tier fare multiplier (clean +15% / ac +25% /
-- modern +35%, restored in an earlier migration) was hardcoded in
-- guard_ride_fare()'s CASE statement — every other pricing knob in this
-- function (local_base_fee, driver_late_fee, etc.) reads from app_settings
-- via _pricing_setting_num, admin-editable with no deploy; this one didn't.
-- Per explicit product-owner request: make it admin-configurable too, same
-- mechanism, same defaults (so nothing changes for existing rides until an
-- admin actually edits a value).
--
-- Scope, confirmed with the product owner: this makes the EXISTING 3 tiers
-- (clean/ac/modern) admin-editable. It does NOT turn this into a fully
-- dynamic tier system — airport_quality_tier stays a plain text column
-- with this CASE statement as the source of truth; adding a genuinely new
-- 4th tier still requires a code change here, not just a panel edit.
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
begin
  select category, km_per_liter into v_category, v_km_per_liter
    from public.vehicle_rates where id = new.vehicle_model;
  if v_category is null then
    v_category := 'sedan';
  end if;

  v_mult := least(1.35, greatest(0.8, 1 + (coalesce(new.vehicle_year, 2022) - 2021) * 0.035));
  v_fuel_price := public._pricing_setting_num('fuel_price_per_liter', 13.5, 0);

  v_tier_mult := case coalesce(new.airport_quality_tier, 'regular')
    when 'ac'     then 1 + public._pricing_setting_num('tier_price_pct_ac', 25, 0) / 100
    when 'clean'  then 1 + public._pricing_setting_num('tier_price_pct_clean', 15, 0) / 100
    when 'modern' then 1 + public._pricing_setting_num('tier_price_pct_modern', 35, 0) / 100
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
  return new;
end;
$function$;
