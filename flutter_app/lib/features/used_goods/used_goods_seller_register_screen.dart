import 'package:flutter/material.dart';
import '../../core/phone_utils.dart';
import '../../core/theme.dart';
import '../../shared/widgets/branded_header.dart';
import 'used_goods_seller_models.dart';
import 'used_goods_seller_repository.dart';

/// Native "become a seller" form — mirrors src/pages/used-goods-seller/
/// register.astro. Pops with the new [UsedSellerProfile] on success so the
/// caller (the products screen's register gate) can move straight into the
/// dashboard without a second round-trip.
class UsedGoodsSellerRegisterScreen extends StatefulWidget {
  const UsedGoodsSellerRegisterScreen({super.key});

  @override
  State<UsedGoodsSellerRegisterScreen> createState() => _UsedGoodsSellerRegisterScreenState();
}

class _UsedGoodsSellerRegisterScreenState extends State<UsedGoodsSellerRegisterScreen> {
  final _repo = UsedGoodsSellerRepository();
  final _nameCtrl = TextEditingController();
  final _bioCtrl = TextEditingController();
  final _cityCtrl = TextEditingController();
  final _areaCtrl = TextEditingController();
  final _contactPhoneCtrl = TextEditingController();
  String _sellerType = 'individual';
  bool _submitting = false;
  String? _error;

  @override
  void dispose() {
    _nameCtrl.dispose();
    _bioCtrl.dispose();
    _cityCtrl.dispose();
    _areaCtrl.dispose();
    _contactPhoneCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_nameCtrl.text.trim().length < 2) {
      setState(() => _error = 'أدخل اسم المتجر/البائع');
      return;
    }
    final contactPhoneRaw = _contactPhoneCtrl.text.trim();
    if (contactPhoneRaw.isNotEmpty && !isEgyptianMobile(contactPhoneRaw)) {
      setState(() => _error = egPhoneError);
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    final seller = await _repo.registerSeller(
      sellerType: _sellerType,
      displayName: _nameCtrl.text.trim(),
      bio: _bioCtrl.text.trim().isEmpty ? null : _bioCtrl.text.trim(),
      city: _cityCtrl.text.trim().isEmpty ? null : _cityCtrl.text.trim(),
      area: _areaCtrl.text.trim().isEmpty ? null : _areaCtrl.text.trim(),
      contactPhone: contactPhoneRaw.isEmpty ? null : normalizeEgyptianPhone(contactPhoneRaw),
    );
    if (!mounted) return;
    setState(() => _submitting = false);
    if (seller == null) {
      setState(() => _error = 'سجّل الدخول أولاً، أو حدث خطأ — حاول مرة أخرى');
      return;
    }
    Navigator.of(context).pop(seller);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.mutedSurface,
      body: SafeArea(
        child: Column(children: [
          const BrandedHeader(title: '🏪 سجّل كبائع'),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('سجّل كبائع فردي أو تاجر وابدأ عرض منتجاتك المستعملة للبيع', style: TextStyle(fontSize: 13, color: AppColors.textFaint)),
                  const SizedBox(height: 16),
                  if (_error != null) ...[
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(color: AppColors.error.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(10)),
                      child: Text(_error!, style: const TextStyle(color: AppColors.error, fontSize: 12)),
                    ),
                    const SizedBox(height: 12),
                  ],
                  const Text('نوع الحساب', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 8),
                  Row(children: [
                    Expanded(
                      child: ChoiceChip(
                        label: const Text('فردي'),
                        selected: _sellerType == 'individual',
                        selectedColor: AppColors.primary,
                        labelStyle: TextStyle(color: _sellerType == 'individual' ? Colors.white : null, fontWeight: FontWeight.w700),
                        onSelected: (_) => setState(() => _sellerType = 'individual'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: ChoiceChip(
                        label: const Text('تاجر'),
                        selected: _sellerType == 'commercial',
                        selectedColor: AppColors.primary,
                        labelStyle: TextStyle(color: _sellerType == 'commercial' ? Colors.white : null, fontWeight: FontWeight.w700),
                        onSelected: (_) => setState(() => _sellerType = 'commercial'),
                      ),
                    ),
                  ]),
                  const SizedBox(height: 14),
                  TextField(controller: _nameCtrl, decoration: const InputDecoration(labelText: 'اسم المتجر/البائع', hintText: 'مثال: محل أحمد للإلكترونيات')),
                  const SizedBox(height: 10),
                  TextField(controller: _bioCtrl, maxLines: 3, decoration: const InputDecoration(labelText: 'نبذة عنك (اختياري)', alignLabelWithHint: true)),
                  const SizedBox(height: 10),
                  TextField(controller: _cityCtrl, decoration: const InputDecoration(labelText: 'المدينة', hintText: 'دمياط')),
                  const SizedBox(height: 10),
                  TextField(controller: _areaCtrl, decoration: const InputDecoration(labelText: 'المنطقة (اختياري)')),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _contactPhoneCtrl,
                    keyboardType: TextInputType.phone,
                    decoration: const InputDecoration(labelText: 'رقم تواصل العملاء (اختياري)', hintText: 'رقم مختلف عن رقم تسجيل الدخول، يظهر للعملاء'),
                  ),
                  const SizedBox(height: 20),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: _submitting ? null : _submit,
                      style: FilledButton.styleFrom(backgroundColor: AppColors.primary, padding: const EdgeInsets.symmetric(vertical: 14)),
                      child: _submitting
                          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                          : const Text('تسجيل'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ]),
      ),
    );
  }
}
