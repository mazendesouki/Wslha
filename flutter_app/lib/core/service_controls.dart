import 'supabase_client.dart';

/// db/security-127's service_controls — the real on/off/scheduled switch
/// for a major service (rides, delivery, marketplace, registration,
/// wallet deposit, coupons), already enforced server-side (the actual
/// booking/order/registration RPC or INSERT trigger rejects it outright
/// when off). Unlike FeatureFlags (loaded once at app start), this is
/// checked fresh right before the user would actually try to use the
/// service — it's a UX improvement over the backend rejection the
/// request would get anyway, not the enforcement itself, so a stale
/// cached value defeats the purpose; always ask live.
class ServiceControls {
  ServiceControls._();

  /// Fails open (true) on any network hiccup — same convention as
  /// FeatureFlags — so a flaky connection never blocks a feature that's
  /// actually on. The real enforcement happens server-side regardless.
  static Future<bool> isActive(String key) async {
    try {
      // 15s timeout -- see error_messages.dart's withConnectivityRetry doc
      // comment for why: a raw sb.rpc() call can hang forever on a dropped
      // connection, and the catch (_) below only ever fires on a thrown
      // error, never on a Future that simply never resolves. Two of this
      // method's callers (marketplace_list_screen.dart, stores_list_screen.dart)
      // await it as part of their own initState() _load(), with a
      // screen-wide `_loading` spinner that would otherwise never flip back.
      final result = await sb.rpc('is_service_active', params: {'p_key': key}).timeout(const Duration(seconds: 15));
      return result != false;
    } catch (_) {
      return true;
    }
  }
}
