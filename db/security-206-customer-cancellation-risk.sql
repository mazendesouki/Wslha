-- وصّلها — Ride Intelligence, module 3: Cancellation Intelligence
-- (customer post-acceptance cancellation risk).
--
-- Audit finding (checked before writing any code, since no cancellation-
-- attribution column exists anywhere in rides/orders — same gap found
-- while building Driver Risk Detection, security-205): rides.accepted_at
-- lets us distinguish two very different kinds of "cancelled" ride that
-- the existing global admin-cancellation-rate alert (security-104) and
-- rides.status alone cannot tell apart —
--   • cancelled BEFORE a driver ever accepted: costs nothing but a
--     dispatch cycle, totally normal customer behavior (115 of 137
--     cancelled rides today).
--   • cancelled AFTER a driver accepted (accepted_at is not null): the
--     driver already committed — drove or started heading to pickup —
--     for nothing. This is the behavior worth flagging (22 of 137 today).
--
-- Real data confirms this is a genuine per-customer pattern, not just
-- global noise: one real customer has 19 post-acceptance cancellations
-- out of 136 accepted rides (14%), consistently over their whole
-- history, while another with a similar ride count has only 1 out of 23
-- (4%) — a flat global rate would never have told these two apart.
--
-- Same pattern as driver_responsiveness_score (security-205): minimum
-- sample size and lookback window are admin-configurable via
-- app_settings, below the sample floor returns risk_level = null with
-- reason 'insufficient_data' rather than a fabricated "low risk", and
-- this migration is purely additive/read-only — it does not touch ride
-- creation, cancellation, or any wallet/financial logic, and does not
-- block or penalize any customer by itself.
--
-- Lookback window: 180 days, chosen the same way as every other window
-- in this project (checked against real data first) — the top repeat
-- canceller's entire 234-ride history already fits inside 180 days, so
-- a tighter window would silently cut off part of a real pattern.
insert into public.app_settings (key, value) values
  ('customer_risk_min_accepted_rides', '5'),
  ('customer_risk_lookback_days', '180'),
  ('customer_risk_high_min_rate', '20'),
  ('customer_risk_medium_min_rate', '8')
on conflict (key) do nothing;

create or replace function public.customer_cancellation_risk(p_customer_phone text)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public'
as $$
declare
  v_min_accepted int;
  v_lookback_days int;
  v_high_min numeric;
  v_medium_min numeric;
  v_total_accepted int;
  v_post_accept_cancels int;
  v_rate numeric;
  v_risk text;
begin
  if p_customer_phone is null or p_customer_phone = '' then
    return jsonb_build_object('cancel_rate', null, 'sample_count', 0, 'risk_level', null, 'reason', 'invalid_phone');
  end if;

  select coalesce((value)::int, 5) into v_min_accepted
  from public.app_settings where key = 'customer_risk_min_accepted_rides';
  v_min_accepted := coalesce(v_min_accepted, 5);

  select coalesce((value)::int, 180) into v_lookback_days
  from public.app_settings where key = 'customer_risk_lookback_days';
  v_lookback_days := coalesce(v_lookback_days, 180);

  select coalesce((value)::numeric, 20) into v_high_min
  from public.app_settings where key = 'customer_risk_high_min_rate';
  v_high_min := coalesce(v_high_min, 20);

  select coalesce((value)::numeric, 8) into v_medium_min
  from public.app_settings where key = 'customer_risk_medium_min_rate';
  v_medium_min := coalesce(v_medium_min, 8);

  select count(*) filter (where accepted_at is not null),
         count(*) filter (where accepted_at is not null and status = 'cancelled')
    into v_total_accepted, v_post_accept_cancels
  from public.rides
  where customer_phone = p_customer_phone
    and created_at > now() - (v_lookback_days || ' days')::interval;

  if v_total_accepted is null or v_total_accepted < v_min_accepted then
    return jsonb_build_object('cancel_rate', null, 'sample_count', coalesce(v_total_accepted, 0), 'risk_level', null, 'reason', 'insufficient_data');
  end if;

  v_rate := round((v_post_accept_cancels::numeric / v_total_accepted * 100)::numeric, 1);
  v_risk := case
    when v_rate >= v_high_min then 'high'
    when v_rate >= v_medium_min then 'medium'
    else 'low'
  end;

  return jsonb_build_object('cancel_rate', v_rate, 'sample_count', v_total_accepted, 'risk_level', v_risk, 'reason', 'ok');
end;
$$;
