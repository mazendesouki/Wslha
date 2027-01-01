-- =====================================================================
--  وصّلها — Security #331: كراش تأكيد التسليم في سوق المستعمل (FK على wallet_transactions)
--
--  السائق لما يدخل كود التسليم لطلب سوق المستعمل، confirm_order_delivery
--  بتعمل update على orders.status='delivered' — والـ trigger
--  trg_marketplace_settle_on_order_delivered (security-307/310) بتتفعّل
--  تلقائيًا على نفس الـ UPDATE وتنادي marketplace_settle_seller_order()
--  عشان تدفع للبائع من محفظته.
--
--  اتلقط حالة حقيقية: marketplace_seller_orders.seller_phone كان متسجل
--  بصيغة '+20...' بينما accounts.phone لنفس الحساب مسجل بالصيغة المحلية
--  '0...' (الصيغة القياسية في كل التطبيق، راجع phone_utils.dart's
--  normalizeEgyptianPhone). الـ insert في wallet_transactions بيفشل بـ
--  foreign key violation (wallet_transactions_phone_fkey) لأن الصيغتين
--  مش متطابقتين حرفيًا.
--
--  المشكلة الأكبر: الـ trigger function دي كانت من غير أي exception
--  handling خالص — فلما الـ insert يفشل، الـ UPDATE كله (بما فيه
--  orders.status='delivered' الأساسي) بيعمل rollback، والخطأ الخام
--  (PostgrestException) بيوصل لتطبيق السائق مباشرة، والطلب فضل عالق
--  على حالته القديمة (on_the_way) وكأن التسليم ما اتأكدش خالص.
--
--  نفس المبدأ اللي اتطبق قبل كده في confirm_order_delivery نفسها
--  (security-203: "a settlement hiccup... must never un-confirm a real
--  delivery") لازم يتطبق هنا بالظبط:
--   1. marketplace_settle_seller_order تحاول تطابق أي صيغة فعلية موجودة
--      في accounts قبل ما تعمل insert — بدل ما تفترض إن seller_phone
--      متسجل بنفس الصيغة اللي في accounts.phone.
--   2. الـ trigger نفسها تبقى best-effort بالكامل — أي مشكلة غير
--      متوقعة في التسوية (مهما كان سببها) متمنعش تأكيد التسليم
--      الأساسي من النجاح.
-- =====================================================================
create or replace function public.marketplace_settle_seller_order(p_seller_order_id uuid)
returns boolean language plpgsql security definer set search_path to 'public','extensions' as $$
declare
  v_order public.marketplace_seller_orders;
  v_seller public.marketplace_sellers;
  v_account_phone text;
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
    -- seller_phone قد يكون متسجل بصيغة مختلفة (+20.../0...) عن الصيغة
    -- الفعلية في accounts.phone — نحدد الصيغة الصح قبل أي insert، بدل ما
    -- نفترض تطابق حرفي ونكسر الـ FK.
    select phone into v_account_phone from public.accounts
      where phone = any(array[
        v_order.seller_phone,
        case when v_order.seller_phone like '+20%' then '0'||substr(v_order.seller_phone,4) else v_order.seller_phone end,
        case when v_order.seller_phone like '0%'   then '+2'||v_order.seller_phone           else v_order.seller_phone end
      ])
      limit 1;

    if v_account_phone is not null then
      insert into public.wallet_transactions (id, phone, amount, type, reference_id, note, service_category)
      values (gen_random_uuid()::text, v_account_phone, v_order.seller_payable, 'earning', v_order.id::text,
              'صافي بيع من سوق المستعمل', 'marketplace_order');
      update public.marketplace_seller_orders set seller_credited = true, fulfillment_status = 'delivered', updated_at = now() where id = v_order.id;
    end if;
    -- لو مفيش أي حساب مطابق خالص (حالة غريبة حقًا)، بنسيب seller_credited
    -- زي ما هي من غير كريديت — آمن للمحاولة تاني لاحقًا، زي ما التعليق
    -- الأصلي بيقول بالظبط.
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

create or replace function public._marketplace_settle_on_order_delivered() returns trigger
language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_seller_order_id uuid;
begin
  if new.status = 'delivered' and old.status is distinct from 'delivered' then
    select id into v_seller_order_id from public.marketplace_seller_orders where linked_order_id = new.id;
    if v_seller_order_id is not null then
      -- Best-effort, same principle as confirm_order_delivery (security-203):
      -- a settlement/tracking hiccup must never roll back a delivery
      -- confirmation the driver/customer already completed. Both
      -- marketplace_deliveries sync and the wallet settlement itself are
      -- safe to retry later (seller_credited/commission_settled guards).
      begin
        update public.marketplace_deliveries set status = 'delivered', delivered_at = now(), updated_at = now()
          where seller_order_id = v_seller_order_id;
        perform public.marketplace_settle_seller_order(v_seller_order_id);
      exception when others then
        null;
      end;
    end if;
  end if;
  return new;
end;
$$;
