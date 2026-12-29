-- security-300-courier-ride-type.sql added new trailing optional params to
-- create_ride_idempotent via CREATE OR REPLACE, but Postgres treats a
-- different parameter list as a NEW overload rather than a replacement,
-- even when every new param has a DEFAULT. That left two overloads whose
-- named-argument signatures overlap for every call that omits the three
-- new params (i.e. every non-courier ride) -- Postgres (and PostgREST,
-- which calls RPCs with named JSON keys) can no longer pick one, so EVERY
-- ride booking via this RPC started failing with "function ... is not
-- unique" as soon as that migration applied. Caught and fixed same-day,
-- before any real booking hit it (confirmed via rides.created_at).
--
-- Drop the old 21-param overload; the new 24-param one (recipient_name/
-- recipient_phone/package_desc all default null) is a strict superset and
-- already covers every existing call site.
drop function if exists public.create_ride_idempotent(
  uuid, text, text, text, double precision, double precision, text,
  double precision, double precision, double precision, integer, integer,
  integer, text, text, jsonb, boolean, text, timestamp with time zone,
  text, text, integer
);
