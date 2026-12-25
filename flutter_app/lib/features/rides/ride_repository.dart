import 'dart:async';
import 'package:flutter/material.dart' show TimeOfDay;
import 'package:uuid/uuid.dart';
import '../../core/api_session.dart';
import '../../core/error_messages.dart';
import '../../core/phone_utils.dart';
import '../../core/supabase_client.dart';
import 'vehicle_catalog.dart';

const _kRideTerminalStatuses = {'completed', 'cancelled'};

/// Emitted by [RideRepository.watchRide]. `stale` means this is a repeat of
/// the last successfully-fetched [rows] because recent polls have been
/// failing (likely a dropped/flaky connection) — the UI should show a
/// reconnecting indicator instead of treating this as a fresh update.
class RideUpdate {
  final List<Map<String, dynamic>> rows;
  final bool stale;
  const RideUpdate(this.rows, {this.stale = false});
}

/// Same `rides` table the web app writes to (rides.astro's sbCreateRide()) —
/// only the core columns needed for a working booking (vehicle-model
/// selection and free-text notes are a web-only extra, skipped here).
class RideRepository {
  /// Live surge multiplier from current_surge_multiplier() (db/security-62)
  /// — always 1.0 unless the admin has dynamic_pricing_enabled on AND
  /// current demand/driver-supply crosses a threshold. A failed/slow fetch
  /// just falls back to 1.0 (no surge shown) rather than blocking booking.
  Future<double> fetchSurgeMultiplier({String rideType = 'local'}) async {
    try {
      final result = await sb.rpc('current_surge_multiplier', params: {'p_ride_type': rideType});
      return (result as num?)?.toDouble() ?? 1.0;
    } catch (_) {
      return 1.0;
    }
  }

  /// db/security-213 — live count of online drivers near the pickup
  /// point, same 5-minute-fresh driver_locations data
  /// current_surge_multiplier() already reads, just surfaced directly
  /// as a transparency cue. Returns null on any failure so the caller
  /// can simply hide the indicator rather than show a wrong count.
  Future<({int count, String level})?> fetchNearbyDriverAvailability(double lat, double lng) async {
    try {
      final result = await sb.rpc('nearby_driver_availability', params: {'p_lat': lat, 'p_lng': lng});
      if (result is! Map) return null;
      final count = (result['count'] as num?)?.toInt() ?? 0;
      final level = result['level'] as String? ?? 'none';
      return (count: count, level: level);
    } catch (_) {
      return null;
    }
  }

  /// Fallback-of-a-fallback ETA (db/security-197/198): only consulted when
  /// the Directions API call already failed. Returns null if Postgres says
  /// there isn't enough recent completed-ride history to trust a real
  /// average yet (or on any network/RPC failure) — the caller keeps using
  /// fare_calculator's flat straightKm x roadFactor / 40 km/h constant in
  /// that case, exactly as before this existed.
  Future<int?> estimateHistoricalEtaMinutes(double distanceKm) async {
    try {
      final result = await sb.rpc('estimate_eta_minutes', params: {'p_distance_km': distanceKm});
      return (result as num?)?.toInt();
    } catch (_) {
      return null;
    }
  }

  /// Late-arrival/late-boarding penalty rows for a ride (db/security-63,
  /// security-64) — 'penalty' wallet_transactions with reference_id set
  /// to the ride id. Distinguishing driver-late vs. customer-late is just
  /// matching `phone` against the ride's driver_phone/customer_phone,
  /// since only the charged party's own phone gets a row for it. Used by
  /// both invoice dialogs to show the real final total, not just the
  /// original fare.
  Future<List<Map<String, dynamic>>> fetchRidePenalties(String rideId) async {
    try {
      // wallet_transactions SELECT is locked down (security-124) — only
      // this ride's penalty rows, via get_ride_penalties.
      final rows = await sb.rpc('get_ride_penalties', params: {'p_ride_id': rideId});
      if (rows is! List) return [];
      return List<Map<String, dynamic>>.from(rows);
    } catch (_) {
      return [];
    }
  }

  /// Real, live count of drivers who are online, free (not on a ride/order)
  /// and updated in the last 10 minutes — db/security-91's narrow RPC (never
  /// a raw driver_locations SELECT, which would leak phone/name/lat/lng).
  /// Powers the rides screen's live-status card; null on any failure so the
  /// caller can just hide the card instead of showing a stale/fake number.
  Future<int?> fetchAvailableDriversCount() async {
    try {
      final result = await sb.rpc('get_available_drivers_count');
      return (result as num?)?.toInt();
    } catch (_) {
      return null;
    }
  }

  /// Only models at least one currently-approved driver has actually
  /// registered (db/security-180) — a customer can never pick/price a car
  /// nobody on the road actually has right now. Empty list (never throws)
  /// on any failure, or genuinely if no approved driver has picked a car
  /// from the catalog yet — the booking screen falls back to the old
  /// no-picker sedan/2022 default in that case, same as a null
  /// vehicle_model always meant before this feature existed.
  Future<List<VehicleModel>> fetchAvailableVehicleModels() async {
    try {
      final rows = await sb.rpc('get_available_vehicle_models');
      if (rows is! List) return [];
      return rows.map((r) {
        final row = Map<String, dynamic>.from(r as Map);
        return VehicleModel(
          id: row['id'] as String,
          name: row['name'] as String,
          category: row['category'] as String,
          kmPerLiter: (row['km_per_liter'] as num).toDouble(),
        );
      }).toList();
    } catch (_) {
      return [];
    }
  }

  Future<Map<String, dynamic>?> createRide({
    required String customerPhone,
    required String customerName,
    required String fromArea,
    required double fromLat,
    required double fromLng,
    required String toArea,
    required double toLat,
    required double toLng,
    required double distanceKm,
    required int fare,
    required int etaMinutes,
    required int passengers,
    required String payment,
    // 'local' | 'external' — rides_screen.dart infers this from road
    // distance (fare_calc.isExternalTrip) since it has no explicit
    // destination-governorate picker, unlike the web's rides-external.astro.
    String rideType = 'local',
    // Intermediate waypoints for a multi-stop ride (excludes the origin and
    // the final destination, which stay in from_*/to_* as usual) — e.g. a
    // customer running an errand between two legs. distanceKm/fare must
    // already be the SUM across every leg (origin→stop1→...→destination);
    // guard_ride_fare() doesn't need to know about stops itself, it just
    // re-derives fare from the total distance_km + final to_area exactly
    // like a normal single-leg ride (see db/security-29-late-arrival-and-multistop.sql).
    List<Map<String, dynamic>>? stops,
    // When true, `fare` above is only a reference estimate — guard_ride_fare()
    // still overwrites it once at INSERT (it has no per-row opt-out), but the
    // real price is whatever driver offer the customer accepts afterwards via
    // acceptPriceOffer() (fare gets overwritten again at that point; the
    // trigger only fires on INSERT, never UPDATE, so it won't clobber that
    // second write — see db/security-35-ride-price-negotiation.sql).
    bool isNegotiable = false,
    // 'regular' | 'ac' — same column/multiplier airport rides already use
    // (airport_quality_tier, see airport/airport_fare.dart's
    // qualityMultiplier) reused here for local/external rides so a driver
    // without AC can't be matched to a customer who specifically asked for
    // one — see db/security-55-local-ride-ac-tier.sql. Null/omitted means
    // no preference (back-compat with rides booked before this existed).
    String? qualityTier,
    // Booking for later instead of now (db/security-76) — the ride is
    // inserted with status 'scheduled' instead of 'pending', which the
    // existing dispatch/push triggers both explicitly skip (they only
    // fire on status = 'pending'), so no driver sees or is notified about
    // it yet. A pg_cron job flips it to 'pending' (and fires the same
    // dispatch/push calls those triggers would have) once scheduledAt
    // gets within the admin-configured lead window.
    DateTime? scheduledAt,
    // Stored on the ride row only — not redeemed here. The discount is
    // credited to the wallet by a server-side trigger (db/security-120)
    // only once the ride actually reaches status='completed', so booking
    // then cancelling can't farm free cashback (see security-120's doc
    // comment for why this moved off the client).
    String? couponCode,
    // Which car the customer picked (db/security-179) — drives the real
    // category + fuel-cost pricing server-side (guard_ride_fare()) and the
    // driver-category matching at accept time (accept_dispatch_offer()).
    // Null means the old no-picker behavior (prices as sedan/2022, no
    // matching enforced) — kept for any caller that hasn't adopted the
    // picker yet.
    String? vehicleModel,
    int? vehicleYear,
    // Courier (ride_type='courier') only — who/where the parcel goes to at
    // the drop-off point, stored directly on the rides row (db/security-
    // 300-courier-ride-type.sql) so the driver can call ahead/on arrival.
    String? recipientName,
    String? recipientPhone,
    String? packageDesc,
    // Hourly (ride_type='hourly') only — how many hours were booked, the
    // sole input to the flat per-hour fare (db/security-303-hourly-ride-
    // type.sql). create_ride_idempotent rejects anything outside the
    // admin-configured hourly_min_hours/hourly_max_hours range.
    int? hoursBooked,
  }) async {
    // Safe to retry on a connectivity error (db/security-254): the RPC is
    // idempotent on clientRequestId, generated once here before the retry
    // wrapper so a retry resends the same id and returns the original row
    // instead of ever inserting a second, real duplicate ride.
    final clientRequestId = const Uuid().v4();
    final row = await withConnectivityRetry(() => sb.rpc('create_ride_idempotent', params: {
          'p_client_request_id': clientRequestId,
          'p_customer_phone': customerPhone,
          'p_customer_name': customerName,
          'p_from_area': fromArea,
          'p_from_lat': fromLat,
          'p_from_lng': fromLng,
          'p_to_area': toArea,
          'p_to_lat': toLat,
          'p_to_lng': toLng,
          'p_distance_km': distanceKm,
          'p_fare': fare,
          'p_eta_minutes': etaMinutes,
          'p_passengers': passengers,
          'p_payment': payment,
          'p_ride_type': rideType,
          'p_is_negotiable': isNegotiable,
          if (stops != null && stops.isNotEmpty) 'p_stops': stops,
          if (qualityTier != null && qualityTier != 'regular') 'p_quality_tier': qualityTier,
          if (couponCode != null) 'p_coupon_code': couponCode,
          if (scheduledAt != null) 'p_scheduled_at': scheduledAt.toUtc().toIso8601String(),
          if (vehicleModel != null) 'p_vehicle_model': vehicleModel,
          if (vehicleYear != null) 'p_vehicle_year': vehicleYear,
          if (recipientName != null) 'p_recipient_name': recipientName,
          if (recipientPhone != null) 'p_recipient_phone': recipientPhone,
          if (packageDesc != null) 'p_package_desc': packageDesc,
          if (hoursBooked != null) 'p_hours_booked': hoursBooked,
        }));
    return (row as Map).cast<String, dynamic>();
  }

  /// Upcoming scheduled rides this customer hasn't cancelled yet — shown on
  /// a dedicated "رحلاتي المجدولة" list so they can review/cancel before
  /// a driver ever sees the request (see createRide's scheduledAt doc).
  Future<List<Map<String, dynamic>>> fetchScheduledRides(String phone) async {
    // db/security-244 — rides lost its open SELECT grant; get_my_rides
    // returns this phone's own rows, filtered/sorted client-side.
    final local = normalizeEgyptianPhone(phone);
    final intl = toIntlEgyptianPhone(phone);
    // 15s timeout — see error_messages.dart's withConnectivityRetry doc
    // comment for why: ScheduledRidesScreen's FutureBuilder never leaves
    // its spinner state otherwise if this hangs instead of erroring.
    final rows = await sb.rpc('get_my_rides', params: {'p_phone': phone}).timeout(const Duration(seconds: 15));
    final list = (rows as List)
        .cast<Map<String, dynamic>>()
        .where((r) => (r['customer_phone'] == local || r['customer_phone'] == intl) && r['status'] == 'scheduled')
        .toList()
      ..sort((a, b) => (a['scheduled_at'] as String? ?? '').compareTo(b['scheduled_at'] as String? ?? ''));
    return list;
  }

  Future<bool> cancelScheduledRide(String rideId, String phone) async {
    final result = await sb.rpc('cancel_scheduled_ride', params: {'p_ride_id': rideId, 'p_customer_phone': phone});
    return result == true;
  }

  /// "رحلة متكررة ثابتة" (db/security-108) — a standing template (same
  /// route + fixed days of the week + time) instead of booking each trip
  /// manually. A daily pg_cron job (generate_recurring_rides) turns it into
  /// an ordinary 'scheduled' ride on each matching day, which then flows
  /// through the exact same activation/dispatch pipeline createRide's
  /// scheduledAt already uses — no separate dispatch logic needed here.
  Future<String?> createRecurringRideSchedule({
    required String customerPhone,
    required String customerName,
    required String fromArea,
    required double fromLat,
    required double fromLng,
    required String toArea,
    required double toLat,
    required double toLng,
    required double distanceKm,
    required int fare,
    required int etaMinutes,
    required int passengers,
    required String payment,
    // 0=Sunday..6=Saturday, matching Postgres extract(dow) (and Dart's
    // DateTime.weekday % 7, since DateTime uses 1=Monday..7=Sunday).
    required List<int> daysOfWeek,
    required TimeOfDay timeOfDay,
    String rideType = 'local',
    bool isNegotiable = false,
    String? qualityTier,
  }) async {
    final hh = timeOfDay.hour.toString().padLeft(2, '0');
    final mm = timeOfDay.minute.toString().padLeft(2, '0');
    final id = await sb.rpc('create_recurring_ride_schedule', params: {
      'p_customer_phone': customerPhone,
      'p_customer_name': customerName,
      'p_from_area': fromArea,
      'p_from_lat': fromLat,
      'p_from_lng': fromLng,
      'p_to_area': toArea,
      'p_to_lat': toLat,
      'p_to_lng': toLng,
      'p_distance_km': distanceKm,
      'p_fare': fare,
      'p_eta_minutes': etaMinutes,
      'p_passengers': passengers,
      'p_payment': payment,
      'p_days_of_week': daysOfWeek,
      'p_time_of_day': '$hh:$mm:00',
      'p_ride_type': rideType,
      'p_is_negotiable': isNegotiable,
      if (qualityTier != null && qualityTier != 'regular') 'p_quality_tier': qualityTier,
    });
    return id as String?;
  }

  Future<List<Map<String, dynamic>>> fetchMyRecurringSchedules(String phone) async {
    // 15s timeout — see error_messages.dart's withConnectivityRetry doc
    // comment for why: RecurringRideSchedulesScreen's FutureBuilder never
    // leaves its spinner state otherwise if this hangs instead of erroring.
    final rows = await sb.rpc('list_my_recurring_schedules', params: {'p_customer_phone': phone}).timeout(const Duration(seconds: 15));
    if (rows is! List) return [];
    return List<Map<String, dynamic>>.from(rows);
  }

  Future<bool> cancelRecurringRideSchedule(String scheduleId, String phone) async {
    final result = await sb.rpc('cancel_recurring_ride_schedule', params: {'p_schedule_id': scheduleId, 'p_customer_phone': phone});
    return result == true;
  }

  /// Live list of price offers submitted by drivers on a negotiable ride —
  /// the customer's tracking screen renders this while the ride is still
  /// unclaimed (status='pending', driver_phone null).
  Stream<List<Map<String, dynamic>>> watchRideOffers(String rideId) {
    return sb.from('ride_price_offers').stream(primaryKey: ['id']).eq('ride_id', rideId);
  }

  /// Customer picks one driver's price offer — locks the ride to that
  /// driver at that price (accept_ride_price_offer, db/security-35).
  /// Returns null on success, or a message to show (a recognized reason
  /// mapped to Arabic, otherwise the raw error so a real failure is
  /// diagnosable instead of a blanket "try another offer").
  Future<String?> acceptPriceOffer(String rideId, String offerId, String customerPhone) async {
    try {
      final data = await ApiSession.postRaw('/api/rides/accept-price-offer', {
        'ride_id': rideId,
        'offer_id': offerId,
      });
      if (data != null) return null;
      await sb.rpc('accept_ride_price_offer', params: {
        'p_ride_id': rideId,
        'p_offer_id': offerId,
        'p_customer_phone': customerPhone,
      });
      return null;
    } catch (e) {
      final msg = e.toString();
      if (msg.contains('ride_already_taken')) return 'الرحلة اتقفلت بالفعل على سائق تاني.';
      if (msg.contains('offer_no_longer_available')) return 'العرض ده مش متاح دلوقتي، جرّب عرض تاني.';
      if (msg.contains('not_your_ride')) return 'حصل خطأ في التحقق من الرحلة.';
      return 'تعذّر قبول العرض: $msg';
    }
  }

  /// Customer dismisses a specific driver's offer without accepting it —
  /// it just disappears from their own list (reject_ride_price_offer,
  /// db/security-35). Purely a customer-side filter, doesn't stop the
  /// driver from being picked via a different offer round.
  Future<bool> rejectPriceOffer(String rideId, String offerId, String customerPhone) async {
    try {
      final data = await ApiSession.postRaw('/api/rides/reject-price-offer', {
        'ride_id': rideId,
        'offer_id': offerId,
      });
      if (data != null) return true;
      await sb.rpc('reject_ride_price_offer', params: {
        'p_ride_id': rideId,
        'p_offer_id': offerId,
        'p_customer_phone': customerPhone,
      });
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Status tracking (status, driver_phone, driver_name). db/security-244
  /// — rides lost its open SELECT grant, so a raw .stream() subscription
  /// no longer works; short-interval polling via get_ride_by_id instead,
  /// same pattern as MerchantRepository.watchOrders.
  ///
  /// Every poll failure (dropped/flaky connection) used to be swallowed
  /// silently, so ride_tracking_screen.dart kept showing the last known
  /// status with zero indication a customer could be looking at stale
  /// data for minutes. After 2 consecutive failures (~8s+ with no fresh
  /// read) this re-emits the same last-known rows tagged `stale: true`
  /// instead, so the screen can show a "reconnecting" indicator; the next
  /// successful poll clears it the same way any other update does.
  Stream<RideUpdate> watchRide(String rideId) {
    late StreamController<RideUpdate> controller;
    Timer? timer;
    List<Map<String, dynamic>> lastRows = const [];
    var consecutiveFailures = 0;

    Future<void> poll() async {
      try {
        final rows = await sb.rpc('get_ride_by_id', params: {'p_ride_id': rideId});
        lastRows = List<Map<String, dynamic>>.from(rows as List);
        consecutiveFailures = 0;
        if (!controller.isClosed) controller.add(RideUpdate(lastRows));
      } catch (_) {
        consecutiveFailures++;
        if (consecutiveFailures >= 2 && !controller.isClosed) {
          controller.add(RideUpdate(lastRows, stale: true));
        }
      }
    }

    controller = StreamController<RideUpdate>(
      onListen: () {
        poll();
        timer = Timer.periodic(const Duration(seconds: 4), (_) => poll());
      },
      onCancel: () => timer?.cancel(),
    );
    return controller.stream;
  }

  /// Same table track.astro's live map polls/subscribes to — the driver
  /// app pings this every ~8s while online/on a job (see
  /// DriverRepository.pingLocation) so this stream reflects real movement.
  Stream<List<Map<String, dynamic>>> watchDriverLocation(String driverPhone) {
    return sb.from('driver_locations').stream(primaryKey: ['driver_phone']).eq('driver_phone', driverPhone);
  }

  /// Customer cancels their own ride — allowed while it's still pending or
  /// while a driver has accepted/arrived but hasn't started the trip yet
  /// (customer_cancel_ride, db/security-40). Drivers now have their own
  /// cancel path too (DriverRepository.cancelRide, db/security-247) — it
  /// re-dispatches rather than cancelling, so it doesn't touch this method.
  ///
  /// db/security-247 added a cancellation-fee policy: free within a grace
  /// period after the driver accepts, a flat fee after that (charged to
  /// the customer, credited to the driver — server-side only, the RPC
  /// decides, the client only reports what happened). Returns
  /// (error: null, feeCharged, feeAmount) on success, or (error: message)
  /// on failure.
  Future<({String? error, bool feeCharged, double feeAmount})> cancelRide(
    String rideId,
    String customerPhone, {
    String? reason,
  }) async {
    try {
      var result = await ApiSession.postRaw('/api/rides/customer-cancel', {
        'ride_id': rideId,
        if (reason != null) 'reason': reason,
      });
      result ??= await sb.rpc('customer_cancel_ride', params: {
        'p_ride_id': rideId,
        'p_customer_phone': customerPhone,
        'p_reason': reason,
      });
      if (result is Map) {
        return (
          error: null,
          feeCharged: result['fee_charged'] == true,
          feeAmount: ((result['fee_amount'] as num?) ?? 0).toDouble(),
        );
      }
      return (error: null, feeCharged: false, feeAmount: 0.0);
    } catch (e) {
      final msg = e.toString();
      if (msg.contains('cannot_cancel_now')) {
        return (error: 'الرحلة بدأت بالفعل، مش ممكن تلغيها دلوقتي.', feeCharged: false, feeAmount: 0.0);
      }
      if (msg.contains('not_your_ride')) {
        return (error: 'حصل خطأ في التحقق من الرحلة.', feeCharged: false, feeAmount: 0.0);
      }
      return (error: 'تعذّر إلغاء الرحلة: $msg', feeCharged: false, feeAmount: 0.0);
    }
  }

  /// Token-verified shortcut for findActiveRide — /api/history/rides
  /// already returns this phone's own rows (customer OR driver side, up to
  /// 100, newest first), so the active one — if any — is just the first
  /// row still matching [phoneColumn] that isn't in a terminal status.
  /// Returns null (never throws) on no session token OR genuinely no
  /// active ride, either way safe for the caller to fall back to the
  /// equivalent direct-select query, which would find the same answer.
  Future<Map<String, dynamic>?> _findActiveRideViaToken(String phoneColumn, String phone) async {
    final json = await ApiSession.getJson('/api/history/rides');
    if (json == null) return null;
    final rows = (json['rides'] as List?) ?? const [];
    final local = normalizeEgyptianPhone(phone);
    final intl = toIntlEgyptianPhone(phone);
    for (final row in rows) {
      final r = row as Map<String, dynamic>;
      if ((r[phoneColumn] == local || r[phoneColumn] == intl) &&
          !_kRideTerminalStatuses.contains(r['status'])) {
        return r;
      }
    }
    return null;
  }

  /// Finds a ride this phone is still "in" (not completed/cancelled) so
  /// app startup can resume into it instead of the home screen — fixes the
  /// ride "disappearing" after Android kills the app in the background
  /// (e.g. the user switches to another app mid-ride) and Flutter
  /// cold-starts back at its default route on return, losing whatever
  /// screen was showing before. Returns the full row (not just the id) —
  /// the driver-side resume path needs every column to repopulate
  /// ActiveJobStore, not just enough to open RideTrackingScreen.
  Future<Map<String, dynamic>?> findActiveRide(String phone, {required bool asDriver}) async {
    final column = asDriver ? 'driver_phone' : 'customer_phone';
    final viaToken = await _findActiveRideViaToken(column, phone);
    if (viaToken != null) return viaToken;

    // db/security-244 — rides lost its open SELECT grant; get_my_rides
    // returns this phone's own rows (full row, already newest-first).
    final local = normalizeEgyptianPhone(phone);
    final intl = toIntlEgyptianPhone(phone);
    final rows = await sb.rpc('get_my_rides', params: {'p_phone': phone});
    if (rows is! List) return null;
    for (final row in rows) {
      final r = row as Map<String, dynamic>;
      if ((r[column] == local || r[column] == intl) && !const {'completed', 'cancelled'}.contains(r['status'])) {
        return r;
      }
    }
    return null;
  }

  /// `rides` only carries driver_name/driver_phone once a driver accepts —
  /// vehicle/photo details live on the driver's approved application row
  /// (driver_applications, keyed by phone). Same lookup rides.astro's
  /// loadDriverBadges() does on the web.
  Future<Map<String, dynamic>?> fetchDriverProfile(String driverPhone) async {
    // 15s timeout — see error_messages.dart's withConnectivityRetry doc
    // comment for why: ride_tracking_screen.dart's driver-card FutureBuilder
    // never leaves its spinner state otherwise if this hangs instead of
    // erroring.
    final rows = await sb.rpc('get_approved_driver_detail', params: {'p_driver_phone': driverPhone}).timeout(const Duration(seconds: 15));
    if (rows is! List || rows.isEmpty) return null;
    final profile = Map<String, dynamic>.from(rows.first as Map);
    // Prefer the driver's own up-to-date photo (accounts.avatar_url, the
    // same one shown on their "حسابي" screen and editable there anytime)
    // over the frozen registration selfie, so the customer always sees the
    // same photo the driver currently has on their profile — db/security-66
    // seeds avatar_url from driver_photo_url at approval time, but a driver
    // can replace it afterward from their own app. `accounts` has no direct
    // SELECT grant for anon/authenticated (RLS allows it but the column
    // grants don't — see AccountRepository.lookupAccount's comment), so
    // this goes through the same lookup_account RPC instead of `.select()`.
    final avatarUrl = await fetchAccountAvatar(driverPhone);
    if (avatarUrl != null && avatarUrl.isNotEmpty) {
      profile['driver_photo_url'] = avatarUrl;
    }
    return profile;
  }

  /// Any account's current profile photo by phone (driver or customer) —
  /// via lookup_account (security definer), since `accounts` itself has no
  /// direct SELECT grant for anon/authenticated.
  Future<String?> fetchAccountAvatar(String phone) async {
    // 15s timeout — see error_messages.dart's withConnectivityRetry doc
    // comment for why, same as fetchDriverProfile() above (which calls
    // into this).
    final rows = await sb.rpc('lookup_account', params: {'p_phone': phone}).timeout(const Duration(seconds: 15));
    if (rows is List && rows.isNotEmpty) return rows.first['avatar_url'] as String?;
    return null;
  }
}
