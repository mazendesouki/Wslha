-- Driver home screen redesign: "today's working hours" stat has no
-- existing data source (no clock-in/session table). This adds one.

create table if not exists public.driver_online_sessions (
  id uuid primary key default gen_random_uuid(),
  driver_phone text not null,
  started_at timestamptz not null default now(),
  ended_at timestamptz
);

create index if not exists driver_online_sessions_phone_idx
  on public.driver_online_sessions (driver_phone, started_at);

-- At most one open (ended_at is null) session per driver at a time.
create unique index if not exists driver_online_sessions_open_uq
  on public.driver_online_sessions (driver_phone) where ended_at is null;

create or replace function public.driver_start_online_session(p_driver_phone text)
returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  -- Close any dangling open session first (e.g. the app was killed/crashed
  -- while online last time without ever calling go-offline), so the
  -- unique index above never blocks a fresh go-online.
  update public.driver_online_sessions
     set ended_at = now()
   where driver_phone = p_driver_phone and ended_at is null;

  insert into public.driver_online_sessions (driver_phone) values (p_driver_phone);
end;
$function$;

create or replace function public.driver_end_online_session(p_driver_phone text)
returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  update public.driver_online_sessions
     set ended_at = now()
   where driver_phone = p_driver_phone and ended_at is null;
end;
$function$;

-- Sum of today's online time, clipping any session that started before
-- today or is still ongoing (ended_at is null) to the part that actually
-- falls within today.
create or replace function public.get_driver_today_online_minutes(p_driver_phone text)
returns int
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_day_start timestamptz := date_trunc('day', now());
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
