import '../../core/supabase_client.dart';
import 'airport_fare.dart';

/// Same driver_applications lookup rides.astro/airport.astro use — only
/// approved drivers' real vehicles are offered, not a static catalog.
class AirportRepository {
  Future<List<RegisteredVehicle>> fetchRegisteredVehicles() async {
    final rows = await sb.rpc('get_available_driver_vehicles') as List;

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
      'payment': 'cash',
      'vehicle_year': vehicleYear,
      'airport_vehicle_category': vehicleCategory,
      'airport_quality_tier': qualityTier,
      'notes': notes,
      'status': 'pending',
      'ride_type': 'airport',
      'flight_time': flightTime.toUtc().toIso8601String(),
      'airport_direction': direction,
      'airport_trip_type': tripType,
    }).select().single();
    return row;
  }
}
