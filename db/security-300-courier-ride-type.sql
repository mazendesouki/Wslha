-- Courier (ride_type='courier') reuses the existing unified rides table/
-- dispatch pipeline instead of a parallel system. Adds the only courier-
-- specific data (who/where the parcel goes to) and wires 'courier' into
-- the fare-computation/recompute path as an alias of 'local' (same
-- tiered-distance formula, same car-only driver pool at accept-time via
-- driver_accept_ride()'s existing vehicle_category gate -- unchanged).

alter table public.rides
  add column if not exists recipient_name text,
  add column if not exists recipient_phone text,
  add column if not exists package_desc text;

comment on column public.rides.recipient_name is 'Courier only: who the parcel is for at the drop-off point.';
comment on column public.rides.recipient_phone is 'Courier only: so the driver can call ahead/on arrival.';
comment on column public.rides.package_desc is 'Courier only: short description of what is being delivered.';

create or replace function public.compute_ride_fare(
  p_vehicle_model text,
  p_vehicle_year integer,
  p_ride_type text,
  p_distance_km double precision,
  p_to_area text,
  p_stops jsonb,
  p_airport_quality_tier text,
  p_rate_per_km_override numeric default null
)
returns numeric
language plpgsql
stable security definer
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

  -- 'courier' reuses the exact 'local' branch -- same tiered-distance
  -- formula, same fuel/zone/tier adjustments. No size-based pricing (the
  -- marketing copy promising that was fixed in src/pages/services.astro).
  if p_ride_type is null or p_ride_type in ('local', 'courier') then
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

create or replace function public.guard_ride_fare()
returns trigger
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
begin
  if new.ride_type is null or new.ride_type in ('local', 'external', 'courier') then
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

-- Adds p_recipient_name/p_recipient_phone/p_package_desc as new trailing
-- optional params. NOTE: see security-302-fix-create-ride-idempotent-
-- overload.sql -- CREATE OR REPLACE does not replace a function whose
-- argument list differs, even when every new param has a DEFAULT; it was
-- left as a second overload until that follow-up migration dropped the
-- old one.
create or replace function public.create_ride_idempotent(
  p_client_request_id uuid,
  p_customer_phone text,
  p_customer_name text,
  p_from_area text,
  p_from_lat double precision,
  p_from_lng double precision,
  p_to_area text,
  p_to_lat double precision,
  p_to_lng double precision,
  p_distance_km double precision,
  p_fare integer,
  p_eta_minutes integer,
  p_passengers integer,
  p_payment text,
  p_ride_type text default 'local',
  p_stops jsonb default null,
  p_is_negotiable boolean default false,
  p_quality_tier text default null,
  p_scheduled_at timestamp with time zone default null,
  p_coupon_code text default null,
  p_vehicle_model text default null,
  p_vehicle_year integer default null,
  p_recipient_name text default null,
  p_recipient_phone text default null,
  p_package_desc text default null
)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_existing jsonb;
  v_row public.rides%rowtype;
begin
  if p_client_request_id is not null then
    select to_jsonb(r) into v_existing from public.rides r where r.client_request_id = p_client_request_id;
    if v_existing is not null then
      return v_existing;
    end if;
  end if;

  insert into public.rides (
    client_request_id, customer_phone, customer_name,
    from_area, from_lat, from_lng, to_area, to_lat, to_lng,
    distance_km, fare, eta_minutes, passengers, payment, status,
    ride_type, is_negotiable, stops, airport_quality_tier, coupon_code,
    scheduled_at, vehicle_model, vehicle_year,
    recipient_name, recipient_phone, package_desc
  ) values (
    p_client_request_id, p_customer_phone, p_customer_name,
    p_from_area, p_from_lat, p_from_lng, p_to_area, p_to_lat, p_to_lng,
    p_distance_km, p_fare, p_eta_minutes, p_passengers, p_payment,
    case when p_scheduled_at is not null then 'scheduled' else 'pending' end,
    p_ride_type, p_is_negotiable,
    coalesce(p_stops, '[]'::jsonb),
    case when p_quality_tier is not null and p_quality_tier <> 'regular' then p_quality_tier else null end,
    p_coupon_code, p_scheduled_at, p_vehicle_model, p_vehicle_year,
    p_recipient_name, p_recipient_phone, p_package_desc
  )
  returning * into v_row;

  return to_jsonb(v_row);
exception
  when unique_violation then
    select to_jsonb(r) into v_existing from public.rides r where r.client_request_id = p_client_request_id;
    return v_existing;
end;
$function$;
