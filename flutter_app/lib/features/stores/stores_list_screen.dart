import 'package:flutter/material.dart';
import '../../core/i18n.dart';
import '../../core/service_controls.dart';
import '../../core/session.dart';
import '../../core/theme.dart';
import '../../shared/widgets/app_network_image.dart';
import '../../shared/widgets/branded_header.dart';
import '../orders/orders_repository.dart';
import 'store_detail_screen.dart';
import 'stores_models.dart';
import 'stores_repository.dart';

/// A store's icon box — its merchant-set cover photo (security-297) when
/// there is one, else the emoji placeholder every card already used.
/// Shared by _FeaturedStoreCard and _StoreCard below, which only differ
/// in size/radius.
Widget _storeIconBox(StoreRow store, {required double size, required double emojiSize, required BorderRadius radius}) {
  if (store.coverImageUrl != null && store.coverImageUrl!.isNotEmpty) {
    return AppNetworkImage(
      url: store.coverImageUrl!,
      width: size,
      height: size,
      borderRadius: radius,
      onTapOpenFullScreen: false,
    );
  }
  return Container(
    width: size,
    height: size,
    alignment: Alignment.center,
    decoration: BoxDecoration(color: AppColors.primaryLight, borderRadius: radius),
    child: Text(store.emoji, style: TextStyle(fontSize: emojiSize)),
  );
}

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
  List<ProductSearchHit> _productIndex = [];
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
        _repo.fetchProductCatalogIndex(),
      ]);
      final catalog = results[1] as ProductCatalogIndex;
      // A store counts as "مميزة" if any of its products is featured, or
      // the store has a non-empty collection — same definition the
      // website's stores.astro uses. The collection half comes from
      // catalog.storesWithCollection, NOT from scanning catalog.hits'
      // collectionNames: a hit only exists for an available product, so a
      // collection whose one product is out of stock would otherwise
      // silently stop counting (see ProductCatalogIndex's own doc comment).
      final featuredIds = <String>{
        for (final p in catalog.hits)
          if (p.isFeatured) p.storeId,
        ...catalog.storesWithCollection,
      };
      if (!mounted) return;
      setState(() {
        _stores = _rankedByOrderHistory(stores, results[0] as Map<String, int>);
        _productIndex = catalog.hits;
        _featuredStoreIds = featuredIds;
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
    final trimmedQuery = _query.trim();
    final filtered = _stores?.where((s) {
      if (trimmedQuery.isEmpty) return true;
      return s.name.contains(trimmedQuery) || s.category.contains(trimmedQuery);
    }).toList();

    // security-295 — the store list above only ever matched a store's own
    // name/category, so searching a product (or the collection it's in)
    // surfaced nothing, same gap the website's stores.astro search box
    // already covers for the website. This doesn't change the store-list
    // filter above; it's an additive results section, same split as the
    // website (a plain grid of stores, plus a separate product-search
    // dropdown) rather than trying to fold product matches into the list
    // of StoreRow cards above, which have no per-product UI to show a hit
    // against.
    final matchingProducts = (trimmedQuery.length >= 2)
        ? (_productIndex.where((p) => p.matches(trimmedQuery)).toList()
          ..sort((a, b) => (b.isFeatured ? 1 : 0) - (a.isFeatured ? 1 : 0)))
        : const <ProductSearchHit>[];

    // Hidden during an active search — same reasoning as the website's
    // stores.astro: this rail deliberately mixes every category/search
    // result together as a cross-cutting "highlights" row, so showing it
    // while the customer is searching for something specific would read
    // as broken filtering rather than a deliberate section.
    final featuredStores = trimmedQuery.isEmpty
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
            if (matchingProducts.isNotEmpty) ..._productSearchResults(context, matchingProducts),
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

  /// A vertical list of matching products, each tappable straight to its
  /// store — the same role as the website's #search-results dropdown in
  /// stores.astro, just rendered inline instead of as an overlay (an
  /// overlay would sit awkwardly above the still-visible, separately-
  /// filtered store list below it on a phone-width screen).
  List<Widget> _productSearchResults(BuildContext context, List<ProductSearchHit> hits) => [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Text(context.tr('stores_list_product_results_title'), style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14)),
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 220),
          child: ListView.separated(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            shrinkWrap: true,
            itemCount: hits.length > 8 ? 8 : hits.length,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (context, i) => _ProductSearchResultTile(hit: hits[i], onTap: () => _openProductStore(hits[i].storeId)),
          ),
        ),
        const SizedBox(height: 4),
      ];

  /// ProductSearchHit only carries a store id/name/emoji (enough to
  /// render and to search), not the full StoreRow StoreDetailScreen
  /// needs (rating, delivery fee, open state, ...) -- that's already
  /// loaded in _stores, so resolve it from there instead of re-fetching.
  void _openProductStore(String storeId) {
    final matches = _stores?.where((s) => s.id == storeId) ?? const Iterable<StoreRow>.empty();
    if (matches.isEmpty) return;
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => StoreDetailScreen(store: matches.first)));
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
                  _storeIconBox(store, size: 40, emojiSize: 20, radius: BorderRadius.circular(12)),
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
              _storeIconBox(store, size: 52, emojiSize: 26, radius: BorderRadius.circular(14)),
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

/// One row in the "🔍 نتائج من القائمة" product-search section above —
/// same info the website's .search-result-item shows (emoji, name +
/// optional featured badge, store name/emoji, price).
class _ProductSearchResultTile extends StatelessWidget {
  final ProductSearchHit hit;
  final VoidCallback onTap;
  const _ProductSearchResultTile({required this.hit, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: context.surfaceColor,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            children: [
              Text(hit.emoji, style: const TextStyle(fontSize: 22)),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(child: Text(hit.name, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5), maxLines: 1, overflow: TextOverflow.ellipsis)),
                        if (hit.isFeatured) ...[
                          const SizedBox(width: 6),
                          Text(context.tr('stores_list_product_result_featured_badge'), style: const TextStyle(fontSize: 9, fontWeight: FontWeight.w900, color: AppColors.accent)),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text('${hit.storeEmoji} ${hit.storeName}', style: const TextStyle(fontSize: 10.5, color: AppColors.textFaint), maxLines: 1, overflow: TextOverflow.ellipsis),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text('${hit.price} ج.م', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 12, color: AppColors.primary)),
            ],
          ),
        ),
      ),
    );
  }
}
