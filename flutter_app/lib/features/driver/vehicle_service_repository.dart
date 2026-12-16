import 'dart:typed_data';
import 'package:http/http.dart' as http;
import '../../core/api_session.dart';
import '../../core/data_cache.dart';
import '../../core/image_upload_helper.dart';
import '../../core/supabase_client.dart';

/// One log entry covering any kind of vehicle service — maintenance, fuel,
/// tire, oil, inspection, or a driver-defined "other" kind (customLabel).
/// Mirrors db/security-134/137's vehicle_service_logs row shape.
class VehicleServiceLog {
  final String id;
  final String serviceType;
  final String? customLabel;
  final double? cost;
  final double? odometerKm;
  final double? fuelLiters;
  final double? pricePerLiter;
  final double? quantity;
  final double? unitPrice;
  final List<String>? maintenanceItems;
  final String? serviceCenter;
  final String? notes;
  final DateTime performedAt;
  // db/security-224 — approval workflow + parts/labor split + attachments.
  final String approvalStatus; // 'pending' | 'approved' | 'rejected' | 'more_info_requested'
  final String? reviewNotes;
  final double? partsCost;
  final double? laborCost;
  final String? sparePartsBrand;
  final DateTime? nextMaintenanceDate;
  final double? nextMaintenanceMileage;
  // db/security-226 — custom ('other') service fields.
  final String? customCategory;
  final String? customDescription;
  final String? warrantyInfo;

  VehicleServiceLog({
    required this.id,
    required this.serviceType,
    this.customLabel,
    this.cost,
    this.odometerKm,
    this.fuelLiters,
    this.pricePerLiter,
    this.quantity,
    this.unitPrice,
    this.maintenanceItems,
    this.serviceCenter,
    this.notes,
    required this.performedAt,
    this.approvalStatus = 'approved',
    this.reviewNotes,
    this.partsCost,
    this.laborCost,
    this.sparePartsBrand,
    this.nextMaintenanceDate,
    this.nextMaintenanceMileage,
    this.customCategory,
    this.customDescription,
    this.warrantyInfo,
  });

  bool get canEditOrDelete => approvalStatus == 'pending';

  factory VehicleServiceLog.fromRow(Map<String, dynamic> r) => VehicleServiceLog(
        id: r['id'].toString(),
        serviceType: r['service_type'] as String,
        customLabel: r['custom_label'] as String?,
        cost: (r['cost'] as num?)?.toDouble(),
        odometerKm: (r['odometer_km'] as num?)?.toDouble(),
        fuelLiters: (r['fuel_liters'] as num?)?.toDouble(),
        pricePerLiter: (r['price_per_liter'] as num?)?.toDouble(),
        quantity: (r['quantity'] as num?)?.toDouble(),
        unitPrice: (r['unit_price'] as num?)?.toDouble(),
        maintenanceItems: (r['maintenance_items'] as List?)?.map((e) => e.toString()).toList(),
        serviceCenter: r['service_center'] as String?,
        notes: r['notes'] as String?,
        performedAt: DateTime.parse(r['performed_at'] as String),
        approvalStatus: r['approval_status'] as String? ?? 'approved',
        reviewNotes: r['review_notes'] as String?,
        partsCost: (r['parts_cost'] as num?)?.toDouble(),
        laborCost: (r['labor_cost'] as num?)?.toDouble(),
        sparePartsBrand: r['spare_parts_brand'] as String?,
        nextMaintenanceDate: r['next_maintenance_date'] != null ? DateTime.tryParse(r['next_maintenance_date'] as String) : null,
        nextMaintenanceMileage: (r['next_maintenance_mileage'] as num?)?.toDouble(),
        customCategory: r['custom_category'] as String?,
        customDescription: r['custom_description'] as String?,
        warrantyInfo: r['warranty_info'] as String?,
      );
}

/// One attachment (invoice or photo) on a service log — db/security-224's
/// vehicle_service_attachments.
class VehicleServiceAttachment {
  final String id;
  final String kind; // 'invoice' | 'photo'
  final String storagePath;

  VehicleServiceAttachment({required this.id, required this.kind, required this.storagePath});

  factory VehicleServiceAttachment.fromRow(Map<String, dynamic> r) => VehicleServiceAttachment(
        id: r['id'].toString(),
        kind: r['kind'] as String? ?? 'photo',
        storagePath: r['storage_path'] as String,
      );
}

/// One row of db/security-151's get_my_vehicle_service_monthly_totals —
/// per-service-type cost/count subtotal for a single month.
class VehicleServiceMonthlyTotal {
  final String serviceType;
  final int entriesCount;
  final double totalCost;

  VehicleServiceMonthlyTotal({required this.serviceType, required this.entriesCount, required this.totalCost});

  factory VehicleServiceMonthlyTotal.fromRow(Map<String, dynamic> r) => VehicleServiceMonthlyTotal(
        serviceType: r['service_type'] as String,
        entriesCount: (r['entries_count'] as num).toInt(),
        totalCost: (r['total_cost'] as num?)?.toDouble() ?? 0,
      );
}

/// One month's totals within a year — db/security-225's
/// get_my_vehicle_service_yearly_breakdown (rejected entries already
/// excluded server-side, same as getMonthlyTotals).
class VehicleServiceYearlyMonthTotal {
  final int month; // 1-12
  final int entriesCount;
  final double totalCost;

  VehicleServiceYearlyMonthTotal({required this.month, required this.entriesCount, required this.totalCost});

  factory VehicleServiceYearlyMonthTotal.fromRow(Map<String, dynamic> r) => VehicleServiceYearlyMonthTotal(
        month: (r['month'] as num).toInt(),
        entriesCount: (r['entries_count'] as num).toInt(),
        totalCost: (r['total_cost'] as num?)?.toDouble() ?? 0,
      );
}

/// One row of db/security-151's get_my_vehicle_service_summary — a
/// lifetime rollup per distinct "service" (a specific maintenance catalog
/// item, a service type like fuel/oil/tire/inspection, or a custom "other"
/// label): how many times it was done, total spent, and when it was last
/// done. itemKey/serviceType/customLabel come back raw (no ready-made
/// label) so the UI can reuse the same label maps it already has.
class VehicleServiceSummaryRow {
  final String serviceType;
  final String? maintenanceItemKey;
  final String? customLabel;
  final int entriesCount;
  final double totalCost;
  final DateTime lastPerformedAt;

  VehicleServiceSummaryRow({
    required this.serviceType,
    this.maintenanceItemKey,
    this.customLabel,
    required this.entriesCount,
    required this.totalCost,
    required this.lastPerformedAt,
  });

  factory VehicleServiceSummaryRow.fromRow(Map<String, dynamic> r) => VehicleServiceSummaryRow(
        serviceType: r['service_type'] as String,
        maintenanceItemKey: r['maintenance_item_key'] as String?,
        customLabel: r['custom_label'] as String?,
        entriesCount: (r['entries_count'] as num).toInt(),
        totalCost: (r['total_cost'] as num?)?.toDouble() ?? 0,
        lastPerformedAt: DateTime.parse(r['last_performed_at'] as String),
      );
}

/// One standard periodic-maintenance item — db/security-142's
/// maintenance_catalog_items, admin-editable from the dashboard.
class MaintenanceCatalogItem {
  final String itemKey;
  final String labelAr;
  final String importance; // 'critical' | 'important'
  final double? intervalKm;

  MaintenanceCatalogItem({required this.itemKey, required this.labelAr, required this.importance, this.intervalKm});

  factory MaintenanceCatalogItem.fromRow(Map<String, dynamic> r) => MaintenanceCatalogItem(
        itemKey: r['item_key'] as String,
        labelAr: r['label_ar'] as String,
        importance: r['importance'] as String,
        intervalKm: (r['interval_km'] as num?)?.toDouble(),
      );
}

/// Due/overdue status for one catalog item, computed server-side from the
/// driver's own maintenance history + latest logged odometer reading.
class MaintenanceDueStatus {
  final String itemKey;
  final String labelAr;
  final String importance;
  final double? intervalKm;
  final double? kmSince;
  final String status; // 'overdue' | 'due_soon' | 'ok' | 'never_done'
  // db/security-210 — null unless status == 'ok' and the driver has
  // enough reliable odometer history (driver_daily_km_rate reason ==
  // 'ok') to estimate a daily driving rate; a driver with too little or
  // too unreliable history (e.g. non-monotonic/backlog entries) simply
  // gets no prediction rather than a fabricated one.
  final double? predictedDaysUntilDue;

  MaintenanceDueStatus({
    required this.itemKey,
    required this.labelAr,
    required this.importance,
    this.intervalKm,
    this.kmSince,
    required this.status,
    this.predictedDaysUntilDue,
  });

  factory MaintenanceDueStatus.fromRow(Map<String, dynamic> r) => MaintenanceDueStatus(
        itemKey: r['item_key'] as String,
        labelAr: r['label_ar'] as String,
        importance: r['importance'] as String,
        intervalKm: (r['interval_km'] as num?)?.toDouble(),
        kmSince: (r['km_since'] as num?)?.toDouble(),
        status: r['status'] as String,
        predictedDaysUntilDue: (r['predicted_days_until_due'] as num?)?.toDouble(),
      );
}

/// "خدمات المركبات" — db/security-134/137-vehicle-service-logs.sql. A
/// driver's own service history/file (item 6), covering maintenance/fuel/
/// tire/oil/inspection logging (items 1-5) plus a driver-defined "other"
/// kind (item 7's "add further services"), editing existing entries, and
/// a per-driver fuel tank capacity used for the consumption summary.
class VehicleServiceRepository {
  Future<List<VehicleServiceLog>> listMine(String driverPhone, {String? serviceType}) async {
    // 15s timeout -- see error_messages.dart's withConnectivityRetry doc
    // comment for why: a hung connection here left vehicle_service_screen.
    // dart's main list FutureBuilder spinner (!snap.hasData) stuck forever.
    final rows = await sb.rpc('list_my_vehicle_service_logs', params: {
      'p_driver_phone': driverPhone,
      'p_service_type': serviceType,
    }).timeout(const Duration(seconds: 15));
    return (rows as List).map((r) => VehicleServiceLog.fromRow(r as Map<String, dynamic>)).toList();
  }

  /// Returns (error, newLogId) — error is null on success, in which case
  /// newLogId is the created row's id (used to attach photos/invoices
  /// right after creation). When [cost] is left null, the server computes
  /// it: partsCost + laborCost, else pricePerLiter * fuelLiters (fuel),
  /// else quantity * unitPrice (oil: liters, tire: count) — checked in
  /// that order, first non-null wins.
  Future<(String?, String?)> logService({
    required String driverPhone,
    required String serviceType,
    String? customLabel,
    double? cost,
    double? odometerKm,
    double? fuelLiters,
    double? pricePerLiter,
    double? quantity,
    double? unitPrice,
    List<String>? maintenanceItems,
    String? serviceCenter,
    String? notes,
    DateTime? performedAt,
    double? partsCost,
    double? laborCost,
    String? sparePartsBrand,
    DateTime? nextMaintenanceDate,
    double? nextMaintenanceMileage,
    String? customCategory,
    String? customDescription,
    String? warrantyInfo,
  }) async {
    try {
      final row = await sb.rpc('log_vehicle_service', params: {
        'p_driver_phone': driverPhone,
        'p_service_type': serviceType,
        'p_custom_label': customLabel,
        'p_cost': cost,
        'p_odometer_km': odometerKm,
        'p_fuel_liters': fuelLiters,
        'p_price_per_liter': pricePerLiter,
        'p_quantity': quantity,
        'p_unit_price': unitPrice,
        'p_maintenance_items': maintenanceItems,
        'p_service_center': serviceCenter,
        'p_notes': notes,
        'p_performed_at': (performedAt ?? DateTime.now()).toIso8601String(),
        'p_parts_cost': partsCost,
        'p_labor_cost': laborCost,
        'p_spare_parts_brand': sparePartsBrand,
        'p_next_maintenance_date': nextMaintenanceDate?.toIso8601String().split('T').first,
        'p_next_maintenance_mileage': nextMaintenanceMileage,
        'p_custom_category': customCategory,
        'p_custom_description': customDescription,
        'p_warranty_info': warrantyInfo,
      });
      final id = (row as Map<String, dynamic>?)?['id']?.toString();
      return (null, id);
    } catch (e) {
      return ('تعذّر حفظ السجل، حاول مرة أخرى.', null);
    }
  }

  /// Same shape/contract as [logService], but edits an existing entry the
  /// driver already owns instead of creating a new one. Fails with
  /// 'log_not_found_or_already_reviewed' once an admin has reviewed the
  /// record — see [VehicleServiceLog.canEditOrDelete].
  Future<String?> updateLog({
    required String driverPhone,
    required String logId,
    required String serviceType,
    String? customLabel,
    double? cost,
    double? odometerKm,
    double? fuelLiters,
    double? pricePerLiter,
    double? quantity,
    double? unitPrice,
    List<String>? maintenanceItems,
    String? serviceCenter,
    String? notes,
    DateTime? performedAt,
    double? partsCost,
    double? laborCost,
    String? sparePartsBrand,
    DateTime? nextMaintenanceDate,
    double? nextMaintenanceMileage,
    String? customCategory,
    String? customDescription,
    String? warrantyInfo,
  }) async {
    try {
      await sb.rpc('update_vehicle_service_log', params: {
        'p_driver_phone': driverPhone,
        'p_log_id': logId,
        'p_service_type': serviceType,
        'p_custom_label': customLabel,
        'p_cost': cost,
        'p_odometer_km': odometerKm,
        'p_fuel_liters': fuelLiters,
        'p_price_per_liter': pricePerLiter,
        'p_quantity': quantity,
        'p_unit_price': unitPrice,
        'p_maintenance_items': maintenanceItems,
        'p_service_center': serviceCenter,
        'p_notes': notes,
        'p_performed_at': (performedAt ?? DateTime.now()).toIso8601String(),
        'p_parts_cost': partsCost,
        'p_labor_cost': laborCost,
        'p_spare_parts_brand': sparePartsBrand,
        'p_next_maintenance_date': nextMaintenanceDate?.toIso8601String().split('T').first,
        'p_next_maintenance_mileage': nextMaintenanceMileage,
        'p_custom_category': customCategory,
        'p_custom_description': customDescription,
        'p_warranty_info': warrantyInfo,
      });
      return null;
    } catch (e) {
      final msg = e.toString();
      if (msg.contains('log_not_found_or_already_reviewed')) {
        return 'السجل ده اتراجع بالفعل من الإدارة، معرفش تتعدّل.';
      }
      return 'تعذّر حفظ التعديل، حاول مرة أخرى.';
    }
  }

  /// Uploads a picked photo/invoice to the existing private `driver-docs`
  /// bucket (security-125) under a vehicle-service/ prefix, same recipe as
  /// AirportRepository.attachTicketPhoto, then records it via
  /// add_vehicle_service_attachment(). Returns true only if both the
  /// upload and the RPC succeeded.
  Future<bool> uploadAttachment({
    required String driverPhone,
    required String serviceLogId,
    required Uint8List bytes,
    required String ext,
    String kind = 'photo',
  }) async {
    final converted = await toWebpForUpload(bytes, ext);
    final path = 'vehicle-service/$driverPhone/$serviceLogId-${DateTime.now().millisecondsSinceEpoch}.${converted.fileExt}';
    try {
      final uploadRes = await http.post(
        Uri.parse('$supabaseUrl/storage/v1/object/driver-docs/$path'),
        headers: {
          'apikey': supabaseAnonKey,
          'Authorization': 'Bearer $supabaseAnonKey',
          'Content-Type': 'image/${converted.fileExt}',
        },
        body: converted.bytes,
      ).timeout(const Duration(seconds: 20));
      if (uploadRes.statusCode != 200 && uploadRes.statusCode != 201) return false;
    } catch (_) {
      return false;
    }

    try {
      final ok = await sb.rpc('add_vehicle_service_attachment', params: {
        'p_service_log_id': serviceLogId,
        'p_driver_phone': driverPhone,
        'p_storage_path': 'private:driver-docs:$path',
        'p_kind': kind,
      });
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  /// Short-lived (2 min) signed URLs for every attachment on one service
  /// log — fetched fresh each time a screen needs to show them, same
  /// pattern as AirportRepository.fetchTicketSignedUrl, just returning a
  /// list since a service log can have several attachments.
  Future<List<Map<String, String>>> fetchAttachmentSignedUrls(String serviceLogId) async {
    final data = await ApiSession.postJson('/api/vehicle-service/attachment-signed-url', {'serviceLogId': serviceLogId});
    final list = data?['attachments'];
    if (list is! List) return const [];
    return list
        .whereType<Map>()
        .map((m) => {'id': '${m['id']}', 'kind': '${m['kind']}', 'url': '${m['url']}'})
        .where((m) => m['url'] != 'null' && m['url']!.isNotEmpty)
        .toList();
  }

  Future<bool> deleteLog(String driverPhone, String logId) async {
    try {
      final ok = await sb.rpc('delete_my_vehicle_service_log', params: {
        'p_driver_phone': driverPhone,
        'p_log_id': logId,
      });
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  Future<double?> getFuelTankCapacity(String driverPhone) async {
    try {
      final v = await sb.rpc('get_my_fuel_tank_capacity', params: {'p_driver_phone': driverPhone});
      return (v as num?)?.toDouble();
    } catch (_) {
      return null;
    }
  }

  Future<bool> setFuelTankCapacity(String driverPhone, double capacityLiters) async {
    try {
      final ok = await sb.rpc('set_my_fuel_tank_capacity', params: {
        'p_driver_phone': driverPhone,
        'p_capacity_liters': capacityLiters,
      });
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  // Cached 30 min (core/data_cache.dart) — this is the shared admin-edited
  // reference catalog, identical for every driver, previously re-fetched
  // in full every time this screen opened even though it changes rarely.
  Future<List<MaintenanceCatalogItem>> listMaintenanceCatalog() async {
    final cached = await DataCache.readList<Map<String, dynamic>>(
      'maintenance_catalog',
      (m) => m,
      maxAge: const Duration(minutes: 30),
    );
    if (cached != null) return cached.map(MaintenanceCatalogItem.fromRow).toList();
    try {
      // 15s timeout -- see error_messages.dart's withConnectivityRetry doc
      // comment for why: a hung connection here (no cache yet) left
      // vehicle_service_type_selection_screen.dart's FutureBuilder spinner
      // stuck forever (this try/catch only ever catches a real error).
      final rows = await sb.rpc('list_maintenance_catalog').timeout(const Duration(seconds: 15));
      final list = (rows as List).cast<Map<String, dynamic>>();
      await DataCache.writeList('maintenance_catalog', list);
      return list.map(MaintenanceCatalogItem.fromRow).toList();
    } catch (_) {
      return [];
    }
  }

  Future<List<MaintenanceDueStatus>> getMaintenanceDueStatus(String driverPhone) async {
    try {
      final rows = await sb.rpc('get_maintenance_predictive_status', params: {'p_driver_phone': driverPhone});
      return (rows as List).map((r) => MaintenanceDueStatus.fromRow(r as Map<String, dynamic>)).toList();
    } catch (_) {
      return [];
    }
  }

  /// All of a driver's entries for one calendar month — db/security-151's
  /// monthly report RPC. [month] is 1-12.
  Future<List<VehicleServiceLog>> listMonthlyReport(String driverPhone, int year, int month) async {
    // 15s timeout -- see error_messages.dart's withConnectivityRetry doc
    // comment for why: a hung connection here left vehicle_service_
    // monthly_report_screen.dart's entries FutureBuilder spinner stuck.
    final rows = await sb.rpc('get_my_vehicle_service_monthly_report', params: {
      'p_driver_phone': driverPhone,
      'p_year': year,
      'p_month': month,
    }).timeout(const Duration(seconds: 15));
    return (rows as List).map((r) => VehicleServiceLog.fromRow(r as Map<String, dynamic>)).toList();
  }

  /// Per-service-type cost/count subtotal for one calendar month — the UI
  /// sums these for the month's grand total.
  Future<List<VehicleServiceMonthlyTotal>> getMonthlyTotals(String driverPhone, int year, int month) async {
    // 15s timeout -- see error_messages.dart's withConnectivityRetry doc
    // comment for why: a hung connection here left vehicle_service_
    // monthly_report_screen.dart's totals FutureBuilder spinner stuck.
    final rows = await sb.rpc('get_my_vehicle_service_monthly_totals', params: {
      'p_driver_phone': driverPhone,
      'p_year': year,
      'p_month': month,
    }).timeout(const Duration(seconds: 15));
    return (rows as List).map((r) => VehicleServiceMonthlyTotal.fromRow(r as Map<String, dynamic>)).toList();
  }

  /// Lifetime per-service rollup (frequency, total cost, last performed
  /// date) — not limited to one month, covers the vehicle's whole history.
  Future<List<VehicleServiceSummaryRow>> getServiceSummary(String driverPhone) async {
    // 15s timeout -- see error_messages.dart's withConnectivityRetry doc
    // comment for why: a hung connection here left vehicle_service_
    // summary_screen.dart's FutureBuilder spinner (!snap.hasData) stuck.
    final rows = await sb.rpc('get_my_vehicle_service_summary', params: {'p_driver_phone': driverPhone}).timeout(const Duration(seconds: 15));
    return (rows as List).map((r) => VehicleServiceSummaryRow.fromRow(r as Map<String, dynamic>)).toList();
  }

  /// Years with at least one real (non-rejected) entry, descending — db/
  /// security-225. Powers the monthly report screen's year picker so it
  /// never shows an empty year.
  Future<List<int>> getAvailableYears(String driverPhone) async {
    try {
      final rows = await sb.rpc('get_my_vehicle_service_available_years', params: {'p_driver_phone': driverPhone});
      return (rows as List).map((r) => ((r as Map<String, dynamic>)['year'] as num).toInt()).toList();
    } catch (_) {
      return [];
    }
  }

  /// Month-by-month totals for one year — db/security-225.
  Future<List<VehicleServiceYearlyMonthTotal>> getYearlyBreakdown(String driverPhone, int year) async {
    try {
      // 15s timeout -- see error_messages.dart's withConnectivityRetry doc
      // comment for why: a hung connection here left vehicle_service_
      // monthly_report_screen.dart's year-overview FutureBuilder spinner
      // stuck forever (this try/catch only ever catches a real error).
      final rows = await sb.rpc('get_my_vehicle_service_yearly_breakdown', params: {'p_driver_phone': driverPhone, 'p_year': year}).timeout(const Duration(seconds: 15));
      return (rows as List).map((r) => VehicleServiceYearlyMonthTotal.fromRow(r as Map<String, dynamic>)).toList();
    } catch (_) {
      return [];
    }
  }
}
