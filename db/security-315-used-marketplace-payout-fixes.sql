-- وصّلها — Phase 7 code-review fixes for marketplace_request_payout
-- (security-307). Two bugs, now reachable for the first time via
-- /api/used-goods-seller/payout-request.ts:
--  1. No seller_not_registered guard (every other seller RPC in
--     security-307/306 has one) — any phone with wallet balance could
--     create a marketplace_payouts row without ever registering.
--  2. The balance check summed the seller's ENTIRE wallet_transactions
--     history, while marketplace_seller_dashboard_stats (security-314)
--     and admin_marketplace_process_payout's actual debit (security-307)
--     both scope to service_category = 'marketplace_order' — so the
--     balance shown on the dashboard never matched what this RPC
--     actually allowed to be withdrawn.
-- Same signature as the live function, so the existing
-- `revoke execute ... from anon, authenticated, public` (security-314)
-- still applies after this replace.
create or replace function public.marketplace_request_payout(p_seller_phone text, p_amount numeric, p_payout_method text, p_payout_destination text)
returns public.marketplace_payouts
language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_balance numeric; v_row public.marketplace_payouts;
begin
  if not exists (select 1 from public.marketplace_sellers where seller_phone = p_seller_phone) then
    raise exception 'seller_not_registered';
  end if;
  select coalesce(sum(amount), 0) into v_balance from public.wallet_transactions
    where phone = p_seller_phone and service_category = 'marketplace_order';
  if v_balance < p_amount then raise exception 'insufficient_wallet_balance'; end if;
  insert into public.marketplace_payouts (seller_phone, amount, payout_method, payout_destination)
  values (p_seller_phone, p_amount, p_payout_method, p_payout_destination) returning * into v_row;
  return v_row;
end;
$$;
