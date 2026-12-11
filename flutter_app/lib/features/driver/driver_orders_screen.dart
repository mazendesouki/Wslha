import 'package:flutter/material.dart';
import '../../core/i18n.dart';
import '../../core/session.dart';
import '../../core/supabase_client.dart';
import '../../core/theme.dart';
import '../../shared/widgets/branded_header.dart';
import '../../shared/widgets/order_history_sections.dart' as sections;
import '../orders/order_invoice_screen.dart';
import '../orders/orders_repository.dart';
import '../rides/ride_tracking_screen.dart';
import 'active_job_store.dart';

// A ride still assigned to this driver and not yet finished — tapping one
// of these activates it in ActiveJobStore and jumps to the home tab
// (where the real progress buttons/queue live) instead of opening a
// separate, disconnected tracking view.
const _activeRideStatuses = {'accepted', 'arrived', 'in_progress'};

const Map<String, Color> _statusColor = {
  'delivered': AppColors.success,
  'completed': AppColors.success,
  'rejected': AppColors.error,
  'cancelled': AppColors.error,
  'pending': AppColors.textFaint,
  'preparing': AppColors.accent,
  'on_the_way': AppColors.primary,
  'accepted': AppColors.primary,
  'arrived': AppColors.primary,
  'in_progress': AppColors.primary,
};

const _completedStatuses = {'delivered', 'completed'};
const _cancelledStatuses = {'cancelled', 'rejected'};

/// Same combined orders+rides feed as the customer's OrdersScreen, filtered
/// by driver_phone instead of customer_phone (fetchDriverHistory). Adds:
/// - a kind filter (رحلات/توصيل) and a period filter (اليوم/الأسبوع/الشهر)
/// - a totals summary card
/// - a status breakdown (مكتملة/ملغاة/قيد التنفيذ) with count + total each
/// - a type breakdown (توصيل/رحلات داخلية/خارجية/مطار) with counts
/// all computed client-side from the already-fetched history (same data,
/// no extra query) — driver-dashboard.astro's إحصائيات tab
/// (get_driver_trip_stats) covers rides-only lifetime breakdowns
/// server-side with real driver_earn from wallet_transactions; this is the
/// lighter, faster equivalent scoped to short time windows and orders too,
/// using each item's display total (not the post-commission driver cut).
class DriverOrdersScreen extends StatefulWidget {
  final ValueChanged<int>? onNavigateTab;
  const DriverOrdersScreen({super.key, this.onNavigateTab});

  @override
  State<DriverOrdersScreen> createState() => _DriverOrdersScreenState();
}

class _DriverOrdersScreenState extends State<DriverOrdersScreen>
    with SingleTickerProviderStateMixin {
  final _repo = OrdersRepository();
  List<HistoryItem>? _items;
  bool _loading = true;
  String? _error;
  static const _kinds = ['all', 'ride', 'order'];
  late final TabController _tabController;
  String _kindFilter = 'all'; // 'all' | 'ride' | 'order'
  int? _selectedYear; // null = all years / lifetime total
  int?
  _selectedMonth; // null = whole _selectedYear (monthly breakdown); set = one month (weekly breakdown)
  String _statusFilter = 'all'; // 'all' | 'completed' | 'cancelled' | 'active'
  String _typeFilter =
      'all'; // 'all' | 'order' | 'local' | 'external' | 'airport'
  bool _statsExpanded = true;
  final _searchCtrl = TextEditingController();
  String _search = '';

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: _kinds.length, vsync: this);
    _tabController.addListener(() {
      if (!_tabController.indexIsChanging) return;
      setState(() {
        _kindFilter = _kinds[_tabController.index];
        _statusFilter = 'all';
        _typeFilter = 'all';
      });
    });
    _searchCtrl.addListener(
      () => setState(() => _search = _searchCtrl.text.trim().toLowerCase()),
    );
    _load();
  }

  @override
  void dispose() {
    _tabController.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final session = await SessionStore.load();
    if (session == null) {
      setState(() => _loading = false);
      return;
    }
    try {
      // fetchDriverHistory() caps each of orders/rides at 50 rows — this
      // screen's "all time" status/type/month stats are derived from the
      // same list, so a driver past 50 lifetime jobs would see those
      // totals silently frozen at the cap. fetchDriverHistoryForStats()
      // is uncapped and used for both the list and the stats here.
      final items = await _repo.fetchDriverHistoryForStats(session.phone);
      if (!mounted) return;
      setState(() {
        _items = items;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  bool _withinPeriod(DateTime? date) {
    if (_selectedYear == null) return true;
    if (date == null) return false;
    final local = date.toLocal();
    if (local.year != _selectedYear) return false;
    if (_selectedMonth != null && local.month != _selectedMonth) return false;
    return true;
  }

  /// Years/months that actually have at least one job — "the months the
  /// driver has worked in", never a blank picker.
  List<int> _availableYears() {
    final years = <int>{};
    for (final it in _items ?? const <HistoryItem>[]) {
      final d = it.createdAt?.toLocal();
      if (d != null) years.add(d.year);
    }
    final list = years.toList()..sort((a, b) => b.compareTo(a));
    return list;
  }

  List<int> _availableMonths(int year) {
    final months = <int>{};
    for (final it in _items ?? const <HistoryItem>[]) {
      final d = it.createdAt?.toLocal();
      if (d != null && d.year == year) months.add(d.month);
    }
    final list = months.toList()..sort((a, b) => b.compareTo(a));
    return list;
  }

  static const _monthNameKeys = [
    'orders_month_name_1',
    'orders_month_name_2',
    'orders_month_name_3',
    'orders_month_name_4',
    'orders_month_name_5',
    'orders_month_name_6',
    'orders_month_name_7',
    'orders_month_name_8',
    'orders_month_name_9',
    'orders_month_name_10',
    'orders_month_name_11',
    'orders_month_name_12',
  ];
  String _monthName(int month) => context.tr(_monthNameKeys[month - 1]);

  String _itemStatusBucket(HistoryItem it) {
    if (_completedStatuses.contains(it.status)) return 'completed';
    if (_cancelledStatuses.contains(it.status)) return 'cancelled';
    return 'active';
  }

  String _itemTypeBucket(HistoryItem it) {
    if (it.kind == 'order') return 'order';
    return it.rideType ?? 'local';
  }

  void _toggleStatusFilter(String value) {
    setState(() => _statusFilter = _statusFilter == value ? 'all' : value);
  }

  void _toggleTypeFilter(String value) {
    setState(() => _typeFilter = _typeFilter == value ? 'all' : value);
  }

  Future<void> _openItem(HistoryItem item) async {
    if (item.kind == 'ride' && _activeRideStatuses.contains(item.status)) {
      try {
        // db/security-244 — rides lost its open SELECT grant; get_ride_by_id
        // preserves the same by-id lookup.
        final rideRows = await sb.rpc(
          'get_ride_by_id',
          params: {'p_ride_id': item.id},
        );
        if (rideRows is! List || rideRows.isEmpty)
          throw Exception('ride_not_found');
        final row = Map<String, dynamic>.from(rideRows.first as Map);
        ActiveJobStore.instance.activate(
          'ride',
          row,
          rideStep: row['status'] as String?,
        );
        widget.onNavigateTab?.call(0);
      } catch (e) {
        if (!mounted) return;
        Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) =>
                RideTrackingScreen(rideId: item.id, isDriverView: true),
          ),
        );
      }
      return;
    }
    if (!mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => item.kind == 'ride'
            ? RideTrackingScreen(rideId: item.id, isDriverView: true)
            : OrderInvoiceScreen(orderId: item.id, isDriverView: true),
      ),
    );
  }

  Widget _chip(
    String value,
    String label,
    String groupValue,
    ValueChanged<String> onSelect,
  ) {
    final selected = value == groupValue;
    return ChoiceChip(
      label: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w800,
          color: selected ? Colors.white : AppColors.textFaint,
        ),
      ),
      selected: selected,
      selectedColor: AppColors.primary,
      backgroundColor: Colors.white,
      side: BorderSide(
        color: selected ? AppColors.primary : const Color(0xFFE9ECEB),
      ),
      onSelected: (_) => onSelect(value),
    );
  }

  Widget _periodChip(String label, bool selected, VoidCallback onSelect) {
    return ChoiceChip(
      label: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w800,
          color: selected ? Colors.white : AppColors.textFaint,
        ),
      ),
      selected: selected,
      selectedColor: AppColors.primary,
      backgroundColor: Colors.white,
      side: BorderSide(
        color: selected ? AppColors.primary : const Color(0xFFE9ECEB),
      ),
      onSelected: (_) => onSelect(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final byKind = _items == null
        ? null
        : (_kindFilter == 'all'
              ? _items!
              : _items!.where((it) => it.kind == _kindFilter).toList());
    // kind+period only — the shared base both breakdowns below narrow further.
    final statsBase = byKind
        ?.where((it) => _withinPeriod(it.createdAt))
        .toList();
    // The visible list honors the status/type tile selection plus the
    // invoice search box (matches id, route/store title, or subtitle).
    final filtered = statsBase
        ?.where(
          (it) =>
              _statusFilter == 'all' || _itemStatusBucket(it) == _statusFilter,
        )
        .where(
          (it) => _typeFilter == 'all' || _itemTypeBucket(it) == _typeFilter,
        )
        .where(
          (it) =>
              _search.isEmpty ||
              it.id.toLowerCase().contains(_search) ||
              it.title.toLowerCase().contains(_search) ||
              it.subtitle.toLowerCase().contains(_search),
        )
        .toList();

    // The summary banner + its breakdown follow the year/month picker —
    // see orders_screen.dart's identical comment for the full rationale.
    final periodItems = statsBase ?? const <HistoryItem>[];
    final periodCount = periodItems.length;
    num periodTotal = 0;
    for (final it in periodItems) {
      if (_completedStatuses.contains(it.status)) periodTotal += it.total;
    }
    final Map<int, List<HistoryItem>> byMonth = {};
    final Map<int, List<HistoryItem>> byWeek = {};
    if (_selectedYear != null && _selectedMonth == null) {
      for (final it in periodItems) {
        final d = it.createdAt?.toLocal();
        if (d == null) continue;
        byMonth.putIfAbsent(d.month, () => []).add(it);
      }
    } else if (_selectedYear != null && _selectedMonth != null) {
      for (final it in periodItems) {
        final d = it.createdAt?.toLocal();
        if (d == null) continue;
        final week = ((d.day - 1) ~/ 7) + 1;
        byWeek.putIfAbsent(week, () => []).add(it);
      }
    }
    final monthKeys = byMonth.keys.toList()..sort((a, b) => b.compareTo(a));
    final weekKeys = byWeek.keys.toList()..sort();
    final String periodCountLabel = _selectedYear == null
        ? context.tr('driver_orders_count_label_all_time')
        : _selectedMonth == null
        ? context.tr('driver_orders_count_label_year')
        : context.tr('driver_orders_month_count_label');
    final String periodCostLabel = _selectedYear == null
        ? context.tr('driver_orders_cost_label_all_time')
        : _selectedMonth == null
        ? context.tr('driver_orders_cost_label_year')
        : context.tr('driver_orders_month_earnings_label');

    // Status counts are scoped by the selected type tile, so tapping
    // "داخلي" narrows مكتملة/ملغاة/قيد التنفيذ to داخلي rides only.
    final statusScope = _typeFilter == 'all'
        ? statsBase
        : statsBase?.where((it) => _itemTypeBucket(it) == _typeFilter).toList();
    // Type counts are scoped by the selected status tile, symmetrically.
    final typeScope = _statusFilter == 'all'
        ? statsBase
        : statsBase
              ?.where((it) => _itemStatusBucket(it) == _statusFilter)
              .toList();

    num totalEarn = 0;
    int completedCount = 0;
    int cancelledCount = 0;
    num cancelledTotal = 0;
    int activeCount = 0;
    num activeTotal = 0;
    if (statusScope != null) {
      for (final it in statusScope) {
        if (_completedStatuses.contains(it.status)) {
          totalEarn += it.total;
          completedCount++;
        } else if (_cancelledStatuses.contains(it.status)) {
          cancelledCount++;
          cancelledTotal += it.total;
        } else {
          activeCount++;
          activeTotal += it.total;
        }
      }
    }

    int deliveryCount = 0;
    int localCount = 0;
    int externalCount = 0;
    int airportCount = 0;
    if (typeScope != null) {
      for (final it in typeScope) {
        if (it.kind == 'order') {
          deliveryCount++;
        } else {
          switch (it.rideType) {
            case 'external':
              externalCount++;
            case 'airport':
              airportCount++;
            default:
              localCount++;
          }
        }
      }
    }

    return Scaffold(
      backgroundColor: context.mutedSurface,
      body: SafeArea(
        child: Column(
          children: [
            BrandedHeader(title: context.tr('driver_orders_title')),
            Expanded(
              child: Column(
                children: [
                  Container(
                    margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                    decoration: BoxDecoration(
                      color: context.surfaceColor,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: context.borderColor),
                    ),
                    child: TabBar(
                      controller: _tabController,
                      labelColor: Colors.white,
                      unselectedLabelColor: AppColors.textFaint,
                      labelStyle: const TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 13,
                      ),
                      indicator: BoxDecoration(
                        color: AppColors.primary,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      indicatorSize: TabBarIndicatorSize.tab,
                      dividerColor: Colors.transparent,
                      padding: const EdgeInsets.all(4),
                      tabs: [
                        Tab(text: context.tr('driver_orders_tab_all')),
                        Tab(text: context.tr('driver_orders_tab_rides')),
                        Tab(text: context.tr('driver_orders_tab_delivery')),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                    child: sections.chipScrollRow([
                      _periodChip(
                        context.tr('orders_year_all'),
                        _selectedYear == null,
                        () => setState(() {
                          _selectedYear = null;
                          _selectedMonth = null;
                        }),
                      ),
                      for (final y in _availableYears())
                        _periodChip(
                          '$y',
                          _selectedYear == y,
                          () => setState(() {
                            _selectedYear = y;
                            _selectedMonth = null;
                          }),
                        ),
                    ]),
                  ),
                  if (_selectedYear != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: sections.chipScrollRow([
                        _periodChip(
                          context.tr('orders_month_all'),
                          _selectedMonth == null,
                          () => setState(() => _selectedMonth = null),
                        ),
                        for (final m in _availableMonths(_selectedYear!))
                          _periodChip(
                            _monthName(m),
                            _selectedMonth == m,
                            () => setState(() => _selectedMonth = m),
                          ),
                      ]),
                    ),
                  if (statsBase != null && statsBase.isNotEmpty) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Material(
                            color: Colors.transparent,
                            child: InkWell(
                              borderRadius: BorderRadius.circular(14),
                              onTap: () => setState(
                                () => _statsExpanded = !_statsExpanded,
                              ),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 10,
                                ),
                                decoration: BoxDecoration(
                                  gradient: const LinearGradient(
                                    colors: [
                                      AppColors.primary,
                                      Color(0xFF0E4D3D),
                                    ],
                                    begin: Alignment.topRight,
                                    end: Alignment.bottomLeft,
                                  ),
                                  borderRadius: BorderRadius.circular(14),
                                ),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Row(
                                        children: [
                                          sections.summaryStat(
                                            '$periodCount',
                                            periodCountLabel,
                                          ),
                                          const SizedBox(width: 18),
                                          Container(
                                            width: 1,
                                            height: 26,
                                            color: Colors.white24,
                                          ),
                                          const SizedBox(width: 18),
                                          sections.summaryStat(
                                            '${periodTotal.toStringAsFixed(0)} ${context.tr('driver_orders_currency')}',
                                            periodCostLabel,
                                          ),
                                        ],
                                      ),
                                    ),
                                    Icon(
                                      _statsExpanded
                                          ? Icons.expand_less
                                          : Icons.expand_more,
                                      color: Colors.white,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          if (_statsExpanded) ...[
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                Expanded(
                                  child: _statusTile(
                                    '✅',
                                    context.tr(
                                      'driver_orders_status_completed',
                                    ),
                                    completedCount,
                                    totalEarn,
                                    AppColors.success,
                                    selected: _statusFilter == 'completed',
                                    onTap: () =>
                                        _toggleStatusFilter('completed'),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: _statusTile(
                                    '❌',
                                    context.tr(
                                      'driver_orders_status_cancelled',
                                    ),
                                    cancelledCount,
                                    cancelledTotal,
                                    AppColors.error,
                                    selected: _statusFilter == 'cancelled',
                                    onTap: () =>
                                        _toggleStatusFilter('cancelled'),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: _statusTile(
                                    '⏳',
                                    context.tr('driver_orders_status_active'),
                                    activeCount,
                                    activeTotal,
                                    AppColors.accent,
                                    selected: _statusFilter == 'active',
                                    onTap: () => _toggleStatusFilter('active'),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                Expanded(
                                  child: _typeTile(
                                    '🛵',
                                    context.tr('driver_orders_type_delivery'),
                                    deliveryCount,
                                    selected: _typeFilter == 'order',
                                    onTap: () => _toggleTypeFilter('order'),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: _typeTile(
                                    '🚗',
                                    context.tr('driver_orders_type_local'),
                                    localCount,
                                    selected: _typeFilter == 'local',
                                    onTap: () => _toggleTypeFilter('local'),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: _typeTile(
                                    '🛣️',
                                    context.tr('driver_orders_type_external'),
                                    externalCount,
                                    selected: _typeFilter == 'external',
                                    onTap: () => _toggleTypeFilter('external'),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: _typeTile(
                                    '✈️',
                                    context.tr('driver_orders_type_airport'),
                                    airportCount,
                                    selected: _typeFilter == 'airport',
                                    onTap: () => _toggleTypeFilter('airport'),
                                  ),
                                ),
                              ],
                            ),
                            if (monthKeys.isNotEmpty) ...[
                              const SizedBox(height: 8),
                              Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: context.surfaceColor,
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: context.borderColor,
                                  ),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.spaceBetween,
                                      children: [
                                        Text(
                                          context.tr(
                                            'orders_monthly_breakdown_title',
                                          ),
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w900,
                                            fontSize: 12,
                                          ),
                                        ),
                                        Text(
                                          '$_selectedYear',
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w900,
                                            fontSize: 12,
                                            color: AppColors.textFaint,
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 6),
                                    for (final m in monthKeys)
                                      InkWell(
                                        borderRadius: BorderRadius.circular(8),
                                        onTap: () =>
                                            setState(() => _selectedMonth = m),
                                        child: _weekRow(
                                          _monthName(m),
                                          byMonth[m]!.length,
                                          byMonth[m]!
                                              .where(
                                                (it) => _completedStatuses
                                                    .contains(it.status),
                                              )
                                              .fold<num>(
                                                0,
                                                (sum, it) => sum + it.total,
                                              ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ],
                            if (weekKeys.isNotEmpty) ...[
                              const SizedBox(height: 8),
                              Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: context.surfaceColor,
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: context.borderColor,
                                  ),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.spaceBetween,
                                      children: [
                                        Text(
                                          context.tr(
                                            'driver_orders_weekly_breakdown_title',
                                          ),
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w900,
                                            fontSize: 12,
                                          ),
                                        ),
                                        Text(
                                          '${_monthName(_selectedMonth!)} $_selectedYear',
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w900,
                                            fontSize: 12,
                                            color: AppColors.textFaint,
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 6),
                                    for (final w in weekKeys)
                                      _weekRow(
                                        '${context.tr('driver_orders_week_label_prefix')} $w (${(w - 1) * 7 + 1}–${w * 7})',
                                        byWeek[w]!.length,
                                        byWeek[w]!
                                            .where(
                                              (it) => _completedStatuses
                                                  .contains(it.status),
                                            )
                                            .fold<num>(
                                              0,
                                              (sum, it) => sum + it.total,
                                            ),
                                      ),
                                  ],
                                ),
                              ),
                            ],
                          ],
                        ],
                      ),
                    ),
                  ],
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: TextField(
                      controller: _searchCtrl,
                      decoration: InputDecoration(
                        hintText: context.tr('driver_orders_search_hint'),
                        prefixIcon: const Icon(Icons.search, size: 20),
                        suffixIcon: _search.isNotEmpty
                            ? IconButton(
                                icon: const Icon(Icons.close, size: 18),
                                onPressed: _searchCtrl.clear,
                              )
                            : null,
                        isDense: true,
                        filled: true,
                        fillColor: context.surfaceColor,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(color: context.borderColor),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(color: context.borderColor),
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    child: _loading
                        ? const Center(child: CircularProgressIndicator())
                        : _error != null
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Text(
                                    '⚠️',
                                    style: TextStyle(fontSize: 40),
                                  ),
                                  const SizedBox(height: 12),
                                  Text(
                                    _error!,
                                    style: const TextStyle(
                                      fontSize: 11,
                                      color: AppColors.error,
                                    ),
                                    textAlign: TextAlign.center,
                                  ),
                                  const SizedBox(height: 16),
                                  OutlinedButton(
                                    onPressed: _load,
                                    child: Text(
                                      context.tr('driver_orders_retry'),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          )
                        : (filtered == null || filtered.isEmpty)
                        ? Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Text(
                                  '📦',
                                  style: TextStyle(fontSize: 48),
                                ),
                                const SizedBox(height: 12),
                                Text(
                                  _search.isNotEmpty
                                      ? '${context.tr('driver_orders_empty_search_prefix')} "${_searchCtrl.text}"'
                                      : _statusFilter != 'all' ||
                                            _typeFilter != 'all'
                                      ? context.tr(
                                          'driver_orders_empty_filtered',
                                        )
                                      : _kindFilter == 'all'
                                      ? context.tr('driver_orders_empty_all')
                                      : _kindFilter == 'ride'
                                      ? context.tr('driver_orders_empty_rides')
                                      : context.tr(
                                          'driver_orders_empty_delivery',
                                        ),
                                  style: const TextStyle(
                                    color: AppColors.textFaint,
                                  ),
                                  textAlign: TextAlign.center,
                                ),
                              ],
                            ),
                          )
                        : RefreshIndicator(
                            onRefresh: _load,
                            child: ListView.separated(
                              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                              itemCount: filtered.length,
                              separatorBuilder: (_, _) =>
                                  const SizedBox(height: 10),
                              itemBuilder: (context, i) {
                                final item = filtered[i];
                                final color =
                                    _statusColor[item.status] ??
                                    AppColors.textFaint;
                                return Material(
                                  color: context.surfaceColor,
                                  borderRadius: BorderRadius.circular(14),
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(14),
                                    onTap: () => _openItem(item),
                                    child: Container(
                                      padding: const EdgeInsets.all(14),
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(14),
                                        boxShadow: const [
                                          BoxShadow(
                                            color: Color(0x0F000000),
                                            blurRadius: 8,
                                            offset: Offset(0, 2),
                                          ),
                                        ],
                                      ),
                                      child: Row(
                                        children: [
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  item.title,
                                                  style: const TextStyle(
                                                    fontWeight: FontWeight.w900,
                                                    fontSize: 13,
                                                  ),
                                                ),
                                                const SizedBox(height: 4),
                                                Text(
                                                  item.subtitle,
                                                  style: TextStyle(
                                                    fontSize: 11,
                                                    color: color,
                                                    fontWeight: FontWeight.w700,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                          Text(
                                            '${item.total} ${context.tr('driver_orders_currency')}',
                                            style: const TextStyle(
                                              fontWeight: FontWeight.w900,
                                              fontSize: 14,
                                              color: AppColors.primary,
                                            ),
                                          ),
                                          const SizedBox(width: 4),
                                          const Icon(
                                            Icons.chevron_left,
                                            color: AppColors.textFaint,
                                            size: 18,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _weekRow(String label, int count, num total) {
    return sections.weekRow(
      label,
      '$count ${context.tr('driver_orders_week_row_suffix')} ${total.toStringAsFixed(0)} ${context.tr('driver_orders_currency')}',
    );
  }

  Widget _statusTile(
    String emoji,
    String label,
    int count,
    num total,
    Color color, {
    bool selected = false,
    VoidCallback? onTap,
  }) {
    return sections.statusTile(
      emoji,
      label,
      count,
      color,
      background: selected ? color.withValues(alpha: 0.12) : Colors.white,
      borderColor: color.withValues(alpha: selected ? 0.9 : 0.25),
      totalText:
          '${total.toStringAsFixed(0)} ${context.tr('driver_orders_currency')}',
      selected: selected,
      onTap: onTap,
    );
  }

  Widget _typeTile(
    String emoji,
    String label,
    int count, {
    bool selected = false,
    VoidCallback? onTap,
  }) {
    return sections.typeTile(
      emoji,
      label,
      count,
      background: selected
          ? AppColors.primary.withValues(alpha: 0.1)
          : Colors.white,
      borderColor: selected ? AppColors.primary : const Color(0xFFE5E7EB),
      countColor: selected ? AppColors.primary : Colors.black87,
      labelColor: selected ? AppColors.primary : AppColors.textFaint,
      selected: selected,
      onTap: onTap,
    );
  }
}
