-- وصّلها — Ride Intelligence, module 5: Demand Prediction (hour-of-day
-- demand heatmap for the admin dashboard).
--
-- Deliberately a plain historical hour-of-day histogram, not a machine-
-- learning forecast — checked real data first: 278 rides + 18 orders
-- total exist today, so splitting further by day-of-week as well would
-- average under 2 rides per cell, far too sparse to mean anything.
-- Hour-of-day alone already shows a real, non-flat pattern (one hour
-- has more than double the rides of most others), so it's the right
-- granularity for what data actually exists — this matches the
-- project's spec explicitly: "Implement AI only where it adds
-- measurable value" / "fallback to deterministic business rules" is
-- the right default here, not a forecasting model with no real
-- training signal behind it.
--
-- Combines completed rides + delivered orders (same combo
-- admin_analytics_overview/security-109 already uses for its revenue/
-- bookings trend) into one per-hour count, labeled low/medium/high
-- relative to the busiest hour in the window, plus the raw sample_size
-- so the admin can judge how much to trust a given bucket rather than
-- the number being presented with false confidence.
--
-- Same admin-password-gated pattern as every other admin_* RPC, purely
-- read-only.
--
-- Default window: 180 days, not admin_analytics_overview's 30 — checked
-- real data before choosing: this project's entire ride/order history
-- only spans ~130 days (earliest 2026-07-14), so a 30 or even 90-day
-- default would quietly drop a third to half of real history and shift
-- the apparent peak hour. 180 days safely covers the whole real
-- history that exists today, same choice already made for every other
-- lookback window in this project (estimate_eta_minutes,
-- driver_performance_score, driver_responsiveness_score,
-- customer_cancellation_risk).
--
-- Safe to re-run.
set search_path = public, extensions;

create or replace function public.admin_demand_heatmap(
  p_admin_phone text,
  p_admin_password text,
  p_days int default 180
) returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_admin record;
  v_cutoff timestamptz;
  v_max_count int;
  v_total int;
  v_peak_hour int;
  v_result jsonb;
begin
  select * into v_admin from public.accounts
   where role = 'admin'
     and phone in (p_admin_phone,
                   case when p_admin_phone like '+20%' then '0'||substr(p_admin_phone,4) else p_admin_phone end,
                   case when p_admin_phone like '0%'   then '+2'||p_admin_phone           else p_admin_phone end)
   limit 1;
  if v_admin.phone is null then return null; end if;
  if v_admin.password is null or v_admin.password <> extensions.crypt(p_admin_password, v_admin.password) then
    return null;
  end if;

  v_cutoff := now() - (greatest(coalesce(p_days, 180), 1) || ' days')::interval;

  with ride_hours as (
    select extract(hour from created_at)::int as hr, count(*) as cnt
    from public.rides
    where status = 'completed' and created_at >= v_cutoff
    group by 1
  ),
  order_hours as (
    select extract(hour from created_at)::int as hr, count(*) as cnt
    from public.orders
    where status = 'delivered' and created_at >= v_cutoff
    group by 1
  ),
  hours as (select generate_series(0, 23) as hr),
  combined as (
    select h.hr,
           coalesce(r.cnt, 0) as ride_count,
           coalesce(o.cnt, 0) as order_count,
           coalesce(r.cnt, 0) + coalesce(o.cnt, 0) as total
    from hours h
    left join ride_hours r on r.hr = h.hr
    left join order_hours o on o.hr = h.hr
  )
  select
    coalesce(jsonb_agg(jsonb_build_object(
      'hour', hr, 'ride_count', ride_count, 'order_count', order_count, 'total', total
    ) order by hr), '[]'::jsonb),
    coalesce(max(total), 0),
    coalesce(sum(total), 0),
    (select hr from combined order by total desc, hr limit 1)
  into v_result, v_max_count, v_total, v_peak_hour
  from combined;

  -- Add the relative level label now that v_max_count is known (jsonb
  -- can't reference a sibling aggregate inline above).
  select coalesce(jsonb_agg(jsonb_build_object(
    'hour', (elem->>'hour')::int,
    'ride_count', (elem->>'ride_count')::int,
    'order_count', (elem->>'order_count')::int,
    'total', (elem->>'total')::int,
    'level', case
      when v_max_count <= 0 then 'none'
      when (elem->>'total')::int >= v_max_count * 0.66 then 'high'
      when (elem->>'total')::int >= v_max_count * 0.33 then 'medium'
      when (elem->>'total')::int > 0 then 'low'
      else 'none'
    end
  ) order by (elem->>'hour')::int), '[]'::jsonb)
  into v_result
  from jsonb_array_elements(v_result) as elem;

  return jsonb_build_object(
    'days', p_days,
    'sample_size', v_total,
    'peak_hour', case when v_total > 0 then v_peak_hour else null end,
    'hours', v_result
  );
end;
$$;
grant execute on function public.admin_demand_heatmap(text, text, int) to anon, authenticated;
