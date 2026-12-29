import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';
import '../../core/session.dart';
import '../../core/theme.dart';
import '../../shared/widgets/branded_header.dart';
import 'used_goods_models.dart';
import 'used_goods_orders_screen.dart';
import 'used_goods_repository.dart';

/// Checkout (Phase 6) — mirrors src/pages/used-goods/checkout.astro:
/// address form, wallet/cash payment pick, order summary, submit.
///
/// [_clientRequestId] is generated once per screen instance (not per
/// submit attempt), so retrying a failed/timed-out submit without
/// leaving this screen reuses the same id — letting
/// marketplace_checkout()'s idempotency check catch a genuine
/// double-submit instead of creating (and paying for) a second order.
/// Same reasoning as checkout.astro's module-scoped clientRequestId.
class UsedGoodsCheckoutScreen extends StatefulWidget {
  const UsedGoodsCheckoutScreen({super.key});

  @override
  State<UsedGoodsCheckoutScreen> createState() => _UsedGoodsCheckoutScreenState();
}

class _UsedGoodsCheckoutScreenState extends State<UsedGoodsCheckoutScreen> {
  final _repo = UsedGoodsRepository();
  final _clientRequestId = const Uuid().v4();
  final _nameCtrl = TextEditingController();
  final _addressCtrl = TextEditingController();
  String? _payMethod;
  List<UsedCartLine> _cartItems = [];
  bool _loadingCart = true;
  bool _submitting = false;
  String? _error;
  UsedCheckoutResult? _result;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _addressCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final session = await SessionStore.load();
    final cart = await _repo.getCart();
    if (!mounted) return;
    setState(() {
      _cartItems = cart;
      _loadingCart = false;
      if (session != null) _nameCtrl.text = session.name;
    });
  }

  Future<void> _submit() async {
    final name = _nameCtrl.text.trim();
    final address = _addressCtrl.text.trim();
    if (name.length < 2) {
      setState(() => _error = 'أدخل اسمك');
      return;
    }
    if (address.length < 5) {
      setState(() => _error = 'أدخل عنوانك بالتفصيل');
      return;
    }
    if (_payMethod == null) {
      setState(() => _error = 'اختر طريقة الدفع');
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    final outcome = await _repo.checkout(
      customerName: name,
      address: address,
      paymentMethod: _payMethod!,
      clientRequestId: _clientRequestId,
    );
    if (!mounted) return;
    setState(() => _submitting = false);
    if (!outcome.ok) {
      setState(() => _error = _errorMessage(outcome.error));
      return;
    }
    setState(() => _result = outcome.order);
  }

  String _errorMessage(String? code) {
    const messages = <String, String>{
      'no_token': 'سجّل الدخول أولاً لإتمام الطلب',
      'insufficient_wallet_balance': 'رصيد محفظتك غير كافٍ — اشحن محفظتك أو اختر الدفع عند الاستلام',
      'cart_has_unavailable_items': 'توجد منتجات في سلتك لم تعد متاحة — راجع السلة',
      'cart_empty': 'سلتك فارغة',
      'service_unavailable': 'خدمة سوق المستعمل غير متاحة حاليًا',
      'checkout_failed': 'حدث خطأ أثناء تنفيذ الطلب، حاول مرة أخرى',
      'network_error': 'تعذّر الاتصال بالخادم، تحقق من الإنترنت وحاول مرة أخرى',
    };
    return messages[code] ?? messages['checkout_failed']!;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.mutedSurface,
      body: SafeArea(
        child: Column(
          children: [
            const BrandedHeader(title: 'إتمام الطلب'),
            Expanded(child: _buildBody()),
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_result != null) return _successView(_result!);
    if (_loadingCart) return const Center(child: CircularProgressIndicator());
    if (_cartItems.isEmpty) {
      return const Center(child: Text('سلتك فارغة', style: TextStyle(color: AppColors.textFaint)));
    }

    final subtotal = _cartItems.fold<num>(0, (s, l) => s + l.lineTotal);

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [const Text('إجمالي المنتجات'), Text('${subtotal.toStringAsFixed(0)} ج.م', style: const TextStyle(fontWeight: FontWeight.w800))]),
              const SizedBox(height: 4),
              const Text('+ رسوم التوصيل والخدمة تُحسب نهائيًا بعد تأكيد الطلب', style: TextStyle(fontSize: 12, color: AppColors.textFaint)),
            ],
          ),
        ),
        const SizedBox(height: 16),
        _card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('بيانات التوصيل', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
              const SizedBox(height: 10),
              TextField(controller: _nameCtrl, decoration: const InputDecoration(labelText: 'اسمك الكامل')),
              const SizedBox(height: 10),
              TextField(controller: _addressCtrl, maxLines: 2, decoration: const InputDecoration(labelText: 'عنوانك بالتفصيل')),
            ],
          ),
        ),
        const SizedBox(height: 16),
        _card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('طريقة الدفع', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
              const SizedBox(height: 8),
              _payOption('wallet', '💰 رصيد المحفظة'),
              _payOption('cash', '💵 الدفع عند الاستلام'),
            ],
          ),
        ),
        if (_error != null) ...[
          const SizedBox(height: 14),
          Text(_error!, style: const TextStyle(color: AppColors.error, fontSize: 12), textAlign: TextAlign.center),
        ],
        const SizedBox(height: 20),
        FilledButton(
          onPressed: _submitting ? null : _submit,
          child: _submitting
              ? const SizedBox(height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
              : const Text('✅ تأكيد الطلب'),
        ),
      ],
    );
  }

  Widget _payOption(String value, String label) {
    final selected = _payMethod == value;
    return InkWell(
      onTap: () => setState(() => _payMethod = value),
      borderRadius: BorderRadius.circular(12),
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          border: Border.all(color: selected ? AppColors.primary : context.borderColor, width: selected ? 1.5 : 1),
          borderRadius: BorderRadius.circular(12),
          color: selected ? AppColors.primaryLight : null,
        ),
        child: Row(
          children: [
            Radio<String>(value: value, groupValue: _payMethod, onChanged: (v) => setState(() => _payMethod = v), activeColor: AppColors.primary),
            Text(label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
          ],
        ),
      ),
    );
  }

  Widget _successView(UsedCheckoutResult order) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('✅', style: TextStyle(fontSize: 48)),
              const SizedBox(height: 12),
              const Text('تم تأكيد طلبك بنجاح', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 18)),
              const SizedBox(height: 8),
              Text('الإجمالي النهائي: ${order.grandTotal.toStringAsFixed(0)} ج.م', style: const TextStyle(color: AppColors.textFaint)),
              const SizedBox(height: 20),
              FilledButton(
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const UsedGoodsOrdersScreen())),
                child: const Text('تتبع طلبي'),
              ),
              const SizedBox(height: 8),
              OutlinedButton(onPressed: () => Navigator.of(context).popUntil((r) => r.isFirst), child: const Text('متابعة التسوق')),
            ],
          ),
        ),
      );

  Widget _card({required Widget child}) => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: context.surfaceColor, borderRadius: BorderRadius.circular(16), border: Border.all(color: context.borderColor)),
        child: child,
      );
}
