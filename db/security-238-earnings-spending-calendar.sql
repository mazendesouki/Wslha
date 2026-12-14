-- وصّلها — drill-down calendar for the wallet dashboards: "show the months
-- when I click the year, weeks when I click a month, days when I click a
-- week", with a per-service breakdown at every level, plus a line-items
-- RPC to list the individual trips/orders (each with its own cost) behind
-- any of those rows, capped at a limit.
--
-- Driver side still reads wallet_transactions (the earnings ledger,
-- security-235's service_category tagging). Customer side still reads
-- rides/orders directly, same reasoning as security-237 (most rides/
-- orders are paid outside the app, so wallet_transactions would
-- undercount almost everything for a customer).
--
-- Safe to re-run (CREATE OR REPLACE FUNCTION).
set search_path = public, extensions;

-- ── Driver: calendar breakdown (year → months, month → weeks, week → days) ──
create or replace function public.get_driver_earnings_calendar(
  p_driver_phone text, p_period text default 'year', p_period_start timestamptz default null
)
returns table(sub_period_start timestamptz, service_category text, trips bigint, total_earnings numeric)
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_variants text[] := array[
    p_driver_phone,
    case when p_driver_phone like '+20%' then '0'||substr(p_driver_phone,4) else p_driver_phone end,
    case when p_driver_phone like '0%'   then '+2'||p_driver_phone           else p_driver_phone end
  ];
  v_sub_unit text;
  v_start timestamptz;
  v_end   timestamptz;
begin
  if p_driver_phone is null or length(trim(p_driver_phone)) = 0 then
    raise exception 'driver_phone_required';
  end if;

  if p_period = 'week' then
    v_sub_unit := 'day';
    v_start := date_trunc('week', coalesce(p_period_start, now()));
    v_end   := v_start + interval '1 week';
  elsif p_period = 'month' then
    v_sub_unit := 'week';
    v_start := date_trunc('month', coalesce(p_period_start, now()));
    v_end   := v_start + interval '1 month';
  else
    v_sub_unit := 'month';
    v_start := date_trunc('year', coalesce(p_period_start, now()));
    v_end   := v_start + interval '1 year';
  end if;

  return query
    select date_trunc(v_sub_unit, wt.created_at) as sub_period_start,
           coalesce(wt.service_category, 'other') as service_category,
           count(*) as trips,
           coalesce(sum(wt.amount), 0) as total_earnings
      from public.wallet_transactions wt
     where wt.phone = any(v_variants)
       and wt.type = 'earning'
       and wt.created_at >= v_start and wt.created_at < v_end
     group by 1, 2
     order by 1;
end;
$$;

grant execute on function public.get_driver_earnings_calendar(text, text, timestamptz) to anon, authenticated;

-- ── Driver: individual trip/order line items behind any calendar row ──
create or replace function public.get_driver_trip_line_items(
  p_driver_phone text, p_period_start timestamptz, p_period_end timestamptz,
  p_category text default null, p_limit int default 50
)
returns table(id text, service_category text, occurred_at timestamptz, description text, amount numeric)
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_variants text[] := array[
    p_driver_phone,
    case when p_driver_phone like '+20%' then '0'||substr(p_driver_phone,4) else p_driver_phone end,
    case when p_driver_phone like '0%'   then '+2'||p_driver_phone           else p_driver_phone end
  ];
begin
  if p_driver_phone is null or length(trim(p_driver_phone)) = 0 then
    raise exception 'driver_phone_required';
  end if;
  if p_period_start is null or p_period_end is null then
    raise exception 'period_required';
  end if;

  return query
    select wt.id,
           coalesce(wt.service_category, 'other') as service_category,
           wt.created_at as occurred_at,
           case
             when wt.service_category = 'ride_airport' then
               (case r.airport_direction when 'arrival' then 'قادم من المطار' when 'departure' then 'متجه للمطار' else 'رحلة مطار' end)
               || (case when r.flight_number is not null and length(trim(r.flight_number)) > 0 then ' - رحلة ' || r.flight_number else '' end)
             when wt.service_category in ('ride_local', 'ride_external') then coalesce(r.from_area, '') || ' → ' || coalesce(r.to_area, '')
             when wt.service_category = 'order_store' then coalesce(o.store_name, 'طلب متجر')
             when wt.service_category = 'order_delivery' then coalesce(o.items_summary, 'توصيل عام')
             else coalesce(wt.note, 'معاملة')
           end as description,
           wt.amount
      from public.wallet_transactions wt
      left join public.rides  r on wt.service_category like 'ride%'  and r.id::text = wt.reference_id
      left join public.orders o on wt.service_category like 'order%' and o.id::text = wt.reference_id
     where wt.phone = any(v_variants)
       and wt.type = 'earning'
       and wt.created_at >= p_period_start and wt.created_at < p_period_end
       and (p_category is null or wt.service_category = p_category)
     order by wt.created_at desc
     limit greatest(coalesce(p_limit, 50), 1);
end;
$$;

grant execute on function public.get_driver_trip_line_items(text, timestamptz, timestamptz, text, int) to anon, authenticated;

-- ── Customer: calendar breakdown (same drill-down shape as the driver's) ──
create or replace function public.get_customer_spending_calendar(
  p_customer_phone text, p_period text default 'year', p_period_start timestamptz default null
)
returns table(sub_period_start timestamptz, service_category text, trips bigint, total_spent numeric)
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_variants text[] := array[
    p_customer_phone,
    case when p_customer_phone like '+20%' then '0'||substr(p_customer_phone,4) else p_customer_phone end,
    case when p_customer_phone like '0%'   then '+2'||p_customer_phone           else p_customer_phone end
  ];
  v_sub_unit text;
  v_start timestamptz;
  v_end   timestamptz;
begin
  if p_customer_phone is null or length(trim(p_customer_phone)) = 0 then
    raise exception 'customer_phone_required';
  end if;

  if p_period = 'week' then
    v_sub_unit := 'day';
    v_start := date_trunc('week', coalesce(p_period_start, now()));
    v_end   := v_start + interval '1 week';
  elsif p_period = 'month' then
    v_sub_unit := 'week';
    v_start := date_trunc('month', coalesce(p_period_start, now()));
    v_end   := v_start + interval '1 month';
  else
    v_sub_unit := 'month';
    v_start := date_trunc('year', coalesce(p_period_start, now()));
    v_end   := v_start + interval '1 year';
  end if;

  return query
    with combined as (
      select
        case
          when r.ride_type = 'airport'  then 'ride_airport'
          when r.ride_type = 'external' then 'ride_external'
          else 'ride_local'
        end as category,
        r.created_at as occurred_at,
        r.fare as amount
      from public.rides r
      where r.customer_phone = any(v_variants)
        and r.status = 'completed'
        and r.created_at >= v_start and r.created_at < v_end
      union all
      select
        case
          when o.store_id is null or o.source in ('general_delivery', 'merchant_delivery') then 'order_delivery'
          else 'order_store'
        end as category,
        o.created_at as occurred_at,
        o.total as amount
      from public.orders o
      where o.customer_phone = any(v_variants)
        and o.status = 'delivered'
        and o.created_at >= v_start and o.created_at < v_end
    )
    select date_trunc(v_sub_unit, occurred_at) as sub_period_start,
           category as service_category,
           count(*) as trips,
           coalesce(sum(amount), 0) as total_spent
      from combined
     group by 1, 2
     order by 1;
end;
$$;

grant execute on function public.get_customer_spending_calendar(text, text, timestamptz) to anon, authenticated;

-- ── Customer: individual trip/order line items behind any calendar row ──
create or replace function public.get_customer_trip_line_items(
  p_customer_phone text, p_period_start timestamptz, p_period_end timestamptz,
  p_category text default null, p_limit int default 50
)
returns table(id uuid, service_category text, occurred_at timestamptz, description text, amount numeric)
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_variants text[] := array[
    p_customer_phone,
    case when p_customer_phone like '+20%' then '0'||substr(p_customer_phone,4) else p_customer_phone end,
    case when p_customer_phone like '0%'   then '+2'||p_customer_phone           else p_customer_phone end
  ];
begin
  if p_customer_phone is null or length(trim(p_customer_phone)) = 0 then
    raise exception 'customer_phone_required';
  end if;
  if p_period_start is null or p_period_end is null then
    raise exception 'period_required';
  end if;

  return query
    with combined as (
      select r.id as trip_id,
             case
               when r.ride_type = 'airport'  then 'ride_airport'
               when r.ride_type = 'external' then 'ride_external'
               else 'ride_local'
             end as svc_category,
             r.created_at as occ_at,
             case
               when r.ride_type = 'airport' then
                 (case r.airport_direction when 'arrival' then 'قادم من المطار' when 'departure' then 'متجه للمطار' else 'رحلة مطار' end)
                 || (case when r.flight_number is not null and length(trim(r.flight_number)) > 0 then ' - رحلة ' || r.flight_number else '' end)
               else coalesce(r.from_area, '') || ' → ' || coalesce(r.to_area, '')
             end as descr,
             r.fare as amt
        from public.rides r
       where r.customer_phone = any(v_variants)
         and r.status = 'completed'
         and r.created_at >= p_period_start and r.created_at < p_period_end
       union all
      select o.id as trip_id,
             case
               when o.store_id is null or o.source in ('general_delivery', 'merchant_delivery') then 'order_delivery'
               else 'order_store'
             end as svc_category,
             o.created_at as occ_at,
             coalesce(o.store_name, o.items_summary, 'طلب') as descr,
             o.total as amt
        from public.orders o
       where o.customer_phone = any(v_variants)
         and o.status = 'delivered'
         and o.created_at >= p_period_start and o.created_at < p_period_end
    )
    select trip_id as id, svc_category as service_category, occ_at as occurred_at, descr as description, amt as amount
      from combined
     where p_category is null or svc_category = p_category
     order by occ_at desc
     limit greatest(coalesce(p_limit, 50), 1);
end;
$$;

grant execute on function public.get_customer_trip_line_items(text, timestamptz, timestamptz, text, int) to anon, authenticated;
