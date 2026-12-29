// وصّلها — سوق المستعمل: seller dashboard models, mirroring
// src/utils/usedMarketSellerApi.ts's TypeScript interfaces 1:1 (Phase 7
// web precedent) so the Flutter seller screens read the exact same
// /api/used-goods-seller/* response shapes.

class UsedSellerProfile {
  final String sellerPhone;
  final String sellerType; // individual | commercial
  final String displayName;
  final String? bio;
  final String? avatarUrl;
  final String? city;
  final String? area;
  // Separate from sellerPhone (the account's own login phone, never shown
  // to customers) — an optional public contact number for the shop.
  final String? contactPhone;
  // Commercial-only business identity (null for individual sellers —
  // those already have everything the marketplace needs on their own
  // accounts row: name/phone/email/national_id, required since signup).
  final String? legalEntityName;
  final String? commercialRegistrationNumber;
  final String? taxId;
  final bool isVerified;
  final String verificationStatus; // unverified | pending | verified | rejected
  final num rating;
  final int reviews;
  final String status; // active | suspended | banned

  UsedSellerProfile({
    required this.sellerPhone,
    required this.sellerType,
    required this.displayName,
    this.bio,
    this.avatarUrl,
    this.city,
    this.area,
    this.contactPhone,
    this.legalEntityName,
    this.commercialRegistrationNumber,
    this.taxId,
    required this.isVerified,
    required this.verificationStatus,
    required this.rating,
    required this.reviews,
    required this.status,
  });

  factory UsedSellerProfile.fromJson(Map<String, dynamic> j) => UsedSellerProfile(
        sellerPhone: j['seller_phone'] as String? ?? '',
        sellerType: j['seller_type'] as String? ?? 'individual',
        displayName: j['display_name'] as String? ?? '',
        bio: j['bio'] as String?,
        avatarUrl: j['avatar_url'] as String?,
        city: j['city'] as String?,
        area: j['area'] as String?,
        contactPhone: j['contact_phone'] as String?,
        legalEntityName: j['legal_entity_name'] as String?,
        commercialRegistrationNumber: j['commercial_registration_number'] as String?,
        taxId: j['tax_id'] as String?,
        isVerified: j['is_verified'] as bool? ?? false,
        verificationStatus: j['verification_status'] as String? ?? 'unverified',
        rating: (j['rating'] as num?) ?? 0,
        reviews: (j['reviews'] as num?)?.toInt() ?? 0,
        status: j['status'] as String? ?? 'active',
      );
}

class UsedSellerStats {
  final int activeProducts;
  final int pendingProducts;
  final int draftProducts;
  final int pendingOrders;
  final int pendingOffers;
  final int openQuestions;
  final num walletBalance;
  final num lifetimeSales;

  UsedSellerStats({
    required this.activeProducts,
    required this.pendingProducts,
    required this.draftProducts,
    required this.pendingOrders,
    required this.pendingOffers,
    required this.openQuestions,
    required this.walletBalance,
    required this.lifetimeSales,
  });

  factory UsedSellerStats.fromJson(Map<String, dynamic> j) => UsedSellerStats(
        activeProducts: (j['active_products'] as num?)?.toInt() ?? 0,
        pendingProducts: (j['pending_products'] as num?)?.toInt() ?? 0,
        draftProducts: (j['draft_products'] as num?)?.toInt() ?? 0,
        pendingOrders: (j['pending_orders'] as num?)?.toInt() ?? 0,
        pendingOffers: (j['pending_offers'] as num?)?.toInt() ?? 0,
        openQuestions: (j['open_questions'] as num?)?.toInt() ?? 0,
        walletBalance: (j['wallet_balance'] as num?) ?? 0,
        lifetimeSales: (j['lifetime_sales'] as num?) ?? 0,
      );
}

class UsedMyProduct {
  final String id;
  final String? categoryId;
  final String title;
  final String condition;
  final num price;
  final num? compareAtPrice;
  final int quantity;
  final String status;
  final String? rejectionReason;
  final String? adminNote;
  final int views;
  final int favoritesCount;
  final String? coverImage;

  UsedMyProduct({
    required this.id,
    this.categoryId,
    required this.title,
    required this.condition,
    required this.price,
    this.compareAtPrice,
    required this.quantity,
    required this.status,
    this.rejectionReason,
    this.adminNote,
    required this.views,
    required this.favoritesCount,
    this.coverImage,
  });

  factory UsedMyProduct.fromJson(Map<String, dynamic> j) => UsedMyProduct(
        id: j['id'] as String,
        categoryId: j['category_id'] as String?,
        title: j['title'] as String? ?? '',
        condition: j['condition'] as String? ?? 'used_good',
        price: (j['price'] as num?) ?? 0,
        compareAtPrice: j['compare_at_price'] as num?,
        quantity: (j['quantity'] as num?)?.toInt() ?? 0,
        status: j['status'] as String? ?? 'draft',
        rejectionReason: j['rejection_reason'] as String?,
        adminNote: j['admin_note'] as String?,
        views: (j['views'] as num?)?.toInt() ?? 0,
        favoritesCount: (j['favorites_count'] as num?)?.toInt() ?? 0,
        coverImage: j['cover_image'] as String?,
      );
}

class UsedProductImage {
  final String url;
  UsedProductImage(this.url);
  factory UsedProductImage.fromJson(Map<String, dynamic> j) => UsedProductImage(j['url'] as String? ?? '');
  Map<String, dynamic> toJson() => {'url': url};
}

class UsedProductAttribute {
  final String key;
  final String value;
  UsedProductAttribute(this.key, this.value);
  factory UsedProductAttribute.fromJson(Map<String, dynamic> j) => UsedProductAttribute(j['key'] as String? ?? '', j['value'] as String? ?? '');
  Map<String, dynamic> toJson() => {'key': key, 'value': value};
}

class UsedMyProductDetail {
  final String id;
  final String? categoryId;
  final String title;
  final String? description;
  final String? brand;
  final String? model;
  final String condition;
  final num price;
  final num? compareAtPrice;
  final int quantity;
  final String? city;
  final String? area;
  final String? defects;
  final String? repairHistory;
  final String? videoUrl;
  final List<String> deliveryMethods;
  final String status;
  final String? rejectionReason;
  final String? adminNote;
  final List<UsedProductImage> images;
  final List<UsedProductAttribute> attributes;

  UsedMyProductDetail({
    required this.id,
    this.categoryId,
    required this.title,
    this.description,
    this.brand,
    this.model,
    required this.condition,
    required this.price,
    this.compareAtPrice,
    required this.quantity,
    this.city,
    this.area,
    this.defects,
    this.repairHistory,
    this.videoUrl,
    required this.deliveryMethods,
    required this.status,
    this.rejectionReason,
    this.adminNote,
    required this.images,
    required this.attributes,
  });

  factory UsedMyProductDetail.fromJson(Map<String, dynamic> j) => UsedMyProductDetail(
        id: j['id'] as String,
        categoryId: j['category_id'] as String?,
        title: j['title'] as String? ?? '',
        description: j['description'] as String?,
        brand: j['brand'] as String?,
        model: j['model'] as String?,
        condition: j['condition'] as String? ?? 'used_good',
        price: (j['price'] as num?) ?? 0,
        compareAtPrice: j['compare_at_price'] as num?,
        quantity: (j['quantity'] as num?)?.toInt() ?? 0,
        city: j['city'] as String?,
        area: j['area'] as String?,
        defects: j['defects'] as String?,
        repairHistory: j['repair_history'] as String?,
        videoUrl: j['video_url'] as String?,
        deliveryMethods: ((j['delivery_methods'] as List?) ?? const []).map((e) => e as String).toList(),
        status: j['status'] as String? ?? 'draft',
        rejectionReason: j['rejection_reason'] as String?,
        adminNote: j['admin_note'] as String?,
        images: ((j['images'] as List?) ?? const []).map((e) => UsedProductImage.fromJson(e as Map<String, dynamic>)).toList(),
        attributes: ((j['attributes'] as List?) ?? const []).map((e) => UsedProductAttribute.fromJson(e as Map<String, dynamic>)).toList(),
      );
}

const usedGoodsSellerStatusLabels = <String, String>{
  'draft': 'مسودة',
  'submitted': 'قيد المراجعة',
  'under_review': 'قيد المراجعة',
  'approved': 'منشور',
  'sold_out': 'نفدت الكمية',
  'rejected': 'مرفوض',
  'changes_requested': 'يحتاج تعديل',
  'suspended': 'موقوف',
  'archived': 'مؤرشف',
};
