import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/i18n.dart';
import '../../core/theme.dart';
import '../../shared/widgets/app_network_image.dart';
import '../../shared/widgets/branded_header.dart';
import 'driver_repository.dart';

/// Replacement-vehicle request flow (db/driver_vehicle_change_requests).
/// Per product decision, this native screen collects no documents itself
/// — same split as driver registration's _continueOnWeb pattern
/// (driver_merchant_register_screen.dart): the document-heavy submission
/// form lives on the web at /driver-dashboard#change-vehicle, and this
/// screen is only the current-vehicle summary + request-status reader +
/// the hand-off link to that web form.
class ChangeVehicleScreen extends StatefulWidget {
  final String phone;
  const ChangeVehicleScreen({super.key, required this.phone});

  @override
  State<ChangeVehicleScreen> createState() => _ChangeVehicleScreenState();
}

class _ChangeVehicleScreenState extends State<ChangeVehicleScreen> {
  final _repo = DriverRepository();
  Map<String, dynamic>? _vehicle;
  Map<String, dynamic>? _request;
  List<Map<String, dynamic>> _history = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final results = await Future.wait([
      _repo.fetchVehicleInfo(widget.phone).catchError((_) => null),
      _repo.fetchVehicleChangeRequest(widget.phone).catchError((_) => null),
      _repo.fetchVehicleHistory(widget.phone).catchError((_) => <Map<String, dynamic>>[]),
    ]);
    if (!mounted) return;
    setState(() {
      _vehicle = results[0] as Map<String, dynamic>?;
      _request = results[1] as Map<String, dynamic>?;
      _history = results[2] as List<Map<String, dynamic>>;
      _loading = false;
    });
  }

  Future<void> _continueOnWeb() async {
    await launchUrl(
      Uri.parse('https://wslha.co/driver-dashboard#change-vehicle'),
      mode: LaunchMode.externalApplication,
    );
  }

  @override
  Widget build(BuildContext context) {
    final status = _request?['status'] as String?;
    final pending = status == 'pending';

    return Scaffold(
      backgroundColor: context.mutedSurface,
      body: SafeArea(
        child: Column(
          children: [
            BrandedHeader(title: context.tr('driver_vehicle_change_title')),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : RefreshIndicator(
                      onRefresh: _load,
                      child: ListView(
                        padding: const EdgeInsets.all(16),
                        children: [
                          if (pending) ...[
                            _buildBanner(
                              color: const Color(0xFFD97706), // amber — matches vehicle_service_shared.dart's 'pending' color
                              icon: Icons.hourglass_top_rounded,
                              text: context.tr('driver_vehicle_change_pending_banner'),
                            ),
                            const SizedBox(height: 16),
                          ] else if (status == 'rejected') ...[
                            _buildBanner(
                              color: AppColors.error,
                              icon: Icons.error_outline_rounded,
                              text: context.tr('driver_vehicle_change_rejected_banner'),
                              detail: (_request?['rejection_reason'] as String?)?.isNotEmpty == true
                                  ? '${context.tr('driver_vehicle_change_rejected_reason_prefix')} ${_request!['rejection_reason']}'
                                  : null,
                              hint: context.tr('driver_vehicle_change_rejected_resubmit_hint'),
                            ),
                            const SizedBox(height: 16),
                          ],
                          if (_vehicle?['suspended_at'] != null) ...[
                            _buildBanner(
                              color: const Color(0xFFF59E0B),
                              icon: Icons.pause_circle_outline_rounded,
                              text: context.tr('driver_vehicle_suspended_banner_title'),
                              detail: (_vehicle?['suspension_reason'] as String?)?.isNotEmpty == true
                                  ? '${context.tr('driver_vehicle_suspended_banner_reason_prefix')}${_vehicle!['suspension_reason']}'
                                  : null,
                              hint: context.tr('driver_vehicle_suspended_banner_body'),
                            ),
                            const SizedBox(height: 16),
                          ],
                          if (_vehicle != null) _buildVehicleCard(_vehicle!),
                          const SizedBox(height: 20),
                          SizedBox(
                            width: double.infinity,
                            child: pending
                                ? OutlinedButton.icon(
                                    onPressed: _continueOnWeb,
                                    icon: const Icon(Icons.open_in_new_rounded),
                                    label: Text(context.tr('driver_vehicle_change_cta_pending')),
                                    style: OutlinedButton.styleFrom(
                                      padding: const EdgeInsets.symmetric(vertical: 14),
                                    ),
                                  )
                                : ElevatedButton.icon(
                                    onPressed: _continueOnWeb,
                                    icon: const Icon(Icons.directions_car_filled_rounded),
                                    label: Text(context.tr('driver_vehicle_change_cta')),
                                    style: ElevatedButton.styleFrom(
                                      padding: const EdgeInsets.symmetric(vertical: 14),
                                    ),
                                  ),
                          ),
                          if (pending) ...[
                            const SizedBox(height: 8),
                            Text(
                              context.tr('driver_vehicle_change_cta_pending_hint'),
                              textAlign: TextAlign.center,
                              style: const TextStyle(fontSize: 12, color: AppColors.textFaint),
                            ),
                          ],
                          const SizedBox(height: 28),
                          Text(
                            context.tr('driver_vehicle_history_title'),
                            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w900),
                          ),
                          const SizedBox(height: 12),
                          if (_history.isEmpty)
                            Text(
                              context.tr('driver_vehicle_history_empty'),
                              style: const TextStyle(fontSize: 12.5, color: AppColors.textFaint),
                            )
                          else
                            ..._history.map((h) => Padding(
                                  padding: const EdgeInsets.only(bottom: 10),
                                  child: _buildHistoryCard(h),
                                )),
                        ],
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBanner({
    required Color color,
    required IconData icon,
    required String text,
    String? detail,
    String? hint,
  }) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: color, size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(text, style: TextStyle(fontWeight: FontWeight.w900, fontSize: 13, color: color)),
                if (detail != null) ...[
                  const SizedBox(height: 4),
                  Text(detail, style: TextStyle(fontSize: 12.5, color: color)),
                ],
                if (hint != null) ...[
                  const SizedBox(height: 4),
                  Text(hint, style: const TextStyle(fontSize: 12, color: AppColors.textFaint)),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Same fields/layout as driver_profile_screen.dart's _buildVehicleCard()
  /// (minus that screen's quality-tier toggles, which belong to that
  /// screen only).
  Widget _buildVehicleCard(Map<String, dynamic> v) {
    final photo = (v['vehicle_front_url'] as String?) ?? (v['plate_photo_url'] as String?);
    final regNumber = v['vehicle_reg_number']?.toString();
    final year = v['vehicle_year']?.toString();
    final model = v['vehicle_model']?.toString();
    final color = v['vehicle_color']?.toString();
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: const [
          BoxShadow(color: Color(0x11000000), blurRadius: 8, offset: Offset(0, 2)),
        ],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: photo != null
                ? AppNetworkImage(url: photo, width: 72, height: 72)
                : Container(
                    width: 72,
                    height: 72,
                    color: AppColors.primaryLight,
                    child: const Center(child: Text('🚗', style: TextStyle(fontSize: 28))),
                  ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.tr('driver_vehicle_change_current_vehicle_title'),
                  style: const TextStyle(fontSize: 12, color: AppColors.textFaint, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 4),
                Text(
                  [model, color].where((e) => e != null && e.isNotEmpty).join(' — '),
                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w900),
                ),
                if (regNumber != null && regNumber.isNotEmpty)
                  Text(
                    '${context.tr('driver_profile_vehicle_plate_prefix')} $regNumber',
                    style: const TextStyle(fontSize: 12, color: AppColors.textFaint),
                  ),
                if (year != null && year.isNotEmpty)
                  Text(
                    '${context.tr('driver_profile_vehicle_model_year_prefix')} $year',
                    style: const TextStyle(fontSize: 12, color: AppColors.textFaint),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _fmtDate(String? iso) {
    if (iso == null) return '';
    final d = DateTime.tryParse(iso)?.toLocal();
    if (d == null) return '';
    return '${d.day}/${d.month}/${d.year}';
  }

  /// A previous (archived) vehicle from driver_vehicle_history — same
  /// photo-plus-fields layout as _buildVehicleCard above, but muted
  /// (greyscale-leaning colors, no primary accent) to read as past/
  /// read-only rather than the active vehicle, and with the archive
  /// date instead of a title label.
  Widget _buildHistoryCard(Map<String, dynamic> h) {
    final photo = (h['vehicle_front_url'] as String?) ?? (h['plate_photo_url'] as String?);
    final regNumber = h['vehicle_reg_number']?.toString();
    final year = h['vehicle_year']?.toString();
    final model = h['vehicle_model']?.toString();
    final color = h['vehicle_color']?.toString();
    final archivedAt = _fmtDate(h['archived_at'] as String?);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            // No Opacity dimming here (unlike an earlier draft) -- it would
            // equally dim AppNetworkImage's broken-image error icon, which
            // is already a low-contrast grey, making a genuinely missing
            // photo look like a rendering glitch instead of a clear
            // "photo unavailable" state. The smaller size, muted text, and
            // grey card background already read as "past vehicle" without it.
            child: photo != null
                ? AppNetworkImage(url: photo, width: 60, height: 60)
                : Container(
                    width: 60,
                    height: 60,
                    color: const Color(0xFFE2E8F0),
                    child: const Center(child: Text('🚗', style: TextStyle(fontSize: 22))),
                  ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  [model, color].where((e) => e != null && e.isNotEmpty).join(' — '),
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: AppColors.textFaint),
                ),
                if (regNumber != null && regNumber.isNotEmpty)
                  Text(
                    '${context.tr('driver_profile_vehicle_plate_prefix')} $regNumber',
                    style: const TextStyle(fontSize: 11.5, color: AppColors.textFaint),
                  ),
                if (year != null && year.isNotEmpty)
                  Text(
                    '${context.tr('driver_profile_vehicle_model_year_prefix')} $year',
                    style: const TextStyle(fontSize: 11.5, color: AppColors.textFaint),
                  ),
                if (archivedAt.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    '${context.tr('driver_vehicle_history_replaced_on_prefix')} $archivedAt',
                    style: const TextStyle(fontSize: 11, color: AppColors.textFaint, fontStyle: FontStyle.italic),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
