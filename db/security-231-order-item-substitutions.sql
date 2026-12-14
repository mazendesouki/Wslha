-- وصّلها — Merchant-requested: when a store item is actually out of
-- stock after the order is placed, let the merchant suggest a real
-- substitute from their own catalog instead of silently swapping it (or
-- just rejecting the whole order). The customer must explicitly approve
-- or reject the suggestion before anything changes — nothing is swapped
-- behind their back. If the customer never responds, the merchant picks
-- how long to wait (per substitution, not a fixed platform default); a
-- cron sweep auto-resolves it (ships without that item) once that window
-- passes, so the merchant never gets stuck waiting indefinitely.
--
-- Only usable while the order is still 'preparing' — once a driver is
-- dispatched ('on_the_way'), it's too late to swap an item inside it.
--
-- Price changes reuse the exact same per-item pricing logic
-- guard_store_order_pricing() (security-56/229) already uses for a new
-- order, factored into a shared internal helper so both this feature and
-- that trigger stay in agreement about how an order's total is derived —
-- never two separate copies of the same math.
--
-- Safe to re-run (CREATE TABLE/FUNCTION IF NOT EXISTS / OR REPLACE,
-- cron.schedule with a fixed jobname replaces the existing schedule).
set search_path = public, extensions;

create table if not exists public.order_item_substitutions (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders(id) on delete cascade,
  item_product_id text not null,
  item_name text not null,
  item_qty numeric not null,
  item_price numeric not null,
  suggested_products jsonb not null,
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected')),
  chosen_product_id text,
  merchant_note text,
  timeout_minutes int not null default 10,
  expires_at timestamptz not null,
  auto_resolved boolean not null default false,
  created_at timestamptz not null default now(),
  responded_at timestamptz
);
create index if not exists idx_order_item_substitutions_order on public.order_item_substitutions(order_id);
create index if not exists idx_order_item_substitutions_pending_expiry on public.order_item_substitutions(expires_at) where status = 'pending';

alter table public.order_item_substitutions enable row level security;
revoke all on public.order_item_substitutions from anon, authenticated;

-- Shared by customer_respond_item_substitution and the expiry sweep below
-- — re-derives subtotal/delivery_fee/total from orders.items' CURRENT
-- contents against live product prices, same per-item logic
-- guard_store_order_pricing() uses at INSERT time, just as an UPDATE
-- instead (that trigger only fires on INSERT, never UPDATE, so it can't
-- be reused directly here).
create or replace function public._recompute_order_item_pricing(p_order_id uuid)
returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_item jsonb;
  v_qty numeric;
  v_product_price numeric;
  v_computed_subtotal numeric := 0;
  v_store_id text;
  v_store_delivery_fee numeric;
  v_items jsonb;
begin
  select items, store_id into v_items, v_store_id from public.orders where id = p_order_id;
  if v_items is null or jsonb_typeof(v_items) <> 'array' then
    return;
  end if;

  for v_item in select * from jsonb_array_elements(v_items)
  loop
    v_qty := coalesce((v_item->>'qty')::numeric, 1);
    v_product_price := null;
    if v_item->>'id' is not null then
      select price into v_product_price
        from public.products
       where id::text = v_item->>'id' and store_id::text = v_store_id;
    end if;
    if v_product_price is not null then
      v_computed_subtotal := v_computed_subtotal + v_product_price * v_qty;
    else
      v_computed_subtotal := v_computed_subtotal + coalesce((v_item->>'price')::numeric, 0) * v_qty;
    end if;
  end loop;

  select delivery_fee into v_store_delivery_fee from public.stores where id::text = v_store_id;

  update public.orders
     set subtotal = v_computed_subtotal,
         delivery_fee = coalesce(v_store_delivery_fee, delivery_fee, 0),
         total = v_computed_subtotal + coalesce(v_store_delivery_fee, delivery_fee, 0)
   where id = p_order_id;
end;
$$;

create or replace function public.merchant_propose_item_substitution(
  p_order_id uuid, p_merchant_phone text, p_item_product_id text,
  p_suggested_product_ids text[], p_timeout_minutes int default 10,
  p_note text default null
)
returns uuid
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_order public.orders%rowtype; v_owns boolean;
  v_merchant_variants text[] := array[
    p_merchant_phone,
    case when p_merchant_phone like '+20%' then '0'||substr(p_merchant_phone,4) else p_merchant_phone end,
    case when p_merchant_phone like '0%'   then '+2'||p_merchant_phone           else p_merchant_phone end
  ];
  v_item jsonb;
  v_item_name text; v_item_qty numeric; v_item_price numeric;
  v_found boolean := false;
  v_suggested jsonb;
  v_id uuid;
  v_timeout int;
begin
  select * into v_order from public.orders where id = p_order_id for update;
  if not found then raise exception 'order_not_found'; end if;

  select exists(select 1 from public.stores where id = v_order.store_id and owner_phone = any(v_merchant_variants)) into v_owns;
  if not v_owns then raise exception 'not_your_store'; end if;
  if v_order.status <> 'preparing' then raise exception 'order_not_preparing'; end if;

  if exists(
    select 1 from public.order_item_substitutions
    where order_id = p_order_id and item_product_id = p_item_product_id and status = 'pending'
  ) then
    raise exception 'substitution_already_pending';
  end if;

  for v_item in select * from jsonb_array_elements(coalesce(v_order.items, '[]'::jsonb))
  loop
    if v_item->>'id' = p_item_product_id then
      v_item_name := v_item->>'name';
      v_item_qty := coalesce((v_item->>'qty')::numeric, 1);
      v_item_price := coalesce((v_item->>'price')::numeric, 0);
      v_found := true;
      exit;
    end if;
  end loop;
  if not v_found then raise exception 'item_not_in_order'; end if;

  select coalesce(jsonb_agg(jsonb_build_object('id', id::text, 'name', name, 'price', price, 'emoji', emoji)), '[]'::jsonb)
    into v_suggested
    from public.products
   where store_id = v_order.store_id and id::text = any(p_suggested_product_ids) and coalesce(is_available, true);

  if jsonb_array_length(v_suggested) = 0 then raise exception 'no_valid_suggestions'; end if;

  v_timeout := greatest(coalesce(p_timeout_minutes, 10), 1);

  insert into public.order_item_substitutions (
    order_id, item_product_id, item_name, item_qty, item_price,
    suggested_products, merchant_note, timeout_minutes, expires_at
  ) values (
    p_order_id, p_item_product_id, v_item_name, v_item_qty, v_item_price,
    v_suggested, p_note, v_timeout, now() + (v_timeout || ' minutes')::interval
  ) returning id into v_id;

  return v_id;
end;
$$;

create or replace function public.customer_respond_item_substitution(
  p_substitution_id uuid, p_customer_phone text, p_decision text, p_chosen_product_id text default null
)
returns boolean
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_sub public.order_item_substitutions%rowtype;
  v_order public.orders%rowtype;
  v_customer_variants text[] := array[
    p_customer_phone,
    case when p_customer_phone like '+20%' then '0'||substr(p_customer_phone,4) else p_customer_phone end,
    case when p_customer_phone like '0%'   then '+2'||p_customer_phone           else p_customer_phone end
  ];
  v_chosen jsonb;
  v_new_items jsonb;
  v_item jsonb;
begin
  if p_decision not in ('approved', 'rejected') then raise exception 'invalid_decision'; end if;

  select * into v_sub from public.order_item_substitutions where id = p_substitution_id for update;
  if not found then raise exception 'substitution_not_found'; end if;
  if v_sub.status <> 'pending' then raise exception 'substitution_not_pending'; end if;

  select * into v_order from public.orders where id = v_sub.order_id for update;
  if not found or not (v_order.customer_phone = any(v_customer_variants)) then
    raise exception 'not_your_order';
  end if;
  if v_order.status <> 'preparing' then raise exception 'order_not_preparing'; end if;

  v_new_items := '[]'::jsonb;
  for v_item in select * from jsonb_array_elements(coalesce(v_order.items, '[]'::jsonb))
  loop
    if v_item->>'id' is distinct from v_sub.item_product_id then
      v_new_items := v_new_items || jsonb_build_array(v_item);
    end if;
  end loop;

  if p_decision = 'approved' then
    select elem into v_chosen
      from jsonb_array_elements(v_sub.suggested_products) elem
     where elem->>'id' = p_chosen_product_id;
    if v_chosen is null then raise exception 'invalid_choice'; end if;

    v_new_items := v_new_items || jsonb_build_array(jsonb_build_object(
      'id', v_chosen->>'id',
      'qty', v_sub.item_qty,
      'name', v_chosen->>'name',
      'emoji', v_chosen->>'emoji',
      'price', (v_chosen->>'price')::numeric
    ));
  end if;

  update public.orders set items = v_new_items where id = v_sub.order_id;
  perform public._recompute_order_item_pricing(v_sub.order_id);

  update public.order_item_substitutions
     set status = p_decision, chosen_product_id = case when p_decision = 'approved' then p_chosen_product_id else null end,
         responded_at = now()
   where id = p_substitution_id;

  return true;
end;
$$;

-- Cron target — auto-rejects (ships without the item) any substitution a
-- customer never responded to within the merchant's own chosen window.
-- Mirrors a plain customer rejection exactly (same item removal + price
-- recompute), just system-triggered; auto_resolved distinguishes it from
-- a real customer decision for the merchant's own order history.
create or replace function public.expire_pending_item_substitutions()
returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_sub record;
  v_new_items jsonb;
  v_item jsonb;
begin
  for v_sub in
    select s.* from public.order_item_substitutions s
    join public.orders o on o.id = s.order_id
    where s.status = 'pending' and s.expires_at <= now() and o.status = 'preparing'
    for update of s skip locked
  loop
    v_new_items := '[]'::jsonb;
    for v_item in select * from jsonb_array_elements(
      coalesce((select items from public.orders where id = v_sub.order_id), '[]'::jsonb)
    )
    loop
      if v_item->>'id' is distinct from v_sub.item_product_id then
        v_new_items := v_new_items || jsonb_build_array(v_item);
      end if;
    end loop;

    update public.orders set items = v_new_items where id = v_sub.order_id;
    perform public._recompute_order_item_pricing(v_sub.order_id);

    update public.order_item_substitutions
       set status = 'rejected', auto_resolved = true, responded_at = now()
     where id = v_sub.id;
  end loop;
end;
$$;

select cron.schedule(
  'expire-item-substitutions', '* * * * *',
  $$select public.expire_pending_item_substitutions();$$
) where not exists (select 1 from cron.job where jobname = 'expire-item-substitutions');

create or replace function public.get_order_substitutions(p_order_id uuid, p_customer_phone text)
returns setof public.order_item_substitutions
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
  if not exists(select 1 from public.orders where id = p_order_id and customer_phone = any(v_variants)) then
    return;
  end if;
  return query select * from public.order_item_substitutions where order_id = p_order_id order by created_at desc;
end;
$$;

create or replace function public.get_my_order_substitutions(p_order_id uuid, p_merchant_phone text)
returns setof public.order_item_substitutions
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_variants text[] := array[
    p_merchant_phone,
    case when p_merchant_phone like '+20%' then '0'||substr(p_merchant_phone,4) else p_merchant_phone end,
    case when p_merchant_phone like '0%'   then '+2'||p_merchant_phone           else p_merchant_phone end
  ];
begin
  if not exists(
    select 1 from public.orders o
    join public.stores s on s.id = o.store_id
    where o.id = p_order_id and s.owner_phone = any(v_variants)
  ) then
    return;
  end if;
  return query select * from public.order_item_substitutions where order_id = p_order_id order by created_at desc;
end;
$$;

grant execute on function public.merchant_propose_item_substitution(uuid, text, text, text[], int, text) to anon, authenticated;
grant execute on function public.customer_respond_item_substitution(uuid, text, text, text) to anon, authenticated;
grant execute on function public.get_order_substitutions(uuid, text) to anon, authenticated;
grant execute on function public.get_my_order_substitutions(uuid, text) to anon, authenticated;
