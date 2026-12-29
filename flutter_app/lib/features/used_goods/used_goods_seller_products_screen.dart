import 'package:flutter/material.dart';
import '../../core/theme.dart';
import '../../shared/widgets/branded_header.dart';
import 'used_goods_models.dart';
import 'used_goods_seller_models.dart';
import 'used_goods_seller_product_form_screen.dart';
import 'used_goods_seller_register_screen.dart';
import 'used_goods_seller_repository.dart';

/// "My products" seller screen — mirrors src/pages/used-goods-seller/
/// products.astro, plus index.astro's register-gate (not a registered
/// seller yet → CTA instead of the list) folded into the same screen to
/// keep this native entry point to one tap from the browse header. This
/// is the "add new ad" button that was missing from the app entirely —
/// Phase 7's seller dashboard was web-only.
class UsedGoodsSellerProductsScreen extends StatefulWidget {
  const UsedGoodsSellerProductsScreen({super.key});

  @override
  State<UsedGoodsSellerProductsScreen> createState() => _UsedGoodsSellerProductsScreenState();
}

class _UsedGoodsSellerProductsScreenState extends State<UsedGoodsSellerProductsScreen> {
  final _repo = UsedGoodsSellerRepository();
  bool _loading = true;
  UsedSellerProfile? _seller;
  List<UsedMyProduct> _products = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final seller = await _repo.myProfile();
    if (!mounted) return;
    if (seller == null) {
      setState(() {
        _seller = null;
        _loading = false;
      });
      return;
    }
    final products = await _repo.myProducts();
    if (!mounted) return;
    setState(() {
      _seller = seller;
      _products = products;
      _loading = false;
    });
  }

  Future<void> _openRegister() async {
    final seller = await Navigator.of(context).push<UsedSellerProfile>(
      MaterialPageRoute(builder: (_) => const UsedGoodsSellerRegisterScreen()),
    );
    if (seller != null) _load();
  }

  Future<void> _openForm({String? productId}) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => UsedGoodsSellerProductFormScreen(productId: productId)),
    );
    if (saved == true) _load();
  }

  Future<void> _submitForReview(String id) async {
    final (ok, error) = await _repo.submitProductForReview(id);
    if (!ok && error == 'merchant_not_verified' && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('أكمل توثيق حسابك التجاري من موقع وصّلها قبل إرسال المنتج للمراجعة')),
      );
    }
    _load();
  }

  Future<void> _editQuantity(UsedMyProduct p) async {
    final ctrl = TextEditingController(text: p.quantity.toString());
    final next = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('الكمية الجديدة'),
        content: TextField(controller: ctrl, keyboardType: TextInputType.number, autofocus: true),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.of(ctx).pop(int.tryParse(ctrl.text.trim())), child: const Text('حفظ')),
        ],
      ),
    );
    if (next == null || next < 0) return;
    await _repo.setProductQuantity(p.id, next);
    _load();
  }

  Future<void> _archive(String id) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('أرشفة المنتج'),
        content: const Text('هل تريد أرشفة هذا المنتج؟ لن يظهر بعد ذلك للعملاء.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('أرشفة')),
        ],
      ),
    );
    if (confirmed != true) return;
    await _repo.archiveProduct(id);
    _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.mutedSurface,
      floatingActionButton: _seller == null || _loading
          ? null
          : FloatingActionButton.extended(
              onPressed: () => _openForm(),
              backgroundColor: AppColors.primary,
              icon: const Icon(Icons.add, color: Colors.white),
              label: const Text('منتج جديد', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
            ),
      body: SafeArea(
        child: Column(children: [
          BrandedHeader(title: _seller?.sellerType == 'commercial' ? '🏪 لوحة تحكم التاجر' : '📦 منتجاتي'),
          if (_seller?.sellerType == 'commercial') _businessCard(_seller!),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _seller == null
                    ? _registerCta()
                    : RefreshIndicator(
                        onRefresh: _load,
                        child: _products.isEmpty
                            ? ListView(children: const [
                                SizedBox(height: 80),
                                Center(child: Text('لا توجد منتجات بعد — أضف أول منتج لك.', style: TextStyle(color: AppColors.textFaint))),
                              ])
                            : ListView.builder(
                                padding: const EdgeInsets.fromLTRB(16, 12, 16, 90),
                                itemCount: _products.length,
                                itemBuilder: (_, i) => _productCard(_products[i]),
                              ),
                      ),
          ),
        ]),
      ),
    );
  }

  static const _verifyBadgeText = <String, String>{
    'verified': 'موثّق',
    'pending': 'قيد المراجعة',
    'unverified': 'غير موثّق',
    'rejected': 'مرفوض',
  };
  static const _verifyBadgeColors = <String, Color>{
    'verified': Color(0xFFDCFCE7),
    'pending': Color(0xFFFEF9C3),
    'unverified': Color(0xFFFEE2E2),
    'rejected': Color(0xFFFEE2E2),
  };
  static const _verifyBadgeTextColors = <String, Color>{
    'verified': Color(0xFF166534),
    'pending': Color(0xFF854D0E),
    'unverified': Color(0xFF991B1B),
    'rejected': Color(0xFF991B1B),
  };

  Widget _businessCard(UsedSellerProfile seller) {
    final status = seller.verificationStatus;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.primaryLight,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.primary, width: 1.5),
      ),
      child: Row(children: [
        const Text('🏢', style: TextStyle(fontSize: 28)),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Flexible(
                child: Text(
                  seller.legalEntityName ?? seller.displayName,
                  style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(color: _verifyBadgeColors[status], borderRadius: BorderRadius.circular(999)),
                child: Text(_verifyBadgeText[status] ?? status, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: _verifyBadgeTextColors[status])),
              ),
            ]),
            const SizedBox(height: 2),
            Text(
              seller.commercialRegistrationNumber != null ? 'سجل تجاري: ${seller.commercialRegistrationNumber}' : 'بدون سجل تجاري مسجّل',
              style: const TextStyle(fontSize: 12, color: AppColors.textFaint),
            ),
          ]),
        ),
      ]),
    );
  }

  Widget _registerCta() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('🛍️', style: TextStyle(fontSize: 48)),
            const SizedBox(height: 12),
            const Text('ابدأ البيع في سوق المستعمل', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
            const SizedBox(height: 6),
            Text('سجّل كبائع فردي أو تاجر وابدأ عرض منتجاتك المستعملة للبيع', textAlign: TextAlign.center, style: TextStyle(color: AppColors.textFaint, fontSize: 13)),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _openRegister,
              style: FilledButton.styleFrom(backgroundColor: AppColors.primary, padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12)),
              child: const Text('سجّل كبائع'),
            ),
          ],
        ),
      ),
    );
  }

  static const _badgeColors = <String, Color>{
    'draft': Color(0xFFE5E7EB),
    'submitted': Color(0xFFFEF9C3),
    'under_review': Color(0xFFFEF9C3),
    'approved': Color(0xFFDCFCE7),
    'sold_out': Color(0xFFDCFCE7),
    'rejected': Color(0xFFFEE2E2),
    'changes_requested': Color(0xFFFFEDD5),
    'suspended': Color(0xFFFEE2E2),
    'archived': Color(0xFFF3F4F6),
  };
  static const _badgeTextColors = <String, Color>{
    'draft': Color(0xFF374151),
    'submitted': Color(0xFF854D0E),
    'under_review': Color(0xFF854D0E),
    'approved': Color(0xFF166534),
    'sold_out': Color(0xFF166534),
    'rejected': Color(0xFF991B1B),
    'changes_requested': Color(0xFF9A3412),
    'suspended': Color(0xFF991B1B),
    'archived': Color(0xFF6B7280),
  };

  Widget _productCard(UsedMyProduct p) {
    final note = p.status == 'rejected' && p.rejectionReason != null
        ? 'سبب الرفض: ${p.rejectionReason}'
        : p.status == 'changes_requested' && p.adminNote != null
            ? 'ملاحظة الإدارة: ${p.adminNote}'
            : null;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(border: Border.all(color: context.borderColor), borderRadius: BorderRadius.circular(14)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: p.coverImage != null
                ? Image.network(p.coverImage!, width: 64, height: 64, fit: BoxFit.cover)
                : Container(width: 64, height: 64, color: context.mutedSurface, child: const Icon(Icons.inventory_2_outlined)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(p.title, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                const SizedBox(height: 4),
                Text('${p.price.toStringAsFixed(0)} ج.م', style: const TextStyle(fontWeight: FontWeight.w900, color: Color(0xFF059669))),
                const SizedBox(height: 4),
                Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                    decoration: BoxDecoration(color: _badgeColors[p.status] ?? context.mutedSurface, borderRadius: BorderRadius.circular(999)),
                    child: Text(usedGoodsSellerStatusLabels[p.status] ?? p.status, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: _badgeTextColors[p.status])),
                  ),
                  Text('${usedGoodsConditions[p.condition] ?? p.condition} · الكمية: ${p.quantity}', style: const TextStyle(fontSize: 11, color: AppColors.textFaint)),
                ]),
                if (note != null) ...[
                  const SizedBox(height: 4),
                  Text(note, style: const TextStyle(fontSize: 11, color: AppColors.error)),
                ],
                const SizedBox(height: 8),
                Wrap(spacing: 6, runSpacing: 6, children: [
                  OutlinedButton(onPressed: () => _openForm(productId: p.id), style: _smallBtn, child: const Text('تعديل')),
                  if (['draft', 'changes_requested', 'rejected'].contains(p.status))
                    OutlinedButton(onPressed: () => _submitForReview(p.id), style: _smallBtn, child: const Text('إرسال للمراجعة')),
                  if (['approved', 'sold_out'].contains(p.status))
                    OutlinedButton(onPressed: () => _editQuantity(p), style: _smallBtn, child: const Text('تعديل الكمية')),
                  if (p.status != 'archived')
                    OutlinedButton(onPressed: () => _archive(p.id), style: _smallBtn, child: const Text('أرشفة')),
                ]),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static final _smallBtn = OutlinedButton.styleFrom(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
    textStyle: const TextStyle(fontSize: 11.5),
    minimumSize: Size.zero,
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  );
}
