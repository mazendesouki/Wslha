import '../../core/api_session.dart';
import '../../core/supabase_client.dart';

/// Same wallets/wallet_transactions tables and RPCs wallet.astro uses —
/// the client never writes a balance directly, only calls these
/// security-definer RPCs (db/security-02-wallet.sql).
class WalletRepository {
  // get_my_wallet_balance (security-49) — direct SELECT on wallets is
  // closed since it had no filter and dumped every user's balance.
  // IDOR fix Phase 2: tries the token-verified /api/wallet/balance proxy
  // first, falling back to the direct RPC (same one the proxy itself
  // calls) if there's no session token yet — see core/api_session.dart.
  Future<double> getBalance(String phone) async {
    final data = await ApiSession.getJson('/api/wallet/balance');
    if (data != null) return (data['balance'] as num?)?.toDouble() ?? 0;
    // 15s timeout — see error_messages.dart's withConnectivityRetry doc
    // comment for why (a hung, not failed, sb.rpc() never throws, so
    // wallet_screen.dart's _loading would otherwise never clear).
    final result = await sb.rpc('get_my_wallet_balance', params: {'p_phone': phone}).timeout(const Duration(seconds: 15));
    return (result as num?)?.toDouble() ?? 0;
  }

  Future<List<Map<String, dynamic>>> getTransactions(String phone) async {
    // wallet_transactions SELECT is locked down (security-124) — only
    // the phone's own rows, via get_my_wallet_transactions. IDOR fix
    // Phase 2: same proxy-first, RPC-fallback pattern as getBalance.
    final data = await ApiSession.getJson('/api/wallet/transactions?limit=50');
    if (data != null) {
      final list = data['transactions'];
      if (list is List) return List<Map<String, dynamic>>.from(list);
    }
    // 15s timeout — see error_messages.dart's withConnectivityRetry doc
    // comment for why (otherwise wallet_transactions_screen.dart's
    // _loading never clears on a hung connection).
    final rows = await sb.rpc('get_my_wallet_transactions', params: {'p_phone': phone, 'p_limit': 50}).timeout(const Duration(seconds: 15));
    if (rows is! List) return [];
    return List<Map<String, dynamic>>.from(rows);
  }

  /// db/security-235 — driver-only financial dashboard: how much this
  /// driver earned this day/week/month/year, broken down by which service
  /// it came from (local/external/airport ride, store order, delivery
  /// order). get_driver_earnings_by_category does its own phone-variant
  /// (+20/0) matching server-side, same as get_driver_earnings_breakdown.
  Future<List<Map<String, dynamic>>> getEarningsByCategory(String phone, String period) async {
    // 15s timeout — see error_messages.dart's withConnectivityRetry doc
    // comment for why (otherwise earnings_stats_section.dart's
    // _statsLoading never clears on a hung connection).
    final rows = await sb.rpc('get_driver_earnings_by_category', params: {
      'p_driver_phone': phone,
      'p_period': period,
    }).timeout(const Duration(seconds: 15));
    if (rows is! List) return [];
    return List<Map<String, dynamic>>.from(rows);
  }

  /// db/security-92's get_driver_active_cash_reminders — amounts the
  /// company has flagged as owed back (e.g. cash collected on a trip that
  /// should've been handed over), not yet settled. No password needed —
  /// driver-scoped, read-only.
  Future<List<Map<String, dynamic>>> getActiveCashReminders(String phone) async {
    // 15s timeout — see error_messages.dart's withConnectivityRetry doc
    // comment for why (otherwise company_dues_screen.dart's _loading
    // never clears on a hung connection).
    final rows = await sb.rpc('get_driver_active_cash_reminders', params: {'p_driver_phone': phone}).timeout(const Duration(seconds: 15));
    if (rows is! List) return [];
    return List<Map<String, dynamic>>.from(rows);
  }

  /// db/security-239 — the full history (settled + unsettled), so the
  /// driver always has somewhere to see past dues and when they were paid,
  /// not just the active ones (which disappear once nothing is owed).
  Future<List<Map<String, dynamic>>> getCashRemindersHistory(String phone) async {
    // 15s timeout — see error_messages.dart's withConnectivityRetry doc
    // comment for why (same company_dues_screen.dart load as above).
    final rows = await sb.rpc('get_driver_cash_reminders_history', params: {'p_driver_phone': phone, 'p_limit': 50}).timeout(const Duration(seconds: 15));
    if (rows is! List) return [];
    return List<Map<String, dynamic>>.from(rows);
  }

  /// db/security-258 — the pay-now sheet used to only ever show the
  /// company's wallet numbers with no way to tell the system a transfer
  /// was actually sent; a driver could press through the whole flow and
  /// nothing was ever recorded, so admins had no idea to go check for it
  /// (reported live as "no confirmation appeared for review"). This marks
  /// the reminder as claimed and raises an admin_alerts row so it's
  /// actually visible — settlement itself still requires an admin to
  /// confirm the money really arrived (admin_settle_cash_reminder).
  /// Returns null on success, or an error code string
  /// ('not_found'/'already_settled'/other) to show the driver.
  Future<String?> claimCashReminderPaid(String driverPhone, String reminderId, {String? note, String? provider}) async {
    final result = await sb.rpc('driver_claim_cash_reminder_paid', params: {
      'p_driver_phone': driverPhone,
      'p_reminder_id': reminderId,
      if (note != null && note.trim().isNotEmpty) 'p_note': note.trim(),
      if (provider != null && provider.trim().isNotEmpty) 'p_provider': provider.trim(),
    });
    if (result is Map && result['ok'] == true) return null;
    return (result is Map ? result['error'] as String? : null) ?? 'unknown_error';
  }

  /// db/security-237 — customer-side counterpart to
  /// getEarningsByCategory, but reads rides/orders directly (not
  /// wallet_transactions — most rides/orders are paid cash or a wallet
  /// transfer outside the app, never touching the in-app wallet ledger).
  Future<List<Map<String, dynamic>>> getSpendingByCategory(String phone, String period) async {
    // 15s timeout — see error_messages.dart's withConnectivityRetry doc
    // comment for why (same earnings_stats_section.dart _statsLoading
    // load as getEarningsByCategory above, customer side).
    final rows = await sb.rpc('get_customer_spending_by_category', params: {
      'p_customer_phone': phone,
      'p_period': period,
    }).timeout(const Duration(seconds: 15));
    if (rows is! List) return [];
    return List<Map<String, dynamic>>.from(rows);
  }

  /// db/security-236 — admin-configured company numbers to pay a cash
  /// reminder into. Settlement itself stays admin-confirmed
  /// (admin_settle_cash_reminder) once the payment is actually seen —
  /// this RPC only ever shows where to send it.
  Future<Map<String, String>> getCompanyPaymentNumbers() async {
    final result = await sb.rpc('get_company_payment_numbers');
    if (result is! Map) return {};
    return result.map((k, v) => MapEntry(k.toString(), v.toString()));
  }

  /// db/security-238 — drill-down calendar behind the stats section:
  /// p_period='year' returns one row per (month, category) in that year,
  /// 'month' returns one row per (week, category), 'week' one row per
  /// (day, category). Lets the UI show months under a year, weeks under
  /// a month, days under a week — each already broken down by service.
  Future<List<Map<String, dynamic>>> getEarningsCalendar(String phone, String period, DateTime periodStart) async {
    // 15s timeout — see error_messages.dart's withConnectivityRetry doc
    // comment for why (otherwise earnings_stats_section.dart's
    // _statsLoading never clears on a hung connection, same as the flat
    // stats call above).
    final rows = await sb.rpc('get_driver_earnings_calendar', params: {
      'p_driver_phone': phone,
      'p_period': period,
      'p_period_start': periodStart.toIso8601String(),
    }).timeout(const Duration(seconds: 15));
    if (rows is! List) return [];
    return List<Map<String, dynamic>>.from(rows);
  }

  /// Customer counterpart of getEarningsCalendar — same shape, reads
  /// rides/orders directly like getSpendingByCategory does.
  Future<List<Map<String, dynamic>>> getSpendingCalendar(String phone, String period, DateTime periodStart) async {
    // 15s timeout — see error_messages.dart's withConnectivityRetry doc
    // comment for why (same drill-down load as getEarningsCalendar above).
    final rows = await sb.rpc('get_customer_spending_calendar', params: {
      'p_customer_phone': phone,
      'p_period': period,
      'p_period_start': periodStart.toIso8601String(),
    }).timeout(const Duration(seconds: 15));
    if (rows is! List) return [];
    return List<Map<String, dynamic>>.from(rows);
  }

  /// The individual trips/orders behind a single day+category cell — each
  /// with its own cost, capped at p_limit. This is what answers "show the
  /// cost of each flight/order, with a total" once a day is drilled into.
  Future<List<Map<String, dynamic>>> getDriverTripLineItems(
    String phone, DateTime start, DateTime end, String category, {int limit = 50}
  ) async {
    final rows = await sb.rpc('get_driver_trip_line_items', params: {
      'p_driver_phone': phone,
      'p_period_start': start.toIso8601String(),
      'p_period_end': end.toIso8601String(),
      'p_category': category,
      'p_limit': limit,
    });
    if (rows is! List) return [];
    return List<Map<String, dynamic>>.from(rows);
  }

  Future<List<Map<String, dynamic>>> getCustomerTripLineItems(
    String phone, DateTime start, DateTime end, String category, {int limit = 50}
  ) async {
    final rows = await sb.rpc('get_customer_trip_line_items', params: {
      'p_customer_phone': phone,
      'p_period_start': start.toIso8601String(),
      'p_period_end': end.toIso8601String(),
      'p_category': category,
      'p_limit': limit,
    });
    if (rows is! List) return [];
    return List<Map<String, dynamic>>.from(rows);
  }

  Future<void> requestDeposit(String phone, double amount, String method, String note) async {
    await sb.rpc('request_deposit', params: {
      'p_phone': phone,
      'p_amount': amount,
      'p_method': method,
      'p_note': note,
    });
  }

  /// supabase/functions/paymob-create-intention — writes the same pending
  /// wallet_requests row request_deposit does, then asks Paymob for a
  /// hosted checkout URL (card/wallet/Fawry, picked on Paymob's own page —
  /// no card data ever touches this app). Throws FunctionException on any
  /// non-2xx response; details['error'] is 'gateway_not_configured' when
  /// the Paymob secrets haven't been set up yet (see PAYMOB_SETUP.md).
  Future<Map<String, dynamic>> createPaymobIntention(String phone, double amount) async {
    final res = await sb.functions.invoke('paymob-create-intention', body: {
      'phone': phone,
      'amount': amount,
    });
    return Map<String, dynamic>.from(res.data as Map);
  }

  /// db/security-265 — same phone-scoped pattern as getBalance/
  /// getTransactions, used to poll the pending wallet_requests row while
  /// paymob-webhook does its HMAC-verified work server-side; the client
  /// only ever reads the result, never sets it.
  Future<String?> getWalletRequestStatus(String phone, String requestId) async {
    final result = await sb.rpc('get_my_wallet_request_status', params: {
      'p_phone': phone,
      'p_request_id': requestId,
    });
    return result as String?;
  }

  Future<void> requestWithdrawal(String phone, double amount, String dest, String password, String? note) async {
    await sb.rpc('request_withdrawal', params: {
      'p_phone': phone,
      'p_amount': amount,
      'p_dest': dest,
      'p_password': password,
      'p_note': note,
    });
  }

  Future<Map<String, dynamic>?> lookupAccount(String phone) async {
    final rows = await sb.rpc('lookup_account', params: {'p_phone': phone});
    if (rows is List && rows.isNotEmpty) return Map<String, dynamic>.from(rows.first);
    return null;
  }

  Future<void> transfer(String fromPhone, String fromPassword, String toPhone, double amount, String? note) async {
    await sb.rpc('wallet_transfer', params: {
      'p_from': fromPhone,
      'p_from_password': fromPassword,
      'p_to': toPhone,
      'p_amount': amount,
      'p_note': note,
    });
  }

  // نقاط الولاء (db/security-110). points/point_transactions have no
  // SELECT grant at all (service-role only — see api/points/summary.ts),
  // so get_my_points_balance/list_my_point_transactions (security definer)
  // are the only client-facing read path — but until now they still
  // trusted whatever p_phone the caller sent, same gap IDOR fix Phase 2
  // already closed for the wallet balance/transactions above. Same
  // proxy-first, RPC-fallback pattern now applied here too.
  Future<int> getLoyaltyPoints(String phone) async {
    final data = await ApiSession.getJson('/api/points/summary?limit=1');
    if (data != null) return (data['totalPoints'] as num?)?.toInt() ?? 0;
    // 15s timeout — see error_messages.dart's withConnectivityRetry doc
    // comment for why (this + getLoyaltyTier below are awaited together
    // in wallet_screen.dart's _load, so either one hanging otherwise
    // left its _loading stuck forever).
    final result = await sb.rpc('get_my_points_balance', params: {'p_phone': phone}).timeout(const Duration(seconds: 15));
    return (result as num?)?.toInt() ?? 0;
  }

  /// db/security-212 — tier is based on LIFETIME points earned, not the
  /// current redeemable balance, so redeeming never demotes a customer.
  /// Display/recognition only: never touches earn or redeem rates.
  /// Returns 'bronze' (the safe default) on any failure.
  Future<String> getLoyaltyTier(String phone) async {
    try {
      // 15s timeout — see error_messages.dart's withConnectivityRetry doc
      // comment for why: this try/catch only ever catches a thrown
      // error, never a Future that simply never resolves, which would
      // otherwise leave wallet_screen.dart's _load (awaiting this
      // alongside getLoyaltyPoints above) stuck forever.
      final result = await sb.rpc('customer_loyalty_tier', params: {'p_customer_phone': phone}).timeout(const Duration(seconds: 15));
      if (result is Map && result['tier'] is String) return result['tier'] as String;
    } catch (_) {}
    return 'bronze';
  }

  /// Returns the EGP amount credited to the wallet. Throws with the raw
  /// RPC exception text on failure (below_minimum/insufficient_points) —
  /// see loyaltyErrorMessage for the mapped Arabic messages.
  ///
  /// redeem_loyalty_points trusted whatever p_phone the caller sent with
  /// no password check at all (unlike wallet_transfer) — /api/points/redeem
  /// closes that by resolving the phone from the signed session token
  /// server-side instead; same proxy-first, RPC-fallback pattern as the
  /// reads above. A real validation error from the proxy (400) also falls
  /// back to the direct RPC call (per postJson's null-means-fall-back
  /// contract), which then raises the same exception text either way, so
  /// loyaltyErrorMessage keeps working unchanged.
  Future<double> redeemLoyaltyPoints(String phone, int points) async {
    final data = await ApiSession.postJson('/api/points/redeem', {'points': points});
    if (data != null && data['cash'] != null) return (data['cash'] as num).toDouble();
    final result = await sb.rpc('redeem_loyalty_points', params: {'p_phone': phone, 'p_points': points});
    return (result as num?)?.toDouble() ?? 0;
  }
}

/// Maps redeem_loyalty_points' raised exception text to Arabic messages,
/// same role as walletErrorMessage above.
String loyaltyErrorMessage(Object error) {
  final txt = error.toString();
  if (txt.contains('below_minimum')) return 'أقل عدد نقط للاستبدال لسه ما وصلتوش';
  if (txt.contains('insufficient_points')) return 'نقطك مش كفاية';
  if (txt.contains('invalid_points')) return 'عدد نقط غير صالح';
  return 'حدث خطأ، حاول مرة أخرى';
}

/// Maps the RPC's raised exception text to the same Arabic messages
/// wallet.astro's rpcError() shows.
String walletErrorMessage(Object error) {
  final txt = error.toString();
  if (txt.contains('insufficient_funds')) return 'رصيدك غير كافٍ';
  if (txt.contains('amount_too_small')) return 'المبلغ أقل من الحد المسموح';
  if (txt.contains('destination_required')) return 'أدخل رقم التحويل';
  if (txt.contains('recipient_not_found')) return 'لم يُعثر على هذا المستخدم';
  if (txt.contains('same_account')) return 'لا يمكن التحويل لنفس الحساب';
  if (txt.contains('invalid_credentials')) return 'كلمة المرور غير صحيحة';
  return 'حدث خطأ، حاول مرة أخرى';
}
