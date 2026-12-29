-- =====================================================================
--  وصّلها — Security #319: سوق المستعمل — التحقق من سعر العرض (Phase 11)
-- =====================================================================
--  جزء من مراجعة الأمان الشاملة للمرحلة 11: marketplace_make_offer
--  كانت بتقبل أي رقم في p_offer_price من غير أي تحقق — تقدر تبقى
--  صفر أو سالبة، وبيتم حفظها زي ما هي في marketplace_offers وتتعرض
--  في لوحة تحكم البائع (used-goods-seller/offers-mine.ts). العروض مش
--  مربوطة مباشرة بأي تدفق مالي (قبول عرض بيسجل الحالة بس، والشراء
--  الفعلي بيعدي على marketplace_checkout بسعر المنتج المعلن، مش سعر
--  العرض) فمفيش خطر مالي مباشر، لكن قيمة سالبة/صفر في واجهة البائع
--  مربكة وبلا معنى. آمن لإعادة التشغيل — نفس توقيع الدالة بالظبط.
-- =====================================================================
create or replace function public.marketplace_make_offer(
  p_product_id uuid, p_buyer_phone text, p_offer_price numeric, p_message text default null
)
returns public.marketplace_offers
language plpgsql
security definer
set search_path = public, extensions
as $$
declare v_row public.marketplace_offers;
begin
  if p_offer_price is null or p_offer_price <= 0 then raise exception 'invalid_offer_price'; end if;
  if not exists (select 1 from public.marketplace_products where id = p_product_id and status in ('approved')) then
    raise exception 'product_not_available';
  end if;
  insert into public.marketplace_offers (product_id, buyer_phone, offer_price, message)
  values (p_product_id, p_buyer_phone, p_offer_price, p_message)
  returning * into v_row;
  return v_row;
end;
$$;

--  نفس التحقق على سعر الرد المضاد (counter) من البائع — نفس السبب.
create or replace function public.marketplace_respond_offer(
  p_seller_phone text, p_offer_id uuid, p_action text, p_counter_price numeric default null
)
returns boolean
language plpgsql
security definer
set search_path = public, extensions
as $$
begin
  if p_action not in ('accept','reject','counter') then raise exception 'invalid_action'; end if;
  if p_action = 'counter' and (p_counter_price is null or p_counter_price <= 0) then
    raise exception 'invalid_counter_price';
  end if;
  update public.marketplace_offers o set
    status = case p_action when 'accept' then 'accepted' when 'reject' then 'rejected' else 'countered' end,
    counter_price = case when p_action = 'counter' then p_counter_price else o.counter_price end,
    responded_at = now()
  from public.marketplace_products p
  where o.id = p_offer_id and o.product_id = p.id and p.seller_phone = p_seller_phone and o.status = 'pending';
  return found;
end;
$$;
