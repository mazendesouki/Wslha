-- Reported: "driver pressed 'Payment Completed' but no confirmation
-- appeared on the control panel for review or validation."
--
-- Root cause: there was no such feature. cash_reminder_widgets.dart's
-- "pay now" button only ever opened a sheet showing the company's wallet
-- numbers to transfer to (showPayNowSheet) — it never recorded anything.
-- driver_cash_reminders had no column for a driver-side claim at all;
-- the only way a reminder became settled was an admin manually noticing
-- the incoming transfer and clicking "تم السداد" in the admin panel,
-- completely independent of anything the driver did in-app. There was
-- nothing to "appear for review" because nothing was ever submitted.
--
-- This adds the missing half: a driver-side "I've sent the payment"
-- confirmation that's actually recorded and actually surfaces to admins
-- (via the existing admin_alerts feed, same one cron-based alerts like
-- the cancellation-rate alert already use) instead of disappearing.

alter table public.driver_cash_reminders
  add column if not exists payment_claimed_at timestamptz,
  add column if not exists payment_claim_note text;

create or replace function public.driver_claim_cash_reminder_paid(
  p_driver_phone text, p_reminder_id uuid, p_note text default null
) returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_local text;
  v_intl text;
  v_row public.driver_cash_reminders%rowtype;
  v_driver_name text;
begin
  if p_driver_phone is null or length(trim(p_driver_phone)) = 0 or p_reminder_id is null then
    return jsonb_build_object('ok', false, 'error', 'invalid_input');
  end if;

  v_local := case when p_driver_phone like '+20%' then '0'||substr(p_driver_phone,4) else p_driver_phone end;
  v_intl  := case when p_driver_phone like '0%'   then '+2'||p_driver_phone           else p_driver_phone end;

  select * into v_row from public.driver_cash_reminders
   where id = p_reminder_id and driver_phone in (v_local, v_intl)
   for update;

  if not found then
    return jsonb_build_object('ok', false, 'error', 'not_found');
  end if;
  if v_row.settled then
    return jsonb_build_object('ok', false, 'error', 'already_settled');
  end if;

  update public.driver_cash_reminders
     set payment_claimed_at = now(),
         payment_claim_note = p_note
   where id = p_reminder_id;

  select name into v_driver_name from public.accounts where phone = v_row.driver_phone;

  insert into public.admin_alerts (alert_type, message, metric_value, reference_type, reference_id)
  values (
    'cash_reminder_payment_claim',
    coalesce(v_driver_name, v_row.driver_phone) || ' يقول إنه سدّد ' || v_row.amount || ' ج.م — يحتاج مراجعة وتأكيد',
    v_row.amount,
    'driver_cash_reminder', p_reminder_id::text
  );

  return jsonb_build_object('ok', true);
end;
$function$;

-- The two driver-facing read RPCs and the admin one all need the new
-- column so each side can actually see a claim once it's made.

create or replace function public.get_driver_active_cash_reminders(p_driver_phone text)
returns table(id uuid, amount numeric, note text, created_at timestamptz, due_at timestamptz, payment_claimed_at timestamptz)
language sql
stable
security definer
set search_path = public, extensions
as $$
  select id, amount, note, created_at, due_at, payment_claimed_at
  from public.driver_cash_reminders
  where driver_phone = p_driver_phone and not settled
  order by created_at desc;
$$;
grant execute on function public.get_driver_active_cash_reminders(text) to anon, authenticated;

create or replace function public.get_driver_cash_reminders_history(p_driver_phone text, p_limit integer default 50)
 returns table(id uuid, amount numeric, note text, created_at timestamp with time zone, due_at timestamp with time zone, settled boolean, settled_at timestamp with time zone, category text, payment_claimed_at timestamptz)
 language sql
 stable security definer
 set search_path to 'public', 'extensions'
as $function$
  select id, amount, note, created_at, due_at, settled, settled_at, category, payment_claimed_at
    from public.driver_cash_reminders
   where driver_phone = any(array[
           p_driver_phone,
           case when p_driver_phone like '+20%' then '0'||substr(p_driver_phone,4) else p_driver_phone end,
           case when p_driver_phone like '0%'   then '+2'||p_driver_phone           else p_driver_phone end
         ])
   order by created_at desc
   limit greatest(coalesce(p_limit, 50), 1);
$function$;

create or replace function public.admin_list_cash_reminders(p_admin_phone text, p_admin_password text)
returns table(id uuid, driver_phone text, driver_name text, amount numeric, note text, created_at timestamp with time zone, due_at timestamp with time zone, settled boolean, settled_at timestamp with time zone, category text, payment_claimed_at timestamptz, payment_claim_note text)
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return; end if;

  return query
    select r.id, r.driver_phone, a.name, r.amount, r.note, r.created_at, r.due_at, r.settled, r.settled_at, r.category, r.payment_claimed_at, r.payment_claim_note
    from public.driver_cash_reminders r
    left join public.accounts a on a.phone = r.driver_phone
    order by r.settled asc, (r.payment_claimed_at is not null) desc, r.created_at desc
    limit 200;
end;
$function$;
