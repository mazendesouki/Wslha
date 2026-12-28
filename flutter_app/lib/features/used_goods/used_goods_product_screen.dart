import 'package:flutter/material.dart';
import '../../core/api_session.dart';
import '../../core/theme.dart';
import '../../shared/widgets/app_network_image.dart';
import '../../shared/widgets/branded_header.dart';
import '../../shared/widgets/reauth_prompt.dart';
import '../../shared/widgets/skeleton.dart';
import 'used_goods_models.dart';
import 'used_goods_repository.dart';
import 'used_goods_seller_screen.dart';

/// Product detail screen (Phase 6) — mirrors
/// src/pages/used-goods/product/[id].astro: gallery, seller card +
/// follow, price/condition/defects, delivery-method picker, qty
/// stepper, add-to-cart, favorite, make-offer, Q&A, report.
class UsedGoodsProductScreen extends StatefulWidget {
  final String productId;
  const UsedGoodsProductScreen({super.key, required this.productId});

  @override
  State<UsedGoodsProductScreen> createState() => _UsedGoodsProductScreenState();
}

class _UsedGoodsProductScreenState extends State<UsedGoodsProductScreen> {
  final _repo = UsedGoodsRepository();
  final _offerPriceCtrl = TextEditingController();
  final _offerMessageCtrl = TextEditingController();
  final _questionCtrl = TextEditingController();

  UsedProduct? _product;
  List<String> _images = [];
  List<Map<String, String>> _attributes = [];
  List<UsedQuestion> _questions = [];
  UsedSeller? _seller;
  bool _loading = true;
  bool _notFound = false;
  bool _viewCounted = false;

  bool _isFavorited = false;
  bool _isFollowing = false;
  int _qty = 1;
  String _deliveryMethod = 'wslha';
  bool _addingToCart = false;
  bool _submittingOffer = false;
  bool _submittingQuestion = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _offerPriceCtrl.dispose();
    _offerMessageCtrl.dispose();
    _questionCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final product = await _repo.fetchProduct(widget.productId);
    if (!mounted) return;
    if (product == null) {
      setState(() {
        _notFound = true;
        _loading = false;
      });
      return;
    }
    final results = await Future.wait([
      _repo.fetchProductImages(product.id),
      _repo.fetchProductAttributes(product.id),
      _repo.fetchProductQuestions(product.id),
      _repo.fetchSeller(product.sellerPhone),
      _repo.myInteractions(productId: product.id, sellerPhone: product.sellerPhone),
    ]);
    if (!mounted) return;
    final interactions = results[4] as ({bool isFavorited, bool isFollowing});
    setState(() {
      _product = product;
      _images = results[0] as List<String>;
      _attributes = results[1] as List<Map<String, String>>;
      _questions = results[2] as List<UsedQuestion>;
      _seller = results[3] as UsedSeller?;
      _isFavorited = interactions.isFavorited;
      _isFollowing = interactions.isFollowing;
      _deliveryMethod = product.deliveryMethods.contains('wslha') ? 'wslha' : (product.deliveryMethods.isNotEmpty ? product.deliveryMethods.first : 'wslha');
      _loading = false;
    });
    if (!_viewCounted) {
      _viewCounted = true;
      _repo.incrementViews(product.id);
    }
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 2)));
  }

  /// Shows the plain "please log in" toast for a genuine auth/network
  /// failure — unless this device has no API session at all (a locally-
  /// "remembered" login from before api_session.dart's token layer
  /// existed, which no retry or toast fixes), in which case it shows the
  /// actionable re-login prompt instead. See ApiSession.hasNoSessionAtAll().
  Future<void> _loginRequiredToast(String msg) async {
    if (await ApiSession.hasNoSessionAtAll()) {
      if (mounted) showReauthRequiredSnackBar(context);
    } else {
      _toast(msg);
    }
  }

  Future<void> _toggleFavorite() async {
    final fav = await _repo.toggleFavorite(widget.productId);
    if (fav == null) {
      await _loginRequiredToast('سجّل الدخول أولاً للإضافة للمفضلة');
      return;
    }
    if (mounted) setState(() => _isFavorited = fav);
  }

  Future<void> _toggleFollow() async {
    final seller = _seller;
    if (seller == null) return;
    final following = await _repo.toggleFollow(seller.sellerPhone);
    if (following == null) {
      await _loginRequiredToast('سجّل الدخول أولاً للمتابعة');
      return;
    }
    if (mounted) setState(() => _isFollowing = following);
  }

  Future<void> _addToCart() async {
    final product = _product;
    if (product == null || _addingToCart) return;
    setState(() => _addingToCart = true);
    final ok = await _repo.addToCart(product.id, _qty, _deliveryMethod);
    if (!mounted) return;
    setState(() => _addingToCart = false);
    if (ok) {
      _toast('✅ تمت الإضافة إلى السلة');
    } else {
      await _loginRequiredToast('سجّل الدخول أولاً لإضافة منتجات للسلة');
    }
  }

  Future<void> _submitOffer() async {
    final product = _product;
    final price = num.tryParse(_offerPriceCtrl.text.trim());
    if (product == null || price == null || price <= 0) {
      _toast('أدخل سعرًا صحيحًا');
      return;
    }
    setState(() => _submittingOffer = true);
    final ok = await _repo.makeOffer(product.id, price, message: _offerMessageCtrl.text.trim());
    if (!mounted) return;
    setState(() => _submittingOffer = false);
    if (ok) {
      _toast('✅ تم إرسال عرضك للبائع');
      _offerPriceCtrl.clear();
      _offerMessageCtrl.clear();
    } else {
      await _loginRequiredToast('سجّل الدخول أولاً لتقديم عرض');
    }
  }

  Future<void> _submitQuestion() async {
    final product = _product;
    final q = _questionCtrl.text.trim();
    if (product == null || q.length < 3) {
      _toast('اكتب سؤالك كاملاً');
      return;
    }
    setState(() => _submittingQuestion = true);
    final ok = await _repo.askQuestion(product.id, q);
    if (!mounted) return;
    setState(() => _submittingQuestion = false);
    if (ok) {
      _toast('✅ تم إرسال سؤالك للبائع');
      _questionCtrl.clear();
      _load();
    } else {
      await _loginRequiredToast('سجّل الدخول أولاً لطرح سؤال');
    }
  }

  Future<void> _reportProduct() async {
    final product = _product;
    if (product == null) return;
    final reasonCtrl = TextEditingController();
    final reason = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('الإبلاغ عن هذا المنتج'),
        content: TextField(controller: reasonCtrl, autofocus: true, decoration: const InputDecoration(labelText: 'سبب الإبلاغ')),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.of(ctx).pop(reasonCtrl.text.trim()), child: const Text('إرسال')),
        ],
      ),
    );
    if (reason == null || reason.isEmpty) return;
    final ok = await _repo.reportProduct(product.id, reason);
    if (ok) {
      _toast('✅ تم استلام البلاغ، شكراً لك');
    } else {
      await _loginRequiredToast('سجّل الدخول أولاً للإبلاغ');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.mutedSurface,
      body: SafeArea(
        child: Column(
          children: [
            const BrandedHeader(title: 'تفاصيل المنتج'),
            Expanded(child: SafeArea(top: false, child: _buildBody())),
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AspectRatio(aspectRatio: 4 / 3, child: SkeletonBox(width: double.infinity, height: double.infinity, borderRadius: BorderRadius.all(Radius.circular(16)))),
            SizedBox(height: 16),
            SkeletonBox(width: 180, height: 16),
            SizedBox(height: 10),
            SkeletonBox(width: 100, height: 20),
          ],
        ),
      );
    }
    final product = _product;
    if (_notFound || product == null) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [Text('🔍', style: TextStyle(fontSize: 48)), SizedBox(height: 12), Text('المنتج غير موجود', style: TextStyle(color: AppColors.textFaint))],
        ),
      );
    }

    final soldOut = product.status == 'sold_out' || product.quantity < 1;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Stack(
          children: [
            _Gallery(images: _images, title: product.title),
            Positioned(
              top: 8,
              left: 8,
              child: _favoriteButton(),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            _badge(usedGoodsConditions[product.condition] ?? product.condition, AppColors.primary),
            if (_seller?.sellerType == 'commercial') _badge('🏪 بائع تاجر', AppColors.success),
            if (soldOut) _badge('نفدت الكمية', AppColors.error),
          ],
        ),
        const SizedBox(height: 10),
        Text(product.title, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 19)),
        const SizedBox(height: 6),
        Row(
          children: [
            if (product.compareAtPrice != null) ...[
              Text(
                '${product.compareAtPrice!.toStringAsFixed(0)} ج.م',
                style: const TextStyle(fontSize: 14, color: AppColors.textFaint, decoration: TextDecoration.lineThrough),
              ),
              const SizedBox(width: 8),
            ],
            Text('${product.price.toStringAsFixed(0)} ج.م', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 24, color: AppColors.primary)),
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _metaChip('📍 ${product.city ?? product.area ?? 'دمياط'}'),
            _metaChip('👁️ ${product.views} مشاهدة'),
            _metaChip('❤️ ${product.favoritesCount}'),
            for (final a in _attributes) _metaChip('${a['key']}: ${a['value']}'),
          ],
        ),
        if (product.defects != null && product.defects!.isNotEmpty) ...[
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: AppColors.error.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(10)),
            child: Text('⚠️ عيوب/ملاحظات: ${product.defects}', style: const TextStyle(fontSize: 12, color: AppColors.error)),
          ),
        ],
        const SizedBox(height: 16),
        Text(
          product.description?.isNotEmpty == true ? product.description! : 'لا يوجد وصف إضافي.',
          style: const TextStyle(fontSize: 13, color: AppColors.textFaint, height: 1.7),
        ),
        const SizedBox(height: 20),
        if (_seller != null) _sellerCard(_seller!),
        const SizedBox(height: 12),
        _sideCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    onPressed: _qty > 1 ? () => setState(() => _qty--) : null,
                    icon: const Icon(Icons.remove_circle_outline),
                  ),
                  Text('$_qty', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 16)),
                  IconButton(
                    onPressed: _qty < product.quantity ? () => setState(() => _qty++) : null,
                    icon: const Icon(Icons.add_circle_outline),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [
                  for (final m in product.deliveryMethods)
                    ChoiceChip(
                      label: Text(
                        m == 'wslha' ? '🚚 توصيل وصّلها' : '🤝 توصيل البائع مباشرة',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: _deliveryMethod == m ? Colors.white : context.bodyText),
                      ),
                      selected: _deliveryMethod == m,
                      selectedColor: AppColors.primary,
                      backgroundColor: context.mutedSurface,
                      onSelected: (_) => setState(() => _deliveryMethod = m),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: soldOut || _addingToCart ? null : _addToCart,
                icon: _addingToCart ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)) : const Icon(Icons.shopping_cart, size: 18),
                label: Text(soldOut ? 'نفدت الكمية' : '🛒 أضف إلى السلة'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _sideCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('💰 قدّم عرض سعر', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
              const SizedBox(height: 10),
              TextField(controller: _offerPriceCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'السعر المقترح (ج.م)')),
              const SizedBox(height: 8),
              TextField(controller: _offerMessageCtrl, decoration: const InputDecoration(labelText: 'رسالة (اختياري)')),
              const SizedBox(height: 10),
              OutlinedButton(
                onPressed: _submittingOffer ? null : _submitOffer,
                child: _submittingOffer ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('إرسال العرض'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _sideCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('❓ أسئلة عن المنتج', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
              const SizedBox(height: 10),
              if (_questions.isEmpty)
                const Text('لا توجد أسئلة بعد — كن أول من يسأل!', style: TextStyle(fontSize: 12, color: AppColors.textFaint))
              else
                for (final q in _questions) _qaItem(q),
              const SizedBox(height: 10),
              TextField(controller: _questionCtrl, decoration: const InputDecoration(labelText: 'اكتب سؤالك هنا…')),
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: _submittingQuestion ? null : _submitQuestion,
                child: _submittingQuestion ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('إرسال السؤال'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Center(
          child: TextButton(
            onPressed: _reportProduct,
            child: const Text('🚩 الإبلاغ عن هذا المنتج', style: TextStyle(color: AppColors.textFaint, fontSize: 12)),
          ),
        ),
      ],
    );
  }

  Widget _favoriteButton() => Material(
        color: _isFavorited ? const Color(0xFFFEE2E2) : Colors.white,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: _toggleFavorite,
          child: SizedBox(width: 40, height: 40, child: Center(child: Text(_isFavorited ? '❤️' : '🤍', style: const TextStyle(fontSize: 18)))),
        ),
      );

  Widget _sellerCard(UsedSeller seller) => _sideCard(
        child: Row(
          children: [
            Expanded(
              child: InkWell(
                onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => UsedGoodsSellerScreen(sellerPhone: seller.sellerPhone))),
                child: Row(
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(color: AppColors.primaryLight, borderRadius: BorderRadius.circular(22)),
                      child: Text(seller.sellerType == 'commercial' ? '🏪' : '👤', style: const TextStyle(fontSize: 20)),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('${seller.displayName}${seller.isVerified ? ' ✅' : ''}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13), maxLines: 1, overflow: TextOverflow.ellipsis),
                          Text('⭐ ${seller.rating.toStringAsFixed(1)} (${seller.reviews} تقييم)', style: const TextStyle(fontSize: 11, color: AppColors.textFaint)),
                        ],
                      ),
                    ),
                  ],
                ),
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
      );

  Widget _qaItem(UsedQuestion q) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('س: ${q.question}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
            Text(q.answer != null ? 'ج: ${q.answer}' : 'لم يتم الرد بعد', style: const TextStyle(fontSize: 12, color: AppColors.textFaint)),
          ],
        ),
      );

  Widget _sideCard({required Widget child}) => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: context.surfaceColor, borderRadius: BorderRadius.circular(16), border: Border.all(color: context.borderColor)),
        child: child,
      );

  Widget _badge(String label, Color color) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(999)),
        child: Text(label, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: color)),
      );

  Widget _metaChip(String text) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(color: context.mutedSurface, border: Border.all(color: context.borderColor), borderRadius: BorderRadius.circular(999)),
        child: Text(text, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: AppColors.textFaint)),
      );
}

class _Gallery extends StatefulWidget {
  final List<String> images;
  final String title;
  const _Gallery({required this.images, required this.title});

  @override
  State<_Gallery> createState() => _GalleryState();
}

class _GalleryState extends State<_Gallery> {
  final _controller = PageController();
  int _index = 0;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.images.isEmpty) {
      return AspectRatio(
        aspectRatio: 4 / 3,
        child: Container(
          decoration: BoxDecoration(color: context.mutedSurface, borderRadius: BorderRadius.circular(16)),
          child: const Center(child: Text('📦', style: TextStyle(fontSize: 56))),
        ),
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: Stack(
        children: [
          AspectRatio(
            aspectRatio: 4 / 3,
            child: PageView.builder(
              controller: _controller,
              onPageChanged: (i) => setState(() => _index = i),
              itemCount: widget.images.length,
              itemBuilder: (_, i) => LayoutBuilder(
                builder: (context, constraints) => AppNetworkImage(
                  url: widget.images[i],
                  width: constraints.maxWidth,
                  height: constraints.maxHeight,
                  fit: BoxFit.contain,
                  errorBuilder: (_) => Container(color: context.mutedSurface, child: const Center(child: Text('📦', style: TextStyle(fontSize: 56)))),
                ),
              ),
            ),
          ),
          if (widget.images.length > 1)
            Positioned(
              bottom: 10,
              left: 0,
              right: 0,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var i = 0; i < widget.images.length; i++)
                    Container(
                      margin: const EdgeInsets.symmetric(horizontal: 3),
                      width: i == _index ? 9 : 6,
                      height: 6,
                      decoration: BoxDecoration(color: i == _index ? Colors.white : Colors.white.withValues(alpha: 0.55), borderRadius: BorderRadius.circular(999)),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
