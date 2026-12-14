-- وصّلها — Follow-up to db/security-247 per explicit product-owner request:
--   1) Cap free (grace-period) cancellations at 3 per rolling 30 days, same
--      rule for both customer and driver — past the cap, every cancellation
--      charges the fee immediately regardless of how fast it happened.
--   2) Driver cancellation fines must appear on the monthly company-dues
--      invoice (driver_cash_reminders, db/security-240) as their own
--      category, never merged into the cash-commission total.
-- The customer-pays-driver wallet transfer from security-247 is unchanged
-- (confirmed correct as-is).

-- ── Part 1: cancellation cap ────────────────────────────────────────────

-- Symmetric log for customer cancellations (ride_driver_cancellations
-- already exists from security-247 for the driver side) — needed so the
-- cap can count this customer's free-vs-charged history the same way.
create table if not exists public.ride_customer_cancellations (
  id text primary key,
  ride_id uuid not null references public.rides(id),
  customer_phone text not null,
  reason text,
  fee_charged boolean not null default false,
  fee_amount numeric,
  created_at timestamptz not null default now()
);
create index if not exists idx_ride_customer_cancellations_phone
  on public.ride_customer_cancellations(customer_phone, created_at desc);
revoke all on public.ride_customer_cancellations from anon, authenticated;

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

  return jsonb_build_object('fee_charged', v_fee_charged, 'fee_amount', case when v_fee_charged then v_fee else 0 end, 'reassigned', true);
end;
$function$;

-- ── Part 2: driver cancellation fines on the monthly invoice, separately ──

alter table public.driver_cash_reminders
  add column if not exists category text not null default 'cash_commission';

drop index if exists driver_cash_reminders_driver_period_uq;
create unique index if not exists driver_cash_reminders_driver_period_category_uq
  on public.driver_cash_reminders (driver_phone, period_start, category)
  where period_start is not null;

-- Same generator as security-240, just targeting the new 3-column
-- conflict target and stating its category explicitly.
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
    insert into public.driver_cash_reminders (driver_phone, amount, note, created_by_phone, due_at, period_start, category)
    values (
      v_row.phone, v_row.total,
      'عمولة كاش مستحقة عن شهر ' || to_char(v_start, 'MM/YYYY'),
      'system', v_due_at, v_start::date, 'cash_commission'
    )
    on conflict (driver_phone, period_start, category) where period_start is not null do nothing;
    if found then
      v_count := v_count + 1;
    end if;
  end loop;

  return v_count;
end;
$$;

-- New: driver-owed cancellation fines, inserted already-settled (the
-- money was deducted instantly from the driver's wallet when they
-- cancelled — this row exists purely so it shows up as its own line on
-- the same monthly invoice the cash-commission dues use, not to collect
-- anything a second time).
create or replace function public.generate_monthly_cancellation_fines(p_period_start date default null)
returns int
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_start timestamptz;
  v_end   timestamptz;
  v_row   record;
  v_count int := 0;
begin
  v_start := date_trunc('month', coalesce(p_period_start, (now() - interval '1 month')::date));
  v_end   := v_start + interval '1 month';

  for v_row in
    select driver_phone as phone, sum(fee_amount) as total
    from public.ride_driver_cancellations
    where fee_charged = true
      and created_at >= v_start and created_at < v_end
    group by driver_phone
    having sum(fee_amount) > 0
  loop
    insert into public.driver_cash_reminders
      (driver_phone, amount, note, created_by_phone, due_at, period_start, category, settled, settled_at, settled_by_phone)
    values (
      v_row.phone, v_row.total,
      'رسوم إلغاء رحلات بعد القبول عن شهر ' || to_char(v_start, 'MM/YYYY') || ' (مخصومة بالفعل من المحفظة)',
      'system', v_end, v_start::date, 'cancellation_fine', true, now(), 'system'
    )
    on conflict (driver_phone, period_start, category) where period_start is not null do nothing;
    if found then
      v_count := v_count + 1;
    end if;
  end loop;

  return v_count;
end;
$$;

select cron.schedule('generate-monthly-cancellation-fines', '10 6 1 * *', $$select public.generate_monthly_cancellation_fines();$$)
 where not exists (select 1 from cron.job where jobname = 'generate-monthly-cancellation-fines');

-- Surface the category everywhere a driver's or admin's dues history is read.
drop function if exists public.get_driver_cash_reminders_history(text, integer);
create or replace function public.get_driver_cash_reminders_history(p_driver_phone text, p_limit integer default 50)
 returns table(id uuid, amount numeric, note text, created_at timestamp with time zone, due_at timestamp with time zone, settled boolean, settled_at timestamp with time zone, category text)
 language sql
 stable security definer
 set search_path to 'public', 'extensions'
as $function$
  select id, amount, note, created_at, due_at, settled, settled_at, category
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
 returns table(id uuid, driver_phone text, driver_name text, amount numeric, note text, created_at timestamp with time zone, due_at timestamp with time zone, settled boolean, settled_at timestamp with time zone, category text)
 language plpgsql
 stable security definer
 set search_path to 'public', 'extensions'
as $function$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return; end if;

  return query
    select r.id, r.driver_phone, a.name, r.amount, r.note, r.created_at, r.due_at, r.settled, r.settled_at, r.category
    from public.driver_cash_reminders r
    left join public.accounts a on a.phone = r.driver_phone
    order by r.settled asc, r.created_at desc
    limit 200;
end;
$function$;
