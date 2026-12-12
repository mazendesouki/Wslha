import 'package:flutter/material.dart';
import '../../core/contact_launcher.dart';
import '../../core/i18n.dart';
import '../../core/invoice_data.dart';
import '../../core/invoice_pdf.dart';
import '../../core/invoice_text.dart';
import '../../core/theme.dart';
import '../../shared/widgets/branded_header.dart';
import '../../shared/widgets/selectable_pill.dart';
import 'wallet_repository.dart';

/// Same category keys/labels as wallet_screen.dart's _categoryLabels — kept
/// as its own small const here rather than importing that file's private
/// map, so this screen (and invoice_text.dart's generic builders) stay
/// decoupled from wallet_screen.dart's internals.
const Map<String, String> _reportCategoryLabels = {
  'ride_local': 'رحلات محلية',
  'ride_external': 'رحلات خارجية',
  'ride_airport': 'رحلات المطار',
  'order_store': 'طلبات مطاعم',
  'order_delivery': 'توصيل طرود',
  'other': 'أخرى',
};

const List<String> _periods = ['day', 'week', 'month', 'year'];

/// "التقارير المالية" (db/security-261's financial-management grid) — picks
/// up where that grid's "coming soon" placeholder left off: a period-based
/// earnings summary the driver can print, download as PDF, or send via
/// WhatsApp (as plain text or as the actual PDF file), reusing the same
/// invoice_pdf.dart/invoice_text.dart engine already built for order/ride
/// invoices instead of a new PDF pipeline.
class DriverFinancialReportScreen extends StatefulWidget {
  final String phone;
  final String driverName;
  const DriverFinancialReportScreen({super.key, required this.phone, required this.driverName});

  @override
  State<DriverFinancialReportScreen> createState() => _DriverFinancialReportScreenState();
}

class _DriverFinancialReportScreenState extends State<DriverFinancialReportScreen> {
  final _walletRepo = WalletRepository();
  String _period = 'month';
  bool _loading = true;
  List<Map<String, dynamic>> _stats = [];
  double _balance = 0;
  double _pendingDues = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final results = await Future.wait([
        _walletRepo.getEarningsByCategory(widget.phone, _period),
        _walletRepo.getBalance(widget.phone),
        _walletRepo.getActiveCashReminders(widget.phone),
      ]);
      if (!mounted) return;
      setState(() {
        _stats = results[0] as List<Map<String, dynamic>>;
        _balance = results[1] as double;
        _pendingDues = (results[2] as List<Map<String, dynamic>>).fold<double>(0, (sum, r) => sum + ((r['amount'] as num?)?.toDouble() ?? 0));
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  int get _totalTrips => _stats.fold<int>(0, (sum, s) => sum + ((s['trips'] as num?)?.toInt() ?? 0));
  double get _totalEarned => _stats.fold<double>(0, (sum, s) => sum + ((s['total_earnings'] as num?)?.toDouble() ?? 0));

  List<InvoiceLineItem> get _categoryItems => _stats
      .map((s) {
        final category = s['service_category'] as String? ?? 'other';
        return InvoiceLineItem(
          name: _reportCategoryLabels[category] ?? category,
          qty: (s['trips'] as num?)?.toInt() ?? 0,
          price: (s['total_earnings'] as num?) ?? 0,
        );
      })
      .where((it) => it.qty > 0)
      .toList();

  List<String> get _categoryLines => _categoryItems.map((it) => '${it.name}: ${it.qty} رحلة/طلب — ${it.price} ج.م').toList();

  InvoiceData _buildData() => buildPeriodReportInvoiceData(
        personName: widget.driverName,
        personPhone: widget.phone,
        periodLabel: context.tr('wallet_stats_period_$_period'),
        isDriver: true,
        categoryItems: _categoryItems,
        totalTrips: _totalTrips,
        totalAmount: _totalEarned,
        balance: _balance,
        pendingDues: _pendingDues,
      );

  String _buildText() => buildPeriodReportText(
        personName: widget.driverName,
        personPhone: widget.phone,
        periodLabel: context.tr('wallet_stats_period_$_period'),
        isDriver: true,
        categoryLines: _categoryLines,
        totalTrips: _totalTrips,
        totalAmount: _totalEarned,
        balance: _balance,
        pendingDues: _pendingDues,
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.mutedSurface,
      body: SafeArea(
        child: Column(
          children: [
            BrandedHeader(title: '📊 ${context.tr('wallet_grid_reports')}'),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : RefreshIndicator(
                      onRefresh: _load,
                      child: ListView(
                        padding: const EdgeInsets.all(16),
                        children: [
                          Wrap(
                            spacing: 8,
                            children: _periods.map((p) {
                              return SelectablePill(
                                label: context.tr('wallet_stats_period_$p'),
                                selected: _period == p,
                                onTap: () {
                                  setState(() => _period = p);
                                  _load();
                                },
                              );
                            }).toList(),
                          ),
                          const SizedBox(height: 14),
                          Container(
                            padding: const EdgeInsets.all(16),
                            decoration: BoxDecoration(
                              color: context.surfaceColor,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(color: context.borderColor),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(context.tr('wallet_stats_total_trips'), style: const TextStyle(fontSize: 11, color: AppColors.textFaint, fontWeight: FontWeight.w700)),
                                      const SizedBox(height: 2),
                                      Text('$_totalTrips', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
                                    ],
                                  ),
                                ),
                                Container(width: 1, height: 32, color: context.borderColor),
                                Expanded(
                                  child: Padding(
                                    padding: const EdgeInsets.only(right: 14),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(context.tr('wallet_stats_total_earned'), style: const TextStyle(fontSize: 11, color: AppColors.textFaint, fontWeight: FontWeight.w700)),
                                        const SizedBox(height: 2),
                                        Text('${_totalEarned.toStringAsFixed(0)} ج.م', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900, color: AppColors.primaryDark)),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                child: _SummaryChip(label: context.tr('wallet_total_balance'), value: _balance, color: AppColors.primaryDark),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: _SummaryChip(label: context.tr('wallet_pending_dues_stat'), value: _pendingDues, color: _pendingDues > 0 ? AppColors.error : AppColors.textFaint),
                              ),
                            ],
                          ),
                          const SizedBox(height: 16),
                          if (_categoryItems.isEmpty)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 24),
                              child: Center(child: Text(context.tr('wallet_stats_empty'), style: const TextStyle(color: AppColors.textFaint))),
                            )
                          else
                            ..._categoryItems.map((it) => Container(
                                  margin: const EdgeInsets.only(bottom: 10),
                                  padding: const EdgeInsets.all(14),
                                  decoration: BoxDecoration(
                                    color: context.surfaceColor,
                                    borderRadius: BorderRadius.circular(14),
                                    border: Border.all(color: context.borderColor),
                                  ),
                                  child: Row(
                                    children: [
                                      Expanded(child: Text(it.name, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13))),
                                      Text('${it.qty} رحلة/طلب', style: const TextStyle(fontSize: 11, color: AppColors.textFaint)),
                                      const SizedBox(width: 10),
                                      Text('${it.price} ج.م', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 13, color: AppColors.primaryDark)),
                                    ],
                                  ),
                                )),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                child: OutlinedButton.icon(
                                  onPressed: () => shareTextViaWhatsApp(_buildText()),
                                  icon: const Icon(Icons.chat_bubble_outline, size: 18, color: Color(0xFF25D366)),
                                  label: Text(context.tr('order_invoice_whatsapp_text')),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: OutlinedButton.icon(
                                  onPressed: () => printInvoice(_buildData()),
                                  icon: const Icon(Icons.print_outlined, size: 18),
                                  label: Text(context.tr('order_invoice_print')),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                child: OutlinedButton.icon(
                                  onPressed: () => downloadInvoicePdf(_buildData()),
                                  icon: const Icon(Icons.download_outlined, size: 18),
                                  label: Text(context.tr('order_invoice_download_pdf')),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: OutlinedButton.icon(
                                  onPressed: () => shareInvoicePdfViaWhatsApp(_buildData()),
                                  icon: const Icon(Icons.picture_as_pdf_outlined, size: 18, color: Color(0xFF25D366)),
                                  label: Text(context.tr('order_invoice_whatsapp_pdf')),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SummaryChip extends StatelessWidget {
  final String label;
  final double value;
  final Color color;
  const _SummaryChip({required this.label, required this.value, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(color: context.mutedSurface, borderRadius: BorderRadius.circular(14)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: const TextStyle(fontSize: 10, color: AppColors.textFaint, fontWeight: FontWeight.w700)),
          const SizedBox(height: 2),
          Text('${value.toStringAsFixed(0)} ج.م', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w900, color: color)),
        ],
      ),
    );
  }
}
