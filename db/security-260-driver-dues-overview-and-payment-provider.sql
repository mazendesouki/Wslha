-- Admin requested, from the cash-reminders table (db/security-258/259):
-- 1) A "Payment Completed" quick action next to "Record Payment" — the
--    existing modal (admin_record_cash_reminder_payment) stays for partial
--    payments / rescheduling, but confirming a FULL payment shouldn't need
--    opening it and re-typing the already-known remaining amount.
-- 2) A "View Driver Dues" overview per driver: every due (installments),
--    amounts, due dates, driver's name, and which company wallet/service
--    (Vodafone Cash, Orange Cash, Etisalat Cash, InstaPay, bank — the same
--    providers already defined in security-236's company payment numbers)
--    the driver says they transferred through, so admin can review and
--    approve from one place instead of hunting row by row.
--
-- (1) needs no new RPC — the admin panel just calls
-- admin_record_cash_reminder_payment directly with the full remaining
-- amount. (2) needs the driver's claimed provider recorded (it wasn't
-- captured at all before — driver_claim_cash_reminder_paid only took a
-- free-text note) and a new read RPC that rolls up one driver's dues.
--
-- Safe to re-run (ADD COLUMN IF NOT EXISTS; CREATE OR REPLACE FUNCTION;
-- DROP FUNCTION IF EXISTS before each return-type change).

alter table public.driver_cash_reminders
  add column if not exists payment_claim_provider text;

create or replace function public.driver_claim_cash_reminder_paid(
  p_driver_phone text, p_reminder_id uuid, p_note text default null, p_provider text default null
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
  v_provider_label text;
begin
  if p_driver_phone is null or length(trim(p_driver_phone)) = 0 or p_reminder_id is null then
    return jsonb_build_object('ok', false, 'error', 'invalid_input');
  end if;
  if p_provider is not null and p_provider not in ('vodafone', 'orange', 'etisalat', 'instapay', 'bank', 'other') then
    return jsonb_build_object('ok', false, 'error', 'invalid_provider');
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
         payment_claim_note = p_note,
         payment_claim_provider = p_provider
   where id = p_reminder_id;

  select name into v_driver_name from public.accounts where phone = v_row.driver_phone;
  v_provider_label := case p_provider
    when 'vodafone' then 'فودافون كاش' when 'orange' then 'أورنج كاش'
    when 'etisalat' then 'اتصالات كاش' when 'instapay' then 'إنستاباي'
    when 'bank' then 'تحويل بنكي' when 'other' then 'وسيلة أخرى' else null
  end;

  insert into public.admin_alerts (alert_type, message, metric_value, reference_type, reference_id)
  values (
    'cash_reminder_payment_claim',
    coalesce(v_driver_name, v_row.driver_phone) || ' يقول إنه سدّد ' || v_row.amount || ' ج.م' ||
      (case when v_provider_label is not null then ' عبر ' || v_provider_label else '' end) ||
      ' — يحتاج مراجعة وتأكيد',
    v_row.amount,
    'driver_cash_reminder', p_reminder_id::text
  );

  return jsonb_build_object('ok', true);
end;
$function$;

-- Rolls up every due (settled and outstanding) a single driver has, for
-- the admin panel's new "عرض مستحقات السائق" overview — same
-- phone-normalization lookup used throughout this table, since
-- admin_list_cash_reminders hands back whatever driver_phone format the
-- row itself was created with.
create or replace function public.admin_get_driver_dues(
  p_admin_phone text, p_admin_password text, p_driver_phone text
) returns jsonb
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare
  v_local text;
  v_intl text;
  v_driver_name text;
  v_total_remaining numeric;
  v_dues jsonb;
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then
    return jsonb_build_object('ok', false, 'error', 'invalid_credentials');
  end if;
  if p_driver_phone is null or length(trim(p_driver_phone)) = 0 then
    return jsonb_build_object('ok', false, 'error', 'invalid_input');
  end if;

  v_local := case when p_driver_phone like '+20%' then '0'||substr(p_driver_phone,4) else p_driver_phone end;
  v_intl  := case when p_driver_phone like '0%'   then '+2'||p_driver_phone           else p_driver_phone end;

  select name into v_driver_name from public.accounts where phone in (v_local, v_intl) limit 1;

  select coalesce(sum(amount - paid_amount), 0) into v_total_remaining
    from public.driver_cash_reminders
   where driver_phone in (v_local, v_intl) and not settled;

  select coalesce(jsonb_agg(d order by d->>'settled', (d->>'created_at')::timestamptz desc), '[]'::jsonb)
    into v_dues
    from (
      select jsonb_build_object(
               'id', id, 'category', category, 'amount', amount, 'paid_amount', paid_amount,
               'remaining', amount - paid_amount, 'note', note, 'due_at', due_at, 'created_at', created_at,
               'settled', settled, 'settled_at', settled_at,
               'payment_claimed_at', payment_claimed_at, 'payment_claim_note', payment_claim_note,
               'payment_claim_provider', payment_claim_provider
             ) as d
        from public.driver_cash_reminders
       where driver_phone in (v_local, v_intl)
       order by settled asc, created_at desc
       limit 200
    ) s;

  return jsonb_build_object(
    'ok', true, 'driver_phone', p_driver_phone, 'driver_name', v_driver_name,
    'total_remaining', v_total_remaining, 'dues', v_dues
  );
end;
$function$;

drop function if exists public.admin_list_cash_reminders(text, text);
create or replace function public.admin_list_cash_reminders(p_admin_phone text, p_admin_password text)
returns table(id uuid, driver_phone text, driver_name text, amount numeric, note text, created_at timestamp with time zone, due_at timestamp with time zone, settled boolean, settled_at timestamp with time zone, category text, payment_claimed_at timestamptz, payment_claim_note text, paid_amount numeric, last_payment_note text, payment_claim_provider text)
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return; end if;

  return query
    select r.id, r.driver_phone, a.name, r.amount, r.note, r.created_at, r.due_at, r.settled, r.settled_at, r.category, r.payment_claimed_at, r.payment_claim_note, r.paid_amount, r.last_payment_note, r.payment_claim_provider
    from public.driver_cash_reminders r
    left join public.accounts a on a.phone = r.driver_phone
    order by r.settled asc, (r.payment_claimed_at is not null) desc, r.created_at desc
    limit 200;
end;
$function$;

grant execute on function public.admin_get_driver_dues(text, text, text) to anon, authenticated;
