import 'package:flutter/material.dart';
import '../../core/theme.dart';
import '../../shared/widgets/branded_header.dart';
import 'vehicle_service_form_screen.dart';
import 'vehicle_service_repository.dart';
import 'vehicle_service_shared.dart';

/// Step 1 of the "سجّل عملية" flow — a full-page list of service types
/// (instead of a chip row inside a shared bottom sheet), each opening its
/// own dedicated form screen. Matches the step-by-step flow the driver
/// asked for: list → dedicated form → confirmation screen.
class VehicleServiceTypeSelectionScreen extends StatelessWidget {
  final VehicleServiceRepository repo;
  final String driverPhone;
  const VehicleServiceTypeSelectionScreen({super.key, required this.repo, required this.driverPhone});

  // Rotating pastel icon-badge backgrounds (mockup gives each service tile
  // a distinct soft color) — fixed small palette, cycles if there are ever
  // more types than colors.
  static const _badgeColors = [
    Color(0xFFDCEEFC), // light blue
    Color(0xFFDFF5E3), // light green
    Color(0xFFFDEBD3), // light orange
    Color(0xFFEBE0F7), // light purple
    Color(0xFFFCE1E6), // light pink
    Color(0xFFDFF3F1), // light teal
  ];

  @override
  Widget build(BuildContext context) {
    final entries = vehicleServiceTypeLabels.entries.toList();
    return Scaffold(
      backgroundColor: context.mutedSurface,
      body: SafeArea(
        child: Column(
          children: [
            const BrandedHeader(title: 'خدمات المركبة'),
            Expanded(
              child: GridView.builder(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 2,
                  mainAxisSpacing: 12,
                  crossAxisSpacing: 12,
                  childAspectRatio: 1.05,
                ),
                itemCount: entries.length,
                itemBuilder: (context, i) {
                  final entry = entries[i];
                  final guidance = vehicleServiceTypeGuidance[entry.key];
                  final badgeColor = _badgeColors[i % _badgeColors.length];
                  return InkWell(
                    borderRadius: BorderRadius.circular(16),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => VehicleServiceFormScreen(repo: repo, driverPhone: driverPhone, initialType: entry.key),
                      ),
                    ),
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
                            child: Icon(vehicleServiceTypeIcons[entry.key] ?? Icons.build, color: AppColors.primary, size: 26),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            entry.value,
                            textAlign: TextAlign.center,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 13),
                          ),
                          if (guidance != null) ...[
                            const SizedBox(height: 2),
                            Text(
                              guidance.description,
                              textAlign: TextAlign.center,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 10, color: AppColors.textFaint),
                            ),
                          ],
                        ],
                      ),
                    ),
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
