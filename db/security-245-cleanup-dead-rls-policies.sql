-- وصّلها — cleanup pass triggered by the weekly performance-advisor check
-- flagging "multiple permissive policies" on several tables. Verified each
-- one via information_schema grants before touching anything:
--
-- driver_applications/merchant_applications/wallets/wallet_transactions:
-- these tables have NO SELECT grant at all for anon/authenticated (and
-- wallets/wallet_transactions have no INSERT/UPDATE/DELETE grant either) —
-- Postgres checks table-level GRANTs before RLS policies are ever
-- evaluated, so every policy below was already 100% inert dead code, not
-- a live security control (left over from before security-122/124's
-- lockdowns). Dropping them changes nothing functionally, just removes
-- confusing cruft and the advisor noise.
--
-- stores: the one exception — stores DOES have column-level SELECT
-- grants (security-243), so stores_select_all (qual=true) was NOT dead:
-- it was OR'd together with "public read stores" (qual=is_active=true)
-- and silently defeating that filter, making inactive/deleted stores
-- publicly visible too. Dropping it is a real (minor) bug fix, not just
-- cleanup — restores the original "only active stores are public" intent.
-- Verified live: an is_active=false row no longer returns via a raw
-- anon-key REST select, while active stores still do.
--
-- Safe to re-run (DROP POLICY IF EXISTS).
set search_path = public, extensions;

drop policy if exists "allow_anon_select_driver_app" on public.driver_applications;
drop policy if exists "driver_apps_select_all" on public.driver_applications;

drop policy if exists "allow_anon_select_merchant_app" on public.merchant_applications;
drop policy if exists "merchant_apps_select_all" on public.merchant_applications;

drop policy if exists "allow_anon_all_wallet_tx" on public.wallet_transactions;
drop policy if exists "wallet_tx_select_all" on public.wallet_transactions;

drop policy if exists "allow_anon_all_wallets" on public.wallets;
drop policy if exists "wallets_anon_select" on public.wallets;

drop policy if exists "stores_select_all" on public.stores;
