-- Phase 7 of the used-marketplace build: seller dashboard (web).
--
-- Three things in one migration:
--
-- 1) Seed starter categories. marketplace_categories has been empty
--    since security-305/306 — the only way to add one is
--    admin_marketplace_upsert_category (admin-password gated), and
--    there is no admin UI for it yet (that's Phase 8). Without at
--    least a few rows, marketplace_create_product() can never succeed
--    (p_category_id is a required param with no default and the
--    seller dashboard needs something to put in a <select>). Seeded
--    directly here since this migration runs with full DB
--    privileges; admin can still add/edit more via the existing RPC
--    once Phase 8 ships a UI for it.
--
-- 2) New/enriched seller-facing read RPCs the dashboard needs that
--    security-306/307 never added: a seller can't see their own
--    draft/rejected/pending products (RLS only allows public reads of
--    'approved'/'sold_out'), can't see offers/questions on their own
--    products without scanning by product one at a time, and
--    marketplace_my_seller_orders only ever returned aggregate
--    numbers with no buyer name/address/items — useless for actually
--    fulfilling a seller-managed order.
--
-- 3) Same IDOR fix shape as security-313, applied to the seller side:
--    every seller-identity RPC below (register/profile/verification/
--    product CRUD/offer response/question answer/fulfillment/payout)
--    still took p_seller_phone directly from any anon/authenticated
--    caller with EXECUTE rights — the exact bug security-313 fixed for
--    customer_phone/buyer_phone/reporter_phone, just never applied
--    here because the seller dashboard didn't exist yet. The new
--    /api/used-goods-seller/* routes (same commit) are the only path
--    in from here on, via the service-role key — same as every
--    /api/used-goods/* route already does for the customer side.

-- ───────────────────────── 1) starter categories ─────────────────────────
insert into public.marketplace_categories (id, name_ar, name_en, icon, sort_order) values
  ('electronics',     'إلكترونيات',           'Electronics',           '📱', 10),
  ('home-appliances', 'أجهزة منزلية',         'Home Appliances',       '🧺', 20),
  ('furniture',       'أثاث',                 'Furniture',             '🛋️', 30),
  ('clothing',        'ملابس وإكسسوارات',     'Clothing & Accessories','👕', 40),
  ('kids-baby',       'أطفال ومواليد',        'Kids & Baby',           '🍼', 50),
  ('sports-hobbies',  'رياضة وهوايات',        'Sports & Hobbies',      '⚽', 60),
  ('books-stationery','كتب وقرطاسية',         'Books & Stationery',    '📚', 70),
  ('vehicle-parts',   'قطع غيار ومركبات',     'Vehicle Parts',         '🚗', 80),
  ('other',           'أخرى',                 'Other',                 '📦', 999)
on conflict (id) do nothing;

-- ───────────────────────── 2) new/enriched seller read RPCs ─────────────────────────

create or replace function public.marketplace_my_products(p_seller_phone text)
returns table (
  id uuid, category_id text, title text, condition text, price numeric, compare_at_price numeric,
  quantity integer, status text, rejection_reason text, admin_note text, views integer,
  favorites_count integer, cover_image text, created_at timestamptz, updated_at timestamptz
)
language sql security definer set search_path to 'public','extensions' as $$
  select p.id, p.category_id, p.title, p.condition, p.price, p.compare_at_price,
    p.quantity, p.status, p.rejection_reason, p.admin_note, p.views, p.favorites_count,
    (select image_url from public.marketplace_product_images i where i.product_id = p.id order by sort_order limit 1),
    p.created_at, p.updated_at
  from public.marketplace_products p
  where p.seller_phone = p_seller_phone
  order by p.created_at desc
  limit 300;
$$;

create or replace function public.marketplace_my_product_detail(p_seller_phone text, p_product_id uuid)
returns table (
  id uuid, category_id text, title text, description text, brand text, model text, condition text,
  price numeric, compare_at_price numeric, quantity integer, city text, area text, defects text,
  repair_history text, video_url text, delivery_methods jsonb, status text, rejection_reason text,
  admin_note text, images jsonb, attributes jsonb
)
language sql security definer set search_path to 'public','extensions' as $$
  select p.id, p.category_id, p.title, p.description, p.brand, p.model, p.condition,
    p.price, p.compare_at_price, p.quantity, p.city, p.area, p.defects, p.repair_history,
    p.video_url, p.delivery_methods, p.status, p.rejection_reason, p.admin_note,
    coalesce((select jsonb_agg(jsonb_build_object('url', i.image_url) order by i.sort_order)
      from public.marketplace_product_images i where i.product_id = p.id), '[]'::jsonb),
    coalesce((select jsonb_agg(jsonb_build_object('key', a.attr_key, 'value', a.attr_value))
      from public.marketplace_product_attributes a where a.product_id = p.id), '[]'::jsonb)
  from public.marketplace_products p
  where p.id = p_product_id and p.seller_phone = p_seller_phone;
$$;

create or replace function public.marketplace_my_seller_offers(p_seller_phone text)
returns table (
  id uuid, product_id uuid, product_title text, buyer_phone text, offer_price numeric,
  status text, counter_price numeric, message text, created_at timestamptz
)
language sql security definer set search_path to 'public','extensions' as $$
  select o.id, o.product_id, p.title, o.buyer_phone, o.offer_price, o.status, o.counter_price, o.message, o.created_at
  from public.marketplace_offers o
  join public.marketplace_products p on p.id = o.product_id
  where p.seller_phone = p_seller_phone
  order by o.created_at desc
  limit 200;
$$;

create or replace function public.marketplace_my_seller_questions(p_seller_phone text)
returns table (
  id uuid, product_id uuid, product_title text, customer_phone text, question text,
  answer text, created_at timestamptz
)
language sql security definer set search_path to 'public','extensions' as $$
  select q.id, q.product_id, p.title, q.customer_phone, q.question, q.answer, q.created_at
  from public.marketplace_questions q
  join public.marketplace_products p on p.id = q.product_id
  where p.seller_phone = p_seller_phone
  order by q.created_at desc
  limit 200;
$$;

create or replace function public.marketplace_my_payouts(p_seller_phone text)
returns setof public.marketplace_payouts
language sql security definer set search_path to 'public','extensions' as $$
  select * from public.marketplace_payouts where seller_phone = p_seller_phone order by requested_at desc limit 200;
$$;

create or replace function public.marketplace_seller_dashboard_stats(p_seller_phone text)
returns table (
  active_products integer, pending_products integer, draft_products integer,
  pending_orders integer, pending_offers integer, open_questions integer,
  wallet_balance numeric, lifetime_sales numeric
)
language sql security definer set search_path to 'public','extensions' as $$
  select
    (select count(*)::int from public.marketplace_products where seller_phone = p_seller_phone and status in ('approved','sold_out')),
    (select count(*)::int from public.marketplace_products where seller_phone = p_seller_phone and status in ('submitted','under_review')),
    (select count(*)::int from public.marketplace_products where seller_phone = p_seller_phone and status in ('draft','changes_requested')),
    (select count(*)::int from public.marketplace_seller_orders where seller_phone = p_seller_phone and fulfillment_status not in ('delivered','cancelled','returned')),
    (select count(*)::int from public.marketplace_offers o join public.marketplace_products p on p.id = o.product_id where p.seller_phone = p_seller_phone and o.status = 'pending'),
    (select count(*)::int from public.marketplace_questions q join public.marketplace_products p on p.id = q.product_id where p.seller_phone = p_seller_phone and q.answer is null),
    (select coalesce(sum(amount), 0) from public.wallet_transactions where phone = p_seller_phone and service_category = 'marketplace_order'),
    (select coalesce(sum(seller_payable), 0) from public.marketplace_seller_orders where seller_phone = p_seller_phone and seller_credited = true);
$$;

-- marketplace_my_seller_orders previously returned only aggregate
-- numbers (security-307) — useless for actually fulfilling an order.
-- Return type is changing, so this needs a drop first (CREATE OR
-- REPLACE can't change a function's output columns).
drop function if exists public.marketplace_my_seller_orders(text);
create or replace function public.marketplace_my_seller_orders(p_seller_phone text)
returns table(
  id uuid, checkout_order_id uuid, customer_name text, delivery_address text, payment_method text,
  subtotal numeric, delivery_fee numeric, commission_amount numeric, seller_payable numeric,
  delivery_method text, fulfillment_status text, created_at timestamptz, items jsonb
)
language sql security definer set search_path to 'public','extensions' as $$
  select so.id, so.checkout_order_id, co.customer_name, co.delivery_address, co.payment_method,
    so.subtotal, so.delivery_fee, so.commission_amount, so.seller_payable,
    so.delivery_method, so.fulfillment_status, so.created_at,
    coalesce((
      select jsonb_agg(jsonb_build_object(
        'title', oi.product_title_snapshot, 'unit_price', oi.unit_price,
        'quantity', oi.quantity, 'line_total', oi.line_total
      ) order by oi.created_at)
      from public.marketplace_order_items oi where oi.seller_order_id = so.id
    ), '[]'::jsonb) as items
  from public.marketplace_seller_orders so
  join public.marketplace_checkout_orders co on co.id = so.checkout_order_id
  where so.seller_phone = p_seller_phone
  order by so.created_at desc
  limit 200;
$$;

-- ───────────────────────── 3) storage buckets for the dashboard's uploads ─────────────────────────
-- Product photos and seller avatars must stay publicly viewable (same
-- as every other image bucket in this codebase) — but no anon/
-- authenticated insert policy at all, upload only via the new
-- /api/used-goods-seller/upload route's service-role key (security-297
-- shape). Verification documents (ID photos) are not public: no read
-- policy either, admin's Phase 8 review tooling will fetch them with
-- the service-role key / a signed URL, same precedent as driver-docs
-- (security-125).
insert into storage.buckets (id, name, public) values ('marketplace-uploads', 'marketplace-uploads', true)
on conflict (id) do nothing;
insert into storage.buckets (id, name, public) values ('marketplace-verifications', 'marketplace-verifications', false)
on conflict (id) do nothing;

drop policy if exists "public read marketplace-uploads" on storage.objects;
create policy "public read marketplace-uploads" on storage.objects
  for select using (bucket_id = 'marketplace-uploads');

-- ───────────────────────── 4) revoke EXECUTE from anon/authenticated/public ─────────────────────────
-- Same fix shape as security-313. marketplace_seller_dashboard_stats/
-- marketplace_my_products/marketplace_my_product_detail/
-- marketplace_my_seller_offers/marketplace_my_seller_questions/
-- marketplace_my_payouts are brand new above and were never granted to
-- anon/authenticated in the first place, but Postgres grants EXECUTE
-- to PUBLIC by default on every newly created function — revoke them
-- here too so they're not silently callable with an arbitrary phone
-- from day one.
revoke execute on function public.marketplace_register_seller(text, text, text, text, text, text, text, double precision, double precision, text) from anon, authenticated, public;
revoke execute on function public.marketplace_my_seller_profile(text) from anon, authenticated, public;
revoke execute on function public.marketplace_submit_seller_verification(text, text, text) from anon, authenticated, public;
revoke execute on function public.marketplace_create_product(text, text, text, text, numeric, text, text, text, numeric, integer, text, text, double precision, double precision, text, text, text, jsonb, jsonb, jsonb, boolean) from anon, authenticated, public;
revoke execute on function public.marketplace_submit_product_for_review(text, uuid) from anon, authenticated, public;
revoke execute on function public.marketplace_update_product(text, uuid, text, text, text, text, text, numeric, numeric, text, text, text, text, jsonb) from anon, authenticated, public;
revoke execute on function public.marketplace_set_product_quantity(text, uuid, integer) from anon, authenticated, public;
revoke execute on function public.marketplace_set_product_images(text, uuid, jsonb) from anon, authenticated, public;
revoke execute on function public.marketplace_archive_product(text, uuid) from anon, authenticated, public;
revoke execute on function public.marketplace_respond_offer(text, uuid, text, numeric) from anon, authenticated, public;
revoke execute on function public.marketplace_answer_question(text, uuid, text) from anon, authenticated, public;
revoke execute on function public.marketplace_seller_update_fulfillment(text, uuid, text, text) from anon, authenticated, public;
revoke execute on function public.marketplace_request_payout(text, numeric, text, text) from anon, authenticated, public;
revoke execute on function public.marketplace_my_seller_orders(text) from anon, authenticated, public;
revoke execute on function public.marketplace_my_products(text) from anon, authenticated, public;
revoke execute on function public.marketplace_my_product_detail(text, uuid) from anon, authenticated, public;
revoke execute on function public.marketplace_my_seller_offers(text) from anon, authenticated, public;
revoke execute on function public.marketplace_my_seller_questions(text) from anon, authenticated, public;
revoke execute on function public.marketplace_my_payouts(text) from anon, authenticated, public;
revoke execute on function public.marketplace_seller_dashboard_stats(text) from anon, authenticated, public;
