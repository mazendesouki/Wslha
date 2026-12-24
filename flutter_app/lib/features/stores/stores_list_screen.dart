import 'package:flutter/material.dart';
import '../../core/feature_flags.dart';
import '../../core/i18n.dart';
import '../../core/service_controls.dart';
import '../../core/session.dart';
import '../../core/theme.dart';
import '../../shared/widgets/app_network_image.dart';
import '../../shared/widgets/branded_header.dart';
import '../favorites/favorites_repository.dart';
import '../orders/orders_repository.dart';
import 'store_detail_screen.dart';
import 'stores_models.dart';
import 'stores_repository.dart';

/// A store's icon box — its merchant-set cover photo (security-297) when
/// there is one, else the emoji placeholder every card already used.
/// Shared by _FeaturedStoreCard and _StoreGridCard below, which only
/// differ in dimensions/radius -- width/height are independent (not a
/// single "size") so a grid card can make this exactly as wide as its
/// own cell and exactly as tall as that same width (a true square),
/// something a single shared value can't express.
Widget _storeIconBox(StoreRow store, {required double width, required double height, required double emojiSize, required BorderRadius radius}) {
  if (store.coverImageUrl != null && store.coverImageUrl!.isNotEmpty) {
    return AppNetworkImage(
      url: store.coverImageUrl!,
      width: width,
      height: height,
      borderRadius: radius,
      onTapOpenFullScreen: false,
    );
  }
  return Container(
    width: width,
    height: height,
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
  final _favoritesRepo = FavoritesRepository();
  List<StoreRow>? _stores;
  List<ProductSearchHit> _productIndex = [];
  Set<String> _featuredStoreIds = {};
  Set<String> _favoriteStoreIds = {};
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
        _loadFavoriteStoreIds(),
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
        _favoriteStoreIds = results[2] as Set<String>;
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

  /// {} for a guest session too -- same fail-open shape as
  /// [_fetchOrderCounts] above, since this is purely additive heart
  /// decoration on top of the grid, which must keep working regardless.
  Future<Set<String>> _loadFavoriteStoreIds() async {
    if (!FeatureFlags.favoritesEnabled) return const {};
    final session = await SessionStore.load();
    if (session == null) return const {};
    return _favoritesRepo.listFavoriteStoreIds(session.phone);
  }

  /// Shared by every heart button on this screen (grid cards) -- a
  /// guest gets a "log in first" toast rather than a silent no-op, since
  /// tapping a heart with no visible feedback at all would read as
  /// broken rather than "you need an account for this."
  Future<void> _toggleFavorite(BuildContext context, String storeId) async {
    final session = await SessionStore.load();
    if (session == null) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.tr('stores_list_favorite_login_required'))));
      }
      return;
    }
    if (!mounted) return;
    final wasFavorite = _favoriteStoreIds.contains(storeId);
    setState(() {
      // Optimistic -- flips immediately so the tap feels instant, then
      // corrected below if the server call actually failed.
      if (wasFavorite) {
        _favoriteStoreIds.remove(storeId);
      } else {
        _favoriteStoreIds.add(storeId);
      }
    });
    final result = await _favoritesRepo.toggleFavoriteStore(session.phone, storeId);
    if (result == null && mounted) {
      setState(() {
        if (wasFavorite) {
          _favoriteStoreIds.add(storeId);
        } else {
          _favoriteStoreIds.remove(storeId);
        }
      });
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
                            child: GridView.builder(
                              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: 2,
                                crossAxisSpacing: 10,
                                mainAxisSpacing: 10,
                                // A square cover (forced to exactly the
                                // cell's own width) plus the name/
                                // tagline/rating text block below it
                                // needs more height than a 0.82 ratio
                                // gives at any normal phone width --
                                // caught by review before this shipped
                                // (worked arithmetic: ~67dp of text
                                // block vs. only ~35-43dp of slack a
                                // 0.82 ratio leaves beyond the square
                                // cover itself, across 360-430dp phones).
                                childAspectRatio: 0.68,
                              ),
                              itemCount: filtered.length,
                              itemBuilder: (context, i) => _StoreGridCard(
                                store: filtered[i],
                                isFavorite: _favoriteStoreIds.contains(filtered[i].id),
                                onToggleFavorite: FeatureFlags.favoritesEnabled ? () => _toggleFavorite(context, filtered[i].id) : null,
                              ),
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
/// fixed-width, so it doesn't fit a horizontal scroller the way
/// _StoreGridCard's flexible-width square cards (sized to their own
/// grid cell) do.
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
                  _storeIconBox(store, width: 40, height: 40, emojiSize: 20, radius: BorderRadius.circular(12)),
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

/// Square grid card for the main stores directory -- a cover photo (or
/// emoji placeholder) exactly as tall as it is wide, with a compact
/// name/rating strip below. Replaces the old full-width _StoreCard row
/// so the directory reads as a grid of squares rather than a stacked
/// list, matching the layout the website's stores.astro already uses
/// on wider screens.
class _StoreGridCard extends StatelessWidget {
  final StoreRow store;
  final bool isFavorite;
  final VoidCallback? onToggleFavorite;
  const _StoreGridCard({required this.store, this.isFavorite = false, this.onToggleFavorite});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: context.surfaceColor,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => StoreDetailScreen(store: store)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            LayoutBuilder(
              builder: (context, constraints) => Stack(
                children: [
                  _storeIconBox(
                    store,
                    width: constraints.maxWidth,
                    height: constraints.maxWidth,
                    emojiSize: 32,
                    radius: BorderRadius.zero,
                  ),
                  if (!store.isOpen)
                    Positioned(
                      top: 6,
                      right: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.92), borderRadius: BorderRadius.circular(99)),
                        child: Text(context.tr('stores_list_closed_badge'), style: const TextStyle(fontSize: 9.5, color: AppColors.error, fontWeight: FontWeight.w800)),
                      ),
                    ),
                  if (onToggleFavorite != null)
                    Positioned(
                      top: 6,
                      left: 6,
                      // A tap on this circle is claimed by its own
                      // InkWell before it ever reaches the card's own
                      // InkWell.onTap (standard Flutter gesture-arena
                      // behavior, same pattern already proven for the
                      // product add/stepper buttons elsewhere in this
                      // app) -- so tapping the heart never also opens
                      // the store.
                      child: Material(
                        color: Colors.white.withValues(alpha: 0.92),
                        shape: const CircleBorder(),
                        child: InkWell(
                          customBorder: const CircleBorder(),
                          onTap: onToggleFavorite,
                          child: Padding(
                            padding: const EdgeInsets.all(5),
                            child: Icon(
                              isFavorite ? Icons.favorite : Icons.favorite_border,
                              color: isFavorite ? AppColors.error : AppColors.textFaint,
                              size: 16,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(store.name, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 13), maxLines: 1, overflow: TextOverflow.ellipsis),
                  const SizedBox(height: 2),
                  Text(store.tagline.isNotEmpty ? store.tagline : store.category,
                      style: const TextStyle(fontSize: 10.5, color: AppColors.textFaint), maxLines: 1, overflow: TextOverflow.ellipsis),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      const Icon(Icons.star, color: AppColors.accent, size: 12),
                      const SizedBox(width: 2),
                      Text('${store.rating}', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
                      const Spacer(),
                      Flexible(
                        child: Text(store.deliveryTime, style: const TextStyle(fontSize: 10, color: AppColors.textFaint), maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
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
