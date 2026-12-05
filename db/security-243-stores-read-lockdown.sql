-- وصّلها — "strict RLS/RPC foundation", phase 1 of 2 (stores first; the
-- much bigger orders/rides lockdown is deliberately separate follow-up
-- work — both tables are read from 30+ call sites across both Flutter
-- apps and several Astro pages, including live .stream() subscriptions
-- that can't simply have SELECT revoked without breaking realtime, and
-- rushing that alongside this would risk live order/ride flows).
--
-- Confirmed before this migration: public.stores had a wide-open anon/
-- authenticated SELECT grant (`select=*` straight off the table, no RPC,
-- no RLS) — meaning owner_phone and wallet_numbers (already encrypted at
-- rest as of security-242, but there's no reason to also hand out the
-- ciphertext in bulk) were readable by anyone browsing the public store
-- directory via a raw REST call, same "F12 → Network tab → dump
-- everything" exposure flagged for payment numbers, just column-shaped
-- instead of table-shaped this time.
--
-- Fix: column-level GRANT instead of a view or RLS policy — this is the
-- narrowest fix that actually works here. True row-level RLS can't
-- verify identity in this project (no Supabase Auth / JWT yet, see
-- docs/auth-migration-plan.md) but column grants need no identity at
-- all: they just remove owner_phone/wallet_numbers from what anon/
-- authenticated can read off this table, full stop, for every access
-- path (REST, the few remaining .stream() subscriptions, this file's own
-- future queries) — not just the ones I happen to update today.
--
-- Three places needed real server-side access to the excluded columns
-- (merchant reading their own store back, admin managing stores) — those
-- move to security-definer RPCs instead, same ownership/password-gating
-- convention already used throughout this project.
--
-- Safe to re-run (REVOKE/GRANT are idempotent; CREATE OR REPLACE FUNCTION).
set search_path = public, extensions;

revoke select on public.stores from anon, authenticated;
grant select (
  id, name, category, category_id, emoji, area, phone, address,
  rating, reviews, delivery_time, delivery_fee, min_order, tagline,
  is_open, is_active, created_at, lat, lng
) on public.stores to anon, authenticated;

-- Merchant's own full row (incl. owner_phone/wallet_numbers ciphertext —
-- harmless now it's encrypted, and merchant_get_wallet_numbers/security-242
-- is still the only place the *decrypted* numbers come back from).
create or replace function public.get_my_store(p_merchant_phone text)
returns setof public.stores
language sql
security definer
set search_path = public, extensions
as $$
  select * from public.stores
   where owner_phone in (p_merchant_phone,
                         case when p_merchant_phone like '+20%' then '0'||substr(p_merchant_phone,4) else p_merchant_phone end,
                         case when p_merchant_phone like '0%'   then '+2'||p_merchant_phone           else p_merchant_phone end)
   order by created_at desc
   limit 1;
$$;
grant execute on function public.get_my_store(text) to anon, authenticated;

create or replace function public.admin_list_stores(p_admin_phone text, p_admin_password text)
returns setof public.stores
language plpgsql
security definer
set search_path = public, extensions
as $$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return; end if;
  return query select * from public.stores order by created_at desc limit 200;
end;
$$;
grant execute on function public.admin_list_stores(text, text) to anon, authenticated;

create or replace function public.admin_get_store_by_owner_phone(p_admin_phone text, p_admin_password text, p_owner_phone text)
returns setof public.stores
language plpgsql
security definer
set search_path = public, extensions
as $$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return; end if;
  return query
    select * from public.stores
     where owner_phone in (p_owner_phone,
                           case when p_owner_phone like '+20%' then '0'||substr(p_owner_phone,4) else p_owner_phone end,
                           case when p_owner_phone like '0%'   then '+2'||p_owner_phone           else p_owner_phone end)
     order by created_at desc
     limit 1;
end;
$$;
grant execute on function public.admin_get_store_by_owner_phone(text, text, text) to anon, authenticated;
