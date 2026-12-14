-- وصّلها — Push notifications for ride cancellation (db/security-247/248),
-- per explicit product-owner request: "the driver is notified that the
-- cancellation fee is added [...] paid by the customer, as well as the
-- customer is informed that the cancellation fee has been deducted from
-- the driver." Neither side previously got any notification at all when
-- a ride was cancelled — the only feedback was an in-app toast shown to
-- whoever tapped cancel, nothing reaching the other party.
--
--   - Customer cancels, fee charged -> driver gets a compensation push.
--   - Driver cancels (always, fee or not) -> customer gets a "ride
--     reassigned" push, mentioning the fee only when one was charged —
--     the customer needs to know their ride is being reassigned
--     regardless of whether a fee happened to apply.
-- Same send-push edge function + _push_trigger_secret() pattern already
-- used by escalate_cash_reminders/mark_ride_arrived etc.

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
  v_cap_count int;
  v_cap_days int;
  v_free_used int;
  v_log_id text;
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

    v_cap_count := public._pricing_setting_num('cancellation_free_cap_count', 3, 0)::int;
    v_cap_days  := public._pricing_setting_num('cancellation_free_cap_days', 30, 1)::int;

    select count(*) into v_free_used
    from public.ride_customer_cancellations
    where customer_phone = v_ride.customer_phone
      and fee_charged = false
      and created_at > now() - (v_cap_days || ' days')::interval;

    if v_elapsed_minutes > v_grace or v_free_used >= v_cap_count then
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

      begin
        perform net.http_post(
          url     := 'https://vtikgyiopkjnrwlqnmfx.supabase.co/functions/v1/send-push',
          headers := jsonb_build_object('Content-Type','application/json','x-push-secret', public._push_trigger_secret(),
                                         'apikey','sb_publishable_PLSnpvCT-sAyUMtymNgTwA_QmL2suw4'),
          body    := jsonb_build_object(
            'phone', v_ride.driver_phone,
            'title', '💰 تعويض إلغاء رحلة',
            'body',  'العميل ألغى الرحلة بعد قبولك — تم إضافة ' || v_fee || ' ج.م لمحفظتك كتعويض',
            'url',   '/driver-dashboard', 'tag', 'wslha-cancel-comp-' || p_ride_id::text,
            'type',  'cancellation_compensation', 'channel', 'wslha_rides'
          )
        );
      exception when others then
        null; -- never let a push failure block the cancellation itself
      end;
    end if;

    v_log_id := 'rcc-' || extract(epoch from now())::bigint || '-' || substr(md5(random()::text), 1, 6);
    insert into public.ride_customer_cancellations (id, ride_id, customer_phone, reason, fee_charged, fee_amount, created_at)
    values (v_log_id, p_ride_id, v_ride.customer_phone, p_reason, v_fee_charged, case when v_fee_charged then v_fee else null end, now());
  end if;

  update public.rides
     set status = 'cancelled', cancel_reason = p_reason, cancelled_by = 'customer'
   where id = p_ride_id;

  return jsonb_build_object('fee_charged', v_fee_charged, 'fee_amount', case when v_fee_charged then v_fee else 0 end);
end;
$function$;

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
  v_cap_count int;
  v_cap_days int;
  v_free_used int;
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

  v_cap_count := public._pricing_setting_num('cancellation_free_cap_count', 3, 0)::int;
  v_cap_days  := public._pricing_setting_num('cancellation_free_cap_days', 30, 1)::int;

  select count(*) into v_free_used
  from public.ride_driver_cancellations
  where driver_phone = p_driver_phone
    and fee_charged = false
    and created_at > now() - (v_cap_days || ' days')::interval;

  if v_elapsed_minutes > v_grace or v_free_used >= v_cap_count then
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

  begin
    perform net.http_post(
      url     := 'https://vtikgyiopkjnrwlqnmfx.supabase.co/functions/v1/send-push',
      headers := jsonb_build_object('Content-Type','application/json','x-push-secret', public._push_trigger_secret(),
                                     'apikey','sb_publishable_PLSnpvCT-sAyUMtymNgTwA_QmL2suw4'),
      body    := jsonb_build_object(
        'phone', v_ride.customer_phone,
        'title', '🔄 السائق ألغى الرحلة',
        'body',  case when v_fee_charged
                   then 'السائق ألغى الرحلة بعد القبول — جارِ البحث عن سائق تاني (وتم خصم غرامة إلغاء منه)'
                   else 'السائق ألغى الرحلة بعد القبول — جارِ البحث عن سائق تاني'
                 end,
        'url',   '/rides', 'tag', 'wslha-driver-cancel-' || p_ride_id::text,
        'type',  'driver_cancelled_ride', 'channel', 'wslha_rides'
      )
    );
  exception when others then
    null;
  end;

  return jsonb_build_object('fee_charged', v_fee_charged, 'fee_amount', case when v_fee_charged then v_fee else 0 end, 'reassigned', true);
end;
$function$;
