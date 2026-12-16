import 'dart:async';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show RealtimeChannel, FunctionException;
import 'package:url_launcher/url_launcher.dart';
import '../../core/feature_flags.dart';
import '../../core/service_controls.dart';
import '../../core/session.dart';
import '../../core/supabase_client.dart';
import '../../core/theme.dart';
import '../../shared/widgets/branded_header.dart';
import '../../shared/widgets/selectable_pill.dart';
import '../../core/i18n.dart';
import 'company_dues_screen.dart';
import 'customer_reports_screen.dart';
import 'driver_financial_report_screen.dart';
import 'wallet_repository.dart';
import 'wallet_transactions_screen.dart';

class WalletScreen extends StatefulWidget {
  // db/security-235 — only the driver build passes true (see
  // driver_home_shell.dart). The customer-facing spending dashboard is a
  // separate follow-up, not this flag.
  final bool isDriver;
  const WalletScreen({super.key, this.isDriver = false});

  @override
  State<WalletScreen> createState() => _WalletScreenState();
}

class _WalletScreenState extends State<WalletScreen> {
  final _walletRepo = WalletRepository();
  UserSession? _session;
  double _balance = 0;
  int _loyaltyPoints = 0;
  String _loyaltyTier = 'bronze'; // db/security-212
  bool _loading = true;
  String? _error;

  // Cash-reminder "pay now" flow (db/security-92/236/239) — only the
  // active (unsettled) ones are fetched here, for the compact summary row
  // that links to the full CompanyDuesScreen (history + pay-now live
  // there now, not inline on this screen).
  List<Map<String, dynamic>> _cashReminders = [];

  // db/security-241 — add_wallet_balance (and the cash-reminder create/
  // settle RPCs) broadcast on this channel whenever this phone's money
  // actually changes, so an already-open wallet screen refreshes itself
  // instead of only updating next time it's reopened/pulled-to-refresh.
  RealtimeChannel? _walletChannel;

  // Paymob online-deposit poll (mirrors wallet.astro's pollPaymobRequest,
  // but via get_my_wallet_request_status — db/security-265 — instead of a
  // raw REST read, which RLS silently blocks).
  Timer? _paymobPollTimer;
  int _paymobPollTries = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    final channel = _walletChannel;
    if (channel != null) sb.removeChannel(channel);
    _paymobPollTimer?.cancel();
    super.dispose();
  }

  void _pollPaymobRequest(String requestId) {
    _paymobPollTimer?.cancel();
    _paymobPollTries = 0;
    _paymobPollTimer = Timer.periodic(const Duration(seconds: 3), (timer) async {
      _paymobPollTries++;
      if (_paymobPollTries > 100) {
        timer.cancel();
        return;
      }
      try {
        final status = await _walletRepo.getWalletRequestStatus(_session!.phone, requestId);
        if (status == 'done' || status == 'rejected') {
          timer.cancel();
          if (!mounted) return;
          _showToast(
            status == 'done' ? context.tr('wallet_deposit_online_success') : context.tr('wallet_deposit_online_incomplete'),
            ok: status == 'done',
          );
          _load();
        }
      } catch (_) {}
    });
  }

  void _subscribeWalletUpdates(String phone) {
    if (_walletChannel != null) return; // already subscribed this session
    final variants = <String>{
      phone,
      if (phone.startsWith('+20')) '0${phone.substring(3)}',
      if (phone.startsWith('0')) '+2$phone',
    };
    _walletChannel = sb.channel('wallet-updates')
      ..onBroadcast(
        event: 'update',
        callback: (payload) {
          final data = payload['payload'];
          final changedPhone = data is Map ? data['phone'] as String? : null;
          if (changedPhone == null || !variants.contains(changedPhone)) return;
          if (!mounted) return;
          _load();
        },
      )
      ..subscribe();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final session = await SessionStore.load();
      if (session == null) {
        setState(() => _loading = false);
        return;
      }
      final results = await Future.wait([
        _walletRepo.getBalance(session.phone),
        if (FeatureFlags.loyaltyEnabled) _walletRepo.getLoyaltyPoints(session.phone),
        if (FeatureFlags.loyaltyEnabled) _walletRepo.getLoyaltyTier(session.phone),
      ]);
      if (!mounted) return;
      setState(() {
        _session = session;
        _balance = results[0] as double;
        _loyaltyPoints = results.length > 1 ? results[1] as int : 0;
        _loyaltyTier = results.length > 2 ? results[2] as String : 'bronze';
        _loading = false;
      });
      _subscribeWalletUpdates(session.phone);
      if (widget.isDriver) unawaited(_loadCashReminders());
    } catch (e) {
      // A failed balance/transactions read (RLS denial, network error,
      // etc.) used to leave _loading true forever — an infinite spinner
      // with no way out. Surface the error and let the user retry instead.
      if (!mounted) return;
      setState(() {
        _error = walletErrorMessage(e);
        _loading = false;
      });
    }
  }

  Future<void> _loadCashReminders() async {
    if (_session == null) return;
    try {
      final reminders = await _walletRepo.getActiveCashReminders(_session!.phone);
      if (!mounted) return;
      setState(() => _cashReminders = reminders);
    } catch (_) {
      // Non-critical — the rest of the wallet still shows fine without it.
    }
  }

  void _showToast(String message, {bool ok = true}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: ok ? AppColors.success : AppColors.error),
    );
  }

  Future<void> _openDepositSheet() async {
    final amountController = TextEditingController(text: '100');
    String method = 'فودافون كاش';
    bool busy = false;

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(top: false, child: Padding(
        padding: EdgeInsets.only(
          left: 20, right: 20, top: 20,
          bottom: MediaQuery.of(ctx).viewInsets.bottom + 20,
        ),
        child: StatefulBuilder(
          builder: (ctx, setSheetState) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(context.tr('wallet_deposit_sheet_title'), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900)),
              const SizedBox(height: 16),
              TextField(
                controller: amountController,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(labelText: context.tr('wallet_amount_label')),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: ['فودافون كاش', 'إنستاباي', 'تحويل بنكي']
                    .map((m) => SelectablePill(label: m, selected: method == m, onTap: () => setSheetState(() => method = m)))
                    .toList(),
              ),
              const SizedBox(height: 12),
              ElevatedButton(
                onPressed: busy
                    ? null
                    : () async {
                        final amount = double.tryParse(amountController.text) ?? 0;
                        if (amount < 10) {
                          _showToast(context.tr('wallet_min_amount_error'), ok: false);
                          return;
                        }
                        final serviceActive = await ServiceControls.isActive('wallet_deposit');
                        if (!mounted) return;
                        if (!serviceActive) {
                          _showToast(context.tr('wallet_deposit_service_unavailable'), ok: false);
                          return;
                        }
                        setSheetState(() => busy = true);
                        try {
                          await _walletRepo.requestDeposit(_session!.phone, amount, method, '${context.tr('wallet_deposit_request_note')} $method');
                          if (!mounted) return;
                          if (ctx.mounted) Navigator.pop(ctx);
                          _showToast(context.tr('wallet_deposit_success'));
                          _load();
                        } catch (e) {
                          if (!mounted) return;
                          _showToast(walletErrorMessage(e), ok: false);
                          if (ctx.mounted) setSheetState(() => busy = false);
                        }
                      },
                child: busy
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : Text(context.tr('wallet_deposit_button')),
              ),
              const SizedBox(height: 10),
              OutlinedButton(
                onPressed: busy
                    ? null
                    : () async {
                        final amount = double.tryParse(amountController.text) ?? 0;
                        if (amount < 10) {
                          _showToast(context.tr('wallet_min_amount_error'), ok: false);
                          return;
                        }
                        final serviceActive = await ServiceControls.isActive('wallet_deposit');
                        if (!mounted) return;
                        if (!serviceActive) {
                          _showToast(context.tr('wallet_deposit_service_unavailable'), ok: false);
                          return;
                        }
                        setSheetState(() => busy = true);
                        try {
                          final data = await _walletRepo.createPaymobIntention(_session!.phone, amount);
                          final iframeUrl = data['iframe_url'] as String?;
                          final requestId = data['request_id']?.toString();
                          if (iframeUrl == null || requestId == null) throw Exception('bad_response');
                          final opened = await launchUrl(Uri.parse(iframeUrl), mode: LaunchMode.inAppBrowserView);
                          if (!mounted) return;
                          if (ctx.mounted) Navigator.pop(ctx);
                          if (!opened) {
                            _showToast(context.tr('wallet_deposit_online_cant_open'), ok: false);
                            return;
                          }
                          _pollPaymobRequest(requestId);
                        } on FunctionException catch (e) {
                          if (!mounted) return;
                          final details = e.details;
                          final code = details is Map ? details['error'] : null;
                          _showToast(
                            code == 'gateway_not_configured'
                                ? context.tr('wallet_deposit_online_unavailable')
                                : context.tr('wallet_deposit_online_start_failed'),
                            ok: false,
                          );
                          if (ctx.mounted) setSheetState(() => busy = false);
                        } catch (_) {
                          if (!mounted) return;
                          _showToast(context.tr('wallet_deposit_online_start_failed'), ok: false);
                          if (ctx.mounted) setSheetState(() => busy = false);
                        }
                      },
                child: busy
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : Text(context.tr('wallet_deposit_online_button')),
              ),
            ],
          ),
        ),
      )),
    );
  }

  Future<void> _openWithdrawSheet() async {
    final amountController = TextEditingController();
    final destController = TextEditingController();
    final passwordController = TextEditingController();
    bool busy = false;

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(top: false, child: Padding(
        padding: EdgeInsets.only(
          left: 20, right: 20, top: 20,
          bottom: MediaQuery.of(ctx).viewInsets.bottom + 20,
        ),
        child: StatefulBuilder(
          builder: (ctx, setSheetState) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(context.tr('wallet_withdraw_sheet_title'), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900)),
              const SizedBox(height: 4),
              Text('${context.tr('wallet_available_balance_label')}: ${_balance.toStringAsFixed(0)} ج.م', textAlign: TextAlign.center),
              const SizedBox(height: 16),
              TextField(
                controller: amountController,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(labelText: context.tr('wallet_amount_label')),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: destController,
                keyboardType: TextInputType.phone,
                decoration: InputDecoration(labelText: context.tr('wallet_dest_phone_label')),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: passwordController,
                obscureText: true,
                decoration: InputDecoration(labelText: context.tr('wallet_password_confirm_label')),
              ),
              const SizedBox(height: 12),
              ElevatedButton(
                onPressed: busy
                    ? null
                    : () async {
                        final amount = double.tryParse(amountController.text) ?? 0;
                        if (amount < 10) {
                          _showToast(context.tr('wallet_min_amount_error'), ok: false);
                          return;
                        }
                        if (destController.text.trim().isEmpty) {
                          _showToast(context.tr('wallet_dest_required_error'), ok: false);
                          return;
                        }
                        if (passwordController.text.isEmpty) {
                          _showToast(context.tr('wallet_password_required_error'), ok: false);
                          return;
                        }
                        setSheetState(() => busy = true);
                        try {
                          await _walletRepo.requestWithdrawal(_session!.phone, amount, destController.text.trim(), passwordController.text, null);
                          if (!mounted) return;
                          if (ctx.mounted) Navigator.pop(ctx);
                          _showToast('${context.tr('wallet_withdraw_requested_prefix')} $amount ج.م ${context.tr('wallet_withdraw_requested_suffix')}');
                          _load();
                        } catch (e) {
                          _showToast(walletErrorMessage(e), ok: false);
                          if (ctx.mounted) setSheetState(() => busy = false);
                        }
                      },
                child: busy
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : Text(context.tr('wallet_withdraw_button')),
              ),
            ],
          ),
        ),
      )),
    );
  }

  Future<void> _openTransferSheet() async {
    final phoneController = TextEditingController();
    final amountController = TextEditingController();
    final passwordController = TextEditingController();
    Map<String, dynamic>? recipient;
    Timer? debounce;
    bool busy = false;

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(top: false, child: Padding(
        padding: EdgeInsets.only(
          left: 20, right: 20, top: 20,
          bottom: MediaQuery.of(ctx).viewInsets.bottom + 20,
        ),
        child: StatefulBuilder(
          builder: (ctx, setSheetState) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(context.tr('wallet_transfer_sheet_title'), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900)),
              const SizedBox(height: 16),
              TextField(
                controller: phoneController,
                keyboardType: TextInputType.phone,
                decoration: InputDecoration(labelText: context.tr('wallet_recipient_phone_label')),
                onChanged: (v) {
                  debounce?.cancel();
                  debounce = Timer(const Duration(milliseconds: 600), () async {
                    if (v.trim().length < 10) return;
                    final found = await _walletRepo.lookupAccount(v.trim());
                    setSheetState(() => recipient = found);
                  });
                },
              ),
              if (recipient != null) ...[
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(color: const Color(0xFFF0FDF4), borderRadius: BorderRadius.circular(10)),
                  child: Row(
                    children: [
                      const Text('👤', style: TextStyle(fontSize: 20)),
                      const SizedBox(width: 8),
                      Text(recipient!['name'] as String? ?? context.tr('wallet_unknown_user'), style: const TextStyle(fontWeight: FontWeight.w800)),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 12),
              TextField(
                controller: amountController,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(labelText: context.tr('wallet_amount_label')),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: passwordController,
                obscureText: true,
                decoration: InputDecoration(labelText: context.tr('wallet_password_confirm_label')),
              ),
              const SizedBox(height: 12),
              ElevatedButton(
                onPressed: busy
                    ? null
                    : () async {
                        final amount = double.tryParse(amountController.text) ?? 0;
                        if (recipient == null) {
                          _showToast(context.tr('wallet_recipient_not_found'), ok: false);
                          return;
                        }
                        final recipientPhone = recipient!['phone'] as String;
                        if (recipientPhone == _session!.phone) {
                          _showToast(context.tr('wallet_same_account_error'), ok: false);
                          return;
                        }
                        if (amount < 1) {
                          _showToast(context.tr('wallet_invalid_amount_error'), ok: false);
                          return;
                        }
                        if (passwordController.text.isEmpty) {
                          _showToast(context.tr('wallet_password_required_error'), ok: false);
                          return;
                        }
                        setSheetState(() => busy = true);
                        try {
                          await _walletRepo.transfer(_session!.phone, passwordController.text, recipientPhone, amount, null);
                          if (!mounted) return;
                          if (ctx.mounted) Navigator.pop(ctx);
                          _showToast('${context.tr('wallet_transfer_success_prefix')} $amount ج.م ${context.tr('wallet_transfer_success_suffix')}');
                          _load();
                        } catch (e) {
                          _showToast(walletErrorMessage(e), ok: false);
                          if (ctx.mounted) setSheetState(() => busy = false);
                        }
                      },
                child: busy
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : Text(context.tr('wallet_transfer_button')),
              ),
            ],
          ),
        ),
      )),
    );
  }

  Future<void> _openRedeemPointsSheet() async {
    final pointsController = TextEditingController(text: _loyaltyPoints >= 100 ? '100' : '');
    bool busy = false;

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(top: false, child: Padding(
        padding: EdgeInsets.only(
          left: 20, right: 20, top: 20,
          bottom: MediaQuery.of(ctx).viewInsets.bottom + 20,
        ),
        child: StatefulBuilder(
          builder: (ctx, setSheetState) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(context.tr('wallet_redeem_sheet_title'), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900)),
              const SizedBox(height: 4),
              Text(
                '${context.tr('wallet_loyalty_available_prefix')} $_loyaltyPoints ${context.tr('wallet_loyalty_points_unit')}',
                style: const TextStyle(fontSize: 12, color: AppColors.textFaint, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: pointsController,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(labelText: context.tr('wallet_redeem_points_label')),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [100, 200, 500]
                    .where((p) => p <= _loyaltyPoints)
                    .map((p) => SelectablePill(
                          label: '$p',
                          selected: pointsController.text == '$p',
                          onTap: () => setSheetState(() => pointsController.text = '$p'),
                        ))
                    .toList(),
              ),
              const SizedBox(height: 12),
              ElevatedButton(
                onPressed: busy
                    ? null
                    : () async {
                        final points = int.tryParse(pointsController.text) ?? 0;
                        if (points <= 0 || points > _loyaltyPoints) {
                          _showToast(context.tr('wallet_redeem_invalid_error'), ok: false);
                          return;
                        }
                        setSheetState(() => busy = true);
                        try {
                          final cash = await _walletRepo.redeemLoyaltyPoints(_session!.phone, points);
                          if (!mounted) return;
                          if (ctx.mounted) Navigator.pop(ctx);
                          _showToast('${context.tr('wallet_redeem_success_prefix')} ${cash.toStringAsFixed(2)} ${context.tr('wallet_redeem_success_suffix')}');
                          _load();
                        } catch (e) {
                          _showToast(loyaltyErrorMessage(e), ok: false);
                          if (ctx.mounted) setSheetState(() => busy = false);
                        }
                      },
                child: busy
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : Text(context.tr('wallet_redeem_button')),
              ),
            ],
          ),
        ),
      )),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_error != null) {
      return Scaffold(
        backgroundColor: context.mutedSurface,
        body: SafeArea(
          child: Column(
            children: [
              BrandedHeader(title: context.tr('wallet_title')),
              Expanded(
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(_error!, textAlign: TextAlign.center),
                        const SizedBox(height: 16),
                        ElevatedButton(onPressed: _load, child: Text(context.tr('wallet_retry'))),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }
    if (_session == null) {
      return Scaffold(body: Center(child: Text(context.tr('wallet_please_login'))));
    }

    return Scaffold(
      backgroundColor: context.mutedSurface,
      body: SafeArea(
        child: Column(
          children: [
            BrandedHeader(title: context.tr(widget.isDriver ? 'wallet_financial_title' : 'wallet_title')),
            Expanded(
              child: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Container(
              padding: const EdgeInsets.all(22),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [AppColors.primaryDark, AppColors.primary],
                  begin: Alignment.topRight,
                  end: Alignment.bottomLeft,
                ),
                borderRadius: BorderRadius.circular(22),
                boxShadow: [BoxShadow(color: AppColors.primary.withValues(alpha: 0.25), blurRadius: 20, offset: const Offset(0, 8))],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          context.tr(widget.isDriver ? 'wallet_total_balance' : 'wallet_balance_now'),
                          style: const TextStyle(color: Colors.white70, fontSize: 12),
                        ),
                      ),
                      if (widget.isDriver)
                        Container(
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(10)),
                          child: const Icon(Icons.account_balance_wallet, color: Colors.white, size: 18),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${_balance.toStringAsFixed(0)} ج.م',
                    style: const TextStyle(color: Colors.white, fontSize: 26, fontWeight: FontWeight.w900),
                  ),
                  if (widget.isDriver) ...[
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        Expanded(
                          child: _BalanceMiniStat(
                            icon: Icons.schedule,
                            label: context.tr('wallet_pending_dues_stat'),
                            value: _cashReminders.fold<double>(0, (sum, r) => sum + ((r['amount'] as num?)?.toDouble() ?? 0)),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: _BalanceMiniStat(
                            icon: Icons.payments_outlined,
                            label: context.tr('wallet_available_withdraw_stat'),
                            value: _balance,
                          ),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(child: _WalletPillButton(label: context.tr('wallet_deposit_pill'), onPressed: _openDepositSheet)),
                      const SizedBox(width: 8),
                      Expanded(child: _WalletPillButton(label: context.tr('wallet_withdraw_pill'), onPressed: _openWithdrawSheet)),
                      const SizedBox(width: 8),
                      Expanded(child: _WalletPillButton(label: context.tr('wallet_transfer_pill'), onPressed: _openTransferSheet)),
                    ],
                  ),
                ],
              ),
            ),
            if (widget.isDriver) ...[
              const SizedBox(height: 16),
              _FinancialActionGrid(
                onStatement: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => WalletTransactionsScreen(phone: _session!.phone)),
                ),
                onWithdraw: _openWithdrawSheet,
                onMyDues: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => CompanyDuesScreen(phone: _session!.phone)),
                ),
                onDeductions: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => CompanyDuesScreen(phone: _session!.phone, scrollToHistory: true)),
                ),
                onBankAccounts: () => _showToast(context.tr('wallet_grid_coming_soon')),
                onReports: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => DriverFinancialReportScreen(phone: _session!.phone, driverName: _session!.name)),
                ),
              ),
            ],
            // Spending/earnings stats + transactions used to sit inline
            // here for both roles — all moved to their own screens
            // (CustomerReportsScreen/DriverFinancialReportScreen,
            // WalletTransactionsScreen) behind a menu entry instead, so
            // the main page stays short for drivers and customers alike.
            // The driver's "📊 التقارير المالية" grid button above already
            // covers what used to be the inline EarningsStatsSection.
            if (!widget.isDriver) ...[
              const SizedBox(height: 16),
              _CustomerMenuRow(
                onStatement: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => WalletTransactionsScreen(phone: _session!.phone)),
                ),
                onReports: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => CustomerReportsScreen(phone: _session!.phone, customerName: _session!.name)),
                ),
              ),
            ],
            if (FeatureFlags.loyaltyEnabled) ...[
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: context.surfaceColor,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: context.borderColor),
                ),
                child: Row(
                  children: [
                    Text(
                      const {'bronze': '🥉', 'silver': '🥈', 'gold': '🥇', 'platinum': '💎'}[_loyaltyTier] ?? '⭐',
                      style: const TextStyle(fontSize: 26),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Text(context.tr('wallet_loyalty_title'), style: const TextStyle(fontSize: 12, color: AppColors.textFaint, fontWeight: FontWeight.w700)),
                              const SizedBox(width: 6),
                              Text(
                                context.tr('wallet_loyalty_tier_$_loyaltyTier'),
                                style: const TextStyle(fontSize: 12, color: AppColors.primaryDark, fontWeight: FontWeight.w800),
                              ),
                            ],
                          ),
                          Text(
                            '$_loyaltyPoints ${context.tr('wallet_loyalty_points_unit')}',
                            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900, color: AppColors.primaryDark),
                          ),
                        ],
                      ),
                    ),
                    ElevatedButton(
                      onPressed: _loyaltyPoints >= 100 ? _openRedeemPointsSheet : null,
                      style: ElevatedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10)),
                      child: Text(context.tr('wallet_loyalty_redeem_button')),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      )
            ),
          ],
        ),
      ),
    );
  }
}

/// Solid white pill on the teal balance card — reads as a real tappable
/// action against the gradient, unlike the previous faint outlined buttons.
class _WalletPillButton extends StatelessWidget {
  final String label;
  final VoidCallback onPressed;
  const _WalletPillButton({required this.label, required this.onPressed});

  @override
  Widget build(BuildContext context) {
    return ElevatedButton(
      style: ElevatedButton.styleFrom(
        backgroundColor: Colors.white,
        foregroundColor: AppColors.primaryDark,
        elevation: 0,
        padding: const EdgeInsets.symmetric(vertical: 12),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
        textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w900),
      ),
      onPressed: onPressed,
      child: Text(label),
    );
  }
}

/// One "إجمالي الرصيد" mini-stat box inside the balance card (db/
/// security-261) — "مستحقات معلقة" uses the same active cash-reminders
/// total the old _CompanyDuesSummaryRow banner showed; "المتاح للسحب" is
/// just _balance (the same figure _openWithdrawSheet already labels
/// wallet_available_balance_label), surfaced here instead of only inside
/// the withdraw sheet.
class _BalanceMiniStat extends StatelessWidget {
  final IconData icon;
  final String label;
  final double value;
  const _BalanceMiniStat({required this.icon, required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(14)),
      child: Row(
        children: [
          Icon(icon, color: Colors.white70, size: 16),
          const SizedBox(width: 6),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: const TextStyle(color: Colors.white70, fontSize: 10, fontWeight: FontWeight.w700)),
                Text('${value.toStringAsFixed(0)} ج.م', style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w900)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The 2x3 "الإدارة المالية" action grid (db/security-261) — every button
/// wires to a flow that already existed except onBankAccounts/onReports,
/// which are new (no payout-bank-account management or report export
/// built yet) and just surface a "coming soon" toast for now.
class _FinancialActionGrid extends StatelessWidget {
  final VoidCallback onStatement;
  final VoidCallback onWithdraw;
  final VoidCallback onMyDues;
  final VoidCallback onDeductions;
  final VoidCallback onBankAccounts;
  final VoidCallback onReports;
  const _FinancialActionGrid({
    required this.onStatement,
    required this.onWithdraw,
    required this.onMyDues,
    required this.onDeductions,
    required this.onBankAccounts,
    required this.onReports,
  });

  @override
  Widget build(BuildContext context) {
    final items = [
      (Icons.receipt_long, context.tr('wallet_grid_statement'), onStatement),
      (Icons.payments, context.tr('wallet_grid_withdraw'), onWithdraw),
      (Icons.trending_up, context.tr('wallet_grid_my_dues'), onMyDues),
      (Icons.compare_arrows, context.tr('wallet_grid_deductions'), onDeductions),
      (Icons.account_balance, context.tr('wallet_grid_bank_accounts'), onBankAccounts),
      (Icons.pie_chart_outline, context.tr('wallet_grid_reports'), onReports),
    ];
    return GridView.count(
      crossAxisCount: 3,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      mainAxisSpacing: 10,
      crossAxisSpacing: 10,
      childAspectRatio: 0.95,
      children: items.map((item) {
        final (icon, label, onTap) = item;
        return InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(16),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
            decoration: BoxDecoration(
              color: context.surfaceColor,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: context.borderColor),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, color: AppColors.primary, size: 24),
                const SizedBox(height: 8),
                Text(
                  label,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
                ),
              ],
            ),
          ),
        );
      }).toList(),
    );
  }
}

/// Customer-side equivalent of _FinancialActionGrid, scaled down to the
/// two entries the customer wallet screen needs — "كشف الحساب" (the
/// transactions list that used to sit inline here) and "التقارير
/// والإحصائيات" (the spending drill-down that also used to sit inline
/// here, now its own screen). Same card look as the driver's grid, just a
/// 2-wide row instead of a 3x2 grid since there are only two entries.
class _CustomerMenuRow extends StatelessWidget {
  final VoidCallback onStatement;
  final VoidCallback onReports;
  const _CustomerMenuRow({required this.onStatement, required this.onReports});

  @override
  Widget build(BuildContext context) {
    final items = [
      (Icons.receipt_long, context.tr('wallet_grid_statement'), onStatement),
      (Icons.pie_chart_outline, context.tr('wallet_customer_reports_title'), onReports),
    ];
    return Row(
      children: items.map((item) {
        final (icon, label, onTap) = item;
        return Expanded(
          child: Padding(
            padding: EdgeInsets.only(right: item == items.first ? 5 : 0, left: item == items.first ? 0 : 5),
            child: InkWell(
              onTap: onTap,
              borderRadius: BorderRadius.circular(16),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 16),
                decoration: BoxDecoration(
                  color: context.surfaceColor,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: context.borderColor),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(icon, color: AppColors.primary, size: 26),
                    const SizedBox(height: 8),
                    Text(
                      label,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      }).toList(),
    );
  }
}
