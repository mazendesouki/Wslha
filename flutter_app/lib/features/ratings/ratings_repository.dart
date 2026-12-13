import '../../core/supabase_client.dart';

/// Emoji scale replacing plain stars — same 1-5 value underneath (the
/// `ratings.rating`/`store_rating`/`driver_rating` columns are unchanged),
/// just presented as a mood instead of a star count.
const List<String> ratingEmojis = ['😞', '🙁', '😐', '🙂', '😍'];
const List<String> ratingLabels = ['سيء جدًا', 'سيء', 'عادي', 'جيد', 'ممتاز'];

const List<String> positiveDriverTags = ['🚗 سواق مهذب', '⏱️ وصل بسرعة', '🧼 عربية نضيفة', '🗺️ عارف الطريق كويس'];
const List<String> negativeDriverTags = ['🐢 تأخر في الوصول', '😕 تعامل غير لائق', '🚗 العربية مش نضيفة', '🗺️ مش عارف الطريق'];
const List<String> positiveCustomerTags = ['⏱️ كان جاهز في الموعد', '📍 وصف واضح للمكان', '😊 تعامل محترم'];
const List<String> negativeCustomerTags = ['⏳ اتأخر كتير في الاستعداد', '📍 مكان غير واضح', '😕 تعامل غير لائق'];
const List<String> positiveStoreTags = ['🍽️ جودة ممتازة', '⏱️ تجهيز سريع', '📦 تغليف جيد'];
const List<String> negativeStoreTags = ['🐢 تجهيز بطيء', '😕 جودة أقل من المتوقع', '📦 تغليف سيء'];

class RatingSummary {
  final double avg;
  final int count;
  RatingSummary(this.avg, this.count);

  bool get isTrusted => count >= 5 && avg >= 4.5;
  bool get isNew => count == 0;
}

/// Driver level tiers — purely a function of how many customer ratings
/// they've accumulated, per the profile screen's "المستوى على حسب عدد
/// التقييم" requirement (deliberately not tied to the average score, so a
/// driver's level only ever grows, never drops from a single bad rating).
class DriverLevel {
  final String emoji;
  final String label;
  final int minCount;
  const DriverLevel(this.emoji, this.label, this.minCount);
}

const List<DriverLevel> driverLevels = [
  DriverLevel('🌱', 'سائق جديد', 0),
  DriverLevel('🥉', 'سائق برونزي', 50),
  DriverLevel('🥈', 'سائق فضي', 100),
  DriverLevel('🥇', 'سائق ذهبي', 150),
  DriverLevel('💎', 'سائق ماسي', 200),
];

DriverLevel levelForRatingCount(int count) {
  var current = driverLevels.first;
  for (final lvl in driverLevels) {
    if (count >= lvl.minCount) current = lvl;
  }
  return current;
}

/// Ratings needed to reach the next tier, or null if already at the top.
DriverLevel? nextLevelFor(int count) {
  for (final lvl in driverLevels) {
    if (count < lvl.minCount) return lvl;
  }
  return null;
}

/// Same `ratings` table the web app (rides.astro / driver-dashboard.astro /
/// track.astro) uses, but inserts now go through SECURITY DEFINER RPCs
/// (db/security-45-secure-ratings.sql) instead of a raw table INSERT —
/// each RPC verifies server-side that a real, completed/delivered
/// ride/order actually ties the two parties together before letting the
/// rating through, and store_id/driver_phone for order ratings are read
/// from the order row itself rather than trusted from the client.
class RatingsRepository {
  Future<void> rateDriver({
    required String rideId,
    required String customerPhone,
    required int rating,
    List<String>? tags,
    String? comment,
  }) async {
    await sb.rpc('submit_ride_rating', params: {
      'p_ride_id': rideId,
      'p_customer_phone': customerPhone,
      'p_rating': rating,
      'p_comment': comment,
      if (tags != null && tags.isNotEmpty) 'p_tags': tags,
    });
  }

  Future<void> rateCustomer({
    required String driverPhone,
    required int rating,
    required String serviceType, // 'ride' | 'delivery'
    required String referenceId,
    List<String>? tags,
    String? comment,
  }) async {
    await sb.rpc('submit_customer_rating', params: {
      'p_driver_phone': driverPhone,
      'p_service_type': serviceType,
      'p_reference_id': referenceId,
      'p_rating': rating,
      'p_comment': comment,
      if (tags != null && tags.isNotEmpty) 'p_tags': tags,
    });
  }

  Future<void> rateOrder({
    required String orderCode,
    required int storeRating,
    int? driverRating,
    List<String>? tags,
    String? comment,
  }) async {
    await sb.rpc('submit_order_rating', params: {
      'p_order_code': orderCode,
      'p_store_rating': storeRating,
      'p_driver_rating': driverRating,
      'p_comment': comment,
      if (tags != null && tags.isNotEmpty) 'p_tags': tags,
    });
  }

  Future<bool> hasRatedRide(String rideId) async {
    final rows = await sb.from('ratings').select('id').eq('ride_id', rideId).eq('rated_by', 'customer').limit(1);
    return rows.isNotEmpty;
  }

  Future<bool> hasRatedOrder(String orderCode) async {
    final rows = await sb.from('ratings').select('id').eq('order_code', orderCode).limit(1);
    return rows.isNotEmpty;
  }

  Future<bool> hasDriverRated(String serviceType, String referenceId) async {
    final rows = await sb
        .from('ratings')
        .select('id')
        .eq('ride_id', referenceId)
        .eq('rated_by', 'driver')
        .limit(1);
    return rows.isNotEmpty;
  }

  /// Reviews the customer themselves wrote about drivers (rated_by='customer',
  /// the same rows rateDriver() inserts) — for "سجل تقييماتي" on the
  /// customer's own account screen. Order/store ratings aren't included:
  /// rateOrder() doesn't store customer_phone on the row, so there's no way
  /// to tie those back to a specific customer yet.
  // db/security-246 — ratings lost its open SELECT grant on driver_phone/
  // customer_phone (anyone could dump every phone number tied to every
  // review); get_my_customer_given_reviews does the same own-phone lookup
  // server-side instead.
  Future<List<Map<String, dynamic>>> customerGivenReviews(String customerPhone, {int limit = 30}) async {
    final rows = await sb.rpc('get_my_customer_given_reviews', params: {'p_phone': customerPhone, 'p_limit': limit});
    return List<Map<String, dynamic>>.from(rows as List);
  }

  /// Individual reviews left for this driver — same get_my_driver_reviews
  /// RPC driver_profile_screen.dart polls every 6s, factored out here so a
  /// one-off caller (e.g. tapping the home screen's rating stat tile) can
  /// fetch the same data without duplicating the sb.rpc call inline.
  Future<List<Map<String, dynamic>>> myDriverReviews(String driverPhone, {int limit = 20}) async {
    final rows = await sb.rpc('get_my_driver_reviews', params: {'p_phone': driverPhone, 'p_limit': limit});
    return List<Map<String, dynamic>>.from(rows as List);
  }

  // Third-party aggregate only (avg/count, no individual reviews or PII) —
  // get_driver_trust_badge is safe to call for any phone regardless of
  // who's asking, same exposure level a store's public rating badge has.
  Future<RatingSummary> driverTrustBadge(String driverPhone) async {
    final result = await sb.rpc('get_driver_trust_badge', params: {'p_phone': driverPhone});
    final map = result as Map;
    return RatingSummary((map['avg'] as num).toDouble(), (map['count'] as num).toInt());
  }

  /// Individual customer reviews for the driver's own profile screen (not
  /// just the avg/count driverTrustBadge gives) — same columns
  /// driver-dashboard.astro's ratings-list reads (driver-dashboard.astro:2136),
  /// including driver_reply which exists on the live table but isn't tracked
  /// in db/*.sql (see security-24-ratings-plus.sql's header comment).
  // db/security-246 — same as customerGivenReviews above.
  Future<List<Map<String, dynamic>>> driverReviews(String driverPhone, {int limit = 20}) async {
    final rows = await sb.rpc('get_my_driver_reviews', params: {'p_phone': driverPhone, 'p_limit': limit});
    return List<Map<String, dynamic>>.from(rows as List);
  }

  /// Individual reviews (rating + text comment/tags) a driver left ABOUT
  /// this customer after a ride — "التقييمات/الملاحظات اللي وصلتني من
  /// السائق" on the customer's own account screen. Distinct from
  /// customerGivenReviews() above, which is the reverse direction (reviews
  /// the customer wrote about drivers).
  // db/security-246 — same as customerGivenReviews above.
  Future<List<Map<String, dynamic>>> driverGivenReviews(String customerPhone, {int limit = 30}) async {
    final rows = await sb.rpc('get_my_customer_received_notes', params: {'p_phone': customerPhone, 'p_limit': limit});
    return List<Map<String, dynamic>>.from(rows as List);
  }

  /// The "customer reliability" card a driver sees before accepting — same
  /// data driver-dashboard.astro's loadCustomerReputation() already shows,
  /// just surfaced earlier (in the offer card) instead of after accepting.
  // Third-party aggregate only — see driverTrustBadge's comment above.
  Future<RatingSummary> customerReliability(String customerPhone) async {
    final result = await sb.rpc('get_customer_reputation', params: {'p_phone': customerPhone});
    final map = result as Map;
    return RatingSummary((map['avg'] as num).toDouble(), (map['count'] as num).toInt());
  }

  Future<RatingSummary> storeTrustBadge(String storeId) async {
    final rows = await sb.from('ratings').select('store_rating').eq('store_id', storeId).not('store_rating', 'is', null);
    return _summarize(rows, 'store_rating');
  }

  RatingSummary _summarize(List<dynamic> rows, String key) {
    final nums = rows.map((r) => (r[key] as num?)?.toDouble()).whereType<double>().toList();
    if (nums.isEmpty) return RatingSummary(0, 0);
    return RatingSummary(nums.reduce((a, b) => a + b) / nums.length, nums.length);
  }

  /// "أفضل الأصناف تقييمًا" — no per-item rating exists (customers only
  /// rate the whole order), so this is an honest proxy: which item names
  /// show up most often in orders whose overall store rating was 4-5.
  Future<List<MapEntry<String, int>>> storeTopItems(String storeId, {int limit = 3}) async {
    final goodCodes = await sb.from('ratings').select('order_code').eq('store_id', storeId).gte('store_rating', 4).limit(300);
    final codes = goodCodes.map((r) => r['order_code'] as String?).whereType<String>().toSet();
    if (codes.isEmpty) return [];

    // db/security-244 — orders lost its open SELECT grant; this narrow RPC
    // returns only code+items (no customer PII) for this public feature.
    final orders = await sb.rpc('get_order_items_by_codes', params: {'p_store_id': storeId, 'p_codes': codes.toList()});
    final counts = <String, int>{};
    for (final o in orders) {
      final items = o['items'];
      if (items is! List) continue;
      for (final it in items) {
        if (it is! Map) continue;
        final name = it['name'] as String?;
        final qty = (it['qty'] as num?)?.toInt() ?? 1;
        if (name == null || name.isEmpty) continue;
        counts[name] = (counts[name] ?? 0) + qty;
      }
    }
    final sorted = counts.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    return sorted.take(limit).toList();
  }
}
