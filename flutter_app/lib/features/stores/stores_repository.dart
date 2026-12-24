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
      'id,store_id,section_id,name,description,price,compare_at_price,emoji,image_url,is_available,stock_quantity,is_featured,attributes';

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

  /// Cross-store product search index (security-295) — mirrors the
  /// website's ALL_PRODUCTS build-time array in stores.astro, but fetched
  /// live and cached for 10 minutes like fetchStores() above, since
  /// there's no build step on the Flutter side to bake it in. Used by
  /// stores_list_screen.dart both to power its own product-level search
  /// results (previously this screen could only match a store's own
  /// name/category — a product name/description/collection never
  /// surfaced a store) and to compute which stores count as "featured"
  /// for the "⭐ متاجر مميزة" rail, replacing the old fetchFeaturedStoreIds.
  /// Returns ProductCatalogIndex.empty on any failure, same fail-open
  /// behavior as fetchMerchandising above.
  Future<ProductCatalogIndex> fetchProductCatalogIndex() async {
    final cached = await DataCache.read(
      'product_catalog_index',
      ProductCatalogIndex.fromJson,
      maxAge: const Duration(minutes: 10),
    );
    return cached ?? await _fetchProductCatalogIndexFresh();
  }

  Future<ProductCatalogIndex> _fetchProductCatalogIndexFresh() async {
    try {
      final stores = await fetchStores();
      final storeById = {for (final s in stores) s.id: s};

      final results = await Future.wait([
        sb.from('products').select('id,name,description,price,emoji,store_id,is_featured').eq('is_available', true),
        sb.from('store_collection_items').select('product_id,store_collections(name,store_id)'),
      ]);

      // "Does this store have a non-empty collection" has to come from
      // every collection-item row regardless of the underlying product's
      // availability — same as the website's stores.astro, which queries
      // store_collection_items directly with no join through products at
      // all. collectionNamesByProduct, by contrast, is only ever attached
      // to a ProductSearchHit below, and a hit only ever exists for an
      // available product (search shouldn't surface something a customer
      // can't actually order) -- so the two are deliberately built from
      // different filters over the same query's rows.
      final collectionNamesByProduct = <String, List<String>>{};
      final storesWithCollection = <String>{};
      for (final r in (results[1] as List)) {
        final m = r as Map;
        final pid = m['product_id'] as String?;
        final nested = m['store_collections'];
        final name = nested is Map ? nested['name'] as String? : null;
        final sid = nested is Map ? nested['store_id'] as String? : null;
        if (sid != null && storeById.containsKey(sid)) storesWithCollection.add(sid);
        if (pid != null && name != null) {
          collectionNamesByProduct.putIfAbsent(pid, () => []).add(name);
        }
      }

      final hits = (results[0] as List)
          .cast<Map<String, dynamic>>()
          .where((p) => storeById.containsKey(p['store_id']))
          .map((p) {
        final store = storeById[p['store_id']]!;
        return ProductSearchHit(
          id: p['id'] as String,
          name: p['name'] as String? ?? '',
          description: p['description'] as String?,
          price: (p['price'] as num?) ?? 0,
          emoji: p['emoji'] as String? ?? '🛒',
          isFeatured: p['is_featured'] as bool? ?? false,
          storeId: store.id,
          storeName: store.name,
          storeEmoji: store.emoji,
          collectionNames: collectionNamesByProduct[p['id']] ?? const [],
        );
      }).toList();

      final index = ProductCatalogIndex(hits: hits, storesWithCollection: storesWithCollection);
      await DataCache.write('product_catalog_index', index.toJson());
      return index;
    } catch (_) {
      return ProductCatalogIndex.empty;
    }
  }
}
