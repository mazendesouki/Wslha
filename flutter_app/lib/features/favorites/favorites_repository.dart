import '../../core/supabase_client.dart';

import '../stores/stores_models.dart';

class FavoriteDriver {
  final String phone;
  final String name;
  const FavoriteDriver({required this.phone, required this.name});

  factory FavoriteDriver.fromRow(Map<String, dynamic> r) => FavoriteDriver(
        phone: r['driver_phone'] as String,
        name: (r['driver_name'] as String?) ?? '',
      );
}

/// favorite_drivers/store_favorites have no direct grants (security-69,
/// security-298) — everything goes through security-definer RPCs scoped
/// to the customer's own phone.
class FavoritesRepository {
  Future<List<FavoriteDriver>> list(String phone) async {
    // 15s timeout -- see error_messages.dart's withConnectivityRetry doc
    // comment for why: a raw sb.rpc() call has no timeout of its own, so a
    // hung (not failed) connection would leave favorite_drivers_screen.dart's
    // loading spinner stuck forever.
    final rows = await sb.rpc('list_favorite_drivers', params: {'p_phone': phone}).timeout(const Duration(seconds: 15));
    return (rows as List).map((r) => FavoriteDriver.fromRow(Map<String, dynamic>.from(r as Map))).toList();
  }

  /// Returns the new state — true if now favorited, false if now removed.
  Future<bool> toggle(String phone, String driverPhone) async {
    final result = await sb.rpc('toggle_favorite_driver', params: {'p_phone': phone, 'p_driver_phone': driverPhone});
    return result == true;
  }

  Future<bool> isFavorite(String phone, String driverPhone) async {
    final result = await sb.rpc('is_favorite_driver', params: {'p_phone': phone, 'p_driver_phone': driverPhone});
    return result == true;
  }

  /// Bulk id list (security-298) — stores are browsed in a grid of many
  /// at once, unlike a driver (normally checked one at a time via
  /// [isFavorite]), so this avoids an N+1 call per card just to mark
  /// hearts. Returns {} (nothing marked favorited) on any failure rather
  /// than throwing — this is purely additive decoration on top of the
  /// stores list/grid, which must keep working even if this call fails.
  Future<Set<String>> listFavoriteStoreIds(String phone) async {
    try {
      final rows = await sb.rpc('list_favorite_store_ids', params: {'p_phone': phone}).timeout(const Duration(seconds: 15));
      return (rows as List).cast<String>().toSet();
    } catch (_) {
      return const {};
    }
  }

  /// Returns the new state — true if now favorited, false if now
  /// removed, null on failure (caller should leave the heart as it was
  /// and/or show a retry, rather than guess which way it actually went).
  Future<bool?> toggleFavoriteStore(String phone, String storeId) async {
    try {
      final result = await sb.rpc('toggle_favorite_store', params: {'p_phone': phone, 'p_store_id': storeId}).timeout(const Duration(seconds: 15));
      return result as bool?;
    } catch (_) {
      return null;
    }
  }

  Future<List<StoreRow>> listFavoriteStores(String phone) async {
    final rows = await sb.rpc('list_favorite_stores', params: {'p_phone': phone}).timeout(const Duration(seconds: 15));
    return (rows as List).map((r) => StoreRow.fromJson(Map<String, dynamic>.from(r as Map))).toList();
  }
}
