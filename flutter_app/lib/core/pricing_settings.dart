import 'supabase_client.dart';

/// Admin-configurable pricing (app_settings) — mirrors what
/// src/data/airports.ts's loadPricingSettings() does on the web, and what
/// guard_ride_fare() (db/security-11-pricing-settings.sql) reads
/// server-side for local/external rides. Airport rides have no
/// server-side fare recompute, so PricingSettings.load() is what actually
/// makes airport pricing admin-configurable for this app.
///
/// All fields are mutable with the same hardcoded defaults the formulas
/// used before this existed — a failed/slow fetch just means the app
/// keeps using those defaults instead of blocking booking.
class PricingSettings {
  PricingSettings._();

  static double localBaseFee = 25;
  static double localMinFare = 40;
  static double localRateSedan = 8;
  static double localRateSuv = 10.4;
  static double localRateVan = 11.2;

  static double airportBaseFee = 300;
  static double airportMinFare = 2500;
  static double airportRateSedan = 12;
  static double airportRateSuv = 15.6;
  static double airportRateVan = 16.8;

  static double externalBaseFee = 50;
  static double externalMinFare = 150;
  static double externalRateSedan = 7;
  static double externalRateSuv = 9.1;
  static double externalRateVan = 9.8;

  // Hourly ("سائق تحت الطلب", db/security-303) — flat per-hour-by-category
  // rate, no distance/zone/fuel terms. Server-recomputed by guard_ride_fare
  // like local/external, so this is only a preview.
  static double hourlyRateSedan = 300;
  static double hourlyRateSuv = 360;
  static double hourlyRateVan = 420;
  static int hourlyMinHours = 2;
  static int hourlyMaxHours = 12;

  // Real fuel-cost component (db/security-179) — (trip_km ÷ the chosen
  // vehicle's km_per_liter) × this price, added on top of the base+distance
  // fare for local/external rides. Default matches the seeded app_settings
  // value.
  static double fuelPricePerLiter = 13.5;

  // Waiting-time penalties (db/security-63) — same defaults the SQL side
  // falls back to if a key is missing.
  static int driverLateGraceMinutes = 5;
  static double driverLateFee = 10;
  static int customerLateGraceMinutes = 5;
  static double customerLateFeePerMinute = 5;
  // On/off switch for the driver's own late-arrival fee (db/security-64)
  // — off by default per explicit request; admin can re-enable from the
  // dashboard. The customer-late-to-board fee is unaffected by this.
  static bool driverLateFeeEnabled = false;

  // "العميل لم يحضر" (db/security-70) — how long a driver must wait past
  // arrived_at before they're allowed to end the ride as a no-show.
  static int noShowGraceMinutes = 10;
  static double noShowFee = 15;

  // Cancellation policy (db/security-247) — free within the grace period
  // after a driver accepts, a flat fee after that. Shown client-side only
  // as an informational warning before confirming; the RPC is what
  // actually decides and charges, measuring from the real accepted_at.
  static int rideCancelGraceMinutes = 2;
  static double rideCancelFee = 15;
  static int driverRideCancelGraceMinutes = 2;
  static double driverRideCancelFee = 15;
  // db/security-248 — free (grace-period) cancellations are capped at this
  // many per rolling window; past the cap every cancellation charges the
  // fee regardless of timing. Same rule for both customer and driver.
  static int cancellationFreeCapCount = 3;
  static int cancellationFreeCapDays = 30;

  // db/security-252 — flat fee per intermediate stop on a multi-stop
  // local/external ride (not counting the final destination), added
  // outside the quality-tier multiplier (same place fuel cost is).
  static double multistopExtraStopFee = 10;

  // Driver motivation counter (db/security-71) — today/week completed
  // trip+order goals shown on driver_profile_screen.dart.
  static int driverDailyGoal = 8;
  static int driverWeeklyGoal = 40;

  // Platform commission rates (%) — surfaced to prospective drivers on
  // driver_merchant_register_screen.dart as a concrete trust signal (a
  // real, low number beats a vague "fast support" claim), instead of only
  // showing up after the fact on the post-ride settlement receipt
  // (driver_home_screen.dart). Defaults match the live app_settings
  // values so the banner still reads correctly before the first fetch.
  static double commissionRide = 5;
  static double commissionDelivery = 5;
  static double commissionExternal = 6;
  static double commissionAirport = 7;

  // Vehicle-quality-tier fare multipliers (db/security-250) — the % extra
  // charged on top of the base fare for clean/ac/modern, mirrored from
  // guard_ride_fare()'s own _pricing_setting_num reads so the client-side
  // fare preview (airport_fare.dart's qualityMultiplier) can never drift
  // from what the server actually charges.
  static double tierPricePctClean = 15;
  static double tierPricePctAc = 25;
  static double tierPricePctModern = 35;

  // Minimum % of a negotiable ride's fair fare (rides.fare, already
  // server-computed) a driver is allowed to bid — enforced server-side in
  // submit_ride_price_offer/accept_ride_price_offer (db/security-133).
  // This is only used client-side to pre-check and show the real floor
  // before hitting the RPC; 100 matches the previous hardcoded behavior.
  static double negotiationMinPricePct = 100;

  static bool _loaded = false;

  /// Fire-and-forget is fine to call repeatedly (e.g. from each screen's
  /// initState) — only the first successful fetch actually applies. Use
  /// refresh() instead on a screen that needs the latest admin-set prices
  /// every time it opens (airport pricing has no server-side recompute, so
  /// this is the only thing that ever picks up an admin change without a
  /// full app restart).
  static Future<void> load() async {
    if (_loaded) return;
    await refresh();
  }

  /// Always fetches, ignoring any previous load — unlike load(), a failed
  /// refresh silently keeps whatever values are already in memory (the
  /// hardcoded defaults, or the last successful fetch).
  static Future<void> refresh() async {
    try {
      final rows = await sb.from('app_settings').select('key,value').inFilter('key', [
        'local_base_fee', 'local_min_fare', 'local_rate_sedan', 'local_rate_suv', 'local_rate_van',
        'airport_base_fee', 'airport_min_fare', 'airport_rate_sedan', 'airport_rate_suv', 'airport_rate_van',
        'external_base_fee', 'external_min_fare', 'external_rate_sedan', 'external_rate_suv', 'external_rate_van',
        'hourly_rate_sedan', 'hourly_rate_suv', 'hourly_rate_van', 'hourly_min_hours', 'hourly_max_hours',
        'fuel_price_per_liter',
        'driver_late_grace_minutes', 'driver_late_fee', 'driver_late_fee_enabled',
        'customer_late_grace_minutes', 'customer_late_fee_per_minute',
        'no_show_grace_minutes', 'no_show_fee',
        'ride_cancel_grace_minutes', 'ride_cancel_fee',
        'driver_ride_cancel_grace_minutes', 'driver_ride_cancel_fee',
        'cancellation_free_cap_count', 'cancellation_free_cap_days',
        'multistop_extra_stop_fee',
        'driver_daily_goal', 'driver_weekly_goal',
        'commission_ride', 'commission_delivery', 'commission_external', 'commission_airport',
        'negotiation_min_price_pct',
        'tier_price_pct_clean', 'tier_price_pct_ac', 'tier_price_pct_modern',
      ]);
      double? num(String key) {
        final row = (rows as List).cast<Map<String, dynamic>>().where((r) => r['key'] == key).toList();
        if (row.isEmpty) return null;
        return double.tryParse('${row.first['value']}');
      }

      bool? boolSetting(String key) {
        final row = (rows as List).cast<Map<String, dynamic>>().where((r) => r['key'] == key).toList();
        if (row.isEmpty) return null;
        return '${row.first['value']}' == 'true';
      }

      localBaseFee    = num('local_base_fee') ?? localBaseFee;
      localMinFare     = num('local_min_fare') ?? localMinFare;
      localRateSedan   = num('local_rate_sedan') ?? localRateSedan;
      localRateSuv     = num('local_rate_suv') ?? localRateSuv;
      localRateVan     = num('local_rate_van') ?? localRateVan;
      airportBaseFee   = num('airport_base_fee') ?? airportBaseFee;
      airportMinFare   = num('airport_min_fare') ?? airportMinFare;
      airportRateSedan = num('airport_rate_sedan') ?? airportRateSedan;
      airportRateSuv   = num('airport_rate_suv') ?? airportRateSuv;
      airportRateVan   = num('airport_rate_van') ?? airportRateVan;
      externalBaseFee   = num('external_base_fee') ?? externalBaseFee;
      externalMinFare   = num('external_min_fare') ?? externalMinFare;
      externalRateSedan = num('external_rate_sedan') ?? externalRateSedan;
      externalRateSuv   = num('external_rate_suv') ?? externalRateSuv;
      externalRateVan   = num('external_rate_van') ?? externalRateVan;
      hourlyRateSedan   = num('hourly_rate_sedan') ?? hourlyRateSedan;
      hourlyRateSuv     = num('hourly_rate_suv') ?? hourlyRateSuv;
      hourlyRateVan     = num('hourly_rate_van') ?? hourlyRateVan;
      hourlyMinHours    = (num('hourly_min_hours') ?? hourlyMinHours.toDouble()).round();
      hourlyMaxHours    = (num('hourly_max_hours') ?? hourlyMaxHours.toDouble()).round();
      fuelPricePerLiter = num('fuel_price_per_liter') ?? fuelPricePerLiter;
      driverLateGraceMinutes   = (num('driver_late_grace_minutes') ?? driverLateGraceMinutes.toDouble()).round();
      driverLateFee            = num('driver_late_fee') ?? driverLateFee;
      driverLateFeeEnabled     = boolSetting('driver_late_fee_enabled') ?? driverLateFeeEnabled;
      customerLateGraceMinutes = (num('customer_late_grace_minutes') ?? customerLateGraceMinutes.toDouble()).round();
      customerLateFeePerMinute = num('customer_late_fee_per_minute') ?? customerLateFeePerMinute;
      noShowGraceMinutes = (num('no_show_grace_minutes') ?? noShowGraceMinutes.toDouble()).round();
      noShowFee = num('no_show_fee') ?? noShowFee;
      rideCancelGraceMinutes = (num('ride_cancel_grace_minutes') ?? rideCancelGraceMinutes.toDouble()).round();
      rideCancelFee = num('ride_cancel_fee') ?? rideCancelFee;
      driverRideCancelGraceMinutes = (num('driver_ride_cancel_grace_minutes') ?? driverRideCancelGraceMinutes.toDouble()).round();
      driverRideCancelFee = num('driver_ride_cancel_fee') ?? driverRideCancelFee;
      multistopExtraStopFee = num('multistop_extra_stop_fee') ?? multistopExtraStopFee;
      cancellationFreeCapCount = (num('cancellation_free_cap_count') ?? cancellationFreeCapCount.toDouble()).round();
      cancellationFreeCapDays = (num('cancellation_free_cap_days') ?? cancellationFreeCapDays.toDouble()).round();
      driverDailyGoal = (num('driver_daily_goal') ?? driverDailyGoal.toDouble()).round();
      driverWeeklyGoal = (num('driver_weekly_goal') ?? driverWeeklyGoal.toDouble()).round();
      commissionRide = num('commission_ride') ?? commissionRide;
      commissionDelivery = num('commission_delivery') ?? commissionDelivery;
      commissionExternal = num('commission_external') ?? commissionExternal;
      commissionAirport = num('commission_airport') ?? commissionAirport;
      negotiationMinPricePct = num('negotiation_min_price_pct') ?? negotiationMinPricePct;
      tierPricePctClean = num('tier_price_pct_clean') ?? tierPricePctClean;
      tierPricePctAc = num('tier_price_pct_ac') ?? tierPricePctAc;
      tierPricePctModern = num('tier_price_pct_modern') ?? tierPricePctModern;
      _loaded = true;
    } catch (_) {
      // Network hiccup — keep the hardcoded defaults.
    }
  }
}
