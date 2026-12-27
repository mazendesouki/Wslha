import '../../core/api_session.dart';
import 'used_goods_seller_models.dart';

/// وصّلها — سوق المستعمل: seller dashboard repository (native Flutter
/// counterpart of src/utils/usedMarketSellerApi.ts, Phase 7's web-only
/// precedent). Every call here is identity-bearing (acting as a seller),
/// so it goes straight through ApiSession's token-verified
/// /api/used-goods-seller/* routes — same null/false-on-no-session
/// contract as used_goods_repository.dart's checkout-side calls.
class UsedGoodsSellerRepository {
  Future<UsedSellerProfile?> myProfile() async {
    final r = await ApiSession.postJson('/api/used-goods-seller/profile', {});
    final seller = r?['seller'] as Map<String, dynamic>?;
    return seller == null ? null : UsedSellerProfile.fromJson(seller);
  }

  Future<UsedSellerProfile?> registerSeller({
    required String sellerType,
    required String displayName,
    String? bio,
    String? avatarUrl,
    String? city,
    String? area,
    String? contactPhone,
    String? legalEntityName,
    String? commercialRegistrationNumber,
    String? taxId,
  }) async {
    final r = await ApiSession.postJson('/api/used-goods-seller/register', {
      'seller_type': sellerType,
      'display_name': displayName,
      if (bio != null) 'bio': bio,
      if (avatarUrl != null) 'avatar_url': avatarUrl,
      if (city != null) 'city': city,
      if (area != null) 'area': area,
      if (contactPhone != null) 'contact_phone': contactPhone,
      if (legalEntityName != null) 'legal_entity_name': legalEntityName,
      if (commercialRegistrationNumber != null) 'commercial_registration_number': commercialRegistrationNumber,
      if (taxId != null) 'tax_id': taxId,
    });
    final seller = r?['seller'] as Map<String, dynamic>?;
    return seller == null ? null : UsedSellerProfile.fromJson(seller);
  }

  Future<UsedSellerStats?> dashboardStats() async {
    final r = await ApiSession.postJson('/api/used-goods-seller/stats', {});
    final stats = r?['stats'] as Map<String, dynamic>?;
    return stats == null ? null : UsedSellerStats.fromJson(stats);
  }

  /// Uploads one product photo to the 'marketplace-uploads' bucket via the
  /// seller upload proxy; returns its public URL, or null on failure/no
  /// session (same contract as web's uploadSellerFile('product', file)).
  Future<String?> uploadProductImage(List<int> bytes, String filename) async {
    final r = await ApiSession.postMultipart('/api/used-goods-seller/upload', {'kind': 'product'}, 'file', bytes, filename);
    return r?['url'] as String?;
  }

  Future<List<UsedMyProduct>> myProducts() async {
    final r = await ApiSession.postJson('/api/used-goods-seller/products-mine', {});
    final products = r?['products'] as List?;
    if (products == null) return [];
    return products.map((e) => UsedMyProduct.fromJson(e as Map<String, dynamic>)).toList();
  }

  Future<UsedMyProductDetail?> productDetail(String productId) async {
    final r = await ApiSession.postJson('/api/used-goods-seller/product-detail', {'product_id': productId});
    final product = r?['product'] as Map<String, dynamic>?;
    return product == null ? null : UsedMyProductDetail.fromJson(product);
  }

  /// Returns (ok, error) — error is one of 'seller_not_registered',
  /// 'seller_not_active', 'service_unavailable', 'merchant_not_verified',
  /// 'network_error', or null on success, matching
  /// usedMarketSellerApi.ts's createProduct().
  Future<(bool ok, String? error, String? productId)> createProduct({
    required String categoryId,
    required String title,
    required String condition,
    required num price,
    String? description,
    String? brand,
    String? model,
    num? compareAtPrice,
    int? quantity,
    String? city,
    String? area,
    String? defects,
    String? repairHistory,
    List<String>? deliveryMethods,
    List<UsedProductImage>? images,
    List<UsedProductAttribute>? attributes,
    bool saveAsDraft = false,
  }) async {
    final r = await ApiSession.postJson('/api/used-goods-seller/product-create', {
      'category_id': categoryId,
      'title': title,
      'condition': condition,
      'price': price,
      if (description != null) 'description': description,
      if (brand != null) 'brand': brand,
      if (model != null) 'model': model,
      if (compareAtPrice != null) 'compare_at_price': compareAtPrice,
      if (quantity != null) 'quantity': quantity,
      if (city != null) 'city': city,
      if (area != null) 'area': area,
      if (defects != null) 'defects': defects,
      if (repairHistory != null) 'repair_history': repairHistory,
      if (deliveryMethods != null) 'delivery_methods': deliveryMethods,
      if (images != null) 'images': images.map((e) => e.toJson()).toList(),
      if (attributes != null) 'attributes': attributes.map((e) => e.toJson()).toList(),
      'save_as_draft': saveAsDraft,
    });
    if (r == null) return (false, 'network_error', null);
    if (r['error'] != null) return (false, r['error'] as String, null);
    final product = r['product'] as Map<String, dynamic>?;
    return (true, null, product?['id'] as String?);
  }

  Future<bool> updateProduct(String productId, {
    String? categoryId,
    String? title,
    String? description,
    String? brand,
    String? model,
    String? condition,
    num? price,
    num? compareAtPrice,
    String? defects,
    String? repairHistory,
    List<String>? deliveryMethods,
  }) async {
    final r = await ApiSession.postJson('/api/used-goods-seller/product-update', {
      'product_id': productId,
      if (categoryId != null) 'category_id': categoryId,
      if (title != null) 'title': title,
      if (description != null) 'description': description,
      if (brand != null) 'brand': brand,
      if (model != null) 'model': model,
      if (condition != null) 'condition': condition,
      if (price != null) 'price': price,
      if (compareAtPrice != null) 'compare_at_price': compareAtPrice,
      if (defects != null) 'defects': defects,
      if (repairHistory != null) 'repair_history': repairHistory,
      if (deliveryMethods != null) 'delivery_methods': deliveryMethods,
    });
    return r?['ok'] == true;
  }

  Future<(bool ok, String? error)> submitProductForReview(String productId) async {
    final r = await ApiSession.postJson('/api/used-goods-seller/product-submit-review', {'product_id': productId});
    if (r == null) return (false, 'network_error');
    if (r['error'] != null) return (false, r['error'] as String);
    return (r['ok'] == true, null);
  }

  Future<bool> setProductQuantity(String productId, int quantity) async {
    final r = await ApiSession.postJson('/api/used-goods-seller/product-set-quantity', {'product_id': productId, 'quantity': quantity});
    return r?['ok'] == true;
  }

  Future<bool> setProductImages(String productId, List<UsedProductImage> images) async {
    final r = await ApiSession.postJson('/api/used-goods-seller/product-set-images', {
      'product_id': productId,
      'images': images.map((e) => e.toJson()).toList(),
    });
    return r?['ok'] == true;
  }

  Future<bool> archiveProduct(String productId) async {
    final r = await ApiSession.postJson('/api/used-goods-seller/product-archive', {'product_id': productId});
    return r?['ok'] == true;
  }
}
