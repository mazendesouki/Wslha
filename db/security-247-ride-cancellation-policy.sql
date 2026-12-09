-- وصّلها — Ride cancellation policy: fees + reasons for both sides, plus a
-- driver-cancel path that didn't exist at all before this migration.
--
-- Before this: customer_cancel_ride had zero fee/reason logic, and there
-- was no driver_cancel_ride function whatsoever — once a driver accepted a
-- ride, the ONLY way to back out was never actually built; the only
-- related path was driver_report_no_show (customer literally never shows
-- up at pickup), which is unrelated and untouched here.
--
-- Policy agreed with the product owner (2026-12-09):
--   - Cancelling before a driver accepts (status='pending'): always free.
--   - Cancelling after acceptance, within `ride_cancel_grace_minutes` of
--     accepted_at: free (driver hasn't gone far / customer just changed
--     their mind right away).
--   - After that grace period: a flat fee (`ride_cancel_fee`) is charged.
--     Customer-cancels: debited from the customer, credited to the driver
--     (same two-sided pattern as driver_report_no_show — the driver was
--     already committed/driving). Driver-cancels: debited from the driver,
--     credited to the platform (`driver_ride_cancel_fee`) — the ride gets
--     re-dispatched instead of cancelled outright, so the customer isn't
--     harmed and doesn't need compensating.
--   - Driver cancellation releases the ride back to pending/undispatched
--     (clears driver_phone/driver_name/accepted_at) rather than cancelling
--     it, so the customer doesn't have to rebook from scratch.
--   - Both sides log a reason (free text from a fixed picker in the UI).
--
-- All amounts/grace periods are app_settings-driven (_pricing_setting_num,
-- same mechanism as mark_ride_arrived/driver_update_ride_status/
-- driver_report_no_show) — tunable from the admin side with no app update.

alter table public.rides
  add column if not exists cancel_reason text,
  add column if not exists cancelled_by text;

-- Driver-initiated cancellations don't set rides.status='cancelled' (the
-- ride is re-dispatched, not ended), so they can't be tracked via the
-- rides table itself the way customer_cancellation_risk tracks customers.
-- This is a dedicated log, written to on every driver cancel/reassign.
create table if not exists public.ride_driver_cancellations (
  id text primary key,
  ride_id uuid not null references public.rides(id),
  driver_phone text not null,
  reason text,
  fee_charged boolean not null default false,
  fee_amount numeric,
  created_at timestamptz not null default now()
);
create index if not exists idx_ride_driver_cancellations_phone
  on public.ride_driver_cancellations(driver_phone, created_at desc);

revoke all on public.ride_driver_cancellations from anon, authenticated;

-- customer_cancel_ride's return type changes from boolean to jsonb (so the
-- caller can show "cancelled, 15 ج.م fee applied" vs a plain success toast)
-- and gains a p_reason param — both require a drop-then-recreate, not a
-- plain CREATE OR REPLACE.
drop function if exists public.customer_cancel_ride(uuid, text);

create or replace function public.customer_cancel_ride(p_ride_id uuid, p_customer_phone text, p_reason text default null)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public', 'extensions'
as $function$
declare
  v_ride record;
  v_grace int;
  v_fee numeric;
  v_elapsed_minutes int;
  v_fee_charged boolean := false;
begin
  select * into v_ride from public.rides where id = p_ride_id for update;
  if v_ride.id is null then raise exception 'ride_not_found'; end if;

  if v_ride.customer_phone not in (
       p_customer_phone,
       case when p_customer_phone like '+20%' then '0'||substr(p_customer_phone,4) else p_customer_phone end,
       case when p_customer_phone like '0%'   then '+2'||p_customer_phone           else p_customer_phone end
     ) then
    raise exception 'not_your_ride';
  end if;

  if v_ride.status not in ('pending', 'accepted', 'arrived') then
    raise exception 'cannot_cancel_now';
  end if;

  if v_ride.status in ('accepted', 'arrived') and v_ride.driver_phone is not null then
    v_grace := public._pricing_setting_num('ride_cancel_grace_minutes', 2, 0)::int;
    v_elapsed_minutes := case
      when v_ride.accepted_at is null then 0
      else greatest(0, floor(extract(epoch from (now() - v_ride.accepted_at)) / 60))::int
    end;

    if v_elapsed_minutes > v_grace then
      v_fee := public._pricing_setting_num('ride_cancel_fee', 15, 0);
      v_fee_charged := true;

      perform public.add_wallet_balance(v_ride.customer_phone, -v_fee);
      insert into public.wallet_transactions (id, phone, amount, type, reference_id, note, created_at)
      values (
        'wtx-cancel-cust-' || extract(epoch from now())::bigint || '-' || substr(md5(random()::text), 1, 6),
        v_ride.customer_phone, -v_fee, 'cancellation_penalty', p_ride_id::text,
        'رسوم إلغاء بعد قبول السائق', now()
      );

      perform public.add_wallet_balance(v_ride.driver_phone, v_fee);
      insert into public.wallet_transactions (id, phone, amount, type, reference_id, note, created_at)
      values (
        'wtx-cancel-drv-' || extract(epoch from now())::bigint || '-' || substr(md5(random()::text), 1, 6),
        v_ride.driver_phone, v_fee, 'cancellation_compensation', p_ride_id::text,
        'تعويض إلغاء — العميل ألغى بعد القبول', now()
      );
    end if;
  end if;

  update public.rides
     set status = 'cancelled', cancel_reason = p_reason, cancelled_by = 'customer'
   where id = p_ride_id;

  return jsonb_build_object('fee_charged', v_fee_charged, 'fee_amount', case when v_fee_charged then v_fee else 0 end);
end;
$function$;

-- New: driver cancelling an already-accepted ride. Re-dispatches rather
-- than cancelling outright (see header note).
create or replace function public.driver_cancel_ride(p_ride_id uuid, p_driver_phone text, p_reason text default null)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public', 'extensions'
as $function$
declare
  v_ride record;
  v_grace int;
  v_fee numeric;
  v_elapsed_minutes int;
  v_fee_charged boolean := false;
  v_log_id text;
begin
  select * into v_ride from public.rides where id = p_ride_id for update;
  if v_ride.id is null then raise exception 'ride_not_found'; end if;
  if v_ride.driver_phone is distinct from p_driver_phone then raise exception 'not_your_ride'; end if;
  if v_ride.status not in ('accepted', 'arrived') then raise exception 'cannot_cancel_now'; end if;

  v_grace := public._pricing_setting_num('driver_ride_cancel_grace_minutes', 2, 0)::int;
  v_elapsed_minutes := case
    when v_ride.accepted_at is null then 0
    else greatest(0, floor(extract(epoch from (now() - v_ride.accepted_at)) / 60))::int
  end;

  if v_elapsed_minutes > v_grace then
    v_fee := public._pricing_setting_num('driver_ride_cancel_fee', 15, 0);
    v_fee_charged := true;

    perform public.add_wallet_balance(p_driver_phone, -v_fee);
    insert into public.wallet_transactions (id, phone, amount, type, reference_id, note, created_at)
    values (
      'wtx-dcancel-' || extract(epoch from now())::bigint || '-' || substr(md5(random()::text), 1, 6),
      p_driver_phone, -v_fee, 'cancellation_penalty', p_ride_id::text,
      'رسوم إلغاء رحلة بعد القبول', now()
    );

    perform public.add_wallet_balance('platform', v_fee);
    insert into public.wallet_transactions (id, phone, amount, type, reference_id, note, created_at)
    values (
      'pcan-' || extract(epoch from now())::bigint || '-' || substr(md5(random()::text), 1, 6),
      'platform', v_fee, 'cancellation_penalty_collected', p_ride_id::text,
      'رسوم إلغاء سائق محصّلة', now()
    );
  end if;

  update public.rides
     set status = 'pending', driver_phone = null, driver_name = null, accepted_at = null
   where id = p_ride_id;

  v_log_id := 'rdc-' || extract(epoch from now())::bigint || '-' || substr(md5(random()::text), 1, 6);
  insert into public.ride_driver_cancellations (id, ride_id, driver_phone, reason, fee_charged, fee_amount, created_at)
  values (v_log_id, p_ride_id, p_driver_phone, p_reason, v_fee_charged, case when v_fee_charged then v_fee else null end, now());

  return jsonb_build_object('fee_charged', v_fee_charged, 'fee_amount', case when v_fee_charged then v_fee else 0 end, 'reassigned', true);
end;
$function$;

-- Driver-side mirror of customer_cancellation_risk. Count-based rather
-- than rate-based: a driver-cancelled ride clears rides.driver_phone on
-- reassignment, so there's no reliable "total rides this driver ever
-- accepted" denominator to compute a rate against — an absolute count
-- over a lookback window is the honest signal available here.
create or replace function public.driver_cancellation_risk(p_driver_phone text)
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
declare
  v_lookback_days int;
  v_high_min int;
  v_medium_min int;
  v_count int;
begin
  if p_driver_phone is null or p_driver_phone = '' then
    return jsonb_build_object('cancel_count', null, 'risk_level', null, 'reason', 'invalid_phone');
  end if;

  select coalesce((value)::int, 30) into v_lookback_days
  from public.app_settings where key = 'driver_risk_cancel_lookback_days';
  v_lookback_days := coalesce(v_lookback_days, 30);

  select coalesce((value)::int, 5) into v_high_min
  from public.app_settings where key = 'driver_risk_cancel_high_min_count';
  v_high_min := coalesce(v_high_min, 5);

  select coalesce((value)::int, 3) into v_medium_min
  from public.app_settings where key = 'driver_risk_cancel_medium_min_count';
  v_medium_min := coalesce(v_medium_min, 3);

  select count(*) into v_count
  from public.ride_driver_cancellations
  where driver_phone = p_driver_phone
    and created_at > now() - (v_lookback_days || ' days')::interval;

  return jsonb_build_object(
    'cancel_count', v_count,
    'lookback_days', v_lookback_days,
    'risk_level', case
      when v_count >= v_high_min then 'high'
      when v_count >= v_medium_min then 'medium'
      else 'low'
    end,
    'reason', 'ok'
  );
end;
$function$;

-- Daily sweep mirroring check_customer_cancellation_alerts.
create or replace function public.check_driver_cancellation_alerts()
 returns void
 language plpgsql
 security definer
 set search_path to 'public', 'extensions'
as $function$
declare
  v_enabled boolean;
  v_cooldown_hours int;
  r record;
  v_score jsonb;
  v_last timestamptz;
begin
  select coalesce((value)::boolean, true) into v_enabled
  from public.app_settings where key = 'alert_driver_cancel_risk_enabled';
  if not coalesce(v_enabled, true) then return; end if;

  select coalesce((value)::int, 24) into v_cooldown_hours
  from public.app_settings where key = 'alert_driver_cancel_risk_cooldown_hours';
  v_cooldown_hours := coalesce(v_cooldown_hours, 24);

  for r in
    select distinct driver_phone
    from public.ride_driver_cancellations
    where created_at > now() - interval '30 days'
  loop
    v_score := public.driver_cancellation_risk(r.driver_phone);
    if (v_score ->> 'reason') <> 'ok' or (v_score ->> 'risk_level') <> 'high' then
      continue;
    end if;

    select max(created_at) into v_last
    from public.admin_alerts
    where alert_type = 'driver_cancellation_high' and reference_type = 'driver' and reference_id = r.driver_phone;

    if v_last is not null and v_last > now() - (v_cooldown_hours || ' hours')::interval then
      continue;
    end if;

    insert into public.admin_alerts (alert_type, message, metric_value, threshold, sample_size, reference_type, reference_id)
    values (
      'driver_cancellation_high',
      'السائق ' || r.driver_phone || ' — عدد إلغاءات بعد القبول مرتفع: ' || (v_score ->> 'cancel_count') || ' خلال ' || (v_score ->> 'lookback_days') || ' يوم',
      (v_score ->> 'cancel_count')::numeric,
      null,
      null,
      'driver',
      r.driver_phone
    );
  end loop;
end;
$function$;

select cron.schedule(
  'check-driver-cancellation-alerts',
  '15 12 * * *',
  $$select public.check_driver_cancellation_alerts();$$
);
