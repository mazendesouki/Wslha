-- security-266: get_driver_today_online_minutes used date_trunc('day', now())
-- for "today", which is UTC midnight — 2 hours off from Cairo midnight
-- (Africa/Cairo is UTC+2 year-round, no DST). A driver working past
-- midnight Cairo time but before 2am Cairo time would see last night's
-- shift still counted (or not yet reset) depending on exactly when they
-- checked, since the app's "today" boundary silently didn't match their
-- own. Same (now() at time zone 'Africa/Cairo')::date idiom already used
-- by the recurring-ride scheduler (db/security-108/131) for the same
-- reason.
-- آمن لإعادة التشغيل — safe to re-run.
create or replace function public.get_driver_today_online_minutes(p_driver_phone text)
returns int
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_today date := (now() at time zone 'Africa/Cairo')::date;
  v_day_start timestamptz := v_today::timestamp at time zone 'Africa/Cairo';
  v_minutes int;
begin
  select coalesce(sum(
    extract(epoch from (
      least(coalesce(ended_at, now()), now()) - greatest(started_at, v_day_start)
    ))
  ) / 60, 0)::int
  into v_minutes
  from public.driver_online_sessions
  where driver_phone = p_driver_phone
    and coalesce(ended_at, now()) > v_day_start;

  return greatest(v_minutes, 0);
end;
$function$;
