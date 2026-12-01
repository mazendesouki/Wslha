import 'package:flutter/material.dart';
import '../../core/i18n.dart';
import '../../core/session.dart';
import '../../core/theme.dart';
import '../../shared/widgets/branded_header.dart';
import '../airport/airport_screen.dart';
import '../rides/places_service.dart' show PlaceResult;
import '../rides/ride_tracking_screen.dart';
import '../rides/rides_screen.dart';
import '../stores/cart_store.dart';
import '../stores/store_detail_screen.dart';
import '../stores/stores_models.dart';
import '../stores/stores_repository.dart';
import 'order_invoice_screen.dart';
import 'orders_repository.dart';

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

/// Same combined orders+rides feed as the driver's DriverOrdersScreen, just
/// filtered by customer_phone (fetchHistory) instead of driver_phone —
/// mirrors the same kind/period filters, status breakdown (مكتملة/ملغاة/
/// قيد التنفيذ) and type breakdown (توصيل/داخلي/خارجي/مطار), so both
/// apps read as the same product.
class OrdersScreen extends StatefulWidget {
  const OrdersScreen({super.key});

  @override
  State<OrdersScreen> createState() => _OrdersScreenState();
}

class _OrdersScreenState extends State<OrdersScreen> with SingleTickerProviderStateMixin {
  final _repo = OrdersRepository();
  List<HistoryItem>? _items;
  bool _loading = true;
  String? _error;
  static const _kinds = ['all', 'ride', 'order'];
  late final TabController _tabController;
  String _kindFilter = 'all'; // 'all' | 'ride' | 'order'
  int? _selectedYear; // null = all years / lifetime total
  int? _selectedMonth; // null = whole _selectedYear (monthly breakdown); set = one month (weekly breakdown)
  String _statusFilter = 'all'; // 'all' | 'completed' | 'cancelled' | 'active'
  String _typeFilter = 'all'; // 'all' | 'order' | 'local' | 'external' | 'airport'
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
    _searchCtrl.addListener(() => setState(() => _search = _searchCtrl.text.trim().toLowerCase()));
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
      // fetchHistory() caps each of orders/rides at 50 rows — fine for a
      // recent-activity list, but this screen also derives "all time"
      // stats (status/type breakdown, month/week totals) from the same
      // list, which silently froze those totals at the cap for any
      // customer past 50 lifetime rows. fetchHistoryForStats() is
      // uncapped and used for both the list and the stats here so the
      // two can never show inconsistent numbers.
      final items = await _repo.fetchHistoryForStats(session.phone);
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

  /// "احجز تاني"/"اطلب تاني" — same rebook flow as invoices_screen.dart's
  /// فواتيري list, added here too since this "الطلبات" tab (bottom nav) is
  /// the ride/order history screen customers actually use day to day.
  /// Distance/fare (rides) and prices/availability (delivery) are always
  /// recomputed fresh on the booking/store screen — never copied from the
  /// old item.
  void _rebook(HistoryItem item) {
    if (item.kind == 'order') {
      _reorderDelivery(item);
      return;
    }
    if (item.fromLat == null || item.fromLng == null || item.toLat == null || item.toLng == null) return;
    final from = PlaceResult(item.fromArea ?? '', item.fromLat!, item.fromLng!);
    final to = PlaceResult(item.toArea ?? '', item.toLat!, item.toLng!);
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => item.rideType == 'airport' ? AirportScreen(initialFrom: from, initialAirport: to) : RidesScreen(initialFrom: from, initialTo: to),
    ));
  }

  Future<void> _reorderDelivery(HistoryItem item) async {
    final storeId = item.storeId;
    final items = item.items;
    if (storeId == null || items == null || items.isEmpty) return;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );

    final repo = StoresRepository();
    StoreRow? store;
    List<ProductRow> products = [];
    try {
      store = await repo.fetchStore(storeId);
      if (store != null) {
        products = (await repo.fetchProducts(storeId)).where((p) => p.isAvailable).toList();
      }
    } catch (_) {
      store = null;
    }

    if (!mounted) return;
    Navigator.of(context).pop();

    if (store == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.tr('invoices_reorder_store_unavailable'))),
      );
      return;
    }

    final cart = CartStore.instance;
    if (cart.storeId != null && cart.storeId != store.id) cart.clear();
    var missing = 0;
    for (final it in items) {
      final productId = it['id'] as String?;
      final qty = (it['qty'] as num?)?.toInt() ?? 1;
      ProductRow? product;
      for (final p in products) {
        if (p.id == productId) {
          product = p;
          break;
        }
      }
      if (product == null) {
        missing++;
        continue;
      }
      cart.setQty(store, product, qty);
    }

    if (!mounted) return;
    if (missing > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${context.tr('invoices_reorder_some_unavailable_prefix')} $missing ${context.tr('invoices_reorder_some_unavailable_suffix')}')),
      );
    }
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => StoreDetailScreen(store: store!)));
  }

  // created_at comes back from Supabase as UTC — year/month are compared
  // against the LOCAL date (see _withinPeriod), same fix as the old
  // per-day filter used, so a late-night Cairo order isn't misfiled under
  // the previous UTC day/month/year.
  bool _withinPeriod(DateTime? date) {
    if (_selectedYear == null) return true;
    if (date == null) return false;
    final local = date.toLocal();
    if (local.year != _selectedYear) return false;
    if (_selectedMonth != null && local.month != _selectedMonth) return false;
    return true;
  }

  /// Years that actually have at least one order/ride — "the months/years
  /// the client has worked in", never a blank 12-month/N-year picker.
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
    'orders_month_name_1', 'orders_month_name_2', 'orders_month_name_3', 'orders_month_name_4',
    'orders_month_name_5', 'orders_month_name_6', 'orders_month_name_7', 'orders_month_name_8',
    'orders_month_name_9', 'orders_month_name_10', 'orders_month_name_11', 'orders_month_name_12',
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

  Widget _chip(String value, String label, String groupValue, ValueChanged<String> onSelect) {
    final selected = value == groupValue;
    return ChoiceChip(
      label: Text(label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: selected ? Colors.white : context.bodyText)),
      selected: selected,
      selectedColor: AppColors.primary,
      backgroundColor: context.surfaceColor,
      side: BorderSide(color: selected ? AppColors.primary : context.borderColor),
      onSelected: (_) => onSelect(value),
    );
  }

  Widget _periodChip(String label, bool selected, VoidCallback onSelect) {
    return ChoiceChip(
      label: Text(label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: selected ? Colors.white : context.bodyText)),
      selected: selected,
      selectedColor: AppColors.primary,
      backgroundColor: context.surfaceColor,
      side: BorderSide(color: selected ? AppColors.primary : context.borderColor),
      onSelected: (_) => onSelect(),
    );
  }

  /// A single-line horizontally-scrolling chip row — the year/month picker
  /// previously used Wrap, which pushed every chip past the first row's
  /// width onto a new line, eating vertical space before any real data
  /// was visible (reported from a screenshot with years+months wrapping
  /// across 3 rows). A fixed-height scrollable row keeps the picker to one
  /// line no matter how many years/months an account has activity in.
  Widget _chipScrollRow(List<Widget> chips) {
    return SizedBox(
      height: 40,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: chips.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (_, i) => chips[i],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final byKind = _items == null
        ? null
        : (_kindFilter == 'all' ? _items! : _items!.where((it) => it.kind == _kindFilter).toList());
    // kind+period only — the shared base both breakdowns below narrow further.
    final statsBase = byKind?.where((it) => _withinPeriod(it.createdAt)).toList();
    // The visible list honors the status/type tile selection plus the
    // invoice search box (matches id, route/store title, or subtitle).
    final filtered = statsBase
        ?.where((it) => _statusFilter == 'all' || _itemStatusBucket(it) == _statusFilter)
        .where((it) => _typeFilter == 'all' || _itemTypeBucket(it) == _typeFilter)
        .where((it) =>
            _search.isEmpty ||
            it.id.toLowerCase().contains(_search) ||
            it.title.toLowerCase().contains(_search) ||
            it.subtitle.toLowerCase().contains(_search))
        .toList();

    // The summary banner + its breakdown follow the year/month picker:
    // no year selected → lifetime total (no month/week split, just the
    // status/type tiles below); a year with no month selected → that
    // year's total + a month-by-month split; a year AND month selected →
    // that month's total + its week-by-week split.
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
        ? context.tr('orders_count_label_all_time')
        : _selectedMonth == null
            ? context.tr('orders_count_label_year')
            : context.tr('orders_month_count_label');
    final String periodCostLabel = _selectedYear == null
        ? context.tr('orders_cost_label_all_time')
        : _selectedMonth == null
            ? context.tr('orders_cost_label_year')
            : context.tr('orders_month_cost_label');

    // Status counts are scoped by the selected type tile, so tapping
    // "داخلي" narrows مكتملة/ملغاة/قيد التنفيذ to داخلي rides only.
    final statusScope = _typeFilter == 'all' ? statsBase : statsBase?.where((it) => _itemTypeBucket(it) == _typeFilter).toList();
    // Type counts are scoped by the selected status tile, symmetrically.
    final typeScope = _statusFilter == 'all' ? statsBase : statsBase?.where((it) => _itemStatusBucket(it) == _statusFilter).toList();

    num totalSpent = 0;
    int completedCount = 0;
    int cancelledCount = 0;
    num cancelledTotal = 0;
    int activeCount = 0;
    num activeTotal = 0;
    if (statusScope != null) {
      for (final it in statusScope) {
        if (_completedStatuses.contains(it.status)) {
          totalSpent += it.total;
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
            BrandedHeader(title: context.tr('orders_title')),
            Expanded(
              child: Column(
        children: [
          Container(
            margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            decoration: BoxDecoration(color: context.surfaceColor, borderRadius: BorderRadius.circular(12), border: Border.all(color: context.borderColor)),
            child: TabBar(
              controller: _tabController,
              labelColor: Colors.white,
              unselectedLabelColor: AppColors.textFaint,
              labelStyle: const TextStyle(fontWeight: FontWeight.w900, fontSize: 13),
              indicator: BoxDecoration(color: AppColors.primary, borderRadius: BorderRadius.circular(10)),
              indicatorSize: TabBarIndicatorSize.tab,
              dividerColor: Colors.transparent,
              padding: const EdgeInsets.all(4),
              tabs: [
                Tab(text: context.tr('orders_tab_all')),
                Tab(text: context.tr('orders_tab_rides')),
                Tab(text: context.tr('orders_tab_delivery')),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
            child: _chipScrollRow([
              _periodChip(context.tr('orders_year_all'), _selectedYear == null, () => setState(() {
                    _selectedYear = null;
                    _selectedMonth = null;
                  })),
              for (final y in _availableYears())
                _periodChip('$y', _selectedYear == y, () => setState(() {
                      _selectedYear = y;
                      _selectedMonth = null;
                    })),
            ]),
          ),
          if (_selectedYear != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: _chipScrollRow([
                _periodChip(context.tr('orders_month_all'), _selectedMonth == null, () => setState(() => _selectedMonth = null)),
                for (final m in _availableMonths(_selectedYear!))
                  _periodChip(_monthName(m), _selectedMonth == m, () => setState(() => _selectedMonth = m)),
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
                      onTap: () => setState(() => _statsExpanded = !_statsExpanded),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        decoration: BoxDecoration(
                          gradient: const LinearGradient(
                            colors: [AppColors.primary, Color(0xFF0E4D3D)],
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
                                  _summaryStat('$periodCount', periodCountLabel),
                                  const SizedBox(width: 18),
                                  Container(width: 1, height: 26, color: Colors.white24),
                                  const SizedBox(width: 18),
                                  _summaryStat('${periodTotal.toStringAsFixed(0)} ج.م', periodCostLabel),
                                ],
                              ),
                            ),
                            Icon(_statsExpanded ? Icons.expand_less : Icons.expand_more, color: Colors.white),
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
                          child: _statusTile('✅', context.tr('orders_status_completed'), completedCount, totalSpent, AppColors.success,
                              selected: _statusFilter == 'completed', onTap: () => _toggleStatusFilter('completed')),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _statusTile('❌', context.tr('orders_status_cancelled'), cancelledCount, cancelledTotal, AppColors.error,
                              selected: _statusFilter == 'cancelled', onTap: () => _toggleStatusFilter('cancelled')),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _statusTile('⏳', context.tr('orders_status_active'), activeCount, activeTotal, AppColors.accent,
                              selected: _statusFilter == 'active', onTap: () => _toggleStatusFilter('active')),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(child: _typeTile('🛵', context.tr('orders_type_delivery'), deliveryCount, selected: _typeFilter == 'order', onTap: () => _toggleTypeFilter('order'))),
                        const SizedBox(width: 8),
                        Expanded(child: _typeTile('🚗', context.tr('orders_type_local'), localCount, selected: _typeFilter == 'local', onTap: () => _toggleTypeFilter('local'))),
                        const SizedBox(width: 8),
                        Expanded(child: _typeTile('🛣️', context.tr('orders_type_external'), externalCount, selected: _typeFilter == 'external', onTap: () => _toggleTypeFilter('external'))),
                        const SizedBox(width: 8),
                        Expanded(child: _typeTile('✈️', context.tr('orders_type_airport'), airportCount, selected: _typeFilter == 'airport', onTap: () => _toggleTypeFilter('airport'))),
                      ],
                    ),
                    if (monthKeys.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(color: context.surfaceColor, borderRadius: BorderRadius.circular(12), border: Border.all(color: context.borderColor)),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(context.tr('orders_monthly_breakdown_title'), style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 12)),
                                Text('$_selectedYear', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 12, color: AppColors.textFaint)),
                              ],
                            ),
                            const SizedBox(height: 6),
                            for (final m in monthKeys)
                              InkWell(
                                borderRadius: BorderRadius.circular(8),
                                onTap: () => setState(() => _selectedMonth = m),
                                child: _weekRow(
                                  _monthName(m),
                                  byMonth[m]!.length,
                                  byMonth[m]!.where((it) => _completedStatuses.contains(it.status)).fold<num>(0, (sum, it) => sum + it.total),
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
                        decoration: BoxDecoration(color: context.surfaceColor, borderRadius: BorderRadius.circular(12), border: Border.all(color: context.borderColor)),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(context.tr('orders_weekly_breakdown_title'), style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 12)),
                                Text('${_monthName(_selectedMonth!)} $_selectedYear', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 12, color: AppColors.textFaint)),
                              ],
                            ),
                            const SizedBox(height: 6),
                            for (final w in weekKeys)
                              _weekRow(
                                '${context.tr('orders_week_label_prefix')} $w (${(w - 1) * 7 + 1}–${w * 7})',
                                byWeek[w]!.length,
                                byWeek[w]!.where((it) => _completedStatuses.contains(it.status)).fold<num>(0, (sum, it) => sum + it.total),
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
                hintText: context.tr('orders_search_hint'),
                prefixIcon: const Icon(Icons.search, size: 20),
                suffixIcon: _search.isNotEmpty ? IconButton(icon: const Icon(Icons.close, size: 18), onPressed: _searchCtrl.clear) : null,
                isDense: true,
                filled: true,
                fillColor: context.surfaceColor,
                contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: context.borderColor)),
                enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: context.borderColor)),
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
                              const Text('⚠️', style: TextStyle(fontSize: 40)),
                              const SizedBox(height: 12),
                              Text(_error!, style: const TextStyle(fontSize: 11, color: AppColors.error), textAlign: TextAlign.center),
                              const SizedBox(height: 16),
                              OutlinedButton(onPressed: _load, child: Text(context.tr('orders_retry'))),
                            ],
                          ),
                        ),
                      )
                    : (filtered == null || filtered.isEmpty)
                        ? Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Text('📦', style: TextStyle(fontSize: 48)),
                                const SizedBox(height: 12),
                                Text(
                                  _search.isNotEmpty
                                      ? '${context.tr('orders_no_search_results_prefix')} "${_searchCtrl.text}"'
                                      : _statusFilter != 'all' || _typeFilter != 'all'
                                          ? context.tr('orders_no_filter_results')
                                          : _kindFilter == 'all'
                                              ? context.tr('orders_no_history')
                                              : _kindFilter == 'ride'
                                                  ? context.tr('orders_no_rides_period')
                                                  : context.tr('orders_no_delivery_period'),
                                  style: const TextStyle(color: AppColors.textFaint),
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
                              separatorBuilder: (_, _) => const SizedBox(height: 10),
                              itemBuilder: (context, i) {
                                final item = filtered[i];
                                final color = _statusColor[item.status] ?? AppColors.textFaint;
                                final isRide = item.kind == 'ride';
                                final canRebook = isRide
                                    ? (item.fromLat != null && item.fromLng != null && item.toLat != null && item.toLng != null)
                                    : (item.storeId != null && item.items != null && item.items!.isNotEmpty);
                                return Material(
                                  color: context.surfaceColor,
                                  borderRadius: BorderRadius.circular(16),
                                  child: Column(
                                    children: [
                                  InkWell(
                                    borderRadius: canRebook ? const BorderRadius.vertical(top: Radius.circular(16)) : BorderRadius.circular(16),
                                    onTap: () => Navigator.of(context).push(
                                      MaterialPageRoute(
                                        builder: (_) => isRide
                                            ? RideTrackingScreen(rideId: item.id)
                                            : OrderInvoiceScreen(orderId: item.id),
                                      ),
                                    ),
                                    child: Container(
                                      padding: const EdgeInsets.all(14),
                                      decoration: BoxDecoration(
                                        borderRadius: canRebook ? const BorderRadius.vertical(top: Radius.circular(16)) : BorderRadius.circular(16),
                                        border: Border.all(color: context.borderColor),
                                      ),
                                      child: Row(
                                        children: [
                                          Container(
                                            width: 42,
                                            height: 42,
                                            alignment: Alignment.center,
                                            decoration: BoxDecoration(
                                              color: (isRide ? AppColors.primary : AppColors.accent).withValues(alpha: 0.12),
                                              borderRadius: BorderRadius.circular(13),
                                            ),
                                            child: Text(isRide ? '🚖' : '📦', style: const TextStyle(fontSize: 19)),
                                          ),
                                          const SizedBox(width: 12),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                Text(item.title, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 13)),
                                                const SizedBox(height: 4),
                                                Row(
                                                  children: [
                                                    Container(width: 6, height: 6, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
                                                    const SizedBox(width: 5),
                                                    Text(item.subtitle, style: TextStyle(fontSize: 11, color: color, fontWeight: FontWeight.w700)),
                                                  ],
                                                ),
                                                if (item.createdAt != null) ...[
                                                  const SizedBox(height: 4),
                                                  Text(
                                                    _formatDate(item.createdAt!),
                                                    style: const TextStyle(fontSize: 10, color: AppColors.textFaint),
                                                  ),
                                                ],
                                              ],
                                            ),
                                          ),
                                          Text('${item.total} ج.م', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14, color: AppColors.primary)),
                                          const SizedBox(width: 4),
                                          const Icon(Icons.chevron_left, color: AppColors.textFaint, size: 18),
                                        ],
                                      ),
                                    ),
                                  ),
                                  if (canRebook)
                                    InkWell(
                                      borderRadius: const BorderRadius.vertical(bottom: Radius.circular(16)),
                                      onTap: () => _rebook(item),
                                      child: Container(
                                        width: double.infinity,
                                        padding: const EdgeInsets.symmetric(vertical: 8),
                                        decoration: BoxDecoration(
                                          borderRadius: const BorderRadius.vertical(bottom: Radius.circular(16)),
                                          border: Border.all(color: context.borderColor),
                                          color: AppColors.primary.withValues(alpha: 0.06),
                                        ),
                                        child: Text(
                                          '🔁 ${isRide ? context.tr('invoices_rebook') : context.tr('invoices_reorder')}',
                                          textAlign: TextAlign.center,
                                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: AppColors.primary),
                                        ),
                                      ),
                                    ),
                                    ],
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

  Widget _summaryStat(String value, String label) {
    return Column(
      children: [
        Text(value, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 18)),
        const SizedBox(height: 2),
        Text(label, style: const TextStyle(color: Colors.white70, fontSize: 11, fontWeight: FontWeight.w700)),
      ],
    );
  }

  Widget _weekRow(String label, int count, num total) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: AppColors.textFaint)),
          Text('$count ${context.tr('orders_trip_or_order_count_label')} — ${total.toStringAsFixed(0)} ج.م', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: context.bodyText)),
        ],
      ),
    );
  }

  Widget _statusTile(String emoji, String label, int count, num total, Color color,
      {bool selected = false, VoidCallback? onTap}) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
          decoration: BoxDecoration(
            color: selected ? color.withValues(alpha: 0.12) : context.surfaceColor,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: selected ? color : context.borderColor, width: selected ? 1.6 : 1),
          ),
          child: Column(
            children: [
              Text('$emoji $count', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 19, color: color)),
              const SizedBox(height: 2),
              Text(label, style: const TextStyle(fontSize: 10, color: AppColors.textFaint, fontWeight: FontWeight.w700)),
              Text('${total.toStringAsFixed(0)} ج.م', style: TextStyle(fontSize: 10, color: color, fontWeight: FontWeight.w700)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _typeTile(String emoji, String label, int count, {bool selected = false, VoidCallback? onTap}) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
          decoration: BoxDecoration(
            color: selected ? AppColors.primary.withValues(alpha: 0.1) : context.surfaceColor,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: selected ? AppColors.primary : context.borderColor, width: selected ? 1.6 : 1),
          ),
          child: Column(
            children: [
              Text(emoji, style: const TextStyle(fontSize: 15)),
              const SizedBox(height: 3),
              Text(
                '$count',
                style: TextStyle(fontWeight: FontWeight.w900, fontSize: 18, color: selected ? AppColors.primary : context.bodyText),
              ),
              const SizedBox(height: 2),
              Text(
                label,
                style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: selected ? AppColors.primary : AppColors.textFaint),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _formatDate(DateTime d) {
    final local = d.toLocal();
    return '${local.year}/${local.month.toString().padLeft(2, '0')}/${local.day.toString().padLeft(2, '0')} — ${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
  }
}
