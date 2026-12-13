-- security-268: Driver Daily Work Summary & Performance Analytics (Phase 1).
-- Builds entirely on data that already exists — no new facts are recorded,
-- just aggregated per Cairo-local calendar day:
--   * online/idle/active minutes      -> driver_online_sessions (security-256)
--                                         + rides/orders accepted_at..completed_at/
--                                         delivered_at, joined the same way
--                                         get_driver_trip_line_items (security-238)
--                                         already joins them via wallet_transactions'
--                                         reference_id (never by phone — rides/
--                                         orders.driver_phone has historical format
--                                         drift that wallet_transactions.phone's
--                                         variant-matching already works around).
--   * gross/net earnings              -> same wallet_transactions type='earning'
--                                         rows get_driver_earnings_by_category
--                                         already treats as the source of truth;
--                                         gross = the underlying ride.fare/
--                                         order.delivery_fee, net = wt.amount,
--                                         commission = the difference (no need
--                                         to re-read the platform-side
--                                         commission rows at all).
--   * registered expenses             -> vehicle_service_logs.cost (fuel +
--                                         maintenance, security-134) — shown
--                                         informationally, NOT subtracted from
--                                         net_earnings (nothing in this app
--                                         auto-deducts these from the wallet).
--   * accepted/rejected/expired       -> dispatch_offers.status (security-15)
--   * driver cancellations            -> ride_driver_cancellations
--
-- Evaluation thresholds live in app_settings (same mechanism commission
-- rates / min fares already use) so an admin can retune them without a
-- migration — seeded here with a starting estimate (real usage data is
-- still too sparse on this project for a statistically solid baseline;
-- revisit once more days of data accumulate). "insufficient_data" is a
-- distinct outcome from "poor" specifically so a quiet day with no offers
-- sent (not the driver's fault) never reads as bad performance.
-- آمن لإعادة التشغيل — safe to re-run.

insert into public.app_settings (key, value) values
  ('driver_perf_excellent_per_hour', '100'),
  ('driver_perf_good_per_hour', '60'),
  ('driver_perf_average_per_hour', '30'),
  ('driver_perf_min_online_minutes', '60')
on conflict (key) do nothing;

create or replace function public.get_driver_daily_summaries(p_driver_phone text, p_days int default 14)
returns table(
  summary_date date,
  online_minutes int,
  active_minutes int,
  idle_minutes int,
  completed_rides int,
  completed_orders int,
  accepted_offers int,
  rejected_offers int,
  expired_offers int,
  driver_cancellations int,
  gross_earnings numeric,
  net_earnings numeric,
  commission_deducted numeric,
  registered_expenses numeric,
  avg_per_online_hour numeric,
  avg_per_trip numeric,
  utilization_rate numeric,
  evaluation text
)
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_variants text[];
  v_excellent numeric;
  v_good numeric;
  v_average numeric;
  v_min_minutes int;
  v_today date;
begin
  if p_driver_phone is null or length(trim(p_driver_phone)) = 0 then
    raise exception 'driver_phone_required';
  end if;
  v_variants := array[
    p_driver_phone,
    case when p_driver_phone like '+20%' then '0'||substr(p_driver_phone,4) else p_driver_phone end,
    case when p_driver_phone like '0%'   then '+2'||p_driver_phone           else p_driver_phone end
  ];

  select coalesce(nullif(value,'')::numeric, 100) into v_excellent from public.app_settings where key = 'driver_perf_excellent_per_hour';
  select coalesce(nullif(value,'')::numeric, 60)  into v_good      from public.app_settings where key = 'driver_perf_good_per_hour';
  select coalesce(nullif(value,'')::numeric, 30)  into v_average   from public.app_settings where key = 'driver_perf_average_per_hour';
  select coalesce(nullif(value,'')::int, 60)      into v_min_minutes from public.app_settings where key = 'driver_perf_min_online_minutes';
  v_excellent := coalesce(v_excellent, 100);
  v_good := coalesce(v_good, 60);
  v_average := coalesce(v_average, 30);
  v_min_minutes := coalesce(v_min_minutes, 60);

  v_today := (now() at time zone 'Africa/Cairo')::date;

  return query
  with days as (
    select (v_today - n)::date as d from generate_series(0, greatest(coalesce(p_days, 14), 1) - 1) as n
  ),
  bounds as (
    select d, (d::timestamp at time zone 'Africa/Cairo') as d_start, ((d + 1)::timestamp at time zone 'Africa/Cairo') as d_end
    from days
  ),
  online as (
    select b.d,
      coalesce(sum(extract(epoch from (least(coalesce(s.ended_at, now()), b.d_end) - greatest(s.started_at, b.d_start)))), 0) / 60.0 as minutes
    from bounds b
    left join public.driver_online_sessions s
      on s.driver_phone = p_driver_phone
     and coalesce(s.ended_at, now()) > b.d_start
     and s.started_at < b.d_end
    group by b.d
  ),
  earn as (
    select b.d, wt.id, wt.service_category, wt.amount,
      case when wt.service_category like 'ride%' then r.fare
           when wt.service_category like 'order%' then o.delivery_fee
           else null end as gross,
      case when wt.service_category like 'ride%' then r.accepted_at
           when wt.service_category like 'order%' then o.accepted_at
           else null end as leg_start,
      case when wt.service_category like 'ride%' then r.completed_at
           when wt.service_category like 'order%' then o.delivered_at
           else null end as leg_end
    from bounds b
    join public.wallet_transactions wt
      on wt.phone = any(v_variants) and wt.type = 'earning'
     and wt.created_at >= b.d_start and wt.created_at < b.d_end
    left join public.rides  r on wt.service_category like 'ride%'  and r.id::text = wt.reference_id
    left join public.orders o on wt.service_category like 'order%' and o.id::text = wt.reference_id
  ),
  earn_agg as (
    select b.d,
      count(e.id) filter (where e.service_category like 'ride%')  as completed_rides,
      count(e.id) filter (where e.service_category like 'order%') as completed_orders,
      coalesce(sum(e.gross), 0) as gross_earnings,
      coalesce(sum(e.amount), 0) as net_earnings,
      coalesce(sum(extract(epoch from (e.leg_end - e.leg_start)) / 60.0)
        filter (where e.leg_start is not null and e.leg_end is not null), 0) as active_minutes
    from bounds b
    left join earn e on e.d = b.d
    group by b.d
  ),
  offers as (
    select b.d,
      count(*) filter (where o.status = 'accepted') as accepted_offers,
      count(*) filter (where o.status = 'rejected') as rejected_offers,
      count(*) filter (where o.status = 'expired')  as expired_offers
    from bounds b
    left join public.dispatch_offers o
      on o.driver_phone = p_driver_phone
     and o.offered_at >= b.d_start and o.offered_at < b.d_end
    group by b.d
  ),
  cancels as (
    select b.d, count(c.id) as driver_cancellations
    from bounds b
    left join public.ride_driver_cancellations c
      on c.driver_phone = p_driver_phone
     and c.created_at >= b.d_start and c.created_at < b.d_end
    group by b.d
  ),
  expenses as (
    select b.d, coalesce(sum(v.cost), 0) as registered_expenses
    from bounds b
    left join public.vehicle_service_logs v
      on v.driver_phone = p_driver_phone
     and v.performed_at >= b.d_start and v.performed_at < b.d_end
    group by b.d
  )
  select
    b.d as summary_date,
    round(o_min.minutes)::int as online_minutes,
    round(least(ea.active_minutes, o_min.minutes))::int as active_minutes,
    round(greatest(o_min.minutes - ea.active_minutes, 0))::int as idle_minutes,
    ea.completed_rides::int,
    ea.completed_orders::int,
    coalesce(of.accepted_offers, 0)::int,
    coalesce(of.rejected_offers, 0)::int,
    coalesce(of.expired_offers, 0)::int,
    coalesce(cn.driver_cancellations, 0)::int,
    ea.gross_earnings,
    ea.net_earnings,
    (ea.gross_earnings - ea.net_earnings) as commission_deducted,
    ex.registered_expenses,
    case when o_min.minutes > 0 then round(ea.net_earnings / (o_min.minutes / 60.0), 2) else 0 end as avg_per_online_hour,
    case when (ea.completed_rides + ea.completed_orders) > 0
         then round(ea.net_earnings / (ea.completed_rides + ea.completed_orders), 2) else 0 end as avg_per_trip,
    case when o_min.minutes > 0 then round(least(ea.active_minutes, o_min.minutes) / o_min.minutes, 3) else 0 end as utilization_rate,
    case
      when o_min.minutes < v_min_minutes then 'insufficient_data'
      -- Zero signal of any kind (no offers dispatched AND no trips actually
      -- completed, e.g. via a negotiated ride_price_offers path that never
      -- goes through dispatch_offers at all) means nothing can be judged —
      -- not that the driver did badly. A trip that DID complete still goes
      -- through full scoring below even with zero dispatch_offers rows.
      when coalesce(of.accepted_offers,0) + coalesce(of.rejected_offers,0) + coalesce(of.expired_offers,0) = 0
           and (ea.completed_rides + ea.completed_orders) = 0 then 'insufficient_data'
      when (ea.net_earnings / (o_min.minutes / 60.0)) >= v_excellent then 'excellent'
      when (ea.net_earnings / (o_min.minutes / 60.0)) >= v_good then 'good'
      when (ea.net_earnings / (o_min.minutes / 60.0)) >= v_average then 'average'
      else 'poor'
    end as evaluation
  from bounds b
  join online o_min on o_min.d = b.d
  join earn_agg ea on ea.d = b.d
  left join offers of on of.d = b.d
  left join cancels cn on cn.d = b.d
  left join expenses ex on ex.d = b.d
  order by b.d desc;
end;
$$;

revoke all on function public.get_driver_daily_summaries(text, int) from public;
grant execute on function public.get_driver_daily_summaries(text, int) to anon, authenticated;
