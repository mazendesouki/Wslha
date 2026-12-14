import 'package:flutter/material.dart';
import '../../core/theme.dart';
import '../../core/i18n.dart';
import '../../shared/widgets/branded_header.dart';
import 'wallet_repository.dart';
import 'wallet_transaction_tile.dart';

/// Full-page wallet transaction history — reached by tapping "المعاملات"
/// on the wallet screen, which only shows a short preview.
class WalletTransactionsScreen extends StatefulWidget {
  final String phone;
  const WalletTransactionsScreen({super.key, required this.phone});

  @override
  State<WalletTransactionsScreen> createState() => _WalletTransactionsScreenState();
}

class _WalletTransactionsScreenState extends State<WalletTransactionsScreen> {
  final _walletRepo = WalletRepository();
  bool _loading = true;
  List<Map<String, dynamic>> _transactions = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final txs = await _walletRepo.getTransactions(widget.phone);
      if (!mounted) return;
      setState(() {
        _transactions = txs;
        _loading = false;
      });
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
            BrandedHeader(title: context.tr('wallet_transactions_title')),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : RefreshIndicator(
                      onRefresh: _load,
                      child: _transactions.isEmpty
                          ? ListView(
                              padding: const EdgeInsets.all(16),
                              children: [
                                Padding(
                                  padding: const EdgeInsets.symmetric(vertical: 32),
                                  child: Center(child: Text(context.tr('wallet_no_transactions'), style: const TextStyle(color: AppColors.textFaint))),
                                ),
                              ],
                            )
                          : ListView.builder(
                              padding: const EdgeInsets.all(16),
                              itemCount: _transactions.length,
                              itemBuilder: (_, i) => WalletTransactionTile(tx: _transactions[i]),
                            ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
