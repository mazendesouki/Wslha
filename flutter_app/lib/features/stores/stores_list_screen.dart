import 'package:flutter/material.dart';
import '../../core/i18n.dart';
import '../../core/service_controls.dart';
import '../../core/session.dart';
import '../../core/theme.dart';
import '../../shared/widgets/branded_header.dart';
import '../orders/orders_repository.dart';
import 'store_detail_screen.dart';
import 'stores_models.dart';
import 'stores_repository.dart';

/// Entry point for "🛍️ خدمة دليفري" on the home tab — browse active
/// stores and open one to shop, same data source as store/[id].astro.
class StoresListScreen extends StatefulWidget {
  const StoresListScreen({super.key});

  @override
  State<StoresListScreen> createState() => _StoresListScreenState();
}

class _StoresListScreenState extends State<StoresListScreen> {
  final _repo = StoresRepository();
  final _ordersRepo = OrdersRepository();
  List<StoreRow>? _stores;
  Set<String> _featuredStoreIds = {};
  bool _loading = true;
  String? _error;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    if (!await ServiceControls.isActive('stores_directory')) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = context.tr('stores_list_service_unavailable');
      });
      return;
    }
    try {
      final stores = await _repo.fetchStores();
      final results = await Future.wait([
        _fetchOrderCounts(),
        _repo.fetchFeaturedStoreIds(),
      ]);
      if (!mounted) return;
      setState(() {
        _stores = _rankedByOrderHistory(stores, results[0] as Map<String, int>);
        _featuredStoreIds = results[1] as Set<String>;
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

  /// store_id -> this customer's own completed-or-active order count —
  /// used only to rank the directory below, never shown or sent anywhere
  /// else. Returns {} (directory stays in its normal alphabetical order)
  /// for a guest session or on any fetch failure; a logged-in customer
  /// with no order history yet also naturally gets {} here, same result.
  Future<Map<String, int>> _fetchOrderCounts() async {
    try {
      final session = await SessionStore.load();
      if (session == null) return const {};
      final history = await _ordersRepo.fetchHistory(session.phone);
      final counts = <String, int>{};
      for (final item in history) {
        if (item.kind != 'order' || item.storeId == null) continue;
        counts[item.storeId!] = (counts[item.storeId!] ?? 0) + 1;
      }
      return counts;
    } catch (_) {
      return const {};
    }
  }

  /// Puts stores this customer has actually ordered from before ahead of
  /// ones they haven't — more past orders first, ties broken by name so
  /// the result stays deterministic (Dart's List.sort isn't guaranteed
  /// stable). A store with zero orders keeps its normal alphabetical
  /// position relative to other zero-order stores. Every store stays
  /// visible either way — this only ever reorders, never filters.
  List<StoreRow> _rankedByOrderHistory(List<StoreRow> stores, Map<String, int> orderCounts) {
    if (orderCounts.isEmpty) return stores;
    final ranked = [...stores];
    ranked.sort((a, b) {
      final countCmp = (orderCounts[b.id] ?? 0).compareTo(orderCounts[a.id] ?? 0);
      if (countCmp != 0) return countCmp;
      return a.name.compareTo(b.name);
    });
    return ranked;
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _stores?.where((s) {
      if (_query.trim().isEmpty) return true;
      final q = _query.trim();
      return s.name.contains(q) || s.category.contains(q);
    }).toList();

    // Hidden during an active search — same reasoning as the website's
    // stores.astro: this rail deliberately mixes every category/search
    // result together as a cross-cutting "highlights" row, so showing it
    // while the customer is searching for something specific would read
    // as broken filtering rather than a deliberate section.
    final featuredStores = (_query.trim().isEmpty)
        ? (_stores?.where((s) => _featuredStoreIds.contains(s.id)).toList() ?? const [])
        : const <StoreRow>[];

    return Scaffold(
      backgroundColor: context.mutedSurface,
      body: SafeArea(
        child: Column(
          children: [
            BrandedHeader(title: context.tr('stores_list_appbar_title')),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: TextField(
                onChanged: (v) => setState(() => _query = v),
                decoration: InputDecoration(
                  hintText: context.tr('stores_list_search_hint'),
                  prefixIcon: const Icon(Icons.search),
                ),
              ),
            ),
            if (featuredStores.isNotEmpty) ..._featuredRail(context, featuredStores),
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
                              OutlinedButton(onPressed: _load, child: Text(context.tr('stores_list_retry'))),
                            ],
                          ),
                        ),
                      )
                    : (filtered == null || filtered.isEmpty)
                        ? Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Text('🏪', style: TextStyle(fontSize: 48)),
                                const SizedBox(height: 12),
                                Text(
                                  _query.isEmpty ? context.tr('stores_list_empty_no_stores') : context.tr('stores_list_empty_no_results'),
                                  style: const TextStyle(color: AppColors.textFaint),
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
                              itemBuilder: (context, i) => _StoreCard(store: filtered[i]),
                            ),
                          ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _featuredRail(BuildContext context, List<StoreRow> stores) => [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Text(context.tr('stores_list_featured_rail_title'), style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14)),
        ),
        SizedBox(
          height: 150,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: stores.length,
            separatorBuilder: (_, _) => const SizedBox(width: 10),
            itemBuilder: (context, i) => _FeaturedStoreCard(store: stores[i]),
          ),
        ),
        const SizedBox(height: 4),
      ];
}

/// Compact vertical card for the horizontal "⭐ متاجر مميزة" rail above —
/// _StoreCard's full-width row layout doesn't fit a horizontal scroller.
class _FeaturedStoreCard extends StatelessWidget {
  final StoreRow store;
  const _FeaturedStoreCard({required this.store});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: context.surfaceColor,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => StoreDetailScreen(store: store)),
        ),
        child: Container(
          width: 136,
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(color: AppColors.primaryLight, borderRadius: BorderRadius.circular(12)),
                    child: Text(store.emoji, style: const TextStyle(fontSize: 20)),
                  ),
                  const Spacer(),
                  const Text('⭐', style: TextStyle(fontSize: 14)),
                ],
              ),
              const SizedBox(height: 8),
              Text(store.name, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 12.5), maxLines: 1, overflow: TextOverflow.ellipsis),
              const SizedBox(height: 2),
              Text(store.tagline.isNotEmpty ? store.tagline : store.category,
                  style: const TextStyle(fontSize: 10, color: AppColors.textFaint), maxLines: 2, overflow: TextOverflow.ellipsis),
              const Spacer(),
              Row(
                children: [
                  const Icon(Icons.star, color: AppColors.accent, size: 11),
                  const SizedBox(width: 2),
                  Text('${store.rating}', style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700)),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StoreCard extends StatelessWidget {
  final StoreRow store;
  const _StoreCard({required this.store});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: context.surfaceColor,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => StoreDetailScreen(store: store)),
        ),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            boxShadow: const [BoxShadow(color: Color(0x0F000000), blurRadius: 8, offset: Offset(0, 2))],
          ),
          child: Row(
            children: [
              Container(
                width: 52,
                height: 52,
                alignment: Alignment.center,
                decoration: BoxDecoration(color: AppColors.primaryLight, borderRadius: BorderRadius.circular(14)),
                child: Text(store.emoji, style: const TextStyle(fontSize: 26)),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(store.name, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14)),
                        ),
                        if (!store.isOpen)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                            decoration: BoxDecoration(color: AppColors.error.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(99)),
                            child: Text(context.tr('stores_list_closed_badge'), style: const TextStyle(fontSize: 10, color: AppColors.error, fontWeight: FontWeight.w800)),
                          ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(store.tagline.isNotEmpty ? store.tagline : store.category,
                        style: const TextStyle(fontSize: 11, color: AppColors.textFaint), maxLines: 1, overflow: TextOverflow.ellipsis),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        const Icon(Icons.star, color: AppColors.accent, size: 13),
                        const SizedBox(width: 2),
                        Text('${store.rating} (${store.reviews})', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
                        const SizedBox(width: 10),
                        const Icon(Icons.timer_outlined, color: AppColors.textFaint, size: 13),
                        const SizedBox(width: 2),
                        Text(store.deliveryTime, style: const TextStyle(fontSize: 11, color: AppColors.textFaint)),
                      ],
                    ),
                  ],
                ),
              ),
              const Icon(Icons.chevron_left, color: AppColors.textFaint),
            ],
          ),
        ),
      ),
    );
  }
}
