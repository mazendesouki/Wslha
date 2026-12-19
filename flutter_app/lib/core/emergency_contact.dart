/// Lives in core (not features/safety) so core/sos_service.dart can depend
/// on the EmergencyContactsSource interface below without importing the
/// feature layer — see architecture-audit-2026-12-17.md §4/§6.1.
class EmergencyContact {
  final String id;
  final String name;
  final String phone;
  const EmergencyContact({required this.id, required this.name, required this.phone});

  factory EmergencyContact.fromRow(Map<String, dynamic> r) => EmergencyContact(
        id: r['id'] as String,
        name: r['contact_name'] as String,
        phone: r['contact_phone'] as String,
      );
}

/// Narrow interface SosService depends on instead of the concrete
/// features/safety/emergency_contacts_repository.dart, so core no longer
/// has a compile-time dependency on a feature module.
abstract class EmergencyContactsSource {
  Future<List<EmergencyContact>> list(String phone);
}
