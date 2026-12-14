-- security-267: "work hours log" for the driver app — list each continuous
-- online session (db/security-256's driver_online_sessions) with its
-- duration and the trip earnings made during it, so a driver can see e.g.
-- "worked 10 hours straight, earned X ج.م, then went offline, came back
-- and worked another 3 hours, earned Y ج.م" as separate rows instead of
-- just one running today's-total number.
--
-- "Earnings during the session" = the same wallet_transactions
-- type='earning' rows get_driver_earnings_by_category (security-235)
-- already treats as the source of truth for settled driver income —
-- credited by settle_ride_commission/settle_order_commission right when
-- a trip/order completes, so its created_at timestamp falls inside the
-- online session that was active at the time. No new hourly-wage concept
-- — this is a report over data that already exists.
-- آمن لإعادة التشغيل — safe to re-run.
create or replace function public.get_driver_online_sessions(p_driver_phone text, p_limit int default 30)
returns table(
  id uuid,
  started_at timestamptz,
  ended_at timestamptz,
  duration_minutes int,
  earnings numeric,
  trips bigint
)
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_local text;
  v_intl  text;
begin
  if p_driver_phone is null or length(trim(p_driver_phone)) = 0 then
    raise exception 'driver_phone_required';
  end if;
  v_local := case when p_driver_phone like '+20%' then '0'||substr(p_driver_phone,4) else p_driver_phone end;
  v_intl  := case when p_driver_phone like '0%'   then '+2'||p_driver_phone           else p_driver_phone end;

  return query
    select
      s.id,
      s.started_at,
      s.ended_at,
      (extract(epoch from (coalesce(s.ended_at, now()) - s.started_at)) / 60)::int as duration_minutes,
      coalesce(e.earnings, 0) as earnings,
      coalesce(e.trips, 0) as trips
    from public.driver_online_sessions s
    left join lateral (
      select sum(wt.amount) as earnings, count(distinct wt.reference_id) as trips
      from public.wallet_transactions wt
      where wt.phone in (v_local, v_intl)
        and wt.type = 'earning'
        and wt.created_at >= s.started_at
        and wt.created_at < coalesce(s.ended_at, now())
    ) e on true
    where s.driver_phone = p_driver_phone
    order by s.started_at desc
    limit greatest(coalesce(p_limit, 30), 1);
end;
$$;

revoke all on function public.get_driver_online_sessions(text, int) from public;
grant execute on function public.get_driver_online_sessions(text, int) to anon, authenticated;
