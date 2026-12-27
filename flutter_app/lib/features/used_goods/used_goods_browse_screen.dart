import 'package:flutter/material.dart';
import '../../core/theme.dart';
import '../../shared/widgets/app_network_image.dart';
import '../../shared/widgets/branded_header.dart';
import '../../shared/widgets/skeleton.dart';
import 'used_goods_models.dart';
import 'used_goods_product_screen.dart';
import 'used_goods_repository.dart';
import 'used_goods_cart_screen.dart';
import 'used_goods_orders_screen.dart';
import 'used_goods_seller_products_screen.dart';

/// Browse/search entry point for the used-goods marketplace (Phase 6) —
/// mirrors src/pages/used-goods/index.astro. Deliberately not linked
/// from home_tab.dart yet (same "build hidden, cut over at the end"
/// plan as the website's Phase 5) — nothing here is reachable from the
/// app's normal navigation until that cutover.
class UsedGoodsBrowseScreen extends StatefulWidget {
  const UsedGoodsBrowseScreen({super.key});

  @override
  State<UsedGoodsBrowseScreen> createState() => _UsedGoodsBrowseScreenState();
}

class _UsedGoodsBrowseScreenState extends State<UsedGoodsBrowseScreen> {
  final _repo = UsedGoodsRepository();
  List<UsedCategory> _categories = [];
  List<UsedProduct>? _products;
  bool _loading = true;
  String? _error;
  String _categoryId = 'all';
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
    try {
      final results = await Future.wait([_repo.fetchCategories(), _repo.fetchProducts(categoryId: _categoryId, search: _query)]);
      if (!mounted) return;
      setState(() {
        _categories = results[0] as List<UsedCategory>;
        _products = results[1] as List<UsedProduct>;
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.mutedSurface,
      body: SafeArea(
        child: Column(
          children: [
            BrandedHeader(
              title: 'سوق المستعمل',
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: 'متجري',
                    icon: const Icon(Icons.storefront_outlined, color: Colors.white),
                    onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const UsedGoodsSellerProductsScreen())),
                  ),
                  IconButton(
                    tooltip: 'طلباتي',
                    icon: const Icon(Icons.receipt_long_outlined, color: Colors.white),
                    onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const UsedGoodsOrdersScreen())),
                  ),
                  IconButton(
                    tooltip: 'السلة',
                    icon: const Icon(Icons.shopping_cart_outlined, color: Colors.white),
                    onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const UsedGoodsCartScreen())),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: TextField(
                onChanged: (v) => setState(() => _query = v),
                onSubmitted: (_) => _load(),
                decoration: const InputDecoration(hintText: 'ابحث عن منتج مستعمل...', prefixIcon: Icon(Icons.search)),
              ),
            ),
            SizedBox(
              height: 38,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                children: [
                  _categoryChip('all', '🛍️ الكل'),
                  const SizedBox(width: 8),
                  for (final c in _categories) ...[
                    _categoryChip(c.id, '${c.icon ?? '📦'} ${c.nameAr}'),
                    const SizedBox(width: 8),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 8),
            Expanded(child: _buildBody()),
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) return const SkeletonImageTextGrid();
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('⚠️', style: TextStyle(fontSize: 40)),
              const SizedBox(height: 12),
              Text(_error!, style: const TextStyle(fontSize: 11, color: AppColors.error), textAlign: TextAlign.center),
              const SizedBox(height: 16),
              OutlinedButton(onPressed: _load, child: const Text('إعادة المحاولة')),
            ],
          ),
        ),
      );
    }
    final products = _products ?? [];
    if (products.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('🛍️', style: TextStyle(fontSize: 48)),
            const SizedBox(height: 12),
            Text(_query.isEmpty ? 'لا توجد منتجات حاليًا' : 'لا نتائج مطابقة', style: const TextStyle(color: AppColors.textFaint)),
          ],
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: GridView.builder(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 2, mainAxisSpacing: 12, crossAxisSpacing: 12, childAspectRatio: 0.72),
        itemCount: products.length,
        itemBuilder: (context, i) => _ProductCard(product: products[i], repo: _repo),
      ),
    );
  }

  Widget _categoryChip(String id, String label) {
    final selected = _categoryId == id;
    return ChoiceChip(
      label: Text(label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: selected ? Colors.white : context.bodyText)),
      selected: selected,
      selectedColor: AppColors.primary,
      backgroundColor: context.surfaceColor,
      side: BorderSide(color: selected ? AppColors.primary : context.borderColor),
      onSelected: (_) {
        setState(() => _categoryId = id);
        _load();
      },
    );
  }
}

class _ProductCard extends StatefulWidget {
  final UsedProduct product;
  final UsedGoodsRepository repo;
  const _ProductCard({required this.product, required this.repo});

  @override
  State<_ProductCard> createState() => _ProductCardState();
}

class _ProductCardState extends State<_ProductCard> {
  String? _coverImage;

  @override
  void initState() {
    super.initState();
    widget.repo.fetchProductImages(widget.product.id).then((imgs) {
      if (mounted && imgs.isNotEmpty) setState(() => _coverImage = imgs.first);
    }).catchError((_) {});
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.product;
    return Material(
      color: context.surfaceColor,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => UsedGoodsProductScreen(productId: p.id))),
        child: Container(
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(16), border: Border.all(color: context.borderColor)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AspectRatio(
                aspectRatio: 1.1,
                child: ClipRRect(
                  borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
                  child: _coverImage != null
                      ? LayoutBuilder(
                          builder: (context, c) => AppNetworkImage(
                            url: _coverImage!,
                            width: c.maxWidth,
                            height: c.maxHeight,
                            onTapOpenFullScreen: false,
                            errorBuilder: (_) => Container(color: context.mutedSurface, child: const Center(child: Text('📦', style: TextStyle(fontSize: 32)))),
                          ),
                        )
                      : Container(color: context.mutedSurface, child: const Center(child: Text('📦', style: TextStyle(fontSize: 32)))),
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(p.title, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5), maxLines: 1, overflow: TextOverflow.ellipsis),
                    const SizedBox(height: 4),
                    if (p.status == 'sold_out')
                      const Text('نفدت الكمية', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: AppColors.error))
                    else
                      Text('${p.price.toStringAsFixed(0)} ج.م', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14, color: AppColors.primary)),
                    const SizedBox(height: 4),
                    Text(
                      usedGoodsConditions[p.condition] ?? p.condition,
                      style: const TextStyle(fontSize: 10, color: AppColors.textFaint, fontWeight: FontWeight.w700),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
