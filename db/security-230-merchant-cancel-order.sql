-- وصّلها — Merchant-requested: a real "cancel" action for store orders,
-- including after a driver has already been dispatched.
--
-- Before this, a merchant's only way to back out of an order was
-- merchant_reject_order (security-141), which only works while status is
-- 'pending' or 'preparing' — once accept_dispatch_offer() flips an order
-- to 'on_the_way' with a driver assigned, there was no way for the
-- merchant to cancel it at all.
--
-- Confirmed before writing this: both Flutter apps already have full,
-- unused UI support for a 'cancelled' order status — distinct from
-- 'rejected' — in orders_repository.dart's status-label map,
-- orders_screen.dart/driver_orders_screen.dart's status colors and
-- cancelled-filter sets, and order_invoice_screen.dart's OTP-visibility
-- check. Nothing in the database has ever written it. This uses that
-- existing, dormant status rather than introducing a new one or
-- overloading 'rejected' for a semantically different situation (merchant
-- never took the order vs. merchant backed out of one already in
-- progress, possibly with a driver already en route).
--
-- Safe to re-run (ADD COLUMN IF NOT EXISTS; CREATE OR REPLACE FUNCTION).
set search_path = public, extensions;

alter table public.orders
  add column if not exists cancelled_at timestamptz,
  add column if not exists cancel_reason text;

create or replace function public.merchant_cancel_order(
  p_order_id uuid, p_merchant_phone text, p_reason text default null
)
returns boolean
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_order public.orders%rowtype; v_owns boolean; v_rows int;
  v_merchant_variants text[] := array[
    p_merchant_phone,
    case when p_merchant_phone like '+20%' then '0'||substr(p_merchant_phone,4) else p_merchant_phone end,
    case when p_merchant_phone like '0%'   then '+2'||p_merchant_phone           else p_merchant_phone end
  ];
begin
  select * into v_order from public.orders where id = p_order_id for update;
  if not found then raise exception 'order_not_found'; end if;

  select exists(select 1 from public.stores where id = v_order.store_id and owner_phone = any(v_merchant_variants)) into v_owns;
  if not v_owns then raise exception 'not_your_store'; end if;
  if v_order.status not in ('pending', 'preparing', 'on_the_way') then raise exception 'order_not_cancellable'; end if;

  update public.orders
     set status = 'cancelled', cancelled_at = now(), cancel_reason = p_reason
   where id = p_order_id;
  get diagnostics v_rows = row_count;
  return v_rows > 0;
end;
$$;

grant execute on function public.merchant_cancel_order(uuid, text, text) to anon, authenticated;
