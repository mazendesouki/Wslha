import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import '../../core/theme.dart';
import '../../shared/widgets/branded_header.dart';
import 'vehicle_service_confirmation_screen.dart';
import 'vehicle_service_repository.dart';
import 'vehicle_service_shared.dart';

class _PickedAttachment {
  final Uint8List bytes;
  final String ext;
  final String kind; // 'invoice' | 'photo'
  const _PickedAttachment({required this.bytes, required this.ext, required this.kind});
}

/// Step 2 of the "سجّل عملية" flow — a dedicated full-page form per
/// service type (not a shared bottom sheet). Handles both creating a new
/// entry (initialType fixed by the type-selection screen) and editing an
/// existing one (existingLog provided, type switchable as before).
///
/// On a successful NEW entry, this screen is replaced by
/// VehicleServiceConfirmationScreen (step 3) rather than just popping —
/// an edit just pops back to wherever it was opened from, since editing
/// isn't the "new entry" flow the confirmation screen celebrates.
class VehicleServiceFormScreen extends StatefulWidget {
  final VehicleServiceRepository repo;
  final String driverPhone;
  final String? initialType;
  final String? initialMaintenanceItem;
  final VehicleServiceLog? existingLog;
  const VehicleServiceFormScreen({super.key, required this.repo, required this.driverPhone, this.initialType, this.initialMaintenanceItem, this.existingLog});

  @override
  State<VehicleServiceFormScreen> createState() => _VehicleServiceFormScreenState();
}

class _VehicleServiceFormScreenState extends State<VehicleServiceFormScreen> {
  late String _type;
  late final TextEditingController _customLabelCtrl;
  late final TextEditingController _costCtrl;
  late final TextEditingController _odometerCtrl;
  late final TextEditingController _fuelLitersCtrl;
  late final TextEditingController _pricePerLiterCtrl;
  late final TextEditingController _quantityCtrl;
  late final TextEditingController _unitPriceCtrl;
  late final TextEditingController _laborCostCtrl;
  late final TextEditingController _filterCostCtrl;
  late final TextEditingController _serviceCenterCtrl;
  late final TextEditingController _notesCtrl;
  late DateTime _date;
  bool _submitting = false;
  bool _changedFilterToo = false;
  String? _error;
  late Future<List<MaintenanceCatalogItem>> _catalogFuture;
  String? _selectedMaintenanceItem;

  // db/security-224 — parts/labor split (maintenance/other flat-cost
  // branches only; oil/fuel/tire already have their own cost model, wired
  // directly into parts_cost/labor_cost at submit time instead), spare
  // parts brand, next maintenance reminder, and photo/invoice attachments.
  late final TextEditingController _mPartsCostCtrl;
  late final TextEditingController _mLaborCostCtrl;
  late final TextEditingController _sparePartsBrandCtrl;
  late final TextEditingController _nextMaintenanceMileageCtrl;
  DateTime? _nextMaintenanceDate;
  final _attachmentPicker = ImagePicker();
  final List<_PickedAttachment> _attachments = [];

  // db/security-226 — custom ('other') service fields only.
  late final TextEditingController _customCategoryCtrl;
  late final TextEditingController _customDescriptionCtrl;
  late final TextEditingController _warrantyInfoCtrl;

  bool get _editing => widget.existingLog != null;

  @override
  void initState() {
    super.initState();
    final log = widget.existingLog;
    _type = log?.serviceType ?? widget.initialType ?? 'maintenance';
    _customLabelCtrl = TextEditingController(text: log?.customLabel ?? '');
    _costCtrl = TextEditingController(text: log?.cost?.toStringAsFixed(2) ?? '');
    _odometerCtrl = TextEditingController(text: log?.odometerKm?.toStringAsFixed(0) ?? '');
    _fuelLitersCtrl = TextEditingController(text: log?.fuelLiters?.toStringAsFixed(1) ?? '');
    _pricePerLiterCtrl = TextEditingController(text: log?.pricePerLiter?.toStringAsFixed(2) ?? '');
    _quantityCtrl = TextEditingController(text: formatVehicleServiceQuantity(log?.quantity));
    _unitPriceCtrl = TextEditingController(text: log?.unitPrice?.toStringAsFixed(2) ?? '');
    _laborCostCtrl = TextEditingController();
    _filterCostCtrl = TextEditingController();
    _serviceCenterCtrl = TextEditingController(text: log?.serviceCenter ?? '');
    _notesCtrl = TextEditingController(text: log?.notes ?? '');
    _date = log?.performedAt ?? DateTime.now();
    _selectedMaintenanceItem = (log?.maintenanceItems?.isNotEmpty ?? false) ? log!.maintenanceItems!.first : widget.initialMaintenanceItem;
    _catalogFuture = widget.repo.listMaintenanceCatalog();
    _mPartsCostCtrl = TextEditingController(text: log?.partsCost?.toStringAsFixed(2) ?? '');
    _mLaborCostCtrl = TextEditingController(text: log?.laborCost?.toStringAsFixed(2) ?? '');
    _sparePartsBrandCtrl = TextEditingController(text: log?.sparePartsBrand ?? '');
    _nextMaintenanceMileageCtrl = TextEditingController(text: log?.nextMaintenanceMileage?.toStringAsFixed(0) ?? '');
    _nextMaintenanceDate = log?.nextMaintenanceDate;
    _customCategoryCtrl = TextEditingController(text: log?.customCategory ?? '');
    _customDescriptionCtrl = TextEditingController(text: log?.customDescription ?? '');
    _warrantyInfoCtrl = TextEditingController(text: log?.warrantyInfo ?? '');
    for (final c in [_fuelLitersCtrl, _pricePerLiterCtrl, _quantityCtrl, _unitPriceCtrl, _laborCostCtrl, _filterCostCtrl, _mPartsCostCtrl, _mLaborCostCtrl]) {
      c.addListener(() => setState(() {}));
    }
  }

  @override
  void dispose() {
    _customLabelCtrl.dispose();
    _costCtrl.dispose();
    _odometerCtrl.dispose();
    _fuelLitersCtrl.dispose();
    _pricePerLiterCtrl.dispose();
    _quantityCtrl.dispose();
    _unitPriceCtrl.dispose();
    _laborCostCtrl.dispose();
    _filterCostCtrl.dispose();
    _serviceCenterCtrl.dispose();
    _notesCtrl.dispose();
    _mPartsCostCtrl.dispose();
    _mLaborCostCtrl.dispose();
    _sparePartsBrandCtrl.dispose();
    _nextMaintenanceMileageCtrl.dispose();
    _customCategoryCtrl.dispose();
    _customDescriptionCtrl.dispose();
    _warrantyInfoCtrl.dispose();
    super.dispose();
  }

  double? get _computedFuelTotal {
    final price = double.tryParse(_pricePerLiterCtrl.text.trim());
    final liters = double.tryParse(_fuelLitersCtrl.text.trim());
    if (price == null || liters == null) return null;
    return price * liters;
  }

  double? get _computedQuantityTotal {
    final price = double.tryParse(_unitPriceCtrl.text.trim());
    final qty = double.tryParse(_quantityCtrl.text.trim());
    if (price == null || qty == null) return null;
    return price * qty;
  }

  /// For 'oil' specifically: base oil cost + labor cost (filter cost is
  /// excluded — it's saved as its own separate maintenance entry so it
  /// correctly feeds the oil_filter due-tracking, same one-entry-per-item
  /// rule the rest of the screen already follows).
  double? get _computedOilPrimaryTotal {
    final base = _computedQuantityTotal;
    final labor = double.tryParse(_laborCostCtrl.text.trim()) ?? 0;
    if (base == null) return null;
    return base + labor;
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime.now().subtract(const Duration(days: 365 * 3)),
      lastDate: DateTime.now(),
    );
    if (picked != null) setState(() => _date = picked);
  }

  Future<void> _pickNextMaintenanceDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _nextMaintenanceDate ?? DateTime.now().add(const Duration(days: 90)),
      firstDate: DateTime.now(),
      lastDate: DateTime.now().add(const Duration(days: 365 * 3)),
    );
    if (picked != null) setState(() => _nextMaintenanceDate = picked);
  }

  Future<void> _pickAttachment(ImageSource source, String kind) async {
    final shot = await _attachmentPicker.pickImage(source: source, imageQuality: 85);
    if (shot == null || !mounted) return;
    final bytes = await shot.readAsBytes();
    setState(() {
      _attachments.add(_PickedAttachment(
        bytes: bytes,
        ext: shot.name.contains('.') ? shot.name.split('.').last.toLowerCase() : 'jpg',
        kind: kind,
      ));
    });
  }

  Future<void> _submit() async {
    if (_type == 'other' && _customLabelCtrl.text.trim().isEmpty) {
      setState(() => _error = 'اكتب اسم الخدمة');
      return;
    }
    if (_type == 'maintenance' && _selectedMaintenanceItem == null) {
      setState(() => _error = 'اختار العنصر اللي تمت صيانته');
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });

    final isFuel = _type == 'fuel';
    final isOil = _type == 'oil';
    final quantityConfig = vehicleServiceQuantityUnitConfigs[_type];
    final usesFlatCost = !isFuel && quantityConfig == null;
    final odometer = double.tryParse(_odometerCtrl.text.trim());
    final serviceCenter = _serviceCenterCtrl.text.trim().isEmpty ? null : _serviceCenterCtrl.text.trim();
    final notes = _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim();
    final sparePartsBrand = _sparePartsBrandCtrl.text.trim().isEmpty ? null : _sparePartsBrandCtrl.text.trim();
    final nextMaintenanceMileage = double.tryParse(_nextMaintenanceMileageCtrl.text.trim());
    // Oil already has its own labor-cost field (أجرة العمل) feeding the
    // existing _computedOilPrimaryTotal; the flat-cost branches
    // (maintenance/other) get dedicated parts/labor fields instead.
    final partsCost = isOil ? _computedQuantityTotal : (usesFlatCost ? double.tryParse(_mPartsCostCtrl.text.trim()) : null);
    final laborCost = isOil ? double.tryParse(_laborCostCtrl.text.trim()) : (usesFlatCost ? double.tryParse(_mLaborCostCtrl.text.trim()) : null);
    final customCategory = _type == 'other' && _customCategoryCtrl.text.trim().isNotEmpty ? _customCategoryCtrl.text.trim() : null;
    final customDescription = _type == 'other' && _customDescriptionCtrl.text.trim().isNotEmpty ? _customDescriptionCtrl.text.trim() : null;
    final warrantyInfo = _type == 'other' && _warrantyInfoCtrl.text.trim().isNotEmpty ? _warrantyInfoCtrl.text.trim() : null;

    final String? error;
    String? newLogId;
    if (_editing) {
      error = await widget.repo.updateLog(
        driverPhone: widget.driverPhone,
        logId: widget.existingLog!.id,
        serviceType: _type,
        customLabel: _type == 'other' ? _customLabelCtrl.text.trim() : null,
        cost: usesFlatCost
            ? double.tryParse(_costCtrl.text.trim())
            : (isOil ? _computedOilPrimaryTotal ?? double.tryParse(_costCtrl.text.trim()) : null),
        odometerKm: odometer,
        fuelLiters: isFuel ? double.tryParse(_fuelLitersCtrl.text.trim()) : null,
        pricePerLiter: isFuel ? double.tryParse(_pricePerLiterCtrl.text.trim()) : null,
        quantity: quantityConfig != null ? double.tryParse(_quantityCtrl.text.trim()) : null,
        unitPrice: quantityConfig != null ? double.tryParse(_unitPriceCtrl.text.trim()) : null,
        maintenanceItems: _type == 'maintenance' && _selectedMaintenanceItem != null ? [_selectedMaintenanceItem!] : null,
        serviceCenter: serviceCenter,
        notes: notes,
        performedAt: _date,
        partsCost: partsCost,
        laborCost: laborCost,
        sparePartsBrand: sparePartsBrand,
        nextMaintenanceDate: _nextMaintenanceDate,
        nextMaintenanceMileage: nextMaintenanceMileage,
        customCategory: customCategory,
        customDescription: customDescription,
        warrantyInfo: warrantyInfo,
      );
      newLogId = widget.existingLog!.id;
    } else {
      final (logError, logId) = await widget.repo.logService(
        driverPhone: widget.driverPhone,
        serviceType: _type,
        customLabel: _type == 'other' ? _customLabelCtrl.text.trim() : null,
        cost: usesFlatCost
            ? double.tryParse(_costCtrl.text.trim())
            : (isOil ? _computedOilPrimaryTotal ?? double.tryParse(_costCtrl.text.trim()) : null),
        odometerKm: odometer,
        fuelLiters: isFuel ? double.tryParse(_fuelLitersCtrl.text.trim()) : null,
        pricePerLiter: isFuel ? double.tryParse(_pricePerLiterCtrl.text.trim()) : null,
        quantity: quantityConfig != null ? double.tryParse(_quantityCtrl.text.trim()) : null,
        unitPrice: quantityConfig != null ? double.tryParse(_unitPriceCtrl.text.trim()) : null,
        maintenanceItems: _type == 'maintenance' && _selectedMaintenanceItem != null ? [_selectedMaintenanceItem!] : null,
        serviceCenter: serviceCenter,
        notes: notes,
        performedAt: _date,
        partsCost: partsCost,
        laborCost: laborCost,
        sparePartsBrand: sparePartsBrand,
        nextMaintenanceDate: _nextMaintenanceDate,
        nextMaintenanceMileage: nextMaintenanceMileage,
        customCategory: customCategory,
        customDescription: customDescription,
        warrantyInfo: warrantyInfo,
      );
      error = logError;
      newLogId = logId;

      // Bundled "also changed the oil filter" — rather than cramming a
      // second item into the oil row (the DB/due-tracking model is one
      // maintenance item per entry, deliberately, per the earlier driver
      // feedback this screen already follows), silently log a SECOND,
      // genuine maintenance entry for oil_filter so it correctly feeds
      // get_maintenance_due_status — same date/odometer/service center,
      // its own cost.
      if (error == null && isOil && _changedFilterToo) {
        final filterCost = double.tryParse(_filterCostCtrl.text.trim());
        await widget.repo.logService(
          driverPhone: widget.driverPhone,
          serviceType: 'maintenance',
          odometerKm: odometer,
          maintenanceItems: const ['oil_filter'],
          cost: filterCost,
          serviceCenter: serviceCenter,
          notes: 'اتسجّل تلقائيًا مع تغيير الزيت',
          performedAt: _date,
        );
      }

      // Attachments can only be linked to a real row — upload them now
      // that logService() returned the new entry's id. Best-effort: a
      // failed attachment upload never blocks or rolls back the entry
      // itself, since the maintenance record is already saved correctly.
      if (error == null && newLogId != null && _attachments.isNotEmpty) {
        for (final att in _attachments) {
          await widget.repo.uploadAttachment(
            driverPhone: widget.driverPhone,
            serviceLogId: newLogId,
            bytes: att.bytes,
            ext: att.ext,
            kind: att.kind,
          );
        }
      }
    }

    if (!mounted) return;
    if (error != null) {
      setState(() {
        _submitting = false;
        _error = error;
      });
      return;
    }

    if (_editing) {
      Navigator.of(context).pop(true);
      return;
    }

    final totalCost = usesFlatCost
        ? double.tryParse(_costCtrl.text.trim())
        : (isFuel ? _computedFuelTotal : (isOil ? _computedOilPrimaryTotal : _computedQuantityTotal));
    final filterCost = isOil && _changedFilterToo ? double.tryParse(_filterCostCtrl.text.trim()) : null;

    Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (_) => VehicleServiceConfirmationScreen(
          repo: widget.repo,
          driverPhone: widget.driverPhone,
          serviceType: _type,
          maintenanceItemKey: _type == 'maintenance' ? _selectedMaintenanceItem : null,
          customLabel: _type == 'other' ? _customLabelCtrl.text.trim() : null,
          cost: (totalCost ?? 0) + (filterCost ?? 0),
          serviceCenter: serviceCenter,
          performedAt: _date,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final d = _date;
    final dateStr = '${d.year}/${d.month.toString().padLeft(2, '0')}/${d.day.toString().padLeft(2, '0')}';
    final isFuel = _type == 'fuel';
    final isOil = _type == 'oil';
    final quantityConfig = vehicleServiceQuantityUnitConfigs[_type];
    final computedTotal = isFuel
        ? _computedFuelTotal
        : (isOil ? _computedOilPrimaryTotal : (quantityConfig != null ? _computedQuantityTotal : null));

    return Scaffold(
      backgroundColor: context.mutedSurface,
      body: SafeArea(
        child: Column(children: [
          BrandedHeader(title: _editing ? '✏️ تعديل العملية' : vehicleServiceTypeLabels[_type] ?? 'نموذج الخدمة'),
          Expanded(
            child: SingleChildScrollView(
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
              if (_editing) ...[
                // Editing can still switch the type (matches the old
                // sheet's behavior) — a new entry's type is fixed by
                // whichever card was tapped on the selection screen.
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final e in vehicleServiceTypeLabels.entries)
                      ChoiceChip(
                        label: Text(e.value, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: _type == e.key ? Colors.white : null)),
                        selected: _type == e.key,
                        selectedColor: AppColors.primary,
                        onSelected: (_) => setState(() => _type = e.key),
                      ),
                  ],
                ),
                const SizedBox(height: 14),
              ],
              if (_type == 'other') ...[
                TextField(controller: _customLabelCtrl, decoration: const InputDecoration(labelText: 'اسم الخدمة')),
                const SizedBox(height: 10),
                TextField(controller: _customCategoryCtrl, decoration: const InputDecoration(labelText: 'تصنيف الخدمة (اختياري)', hintText: 'مثال: محرك، كهرباء، هيكل، إطارات')),
                const SizedBox(height: 10),
                TextField(
                  controller: _customDescriptionCtrl,
                  maxLines: 3,
                  decoration: const InputDecoration(labelText: 'وصف الخدمة (اختياري)', alignLabelWithHint: true),
                ),
                const SizedBox(height: 10),
                TextField(controller: _warrantyInfoCtrl, decoration: const InputDecoration(labelText: 'الضمان (اختياري)', hintText: 'مثال: 6 أشهر')),
                const SizedBox(height: 10),
              ],
              if (isFuel) ...[
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _pricePerLiterCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(labelText: 'سعر اللتر (ج.م)'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: _fuelLitersCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(labelText: 'عدد اللترات'),
                      ),
                    ),
                  ],
                ),
                if (computedTotal != null) ...[
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(color: AppColors.primaryLight, borderRadius: BorderRadius.circular(8)),
                    child: Text('💰 الإجمالي: ${computedTotal.toStringAsFixed(2)} ج.م', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                  ),
                ],
                const SizedBox(height: 10),
                TextField(
                  controller: _odometerCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'عداد الكيلومترات'),
                ),
                VehicleServiceGuidanceCard(guidance: vehicleServiceTypeGuidance['fuel']!),
              ] else if (isOil) ...[
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _unitPriceCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: InputDecoration(labelText: quantityConfig!.unitPriceLabel),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: _quantityCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: InputDecoration(labelText: quantityConfig.quantityLabel),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _laborCostCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'أجرة العمل (ج.م، اختياري)'),
                ),
                if (!_editing) ...[
                  const SizedBox(height: 10),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    value: _changedFilterToo,
                    onChanged: (v) => setState(() => _changedFilterToo = v),
                    title: const Text('تم تغيير فلتر الزيت أيضًا', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                    activeTrackColor: AppColors.primary,
                  ),
                  if (_changedFilterToo) ...[
                    TextField(
                      controller: _filterCostCtrl,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(labelText: 'تكلفة الفلتر (ج.م)'),
                    ),
                    const SizedBox(height: 10),
                  ],
                ],
                if (computedTotal != null) ...[
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(color: AppColors.primaryLight, borderRadius: BorderRadius.circular(8)),
                    child: Text(
                      '💰 الإجمالي: ${(computedTotal + (_changedFilterToo ? (double.tryParse(_filterCostCtrl.text.trim()) ?? 0) : 0)).toStringAsFixed(2)} ج.م',
                      style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                TextField(
                  controller: _odometerCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'عداد الكيلومترات'),
                ),
                VehicleServiceGuidanceCard(guidance: vehicleServiceTypeGuidance['oil']!),
              ] else if (quantityConfig != null) ...[
                // Same calculation pattern as fuel (price_per_liter ×
                // fuel_liters) but with a generic quantity/unit_price pair
                // — tire: count. See db/security-140.
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _unitPriceCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: InputDecoration(labelText: quantityConfig.unitPriceLabel),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: _quantityCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: InputDecoration(labelText: quantityConfig.quantityLabel),
                      ),
                    ),
                  ],
                ),
                if (computedTotal != null) ...[
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(color: AppColors.primaryLight, borderRadius: BorderRadius.circular(8)),
                    child: Text('💰 الإجمالي: ${computedTotal.toStringAsFixed(2)} ج.م', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                  ),
                ],
                const SizedBox(height: 10),
                TextField(
                  controller: _odometerCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'عداد الكيلومترات'),
                ),
                VehicleServiceGuidanceCard(guidance: vehicleServiceTypeGuidance[_type]!),
              ] else if (_type == 'maintenance') ...[
                // Pick EXACTLY ONE catalog item per log entry — a visit
                // covering several items gets logged as several entries,
                // each with its own real cost.
                const Text('العنصر اللي تمت صيانته', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                const SizedBox(height: 8),
                FutureBuilder<List<MaintenanceCatalogItem>>(
                  future: _catalogFuture,
                  builder: (context, snap) {
                    final items = snap.data ?? const [];
                    if (items.isEmpty) return const SizedBox.shrink();
                    MaintenanceCatalogItem? selectedCatalogItem;
                    for (final item in items) {
                      if (item.itemKey == _selectedMaintenanceItem) selectedCatalogItem = item;
                    }
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final item in items)
                              ChoiceChip(
                                label: Text(item.labelAr, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: _selectedMaintenanceItem == item.itemKey ? Colors.white : null)),
                                selected: _selectedMaintenanceItem == item.itemKey,
                                selectedColor: AppColors.primary,
                                onSelected: (_) => setState(() => _selectedMaintenanceItem = item.itemKey),
                              ),
                          ],
                        ),
                        if (selectedCatalogItem != null && vehicleMaintenanceItemGuidance[selectedCatalogItem.itemKey] != null)
                          VehicleServiceGuidanceCard(
                            guidance: vehicleMaintenanceItemGuidance[selectedCatalogItem.itemKey]!,
                            importance: selectedCatalogItem.importance,
                            intervalText: selectedCatalogItem.intervalKm != null
                                ? 'كل ${selectedCatalogItem.intervalKm!.toStringAsFixed(0)} كم'
                                : null,
                          ),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 10),
                _PartsLaborFields(partsCostCtrl: _mPartsCostCtrl, laborCostCtrl: _mLaborCostCtrl),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _costCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(labelText: 'التكلفة الإجمالية (ج.م) — سيبها فاضية ليتحسب من القطع والعمالة'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: _odometerCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(labelText: 'عداد الكيلومترات'),
                      ),
                    ),
                  ],
                ),
              ] else ...[
                _PartsLaborFields(partsCostCtrl: _mPartsCostCtrl, laborCostCtrl: _mLaborCostCtrl),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _costCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(labelText: 'التكلفة الإجمالية (ج.م) — سيبها فاضية ليتحسب من القطع والعمالة'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: _odometerCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(labelText: 'عداد الكيلومترات'),
                      ),
                    ),
                  ],
                ),
                if (vehicleServiceTypeGuidance[_type] != null) VehicleServiceGuidanceCard(guidance: vehicleServiceTypeGuidance[_type]!),
              ],
              const SizedBox(height: 10),
              TextField(controller: _serviceCenterCtrl, decoration: const InputDecoration(labelText: 'مركز/ورشة الصيانة (اختياري)')),
              const SizedBox(height: 10),
              TextField(controller: _notesCtrl, maxLines: 2, decoration: const InputDecoration(labelText: 'ملاحظات (اختياري)')),
              const SizedBox(height: 10),
              TextField(controller: _sparePartsBrandCtrl, decoration: const InputDecoration(labelText: 'ماركة قطع الغيار (اختياري)')),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: InkWell(
                      onTap: _pickNextMaintenanceDate,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                        decoration: BoxDecoration(border: Border.all(color: context.borderColor), borderRadius: BorderRadius.circular(8)),
                        child: Row(
                          children: [
                            const Icon(Icons.event_repeat, size: 16, color: AppColors.textFaint),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _nextMaintenanceDate != null
                                    ? 'الصيانة الجاية: ${_nextMaintenanceDate!.year}/${_nextMaintenanceDate!.month.toString().padLeft(2, '0')}/${_nextMaintenanceDate!.day.toString().padLeft(2, '0')}'
                                    : 'موعد الصيانة الجاية (اختياري)',
                                style: const TextStyle(fontSize: 12.5),
                              ),
                            ),
                            if (_nextMaintenanceDate != null)
                              GestureDetector(
                                onTap: () => setState(() => _nextMaintenanceDate = null),
                                child: const Icon(Icons.close, size: 16, color: AppColors.textFaint),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _nextMaintenanceMileageCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'أو عند عداد كيلومترات (اختياري)'),
              ),
              const SizedBox(height: 14),
              Text('مرفقات (فاتورة/صور، اختياري)', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: AppColors.textFaint)),
              const SizedBox(height: 8),
              if (_attachments.isNotEmpty)
                SizedBox(
                  height: 90,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: _attachments.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 8),
                    itemBuilder: (_, i) => Stack(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(10),
                          child: Image.memory(_attachments[i].bytes, height: 90, width: 90, fit: BoxFit.cover),
                        ),
                        Positioned(
                          top: 4,
                          left: 4,
                          child: GestureDetector(
                            onTap: () => setState(() => _attachments.removeAt(i)),
                            child: Container(
                              padding: const EdgeInsets.all(3),
                              decoration: const BoxDecoration(color: Colors.black54, shape: BoxShape.circle),
                              child: const Icon(Icons.close, color: Colors.white, size: 14),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              if (_attachments.isNotEmpty) const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => _pickAttachment(ImageSource.camera, 'invoice'),
                      icon: const Icon(Icons.camera_alt_outlined, size: 18),
                      label: const Text('كاميرا'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => _pickAttachment(ImageSource.gallery, 'invoice'),
                      icon: const Icon(Icons.image_outlined, size: 18),
                      label: const Text('المعرض'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              InkWell(
                onTap: _pickDate,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                  decoration: BoxDecoration(border: Border.all(color: context.borderColor), borderRadius: BorderRadius.circular(8)),
                  child: Row(
                    children: [
                      const Icon(Icons.calendar_today, size: 16, color: AppColors.textFaint),
                      const SizedBox(width: 8),
                      Text('تاريخ العملية: $dateStr', style: const TextStyle(fontSize: 13)),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: _submitting ? null : _submit,
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  child: _submitting
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                      : Text(_editing ? 'حفظ التعديل' : 'حفظ'),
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

/// Optional parts-cost/labor-cost split — leaving the main cost field
/// blank makes the server auto-sum these two (db/security-224).
class _PartsLaborFields extends StatelessWidget {
  final TextEditingController partsCostCtrl;
  final TextEditingController laborCostCtrl;
  const _PartsLaborFields({required this.partsCostCtrl, required this.laborCostCtrl});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: TextField(
            controller: partsCostCtrl,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'تكلفة القطع (اختياري)'),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: TextField(
            controller: laborCostCtrl,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'أجرة العمل (اختياري)'),
          ),
        ),
      ],
    );
  }
}
