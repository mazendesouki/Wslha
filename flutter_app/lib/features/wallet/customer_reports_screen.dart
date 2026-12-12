import 'package:flutter/material.dart';
import '../../core/i18n.dart';
import '../../core/theme.dart';
import '../../shared/widgets/branded_header.dart';
import 'earnings_stats_section.dart';

/// "📊 التقارير والإحصائيات" — the customer wallet screen's spending
/// drill-down (charts/category/trip breakdown), previously shown inline
/// on the main wallet page, now its own screen reached via a menu entry
/// instead, to keep the main page uncluttered. The embedded
/// EarningsStatsSection is the exact same widget the driver's wallet
/// screen still shows inline — this just gives the customer side a
/// dedicated place for it. New services need no change here: the section
/// reads categories generically from whatever the spending-by-category
/// RPC returns.
class CustomerReportsScreen extends StatelessWidget {
  final String phone;
  final String customerName;
  const CustomerReportsScreen({super.key, required this.phone, required this.customerName});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.mutedSurface,
      body: SafeArea(
        child: Column(
          children: [
            BrandedHeader(title: context.tr('wallet_customer_reports_title')),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  // Export (PDF/print/WhatsApp) — same engine the driver's
                  // dedicated financial-report screen uses, now reachable
                  // for customers too instead of charts-only.
                  EarningsStatsSection(phone: phone, isDriver: false, allowExport: true, personName: customerName),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
