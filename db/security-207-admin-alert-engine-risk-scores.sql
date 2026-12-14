-- وصّلها — Admin Intelligence, module 1: Admin Alert Engine extension —
-- surface high-risk drivers/customers automatically.
--
-- The existing admin_alerts/check_cancellation_rate_alert machinery
-- (security-104) only watches the platform-wide cancellation rate — an
-- admin has no way to learn that one specific driver has gone
-- persistently unresponsive (security-205) or one specific customer has
-- a high post-acceptance ride cancellation rate (security-206) short of
-- manually opening every single account's profile page. Both of those
-- scoring functions already exist and are already verified against real
-- data; this migration only adds the missing "someone should look at
-- this" step on top of them — it does not change either score, and it
-- does not take any action against the flagged account (no suspension,
-- no wallet change, no dispatch change). Purely an admin notification.
--
-- Per-account cooldown reuses the reference_type/reference_id columns
-- security-145 already added to admin_alerts for exactly this purpose
-- (so a stuck ride keeps alerting after cooldown until someone handles
-- it, without spamming every cycle) — no new column needed here.
--
-- Safe to re-run.
set search_path = public, extensions;

insert into public.app_settings (key, value) values
  ('alert_driver_risk_enabled', 'true'),
  ('alert_driver_risk_cooldown_hours', '24'),
  ('alert_customer_risk_enabled', 'true'),
  ('alert_customer_risk_cooldown_hours', '24')
on conflict (key) do nothing;

create or replace function public.check_driver_risk_alerts()
returns void
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $$
declare
  v_enabled boolean;
  v_cooldown_hours int;
  r record;
  v_score jsonb;
  v_last timestamptz;
begin
  select coalesce((value)::boolean, true) into v_enabled
  from public.app_settings where key = 'alert_driver_risk_enabled';
  if not coalesce(v_enabled, true) then return; end if;

  select coalesce((value)::int, 24) into v_cooldown_hours
  from public.app_settings where key = 'alert_driver_risk_cooldown_hours';
  v_cooldown_hours := coalesce(v_cooldown_hours, 24);

  for r in select phone, name from public.accounts where role = 'driver' loop
    v_score := public.driver_responsiveness_score(r.phone);
    if (v_score ->> 'reason') <> 'ok' or (v_score ->> 'risk_level') <> 'high' then
      continue;
    end if;

    select max(created_at) into v_last
    from public.admin_alerts
    where alert_type = 'driver_risk_high' and reference_type = 'driver' and reference_id = r.phone;

    if v_last is not null and v_last > now() - (v_cooldown_hours || ' hours')::interval then
      continue;
    end if;

    insert into public.admin_alerts (alert_type, message, metric_value, threshold, sample_size, reference_type, reference_id)
    values (
      'driver_risk_high',
      'السائق ' || coalesce(r.name, r.phone) || ' (' || r.phone || ') — معدل قبول العروض منخفض: ' || (v_score ->> 'accept_rate') || '%',
      (v_score ->> 'accept_rate')::numeric,
      null,
      (v_score ->> 'sample_count')::int,
      'driver',
      r.phone
    );
  end loop;
end;
$$;

create or replace function public.check_customer_cancellation_alerts()
returns void
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $$
declare
  v_enabled boolean;
  v_cooldown_hours int;
  r record;
  v_score jsonb;
  v_last timestamptz;
begin
  select coalesce((value)::boolean, true) into v_enabled
  from public.app_settings where key = 'alert_customer_risk_enabled';
  if not coalesce(v_enabled, true) then return; end if;

  select coalesce((value)::int, 24) into v_cooldown_hours
  from public.app_settings where key = 'alert_customer_risk_cooldown_hours';
  v_cooldown_hours := coalesce(v_cooldown_hours, 24);

  for r in select phone, name from public.accounts where role = 'customer' loop
    v_score := public.customer_cancellation_risk(r.phone);
    if (v_score ->> 'reason') <> 'ok' or (v_score ->> 'risk_level') <> 'high' then
      continue;
    end if;

    select max(created_at) into v_last
    from public.admin_alerts
    where alert_type = 'customer_cancellation_high' and reference_type = 'customer' and reference_id = r.phone;

    if v_last is not null and v_last > now() - (v_cooldown_hours || ' hours')::interval then
      continue;
    end if;

    insert into public.admin_alerts (alert_type, message, metric_value, threshold, sample_size, reference_type, reference_id)
    values (
      'customer_cancellation_high',
      'العميل ' || coalesce(r.name, r.phone) || ' (' || r.phone || ') — نسبة إلغاء بعد قبول السائق مرتفعة: ' || (v_score ->> 'cancel_rate') || '%',
      (v_score ->> 'cancel_rate')::numeric,
      null,
      (v_score ->> 'sample_count')::int,
      'customer',
      r.phone
    );
  end loop;
end;
$$;

-- Daily is plenty — these scores move slowly (180-day lookback) and the
-- existing daily admin cron jobs run at 08:00/09:00/10:00/11:00 UTC, so
-- 12:00/12:05 avoids piling onto any of them.
select cron.unschedule(jobid) from cron.job where jobname = 'check-driver-risk-alerts';
select cron.schedule('check-driver-risk-alerts', '0 12 * * *', $$select public.check_driver_risk_alerts();$$);

select cron.unschedule(jobid) from cron.job where jobname = 'check-customer-cancellation-alerts';
select cron.schedule('check-customer-cancellation-alerts', '5 12 * * *', $$select public.check_customer_cancellation_alerts();$$);
