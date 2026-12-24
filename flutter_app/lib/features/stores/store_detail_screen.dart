import 'package:flutter/material.dart';
import '../../core/i18n.dart';
import '../../core/theme.dart';
import '../../shared/widgets/app_network_image.dart';
import '../../shared/widgets/skeleton.dart';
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
  Set<String> _topItemNames = {};

  @override
  void initState() {
    super.initState();
    _cart.addListener(_onCartChanged);
    _load();
    _ratingsRepo.storeTopItems(widget.store.id).then((top) {
      if (mounted) setState(() => _topItemNames = top.map((e) => e.key).toSet());
    });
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
      appBar: AppBar(title: Text(widget.store.name)),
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
        ...items.map((p) => _ProductTile(
              product: p,
              qty: _cart.qtyOf(p.id),
              isTopRated: _topItemNames.contains(p.name),
              onQtyChanged: (q) => _setQty(p, q),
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
  const _ProductTile({required this.product, required this.qty, this.isTopRated = false, required this.onQtyChanged});

  @override
  Widget build(BuildContext context) {
    final hasDiscount = product.compareAtPrice != null && product.compareAtPrice! > product.price;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: context.surfaceColor, borderRadius: BorderRadius.circular(14)),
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
  const _RailProductCard({required this.product, required this.qty, required this.onQtyChanged});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 124,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: context.surfaceColor, borderRadius: BorderRadius.circular(14)),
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
