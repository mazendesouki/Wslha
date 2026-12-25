-- Fix: security-307's RPCs (checkout, settlement, refunds, payouts) all
-- insert wallet_transactions with service_category='marketplace_order',
-- but the existing check constraint only allowed
-- ride_local/ride_external/ride_airport/order_store/order_delivery/other
-- — every one of those inserts would have failed at runtime. Caught via
-- live test before any real checkout ran. Purely additive.
alter table public.wallet_transactions drop constraint wallet_transactions_service_category_check;
alter table public.wallet_transactions add constraint wallet_transactions_service_category_check
  check (service_category = any (array['ride_local','ride_external','ride_airport','order_store','order_delivery','marketplace_order','other']));
