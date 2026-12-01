import 'package:flutter/material.dart';
import '../../core/theme.dart';
import '../../shared/widgets/branded_header.dart';
import 'vehicle_service_form_screen.dart';
import 'vehicle_service_repository.dart';
import 'vehicle_service_shared.dart';

/// One tile in the grid below — either a specific periodic maintenance
/// catalog item (tapping it pre-selects that item inside the 'maintenance'
/// form) or one of the other top-level service types (fuel/tire/oil/
/// inspection/custom) that aren't individual catalog items.
class _ServiceTile {
  final String label;
  final IconData icon;
  final VoidCallback onTap;
  const _ServiceTile({required this.label, required this.icon, required this.onTap});
}

// Icons for the 12 periodic maintenance catalog items (db/security-142) —
// vehicleServiceTypeIcons only covers the 6 top-level types, not these.
const Map<String, IconData> _maintenanceItemIcons = {
  'oil_filter': Icons.oil_barrel,
  'air_filter': Icons.air,
  'fuel_filter': Icons.local_gas_station,
  'spark_plugs': Icons.bolt,
  'brake_pads': Icons.album,
  'brake_fluid': Icons.water_drop,
  'timing_belt': Icons.settings,
  'battery': Icons.battery_full,
  'coolant': Icons.ac_unit,
  'transmission_fluid': Icons.settings_suggest,
  'shock_absorbers': Icons.height,
  'ac_filter': Icons.wind_power,
};

/// Step 1 of the "سجّل عملية" flow — a single flat grid: the 12 periodic
/// maintenance catalog items first (matching the reference mockup, each
/// opening the 'maintenance' form pre-selected to that item so the driver
/// skips re-picking it inside the form), then the other top-level service
/// types (fuel/tire/oil/inspection/custom) that aren't individual catalog
/// items — nothing from before this change becomes harder to reach, it's
/// just one flat grid instead of type-then-item.
class VehicleServiceTypeSelectionScreen extends StatefulWidget {
  final VehicleServiceRepository repo;
  final String driverPhone;
  const VehicleServiceTypeSelectionScreen({super.key, required this.repo, required this.driverPhone});

  @override
  State<VehicleServiceTypeSelectionScreen> createState() => _VehicleServiceTypeSelectionScreenState();
}

class _VehicleServiceTypeSelectionScreenState extends State<VehicleServiceTypeSelectionScreen> {
  late final Future<List<MaintenanceCatalogItem>> _catalogFuture;

  // Rotating pastel icon-badge backgrounds (mockup gives each service tile
  // a distinct soft color) — fixed small palette, cycles if there are ever
  // more tiles than colors.
  static const _badgeColors = [
    Color(0xFFDCEEFC), // light blue
    Color(0xFFDFF5E3), // light green
    Color(0xFFFDEBD3), // light orange
    Color(0xFFEBE0F7), // light purple
    Color(0xFFFCE1E6), // light pink
    Color(0xFFDFF3F1), // light teal
  ];

  @override
  void initState() {
    super.initState();
    _catalogFuture = widget.repo.listMaintenanceCatalog();
  }

  void _openForm(BuildContext context, {String? type, String? maintenanceItem}) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => VehicleServiceFormScreen(
          repo: widget.repo,
          driverPhone: widget.driverPhone,
          initialType: type ?? 'maintenance',
          initialMaintenanceItem: maintenanceItem,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // The other top-level types, in a fixed, sensible order — 'maintenance'
    // itself is deliberately excluded here since every catalog item below
    // already IS a 'maintenance' entry; there's no separate generic
    // "صيانة دورية" tile with nothing more specific to say.
    const otherTypeKeys = ['fuel', 'tire', 'oil', 'inspection', 'other'];

    return Scaffold(
      backgroundColor: context.mutedSurface,
      body: SafeArea(
        child: Column(
          children: [
            const BrandedHeader(title: 'خدمات المركبة'),
            Expanded(
              child: FutureBuilder<List<MaintenanceCatalogItem>>(
                future: _catalogFuture,
                builder: (context, snap) {
                  if (!snap.hasData) return const Center(child: CircularProgressIndicator());
                  final catalog = snap.data!;
                  final tiles = <_ServiceTile>[
                    for (final item in catalog)
                      _ServiceTile(
                        label: item.labelAr,
                        icon: _maintenanceItemIcons[item.itemKey] ?? Icons.build,
                        onTap: () => _openForm(context, type: 'maintenance', maintenanceItem: item.itemKey),
                      ),
                    for (final key in otherTypeKeys)
                      _ServiceTile(
                        label: vehicleServiceTypeLabels[key] ?? key,
                        icon: vehicleServiceTypeIcons[key] ?? Icons.build,
                        onTap: () => _openForm(context, type: key),
                      ),
                  ];
                  return GridView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
                    gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 2,
                      mainAxisSpacing: 12,
                      crossAxisSpacing: 12,
                      childAspectRatio: 1.05,
                    ),
                    itemCount: tiles.length,
                    itemBuilder: (context, i) {
                      final tile = tiles[i];
                      final badgeColor = _badgeColors[i % _badgeColors.length];
                      return InkWell(
                        borderRadius: BorderRadius.circular(16),
                        onTap: tile.onTap,
                        child: Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: context.surfaceColor,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: context.borderColor),
                          ),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Container(
                                width: 52,
                                height: 52,
                                decoration: BoxDecoration(color: badgeColor, shape: BoxShape.circle),
                                child: Icon(tile.icon, color: AppColors.primary, size: 26),
                              ),
                              const SizedBox(height: 10),
                              Text(
                                tile.label,
                                textAlign: TextAlign.center,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 13),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
