import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';
import '../../core/error_messages.dart';
import '../../core/i18n.dart';
import '../../core/phone_utils.dart';
import '../../core/service_controls.dart';
import '../../core/session.dart';
import '../../core/supabase_client.dart';
import '../../core/theme.dart';
import '../../shared/widgets/branded_header.dart';
import '../../shared/widgets/key_value_row.dart';
import '../../shared/widgets/payment_icons.dart';
import '../account/account_repository.dart';
import '../orders/order_invoice_screen.dart';
import '../orders/orders_repository.dart';
import 'cart_store.dart';

/// Submits straight into the `orders` table with the same shape
/// store/[id].astro's checkout sheet uses, so merchant-dashboard.astro's
/// live order feed (and the FCM new-order push) pick it up unchanged.
class CheckoutSheet extends StatefulWidget {
  const CheckoutSheet({super.key});

  @override
  State<CheckoutSheet> createState() => _CheckoutSheetState();
}

class _CheckoutSheetState extends State<CheckoutSheet> {
  final _cart = CartStore.instance;
  final _accountRepo = AccountRepository();
  final _ordersRepo = OrdersRepository();
  final _nameCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _areaCtrl = TextEditingController();
  final _addressCtrl = TextEditingController();
  String _payment = 'كاش';
  bool _submitting = false;
  // 'محفظة' sub-selection — db/security-232. Fetched lazily (only once the
  // customer actually picks wallet payment) rather than on every checkout
  // open, since most orders are cash/bank and never need it.
  Map<String, String>? _walletNumbers;
  bool _loadingWalletNumbers = false;
  String? _selectedWalletProvider;
  String? _error;
  List<Map<String, dynamic>> _savedAddresses = [];

  @override
  void initState() {
    super.initState();
    SessionStore.load().then((s) async {
      if (s == null || !mounted) return;
      _nameCtrl.text = s.name;
      _phoneCtrl.text = s.phone;
      setState(() {});
      // Saved addresses — see db/security-31-customer-account-plus.sql. A
      // hiccup here shouldn't block checkout, just skip the prefill/picker.
      final addresses = await _accountRepo.fetchSavedAddresses(s.phone).catchError((_) => <Map<String, dynamic>>[]);
      if (!mounted) return;
      final matches = addresses.where((a) => a['is_default'] == true).toList();
      final defaultAddr = matches.isNotEmpty ? matches.first : (addresses.isNotEmpty ? addresses.first : null);
      setState(() {
        _savedAddresses = addresses;
        if (defaultAddr != null) {
          _areaCtrl.text = (defaultAddr['area'] as String?) ?? '';
          _addressCtrl.text = (defaultAddr['address'] as String?) ?? '';
        }
      });
    });
  }

  Future<void> _selectPaymentMethod(String method) async {
    setState(() {
      _payment = method;
      _selectedWalletProvider = null;
    });
    if (method != 'محفظة' || _walletNumbers != null || _loadingWalletNumbers) return;
    setState(() => _loadingWalletNumbers = true);
    try {
      // db/security-242 — stores.wallet_numbers is encrypted at rest, so a
      // raw select would return ciphertext; this RPC decrypts server-side.
      final result = await sb.rpc('get_store_wallet_numbers', params: {'p_store_id': _cart.storeId});
      if (!mounted) return;
      final raw = (result as Map?)?.cast<String, dynamic>() ?? {};
      setState(() => _walletNumbers = raw.map((k, v) => MapEntry(k, v.toString())));
    } catch (_) {
      if (mounted) setState(() => _walletNumbers = {});
    } finally {
      if (mounted) setState(() => _loadingWalletNumbers = false);
    }
  }

  Future<void> _pickSavedAddress() async {
    final picked = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
              child: Text(context.tr('checkout_saved_addresses_title'), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900)),
            ),
            ..._savedAddresses.map((a) => ListTile(
                  leading: const Icon(Icons.location_on_outlined, color: AppColors.primary),
                  title: Text(a['label'] as String? ?? '', style: const TextStyle(fontWeight: FontWeight.w800)),
                  subtitle: Text([a['area'], a['address']].where((e) => e != null && (e as String).isNotEmpty).join(' — ')),
                  onTap: () => Navigator.of(sheetContext).pop(a),
                )),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
    if (picked == null) return;
    setState(() {
      _areaCtrl.text = (picked['area'] as String?) ?? '';
      _addressCtrl.text = (picked['address'] as String?) ?? '';
    });
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _phoneCtrl.dispose();
    _areaCtrl.dispose();
    _addressCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final name = _nameCtrl.text.trim();
    final phone = _phoneCtrl.text.trim();
    final area = _areaCtrl.text.trim();
    final address = _addressCtrl.text.trim();

    if (name.length < 2) {
      setState(() => _error = context.tr('checkout_error_name'));
      return;
    }
    if (!isEgyptianMobile(phone)) {
      setState(() => _error = egPhoneError);
      return;
    }
    if (address.length < 5) {
      setState(() => _error = context.tr('checkout_error_address'));
      return;
    }
    if (_payment == 'محفظة' && _selectedWalletProvider == null) {
      setState(() => _error = context.tr('checkout_error_wallet_provider'));
      return;
    }
    if (_cart.subtotal < _cart.minOrder) {
      setState(() => _error = '${context.tr('checkout_error_min_order')} ${_cart.minOrder.toStringAsFixed(0)} ج.م.');
      return;
    }
    if (!await ServiceControls.isActive('delivery_orders')) {
      setState(() => _error = context.tr('checkout_service_unavailable'));
      return;
    }

    // Same duplicate-request guard as rides_screen.dart's _submit(). The
    // insert itself is now idempotent (db/security-254, see below) and
    // safe to auto-retry on a dropped connection; this check is the
    // separate, remaining case of a customer manually resubmitting well
    // after any retry window to find an earlier order still active.
    final existingOrder = await _ordersRepo.findActiveOrder(normalizeEgyptianPhone(phone));
    if (existingOrder != null) {
      if (!mounted) return;
      final proceedAnyway = await _confirmProceedDespiteActiveOrder(existingOrder);
      if (!proceedAnyway) return;
    }

    setState(() {
      _submitting = true;
      _error = null;
    });

    try {
      final code = 'WSL-${DateTime.now().year}-${100000 + Random().nextInt(900000)}';
      final normPhone = normalizeEgyptianPhone(phone);
      final itemsSummary = _cart.lines.map((l) => '${l.qty}× ${l.product.name}').join('، ');

      // Safe to retry on a connectivity error (db/security-254): the RPC is
      // idempotent on clientRequestId, generated once here before the
      // retry wrapper so a retry resends the same id and returns the
      // original row instead of ever inserting a second, real duplicate
      // order.
      final clientRequestId = const Uuid().v4();
      await withConnectivityRetry(() => sb.rpc('create_order_idempotent', params: {
            'p_client_request_id': clientRequestId,
            'p_code': code,
            'p_store_id': _cart.storeId,
            'p_store_name': _cart.storeName,
            'p_store_lat': _cart.storeLat,
            'p_store_lng': _cart.storeLng,
            'p_customer_name': name,
            'p_customer_phone': normPhone,
            'p_area': area,
            'p_address': address,
            'p_items': _cart.lines.map((l) => {
                  'id': l.product.id,
                  'qty': l.qty,
                  'name': l.product.name,
                  'emoji': l.product.emoji,
                  'price': l.product.price,
                }).toList(),
            'p_items_summary': itemsSummary,
            'p_subtotal': _cart.subtotal,
            'p_delivery_fee': _cart.deliveryFee,
            'p_total': _cart.total,
            'p_payment': _payment,
            // Snapshotted (db/security-232) so order history stays accurate
            // even if the merchant changes their number later.
            if (_payment == 'محفظة' && _selectedWalletProvider != null) ...{
              'p_payment_wallet_provider': _selectedWalletProvider,
              'p_payment_wallet_number': _walletNumbers?[_selectedWalletProvider],
            },
          }));

      _cart.clear();
      if (!mounted) return;
      _showSuccess(code);
    } catch (e) {
      if (!mounted) return;
      // guard_store_order_pricing() (db/security-229) rejects the insert
      // outright if the store closed between opening the menu and
      // confirming the order — store_detail_screen.dart's guard normally
      // catches this earlier, this is just the server having the last word.
      final closed = e.toString().contains('store_closed');
      setState(() {
        _error = closed ? context.tr('checkout_error_store_closed') : context.tr('checkout_error_submit');
        _submitting = false;
      });
    }
  }

  /// Same dialog as rides_screen.dart's _confirmProceedDespiteActiveRide —
  /// see its doc comment for why. Any outcome other than the explicit
  /// "create a new one anyway" tap is treated as "go look at the existing
  /// order" rather than silent permission to create a second one.
  Future<bool> _confirmProceedDespiteActiveOrder(Map<String, dynamic> existingOrder) async {
    final createNew = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: Text(context.tr('checkout_active_order_found_title')),
        content: Text(context.tr('checkout_active_order_found_body')),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(context.tr('checkout_active_order_view_button')),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(context.tr('checkout_active_order_new_button'), style: const TextStyle(color: AppColors.error)),
          ),
        ],
      ),
    );
    if (createNew == true) return true;
    final existingId = existingOrder['id']?.toString();
    if (mounted && existingId != null) {
      Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => OrderInvoiceScreen(orderId: existingId)),
      );
    }
    return false;
  }

  void _showSuccess(String code) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: Text(context.tr('checkout_success_title')),
        content: Text('${context.tr('checkout_success_order_number_label')}: $code\n${context.tr('checkout_success_update_note')}'),
        actions: [
          FilledButton(
            onPressed: () {
              Navigator.of(dialogContext).popUntil((r) => r.isFirst);
            },
            child: Text(context.tr('checkout_ok_button')),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.mutedSurface,
      body: SafeArea(
        child: Column(
          children: [
            BrandedHeader(title: context.tr('checkout_appbar_title')),
            Expanded(
              child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(color: context.surfaceColor, borderRadius: BorderRadius.circular(14)),
            child: Column(
              children: [
                ..._cart.lines.map((l) => Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          Text('${l.qty}×', style: const TextStyle(fontWeight: FontWeight.w900, color: AppColors.primary)),
                          const SizedBox(width: 6),
                          Expanded(child: Text('${l.product.emoji} ${l.product.name}', style: const TextStyle(fontSize: 13))),
                          Text('${l.qty * l.product.price} ج.م', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12)),
                        ],
                      ),
                    )),
                const Divider(height: 20),
                _summaryRow(context.tr('checkout_subtotal_label'), '${_cart.subtotal.toStringAsFixed(0)} ج.م'),
                _summaryRow(context.tr('checkout_delivery_fee_label'), '${_cart.deliveryFee.toStringAsFixed(0)} ج.م'),
                const SizedBox(height: 4),
                _summaryRow(context.tr('checkout_total_label'), '${_cart.total.toStringAsFixed(0)} ج.م', bold: true),
              ],
            ),
          ),
          const SizedBox(height: 16),
          TextField(controller: _nameCtrl, decoration: InputDecoration(labelText: context.tr('checkout_name_label'))),
          const SizedBox(height: 10),
          TextField(controller: _phoneCtrl, keyboardType: TextInputType.phone, decoration: InputDecoration(labelText: context.tr('checkout_phone_label'))),
          const SizedBox(height: 10),
          if (_savedAddresses.isNotEmpty) ...[
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: _pickSavedAddress,
                icon: const Icon(Icons.location_on_outlined, size: 18),
                label: Text(context.tr('checkout_pick_saved_address')),
              ),
            ),
          ],
          TextField(controller: _areaCtrl, decoration: InputDecoration(labelText: context.tr('checkout_area_label'))),
          const SizedBox(height: 10),
          TextField(controller: _addressCtrl, maxLines: 2, decoration: InputDecoration(labelText: context.tr('checkout_address_label'))),
          const SizedBox(height: 14),
          Text(context.tr('checkout_payment_method_label'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            // Internal values kept as-is (not translated): they're persisted
            // verbatim into orders.payment, same shape the web checkout uses.
            children: ['كاش', 'تحويل بنكي', 'محفظة'].map((p) {
              final selected = _payment == p;
              return ChoiceChip(
                avatar: Icon(paymentMethodIcon(p), size: 16, color: selected ? Colors.white : paymentMethodColor(p)),
                label: Text(_paymentLabel(context, p), style: TextStyle(color: selected ? Colors.white : AppColors.textFaint, fontWeight: FontWeight.w800, fontSize: 12)),
                selected: selected,
                selectedColor: AppColors.primary,
                backgroundColor: context.surfaceColor,
                onSelected: (_) => _selectPaymentMethod(p),
              );
            }).toList(),
          ),
          if (_payment == 'محفظة') ...[
            const SizedBox(height: 12),
            _buildWalletPicker(),
          ],
          if (_error != null) ...[
            const SizedBox(height: 14),
            Text(_error!, style: const TextStyle(color: AppColors.error, fontSize: 12), textAlign: TextAlign.center),
          ],
          const SizedBox(height: 20),
          ElevatedButton(
            onPressed: _submitting ? null : _submit,
            child: _submitting
                ? const SizedBox(height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : Text('${context.tr('checkout_confirm_order_button')} — ${_cart.total.toStringAsFixed(0)} ج.م'),
          ),
        ],
      ),
            ),
          ],
        ),
      ),
    );
  }

  String _paymentLabel(BuildContext context, String code) {
    switch (code) {
      case 'كاش':
        return context.tr('checkout_payment_cash');
      case 'تحويل بنكي':
        return context.tr('checkout_payment_bank_transfer');
      case 'محفظة':
        return context.tr('checkout_payment_wallet');
      default:
        return code;
    }
  }

  String _walletProviderLabel(BuildContext context, String key) {
    switch (key) {
      case 'vodafone':
        return context.tr('merchant_settings_wallet_vodafone');
      case 'orange':
        return context.tr('merchant_settings_wallet_orange');
      case 'etisalat':
        return context.tr('merchant_settings_wallet_etisalat');
      case 'instapay':
        return context.tr('merchant_settings_wallet_instapay');
      default:
        return key;
    }
  }

  /// db/security-232 — only shown once the customer picks "محفظة"; the
  /// provider list is exactly whichever ones this store's merchant has
  /// actually filled in a number for (merchant_settings_screen.dart).
  Widget _buildWalletPicker() {
    if (_loadingWalletNumbers) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 8),
        child: Center(child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))),
      );
    }
    final numbers = _walletNumbers ?? {};
    if (numbers.isEmpty) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: const Color(0xFFFEF2F2), borderRadius: BorderRadius.circular(10)),
        child: Text(context.tr('checkout_wallet_unavailable'), style: const TextStyle(fontSize: 12, color: AppColors.error), textAlign: TextAlign.center),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          children: numbers.keys.map((key) {
            final selected = _selectedWalletProvider == key;
            return ChoiceChip(
              avatar: Icon(walletProviderIcon(key), size: 16, color: selected ? Colors.white : walletProviderColor(key)),
              label: Text(_walletProviderLabel(context, key), style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: selected ? Colors.white : AppColors.textFaint)),
              selected: selected,
              selectedColor: AppColors.primary,
              backgroundColor: context.surfaceColor,
              onSelected: (_) => setState(() => _selectedWalletProvider = key),
            );
          }).toList(),
        ),
        if (_selectedWalletProvider != null) ...[
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(color: const Color(0xFFDCFCE7), borderRadius: BorderRadius.circular(10), border: Border.all(color: const Color(0xFF86EFAC))),
            child: Row(
              children: [
                Icon(walletProviderIcon(_selectedWalletProvider!), size: 18, color: const Color(0xFF15803D)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    numbers[_selectedWalletProvider!] ?? '',
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900, color: Color(0xFF15803D), letterSpacing: 1),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.copy, size: 18, color: Color(0xFF15803D)),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: numbers[_selectedWalletProvider!] ?? ''));
                    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.tr('checkout_wallet_number_copied')), duration: const Duration(seconds: 2)));
                  },
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  // Delegates to KeyValueRow (shared/widgets/key_value_row.dart) — see
  // that widget's doc comment for why.
  Widget _summaryRow(String label, String value, {bool bold = false}) => KeyValueRow(
        label: label,
        value: value,
        padding: const EdgeInsets.symmetric(vertical: 2),
        labelStyle: TextStyle(fontSize: bold ? 14 : 12, fontWeight: bold ? FontWeight.w900 : FontWeight.w600, color: bold ? context.bodyText : AppColors.textFaint),
        valueStyle: TextStyle(fontSize: bold ? 14 : 12, fontWeight: FontWeight.w800, color: bold ? AppColors.primary : context.bodyText),
      );
}
