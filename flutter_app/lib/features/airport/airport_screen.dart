import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import '../../core/date_format_ar.dart';
import '../../core/error_messages.dart';
import '../../core/i18n.dart';
import '../../core/phone_utils.dart';
import '../../core/pricing_settings.dart';
import '../../core/service_area.dart';
import '../../core/service_controls.dart';
import '../../core/session.dart';
import '../../core/theme.dart';
import '../../shared/widgets/branded_header.dart';
import '../../shared/widgets/payment_icons.dart';
import '../../shared/widgets/selectable_pill.dart';
import '../../core/services/directions_service.dart';
import '../../core/services/places_service.dart';
import '../../core/services/quality_tier.dart';
import '../rides/address_field.dart';
import '../rides/fare_calculator.dart' as fare_calc;
import '../rides/ride_repository.dart';
import '../rides/ride_tracking_screen.dart';
import 'airport_booking_confirmation_screen.dart';
import 'airport_fare.dart' as fare;
import 'airport_repository.dart';

/// Ported from airport.astro — same fields, same fare formula
/// (db/rides-vehicle-pricing.sql / src/data/airports.ts), same real-driver
/// vehicle catalog, and the same "رحلتك" trip-summary card (route + live
/// timeline + price breakdown) shown before booking. Distance/drive-time
/// prefer a real Directions API route (directions_service.dart) once it
/// comes back; falls back to haversine × road factor (same fallback
/// rides_screen.dart uses) while it's in flight or if it fails.
class AirportScreen extends StatefulWidget {
  // Prefills the pickup/airport fields — used by "احجز تاني" (rebook) on
  // invoices_screen.dart's ride history. Left null for a normal fresh
  // booking.
  final PlaceResult? initialFrom;
  final PlaceResult? initialAirport;
  const AirportScreen({super.key, this.initialFrom, this.initialAirport});

  @override
  State<AirportScreen> createState() => _AirportScreenState();
}

class _AirportScreenState extends State<AirportScreen> {
  final _repo = AirportRepository();
  final _rideRepo = RideRepository();

  // Wizard steps instead of one long scroll — same fields/validation as
  // before, just shown one group at a time with a progress bar and
  // رجوع/التالي buttons, per the reference mockup's multi-page flow.
  // Holds i18n keys, not display text — there's no BuildContext at
  // static-init time, so each title is resolved via context.tr() at the
  // point of use (see _stepProgressBar()).
  static const _stepTitleKeys = [
    'airport_step_trip_type',
    'airport_step_vehicle',
    'airport_step_route',
    'airport_step_passengers_wait',
    'airport_step_trip_info',
    'airport_step_confirm',
  ];
  int _currentStep = 0;
  final _scrollController = ScrollController();

  String _direction = 'departure'; // departure | arrival
  String _tripType = 'international'; // international | domestic

  List<fare.RegisteredVehicle> _vehicles = [];
  bool _loadingVehicles = true;
  String _category = 'sedan';
  fare.RegisteredVehicle? _selectedVehicle;
  int _selectedYear = DateTime.now().year;
  String _quality = 'regular';
  // db/security-251 — the admin-managed tier list (clean/ac/modern today,
  // any count tomorrow); fetched once, empty list degrades gracefully to
  // "just regular" rather than erroring.
  List<QualityTier> _tiers = [];
  // db/security-233 — 'cash' | 'wallet'. The driver's own wallet number
  // only shows once one actually accepts (ride_tracking_screen.dart).
  String _payment = 'cash';

  PlaceResult? _from;
  PlaceResult? _airport;
  final _addressCtrl = TextEditingController();
  DateTime? _flightTime;

  int _passengers = 1;
  int _companions = 0;
  int _bags = 1;

  int _waitPickupMin = 0;
  int _waitAirportMin = 0;

  // _airlineCtrl/_flightNoCtrl already existed (previously only embedded
  // as free text inside the booking `notes`, never persisted as their
  // own column) — db/security-215 adds real flight_number/airline_name
  // columns, so attachTicket() now reuses these same two controllers'
  // values instead of duplicating a second pair of fields.
  final _airlineCtrl = TextEditingController();
  final _flightNoCtrl = TextEditingController();
  final _terminalCtrl = TextEditingController();
  final _flightCountryCtrl = TextEditingController();

  // Optional ticket photo (db/security-215) — none of this blocks
  // booking; no photo just means attachTicket() has nothing to upload
  // after the ride is created.
  final _ticketPicker = ImagePicker();
  Uint8List? _ticketPhotoBytes;
  String? _ticketPhotoExt;

  final _nameCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();

  bool _submitting = false;
  String? _error;

  final _directionsService = DirectionsService();
  RoadRoute? _routedRoute;
  String? _routeFetchedFor;

  @override
  void initState() {
    super.initState();
    _from = widget.initialFrom;
    _airport = widget.initialAirport;
    SessionStore.load().then((s) {
      if (!mounted || s == null) return;
      setState(() {
        _nameCtrl.text = s.name;
        _phoneCtrl.text = s.phone;
      });
    });
    _loadVehicles();
    // Airport fares have no server-side recompute (see pricing_settings.dart),
    // so this is what actually keeps the price shown here in sync with any
    // admin change — refreshed on every visit to this screen instead of once
    // at app startup, so a price update takes effect without an app restart.
    PricingSettings.refresh().then((_) {
      if (mounted) setState(() {});
    });
    QualityTiersRepository.getActiveTiers().then((tiers) {
      if (mounted) setState(() => _tiers = tiers);
    });
  }

  @override
  void dispose() {
    _addressCtrl.dispose();
    _airlineCtrl.dispose();
    _flightNoCtrl.dispose();
    _terminalCtrl.dispose();
    _flightCountryCtrl.dispose();
    _nameCtrl.dispose();
    _phoneCtrl.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  /// Blocks moving off the "نقطة الانطلاق والوصول" step without the fields
  /// the fare calc and later steps depend on — same requirements _submit()
  /// already enforced, just surfaced earlier instead of only at the end.
  String? _stepValidationError(int step) {
    if (step == 2) {
      if (_from == null) {
        return _direction == 'departure' ? context.tr('airport_error_pick_origin') : context.tr('airport_error_pick_destination');
      }
      if (_airport == null) return context.tr('airport_error_pick_airport');
      if (_flightTime == null) return context.tr('airport_error_pick_flight_time');
    }
    if (step == 4) {
      if (_nameCtrl.text.trim().length < 2) return context.tr('airport_error_traveler_name');
      if (!isEgyptianMobile(normalizeEgyptianPhone(_phoneCtrl.text.trim()))) return egPhoneError;
    }
    return null;
  }

  void _goToStep(int step) {
    _scrollController.jumpTo(0);
    setState(() {
      _currentStep = step;
      _error = null;
    });
  }

  void _nextStep() {
    final err = _stepValidationError(_currentStep);
    if (err != null) {
      setState(() => _error = err);
      return;
    }
    if (_currentStep < _stepTitleKeys.length - 1) _goToStep(_currentStep + 1);
  }

  void _prevStep() {
    if (_currentStep > 0) _goToStep(_currentStep - 1);
  }

  Future<void> _loadVehicles() async {
    List<fare.RegisteredVehicle> vehicles = const [];
    try {
      vehicles = await _repo.fetchRegisteredVehicles();
    } catch (_) {
      // leave vehicles empty — handled by the "no vehicles" empty state below
    }
    if (!mounted) return;
    setState(() {
      _vehicles = vehicles;
      _loadingVehicles = false;
      final inCategory = vehicles.where((v) => v.category == _category).toList();
      if (inCategory.isNotEmpty) {
        _selectedVehicle = inCategory.first;
        _selectedYear = inCategory.first.yearTo;
      } else if (vehicles.isNotEmpty) {
        _category = vehicles.first.category;
        _selectedVehicle = vehicles.first;
        _selectedYear = vehicles.first.yearTo;
      }
    });
  }

  double get _straightKm {
    if (_from == null || _airport == null) return 0;
    return fare_calc.haversineKm(_from!.lat, _from!.lng, _airport!.lat, _airport!.lng);
  }

  // Real routed road distance once the Directions API call comes back for
  // the current from/airport pair (_maybeRefreshRoute below); falls back to
  // the straightKm × roadFactor estimate exactly as before otherwise.
  double get _roadKm => _routedRoute?.km ?? (_straightKm * fare_calc.roadFactor);

  /// Same debounce-by-key pattern as rides_screen.dart's _maybeRefreshRoute
  /// — but the two points are now passed to the Directions API in the
  /// actual direction of travel, not always [_from, _airport]. The
  /// origin/destination order matters to a real routing engine (one-way
  /// streets, highway on/off-ramp placement, live traffic can genuinely
  /// differ by direction) — for a departure trip the real drive is
  /// pickup → airport, but for an arrival ("Return to Egypt") trip it's
  /// airport → the customer's destination, matching the from/to swap
  /// createAirportRide() already applies when actually booking. The key
  /// includes `_direction` so switching direction with the same two
  /// points still re-fetches instead of reusing a route computed the
  /// other way around.
  void _maybeRefreshRoute() {
    if (_from == null || _airport == null) return;
    final key = '${_from!.lat},${_from!.lng}|${_airport!.lat},${_airport!.lng}|$_direction';
    if (_routeFetchedFor == key) return;
    _routeFetchedFor = key;
    _routedRoute = null;
    final points = _direction == 'arrival' ? [_airport!, _from!] : [_from!, _airport!];
    _directionsService.fetchRoadRoute(points).then((route) {
      if (!mounted || _routeFetchedFor != key) return;
      setState(() => _routedRoute = route);
    });
  }

  // Three layers, best first — same ordering principle as rides_screen
  // .dart's _eta getter: real live-traffic-aware Directions-API minutes
  // for the actual direction of travel (_maybeRefreshRoute/_routedRoute)
  // win whenever they're in; the known airport's curated highway-
  // calibrated estimate is only a placeholder shown while that live
  // fetch is still in flight (or if it ever fails) — it predates
  // _routedRoute's live-traffic awareness and was previously always
  // preferred over it even once the real fetch had come back, which
  // meant "estimated time" never actually updated with real conditions
  // for any of the known airports. etaMinutes()'s flat 40km/h estimate
  // is the last resort for an airport outside fare.knownAirports before
  // any route has come back yet.
  int get _driveMinutes {
    if (_routedRoute != null) return _routedRoute!.minutes;
    final known = fare.matchKnownAirport(_airport?.name);
    if (known != null) return known.driveMinutes;
    return _straightKm > 0 ? fare_calc.etaMinutes(_straightKm) : 0;
  }

  // db/security-251 — looked up from the fetched tier list instead of the
  // old fixed qualityMultiplier map, so an admin-added tier prices
  // correctly here with no app update.
  double get _tierMultiplier {
    if (_quality == 'regular') return 1.0;
    for (final t in _tiers) {
      if (t.id == _quality) return t.multiplier;
    }
    return 1.0;
  }

  int _roundAndFloorFare(num raw) {
    final rounded = (raw / 50).ceil() * 50;
    return rounded < fare.airportMinFare ? fare.airportMinFare.round() : rounded;
  }

  /// The vehicle/distance fare alone, before any service-tier surcharge —
  /// what the trip would cost at the "regular" level.
  int get _baseFareOnly {
    if (_roadKm <= 0 || _selectedVehicle == null) return 0;
    final raw = fare.fareForVehicle(_roadKm, _selectedVehicle!.category, _selectedYear);
    return _roundAndFloorFare(raw);
  }

  int get _baseFare {
    if (_roadKm <= 0 || _selectedVehicle == null) return 0;
    final raw = fare.fareForVehicle(_roadKm, _selectedVehicle!.category, _selectedYear);
    return _roundAndFloorFare(raw * _tierMultiplier);
  }

  /// The tier surcharge alone (computed as a difference of the two already-
  /// rounded amounts above, not a separately-rounded percentage, so
  /// base + service always sums to exactly the same total shown below).
  int get _servicePrice => _quality == 'regular' ? 0 : (_baseFare - _baseFareOnly);

  int get _extraBagsFee {
    final info = fare.vehicleCategoryInfo[_category];
    final freeBags = info?.freeBags ?? 2;
    final extra = _bags - freeBags;
    return extra > 0 ? extra * fare.extraBagFee : 0;
  }

  int get _companionsFee => _companions * fare.companionFee;
  int get _waitPickupFee => fare.waitPickupFeeFor(_waitPickupMin);
  int get _waitAirportFee => _direction == 'arrival' ? 0 : fare.waitAirportFeeFor(_waitAirportMin);

  int get _total => _baseFare + _extraBagsFee + _companionsFee + _waitPickupFee + _waitAirportFee;

  void _onCategoryChanged(String cat) {
    setState(() {
      _category = cat;
      final inCategory = _vehicles.where((v) => v.category == cat).toList();
      _selectedVehicle = inCategory.isNotEmpty ? inCategory.first : null;
      _selectedYear = _selectedVehicle?.yearTo ?? DateTime.now().year;
    });
  }

  Future<void> _pickFlightTime() async {
    final now = DateTime.now();
    final date = await showDatePicker(
      context: context,
      initialDate: now.add(const Duration(hours: 2)),
      firstDate: now,
      lastDate: now.add(const Duration(days: 365)),
    );
    if (date == null || !mounted) return;
    final time = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(now.add(const Duration(hours: 2))));
    if (time == null) return;
    setState(() => _flightTime = DateTime(date.year, date.month, date.day, time.hour, time.minute));
  }

  /// db/security-215 — photo only in this first version (camera or
  /// gallery); a PDF e-ticket attachment was part of the original
  /// proposal but needs its own in-app viewer to keep the same "view
  /// only, no save/share" guarantee the image viewer gets for free from
  /// a plain Image widget — left for a follow-up if wanted.
  Future<void> _pickTicketPhoto(ImageSource source) async {
    final shot = await _ticketPicker.pickImage(source: source, imageQuality: 85);
    if (shot == null || !mounted) return;
    final bytes = await shot.readAsBytes();
    setState(() {
      _ticketPhotoBytes = bytes;
      _ticketPhotoExt = shot.name.contains('.') ? shot.name.split('.').last.toLowerCase() : 'jpg';
    });
  }

  Future<void> _submit() async {
    setState(() => _error = null);

    if (!await ServiceControls.isActive('rides_airport')) {
      setState(() => _error = context.tr('airport_service_unavailable'));
      return;
    }

    final name = _nameCtrl.text.trim();
    final phone = normalizeEgyptianPhone(_phoneCtrl.text.trim());
    if (name.length < 2) {
      setState(() => _error = context.tr('airport_error_traveler_name'));
      return;
    }
    if (!isEgyptianMobile(phone)) {
      setState(() => _error = egPhoneError);
      return;
    }
    if (_from == null) {
      setState(() => _error = _direction == 'departure' ? context.tr('airport_error_pick_origin') : context.tr('airport_error_pick_destination'));
      return;
    }
    if (_airport == null) {
      setState(() => _error = context.tr('airport_error_pick_airport'));
      return;
    }
    if (_flightTime == null) {
      setState(() => _error = context.tr('airport_error_pick_flight_time'));
      return;
    }
    if (_selectedVehicle == null) {
      setState(() => _error = context.tr('airport_error_no_vehicles'));
      return;
    }

    // db/security-217/218 — same "server enforces it either way, this is
    // just a clear message instead of a raw database error" pattern as
    // ServiceControls above. Checks whichever point is the REAL pickup
    // for this direction — the airport for an arrival trip, matching
    // createAirportRide()'s own from/to swap — not always _from.
    final pickup = _direction == 'arrival' ? _airport! : _from!;
    if (!await ServiceArea.isWithinEgypt(pickup.lat, pickup.lng)) {
      setState(() => _error = context.tr('airport_pickup_outside_service_area'));
      return;
    }

    // Same duplicate-request guard as rides_screen.dart's _submit() — this
    // also inserts straight into `rides` (airport_repository.dart's
    // createAirportRide), with no idempotency key beyond its own id, so
    // it's exposed to the exact same risk: a connectivity drop making an
    // actually-successful booking look like it failed, and the traveler
    // tapping submit again creating a genuine second ride.
    final existingRide = await _rideRepo.findActiveRide(phone, asDriver: false);
    if (existingRide != null) {
      if (!mounted) return;
      final proceedAnyway = await _confirmProceedDespiteActiveRide(existingRide);
      if (!proceedAnyway) return;
    }

    setState(() => _submitting = true);

    // Same race as rides_screen.dart's _submit(): the background fetch
    // from _maybeRefreshRoute() (driven by build()) may not have come back
    // yet if the traveler filled the wizard quickly — wait for it here so
    // the distance/fare actually booked always matches the real route,
    // not the haversine × roadFactor estimate shown only while it's in
    // flight.
    if (_routedRoute == null) {
      // Same direction-aware point order as _maybeRefreshRoute — must
      // match, or the key below would look fetched-for-this-direction
      // when it was actually computed the other way around.
      final points = _direction == 'arrival' ? [_airport!, _from!] : [_from!, _airport!];
      final route = await _directionsService.fetchRoadRoute(points);
      if (mounted && route != null) {
        setState(() {
          _routedRoute = route;
          _routeFetchedFor = '${_from!.lat},${_from!.lng}|${_airport!.lat},${_airport!.lng}|$_direction';
        });
      }
    }
    if (!mounted) return;

    try {
      final directionLabel = _direction == 'departure' ? context.tr('airport_note_direction_departure') : context.tr('airport_note_direction_arrival');
      final tripLabel = _tripType == 'international' ? context.tr('airport_note_trip_international') : context.tr('airport_note_trip_domestic');
      final notes = [
        '${context.tr('airport_note_delivery_prefix')} — $directionLabel ($tripLabel)',
        '🚘 ${fare.categoryLabels[_category]} ${_selectedVehicle!.name} $_selectedYear',
        if (_quality != 'regular') '${context.tr('airport_note_requested_service')} ${fare.qualityLabels[_quality]}',
        if (_companions > 0) '${context.tr('airport_note_companions')} $_companions',
        if (_bags > 0) '${context.tr('airport_note_bags')} $_bags',
        if (_airlineCtrl.text.trim().isNotEmpty) '${context.tr('airport_note_airline')} ${_airlineCtrl.text.trim()}',
        if (_flightNoCtrl.text.trim().isNotEmpty) '${context.tr('airport_note_flight_no')} ${_flightNoCtrl.text.trim()}',
        if (_terminalCtrl.text.trim().isNotEmpty) '${context.tr('airport_note_terminal')} ${_terminalCtrl.text.trim()}',
        if (_flightCountryCtrl.text.trim().isNotEmpty) '${context.tr('airport_note_country')} ${_flightCountryCtrl.text.trim()}',
        if (_addressCtrl.text.trim().isNotEmpty) '${context.tr('airport_note_address_detail')} ${_addressCtrl.text.trim()}',
        '${context.tr('airport_note_time_prefix')} ${_direction == "departure" ? context.tr('airport_note_departure_time') : context.tr('airport_note_arrival_time')}: ${arDateTime(_flightTime!)}',
      ].join(' — ');

      final ride = await _repo.createAirportRide(
        customerPhone: phone,
        customerName: name,
        fromArea: _from!.name,
        fromLat: _from!.lat,
        fromLng: _from!.lng,
        airportName: _airport!.name,
        airportLat: _airport!.lat,
        airportLng: _airport!.lng,
        distanceKm: _roadKm,
        fare: _total,
        etaMinutes: _driveMinutes,
        passengers: _passengers,
        vehicleYear: _selectedYear,
        vehicleCategory: _selectedVehicle!.category,
        qualityTier: _quality,
        notes: notes,
        flightTime: _flightTime!,
        direction: _direction,
        tripType: _tripType,
        // db/security-216 — saved directly now, not only embedded in
        // `notes`, so the driver gets a guaranteed labeled flight-details
        // block instead of depending on parsing that string.
        airlineName: _airlineCtrl.text.trim(),
        flightNumber: _flightNoCtrl.text.trim(),
        terminal: _terminalCtrl.text.trim(),
        flightCountry: _flightCountryCtrl.text.trim(),
        payment: _payment,
      );

      if (!mounted) return;
      if (ride == null || ride['id'] == null) {
        setState(() {
          _submitting = false;
          _error = context.tr('airport_error_submit_failed');
        });
        return;
      }

      // db/security-215 — best-effort, after the booking itself already
      // succeeded: the ride is the important part, a failed ticket photo
      // upload here is told to no one and never blocks the confirmation
      // screen from opening.
      if (_ticketPhotoBytes != null) {
        unawaited(_repo.attachTicketPhoto(
          rideId: ride['id'].toString(),
          customerPhone: phone,
          ticketPhotoBytes: _ticketPhotoBytes!,
          ticketPhotoExt: _ticketPhotoExt,
        ));
      }

      Navigator.of(context).pushReplacement(MaterialPageRoute(
        builder: (_) => AirportBookingConfirmationScreen(
          rideId: ride['id'].toString(),
          direction: _direction,
          tripType: _tripType,
          flightTime: _flightTime!,
          driveMinutes: _driveMinutes,
          fromName: _from!.name,
          airportName: _airport!.name,
          address: _addressCtrl.text.trim(),
          vehicleLabel: '${_selectedVehicle!.name} $_selectedYear',
          qualityLabel: _quality == 'regular' ? '' : (fare.qualityLabels[_quality] ?? ''),
          passengers: _passengers,
          companions: _companions,
          bags: _bags,
          airline: _airlineCtrl.text.trim(),
          flightNo: _flightNoCtrl.text.trim(),
          terminal: _terminalCtrl.text.trim(),
          flightCountry: _flightCountryCtrl.text.trim(),
          baseFare: _baseFare,
          extraBagsFee: _extraBagsFee,
          companionsFee: _companionsFee,
          waitPickupFee: _waitPickupFee,
          waitAirportFee: _waitAirportFee,
          total: _total,
        ),
      ));
    } catch (e) {
      if (!mounted) return;
      // db/security-218's trigger is the real enforcement — the
      // ServiceArea.isWithinEgypt() check above only fails open on a
      // network hiccup, so this is the rare backstop for that case.
      setState(() {
        _submitting = false;
        _error = isConnectivityError(e)
            ? context.tr('network_error_friendly')
            : e.toString().contains('pickup_outside_service_area')
                ? context.tr('airport_pickup_outside_service_area')
                : '${context.tr('airport_error_submit_failed_prefix')} $e';
      });
    }
  }

  /// Same dialog as rides_screen.dart's — see its doc comment for why. Any
  /// outcome other than the explicit "create a new one anyway" tap is
  /// treated as "go look at the existing ride" rather than silent
  /// permission to create a second one.
  Future<bool> _confirmProceedDespiteActiveRide(Map<String, dynamic> existingRide) async {
    final createNew = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: Text(context.tr('rides_active_ride_found_title')),
        content: Text(context.tr('rides_active_ride_found_body')),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(context.tr('rides_active_ride_view_button')),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(context.tr('rides_active_ride_new_button'), style: const TextStyle(color: AppColors.error)),
          ),
        ],
      ),
    );
    if (createNew == true) return true;
    final existingId = existingRide['id']?.toString();
    if (mounted && existingId != null) {
      Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => RideTrackingScreen(rideId: existingId)),
      );
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    if (_from != null && _airport != null) _maybeRefreshRoute();
    return Scaffold(
      backgroundColor: context.mutedSurface,
      body: SafeArea(
        child: Column(
          children: [
            BrandedHeader(title: context.tr('airport_app_bar_title')),
            _stepProgressBar(),
            Expanded(
              child: SingleChildScrollView(
                controller: _scrollController,
                padding: const EdgeInsets.all(16),
                child: _stepContent(),
              ),
            ),
            _stepNavBar(),
          ],
        ),
      ),
    );
  }

  /// Row of dots-with-labels across the top — filled/checked once passed,
  /// outlined for the current step, plain for what's ahead. Tapping a
  /// completed step jumps back to it directly.
  Widget _stepProgressBar() {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      decoration: BoxDecoration(color: context.surfaceColor, border: Border(bottom: BorderSide(color: context.borderColor))),
      child: Row(
        children: [
          for (var i = 0; i < _stepTitleKeys.length; i++) ...[
            Expanded(
              child: GestureDetector(
                onTap: i < _currentStep ? () => _goToStep(i) : null,
                child: Column(
                  children: [
                    Container(
                      width: 26,
                      height: 26,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: i <= _currentStep ? AppColors.primary : context.surfaceColor,
                        border: Border.all(color: i <= _currentStep ? AppColors.primary : const Color(0xFFCBD5D3), width: 1.6),
                      ),
                      child: i < _currentStep
                          ? const Icon(Icons.check, size: 15, color: Colors.white)
                          : Text('${i + 1}', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w900, color: i == _currentStep ? Colors.white : AppColors.textFaint)),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      context.tr(_stepTitleKeys[i]),
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 9, fontWeight: FontWeight.w700, color: i == _currentStep ? AppColors.primaryDark : AppColors.textFaint),
                    ),
                  ],
                ),
              ),
            ),
            if (i < _stepTitleKeys.length - 1)
              Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: Container(width: 12, height: 1.6, color: i < _currentStep ? AppColors.primary : context.borderColor),
              ),
          ],
        ],
      ),
    );
  }

  Widget _stepNavBar() {
    final isLast = _currentStep == _stepTitleKeys.length - 1;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(color: context.surfaceColor, border: Border(top: BorderSide(color: context.borderColor))),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(color: const Color(0xFFFEF2F2), border: Border.all(color: const Color(0xFFFCA5A5)), borderRadius: BorderRadius.circular(10)),
                  child: Text(_error!, style: const TextStyle(color: AppColors.error, fontSize: 13)),
                ),
              ),
            Row(
              children: [
                if (_currentStep > 0)
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _submitting ? null : _prevStep,
                      style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14)),
                      child: Text(context.tr('airport_nav_back')),
                    ),
                  ),
                if (_currentStep > 0) const SizedBox(width: 10),
                Expanded(
                  flex: 2,
                  child: ElevatedButton(
                    onPressed: _submitting ? null : (isLast ? _submit : _nextStep),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: isLast ? AppColors.accent : null,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                    child: _submitting
                        ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                        : Text(isLast ? context.tr('airport_nav_confirm') : context.tr('airport_nav_next')),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _stepContent() {
    final catInfo = fare.vehicleCategoryInfo[_category];
    final maxTravelers = catInfo?.maxTravelers ?? 3;
    final maxBags = catInfo?.maxBags ?? 2;

    switch (_currentStep) {
      case 0:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _sectionTitle('1', context.tr('airport_section_trip_direction')),
            _sectionCard([
              _radioRow(context.tr('airport_section_trip_direction'), _direction, {
                'departure': context.tr('airport_direction_departure'),
                'arrival': context.tr('airport_direction_arrival'),
              }, (v) => setState(() => _direction = v)),
            ]),
            const SizedBox(height: 10),
            _sectionCard([
              _radioRow(context.tr('airport_trip_type_label'), _tripType, {
                'international': context.tr('airport_trip_type_international'),
                'domestic': context.tr('airport_trip_type_domestic'),
              }, (v) => setState(() => _tripType = v)),
              const SizedBox(height: 8),
              Text(
                _tripType == 'international'
                    ? context.tr('airport_trip_type_info_international')
                    : context.tr('airport_trip_type_info_domestic'),
                style: const TextStyle(fontSize: 11, color: AppColors.primaryDark, fontWeight: FontWeight.w600),
              ),
            ]),
          ],
        );

      case 1:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _sectionTitle('2', context.tr('airport_section_vehicle')),
            _sectionCard([
              if (_loadingVehicles)
                const Center(child: Padding(padding: EdgeInsets.all(12), child: CircularProgressIndicator()))
              else if (_vehicles.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(context.tr('airport_no_vehicles'), style: const TextStyle(color: AppColors.error, fontSize: 12)),
                )
              else ...[
                for (final cat in fare.vehicleCategoryInfo.keys.where((cat) => _vehicles.any((v) => v.category == cat)))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: _VehicleCategoryCard(
                      info: fare.vehicleCategoryInfo[cat]!,
                      label: fare.categoryLabels[cat]!.replaceAll(RegExp(r'^[^ ]+ '), ''),
                      selected: _category == cat,
                      mostPopular: cat == 'sedan',
                      estimatedFare: _roadKm > 0
                          ? fare.fareForVehicle(_roadKm, cat, _vehicles.firstWhere((v) => v.category == cat).yearTo)
                          : null,
                      onTap: () => _onCategoryChanged(cat),
                    ),
                  ),
                const SizedBox(height: 10),
                DropdownButtonFormField<fare.RegisteredVehicle>(
                  initialValue: _selectedVehicle,
                  decoration: InputDecoration(labelText: context.tr('airport_make_model_label'), prefixIcon: const Icon(Icons.directions_car_outlined)),
                  items: _vehicles
                      .where((v) => v.category == _category)
                      .map((v) => DropdownMenuItem(value: v, child: Text(v.name)))
                      .toList(),
                  onChanged: (v) {
                    if (v == null) return;
                    setState(() {
                      _selectedVehicle = v;
                      _selectedYear = v.yearTo;
                    });
                  },
                ),
                const SizedBox(height: 10),
                if (_selectedVehicle != null)
                  DropdownButtonFormField<int>(
                    initialValue: _selectedYear,
                    decoration: InputDecoration(labelText: context.tr('airport_year_label'), prefixIcon: const Icon(Icons.calendar_today_outlined)),
                    items: [for (var y = _selectedVehicle!.yearTo; y >= _selectedVehicle!.yearFrom; y--) y]
                        .map((y) => DropdownMenuItem(value: y, child: Text('$y')))
                        .toList(),
                    onChanged: (y) => setState(() => _selectedYear = y ?? _selectedYear),
                  ),
                const SizedBox(height: 14),
                Text(context.tr('airport_service_level_label'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    SelectablePill(
                      label: '${fare.qualityLabels['regular']}',
                      selected: _quality == 'regular',
                      onTap: () => setState(() => _quality = 'regular'),
                    ),
                    for (final t in _tiers)
                      SelectablePill(
                        label: '${t.icon} ${LocaleController.locale.value.languageCode == 'ar' ? t.labelAr : t.labelEn}'
                            ' (+${t.pricePct.round()}%)',
                        selected: _quality == t.id,
                        onTap: () => setState(() => _quality = t.id),
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                Text(context.tr('rides_section_service_payment'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    SelectablePill(
                      label: context.tr('rides_payment_cash'),
                      selected: _payment == 'cash',
                      onTap: () => setState(() => _payment = 'cash'),
                      icon: paymentMethodIcon('cash'),
                      iconColor: paymentMethodColor('cash'),
                    ),
                    // db/security-233 — the driver's own wallet number only
                    // shows once one actually accepts (ride_tracking_screen.dart).
                    SelectablePill(
                      label: context.tr('rides_payment_wallet'),
                      selected: _payment == 'wallet',
                      onTap: () => setState(() => _payment = 'wallet'),
                      icon: paymentMethodIcon('wallet'),
                      iconColor: paymentMethodColor('wallet'),
                    ),
                  ],
                ),
              ],
            ]),
          ],
        );

      case 2:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _sectionTitle('3', context.tr('airport_section_route')),
            if (_airport != null) ...[
              _AirportBanner(airportName: _airport!.name),
              const SizedBox(height: 12),
            ],
            _sectionCard([
              // Field ORDER follows the real departure→destination flow,
              // not just the label text: for an arrival ("Return to
              // Egypt") trip the customer is picked up AT the airport, so
              // the airport field is shown first (as the starting point)
              // and the home-address field second (as the destination) —
              // matching createAirportRide()'s from/to swap for
              // direction == 'arrival'. _from always holds the customer's
              // own address and _airport always holds the airport
              // regardless of this visual order.
              if (_direction == 'arrival') ...[
                AddressField(
                  label: context.tr('airport_airport_label_arrival'),
                  hint: context.tr('airport_airport_hint'),
                  placesTypes: 'airport',
                  confirmOnMap: false,
                  prefixIcon: Icons.flight_land,
                  initialValue: widget.initialAirport,
                  onSelected: (r) => setState(() => _airport = r),
                ),
                const SizedBox(height: 12),
                AddressField(
                  label: context.tr('airport_origin_label_arrival'),
                  hint: context.tr('airport_origin_hint'),
                  showLocationButton: true,
                  prefixIcon: Icons.trip_origin,
                  initialValue: widget.initialFrom,
                  onSelected: (r) => setState(() => _from = r),
                ),
              ] else ...[
                AddressField(
                  label: context.tr('airport_origin_label_departure'),
                  hint: context.tr('airport_origin_hint'),
                  showLocationButton: true,
                  prefixIcon: Icons.trip_origin,
                  initialValue: widget.initialFrom,
                  onSelected: (r) => setState(() => _from = r),
                ),
                const SizedBox(height: 12),
                AddressField(
                  label: context.tr('airport_airport_label_departure'),
                  hint: context.tr('airport_airport_hint'),
                  placesTypes: 'airport',
                  confirmOnMap: false,
                  prefixIcon: Icons.flight_takeoff,
                  initialValue: widget.initialAirport,
                  onSelected: (r) => setState(() => _airport = r),
                ),
              ],
              const SizedBox(height: 12),
              TextField(
                controller: _addressCtrl,
                maxLines: 2,
                decoration: InputDecoration(
                  labelText: context.tr('airport_pickup_address_label'),
                  hintText: context.tr('airport_pickup_address_hint'),
                  prefixIcon: const Icon(Icons.home_outlined),
                ),
              ),
              const SizedBox(height: 12),
              InkWell(
                onTap: _pickFlightTime,
                child: InputDecorator(
                  decoration: InputDecoration(
                    labelText: _direction == 'departure' ? context.tr('airport_flight_datetime_departure') : context.tr('airport_flight_datetime_arrival'),
                    prefixIcon: const Icon(Icons.event_outlined),
                  ),
                  child: Text(
                    _flightTime == null ? context.tr('airport_choose_datetime') : arDateTime(_flightTime!),
                    style: TextStyle(color: _flightTime == null ? AppColors.textFaint : Colors.black87),
                  ),
                ),
              ),
            ]),
          ],
        );

      case 3:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _sectionTitle('4', context.tr('airport_section_passengers_bags')),
            _StepperCard(
              icon: Icons.person_outline,
              label: context.tr('airport_passenger_count_label'),
              value: _passengers,
              min: 1,
              max: maxTravelers,
              onChanged: (v) => setState(() => _passengers = v),
            ),
            const SizedBox(height: 10),
            _StepperCard(
              icon: Icons.group_outlined,
              label: context.tr('airport_companion_label'),
              sublabel: '${fare.companionFee} ${context.tr('airport_companion_fee_suffix')}',
              value: _companions,
              min: 0,
              max: 9,
              onChanged: (v) => setState(() => _companions = v),
            ),
            const SizedBox(height: 10),
            _StepperCard(
              icon: Icons.luggage_outlined,
              label: context.tr('airport_bags_label'),
              sublabel: context.tr('airport_bags_sublabel'),
              value: _bags,
              min: 0,
              max: maxBags,
              onChanged: (v) => setState(() => _bags = v),
            ),
            const SizedBox(height: 18),
            _sectionTitle('5', context.tr('airport_section_wait_times')),
            _sectionCard([
              DropdownButtonFormField<int>(
                initialValue: _waitPickupMin,
                decoration: InputDecoration(labelText: context.tr('airport_wait_pickup_label'), prefixIcon: const Icon(Icons.hourglass_empty)),
                items: [
                  DropdownMenuItem(value: 0, child: Text(context.tr('airport_wait_none'))),
                  DropdownMenuItem(value: 15, child: Text(context.tr('airport_wait_15_free'))),
                  DropdownMenuItem(value: 30, child: Text(context.tr('airport_wait_30_fee'))),
                  DropdownMenuItem(value: 45, child: Text(context.tr('airport_wait_45_fee'))),
                  DropdownMenuItem(value: 60, child: Text(context.tr('airport_wait_60_fee'))),
                ],
                onChanged: (v) => setState(() => _waitPickupMin = v ?? 0),
              ),
              if (_direction != 'arrival') ...[
                const SizedBox(height: 10),
                DropdownButtonFormField<int>(
                  initialValue: _waitAirportMin,
                  decoration: InputDecoration(labelText: context.tr('airport_wait_airport_label'), prefixIcon: const Icon(Icons.timer_outlined)),
                  items: [
                    DropdownMenuItem(value: 0, child: Text(context.tr('airport_wait_none'))),
                    DropdownMenuItem(value: 30, child: Text(context.tr('airport_wait_30_free'))),
                    DropdownMenuItem(value: 60, child: Text(context.tr('airport_wait_60_fee_airport'))),
                    DropdownMenuItem(value: 90, child: Text(context.tr('airport_wait_90_fee'))),
                  ],
                  onChanged: (v) => setState(() => _waitAirportMin = v ?? 0),
                ),
              ],
            ]),
          ],
        );

      case 4:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _sectionTitle('6', context.tr('airport_section_flight_info')),
            _sectionCard([
              TextField(controller: _airlineCtrl, decoration: InputDecoration(labelText: context.tr('airport_airline_label'), hintText: context.tr('airport_airline_hint'), prefixIcon: const Icon(Icons.airlines_outlined))),
              const SizedBox(height: 10),
              TextField(controller: _flightNoCtrl, decoration: InputDecoration(labelText: context.tr('airport_flight_no_label'), hintText: 'MS 712', prefixIcon: const Icon(Icons.confirmation_number_outlined))),
              const SizedBox(height: 10),
              TextField(controller: _terminalCtrl, decoration: InputDecoration(labelText: context.tr('airport_terminal_label'), hintText: context.tr('airport_terminal_hint'), prefixIcon: const Icon(Icons.holiday_village_outlined))),
              const SizedBox(height: 10),
              TextField(
                controller: _flightCountryCtrl,
                decoration: InputDecoration(
                  labelText: _direction == 'departure' ? context.tr('airport_country_label_departure') : context.tr('airport_country_label_arrival'),
                  hintText: context.tr('airport_country_hint'),
                  prefixIcon: const Icon(Icons.public_outlined),
                ),
              ),
              const SizedBox(height: 14),
              // db/security-215 — attaching the ticket photo itself is
              // entirely optional and never blocks booking; shown to the
              // assigned driver only, in-app, with no download/share
              // option (see TicketViewerScreen).
              Text(context.tr('airport_ticket_photo_label'), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: AppColors.textFaint)),
              const SizedBox(height: 6),
              if (_ticketPhotoBytes != null)
                Stack(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: Image.memory(_ticketPhotoBytes!, height: 140, width: double.infinity, fit: BoxFit.cover),
                    ),
                    Positioned(
                      top: 6,
                      left: 6,
                      child: GestureDetector(
                        onTap: () => setState(() {
                          _ticketPhotoBytes = null;
                          _ticketPhotoExt = null;
                        }),
                        child: Container(
                          padding: const EdgeInsets.all(4),
                          decoration: const BoxDecoration(color: Colors.black54, shape: BoxShape.circle),
                          child: const Icon(Icons.close, color: Colors.white, size: 16),
                        ),
                      ),
                    ),
                  ],
                )
              else
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () => _pickTicketPhoto(ImageSource.camera),
                        icon: const Icon(Icons.camera_alt_outlined, size: 18),
                        label: Text(context.tr('airport_ticket_photo_camera')),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () => _pickTicketPhoto(ImageSource.gallery),
                        icon: const Icon(Icons.image_outlined, size: 18),
                        label: Text(context.tr('airport_ticket_photo_gallery')),
                      ),
                    ),
                  ],
                ),
            ]),
            const SizedBox(height: 18),
            _sectionTitle('7', context.tr('airport_section_traveler_info')),
            _sectionCard([
              TextField(controller: _nameCtrl, decoration: InputDecoration(labelText: context.tr('airport_traveler_name_label'), prefixIcon: const Icon(Icons.person_outline))),
              const SizedBox(height: 10),
              TextField(
                controller: _phoneCtrl,
                keyboardType: TextInputType.phone,
                textDirection: TextDirection.ltr,
                decoration: InputDecoration(labelText: context.tr('airport_phone_label'), hintText: '01xxxxxxxxx', prefixIcon: const Icon(Icons.phone_outlined)),
              ),
            ]),
          ],
        );

      default:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _sectionTitle('8', context.tr('airport_section_confirm')),
            if (_roadKm > 0 && _flightTime != null)
              _tripSummaryCard()
            else
              Text(context.tr('airport_confirm_step_missing'), style: const TextStyle(fontSize: 11, color: AppColors.textFaint), textAlign: TextAlign.center),
          ],
        );
    }
  }

  /// Matches airport.astro's "رحلتك" sidebar: route header, live timeline,
  /// price breakdown table, total — confirm button and error box now live
  /// in the fixed _stepNavBar() instead of scrolling with this card, same
  /// as every other step's رجوع/التالي bar, so this whole step fits one
  /// screen without needing to scroll to reach the confirm action.
  Widget _tripSummaryCard() {
    final steps = fare.buildTimeline(
      direction: _direction,
      tripType: _tripType,
      flightTime: _flightTime!,
      driveMinutes: _driveMinutes,
    );
    final vehicleLabel = _selectedVehicle != null ? '${_selectedVehicle!.name} $_selectedYear' : '—';

    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      decoration: BoxDecoration(
        color: context.surfaceColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: context.borderColor),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: const BoxDecoration(gradient: LinearGradient(colors: [AppColors.primaryDark, AppColors.primary])),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(context.tr('airport_trip_summary_title'), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 14)),
                const SizedBox(height: 3),
                Text(
                  // Same from ← to convention used everywhere else (e.g.
                  // airport_ride_detail_screen.dart) — matches
                  // createAirportRide()'s actual from/to swap for
                  // direction == 'arrival', not always _from first.
                  _direction == 'arrival'
                      ? '${_airport?.name ?? "—"} ← ${_from?.name ?? "—"}'
                      : '${_from?.name ?? "—"} ← ${_airport?.name ?? "—"}',
                  style: const TextStyle(color: Colors.white70, fontSize: 11),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < steps.length; i++) _timelineRow(steps[i], isLast: i == steps.length - 1),
                const Divider(height: 16),
                _fareLine(context.tr('airport_fare_distance'), '${_roadKm.toStringAsFixed(0)} كم', isText: true),
                _fareLine(context.tr('airport_fare_vehicle'), vehicleLabel, isText: true),
                if (_extraBagsFee > 0) _fareLine(context.tr('airport_fare_extra_bags'), '$_extraBagsFee ج.م', isText: true),
                if (_companionsFee > 0) _fareLine(context.tr('airport_fare_companions'), '$_companionsFee ج.م', isText: true),
                if (_waitPickupFee > 0) _fareLine(context.tr('airport_fare_wait_pickup'), '$_waitPickupFee ج.م', isText: true),
                if (_waitAirportFee > 0) _fareLine(context.tr('airport_fare_wait_airport'), '$_waitAirportFee ج.م', isText: true),
                if (_quality != 'regular') ...[
                  const Divider(height: 16),
                  _fareLine(context.tr('airport_fare_base_label'), '$_baseFareOnly ج.م', isText: true),
                  _fareLine(context.tr('airport_fare_service_label'), '$_servicePrice ج.م', isText: true),
                ],
                const Divider(height: 16),
                _fareLine(context.tr('airport_fare_total'), '$_total ج.م', bold: true),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _timelineRow(fare.TimelineStep step, {required bool isLast}) {
    final timeStr = arTime(step.time);
    final dateStr = '${_weekday(step.time.weekday)} ${step.time.day} ${_month(step.time.month)}';
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Column(
            children: [
              Container(
                width: 22,
                height: 22,
                decoration: const BoxDecoration(color: AppColors.primary, shape: BoxShape.circle),
                alignment: Alignment.center,
                child: Text(step.icon, style: const TextStyle(fontSize: 11)),
              ),
              if (!isLast) Expanded(child: Container(width: 1.5, color: const Color(0xFFE5E7EB))),
            ],
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(step.label, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12)),
                  Text('$dateStr ${context.tr('airport_timeline_at')} $timeStr', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 13, color: AppColors.primary)),
                  if (step.sub.isNotEmpty)
                    Text(step.sub, style: const TextStyle(fontSize: 10, color: AppColors.textFaint)),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  static const _weekdayKeys = [
    'airport_weekday_mon', 'airport_weekday_tue', 'airport_weekday_wed', 'airport_weekday_thu',
    'airport_weekday_fri', 'airport_weekday_sat', 'airport_weekday_sun',
  ];
  static const _monthKeys = [
    'airport_month_jan', 'airport_month_feb', 'airport_month_mar', 'airport_month_apr',
    'airport_month_may', 'airport_month_jun', 'airport_month_jul', 'airport_month_aug',
    'airport_month_sep', 'airport_month_oct', 'airport_month_nov', 'airport_month_dec',
  ];
  String _weekday(int w) => context.tr(_weekdayKeys[w - 1]);
  String _month(int m) => context.tr(_monthKeys[m - 1]);

  Widget _fareLine(String label, String value, {bool bold = false, bool isText = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: TextStyle(fontSize: bold ? 14 : 12, fontWeight: bold ? FontWeight.w900 : FontWeight.w600, color: AppColors.textFaint)),
          Text(value, style: TextStyle(fontSize: bold ? 16 : 12, fontWeight: FontWeight.w900, color: bold ? AppColors.success : Colors.black87)),
        ],
      ),
    );
  }

  /// Groups a numbered section's fields into one tinted card instead of a
  /// flat list separated by dividers — same card language as the rest of
  /// the app's screens.
  // White + thin border instead of a solid teal fill — was the one thing
  // still visibly unchanged after the vehicle-card redesign below (every
  // section on this screen sat inside a solid green-tinted box, which read
  // as the "same as before" even once the card contents were reworked).
  Widget _sectionCard(List<Widget> children) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: context.surfaceColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: context.borderColor),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
    );
  }

  Widget _sectionTitle(String number, String title) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          CircleAvatar(radius: 12, backgroundColor: AppColors.primary, child: Text(number, style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w900))),
          const SizedBox(width: 8),
          Text(title, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14)),
        ],
      ),
    );
  }

  Widget _radioRow(String label, String value, Map<String, String> options, ValueChanged<String> onChanged) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: AppColors.primaryDark)),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: options.entries
              .map((e) => SelectablePill(label: e.value, selected: value == e.key, onTap: () => onChanged(e.key)))
              .toList(),
        ),
      ],
    );
  }

}

/// Confirms the picked airport at a glance — the reference mockup used a
/// full photo banner; wslha has no real per-airport photo library, so this
/// keeps the same "you're booking to/from X" reassurance with an icon
/// badge on brand instead of borrowing a stock photo.
class _AirportBanner extends StatelessWidget {
  final String airportName;
  const _AirportBanner({required this.airportName});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: const LinearGradient(colors: [AppColors.primaryDark, AppColors.primary]),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Row(
        children: [
          Container(
            width: 48,
            height: 48,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.18), shape: BoxShape.circle),
            child: const Icon(Icons.flight_takeoff, color: Colors.white, size: 24),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(airportName, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 15), maxLines: 1, overflow: TextOverflow.ellipsis),
                const SizedBox(height: 2),
                Text(context.tr('airport_banner_choose_details'), style: const TextStyle(color: Colors.white70, fontSize: 11.5)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// One field, one card — mirrors the reference mockup's passenger/luggage
/// steppers (icon badge + label + -/value/+ row) instead of stacking three
/// stepper rows inside a single shared card.
class _StepperCard extends StatelessWidget {
  final IconData icon;
  final String label;
  final String? sublabel;
  final int value;
  final int min;
  final int max;
  final ValueChanged<int> onChanged;
  const _StepperCard({
    required this.icon,
    required this.label,
    this.sublabel,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: context.surfaceColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: context.borderColor),
      ),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            alignment: Alignment.center,
            decoration: const BoxDecoration(color: AppColors.primaryLight, shape: BoxShape.circle),
            child: Icon(icon, color: AppColors.primaryDark, size: 20),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                if (sublabel != null) Text(sublabel!, style: const TextStyle(fontSize: 11, color: AppColors.textFaint)),
              ],
            ),
          ),
          IconButton(onPressed: value > min ? () => onChanged(value - 1) : null, icon: const Icon(Icons.remove_circle_outline)),
          Text('$value', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 16)),
          IconButton(onPressed: value < max ? () => onChanged(value + 1) : null, icon: const Icon(Icons.add_circle_outline)),
        ],
      ),
    );
  }
}

/// Vehicle-category picker card — a fresh layout (icon badge, capacity
/// pills, live price, "الأكثر طلبًا" tag) rather than just adding fields to
/// the old chip shape, while staying on the app's own teal/gold identity
/// instead of borrowing the reference mockup's navy palette.
class _VehicleCategoryCard extends StatelessWidget {
  final fare.VehicleCategoryInfo info;
  final String label;
  final bool selected;
  final bool mostPopular;
  final int? estimatedFare;
  final VoidCallback onTap;
  const _VehicleCategoryCard({
    required this.info,
    required this.label,
    required this.selected,
    required this.mostPopular,
    required this.estimatedFare,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: context.surfaceColor,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: selected ? AppColors.primary : context.borderColor, width: selected ? 2 : 1),
            boxShadow: selected
                ? [BoxShadow(color: AppColors.primary.withValues(alpha: 0.14), blurRadius: 14, offset: const Offset(0, 4))]
                : null,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 52,
                height: 52,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: selected ? AppColors.primary : AppColors.primaryLight,
                  shape: BoxShape.circle,
                ),
                child: Text(info.icon, style: const TextStyle(fontSize: 26)),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(label, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15)),
                        if (mostPopular) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(color: AppColors.success.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(20)),
                            child: Text(context.tr('airport_most_popular_tag'), style: const TextStyle(fontSize: 9.5, fontWeight: FontWeight.w800, color: AppColors.success)),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(info.desc, style: const TextStyle(fontSize: 11.5, color: AppColors.textFaint)),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        _capacityPill(Icons.person_outline, '${info.maxTravelers}'),
                        const SizedBox(width: 6),
                        _capacityPill(Icons.luggage_outlined, '${info.maxBags}'),
                      ],
                    ),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Container(
                    width: 24,
                    height: 24,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: selected ? AppColors.primary : Colors.transparent,
                      border: Border.all(color: selected ? AppColors.primary : const Color(0xFFCBD5D3), width: 1.6),
                    ),
                    child: selected ? const Icon(Icons.check, size: 15, color: Colors.white) : null,
                  ),
                  if (estimatedFare != null) ...[
                    const SizedBox(height: 10),
                    Text('$estimatedFare ج.م', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14, color: AppColors.primaryDark)),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _capacityPill(IconData icon, String value) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(color: const Color(0xFFF3F5F4), borderRadius: BorderRadius.circular(20)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: AppColors.textFaint),
          const SizedBox(width: 3),
          Text(value, style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }
}
