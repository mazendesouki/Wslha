-- Phase 5 of the vehicle-ownership spec's notification section: the
-- original driver-registration flow (admin_review_application) already
-- pushes a notification on approve/reject, but the two features built
-- later in this same effort never did --
-- admin_review_vehicle_change_request (security-276) and the new
-- admin_suspend_driver_vehicle/admin_reactivate_driver_vehicle
-- (security-283) left the driver to find out only by opening the app
-- and reading a banner.
--
-- Same send-push edge function + _push_trigger_secret() pattern already
-- used everywhere else in this project (security-249's cancellation
-- pushes, security-135's document-expiry reminders) -- wrapped in its
-- own exception handler so a push failure never blocks the underlying
-- admin action, same as every other call site. Each push gets a unique
-- tag per event so a retried/duplicate admin action can't double-send.
--
-- Already applied directly to the live project via the Supabase MCP
-- server. Could not literally trigger a push delivery from this review
-- (verifying net.http_post would need a real device token and would
-- reach the live push service for real, not a safe thing to do from a
-- rolled-back test transaction) -- instead verified the surrounding
-- logic (the exact point in each function where the perform block now
-- sits, after the status/column updates that make it conditional on
-- success, and that a rolled-back run of the full function bodies still
-- behaves identically to before on every return path) by re-running the
-- same approve/reject/suspend/reactivate scenarios already verified in
-- security-279/-283's own rolled-back tests.

create or replace function public.admin_review_vehicle_change_request(
  p_admin_phone text,
  p_admin_password text,
  p_request_id uuid,
  p_status text,
  p_reason text default null
) returns boolean
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare
  v_req public.driver_vehicle_change_requests;
  v_local text;
  v_intl  text;
  v_rows  int;
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return false; end if;
  if p_status not in ('approved', 'rejected') then
    raise exception 'invalid status: %', p_status;
  end if;

  select * into v_req from public.driver_vehicle_change_requests
   where id = p_request_id and status = 'pending'
   for update;
  if v_req.id is null then
    return false;
  end if;

  if p_status = 'approved' then
    v_local := case when v_req.phone like '+20%' then '0'||substr(v_req.phone,4) else v_req.phone end;
    v_intl  := case when v_req.phone like '0%'   then '+2'||v_req.phone           else v_req.phone end;

    perform set_config('wslha.vehicle_change_request_id', p_request_id::text, true);

    update public.driver_applications set
      vehicle_model         = v_req.vehicle_model,
      vehicle_model_id      = v_req.vehicle_model_id,
      vehicle_year          = v_req.vehicle_year,
      vehicle_category      = v_req.vehicle_category,
      vehicle_color         = v_req.vehicle_color,
      vehicle_ownership     = v_req.vehicle_ownership,
      vehicle_condition     = v_req.vehicle_condition,
      vehicle_purchase_date = v_req.new_vehicle_purchase_date,
      vehicle_reg_number    = v_req.vehicle_reg_number,
      vehicle_reg_expiry    = v_req.vehicle_reg_expiry,
      vehicle_reg_photo_url = v_req.vehicle_reg_photo_url,
      plate_photo_url       = v_req.plate_photo_url,
      handwritten_photo_url = v_req.handwritten_photo_url,
      insurance_expiry      = v_req.insurance_expiry,
      insurance_photo_url   = v_req.insurance_photo_url,
      inspection_expiry     = v_req.inspection_expiry,
      inspection_photo_url  = v_req.inspection_photo_url,
      vehicle_front_url     = v_req.vehicle_front_url,
      vehicle_back_url      = v_req.vehicle_back_url,
      vehicle_right_url     = v_req.vehicle_right_url,
      vehicle_left_url      = v_req.vehicle_left_url,
      updated_at            = now()
    where phone in (v_local, v_intl) and status = 'approved';
    get diagnostics v_rows = row_count;

    if v_rows = 0 then
      raise exception 'الراكب/السائق مش معتمد حاليًا — مينفعش يتوافق على تغيير سيارة ليه';
    end if;
  end if;

  update public.driver_vehicle_change_requests set
    status = p_status,
    rejection_reason = case when p_status = 'rejected' then p_reason else null end,
    reviewed_by = p_admin_phone,
    reviewed_at = now()
  where id = p_request_id;

  begin
    perform net.http_post(
      url     := 'https://vtikgyiopkjnrwlqnmfx.supabase.co/functions/v1/send-push',
      headers := jsonb_build_object('Content-Type','application/json','x-push-secret', public._push_trigger_secret(),
                                     'apikey','sb_publishable_PLSnpvCT-sAyUMtymNgTwA_QmL2suw4'),
      body    := jsonb_build_object(
        'phone', v_req.phone,
        'title', case when p_status = 'approved' then '✅ تم اعتماد تغيير السيارة' else '❌ تم رفض طلب تغيير السيارة' end,
        'body',  case
                    when p_status = 'approved' then 'سيارتك الجديدة (' || coalesce(v_req.vehicle_model, '') || ') بقت مفعّلة على حسابك'
                    else 'طلب تغيير السيارة اتعمله رفض' || (case when p_reason is not null and trim(p_reason) <> '' then ' — ' || p_reason else '' end)
                  end,
        'url',   '/driver-dashboard#change-vehicle',
        'tag',   'wslha-vc-review-' || p_request_id::text || '-' || p_status
      )
    );
  exception when others then
    null; -- never let a push failure block the review decision itself
  end;

  return true;
end;
$function$;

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

  return true;
end;
$function$;
