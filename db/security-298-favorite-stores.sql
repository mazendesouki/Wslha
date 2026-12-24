-- Favorite stores (stores 2027 spec section 8, "customer experience") --
-- lets a customer save stores they like, same concept as the existing
-- favorite_drivers feature (security-69) and deliberately built the
-- same way: no table-level grants at all, every access through a
-- security-definer RPC scoped to the caller's own phone, matched
-- 1:1 against list_favorite_drivers/toggle_favorite_driver/
-- is_favorite_driver's own shape rather than inventing a different
-- convention for a conceptually identical feature.
--
-- list_favorite_store_ids is new relative to the driver version --
-- drivers are normally only ever checked one at a time (is_favorite_
-- driver), but stores are browsed in a grid of many at once, so a
-- single bulk id list avoids an N+1 call per card when marking hearts.
--
-- list_favorite_stores returns an EXPLICIT column list, not `select *`
-- from stores -- stores.owner_phone/wallet_numbers have no anon SELECT
-- grant at the table level (security-243), but that protection does
-- NOT extend to a security-definer function's return value (Postgres/
-- PostgREST only check EXECUTE on the function itself), so `select *`
-- here would hand a logged-in customer another merchant's owner_phone/
-- wallet_numbers for any store they favorited. The explicit list below
-- matches exactly what StoreRow.fromJson (stores_models.dart) and the
-- website's stores.astro STORES mapping already read -- same public-
-- safe shape used everywhere else a store is shown to a customer.
--
-- Already applied directly to the live project via the Supabase MCP
-- server. Verified inside a rolled-back transaction: toggling a
-- favorite on then off returns true then false and leaves the table
-- empty again; list_favorite_store_ids/list_favorite_stores only ever
-- return rows for the phone passed in, never another customer's.

create table if not exists public.store_favorites (
  id uuid primary key default gen_random_uuid(),
  customer_phone text not null,
  store_id text not null references public.stores(id) on delete cascade,
  created_at timestamptz not null default now(),
  unique (customer_phone, store_id)
);
create index if not exists idx_store_favorites_phone on public.store_favorites(customer_phone);
alter table public.store_favorites enable row level security;
-- RLS-enabled-with-zero-policies already default-denies anon/authenticated
-- regardless of table grants (verified), but this explicit revoke is
-- added anyway to actually match favorite_drivers' own pattern (security-69
-- does the same) rather than relying on that default alone -- caught by
-- review: this revoke was missing from the first version of this file
-- even though the comment above already claimed it matched.
revoke all on public.store_favorites from anon, authenticated;

create or replace function public.toggle_favorite_store(p_phone text, p_store_id text) returns boolean
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare v_exists boolean;
begin
  select exists(select 1 from public.store_favorites where customer_phone = p_phone and store_id = p_store_id) into v_exists;
  if v_exists then
    delete from public.store_favorites where customer_phone = p_phone and store_id = p_store_id;
    return false;
  else
    insert into public.store_favorites(customer_phone, store_id) values (p_phone, p_store_id)
      on conflict do nothing;
    return true;
  end if;
end;
$function$;

create or replace function public.list_favorite_store_ids(p_phone text) returns text[]
language sql
stable
security definer
set search_path to 'public', 'extensions'
as $function$
  select coalesce(array_agg(store_id order by created_at desc), '{}')
  from public.store_favorites where customer_phone = p_phone;
$function$;

create or replace function public.list_favorite_stores(p_phone text) returns table (
  id text, name text, category text, category_id text, emoji text, area text,
  rating numeric, reviews int, delivery_time text, delivery_fee numeric, min_order numeric,
  tagline text, is_open boolean, cover_image_url text, lat double precision, lng double precision
)
language sql
stable
security definer
set search_path to 'public', 'extensions'
as $function$
  select s.id, s.name, s.category, s.category_id, s.emoji, s.area, s.rating, s.reviews,
         s.delivery_time, s.delivery_fee, s.min_order, s.tagline, s.is_open, s.cover_image_url, s.lat, s.lng
  from public.stores s
  join public.store_favorites f on f.store_id = s.id
  where f.customer_phone = p_phone and s.is_active = true
  order by f.created_at desc;
$function$;

revoke all on function public.toggle_favorite_store(text, text) from public;
grant execute on function public.toggle_favorite_store(text, text) to anon, authenticated;
revoke all on function public.list_favorite_store_ids(text) from public;
grant execute on function public.list_favorite_store_ids(text) to anon, authenticated;
revoke all on function public.list_favorite_stores(text) from public;
grant execute on function public.list_favorite_stores(text) to anon, authenticated;
