-- Merchant visual control center (stores 2027 spec section 7) --
-- lets a merchant set a cover photo for their store (shown on the
-- stores listing cards and the store detail page header), and closes a
-- real, pre-existing hole found while building it: the `product-images`
-- storage bucket has an "anon upload" INSERT policy with no auth check
-- at all (confirmed still live -- unlike the `promotions` bucket, which
-- had the exact same policy shape and was already fixed in
-- security-175, this one was never addressed). Anyone, logged in or
-- not, could POST an arbitrary file straight to
-- /storage/v1/object/product-images/* and have it served back publicly
-- under this project's domain.
--
-- Fix, mirroring security-175's approach exactly but for MERCHANT
-- ownership instead of admin password (there's no merchant login-token
-- system in this dashboard at all -- every merchant_* RPC already
-- trusts a client-supplied phone and verifies it server-side against
-- stores.owner_phone, so this follows that same existing, established
-- pattern rather than inventing a new auth model just for uploads):
--   1. Both buckets lose their open INSERT policy.
--   2. A new, lightweight merchant_verify_store_ownership RPC lets a
--      server route check "does this phone own this store" before
--      touching storage, without requiring a password the way an
--      admin-gated upload would.
--   3. New API routes (src/pages/api/merchant/upload-product-image.ts,
--      upload-store-cover.ts) call that RPC, then upload via the
--      service-role key -- the only way either bucket can be written
--      to now.
--
-- Already applied directly to the live project via the Supabase MCP
-- server. Verified inside rolled-back transactions: ownership mismatch
-- correctly returns false from merchant_verify_store_ownership; the
-- coalesce behavior of merchant_update_store_settings's new
-- p_cover_image_url param leaves an existing cover untouched when
-- omitted, same as every other field on this RPC.

alter table public.stores add column if not exists cover_image_url text;

-- stores has table-level SELECT revoked entirely, with an explicit
-- per-column grant whitelist instead (security-243) -- a new column
-- needs its own grant added here or PostgREST returns a BLANKET
-- permission-denied for the whole request the instant any caller
-- selects it, not just a missing field. Caught by a background review
-- before this shipped: both stores.astro and store/[id].astro's
-- build-time fetches already select cover_image_url, which would have
-- 401'd outright and silently emptied the entire public stores
-- directory and every real store's detail page build.
grant select (cover_image_url) on public.stores to anon, authenticated;

-- Lightweight ownership check for the new upload routes -- same phone-
-- normalization comparison every merchant_* RPC already uses, just
-- with no side effect (pure read), so a route can gate a storage write
-- on it before ever touching the service-role key.
create or replace function public.merchant_verify_store_ownership(
  p_merchant_phone text,
  p_store_id text
) returns boolean
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
begin
  return exists(
    select 1 from public.stores
     where id = p_store_id
       and owner_phone in (p_merchant_phone,
                           case when p_merchant_phone like '+20%' then '0'||substr(p_merchant_phone,4) else p_merchant_phone end,
                           case when p_merchant_phone like '0%'   then '+2'||p_merchant_phone           else p_merchant_phone end)
  );
end;
$function$;
revoke all on function public.merchant_verify_store_ownership(text, text) from public;
grant execute on function public.merchant_verify_store_ownership(text, text) to anon, authenticated;

-- merchant_update_store_settings gains p_cover_image_url (coalesce
-- pattern, same as every other field here) -- signature changes
-- (new trailing param), so the old one is dropped first per this
-- project's convention for any such change.
drop function if exists public.merchant_update_store_settings(text, text, text, text, text, text, numeric, numeric, text, text);

create or replace function public.merchant_update_store_settings(
  p_merchant_phone text,
  p_store_id text,
  p_name text default null,
  p_emoji text default null,
  p_display_phone text default null,
  p_address text default null,
  p_delivery_fee numeric default null,
  p_min_order numeric default null,
  p_delivery_time text default null,
  p_tagline text default null,
  p_cover_image_url text default null
) returns boolean
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare v_rows int;
begin
  update public.stores
     set name            = coalesce(p_name, name),
         emoji           = coalesce(p_emoji, emoji),
         phone           = coalesce(p_display_phone, phone),
         address         = coalesce(p_address, address),
         delivery_fee    = coalesce(p_delivery_fee, delivery_fee),
         min_order       = coalesce(p_min_order, min_order),
         delivery_time   = coalesce(p_delivery_time, delivery_time),
         tagline         = coalesce(p_tagline, tagline),
         cover_image_url = coalesce(p_cover_image_url, cover_image_url)
   where id = p_store_id
     and owner_phone in (p_merchant_phone,
                         case when p_merchant_phone like '+20%' then '0'||substr(p_merchant_phone,4) else p_merchant_phone end,
                         case when p_merchant_phone like '0%'   then '+2'||p_merchant_phone           else p_merchant_phone end);
  get diagnostics v_rows = row_count;
  return v_rows > 0;
end;
$function$;
revoke all on function public.merchant_update_store_settings(text, text, text, text, text, text, numeric, numeric, text, text, text) from public;
grant execute on function public.merchant_update_store_settings(text, text, text, text, text, text, numeric, numeric, text, text, text) to anon, authenticated;

-- New bucket for store cover photos -- public read (customers browse
-- without logging in, same as every other public asset here), locked
-- from the start: no anon/authenticated insert policy at all, upload
-- only via the new API route's service-role key.
insert into storage.buckets (id, name, public)
values ('store-covers', 'store-covers', true)
on conflict (id) do nothing;

drop policy if exists "public read store-covers" on storage.objects;
create policy "public read store-covers" on storage.objects
  for select using (bucket_id = 'store-covers');

-- The actual security fix: product-images loses its open "anyone can
-- upload" policy. Public read is untouched -- product photos must stay
-- visible to every customer browsing a store, same as before.
drop policy if exists "anon upload product-images" on storage.objects;
