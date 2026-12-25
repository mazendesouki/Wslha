-- Full "Used Products Marketplace" schema (new system, v1).
-- Deliberately separate from the pre-existing marketplace_items/
-- marketplace_orders/marketplace_reports (a minimal OLX-style classifieds
-- bolt-on, left fully untouched — see architecture report). Two spec
-- table names collide with those legacy tables, so this schema uses
-- marketplace_checkout_orders (not marketplace_orders) and
-- marketplace_product_reports (not marketplace_reports).
-- Also deliberately separate from stores/products/orders (the merchant
-- food/retail-delivery vertical) per the approved decision: individual +
-- commercial sellers both live here as marketplace_sellers, optionally
-- cross-linked to an existing stores.id when a merchant already runs a
-- WSLHA store, but products/cart/checkout are new tables, not shared —
-- that vertical's single-store cart/order model can't safely hold a
-- multi-seller split.
-- No formal FK constraints on *_phone columns, matching this project's
-- established convention (stores.owner_phone has none either) — phone
-- format (local 0xxx vs +20xxx) isn't normalized at the DB layer anywhere
-- in this codebase, so a real FK would be unsafe to add here first.

-- ───────────────────────── sellers ─────────────────────────
create table public.marketplace_sellers (
  id uuid primary key default gen_random_uuid(),
  seller_phone text not null unique,
  seller_type text not null check (seller_type in ('individual','commercial')),
  display_name text not null,
  bio text,
  avatar_url text,
  city text,
  area text,
  lat double precision,
  lng double precision,
  is_verified boolean not null default false,
  verification_status text not null default 'unverified'
    check (verification_status in ('unverified','pending','verified','rejected')),
  rating numeric not null default 0,
  reviews integer not null default 0,
  linked_store_id text references public.stores(id) on delete set null,
  status text not null default 'active' check (status in ('active','suspended','banned')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index idx_marketplace_sellers_phone on public.marketplace_sellers(seller_phone);
create index idx_marketplace_sellers_status on public.marketplace_sellers(status);

create table public.marketplace_seller_verifications (
  id uuid primary key default gen_random_uuid(),
  seller_phone text not null,
  document_type text not null,
  document_url text not null,
  status text not null default 'pending' check (status in ('pending','approved','rejected')),
  reviewed_by text,
  review_note text,
  created_at timestamptz not null default now(),
  reviewed_at timestamptz
);
create index idx_mkt_seller_verif_phone on public.marketplace_seller_verifications(seller_phone);
create index idx_mkt_seller_verif_status on public.marketplace_seller_verifications(status);

-- ───────────────────────── catalog ─────────────────────────
create table public.marketplace_categories (
  id text primary key,
  name_ar text not null,
  name_en text not null,
  icon text,
  parent_id text references public.marketplace_categories(id) on delete set null,
  sort_order integer not null default 0,
  is_active boolean not null default true
);

create table public.marketplace_products (
  id uuid primary key default gen_random_uuid(),
  seller_phone text not null,
  category_id text references public.marketplace_categories(id) on delete set null,
  title text not null,
  description text,
  brand text,
  model text,
  condition text not null check (condition in ('new','like_new','used_good','used_fair','for_parts')),
  price numeric not null check (price >= 0),
  compare_at_price numeric check (compare_at_price is null or compare_at_price >= 0),
  quantity integer not null default 1 check (quantity >= 0),
  city text,
  area text,
  lat double precision,
  lng double precision,
  defects text,
  repair_history text,
  video_url text,
  delivery_methods jsonb not null default '["wslha"]'::jsonb,
  status text not null default 'draft' check (status in
    ('draft','submitted','under_review','approved','rejected','changes_requested','suspended','archived','sold_out')),
  rejection_reason text,
  admin_note text,
  views integer not null default 0,
  favorites_count integer not null default 0,
  is_featured boolean not null default false,
  approved_at timestamptz,
  approved_by text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index idx_mkt_products_seller on public.marketplace_products(seller_phone);
create index idx_mkt_products_status on public.marketplace_products(status);
create index idx_mkt_products_category on public.marketplace_products(category_id);
create index idx_mkt_products_created on public.marketplace_products(created_at desc);

create table public.marketplace_product_images (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.marketplace_products(id) on delete cascade,
  image_url text not null,
  sort_order integer not null default 0,
  created_at timestamptz not null default now()
);
create index idx_mkt_product_images_product on public.marketplace_product_images(product_id);

create table public.marketplace_product_attributes (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.marketplace_products(id) on delete cascade,
  attr_key text not null,
  attr_value text not null,
  sort_order integer not null default 0
);
create index idx_mkt_product_attrs_product on public.marketplace_product_attributes(product_id);

create table public.marketplace_product_reviews (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.marketplace_products(id) on delete cascade,
  order_item_id uuid,
  reviewer_phone text not null,
  rating integer not null check (rating between 1 and 5),
  comment text,
  created_at timestamptz not null default now()
);
create index idx_mkt_product_reviews_product on public.marketplace_product_reviews(product_id);

create table public.marketplace_favorites (
  id uuid primary key default gen_random_uuid(),
  customer_phone text not null,
  product_id uuid not null references public.marketplace_products(id) on delete cascade,
  created_at timestamptz not null default now(),
  unique (customer_phone, product_id)
);
create index idx_mkt_favorites_customer on public.marketplace_favorites(customer_phone);

create table public.marketplace_followers (
  id uuid primary key default gen_random_uuid(),
  customer_phone text not null,
  seller_phone text not null,
  created_at timestamptz not null default now(),
  unique (customer_phone, seller_phone)
);
create index idx_mkt_followers_seller on public.marketplace_followers(seller_phone);

create table public.marketplace_offers (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.marketplace_products(id) on delete cascade,
  buyer_phone text not null,
  offer_price numeric not null check (offer_price >= 0),
  status text not null default 'pending' check (status in ('pending','accepted','rejected','countered','expired','withdrawn')),
  counter_price numeric,
  message text,
  created_at timestamptz not null default now(),
  responded_at timestamptz
);
create index idx_mkt_offers_product on public.marketplace_offers(product_id);
create index idx_mkt_offers_buyer on public.marketplace_offers(buyer_phone);

create table public.marketplace_questions (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.marketplace_products(id) on delete cascade,
  customer_phone text not null,
  question text not null,
  answer text,
  answered_at timestamptz,
  created_at timestamptz not null default now()
);
create index idx_mkt_questions_product on public.marketplace_questions(product_id);

create table public.marketplace_product_reports (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.marketplace_products(id) on delete cascade,
  reporter_phone text not null,
  reason text not null,
  status text not null default 'open' check (status in ('open','reviewed','dismissed')),
  created_at timestamptz not null default now()
);
create index idx_mkt_product_reports_product on public.marketplace_product_reports(product_id);
create index idx_mkt_product_reports_status on public.marketplace_product_reports(status);

-- ───────────────────────── cart ─────────────────────────
create table public.marketplace_carts (
  id uuid primary key default gen_random_uuid(),
  customer_phone text not null unique,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.marketplace_cart_items (
  id uuid primary key default gen_random_uuid(),
  cart_id uuid not null references public.marketplace_carts(id) on delete cascade,
  product_id uuid not null references public.marketplace_products(id) on delete cascade,
  quantity integer not null default 1 check (quantity > 0),
  delivery_method text not null default 'wslha' check (delivery_method in ('wslha','seller')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (cart_id, product_id)
);
create index idx_mkt_cart_items_cart on public.marketplace_cart_items(cart_id);

-- ───────────────────────── orders ─────────────────────────
-- Parent order spanning possibly several sellers (named *_checkout_orders
-- to avoid colliding with the legacy marketplace_orders table).
create table public.marketplace_checkout_orders (
  id uuid primary key default gen_random_uuid(),
  customer_phone text not null,
  customer_name text,
  delivery_address text,
  delivery_lat double precision,
  delivery_lng double precision,
  subtotal numeric not null default 0,
  delivery_total numeric not null default 0,
  service_fee numeric not null default 0,
  discount_total numeric not null default 0,
  tax_total numeric not null default 0,
  grand_total numeric not null default 0,
  payment_method text not null check (payment_method in ('wallet','cash')),
  payment_status text not null default 'pending' check (payment_status in ('pending','paid','partially_paid','failed','refunded')),
  status text not null default 'placed' check (status in ('placed','processing','completed','cancelled')),
  client_request_id text not null unique,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index idx_mkt_checkout_orders_customer on public.marketplace_checkout_orders(customer_phone);

-- One per seller within a checkout order — the real fulfillment unit.
create table public.marketplace_seller_orders (
  id uuid primary key default gen_random_uuid(),
  checkout_order_id uuid not null references public.marketplace_checkout_orders(id) on delete cascade,
  seller_phone text not null,
  subtotal numeric not null default 0,
  delivery_fee numeric not null default 0,
  commission_amount numeric not null default 0,
  seller_payable numeric not null default 0,
  delivery_method text not null check (delivery_method in ('wslha','seller')),
  fulfillment_status text not null default 'pending' check (fulfillment_status in
    ('pending','accepted','preparing','ready','dispatched','delivered','cancelled','returned')),
  cancellation_reason text,
  seller_delivery_info jsonb,
  linked_order_id uuid references public.orders(id) on delete set null,
  commission_settled boolean not null default false,
  seller_credited boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index idx_mkt_seller_orders_checkout on public.marketplace_seller_orders(checkout_order_id);
create index idx_mkt_seller_orders_seller on public.marketplace_seller_orders(seller_phone);
create index idx_mkt_seller_orders_status on public.marketplace_seller_orders(fulfillment_status);

create table public.marketplace_order_items (
  id uuid primary key default gen_random_uuid(),
  seller_order_id uuid not null references public.marketplace_seller_orders(id) on delete cascade,
  product_id uuid references public.marketplace_products(id) on delete set null,
  product_title_snapshot text not null,
  unit_price numeric not null,
  quantity integer not null check (quantity > 0),
  line_total numeric not null,
  created_at timestamptz not null default now()
);
create index idx_mkt_order_items_seller_order on public.marketplace_order_items(seller_order_id);

create table public.marketplace_order_status_history (
  id uuid primary key default gen_random_uuid(),
  seller_order_id uuid not null references public.marketplace_seller_orders(id) on delete cascade,
  status text not null,
  note text,
  changed_by text,
  created_at timestamptz not null default now()
);
create index idx_mkt_order_status_history_order on public.marketplace_order_status_history(seller_order_id);

-- ───────────────────────── payments & finance ─────────────────────────
-- No separate "financial_transactions" ledger table — reuses the existing
-- wallet_transactions ledger (type/service_category already generic
-- enough: 'payment'/'earning'/'commission' + service_category=
-- 'marketplace_order'), per "do not create duplicate tables".
create table public.marketplace_payments (
  id uuid primary key default gen_random_uuid(),
  checkout_order_id uuid not null references public.marketplace_checkout_orders(id) on delete cascade,
  method text not null check (method in ('wallet','cash')),
  amount numeric not null,
  status text not null default 'pending' check (status in ('pending','succeeded','failed','refunded')),
  wallet_transaction_id text,
  gateway_reference text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index idx_mkt_payments_checkout on public.marketplace_payments(checkout_order_id);

create table public.marketplace_refunds (
  id uuid primary key default gen_random_uuid(),
  checkout_order_id uuid not null references public.marketplace_checkout_orders(id) on delete cascade,
  seller_order_id uuid references public.marketplace_seller_orders(id) on delete set null,
  amount numeric not null check (amount > 0),
  reason text,
  status text not null default 'pending' check (status in ('pending','approved','rejected','processed')),
  processed_by text,
  created_at timestamptz not null default now(),
  processed_at timestamptz
);
create index idx_mkt_refunds_checkout on public.marketplace_refunds(checkout_order_id);

create table public.marketplace_commissions (
  id uuid primary key default gen_random_uuid(),
  seller_order_id uuid not null references public.marketplace_seller_orders(id) on delete cascade,
  seller_phone text not null,
  seller_type text not null,
  rate_pct numeric not null,
  amount numeric not null,
  wallet_transaction_id text,
  created_at timestamptz not null default now()
);
create index idx_mkt_commissions_seller on public.marketplace_commissions(seller_phone);

create table public.marketplace_payouts (
  id uuid primary key default gen_random_uuid(),
  seller_phone text not null,
  amount numeric not null check (amount > 0),
  status text not null default 'requested' check (status in ('requested','approved','paid','rejected')),
  payout_method text,
  payout_destination text,
  requested_at timestamptz not null default now(),
  processed_at timestamptz,
  processed_by text,
  note text
);
create index idx_mkt_payouts_seller on public.marketplace_payouts(seller_phone);
create index idx_mkt_payouts_status on public.marketplace_payouts(status);

-- ───────────────────────── delivery ─────────────────────────
-- Only needed for the seller-managed path + a uniform status/timeline for
-- both paths; WSLHA-dispatch fulfillment already gets full tracking for
-- free via the existing orders/dispatch_offers pipeline (linked via
-- marketplace_seller_orders.linked_order_id), so this table doesn't
-- duplicate that — it's the record for "which path, and seller-path
-- tracking fields" uniformly, so the UI has one place to read either way.
create table public.marketplace_deliveries (
  id uuid primary key default gen_random_uuid(),
  seller_order_id uuid not null unique references public.marketplace_seller_orders(id) on delete cascade,
  method text not null check (method in ('wslha','seller')),
  linked_order_id uuid references public.orders(id) on delete set null,
  carrier_name text,
  tracking_reference text,
  status text not null default 'pending' check (status in ('pending','picked_up','in_transit','delivered','failed')),
  proof_image_url text,
  delivered_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.marketplace_delivery_events (
  id uuid primary key default gen_random_uuid(),
  delivery_id uuid not null references public.marketplace_deliveries(id) on delete cascade,
  event_type text not null,
  note text,
  actor_phone text,
  created_at timestamptz not null default now()
);
create index idx_mkt_delivery_events_delivery on public.marketplace_delivery_events(delivery_id);

-- ───────────────────────── RLS ─────────────────────────
-- Public read limited to what's safe (approved products only — "pending
-- products must never appear in public searches or storefronts" is a
-- mandatory rule enforced here at the RLS layer, not just app-level
-- filtering, unlike the looser precedent on the stores/products tables).
-- All writes go through SECURITY DEFINER RPCs (next migration), which
-- bypass RLS entirely — no insert/update/delete policies are granted to
-- anon/authenticated on any of these tables.
alter table public.marketplace_sellers enable row level security;
alter table public.marketplace_seller_verifications enable row level security;
alter table public.marketplace_categories enable row level security;
alter table public.marketplace_products enable row level security;
alter table public.marketplace_product_images enable row level security;
alter table public.marketplace_product_attributes enable row level security;
alter table public.marketplace_product_reviews enable row level security;
alter table public.marketplace_favorites enable row level security;
alter table public.marketplace_followers enable row level security;
alter table public.marketplace_offers enable row level security;
alter table public.marketplace_questions enable row level security;
alter table public.marketplace_product_reports enable row level security;
alter table public.marketplace_carts enable row level security;
alter table public.marketplace_cart_items enable row level security;
alter table public.marketplace_checkout_orders enable row level security;
alter table public.marketplace_seller_orders enable row level security;
alter table public.marketplace_order_items enable row level security;
alter table public.marketplace_order_status_history enable row level security;
alter table public.marketplace_payments enable row level security;
alter table public.marketplace_refunds enable row level security;
alter table public.marketplace_commissions enable row level security;
alter table public.marketplace_payouts enable row level security;
alter table public.marketplace_deliveries enable row level security;
alter table public.marketplace_delivery_events enable row level security;

create policy "public read active sellers" on public.marketplace_sellers for select to public
  using (status = 'active');
create policy "public read categories" on public.marketplace_categories for select to public
  using (is_active = true);
create policy "public read approved products" on public.marketplace_products for select to public
  using (status = 'approved');
create policy "public read product images" on public.marketplace_product_images for select to public
  using (exists (select 1 from public.marketplace_products p where p.id = product_id and p.status = 'approved'));
create policy "public read product attributes" on public.marketplace_product_attributes for select to public
  using (exists (select 1 from public.marketplace_products p where p.id = product_id and p.status = 'approved'));
create policy "public read product reviews" on public.marketplace_product_reviews for select to public
  using (true);
create policy "public read questions" on public.marketplace_questions for select to public
  using (true);
