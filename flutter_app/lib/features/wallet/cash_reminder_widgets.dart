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
    final claimedAt = DateTime.tryParse(entry['payment_claimed_at'] as String? ?? '')?.toLocal();
    final awaitingReview = !settled && claimedAt != null;
    // db/security-259 — admin can now record a partial payment instead
    // of only all-or-nothing; a reminder can be "due" with some already
    // paid (not awaiting review — the admin already reviewed it, that's
    // what recorded the partial payment).
    final paidAmount = (entry['paid_amount'] as num?)?.toDouble() ?? 0;
    final partiallyPaid = !settled && !awaitingReview && paidAmount > 0;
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
                        color: (settled
                                ? AppColors.success
                                : (awaitingReview || partiallyPaid ? const Color(0xFFB45309) : AppColors.error))
                            .withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        settled ? 'مسدد' : (awaitingReview ? 'بانتظار المراجعة' : (partiallyPaid ? 'مسدد جزئيًا' : 'مستحق')),
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w900,
                          color: settled ? AppColors.success : (awaitingReview || partiallyPaid ? const Color(0xFFB45309) : AppColors.error),
                        ),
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
                      : awaitingReview
                          ? 'بلّغت إنك سددت في ${fmt(claimedAt)} — في انتظار تأكيد الإدارة'
                          : (dueAt != null ? 'موعد السداد: ${fmt(dueAt)}' : (createdAt != null ? 'بتاريخ ${fmt(createdAt)}' : '')),
                  style: const TextStyle(fontSize: 11, color: AppColors.textFaint),
                ),
                if (partiallyPaid)
                  Text(
                    'دُفع ${paidAmount.toStringAsFixed(0)} من ${amount.toStringAsFixed(0)} ج.م — المتبقي ${(amount - paidAmount).toStringAsFixed(0)} ج.م',
                    style: const TextStyle(fontSize: 11, color: Color(0xFFB45309), fontWeight: FontWeight.w700),
                  ),
                if (note != null && note.isNotEmpty) Text(note, style: const TextStyle(fontSize: 11, color: AppColors.textFaint)),
              ],
            ),
          ),
          if (onPayNow != null && !awaitingReview)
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
    // db/security-259 — once a partial payment's been recorded, what's
    // actually owed (and what the pay-now sheet should ask for) is the
    // remainder, not the original total.
    final paidAmount = (reminder['paid_amount'] as num?)?.toDouble() ?? 0;
    final remaining = amount - paidAmount;
    final note = (reminder['note'] as String?)?.trim();
    final dueAt = DateTime.tryParse(reminder['due_at'] as String? ?? '')?.toLocal();
    final daysLeft = dueAt == null ? null : dueAt.difference(DateTime.now()).inDays;
    final claimedAt = DateTime.tryParse(reminder['payment_claimed_at'] as String? ?? '')?.toLocal();
    final awaitingReview = claimedAt != null;

    final bool overdue = daysLeft != null && daysLeft < 0;
    final bool soon = daysLeft != null && daysLeft >= 0 && daysLeft <= 2;
    final Color accent = awaitingReview ? const Color(0xFFB45309) : (overdue ? AppColors.error : (soon ? const Color(0xFFB45309) : AppColors.primaryDark));
    final Color bg = awaitingReview ? const Color(0xFFFFFBEB) : (overdue ? const Color(0xFFFEF2F2) : (soon ? const Color(0xFFFFFBEB) : const Color(0xFFEFF6FF)));
    final Color border = awaitingReview ? const Color(0xFFFDE68A) : (overdue ? const Color(0xFFFECACA) : (soon ? const Color(0xFFFDE68A) : const Color(0xFFBFDBFE)));

    String dueLabel;
    if (awaitingReview) {
      dueLabel = 'بلّغت إنك سددت — في انتظار تأكيد الإدارة';
    } else if (dueAt == null) {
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
                Text('${remaining.toStringAsFixed(0)} ج.م', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 16)),
                if (paidAmount > 0)
                  Text(
                    'من إجمالي ${amount.toStringAsFixed(0)} ج.م — دُفع ${paidAmount.toStringAsFixed(0)} ج.م',
                    style: TextStyle(fontSize: 10.5, color: accent, fontWeight: FontWeight.w700),
                  ),
                if (dueLabel.isNotEmpty) Text(dueLabel, style: TextStyle(fontSize: 11, color: accent, fontWeight: FontWeight.w700)),
                if (note != null && note.isNotEmpty) Text(note, style: const TextStyle(fontSize: 11, color: AppColors.textFaint)),
              ],
            ),
          ),
          if (!awaitingReview)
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
/// 236) so the driver knows where to send this specific amount, PLUS
/// (db/security-258) an actual "I've sent it" confirmation button — this
/// used to be where the flow ended, with nothing recorded and nothing
/// for an admin to ever see (reported live as "no confirmation appeared
/// for review"). Settlement itself still requires an admin to confirm
/// the money really arrived (admin_settle_cash_reminder); this only
/// raises that for review instead of leaving it entirely undiscoverable.
///
/// Returns true if a claim was successfully submitted (so the caller can
/// refresh its list to show the new "awaiting review" state), false/null
/// otherwise.
Future<bool?> showPayNowSheet(BuildContext context, WalletRepository walletRepo, Map<String, dynamic> reminder, String driverPhone) async {
  Map<String, String> numbers;
  try {
    numbers = await walletRepo.getCompanyPaymentNumbers();
  } catch (_) {
    numbers = {};
  }
  if (!context.mounted) return null;
  return showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (sheetContext) => _PayNowSheetBody(walletRepo: walletRepo, reminder: reminder, driverPhone: driverPhone, numbers: numbers),
  );
}

class _PayNowSheetBody extends StatefulWidget {
  final WalletRepository walletRepo;
  final Map<String, dynamic> reminder;
  final String driverPhone;
  final Map<String, String> numbers;
  const _PayNowSheetBody({required this.walletRepo, required this.reminder, required this.driverPhone, required this.numbers});

  @override
  State<_PayNowSheetBody> createState() => _PayNowSheetBodyState();
}

class _PayNowSheetBodyState extends State<_PayNowSheetBody> {
  bool _submitting = false;
  String? _error;
  // db/security-260 — admin's new "عرض مستحقات السائق" overview shows which
  // company wallet/service the driver says they sent to, so it can be
  // matched against the actual incoming transfer; previously nothing
  // recorded which of the numbers shown above was actually used.
  String? _selectedProvider;

  Future<void> _confirmPaid() async {
    setState(() {
      _submitting = true;
      _error = null;
    });
    final id = widget.reminder['id'] as String?;
    if (id == null) {
      setState(() {
        _submitting = false;
        _error = context.tr('wallet_pay_now_confirm_error');
      });
      return;
    }
    final err = await widget.walletRepo.claimCashReminderPaid(widget.driverPhone, id, provider: _selectedProvider);
    if (!mounted) return;
    if (err == null) {
      Navigator.of(context).pop(true);
      return;
    }
    setState(() {
      _submitting = false;
      _error = context.tr('wallet_pay_now_confirm_error');
    });
  }

  @override
  Widget build(BuildContext context) {
    // db/security-259 — once a partial payment's been recorded, the
    // amount still owed (and shown here) is the remainder, not the
    // original total.
    final amount = (widget.reminder['amount'] as num?)?.toDouble() ?? 0;
    final paidAmount = (widget.reminder['paid_amount'] as num?)?.toDouble() ?? 0;
    final remaining = amount - paidAmount;
    return SafeArea(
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
              '${context.tr('wallet_pay_now_amount_prefix')} ${remaining.toStringAsFixed(0)} ج.م',
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w900, color: AppColors.error),
            ),
            const SizedBox(height: 14),
            if (widget.numbers.isEmpty)
              Text(context.tr('wallet_pay_now_no_numbers'), style: const TextStyle(fontSize: 12, color: AppColors.textFaint))
            else
              ...widget.numbers.entries.map((e) {
                final selected = _selectedProvider == e.key;
                return InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => setState(() => _selectedProvider = selected ? null : e.key),
                  child: Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    decoration: BoxDecoration(
                      color: selected ? walletProviderColor(e.key).withValues(alpha: 0.08) : context.mutedSurface,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: selected ? walletProviderColor(e.key) : Colors.transparent, width: 1.5),
                    ),
                    child: Row(
                      children: [
                        Icon(selected ? Icons.check_circle : walletProviderIcon(e.key), size: 18, color: walletProviderColor(e.key)),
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
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text(context.tr('checkout_wallet_number_copied')), duration: const Duration(seconds: 2)),
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                );
              }),
            if (widget.numbers.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(context.tr('wallet_pay_now_provider_hint'), style: const TextStyle(fontSize: 10.5, color: AppColors.textFaint)),
            ],
            const SizedBox(height: 6),
            Text(context.tr('wallet_pay_now_note'), style: const TextStyle(fontSize: 11, color: AppColors.textFaint)),
            const SizedBox(height: 16),
            if (_error != null) ...[
              Text(_error!, style: const TextStyle(fontSize: 12, color: AppColors.error, fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
            ],
            ElevatedButton(
              onPressed: _submitting ? null : _confirmPaid,
              style: ElevatedButton.styleFrom(backgroundColor: AppColors.success),
              child: _submitting
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : Text(context.tr('wallet_pay_now_confirm_button')),
            ),
          ],
        ),
      ),
    );
  }
}
