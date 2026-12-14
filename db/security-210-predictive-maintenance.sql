-- وصّلها — Driver Intelligence, module 4: Predictive Maintenance.
--
-- get_maintenance_due_status() (security-142/144) is reactive: it only
-- tells a driver once they've actually crossed 90% of an interval
-- (due_soon) or the full interval (overdue). This adds the missing
-- forward-looking piece — "at your current driving pace, you'll hit
-- this item's threshold in about N days" — computed from the driver's
-- own odometer history in vehicle_service_logs, so a driver (or the
-- admin) can plan ahead instead of only reacting once already due.
--
-- Checked real data first, as always in this project: the one real
-- driver with logged odometer readings (01010785167) has 4 entries, but
-- they are NOT reliable for a naive first-reading/last-reading rate —
-- three were logged within the same ~2 minutes (240 → 400 → 10000 km,
-- clearly backlog/typo entries, not real driving) and the odometer then
-- drops to 450 km on the next entry 25 days later. A naive
-- (last_km - first_km) / days_elapsed estimate would therefore compute
-- an absurd or even negative daily rate from this real account.
--
-- driver_daily_km_rate() guards against exactly this: it only uses
-- consecutive-reading pairs that are both (a) at least
-- predictive_maintenance_min_gap_days apart (excludes same-session
-- backlog entries, which is what produced the absurd rates above) and
-- (b) a positive, plausible daily rate (<= predictive_maintenance_
-- max_daily_km, excludes odometer resets/typos). With today's real
-- data this correctly leaves zero usable pairs and returns
-- 'insufficient_data' — a fabricated prediction from bad data would be
-- worse than no prediction, same null-means-not-ready contract as every
-- other scoring function in this project (driver_performance_score,
-- driver_responsiveness_score, customer_cancellation_risk,
-- estimate_eta_minutes).
--
-- Purely additive and read-only: get_maintenance_predictive_status()
-- wraps get_maintenance_due_status() unchanged (same columns, same
-- rows) and only adds two new columns, so it's a strict superset — no
-- existing caller of get_maintenance_due_status is touched by this
-- migration.
--
-- Safe to re-run.
set search_path = public, extensions;

insert into public.app_settings (key, value) values
  ('predictive_maintenance_min_gap_days', '1'),
  ('predictive_maintenance_max_daily_km', '500'),
  ('predictive_maintenance_min_sample_days', '3')
on conflict (key) do nothing;

create or replace function public.driver_daily_km_rate(p_driver_phone text)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public', 'extensions'
as $$
declare
  v_min_gap_days numeric;
  v_max_daily_km numeric;
  v_min_sample_days numeric;
  v_total_km numeric;
  v_total_days numeric;
  v_rate numeric;
begin
  if p_driver_phone is null or p_driver_phone = '' then
    return jsonb_build_object('rate_km_per_day', null, 'sample_days', 0, 'reason', 'invalid_phone');
  end if;

  select coalesce((value)::numeric, 1) into v_min_gap_days
  from public.app_settings where key = 'predictive_maintenance_min_gap_days';
  v_min_gap_days := coalesce(v_min_gap_days, 1);

  select coalesce((value)::numeric, 500) into v_max_daily_km
  from public.app_settings where key = 'predictive_maintenance_max_daily_km';
  v_max_daily_km := coalesce(v_max_daily_km, 500);

  select coalesce((value)::numeric, 3) into v_min_sample_days
  from public.app_settings where key = 'predictive_maintenance_min_sample_days';
  v_min_sample_days := coalesce(v_min_sample_days, 3);

  with readings as (
    select distinct performed_at, odometer_km
    from public.vehicle_service_logs
    where driver_phone in (
            p_driver_phone,
            case when p_driver_phone like '+20%' then '0'||substr(p_driver_phone,4) else p_driver_phone end,
            case when p_driver_phone like '0%'   then '+2'||p_driver_phone           else p_driver_phone end
          )
      and odometer_km is not null
  ),
  deltas as (
    select
      odometer_km - lag(odometer_km) over (order by performed_at) as km_diff,
      extract(epoch from (performed_at - lag(performed_at) over (order by performed_at))) / 86400.0 as days_diff
    from readings
  ),
  valid as (
    select km_diff, days_diff from deltas
    where days_diff is not null
      and days_diff >= v_min_gap_days
      and km_diff > 0
      and (km_diff / days_diff) <= v_max_daily_km
  )
  select sum(km_diff), sum(days_diff) into v_total_km, v_total_days from valid;

  if v_total_days is null or v_total_days < v_min_sample_days or v_total_km is null or v_total_km <= 0 then
    return jsonb_build_object('rate_km_per_day', null, 'sample_days', coalesce(round(v_total_days, 1), 0), 'reason', 'insufficient_data');
  end if;

  v_rate := round((v_total_km / v_total_days)::numeric, 1);
  return jsonb_build_object('rate_km_per_day', v_rate, 'sample_days', round(v_total_days, 1), 'reason', 'ok');
end;
$$;

create or replace function public.get_maintenance_predictive_status(p_driver_phone text)
returns table (
  item_key text, label_ar text, importance text, interval_km numeric, interval_months numeric,
  last_done_at timestamptz, last_done_odometer numeric, current_odometer numeric,
  km_since numeric, status text, predicted_days_until_due numeric, rate_reason text
)
language plpgsql
stable
security definer
set search_path to 'public', 'extensions'
as $$
declare
  v_rate jsonb;
begin
  v_rate := public.driver_daily_km_rate(p_driver_phone);

  return query
    select
      d.item_key, d.label_ar, d.importance, d.interval_km, d.interval_months,
      d.last_done_at, d.last_done_odometer, d.current_odometer, d.km_since, d.status,
      case
        when d.status = 'ok'
         and d.interval_km is not null
         and d.km_since is not null
         and (v_rate ->> 'rate_km_per_day') is not null
         and (v_rate ->> 'rate_km_per_day')::numeric > 0
        then round(greatest(d.interval_km - d.km_since, 0) / (v_rate ->> 'rate_km_per_day')::numeric, 0)
        else null
      end as predicted_days_until_due,
      (v_rate ->> 'reason') as rate_reason
    from public.get_maintenance_due_status(p_driver_phone) d;
end;
$$;
