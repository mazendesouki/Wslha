import 'package:flutter/material.dart';
import '../../core/i18n.dart';
import '../../core/theme.dart';
import '../../shared/widgets/branded_header.dart';
import 'earnings_stats_section.dart';

/// "📊 التقارير المالية" (db/security-261's financial-management grid).
/// Used to be its own flat, non-interactive period summary (just a
/// category list + export buttons, no drill-down or chart). The driver
/// screenshot requesting "move إحصائيات الأرباح into a list and remove it
/// from the main financial page" asked for exactly the interactive
/// drill-down chart that used to sit inline on wallet_screen.dart's
/// driver view — so instead of keeping two separate, overlapping earnings
/// views, this screen now just hosts the same EarningsStatsSection the
/// customer side already uses standalone (period pills, year/month/week
/// drill-down, bar chart, best-period highlight) with allowExport turned
/// on, plus the driver-only balance/pending-dues chips it shows when
/// isDriver is true. wallet_screen.dart no longer embeds this section
/// inline at all — this screen, reached from the financial grid, is its
/// only home now.
class DriverFinancialReportScreen extends StatelessWidget {
  final String phone;
  final String driverName;
  const DriverFinancialReportScreen({super.key, required this.phone, required this.driverName});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.mutedSurface,
      body: SafeArea(
        child: Column(
          children: [
            BrandedHeader(title: '📊 ${context.tr('wallet_grid_reports')}'),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  EarningsStatsSection(phone: phone, isDriver: true, allowExport: true, personName: driverName),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
