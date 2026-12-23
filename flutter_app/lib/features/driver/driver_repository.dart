import 'package:geolocator/geolocator.dart';
import '../../core/api_session.dart';
import '../../core/error_messages.dart';
import '../../core/supabase_client.dart';

class RideSettlement {
  final double fare;
  final double commission;
  final double driverEarn;
  final double rate;
  RideSettlement({required this.fare, required this.commission, required this.driverEarn, required this.rate});
}

class PendingOffer {
  final String offerId;
  final String targetType; // 'ride' | 'order'
  final Map<String, dynamic> data;
  final DateTime? expiresAt;
  PendingOffer(this.offerId, this.targetType, this.data, {this.expiresAt});
}

/// The driver's own current standing on driver_applications — status is
/// 'pending'/'approved'/'rejected'; suspension is deliberately orthogonal
/// to it (db/security-283: a suspended driver's status stays 'approved',
/// so it doesn't change any of the dozens of existing status='approved'
/// checks elsewhere) and is tracked separately via suspendedAt/
/// suspensionReason instead.
class DriverVehicleStatus {
  final String? status;
  final String? suspendedAt;
  final String? suspensionReason;
  final String? rejectionReason;
  bool get isSuspended => suspendedAt != null;
  DriverVehicleStatus({this.status, this.suspendedAt, this.suspensionReason, this.rejectionReason});
}

/// Same driver_locations table + dispatch RPCs driver-dashboard.astro uses
/// (get_my_pending_offer / accept_dispatch_offer / reject_dispatch_offer).
class DriverRepository {
  /// One-shot position fetch (not continuous background tracking — that's
  /// a larger addition than this "basic" pass covers, see README).
  Future<Position?> _currentPosition() async {
    final permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      final requested = await Geolocator.requestPermission();
      if (requested == LocationPermission.denied || requested == LocationPermission.deniedForever) {
        return null;
      }
    }
    if (permission == LocationPermission.deniedForever) return null;
    // A last-known fix (instant, from the OS's cache) is good enough to go
    // online with — _startLocationPings() (called right after a successful
    // goOnline()) starts refreshing the real position within seconds
    // anyway, so there's no accuracy cost to preferring the cached value
    // here over waiting on a fresh GPS fix.
    try {
      final cached = await Geolocator.getLastKnownPosition();
      if (cached != null) return cached;
    } catch (_) {
      // fall through to a fresh fix below
    }
    try {
      // Same fix as address_field.dart's "استخدم موقعي" — getCurrentPosition()
      // has no timeout of its own and can hang indefinitely on a weak/no GPS
      // fix, which froze the "متصل/غير متصل" switch for seconds (reported
      // live: opening the driver app left the toggle stuck mid-tap). Bounded
      // tighter than the address field's 15s — this only needs an
      // approximate starting point, not a precise pickup address.
      return await Geolocator.getCurrentPosition().timeout(const Duration(seconds: 8));
    } catch (_) {
      return null;
    }
  }

  // IDOR fix Phase 2: tries the token-verified /api/driver/location proxy
  // first (which can't be spoofed to move another driver's dot), falling
  // back to the direct RPC if there's no session token yet.
  Future<bool> goOnline(String phone, String name) async {
    final pos = await _currentPosition();
    if (pos == null) return false;
    final data = await ApiSession.postJson('/api/driver/location', {
      'driver_name': name,
      'lat': pos.latitude,
      'lng': pos.longitude,
      'is_online': true,
    });
    if (data != null) return true;
    await withConnectivityRetry(() => sb.rpc('upsert_driver_location', params: {
          'p_driver_phone': phone,
          'p_driver_name': name,
          'p_lat': pos.latitude,
          'p_lng': pos.longitude,
          'p_is_online': true,
        }));
    return true;
  }

  /// Raw fetch behind fetchVehicleStatus below — kept as its own method
  /// (rather than inlined) so the "get my row" and "project it into
  /// DriverVehicleStatus" concerns stay separate.
  Future<Map<String, dynamic>?> _fetchMyApplicationRow(String phone) async {
    final data = await ApiSession.getJson('/api/profile/driver-application');
    if (data != null) return data['application'] as Map<String, dynamic>?;
    // Same 15s timeout ApiSession's HTTP calls already use — a raw sb.rpc()
    // call has no timeout of its own, so a hung (not failed) connection left
    // driver_home_shell.dart's _loadingStatus spinner stuck forever (its
    // catchError() only ever fires on an actual error, never on a Future
    // that simply never resolves).
    final rows = await sb.rpc('get_my_driver_application', params: {'p_phone': phone}).timeout(const Duration(seconds: 15));
    if (rows is! List || rows.isEmpty) return null;
    return rows.first as Map<String, dynamic>;
  }

  /// The driver's own current driver_applications status plus suspension/
  /// rejection detail. Used to gate the driver home shell before the
  /// driver ever sees the online toggle — accept_dispatch_offer() enforces
  /// the same approval check server-side regardless (see
  /// db/security-15-driver-approval-gate.sql), and dispatch_find_and_offer
  /// enforces the suspension check regardless too (security-285) — this is
  /// just so the driver gets a clear explanation instead of every accept
  /// silently failing, or the online toggle sitting on with no offers ever
  /// arriving and no idea why. Previously only ['status'] was ever read off
  /// this same row (via a now-removed fetchApprovalStatus) and the rest —
  /// suspended_at/suspension_reason/rejection_reason — was fetched and
  /// silently discarded; reported live as "the app shows nothing when a
  /// vehicle is suspended/rejected/blocked".
  Future<DriverVehicleStatus?> fetchVehicleStatus(String phone) async {
    final row = await _fetchMyApplicationRow(phone);
    if (row == null) return null;
    return DriverVehicleStatus(
      status: row['status'] as String?,
      suspendedAt: row['suspended_at'] as String?,
      suspensionReason: row['suspension_reason'] as String?,
      rejectionReason: row['rejection_reason'] as String?,
    );
  }

  // update(), not upsert(): this payload has no lat/lng, and those columns
  // are NOT NULL on driver_locations. A driver going offline always has a
  // row already (goOnline() created it with a real position first) — but
  // if that row is somehow missing (e.g. it was deleted, or this is called
  // in an unexpected state), upsert() would INSERT a new one missing lat,
  // which violated the not-null constraint and threw (reported live:
  // "null value in column lat ... violates not-null constraint" the
  // instant the toggle's try/catch — added right after this — started
  // surfacing the error instead of hanging silently). update() is simply a
  // no-op when there's no matching row, which is the correct behavior:
  // nothing to mark offline.
  Future<void> goOffline(String phone) async {
    final data = await ApiSession.postJson('/api/driver/go-offline', {});
    if (data != null) return;
    await sb.rpc('set_driver_offline', params: {'p_driver_phone': phone});
  }

  /// "Today's working hours" tracking (db/security-256) — purely additive
  /// to the online/offline toggle above, so a failure here must never
  /// block or roll back going online/offline itself; callers fire these
  /// without awaiting the result into the toggle's own error handling.
  Future<void> startOnlineSession(String phone) async {
    try {
      await sb.rpc('driver_start_online_session', params: {'p_driver_phone': phone});
    } catch (_) {}
  }

  Future<void> endOnlineSession(String phone) async {
    try {
      await sb.rpc('driver_end_online_session', params: {'p_driver_phone': phone});
    } catch (_) {}
  }

  /// Minutes online today, clipped to the part of any session that falls
  /// within today — null on failure so the stat card can hide itself
  /// instead of showing a wrong number (same "null means not ready"
  /// contract as fetchPerformanceScore above).
  Future<int?> fetchTodayOnlineMinutes(String phone) async {
    try {
      // 15s timeout -- see error_messages.dart's withConnectivityRetry doc
      // comment for why: this sits in driver_home_screen.dart's _loadStats()
      // Future.wait() alongside other stat fetches, and a hang here (not an
      // error — this try/catch only ever catches a real one) would leave the
      // whole stats row stuck at its initial blank values forever.
      final result = await sb.rpc('get_driver_today_online_minutes', params: {'p_driver_phone': phone}).timeout(const Duration(seconds: 15));
      return (result as num?)?.toInt();
    } catch (_) {
      return null;
    }
  }

  /// db/security-267 — each continuous online session (go-online to
  /// go-offline, newest first) with the trip earnings settled during it,
  /// for the "work hours log" screen. A still-open session (never went
  /// offline) comes back with ended_at null and a duration computed up to
  /// now — same convention get_driver_today_online_minutes already uses.
  /// db/security-269 — [date] (Cairo-local) scopes to just that day's
  /// sessions, with duration/earnings clipped to the day's portion of any
  /// session that spans midnight, so the rows sum to that day's own
  /// get_driver_daily_summaries total instead of double-counting the other
  /// day's share. Omitted, behaves exactly as before (most recent N
  /// sessions overall) for the plain work-sessions log screen.
  Future<List<Map<String, dynamic>>> fetchOnlineSessions(String phone, {int limit = 30, DateTime? date}) async {
    // 15s timeout -- see error_messages.dart's withConnectivityRetry doc
    // comment for why: a hung (not failed) connection here left
    // driver_work_sessions_screen.dart's loading spinner stuck forever,
    // since its catchError() only ever fires on an actual error.
    final rows = await sb.rpc('get_driver_online_sessions', params: {
      'p_driver_phone': phone,
      'p_limit': limit,
      if (date != null) 'p_date': '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}',
    }).timeout(const Duration(seconds: 15));
    if (rows is! List) return [];
    return List<Map<String, dynamic>>.from(rows);
  }

  /// db/security-268 — one row per Cairo-local calendar day (newest first):
  /// online/active/idle minutes, completed rides/orders, accepted/rejected/
  /// expired offers, driver-initiated cancellations, gross/net earnings,
  /// commission, registered vehicle expenses, and a performance evaluation
  /// ('excellent'/'good'/'average'/'poor'/'insufficient_data') computed
  /// server-side against app_settings-configurable thresholds.
  Future<List<Map<String, dynamic>>> fetchDailySummaries(String phone, {int days = 14}) async {
    // 15s timeout -- see error_messages.dart's withConnectivityRetry doc
    // comment for why: a hung connection here left driver_performance_
    // screen.dart's loading spinner (_days == null) stuck forever.
    final rows = await sb.rpc('get_driver_daily_summaries', params: {'p_driver_phone': phone, 'p_days': days}).timeout(const Duration(seconds: 15));
    if (rows is! List) return [];
    return List<Map<String, dynamic>>.from(rows);
  }

  /// Driver Intelligence module 1 (db/security-199/201): a 0-100 score
  /// from this driver's own customer ratings over the last ~6 months.
  /// Returns null — not a fabricated 0 — when Postgres says there aren't
  /// enough ratings yet to trust a real number (see the function's own
  /// doc comment); same "null means not ready, not zero" contract as
  /// RideRepository.estimateHistoricalEtaMinutes(). Also returns null on
  /// any network/RPC failure, so a slow/offline fetch just hides the card
  /// instead of showing a wrong number.
  Future<int?> fetchPerformanceScore(String phone) async {
    try {
      // 15s timeout -- see error_messages.dart's withConnectivityRetry doc
      // comment for why: this sits in driver_profile_screen.dart's _load()
      // Future.wait(), and a hang (not an error — this try/catch only ever
      // catches a real one) would leave that screen's loading spinner stuck.
      final result = await sb.rpc('driver_performance_score', params: {'p_driver_phone': phone}).timeout(const Duration(seconds: 15));
      if (result is! Map) return null;
      final score = result['score'];
      return score is num ? score.round() : null;
    } catch (_) {
      return null;
    }
  }

  /// Every currently-pending offer for this driver (not just the latest) —
  /// lets the app show a real list instead of one offer at a time when
  /// several land close together (see security-22).
  Future<List<PendingOffer>> getPendingOffers(String phone) async {
    final result = await sb.rpc('get_my_pending_offers', params: {'p_driver_phone': phone});
    if (result is! List) return [];
    return result.map((row) => _offerFromRow(row as Map<String, dynamic>)).toList();
  }

  /// Realtime nudge for the offer poll — fires on any insert/update to this
  /// driver's dispatch_offers rows (new offer created, or one expiring/being
  /// taken by someone else) so the UI can re-fetch immediately instead of
  /// waiting for the next poll tick. Not a replacement for the poll: this is
  /// a fast path on top of it, since a dropped realtime connection must not
  /// silently stop offers from ever being shown (see security-187).
  Stream<List<Map<String, dynamic>>> watchMyOffers(String phone) {
    return sb.from('dispatch_offers').stream(primaryKey: ['id']).eq('driver_phone', phone);
  }

  PendingOffer _offerFromRow(Map<String, dynamic> row) => PendingOffer(
        row['offer_id'].toString(),
        row['target_type'] as String,
        Map<String, dynamic>.from(row['data'] as Map),
        expiresAt: DateTime.tryParse(row['expires_at'] as String? ?? ''),
      );

  /// Periodic GPS ping while online/on a job — lets the customer's live
  /// tracking map (see ride_repository.watchDriverLocation) show real
  /// movement instead of a single point frozen at accept time.
  Future<void> pingLocation(String phone) async {
    final pos = await _currentPosition();
    if (pos == null) return;
    // is_online deliberately omitted — both the proxy and the RPC itself
    // preserve the existing online flag when it's not sent, see
    // src/pages/api/driver/location.ts's header comment.
    final data = await ApiSession.postJson('/api/driver/location', {
      'lat': pos.latitude,
      'lng': pos.longitude,
      'heading': pos.heading,
    });
    if (data != null) return;
    await withConnectivityRetry(() => sb.rpc('upsert_driver_location', params: {
          'p_driver_phone': phone,
          'p_lat': pos.latitude,
          'p_lng': pos.longitude,
          'p_heading': pos.heading,
        }));
  }

  /// Returns 'ok', or a failure reason string ('vehicle_category_mismatch',
  /// 'expired_or_taken', 'already_taken') so the caller can show a specific
  /// message instead of a generic error.
  Future<String> acceptOffer(String offerId, String phone, String name) async {
    var result = await ApiSession.postRaw('/api/dispatch/accept-offer', {
      'offer_id': offerId,
      'driver_name': name,
    });
    result ??= await sb.rpc('accept_dispatch_offer', params: {
      'p_offer_id': offerId,
      'p_driver_phone': phone,
      'p_driver_name': name,
    });
    if (result is Map) {
      if (result['ok'] == true) return 'ok';
      return (result['reason'] as String?) ?? 'error';
    }
    return result == true ? 'ok' : 'error';
  }

  Future<void> rejectOffer(String offerId, String phone) async {
    await sb.rpc('reject_dispatch_offer', params: {'p_offer_id': offerId, 'p_driver_phone': phone});
  }

  /// Legacy broadcast-fallback path (mirrors driver-dashboard.astro's
  /// pollRides()/acceptRide()) — the targeted dispatch engine
  /// (server/index.js, a separate always-on Node service, NOT part of
  /// this Flutter app or Supabase) is what normally creates a
  /// dispatch_offers row for a ride the instant it's created, or
  /// re-sweeps every 15s for anything still unmatched. If that service
  /// is down/asleep, or a driver was offline for the entire window it
  /// was matching against, a ride can sit pending with literally no
  /// offer ever created for this driver — reported live: a driver who
  /// went online never saw a ride that arrived while they were offline.
  /// This lets the app fall back to claiming an aged, still-unmatched
  /// ride/order directly, same as the web dashboard already does.
  Future<Map<String, dynamic>?> fetchOldestPendingRide() async {
    final rows = await sb
        .from('rides')
        .select()
        .eq('status', 'pending')
        .isFilter('driver_phone', null)
        .order('created_at', ascending: true)
        .limit(1);
    return rows.isEmpty ? null : Map<String, dynamic>.from(rows.first);
  }

  Future<Map<String, dynamic>?> fetchOldestPendingOrder() async {
    final rows = await sb
        .from('orders')
        .select()
        .eq('status', 'preparing')
        .isFilter('driver_phone', null)
        .order('accepted_at', ascending: true)
        .limit(1);
    return rows.isEmpty ? null : Map<String, dynamic>.from(rows.first);
  }

  /// Returns ('ok', the updated row) | ('already_taken' | 'driver_not_approved'
  /// | 'delivery_only_vehicle' | 'error', null).
  Future<(String, Map<String, dynamic>?)> acceptRideBroadcast(String rideId, String phone, String name) async {
    try {
      var rows = await ApiSession.postRaw('/api/rides/driver-accept', {
        'ride_id': rideId,
        'driver_name': name,
      });
      rows ??= await sb.rpc('driver_accept_ride', params: {
        'p_ride_id': rideId,
        'p_driver_phone': phone,
        'p_driver_name': name,
      });
      if (rows is List && rows.isNotEmpty) return ('ok', Map<String, dynamic>.from(rows.first as Map));
      return ('already_taken', null); // no row returned = someone else got it first
    } catch (e) {
      final msg = e.toString();
      if (msg.contains('driver_not_approved')) return ('driver_not_approved', null);
      if (msg.contains('delivery_only_vehicle')) return ('delivery_only_vehicle', null);
      return ('error', null);
    }
  }

  /// Same shape as acceptRideBroadcast(), for delivery orders.
  Future<(String, Map<String, dynamic>?)> claimOrderBroadcast(String orderId, String phone, String name) async {
    try {
      var rows = await ApiSession.postRaw('/api/orders/driver-claim', {
        'order_id': orderId,
        'driver_name': name,
      });
      rows ??= await sb.rpc('driver_claim_delivery_order', params: {
        'p_order_id': orderId,
        'p_driver_phone': phone,
        'p_driver_name': name,
      });
      if (rows is List && rows.isNotEmpty) return ('ok', Map<String, dynamic>.from(rows.first as Map));
      return ('already_taken', null);
    } catch (e) {
      final msg = e.toString();
      if (msg.contains('driver_not_approved')) return ('driver_not_approved', null);
      if (msg.contains('vehicle_category_mismatch')) return ('vehicle_category_mismatch', null);
      return ('error', null);
    }
  }

  /// Negotiable rides still open for bidding (no driver assigned yet) —
  /// `rides` is anon-readable directly (security07rlslockdown.sql), so this
  /// is a plain filtered query, not a dedicated RPC; only submitting/
  /// accepting a price offer needs the security-definer RPCs below (see
  /// db/security-35-ride-price-negotiation.sql).
  Stream<List<Map<String, dynamic>>> watchOpenNegotiableRides() {
    return sb
        .from('rides')
        .stream(primaryKey: ['id'])
        .eq('is_negotiable', true)
        .order('created_at', ascending: false);
  }

  /// Every offer on a given negotiable ride — the caller filters down to
  /// this driver's own row client-side (see negotiation_screen.dart).
  /// supabase_flutter's `.stream()` only supports a single server-side
  /// `.eq()` filter, so a second column (driver_phone) can't be chained on
  /// here the way a normal query would.
  Stream<List<Map<String, dynamic>>> watchOffersOnRide(String rideId) {
    return sb.from('ride_price_offers').stream(primaryKey: ['id']).eq('ride_id', rideId);
  }

  /// Submits (or updates) this driver's price offer on a negotiable ride.
  /// Returns null on success, or a short failure reason.
  Future<String?> submitPriceOffer(String rideId, String phone, String name, num price) async {
    try {
      final data = await ApiSession.postRaw('/api/rides/submit-price-offer', {
        'ride_id': rideId,
        'driver_name': name,
        'price': price,
      });
      if (data != null) return null;
      await sb.rpc('submit_ride_price_offer', params: {
        'p_ride_id': rideId,
        'p_driver_phone': phone,
        'p_driver_name': name,
        'p_price': price,
      });
      return null;
    } catch (e) {
      final msg = e.toString();
      if (msg.contains('ride_already_taken')) return 'الرحلة اتقفلت — سائق تاني اتقبل عليها.';
      if (msg.contains('not_negotiable')) return 'الرحلة دي مش تفاوضية.';
      if (msg.contains('price_below_fair_fare')) {
        final floor = RegExp(r'price_below_fair_fare:([\d.]+)').firstMatch(msg)?.group(1);
        return floor != null
            ? 'السعر ده أقل من السعر العادل للرحلة (${num.parse(floor).toStringAsFixed(0)} ج.م) — مينفعش عرض أقل من كده.'
            : 'السعر ده أقل من السعر العادل للرحلة.';
      }
      return 'تعذّر إرسال العرض، حاول مرة أخرى.';
    }
  }

  /// Open airport rides not yet assigned to a driver — same open-table
  /// read as watchOpenNegotiableRides() above, just filtered to
  /// ride_type='airport' instead of is_negotiable. Shown as a persistent
  /// browsable list (no countdown) alongside the timed dispatch_offers
  /// path, per db/security-65-airport-ride-requests.sql.
  Stream<List<Map<String, dynamic>>> watchOpenAirportRides() {
    return sb
        .from('rides')
        .stream(primaryKey: ['id'])
        .eq('ride_type', 'airport')
        .order('created_at', ascending: false);
  }

  /// This driver's own rejected-ride ids, fetched once per screen open —
  /// used to filter watchOpenAirportRides() client-side so a rejected
  /// ride doesn't keep resurfacing in this driver's own list.
  Future<Set<String>> fetchRejectedAirportRideIds(String phone) async {
    // 15s timeout -- see error_messages.dart's withConnectivityRetry doc
    // comment for why: a raw Supabase query has no timeout of its own,
    // same as a raw sb.rpc() call, and airport_ride_requests_screen.dart's
    // `_rejectedIds == null` spinner has no other guard against a hang.
    final rows = await sb.from('airport_ride_rejections').select('ride_id').eq('driver_phone', phone).timeout(const Duration(seconds: 15));
    return List<Map<String, dynamic>>.from(rows).map((r) => r['ride_id'].toString()).toSet();
  }

  /// Returns 'ok', or a failure reason string ('vehicle_category_mismatch',
  /// 'quality_tier_mismatch', 'already_taken') — same shape as acceptOffer().
  Future<String> acceptAirportRide(String rideId, String phone, String name) async {
    final result = await sb.rpc('accept_airport_ride', params: {
      'p_ride_id': rideId,
      'p_driver_phone': phone,
      'p_driver_name': name,
    });
    if (result is Map && result['ok'] == true) return 'ok';
    return (result is Map ? result['reason'] as String? : null) ?? 'error';
  }

  Future<void> rejectAirportRide(String rideId, String phone) async {
    await sb.rpc('reject_airport_ride', params: {'p_ride_id': rideId, 'p_driver_phone': phone});
  }

  /// Marks an order picked up — routed through driver_mark_order_picked_up
  /// (security-48), which verifies this order is actually assigned to this
  /// driver server-side. A raw table UPDATE would let anyone mark any
  /// order picked up directly.
  Future<void> markOrderPickedUp(String orderId, String driverPhone) async {
    final data = await ApiSession.postRaw('/api/orders/driver-picked-up', {'order_id': orderId});
    if (data != null) return;
    await sb.rpc('driver_mark_order_picked_up', params: {
      'p_order_id': orderId,
      'p_driver_phone': driverPhone,
    });
  }

  /// Confirms delivery via the same RPC (which also handles the
  /// merchant payout + platform commission + driver points server-side).
  /// Requires the 4-digit code shown on the customer's tracking page —
  /// proves the driver actually handed the order over, not just a
  /// self-reported tap with zero verification (mirrors driver-dashboard.astro).
  /// Returns false (not an exception) for a wrong code, so the driver can
  /// just retry instead of losing their place in the delivery flow.
  Future<bool> confirmOrderDelivery(String orderId, String driverPhone, String otp) async {
    var result = await ApiSession.postRaw('/api/orders/confirm-delivery', {
      'order_id': orderId,
      'otp': otp,
    });
    result ??= await sb.rpc('confirm_order_delivery', params: {
      'p_order_id': orderId,
      'p_otp': otp,
      'p_driver_phone': driverPhone,
    });
    return result == true;
  }

  /// Same status column driver-dashboard.astro's markArrived()/startTrip()
  /// PATCH — the customer-side tracking screen's icon timeline expects
  /// exactly these transitions (pending→accepted→arrived→in_progress→completed).
  /// Routed through mark_ride_arrived() (security-29) instead of a raw PATCH
  /// so lateness is measured server-side (against accepted_at) and the
  /// automatic 20 ج.م late-arrival deduction can't be spoofed by the client.
  /// Returns (lateMinutes, feeApplied) so the caller can tell the driver.
  Future<(int, bool)> markRideArrived(String rideId, String driverPhone) async {
    var result = await ApiSession.postRaw('/api/rides/mark-arrived', {'ride_id': rideId});
    result ??= await sb.rpc('mark_ride_arrived', params: {
      'p_ride_id': rideId,
      'p_driver_phone': driverPhone,
    });
    if (result is Map) {
      return (((result['late_minutes'] as num?) ?? 0).toInt(), result['fee_applied'] == true);
    }
    return (0, false);
  }

  /// Driver cancels an already-accepted ride (db/security-247,
  /// driver_cancel_ride) — the first time a driver has had any way to back
  /// out of an accepted ride at all. Re-dispatches the ride back to
  /// pending/unassigned server-side instead of cancelling it outright, so
  /// the customer doesn't have to rebook from scratch. A fee applies only
  /// past a grace period measured from accepted_at (server-side, tunable
  /// via app_settings — see the migration). Returns (feeCharged,
  /// feeAmount); throws on ownership/stage errors ('not_your_ride',
  /// 'cannot_cancel_now').
  Future<(bool, double)> cancelRide(String rideId, String driverPhone, {String? reason}) async {
    var result = await ApiSession.postRaw('/api/rides/driver-cancel', {
      'ride_id': rideId,
      if (reason != null) 'reason': reason,
    });
    result ??= await sb.rpc('driver_cancel_ride', params: {
      'p_ride_id': rideId,
      'p_driver_phone': driverPhone,
      'p_reason': reason,
    });
    if (result is Map) {
      return (result['fee_charged'] == true, ((result['fee_amount'] as num?) ?? 0).toDouble());
    }
    return (false, 0.0);
  }

  /// "العميل لم يحضر" — db/security-70. Server re-validates the ride is
  /// still 'arrived' and that enough time has actually passed since
  /// arrived_at (PricingSettings.noShowGraceMinutes is only used
  /// client-side to gate showing the button at all). Returns the actual
  /// waited minutes + fee charged, or throws if the grace period hasn't
  /// elapsed yet server-side.
  Future<(int, double)> reportNoShow(String rideId, String driverPhone) async {
    final result = await sb.rpc('driver_report_no_show', params: {
      'p_ride_id': rideId,
      'p_driver_phone': driverPhone,
    });
    if (result is Map) {
      return (
        ((result['waited_minutes'] as num?) ?? 0).toInt(),
        ((result['fee'] as num?) ?? 0).toDouble(),
      );
    }
    return (0, 0.0);
  }

  /// Routed through driver_update_ride_status (security-48), which
  /// verifies this ride is actually assigned to this driver server-side.
  Future<void> markRideInProgress(String rideId, String driverPhone) async {
    final data = await ApiSession.postRaw('/api/rides/driver-update-status', {
      'ride_id': rideId,
      'status': 'in_progress',
    });
    if (data != null) return;
    await sb.rpc('driver_update_ride_status', params: {
      'p_ride_id': rideId,
      'p_driver_phone': driverPhone,
      'p_status': 'in_progress',
    });
  }

  /// Today/this-week completed trip+order counts (db/security-71) — a
  /// lightweight count query, unlike fetchTripStats' lifetime breakdown.
  Future<(int, int)> fetchProgress(String phone) async {
    // 15s timeout -- see error_messages.dart's withConnectivityRetry doc
    // comment for why: this sits in driver_profile_screen.dart's _load()
    // Future.wait(), and a hang would leave that screen's loading spinner
    // stuck forever.
    final result = await sb.rpc('get_driver_progress', params: {'p_driver_phone': phone}).timeout(const Duration(seconds: 15));
    if (result is Map) {
      return (((result['today'] as num?) ?? 0).toInt(), ((result['week'] as num?) ?? 0).toInt());
    }
    return (0, 0);
  }

  /// Server-side lifetime trip breakdown — same RPC driver-dashboard.astro's
  /// إحصائيات tab calls (see db/security-17-driver-trip-stats.sql, extended
  /// with a store_orders category by db/security-28-driver-profile.sql).
  Future<Map<String, dynamic>> fetchTripStats(String phone) async {
    // 15s timeout -- see error_messages.dart's withConnectivityRetry doc
    // comment for why: a hung connection here left driver_profile_screen.
    // dart's loading spinner stuck forever (shared with driver_home_screen.
    // dart's _loadStats() and ride_tracking_screen.dart).
    final result = await sb.rpc('get_driver_trip_stats', params: {'p_driver_phone': phone}).timeout(const Duration(seconds: 15));
    if (result is Map) return Map<String, dynamic>.from(result);
    return {};
  }

  /// Per-period (week/month) earnings, newest first — db/security-106.
  /// Grouped directly off wallet_transactions (type='earning'), the same
  /// source of truth fetchTripStats' lifetime total uses, just bucketed by
  /// the earning's own date instead of collapsed into one running sum.
  Future<List<({DateTime periodStart, int trips, double earnings})>> fetchEarningsBreakdown(
    String phone, {
    String period = 'week',
    int periods = 8,
  }) async {
    // 15s timeout -- see error_messages.dart's withConnectivityRetry doc
    // comment for why: a hung connection here left driver_profile_screen.
    // dart's earnings card stuck on _earningsLoading forever.
    final rows = await sb.rpc('get_driver_earnings_breakdown', params: {
      'p_driver_phone': phone,
      'p_period': period,
      'p_periods': periods,
    }).timeout(const Duration(seconds: 15));
    if (rows is! List) return [];
    return rows
        .map((r) => (
              periodStart: DateTime.parse(r['period_start'] as String),
              trips: ((r['trips'] as num?) ?? 0).toInt(),
              earnings: ((r['total_earnings'] as num?) ?? 0).toDouble(),
            ))
        .toList();
  }

  /// Grid-aggregated "demand hotspots" — db/security-107. Each cell is a
  /// lat/lng rounded to 2 decimals (~1.1km) with the count of pending
  /// rides/orders in it over the last [windowMinutes], highest demand
  /// first (capped at 30 cells server-side).
  Future<List<({double lat, double lng, int rideCount, int orderCount, int demandCount})>> fetchDemandHotspots({
    int windowMinutes = 45,
  }) async {
    // 15s timeout -- see error_messages.dart's withConnectivityRetry doc
    // comment for why: a hung connection here left demand_hotspots_screen.
    // dart's FutureBuilder spinner (connectionState != done) stuck forever.
    final rows = await sb.rpc('get_demand_hotspots', params: {'p_window_minutes': windowMinutes}).timeout(const Duration(seconds: 15));
    if (rows is! List) return [];
    return rows
        .map((r) => (
              lat: (r['lat'] as num).toDouble(),
              lng: (r['lng'] as num).toDouble(),
              rideCount: ((r['ride_count'] as num?) ?? 0).toInt(),
              orderCount: ((r['order_count'] as num?) ?? 0).toInt(),
              demandCount: ((r['demand_count'] as num?) ?? 0).toInt(),
            ))
        .toList();
  }

  /// The driver's own latest application row — vehicle photos/model/plate
  /// live here (driver_applications), not on accounts. Same table the web
  /// driver-dashboard reads for the vehicle-info card.
  Future<Map<String, dynamic>?> fetchVehicleInfo(String phone) async {
    final data = await ApiSession.getJson('/api/profile/driver-application');
    if (data != null) return data['application'] as Map<String, dynamic>?;
    // Same 15s timeout ApiSession's HTTP calls already use — a raw sb.rpc()
    // call has no timeout of its own, so a hung connection here left
    // driver_profile_screen.dart's loading spinner stuck forever (its
    // catchError() only ever fires on an actual error, not a hang).
    final rows = await sb.rpc('get_my_driver_application', params: {'p_phone': phone}).timeout(const Duration(seconds: 15));
    if (rows is! List || rows.isEmpty) return null;
    return Map<String, dynamic>.from(rows.first as Map);
  }

  /// The driver's own latest replacement-vehicle request (any status), if
  /// any — driver_vehicle_change_requests. No token-verified /api route
  /// exists for this one yet (unlike fetchVehicleInfo above), so this goes
  /// straight to the RPC, same as fetchDemandHotspots/fetchMissedRequests
  /// below. Document uploads for the request itself stay on the web form
  /// (wslha.co/driver-dashboard#change-vehicle) — this app only
  /// ever reads the status back.
  Future<Map<String, dynamic>?> fetchVehicleChangeRequest(String phone) async {
    final rows = await sb.rpc('get_my_driver_vehicle_change_request', params: {'p_phone': phone}).timeout(const Duration(seconds: 15));
    if (rows is! List || rows.isEmpty) return null;
    return Map<String, dynamic>.from(rows.first as Map);
  }

  /// Every previous vehicle this driver has had (driver_vehicle_history,
  /// db/security-279) — archived automatically the moment an approved
  /// replacement changes their plate. Read-only on this screen; the
  /// driver-facing RPC is phone-scoped only (no admin password), same
  /// split as get_my_driver_vehicle_change_request above vs. the
  /// admin-gated admin_get_driver_vehicle_history used on the web
  /// dashboard.
  Future<List<Map<String, dynamic>>> fetchVehicleHistory(String phone) async {
    final rows = await sb.rpc('get_my_driver_vehicle_history', params: {'p_phone': phone}).timeout(const Duration(seconds: 15));
    if (rows is! List) return const [];
    return rows.map((r) => Map<String, dynamic>.from(r as Map)).toList();
  }

  /// db/security-233 — mirrors merchant_set_wallet_numbers
  /// (merchant_repository.dart): a driver's self-declared receiving wallet
  /// numbers, shown to the customer on the order tracking screen once this
  /// driver is actually assigned to a wallet-payment order (not at
  /// checkout — the merchant's own numbers cover that, before any driver
  /// exists yet).
  Future<void> setWalletNumbers(String phone, Map<String, String> walletNumbers) async {
    await sb.rpc('driver_set_wallet_numbers', params: {
      'p_driver_phone': phone,
      'p_wallet_numbers': walletNumbers,
    });
  }

  Future<RideSettlement?> completeRide(String rideId, String driverPhone) async {
    // driver_update_ride_status (security-48) verifies ride ownership
    // server-side before allowing the transition to 'completed'.
    final statusData = await ApiSession.postRaw('/api/rides/driver-update-status', {
      'ride_id': rideId,
      'status': 'completed',
    });
    if (statusData == null) {
      await sb.rpc('driver_update_ride_status', params: {
        'p_ride_id': rideId,
        'p_driver_phone': driverPhone,
        'p_status': 'completed',
      });
    }
    // db/security-244 — rides lost its open SELECT grant; get_ride_by_id
    // preserves the same by-id lookup.
    final rideRows = await sb.rpc('get_ride_by_id', params: {'p_ride_id': rideId});
    final ride = Map<String, dynamic>.from((rideRows as List).first as Map);
    // Server reads the real fare + commission rate itself and credits the
    // driver's wallet — see db/security-07-commission-settlement.sql.
    // (This app never credited ride earnings at all before; orders already
    // went through the equally server-side confirm_order_delivery RPC.)
    var result = await ApiSession.postRaw('/api/rides/settle-commission', {'ride_id': rideId});
    result ??= await sb.rpc('settle_ride_commission', params: {
      'p_ride_id': rideId,
      'p_driver_phone': driverPhone,
    });
    final row = result is List ? (result.isNotEmpty ? result.first : null) : result;
    if (row == null) return null;
    return RideSettlement(
      fare: ((ride['fare'] as num?) ?? 0).toDouble(),
      commission: ((row['commission'] as num?) ?? 0).toDouble(),
      driverEarn: ((row['driver_earn'] as num?) ?? 0).toDouble(),
      rate: ((row['rate'] as num?) ?? 0).toDouble(),
    );
  }

  /// "سجل الرحلات" (db/security-92/93) — dispatch offers that expired
  /// unanswered: most commonly a driver whose "متصل" switch was still on,
  /// but whose device had lost internet right when an offer came in, so it
  /// timed out before they ever saw it. Last 30 days; each row's
  /// stillAvailable says whether it can actually still be accepted.
  Future<List<MissedRequest>> fetchMissedRequests(String phone) async {
    // 15s timeout -- see error_messages.dart's withConnectivityRetry doc
    // comment for why: a hung connection here left trip_log_screen.dart's
    // FutureBuilder spinner (!snapshot.hasData) stuck forever.
    final rows = await sb.rpc('get_driver_missed_requests', params: {'p_driver_phone': phone}).timeout(const Duration(seconds: 15));
    return (rows as List).cast<Map<String, dynamic>>().map(MissedRequest.fromRow).toList();
  }

  /// Manually recovers a missed request (db/security-93) — no 30s
  /// countdown, works even while offline (this is a deliberate manual pull,
  /// not a live dispatch push). Returns null on success, or an error reason
  /// string ('already_taken' | 'vehicle_category_mismatch' |
  /// 'quality_tier_mismatch' | ...) the caller turns into a message.
  Future<String?> acceptMissedRequest(String offerId, String driverPhone, String driverName) async {
    final result = await sb.rpc('accept_missed_request', params: {
      'p_offer_id': offerId,
      'p_driver_phone': driverPhone,
      'p_driver_name': driverName,
    }) as Map<String, dynamic>;
    if (result['ok'] == true) return null;
    return result['reason'] as String? ?? 'error';
  }

  Future<bool> dismissMissedRequest(String offerId, String driverPhone) async {
    final result = await sb.rpc('dismiss_missed_request', params: {'p_offer_id': offerId, 'p_driver_phone': driverPhone});
    return result == true;
  }

  /// Outstanding cash-collection reminders an admin sent this driver
  /// (db/security-92) — stays active (keeps showing) until an admin marks
  /// it settled from the panel, not just dismissed once in the app.
  Future<List<CashReminder>> fetchActiveCashReminders(String phone) async {
    final rows = await sb.rpc('get_driver_active_cash_reminders', params: {'p_driver_phone': phone});
    return (rows as List).cast<Map<String, dynamic>>().map(CashReminder.fromRow).toList();
  }
}

class MissedRequest {
  final String id;
  final String targetType; // 'ride' | 'order'
  final DateTime offeredAt;
  final String? fromArea;
  final String? toArea;
  final double? fare;
  final String? storeName;
  final double? orderTotal;
  // Whether the underlying ride/order is genuinely still unassigned right
  // now (db/security-93) — the log itself is a permanent history, but only
  // an offer that's still up for grabs can actually be accepted.
  final bool stillAvailable;
  MissedRequest({
    required this.id,
    required this.targetType,
    required this.offeredAt,
    this.fromArea,
    this.toArea,
    this.fare,
    this.storeName,
    this.orderTotal,
    this.stillAvailable = false,
  });

  factory MissedRequest.fromRow(Map<String, dynamic> row) => MissedRequest(
        id: row['id'] as String,
        targetType: row['target_type'] as String? ?? 'ride',
        offeredAt: DateTime.parse(row['offered_at'] as String),
        fromArea: row['from_area'] as String?,
        toArea: row['to_area'] as String?,
        fare: (row['fare'] as num?)?.toDouble(),
        storeName: row['store_name'] as String?,
        orderTotal: (row['order_total'] as num?)?.toDouble(),
        stillAvailable: row['still_available'] as bool? ?? false,
      );
}

class CashReminder {
  final String id;
  final double amount;
  final String? note;
  final DateTime createdAt;
  final DateTime dueAt;
  CashReminder({required this.id, required this.amount, this.note, required this.createdAt, required this.dueAt});

  factory CashReminder.fromRow(Map<String, dynamic> row) => CashReminder(
        id: row['id'] as String,
        amount: ((row['amount'] as num?) ?? 0).toDouble(),
        note: row['note'] as String?,
        createdAt: DateTime.parse(row['created_at'] as String),
        dueAt: DateTime.parse(row['due_at'] as String),
      );
}
