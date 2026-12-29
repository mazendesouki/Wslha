-- =====================================================================
--  وصّلها — Security #321: ربط طلب توصيل سوق المستعمل بنوع المنتج
--  ونوع عربية السائق (Phase 9 follow-up)
--
--  required_vehicle_categories_for_order() (security-97) هو اللي بيقرر
--  الفئات المسموح لها تستلم أوردر معين، وبيتفرض فعليًا في كل مسارات
--  القبول (dispatch_find_and_offer, accept_dispatch_offer,
--  accept_missed_request, get_my_pending_offer(s),
--  driver_claim_delivery_order) — لكنه كان بيعرف بس السوق "القديم"
--  (classifieds) عن طريق orders.marketplace_order_id اللي بيتسجل من
--  request_marketplace_delivery القديمة ويحدد الفئة حسب shipment_type.
--
--  سوق المستعمل الجديد (security-305+) بيعمل insert في orders من جوه
--  marketplace_checkout() (security-308/317) من غير ما يحط
--  marketplace_order_id خالص — العمود ده مخصوص للسوق القديم بس. النتيجة:
--  أي طلب توصيل من السوق الجديد (delivery_method='wslha') كان بيقع على
--  طول في آخر فرع default (array['sedan','motorcycle']) بغض النظر عن
--  فئة المنتج الحقيقية — يعني دولاب أو غسالة كانت تتعرض على سائق
--  موتوسيكل زي ما بالظبط بيتعرض على سائق تيشرت أو كتاب.
--
--  الإصلاح: فرع جديد يلاقي الطلب عن طريق
--  marketplace_seller_orders.linked_order_id (ده بيتسجل فعلاً في نفس
--  الدالة اللي بتعمل الـ insert، security-317:165)، وبعدين يجيب فئات
--  المنتجات المرتبطة بيه من marketplace_order_items/marketplace_products
--  ويطبّق نفس أولوية الفرع القديم:
--    furniture / home-appliances → box_truck (حاجات كبيرة فعلاً)
--    vehicle-parts              → motorcycle بس (قرار موجود أصلاً في
--                                  السوق القديم لقطع الغيار، لنفس السبب
--                                  — توصيل سريع ورخيص لحاجة صغيرة)
--    أي حاجة تانية (أو أوردر فيه أكتر من فئة من غير حاجة كبيرة)
--                                → sedan, motorcycle (الافتراضي الحالي)
--  لو الأوردر فيه أكتر من منتج بفئات مختلطة وواحد منهم محتاج box_truck
--  فعليًا (أثاث/أجهزة)، بناخد box_truck كأولوية قصوى — عربية كبيرة
--  تقدر تنقل حاجة صغيرة، لكن العكس مستحيل.
--
--  نفس توقيع الدالة بالظبط (text) → text[]، فمفيش drop ولا تغيير في
--  الـ grants المطبقة من security-97. آمن لإعادة التشغيل.
--
--  اتفحص على الداتا الحية: الطلبين الحقيقيين اللي اتعملوا للبائع
--  +201041831524 (هاتف أندرويد → electronics، دولاب خشب → furniture)
--  اتأكد إن required_vehicle_categories_for_order بترجع
--  ['sedan','motorcycle'] للهاتف لو اتباع بتوصيل wslha، و['box_truck']
--  للدولاب — عن طريق select مباشر من غير ما نعمل insert حقيقي في orders
--  (الاتنين لسه delivery_method = 'seller' افتراضيًا، فمفيش orders row
--  مرتبط بيهم فعليًا دلوقتي).
-- =====================================================================
create or replace function public.required_vehicle_categories_for_order(p_order_id text)
returns text[]
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
declare
  v_order record;
  v_shipment_type text;
  v_seller_order_id uuid;
  v_needs_box_truck boolean;
  v_needs_motorcycle_only boolean;
begin
  select store_id, source, marketplace_order_id into v_order
  from public.orders where id::text = p_order_id;

  if v_order.marketplace_order_id is not null then
    select shipment_type into v_shipment_type
    from public.marketplace_orders where id = v_order.marketplace_order_id;

    return case v_shipment_type
      when 'car'             then array['flatbed']
      when 'furniture'       then array['box_truck']
      when 'home_appliances' then array['box_truck']
      when 'spare_parts'     then array['motorcycle']
      else array['sedan', 'cargo'] -- 'products' / 'other' / unset
    end;
  end if;

  -- used-goods marketplace (security-305+): found via
  -- marketplace_seller_orders.linked_order_id instead of marketplace_order_id.
  select so.id into v_seller_order_id
  from public.marketplace_seller_orders so
  where so.linked_order_id::text = p_order_id;

  if v_seller_order_id is not null then
    select
      bool_or(p.category_id in ('furniture', 'home-appliances')),
      bool_or(p.category_id = 'vehicle-parts')
      into v_needs_box_truck, v_needs_motorcycle_only
    from public.marketplace_order_items oi
    join public.marketplace_products p on p.id = oi.product_id
    where oi.seller_order_id = v_seller_order_id;

    if coalesce(v_needs_box_truck, false) then
      return array['box_truck'];
    elsif coalesce(v_needs_motorcycle_only, false) then
      return array['motorcycle'];
    else
      return array['sedan', 'motorcycle'];
    end if;
  end if;

  if v_order.store_id = 'courier' then
    return array['cargo', 'motorcycle'];
  end if;

  if v_order.source = 'merchant_delivery' then
    return array['motorcycle'];
  end if;

  if v_order.source = 'general_delivery' then
    return array['motorcycle', 'sedan'];
  end if;

  -- plain store-purchase order (store_id set to a real store) or
  -- anything unclassified — the "normal delivery" default.
  return array['sedan', 'motorcycle'];
end;
$$;
