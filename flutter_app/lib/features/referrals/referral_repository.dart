import '../../core/supabase_client.dart';

/// referral_code lives on accounts (db/security-69), assigned automatically
/// on account creation; redemption is a one-time-per-account, security
/// definer RPC that credits both sides' wallets.
class ReferralRepository {
  Future<String?> getMyCode(String phone) async {
    // 15s timeout — see error_messages.dart's withConnectivityRetry doc
    // comment for why (a hung, not failed, sb.rpc() never throws, so
    // referral_screen.dart's initState load would otherwise never
    // resolve and the code would show "..." forever).
    final result = await sb.rpc('get_my_referral_code', params: {'p_phone': phone}).timeout(const Duration(seconds: 15));
    return result as String?;
  }

  /// true = redeemed successfully (both wallets credited), false = invalid
  /// code, self-redemption, or this account already redeemed one before.
  Future<bool> redeem(String phone, String code) async {
    final result = await sb.rpc('redeem_referral_code', params: {'p_phone': phone, 'p_code': code});
    return result == true;
  }

  /// {referredCount, totalEarned} — db/security-112.
  Future<({int referredCount, double totalEarned})> getStats(String phone) async {
    // 15s timeout — see error_messages.dart's withConnectivityRetry doc
    // comment for why (awaited together with getMyReferrals below in
    // referral_screen.dart's _load via Future.wait).
    final rows = await sb.rpc('get_my_referral_stats', params: {'p_phone': phone}).timeout(const Duration(seconds: 15));
    if (rows is! List || rows.isEmpty) return (referredCount: 0, totalEarned: 0.0);
    final row = rows.first as Map;
    return (
      referredCount: ((row['referred_count'] as num?) ?? 0).toInt(),
      totalEarned: ((row['total_earned'] as num?) ?? 0).toDouble(),
    );
  }

  Future<List<Map<String, dynamic>>> getMyReferrals(String phone) async {
    // 15s timeout — see error_messages.dart's withConnectivityRetry doc
    // comment for why (same referral_screen.dart _load as getStats above).
    final rows = await sb.rpc('list_my_referrals', params: {'p_phone': phone, 'p_limit': 50}).timeout(const Duration(seconds: 15));
    if (rows is! List) return [];
    return List<Map<String, dynamic>>.from(rows);
  }
}
