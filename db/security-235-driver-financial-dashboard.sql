-- وصّلها — Phase 1 of the driver financial-dashboard redesign: tag every
-- wallet_transactions row with which service it came from, so earnings can
-- actually be broken down by local/external/airport ride vs. store/
-- delivery order — today that requires joining reference_id back against
-- both rides and orders and guessing, since nothing tags it directly.
--
-- Scope confirmed before writing this: schema (this file) + the driver
-- side of the dashboard first; the customer wallet redesign and the
-- driver debt/pay-now flow are separate follow-ups, not in this file.
--
-- Also extends get_driver_earnings_breakdown (security-106) to support
-- 'day'/'year' grouping in addition to the existing week/month (pure body
-- change — its RETURNS TABLE shape is unchanged, so plain CREATE OR
-- REPLACE is safe here, unlike get_approved_driver_detail's case
-- security-234 had to work around).
--
-- Safe to re-run (ADD COLUMN IF NOT EXISTS; CREATE OR REPLACE FUNCTION;
-- the backfill UPDATE only ever touches rows still NULL).
set search_path = public, extensions;

alter table public.wallet_transactions
  add column if not exists service_category text
    check (service_category in ('ride_local', 'ride_external', 'ride_airport', 'order_store', 'order_delivery', 'other'));

create index if not exists idx_wallet_transactions_category on public.wallet_transactions(phone, service_category, created_at);

-- Backfill existing earning/commission rows — reference_id already linked
-- each one to its ride/order, just never tagged with which kind.
update public.wallet_transactions wt
   set service_category = case
     when r.ride_type = 'airport'  then 'ride_airport'
     when r.ride_type = 'external' then 'ride_external'
     else 'ride_local'
   end
  from public.rides r
 where wt.reference_id = r.id::text
   and wt.type in ('earning', 'commission')
   and wt.service_category is null;

update public.wallet_transactions wt
   set service_category = case
     when o.store_id is null or o.source in ('general_delivery', 'merchant_delivery') then 'order_delivery'
     else 'order_store'
   end
  from public.orders o
 where wt.reference_id = o.id::text
   and wt.type in ('earning', 'commission')
   and wt.service_category is null;

create or replace function public.settle_ride_commission(p_ride_id text, p_driver_phone text)
returns table(commission numeric, driver_earn numeric, rate numeric)
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_ride       public.rides%rowtype;
  v_rate_key   text;
  v_rate_raw   text;
  v_rate       numeric;
  v_commission numeric;
  v_earn       numeric;
  v_note_pct   text;
  v_category   text;
begin
  if p_driver_phone is null or length(trim(p_driver_phone)) = 0 then
    raise exception 'driver_phone_required';
  end if;

  select * into v_ride from public.rides where id::text = p_ride_id for update;
  if not found then
    raise exception 'ride_not_found';
  end if;

  if v_ride.driver_phone is distinct from p_driver_phone then
    raise exception 'not_your_ride';
  end if;

  if v_ride.status <> 'completed' then
    raise exception 'ride_not_completed';
  end if;

  v_category := case
    when v_ride.ride_type = 'airport'  then 'ride_airport'
    when v_ride.ride_type = 'external' then 'ride_external'
    else 'ride_local'
  end;

  if v_ride.commission_settled then
    select abs(amount) into v_commission
      from public.wallet_transactions
      where reference_id = p_ride_id and type = 'commission'
      order by created_at desc limit 1;
    select amount into v_earn
      from public.wallet_transactions
      where reference_id = p_ride_id and type = 'earning'
      order by created_at desc limit 1;
    return query select coalesce(v_commission, 0), coalesce(v_earn, 0), 0::numeric;
    return;
  end if;

  v_rate_key := case
    when v_ride.ride_type = 'airport'  then 'commission_airport'
    when v_ride.ride_type = 'external' then 'commission_external'
    else 'commission_ride'
  end;

  select value into v_rate_raw from public.app_settings where key = v_rate_key;
  v_rate := nullif(v_rate_raw, '')::numeric;
  if v_rate is null or v_rate < 0 or v_rate >= 100 then
    v_rate := 15;
  end if;

  v_commission := round(coalesce(v_ride.fare, 0) * v_rate / 100);
  v_earn       := coalesce(v_ride.fare, 0) - v_commission;
  v_note_pct   := round(v_rate)::text;

  perform public.add_wallet_balance(p_driver_phone, v_earn);

  insert into public.wallet_transactions (id, phone, amount, type, reference_id, note, created_at, service_category)
  values (
    'wtx-' || extract(epoch from now())::bigint || '-' || substr(md5(random()::text), 1, 6),
    p_driver_phone, v_earn, 'earning', p_ride_id,
    'أرباح رحلة — بعد خصم العمولة ' || v_note_pct || '%', now(), v_category
  );

  perform public.add_wallet_balance('platform', v_commission);

  insert into public.wallet_transactions (id, phone, amount, type, reference_id, note, created_at, service_category)
  values (
    'pcom-' || extract(epoch from now())::bigint || '-' || substr(md5(random()::text), 1, 6),
    'platform', v_commission, 'commission', p_ride_id,
    'عمولة رحلة — ' || v_note_pct || '% من ' || coalesce(v_ride.fare, 0)::text || ' ج.م', now(), v_category
  );

  perform realtime.send(jsonb_build_object('source', 'ride'), 'update', 'platform-finance', false);

  update public.rides set commission_settled = true where id::text = p_ride_id;

  return query select v_commission, v_earn, v_rate;
end;
$$;

create or replace function public.settle_order_commission(p_order_id text, p_driver_phone text)
returns table(commission numeric, driver_earn numeric, rate numeric)
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_order      public.orders%rowtype;
  v_rate_raw   text;
  v_rate       numeric;
  v_commission numeric;
  v_earn       numeric;
  v_note_pct   text;
  v_category   text;
begin
  if p_driver_phone is null or length(trim(p_driver_phone)) = 0 then
    raise exception 'driver_phone_required';
  end if;

  select * into v_order from public.orders where id::text = p_order_id for update;
  if not found then
    raise exception 'order_not_found';
  end if;

  if v_order.driver_phone is distinct from p_driver_phone then
    raise exception 'not_your_order';
  end if;

  if v_order.status <> 'delivered' then
    raise exception 'order_not_delivered';
  end if;

  v_category := case
    when v_order.store_id is null or v_order.source in ('general_delivery', 'merchant_delivery') then 'order_delivery'
    else 'order_store'
  end;

  if v_order.commission_settled then
    select abs(amount) into v_commission
      from public.wallet_transactions
      where reference_id = p_order_id and type = 'commission'
      order by created_at desc limit 1;
    select amount into v_earn
      from public.wallet_transactions
      where reference_id = p_order_id and type = 'earning'
      order by created_at desc limit 1;
    return query select coalesce(v_commission, 0), coalesce(v_earn, 0), 0::numeric;
    return;
  end if;

  select value into v_rate_raw from public.app_settings where key = 'commission_delivery';
  v_rate := nullif(v_rate_raw, '')::numeric;
  if v_rate is null or v_rate < 0 or v_rate >= 100 then
    v_rate := 15;
  end if;

  v_commission := round(coalesce(v_order.delivery_fee, 0) * v_rate / 100);
  v_earn       := coalesce(v_order.delivery_fee, 0) - v_commission;
  v_note_pct   := round(v_rate)::text;

  perform public.add_wallet_balance(p_driver_phone, v_earn);

  insert into public.wallet_transactions (id, phone, amount, type, reference_id, note, created_at, service_category)
  values (
    'wtx-' || extract(epoch from now())::bigint || '-' || substr(md5(random()::text), 1, 6),
    p_driver_phone, v_earn, 'earning', p_order_id,
    'أرباح توصيل — بعد خصم العمولة ' || v_note_pct || '%', now(), v_category
  );

  perform public.add_wallet_balance('platform', v_commission);

  insert into public.wallet_transactions (id, phone, amount, type, reference_id, note, created_at, service_category)
  values (
    'pcom-' || extract(epoch from now())::bigint || '-' || substr(md5(random()::text), 1, 6),
    'platform', v_commission, 'commission', p_order_id,
    'عمولة توصيل — ' || v_note_pct || '% من ' || coalesce(v_order.delivery_fee, 0)::text || ' ج.م', now(), v_category
  );

  perform realtime.send(jsonb_build_object('source', 'order'), 'update', 'platform-finance', false);

  update public.orders set commission_settled = true where id::text = p_order_id;

  return query select v_commission, v_earn, v_rate;
end;
$$;

-- 'day'/'year' added alongside the existing 'week'/'month' — same output
-- shape as before, just a wider v_unit/interval case.
create or replace function public.get_driver_earnings_breakdown(p_driver_phone text, p_period text default 'week', p_periods integer default 8)
returns table(period_start timestamptz, trips bigint, total_earnings numeric)
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_local text;
  v_intl  text;
  v_unit  text;
  v_n     int;
  v_step  interval;
begin
  if p_driver_phone is null or length(trim(p_driver_phone)) = 0 then
    raise exception 'driver_phone_required';
  end if;

  v_unit := case
    when p_period = 'day' then 'day'
    when p_period = 'month' then 'month'
    when p_period = 'year' then 'year'
    else 'week'
  end;
  v_step := case v_unit
    when 'day' then interval '1 day'
    when 'month' then interval '1 month'
    when 'year' then interval '1 year'
    else interval '1 week'
  end;
  v_n    := greatest(coalesce(p_periods, 8), 1);
  v_local := case when p_driver_phone like '+20%' then '0'||substr(p_driver_phone,4) else p_driver_phone end;
  v_intl  := case when p_driver_phone like '0%'   then '+2'||p_driver_phone           else p_driver_phone end;

  return query
    select date_trunc(v_unit, wt.created_at) as period_start,
           count(distinct wt.reference_id) as trips,
           coalesce(sum(wt.amount), 0) as total_earnings
      from public.wallet_transactions wt
     where wt.phone in (v_local, v_intl)
       and wt.type = 'earning'
       and wt.created_at >= date_trunc(v_unit, now()) - (v_n - 1) * v_step
     group by 1
     order by 1 desc;
end;
$$;

-- New — the per-service-category breakdown for one period (today/this
-- week/this month/this year by default, or an explicit earlier period via
-- p_period_start for "last month" style navigation later).
create or replace function public.get_driver_earnings_by_category(
  p_driver_phone text, p_period text default 'month', p_period_start timestamptz default null
)
returns table(service_category text, trips bigint, total_earnings numeric, avg_per_trip numeric)
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_local text;
  v_intl  text;
  v_unit  text;
  v_start timestamptz;
  v_end   timestamptz;
begin
  if p_driver_phone is null or length(trim(p_driver_phone)) = 0 then
    raise exception 'driver_phone_required';
  end if;

  v_unit := case
    when p_period = 'day' then 'day'
    when p_period = 'week' then 'week'
    when p_period = 'year' then 'year'
    else 'month'
  end;
  v_local := case when p_driver_phone like '+20%' then '0'||substr(p_driver_phone,4) else p_driver_phone end;
  v_intl  := case when p_driver_phone like '0%'   then '+2'||p_driver_phone           else p_driver_phone end;

  v_start := date_trunc(v_unit, coalesce(p_period_start, now()));
  v_end   := v_start + case v_unit
    when 'day' then interval '1 day'
    when 'week' then interval '1 week'
    when 'year' then interval '1 year'
    else interval '1 month'
  end;

  return query
    select coalesce(wt.service_category, 'other') as service_category,
           count(distinct wt.reference_id) as trips,
           coalesce(sum(wt.amount), 0) as total_earnings,
           case when count(distinct wt.reference_id) > 0
                then round(coalesce(sum(wt.amount), 0) / count(distinct wt.reference_id), 2)
                else 0 end as avg_per_trip
      from public.wallet_transactions wt
     where wt.phone in (v_local, v_intl)
       and wt.type = 'earning'
       and wt.created_at >= v_start and wt.created_at < v_end
     group by 1
     order by 3 desc;
end;
$$;

grant execute on function public.get_driver_earnings_by_category(text, text, timestamptz) to anon, authenticated;
