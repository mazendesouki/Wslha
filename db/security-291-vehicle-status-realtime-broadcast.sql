-- Broadcast on 'vehicle-status-updates' whenever an admin action changes a
-- driver's own vehicle/application standing (suspend, reactivate, or
-- approve/reject a brand-new application), so the Flutter driver app can
-- refresh in real time instead of only showing the new state on the next
-- cold start or manual pull. Same realtime.send(...) broadcast-channel
-- pattern security-241 already established for 'wallet-updates' (plain
-- Postgres-side broadcast, not a postgres_changes listener) -- reused here
-- rather than inventing a different mechanism.
--
-- Reported live: the driver app shows nothing when a vehicle is suspended,
-- rejected, or (new applications) rejected outright -- this migration is
-- the server-side half of fixing that; the data itself (status/
-- suspended_at/suspension_reason/rejection_reason) was already fully
-- available via get_my_driver_application, just never rendered or pushed
-- to an already-open app.
--
-- admin_review_application handles both driver and merchant applications
-- in one function -- the broadcast is scoped to the driver branch only,
-- since this is specifically about the driver app's vehicle status.
--
-- Wrapped in the same begin/exception-swallow pattern as the existing push
-- notification calls in admin_suspend_driver_vehicle/
-- admin_reactivate_driver_vehicle: a realtime broadcast is a non-critical
-- side effect and must never block or roll back the actual admin action.
--
-- No signature or return-type changes on any of the three functions, so
-- plain CREATE OR REPLACE (no DROP needed).
--
-- Already applied directly to the live project via the Supabase MCP
-- server. Verified inside a rolled-back transaction that each function's
-- core update logic is untouched (same row-count/exception behavior as
-- before) -- the broadcast call itself can't be meaningfully asserted
-- from SQL alone (it has no observable side effect queryable from the
-- same session), so this was also smoke-tested by calling each function
-- for real against a disposable test row and confirming no exception was
-- raised by the added block.

create or replace function public.admin_suspend_driver_vehicle(
  p_admin_phone text,
  p_admin_password text,
  p_phone text,
  p_reason text
) returns boolean
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare
  v_rows int;
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return false; end if;
  if p_reason is null or trim(p_reason) = '' then
    raise exception 'سبب الإيقاف مطلوب' using errcode = '23514';
  end if;

  update public.driver_applications
     set suspended_at = now(), suspension_reason = trim(p_reason)
   where phone = p_phone and status = 'approved' and suspended_at is null;
  get diagnostics v_rows = row_count;

  if v_rows = 0 then
    raise exception 'مفيش سيارة نشطة بهذا الرقم، أو إنها موقوفة بالفعل' using errcode = '23514';
  end if;

  begin
    perform net.http_post(
      url     := 'https://vtikgyiopkjnrwlqnmfx.supabase.co/functions/v1/send-push',
      headers := jsonb_build_object('Content-Type','application/json','x-push-secret', public._push_trigger_secret(),
                                     'apikey','sb_publishable_PLSnpvCT-sAyUMtymNgTwA_QmL2suw4'),
      body    := jsonb_build_object(
        'phone', p_phone,
        'title', '⏸️ تم إيقاف سيارتك',
        'body',  'تم إيقاف تشغيل سيارتك — السبب: ' || trim(p_reason),
        'url',   '/driver-dashboard',
        'tag',   'wslha-vehicle-suspend-' || p_phone || '-' || extract(epoch from now())::bigint::text
      )
    );
  exception when others then
    null;
  end;

  begin
    perform realtime.send(jsonb_build_object('phone', p_phone), 'update', 'vehicle-status-updates', false);
  exception when others then
    null;
  end;

  return true;
end;
$function$;

create or replace function public.admin_reactivate_driver_vehicle(
  p_admin_phone text,
  p_admin_password text,
  p_phone text
) returns boolean
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare
  v_rows int;
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return false; end if;

  update public.driver_applications
     set suspended_at = null, suspension_reason = null
   where phone = p_phone and status = 'approved' and suspended_at is not null;
  get diagnostics v_rows = row_count;

  if v_rows = 0 then
    raise exception 'مفيش سيارة موقوفة بهذا الرقم' using errcode = '23514';
  end if;

  begin
    perform net.http_post(
      url     := 'https://vtikgyiopkjnrwlqnmfx.supabase.co/functions/v1/send-push',
      headers := jsonb_build_object('Content-Type','application/json','x-push-secret', public._push_trigger_secret(),
                                     'apikey','sb_publishable_PLSnpvCT-sAyUMtymNgTwA_QmL2suw4'),
      body    := jsonb_build_object(
        'phone', p_phone,
        'title', '▶️ تم إعادة تفعيل سيارتك',
        'body',  'تقدر تستقبل طلبات تاني',
        'url',   '/driver-dashboard',
        'tag',   'wslha-vehicle-reactivate-' || p_phone || '-' || extract(epoch from now())::bigint::text
      )
    );
  exception when others then
    null;
  end;

  begin
    perform realtime.send(jsonb_build_object('phone', p_phone), 'update', 'vehicle-status-updates', false);
  exception when others then
    null;
  end;

  return true;
end;
$function$;

create or replace function public.admin_review_application(
  p_admin_phone text,
  p_admin_password text,
  p_type text,
  p_phone text,
  p_status text,
  p_reason text default null
) returns boolean
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare
  v_local text;
  v_intl  text;
  v_rows  int;
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return false; end if;

  if p_status not in ('approved', 'rejected') then
    raise exception 'invalid status: %', p_status;
  end if;
  if p_type not in ('driver', 'merchant') then
    raise exception 'invalid type: %', p_type;
  end if;

  v_local := case when p_phone like '+20%' then '0'||substr(p_phone,4) else p_phone end;
  v_intl  := case when p_phone like '0%'   then '+2'||p_phone           else p_phone end;

  perform set_config('wslha.allow_status_change', 'on', true);

  if p_type = 'driver' then
    update public.driver_applications
       set status = p_status, rejection_reason = p_reason, updated_at = now()
     where phone in (v_local, v_intl);
    get diagnostics v_rows = row_count;

    if p_status = 'approved' then
      update public.accounts set role = 'driver', status = 'approved'
       where phone in (v_local, v_intl);
    end if;

    if v_rows > 0 then
      begin
        perform realtime.send(jsonb_build_object('phone', p_phone), 'update', 'vehicle-status-updates', false);
      exception when others then
        null;
      end;
    end if;
  else
    update public.merchant_applications
       set status = p_status, updated_at = now()
     where phone in (v_local, v_intl);
    get diagnostics v_rows = row_count;

    if p_status = 'approved' then
      update public.accounts set role = 'merchant', status = 'approved'
       where phone in (v_local, v_intl);
    end if;
  end if;

  return v_rows > 0;
end;
$function$;
