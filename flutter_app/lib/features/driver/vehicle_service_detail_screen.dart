import 'package:flutter/material.dart';
import '../../core/theme.dart';
import '../../shared/widgets/branded_header.dart';
import 'vehicle_service_form_screen.dart';
import 'vehicle_service_repository.dart';
import 'vehicle_service_shared.dart';

/// Full read-only detail page for one logged entry — reached by tapping a
/// card on the main list or in the monthly report. Edit/delete live here
/// instead of being buried in the form screen, matching the mockup's
/// separate "عرض السجل بالتفصيل" step.
class VehicleServiceDetailScreen extends StatefulWidget {
  final VehicleServiceRepository repo;
  final String driverPhone;
  final VehicleServiceLog log;
  const VehicleServiceDetailScreen({super.key, required this.repo, required this.driverPhone, required this.log});

  @override
  State<VehicleServiceDetailScreen> createState() => _VehicleServiceDetailScreenState();
}

class _VehicleServiceDetailScreenState extends State<VehicleServiceDetailScreen> {
  late VehicleServiceLog _log;
  bool _deleting = false;
  late Future<List<Map<String, String>>> _attachmentsFuture;

  @override
  void initState() {
    super.initState();
    _log = widget.log;
    _attachmentsFuture = widget.repo.fetchAttachmentSignedUrls(_log.id);
  }

  Future<void> _edit() async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => VehicleServiceFormScreen(repo: widget.repo, driverPhone: widget.driverPhone, existingLog: _log)),
    );
    if (changed == true && mounted) {
      // The entry may have changed in ways this screen can't easily
      // re-derive in place (type switched, cost recomputed server-side)
      // — simplest correct thing is to pop back to the list with `true`
      // so it refreshes, rather than try to patch _log locally.
      Navigator.of(context).pop(true);
    }
  }

  Future<void> _delete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('حذف السجل؟'),
        content: const Text('مش هينفع ترجع فيه بعد الحذف.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('إلغاء')),
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('حذف', style: TextStyle(color: AppColors.error))),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() => _deleting = true);
    final ok = await widget.repo.deleteLog(widget.driverPhone, _log.id);
    if (!mounted) return;
    if (ok) {
      Navigator.of(context).pop(true);
    } else {
      setState(() => _deleting = false);
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('تعذّر الحذف، حاول مرة أخرى.')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final log = _log;
    final label = log.serviceType == 'other' && log.customLabel != null
        ? '➕ ${log.customLabel}'
        : (log.maintenanceItems?.length == 1
            ? (vehicleMaintenanceItemLabels[log.maintenanceItems!.first] ?? log.maintenanceItems!.first)
            : vehicleServiceTypeLabels[log.serviceType] ?? log.serviceType);
    final d = log.performedAt.toLocal();
    final dateStr = '${d.year}/${d.month.toString().padLeft(2, '0')}/${d.day.toString().padLeft(2, '0')}';
    final quantityConfig = vehicleServiceQuantityUnitConfigs[log.serviceType];

    // Split into a 4-tile "at a glance" grid for the most commonly
    // populated fields, and a secondary "تفاصيل إضافية" card for
    // everything else — same fields as before, just grouped visually
    // instead of one long flat list, matching the mockup's layout.
    final glanceTiles = <Widget>[
      _StatTile(icon: Icons.calendar_today, label: 'تاريخ الصيانة', value: dateStr),
      if (log.odometerKm != null) _StatTile(icon: Icons.speed, label: 'قراءة العداد', value: '${log.odometerKm!.toStringAsFixed(0)} كم'),
      if (log.cost != null) _StatTile(icon: Icons.payments, label: 'التكلفة الإجمالية', value: '${log.cost!.toStringAsFixed(0)} ج.م', emphasize: true),
      if (log.serviceCenter != null && log.serviceCenter!.isNotEmpty) _StatTile(icon: Icons.store, label: 'مركز الصيانة', value: log.serviceCenter!),
    ];
    final extraRows = <Widget>[
      if (log.fuelLiters != null) _DetailRow(label: 'نوع الزيت/الوقود', value: '${log.fuelLiters!.toStringAsFixed(1)} لتر'),
      if (log.pricePerLiter != null) _DetailRow(label: 'سعر اللتر', value: '${log.pricePerLiter!.toStringAsFixed(2)} ج.م'),
      if (log.quantity != null)
        _DetailRow(label: quantityConfig?.quantityLabel ?? 'الكمية', value: '${formatVehicleServiceQuantity(log.quantity)} ${quantityConfig?.quantitySuffix ?? ''}'),
      if (log.unitPrice != null)
        _DetailRow(label: quantityConfig?.unitPriceLabel ?? 'سعر الوحدة', value: '${log.unitPrice!.toStringAsFixed(2)} ج.م'),
      if (log.serviceType == 'other' && log.customCategory != null && log.customCategory!.isNotEmpty) _DetailRow(label: 'تصنيف الخدمة', value: log.customCategory!),
      if (log.serviceType == 'other' && log.customDescription != null && log.customDescription!.isNotEmpty) _DetailRow(label: 'وصف الخدمة', value: log.customDescription!),
      if (log.serviceType == 'other' && log.warrantyInfo != null && log.warrantyInfo!.isNotEmpty) _DetailRow(label: 'الضمان', value: log.warrantyInfo!),
      if (log.sparePartsBrand != null && log.sparePartsBrand!.isNotEmpty) _DetailRow(label: 'ماركة قطع الغيار', value: log.sparePartsBrand!),
      if (log.partsCost != null) _DetailRow(label: 'تكلفة القطع', value: '${log.partsCost!.toStringAsFixed(0)} ج.م'),
      if (log.laborCost != null) _DetailRow(label: 'أجرة العمل', value: '${log.laborCost!.toStringAsFixed(0)} ج.م'),
      if (log.nextMaintenanceDate != null)
        _DetailRow(
          label: 'الصيانة الجاية',
          value: '${log.nextMaintenanceDate!.year}/${log.nextMaintenanceDate!.month.toString().padLeft(2, '0')}/${log.nextMaintenanceDate!.day.toString().padLeft(2, '0')}',
        ),
      if (log.nextMaintenanceMileage != null) _DetailRow(label: 'أو عند عداد', value: '${log.nextMaintenanceMileage!.toStringAsFixed(0)} كم'),
      if (log.notes != null && log.notes!.isNotEmpty) _DetailRow(label: 'ملاحظات', value: log.notes!),
      if (log.reviewNotes != null && log.reviewNotes!.isNotEmpty) _DetailRow(label: 'ملاحظات المراجعة', value: log.reviewNotes!),
    ];

    return Scaffold(
      backgroundColor: context.mutedSurface,
      body: SafeArea(
        child: Column(children: [
          BrandedHeader(title: label),
          Expanded(
            child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Align(alignment: Alignment.centerRight, child: VehicleServiceApprovalBadge(status: log.approvalStatus)),
              const SizedBox(height: 10),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: glanceTiles.map((t) => SizedBox(width: (MediaQuery.of(context).size.width - 16 * 2 - 10) / 2, child: t)).toList(),
              ),
              if (extraRows.isNotEmpty) ...[
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(color: context.surfaceColor, borderRadius: BorderRadius.circular(14), border: Border.all(color: context.borderColor)),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text('تفاصيل إضافية', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w900, color: AppColors.textFaint)),
                      const SizedBox(height: 4),
                      ...extraRows,
                    ],
                  ),
                ),
              ],
              FutureBuilder<List<Map<String, String>>>(
                future: _attachmentsFuture,
                builder: (context, snap) {
                  final atts = snap.data ?? const [];
                  if (atts.isEmpty) return const SizedBox.shrink();
                  return Padding(
                    padding: const EdgeInsets.only(top: 14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text('المرفقات', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: AppColors.textFaint)),
                        const SizedBox(height: 8),
                        SizedBox(
                          height: 100,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            itemCount: atts.length,
                            separatorBuilder: (_, _) => const SizedBox(width: 8),
                            itemBuilder: (_, i) => ClipRRect(
                              borderRadius: BorderRadius.circular(10),
                              child: Image.network(atts[i]['url']!, height: 100, width: 100, fit: BoxFit.cover),
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
              const SizedBox(height: 20),
              if (log.canEditOrDelete) ...[
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: _deleting ? null : _edit,
                        style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 12)),
                        child: const Text('✏️ تعديل'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: OutlinedButton(
                        onPressed: _deleting ? null : _delete,
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppColors.error,
                          side: const BorderSide(color: AppColors.error),
                          padding: const EdgeInsets.symmetric(vertical: 12),
                        ),
                        child: _deleting
                            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.error))
                            : const Text('🗑️ حذف'),
                      ),
                    ),
                  ],
                ),
              ] else
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(color: AppColors.textFaint.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(10)),
                  child: const Text(
                    'السجل ده اتراجع من الإدارة بالفعل — معرفش تتعدّل أو تتحذف دلوقتي.',
                    style: TextStyle(fontSize: 12, color: AppColors.textFaint),
                    textAlign: TextAlign.center,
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

class _StatTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final bool emphasize;
  const _StatTile({required this.icon, required this.label, required this.value, this.emphasize = false});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: context.surfaceColor, borderRadius: BorderRadius.circular(12), border: Border.all(color: context.borderColor)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: emphasize ? AppColors.primary : AppColors.textFaint),
          const SizedBox(height: 6),
          Text(label, style: const TextStyle(fontSize: 11, color: AppColors.textFaint)),
          const SizedBox(height: 2),
          Text(
            value,
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w900, color: emphasize ? AppColors.primary : null),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  final String label;
  final String value;
  final bool emphasize;
  const _DetailRow({required this.label, required this.value, this.emphasize = false});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: const TextStyle(fontSize: 13, color: AppColors.textFaint)),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.end,
              style: TextStyle(fontSize: 14, fontWeight: emphasize ? FontWeight.w900 : FontWeight.w700, color: emphasize ? AppColors.primary : null),
            ),
          ),
        ],
      ),
    );
  }
}
