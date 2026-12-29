-- Fix: _marketplace_settle_on_order_delivered (security-307) settled the
-- seller_order and credited the seller's wallet correctly when the
-- linked WSLHA orders row reached 'delivered', but never updated the
-- corresponding marketplace_deliveries row — it stayed 'pending'
-- forever, confirmed via live test (seller-managed path correctly
-- reached 'delivered' through marketplace_seller_update_fulfillment,
-- WSLHA path did not). The business/wallet logic was unaffected; only
-- delivery-tracking UI reading this table would show stale status.
create or replace function public._marketplace_settle_on_order_delivered() returns trigger
language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_seller_order_id uuid;
begin
  if new.status = 'delivered' and old.status is distinct from 'delivered' then
    select id into v_seller_order_id from public.marketplace_seller_orders where linked_order_id = new.id;
    if v_seller_order_id is not null then
      update public.marketplace_deliveries set status = 'delivered', delivered_at = now(), updated_at = now()
        where seller_order_id = v_seller_order_id;
      perform public.marketplace_settle_seller_order(v_seller_order_id);
    end if;
  end if;
  return new;
end;
$$;
