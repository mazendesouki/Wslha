-- وصّلها — Extends the merchant/driver wallet-payment mechanism
-- (security-232/233, store orders) to rides — local, external, and
-- airport. Before this, rides_screen.dart's "محفظة" pill was wired up
-- but permanently disabled (selected:false, enabled:false, onTap:{}),
-- and airport rides had no payment picker at all (createAirportRide
-- hardcoded 'payment':'cash') — wallet payment never actually worked
-- for any ride type.
--
-- The driver's own wallet numbers (driver_applications.wallet_numbers,
-- security-233) now also flow through get_approved_driver_detail, the
-- single function ride_tracking_screen.dart already calls (via
-- RideRepository.fetchDriverProfile) to show the assigned driver's
-- info for every ride type — so this one change covers all of them.
-- Changing a RETURNS TABLE function's output columns isn't allowed via
-- plain CREATE OR REPLACE (Postgres: "cannot change return type of
-- existing function"), hence the explicit DROP first — safe here since
-- this project has exactly one caller of this function and it's
-- updated in the very same commit.
--
-- Safe to re-run (DROP ... IF EXISTS; CREATE OR REPLACE afterwards).
set search_path = public, extensions;

drop function if exists public.get_approved_driver_detail(text);

create function public.get_approved_driver_detail(p_driver_phone text)
returns table(
  full_name text, driver_photo_url text, vehicle_category text, vehicle_model text,
  vehicle_color text, vehicle_year text, vehicle_reg_number text, vehicle_front_url text,
  has_ac boolean, is_clean boolean, wallet_numbers jsonb
)
language sql
security definer
set search_path = public, extensions
as $$
  select full_name, driver_photo_url, vehicle_category, vehicle_model, vehicle_color,
         vehicle_year, vehicle_reg_number, vehicle_front_url, has_ac, is_clean, wallet_numbers
    from public.driver_applications
   where phone = p_driver_phone and status = 'approved'
   order by created_at desc
   limit 1;
$$;

grant execute on function public.get_approved_driver_detail(text) to anon, authenticated;
