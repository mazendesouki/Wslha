-- وصّلها — Airport booking: make flight details (airline, flight
-- number, terminal/hall, country of origin) real, reliable columns
-- instead of only free text buried inside `notes`.
--
-- Real finding: these 4 fields were always entered by the customer
-- (airport_screen.dart already had _airlineCtrl/_flightNoCtrl/
-- _terminalCtrl/_flightCountryCtrl) but only ever embedded as lines
-- inside the ride's `notes` string, e.g. "✈️ شركة الطيران: مصر للطيران
-- — 🎫 رقم الرحلة: MS 712 — 🏁 الصالة: مبني 2 — 🌍 الدولة: السعودية".
-- Confirmed against real historical rides: that data genuinely is in
-- there — but reported (and confirmed) as not reliably/clearly showing
-- up for the driver, who was only ever shown a generic, unlabeled dump
-- of every notes line mixed together (vehicle choice, companions,
-- bags, pickup address detail, all undifferentiated from the flight
-- info), not a dedicated, guaranteed flight-details block.
--
-- flight_number/airline_name already exist (security-215, added for
-- the ticket-photo-attachment feature's optional fields) — this adds
-- the other two the customer was always typing but never persisting:
-- terminal, flight_country.
--
-- Safe to re-run.
set search_path = public, extensions;

alter table public.rides add column if not exists terminal text;
alter table public.rides add column if not exists flight_country text;
