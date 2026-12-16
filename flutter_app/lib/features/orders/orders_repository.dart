import '../../core/api_session.dart';
import '../../core/phone_utils.dart';
import '../../core/supabase_client.dart';

/// A single history item — either an `orders` row (courier/delivery/store)
/// or a `rides` row, normalized to one shape for a combined feed. Mirrors
/// profile.astro's "الطلبات"/"المشاوير" tabs, just merged into one list
/// (sorted newest-first) instead of two separate tabs.
class HistoryItem {
  final String kind; // 'order' | 'ride'
  final String id;
  final String status;
  final String title;
  final String subtitle;
  final num total;
  final DateTime? createdAt;
  /// rides only: 'local' | 'external' | 'airport' (null for orders, or a
  /// ride row saved before ride_type existed — treated as 'local').
  final String? rideType;
  // Rides only — raw pickup/dropoff addresses+coordinates, needed to
  // prefill "احجز تاني" (see orders_screen.dart's rebook button).
  final String? fromArea;
  final double? fromLat;
  final double? fromLng;
  final String? toArea;
  final double? toLat;
  final double? toLng;
  // Orders only — needed for "اطلب تاني" (reopen the store with the same
  // items re-added to the cart).
  final String? storeId;
  final List<Map<String, dynamic>>? items;

  HistoryItem({
    required this.kind,
    required this.id,
    required this.status,
    required this.title,
    required this.subtitle,
    required this.total,
    required this.createdAt,
    this.rideType,
    this.fromArea,
    this.fromLat,
    this.fromLng,
    this.toArea,
    this.toLat,
    this.toLng,
    this.storeId,
    this.items,
  });
}

/// Real totals for the account screen's stats row — deliberately NOT
/// derived from fetchHistory()'s result, since that query caps each of
/// orders/rides at 50 rows for the scrollable list's sake. A customer past
/// 50 real orders or rides would see fetchHistory-derived counts frozen at
/// 50 forever (reported as "the update doesn't react" — the list itself
/// kept working since new rows sort first, but a `.length` off a capped
/// list can never exceed the cap). This queries counts/totals directly
/// with no limit instead.
class HistoryStats {
  final int totalOrders;
  final int totalRides;
  final num totalSpent;
  HistoryStats({required this.totalOrders, required this.totalRides, required this.totalSpent});
}

const Map<String, String> statusAr = {
  'pending': 'قيد الانتظار',
  'preparing': 'قيد التجهيز',
  'on_the_way': 'في الطريق',
  'delivered': 'تم التسليم',
  'rejected': 'مرفوض',
  'cancelled': 'ملغاة',
  'accepted': 'تم القبول',
  'arrived': 'وصل السائق',
  'in_progress': 'جارية',
  'completed': 'مكتملة',
};

const _kOrderTerminalStatuses = {'delivered', 'rejected', 'cancelled'};

class OrdersRepository {
  /// Token-verified shortcut for findActiveOrder/findActiveOrderForDriver —
  /// /api/history/orders already returns this phone's own rows (customer OR
  /// driver side, up to 100, newest first), so the active one — if any —
  /// is just the first row still matching [phoneColumn] that isn't in a
  /// terminal status. Returns null (never throws) on no session token OR
  /// genuinely no active order, either way safe for the caller to fall back
  /// to the equivalent direct-select query, which would find the same
  /// answer.
  Future<Map<String, dynamic>?> _findActiveOrderViaToken(String phoneColumn, String phone) async {
    final json = await ApiSession.getJson('/api/history/orders');
    if (json == null) return null;
    final rows = (json['orders'] as List?) ?? const [];
    final local = normalizeEgyptianPhone(phone);
    final intl = toIntlEgyptianPhone(phone);
    for (final row in rows) {
      final o = row as Map<String, dynamic>;
      if ((o[phoneColumn] == local || o[phoneColumn] == intl) &&
          !_kOrderTerminalStatuses.contains(o['status'])) {
        return o;
      }
    }
    return null;
  }

  /// Same purpose as RideRepository.findActiveRide() — lets app startup
  /// resume straight into OrderInvoiceScreen for a delivery order this
  /// customer is still waiting on, instead of losing it to the home screen
  /// after Android kills the app in the background. Returns the full row
  /// (not just the id) so the caller can compare created_at against a
  /// competing active ride and resume into whichever is actually more
  /// recent — a customer with any stray never-finished ride sitting in
  /// their history (a cancelled test, an old bug) would otherwise always
  /// get sent back into that instead of a genuinely newer order.
  Future<Map<String, dynamic>?> findActiveOrder(String phone) async {
    final viaToken = await _findActiveOrderViaToken('customer_phone', phone);
    if (viaToken != null) return viaToken;

    // db/security-244 — orders lost its open SELECT grant; get_my_orders
    // returns this phone's own rows (either role) for the no-token fallback.
    final rows = await sb.rpc('get_my_orders', params: {'p_phone': phone});
    if (rows is! List) return null;
    for (final row in rows) {
      final o = row as Map<String, dynamic>;
      if (o['customer_phone'] == normalizeEgyptianPhone(phone) || o['customer_phone'] == toIntlEgyptianPhone(phone)) {
        if (!_kOrderTerminalStatuses.contains(o['status'])) return o;
      }
    }
    return null;
  }

  /// Driver-side counterpart, used by DriverHomeScreen to repopulate
  /// ActiveJobStore on relaunch — same reasoning as
  /// RideRepository.findActiveRide()'s doc comment. Returns the full row
  /// (not just the id): the caller needs `status` to know whether to
  /// restore as "picked up" (status='on_the_way', per
  /// driver_mark_order_picked_up in security-48) or still heading to the
  /// store.
  Future<Map<String, dynamic>?> findActiveOrderForDriver(String phone) async {
    final viaToken = await _findActiveOrderViaToken('driver_phone', phone);
    if (viaToken != null) return viaToken;

    // db/security-244 — orders lost its open SELECT grant; get_my_orders
    // returns this phone's own rows (either role) for the no-token fallback.
    final rows = await sb.rpc('get_my_orders', params: {'p_phone': phone});
    if (rows is! List) return null;
    for (final row in rows) {
      final o = row as Map<String, dynamic>;
      if (o['driver_phone'] == normalizeEgyptianPhone(phone) || o['driver_phone'] == toIntlEgyptianPhone(phone)) {
        if (!_kOrderTerminalStatuses.contains(o['status'])) return o;
      }
    }
    return null;
  }

  Future<HistoryStats> fetchStats(String phone) async {
    // db/security-244 — orders/rides lost their open SELECT grant;
    // get_my_orders/get_my_rides return this phone's own rows instead.
    // Timeout matches ApiSession's own 15s — a raw sb.rpc() call has none
    // of its own, so a hung connection left account_screen.dart's loading
    // spinner stuck forever (its catchError() only ever fires on an
    // actual error, never on a Future that simply never resolves).
    final results = await Future.wait([
      sb.rpc('get_my_orders', params: {'p_phone': phone}),
      sb.rpc('get_my_rides', params: {'p_phone': phone}),
    ]).timeout(const Duration(seconds: 15));

    final orders = results[0] as List;
    final rides = results[1] as List;

    num spent = 0;
    for (final o in orders) {
      if (o['status'] == 'delivered') spent += (o['total'] as num?) ?? 0;
    }
    for (final r in rides) {
      if (r['status'] == 'completed') spent += (r['fare'] as num?) ?? 0;
    }

    return HistoryStats(totalOrders: orders.length, totalRides: rides.length, totalSpent: spent);
  }

  /// Shared parse for the token-verified /api/history/orders|rides routes'
  /// full-row JSON — a superset of the plain-select fallback below (same
  /// fields fetchHistory already extracts), so safe to reuse for both the
  /// customer and driver history methods.
  List<HistoryItem> _parseHistoryJson(Map<String, dynamic> ordersJson, Map<String, dynamic> ridesJson) {
    final orders = ((ordersJson['orders'] as List?) ?? const []).map((o) {
      final rawItems = o['items'];
      return HistoryItem(
        kind: 'order',
        id: '${o['id']}',
        status: o['status'] as String? ?? 'pending',
        title: '📦 طلب من ${o['store_name'] ?? 'المتجر'}',
        subtitle: statusAr[o['status']] ?? '${o['status']}',
        total: (o['total'] as num?) ?? 0,
        createdAt: DateTime.tryParse(o['created_at'] as String? ?? ''),
        storeId: o['store_id'] as String?,
        items: rawItems is List ? rawItems.whereType<Map<String, dynamic>>().toList() : null,
      );
    });

    final rides = ((ridesJson['rides'] as List?) ?? const []).map((r) {
      return HistoryItem(
        kind: 'ride',
        id: '${r['id']}',
        status: r['status'] as String? ?? 'pending',
        title: '🚖 ${r['from_area'] ?? ''} ← ${r['to_area'] ?? ''}',
        subtitle: (r['driver_name'] as String?)?.isNotEmpty == true
            ? 'السائق: ${r['driver_name']}'
            : statusAr[r['status']] ?? '${r['status']}',
        total: (r['fare'] as num?) ?? 0,
        createdAt: DateTime.tryParse(r['created_at'] as String? ?? ''),
        rideType: (r['ride_type'] as String?) ?? 'local',
        fromArea: r['from_area'] as String?,
        fromLat: (r['from_lat'] as num?)?.toDouble(),
        fromLng: (r['from_lng'] as num?)?.toDouble(),
        toArea: r['to_area'] as String?,
        toLat: (r['to_lat'] as num?)?.toDouble(),
        toLng: (r['to_lng'] as num?)?.toDouble(),
      );
    });

    final all = [...orders, ...rides];
    all.sort((a, b) => (b.createdAt ?? DateTime(0)).compareTo(a.createdAt ?? DateTime(0)));
    return all;
  }

  /// Token-verified path shared by fetchHistory/fetchDriverHistory below —
  /// /api/history/orders|rides already match BOTH customer_phone and
  /// driver_phone for whatever phone is in the caller's own signed token,
  /// so one call serves either role. Returns null (never throws) if there's
  /// no valid session yet, so callers fall back to the direct-select path.
  Future<List<HistoryItem>?> _fetchHistoryViaToken() async {
    final results = await Future.wait([
      ApiSession.getJson('/api/history/orders'),
      ApiSession.getJson('/api/history/rides'),
    ]);
    final ordersJson = results[0];
    final ridesJson = results[1];
    if (ordersJson == null || ridesJson == null) return null;
    return _parseHistoryJson(ordersJson, ridesJson);
  }

  HistoryItem _customerOrderRowToItem(Map<String, dynamic> o) {
    final rawItems = o['items'];
    return HistoryItem(
      kind: 'order',
      id: '${o['id']}',
      status: o['status'] as String? ?? 'pending',
      title: '📦 طلب من ${o['store_name'] ?? 'المتجر'}',
      subtitle: statusAr[o['status']] ?? '${o['status']}',
      total: (o['total'] as num?) ?? 0,
      createdAt: DateTime.tryParse(o['created_at'] as String? ?? ''),
      storeId: o['store_id'] as String?,
      items: rawItems is List ? rawItems.whereType<Map<String, dynamic>>().toList() : null,
    );
  }

  HistoryItem _customerRideRowToItem(Map<String, dynamic> r) {
    return HistoryItem(
      kind: 'ride',
      id: '${r['id']}',
      status: r['status'] as String? ?? 'pending',
      title: '🚖 ${r['from_area'] ?? ''} ← ${r['to_area'] ?? ''}',
      subtitle: (r['driver_name'] as String?)?.isNotEmpty == true
          ? 'السائق: ${r['driver_name']}'
          : statusAr[r['status']] ?? '${r['status']}',
      total: (r['fare'] as num?) ?? 0,
      createdAt: DateTime.tryParse(r['created_at'] as String? ?? ''),
      rideType: (r['ride_type'] as String?) ?? 'local',
      fromArea: r['from_area'] as String?,
      fromLat: (r['from_lat'] as num?)?.toDouble(),
      fromLng: (r['from_lng'] as num?)?.toDouble(),
      toArea: r['to_area'] as String?,
      toLat: (r['to_lat'] as num?)?.toDouble(),
      toLng: (r['to_lng'] as num?)?.toDouble(),
    );
  }

  Future<List<HistoryItem>> fetchHistory(String phone) async {
    final tokenResult = await _fetchHistoryViaToken();
    if (tokenResult != null) return tokenResult;

    // db/security-244 — orders/rides lost their open SELECT grant;
    // get_my_orders/get_my_rides return this phone's own rows (full row,
    // already ordered newest-first), same 50-row cap applied client-side.
    final results = await Future.wait([
      sb.rpc('get_my_orders', params: {'p_phone': phone}),
      sb.rpc('get_my_rides', params: {'p_phone': phone}),
    ]);

    final orders = (results[0] as List).take(50).map((o) => _customerOrderRowToItem(o as Map<String, dynamic>));
    final rides = (results[1] as List).take(50).map((r) => _customerRideRowToItem(r as Map<String, dynamic>));

    final all = [...orders, ...rides];
    all.sort((a, b) => (b.createdAt ?? DateTime(0)).compareTo(a.createdAt ?? DateTime(0)));
    return all;
  }

  /// Same rows as fetchHistory(), but with NO row cap — for lifetime
  /// stats/breakdowns (status/type/weekly tallies, "كل الوقت" totals),
  /// never for a scrollable list. fetchHistory()'s 50-row cap (and the
  /// token-route's /api/history/* 100-row cap, which this deliberately
  /// bypasses) made sense for "show me my recent activity", but a
  /// customer/driver past that many lifetime orders+rides saw their
  /// "all time" totals silently frozen at the cap instead of the real
  /// count — reported as "the dashboard doesn't match the app" when a
  /// test account with 247 lifetime rows was showing ~50-61 in these
  /// tallies. See orders_screen.dart/driver_orders_screen.dart.
  Future<List<HistoryItem>> fetchHistoryForStats(String phone) async {
    // db/security-244 — orders/rides lost their open SELECT grant;
    // get_my_orders/get_my_rides return this phone's own rows, uncapped
    // (same reason this method exists — see its doc comment above).
    // Timeout matches ApiSession's own 15s — a raw sb.rpc() call has none
    // of its own, so a hung connection left orders_screen.dart's loading
    // spinner stuck forever (its try/catch only ever fires on an actual
    // error, never on a Future that simply never resolves).
    final results = await Future.wait([
      sb.rpc('get_my_orders', params: {'p_phone': phone}),
      sb.rpc('get_my_rides', params: {'p_phone': phone}),
    ]).timeout(const Duration(seconds: 15));

    final orders = (results[0] as List).map((o) => _customerOrderRowToItem(o as Map<String, dynamic>));
    final rides = (results[1] as List).map((r) => _customerRideRowToItem(r as Map<String, dynamic>));

    final all = [...orders, ...rides];
    all.sort((a, b) => (b.createdAt ?? DateTime(0)).compareTo(a.createdAt ?? DateTime(0)));
    return all;
  }

  HistoryItem _driverOrderRowToItem(Map<String, dynamic> o) {
    return HistoryItem(
      kind: 'order',
      id: '${o['id']}',
      status: o['status'] as String? ?? 'pending',
      title: '📦 طلب من ${o['store_name'] ?? 'المتجر'}',
      subtitle: statusAr[o['status']] ?? '${o['status']}',
      total: (o['total'] as num?) ?? 0,
      createdAt: DateTime.tryParse(o['created_at'] as String? ?? ''),
    );
  }

  HistoryItem _driverRideRowToItem(Map<String, dynamic> r) {
    return HistoryItem(
      kind: 'ride',
      id: '${r['id']}',
      status: r['status'] as String? ?? 'pending',
      title: '🚖 ${r['from_area'] ?? ''} ← ${r['to_area'] ?? ''}',
      subtitle: statusAr[r['status']] ?? '${r['status']}',
      total: (r['fare'] as num?) ?? 0,
      createdAt: DateTime.tryParse(r['created_at'] as String? ?? ''),
      rideType: (r['ride_type'] as String?) ?? 'local',
    );
  }

  /// Same shape as fetchHistory() above, but for a driver's own completed/
  /// active jobs (orders.driver_phone / rides.driver_phone — confirmed real
  /// columns, driver-dashboard.astro filters on both the same way).
  Future<List<HistoryItem>> fetchDriverHistory(String driverPhone) async {
    final tokenResult = await _fetchHistoryViaToken();
    if (tokenResult != null) return tokenResult;

    // db/security-244 — orders/rides lost their open SELECT grant;
    // get_my_orders/get_my_rides return this phone's own rows (full row,
    // already ordered newest-first), same 50-row cap applied client-side.
    // 15s timeout — see error_messages.dart's withConnectivityRetry doc
    // comment for why: driver_orders_screen.dart's _load() sets _loading =
    // true and its catch block only ever fires on an actual error, never
    // on a hung (not failed) connection, same bug as this method's
    // customer-side sibling fetchHistory() above.
    final results = await Future.wait([
      sb.rpc('get_my_orders', params: {'p_phone': driverPhone}),
      sb.rpc('get_my_rides', params: {'p_phone': driverPhone}),
    ]).timeout(const Duration(seconds: 15));

    final orders = (results[0] as List).take(50).map((o) => _driverOrderRowToItem(o as Map<String, dynamic>));
    final rides = (results[1] as List).take(50).map((r) => _driverRideRowToItem(r as Map<String, dynamic>));

    final all = [...orders, ...rides];
    all.sort((a, b) => (b.createdAt ?? DateTime(0)).compareTo(a.createdAt ?? DateTime(0)));
    return all;
  }

  /// Same rows as fetchDriverHistory(), but with NO row cap — see
  /// fetchHistoryForStats() above for why this must never derive lifetime
  /// stats from the capped list.
  Future<List<HistoryItem>> fetchDriverHistoryForStats(String driverPhone) async {
    // db/security-244 — orders/rides lost their open SELECT grant;
    // get_my_orders/get_my_rides return this phone's own rows, uncapped.
    // 15s timeout — see fetchDriverHistory() above for why.
    final results = await Future.wait([
      sb.rpc('get_my_orders', params: {'p_phone': driverPhone}),
      sb.rpc('get_my_rides', params: {'p_phone': driverPhone}),
    ]).timeout(const Duration(seconds: 15));

    final orders = (results[0] as List).map((o) => _driverOrderRowToItem(o as Map<String, dynamic>));
    final rides = (results[1] as List).map((r) => _driverRideRowToItem(r as Map<String, dynamic>));

    final all = [...orders, ...rides];
    all.sort((a, b) => (b.createdAt ?? DateTime(0)).compareTo(a.createdAt ?? DateTime(0)));
    return all;
  }

  /// db/security-231 — a merchant's suggested replacement for an item
  /// they're out of, for order_invoice_screen.dart to show pending/past
  /// substitutions on. get_order_substitutions itself verifies
  /// customerPhone actually owns orderId before returning anything.
  Future<List<Map<String, dynamic>>> getSubstitutions(String orderId, String customerPhone) async {
    final rows = await sb.rpc('get_order_substitutions', params: {
      'p_order_id': orderId,
      'p_customer_phone': customerPhone,
    });
    return List<Map<String, dynamic>>.from(rows as List);
  }

  /// decision: 'approved' | 'rejected'. chosenProductId required (and
  /// validated server-side against the substitution's own suggestions)
  /// only when approving.
  Future<void> respondToSubstitution(String substitutionId, String customerPhone, String decision, {String? chosenProductId}) async {
    await sb.rpc('customer_respond_item_substitution', params: {
      'p_substitution_id': substitutionId,
      'p_customer_phone': customerPhone,
      'p_decision': decision,
      'p_chosen_product_id': ?chosenProductId,
    });
  }

  /// db/security-233 — the assigned driver's own wallet numbers (an
  /// alternative to the merchant's, which already showed at checkout) —
  /// null until a driver is actually assigned, or if that driver hasn't
  /// configured any. get_order_driver_wallet_numbers itself verifies
  /// customerPhone actually owns orderId.
  Future<Map<String, String>?> getDriverWalletNumbers(String orderId, String customerPhone) async {
    final result = await sb.rpc('get_order_driver_wallet_numbers', params: {
      'p_order_id': orderId,
      'p_customer_phone': customerPhone,
    });
    if (result == null) return null;
    return (result as Map).map((k, v) => MapEntry(k.toString(), v.toString()));
  }
}
