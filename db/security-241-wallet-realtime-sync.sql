-- وصّلها — real-time sync for driver/customer wallet screens: "harmonize
-- the data... real-time... so output, costs and statistics are accurate".
-- Every single wallet-balance change (commission settlement, topup,
-- withdrawal, transfer, redemption, admin credit/debit, cash-reminder
-- settlement, ...) already goes through this one function — add a
-- broadcast here instead of patching every caller individually, same
-- "one choke point" reasoning as settle_ride_commission/settle_order_commission's
-- existing 'platform-finance' broadcast (security-155), which only ever
-- refreshes the admin's own net-profit widget, not a user's own wallet
-- screen while they're on it.
--
-- Safe to re-run (CREATE OR REPLACE FUNCTION, same signature/behavior,
-- only an added broadcast side effect).
--
-- IMPORTANT finding while testing this end-to-end: realtime.send() writes
-- a row to realtime.messages, but that table was never added to the
-- supabase_realtime publication the Realtime server replicates from — so
-- NO realtime.send() broadcast has ever actually reached a subscriber in
-- this project, including the pre-existing 'platform-finance' channel
-- (security-155) admin.astro's net-profit widget depends on. Confirmed via
-- a live test: a client-to-client broadcast.send() arrived instantly, but
-- a realtime.send() call from SQL never did, until this ALTER PUBLICATION.
do $$
begin
  if not exists (
    select 1 from pg_publication_tables
     where pubname = 'supabase_realtime' and schemaname = 'realtime' and tablename = 'messages'
  ) then
    alter publication supabase_realtime add table realtime.messages;
  end if;
end;
$$;

set search_path = public, extensions;

create or replace function public.add_wallet_balance(p_phone text, p_amount numeric)
returns numeric
language plpgsql
security definer
set search_path = public, extensions
as $$
declare v_new numeric;
begin
  insert into public.wallets (phone, balance, updated_at)
  values (p_phone, p_amount, now())
  on conflict (phone)
  do update set balance = public.wallets.balance + excluded.balance,
                updated_at = now()
  returning balance into v_new;

  perform realtime.send(jsonb_build_object('phone', p_phone), 'update', 'wallet-updates', false);

  return v_new;
end;
$$;

-- Cash-reminders don't move a wallet balance (settlement happens outside
-- the app, admin just marks it done) — add the same broadcast at the three
-- points a reminder is created or settled, so the "دفعات الشركة" section
-- on an open wallet screen updates without needing a manual refresh too.

create or replace function public.admin_settle_cash_reminder(p_admin_phone text, p_admin_password text, p_reminder_id uuid)
returns boolean
language plpgsql
security definer
set search_path = public, extensions
as $$
declare v_admin record; v_phone text;
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return false; end if;
  select * into v_admin from public.accounts
   where role = 'admin'
     and phone in (p_admin_phone,
                   case when p_admin_phone like '+20%' then '0'||substr(p_admin_phone,4) else p_admin_phone end,
                   case when p_admin_phone like '0%'   then '+2'||p_admin_phone           else p_admin_phone end)
   limit 1;

  update public.driver_cash_reminders
     set settled = true, settled_at = now(), settled_by_phone = v_admin.phone
   where id = p_reminder_id and not settled
  returning driver_phone into v_phone;

  if found then
    perform realtime.send(jsonb_build_object('phone', v_phone), 'update', 'wallet-updates', false);
  end if;
  return found;
end;
$$;

create or replace function public.admin_create_cash_reminder(p_admin_phone text, p_admin_password text, p_driver_phone text, p_amount numeric, p_note text, p_action_key text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare v_admin record; v_id uuid;
begin
  if not public.verify_action_key(p_action_key) then
    return jsonb_build_object('ok', false, 'error', 'invalid_action_key', 'message', 'مفتاح الأمان غير صحيح');
  end if;

  if not public._check_admin(p_admin_phone, p_admin_password) then
    return jsonb_build_object('ok', false, 'error', 'invalid_credentials', 'message', 'كلمة مرور المشرف غير صحيحة أو محاولات كتير غلط');
  end if;

  select * into v_admin from public.accounts
   where role = 'admin'
     and phone in (p_admin_phone,
                   case when p_admin_phone like '+20%' then '0'||substr(p_admin_phone,4) else p_admin_phone end,
                   case when p_admin_phone like '0%'   then '+2'||p_admin_phone           else p_admin_phone end)
   limit 1;

  if p_amount is null or p_amount <= 0 then
    return jsonb_build_object('ok', false, 'error', 'invalid_amount', 'message', 'مبلغ غير صالح');
  end if;
  if not exists (select 1 from public.accounts where phone = p_driver_phone and role = 'driver') then
    return jsonb_build_object('ok', false, 'error', 'driver_not_found', 'message', 'السائق غير موجود');
  end if;

  insert into public.driver_cash_reminders (driver_phone, amount, note, created_by_phone)
  values (p_driver_phone, p_amount, p_note, v_admin.phone)
  returning id into v_id;

  perform realtime.send(jsonb_build_object('phone', p_driver_phone), 'update', 'wallet-updates', false);

  return jsonb_build_object('ok', true, 'id', v_id);
end;
$$;

create or replace function public.generate_monthly_cash_dues(p_period_start date default null)
returns int
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_start  timestamptz;
  v_end    timestamptz;
  v_due_at timestamptz;
  v_row    record;
  v_count  int := 0;
begin
  v_start  := date_trunc('month', coalesce(p_period_start, (now() - interval '1 month')::date));
  v_end    := v_start + interval '1 month';
  v_due_at := v_end + interval '7 days';

  for v_row in
    with cash_commission as (
      select r.driver_phone as phone, wt.amount
        from public.wallet_transactions wt
        join public.rides r on r.id::text = wt.reference_id
       where wt.type = 'commission'
         and wt.service_category like 'ride%'
         and wt.created_at >= v_start and wt.created_at < v_end
         and r.payment = 'cash'
      union all
      select o.driver_phone as phone, wt.amount
        from public.wallet_transactions wt
        join public.orders o on o.id::text = wt.reference_id
       where wt.type = 'commission'
         and wt.service_category like 'order%'
         and wt.created_at >= v_start and wt.created_at < v_end
         and o.payment in ('كاش', 'كاش عند الاستلام')
    )
    select phone, sum(amount) as total
      from cash_commission
     where phone is not null and length(trim(phone)) > 0
     group by phone
    having sum(amount) > 0
  loop
    insert into public.driver_cash_reminders (driver_phone, amount, note, created_by_phone, due_at, period_start)
    values (
      v_row.phone, v_row.total,
      'عمولة كاش مستحقة عن شهر ' || to_char(v_start, 'MM/YYYY'),
      'system', v_due_at, v_start::date
    )
    on conflict (driver_phone, period_start) where period_start is not null do nothing;
    if found then
      v_count := v_count + 1;
      perform realtime.send(jsonb_build_object('phone', v_row.phone), 'update', 'wallet-updates', false);
    end if;
  end loop;

  return v_count;
end;
$$;
