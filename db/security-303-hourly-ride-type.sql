-- Hourly ("سائق تحت الطلب") reuses the existing unified rides table/
-- dispatch/accept/complete pipeline instead of a parallel system — same as
-- courier (security-300/301). The driver-stays-with-customer model needs
-- NO new state machine: driver_update_ride_status()/completeRide() are
-- already ride_type-agnostic with no geofence/destination check, so the
-- driver ends an hourly ride with the exact same "end trip" action as any
-- other ride, whenever the customer's time is up (or they choose to end
-- early). Only new data needed: how many hours were booked, to compute a
-- flat per-hour-by-vehicle-category fare (no distance/zone/fuel terms --
-- the marketing copy promises "سعر ثابت للساعة", a fixed hourly price).

alter table public.rides add column if not exists hours_booked integer;
comment on column public.rides.hours_booked is 'Hourly only: how many hours were booked, drives the flat per-hour fare.';

-- compute_ride_fare() needs a new trailing param for hours_booked. A
-- different parameter list is a NEW overload to Postgres, not a
-- replacement of the old one (even with a DEFAULT on the new param) --
-- see security-302's postmortem on create_ride_idempotent. Drop the old
-- 8-param signature explicitly in the same migration that introduces the
-- 9-param one, so there is never a window with both alive.
drop function if exists public.compute_ride_fare(
  text, integer, text, double precision, text, jsonb, text, numeric
);

create or replace function public.compute_ride_fare(
  p_vehicle_model text,
  p_vehicle_year integer,
  p_ride_type text,
  p_distance_km double precision,
  p_to_area text,
  p_stops jsonb,
  p_airport_quality_tier text,
  p_rate_per_km_override numeric default null,
  p_hours_booked integer default null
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
  v_rate_hourly   numeric;
  v_local_base    numeric;
  v_local_min     numeric;
  v_external_base numeric;
  v_external_min  numeric;
  v_tier_mult     numeric;
  v_tier_pct      numeric;
  v_stop_count    int;
  v_stop_fee      numeric;
  v_fare          numeric;
  v_hours         int;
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

  elsif p_ride_type = 'hourly' then
    -- Flat per-hour-by-category rate -- no distance/zone/fuel/tier terms,
    -- matching the "سعر ثابت للساعة" (fixed hourly price) promise. Clamp
    -- defensively even though create_ride_idempotent already rejects an
    -- out-of-range p_hours_booked before this is ever reached.
    v_rate_hourly := case v_category
      when 'suv' then public._pricing_setting_num('hourly_rate_suv', 360, 0)
      when 'van' then public._pricing_setting_num('hourly_rate_van', 420, 0)
      else             public._pricing_setting_num('hourly_rate_sedan', 300, 0)
    end;
    v_hours := greatest(
      public._pricing_setting_num('hourly_min_hours', 2, 1)::int,
      least(public._pricing_setting_num('hourly_max_hours', 12, 1)::int, coalesce(p_hours_booked, 2))
    );
    v_raw := v_hours * v_rate_hourly;
    v_fare := ceil(v_raw / 5) * 5;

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
  if new.ride_type is null or new.ride_type in ('local', 'external', 'courier', 'hourly') then
    new.fare := public.compute_ride_fare(
      new.vehicle_model,
      new.vehicle_year,
      new.ride_type,
      new.distance_km,
      new.to_area,
      new.stops,
      new.airport_quality_tier,
      null,
      new.hours_booked
    );
  end if;
  return new;
end;
$function$;

-- Same overload-replacement caveat as compute_ride_fare() above: drop the
-- old 25-param create_ride_idempotent before creating the 26-param one.
drop function if exists public.create_ride_idempotent(
  uuid, text, text, text, double precision, double precision, text,
  double precision, double precision, double precision, integer, integer,
  integer, text, text, jsonb, boolean, text, timestamp with time zone,
  text, text, integer, text, text, text
);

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
  p_package_desc text default null,
  p_hours_booked integer default null
)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_existing jsonb;
  v_row public.rides%rowtype;
  v_min_hours int;
  v_max_hours int;
begin
  if p_client_request_id is not null then
    select to_jsonb(r) into v_existing from public.rides r where r.client_request_id = p_client_request_id;
    if v_existing is not null then
      return v_existing;
    end if;
  end if;

  if p_ride_type = 'hourly' then
    v_min_hours := public._pricing_setting_num('hourly_min_hours', 2, 1)::int;
    v_max_hours := public._pricing_setting_num('hourly_max_hours', 12, 1)::int;
    if p_hours_booked is null or p_hours_booked < v_min_hours or p_hours_booked > v_max_hours then
      raise exception 'invalid_hours_booked: must be between % and %', v_min_hours, v_max_hours;
    end if;
  end if;

  insert into public.rides (
    client_request_id, customer_phone, customer_name,
    from_area, from_lat, from_lng, to_area, to_lat, to_lng,
    distance_km, fare, eta_minutes, passengers, payment, status,
    ride_type, is_negotiable, stops, airport_quality_tier, coupon_code,
    scheduled_at, vehicle_model, vehicle_year,
    recipient_name, recipient_phone, package_desc, hours_booked
  ) values (
    p_client_request_id, p_customer_phone, p_customer_name,
    p_from_area, p_from_lat, p_from_lng, p_to_area, p_to_lat, p_to_lng,
    p_distance_km, p_fare, p_eta_minutes, p_passengers, p_payment,
    case when p_scheduled_at is not null then 'scheduled' else 'pending' end,
    p_ride_type, p_is_negotiable,
    coalesce(p_stops, '[]'::jsonb),
    case when p_quality_tier is not null and p_quality_tier <> 'regular' then p_quality_tier else null end,
    p_coupon_code, p_scheduled_at, p_vehicle_model, p_vehicle_year,
    p_recipient_name, p_recipient_phone, p_package_desc, p_hours_booked
  )
  returning * into v_row;

  return to_jsonb(v_row);
exception
  when unique_violation then
    select to_jsonb(r) into v_existing from public.rides r where r.client_request_id = p_client_request_id;
    return v_existing;
end;
$function$;

-- Hourly gets its own admin kill-switch too (security-301's pattern).
insert into public.service_controls (service_key, label_ar, status)
values ('rides_hourly', '🕐 سائق تحت الطلب', 'on')
on conflict (service_key) do nothing;

create or replace function public._guard_ride_service_control()
returns trigger
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare v_key text;
begin
  v_key := case new.ride_type
    when 'external' then 'rides_external'
    when 'airport'   then 'rides_airport'
    when 'courier'   then 'rides_courier'
    when 'hourly'    then 'rides_hourly'
    else 'rides_local'
  end;
  if not public.is_service_active(v_key) then
    raise exception 'service_unavailable: %', v_key;
  end if;
  return new;
end;
$function$;

-- Pricing defaults matching the published marketing copy (services.astro):
-- "من 300 ج.م/ساعة حسب فئة السيارة" و"حجز من ساعتين لـ12 ساعة".
insert into public.app_settings (key, value) values
  ('hourly_rate_sedan', '300'),
  ('hourly_rate_suv', '360'),
  ('hourly_rate_van', '420'),
  ('hourly_min_hours', '2'),
  ('hourly_max_hours', '12')
on conflict (key) do nothing;
