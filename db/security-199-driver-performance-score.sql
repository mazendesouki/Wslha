-- وصّلها — Driver Intelligence, module 1: driver_performance_score().
--
-- Deliberately a single, narrow, honest signal for v1: the customer's own
-- driver_rating (public.ratings.driver_rating, 1-5) over the trailing 90
-- days, scaled to 0-100. NOT blended with a cancellation-rate penalty —
-- checked first: rides/orders have no column distinguishing a
-- driver-caused cancellation from a customer-caused one (both just land
-- on status='cancelled'), so penalizing a driver for that would be
-- provably unfair with the data actually available. driver_report_no_show
-- (security-70) is also a legitimate driver action (the customer genuinely
-- didn't show), not a quality defect, so it's excluded from the score too
-- — a later version can revisit this once the schema can actually tell
-- fault apart.
--
-- Configurable via app_settings (same pattern as no_show_grace_minutes,
-- dynamic_pricing_enabled, etc.) rather than hardcoded, per the project's
-- existing convention for admin-tunable thresholds:
--   driver_score_min_ratings — minimum rating count before a score is
--     returned at all (checked live: only 2 drivers currently have ANY
--     ratings, 2-3 each — set to 3, not something stricter, or this would
--     never return a real number yet for anyone).
--   driver_score_lookback_days — how far back ratings count.
--
-- Returns null (not a wrong/fabricated number) below the sample floor —
-- same contract as estimate_eta_minutes() (security-197/198): the caller
-- must treat null as "not enough data yet", never as "zero".
set search_path = public, extensions;

insert into public.app_settings (key, value) values
  ('driver_score_min_ratings', '3'),
  ('driver_score_lookback_days', '90')
on conflict (key) do nothing;

create or replace function public.driver_performance_score(p_driver_phone text)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public'
as $$
declare
  v_min_ratings int;
  v_lookback_days int;
  v_count int;
  v_avg numeric;
  v_score numeric;
begin
  if p_driver_phone is null or p_driver_phone = '' then
    return jsonb_build_object('score', null, 'sample_count', 0, 'reason', 'invalid_phone');
  end if;

  select coalesce((value)::int, 3) into v_min_ratings
  from public.app_settings where key = 'driver_score_min_ratings';
  v_min_ratings := coalesce(v_min_ratings, 3);

  select coalesce((value)::int, 90) into v_lookback_days
  from public.app_settings where key = 'driver_score_lookback_days';
  v_lookback_days := coalesce(v_lookback_days, 90);

  select count(*), avg(driver_rating)
  into v_count, v_avg
  from public.ratings
  where driver_phone = p_driver_phone
    and driver_rating is not null
    and driver_rating between 1 and 5
    and created_at > now() - (v_lookback_days || ' days')::interval;

  if v_count is null or v_count < v_min_ratings then
    return jsonb_build_object('score', null, 'sample_count', coalesce(v_count, 0), 'reason', 'insufficient_data');
  end if;

  v_score := round(((v_avg - 1) / 4 * 100)::numeric, 1);
  return jsonb_build_object('score', v_score, 'sample_count', v_count, 'reason', 'ok');
end;
$$;

grant execute on function public.driver_performance_score(text) to anon, authenticated;
