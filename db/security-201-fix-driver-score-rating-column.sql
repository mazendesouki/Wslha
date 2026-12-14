-- Fixes a real bug in driver_performance_score() (security-199): it read
-- `ratings.driver_rating`, which turns out to be a near-dead legacy
-- column — only 5 rows total, all from a narrow Aug-Oct window. The
-- actively-used system (confirmed live, 44 real rows for the one driver
-- with volume, spanning Jul-Nov) is the generic `rating` column with
-- `rated_by` distinguishing direction: 'customer' rows are a customer
-- rating the driver, 'driver' rows are the driver rating the customer —
-- same bidirectional pattern driver_profile_screen.dart's own
-- _recomputeRatings() already uses to show a driver their own average.
-- This function was quietly scoring off the wrong, nearly-empty column
-- since the moment it was written; fixing before any UI ever wired to it.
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

  select coalesce((value)::int, 180) into v_lookback_days
  from public.app_settings where key = 'driver_score_lookback_days';
  v_lookback_days := coalesce(v_lookback_days, 180);

  select count(*), avg(rating)
  into v_count, v_avg
  from public.ratings
  where driver_phone = p_driver_phone
    and rated_by = 'customer'
    and rating is not null
    and rating between 1 and 5
    and created_at > now() - (v_lookback_days || ' days')::interval;

  if v_count is null or v_count < v_min_ratings then
    return jsonb_build_object('score', null, 'sample_count', coalesce(v_count, 0), 'reason', 'insufficient_data');
  end if;

  v_score := round(((v_avg - 1) / 4 * 100)::numeric, 1);
  return jsonb_build_object('score', v_score, 'sample_count', v_count, 'reason', 'ok');
end;
$$;
