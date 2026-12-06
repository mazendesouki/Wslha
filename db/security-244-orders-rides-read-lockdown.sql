-- وصّلها — Phase 2 of the RLS/RPC foundation (phase 1 was stores,
-- security-243): orders/rides had the exact same fully-open anon/
-- authenticated SELECT grant stores did, with zero RLS policies —
-- anyone could `select * from orders` or `rides` with no login at all
-- and read every customer/driver's name, phone, address, and full order/
-- ride history on the platform. UPDATE/DELETE were already locked down
-- (security-48); this closes the read side the same way.
--
-- Unlike stores, column-level grants don't fit here — almost every
-- column on these two tables is sensitive (customer_name, customer_phone,
-- driver_phone, driver_name, address, area, notes...), there's no small
-- excluded set. So this uses real row-level RLS for the one category
-- where it actually works safely (rows with no identity dependency —
-- "unclaimed work" visible to any driver by design), and
-- security-definer RPCs for everything else (admin bulk reads, "my own
-- records" reads, and "I have the id/link" reads) — same split already
-- used for every write path on these tables.
--
-- Safe to re-run (DO-guarded ALTER TABLE/POLICY; CREATE OR REPLACE FUNCTION).
set search_path = public, extensions;

-- ── 1) enable RLS + the one genuinely-public read pattern ───────────────
-- An order/ride not yet claimed by any driver (status='preparing'/
-- 'pending' AND driver_phone IS NULL) is meant to be visible to any
-- driver browsing for work — visibility here depends only on the row's
-- own state, never on who's asking, so a real RLS policy is both correct
-- and sufficient (no identity-spoofing concern — the predicate only
-- narrows the pool, it was never meant to be per-driver in the first
-- place). This is also the exact predicate security-48's own claim
-- functions already enforce (driver_phone is null and status = ...), and
-- the documented design intent behind the negotiable/airport pools
-- (security-35/65): is_negotiable=true and ride_type='airport' rows are
-- always a subset of status='pending' AND driver_phone IS NULL while
-- still unclaimed, so one policy covers the plain pending pool and both
-- special pools at once.
alter table public.orders enable row level security;
alter table public.rides  enable row level security;

-- RLS was already technically "enabled" by a much older migration
-- (security07rlslockdown.sql) — but with a wide-open `using (true)`
-- policy per table, which is functionally identical to no RLS at all:
-- Postgres OR's every applicable policy together for a given command,
-- so a `true` policy defeats any other, more restrictive one alongside
-- it. These need dropping, not just adding to, or the pool policy below
-- changes nothing.
drop policy if exists "orders_select_all" on public.orders;
drop policy if exists "orders_insert_all" on public.orders;
drop policy if exists "rides_select_all" on public.rides;
drop policy if exists "rides_insert_all" on public.rides;

drop policy if exists "orders_select_unclaimed_pool" on public.orders;
create policy "orders_select_unclaimed_pool" on public.orders for select to anon, authenticated
  using (status = 'preparing' and driver_phone is null);

drop policy if exists "rides_select_unclaimed_pool" on public.rides;
create policy "rides_select_unclaimed_pool" on public.rides for select to anon, authenticated
  using (status = 'pending' and driver_phone is null);

-- Enabling RLS affects every command, not just SELECT — INSERT was
-- deliberately left open (new order/ride creation, same design as
-- stores_insert_public/security-171) and needs its own explicit policy
-- or it would now be default-denied too.
drop policy if exists "orders_insert_public" on public.orders;
create policy "orders_insert_public" on public.orders for insert to anon, authenticated with check (true);
drop policy if exists "rides_insert_public" on public.rides;
create policy "rides_insert_public" on public.rides for insert to anon, authenticated with check (true);

-- ── 2) "I have the id/link" reads — order/ride invoice screens, ────────
-- tracking links. No ownership check: the UUID itself is the only thing
-- that ever gated this (a shareable-link design), same residual exposure
-- as before, just no longer reachable via a blanket table scan.
create or replace function public.get_order_by_id(p_order_id uuid)
returns setof public.orders
language sql
stable
security definer
set search_path = public, extensions
as $$
  select * from public.orders where id = p_order_id;
$$;
grant execute on function public.get_order_by_id(uuid) to anon, authenticated;

create or replace function public.get_ride_by_id(p_ride_id uuid)
returns setof public.rides
language sql
stable
security definer
set search_path = public, extensions
as $$
  select * from public.rides where id = p_ride_id;
$$;
grant execute on function public.get_ride_by_id(uuid) to anon, authenticated;

-- ── 3) "my own records" reads — phone-variant match on either role ─────
-- column (customer_phone OR driver_phone) — same trust model every other
-- get_my_* function in this project already has (the caller supplies
-- their own phone, unverified at the DB layer); callers that can instead
-- use the token-verified /api/history/* routes should prefer those — this
-- exists for the cases that genuinely can't (uncapped "lifetime stats"
-- reads, and any raw-REST fallback for a session with no token yet).
create or replace function public.get_my_orders(p_phone text)
returns setof public.orders
language sql
stable
security definer
set search_path = public, extensions
as $$
  select * from public.orders
   where p_phone is not null and length(trim(p_phone)) > 0
     and (customer_phone in (p_phone,
                              case when p_phone like '+20%' then '0'||substr(p_phone,4) else p_phone end,
                              case when p_phone like '0%'   then '+2'||p_phone           else p_phone end)
          or driver_phone in (p_phone,
                              case when p_phone like '+20%' then '0'||substr(p_phone,4) else p_phone end,
                              case when p_phone like '0%'   then '+2'||p_phone           else p_phone end))
   order by created_at desc;
$$;
grant execute on function public.get_my_orders(text) to anon, authenticated;

create or replace function public.get_my_rides(p_phone text)
returns setof public.rides
language sql
stable
security definer
set search_path = public, extensions
as $$
  select * from public.rides
   where p_phone is not null and length(trim(p_phone)) > 0
     and (customer_phone in (p_phone,
                              case when p_phone like '+20%' then '0'||substr(p_phone,4) else p_phone end,
                              case when p_phone like '0%'   then '+2'||p_phone           else p_phone end)
          or driver_phone in (p_phone,
                              case when p_phone like '+20%' then '0'||substr(p_phone,4) else p_phone end,
                              case when p_phone like '0%'   then '+2'||p_phone           else p_phone end))
   order by created_at desc;
$$;
grant execute on function public.get_my_rides(text) to anon, authenticated;

-- ── 4) admin bulk/filtered reads — same _check_admin gate (security-48/ ─
-- 159) as every other admin RPC. Filters are all optional (null = no
-- filter on that column) so one function covers every admin.astro list
-- view instead of one RPC per filter combination.
create or replace function public.admin_list_orders(
  p_admin_phone text, p_admin_password text,
  p_limit int default 500, p_status text default null,
  p_store_id text default null, p_source text default null,
  p_since timestamptz default null
)
returns setof public.orders
language plpgsql
security definer
set search_path = public, extensions
as $$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return; end if;
  return query
    select * from public.orders
     where (p_status is null or status = p_status)
       and (p_store_id is null or store_id = p_store_id)
       and (p_source is null or source = p_source)
       and (p_since is null or created_at >= p_since)
     order by created_at desc
     limit p_limit;
end;
$$;
grant execute on function public.admin_list_orders(text, text, int, text, text, text, timestamptz) to anon, authenticated;

create or replace function public.admin_list_rides(
  p_admin_phone text, p_admin_password text,
  p_limit int default 500, p_status text default null,
  p_since timestamptz default null
)
returns setof public.rides
language plpgsql
security definer
set search_path = public, extensions
as $$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return; end if;
  return query
    select * from public.rides
     where (p_status is null or status = p_status)
       and (p_since is null or created_at >= p_since)
     order by created_at desc
     limit p_limit;
end;
$$;
grant execute on function public.admin_list_rides(text, text, int, text, timestamptz) to anon, authenticated;

create or replace function public.admin_get_orders_by_phone(p_admin_phone text, p_admin_password text, p_phone text)
returns setof public.orders
language plpgsql
security definer
set search_path = public, extensions
as $$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return; end if;
  return query
    select * from public.orders
     where customer_phone in (p_phone,
                              case when p_phone like '+20%' then '0'||substr(p_phone,4) else p_phone end,
                              case when p_phone like '0%'   then '+2'||p_phone           else p_phone end)
        or driver_phone in (p_phone,
                              case when p_phone like '+20%' then '0'||substr(p_phone,4) else p_phone end,
                              case when p_phone like '0%'   then '+2'||p_phone           else p_phone end)
     order by created_at desc;
end;
$$;
grant execute on function public.admin_get_orders_by_phone(text, text, text) to anon, authenticated;

create or replace function public.admin_get_rides_by_phone(p_admin_phone text, p_admin_password text, p_phone text)
returns setof public.rides
language plpgsql
security definer
set search_path = public, extensions
as $$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return; end if;
  return query
    select * from public.rides
     where customer_phone in (p_phone,
                              case when p_phone like '+20%' then '0'||substr(p_phone,4) else p_phone end,
                              case when p_phone like '0%'   then '+2'||p_phone           else p_phone end)
        or driver_phone in (p_phone,
                              case when p_phone like '+20%' then '0'||substr(p_phone,4) else p_phone end,
                              case when p_phone like '0%'   then '+2'||p_phone           else p_phone end)
     order by created_at desc;
end;
$$;
grant execute on function public.admin_get_rides_by_phone(text, text, text) to anon, authenticated;

create or replace function public.admin_get_orders_by_store(p_admin_phone text, p_admin_password text, p_store_id text, p_limit int default 500)
returns setof public.orders
language plpgsql
security definer
set search_path = public, extensions
as $$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return; end if;
  return query
    select * from public.orders where store_id = p_store_id order by created_at desc limit p_limit;
end;
$$;
grant execute on function public.admin_get_orders_by_store(text, text, text, int) to anon, authenticated;

-- ── 6) merchant's own store orders — ownership-gated, not phone-keyed ───
-- (a store's orders aren't under the merchant's own phone column like
-- get_my_orders assumes; merchant_set_wallet_numbers/security-232 already
-- established this exact ownership-check pattern for stores). Covers
-- merchant_repository.dart's getOrders/getOrderHistory/watchOrders,
-- merchant-dashboard.astro's loadStats/loadOrders/loadSalesHistory,
-- restaurant-orders.astro's loadOrders, and api/history/merchant-orders.ts.
create or replace function public.get_my_store_orders(
  p_merchant_phone text, p_store_id text,
  p_statuses text[] default null, p_limit int default 200
)
returns setof public.orders
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_owns boolean;
  v_merchant_variants text[] := array[
    p_merchant_phone,
    case when p_merchant_phone like '+20%' then '0'||substr(p_merchant_phone,4) else p_merchant_phone end,
    case when p_merchant_phone like '0%'   then '+2'||p_merchant_phone           else p_merchant_phone end
  ];
begin
  select exists(select 1 from public.stores where id = p_store_id and owner_phone = any(v_merchant_variants)) into v_owns;
  if not v_owns then raise exception 'not_your_store'; end if;

  return query
    select * from public.orders
     where store_id = p_store_id
       and (p_statuses is null or status = any(p_statuses))
     order by created_at desc
     limit p_limit;
end;
$$;
grant execute on function public.get_my_store_orders(text, text, text[], int) to anon, authenticated;

-- ── 5) narrow public feature RPC ────────────────────────────────────────
-- ratings_repository.dart's storeTopItems() ("top rated items" display)
-- only ever needs code+items for a known store's own order codes, never
-- any customer PII — column-limited to just that, not ownership/admin-gated.
create or replace function public.get_order_items_by_codes(p_store_id text, p_codes text[])
returns table(code text, items jsonb)
language sql
stable
security definer
set search_path = public, extensions
as $$
  select o.code, o.items from public.orders o
   where o.store_id = p_store_id and o.code = any(p_codes);
$$;
grant execute on function public.get_order_items_by_codes(text, text[]) to anon, authenticated;
