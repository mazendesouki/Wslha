-- Supabase performance advisor: 31 "multiple permissive policies" warnings
-- across 8 tables (several on hot tables like accounts, hit on every
-- login/registration). Postgres evaluates every permissive policy that
-- matches a given role+action and ORs their results together, so two
-- overlapping policies cost double the evaluation for identical effect.
-- Each DROP below removes a policy that is fully redundant given another
-- one still left in place on the same table — verified against the exact
-- qual/with_check expressions (pg_policies), not just by name — so this
-- changes zero actual permissions.

-- accounts: 3 INSERT policies, all unconditional (check=true); the
-- 'public'-role one already covers anon+authenticated, making the other
-- two pure duplicates. Likewise for SELECT and UPDATE (2 unconditional
-- policies each, the 'public' one already covering everything).
drop policy if exists "accounts_insert_all" on public.accounts;
drop policy if exists "allow registration" on public.accounts;
drop policy if exists "allow login" on public.accounts;
drop policy if exists "accounts_update_all" on public.accounts;

-- app_settings: two SELECT policies with the byte-identical condition
-- (qual=true) on the same anon+authenticated roles.
drop policy if exists "app_settings_anon_read" on public.app_settings;

-- driver_applications / merchant_applications: same pattern as accounts
-- above — an unconditional 'public'-role policy already covers what the
-- narrower anon+authenticated-only duplicate also granted.
drop policy if exists "driver_apps_insert_all" on public.driver_applications;
drop policy if exists "driver_apps_update_all" on public.driver_applications;
drop policy if exists "merchant_apps_insert_all" on public.merchant_applications;
drop policy if exists "merchant_apps_update_all" on public.merchant_applications;

-- driver_locations: "driver_loc_all" is a cmd=ALL policy with
-- qual=false/with_check=false for anon — i.e. it never actually grants
-- anything, for any action, under any circumstance (a permissive policy
-- that's always false contributes nothing to the OR union with any real
-- policy, and Postgres already default-denies when no policy exists at
-- all). It was flagged as a duplicate on DELETE/INSERT/SELECT/UPDATE
-- simultaneously; dropping it is a pure no-op on actual behavior and
-- clears all 4 of those findings at once.
drop policy if exists "driver_loc_all" on public.driver_locations;

-- menu_sections / products / ratings: each has one cmd=ALL policy on
-- 'public' that's already unconditional (qual=true) or already broader
-- than the second policy (products' "anon all products" is qual=true,
-- strictly broader than "public read products"'s qual=is_available=true
-- — true OR (is_available=true) is always true, so the narrower one was
-- already contributing nothing). The second, narrower SELECT-only policy
-- in each case is redundant.
drop policy if exists "public read sections" on public.menu_sections;
drop policy if exists "public read products" on public.products;
drop policy if exists "ratings_select_all" on public.ratings;
