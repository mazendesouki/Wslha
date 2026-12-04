-- وصّلها — Phase 3 of the wallet redesign: the customer-side counterpart
-- to the driver earnings dashboard (security-235) — how much a customer
-- spent, broken down by service (local/external/airport ride, store
-- order, delivery order) for a given day/week/month/year.
--
-- Unlike the driver side, this does NOT read wallet_transactions — most
-- rides/orders are paid cash or a wallet-to-wallet transfer outside the
-- app, never touching the customer's own in-app wallet balance/ledger, so
-- wallet_transactions would undercount almost everything. Reads rides/
-- orders directly instead (same tables guard_ride_fare()/
-- guard_store_order_pricing() already treat as the source of truth for
-- what was actually charged).
--
-- Safe to re-run (CREATE OR REPLACE FUNCTION).
set search_path = public, extensions;

create or replace function public.get_customer_spending_by_category(
  p_customer_phone text, p_period text default 'month', p_period_start timestamptz default null
)
returns table(service_category text, trips bigint, total_spent numeric, avg_per_trip numeric)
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
  v_unit  text;
  v_start timestamptz;
  v_end   timestamptz;
begin
  if p_customer_phone is null or length(trim(p_customer_phone)) = 0 then
    raise exception 'customer_phone_required';
  end if;

  v_unit := case
    when p_period = 'day' then 'day'
    when p_period = 'week' then 'week'
    when p_period = 'year' then 'year'
    else 'month'
  end;
  v_start := date_trunc(v_unit, coalesce(p_period_start, now()));
  v_end   := v_start + case v_unit
    when 'day' then interval '1 day'
    when 'week' then interval '1 week'
    when 'year' then interval '1 year'
    else interval '1 month'
  end;

  return query
    with combined as (
      select
        case
          when r.ride_type = 'airport'  then 'ride_airport'
          when r.ride_type = 'external' then 'ride_external'
          else 'ride_local'
        end as category,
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
        o.total as amount
      from public.orders o
      where o.customer_phone = any(v_variants)
        and o.status = 'delivered'
        and o.created_at >= v_start and o.created_at < v_end
    )
    select category as service_category,
           count(*) as trips,
           coalesce(sum(amount), 0) as total_spent,
           round(coalesce(avg(amount), 0), 2) as avg_per_trip
      from combined
     group by category
     order by 3 desc;
end;
$$;

grant execute on function public.get_customer_spending_by_category(text, text, timestamptz) to anon, authenticated;
