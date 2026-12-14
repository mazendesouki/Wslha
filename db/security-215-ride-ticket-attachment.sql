-- وصّلها — Airport booking: attach a photo of the flight ticket +
-- record flight number/airline, visible to the assigned driver only
-- (view-in-app, no download/share — see Flutter-side viewer).
--
-- New PRIVATE storage bucket `ride-tickets`, same security recipe as
-- security-125's `driver-docs` (the only other sensitive-document
-- bucket in this project) — NOT the old public `documents` bucket that
-- security-125 moved away from for exactly this reason. A ticket photo
-- carries the traveler's full legal name and booking reference, so it
-- gets the same "no public/anon read policy at all, reads only via a
-- short-lived signed URL generated server-side with the service role
-- key" treatment, not the public-URL pattern driver/vehicle photos use.
--
-- Upload is still a direct anon-key insert from the app (same as
-- driver-docs) — only reads are gated.
--
-- Two new RPCs, same phone-ownership pattern as every other
-- "own data only" function in this project (get_my_wallet_balance,
-- get_my_points_balance, ...):
--   - set_ride_ticket_attachment: only the ride's own customer can
--     attach/replace a ticket photo or set flight_number/airline_name.
--   - get_ride_ticket_attachment: only the ride's customer or its
--     assigned driver can read back the stored path (used by the
--     signed-URL API route below to decide whether to sign anything).
--
-- Safe to re-run.
set search_path = public, extensions;

insert into storage.buckets (id, name, public) values ('ride-tickets', 'ride-tickets', false)
on conflict (id) do nothing;

do $$
begin
  if not exists (
    select 1 from pg_policies
    where schemaname = 'storage' and tablename = 'objects' and policyname = 'anon upload ride-tickets'
  ) then
    create policy "anon upload ride-tickets" on storage.objects
    for insert to anon, authenticated
    with check (bucket_id = 'ride-tickets');
  end if;
end $$;

alter table public.rides add column if not exists ticket_attachment_path text;
alter table public.rides add column if not exists flight_number text;
alter table public.rides add column if not exists airline_name text;

create or replace function public.set_ride_ticket_attachment(
  p_ride_id uuid,
  p_customer_phone text,
  p_ticket_attachment_path text,
  p_flight_number text,
  p_airline_name text
) returns boolean
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $$
declare
  v_rows int;
  v_phone_variants text[] := array[p_customer_phone,
    case when p_customer_phone like '+20%' then '0'||substr(p_customer_phone,4) else p_customer_phone end,
    case when p_customer_phone like '0%'   then '+2'||p_customer_phone           else p_customer_phone end];
begin
  update public.rides
     set ticket_attachment_path = coalesce(p_ticket_attachment_path, ticket_attachment_path),
         flight_number = coalesce(p_flight_number, flight_number),
         airline_name = coalesce(p_airline_name, airline_name)
   where id = p_ride_id
     and customer_phone = any(v_phone_variants);
  get diagnostics v_rows = row_count;
  return v_rows > 0;
end;
$$;

create or replace function public.get_ride_ticket_attachment(p_ride_id uuid, p_phone text)
returns text
language plpgsql
stable
security definer
set search_path to 'public', 'extensions'
as $$
declare
  v_ride record;
  v_phone_variants text[] := array[p_phone,
    case when p_phone like '+20%' then '0'||substr(p_phone,4) else p_phone end,
    case when p_phone like '0%'   then '+2'||p_phone           else p_phone end];
begin
  select customer_phone, driver_phone, ticket_attachment_path into v_ride
  from public.rides where id = p_ride_id;

  if v_ride.customer_phone is null then
    return null; -- ride not found
  end if;

  if v_ride.customer_phone = any(v_phone_variants) or v_ride.driver_phone = any(v_phone_variants) then
    return v_ride.ticket_attachment_path;
  end if;

  return null; -- not this ride's customer or assigned driver
end;
$$;
