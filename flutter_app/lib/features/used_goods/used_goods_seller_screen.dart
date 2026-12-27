import 'package:flutter/material.dart';
import '../../core/theme.dart';
import '../../shared/widgets/app_network_image.dart';
import '../../shared/widgets/branded_header.dart';
import '../../shared/widgets/skeleton.dart';
import 'used_goods_models.dart';
import 'used_goods_product_screen.dart';
import 'used_goods_repository.dart';

/// Seller public profile (Phase 6) — mirrors
/// src/pages/used-goods/seller/[phone].astro: header + follow button,
/// grid of the seller's live listings.
class UsedGoodsSellerScreen extends StatefulWidget {
  final String sellerPhone;
  const UsedGoodsSellerScreen({super.key, required this.sellerPhone});

  @override
  State<UsedGoodsSellerScreen> createState() => _UsedGoodsSellerScreenState();
}

class _UsedGoodsSellerScreenState extends State<UsedGoodsSellerScreen> {
  final _repo = UsedGoodsRepository();
  UsedSeller? _seller;
  List<UsedProduct> _products = [];
  bool _loading = true;
  bool _notFound = false;
  bool _isFollowing = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final seller = await _repo.fetchSeller(widget.sellerPhone);
    if (!mounted) return;
    if (seller == null) {
      setState(() {
        _notFound = true;
        _loading = false;
      });
      return;
    }
    final results = await Future.wait([
      _repo.fetchSellerProducts(seller.sellerPhone),
      _repo.myInteractions(sellerPhone: seller.sellerPhone),
    ]);
    if (!mounted) return;
    final interactions = results[1] as ({bool isFavorited, bool isFollowing});
    setState(() {
      _seller = seller;
      _products = results[0] as List<UsedProduct>;
      _isFollowing = interactions.isFollowing;
      _loading = false;
    });
  }

  Future<void> _toggleFollow() async {
    final seller = _seller;
    if (seller == null) return;
    final following = await _repo.toggleFollow(seller.sellerPhone);
    if (!mounted) return;
    if (following == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('سجّل الدخول أولاً للمتابعة')));
      return;
    }
    setState(() => _isFollowing = following);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.mutedSurface,
      body: SafeArea(
        child: Column(
          children: [
            const BrandedHeader(title: 'صفحة البائع'),
            Expanded(child: _buildBody()),
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) return const SkeletonImageTextGrid();
    final seller = _seller;
    if (_notFound || seller == null) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [Text('🔍', style: TextStyle(fontSize: 48)), SizedBox(height: 12), Text('هذا البائع غير موجود', style: TextStyle(color: AppColors.textFaint))],
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(color: context.surfaceColor, borderRadius: BorderRadius.circular(16), border: Border.all(color: context.borderColor)),
          child: Row(
            children: [
              Container(
                width: 56,
                height: 56,
                alignment: Alignment.center,
                decoration: BoxDecoration(color: AppColors.primaryLight, borderRadius: BorderRadius.circular(28)),
                child: Text(seller.sellerType == 'commercial' ? '🏪' : '👤', style: const TextStyle(fontSize: 24)),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('${seller.displayName}${seller.isVerified ? ' ✅' : ''}', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 16)),
                    const SizedBox(height: 4),
                    Text('⭐ ${seller.rating.toStringAsFixed(1)} (${seller.reviews} تقييم) · ${seller.city ?? 'دمياط'}', style: const TextStyle(fontSize: 12, color: AppColors.textFaint)),
                    if (seller.bio != null && seller.bio!.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(seller.bio!, style: const TextStyle(fontSize: 12, color: AppColors.textFaint)),
                    ],
                    if (seller.contactPhone != null && seller.contactPhone!.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text('📞 ${seller.contactPhone}', style: const TextStyle(fontSize: 12, color: AppColors.textFaint)),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed: _toggleFollow,
                style: OutlinedButton.styleFrom(
                  foregroundColor: _isFollowing ? Colors.white : AppColors.primary,
                  backgroundColor: _isFollowing ? AppColors.primary : null,
                  side: const BorderSide(color: AppColors.primary),
                ),
                child: Text(_isFollowing ? 'تتابعه' : '+ متابعة', style: const TextStyle(fontSize: 12)),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        if (_products.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 40),
            child: Center(child: Text('لا توجد منتجات معروضة حالياً.', style: TextStyle(color: AppColors.textFaint))),
          )
        else
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 2, mainAxisSpacing: 12, crossAxisSpacing: 12, childAspectRatio: 0.72),
            itemCount: _products.length,
            itemBuilder: (context, i) => _SellerProductCard(product: _products[i], repo: _repo),
          ),
      ],
    );
  }
}

class _SellerProductCard extends StatefulWidget {
  final UsedProduct product;
  final UsedGoodsRepository repo;
  const _SellerProductCard({required this.product, required this.repo});

  @override
  State<_SellerProductCard> createState() => _SellerProductCardState();
}

class _SellerProductCardState extends State<_SellerProductCard> {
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
                    Text(p.title, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5), maxLines: 2, overflow: TextOverflow.ellipsis),
                    const SizedBox(height: 4),
                    Text('${p.price.toStringAsFixed(0)} ج.م', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 13, color: Color(0xFF059669))),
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
