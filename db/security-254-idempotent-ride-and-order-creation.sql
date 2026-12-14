-- Weak/dropped-connection safety for the two highest-stakes customer writes.
--
-- ride_repository.dart's createRide() and checkout_sheet.dart's order
-- insert were both deliberately left out of core/error_messages.dart's
-- withConnectivityRetry: neither 'rides' nor 'orders' had any uniqueness
-- beyond their own server-generated id, so a blind retry on a connectivity
-- error risked a silent duplicate ride/order if the original request had
-- actually reached and committed on the server but its success response
-- was what got lost to the same connection drop (see those two call
-- sites' doc comments for the full reasoning).
--
-- These two RPCs take a client-generated client_request_id and make the
-- insert idempotent on it: a retry that reuses the same id returns the
-- original row instead of inserting a second one. That's what lets the
-- Flutter client now wrap both calls in withConnectivityRetry safely.
-- Existing INSERT triggers (guard_ride_fare, guard_store_order_pricing,
-- loyalty points, etc.) are unaffected — they fire on the INSERT itself
-- the same way regardless of whether it's issued directly via PostgREST
-- or from inside a plpgsql function.

alter table public.rides add column if not exists client_request_id uuid;
create unique index if not exists rides_client_request_id_uq
  on public.rides (client_request_id) where client_request_id is not null;

alter table public.orders add column if not exists client_request_id uuid;
create unique index if not exists orders_client_request_id_uq
  on public.orders (client_request_id) where client_request_id is not null;

create or replace function public.create_ride_idempotent(
  p_client_request_id uuid,
  p_customer_phone text,
  p_customer_name text,
  p_from_area text,
  p_from_lat double precision,
  p_from_lng double precision,
  p_to_area text,
  p_to_lat double precision,
  p_to_lng double precision,
  p_distance_km double precision,
  p_fare int,
  p_eta_minutes int,
  p_passengers int,
  p_payment text,
  p_ride_type text default 'local',
  p_stops jsonb default null,
  p_is_negotiable boolean default false,
  p_quality_tier text default null,
  p_scheduled_at timestamptz default null,
  p_coupon_code text default null,
  p_vehicle_model text default null,
  p_vehicle_year int default null
) returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_existing jsonb;
  v_row public.rides%rowtype;
begin
  if p_client_request_id is not null then
    select to_jsonb(r) into v_existing from public.rides r where r.client_request_id = p_client_request_id;
    if v_existing is not null then
      return v_existing;
    end if;
  end if;

  insert into public.rides (
    client_request_id, customer_phone, customer_name,
    from_area, from_lat, from_lng, to_area, to_lat, to_lng,
    distance_km, fare, eta_minutes, passengers, payment, status,
    ride_type, is_negotiable, stops, airport_quality_tier, coupon_code,
    scheduled_at, vehicle_model, vehicle_year
  ) values (
    p_client_request_id, p_customer_phone, p_customer_name,
    p_from_area, p_from_lat, p_from_lng, p_to_area, p_to_lat, p_to_lng,
    p_distance_km, p_fare, p_eta_minutes, p_passengers, p_payment,
    case when p_scheduled_at is not null then 'scheduled' else 'pending' end,
    p_ride_type, p_is_negotiable,
    coalesce(p_stops, '[]'::jsonb),
    case when p_quality_tier is not null and p_quality_tier <> 'regular' then p_quality_tier else null end,
    p_coupon_code, p_scheduled_at, p_vehicle_model, p_vehicle_year
  )
  returning * into v_row;

  return to_jsonb(v_row);
exception
  when unique_violation then
    -- Lost the race against a concurrent retry of the same request;
    -- return whichever row actually got committed.
    select to_jsonb(r) into v_existing from public.rides r where r.client_request_id = p_client_request_id;
    return v_existing;
end;
$function$;

create or replace function public.create_order_idempotent(
  p_client_request_id uuid,
  p_code text,
  p_store_id text,
  p_store_name text,
  p_store_lat double precision,
  p_store_lng double precision,
  p_customer_name text,
  p_customer_phone text,
  p_area text,
  p_address text,
  p_items jsonb,
  p_items_summary text,
  p_subtotal numeric,
  p_delivery_fee numeric,
  p_total numeric,
  p_payment text,
  p_payment_wallet_provider text default null,
  p_payment_wallet_number text default null
) returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_existing jsonb;
  v_row public.orders%rowtype;
begin
  if p_client_request_id is not null then
    select to_jsonb(o) into v_existing from public.orders o where o.client_request_id = p_client_request_id;
    if v_existing is not null then
      return v_existing;
    end if;
  end if;

  insert into public.orders (
    client_request_id, code, store_id, store_name, store_lat, store_lng,
    customer_name, customer_phone, area, address, items, items_summary,
    subtotal, delivery_fee, total, payment, status,
    payment_wallet_provider, payment_wallet_number
  ) values (
    p_client_request_id, p_code, p_store_id, p_store_name, p_store_lat, p_store_lng,
    p_customer_name, p_customer_phone, p_area, p_address, p_items, p_items_summary,
    p_subtotal, p_delivery_fee, p_total, p_payment, 'pending',
    p_payment_wallet_provider, p_payment_wallet_number
  )
  returning * into v_row;

  return to_jsonb(v_row);
exception
  when unique_violation then
    select to_jsonb(o) into v_existing from public.orders o where o.client_request_id = p_client_request_id;
    return v_existing;
end;
$function$;
