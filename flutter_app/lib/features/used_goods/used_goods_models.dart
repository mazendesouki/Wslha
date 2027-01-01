/// وصّلها — سوق المستعمل الجديد (Phase 6, customer app). Mirrors
/// src/utils/usedMarketApi.ts's interfaces — same marketplace_* schema
/// (db/security-305..313) and /api/used-goods/* routes the website
/// (Phase 5) talks to. Deliberately separate from marketplace_models.dart
/// (the old classifieds feature, left untouched).
class UsedCategory {
  final String id;
  final String nameAr;
  final String nameEn;
  final String? icon;

  UsedCategory({required this.id, required this.nameAr, required this.nameEn, this.icon});

  factory UsedCategory.fromJson(Map<String, dynamic> j) => UsedCategory(
        id: j['id'] as String,
        nameAr: j['name_ar'] as String? ?? '',
        nameEn: j['name_en'] as String? ?? '',
        icon: j['icon'] as String?,
      );
}

class UsedProduct {
  final String id;
  final String sellerPhone;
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
  final int views;
  final int favoritesCount;
  final bool isFeatured;
  final String? createdAt;

  UsedProduct({
    required this.id,
    required this.sellerPhone,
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
    required this.views,
    required this.favoritesCount,
    required this.isFeatured,
    this.createdAt,
  });

  factory UsedProduct.fromJson(Map<String, dynamic> j) => UsedProduct(
        id: j['id'] as String,
        sellerPhone: j['seller_phone'] as String? ?? '',
        categoryId: j['category_id'] as String?,
        title: j['title'] as String? ?? '',
        description: j['description'] as String?,
        brand: j['brand'] as String?,
        model: j['model'] as String?,
        condition: j['condition'] as String? ?? 'used_good',
        price: (j['price'] as num?) ?? 0,
        compareAtPrice: j['compare_at_price'] as num?,
        quantity: (j['quantity'] as num?)?.toInt() ?? 1,
        city: j['city'] as String?,
        area: j['area'] as String?,
        defects: j['defects'] as String?,
        repairHistory: j['repair_history'] as String?,
        videoUrl: j['video_url'] as String?,
        deliveryMethods: ((j['delivery_methods'] as List?) ?? []).map((e) => e.toString()).toList(),
        status: j['status'] as String? ?? 'approved',
        views: (j['views'] as num?)?.toInt() ?? 0,
        favoritesCount: (j['favorites_count'] as num?)?.toInt() ?? 0,
        isFeatured: j['is_featured'] as bool? ?? false,
        createdAt: j['created_at'] as String?,
      );
}

class UsedSeller {
  final String id;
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
  final bool isVerified;
  final num rating;
  final int reviews;
  final String status;

  UsedSeller({
    required this.id,
    required this.sellerPhone,
    required this.sellerType,
    required this.displayName,
    this.bio,
    this.avatarUrl,
    this.city,
    this.area,
    this.contactPhone,
    required this.isVerified,
    required this.rating,
    required this.reviews,
    required this.status,
  });

  factory UsedSeller.fromJson(Map<String, dynamic> j) => UsedSeller(
        id: j['id'] as String,
        sellerPhone: j['seller_phone'] as String? ?? '',
        sellerType: j['seller_type'] as String? ?? 'individual',
        displayName: j['display_name'] as String? ?? '',
        bio: j['bio'] as String?,
        avatarUrl: j['avatar_url'] as String?,
        city: j['city'] as String?,
        area: j['area'] as String?,
        contactPhone: j['contact_phone'] as String?,
        isVerified: j['is_verified'] as bool? ?? false,
        rating: (j['rating'] as num?) ?? 0,
        reviews: (j['reviews'] as num?)?.toInt() ?? 0,
        status: j['status'] as String? ?? 'active',
      );
}

class UsedQuestion {
  final String id;
  final String question;
  final String? answer;
  final String createdAt;

  UsedQuestion({required this.id, required this.question, this.answer, required this.createdAt});

  factory UsedQuestion.fromJson(Map<String, dynamic> j) => UsedQuestion(
        id: j['id'] as String,
        question: j['question'] as String? ?? '',
        answer: j['answer'] as String?,
        createdAt: j['created_at'] as String? ?? '',
      );
}

class UsedCartLine {
  final String productId;
  final String title;
  final String? imageUrl;
  final num unitPrice;
  final int quantity;
  final String deliveryMethod; // wslha | seller
  final String sellerPhone;
  final String sellerName;
  final int maxQuantity;
  final bool isAvailable;

  UsedCartLine({
    required this.productId,
    required this.title,
    this.imageUrl,
    required this.unitPrice,
    required this.quantity,
    required this.deliveryMethod,
    required this.sellerPhone,
    required this.sellerName,
    required this.maxQuantity,
    required this.isAvailable,
  });

  num get lineTotal => unitPrice * quantity;

  factory UsedCartLine.fromJson(Map<String, dynamic> j) => UsedCartLine(
        productId: j['product_id'] as String,
        title: j['title'] as String? ?? '',
        imageUrl: j['image_url'] as String?,
        unitPrice: (j['unit_price'] as num?) ?? 0,
        quantity: (j['quantity'] as num?)?.toInt() ?? 1,
        deliveryMethod: j['delivery_method'] as String? ?? 'wslha',
        sellerPhone: j['seller_phone'] as String? ?? '',
        sellerName: j['seller_name'] as String? ?? '',
        maxQuantity: (j['max_quantity'] as num?)?.toInt() ?? 1,
        isAvailable: j['is_available'] as bool? ?? true,
      );
}

class UsedCheckoutResult {
  final String id;
  final num subtotal;
  final num deliveryTotal;
  final num serviceFee;
  final num grandTotal;
  final String paymentMethod;
  final String paymentStatus;
  final String status;

  UsedCheckoutResult({
    required this.id,
    required this.subtotal,
    required this.deliveryTotal,
    required this.serviceFee,
    required this.grandTotal,
    required this.paymentMethod,
    required this.paymentStatus,
    required this.status,
  });

  factory UsedCheckoutResult.fromJson(Map<String, dynamic> j) => UsedCheckoutResult(
        id: j['id'] as String,
        subtotal: (j['subtotal'] as num?) ?? 0,
        deliveryTotal: (j['delivery_total'] as num?) ?? 0,
        serviceFee: (j['service_fee'] as num?) ?? 0,
        grandTotal: (j['grand_total'] as num?) ?? 0,
        paymentMethod: j['payment_method'] as String? ?? '',
        paymentStatus: j['payment_status'] as String? ?? '',
        status: j['status'] as String? ?? '',
      );
}

/// Result of a checkout attempt — mirrors usedMarketApi.ts's checkout()
/// discriminated-union return shape (ok:true/order or ok:false/error).
class UsedCheckoutOutcome {
  final bool ok;
  final UsedCheckoutResult? order;
  final String? error;
  UsedCheckoutOutcome.success(this.order)
      : ok = true,
        error = null;
  UsedCheckoutOutcome.failure(this.error)
      : ok = false,
        order = null;
}

const usedGoodsConditions = <String, String>{
  'new': 'جديد',
  'like_new': 'كالجديد',
  'used_good': 'مستعمل بحالة جيدة',
  'used_fair': 'مستعمل - يحتاج صيانة',
  'for_parts': 'لقطع الغيار فقط',
};

/// One line item inside a [UsedMyOrder] — mirrors the "items" jsonb
/// array marketplace_my_orders() (security-323) returns per seller_order.
class UsedMyOrderItem {
  final String title;
  final int quantity;
  final num unitPrice;
  final num lineTotal;

  UsedMyOrderItem({required this.title, required this.quantity, required this.unitPrice, required this.lineTotal});

  factory UsedMyOrderItem.fromJson(Map<String, dynamic> j) => UsedMyOrderItem(
        title: j['title'] as String? ?? '',
        quantity: (j['quantity'] as num?)?.toInt() ?? 0,
        unitPrice: (j['unit_price'] as num?) ?? 0,
        lineTotal: (j['line_total'] as num?) ?? 0,
      );
}

/// A customer's own seller_order with a unified shipment status —
/// mirrors usedMarketApi.ts's MyOrder / marketplace_my_orders() RPC
/// (security-323). customerStatus is one of: pending_review,
/// in_progress, searching_driver, on_the_way, received, cancelled,
/// returned.
class UsedMyOrder {
  final String checkoutOrderId;
  final String sellerOrderId;
  final String sellerPhone;
  final String? sellerDisplayName;
  final String deliveryMethod; // wslha | seller
  final String fulfillmentStatus;
  final String customerStatus;
  final num subtotal;
  final num deliveryFee;
  final num total;
  final String? driverName;
  final String? driverPhone;
  final String? deliveryOtp;
  final List<UsedMyOrderItem> items;
  final String createdAt;

  UsedMyOrder({
    required this.checkoutOrderId,
    required this.sellerOrderId,
    required this.sellerPhone,
    this.sellerDisplayName,
    required this.deliveryMethod,
    required this.fulfillmentStatus,
    required this.customerStatus,
    required this.subtotal,
    required this.deliveryFee,
    required this.total,
    this.driverName,
    this.driverPhone,
    this.deliveryOtp,
    required this.items,
    required this.createdAt,
  });

  factory UsedMyOrder.fromJson(Map<String, dynamic> j) => UsedMyOrder(
        checkoutOrderId: j['checkout_order_id'] as String? ?? '',
        sellerOrderId: j['seller_order_id'] as String? ?? '',
        sellerPhone: j['seller_phone'] as String? ?? '',
        sellerDisplayName: j['seller_display_name'] as String?,
        deliveryMethod: j['delivery_method'] as String? ?? 'seller',
        fulfillmentStatus: j['fulfillment_status'] as String? ?? '',
        customerStatus: j['customer_status'] as String? ?? 'pending_review',
        subtotal: (j['subtotal'] as num?) ?? 0,
        deliveryFee: (j['delivery_fee'] as num?) ?? 0,
        total: (j['total'] as num?) ?? 0,
        driverName: j['driver_name'] as String?,
        driverPhone: j['driver_phone'] as String?,
        deliveryOtp: j['delivery_otp'] as String?,
        items: ((j['items'] as List?) ?? []).map((e) => UsedMyOrderItem.fromJson(e as Map<String, dynamic>)).toList(),
        createdAt: j['created_at'] as String? ?? '',
      );
}
