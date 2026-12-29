-- =====================================================================
--  وصّلها — Security #322: إظهار تطابق "نوع المنتج ↔ عربية السائق" في
--  لوحة تحكم الأدمن لسوق المستعمل (Phase 9 follow-up، بعد security-321)
--
--  security-321 خلّى required_vehicle_categories_for_order() تصنّف
--  أوردرات سوق المستعمل الجديد صح (box_truck للأثاث/الأجهزة، motorcycle
--  لقطع الغيار، إلخ) — لكن ده إصلاح backend بحت. admin_marketplace_
--  list_seller_deliveries (اللي بتغذّي تبويب "التوصيل" في
--  admin-marketplace.astro) كانت بترجع اسم/رقم السائق وحالة الطلب بس،
--  من غير أي إشارة لنوع العربية المطلوبة ولا عربية السائق الفعلية — يعني
--  الأدمن مكنش عنده أي طريقة يتأكد بيها إن التوصيل اتربط بسائق بالعربية
--  المناسبة فعلاً، ولا يلاحظ لو في mismatch (حالة نادرة ممكن تحصل لو
--  السائق غيّر عربيته بعد قبول الطلب، أو لو حصل bug تاني في المطابقة).
--
--  الإصلاح: 3 أعمدة جديدة على نفس الدالة (نفس التوقيع بالظبط، فمفيش drop
--  مطلوب):
--    required_vehicle_categories  — نفس مخرجات required_vehicle_
--                                    categories_for_order() للطلب ده
--    driver_vehicle_category      — فئة عربية السائق المسنود له (من
--                                    driver_applications، آخر صف approved)
--    vehicle_match                — true لو السائق لسه ملوش توصيل مسند
--                                    (مفيش حاجة تتفحص لسه)، أو لو فئة
--                                    عربيته فعلاً ضمن required_vehicle_
--                                    categories؛ false لو مُسند وفعلاً
--                                    مش متطابق.
--
--  نفس شكل الـ join والـ password-gate بتاع الدالة الأصلية بالظبط —
--  إضافة بس، مفيش تغيير في المنطق الموجود.
--
--  إضافة أعمدة لـ returns table(...) بتغيّر الـ return type، فـ create or
--  replace لوحده بيرفض (cannot change return type of existing function)
--  — لازم drop الأول، وبعدين إعادة نفس الـ grants اللي كانت موجودة
--  (PUBLIC + anon/authenticated/service_role، اتأكدت منها من
--  information_schema.routine_privileges قبل الكتابة).
-- =====================================================================
drop function if exists public.admin_marketplace_list_seller_deliveries(text, text, int);

create function public.admin_marketplace_list_seller_deliveries(
  p_admin_phone text, p_admin_password text, p_limit int default 200
)
returns table(
  seller_order_id uuid, checkout_order_id uuid,
  seller_phone text, seller_display_name text, customer_phone text, delivery_fee numeric,
  driver_phone text, driver_name text, order_status text, created_at timestamptz,
  required_vehicle_categories text[], driver_vehicle_category text, vehicle_match boolean
)
language plpgsql security definer set search_path = public, extensions as $$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return; end if;
  return query
    select so.id, so.checkout_order_id, so.seller_phone, s.display_name,
           co.customer_phone, so.delivery_fee,
           o.driver_phone, o.driver_name, o.status, so.created_at,
           public.required_vehicle_categories_for_order(so.linked_order_id::text),
           da.vehicle_category,
           case
             when o.driver_phone is null then true
             else da.vehicle_category = any(public.required_vehicle_categories_for_order(so.linked_order_id::text))
           end
    from public.marketplace_seller_orders so
    join public.marketplace_checkout_orders co on co.id = so.checkout_order_id
    left join public.marketplace_sellers s on s.seller_phone = so.seller_phone
    left join public.orders o on o.id = so.linked_order_id
    left join lateral (
      select da.vehicle_category
      from public.driver_applications da
      where da.phone = o.driver_phone and da.status = 'approved'
      order by da.created_at desc
      limit 1
    ) da on true
    where so.delivery_method = 'wslha'
    order by so.created_at desc
    limit p_limit;
end;
$$;
grant execute on function public.admin_marketplace_list_seller_deliveries(text, text, int) to public, anon, authenticated, service_role;
