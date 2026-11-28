-- وصّلها — adds covering indexes for 8 foreign keys flagged by Supabase's
-- performance advisor as unindexed (each one is hit by a real, frequent
-- query path: store product/menu listings, order lookups, coupon
-- redemption checks, driver application vehicle-model joins, session
-- replacement chains). Also drops one of two identical indexes on
-- ratings(customer, rated_by) — a pure duplicate, no behavior change.
-- CONCURRENTLY avoided here since Supabase's migration runner executes
-- inside a transaction; these tables aren't large/hot enough for a
-- regular CREATE INDEX to cause a meaningful lock duration.

create index if not exists idx_orders_store_id on public.orders(store_id);
create index if not exists idx_products_store_id on public.products(store_id);
create index if not exists idx_products_section_id on public.products(section_id);
create index if not exists idx_menu_sections_store_id on public.menu_sections(store_id);
create index if not exists idx_marketplace_orders_item_id on public.marketplace_orders(item_id);
create index if not exists idx_coupon_redemptions_coupon_id on public.coupon_redemptions(coupon_id);
create index if not exists idx_driver_applications_vehicle_model_id on public.driver_applications(vehicle_model_id);
create index if not exists idx_auth_sessions_replaced_by on public.auth_sessions(replaced_by);

drop index if exists public.ratings_customer_ratedby_idx;
