-- Let an admin manually edit a driver's suspension/rejection reason
-- after the fact, per explicit request. Previously the only way to set
-- suspension_reason was admin_suspend_driver_vehicle, which refuses to
-- run again while already suspended (suspended_at is null is part of
-- its own guard) -- there was no way to correct/update the reason text
-- without first reactivating and re-suspending, which is both clunky
-- and would reset suspended_at to a new timestamp for no real reason.
-- Same gap existed for rejection_reason on driver_applications.
--
-- Two new RPCs, deliberately NOT reusing admin_suspend_driver_vehicle/
-- admin_review_application for this: those are state-TRANSITION
-- actions (enforce old.status <> new.status, fire the vehicle-history
-- archiving trigger's side effects, etc.) -- these two are pure text-
-- field edits on an ALREADY-suspended/ALREADY-rejected row, touching
-- nothing else.
--
-- Already applied directly to the live project via the Supabase MCP
-- server. Verified inside a rolled-back transaction: editing the
-- reason on a currently-suspended/rejected row updates only that
-- column (suspended_at / status / every other field unchanged);
-- attempting to edit a driver who ISN'T currently suspended/rejected
-- is correctly rejected rather than silently writing a reason that
-- implies a state that doesn't exist; an empty reason is rejected.

create or replace function public.admin_update_suspension_reason(
  p_admin_phone text,
  p_admin_password text,
  p_phone text,
  p_new_reason text
) returns boolean
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare
  v_rows int;
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return false; end if;
  if p_new_reason is null or trim(p_new_reason) = '' then
    raise exception 'السبب مطلوب' using errcode = '23514';
  end if;

  update public.driver_applications
     set suspension_reason = trim(p_new_reason)
   where phone = p_phone and status = 'approved' and suspended_at is not null;
  get diagnostics v_rows = row_count;

  if v_rows = 0 then
    raise exception 'السائق ده مش موقوف حاليًا — مفيش سبب إيقاف يتعدّل' using errcode = '23514';
  end if;
  return true;
end;
$function$;

create or replace function public.admin_update_rejection_reason(
  p_admin_phone text,
  p_admin_password text,
  p_phone text,
  p_new_reason text
) returns boolean
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare
  v_rows int;
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return false; end if;
  if p_new_reason is null or trim(p_new_reason) = '' then
    raise exception 'السبب مطلوب' using errcode = '23514';
  end if;

  update public.driver_applications
     set rejection_reason = trim(p_new_reason)
   where phone = p_phone and status = 'rejected';
  get diagnostics v_rows = row_count;

  if v_rows = 0 then
    raise exception 'مفيش طلب مرفوض بهذا الرقم — مفيش سبب رفض يتعدّل' using errcode = '23514';
  end if;
  return true;
end;
$function$;

revoke all on function public.admin_update_suspension_reason(text, text, text, text) from public;
grant execute on function public.admin_update_suspension_reason(text, text, text, text) to anon, authenticated;
revoke all on function public.admin_update_rejection_reason(text, text, text, text) from public;
grant execute on function public.admin_update_rejection_reason(text, text, text, text) to anon, authenticated;
