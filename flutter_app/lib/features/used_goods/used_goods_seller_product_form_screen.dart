import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import '../../core/theme.dart';
import '../../shared/widgets/branded_header.dart';
import 'used_goods_models.dart';
import 'used_goods_repository.dart';
import 'used_goods_seller_models.dart';
import 'used_goods_seller_repository.dart';

class _PickedImage {
  final String? existingUrl; // already-uploaded (edit mode) vs freshly picked
  final Uint8List? bytes;
  final String? filename;
  const _PickedImage.existing(this.existingUrl) : bytes = null, filename = null;
  const _PickedImage.picked(this.bytes, this.filename) : existingUrl = null;
}

/// Native in-app "add new ad" form — mirrors src/pages/used-goods-seller/
/// product-form.astro's fields/flow exactly (Phase 7 was web-only; this is
/// the Flutter counterpart). [productId] null = new listing; non-null =
/// edit an existing one (prefilled via productDetail()).
class UsedGoodsSellerProductFormScreen extends StatefulWidget {
  final String? productId;
  const UsedGoodsSellerProductFormScreen({super.key, this.productId});

  @override
  State<UsedGoodsSellerProductFormScreen> createState() => _UsedGoodsSellerProductFormScreenState();
}

class _UsedGoodsSellerProductFormScreenState extends State<UsedGoodsSellerProductFormScreen> {
  final _sellerRepo = UsedGoodsSellerRepository();
  final _marketRepo = UsedGoodsRepository();
  final _picker = ImagePicker();

  final _titleCtrl = TextEditingController();
  final _descCtrl = TextEditingController();
  final _brandCtrl = TextEditingController();
  final _modelCtrl = TextEditingController();
  final _priceCtrl = TextEditingController();
  final _compareCtrl = TextEditingController();
  final _qtyCtrl = TextEditingController(text: '1');
  final _cityCtrl = TextEditingController(text: 'دمياط');
  final _areaCtrl = TextEditingController();
  final _defectsCtrl = TextEditingController();
  final _repairCtrl = TextEditingController();
  final List<TextEditingController> _attrKeyCtrls = [];
  final List<TextEditingController> _attrValueCtrls = [];

  List<UsedCategory> _categories = [];
  String? _categoryId;
  String _condition = 'used_good';
  bool _dmWslha = true;
  bool _dmSeller = false;
  final List<_PickedImage> _images = [];

  bool _loading = true;
  bool _submitting = false;
  String? _error;
  String? _currentStatus; // edit mode: existing product's status

  bool get _editing => widget.productId != null;
  bool get _liveEdit => _currentStatus != null && ['approved', 'sold_out'].contains(_currentStatus);

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _descCtrl.dispose();
    _brandCtrl.dispose();
    _modelCtrl.dispose();
    _priceCtrl.dispose();
    _compareCtrl.dispose();
    _qtyCtrl.dispose();
    _cityCtrl.dispose();
    _areaCtrl.dispose();
    _defectsCtrl.dispose();
    _repairCtrl.dispose();
    for (final c in _attrKeyCtrls) {
      c.dispose();
    }
    for (final c in _attrValueCtrls) {
      c.dispose();
    }
    super.dispose();
  }

  void _addAttrRow({String key = '', String value = ''}) {
    setState(() {
      _attrKeyCtrls.add(TextEditingController(text: key));
      _attrValueCtrls.add(TextEditingController(text: value));
    });
  }

  Future<void> _load() async {
    final categories = await _marketRepo.fetchCategories();
    if (!mounted) return;
    setState(() => _categories = categories);

    if (widget.productId != null) {
      final p = await _sellerRepo.productDetail(widget.productId!);
      if (!mounted) return;
      if (p == null) {
        setState(() {
          _loading = false;
          _error = 'هذا المنتج غير موجود';
        });
        return;
      }
      _titleCtrl.text = p.title;
      _descCtrl.text = p.description ?? '';
      _brandCtrl.text = p.brand ?? '';
      _modelCtrl.text = p.model ?? '';
      _priceCtrl.text = p.price == p.price.roundToDouble() ? p.price.toInt().toString() : p.price.toString();
      _compareCtrl.text = p.compareAtPrice != null ? p.compareAtPrice.toString() : '';
      _qtyCtrl.text = p.quantity.toString();
      _cityCtrl.text = p.city ?? '';
      _areaCtrl.text = p.area ?? '';
      _defectsCtrl.text = p.defects ?? '';
      _repairCtrl.text = p.repairHistory ?? '';
      setState(() {
        _categoryId = p.categoryId;
        _condition = p.condition;
        _dmWslha = p.deliveryMethods.contains('wslha');
        _dmSeller = p.deliveryMethods.contains('seller');
        _currentStatus = p.status;
        for (final img in p.images) {
          _images.add(_PickedImage.existing(img.url));
        }
        for (final a in p.attributes) {
          _addAttrRow(key: a.key, value: a.value);
        }
        _loading = false;
      });
    } else {
      _addAttrRow();
      setState(() => _loading = false);
    }
  }

  Future<void> _pickImages() async {
    final shots = await _picker.pickMultiImage(imageQuality: 85);
    if (shots.isEmpty || !mounted) return;
    for (final shot in shots) {
      final bytes = await shot.readAsBytes();
      _images.add(_PickedImage.picked(bytes, shot.name));
    }
    setState(() {});
  }

  Future<void> _submit(bool saveAsDraft) async {
    final categoryId = _categoryId;
    final price = num.tryParse(_priceCtrl.text.trim());
    if (categoryId == null || _titleCtrl.text.trim().length < 3 || price == null || price < 0) {
      setState(() => _error = 'أكمل الحقول الأساسية: الفئة، العنوان، والسعر');
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });

    // Upload any freshly-picked images first — existing ones (edit mode)
    // already have a URL and don't need re-uploading.
    final uploadedUrls = <String>[];
    for (final img in _images) {
      if (img.existingUrl != null) {
        uploadedUrls.add(img.existingUrl!);
        continue;
      }
      final url = await _sellerRepo.uploadProductImage(img.bytes!, img.filename ?? 'photo.jpg');
      if (url != null) uploadedUrls.add(url);
    }
    final images = uploadedUrls.map(UsedProductImage.new).toList();

    final deliveryMethods = <String>[if (_dmWslha) 'wslha', if (_dmSeller) 'seller'];
    final attributes = <UsedProductAttribute>[];
    for (var i = 0; i < _attrKeyCtrls.length; i++) {
      final k = _attrKeyCtrls[i].text.trim();
      final v = _attrValueCtrls[i].text.trim();
      if (k.isNotEmpty && v.isNotEmpty) attributes.add(UsedProductAttribute(k, v));
    }
    final quantity = int.tryParse(_qtyCtrl.text.trim()) ?? 0;
    final compareAtPrice = _compareCtrl.text.trim().isEmpty ? null : num.tryParse(_compareCtrl.text.trim());
    final description = _descCtrl.text.trim().isEmpty ? null : _descCtrl.text.trim();
    final brand = _brandCtrl.text.trim().isEmpty ? null : _brandCtrl.text.trim();
    final model = _modelCtrl.text.trim().isEmpty ? null : _modelCtrl.text.trim();
    final city = _cityCtrl.text.trim().isEmpty ? null : _cityCtrl.text.trim();
    final area = _areaCtrl.text.trim().isEmpty ? null : _areaCtrl.text.trim();
    final defects = _defectsCtrl.text.trim().isEmpty ? null : _defectsCtrl.text.trim();
    final repairHistory = _repairCtrl.text.trim().isEmpty ? null : _repairCtrl.text.trim();

    if (_editing) {
      var ok = await _sellerRepo.updateProduct(
        widget.productId!,
        categoryId: categoryId,
        title: _titleCtrl.text.trim(),
        description: description,
        brand: brand,
        model: model,
        condition: _condition,
        price: price,
        compareAtPrice: compareAtPrice,
        defects: defects,
        repairHistory: repairHistory,
        deliveryMethods: deliveryMethods,
      );
      if (ok) ok = await _sellerRepo.setProductQuantity(widget.productId!, quantity);
      if (ok) await _sellerRepo.setProductImages(widget.productId!, images);
      var submitOk = true; String? submitError;
      if (ok && !saveAsDraft && !_liveEdit) {
        (submitOk, submitError) = await _sellerRepo.submitProductForReview(widget.productId!);
      }
      if (!mounted) return;
      setState(() => _submitting = false);
      if (!ok) {
        setState(() => _error = 'تعذر حفظ التعديلات، حاول مرة أخرى');
        return;
      }
      if (!submitOk) {
        setState(() => _error = submitError == 'merchant_not_verified'
            ? 'تم حفظ التعديلات، لكن يجب إكمال توثيق حسابك التجاري من موقع وصّلها قبل إرسال المنتج للمراجعة'
            : 'تم حفظ التعديلات، لكن تعذر إرسال المنتج للمراجعة');
        return;
      }
      Navigator.of(context).pop(true);
      return;
    }

    final (ok, error, _) = await _sellerRepo.createProduct(
      categoryId: categoryId,
      title: _titleCtrl.text.trim(),
      condition: _condition,
      price: price,
      description: description,
      brand: brand,
      model: model,
      compareAtPrice: compareAtPrice,
      quantity: quantity,
      city: city,
      area: area,
      defects: defects,
      repairHistory: repairHistory,
      deliveryMethods: deliveryMethods,
      images: images,
      attributes: attributes,
      saveAsDraft: saveAsDraft,
    );
    if (!mounted) return;
    setState(() => _submitting = false);
    if (!ok) {
      const messages = {
        'seller_not_registered': 'سجّل كبائع أولاً',
        'seller_not_active': 'حسابك كبائع غير نشط حاليًا',
        'service_unavailable': 'خدمة سوق المستعمل غير متاحة حاليًا',
        'merchant_not_verified': 'يجب إكمال توثيق حسابك التجاري من موقع وصّلها قبل نشر إعلان — يمكنك حفظه كمسودة',
      };
      setState(() => _error = messages[error] ?? 'تعذر حفظ المنتج، حاول مرة أخرى');
      return;
    }
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.mutedSurface,
      body: SafeArea(
        child: Column(
          children: [
            BrandedHeader(title: _editing ? '✏️ تعديل المنتج' : '📦 منتج جديد'),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (_error != null) ...[
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(color: AppColors.error.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(10)),
                              child: Text(_error!, style: const TextStyle(color: AppColors.error, fontSize: 12)),
                            ),
                            const SizedBox(height: 12),
                          ],
                          _sectionTitle('الأساسيات'),
                          DropdownButtonFormField<String>(
                            initialValue: _categories.any((c) => c.id == _categoryId) ? _categoryId : null,
                            decoration: const InputDecoration(labelText: 'الفئة'),
                            items: _categories.map((c) => DropdownMenuItem(value: c.id, child: Text('${c.icon ?? '📦'} ${c.nameAr}'))).toList(),
                            onChanged: (v) => setState(() => _categoryId = v),
                          ),
                          const SizedBox(height: 10),
                          TextField(controller: _titleCtrl, decoration: const InputDecoration(labelText: 'العنوان', hintText: 'مثال: لابتوب HP كور آي 5')),
                          const SizedBox(height: 10),
                          TextField(controller: _descCtrl, maxLines: 4, decoration: const InputDecoration(labelText: 'الوصف', alignLabelWithHint: true)),
                          const SizedBox(height: 10),
                          Row(children: [
                            Expanded(child: TextField(controller: _brandCtrl, decoration: const InputDecoration(labelText: 'الماركة'))),
                            const SizedBox(width: 10),
                            Expanded(child: TextField(controller: _modelCtrl, decoration: const InputDecoration(labelText: 'الموديل'))),
                          ]),
                          const SizedBox(height: 10),
                          DropdownButtonFormField<String>(
                            initialValue: _condition,
                            decoration: const InputDecoration(labelText: 'الحالة'),
                            items: usedGoodsConditions.entries.map((e) => DropdownMenuItem(value: e.key, child: Text(e.value))).toList(),
                            onChanged: (v) => setState(() => _condition = v ?? _condition),
                          ),
                          const SizedBox(height: 20),
                          _sectionTitle('السعر والكمية'),
                          Row(children: [
                            Expanded(
                              child: TextField(
                                controller: _priceCtrl,
                                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                decoration: const InputDecoration(labelText: 'السعر (ج.م)'),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: TextField(
                                controller: _compareCtrl,
                                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                decoration: const InputDecoration(labelText: 'السعر قبل الخصم (اختياري)'),
                              ),
                            ),
                          ]),
                          const SizedBox(height: 10),
                          TextField(
                            controller: _qtyCtrl,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(labelText: 'الكمية المتاحة'),
                          ),
                          const SizedBox(height: 20),
                          _sectionTitle('الموقع وطريقة التوصيل'),
                          Row(children: [
                            Expanded(child: TextField(controller: _cityCtrl, decoration: const InputDecoration(labelText: 'المدينة'))),
                            const SizedBox(width: 10),
                            Expanded(child: TextField(controller: _areaCtrl, decoration: const InputDecoration(labelText: 'المنطقة')))
                          ]),
                          const SizedBox(height: 8),
                          Wrap(spacing: 8, runSpacing: 8, children: [
                            FilterChip(
                              label: const Text('🚚 توصيل وصّلها'),
                              selected: _dmWslha,
                              onSelected: (v) => setState(() => _dmWslha = v),
                            ),
                            FilterChip(
                              label: const Text('🤝 توصيل البائع مباشرة'),
                              selected: _dmSeller,
                              onSelected: (v) => setState(() => _dmSeller = v),
                            ),
                          ]),
                          const SizedBox(height: 20),
                          _sectionTitle('العيوب وتاريخ الإصلاح (اختياري)'),
                          TextField(controller: _defectsCtrl, maxLines: 2, decoration: const InputDecoration(labelText: 'عيوب/ملاحظات')),
                          const SizedBox(height: 10),
                          TextField(controller: _repairCtrl, maxLines: 2, decoration: const InputDecoration(labelText: 'تاريخ الإصلاح')),
                          const SizedBox(height: 20),
                          _sectionTitle('الصور'),
                          _imagesRow(),
                          const SizedBox(height: 20),
                          _sectionTitle('مواصفات إضافية (اختياري)'),
                          for (var i = 0; i < _attrKeyCtrls.length; i++) ...[
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Row(children: [
                                Expanded(child: TextField(controller: _attrKeyCtrls[i], decoration: const InputDecoration(labelText: 'الخاصية', hintText: 'مثال: السعة'))),
                                const SizedBox(width: 8),
                                Expanded(child: TextField(controller: _attrValueCtrls[i], decoration: const InputDecoration(labelText: 'القيمة', hintText: 'مثال: 256 جيجا'))),
                                IconButton(
                                  icon: const Icon(Icons.close, size: 18),
                                  onPressed: () => setState(() {
                                    _attrKeyCtrls.removeAt(i).dispose();
                                    _attrValueCtrls.removeAt(i).dispose();
                                  }),
                                ),
                              ]),
                            ),
                          ],
                          OutlinedButton(onPressed: () => _addAttrRow(), child: const Text('+ إضافة مواصفة')),
                          const SizedBox(height: 24),
                          Row(children: [
                            if (!_liveEdit)
                              Expanded(
                                child: OutlinedButton(
                                  onPressed: _submitting ? null : () => _submit(true),
                                  child: const Text('حفظ كمسودة'),
                                ),
                              ),
                            if (!_liveEdit) const SizedBox(width: 10),
                            Expanded(
                              child: FilledButton(
                                onPressed: _submitting ? null : () => _submit(false),
                                style: FilledButton.styleFrom(backgroundColor: AppColors.primary, padding: const EdgeInsets.symmetric(vertical: 14)),
                                child: _submitting
                                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                                    : Text(_editing ? (_liveEdit ? 'حفظ التعديلات' : 'حفظ التعديلات') : 'نشر للمراجعة'),
                              ),
                            ),
                          ]),
                        ],
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sectionTitle(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Text(text, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
      );

  Widget _imagesRow() {
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      children: [
        for (var i = 0; i < _images.length; i++)
          Stack(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: _images[i].existingUrl != null
                    ? Image.network(_images[i].existingUrl!, width: 84, height: 84, fit: BoxFit.cover)
                    : Image.memory(_images[i].bytes!, width: 84, height: 84, fit: BoxFit.cover),
              ),
              Positioned(
                top: 2,
                left: 2,
                child: GestureDetector(
                  onTap: () => setState(() => _images.removeAt(i)),
                  child: Container(
                    padding: const EdgeInsets.all(3),
                    decoration: const BoxDecoration(color: Colors.black54, shape: BoxShape.circle),
                    child: const Icon(Icons.close, color: Colors.white, size: 14),
                  ),
                ),
              ),
            ],
          ),
        InkWell(
          onTap: _pickImages,
          child: Container(
            width: 84,
            height: 84,
            decoration: BoxDecoration(border: Border.all(color: context.borderColor, style: BorderStyle.solid), borderRadius: BorderRadius.circular(10)),
            child: const Icon(Icons.add, color: AppColors.textFaint),
          ),
        ),
      ],
    );
  }
}
