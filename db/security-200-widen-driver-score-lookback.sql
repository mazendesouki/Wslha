-- Widens driver_score_lookback_days from 90 to 180 — checked live: all 5
-- existing driver_rating rows are 89-92 days old, so the 90-day window
-- was excluding real data for no good reason (same mistake as the ETA
-- fallback's original 60-day window, security-197/198). 180 days
-- comfortably covers current data with room to spare.
update public.app_settings set value = '180' where key = 'driver_score_lookback_days';
