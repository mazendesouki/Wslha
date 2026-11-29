-- وصّلها — Driver Intelligence, module 5: Driver Availability.
--
-- Real-time "how many drivers are nearby right now" signal for the
-- customer booking a ride — the same supply-side data
-- current_surge_multiplier() (security-62) already reads (online
-- driver_locations rows, fresh within 5 minutes), just surfaced
-- directly to the customer as a transparency/expectation-setting cue
-- (a very common ride-hailing UX pattern) instead of only being used
-- internally to compute surge pricing.
--
-- Deliberately NOT a statistical score — unlike driver_performance_
-- score/driver_responsiveness_score/customer_cancellation_risk, a live
-- headcount has no "insufficient sample" concept: 0 nearby drivers is
-- just as valid and meaningful an answer as 5. No null-contract needed
-- here.
--
-- Distance uses the same point <-> point operator already used
-- throughout dispatch_find_and_offer/current_surge_multiplier (this
-- project has no PostGIS) — a plain degree-distance, converted to a
-- rough km radius via the standard ~111 km/degree approximation. Fine
-- for a coarse "nearby" indicator; not meant to be precise to the
-- meter.
--
-- Purely additive and read-only.
set search_path = public, extensions;

insert into public.app_settings (key, value) values
  ('driver_availability_radius_km', '5'),
  ('driver_availability_medium_min', '3'),
  ('driver_availability_high_min', '6')
on conflict (key) do nothing;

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
