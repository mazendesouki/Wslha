import 'package:flutter/material.dart';
import '../../core/theme.dart';
import '../../shared/widgets/app_network_image.dart';
import '../../shared/widgets/branded_header.dart';
import 'used_goods_checkout_screen.dart';
import 'used_goods_models.dart';
import 'used_goods_repository.dart';

/// Cart, grouped by seller (Phase 6) — mirrors
/// src/pages/used-goods/cart.astro. "متابعة إلى الدفع" is a plain
/// button that only navigates when every line is available, matching
/// the website's fix for its checkout link remaining tappable while
/// visually disabled (code review finding on Phase 5).
class UsedGoodsCartScreen extends StatefulWidget {
  const UsedGoodsCartScreen({super.key});

  @override
  State<UsedGoodsCartScreen> createState() => _UsedGoodsCartScreenState();
}

class _UsedGoodsCartScreenState extends State<UsedGoodsCartScreen> {
  final _repo = UsedGoodsRepository();
  List<UsedCartLine> _lines = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final lines = await _repo.getCart();
    if (!mounted) return;
    setState(() {
      _lines = lines;
      _loading = false;
    });
  }

  Future<void> _remove(String productId) async {
    await _repo.removeFromCart(productId);
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final subtotal = _lines.fold<num>(0, (s, l) => s + l.lineTotal);
    final hasUnavailable = _lines.any((l) => !l.isAvailable);

    final bySeller = <String, List<UsedCartLine>>{};
    for (final l in _lines) {
      bySeller.putIfAbsent(l.sellerPhone, () => []).add(l);
    }

    return Scaffold(
      backgroundColor: context.mutedSurface,
      body: SafeArea(
        child: Column(
          children: [
            const BrandedHeader(title: '🛒 سلة المشتريات'),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _lines.isEmpty
                      ? const Center(child: Text('🛒 سلتك فارغة', style: TextStyle(color: AppColors.textFaint)))
                      : RefreshIndicator(
                          onRefresh: _load,
                          child: ListView(
                            padding: const EdgeInsets.all(16),
                            children: [
                              for (final entry in bySeller.entries) _sellerGroup(entry.key, entry.value),
                              const SizedBox(height: 8),
                            ],
                          ),
                        ),
            ),
            if (!_loading && _lines.isNotEmpty) _summary(subtotal, hasUnavailable),
          ],
        ),
      ),
    );
  }

  Widget _sellerGroup(String sellerPhone, List<UsedCartLine> lines) {
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      decoration: BoxDecoration(color: context.surfaceColor, borderRadius: BorderRadius.circular(16), border: Border.all(color: context.borderColor)),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            color: context.mutedSurface,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(child: Text(lines.first.sellerName, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13), overflow: TextOverflow.ellipsis)),
                Text(
                  lines.first.deliveryMethod == 'wslha' ? '🚚 توصيل وصّلها' : '🤝 توصيل البائع',
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: AppColors.textFaint),
                ),
              ],
            ),
          ),
          for (final l in lines) _cartLine(l),
        ],
      ),
    );
  }

  Widget _cartLine(UsedCartLine l) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(border: Border(top: BorderSide(color: context.borderColor))),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: l.imageUrl != null
                ? AppNetworkImage(url: l.imageUrl!, width: 60, height: 60, onTapOpenFullScreen: false, errorBuilder: (_) => Container(width: 60, height: 60, color: context.mutedSurface, child: const Center(child: Text('📦'))))
                : Container(width: 60, height: 60, color: context.mutedSurface, child: const Center(child: Text('📦', style: TextStyle(fontSize: 22)))),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l.title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600), maxLines: 1, overflow: TextOverflow.ellipsis),
                const SizedBox(height: 4),
                Text('${l.unitPrice.toStringAsFixed(0)} ج.م', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: Color(0xFF059669))),
                Text('الكمية: ${l.quantity}', style: const TextStyle(fontSize: 11, color: AppColors.textFaint)),
                if (!l.isAvailable) const Text('⚠️ لم يعد هذا المنتج متاحًا', style: TextStyle(fontSize: 11, color: AppColors.error, fontWeight: FontWeight.w800)),
              ],
            ),
          ),
          IconButton(icon: const Icon(Icons.delete_outline, color: AppColors.textFaint), onPressed: () => _remove(l.productId)),
        ],
      ),
    );
  }

  Widget _summary(num subtotal, bool hasUnavailable) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: context.surfaceColor,
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.06), blurRadius: 10, offset: const Offset(0, -2))],
      ),
      child: SafeArea(
        top: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [const Text('عدد المنتجات'), Text('${_lines.length}')]),
            const SizedBox(height: 6),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text('إجمالي المنتجات', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 15)),
                Text('${subtotal.toStringAsFixed(0)} ج.م', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15, color: AppColors.primary)),
              ],
            ),
            const SizedBox(height: 4),
            const Text('+ رسوم التوصيل (تُحسب عند الدفع حسب طريقة التوصيل)', style: TextStyle(fontSize: 11, color: AppColors.textFaint)),
            if (hasUnavailable) const Padding(padding: EdgeInsets.only(top: 8), child: Text('يرجى إزالة المنتجات غير المتاحة قبل إتمام الطلب', style: TextStyle(fontSize: 12, color: AppColors.error))),
            const SizedBox(height: 10),
            FilledButton(
              onPressed: hasUnavailable ? null : () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const UsedGoodsCheckoutScreen())),
              child: const Text('متابعة إلى الدفع'),
            ),
          ],
        ),
      ),
    );
  }
}
