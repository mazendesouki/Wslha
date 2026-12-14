-- وصّلها — estimate_eta_minutes(p_distance_km): a smarter fallback for
-- the ride ETA shown at request time, used ONLY when the client's primary
-- source (Google Directions API, live-traffic-aware) fails — no network,
-- quota, ZERO_RESULTS, etc. The existing fallback (fare_calculator.dart's
-- etaMinutes(): straightKm x roadFactor / 40 km/h, a flat constant with no
-- real-world basis) is replaced by this function's real average speed,
-- computed from actually-completed rides' own logged arrived_at ->
-- completed_at duration vs. distance_km — i.e. what driving in this app's
-- actual service area actually takes, not a guessed constant.
--
-- Deliberately ONE global average, not sliced by area/hour: a check
-- before writing this showed only 79 completed rides have both timestamps
-- + distance_km populated, spanning ~4 months — enough for one honest
-- number, not enough to slice further without each bucket being mostly
-- guesswork. Returns null (caller keeps today's flat-constant fallback)
-- below a minimum sample size, so a quiet period or a fresh/low-volume
-- deployment never serves a wild number computed from 2-3 rides.
--
-- SECURITY DEFINER because rides has no anon/authenticated SELECT grant
-- (security-48/173) — same justification as current_surge_multiplier()
-- and dispatch_find_and_offer(): this returns one aggregate number, never
-- a raw row, so there's no PII/row-level exposure risk in bypassing RLS
-- here.
create or replace function public.estimate_eta_minutes(p_distance_km numeric)
returns int
language plpgsql
stable
security definer
set search_path to 'public'
as $$
declare
  v_sample_count int;
  v_avg_kmh numeric;
begin
  if p_distance_km is null or p_distance_km <= 0 then
    return null;
  end if;

  select count(*), avg(s.speed_kmh)
  into v_sample_count, v_avg_kmh
  from (
    select distance_km / (extract(epoch from (completed_at - arrived_at)) / 3600.0) as speed_kmh
    from public.rides
    where status = 'completed'
      and arrived_at is not null
      and completed_at is not null
      and completed_at > arrived_at
      and distance_km > 0
      and created_at > now() - interval '60 days'
  ) s
  -- Clamps out data glitches (e.g. a timestamp logged a few seconds apart
  -- implying an impossible 300 km/h) rather than letting one bad row skew
  -- the whole average.
  where s.speed_kmh between 5 and 80;

  if v_sample_count is null or v_sample_count < 20 or v_avg_kmh is null or v_avg_kmh <= 0 then
    return null;
  end if;

  return ceil(p_distance_km / v_avg_kmh * 60)::int;
end;
$$;

grant execute on function public.estimate_eta_minutes(numeric) to anon, authenticated;
