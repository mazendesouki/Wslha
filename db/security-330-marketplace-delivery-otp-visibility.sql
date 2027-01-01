-- =====================================================================
--  وصّلها — Security #330: كود تسليم الشحنة ظاهر للعميل في سوق المستعمل
--
--  نظام كود التسليم (orders.delivery_otp + confirm_order_delivery RPC)
--  موجود بالفعل ومطبّق تلقائيًا على طلبات سوق المستعمل عن طريق التوصيل
--  بسائقي وصّلها (marketplace_checkout بيسجّل الطلب في orders الأساسية
--  نفسها ويربطه بـ marketplace_seller_orders.linked_order_id) — مفيش
--  حاجة تتبنى من الصفر، نفس الـ RPC ونفس شاشة السائق (driver_home_
--  screen.dart's _askDeliveryOtp) شغالين عادي.
--
--  لكن marketplace_my_orders() (security-323) مكنتش بتجيب delivery_otp
--  أصلًا، فشاشة العميل المخصصة لمتابعة طلبات سوق المستعمل (used_goods_
--  orders_screen.dart) مفيهاش أي مكان يعرض الكود — العميل كان لازم يفتح
--  شاشة الفاتورة العامة (order_invoice_screen.dart) بشكل منفصل عشان
--  يلاقي الكود، وده مش مربوط من شاشة السوق المستعمل أصلًا.
--
--  بنضيف delivery_otp كعمود في الخرج، متخفي (null) أول ما الحالة توصل
--  'received' — مفيش داعي يفضل ظاهر بعد التسليم. وبرضه null تلقائيًا
--  لطلبات delivery_method='seller' (مفيش orders row مربوطة أصلًا).
-- =====================================================================
drop function if exists public.marketplace_my_orders(text);

create or replace function public.marketplace_my_orders(p_customer_phone text)
returns table(
  checkout_order_id uuid, seller_order_id uuid,
  seller_phone text, seller_display_name text,
  delivery_method text, fulfillment_status text, customer_status text,
  subtotal numeric, delivery_fee numeric, total numeric,
  driver_name text, driver_phone text, delivery_otp text,
  items jsonb, created_at timestamptz
)
language sql security definer set search_path = public, extensions as $$
  with base as (
    select
      so.checkout_order_id, so.id as seller_order_id,
      so.seller_phone, s.display_name as seller_display_name,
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
      end as customer_status,
      so.subtotal, so.delivery_fee, so.subtotal + so.delivery_fee as total,
      o.driver_name, o.driver_phone, o.delivery_otp as raw_delivery_otp,
      coalesce((
        select jsonb_agg(jsonb_build_object(
          'title', oi.product_title_snapshot, 'quantity', oi.quantity,
          'unit_price', oi.unit_price, 'line_total', oi.line_total
        ) order by oi.created_at)
        from public.marketplace_order_items oi where oi.seller_order_id = so.id
      ), '[]'::jsonb) as items,
      so.created_at
    from public.marketplace_seller_orders so
    join public.marketplace_checkout_orders co on co.id = so.checkout_order_id
    left join public.marketplace_sellers s on s.seller_phone = so.seller_phone
    left join public.orders o on o.id = so.linked_order_id
    where co.customer_phone = p_customer_phone
  )
  select
    checkout_order_id, seller_order_id, seller_phone, seller_display_name,
    delivery_method, fulfillment_status, customer_status,
    subtotal, delivery_fee, total, driver_name, driver_phone,
    case when customer_status = 'received' then null else raw_delivery_otp end,
    items, created_at
  from base
  order by created_at desc;
$$;

revoke execute on function public.marketplace_my_orders(text) from anon, authenticated, public;
