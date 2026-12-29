-- Cart, multi-seller checkout, fulfillment, and commission/wallet
-- settlement RPCs for the used-marketplace (security-305/306).
--
-- NOTE: the body below is the ORIGINAL version as first applied. It had
-- one real bug (a boolean assigned into a numeric plpgsql variable in
-- marketplace_checkout, inside the per-seller loop) caught via live
-- testing before any real checkout ran. The corrected version of
-- marketplace_checkout is in security-308 (CREATE OR REPLACE, same
-- signature) — that migration is the one actually live. This file is
-- kept as the historical record of what security-307 applied; read
-- security-308 for the function body that is actually in effect.

-- ───────────────────────── cart ─────────────────────────
create or replace function public._marketplace_get_or_create_cart(p_customer_phone text)
returns uuid language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_id uuid;
begin
  insert into public.marketplace_carts (customer_phone) values (p_customer_phone)
    on conflict (customer_phone) do update set updated_at = public.marketplace_carts.updated_at
    returning id into v_id;
  return v_id;
end;
$$;

create or replace function public.marketplace_add_to_cart(
  p_customer_phone text, p_product_id uuid, p_quantity integer default 1, p_delivery_method text default 'wslha'
) returns public.marketplace_cart_items
language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_cart_id uuid; v_row public.marketplace_cart_items; v_product public.marketplace_products;
begin
  select * into v_product from public.marketplace_products where id = p_product_id;
  if v_product.id is null or v_product.status not in ('approved') then raise exception 'product_not_available'; end if;
  if p_delivery_method not in ('wslha','seller') then raise exception 'invalid_delivery_method'; end if;
  if not (v_product.delivery_methods ? p_delivery_method) then raise exception 'delivery_method_not_offered'; end if;
  v_cart_id := public._marketplace_get_or_create_cart(p_customer_phone);
  insert into public.marketplace_cart_items (cart_id, product_id, quantity, delivery_method)
  values (v_cart_id, p_product_id, greatest(p_quantity, 1), p_delivery_method)
  on conflict (cart_id, product_id) do update set
    quantity = greatest(p_quantity, 1), delivery_method = excluded.delivery_method, updated_at = now()
  returning * into v_row;
  update public.marketplace_carts set updated_at = now() where id = v_cart_id;
  return v_row;
end;
$$;

create or replace function public.marketplace_remove_cart_item(p_customer_phone text, p_product_id uuid)
returns boolean language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_cart_id uuid;
begin
  select id into v_cart_id from public.marketplace_carts where customer_phone = p_customer_phone;
  if v_cart_id is null then return false; end if;
  delete from public.marketplace_cart_items where cart_id = v_cart_id and product_id = p_product_id;
  return found;
end;
$$;

create or replace function public.marketplace_get_cart(p_customer_phone text)
returns table(
  product_id uuid, title text, image_url text, unit_price numeric, quantity integer,
  delivery_method text, seller_phone text, seller_name text, max_quantity integer, is_available boolean
)
language sql security definer set search_path to 'public','extensions' as $$
  select
    p.id, p.title,
    (select image_url from public.marketplace_product_images i where i.product_id = p.id order by sort_order limit 1),
    p.price, ci.quantity, ci.delivery_method, p.seller_phone, s.display_name, p.quantity,
    (p.status = 'approved' and p.quantity >= ci.quantity)
  from public.marketplace_cart_items ci
  join public.marketplace_products p on p.id = ci.product_id
  join public.marketplace_sellers s on s.seller_phone = p.seller_phone
  join public.marketplace_carts c on c.id = ci.cart_id
  where c.customer_phone = p_customer_phone
  order by ci.created_at;
$$;

-- ───────────────────────── checkout (original, superseded by 308) ─────────────────────────
-- See the note at the top of this file — this body is kept only as a
-- historical record. security-308 supersedes it via CREATE OR REPLACE.

-- ───────────────────────── fulfillment (seller-managed path) ─────────────────────────
create or replace function public.marketplace_seller_update_fulfillment(
  p_seller_phone text, p_seller_order_id uuid, p_status text, p_note text default null
) returns boolean
language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_order public.marketplace_seller_orders;
begin
  select * into v_order from public.marketplace_seller_orders where id = p_seller_order_id and seller_phone = p_seller_phone;
  if v_order.id is null then raise exception 'order_not_found'; end if;
  if v_order.delivery_method <> 'seller' then raise exception 'not_seller_managed'; end if;
  if p_status not in ('accepted','preparing','ready','dispatched','delivered','cancelled','returned') then raise exception 'invalid_status'; end if;

  update public.marketplace_seller_orders set fulfillment_status = p_status, updated_at = now() where id = p_seller_order_id;
  insert into public.marketplace_order_status_history (seller_order_id, status, note, changed_by) values (p_seller_order_id, p_status, p_note, p_seller_phone);

  if p_status = 'dispatched' then
    update public.marketplace_deliveries set status = 'in_transit', updated_at = now() where seller_order_id = p_seller_order_id;
  elsif p_status = 'delivered' then
    update public.marketplace_deliveries set status = 'delivered', delivered_at = now(), updated_at = now() where seller_order_id = p_seller_order_id;
    perform public.marketplace_settle_seller_order(p_seller_order_id);
  end if;
  return true;
end;
$$;

-- ───────────────────────── commission + wallet settlement ─────────────────────────
-- Seller funds are only released here, once fulfillment is actually
-- confirmed complete on whichever path (WSLHA orders.status='delivered',
-- or the seller-managed marketplace_deliveries row above) — never at
-- checkout time.
create or replace function public.marketplace_settle_seller_order(p_seller_order_id uuid)
returns boolean language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_order public.marketplace_seller_orders; v_seller public.marketplace_sellers;
begin
  select * into v_order from public.marketplace_seller_orders where id = p_seller_order_id;
  if v_order.id is null then return false; end if;
  if v_order.commission_settled and v_order.seller_credited then return true; end if;

  select * into v_seller from public.marketplace_sellers where seller_phone = v_order.seller_phone;

  if not v_order.commission_settled then
    insert into public.marketplace_commissions (seller_order_id, seller_phone, seller_type, rate_pct, amount)
    values (v_order.id, v_order.seller_phone, coalesce(v_seller.seller_type, 'individual'),
            case when v_order.subtotal > 0 then round(v_order.commission_amount / v_order.subtotal * 100, 2) else 0 end,
            v_order.commission_amount);
    update public.marketplace_seller_orders set commission_settled = true where id = v_order.id;
  end if;

  if not v_order.seller_credited then
    insert into public.wallet_transactions (id, phone, amount, type, reference_id, note, service_category)
    values (gen_random_uuid()::text, v_order.seller_phone, v_order.seller_payable, 'earning', v_order.id::text,
            'صافي بيع من سوق المستعمل', 'marketplace_order');
    update public.marketplace_seller_orders set seller_credited = true, fulfillment_status = 'delivered', updated_at = now() where id = v_order.id;
  end if;

  update public.marketplace_checkout_orders set status = 'completed', updated_at = now()
    where id = v_order.checkout_order_id
      and not exists (
        select 1 from public.marketplace_seller_orders so
        where so.checkout_order_id = v_order.checkout_order_id and so.fulfillment_status not in ('delivered','cancelled','returned')
      );
  return true;
end;
$$;

-- WSLHA-dispatch path: settle automatically once the linked generic order
-- is marked delivered by the existing driver flow — mirrors how the rest
-- of the app already treats orders.status='delivered' as the completion
-- signal, without touching driver_update_order_status itself.
-- (original trigger function body; superseded by security-310 which also
-- updates marketplace_deliveries.status — see that file for what's live)
create or replace function public._marketplace_settle_on_order_delivered() returns trigger
language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_seller_order_id uuid;
begin
  if new.status = 'delivered' and old.status is distinct from 'delivered' then
    select id into v_seller_order_id from public.marketplace_seller_orders where linked_order_id = new.id;
    if v_seller_order_id is not null then
      perform public.marketplace_settle_seller_order(v_seller_order_id);
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists trg_marketplace_settle_on_order_delivered on public.orders;
create trigger trg_marketplace_settle_on_order_delivered
  after update on public.orders for each row
  execute function public._marketplace_settle_on_order_delivered();

-- ───────────────────────── refunds / payouts ─────────────────────────
create or replace function public.marketplace_request_refund(p_customer_phone text, p_checkout_order_id uuid, p_amount numeric, p_reason text)
returns public.marketplace_refunds
language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_row public.marketplace_refunds;
begin
  if not exists (select 1 from public.marketplace_checkout_orders where id = p_checkout_order_id and customer_phone = p_customer_phone) then
    raise exception 'order_not_found';
  end if;
  insert into public.marketplace_refunds (checkout_order_id, amount, reason) values (p_checkout_order_id, p_amount, p_reason) returning * into v_row;
  return v_row;
end;
$$;

create or replace function public.admin_marketplace_process_refund(p_admin_phone text, p_admin_password text, p_refund_id uuid, p_approve boolean)
returns boolean language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_refund public.marketplace_refunds; v_customer text;
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return false; end if;
  select * into v_refund from public.marketplace_refunds where id = p_refund_id and status = 'pending';
  if v_refund.id is null then return false; end if;
  if p_approve then
    select customer_phone into v_customer from public.marketplace_checkout_orders where id = v_refund.checkout_order_id;
    insert into public.wallet_transactions (id, phone, amount, type, reference_id, note, service_category)
    values (gen_random_uuid()::text, v_customer, v_refund.amount, 'refund', v_refund.id::text, 'استرداد من سوق المستعمل', 'marketplace_order');
    update public.marketplace_refunds set status = 'processed', processed_by = p_admin_phone, processed_at = now() where id = p_refund_id;
    update public.marketplace_checkout_orders set payment_status = 'refunded', updated_at = now() where id = v_refund.checkout_order_id;
  else
    update public.marketplace_refunds set status = 'rejected', processed_by = p_admin_phone, processed_at = now() where id = p_refund_id;
  end if;
  return true;
end;
$$;

create or replace function public.marketplace_request_payout(p_seller_phone text, p_amount numeric, p_payout_method text, p_payout_destination text)
returns public.marketplace_payouts
language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_balance numeric; v_row public.marketplace_payouts;
begin
  select coalesce(sum(amount), 0) into v_balance from public.wallet_transactions where phone = p_seller_phone;
  if v_balance < p_amount then raise exception 'insufficient_wallet_balance'; end if;
  insert into public.marketplace_payouts (seller_phone, amount, payout_method, payout_destination)
  values (p_seller_phone, p_amount, p_payout_method, p_payout_destination) returning * into v_row;
  return v_row;
end;
$$;

create or replace function public.admin_marketplace_process_payout(p_admin_phone text, p_admin_password text, p_payout_id uuid, p_approve boolean)
returns boolean language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_payout public.marketplace_payouts;
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return false; end if;
  select * into v_payout from public.marketplace_payouts where id = p_payout_id and status = 'requested';
  if v_payout.id is null then return false; end if;
  if p_approve then
    insert into public.wallet_transactions (id, phone, amount, type, reference_id, note, service_category)
    values (gen_random_uuid()::text, v_payout.seller_phone, -v_payout.amount, 'withdrawal', v_payout.id::text, 'سحب أرباح سوق المستعمل', 'marketplace_order');
    update public.marketplace_payouts set status = 'paid', processed_by = p_admin_phone, processed_at = now() where id = p_payout_id;
  else
    update public.marketplace_payouts set status = 'rejected', processed_by = p_admin_phone, processed_at = now() where id = p_payout_id;
  end if;
  return true;
end;
$$;

create or replace function public.admin_marketplace_list_checkout_orders(p_admin_phone text, p_admin_password text)
returns setof public.marketplace_checkout_orders
language plpgsql security definer set search_path to 'public','extensions' as $$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return; end if;
  return query select * from public.marketplace_checkout_orders order by created_at desc limit 500;
end;
$$;

create or replace function public.marketplace_my_seller_orders(p_seller_phone text)
returns table(
  id uuid, checkout_order_id uuid, subtotal numeric, delivery_fee numeric, commission_amount numeric,
  seller_payable numeric, delivery_method text, fulfillment_status text, created_at timestamptz
)
language sql security definer set search_path to 'public','extensions' as $$
  select id, checkout_order_id, subtotal, delivery_fee, commission_amount, seller_payable, delivery_method, fulfillment_status, created_at
  from public.marketplace_seller_orders where seller_phone = p_seller_phone order by created_at desc limit 200;
$$;
