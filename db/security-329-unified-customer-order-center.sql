-- =====================================================================
--  وصّلها — Security #329: مركز طلبات موحّد للعميل (Phase 4)
--
--  كل نوع بائع (متاجر تقليدية، تجار فريلانس، سوق مستعمل) له بالفعل RPC
--  مستقل لطلبات العميل (get_my_orders, marketplace_my_orders,
--  freelancer_customer_orders) — لكن صفحة /orders الحالية كانت بتعتمد
--  على localStorage فقط ومفيهاش أي استدعاء حقيقي لقاعدة البيانات، وكمان
--  freelancer_customer_orders بترجع صفوف freelancer_orders الخام من غير
--  اسم التاجر أو عنوان الخدمة (مش كفاية لعرضها في واجهة موحّدة).
--
--  الملف ده بيضيف دالة جديدة واحدة بس (freelancer_customer_orders_detailed)
--  تجيب نفس البيانات زي القديمة بالظبط لكن مع اسم التاجر وعنوان الخدمة —
--  إضافية بالكامل، من غير ما تلمس freelancer_customer_orders الأصلية
--  (ملهاش أي استدعاء حالي في الواجهة عشان نطمن إن معدلتش حاجة شغالة).
--  التجميع الفعلي للطلبات التلاتة في قائمة واحدة بيحصل في طبقة الـ API
--  (src/pages/api/orders/unified.ts) مش هنا، عشان نفضل نعيد استخدام
--  الـ RPCs الموجودة زي ما هي.
-- =====================================================================
set search_path = public, extensions;

create or replace function public.freelancer_customer_orders_detailed(p_phone text)
returns table(
  id uuid, freelancer_phone text, freelancer_display_name text,
  listing_id uuid, listing_title text,
  price numeric, note text, status text, created_at timestamptz, updated_at timestamptz
)
language sql
security definer
set search_path = public, extensions
as $$
  select
    fo.id, fo.freelancer_phone, fm.display_name,
    fo.listing_id, fl.title,
    fo.price, fo.note, fo.status, fo.created_at, fo.updated_at
  from public.freelancer_orders fo
  left join public.freelancer_merchants fm on fm.phone = fo.freelancer_phone
  left join public.freelancer_listings fl on fl.id = fo.listing_id
  where fo.customer_phone = p_phone
  order by fo.created_at desc;
$$;
revoke execute on function public.freelancer_customer_orders_detailed(text) from anon, authenticated, public;
