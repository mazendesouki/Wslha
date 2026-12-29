-- =====================================================================
--  وصّلها — Security #323: حالة الطلب/الشحنة للعميل في سوق المستعمل
--
--  لا يوجد أي RPC أو صفحة حاليًا تُظهر للعميل حالة شحن طلباته في سوق
--  المستعمل — marketplace_my_seller_orders (306/314) خاصة بالبائع،
--  ومفيش أي marketplace_my_orders للعميل. العميل مكنش عنده أي طريقة
--  يعرف بيها هل طلبه لسه قيد المراجعة، قيد التنفيذ، بيتم البحث عن
--  سائق ليه، في الطريق، ولا وصله فعلًا.
--
--  marketplace_my_orders() بتجمع كل seller_order الخاص بالعميل، مع
--  المنتجات (من marketplace_order_items)، وتحسب customer_status موحّدة
--  تغطي مسارين مختلفين تمامًا:
--   - التوصيل عبر سائقي وصّلها (delivery_method='wslha'): fulfillment_
--     status بيتحول لـ'accepted' فورًا وقت الطلب (مفيش مراجعة بائع
--     حقيقية)، فالحالة الفعلية بتتحدد من orders.status + driver_phone.
--   - التوصيل من البائع نفسه (delivery_method='seller'): fulfillment_
--     status هو مصدر الحقيقة الوحيد (pending→accepted/preparing→
--     ready/dispatched→delivered)، وده البائع بيحدّثه يدويًا.
--
--  EXECUTE متروكة بدون منح لـ anon/authenticated (نفس نمط security-313
--  لأي RPC بيحمل هوية عميل) — المسار الوحيد هو API route جديد بيتحقق
--  من التوكن ويستخدم service-role، زي my-interactions.ts بالظبط.
-- =====================================================================
create or replace function public.marketplace_my_orders(p_customer_phone text)
returns table(
  checkout_order_id uuid, seller_order_id uuid,
  seller_phone text, seller_display_name text,
  delivery_method text, fulfillment_status text, customer_status text,
  subtotal numeric, delivery_fee numeric, total numeric,
  driver_name text, driver_phone text,
  items jsonb, created_at timestamptz
)
language sql security definer set search_path = public, extensions as $$
  select
    so.checkout_order_id, so.id,
    so.seller_phone, s.display_name,
    so.delivery_method, so.fulfillment_status,
    case
      when so.fulfillment_status = 'cancelled' then 'cancelled'
      when so.fulfillment_status = 'returned' then 'returned'
      when so.delivery_method = 'wslha' then
        case
          when o.status = 'cancelled' then 'cancelled'
          when so.fulfillment_status = 'delivered' or o.status = 'delivered' then 'received'
          when o.status = 'on_the_way' then 'on_the_way'
          when o.status = 'preparing' then 'searching_driver'
          else 'pending_review'
        end
      else
        case
          when so.fulfillment_status = 'delivered' then 'received'
          when so.fulfillment_status in ('ready', 'dispatched') then 'on_the_way'
          when so.fulfillment_status in ('accepted', 'preparing') then 'in_progress'
          else 'pending_review'
        end
    end,
    so.subtotal, so.delivery_fee, so.subtotal + so.delivery_fee,
    o.driver_name, o.driver_phone,
    coalesce((
      select jsonb_agg(jsonb_build_object(
        'title', oi.product_title_snapshot, 'quantity', oi.quantity,
        'unit_price', oi.unit_price, 'line_total', oi.line_total
      ) order by oi.created_at)
      from public.marketplace_order_items oi where oi.seller_order_id = so.id
    ), '[]'::jsonb),
    so.created_at
  from public.marketplace_seller_orders so
  join public.marketplace_checkout_orders co on co.id = so.checkout_order_id
  left join public.marketplace_sellers s on s.seller_phone = so.seller_phone
  left join public.orders o on o.id = so.linked_order_id
  where co.customer_phone = p_customer_phone
  order by so.created_at desc;
$$;

revoke execute on function public.marketplace_my_orders(text) from anon, authenticated, public;
