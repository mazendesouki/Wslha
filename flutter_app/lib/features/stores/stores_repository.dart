import '../../core/data_cache.dart';
import '../../core/supabase_client.dart';
import 'stores_models.dart';

class StoresRepository {
  // Trimmed to exactly the columns StoreRow/SectionRow/ProductRow.fromJson
  // read (stores_models.dart) — each table has several columns (address,
  // owner_phone, phone, category_id, attributes, etc.) that these screens
  // never use.
  static const _storeCols =
      'id,name,category,emoji,area,rating,reviews,delivery_time,delivery_fee,min_order,tagline,is_open,lat,lng';
  static const _sectionCols = 'id,store_id,name,sort_order';
  static const _productCols =
      'id,store_id,section_id,name,description,price,compare_at_price,emoji,image_url,is_available,stock_quantity,is_featured';

  /// Cached for 10 minutes (core/data_cache.dart) — the store directory
  /// barely changes minute to minute, but was previously re-fetched in
  /// full on every single open of the stores list. Cache miss/expiry
  /// falls straight through to the same query as before; nothing changes
  /// about what data is shown, only how often it's fetched from the server.
  Future<List<StoreRow>> fetchStores() async {
    final cached = await DataCache.readList<Map<String, dynamic>>(
      'stores_active',
      (m) => m,
      maxAge: const Duration(minutes: 10),
    );
    final rows = cached ?? await _fetchStoresFresh();
    return rows.map((r) => StoreRow.fromJson(r)).toList();
  }

  Future<List<Map<String, dynamic>>> _fetchStoresFresh() async {
    final rows = await sb.from('stores').select(_storeCols).eq('is_active', true).order('name');
    final list = (rows as List).cast<Map<String, dynamic>>();
    await DataCache.writeList('stores_active', list);
    return list;
  }

  /// Single-store lookup — used by invoices_screen.dart's "اطلب تاني" to
  /// reopen a past delivery order's store without fetching the whole list.
  /// Returns null if the store's since been deactivated/deleted, so the
  /// caller can tell the customer instead of pushing a broken screen.
  Future<StoreRow?> fetchStore(String storeId) async {
    final rows = await sb.from('stores').select(_storeCols).eq('id', storeId).eq('is_active', true).limit(1);
    if ((rows as List).isEmpty) return null;
    return StoreRow.fromJson(rows.first as Map<String, dynamic>);
  }

  Future<List<SectionRow>> fetchSections(String storeId) async {
    final rows = await sb.from('menu_sections').select(_sectionCols).eq('store_id', storeId).order('sort_order');
    return (rows as List).map((r) => SectionRow.fromJson(r as Map<String, dynamic>)).toList();
  }

  Future<List<ProductRow>> fetchProducts(String storeId) async {
    final rows = await sb.from('products').select(_productCols).eq('store_id', storeId).order('sort_order');
    return (rows as List).map((r) => ProductRow.fromJson(r as Map<String, dynamic>)).toList();
  }

  /// Featured products + every collection for one store (security-292) —
  /// same get_store_merchandising RPC the website's store/[id].astro uses,
  /// so both surfaces read from one source of truth for "what counts as
  /// featured/curated here." Returns StoreMerchandising.empty (never
  /// throws) on any failure — these rails are purely additive to the
  /// regular menu below, which must keep working even if this call fails.
  Future<StoreMerchandising> fetchMerchandising(String storeId) async {
    try {
      final result = await sb.rpc('get_store_merchandising', params: {'p_store_id': storeId});
      if (result is! Map) return StoreMerchandising.empty;
      return StoreMerchandising.fromJson(result.cast<String, dynamic>());
    } catch (_) {
      return StoreMerchandising.empty;
    }
  }

  /// Which stores have a merchant who's actually used either merchandising
  /// tool from security-292 (a featured product or a non-empty collection)
  /// — used by stores_list_screen.dart's "⭐ متاجر مميزة" rail. Same two-
  /// query approach as the website's stores.astro (a plain featured-flag
  /// read plus a collection-items-to-store embed), since there's no single
  /// RPC that answers "which stores" the way get_store_merchandising
  /// answers "what's featured for store X". Returns {} on any failure,
  /// same fail-open behavior as fetchMerchandising above.
  Future<Set<String>> fetchFeaturedStoreIds() async {
    try {
      final results = await Future.wait([
        sb.from('products').select('store_id').eq('is_featured', true).eq('is_available', true),
        sb.from('store_collection_items').select('collection_id,store_collections(store_id)'),
      ]);
      final ids = <String>{};
      for (final r in (results[0] as List)) {
        final sid = (r as Map)['store_id'] as String?;
        if (sid != null) ids.add(sid);
      }
      for (final r in (results[1] as List)) {
        final nested = (r as Map)['store_collections'];
        final sid = nested is Map ? nested['store_id'] as String? : null;
        if (sid != null) ids.add(sid);
      }
      return ids;
    } catch (_) {
      return const {};
    }
  }
}
