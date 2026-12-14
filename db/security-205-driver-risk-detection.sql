-- وصّلها — Driver Intelligence, module 3: Driver Risk Detection
-- (Offer Responsiveness), building on the driver_performance_score /
-- quality-aware dispatch pattern (security-199/201/202).
--
-- Signal used: public.dispatch_offers.status, already populated by the
-- existing dispatch flow with no schema change needed — 'accepted',
-- 'rejected' (driver explicitly declined), or 'expired' (offer timed
-- out unanswered, i.e. the driver was online but unresponsive). A
-- driver whose accept rate is persistently low is a real operational
-- risk: being "online" without actually taking offers wastes the
-- quality-aware dispatch pool slot that could have gone to an
-- available driver, and is exactly the kind of risk admins have no
-- current visibility into (confirmed: no cancellation-attribution
-- column exists anywhere in rides/orders, so this dispatch-offer
-- signal is the only reliable per-driver responsiveness data available
-- today).
--
-- Purely additive and read-only — this migration does not touch
-- dispatch_find_and_offer() or any financial/wallet logic, and does
-- not penalize or block any driver by itself. It only computes a score
-- an admin can look at (wired into the admin dashboard's driver
-- profile view as a KPI tile, matching the existing ratings/trips
-- tiles there) and reserves future configurability for rolling it into
-- dispatch ranking the same way driver_performance_score was.
--
-- Same "null means not ready, not zero" contract as every other scored
-- metric in this project: fewer than driver_risk_min_offers samples in
-- the lookback window returns risk_level = null with reason
-- 'insufficient_data', never a fabricated "low risk".
--
-- Lookback window chosen from real data, not guessed (the same mistake
-- was made and fixed twice before, for estimate_eta_minutes and
-- driver_performance_score): dispatch_offers today spans 2026-07-30 to
-- 2026-11-09. A 30-day window would have left even the most active real
-- driver (239 lifetime offers) with only 2 in-window — far below any
-- reasonable minimum sample size. 180 days safely covers the entire
-- real history that exists today, same default already used by
-- driver_performance_score.
insert into public.app_settings (key, value) values
  ('driver_risk_min_offers', '5'),
  ('driver_risk_lookback_days', '180'),
  ('driver_risk_high_max_rate', '40'),
  ('driver_risk_medium_max_rate', '65')
on conflict (key) do nothing;

create or replace function public.driver_responsiveness_score(p_driver_phone text)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public'
as $$
declare
  v_min_offers int;
  v_lookback_days int;
  v_high_max numeric;
  v_medium_max numeric;
  v_total int;
  v_accepted int;
  v_rate numeric;
  v_risk text;
begin
  if p_driver_phone is null or p_driver_phone = '' then
    return jsonb_build_object('accept_rate', null, 'sample_count', 0, 'risk_level', null, 'reason', 'invalid_phone');
  end if;

  select coalesce((value)::int, 5) into v_min_offers
  from public.app_settings where key = 'driver_risk_min_offers';
  v_min_offers := coalesce(v_min_offers, 5);

  select coalesce((value)::int, 180) into v_lookback_days
  from public.app_settings where key = 'driver_risk_lookback_days';
  v_lookback_days := coalesce(v_lookback_days, 180);

  select coalesce((value)::numeric, 40) into v_high_max
  from public.app_settings where key = 'driver_risk_high_max_rate';
  v_high_max := coalesce(v_high_max, 40);

  select coalesce((value)::numeric, 65) into v_medium_max
  from public.app_settings where key = 'driver_risk_medium_max_rate';
  v_medium_max := coalesce(v_medium_max, 65);

  select count(*), count(*) filter (where status = 'accepted')
    into v_total, v_accepted
  from public.dispatch_offers
  where driver_phone = p_driver_phone
    and offered_at > now() - (v_lookback_days || ' days')::interval
    and status in ('accepted', 'rejected', 'expired');

  if v_total is null or v_total < v_min_offers then
    return jsonb_build_object('accept_rate', null, 'sample_count', coalesce(v_total, 0), 'risk_level', null, 'reason', 'insufficient_data');
  end if;

  v_rate := round((v_accepted::numeric / v_total * 100)::numeric, 1);
  v_risk := case
    when v_rate < v_high_max then 'high'
    when v_rate < v_medium_max then 'medium'
    else 'low'
  end;

  return jsonb_build_object('accept_rate', v_rate, 'sample_count', v_total, 'risk_level', v_risk, 'reason', 'ok');
end;
$$;
