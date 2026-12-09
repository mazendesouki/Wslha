import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/theme.dart';
import '../../shared/widgets/payment_icons.dart';
import '../../core/i18n.dart';
import 'wallet_repository.dart';

/// Shared between the compact wallet-screen summary and the full
/// CompanyDuesScreen (db/security-92/236/239) — "دفعات الشركة", amounts
/// the company flagged as owed back.

/// Same provider names already used for the merchant/driver wallet-number
/// cards (merchant_settings_screen.dart/checkout_sheet.dart) — reused here
/// so the pay-now sheet shows which company/bank a number belongs to, not
/// just the bare digits.
String walletProviderLabel(BuildContext context, String key) {
  switch (key) {
    case 'vodafone':
      return context.tr('merchant_settings_wallet_vodafone');
    case 'orange':
      return context.tr('merchant_settings_wallet_orange');
    case 'etisalat':
      return context.tr('merchant_settings_wallet_etisalat');
    case 'instapay':
      return context.tr('merchant_settings_wallet_instapay');
    case 'bank':
      return context.tr('checkout_payment_bank_transfer');
    default:
      return key;
  }
}

/// One row of the persistent dues history — unlike [CashReminderCard]
/// (the urgent banner, shown only for currently-unsettled amounts), this
/// always has somewhere to render: a settled badge + settlement date for
/// paid ones, a due date + pay-now button for pending ones.
class CashHistoryTile extends StatelessWidget {
  final Map<String, dynamic> entry;
  final VoidCallback? onPayNow;
  const CashHistoryTile({super.key, required this.entry, required this.onPayNow});

  @override
  Widget build(BuildContext context) {
    final amount = (entry['amount'] as num?)?.toDouble() ?? 0;
    final settled = entry['settled'] == true;
    final note = (entry['note'] as String?)?.trim();
    final createdAt = DateTime.tryParse(entry['created_at'] as String? ?? '')?.toLocal();
    final dueAt = DateTime.tryParse(entry['due_at'] as String? ?? '')?.toLocal();
    final settledAt = DateTime.tryParse(entry['settled_at'] as String? ?? '')?.toLocal();
    // db/security-248 — a driver's cancellation fines must show as their
    // own category, never read as if they were cash commission owed (the
    // money's already been deducted from the wallet by the time this row
    // exists; this entry is the invoice line, not a new debt).
    final isCancellationFine = entry['category'] == 'cancellation_fine';
    String fmt(DateTime d) => '${d.day}/${d.month}/${d.year}';

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: context.surfaceColor,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: context.borderColor),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: (settled ? AppColors.success : AppColors.error).withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        settled ? 'مسدد' : 'مستحق',
                        style: TextStyle(fontSize: 10, fontWeight: FontWeight.w900, color: settled ? AppColors.success : AppColors.error),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text('${amount.toStringAsFixed(0)} ج.م', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14)),
                  ],
                ),
                const SizedBox(height: 4),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: (isCancellationFine ? AppColors.textFaint : AppColors.primaryDark).withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    isCancellationFine ? context.tr('wallet_dues_category_cancellation_fine') : context.tr('wallet_dues_category_cash_commission'),
                    style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w800, color: isCancellationFine ? AppColors.textFaint : AppColors.primaryDark),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  settled && settledAt != null
                      ? 'تم السداد في ${fmt(settledAt)}'
                      : (dueAt != null ? 'موعد السداد: ${fmt(dueAt)}' : (createdAt != null ? 'بتاريخ ${fmt(createdAt)}' : '')),
                  style: const TextStyle(fontSize: 11, color: AppColors.textFaint),
                ),
                if (note != null && note.isNotEmpty) Text(note, style: const TextStyle(fontSize: 11, color: AppColors.textFaint)),
              ],
            ),
          ),
          if (onPayNow != null)
            ElevatedButton(
              onPressed: onPayNow,
              child: Text(context.tr('wallet_reminder_pay_now')),
            ),
        ],
      ),
    );
  }
}

/// One pending driver_cash_reminders row — an amount the company flagged
/// as owed back, not yet settled. Urgency color shifts from neutral →
/// amber → red as due_at approaches/passes.
class CashReminderCard extends StatelessWidget {
  final Map<String, dynamic> reminder;
  final VoidCallback onPayNow;
  const CashReminderCard({super.key, required this.reminder, required this.onPayNow});

  @override
  Widget build(BuildContext context) {
    final amount = (reminder['amount'] as num?)?.toDouble() ?? 0;
    final note = (reminder['note'] as String?)?.trim();
    final dueAt = DateTime.tryParse(reminder['due_at'] as String? ?? '')?.toLocal();
    final daysLeft = dueAt == null ? null : dueAt.difference(DateTime.now()).inDays;

    final bool overdue = daysLeft != null && daysLeft < 0;
    final bool soon = daysLeft != null && daysLeft >= 0 && daysLeft <= 2;
    final Color accent = overdue ? AppColors.error : (soon ? const Color(0xFFB45309) : AppColors.primaryDark);
    final Color bg = overdue ? const Color(0xFFFEF2F2) : (soon ? const Color(0xFFFFFBEB) : const Color(0xFFEFF6FF));
    final Color border = overdue ? const Color(0xFFFECACA) : (soon ? const Color(0xFFFDE68A) : const Color(0xFFBFDBFE));

    String dueLabel;
    if (dueAt == null) {
      dueLabel = '';
    } else if (overdue) {
      dueLabel = '${context.tr('wallet_reminder_overdue_prefix')} ${daysLeft!.abs()} ${context.tr('wallet_reminder_days_unit')}';
    } else if (daysLeft == 0) {
      dueLabel = context.tr('wallet_reminder_due_today');
    } else {
      dueLabel = '${context.tr('wallet_reminder_due_in_prefix')} $daysLeft ${context.tr('wallet_reminder_days_unit')}';
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: bg, border: Border.all(color: border, width: 1.5), borderRadius: BorderRadius.circular(14)),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(context.tr('wallet_reminder_title'), style: TextStyle(fontWeight: FontWeight.w900, fontSize: 13, color: accent)),
                const SizedBox(height: 2),
                Text('${amount.toStringAsFixed(0)} ج.م', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 16)),
                if (dueLabel.isNotEmpty) Text(dueLabel, style: TextStyle(fontSize: 11, color: accent, fontWeight: FontWeight.w700)),
                if (note != null && note.isNotEmpty) Text(note, style: const TextStyle(fontSize: 11, color: AppColors.textFaint)),
              ],
            ),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: accent),
            onPressed: onPayNow,
            child: Text(context.tr('wallet_reminder_pay_now')),
          ),
        ],
      ),
    );
  }
}

/// Shows the company's admin-configured collection numbers (db/security-
/// 236) so the driver knows where to send this specific amount.
/// Settlement itself stays admin-confirmed once the payment is actually
/// seen (admin_settle_cash_reminder) — this is purely "where do I pay",
/// the same manual-transfer pattern already used for merchant/driver
/// wallet numbers.
Future<void> showPayNowSheet(BuildContext context, WalletRepository walletRepo, Map<String, dynamic> reminder) async {
  Map<String, String> numbers;
  try {
    numbers = await walletRepo.getCompanyPaymentNumbers();
  } catch (_) {
    numbers = {};
  }
  if (!context.mounted) return;
  final amount = (reminder['amount'] as num?)?.toDouble() ?? 0;
  await showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (sheetContext) => SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(context.tr('wallet_pay_now_title'), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900)),
            const SizedBox(height: 4),
            Text(
              '${context.tr('wallet_pay_now_amount_prefix')} ${amount.toStringAsFixed(0)} ج.م',
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w900, color: AppColors.error),
            ),
            const SizedBox(height: 14),
            if (numbers.isEmpty)
              Text(context.tr('wallet_pay_now_no_numbers'), style: const TextStyle(fontSize: 12, color: AppColors.textFaint))
            else
              ...numbers.entries.map((e) => Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    decoration: BoxDecoration(color: context.mutedSurface, borderRadius: BorderRadius.circular(12)),
                    child: Row(
                      children: [
                        Icon(walletProviderIcon(e.key), size: 18, color: walletProviderColor(e.key)),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(walletProviderLabel(context, e.key), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: AppColors.textFaint)),
                              const SizedBox(height: 2),
                              Text(e.value, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14, letterSpacing: 0.5)),
                            ],
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.copy, size: 18),
                          onPressed: () {
                            Clipboard.setData(ClipboardData(text: e.value));
                            ScaffoldMessenger.of(sheetContext).showSnackBar(
                              SnackBar(content: Text(context.tr('checkout_wallet_number_copied')), duration: const Duration(seconds: 2)),
                            );
                          },
                        ),
                      ],
                    ),
                  )),
            const SizedBox(height: 6),
            Text(context.tr('wallet_pay_now_note'), style: const TextStyle(fontSize: 11, color: AppColors.textFaint)),
          ],
        ),
      ),
    ),
  );
}
