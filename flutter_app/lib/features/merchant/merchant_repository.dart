import '../../core/api_session.dart';
import '../../core/error_messages.dart';
import '../../core/supabase_client.dart';

/// Same stores/orders tables merchant-dashboard.astro reads/writes.
class MerchantRepository {
  // db/security-243 — stores.owner_phone/wallet_numbers lost their anon
  // SELECT grant (column-level lockdown), so a raw filtered select here no
  // longer works at all; get_my_store() does the same ownership lookup
  // server-side instead.
  Future<Map<String, dynamic>?> getStoreForOwner(String ownerPhone) async {
    // 15s timeout -- see error_messages.dart's withConnectivityRetry doc
    // comment for why: MerchantHomeScreen's initState() sets _loading =
    // true before this await and only flips it back off in the .then()
    // callback, so a hung (not failed) connection here left the screen
    // spinning forever.
    final rows = await sb.rpc('get_my_store', params: {'p_merchant_phone': ownerPhone}).timeout(const Duration(seconds: 15));
    if (rows is! List || rows.isEmpty) return null;
    return Map<String, dynamic>.from(rows.first as Map);
  }

  // db/security-244 — orders lost its open SELECT grant; get_my_store_orders
  // does the same store-ownership check server-side instead.
  Future<List<Map<String, dynamic>>> getOrders(String merchantPhone, String storeId) async {
    final rows = await sb.rpc('get_my_store_orders', params: {
      'p_merchant_phone': merchantPhone, 'p_store_id': storeId, 'p_limit': 100,
    });
    return List<Map<String, dynamic>>.from(rows as List);
  }

  // db/security-244 — orders lost its open SELECT grant, so a raw
  // .stream() subscription (which needs table-level SELECT to replicate
  // changes) no longer works. Short-interval polling via get_my_store_orders
  // instead — the same pattern driver-dashboard.astro's dispatch board
  // (pollRides/pollOrders) already uses for comparable live-board data.
  Stream<List<Map<String, dynamic>>> watchOrders(String merchantPhone, String storeId) async* {
    while (true) {
      try {
        yield await getOrders(merchantPhone, storeId);
      } catch (_) {}
      await Future.delayed(const Duration(seconds: 4));
    }
  }

  /// Same realtime mechanism as watchOrders above, for the store row
  /// itself — so an open/closed change made on the web dashboard (or from
  /// another device) shows up here immediately instead of only after this
  /// screen happens to refetch (app relaunch, reopening settings).
  Stream<List<Map<String, dynamic>>> watchStore(String storeId) {
    return sb.from('stores').stream(primaryKey: ['id']).eq('id', storeId);
  }

  /// Past orders only (delivered/rejected) for the dedicated history
  /// screen — same table/columns as getOrders, just a wider limit since
  /// this is a deliberate "browse the past" view rather than the live
  /// kitchen board.
  Future<List<Map<String, dynamic>>> getOrderHistory(String merchantPhone, String storeId, {int limit = 200}) async {
    // 15s timeout -- see error_messages.dart's withConnectivityRetry doc
    // comment for why: MerchantOrderHistoryScreen's FutureBuilder blocks on
    // this (initState() + RefreshIndicator pull-to-refresh both reassign
    // _future from here), so a hung connection left it spinning forever.
    final rows = await sb.rpc('get_my_store_orders', params: {
      'p_merchant_phone': merchantPhone, 'p_store_id': storeId,
      'p_statuses': ['delivered', 'rejected', 'cancelled'], 'p_limit': limit,
    }).timeout(const Duration(seconds: 15));
    return List<Map<String, dynamic>>.from(rows as List);
  }

  // merchant_accept_order/merchant_reject_order (security-48) verify the
  // caller's phone actually owns this order's store server-side — a raw
  // table UPDATE would let anyone accept/reject any store's orders. IDOR
  // fix Phase 2: /api/orders/merchant-accept|merchant-reject resolve that
  // phone from the signed session token instead of trusting whatever the
  // client sends, same proxy-first, RPC-fallback pattern as
  // wallet_repository.dart. Still wrapped in withConnectivityRetry
  // (core/error_messages.dart) for the RPC fallback path — accepting/
  // rejecting an order is a single-shot, time-sensitive action (same class
  // of bug as driver_repository.dart's go-online call: a dropped/reset
  // socket failed the whole action with no retry).
  Future<void> acceptOrder(String orderId, String merchantPhone, {int? prepMinutes}) async {
    final data = await ApiSession.postRaw('/api/orders/merchant-accept', {
      'order_id': orderId,
      if (prepMinutes != null) 'prep_minutes': prepMinutes,
    });
    if (data != null) return;
    await withConnectivityRetry(() => sb.rpc('merchant_accept_order', params: {
          'p_order_id': orderId,
          'p_merchant_phone': merchantPhone,
          'p_prep_minutes': ?prepMinutes,
        }));
  }

  Future<void> rejectOrder(String orderId, String merchantPhone) async {
    final data = await ApiSession.postRaw('/api/orders/merchant-reject', {'order_id': orderId});
    if (data != null) return;
    await withConnectivityRetry(() => sb.rpc('merchant_reject_order', params: {
          'p_order_id': orderId,
          'p_merchant_phone': merchantPhone,
        }));
  }

  /// Unlike rejectOrder (only ever 'pending'/'preparing'), this works from
  /// 'on_the_way' too — backing out of an order after a driver's already
  /// been dispatched, which previously had no path at all (db/security-230).
  /// Sets status to the existing, already-UI-supported 'cancelled' value
  /// rather than reusing 'rejected', since the driver/customer apps already
  /// distinguish the two (orders_screen.dart/driver_orders_screen.dart's
  /// status colors and cancelled-filter sets predate this RPC and were
  /// simply never reachable until now).
  Future<void> cancelOrder(String orderId, String merchantPhone, {String? reason}) async {
    final data = await ApiSession.postRaw('/api/orders/merchant-cancel', {
      'order_id': orderId,
      if (reason != null) 'reason': reason,
    });
    if (data != null) return;
    await withConnectivityRetry(() => sb.rpc('merchant_cancel_order', params: {
          'p_order_id': orderId,
          'p_merchant_phone': merchantPhone,
          'p_reason': ?reason,
        }));
  }

  /// Store-profile self-edit — `stores` no longer allows a direct client
  /// UPDATE at all (it used to be wide open to anyone, security-171);
  /// this now goes through merchant_update_store_settings, which verifies
  /// server-side that merchantPhone actually owns storeId before writing.
  Future<void> updateStoreInfo(
    String storeId,
    String merchantPhone, {
    String? name,
    String? tagline,
    bool? isOpen,
    num? deliveryFee,
    num? minOrder,
  }) async {
    if (isOpen != null) {
      await sb.rpc('merchant_set_store_open', params: {
        'p_merchant_phone': merchantPhone,
        'p_store_id': storeId,
        'p_open': isOpen,
      });
    }
    if (name != null || tagline != null || deliveryFee != null || minOrder != null) {
      await sb.rpc('merchant_update_store_settings', params: {
        'p_merchant_phone': merchantPhone,
        'p_store_id': storeId,
        if (name != null) 'p_name': name,
        if (tagline != null) 'p_tagline': tagline,
        if (deliveryFee != null) 'p_delivery_fee': deliveryFee,
        if (minOrder != null) 'p_min_order': minOrder,
      });
    }
  }

  /// Only valid while the order is still 'preparing' (db/security-231) —
  /// an item is fine to swap before a driver's dispatched, not after.
  /// timeoutMinutes is the merchant's own call per substitution (the
  /// merchant asked specifically for this, not a fixed platform default)
  /// — expire_pending_item_substitutions() auto-ships without the item
  /// if the customer never responds within it.
  Future<String> proposeItemSubstitution(
    String orderId,
    String merchantPhone,
    String itemProductId,
    List<String> suggestedProductIds, {
    int timeoutMinutes = 10,
    String? note,
  }) async {
    final id = await sb.rpc('merchant_propose_item_substitution', params: {
      'p_order_id': orderId,
      'p_merchant_phone': merchantPhone,
      'p_item_product_id': itemProductId,
      'p_suggested_product_ids': suggestedProductIds,
      'p_timeout_minutes': timeoutMinutes,
      'p_note': ?note,
    });
    return id as String;
  }

  /// db/security-232 — the merchant's own receiving numbers per wallet
  /// provider, shown to the customer at checkout once they pick "محفظة"
  /// as the payment method. A provider left out/blank here just doesn't
  /// show up as an option on the customer side.
  Future<void> setWalletNumbers(String storeId, String merchantPhone, Map<String, String> walletNumbers) async {
    await sb.rpc('merchant_set_wallet_numbers', params: {
      'p_merchant_phone': merchantPhone,
      'p_store_id': storeId,
      'p_wallet_numbers': walletNumbers,
    });
  }

  /// db/security-242 — stores.wallet_numbers is encrypted at rest now, so
  /// widget.store['wallet_numbers'] (from the plain select() above) is
  /// ciphertext; this decrypts it back for the merchant to edit their own
  /// numbers, ownership-gated the same way the setter is.
  Future<Map<String, String>> getWalletNumbers(String storeId, String merchantPhone) async {
    final result = await sb.rpc('merchant_get_wallet_numbers', params: {
      'p_merchant_phone': merchantPhone,
      'p_store_id': storeId,
    });
    if (result is! Map) return {};
    return result.map((k, v) => MapEntry(k.toString(), v.toString()));
  }
}
