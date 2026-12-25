import 'package:flutter/material.dart';
import '../../core/error_messages.dart';
import '../../core/i18n.dart';
import '../../core/service_area.dart';
import '../../core/service_controls.dart';
import '../../core/services/directions_service.dart';
import '../../core/services/places_service.dart';
import '../../core/session.dart';
import '../../core/theme.dart';
import '../../shared/widgets/branded_header.dart';
import '../../shared/widgets/payment_icons.dart';
import '../../shared/widgets/selectable_pill.dart';
import 'address_field.dart';
import 'fare_calculator.dart' as fare_calc;
import 'ride_repository.dart';
import 'ride_tracking_screen.dart';
import 'vehicle_catalog.dart';
import 'vehicle_picker_sheet.dart';

/// Courier (📦 "طرود ومستندات") booking — a point-to-point ride like
/// rides_screen.dart's local flow, just without passengers/quality-tier/
/// multi-stop/coupon/recurring, and with a recipient name+phone and a short
/// package description instead (stored directly on the rides row — see
/// db/security-300-courier-ride-type.sql). Reuses the exact same
/// create_ride_idempotent → dispatch → driver_accept_ride pipeline under
/// ride_type='courier'; a courier ride is priced and dispatched exactly
/// like a local ride (same car-only driver pool — see that migration's
/// vehicle-category decision).
class CourierScreen extends StatefulWidget {
  const CourierScreen({super.key});

  @override
  State<CourierScreen> createState() => _CourierScreenState();
}

class _CourierScreenState extends State<CourierScreen> {
  final _rideRepo = RideRepository();
  final _directionsService = DirectionsService();

  PlaceResult? _from;
  PlaceResult? _to;
  final _recipientNameCtrl = TextEditingController();
  final _recipientPhoneCtrl = TextEditingController();
  final _packageDescCtrl = TextEditingController();
  String _payment = 'cash';

  List<VehicleModel> _availableVehicles = [];
  String? _vehicleModelId;
  int _vehicleYear = 2022;

  UserSession? _session;
  bool _submitting = false;
  RoadRoute? _routedRoute;
  String? _routeFetchedFor;

  @override
  void initState() {
    super.initState();
    SessionStore.load().then((s) => setState(() => _session = s));
    _rideRepo.fetchAvailableVehicleModels().then((models) {
      if (!mounted) return;
      setState(() {
        _availableVehicles = models;
        if (_vehicleModelId == null && models.isNotEmpty) {
          _vehicleModelId = models.first.id;
        }
      });
    });
  }

  @override
  void dispose() {
    _recipientNameCtrl.dispose();
    _recipientPhoneCtrl.dispose();
    _packageDescCtrl.dispose();
    super.dispose();
  }

  double get _straightKm {
    if (_from == null || _to == null) return 0;
    return fare_calc.haversineKm(_from!.lat, _from!.lng, _to!.lat, _to!.lng);
  }

  // Same real-routed-road-distance-with-haversine-fallback approach as
  // rides_screen.dart's _roadKm — the fare actually charged is whatever
  // distance_km this submits, so the preview has to match it.
  double get _roadKm => _routedRoute?.km ?? (_straightKm * fare_calc.roadFactor);
  int get _eta => _routedRoute?.minutes ?? (_straightKm > 0 ? fare_calc.etaMinutes(_straightKm) : 0);

  VehicleModel? get _vehicle => findVehicleById(_availableVehicles, _vehicleModelId);

  int get _fare {
    if (_straightKm <= 0) return 0;
    final fareInputKm = _routedRoute != null ? (_roadKm / fare_calc.roadFactor) : _straightKm;
    // Courier is priced server-side with the exact same formula as a local
    // ride (guard_ride_fare()/compute_ride_fare() treat ride_type='courier'
    // like 'local') — no quality tier, no surge, no stops.
    return fare_calc.fareForDistance(
      fareInputKm,
      toArea: _to?.name,
      category: _vehicle?.category ?? 'sedan',
      year: _vehicleYear,
      kmPerLiter: _vehicle?.kmPerLiter,
    );
  }

  bool get _routeLoading => _from != null && _to != null && _routedRoute == null;

  void _maybeRefreshRoute() {
    if (_from == null || _to == null) return;
    final key = '${_from!.lat},${_from!.lng}|${_to!.lat},${_to!.lng}';
    if (_routeFetchedFor == key) return;
    _routeFetchedFor = key;
    _routedRoute = null;
    _directionsService.fetchRoadRoute([_from!, _to!]).then((route) {
      if (!mounted || _routeFetchedFor != key) return;
      setState(() => _routedRoute = route);
    });
  }

  Future<void> _openVehiclePicker() async {
    final result = await showVehiclePickerSheet(
      context,
      models: _availableVehicles,
      initialModelId: _vehicleModelId,
      initialYear: _vehicleYear,
      fareFor: (model, year) {
        if (_straightKm <= 0) return 0;
        final fareInputKm = _routedRoute != null ? (_roadKm / fare_calc.roadFactor) : _straightKm;
        return fare_calc.fareForDistance(
          fareInputKm,
          toArea: _to?.name,
          category: model.category,
          year: year,
          kmPerLiter: model.kmPerLiter,
        );
      },
    );
    if (result != null && mounted) {
      setState(() {
        _vehicleModelId = result.modelId;
        _vehicleYear = result.year;
      });
    }
  }

  Future<void> _submit() async {
    if (_from == null || _to == null || _session == null) return;
    if (_recipientNameCtrl.text.trim().isEmpty || _recipientPhoneCtrl.text.trim().length < 9) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.tr('courier_validation_recipient')), backgroundColor: AppColors.error),
      );
      return;
    }

    if (!await ServiceControls.isActive('rides_courier')) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.tr('rides_service_unavailable')), backgroundColor: AppColors.error, duration: const Duration(seconds: 6)),
      );
      return;
    }

    if (!await ServiceArea.isWithinEgypt(_from!.lat, _from!.lng)) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.tr('rides_pickup_outside_service_area')), backgroundColor: AppColors.error, duration: const Duration(seconds: 6)),
      );
      return;
    }

    setState(() => _submitting = true);

    // Same reasoning as rides_screen.dart's _submit(): wait for the real
    // routed distance before booking so the charged fare always matches
    // what the preview just showed.
    if (_routedRoute == null) {
      final route = await _directionsService.fetchRoadRoute([_from!, _to!]);
      if (mounted && route != null) {
        setState(() => _routedRoute = route);
      }
    }

    Map<String, dynamic>? ride;
    try {
      ride = await _rideRepo.createRide(
        customerPhone: _session!.phone,
        customerName: _session!.name,
        fromArea: _from!.name,
        fromLat: _from!.lat,
        fromLng: _from!.lng,
        toArea: _to!.name,
        toLat: _to!.lat,
        toLng: _to!.lng,
        distanceKm: _roadKm,
        fare: _fare,
        etaMinutes: _eta,
        passengers: 1,
        payment: _payment,
        rideType: 'courier',
        vehicleModel: _vehicleModelId,
        vehicleYear: _vehicleYear,
        recipientName: _recipientNameCtrl.text.trim(),
        recipientPhone: _recipientPhoneCtrl.text.trim(),
        packageDesc: _packageDescCtrl.text.trim().isEmpty ? null : _packageDescCtrl.text.trim(),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _submitting = false);
      final msg = isConnectivityError(e)
          ? context.tr('network_error_friendly')
          : e.toString().contains('pickup_outside_service_area')
              ? context.tr('rides_pickup_outside_service_area')
              : '${context.tr('rides_submit_failed_prefix')} $e';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg), backgroundColor: AppColors.error, duration: const Duration(seconds: 6)),
      );
      return;
    }

    if (!mounted) return;
    setState(() => _submitting = false);

    final rideId = ride?['id']?.toString();
    if (rideId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.tr('rides_submit_failed_generic'))),
      );
      return;
    }

    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => RideTrackingScreen(rideId: rideId)),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_from != null && _to != null) _maybeRefreshRoute();
    final ready = _from != null &&
        _to != null &&
        _session != null &&
        !_submitting &&
        _recipientNameCtrl.text.trim().isNotEmpty &&
        _recipientPhoneCtrl.text.trim().length >= 9;

    return Scaffold(
      backgroundColor: context.mutedSurface,
      body: SafeArea(
        child: Column(
          children: [
            BrandedHeader(title: context.tr('courier_screen_title')),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(14, 14, 14, 56),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _sectionLabel(context.tr('rides_section_from_to')),
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: _cardDecoration(context),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          AddressField(
                            label: context.tr('rides_from_label'),
                            hint: context.tr('rides_from_hint'),
                            showLocationButton: true,
                            prefixIcon: Icons.trip_origin,
                            onSelected: (r) => setState(() => _from = r),
                          ),
                          const SizedBox(height: 12),
                          AddressField(
                            label: context.tr('rides_stop_to'),
                            hint: context.tr('rides_stop_hint_final'),
                            prefixIcon: Icons.flag_outlined,
                            onSelected: (r) => setState(() => _to = r),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                    _sectionLabel(context.tr('courier_section_recipient')),
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: _cardDecoration(context),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          TextField(
                            controller: _recipientNameCtrl,
                            onChanged: (_) => setState(() {}),
                            decoration: InputDecoration(
                              labelText: context.tr('courier_recipient_name_label'),
                              hintText: context.tr('courier_recipient_name_hint'),
                              prefixIcon: const Icon(Icons.person_outline),
                              border: const OutlineInputBorder(),
                            ),
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: _recipientPhoneCtrl,
                            keyboardType: TextInputType.phone,
                            onChanged: (_) => setState(() {}),
                            decoration: InputDecoration(
                              labelText: context.tr('courier_recipient_phone_label'),
                              hintText: context.tr('courier_recipient_phone_hint'),
                              prefixIcon: const Icon(Icons.phone_outlined),
                              border: const OutlineInputBorder(),
                            ),
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: _packageDescCtrl,
                            maxLines: 2,
                            decoration: InputDecoration(
                              labelText: context.tr('courier_package_desc_label'),
                              hintText: context.tr('courier_package_desc_hint'),
                              prefixIcon: const Icon(Icons.inventory_2_outlined),
                              border: const OutlineInputBorder(),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                    _sectionLabel(context.tr('rides_section_vehicle')),
                    Material(
                      color: Colors.transparent,
                      borderRadius: BorderRadius.circular(16),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(16),
                        onTap: _openVehiclePicker,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                          decoration: _cardDecoration(context),
                          child: Row(
                            children: [
                              Builder(builder: (_) {
                                final selected = _vehicle;
                                if (selected == null) {
                                  return Expanded(
                                    child: Text(
                                      _availableVehicles.isEmpty ? context.tr('rides_vehicle_none_available') : context.tr('rides_vehicle_none_selected'),
                                      style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: AppColors.textFaint),
                                    ),
                                  );
                                }
                                return Expanded(
                                  child: Row(
                                    children: [
                                      Text(vehicleCategoryLabels[selected.category]!.split(' ').first, style: const TextStyle(fontSize: 20)),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(selected.name, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)),
                                      ),
                                    ],
                                  ),
                                );
                              }),
                              const Icon(Icons.chevron_left),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    _sectionLabel(context.tr('rides_section_service_payment')),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      decoration: _cardDecoration(context),
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          SelectablePill(
                            label: context.tr('rides_payment_cash'),
                            selected: _payment == 'cash',
                            onTap: () => setState(() => _payment = 'cash'),
                            icon: paymentMethodIcon('cash'),
                            iconColor: paymentMethodColor('cash'),
                          ),
                          SelectablePill(
                            label: context.tr('rides_payment_wallet'),
                            selected: _payment == 'wallet',
                            onTap: () => setState(() => _payment = 'wallet'),
                            icon: paymentMethodIcon('wallet'),
                            iconColor: paymentMethodColor('wallet'),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                    _sectionLabel(context.tr('rides_section_fare_summary')),
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(colors: [AppColors.primary, AppColors.primaryDark], begin: Alignment.topLeft, end: Alignment.bottomRight),
                        borderRadius: BorderRadius.circular(16),
                        boxShadow: [BoxShadow(color: AppColors.primary.withValues(alpha: 0.25), blurRadius: 16, offset: const Offset(0, 6))],
                      ),
                      child: _routeLoading
                          ? Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                                ),
                                const SizedBox(width: 10),
                                Text(context.tr('rides_route_loading'), style: const TextStyle(fontSize: 12.5, color: Colors.white, fontWeight: FontWeight.w700)),
                              ],
                            )
                          : Row(
                              mainAxisAlignment: MainAxisAlignment.spaceAround,
                              children: [
                                _statColumn('${_roadKm.toStringAsFixed(1)} كم', context.tr('rides_stat_distance')),
                                _statColumn('$_eta دقيقة', context.tr('rides_stat_eta')),
                                _statColumn('$_fare ج.م', context.tr('rides_stat_fare'), highlighted: true),
                              ],
                            ),
                    ),
                    const SizedBox(height: 10),
                    Container(
                      decoration: BoxDecoration(
                        gradient: ready ? const LinearGradient(colors: [Color(0xFFD4A24C), AppColors.accent]) : null,
                        color: ready ? null : context.borderColor,
                        borderRadius: BorderRadius.circular(16),
                        boxShadow: ready ? [BoxShadow(color: AppColors.accent.withValues(alpha: 0.35), blurRadius: 18, offset: const Offset(0, 8))] : null,
                      ),
                      child: ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.transparent,
                          shadowColor: Colors.transparent,
                          disabledBackgroundColor: Colors.transparent,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                        ),
                        onPressed: ready ? _submit : null,
                        child: _submitting
                            ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                            : Text(
                                context.tr('rides_submit_now'),
                                style: TextStyle(color: ready ? Colors.white : AppColors.textFaint, fontWeight: FontWeight.w900, fontSize: 15),
                              ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  BoxDecoration _cardDecoration(BuildContext context) => BoxDecoration(
        color: context.surfaceColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: context.borderColor),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 12, offset: const Offset(0, 4))],
      );

  Widget _statColumn(String value, String label, {bool highlighted = false}) {
    return Column(
      children: [
        Text(value, style: TextStyle(fontWeight: FontWeight.w900, fontSize: highlighted ? 18 : 15, color: highlighted ? AppColors.accent : Colors.white)),
        Text(label, style: const TextStyle(fontSize: 10.5, color: Colors.white70, fontWeight: FontWeight.w600)),
      ],
    );
  }

  Widget _sectionLabel(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 8, right: 4),
        child: Text(text, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 13)),
      );
}
