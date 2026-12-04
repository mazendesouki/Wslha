-- وصّلها — Real bug reported by the merchant: toggling "المتجر مفتوح/مغلق"
-- in the app does nothing except decorate the store's card with a "مغلق"
-- badge in stores_list_screen.dart — nothing, client or server, actually
-- stops a customer from opening a closed store, adding items, and
-- completing checkout. Confirmed:
--   - `is_open` is referenced in exactly one place in the whole db/
--     folder: merchant_set_store_open() (security-171), which only ever
--     WRITES it. Nothing reads it before accepting an order.
--   - checkout_sheet.dart / store/[id].astro both INSERT directly into
--     `orders` — no RPC, so there's no server-side call site to add a
--     check to except the existing BEFORE INSERT trigger.
--
-- Fix: guard_store_order_pricing() (security-56), the trigger that
-- already re-derives subtotal/delivery_fee/total for every real store
-- order, now also re-checks the store's current is_open and rejects the
-- insert outright if it's closed — authoritative at the database level,
-- so it can't be bypassed by either client (or a raw anon-key INSERT).
-- Deliberately reuses this trigger rather than adding a second one: same
-- early-return rules already exclude non-store orders (general_delivery/
-- merchant_delivery/courier), so the closed check only ever applies to
-- real store orders, exactly like the pricing recompute above it.
--
-- Safe to re-run (CREATE OR REPLACE, identical signature).
set search_path = public, extensions;

create or replace function public.guard_store_order_pricing()
returns trigger
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_item              jsonb;
  v_qty               numeric;
  v_product_price     numeric;
  v_computed_subtotal numeric := 0;
  v_store_delivery_fee numeric;
  v_store_is_open     boolean;
begin
  if new.store_id is null
     or new.store_id = 'courier'
     or new.source in ('general_delivery', 'merchant_delivery') then
    return new;
  end if;

  select delivery_fee, is_open into v_store_delivery_fee, v_store_is_open
    from public.stores where id::text = new.store_id::text;

  if v_store_is_open is false then
    raise exception 'store_closed';
  end if;

  if new.items is null or jsonb_typeof(new.items) <> 'array' then
    return new;
  end if;

  for v_item in select * from jsonb_array_elements(new.items)
  loop
    v_qty := coalesce((v_item->>'qty')::numeric, 1);
    if v_qty <= 0 then
      raise exception 'invalid_item_quantity';
    end if;

    v_product_price := null;
    if v_item->>'id' is not null then
      select price into v_product_price
        from public.products
       where id::text = v_item->>'id' and store_id::text = new.store_id::text;
    end if;

    if v_product_price is not null then
      v_computed_subtotal := v_computed_subtotal + v_product_price * v_qty;
    else
      v_computed_subtotal := v_computed_subtotal + coalesce((v_item->>'price')::numeric, 0) * v_qty;
    end if;
  end loop;

  new.subtotal := v_computed_subtotal;
  new.delivery_fee := coalesce(v_store_delivery_fee, new.delivery_fee, 0);
  new.total := v_computed_subtotal + new.delivery_fee;

  return new;
end;
$$;
