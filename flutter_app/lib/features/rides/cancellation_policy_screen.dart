import 'package:flutter/material.dart';
import '../../core/i18n.dart';
import '../../core/pricing_settings.dart';
import '../../core/theme.dart';
import '../../shared/widgets/branded_header.dart';

/// "This policy and laws must be clarified to both parties" — a dedicated,
/// plain-language explanation of db/security-247/248's cancellation rules,
/// reachable from Settings by anyone (customer or driver — this app serves
/// both roles from the same codebase). The short warning shown right
/// before cancelling (ride_tracking_screen.dart/driver_home_screen.dart)
/// stays as-is; this is the fuller reference version.
///
/// All numbers come from PricingSettings (app_settings-backed) rather than
/// being hardcoded, so this page never drifts out of sync with what the
/// RPCs actually enforce server-side.
class CancellationPolicyScreen extends StatefulWidget {
  const CancellationPolicyScreen({super.key});

  @override
  State<CancellationPolicyScreen> createState() => _CancellationPolicyScreenState();
}

class _CancellationPolicyScreenState extends State<CancellationPolicyScreen> {
  @override
  void initState() {
    super.initState();
    PricingSettings.refresh().then((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            BrandedHeader(title: context.tr('cancellation_policy_title')),
            Expanded(
              child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            _Section(
              icon: '✅',
              title: context.tr('cancellation_policy_free_title'),
              body: context.tr('cancellation_policy_free_body'),
            ),
            _Section(
              icon: '⏱️',
              title: context.tr('cancellation_policy_grace_title'),
              body: '${context.tr('cancellation_policy_grace_body_prefix')} '
                  '${PricingSettings.rideCancelGraceMinutes} '
                  '${context.tr('cancellation_policy_grace_body_suffix')}',
            ),
            _Section(
              icon: '💳',
              title: context.tr('cancellation_policy_fee_title'),
              body: '${context.tr('cancellation_policy_fee_body_prefix')} '
                  '${PricingSettings.rideCancelFee.toStringAsFixed(0)} ج.م '
                  '${context.tr('cancellation_policy_fee_body_suffix')}',
            ),
            _Section(
              icon: '🔢',
              title: context.tr('cancellation_policy_cap_title'),
              body: '${context.tr('cancellation_policy_cap_body_prefix')} '
                  '${PricingSettings.cancellationFreeCapCount} '
                  '${context.tr('cancellation_policy_cap_body_mid')} '
                  '${PricingSettings.cancellationFreeCapDays} '
                  '${context.tr('cancellation_policy_cap_body_suffix')}',
            ),
            _Section(
              icon: '🚗',
              title: context.tr('cancellation_policy_driver_title'),
              body: '${context.tr('cancellation_policy_driver_body_prefix')} '
                  '${PricingSettings.driverRideCancelGraceMinutes} '
                  '${context.tr('cancellation_policy_driver_body_mid')} '
                  '${PricingSettings.driverRideCancelFee.toStringAsFixed(0)} ج.م '
                  '${context.tr('cancellation_policy_driver_body_suffix')}',
            ),
            _Section(
              icon: '📝',
              title: context.tr('cancellation_policy_reason_title'),
              body: context.tr('cancellation_policy_reason_body'),
            ),
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: context.mutedSurface,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Text(
                context.tr('cancellation_policy_footer_note'),
                style: const TextStyle(fontSize: 11.5, color: AppColors.textFaint, height: 1.5),
              ),
            ),
          ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Section extends StatelessWidget {
  final String icon;
  final String title;
  final String body;
  const _Section({required this.icon, required this.title, required this.body});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: context.surfaceColor,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: context.borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(icon, style: const TextStyle(fontSize: 18)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(title, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14)),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(body, style: TextStyle(fontSize: 12.5, color: context.bodyText, height: 1.6)),
        ],
      ),
    );
  }
}
