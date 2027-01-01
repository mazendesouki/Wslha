import 'package:flutter/material.dart';
import '../../core/i18n.dart';
import '../../core/session.dart';
import '../../core/theme.dart';
import '../../shared/widgets/branded_header.dart';
import '../../shared/widgets/logout_button.dart';
import '../../shared/widgets/sos_button.dart';
import '../safety/emergency_contacts_screen.dart';
import 'airport_ride_requests_screen.dart';
import 'driver_online_status.dart';
import 'driver_repository.dart';
import 'vehicle_service_screen.dart';

/// Slimmed down to just the services shortcuts after the order-reception
/// UI (online toggle, offers, active-job/queue/idle views) moved out into
/// its own DriverOrderReceptionScreen, reached via the center nav button in
/// driver_home_shell.dart. The small status card at the bottom mirrors
/// DriverOnlineStatus (a tiny cross-tab singleton, same pattern as
/// ActiveJobStore) so a driver landing on this tab still sees at a glance
/// whether they're receiving requests, with a direct way to get there.
class DriverHomeScreen extends StatefulWidget {
  final UserSession session;
  final void Function(int)? onNavigateTab;
  const DriverHomeScreen({
    super.key,
    required this.session,
    this.onNavigateTab,
  });

  @override
  State<DriverHomeScreen> createState() => _DriverHomeScreenState();
}

class _DriverHomeScreenState extends State<DriverHomeScreen> {
  final _repo = DriverRepository();
  String? _vehicleCategory;

  @override
  void initState() {
    super.initState();
    // Motorcycle/cargo drivers do delivery only — same gate the services
    // bar's airport card and the reception screen's negotiation badge use.
    _repo.fetchVehicleInfo(widget.session.phone).then((info) {
      if (mounted && info != null)
        setState(() => _vehicleCategory = info['vehicle_category'] as String?);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.mutedSurface,
      body: SafeArea(
        child: Column(
          children: [
            BrandedHeader(
              title: context.tr('driver_home_title'),
              trailing: const IconTheme(
                data: IconThemeData(color: Colors.white),
                child: LogoutButton(),
              ),
            ),
            Expanded(
              child: SafeArea(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _ServicesBar(
                        showAirport:
                            _vehicleCategory != 'motorcycle' &&
                            _vehicleCategory != 'cargo',
                        airportBadgeStream: _repo.watchOpenAirportRides(),
                        onMaintenance: () => Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => VehicleServiceScreen(
                              driverPhone: widget.session.phone,
                            ),
                          ),
                        ),
                        onEmergency: () =>
                            SosButton.trigger(context, role: 'driver'),
                        onAirport: () => Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => AirportRideRequestsScreen(
                              session: widget.session,
                            ),
                          ),
                        ),
                        onSafety: () => Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => const EmergencyContactsScreen(),
                          ),
                        ),
                        onDelivery: () => widget.onNavigateTab?.call(3),
                      ),
                      const SizedBox(height: 20),
                      _ReceptionStatusBanner(
                        onOpen: () => widget.onNavigateTab?.call(5),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The redesigned top services bar — 5 interactive cards in a horizontal
/// scroll (so it never overflows sideways on a narrow screen), replacing
/// the old bare AppBar icon buttons for Maintenance/Airport.
class _ServicesBar extends StatelessWidget {
  final bool showAirport;
  final Stream<List<Map<String, dynamic>>> airportBadgeStream;
  final VoidCallback onMaintenance;
  final VoidCallback onEmergency;
  final VoidCallback onAirport;
  final VoidCallback onSafety;
  final VoidCallback onDelivery;
  const _ServicesBar({
    required this.showAirport,
    required this.airportBadgeStream,
    required this.onMaintenance,
    required this.onEmergency,
    required this.onAirport,
    required this.onSafety,
    required this.onDelivery,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 84,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          _ServiceCard(
            emoji: '🔧',
            label: context.tr('driver_home_service_maintenance'),
            onTap: onMaintenance,
          ),
          _ServiceCard(
            emoji: '🆘',
            label: context.tr('driver_home_service_emergency'),
            color: AppColors.error,
            onTap: onEmergency,
          ),
          if (showAirport)
            StreamBuilder<List<Map<String, dynamic>>>(
              stream: airportBadgeStream,
              builder: (context, snap) {
                final count = (snap.data ?? [])
                    .where(
                      (r) =>
                          r['status'] == 'pending' &&
                          (r['driver_phone'] == null ||
                              (r['driver_phone'] as String).isEmpty),
                    )
                    .length;
                return _ServiceCard(
                  emoji: '✈️',
                  label: context.tr('driver_home_service_airport'),
                  badge: count,
                  onTap: onAirport,
                );
              },
            ),
          _ServiceCard(
            emoji: '🛡️',
            label: context.tr('driver_home_service_safety'),
            onTap: onSafety,
          ),
          _ServiceCard(
            emoji: '🛵',
            label: context.tr('driver_home_service_delivery'),
            onTap: onDelivery,
          ),
        ],
      ),
    );
  }
}

class _ServiceCard extends StatelessWidget {
  final String emoji;
  final String label;
  final Color? color;
  final int badge;
  final VoidCallback onTap;
  const _ServiceCard({
    required this.emoji,
    required this.label,
    this.color,
    this.badge = 0,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 10),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Container(
            width: 76,
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
            decoration: BoxDecoration(
              color: context.surfaceColor,
              border: Border.all(color: context.borderColor),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Text(emoji, style: TextStyle(fontSize: 22, color: color)),
                    if (badge > 0)
                      Positioned(
                        right: -8,
                        top: -4,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.error,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            '$badge',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 10,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  label,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  style: const TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Small reflection of the reception screen's connection state, so landing
/// on the (now services-only) home tab doesn't leave a driver wondering
/// whether they're still receiving requests — listens to DriverOnlineStatus
/// (set by DriverOrderReceptionScreen's toggle) rather than duplicating any
/// of that screen's own online/offline logic here.
class _ReceptionStatusBanner extends StatelessWidget {
  final VoidCallback onOpen;
  const _ReceptionStatusBanner({required this.onOpen});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: DriverOnlineStatus.instance,
      builder: (context, _) {
        final online = DriverOnlineStatus.instance.online;
        return Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: onOpen,
            child: Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: online ? const Color(0xFFF0FDF4) : context.surfaceColor,
                border: Border.all(
                  color: online
                      ? const Color(0xFF16A34A).withValues(alpha: 0.3)
                      : const Color(0xFFE5E7EB),
                ),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: online
                          ? const Color(0xFF16A34A)
                          : const Color(0xFFF3F4F6),
                      shape: BoxShape.circle,
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      online ? '🟢' : '⚪',
                      style: const TextStyle(fontSize: 16),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          online
                              ? context.tr('driver_home_status_online')
                              : context.tr('driver_home_status_offline'),
                          style: TextStyle(
                            fontWeight: FontWeight.w900,
                            fontSize: 14,
                            color: online
                                ? AppColors.success
                                : Colors.black87,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          context.tr('driver_reception_banner_hint'),
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: AppColors.textFaint,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Icon(
                    Icons.chevron_right,
                    color: AppColors.textFaint,
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
