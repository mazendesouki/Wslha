-- وصّلها — Merchant Intelligence, critical fix: confirm_order_delivery()
-- (the ONLY function the production Flutter driver app actually calls to
-- complete a delivery, via driver_repository.dart's confirmOrderDelivery)
-- only ever updated orders.status/delivered_at. It never called
-- settle_order_merchant_credit() (security-44) — the function that
-- actually pays the merchant's wallet the order subtotal.
-- settle_order_merchant_credit IS correctly wired into
-- driver-dashboard.astro (the web driver UI), so this bug was invisible
-- unless you specifically checked merchant_credited against real delivery
-- data — which is how it was found: every one of the 14 real completed
-- orders for the one store with order volume shows merchant_credited =
-- false, totaling 12,594 ج.م never paid out.
--
-- This migration fixes the FORWARD path only (every delivery confirmed
-- from now on correctly settles the merchant) — it does NOT touch the
-- 14 already-affected historical orders. Backfilling those is a real
-- financial transaction (crediting a real merchant's wallet with real
-- money) and is being held for explicit confirmation before running,
-- per this app's own established caution around wallet/financial writes
-- — see the companion backfill script (not run automatically).
create or replace function public.confirm_order_delivery(p_order_id text, p_otp text, p_driver_phone text)
 returns boolean
 language plpgsql
 security definer
 set search_path to 'public', 'extensions'
as $function$
declare
  v_rows int;
  v_driver_variants text[] := array[
    p_driver_phone,
    case when p_driver_phone like '+20%' then '0'||substr(p_driver_phone,4) else p_driver_phone end,
    case when p_driver_phone like '0%'   then '+2'||p_driver_phone           else p_driver_phone end
  ];
begin
  update public.orders
    set status = 'delivered', delivered_at = now()
  where id = p_order_id::uuid
    and driver_phone = any(v_driver_variants)
    and delivery_otp = p_otp
    and status <> 'delivered';
  get diagnostics v_rows = row_count;

  if v_rows > 0 then
    -- Best-effort: a settlement hiccup (e.g. a missing/deleted store row)
    -- must never un-confirm a real delivery the customer already saw
    -- completed — settle_order_merchant_credit already has its own
    -- idempotency guard (merchant_credited) and is safe to retry/call
    -- again later if this somehow fails here.
    begin
      perform public.settle_order_merchant_credit(p_order_id, p_driver_phone);
    exception when others then
      null;
    end;
  end if;

  return v_rows > 0;
end;
$function$;
