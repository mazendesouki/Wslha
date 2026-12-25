-- =====================================================================
--  وصّلها — Security #318: مراجعة المدفوعات والعمولات والتسوية (Phase 10)
--
--  الـ backend الأساسي اتبنى في Phase 4 (security-306/307/308) —
--  المراجعة دي لقت كذا ثغرة حقيقية في حسابات الأموال:
--
--  1) marketplace_request_payout بيتأكد من الرصيد وقت الطلب بس، و
--     admin_marketplace_process_payout كان بيوافق من غير ما يتأكد
--     تاني وقت الموافقة. الحل: إعادة فحص الرصيد وقت الموافقة +
--     advisory lock لكل بائع يمنع سباق بين موافقتين في نفس اللحظة.
--
--  2) marketplace_request_refund كان بياخد checkout_order_id بس،
--     وعمود seller_order_id في marketplace_refunds فاضل من غير ما
--     يتملى أبدًا — ومفيش أي caller أصلًا بينده. ومفيش أي تحقق من
--     إن المبلغ المطلوب استرداده أصلًا موجب، ولا إن الطلب نفسه
--     اتدفع، ولا إن استرداد طلب فيه أكتر من بائع لازم يكون مربوط
--     ببائع محدد. الحل: باراميتر اختياري جديد + RPC جديدة للأدمن +
--     دالة مشتركة بتتأكد إن مجموع الاستردادات (المعلّقة والمنفّذة)
--     ما يتخطاش إجمالي المبلغ المدفوع فعلًا، + فحوصات إن المبلغ موجب
--     وإن حالة الدفع "paid"/"partially_paid" وإن الطلب متعدد البائعين
--     لازم يحدد seller_order_id صراحةً.
--
--  3) admin_marketplace_process_refund كان بيرجّع فلوس للعميل من
--     غير ما يتأكد لو البائع كان اتصرف له أرباحه خلاص، معندوش حماية
--     من تكرار الموافقة (double-approve) ولا من تجاوز إجمالي الطلب
--     أو نصيب بائع بعينه لو اتوافق على أكتر من استرداد لنفس الطلب/
--     البائع بالتوازي، وكان بيضيع الربط بـ seller_order لما يتحدد
--     تلقائيًا (مش مكتوب في الصف). الحل: قفل على طلب الاسترداد + على
--     الطلب كله + على نصيب البائع المحدد وقت الموافقة، إعادة فحص
--     السقفين (الطلب كله ونصيب البائع) وقت الموافقة الفعلية مش وقت
--     الطلب بس، كتابة الـ seller_order المتحدد تلقائيًا في الصف،
--     ورجوع صافي البائع بالقد اللي لسه ماترجعش بس (من واقع دفتر
--     المحفظة مباشرة).
--
--  ملحوظة نطاق: العمولة (marketplace_commissions) نفسها مش بترجع —
--     الاسترجاع بيمس بس صافي البائع (seller_payable)، والعمولة
--     بتفضل محتفظ بيها كإيراد للمنصة حتى لو الطلب اترجع بالكامل؛ ده
--     قرار نطاق متعمّد (مش باگ) لحد ما يتاخد قرار سياسة عمل رسمي
--     بخصوص استرجاع العمولة من عدمه.
--
--  آمن لإعادة التشغيل.
-- =====================================================================

-- 1) إعادة فحص الرصيد وقت الموافقة + قفل لكل بائع يمنع سباق بين
--    موافقتين في نفس اللحظة على طلبين مختلفين لنفس البائع.
create or replace function public.admin_marketplace_process_payout(
  p_admin_phone text, p_admin_password text, p_payout_id uuid, p_approve boolean
)
returns boolean language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_payout public.marketplace_payouts; v_balance numeric;
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return false; end if;
  select * into v_payout from public.marketplace_payouts where id = p_payout_id and status = 'requested';
  if v_payout.id is null then return false; end if;
  if p_approve then
    perform pg_advisory_xact_lock(hashtextextended('marketplace_payout:' || v_payout.seller_phone, 0));
    select * into v_payout from public.marketplace_payouts where id = p_payout_id and status = 'requested';
    if v_payout.id is null then return false; end if;
    select coalesce(sum(amount), 0) into v_balance from public.wallet_transactions
      where phone = v_payout.seller_phone and service_category = 'marketplace_order';
    if v_balance < v_payout.amount then return false; end if;
    insert into public.wallet_transactions (id, phone, amount, type, reference_id, note, service_category)
    values (gen_random_uuid()::text, v_payout.seller_phone, -v_payout.amount, 'withdrawal', v_payout.id::text, 'سحب أرباح سوق المستعمل', 'marketplace_order');
    update public.marketplace_payouts set status = 'paid', processed_by = p_admin_phone, processed_at = now() where id = p_payout_id;
  else
    update public.marketplace_payouts set status = 'rejected', processed_by = p_admin_phone, processed_at = now() where id = p_payout_id;
  end if;
  return true;
end;
$$;

-- 2أ) دالة مشتركة: مجموع الاسترداد الجديد + أي استرداد معلّق/منفّذ
--     قبل كده (أيًا كان مربوط ببائع معين أو لأ) ما يتخطاش إجمالي
--     الطلب، وكمان — لو الاسترداد مربوط ببائع محدد — ما يتخطاش
--     نصيب البائع ده بعينه. دالة داخلية بحتة (زي _check_admin) —
--     هتتحجب من anon/authenticated تحت.
create or replace function public._marketplace_refund_amount_ok(
  p_checkout_order_id uuid, p_seller_order_id uuid, p_amount numeric
)
returns boolean language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_checkout_total numeric; v_checkout_already numeric; v_seller_cap numeric; v_seller_already numeric;
begin
  select grand_total into v_checkout_total from public.marketplace_checkout_orders where id = p_checkout_order_id;
  select coalesce(sum(amount), 0) into v_checkout_already from public.marketplace_refunds
    where checkout_order_id = p_checkout_order_id and status in ('pending', 'processed');
  if v_checkout_total is null or (v_checkout_already + p_amount) > v_checkout_total then
    return false;
  end if;
  if p_seller_order_id is not null then
    select so.subtotal + so.delivery_fee into v_seller_cap from public.marketplace_seller_orders so where so.id = p_seller_order_id;
    select coalesce(sum(amount), 0) into v_seller_already from public.marketplace_refunds
      where seller_order_id = p_seller_order_id and status in ('pending', 'processed');
    if v_seller_cap is null or (v_seller_already + p_amount) > v_seller_cap then
      return false;
    end if;
  end if;
  return true;
end;
$$;

-- 2ب) باراميتر اختياري جديد يربط الاسترداد بـ seller_order محدد، مع
--     فحص السقف أعلاه — بنمسح التوقيع القديم الأول عشان create or
--     replace هيضيف overload جديد بدل ما يستبدل القديم.
drop function if exists public.marketplace_request_refund(text, uuid, numeric, text);
create or replace function public.marketplace_request_refund(
  p_customer_phone text, p_checkout_order_id uuid, p_amount numeric, p_reason text,
  p_seller_order_id uuid default null
)
returns public.marketplace_refunds
language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_row public.marketplace_refunds;
begin
  if not exists (select 1 from public.marketplace_checkout_orders where id = p_checkout_order_id and customer_phone = p_customer_phone) then
    raise exception 'order_not_found';
  end if;
  if p_seller_order_id is not null and not exists (
    select 1 from public.marketplace_seller_orders where id = p_seller_order_id and checkout_order_id = p_checkout_order_id
  ) then
    raise exception 'seller_order_not_found';
  end if;
  if p_amount is null or p_amount <= 0 then
    raise exception 'invalid_amount';
  end if;
  if not exists (select 1 from public.marketplace_checkout_orders where id = p_checkout_order_id and payment_status in ('paid', 'partially_paid')) then
    raise exception 'order_not_paid';
  end if;
  if p_seller_order_id is null
     and (select count(*) from public.marketplace_seller_orders where checkout_order_id = p_checkout_order_id) > 1 then
    raise exception 'seller_order_required_for_multi_seller_order';
  end if;
  if not public._marketplace_refund_amount_ok(p_checkout_order_id, p_seller_order_id, p_amount) then
    raise exception 'amount_exceeds_order_total';
  end if;
  insert into public.marketplace_refunds (checkout_order_id, seller_order_id, amount, reason)
  values (p_checkout_order_id, p_seller_order_id, p_amount, p_reason) returning * into v_row;
  return v_row;
end;
$$;

-- الدالة اللي فوق دي معندهاش أي caller لسه (مفيش UI للعميل يطلب
-- استرداد)، فالأدمن لحد دلوقتي معندوش طريقة يعمل بيها استرداد مربوط
-- بـ seller_order أصلًا — بس يوافق/يرفض اللي موجود. RPC جديدة تديله
-- الإمكانية دي مباشرة، بنفس فحص السقف.
create or replace function public.admin_marketplace_create_refund(
  p_admin_phone text, p_admin_password text,
  p_checkout_order_id uuid, p_amount numeric, p_reason text,
  p_seller_order_id uuid default null
)
returns public.marketplace_refunds
language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_row public.marketplace_refunds;
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then raise exception 'forbidden'; end if;
  if not exists (select 1 from public.marketplace_checkout_orders where id = p_checkout_order_id) then
    raise exception 'order_not_found';
  end if;
  if p_seller_order_id is not null and not exists (
    select 1 from public.marketplace_seller_orders where id = p_seller_order_id and checkout_order_id = p_checkout_order_id
  ) then
    raise exception 'seller_order_not_found';
  end if;
  if p_amount is null or p_amount <= 0 then
    raise exception 'invalid_amount';
  end if;
  if not exists (select 1 from public.marketplace_checkout_orders where id = p_checkout_order_id and payment_status in ('paid', 'partially_paid')) then
    raise exception 'order_not_paid';
  end if;
  if p_seller_order_id is null
     and (select count(*) from public.marketplace_seller_orders where checkout_order_id = p_checkout_order_id) > 1 then
    raise exception 'seller_order_required_for_multi_seller_order';
  end if;
  if not public._marketplace_refund_amount_ok(p_checkout_order_id, p_seller_order_id, p_amount) then
    raise exception 'amount_exceeds_order_total';
  end if;
  insert into public.marketplace_refunds (checkout_order_id, seller_order_id, amount, reason)
  values (p_checkout_order_id, p_seller_order_id, p_amount, p_reason) returning * into v_row;
  return v_row;
end;
$$;

-- 3) قفل على طلب الاسترداد نفسه (يمنع تكرار الموافقة) + قفل على
--    الطلب كله وقت الموافقة (يمنع سباق بين استردادين مختلفين لنفس
--    الطلب)، وإعادة فحص السقف الإجمالي وقت الموافقة الفعلية مش وقت
--    الطلب بس — ونرجّع بس القد اللي لسه ماترجعش فعلًا من صافي البائع
--    (من واقع دفتر المحفظة مباشرة، مش علم/فلاج)، مع كتابة الـ
--    seller_order المتحدد تلقائيًا في صف الاسترداد نفسه عشان أي حساب
--    لاحق (استرداد تاني لنفس الطلب) يشوفه صح.
create or replace function public.admin_marketplace_process_refund(
  p_admin_phone text, p_admin_password text, p_refund_id uuid, p_approve boolean
)
returns boolean language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_refund public.marketplace_refunds; v_customer text; v_seller_order public.marketplace_seller_orders;
  v_target_seller_order_id uuid; v_already_reversed numeric; v_reversal numeric;
  v_seller_order_refunded numeric; v_checkout_refunded numeric; v_checkout_total numeric; v_seller_cap numeric;
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return false; end if;
  perform pg_advisory_xact_lock(hashtextextended('marketplace_refund:' || p_refund_id::text, 0));
  select * into v_refund from public.marketplace_refunds where id = p_refund_id and status = 'pending';
  if v_refund.id is null then return false; end if;
  if p_approve then
    -- قفل على الطلب كله يمنع استردادين مختلفين لنفس الطلب يتوافق
    -- عليهم في نفس اللحظة ويتخطوا الإجمالي سوا.
    perform pg_advisory_xact_lock(hashtextextended('marketplace_checkout_refund:' || v_refund.checkout_order_id::text, 0));
    select coalesce(sum(amount), 0) into v_checkout_refunded
    from public.marketplace_refunds where checkout_order_id = v_refund.checkout_order_id and status = 'processed';
    select grand_total into v_checkout_total from public.marketplace_checkout_orders where id = v_refund.checkout_order_id;
    if v_checkout_total is null or (v_checkout_refunded + v_refund.amount) > v_checkout_total then
      return false; -- تخطّى الإجمالي — يفضل الطلب pending لحد ما الأدمن يراجعه/يرفضه
    end if;

    -- حدّد الـ seller_order اللي المبلغ المسترجع ده بيخصه (إما المحدّد
    -- صراحةً، أو — لو الطلب كله لبائع واحد بس — الوحيد المتاح)، واقفل
    -- عليه وأعد فحص سقفه هو كمان قبل أي حركة فلوس — نفس منطق سقف
    -- الطلب كله فوق، بس على مستوى نصيب البائع ده وحده.
    v_target_seller_order_id := v_refund.seller_order_id;
    if v_target_seller_order_id is null
       and (select count(*) from public.marketplace_seller_orders where checkout_order_id = v_refund.checkout_order_id) = 1 then
      select id into v_target_seller_order_id from public.marketplace_seller_orders where checkout_order_id = v_refund.checkout_order_id;
    end if;
    if v_target_seller_order_id is not null then
      perform pg_advisory_xact_lock(hashtextextended('marketplace_seller_order_refund:' || v_target_seller_order_id::text, 0));
      select coalesce(sum(amount), 0) into v_seller_order_refunded
      from public.marketplace_refunds where seller_order_id = v_target_seller_order_id and status = 'processed';
      select so.subtotal + so.delivery_fee into v_seller_cap from public.marketplace_seller_orders so where so.id = v_target_seller_order_id;
      if v_seller_cap is null or (v_seller_order_refunded + v_refund.amount) > v_seller_cap then
        return false; -- تخطّى سقف نصيب البائع ده — يفضل الطلب pending لحد ما الأدمن يراجعه/يرفضه
      end if;
    end if;

    select customer_phone into v_customer from public.marketplace_checkout_orders where id = v_refund.checkout_order_id;
    insert into public.wallet_transactions (id, phone, amount, type, reference_id, note, service_category)
    values (gen_random_uuid()::text, v_customer, v_refund.amount, 'refund', v_refund.id::text, 'استرداد من سوق المستعمل', 'marketplace_order');
    update public.marketplace_refunds set status = 'processed', processed_by = p_admin_phone, processed_at = now() where id = p_refund_id;
    if v_refund.seller_order_id is null and v_target_seller_order_id is not null then
      update public.marketplace_refunds set seller_order_id = v_target_seller_order_id where id = p_refund_id;
    end if;

    if v_target_seller_order_id is not null then
      select * into v_seller_order from public.marketplace_seller_orders where id = v_target_seller_order_id for update;
      if v_seller_order.id is not null and v_seller_order.seller_credited then
        -- القد اللي اترجع فعلًا من صافي البائع لحد دلوقتي (عبر أي
        -- استردادات سابقة اتوافق عليها لنفس الـ seller_order).
        select coalesce(sum(-wt.amount), 0) into v_already_reversed
        from public.wallet_transactions wt
        join public.marketplace_refunds r on r.id::text = wt.reference_id
        where wt.type = 'refund_reversal' and r.seller_order_id = v_seller_order.id;
        v_reversal := least(v_refund.amount, greatest(v_seller_order.seller_payable - v_already_reversed, 0));
        if v_reversal > 0 then
          insert into public.wallet_transactions (id, phone, amount, type, reference_id, note, service_category)
          values (gen_random_uuid()::text, v_seller_order.seller_phone, -v_reversal, 'refund_reversal', v_refund.id::text,
                  'استرجاع صافي بيع بسبب استرداد — سوق المستعمل', 'marketplace_order');
        end if;
      end if;

      -- نقفل الطلب "returned" بس لو مجموع الاستردادات المنفّذة لنصيب
      -- البائع ده وصل لكامل المبلغ اللي العميل دفعه عنه (استرداد
      -- كامل) — غير كده بيفضل زي ما هو (استرداد جزئي).
      select coalesce(sum(amount), 0) into v_seller_order_refunded
      from public.marketplace_refunds where seller_order_id = v_seller_order.id and status = 'processed';
      if v_seller_order_refunded >= (v_seller_order.subtotal + v_seller_order.delivery_fee) then
        update public.marketplace_seller_orders set fulfillment_status = 'returned', updated_at = now() where id = v_seller_order.id;
      end if;
    end if;

    -- نقفل حالة الدفع على مستوى الطلب كله "refunded" بس لو مجموع
    -- الاستردادات المنفّذة لكل الطلب (بما فيها ده) وصل لإجمالي المبلغ
    -- المدفوع.
    if (v_checkout_refunded + v_refund.amount) >= v_checkout_total then
      update public.marketplace_checkout_orders set payment_status = 'refunded', updated_at = now() where id = v_refund.checkout_order_id;
    end if;
  else
    update public.marketplace_refunds set status = 'rejected', processed_by = p_admin_phone, processed_at = now() where id = p_refund_id;
  end if;
  return true;
end;
$$;

-- admin_marketplace_list_seller_deliveries (security-317) بيرجّع
-- بس الأعمدة اللي الـ UI كانت بتعرضها — دلوقتي محتاجين seller_order_id
-- و checkout_order_id برضو عشان زرار "طلب استرداد" الجديد في نفس
-- القائمة يقدر ينادي على admin_marketplace_create_refund فوق دي.
drop function if exists public.admin_marketplace_list_seller_deliveries(text, text, int);
create or replace function public.admin_marketplace_list_seller_deliveries(
  p_admin_phone text, p_admin_password text, p_limit int default 200
)
returns table(
  seller_order_id uuid, checkout_order_id uuid, seller_phone text, seller_display_name text,
  customer_phone text, delivery_fee numeric, driver_phone text, driver_name text,
  order_status text, created_at timestamptz
)
language plpgsql security definer set search_path = public, extensions as $$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return; end if;
  return query
    select so.id, so.checkout_order_id, so.seller_phone, s.display_name,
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

-- 4) marketplace_request_refund دالة هوية-عميل (زي marketplace_checkout
--    و marketplace_request_payout في security-313/314) — لازم تتحجب من
--    anon/authenticated عشان محدش يقدر ينادي عليها مباشرة بمفتاح
--    anon العام من غير ما يعدي من الـ API route اللي بتتحقق من التوكن.
--    الدوال الداخلية (بادئة _) برضو بتتحجب زي _check_admin.
revoke execute on function public.marketplace_request_refund(text, uuid, numeric, text, uuid) from anon, authenticated, public;
revoke execute on function public._marketplace_refund_amount_ok(uuid, uuid, numeric) from anon, authenticated, public;
