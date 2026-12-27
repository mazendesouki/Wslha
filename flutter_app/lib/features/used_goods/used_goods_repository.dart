import 'dart:convert';
import 'package:http/http.dart' as http;
import '../../core/api_session.dart';
import '../../core/supabase_client.dart';
import 'used_goods_models.dart';

/// Repository for the new used-goods marketplace (Phase 6) — mirrors
/// src/utils/usedMarketApi.ts. Public browse/detail/seller reads go
/// straight to Supabase (same anon key + RLS the website's public reads
/// use); anything that identifies a specific customer/seller goes
/// through the token-verified /api/used-goods/* routes via [ApiSession]
/// — never a direct RPC call with a locally-known phone. Every
/// identity-bearing marketplace_* RPC has EXECUTE revoked from
/// anon/authenticated (security-313), so there's deliberately no
/// RPC-fallback path here: with no signed-in session these methods
/// just return null/false/empty, same as the website.
class UsedGoodsRepository {
  static const _productCols =
      'id,seller_phone,category_id,title,description,brand,model,condition,price,compare_at_price,quantity,city,area,defects,repair_history,video_url,delivery_methods,status,views,favorites_count,is_featured,created_at';
  static const _sellerCols = 'id,seller_phone,seller_type,display_name,bio,avatar_url,city,area,contact_phone,is_verified,rating,reviews,status';
  static const _liveStatuses = ['approved', 'sold_out'];

  // ───────────────────────── browse / detail / seller (public) ─────────────────────────

  Future<List<UsedCategory>> fetchCategories() async {
    final rows = await sb.from('marketplace_categories').select('id,name_ar,name_en,icon').eq('is_active', true).order('sort_order');
    return (rows as List).map((r) => UsedCategory.fromJson(r as Map<String, dynamic>)).toList();
  }

  Future<List<UsedProduct>> fetchProducts({String? categoryId, String? search}) async {
    var query = sb.from('marketplace_products').select(_productCols).inFilter('status', _liveStatuses);
    if (categoryId != null && categoryId != 'all') query = query.eq('category_id', categoryId);
    final rows = await query.order('created_at', ascending: false).limit(200);
    var items = (rows as List).map((r) => UsedProduct.fromJson(r as Map<String, dynamic>)).toList();
    if (search != null && search.trim().isNotEmpty) {
      final q = search.trim().toLowerCase();
      items = items.where((p) => p.title.toLowerCase().contains(q) || (p.description ?? '').toLowerCase().contains(q)).toList();
    }
    return items;
  }

  Future<UsedProduct?> fetchProduct(String id) async {
    final rows = await sb.from('marketplace_products').select(_productCols).eq('id', id).limit(1);
    if ((rows as List).isEmpty) return null;
    return UsedProduct.fromJson(rows.first as Map<String, dynamic>);
  }

  Future<List<String>> fetchProductImages(String productId) async {
    final rows = await sb.from('marketplace_product_images').select('image_url').eq('product_id', productId).order('sort_order');
    return (rows as List).map((r) => (r as Map<String, dynamic>)['image_url'] as String).toList();
  }

  Future<List<Map<String, String>>> fetchProductAttributes(String productId) async {
    final rows = await sb.from('marketplace_product_attributes').select('attr_key,attr_value').eq('product_id', productId).order('sort_order');
    return (rows as List).map((r) {
      final m = r as Map<String, dynamic>;
      return {'key': m['attr_key'] as String? ?? '', 'value': m['attr_value'] as String? ?? ''};
    }).toList();
  }

  Future<List<UsedQuestion>> fetchProductQuestions(String productId) async {
    final rows = await sb
        .from('marketplace_questions')
        .select('id,question,answer,created_at')
        .eq('product_id', productId)
        .order('created_at', ascending: false);
    return (rows as List).map((r) => UsedQuestion.fromJson(r as Map<String, dynamic>)).toList();
  }

  Future<UsedSeller?> fetchSeller(String phone) async {
    final rows = await sb.from('marketplace_sellers').select(_sellerCols).eq('seller_phone', phone).limit(1);
    if ((rows as List).isEmpty) return null;
    return UsedSeller.fromJson(rows.first as Map<String, dynamic>);
  }

  Future<List<UsedProduct>> fetchSellerProducts(String phone) async {
    final rows = await sb
        .from('marketplace_products')
        .select(_productCols)
        .eq('seller_phone', phone)
        .inFilter('status', _liveStatuses)
        .order('created_at', ascending: false);
    return (rows as List).map((r) => UsedProduct.fromJson(r as Map<String, dynamic>)).toList();
  }

  /// Best-effort, non-critical — same as the website's incrementViews().
  Future<void> incrementViews(String productId) async {
    try {
      await sb.rpc('marketplace_increment_product_views', params: {'p_product_id': productId});
    } catch (_) {}
  }

  // ───────────────────────── customer actions (verified) ─────────────────────────

  Future<({bool isFavorited, bool isFollowing})> myInteractions({String? productId, String? sellerPhone}) async {
    final r = await ApiSession.postJson('/api/used-goods/my-interactions', {
      if (productId != null) 'product_id': productId,
      if (sellerPhone != null) 'seller_phone': sellerPhone,
    });
    return (isFavorited: r?['is_favorited'] as bool? ?? false, isFollowing: r?['is_following'] as bool? ?? false);
  }

  Future<bool?> toggleFavorite(String productId) async {
    final r = await ApiSession.postJson('/api/used-goods/toggle-favorite', {'product_id': productId});
    return r?['favorited'] as bool?;
  }

  Future<bool?> toggleFollow(String sellerPhone) async {
    final r = await ApiSession.postJson('/api/used-goods/toggle-follow', {'seller_phone': sellerPhone});
    return r?['following'] as bool?;
  }

  Future<bool> makeOffer(String productId, num offerPrice, {String? message}) async {
    final r = await ApiSession.postJson('/api/used-goods/make-offer', {
      'product_id': productId,
      'offer_price': offerPrice,
      if (message != null && message.isNotEmpty) 'message': message,
    });
    return r != null;
  }

  Future<bool> askQuestion(String productId, String question) async {
    final r = await ApiSession.postJson('/api/used-goods/ask-question', {'product_id': productId, 'question': question});
    return r != null;
  }

  Future<bool> reportProduct(String productId, String reason) async {
    final r = await ApiSession.postJson('/api/used-goods/report-product', {'product_id': productId, 'reason': reason});
    return r != null;
  }

  // ───────────────────────── cart ─────────────────────────

  Future<List<UsedCartLine>> getCart() async {
    final r = await ApiSession.postJson('/api/used-goods/cart-get', {});
    final items = r?['items'] as List?;
    if (items == null) return [];
    return items.map((e) => UsedCartLine.fromJson(e as Map<String, dynamic>)).toList();
  }

  Future<bool> addToCart(String productId, int quantity, String deliveryMethod) async {
    final r = await ApiSession.postJson('/api/used-goods/cart-add', {
      'product_id': productId,
      'quantity': quantity,
      'delivery_method': deliveryMethod,
    });
    return r != null;
  }

  Future<bool> removeFromCart(String productId) async {
    final r = await ApiSession.postJson('/api/used-goods/cart-remove', {'product_id': productId});
    return r != null;
  }

  // ───────────────────────── my orders (shipment status) ─────────────────────────

  Future<List<UsedMyOrder>> getMyOrders() async {
    final r = await ApiSession.postJson('/api/used-goods/my-orders', {});
    final orders = r?['orders'] as List?;
    if (orders == null) return [];
    return orders.map((e) => UsedMyOrder.fromJson(e as Map<String, dynamic>)).toList();
  }

  // ───────────────────────── checkout ─────────────────────────

  /// Unlike every other write above, this calls the API route directly
  /// instead of going through [ApiSession.postJson] — a failed checkout
  /// still carries a specific error code in its body (e.g.
  /// insufficient_wallet_balance) that the UI needs to show, and
  /// postJson discards the response body on any non-200 status. No
  /// token means no attempt at all (there's no RPC fallback for
  /// checkout even on the website — it's the one action where a stale
  /// pre-session-system login genuinely can't proceed).
  Future<UsedCheckoutOutcome> checkout({
    required String customerName,
    required String address,
    double? lat,
    double? lng,
    required String paymentMethod,
    required String clientRequestId,
  }) async {
    final token = await ApiSession.getValidAccessToken();
    if (token == null) return UsedCheckoutOutcome.failure('no_token');
    try {
      final res = await http
          .post(
            Uri.parse('$apiBaseUrl/api/used-goods/checkout'),
            headers: {'Authorization': 'Bearer $token', 'Content-Type': 'application/json'},
            body: jsonEncode({
              'customer_name': customerName,
              'delivery_address': address,
              'delivery_lat': lat,
              'delivery_lng': lng,
              'payment_method': paymentMethod,
              'client_request_id': clientRequestId,
            }),
          )
          .timeout(const Duration(seconds: 20));
      Map<String, dynamic> data = {};
      try {
        if (res.body.isNotEmpty) data = jsonDecode(res.body) as Map<String, dynamic>;
      } catch (_) {}
      if (res.statusCode != 200) return UsedCheckoutOutcome.failure(data['error'] as String? ?? 'checkout_failed');
      return UsedCheckoutOutcome.success(UsedCheckoutResult.fromJson(data['order'] as Map<String, dynamic>));
    } catch (_) {
      return UsedCheckoutOutcome.failure('network_error');
    }
  }
}
