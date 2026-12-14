-- Admin requested: the "تم السداد" confirm dialog is all-or-nothing —
-- no way to record that a driver paid PART of what's owed, note the
-- remaining balance, push a reminder to the driver about it (with a new
-- due date or installment plan), and only mark the reminder fully
-- settled once the whole amount has actually come in.

alter table public.driver_cash_reminders
  add column if not exists paid_amount numeric not null default 0,
  add column if not exists last_payment_note text;

-- Records a payment (full or partial) against a reminder. Adds
-- p_amount_paid to the running paid_amount; once paid_amount reaches
-- the full amount the reminder is marked settled exactly like
-- admin_settle_cash_reminder already does. Below that, it stays open
-- with the new running total, an optional rescheduled due date for the
-- remainder, and a push telling the driver what's still owed and by
-- when — same net.http_post/send-push pattern notify_driver_cash_reminder
-- already uses for the original reminder. A driver's pending
-- payment_claimed_at is cleared either way: this IS the review/response
-- to that claim, full or partial.
create or replace function public.admin_record_cash_reminder_payment(
  p_admin_phone text, p_admin_password text, p_reminder_id uuid,
  p_amount_paid numeric, p_new_due_at timestamptz default null, p_note text default null
) returns jsonb
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare
  v_row public.driver_cash_reminders%rowtype;
  v_new_total numeric;
  v_remaining numeric;
  v_now_settled boolean;
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then
    return jsonb_build_object('ok', false, 'error', 'invalid_credentials');
  end if;
  if p_amount_paid is null or p_amount_paid <= 0 then
    return jsonb_build_object('ok', false, 'error', 'invalid_amount');
  end if;

  select * into v_row from public.driver_cash_reminders where id = p_reminder_id for update;
  if not found then
    return jsonb_build_object('ok', false, 'error', 'not_found');
  end if;
  if v_row.settled then
    return jsonb_build_object('ok', false, 'error', 'already_settled');
  end if;

  v_new_total := v_row.paid_amount + p_amount_paid;
  if v_new_total > v_row.amount then
    return jsonb_build_object('ok', false, 'error', 'amount_exceeds_due', 'remaining', v_row.amount - v_row.paid_amount);
  end if;

  v_now_settled := v_new_total >= v_row.amount;
  v_remaining := v_row.amount - v_new_total;

  update public.driver_cash_reminders
     set paid_amount = v_new_total,
         last_payment_note = coalesce(p_note, last_payment_note),
         payment_claimed_at = null,
         due_at = case when v_now_settled then due_at else coalesce(p_new_due_at, due_at) end,
         settled = v_now_settled,
         settled_at = case when v_now_settled then now() else null end,
         settled_by_phone = case when v_now_settled then p_admin_phone else null end
   where id = p_reminder_id;

  begin
    perform net.http_post(
      url     := 'https://vtikgyiopkjnrwlqnmfx.supabase.co/functions/v1/send-push',
      headers := jsonb_build_object(
        'Content-Type',  'application/json',
        'x-push-secret', public._push_trigger_secret(),
        'apikey',        'sb_publishable_PLSnpvCT-sAyUMtymNgTwA_QmL2suw4'
      ),
      body    := jsonb_build_object(
        'phone',   v_row.driver_phone,
        'title',   case when v_now_settled then '✅ تم تسجيل السداد بالكامل' else '💰 تم استلام دفعة جزئية' end,
        'body',    case when v_now_settled
                     then 'تم استلام ' || p_amount_paid || ' ج.م وتسجيل المبلغ كمسدد بالكامل. شكرًا.'
                     else 'تم استلام ' || p_amount_paid || ' ج.م. المتبقي ' || v_remaining || ' ج.م' ||
                          (case when p_new_due_at is not null then ' — موعد السداد الجديد: ' || to_char(p_new_due_at, 'DD/MM/YYYY') else '' end)
                   end,
        'url',     '/driver-dashboard',
        'tag',     'wslha-cash-reminder-' || p_reminder_id,
        'type',    'cash_reminder',
        'channel', 'wslha_rides'
      )
    );
  exception when others then
    null;
  end;

  return jsonb_build_object('ok', true, 'settled', v_now_settled, 'remaining', greatest(v_remaining, 0));
end;
$function$;

-- Read RPCs updated to surface paid_amount/last_payment_note so both
-- sides can show "100 ج.م (مدفوع 40، متبقي 60)" instead of just the
-- original total.

drop function if exists public.get_driver_active_cash_reminders(text);
create or replace function public.get_driver_active_cash_reminders(p_driver_phone text)
returns table(id uuid, amount numeric, note text, created_at timestamptz, due_at timestamptz, payment_claimed_at timestamptz, paid_amount numeric, last_payment_note text)
language sql
stable
security definer
set search_path = public, extensions
as $$
  select id, amount, note, created_at, due_at, payment_claimed_at, paid_amount, last_payment_note
  from public.driver_cash_reminders
  where driver_phone = p_driver_phone and not settled
  order by created_at desc;
$$;
grant execute on function public.get_driver_active_cash_reminders(text) to anon, authenticated;

drop function if exists public.get_driver_cash_reminders_history(text, integer);
create or replace function public.get_driver_cash_reminders_history(p_driver_phone text, p_limit integer default 50)
 returns table(id uuid, amount numeric, note text, created_at timestamp with time zone, due_at timestamp with time zone, settled boolean, settled_at timestamp with time zone, category text, payment_claimed_at timestamptz, paid_amount numeric, last_payment_note text)
 language sql
 stable security definer
 set search_path to 'public', 'extensions'
as $function$
  select id, amount, note, created_at, due_at, settled, settled_at, category, payment_claimed_at, paid_amount, last_payment_note
    from public.driver_cash_reminders
   where driver_phone = any(array[
           p_driver_phone,
           case when p_driver_phone like '+20%' then '0'||substr(p_driver_phone,4) else p_driver_phone end,
           case when p_driver_phone like '0%'   then '+2'||p_driver_phone           else p_driver_phone end
         ])
   order by created_at desc
   limit greatest(coalesce(p_limit, 50), 1);
$function$;

drop function if exists public.admin_list_cash_reminders(text, text);
create or replace function public.admin_list_cash_reminders(p_admin_phone text, p_admin_password text)
returns table(id uuid, driver_phone text, driver_name text, amount numeric, note text, created_at timestamp with time zone, due_at timestamp with time zone, settled boolean, settled_at timestamp with time zone, category text, payment_claimed_at timestamptz, payment_claim_note text, paid_amount numeric, last_payment_note text)
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return; end if;

  return query
    select r.id, r.driver_phone, a.name, r.amount, r.note, r.created_at, r.due_at, r.settled, r.settled_at, r.category, r.payment_claimed_at, r.payment_claim_note, r.paid_amount, r.last_payment_note
    from public.driver_cash_reminders r
    left join public.accounts a on a.phone = r.driver_phone
    order by r.settled asc, (r.payment_claimed_at is not null) desc, r.created_at desc
    limit 200;
end;
$function$;
