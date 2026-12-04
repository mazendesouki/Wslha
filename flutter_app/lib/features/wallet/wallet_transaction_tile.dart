import 'package:flutter/material.dart';
import '../../core/theme.dart';

// Same Arabic labels as wallet.astro's `labels` map.
const Map<String, String> walletTxLabels = {
  'topup': 'إيداع',
  'deposit': 'إيداع',
  'earning': 'أرباح',
  'refund': 'استرداد',
  'transfer_in': 'تحويل وارد',
  'commission': 'عمولة',
  'payment': 'مدفوعات',
  'withdrawal': 'سحب',
  'transfer_out': 'تحويل صادر',
  'admin_credit': 'شحن يدوي',
  'admin_debit': 'خصم يدوي',
  'loyalty_redemption': 'استبدال نقط ولاء',
};

/// One row of the wallet_transactions ledger — shared between the main
/// wallet screen's short preview and the full WalletTransactionsScreen.
class WalletTransactionTile extends StatelessWidget {
  final Map<String, dynamic> tx;
  const WalletTransactionTile({super.key, required this.tx});

  @override
  Widget build(BuildContext context) {
    final amount = (tx['amount'] as num).toDouble();
    final isPos = amount >= 0;
    final label = walletTxLabels[tx['type']] ?? tx['type'] as String;
    final note = (tx['note'] as String?)?.trim();
    final tint = isPos ? AppColors.success : AppColors.error;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: context.surfaceColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: context.borderColor),
        boxShadow: const [BoxShadow(color: Color(0x0D000000), blurRadius: 6)],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            width: 40,
            height: 40,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: tint.withValues(alpha: 0.12), shape: BoxShape.circle),
            child: Icon(isPos ? Icons.arrow_downward : Icons.arrow_upward, size: 18, color: tint),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                if (note != null && note.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(note, style: const TextStyle(fontSize: 11, color: AppColors.textFaint)),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(
            '${isPos ? '+' : '-'}${amount.abs().toStringAsFixed(0)} ج.م',
            style: TextStyle(fontWeight: FontWeight.w900, fontSize: 13, color: tint),
          ),
        ],
      ),
    );
  }
}
