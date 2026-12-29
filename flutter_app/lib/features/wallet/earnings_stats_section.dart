import 'package:flutter/material.dart';
import '../../core/contact_launcher.dart';
import '../../core/i18n.dart';
import '../../core/invoice_data.dart';
import '../../core/invoice_pdf.dart';
import '../../core/invoice_text.dart';
import '../../core/theme.dart';
import '../../shared/widgets/selectable_pill.dart';
import 'wallet_repository.dart';

/// Extracted out of wallet_screen.dart (originally only embedded inline
/// there) so it can be reused both inline on the driver's wallet screen
/// (unchanged behavior) and inside a standalone screen for the customer
/// app's "📊 التقارير والإحصائيات" menu entry — the same period/drill-down
/// logic either way, just two different places to put it.

const List<String> statsPeriods = ['day', 'week', 'month', 'year'];

const Map<String, String> categoryLabels = {
  'ride_local': 'رحلات محلية',
  'ride_external': 'رحلات خارجية',
  'ride_airport': 'رحلات المطار',
  'order_store': 'طلبات مطاعم',
  'order_delivery': 'توصيل طرود',
  'marketplace': 'سوق المستعمل',
  'other': 'أخرى',
};

const Map<String, IconData> categoryIcons = {
  'ride_local': Icons.directions_car,
  'ride_external': Icons.alt_route,
  'ride_airport': Icons.flight_takeoff,
  'order_store': Icons.restaurant,
  'order_delivery': Icons.local_shipping_outlined,
  'marketplace': Icons.storefront_outlined,
  'other': Icons.receipt_long,
};

const Map<String, Color> categoryColors = {
  'ride_local': Color(0xFF2563EB),
  'ride_external': Color(0xFF7C3AED),
  'ride_airport': Color(0xFF0D9488),
  'order_store': Color(0xFFEA580C),
  'order_delivery': Color(0xFF16A34A),
  'marketplace': Color(0xFFDB2777),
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

/// Period-pills + flat/drill-down earnings-or-spending breakdown — the
/// "إحصائيات الأرباح"/"إحصائيات الإنفاق" block (db/security-238's
/// drill-down calendar). Embeddable directly inside any ListView/Column
/// (driver's wallet_screen.dart) or as a standalone screen's whole body
/// (CustomerReportsScreen) — it fetches its own data from [phone] and
/// manages its own period/drill state independently of its parent.
class EarningsStatsSection extends StatefulWidget {
  final String phone;
  final bool isDriver;
  // Export (PDF/WhatsApp) row — set by both CustomerReportsScreen and
  // DriverFinancialReportScreen, the two standalone screens this section
  // is the whole body of; wallet_screen.dart's inline driver embedding no
  // longer exists (moved into the dedicated screen, same as the customer
  // side already was) since both now go through the same place.
  final bool allowExport;
  final String? personName;
  const EarningsStatsSection({super.key, required this.phone, required this.isDriver, this.allowExport = false, this.personName});

  @override
  State<EarningsStatsSection> createState() => _EarningsStatsSectionState();
}

class _EarningsStatsSectionState extends State<EarningsStatsSection> {
  final _walletRepo = WalletRepository();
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

  // Export data (only fetched/used when widget.allowExport) is kept
  // deliberately separate from _categoryStats/_calendarRows above: those
  // track whatever drill depth the user is currently exploring, while an
  // exported report should always summarize the whole selected period
  // (day/week/month/year), regardless of how far they've drilled into it.
  // Same flat getEarningsByCategory/getSpendingByCategory(phone, period)
  // call DriverFinancialReportScreen already uses for the same reason.
  List<Map<String, dynamic>> _exportStats = [];
  double _exportBalance = 0;
  // Driver-only (customers have no company dues) — fetched once up front
  // (not per-period, since "currently pending" isn't period-scoped) and
  // shown as a summary chip plus included in the export's totals line,
  // same as DriverFinancialReportScreen showed before being folded into
  // this shared widget.
  double _exportPendingDues = 0;

  @override
  void initState() {
    super.initState();
    _loadStats();
    if (widget.allowExport) _loadExportData();
  }

  Future<void> _loadExportData() async {
    try {
      final results = await Future.wait([
        widget.isDriver ? _walletRepo.getEarningsByCategory(widget.phone, _statsPeriod) : _walletRepo.getSpendingByCategory(widget.phone, _statsPeriod),
        _walletRepo.getBalance(widget.phone),
        if (widget.isDriver) _walletRepo.getActiveCashReminders(widget.phone),
      ]);
      if (!mounted) return;
      setState(() {
        final stats = results[0] as List<Map<String, dynamic>>;
        _exportStats = widget.isDriver ? stats : stats.map((s) => {...s, 'total_earnings': s['total_spent']}).toList();
        _exportBalance = results[1] as double;
        if (widget.isDriver) {
          _exportPendingDues = (results[2] as List<Map<String, dynamic>>).fold<double>(0, (sum, r) => sum + ((r['amount'] as num?)?.toDouble() ?? 0));
        }
      });
    } catch (_) {
      // Non-critical — the export row just won't reflect fresh numbers
      // until the next successful fetch; the interactive stats above are
      // unaffected either way.
    }
  }

  int get _exportTotalTrips => _exportStats.fold<int>(0, (sum, s) => sum + ((s['trips'] as num?)?.toInt() ?? 0));
  double get _exportTotalAmount => _exportStats.fold<double>(0, (sum, s) => sum + ((s['total_earnings'] as num?)?.toDouble() ?? 0));

  List<InvoiceLineItem> get _exportCategoryItems => _exportStats
      .map((s) {
        final category = s['service_category'] as String? ?? 'other';
        return InvoiceLineItem(
          name: categoryLabels[category] ?? category,
          qty: (s['trips'] as num?)?.toInt() ?? 0,
          price: (s['total_earnings'] as num?) ?? 0,
        );
      })
      .where((it) => it.qty > 0)
      .toList();

  List<String> get _exportCategoryLines => _exportCategoryItems.map((it) => '${it.name}: ${it.qty} رحلة/طلب — ${it.price} ج.م').toList();

  InvoiceData _buildExportData() => buildPeriodReportInvoiceData(
        personName: widget.personName ?? '',
        personPhone: widget.phone,
        periodLabel: context.tr('wallet_stats_period_$_statsPeriod'),
        isDriver: widget.isDriver,
        categoryItems: _exportCategoryItems,
        totalTrips: _exportTotalTrips,
        totalAmount: _exportTotalAmount,
        balance: _exportBalance,
        pendingDues: widget.isDriver ? _exportPendingDues : null,
      );

  String _buildExportText() => buildPeriodReportText(
        personName: widget.personName ?? '',
        personPhone: widget.phone,
        periodLabel: context.tr('wallet_stats_period_$_statsPeriod'),
        isDriver: widget.isDriver,
        categoryLines: _exportCategoryLines,
        totalTrips: _exportTotalTrips,
        totalAmount: _exportTotalAmount,
        balance: _exportBalance,
        pendingDues: widget.isDriver ? _exportPendingDues : null,
      );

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
    setState(() => _statsLoading = true);
    try {
      // Customer spending (db/security-237) reads rides/orders directly
      // (most are paid cash/wallet-transfer outside the app, so
      // wallet_transactions would undercount), returning 'total_spent'
      // instead of the driver RPC's 'total_earnings' — normalized here so
      // _StatsSummaryRow/_CategoryStatTile below can stay generic.
      final stats = widget.isDriver
          ? await _walletRepo.getEarningsByCategory(widget.phone, _statsPeriod)
          : (await _walletRepo.getSpendingByCategory(widget.phone, _statsPeriod))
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
    setState(() => _statsLoading = true);
    try {
      final rows = widget.isDriver
          ? await _walletRepo.getEarningsCalendar(widget.phone, _drillLevel, _drillAnchor)
          : (await _walletRepo.getSpendingCalendar(widget.phone, _drillLevel, _drillAnchor))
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
          ? await _walletRepo.getDriverTripLineItems(widget.phone, dayStart, dayEnd, category, limit: limit)
          : await _walletRepo.getCustomerTripLineItems(widget.phone, dayStart, dayEnd, category, limit: limit);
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
                    Icon(categoryIcons[category] ?? Icons.receipt_long, color: categoryColors[category] ?? categoryColors['other']),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(categoryLabels[category] ?? category, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w900)),
                    ),
                    Text('${total.toStringAsFixed(0)} ج.م', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w900, color: categoryColors[category] ?? categoryColors['other'])),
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

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          context.tr(widget.isDriver ? 'wallet_stats_title' : 'wallet_spending_stats_title'),
          style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          children: statsPeriods.map((p) {
            final selected = _statsPeriod == p;
            return SelectablePill(
              label: context.tr('wallet_stats_period_$p'),
              selected: selected,
              onTap: () {
                setState(() => _statsPeriod = p);
                _loadStats();
                if (widget.allowExport) _loadExportData();
              },
            );
          }).toList(),
        ),
        if (widget.allowExport && widget.isDriver) ...[
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: _SummaryChip(label: context.tr('wallet_total_balance'), value: _exportBalance, color: AppColors.primaryDark),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _SummaryChip(label: context.tr('wallet_pending_dues_stat'), value: _exportPendingDues, color: _exportPendingDues > 0 ? AppColors.error : AppColors.textFaint),
              ),
            ],
          ),
        ],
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
        if (widget.allowExport) ...[
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => shareTextViaWhatsApp(_buildExportText()),
                  icon: const Icon(Icons.chat_bubble_outline, size: 18, color: Color(0xFF25D366)),
                  label: Text(context.tr('order_invoice_whatsapp_text')),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => printInvoice(_buildExportData()),
                  icon: const Icon(Icons.print_outlined, size: 18),
                  label: Text(context.tr('order_invoice_print')),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => downloadInvoicePdf(_buildExportData()),
                  icon: const Icon(Icons.download_outlined, size: 18),
                  label: Text(context.tr('order_invoice_download_pdf')),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => shareInvoicePdfViaWhatsApp(_buildExportData()),
                  icon: const Icon(Icons.picture_as_pdf_outlined, size: 18, color: Color(0xFF25D366)),
                  label: Text(context.tr('order_invoice_whatsapp_pdf')),
                ),
              ),
            ],
          ),
        ],
      ],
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
    final color = categoryColors[category] ?? categoryColors['other']!;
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
            child: Icon(categoryIcons[category] ?? Icons.receipt_long, color: color, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(categoryLabels[category] ?? category, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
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
    final values = subPeriods.map((s) => (s['total_earnings'] as num?)?.toDouble() ?? 0).toList();
    final maxVal = values.fold<double>(0, (m, v) => v > m ? v : m);
    final avgVal = values.isEmpty ? 0.0 : values.reduce((a, b) => a + b) / values.length;
    // The tallest bar gets the accent gold instead of plain brand teal —
    // a column of identically-colored bars makes the reader scan for the
    // tallest one themselves; coloring it does that work for them.
    final bestIndex = maxVal > 0 ? values.indexOf(maxVal) : -1;
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 14, 10, 10),
      decoration: BoxDecoration(
        color: context.surfaceColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: context.borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: subPeriods.asMap().entries.map((entry) {
              final i = entry.key;
              final s = entry.value;
              final total = values[i];
              final start = s['start'] as DateTime;
              final barHeight = maxVal > 0 ? (total / maxVal) * _chartHeight : 0.0;
              final isBest = i == bestIndex;
              return Expanded(
                child: InkWell(
                  onTap: () => onTap(start),
                  borderRadius: BorderRadius.circular(8),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      if (isBest) const Text('🏆', style: TextStyle(fontSize: 11)),
                      Text(
                        _fmt(total),
                        style: TextStyle(fontSize: 9, fontWeight: FontWeight.w800, color: isBest ? AppColors.accent : AppColors.textFaint),
                      ),
                      const SizedBox(height: 4),
                      Container(
                        height: barHeight.clamp(3.0, _chartHeight),
                        margin: const EdgeInsets.symmetric(horizontal: 3),
                        decoration: BoxDecoration(
                          color: isBest ? AppColors.accent : AppColors.primary,
                          borderRadius: const BorderRadius.vertical(top: Radius.circular(6)),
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
          if (subPeriods.length > 1) ...[
            const SizedBox(height: 10),
            Container(height: 1, color: context.borderColor),
            const SizedBox(height: 8),
            Text(
              '⌀ المتوسط: ${_fmt(avgVal)} ج.م',
              style: const TextStyle(fontSize: 10.5, color: AppColors.textFaint, fontWeight: FontWeight.w700),
              textAlign: TextAlign.center,
            ),
          ],
        ],
      ),
    );
  }
}

/// Small labeled amount card — balance/pending-dues summary shown above
/// the stats when allowExport+isDriver (moved here from the old
/// DriverFinancialReportScreen, which this section now replaces).
class _SummaryChip extends StatelessWidget {
  final String label;
  final double value;
  final Color color;
  const _SummaryChip({required this.label, required this.value, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(color: context.mutedSurface, borderRadius: BorderRadius.circular(14)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: const TextStyle(fontSize: 10, color: AppColors.textFaint, fontWeight: FontWeight.w700)),
          const SizedBox(height: 2),
          Text('${value.toStringAsFixed(0)} ج.م', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w900, color: color)),
        ],
      ),
    );
  }
}
