import '../rpc_gateway.dart';

/// One row from `quality_tiers` (db/security-251) — the single source of
/// truth for vehicle-quality-level pricing, replacing the old fixed
/// regular/clean/ac/modern maps. An admin-added tier shows up here with
/// no app update needed; `'regular'` is never a row (it's the implicit
/// baseline — no surcharge, nothing to pick beyond "none of these").
class QualityTier {
  final String id;
  final String labelAr;
  final String labelEn;
  final String icon;
  final double pricePct;
  final int sortOrder;

  const QualityTier({
    required this.id,
    required this.labelAr,
    required this.labelEn,
    required this.icon,
    required this.pricePct,
    required this.sortOrder,
  });

  factory QualityTier.fromRow(Map<String, dynamic> row) => QualityTier(
        id: row['id'] as String,
        labelAr: row['label_ar'] as String? ?? '',
        labelEn: row['label_en'] as String? ?? '',
        icon: row['icon'] as String? ?? '',
        pricePct: (row['price_pct'] as num?)?.toDouble() ?? 0,
        sortOrder: (row['sort_order'] as num?)?.toInt() ?? 0,
      );

  /// Multiplier form (1.15 for +15%, etc.) — what guard_ride_fare() and
  /// the old qualityMultiplier map both expressed the same percentage as.
  double get multiplier => 1 + pricePct / 100;
}

/// Shared by both the customer's tier picker (airport/local/external ride
/// booking) and the driver's own profile tag editor — a single fetch, a
/// single cache, so a tier added in the admin panel appears in both
/// without either screen needing its own fetch logic.
class QualityTiersRepository {
  static List<QualityTier>? _cache;

  /// Synchronous read of whatever's already cached (empty list if nothing
  /// has fetched yet) — for callers that can't await, like
  /// fare_calculator.dart's fare-preview math. Call getActiveTiers() first
  /// from somewhere with a BuildContext (e.g. a screen's initState) so the
  /// cache is warm by the time a fare actually needs computing.
  static List<QualityTier> get cachedTiers => _cache ?? const [];

  /// Active tiers only, sorted — what a customer should ever be offered
  /// to pick. Cached for the life of the app session; call refresh() if a
  /// screen needs to force a re-fetch (e.g. right after an admin changes
  /// something, which in practice never happens inside the same session).
  static Future<List<QualityTier>> getActiveTiers() async {
    if (_cache != null) return _cache!;
    return refresh();
  }

  static Future<List<QualityTier>> refresh({RpcGateway gateway = defaultRpcGateway}) async {
    try {
      // 15s timeout — see error_messages.dart's withConnectivityRetry doc
      // comment for why: driver_profile_screen.dart's _load() awaits this
      // inside a Future.wait() whose catchError() only ever fires on an
      // actual error, never on a Future that simply never resolves, which
      // would otherwise leave its _loading spinner stuck forever.
      final rows = await gateway.rpc('get_active_quality_tiers').timeout(const Duration(seconds: 15));
      if (rows is! List) return _cache = const [];
      final tiers = rows.map((r) => QualityTier.fromRow(r as Map<String, dynamic>)).toList();
      return _cache = tiers;
    } catch (_) {
      return _cache ?? const [];
    }
  }

  /// This driver's current tier tags (db/security-251's
  /// driver_quality_tags), for the profile screen's dynamic checklist.
  static Future<List<String>> getDriverTags(String driverPhone, {RpcGateway gateway = defaultRpcGateway}) async {
    try {
      // 15s timeout — same reason as refresh() above.
      final result = await gateway.rpc('get_driver_quality_tags', params: {'p_driver_phone': driverPhone}).timeout(const Duration(seconds: 15));
      if (result is List) return result.cast<String>();
      return const [];
    } catch (_) {
      return const [];
    }
  }

  /// Replaces driver_repository.dart's old updateQualityFlag (hardcoded to
  /// the 3 has_ac/is_clean/is_modern columns) — any active tier id works.
  static Future<bool> setDriverTag(String driverPhone, String tierId, bool enabled, {RpcGateway gateway = defaultRpcGateway}) async {
    try {
      final result = await gateway.rpc('set_driver_quality_tag', params: {
        'p_phone': driverPhone,
        'p_tier_id': tierId,
        'p_enabled': enabled,
      });
      return result == true;
    } catch (_) {
      return false;
    }
  }
}
