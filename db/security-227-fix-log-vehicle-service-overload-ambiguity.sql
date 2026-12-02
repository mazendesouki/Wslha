-- وصّلها — Real bug found while test-driving the maintenance submit flow
-- (log_vehicle_service/update_vehicle_service_log) at the database level.
--
-- security-224 and security-226 both added new trailing parameters to
-- these two functions via CREATE OR REPLACE FUNCTION. Postgres only
-- replaces a function in place when the parameter list is identical —
-- adding more parameters (even with DEFAULTs) changes the function's
-- identity, so each "CREATE OR REPLACE" actually created a NEW overload
-- alongside the old one instead of replacing it. Three versions of each
-- function have been coexisting since: the original (13/14 params, pre-
-- session), security-224's (18/19 params), and security-226's current
-- one (21/22 params).
--
-- The Flutter app always sends the full current parameter set by name
-- (confirmed in vehicle_service_repository.dart), so PostgREST's own
-- call resolution hasn't hit this in production — but any other caller
-- using a partial named-argument set (a direct SQL call, a future admin
-- tool, a test) gets "function ... is not unique" instead of the
-- function actually running, since Postgres can't disambiguate between
-- overloads that are all compatible with a partial argument set via
-- their own DEFAULTs. Confirmed live via a rolled-back transaction.
--
-- Fix: drop the two obsolete overloads of each function, keeping only
-- the current (security-226) one. Nothing calls the old shorter
-- signatures by name — the app's RPC payloads already include every
-- field those versions lack.
--
-- Safe to re-run (DROP ... IF EXISTS).
set search_path = public, extensions;

drop function if exists public.log_vehicle_service(
  text, text, text, numeric, numeric, numeric, text, timestamptz, numeric, numeric, numeric, text[], text
);
drop function if exists public.log_vehicle_service(
  text, text, text, numeric, numeric, numeric, text, timestamptz, numeric, numeric, numeric, text[], text, numeric, numeric, text, date, numeric
);

drop function if exists public.update_vehicle_service_log(
  text, uuid, text, text, numeric, numeric, numeric, text, timestamptz, numeric, numeric, numeric, text[], text
);
drop function if exists public.update_vehicle_service_log(
  text, uuid, text, text, numeric, numeric, numeric, text, timestamptz, numeric, numeric, numeric, text[], text, numeric, numeric, text, date, numeric
);
