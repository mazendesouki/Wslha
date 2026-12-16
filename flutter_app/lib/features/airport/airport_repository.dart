import 'dart:typed_data';
import 'package:http/http.dart' as http;
import '../../core/api_session.dart';
import '../../core/image_upload_helper.dart';
import '../../core/supabase_client.dart';
import 'airport_fare.dart';

/// Same driver_applications lookup rides.astro/airport.astro use — only
/// approved drivers' real vehicles are offered, not a static catalog.
class AirportRepository {
  Future<List<RegisteredVehicle>> fetchRegisteredVehicles() async {
    // 15s timeout — see error_messages.dart's withConnectivityRetry doc
    // comment for why: airport_screen.dart's _loadingVehicles spinner never
    // leaves its loading state otherwise if this hangs instead of erroring.
    final rows = await sb.rpc('get_available_driver_vehicles').timeout(const Duration(seconds: 15)) as List;

    final byKey = <String, RegisteredVehicle>{};
    for (final r in rows) {
      final cat = r['vehicle_category'] as String?;
      final name = (r['vehicle_model'] as String?)?.trim();
      if (cat == null || name == null || name.isEmpty || !vehicleCategoryInfo.containsKey(cat)) continue;
      final rawYear = r['vehicle_year'];
      final year = (rawYear is num ? rawYear.toInt() : int.tryParse('$rawYear')) ?? DateTime.now().year;
      final key = '$cat|$name';
      final existing = byKey[key];
      if (existing != null) {
        byKey[key] = RegisteredVehicle(
          id: key,
          category: cat,
          name: name,
          yearFrom: existing.yearFrom < year ? existing.yearFrom : year,
          yearTo: existing.yearTo > year ? existing.yearTo : year,
        );
      } else {
        byKey[key] = RegisteredVehicle(id: key, category: cat, name: name, yearFrom: year, yearTo: year);
      }
    }
    return byKey.values.toList();
  }

  /// Same `rides` table + ride_type='airport' airport.astro writes to.
  /// flightTime/direction/tripType are also persisted as real columns (see
  /// db/security-32-airport-flight-time.sql) — previously only embedded as
  /// text inside `notes`, which made a countdown/reminder impossible to
  /// rebuild once the booking screen closed.
  ///
  /// `fromArea`/`fromLat`/`fromLng` are always the CUSTOMER's address and
  /// `airportName`/`airportLat`/`airportLng` are always the airport — the
  /// caller (airport_screen.dart) never has to know which one is the real
  /// pickup point. This function decides that from `direction`: for a
  /// 'departure' trip the customer is picked up at home and dropped at
  /// the airport (rides.from_* = customer, rides.to_* = airport, as
  /// before); for an 'arrival' trip ("Return to Egypt") the customer is
  /// physically AT the airport already and needs to be picked up there
  /// and driven home, so rides.from_*/to_* are swapped. Previously this
  /// swap never happened — every airport ride, regardless of direction,
  /// was stored with the customer's address as the pickup and the
  /// airport as the destination, which is backwards for an arrival trip
  /// (the driver would be dispatched to the customer's home instead of
  /// the airport for pickup). Confirmed via a live-data check before
  /// fixing this: zero 'arrival' rides have ever actually been created
  /// (only 22 real 'departure' rides exist), so this is a forward-only
  /// fix — there is no historical arrival-ride data to correct.
  Future<Map<String, dynamic>?> createAirportRide({
    required String customerPhone,
    required String customerName,
    required String fromArea,
    required double fromLat,
    required double fromLng,
    required String airportName,
    required double airportLat,
    required double airportLng,
    required double distanceKm,
    required int fare,
    required int etaMinutes,
    required int passengers,
    required int vehicleYear,
    required String vehicleCategory,
    required String qualityTier,
    required String notes,
    required DateTime flightTime,
    required String direction,
    required String tripType,
    // db/security-216 — these 4 were always typed by the customer
    // (_airlineCtrl/_flightNoCtrl/_terminalCtrl/_flightCountryCtrl) but
    // previously only got embedded as free-text lines inside `notes`,
    // mixed in with vehicle choice/companions/bags/pickup-address-detail
    // lines with no labels — reported (and confirmed against real ride
    // data) as not reliably/clearly visible to the driver. Now also
    // saved as their own columns so both driver screens can show a
    // guaranteed, clearly-labeled flight-details block instead of
    // depending on splitting/parsing the notes string.
    String? airlineName,
    String? flightNumber,
    String? terminal,
    String? flightCountry,
    // db/security-233 — 'cash' | 'wallet'. Was always hardcoded to 'cash'
    // (no payment picker existed for airport rides at all); the driver's
    // own wallet number only ever shows once one actually accepts
    // (ride_tracking_screen.dart), same as local/external rides.
    String payment = 'cash',
  }) async {
    final isArrival = direction == 'arrival';
    final row = await sb.from('rides').insert({
      'customer_phone': customerPhone,
      'customer_name': customerName,
      'from_area': isArrival ? airportName : fromArea,
      'from_lat': isArrival ? airportLat : fromLat,
      'from_lng': isArrival ? airportLng : fromLng,
      'to_area': isArrival ? fromArea : airportName,
      'to_lat': isArrival ? fromLat : airportLat,
      'to_lng': isArrival ? fromLng : airportLng,
      'distance_km': distanceKm,
      'fare': fare,
      'eta_minutes': etaMinutes,
      'passengers': passengers,
      'payment': payment,
      'vehicle_year': vehicleYear,
      'airport_vehicle_category': vehicleCategory,
      'airport_quality_tier': qualityTier,
      'notes': notes,
      'status': 'pending',
      'ride_type': 'airport',
      'flight_time': flightTime.toUtc().toIso8601String(),
      'airport_direction': direction,
      'airport_trip_type': tripType,
      if (airlineName != null && airlineName.isNotEmpty) 'airline_name': airlineName,
      if (flightNumber != null && flightNumber.isNotEmpty) 'flight_number': flightNumber,
      if (terminal != null && terminal.isNotEmpty) 'terminal': terminal,
      if (flightCountry != null && flightCountry.isNotEmpty) 'flight_country': flightCountry,
    }).select().single();
    return row;
  }

  /// db/security-215 — uploads a photo of the traveler's flight ticket to
  /// the PRIVATE `ride-tickets` bucket (no public URL ever exists for it,
  /// unlike driver/vehicle photos in the old `documents` bucket). Only
  /// the ride's own customer can attach one (set_ride_ticket_attachment
  /// checks that server-side). Called only AFTER createAirportRide()
  /// already has a real ride id to attach to — a failure here is
  /// non-fatal to the booking itself (the ride already exists; the
  /// traveler can be told the ticket photo didn't save without needing
  /// to redo the whole booking).
  ///
  /// flight_number/airline_name are set directly by createAirportRide()
  /// now (db/security-216) — this only ever uploads the photo itself,
  /// never re-sends those two (set_ride_ticket_attachment still accepts
  /// them for the RPC's own backward compatibility, always null from
  /// here, which its coalesce-based update treats as "leave unchanged").
  Future<bool> attachTicketPhoto({
    required String rideId,
    required String customerPhone,
    required Uint8List ticketPhotoBytes,
    String? ticketPhotoExt,
  }) async {
    final converted = await toWebpForUpload(ticketPhotoBytes, ticketPhotoExt ?? 'jpg');
    final path = 'rides/$rideId/ticket-${DateTime.now().millisecondsSinceEpoch}.${converted.fileExt}';
    try {
      final uploadRes = await http.post(
        Uri.parse('$supabaseUrl/storage/v1/object/ride-tickets/$path'),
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
      final result = await sb.rpc('set_ride_ticket_attachment', params: {
        'p_ride_id': rideId,
        'p_customer_phone': customerPhone,
        'p_ticket_attachment_path': path,
        'p_flight_number': null,
        'p_airline_name': null,
      });
      return result == true;
    } catch (_) {
      return false;
    }
  }

  /// db/security-215 — a short-lived (2 min) signed URL for the ride's
  /// ticket photo, or null if there is none / the caller isn't this
  /// ride's customer or assigned driver / there's no valid session token
  /// (this feature has no insecure direct-RPC fallback by design — a
  /// private document viewer requires real session auth, unlike the
  /// older phone-only RPCs this app still falls back to elsewhere).
  /// Fetched fresh every time the viewer screen opens rather than cached,
  /// so the link itself never outlives that one viewing.
  Future<String?> fetchTicketSignedUrl(String rideId) async {
    final data = await ApiSession.postJson('/api/rides/ticket-signed-url', {'rideId': rideId});
    final url = data?['url'];
    return url is String ? url : null;
  }
}
