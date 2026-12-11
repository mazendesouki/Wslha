import 'dart:async';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show RealtimeChannel;
import '../../core/feature_flags.dart';
import '../../core/service_controls.dart';
import '../../core/session.dart';
import '../../core/supabase_client.dart';
import '../../core/theme.dart';
import '../../shared/widgets/branded_header.dart';
import '../../shared/widgets/selectable_pill.dart';
import '../../core/i18n.dart';
import 'company_dues_screen.dart';
import 'driver_financial_report_screen.dart';
import 'wallet_repository.dart';
import 'wallet_transaction_tile.dart';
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

const List<String> _statsPeriods = ['day', 'week', 'month', 'year'];

const Map<String, String> _categoryLabels = {
  'ride_local': 'رحلات محلية',
  'ride_external': 'رحلات خارجية',
  'ride_airport': 'رحلات المطار',
  'order_store': 'طلبات مطاعم',
  'order_delivery': 'توصيل طرود',
  'other': 'أخرى',
};

const Map<String, IconData> _categoryIcons = {
  'ride_local': Icons.directions_car,
  'ride_external': Icons.alt_route,
  'ride_airport': Icons.flight_takeoff,
  'order_store': Icons.restaurant,
  'order_delivery': Icons.local_shipping_outlined,
  'other': Icons.receipt_long,
};

const Map<String, Color> _categoryColors = {
  'ride_local': Color(0xFF2563EB),
  'ride_external': Color(0xFF7C3AED),
  'ride_airport': Color(0xFF0D9488),
  'order_store': Color(0xFFEA580C),
  'order_delivery': Color(0xFF16A34A),
  'other': Color(0xFF6B7280),
};

const List<String> _arMonths = [
  '', 'يناير', 'فبراير', 'مارس', 'أبريل', 'مايو', 'يونيو',
  'يوليو', 'أغسطس', 'سبتمبر', 'أكتوبر', 'نوفمبر', 'ديسمبر',
];
// DateTime.weekday is 1 (Monday) .. 7 (Sunday) — index with weekday - 1.
const List<String> _arWeekdays = ['الإثنين', 'الثلاثاء', 'الأربعاء', 'الخميس', 'الجمعة', 'السبت', 'الأحد'];

/// One step in the year → month → week → day drill-down trail, pushed
/// when the user taps into a sub-period and popped by the back button.
class _DrillCrumb {
  final String level;
  final DateTime anchor;
  const _DrillCrumb(this.level, this.anchor);
}

class _WalletScreenState extends State<WalletScreen> {
  final _walletRepo = WalletRepository();
  UserSession? _session;
  double _balance = 0;
  List<Map<String, dynamic>> _transactions = [];
  int _loyaltyPoints = 0;
  String _loyaltyTier = 'bronze'; // db/security-212
  bool _loading = true;
  String? _error;

  // Driver financial dashboard (db/security-235) — only fetched/shown when
  // widget.isDriver is true.
  String _statsPeriod = 'month';
  List<Map<String, dynamic>> _categoryStats = [];
  bool _statsLoading = false;

  // db/security-238 — drill-down calendar, active for week/month/year
  // (period='day' keeps the flat _categoryStats view above). _drillLevel
  // starts equal to _statsPeriod and moves one step deeper ('year' →
  // 'month' → 'week' → 'day_leaf') each time a sub-period row is tapped;
  // _drillTrail is the breadcrumb used to step back out.
  List<Map<String, dynamic>> _calendarRows = [];
  String _drillLevel = 'month';
  DateTime _drillAnchor = DateTime.now().toUtc();
  final List<_DrillCrumb> _drillTrail = [];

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

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    final channel = _walletChannel;
    if (channel != null) sb.removeChannel(channel);
    super.dispose();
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
        _walletRepo.getTransactions(session.phone),
        if (FeatureFlags.loyaltyEnabled) _walletRepo.getLoyaltyPoints(session.phone),
        if (FeatureFlags.loyaltyEnabled) _walletRepo.getLoyaltyTier(session.phone),
      ]);
      if (!mounted) return;
      setState(() {
        _session = session;
        _balance = results[0] as double;
        _transactions = results[1] as List<Map<String, dynamic>>;
        _loyaltyPoints = results.length > 2 ? results[2] as int : 0;
        _loyaltyTier = results.length > 3 ? results[3] as String : 'bronze';
        _loading = false;
      });
      _subscribeWalletUpdates(session.phone);
      unawaited(_loadStats());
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

  /// Dispatches on the selected period pill: 'day' keeps the flat
  /// category-tile view (no drill-down below a single day), anything else
  /// starts a fresh year/month/week drill at "now".
  Future<void> _loadStats() async {
    if (_statsPeriod == 'day') {
      await _loadFlatStats();
      return;
    }
    _drillTrail.clear();
    _drillLevel = _statsPeriod;
    _drillAnchor = DateTime.now().toUtc();
    await _loadCalendar();
  }

  Future<void> _loadFlatStats() async {
    if (_session == null) return;
    setState(() => _statsLoading = true);
    try {
      // Customer spending (db/security-237) reads rides/orders directly
      // (most are paid cash/wallet-transfer outside the app, so
      // wallet_transactions would undercount), returning 'total_spent'
      // instead of the driver RPC's 'total_earnings' — normalized here so
      // _StatsSummaryRow/_CategoryStatTile below can stay generic.
      final stats = widget.isDriver
          ? await _walletRepo.getEarningsByCategory(_session!.phone, _statsPeriod)
          : (await _walletRepo.getSpendingByCategory(_session!.phone, _statsPeriod))
              .map((s) => {...s, 'total_earnings': s['total_spent']})
              .toList();
      if (!mounted) return;
      setState(() {
        _categoryStats = stats;
        _statsLoading = false;
      });
    } catch (_) {
      // Non-critical — the rest of the wallet still shows fine without it.
      if (mounted) setState(() => _statsLoading = false);
    }
  }

  /// db/security-238 — fetches the rows for the NEXT level down from
  /// _drillLevel/_drillAnchor (year→month rows, month→week rows, week→day
  /// rows), each already broken down by service category.
  Future<void> _loadCalendar() async {
    if (_session == null) return;
    setState(() => _statsLoading = true);
    try {
      final rows = widget.isDriver
          ? await _walletRepo.getEarningsCalendar(_session!.phone, _drillLevel, _drillAnchor)
          : (await _walletRepo.getSpendingCalendar(_session!.phone, _drillLevel, _drillAnchor))
              .map((s) => {...s, 'total_earnings': s['total_spent']})
              .toList();
      if (!mounted) return;
      setState(() {
        _calendarRows = rows;
        _statsLoading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _statsLoading = false);
    }
  }

  DateTime _subPeriodStart(Map<String, dynamic> row) => DateTime.parse(row['sub_period_start'] as String).toUtc();

  /// Collapses _calendarRows (one row per sub-period + category) into one
  /// row per sub-period, summing across categories — these are the
  /// clickable month/week/day rows shown while drilling.
  List<Map<String, dynamic>> _aggregatedSubPeriods() {
    final Map<int, Map<String, dynamic>> agg = {};
    for (final r in _calendarRows) {
      final start = _subPeriodStart(r);
      final key = start.millisecondsSinceEpoch;
      final entry = agg.putIfAbsent(key, () => {'start': start, 'trips': 0, 'total_earnings': 0.0});
      entry['trips'] = (entry['trips'] as int) + ((r['trips'] as num?)?.toInt() ?? 0);
      entry['total_earnings'] = (entry['total_earnings'] as double) + ((r['total_earnings'] as num?)?.toDouble() ?? 0);
    }
    final list = agg.values.toList();
    list.sort((a, b) => (a['start'] as DateTime).compareTo(b['start'] as DateTime));
    return list;
  }

  /// The per-category rows for one specific day — already present in
  /// _calendarRows from the week-level fetch, just filtered down, which is
  /// why drilling week → day needs no extra network call.
  List<Map<String, dynamic>> _dayLeafCategories() {
    final rows = _calendarRows.where((r) {
      final s = _subPeriodStart(r);
      return s.year == _drillAnchor.year && s.month == _drillAnchor.month && s.day == _drillAnchor.day;
    }).toList();
    rows.sort((a, b) => ((b['total_earnings'] as num?) ?? 0).compareTo((a['total_earnings'] as num?) ?? 0));
    return rows;
  }

  Future<void> _drillInto(DateTime subStart) async {
    final nextLevel = _drillLevel == 'year' ? 'month' : (_drillLevel == 'month' ? 'week' : 'day_leaf');
    _drillTrail.add(_DrillCrumb(_drillLevel, _drillAnchor));
    if (nextLevel == 'day_leaf') {
      // Leaf level — _calendarRows already has day+category granularity
      // from the week-level fetch, so just re-point the anchor.
      setState(() {
        _drillLevel = nextLevel;
        _drillAnchor = subStart;
      });
      return;
    }
    setState(() {
      _drillLevel = nextLevel;
      _drillAnchor = subStart;
    });
    await _loadCalendar();
  }

  Future<void> _drillBack() async {
    if (_drillTrail.isEmpty) return;
    final prev = _drillTrail.removeLast();
    setState(() {
      _drillLevel = prev.level;
      _drillAnchor = prev.anchor;
    });
    await _loadCalendar();
  }

  String _drillRowLabel(DateTime d) {
    switch (_drillLevel) {
      case 'year':
        return _arMonths[d.month];
      case 'month':
        return 'أسبوع ${d.day}/${d.month}';
      default: // 'week' → listing days
        return '${_arWeekdays[d.weekday - 1]} ${d.day}/${d.month}';
    }
  }

  String _drillTitle() {
    switch (_drillLevel) {
      case 'year':
        return '${_drillAnchor.year}';
      case 'month':
        return '${_arMonths[_drillAnchor.month]} ${_drillAnchor.year}';
      case 'week':
        return 'أسبوع ${_drillAnchor.day}/${_drillAnchor.month}/${_drillAnchor.year}';
      case 'day_leaf':
        return '${_arWeekdays[_drillAnchor.weekday - 1]} ${_drillAnchor.day}/${_drillAnchor.month}/${_drillAnchor.year}';
      default:
        return '';
    }
  }

  /// Shows the individual trips/orders behind one day+category cell, each
  /// with its own cost, capped at a limit — e.g. "local ride: fare + total",
  /// "airport ride to/from: fare + total", "delivery order: cost + total".
  Future<void> _openLineItemsSheet(String category) async {
    final dayStart = DateTime.utc(_drillAnchor.year, _drillAnchor.month, _drillAnchor.day);
    final dayEnd = dayStart.add(const Duration(days: 1));
    const limit = 50;
    List<Map<String, dynamic>> items = [];
    try {
      items = widget.isDriver
          ? await _walletRepo.getDriverTripLineItems(_session!.phone, dayStart, dayEnd, category, limit: limit)
          : await _walletRepo.getCustomerTripLineItems(_session!.phone, dayStart, dayEnd, category, limit: limit);
    } catch (_) {}
    if (!mounted) return;
    final total = items.fold<double>(0, (sum, it) => sum + ((it['amount'] as num?)?.toDouble() ?? 0));
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (sheetContext) => DraggableScrollableSheet(
        initialChildSize: 0.6,
        maxChildSize: 0.9,
        expand: false,
        builder: (sheetContext, scrollController) => SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(_categoryIcons[category] ?? Icons.receipt_long, color: _categoryColors[category] ?? _categoryColors['other']),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(_categoryLabels[category] ?? category, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w900)),
                    ),
                    Text('${total.toStringAsFixed(0)} ج.م', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w900, color: _categoryColors[category] ?? _categoryColors['other'])),
                  ],
                ),
                const SizedBox(height: 2),
                Text('آخر ${items.length} حركة (حد أقصى $limit)', style: const TextStyle(fontSize: 11, color: AppColors.textFaint)),
                const Divider(height: 18),
                Expanded(
                  child: items.isEmpty
                      ? Center(child: Text('لا توجد حركات في هذا اليوم', style: const TextStyle(color: AppColors.textFaint)))
                      : ListView.separated(
                          controller: scrollController,
                          itemCount: items.length,
                          separatorBuilder: (_, __) => const Divider(height: 14),
                          itemBuilder: (_, i) {
                            final it = items[i];
                            final amt = (it['amount'] as num?)?.toDouble() ?? 0;
                            final at = DateTime.tryParse(it['occurred_at'] as String? ?? '')?.toLocal();
                            final timeLabel = at == null ? '' : '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
                            return Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(it['description'] as String? ?? '—', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                                      if (timeLabel.isNotEmpty) Text(timeLabel, style: const TextStyle(fontSize: 11, color: AppColors.textFaint)),
                                    ],
                                  ),
                                ),
                                Text('${amt.toStringAsFixed(0)} ج.م', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 13)),
                              ],
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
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
                        if (!await ServiceControls.isActive('wallet_deposit')) {
                          _showToast(context.tr('wallet_deposit_service_unavailable'), ok: false);
                          return;
                        }
                        setSheetState(() => busy = true);
                        try {
                          await _walletRepo.requestDeposit(_session!.phone, amount, method, '${context.tr('wallet_deposit_request_note')} $method');
                          if (ctx.mounted) Navigator.pop(ctx);
                          _showToast(context.tr('wallet_deposit_success'));
                          _load();
                        } catch (e) {
                          _showToast(walletErrorMessage(e), ok: false);
                          if (ctx.mounted) setSheetState(() => busy = false);
                        }
                      },
                child: busy
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : Text(context.tr('wallet_deposit_button')),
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
            const SizedBox(height: 20),
            Text(
              context.tr(widget.isDriver ? 'wallet_stats_title' : 'wallet_spending_stats_title'),
              style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15),
            ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: _statsPeriods.map((p) {
                  final selected = _statsPeriod == p;
                  return SelectablePill(
                    label: context.tr('wallet_stats_period_$p'),
                    selected: selected,
                    onTap: () {
                      setState(() => _statsPeriod = p);
                      _loadStats();
                    },
                  );
                }).toList(),
              ),
              const SizedBox(height: 10),
              if (_statsLoading)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 20),
                  child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
                )
              else if (_statsPeriod == 'day' && _categoryStats.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 20),
                  child: Center(
                    child: Text(
                      context.tr(widget.isDriver ? 'wallet_stats_empty' : 'wallet_spending_stats_empty'),
                      style: const TextStyle(color: AppColors.textFaint),
                    ),
                  ),
                )
              else if (_statsPeriod == 'day') ...[
                _StatsSummaryRow(stats: _categoryStats, isDriver: widget.isDriver),
                const SizedBox(height: 10),
                ..._categoryStats.map((s) => _CategoryStatTile(stat: s)),
              ] else
                // db/security-238 — year/month/week drill-down: tap a
                // month to see its weeks, a week to see its days, a day
                // to see its per-service breakdown, and a service to see
                // each individual trip/order with its own cost.
                _DrillDownView(
                  drillLevel: _drillLevel,
                  title: _drillTitle(),
                  canGoBack: _drillTrail.isNotEmpty,
                  onBack: _drillBack,
                  dayLeafCategories: _drillLevel == 'day_leaf' ? _dayLeafCategories() : const [],
                  subPeriods: _drillLevel != 'day_leaf' ? _aggregatedSubPeriods() : const [],
                  rowLabel: _drillRowLabel,
                  emptyLabel: context.tr(widget.isDriver ? 'wallet_stats_empty' : 'wallet_spending_stats_empty'),
                  onDrillInto: _drillInto,
                  onOpenCategory: (c) => _openLineItemsSheet(c),
                ),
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
            // db/security-261 already gave the driver a dedicated "كشف
            // الحساب" grid button (_FinancialActionGrid.onStatement) that
            // opens the exact same WalletTransactionsScreen this inline
            // preview also linked to — keeping both just duplicated the
            // entry point. The customer view has no equivalent button
            // elsewhere on this screen, so this stays their only path to
            // transaction history and is left untouched.
            if (!widget.isDriver) ...[
              const SizedBox(height: 20),
              InkWell(
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => WalletTransactionsScreen(phone: _session!.phone)),
                ),
                borderRadius: BorderRadius.circular(10),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(context.tr('wallet_transactions_title'), style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15)),
                    ),
                    if (_transactions.isNotEmpty) Text('عرض الكل', style: const TextStyle(fontSize: 12, color: AppColors.primaryDark, fontWeight: FontWeight.w800)),
                    const Icon(Icons.chevron_left, size: 18, color: AppColors.textFaint),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              if (_transactions.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 32),
                  child: Center(child: Text(context.tr('wallet_no_transactions'), style: const TextStyle(color: AppColors.textFaint))),
                )
              else
                ..._transactions.take(5).map((t) => WalletTransactionTile(tx: t)),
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

/// Total trips + total earned across every category for the selected
/// period — the headline number above the per-category breakdown.
class _StatsSummaryRow extends StatelessWidget {
  final List<Map<String, dynamic>> stats;
  final bool isDriver;
  const _StatsSummaryRow({required this.stats, required this.isDriver});

  @override
  Widget build(BuildContext context) {
    final totalTrips = stats.fold<int>(0, (sum, s) => sum + ((s['trips'] as num?)?.toInt() ?? 0));
    final totalEarned = stats.fold<double>(0, (sum, s) => sum + ((s['total_earnings'] as num?)?.toDouble() ?? 0));
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: context.surfaceColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: context.borderColor),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(context.tr('wallet_stats_total_trips'), style: const TextStyle(fontSize: 11, color: AppColors.textFaint, fontWeight: FontWeight.w700)),
                const SizedBox(height: 2),
                Text('$totalTrips', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
              ],
            ),
          ),
          Container(width: 1, height: 32, color: context.borderColor),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(right: 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    context.tr(isDriver ? 'wallet_stats_total_earned' : 'wallet_stats_total_spent'),
                    style: const TextStyle(fontSize: 11, color: AppColors.textFaint, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 2),
                  Text('${totalEarned.toStringAsFixed(0)} ج.م', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900, color: AppColors.primaryDark)),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// One service category's totals for the selected period — icon + label +
/// trip count + total earned + average per trip.
class _CategoryStatTile extends StatelessWidget {
  final Map<String, dynamic> stat;
  // Set only when this tile is a day-leaf row in the drill-down (db/
  // security-238) — opens the individual trip/order line items behind it.
  final VoidCallback? onTap;
  const _CategoryStatTile({required this.stat, this.onTap});

  @override
  Widget build(BuildContext context) {
    final category = stat['service_category'] as String? ?? 'other';
    final trips = (stat['trips'] as num?)?.toInt() ?? 0;
    final total = (stat['total_earnings'] as num?)?.toDouble() ?? 0;
    final avg = (stat['avg_per_trip'] as num?)?.toDouble() ?? (trips > 0 ? total / trips : 0);
    final color = _categoryColors[category] ?? _categoryColors['other']!;
    final content = Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: context.surfaceColor,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: context.borderColor),
      ),
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: color.withValues(alpha: 0.12), shape: BoxShape.circle),
            child: Icon(_categoryIcons[category] ?? Icons.receipt_long, color: color, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_categoryLabels[category] ?? category, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                const SizedBox(height: 2),
                Text(
                  '$trips رحلة/طلب — متوسط ${avg.toStringAsFixed(0)} ج.م',
                  style: const TextStyle(fontSize: 11, color: AppColors.textFaint),
                ),
              ],
            ),
          ),
          Text('${total.toStringAsFixed(0)} ج.م', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 14, color: color)),
          if (onTap != null) ...[
            const SizedBox(width: 6),
            const Icon(Icons.chevron_left, size: 18, color: AppColors.textFaint),
          ],
        ],
      ),
    );
    if (onTap == null) return content;
    return InkWell(onTap: onTap, borderRadius: BorderRadius.circular(14), child: content);
  }
}

/// The year/month/week drill-down body: either a list of clickable
/// sub-period rows (months/weeks/days, aggregated across categories), or —
/// at the day leaf — the per-category breakdown for that one day, each tap
/// opening the individual trip/order line items behind it.
class _DrillDownView extends StatelessWidget {
  final String drillLevel;
  final String title;
  final bool canGoBack;
  final VoidCallback onBack;
  final List<Map<String, dynamic>> dayLeafCategories;
  final List<Map<String, dynamic>> subPeriods;
  final String Function(DateTime) rowLabel;
  final String emptyLabel;
  final void Function(DateTime) onDrillInto;
  final void Function(String category) onOpenCategory;

  const _DrillDownView({
    required this.drillLevel,
    required this.title,
    required this.canGoBack,
    required this.onBack,
    required this.dayLeafCategories,
    required this.subPeriods,
    required this.rowLabel,
    required this.emptyLabel,
    required this.onDrillInto,
    required this.onOpenCategory,
  });

  @override
  Widget build(BuildContext context) {
    final isDayLeaf = drillLevel == 'day_leaf';
    final rows = isDayLeaf ? dayLeafCategories : subPeriods;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            if (canGoBack)
              IconButton(
                onPressed: onBack,
                icon: const Icon(Icons.arrow_back),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              ),
            Expanded(child: Text(title, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14))),
          ],
        ),
        const SizedBox(height: 8),
        if (!isDayLeaf && subPeriods.isNotEmpty) ...[
          _EarningsBarChart(subPeriods: subPeriods, rowLabel: rowLabel, onTap: onDrillInto),
          const SizedBox(height: 16),
        ],
        if (rows.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 20),
            child: Center(child: Text(emptyLabel, style: const TextStyle(color: AppColors.textFaint))),
          )
        else if (isDayLeaf)
          ...dayLeafCategories.map((s) => _CategoryStatTile(
                stat: s,
                onTap: () => onOpenCategory(s['service_category'] as String? ?? 'other'),
              ))
        else
          ...subPeriods.map((row) {
            final start = row['start'] as DateTime;
            final trips = row['trips'] as int;
            final total = row['total_earnings'] as double;
            return InkWell(
              onTap: () => onDrillInto(start),
              borderRadius: BorderRadius.circular(14),
              child: Container(
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: context.surfaceColor,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: context.borderColor),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(rowLabel(start), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                          const SizedBox(height: 2),
                          Text('$trips رحلة/طلب', style: const TextStyle(fontSize: 11, color: AppColors.textFaint)),
                        ],
                      ),
                    ),
                    Text('${total.toStringAsFixed(0)} ج.م', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14, color: AppColors.primaryDark)),
                    const SizedBox(width: 6),
                    const Icon(Icons.chevron_left, size: 18, color: AppColors.textFaint),
                  ],
                ),
              ),
            );
          }),
      ],
    );
  }
}

/// Simple bar chart over the drill-down's sub-periods (months/weeks/days) —
/// no charting package needed, just proportional-height bars. Tapping a bar
/// drills in exactly like tapping its list row below.
class _EarningsBarChart extends StatelessWidget {
  final List<Map<String, dynamic>> subPeriods;
  final String Function(DateTime) rowLabel;
  final void Function(DateTime) onTap;
  const _EarningsBarChart({required this.subPeriods, required this.rowLabel, required this.onTap});

  static const _chartHeight = 120.0;

  String _fmt(double v) => v >= 1000 ? '${(v / 1000).toStringAsFixed(1)}k' : v.toStringAsFixed(0);

  @override
  Widget build(BuildContext context) {
    final maxVal = subPeriods.fold<double>(0, (m, s) {
      final v = (s['total_earnings'] as num?)?.toDouble() ?? 0;
      return v > m ? v : m;
    });
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 14, 10, 10),
      decoration: BoxDecoration(
        color: context.surfaceColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: context.borderColor),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: subPeriods.map((s) {
          final total = (s['total_earnings'] as num?)?.toDouble() ?? 0;
          final start = s['start'] as DateTime;
          final barHeight = maxVal > 0 ? (total / maxVal) * _chartHeight : 0.0;
          return Expanded(
            child: InkWell(
              onTap: () => onTap(start),
              borderRadius: BorderRadius.circular(8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  Text(_fmt(total), style: const TextStyle(fontSize: 9, fontWeight: FontWeight.w800, color: AppColors.textFaint)),
                  const SizedBox(height: 4),
                  Container(
                    height: barHeight.clamp(3.0, _chartHeight),
                    margin: const EdgeInsets.symmetric(horizontal: 3),
                    decoration: const BoxDecoration(
                      color: AppColors.primary,
                      borderRadius: BorderRadius.vertical(top: Radius.circular(6)),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    rowLabel(start),
                    style: const TextStyle(fontSize: 9, color: AppColors.textFaint, fontWeight: FontWeight.w700),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          );
        }).toList(),
      ),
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
