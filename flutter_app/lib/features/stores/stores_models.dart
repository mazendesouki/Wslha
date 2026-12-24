/// Mirrors src/utils/storesApi.ts's StoreRow/SectionRow/ProductRow — same
/// `stores`/`menu_sections`/`products` tables the web store page and
/// merchant dashboard read/write.
class StoreRow {
  final String id;
  final String name;
  final String category;
  final String categoryId;
  final String emoji;
  final String area;
  final num rating;
  final int reviews;
  final String deliveryTime;
  final num deliveryFee;
  final num minOrder;
  final String tagline;
  final bool isOpen;
  final double? lat;
  final double? lng;
  final String? coverImageUrl;

  StoreRow({
    required this.id,
    required this.name,
    required this.category,
    this.categoryId = '',
    required this.emoji,
    required this.area,
    required this.rating,
    required this.reviews,
    required this.deliveryTime,
    required this.deliveryFee,
    required this.minOrder,
    required this.tagline,
    required this.isOpen,
    this.lat,
    this.lng,
    this.coverImageUrl,
  });

  factory StoreRow.fromJson(Map<String, dynamic> j) => StoreRow(
        id: j['id'] as String,
        name: j['name'] as String? ?? '',
        category: j['category'] as String? ?? '',
        categoryId: j['category_id'] as String? ?? '',
        emoji: j['emoji'] as String? ?? '🏪',
        area: j['area'] as String? ?? '',
        rating: (j['rating'] as num?) ?? 0,
        reviews: (j['reviews'] as num?)?.toInt() ?? 0,
        deliveryTime: j['delivery_time'] as String? ?? '',
        deliveryFee: (j['delivery_fee'] as num?) ?? 0,
        minOrder: (j['min_order'] as num?) ?? 0,
        tagline: j['tagline'] as String? ?? '',
        isOpen: j['is_open'] as bool? ?? true,
        lat: (j['lat'] as num?)?.toDouble(),
        lng: (j['lng'] as num?)?.toDouble(),
        coverImageUrl: j['cover_image_url'] as String?,
      );
}

class SectionRow {
  final String id;
  final String storeId;
  final String name;
  final int sortOrder;

  SectionRow({required this.id, required this.storeId, required this.name, required this.sortOrder});

  factory SectionRow.fromJson(Map<String, dynamic> j) => SectionRow(
        id: j['id'] as String,
        storeId: j['store_id'] as String,
        name: j['name'] as String? ?? '',
        sortOrder: (j['sort_order'] as num?)?.toInt() ?? 0,
      );
}

class ProductRow {
  final String id;
  final String storeId;
  final String sectionId;
  final String name;
  final String? description;
  final num price;
  final num? compareAtPrice;
  final String emoji;
  final String? imageUrl;
  final bool isAvailable;
  final int? stockQuantity;
  final bool isFeatured;
  final Map<String, dynamic>? attributes;

  ProductRow({
    required this.id,
    required this.storeId,
    required this.sectionId,
    required this.name,
    this.description,
    required this.price,
    this.compareAtPrice,
    required this.emoji,
    this.imageUrl,
    required this.isAvailable,
    this.stockQuantity,
    this.isFeatured = false,
    this.attributes,
  });

  factory ProductRow.fromJson(Map<String, dynamic> j) => ProductRow(
        id: j['id'] as String,
        storeId: j['store_id'] as String,
        sectionId: j['section_id'] as String? ?? '',
        name: j['name'] as String? ?? '',
        description: j['description'] as String?,
        price: (j['price'] as num?) ?? 0,
        compareAtPrice: j['compare_at_price'] as num?,
        emoji: j['emoji'] as String? ?? '🛒',
        imageUrl: j['image_url'] as String?,
        isAvailable: j['is_available'] as bool? ?? true,
        stockQuantity: (j['stock_quantity'] as num?)?.toInt(),
        isFeatured: j['is_featured'] as bool? ?? false,
        attributes: j['attributes'] is Map ? (j['attributes'] as Map).cast<String, dynamic>() : null,
      );
}

/// A named, merchant-curated product group (security-292) — rendered as a
/// horizontal rail on the store detail screen, same concept as the
/// website's store/[id].astro rails.
class StoreCollectionRow {
  final String id;
  final String name;
  final int sortOrder;
  final List<ProductRow> products;

  StoreCollectionRow({required this.id, required this.name, required this.sortOrder, required this.products});

  factory StoreCollectionRow.fromJson(Map<String, dynamic> j) => StoreCollectionRow(
        id: j['id'] as String? ?? '',
        name: j['name'] as String? ?? '',
        sortOrder: (j['sort_order'] as num?)?.toInt() ?? 0,
        products: ((j['products'] as List?) ?? [])
            .map((p) => ProductRow.fromJson(p as Map<String, dynamic>))
            .toList(),
      );
}

/// One entry in the cross-store product search index (security-295) —
/// mirrors the website's ALL_PRODUCTS in stores.astro: a flat list of
/// every available product across every store, with enough store/
/// collection context to search and render a result without a second
/// round-trip. Deliberately a separate, smaller shape from ProductRow
/// (store name/emoji instead of just an id, no section/stock fields this
/// never needs) rather than reusing it.
class ProductSearchHit {
  final String id;
  final String name;
  final String? description;
  final num price;
  final String emoji;
  final bool isFeatured;
  final String storeId;
  final String storeName;
  final String storeEmoji;
  final List<String> collectionNames;

  ProductSearchHit({
    required this.id,
    required this.name,
    this.description,
    required this.price,
    required this.emoji,
    required this.isFeatured,
    required this.storeId,
    required this.storeName,
    required this.storeEmoji,
    required this.collectionNames,
  });

  /// True when [query] (already trimmed) matches this product's name,
  /// description, or any collection it's in — the same three signals the
  /// website's doSearch() checks, so "search for a collection name"
  /// surfaces its products here too, not just a literal product-name hit.
  bool matches(String query) {
    final q = query.toLowerCase();
    if (name.toLowerCase().contains(q)) return true;
    if ((description ?? '').toLowerCase().contains(q)) return true;
    return collectionNames.any((c) => c.toLowerCase().contains(q));
  }

  factory ProductSearchHit.fromJson(Map<String, dynamic> j) => ProductSearchHit(
        id: j['id'] as String,
        name: j['name'] as String? ?? '',
        description: j['description'] as String?,
        price: (j['price'] as num?) ?? 0,
        emoji: j['emoji'] as String? ?? '🛒',
        isFeatured: j['is_featured'] as bool? ?? false,
        storeId: j['store_id'] as String,
        storeName: j['store_name'] as String? ?? '',
        storeEmoji: j['store_emoji'] as String? ?? '🏪',
        collectionNames: ((j['collection_names'] as List?) ?? []).map((e) => e as String).toList(),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'description': description,
        'price': price,
        'emoji': emoji,
        'is_featured': isFeatured,
        'store_id': storeId,
        'store_name': storeName,
        'store_emoji': storeEmoji,
        'collection_names': collectionNames,
      };
}

/// Cached result of StoresRepository.fetchProductCatalogIndex() — the
/// cross-store search index, plus which stores have a non-empty
/// collection. That second set is intentionally NOT derived from
/// [hits]' own collectionNames (hits only ever covers available
/// products, since search shouldn't surface something a customer can't
/// actually order): a collection whose one product is temporarily out
/// of stock must still count the store as having used the collections
/// tool, same as the website's stores.astro, which checks
/// store_collection_items row existence directly with no availability
/// filter at all.
class ProductCatalogIndex {
  final List<ProductSearchHit> hits;
  final Set<String> storesWithCollection;

  ProductCatalogIndex({required this.hits, required this.storesWithCollection});

  static final empty = ProductCatalogIndex(hits: const [], storesWithCollection: const {});

  factory ProductCatalogIndex.fromJson(Map<String, dynamic> j) => ProductCatalogIndex(
        hits: ((j['hits'] as List?) ?? []).map((h) => ProductSearchHit.fromJson(h as Map<String, dynamic>)).toList(),
        storesWithCollection: ((j['stores_with_collection'] as List?) ?? []).map((e) => e as String).toSet(),
      );

  Map<String, dynamic> toJson() => {
        'hits': hits.map((h) => h.toJson()).toList(),
        'stores_with_collection': storesWithCollection.toList(),
      };
}

/// get_store_merchandising(store_id)'s full result — featured products
/// plus every collection, each with its own product list.
class StoreMerchandising {
  final List<ProductRow> featured;
  final List<StoreCollectionRow> collections;
  StoreMerchandising({required this.featured, required this.collections});

  static final empty = StoreMerchandising(featured: const [], collections: const []);

  factory StoreMerchandising.fromJson(Map<String, dynamic> j) => StoreMerchandising(
        featured: ((j['featured'] as List?) ?? [])
            .map((p) => ProductRow.fromJson(p as Map<String, dynamic>))
            .toList(),
        collections: ((j['collections'] as List?) ?? [])
            .map((c) => StoreCollectionRow.fromJson(c as Map<String, dynamic>))
            .toList(),
      );
}
