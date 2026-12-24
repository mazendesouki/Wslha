/// Mirrors src/utils/storesApi.ts's StoreRow/SectionRow/ProductRow — same
/// `stores`/`menu_sections`/`products` tables the web store page and
/// merchant dashboard read/write.
class StoreRow {
  final String id;
  final String name;
  final String category;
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

  StoreRow({
    required this.id,
    required this.name,
    required this.category,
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
  });

  factory StoreRow.fromJson(Map<String, dynamic> j) => StoreRow(
        id: j['id'] as String,
        name: j['name'] as String? ?? '',
        category: j['category'] as String? ?? '',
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
