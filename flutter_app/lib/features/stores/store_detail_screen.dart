import 'package:flutter/material.dart';
import '../../core/feature_flags.dart';
import '../../core/i18n.dart';
import '../../core/session.dart';
import '../../core/theme.dart';
import '../../shared/widgets/app_network_image.dart';
import '../../shared/widgets/skeleton.dart';
import '../favorites/favorites_repository.dart';
import '../ratings/ratings_repository.dart';
import 'cart_store.dart';
import 'checkout_sheet.dart';
import 'stores_models.dart';
import 'stores_repository.dart';

class StoreDetailScreen extends StatefulWidget {
  final StoreRow store;
  const StoreDetailScreen({super.key, required this.store});

  @override
  State<StoreDetailScreen> createState() => _StoreDetailScreenState();
}

class _StoreDetailScreenState extends State<StoreDetailScreen> {
  final _repo = StoresRepository();
  List<SectionRow>? _sections;
  List<ProductRow>? _products;
  StoreMerchandising _merchandising = StoreMerchandising.empty;
  bool _loading = true;
  String? _error;
  final _cart = CartStore.instance;
  final _ratingsRepo = RatingsRepository();
  final _favoritesRepo = FavoritesRepository();
  Set<String> _topItemNames = {};
  bool _isFavorite = false;

  // Adaptive layout by store category (security-296, spec section 6) --
  // same reasoning/category set as the website's store/[id].astro: a
  // restaurant/bakery item earns a wide row (its description is part of
  // the appeal), a grocery/pharmacy/electronics/produce item is usually
  // browsed by name+price across many SKUs, which a denser grid serves
  // better.
  static const _retailLayoutCategories = {'grocery', 'pharmacy', 'electronics', 'produce'};
  bool get _isRetailLayout => _retailLayoutCategories.contains(widget.store.categoryId);

  @override
  void initState() {
    super.initState();
    _cart.addListener(_onCartChanged);
    _load();
    _ratingsRepo.storeTopItems(widget.store.id).then((top) {
      if (mounted) setState(() => _topItemNames = top.map((e) => e.key).toSet());
    });
    _loadFavoriteState();
  }

  Future<void> _loadFavoriteState() async {
    if (!FeatureFlags.favoritesEnabled) return;
    final session = await SessionStore.load();
    if (session == null || !mounted) return;
    final ids = await _favoritesRepo.listFavoriteStoreIds(session.phone);
    if (mounted) setState(() => _isFavorite = ids.contains(widget.store.id));
  }

  Future<void> _toggleFavorite() async {
    final session = await SessionStore.load();
    if (session == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.tr('stores_list_favorite_login_required'))));
      }
      return;
    }
    if (!mounted) return;
    final was = _isFavorite;
    setState(() => _isFavorite = !was);
    final result = await _favoritesRepo.toggleFavoriteStore(session.phone, widget.store.id);
    if (result == null && mounted) setState(() => _isFavorite = was);
  }

  @override
  void dispose() {
    _cart.removeListener(_onCartChanged);
    super.dispose();
  }

  void _onCartChanged() => setState(() {});

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await Future.wait([
        _repo.fetchSections(widget.store.id),
        _repo.fetchProducts(widget.store.id),
        _repo.fetchMerchandising(widget.store.id),
      ]);
      if (!mounted) return;
      setState(() {
        _sections = results[0] as List<SectionRow>;
        _products = (results[1] as List<ProductRow>).where((p) => p.isAvailable).toList();
        _merchandising = results[2] as StoreMerchandising;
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

  /// Product detail bottom sheet (security-295 phase 4) -- same role as
  /// the website's store/[id].astro product modal: a tap on a row/rail
  /// card (anywhere but its own add/stepper controls, which claim the
  /// tap themselves before it reaches this) opens a richer view with the
  /// full description/attributes and a "related items" rail, preferring
  /// a merchant-curated collection's other members over the generic
  /// same-section fallback -- same preference order as the website.
  void _openProductDetail(ProductRow p) {
    List<ProductRow> related = const [];
    String? relatedCollectionName;
    for (final c in _merchandising.collections) {
      if (!c.products.any((cp) => cp.id == p.id)) continue;
      // Keep checking other collections this product is in until one
      // actually has other members -- a product's sole-member collection
      // (checked first just because of sort order) shouldn't shadow a
      // later collection that would've given a real "related items" rail.
      final siblings = c.products.where((cp) => cp.id != p.id).toList();
      if (siblings.isNotEmpty) {
        related = siblings;
        relatedCollectionName = c.name;
        break;
      }
    }
    if (related.isEmpty) {
      related = (_products ?? []).where((sp) => sp.sectionId == p.sectionId && sp.id != p.id).toList();
    }

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => _ProductDetailSheet(
        product: p,
        related: related,
        relatedCollectionName: relatedCollectionName,
        onQtyChanged: (q) => _setQty(p, q),
        onRelatedQtyChanged: (rp, q) => _setQty(rp, q),
        onRelatedTap: (rp) {
          Navigator.of(sheetContext).pop();
          _openProductDetail(rp);
        },
      ),
    );
  }

  void _setQty(ProductRow p, int qty) {
    // guard_store_order_pricing() (db/security-229) rejects the insert
    // server-side too if this somehow goes stale — this just stops the
    // customer from filling a cart they can't actually submit.
    if (qty > 0 && !widget.store.isOpen) {
      showDialog(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(context.tr('store_detail_closed_title')),
          content: Text(context.tr('store_detail_closed_body')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext), child: Text(context.tr('checkout_ok_button'))),
          ],
        ),
      );
      return;
    }
    if (_cart.storeId != null && _cart.storeId != widget.store.id && _cart.count > 0) {
      showDialog(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(context.tr('store_detail_cart_from_other_store_title')),
          content: Text(
            '${context.tr('store_detail_cart_conflict_prefix')} "${_cart.storeName}" ${context.tr('store_detail_cart_conflict_suffix')}',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext), child: Text(context.tr('store_detail_cancel'))),
            FilledButton(
              onPressed: () {
                Navigator.pop(dialogContext);
                _cart.clear();
                _cart.setQty(widget.store, p, qty);
              },
              child: Text(context.tr('store_detail_replace_cart')),
            ),
          ],
        ),
      );
      return;
    }
    _cart.setQty(widget.store, p, qty);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.mutedSurface,
      appBar: AppBar(
        title: Text(widget.store.name),
        actions: [
          if (FeatureFlags.favoritesEnabled)
            IconButton(
              onPressed: _toggleFavorite,
              icon: Icon(_isFavorite ? Icons.favorite : Icons.favorite_border, color: _isFavorite ? AppColors.error : null),
            ),
        ],
      ),
      body: _loading
          ? const SkeletonList()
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
                        OutlinedButton(onPressed: _load, child: Text(context.tr('store_detail_retry'))),
                      ],
                    ),
                  ),
                )
              : _buildMenu(),
      bottomNavigationBar: (_cart.storeId == widget.store.id && _cart.count > 0) ? _buildCartBar() : null,
    );
  }

  Widget _buildMenu() {
    final sections = _sections ?? [];
    final products = _products ?? [];
    if (products.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('🍽️', style: TextStyle(fontSize: 48)),
            const SizedBox(height: 12),
            Text(context.tr('store_detail_no_products'), style: const TextStyle(color: AppColors.textFaint)),
          ],
        ),
      );
    }

    final bySection = <String, List<ProductRow>>{};
    for (final p in products) {
      bySection.putIfAbsent(p.sectionId, () => []).add(p);
    }
    final orderedSections = sections.where((s) => bySection.containsKey(s.id)).toList();
    // Products whose section_id doesn't match any known section still show,
    // grouped under a generic header, instead of silently disappearing.
    final orphanKeys = bySection.keys.where((k) => !sections.any((s) => s.id == k));

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        children: [
          // Merchant-set cover photo (security-297, "visual control
          // center") -- purely additive banner above the existing
          // content; nothing here if the merchant never set one.
          if (widget.store.coverImageUrl != null && widget.store.coverImageUrl!.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              // AppNetworkImage needs a finite width to compute its
              // decode-time cacheWidth (width * dpr).round() --
              // double.infinity throws there, so the screen width minus
              // this ListView's own 16+16 horizontal padding stands in
              // for "fill the available width" (same fix already
              // applied to the product detail sheet's hero image above).
              child: AppNetworkImage(
                url: widget.store.coverImageUrl!,
                width: MediaQuery.of(context).size.width - 32,
                height: 140,
                borderRadius: BorderRadius.circular(16),
              ),
            ),
          if (!widget.store.isOpen)
            Container(
              padding: const EdgeInsets.all(12),
              margin: const EdgeInsets.only(bottom: 12),
              decoration: BoxDecoration(
                color: AppColors.error.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.error.withValues(alpha: 0.3)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.info_outline, color: AppColors.error, size: 18),
                  const SizedBox(width: 8),
                  Expanded(child: Text(context.tr('store_detail_closed_banner'), style: const TextStyle(color: AppColors.error, fontWeight: FontWeight.w700, fontSize: 12))),
                ],
              ),
            ),
          Container(
            padding: const EdgeInsets.all(14),
            margin: const EdgeInsets.only(bottom: 16),
            decoration: BoxDecoration(color: context.surfaceColor, borderRadius: BorderRadius.circular(16)),
            child: Row(
              children: [
                FutureBuilder<RatingSummary>(
                  future: _ratingsRepo.storeTrustBadge(widget.store.id),
                  builder: (context, snap) {
                    if (snap.hasData && !snap.data!.isNew) {
                      final s = snap.data!;
                      final emoji = s.avg >= 4.5 ? '😍' : s.avg >= 3.5 ? '🙂' : s.avg >= 2.5 ? '😐' : '🙁';
                      return Text('$emoji ${s.avg.toStringAsFixed(1)} (${s.count})', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12));
                    }
                    return Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.star, color: AppColors.accent, size: 16),
                        const SizedBox(width: 4),
                        Text('${widget.store.rating} (${widget.store.reviews})', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12)),
                      ],
                    );
                  },
                ),
                const SizedBox(width: 14),
                const Icon(Icons.timer_outlined, color: AppColors.textFaint, size: 16),
                const SizedBox(width: 4),
                Text(widget.store.deliveryTime, style: const TextStyle(fontSize: 12, color: AppColors.textFaint)),
                const Spacer(),
                Text('${context.tr('store_detail_delivery_fee_label')} ${widget.store.deliveryFee.toStringAsFixed(0)} ج.م', style: const TextStyle(fontSize: 11, color: AppColors.textFaint)),
              ],
            ),
          ),
          if (_merchandising.featured.isNotEmpty)
            ..._railBlock(context.tr('store_detail_featured_rail_title'), _merchandising.featured),
          for (final c in _merchandising.collections)
            if (c.products.isNotEmpty) ..._railBlock(c.name, c.products),
          for (final s in orderedSections) ..._sectionBlock(s.name, bySection[s.id]!),
          for (final k in orphanKeys) ..._sectionBlock(context.tr('store_detail_other_items_section'), bySection[k]!),
        ],
      ),
    );
  }

  /// Horizontally-scrolling rail for featured products / one collection
  /// (security-292) — same concept as the website's store/[id].astro
  /// rails, shown above the regular per-section list. A product shown here
  /// also still appears in its normal section below (collections are a
  /// curation layer, not a replacement for the full menu); unlike the
  /// website version, there's no risk of the two instances drifting out
  /// of sync, since both read qty from the same _cart.qtyOf(p.id) and this
  /// whole screen rebuilds via setState() on every cart change.
  List<Widget> _railBlock(String title, List<ProductRow> items) => [
        Padding(
          padding: const EdgeInsets.only(bottom: 10, top: 4),
          child: Text(title, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14)),
        ),
        SizedBox(
          height: 168,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: items.length,
            separatorBuilder: (_, _) => const SizedBox(width: 10),
            itemBuilder: (context, i) {
              final p = items[i];
              return _RailProductCard(
                product: p,
                qty: _cart.qtyOf(p.id),
                onQtyChanged: (q) => _setQty(p, q),
                onTap: () => _openProductDetail(p),
              );
            },
          ),
        ),
        const SizedBox(height: 16),
      ];

  List<Widget> _sectionBlock(String title, List<ProductRow> items) => [
        Padding(
          padding: const EdgeInsets.only(bottom: 8, top: 4),
          child: Text(title, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14)),
        ),
        // Retail categories reuse the compact rail card in a wrapping grid
        // instead of the full-width row -- same card already built for
        // the rails above, so this is a pure layout swap, no new widget.
        // _RailProductCard's Column has a Spacer(), which needs a bounded
        // height from an ancestor (the rail gives it one via its own
        // SizedBox(height: 168) around a horizontal ListView) -- a bare
        // Wrap gives its children unbounded height instead, so each card
        // is wrapped in its own fixed-height SizedBox here to match.
        if (_isRetailLayout)
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: items
                .map((p) => SizedBox(
                      height: 168,
                      child: _RailProductCard(
                        product: p,
                        qty: _cart.qtyOf(p.id),
                        onQtyChanged: (q) => _setQty(p, q),
                        onTap: () => _openProductDetail(p),
                      ),
                    ))
                .toList(),
          )
        else
          ...items.map((p) => _ProductTile(
                product: p,
                qty: _cart.qtyOf(p.id),
                isTopRated: _topItemNames.contains(p.name),
                onQtyChanged: (q) => _setQty(p, q),
                onTap: () => _openProductDetail(p),
              )),
        const SizedBox(height: 12),
      ];

  Widget _buildCartBar() {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Material(
          color: AppColors.accent,
          borderRadius: BorderRadius.circular(14),
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const CheckoutSheet()),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('🛒 ${_cart.count} ${context.tr('store_detail_cart_items_suffix')}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 14)),
                  Text('${context.tr('store_detail_cart_label')} — ${_cart.total.toStringAsFixed(0)} ج.م', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 14)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ProductTile extends StatelessWidget {
  final ProductRow product;
  final int qty;
  final bool isTopRated;
  final ValueChanged<int> onQtyChanged;
  final VoidCallback onTap;
  const _ProductTile({required this.product, required this.qty, this.isTopRated = false, required this.onQtyChanged, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final hasDiscount = product.compareAtPrice != null && product.compareAtPrice! > product.price;
    // A tap on the add/stepper buttons below is claimed by their own
    // gesture recognizers before it reaches this InkWell, so wrapping the
    // whole row here only ever opens the detail sheet for a tap on the
    // thumb/name/description/price -- same split as the website's
    // delegated click handler (it only opens the modal for a click that
    // isn't on [data-add]/[data-stepper]).
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: context.surfaceColor,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                if (product.imageUrl != null && product.imageUrl!.isNotEmpty)
                  AppNetworkImage(
                    url: product.imageUrl!,
                    width: 56,
                    height: 56,
                    borderRadius: BorderRadius.circular(10),
                    heroTag: 'product-${product.id}',
                    errorBuilder: (_) => _emojiBox(),
                  )
                else
                  _emojiBox(),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(child: Text(product.name, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13))),
                          if (isTopRated) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(color: const Color(0xFFFEF3C7), borderRadius: BorderRadius.circular(999)),
                              child: Text(context.tr('store_detail_top_rated_badge'), style: const TextStyle(fontSize: 9, fontWeight: FontWeight.w900, color: Color(0xFF92400E))),
                            ),
                          ],
                        ],
                      ),
                      if (product.description?.isNotEmpty == true) ...[
                        const SizedBox(height: 2),
                        Text(product.description!, style: const TextStyle(fontSize: 11, color: AppColors.textFaint), maxLines: 2, overflow: TextOverflow.ellipsis),
                      ],
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          Text('${product.price} ج.م', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 13, color: AppColors.primary)),
                          if (hasDiscount) ...[
                            const SizedBox(width: 6),
                            Text(
                              '${product.compareAtPrice} ج.م',
                              style: const TextStyle(fontSize: 11, color: AppColors.textFaint, decoration: TextDecoration.lineThrough),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                qty == 0
                    ? OutlinedButton(onPressed: () => onQtyChanged(1), child: Text(context.tr('store_detail_add_button')))
                    : Row(
                        children: [
                          IconButton(onPressed: () => onQtyChanged(qty - 1), icon: const Icon(Icons.remove_circle_outline, color: AppColors.primary)),
                          Text('$qty', style: const TextStyle(fontWeight: FontWeight.w900)),
                          IconButton(onPressed: () => onQtyChanged(qty + 1), icon: const Icon(Icons.add_circle_outline, color: AppColors.primary)),
                        ],
                      ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _emojiBox() => Container(
        width: 56,
        height: 56,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: AppColors.primaryLight, borderRadius: BorderRadius.circular(10)),
        child: Text(product.emoji, style: const TextStyle(fontSize: 24)),
      );
}

/// Compact vertical card for the horizontal rails above — _ProductTile's
/// full-width row layout doesn't fit a horizontally-scrolling list.
class _RailProductCard extends StatelessWidget {
  final ProductRow product;
  final int qty;
  final ValueChanged<int> onQtyChanged;
  final VoidCallback onTap;
  const _RailProductCard({required this.product, required this.qty, required this.onQtyChanged, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 124,
      child: Material(
        color: context.surfaceColor,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (product.imageUrl != null && product.imageUrl!.isNotEmpty)
                  AppNetworkImage(
                    url: product.imageUrl!,
                    width: 104,
                    height: 80,
                    borderRadius: BorderRadius.circular(10),
                    heroTag: 'rail-product-${product.id}',
                    errorBuilder: (_) => _emojiBox(),
                  )
                else
                  _emojiBox(),
                const SizedBox(height: 6),
                Text(product.name, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 11.5), maxLines: 2, overflow: TextOverflow.ellipsis),
                const Spacer(),
                Text('${product.price} ج.م', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 12, color: AppColors.primary)),
                const SizedBox(height: 4),
                SizedBox(
                  width: double.infinity,
                  child: qty == 0
                      ? OutlinedButton(
                          style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 4), minimumSize: const Size(0, 0)),
                          onPressed: () => onQtyChanged(1),
                          child: Text(context.tr('store_detail_add_button'), style: const TextStyle(fontSize: 11)),
                        )
                      : Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            IconButton(
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(),
                              onPressed: () => onQtyChanged(qty - 1),
                              icon: const Icon(Icons.remove_circle_outline, color: AppColors.primary, size: 20),
                            ),
                            Text('$qty', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 12)),
                            IconButton(
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(),
                              onPressed: () => onQtyChanged(qty + 1),
                              icon: const Icon(Icons.add_circle_outline, color: AppColors.primary, size: 20),
                            ),
                          ],
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _emojiBox() => Container(
        width: 104,
        height: 80,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: AppColors.primaryLight, borderRadius: BorderRadius.circular(10)),
        child: Text(product.emoji, style: const TextStyle(fontSize: 22)),
      );
}

/// Product detail bottom sheet (security-295 phase 4) -- opened by
/// _openProductDetail() above. Listens to CartStore directly (rather
/// than relying on the parent screen's setState) so its own qty
/// controls and the "related items" rail's stay live even though this
/// sheet is a separate route pushed on top of StoreDetailScreen.
class _ProductDetailSheet extends StatelessWidget {
  final ProductRow product;
  final List<ProductRow> related;
  final String? relatedCollectionName;
  final ValueChanged<int> onQtyChanged;
  final void Function(ProductRow, int) onRelatedQtyChanged;
  final ValueChanged<ProductRow> onRelatedTap;

  const _ProductDetailSheet({
    required this.product,
    required this.related,
    required this.relatedCollectionName,
    required this.onQtyChanged,
    required this.onRelatedQtyChanged,
    required this.onRelatedTap,
  });

  static const _attrLabels = {
    'size': 'المقاس', 'color': 'اللون', 'lens_type': 'نوع العدسة', 'unit': 'الوحدة', 'warranty': 'الضمان',
  };

  @override
  Widget build(BuildContext context) {
    final cart = CartStore.instance;
    final hasDiscount = product.compareAtPrice != null && product.compareAtPrice! > product.price;
    final visibleRelated = related.length > 8 ? related.sublist(0, 8) : related;

    return SafeArea(
      child: Container(
        margin: const EdgeInsets.only(top: 60),
        clipBehavior: Clip.hardEdge,
        decoration: BoxDecoration(
          color: context.mutedSurface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Stack(
                children: [
                  if (product.imageUrl != null && product.imageUrl!.isNotEmpty)
                    // AppNetworkImage needs a finite width to compute its
                    // decode-time cacheWidth (width * dpr).round() --
                    // double.infinity there throws, so the modal's full
                    // screen width stands in for "fill the sheet".
                    AppNetworkImage(
                      url: product.imageUrl!,
                      width: MediaQuery.of(context).size.width,
                      height: 220,
                      heroTag: 'pm-product-${product.id}',
                      errorBuilder: (_) => _emojiHero(),
                    )
                  else
                    _emojiHero(),
                  Positioned(
                    top: 12,
                    left: 12,
                    child: Material(
                      color: Colors.white.withValues(alpha: 0.9),
                      shape: const CircleBorder(),
                      child: IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                    ),
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.all(18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(product.name, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 18)),
                    if (product.description?.isNotEmpty == true) ...[
                      const SizedBox(height: 8),
                      Text(product.description!, style: const TextStyle(fontSize: 13, color: AppColors.textFaint, height: 1.5)),
                    ],
                    if (product.attributes != null && product.attributes!.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: product.attributes!.entries
                            .map((e) => Chip(
                                  label: Text('${_attrLabels[e.key] ?? e.key}: ${e.value}', style: const TextStyle(fontSize: 11)),
                                  visualDensity: VisualDensity.compact,
                                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                ))
                            .toList(),
                      ),
                    ],
                    const SizedBox(height: 16),
                    AnimatedBuilder(
                      animation: cart,
                      builder: (context, _) {
                        final qty = cart.qtyOf(product.id);
                        return Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Row(
                              children: [
                                Text('${product.price} ج.م', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 18, color: AppColors.primary)),
                                if (hasDiscount) ...[
                                  const SizedBox(width: 8),
                                  Text(
                                    '${product.compareAtPrice} ج.م',
                                    style: const TextStyle(fontSize: 13, color: AppColors.textFaint, decoration: TextDecoration.lineThrough),
                                  ),
                                ],
                              ],
                            ),
                            qty == 0
                                ? FilledButton(onPressed: () => onQtyChanged(1), child: Text(context.tr('store_detail_add_button')))
                                : Row(
                                    children: [
                                      IconButton(onPressed: () => onQtyChanged(qty - 1), icon: const Icon(Icons.remove_circle_outline, color: AppColors.primary)),
                                      Text('$qty', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 16)),
                                      IconButton(onPressed: () => onQtyChanged(qty + 1), icon: const Icon(Icons.add_circle_outline, color: AppColors.primary)),
                                    ],
                                  ),
                          ],
                        );
                      },
                    ),
                    if (visibleRelated.isNotEmpty) ...[
                      const SizedBox(height: 20),
                      Text(
                        relatedCollectionName != null
                            ? '${context.tr('store_detail_related_from_collection_prefix')} $relatedCollectionName'
                            : context.tr('store_detail_related_from_section'),
                        style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
                      ),
                      const SizedBox(height: 10),
                      SizedBox(
                        height: 168,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          itemCount: visibleRelated.length,
                          separatorBuilder: (_, _) => const SizedBox(width: 10),
                          itemBuilder: (context, i) {
                            final rp = visibleRelated[i];
                            return AnimatedBuilder(
                              animation: cart,
                              builder: (context, _) => _RailProductCard(
                                product: rp,
                                qty: cart.qtyOf(rp.id),
                                onQtyChanged: (q) => onRelatedQtyChanged(rp, q),
                                onTap: () => onRelatedTap(rp),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _emojiHero() => Container(
        width: double.infinity,
        height: 220,
        color: AppColors.primaryLight,
        alignment: Alignment.center,
        child: Text(product.emoji, style: const TextStyle(fontSize: 56)),
      );
}
