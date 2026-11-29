-- وصّلها — Admin Intelligence, module 2: Service Quality Analytics.
--
-- Fleet-wide rollup of the scoring functions built in the last three
-- modules (driver_performance_score, driver_responsiveness_score,
-- customer_cancellation_risk — security-199/201/205/206): until now
-- each only existed per-account (an admin had to open one driver or
-- customer profile at a time, or wait for a high-risk alert). This adds
-- the platform-wide view: how many drivers/customers currently sit in
-- each risk tier, the average driver performance score, and basic
-- ride/order completion rates for the selected window — the "Service
-- Quality Analytics" and "Algorithm performance metrics" pieces the
-- spec's Intelligence Center calls for.
--
-- Same admin-password-gated pattern as every other admin_* RPC
-- (admin_analytics_overview, security-109) and purely read-only — no
-- schema change, no write of any kind.
--
-- Driver/customer counts in this dataset are small (a handful of real
-- accounts), so a per-row function call in a loop is cheap; this is
-- explicitly not written to scale to a large fleet without later
-- batching the three scoring queries directly instead of calling the
-- jsonb-returning functions per row — fine for now, flagged here for
-- whoever revisits this once there's real driver/customer volume.
--
-- Safe to re-run.
set search_path = public, extensions;

create or replace function public.admin_service_quality_overview(
  p_admin_phone text,
  p_admin_password text,
  p_days int default 30
) returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_admin record;
  v_cutoff timestamptz;
  v_ride_completed int;
  v_ride_cancelled int;
  v_order_delivered int;
  v_order_cancelled int;
  v_driver_risk jsonb;
  v_customer_risk jsonb;
  v_avg_score numeric;
  v_scored_drivers int;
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

  v_cutoff := now() - (greatest(coalesce(p_days, 30), 1) || ' days')::interval;

  select count(*) filter (where status = 'completed'), count(*) filter (where status = 'cancelled')
    into v_ride_completed, v_ride_cancelled
  from public.rides where created_at >= v_cutoff;

  select count(*) filter (where status = 'delivered'), count(*) filter (where status = 'cancelled')
    into v_order_delivered, v_order_cancelled
  from public.orders where created_at >= v_cutoff;

  select coalesce(jsonb_build_object(
    'low', count(*) filter (where s->>'risk_level' = 'low'),
    'medium', count(*) filter (where s->>'risk_level' = 'medium'),
    'high', count(*) filter (where s->>'risk_level' = 'high'),
    'insufficient_data', count(*) filter (where s->>'reason' = 'insufficient_data')
  ), jsonb_build_object('low', 0, 'medium', 0, 'high', 0, 'insufficient_data', 0))
  into v_driver_risk
  from (
    select public.driver_responsiveness_score(phone) as s
    from public.accounts where role = 'driver'
  ) t;

  select coalesce(jsonb_build_object(
    'low', count(*) filter (where s->>'risk_level' = 'low'),
    'medium', count(*) filter (where s->>'risk_level' = 'medium'),
    'high', count(*) filter (where s->>'risk_level' = 'high'),
    'insufficient_data', count(*) filter (where s->>'reason' = 'insufficient_data')
  ), jsonb_build_object('low', 0, 'medium', 0, 'high', 0, 'insufficient_data', 0))
  into v_customer_risk
  from (
    select public.customer_cancellation_risk(phone) as s
    from public.accounts where role = 'customer'
  ) t;

  select round(avg((s->>'score')::numeric), 1), count(*)
    into v_avg_score, v_scored_drivers
  from (
    select public.driver_performance_score(phone) as s
    from public.accounts where role = 'driver'
  ) t
  where s->>'reason' = 'ok';

  return jsonb_build_object(
    'days', p_days,
    'ride_completion_rate', case when (v_ride_completed + v_ride_cancelled) > 0
      then round(100.0 * v_ride_completed / (v_ride_completed + v_ride_cancelled), 1) else null end,
    'order_completion_rate', case when (v_order_delivered + v_order_cancelled) > 0
      then round(100.0 * v_order_delivered / (v_order_delivered + v_order_cancelled), 1) else null end,
    'driver_risk_distribution', v_driver_risk,
    'customer_risk_distribution', v_customer_risk,
    'avg_driver_performance_score', v_avg_score,
    'scored_driver_count', coalesce(v_scored_drivers, 0)
  );
end;
$$;
grant execute on function public.admin_service_quality_overview(text, text, int) to anon, authenticated;
