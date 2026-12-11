import 'package:flutter/material.dart';
import '../../core/theme.dart';
import '../../shared/widgets/branded_header.dart';
import 'cash_reminder_widgets.dart';
import 'wallet_repository.dart';

/// Full-page "دفعات الشركة" — reached by tapping the compact summary row
/// on the wallet screen. Shows every amount the company has flagged as
/// owed back (db/security-92), both still-due and already settled
/// (db/security-239's history RPC), each with its due/settlement date and
/// a pay-now button on anything still pending.
class CompanyDuesScreen extends StatefulWidget {
  final String phone;
  // db/security-261 — the new financial-management grid's "الخصومات
  // والمدفوعات" button opens this same screen (there's no separate
  // deductions backend — the full history already holds settled dues/
  // fines) but jumps straight to the "السجل الكامل" section instead of
  // the top, since that's the part it's asking to see.
  final bool scrollToHistory;
  const CompanyDuesScreen({super.key, required this.phone, this.scrollToHistory = false});

  @override
  State<CompanyDuesScreen> createState() => _CompanyDuesScreenState();
}

class _CompanyDuesScreenState extends State<CompanyDuesScreen> {
  final _walletRepo = WalletRepository();
  final _historyKey = GlobalKey();
  bool _loading = true;
  List<Map<String, dynamic>> _active = [];
  List<Map<String, dynamic>> _history = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final results = await Future.wait([
        _walletRepo.getActiveCashReminders(widget.phone),
        _walletRepo.getCashRemindersHistory(widget.phone),
      ]);
      if (!mounted) return;
      setState(() {
        _active = results[0];
        _history = results[1];
        _loading = false;
      });
      if (widget.scrollToHistory) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          final ctx = _historyKey.currentContext;
          if (ctx != null) Scrollable.ensureVisible(ctx, duration: const Duration(milliseconds: 300));
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.mutedSurface,
      body: SafeArea(
        child: Column(
          children: [
            const BrandedHeader(title: '💰 دفعات الشركة'),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : RefreshIndicator(
                      onRefresh: _load,
                      child: ListView(
                        padding: const EdgeInsets.all(16),
                        children: [
                          if (_active.isNotEmpty) ...[
                            Text('مستحق الآن', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15)),
                            const SizedBox(height: 8),
                            ..._active.map((r) => CashReminderCard(
                                  reminder: r,
                                  onPayNow: () async {
                                    final claimed = await showPayNowSheet(context, _walletRepo, r, widget.phone);
                                    if (claimed == true) _load();
                                  },
                                )),
                            const SizedBox(height: 16),
                          ],
                          Text('السجل الكامل', key: _historyKey, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15)),
                          const SizedBox(height: 8),
                          if (_history.isEmpty)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 32),
                              child: Center(child: Text('لا توجد مستحقات مسجّلة بعد', style: const TextStyle(color: AppColors.textFaint))),
                            )
                          else
                            ..._history.map((h) => CashHistoryTile(
                                  entry: h,
                                  onPayNow: h['settled'] == true
                                      ? null
                                      : () async {
                                          final claimed = await showPayNowSheet(context, _walletRepo, h, widget.phone);
                                          if (claimed == true) _load();
                                        },
                                )),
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
