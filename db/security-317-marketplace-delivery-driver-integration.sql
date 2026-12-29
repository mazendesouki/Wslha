-- =====================================================================
--  وصّلها — Security #317: دمج توصيل السائقين مع سوق المستعمل (Phase 9)
--
--  marketplace_checkout() (security-308) بيعمل insert في orders عشان
--  يوزّع الطلب على سائق — لكنه مكنش بيحفظ customer_lat/customer_lng
--  رغم إنهم متاحين أصلًا (p_delivery_lat/p_delivery_lng)، فكان السائق
--  لما يوصل لمرحلة "التوصيل للعميل" هيلاقي nav target فاضي ويرجع
--  للفallback بتاع store_lat/store_lng (العنوان بتاع البائع، مش
--  العميل) — موجود في driver_home_screen.dart وdriver-dashboard.astro:
--  customer_lat ?? store_lat. الإصلاح: تمرير الإحداثيات فعليًا.
--
--  وبرضو بنضيف source = 'used_marketplace' على نفس الصف — مجرد وسم
--  اختياري يساعد الأدمن يفرز/يتعرف على طلبات السوق المستعمل في قائمة
--  الطلبات العامة، من غير ما يأثر على أي trigger تاني (guard_order_
--  delivery_fee/service_fee بيتأكدوا بس من 'general_delivery' أو
--  'merchant_delivery' أو store_id='courier' — القيمة الجديدة مش
--  هتتلقط هناك، فالسلوك الحالي للسعر ثابت زي ما هو).
--
--  آمن لإعادة التشغيل — نفس توقيع الدالة بالظبط، فمفيش drop مطلوب.
-- =====================================================================
create or replace function public.marketplace_checkout(
  p_client_request_id text, p_customer_phone text, p_customer_name text,
  p_delivery_address text, p_delivery_lat double precision, p_delivery_lng double precision,
  p_payment_method text
) returns public.marketplace_checkout_orders
language plpgsql security definer set search_path to 'public','extensions' as $$
declare
  v_existing public.marketplace_checkout_orders;
  v_checkout public.marketplace_checkout_orders;
  v_cart_id uuid;
  v_item record;
  v_seller record;
  v_seller_order public.marketplace_seller_orders;
  v_subtotal numeric; v_seller_subtotal numeric; v_delivery_total numeric := 0; v_service_fee numeric;
  v_grand_total numeric;
  v_wallet_balance numeric;
  v_seller_type text;
  v_commission_pct numeric;
  v_commission_amount numeric;
  v_delivery_fee_flat numeric;
  v_uses_wslha boolean;
  v_code text;
  v_order_id uuid;
  v_items_jsonb jsonb;
  v_items_summary text;
begin
  select * into v_existing from public.marketplace_checkout_orders where client_request_id = p_client_request_id;
  if v_existing.id is not null then return v_existing; end if;

  if not public.is_service_active('marketplace_products') then raise exception 'service_unavailable: marketplace_products'; end if;
  if p_payment_method not in ('wallet','cash') then raise exception 'invalid_payment_method'; end if;

  select id into v_cart_id from public.marketplace_carts where customer_phone = p_customer_phone;
  if v_cart_id is null then raise exception 'cart_empty'; end if;

  v_service_fee := public._pricing_setting_num('marketplace_service_fee_flat', 0, 0);
  v_delivery_fee_flat := public._pricing_setting_num('marketplace_delivery_fee_flat', 20, 0);

  perform 1 from public.marketplace_products p
    join public.marketplace_cart_items ci on ci.product_id = p.id
    where ci.cart_id = v_cart_id
    order by p.id for update;

  if exists (
    select 1 from public.marketplace_cart_items ci join public.marketplace_products p on p.id = ci.product_id
    where ci.cart_id = v_cart_id and (p.status <> 'approved' or p.quantity < ci.quantity)
  ) then
    raise exception 'cart_has_unavailable_items';
  end if;

  select coalesce(sum(p.price * ci.quantity), 0) into v_subtotal
  from public.marketplace_cart_items ci join public.marketplace_products p on p.id = ci.product_id
  where ci.cart_id = v_cart_id;

  if v_subtotal <= 0 then raise exception 'cart_empty'; end if;

  select coalesce(sum(case when ci.delivery_method = 'wslha' then v_delivery_fee_flat else 0 end), 0) into v_delivery_total
  from (select distinct p.seller_phone, ci.delivery_method
        from public.marketplace_cart_items ci join public.marketplace_products p on p.id = ci.product_id
        where ci.cart_id = v_cart_id) ci;

  v_grand_total := v_subtotal + v_delivery_total + v_service_fee;

  if p_payment_method = 'wallet' then
    select coalesce(sum(amount), 0) into v_wallet_balance from public.wallet_transactions where phone = p_customer_phone;
    if v_wallet_balance < v_grand_total then raise exception 'insufficient_wallet_balance'; end if;
  end if;

  insert into public.marketplace_checkout_orders (
    customer_phone, customer_name, delivery_address, delivery_lat, delivery_lng,
    subtotal, delivery_total, service_fee, grand_total, payment_method, payment_status, client_request_id
  ) values (
    p_customer_phone, p_customer_name, p_delivery_address, p_delivery_lat, p_delivery_lng,
    v_subtotal, v_delivery_total, v_service_fee, v_grand_total, p_payment_method,
    case when p_payment_method = 'wallet' then 'paid' else 'pending' end, p_client_request_id
  ) returning * into v_checkout;

  for v_seller in
    select distinct p.seller_phone from public.marketplace_cart_items ci join public.marketplace_products p on p.id = ci.product_id
    where ci.cart_id = v_cart_id
  loop
    select coalesce(sum(p.price * ci.quantity), 0), bool_or(ci.delivery_method = 'wslha')
      into v_seller_subtotal, v_uses_wslha
    from public.marketplace_cart_items ci join public.marketplace_products p on p.id = ci.product_id
    where ci.cart_id = v_cart_id and p.seller_phone = v_seller.seller_phone;

    select seller_type into v_seller_type from public.marketplace_sellers where seller_phone = v_seller.seller_phone;
    v_commission_pct := public._pricing_setting_num(
      case when v_seller_type = 'commercial' then 'marketplace_commission_pct_commercial' else 'marketplace_commission_pct_individual' end,
      case when v_seller_type = 'commercial' then 12 else 8 end, 0
    );
    v_commission_amount := round(v_seller_subtotal * v_commission_pct / 100.0, 2);

    insert into public.marketplace_seller_orders (
      checkout_order_id, seller_phone, subtotal, delivery_fee, commission_amount, seller_payable, delivery_method
    ) values (
      v_checkout.id, v_seller.seller_phone, v_seller_subtotal,
      case when v_uses_wslha then v_delivery_fee_flat else 0 end,
      v_commission_amount, v_seller_subtotal - v_commission_amount,
      case when v_uses_wslha then 'wslha' else 'seller' end
    ) returning * into v_seller_order;

    v_items_jsonb := '[]'::jsonb; v_items_summary := '';
    for v_item in
      select p.id as product_id, p.title, p.price, ci.quantity
      from public.marketplace_cart_items ci join public.marketplace_products p on p.id = ci.product_id
      where ci.cart_id = v_cart_id and p.seller_phone = v_seller.seller_phone
    loop
      insert into public.marketplace_order_items (seller_order_id, product_id, product_title_snapshot, unit_price, quantity, line_total)
      values (v_seller_order.id, v_item.product_id, v_item.title, v_item.price, v_item.quantity, v_item.price * v_item.quantity);

      update public.marketplace_products set
        quantity = quantity - v_item.quantity,
        status = case when quantity - v_item.quantity <= 0 then 'sold_out' else status end,
        updated_at = now()
      where id = v_item.product_id;

      v_items_jsonb := v_items_jsonb || jsonb_build_array(jsonb_build_object('name', v_item.title, 'qty', v_item.quantity, 'price', v_item.price));
      v_items_summary := v_items_summary || case when v_items_summary = '' then '' else '، ' end || v_item.title;
    end loop;

    insert into public.marketplace_order_status_history (seller_order_id, status, note, changed_by)
    values (v_seller_order.id, 'pending', 'تم إنشاء الطلب', p_customer_phone);

    if v_seller_order.delivery_method = 'wslha' then
      declare v_seller_rec public.marketplace_sellers;
      begin
        select * into v_seller_rec from public.marketplace_sellers where seller_phone = v_seller.seller_phone;
        v_code := 'WSLM-' || extract(year from now())::text || '-' || lpad((floor(random() * 900000) + 100000)::text, 6, '0');
        insert into public.orders (
          code, store_id, store_name, store_emoji,
          customer_name, customer_phone, address,
          items, items_summary, subtotal, delivery_fee, total,
          payment, status, accepted_at, store_lat, store_lng, customer_lat, customer_lng, source
        ) values (
          v_code, null, coalesce(v_seller_rec.display_name, 'سوق المستعمل'), '🛍️',
          p_customer_name, p_customer_phone, p_delivery_address,
          v_items_jsonb, v_items_summary, v_seller_order.subtotal, v_seller_order.delivery_fee,
          v_seller_order.subtotal + v_seller_order.delivery_fee,
          case when p_payment_method = 'wallet' then 'wallet' else 'cash' end, 'preparing', now(),
          coalesce(v_seller_rec.lat, p_delivery_lat), coalesce(v_seller_rec.lng, p_delivery_lng),
          p_delivery_lat, p_delivery_lng, 'used_marketplace'
        ) returning id into v_order_id;

        update public.marketplace_seller_orders set linked_order_id = v_order_id, fulfillment_status = 'accepted' where id = v_seller_order.id;
        insert into public.marketplace_deliveries (seller_order_id, method, linked_order_id) values (v_seller_order.id, 'wslha', v_order_id);
      end;
    else
      insert into public.marketplace_deliveries (seller_order_id, method) values (v_seller_order.id, 'seller');
    end if;
  end loop;

  if p_payment_method = 'wallet' then
    insert into public.wallet_transactions (id, phone, amount, type, reference_id, note, service_category)
    values (gen_random_uuid()::text, p_customer_phone, -v_grand_total, 'payment', v_checkout.id::text, 'شراء من سوق المستعمل', 'marketplace_order');
  end if;

  insert into public.marketplace_payments (checkout_order_id, method, amount, status, wallet_transaction_id)
  values (v_checkout.id, p_payment_method, v_grand_total, case when p_payment_method = 'wallet' then 'succeeded' else 'pending' end,
          case when p_payment_method = 'wallet' then v_checkout.id::text else null end);

  delete from public.marketplace_cart_items where cart_id = v_cart_id;

  return v_checkout;
end;
$$;

-- -----------------------------------------------------------------
-- Admin visibility: Phase 8's admin dashboard had no way to see which
-- driver is handling a wslha-delivered seller order, or its live
-- orders.status (preparing/picked up/delivered) — admin_marketplace_
-- list_checkout_orders (security-316) only shows the checkout as a
-- whole. New RPC, same password-gate convention as every other
-- admin_marketplace_* function.
-- -----------------------------------------------------------------
create or replace function public.admin_marketplace_list_seller_deliveries(
  p_admin_phone text, p_admin_password text, p_limit int default 200
)
returns table(
  seller_phone text, seller_display_name text, customer_phone text, delivery_fee numeric,
  driver_phone text, driver_name text, order_status text, created_at timestamptz
)
language plpgsql security definer set search_path = public, extensions as $$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return; end if;
  return query
    select so.seller_phone, s.display_name,
           co.customer_phone, so.delivery_fee,
           o.driver_phone, o.driver_name, o.status, so.created_at
    from public.marketplace_seller_orders so
    join public.marketplace_checkout_orders co on co.id = so.checkout_order_id
    left join public.marketplace_sellers s on s.seller_phone = so.seller_phone
    left join public.orders o on o.id = so.linked_order_id
    where so.delivery_method = 'wslha'
    order by so.created_at desc
    limit p_limit;
end;
$$;
