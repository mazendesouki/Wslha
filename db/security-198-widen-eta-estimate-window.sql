-- Widens estimate_eta_minutes()'s lookback from 60 to 180 days. Checked
-- live: 60 days only yields 3 qualifying completed rides right now (well
-- under the 20-sample floor, so the function would always return null at
-- today's ride volume) vs. 27 at 180 days (just above it, avg ~43.4 km/h —
-- reassuringly close to the existing flat 40 km/h constant it's meant to
-- improve on). Revisit this window downward once ride volume grows enough
-- that 60 days alone clears the sample floor on its own.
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
      and created_at > now() - interval '180 days'
  ) s
  where s.speed_kmh between 5 and 80;

  if v_sample_count is null or v_sample_count < 20 or v_avg_kmh is null or v_avg_kmh <= 0 then
    return null;
  end if;

  return ceil(p_distance_km / v_avg_kmh * 60)::int;
end;
$$;
