-- security-269: let get_driver_online_sessions (security-267) optionally
-- scope to one Cairo-local calendar day, so the performance screen's daily
-- card can list exactly the sessions that make up that day's total instead
-- of only ever showing the most recent N sessions overall. When p_date is
-- given, both the reported duration and the matched earnings are clipped
-- to that day's portion of the session (same clipping
-- get_driver_daily_summaries already does for online_minutes) — so the
-- rows actually sum to the daily card's own totals for a session that
-- happens to span midnight, instead of double-counting the other day's
-- share of it.
-- آمن لإعادة التشغيل — safe to re-run.

drop function if exists public.get_driver_online_sessions(text, int);

create or replace function public.get_driver_online_sessions(
  p_driver_phone text, p_limit int default 30, p_date date default null
)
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
  v_day_start timestamptz;
  v_day_end   timestamptz;
begin
  if p_driver_phone is null or length(trim(p_driver_phone)) = 0 then
    raise exception 'driver_phone_required';
  end if;
  v_local := case when p_driver_phone like '+20%' then '0'||substr(p_driver_phone,4) else p_driver_phone end;
  v_intl  := case when p_driver_phone like '0%'   then '+2'||p_driver_phone           else p_driver_phone end;

  if p_date is not null then
    v_day_start := p_date::timestamp at time zone 'Africa/Cairo';
    v_day_end   := (p_date + 1)::timestamp at time zone 'Africa/Cairo';
  end if;

  return query
    select
      s.id,
      s.started_at,
      s.ended_at,
      (extract(epoch from (w.eff_end - w.eff_start)) / 60)::int as duration_minutes,
      coalesce(e.earnings, 0) as earnings,
      coalesce(e.trips, 0) as trips
    from public.driver_online_sessions s
    cross join lateral (
      select
        greatest(s.started_at, coalesce(v_day_start, s.started_at)) as eff_start,
        least(coalesce(s.ended_at, now()), coalesce(v_day_end, coalesce(s.ended_at, now()))) as eff_end
    ) w
    left join lateral (
      select sum(wt.amount) as earnings, count(distinct wt.reference_id) as trips
      from public.wallet_transactions wt
      where wt.phone in (v_local, v_intl)
        and wt.type = 'earning'
        and wt.created_at >= w.eff_start
        and wt.created_at < w.eff_end
    ) e on true
    where s.driver_phone = p_driver_phone
      and (p_date is null or (coalesce(s.ended_at, now()) > v_day_start and s.started_at < v_day_end))
    order by s.started_at desc
    limit greatest(coalesce(p_limit, 30), 1);
end;
$$;

revoke all on function public.get_driver_online_sessions(text, int, date) from public;
grant execute on function public.get_driver_online_sessions(text, int, date) to anon, authenticated;
