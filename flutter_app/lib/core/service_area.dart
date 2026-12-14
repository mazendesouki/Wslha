import 'supabase_client.dart';

/// db/security-217/218 — Egypt-only service area check. Same philosophy
/// as ServiceControls: the real enforcement is server-side (a BEFORE
/// INSERT trigger on `rides` rejects an out-of-Egypt pickup outright,
/// same as an admin-disabled service already did) — this is only a UX
/// improvement so a customer gets a clear message before attempting to
/// book, instead of a raw database error after submitting.
class ServiceArea {
  ServiceArea._();

  /// Fails open (true) on any network hiccup — same convention as
  /// ServiceControls.isActive — so a flaky connection never blocks a
  /// genuinely in-area booking. The real enforcement happens server-side
  /// regardless.
  static Future<bool> isWithinEgypt(double lat, double lng) async {
    try {
      final result = await sb.rpc('is_within_egypt', params: {'p_lat': lat, 'p_lng': lng});
      return result != false;
    } catch (_) {
      return true;
    }
  }
}
