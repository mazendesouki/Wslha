import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/contact_launcher.dart';
import '../../core/date_format_ar.dart';
import '../../core/i18n.dart';
import '../../core/invoice_pdf.dart';
import '../../core/invoice_text.dart';
import '../../core/supabase_client.dart';
import '../../core/theme.dart';
import '../../shared/widgets/branded_header.dart';
import '../../shared/widgets/key_value_row.dart';
import '../../shared/widgets/payment_icons.dart';
import '../ratings/order_rating_sheet.dart';
import '../ratings/ratings_repository.dart';
import '../support/support_screen.dart';
import 'orders_repository.dart';

/// Full invoice view for a single `orders` row — opened by tapping a
/// delivery item in either the customer's or the driver's history list
/// (mirrors merchant-dashboard.astro's renderItems()/order card, which is
/// the only other place `items`/`items_summary` get rendered today).
class OrderInvoiceScreen extends StatefulWidget {
  final String orderId;
  final bool isDriverView;
  const OrderInvoiceScreen({
    super.key,
    required this.orderId,
    this.isDriverView = false,
  });

  @override
  State<OrderInvoiceScreen> createState() => _OrderInvoiceScreenState();
}

class _OrderInvoiceScreenState extends State<OrderInvoiceScreen> {
  Map<String, dynamic>? _order;
  bool _loading = true;
  String? _error;
  final _ratingsRepo = RatingsRepository();
  final _ordersRepo = OrdersRepository();
  bool _ratingPrompted = false;
  List<Map<String, dynamic>> _pendingSubstitutions = [];
  bool _respondingToSubstitution = false;
  Map<String, String>? _driverWalletNumbers;

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// Only for the customer view (db/security-231) — a merchant marked one
  /// of this order's items unavailable and suggested real alternatives
  /// from their own menu; nothing changes until the customer picks one or
  /// explicitly ships without it.
  Future<void> _loadSubstitutions(Map<String, dynamic> o) async {
    if (widget.isDriverView) return;
    final phone = o['customer_phone'] as String?;
    if (phone == null || phone.isEmpty) return;
    try {
      final subs = await _ordersRepo.getSubstitutions(widget.orderId, phone);
      if (!mounted) return;
      setState(
        () => _pendingSubstitutions = subs
            .where((s) => s['status'] == 'pending')
            .toList(),
      );
    } catch (_) {
      // Non-critical — the invoice itself still shows fine without this.
    }
  }

  /// db/security-233 — only relevant for wallet-payment orders once a
  /// driver is actually assigned; the merchant's own numbers already
  /// showed at checkout (security-232) regardless of this.
  Future<void> _loadDriverWalletNumbers(Map<String, dynamic> o) async {
    if (widget.isDriverView) return;
    final phone = o['customer_phone'] as String?;
    final driverPhone = o['driver_phone'] as String?;
    if (phone == null ||
        phone.isEmpty ||
        driverPhone == null ||
        driverPhone.isEmpty ||
        o['payment'] != 'محفظة') {
      if (_driverWalletNumbers != null && mounted)
        setState(() => _driverWalletNumbers = null);
      return;
    }
    try {
      final numbers = await _ordersRepo.getDriverWalletNumbers(
        widget.orderId,
        phone,
      );
      if (!mounted) return;
      setState(() => _driverWalletNumbers = numbers);
    } catch (_) {
      // Non-critical — the invoice itself still shows fine without this.
    }
  }

  Future<void> _respondToSubstitution(
    Map<String, dynamic> sub,
    String decision, {
    String? chosenProductId,
  }) async {
    final phone = _order?['customer_phone'] as String?;
    if (phone == null || _respondingToSubstitution) return;
    setState(() => _respondingToSubstitution = true);
    try {
      await _ordersRepo.respondToSubstitution(
        sub['id'] as String,
        phone,
        decision,
        chosenProductId: chosenProductId,
      );
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${context.tr('order_invoice_substitution_respond_failed_prefix')} $e',
          ),
          backgroundColor: AppColors.error,
          duration: const Duration(seconds: 6),
        ),
      );
    } finally {
      if (mounted) setState(() => _respondingToSubstitution = false);
    }
  }

  Future<void> _maybePromptRating(Map<String, dynamic> o) async {
    if (widget.isDriverView || _ratingPrompted) return;
    final code = o['code'] as String?;
    if (code == null || code.isEmpty) return;
    _ratingPrompted = true;
    final already = await _ratingsRepo.hasRatedOrder(code);
    if (already || !mounted) return;
    final storeName =
        (o['store_name'] as String?) ??
        context.tr('order_invoice_default_store');
    final driverPhone = o['driver_phone'] as String?;
    final result = await OrderRatingSheet.show(
      context,
      storeName: storeName,
      hasDriver: driverPhone != null && driverPhone.isNotEmpty,
    );
    if (result == null || !mounted) return;
    try {
      await _ratingsRepo.rateOrder(
        orderCode: code,
        storeRating: result.storeRating,
        driverRating: result.driverRating,
        tags: result.tags,
        comment: result.comment,
      );
      if (!mounted) return;
      // Same reasoning as ride_tracking_screen.dart's _maybePromptRating —
      // a low rating is the moment support is actually needed, and it's
      // otherwise buried one tap under Settings.
      final lowestRating = [
        result.storeRating,
        if (result.driverRating != null) result.driverRating!,
      ].reduce((a, b) => a < b ? a : b);
      if (lowestRating <= 3) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(context.tr('ride_tracking_low_rating_support_msg')),
            duration: const Duration(seconds: 6),
            action: SnackBarAction(
              label: context.tr('ride_tracking_low_rating_support_action'),
              onPressed: () {
                if (mounted)
                  Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const SupportScreen()),
                  );
              },
            ),
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.tr('order_invoice_thanks_rating'))),
        );
      }
    } catch (e) {
      // Submission can fail server-side (RPC rejects an already-rated or
      // not-yet-delivered order) — surface it instead of staying silent,
      // which looked like the rating just vanished with no feedback.
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${context.tr('order_invoice_rating_failed')} $e'),
            backgroundColor: AppColors.error,
            duration: const Duration(seconds: 6),
          ),
        );
      }
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      // db/security-244 — orders lost its open SELECT grant; get_order_by_id
      // preserves the same "whoever has the link can view" behavior.
      final rows = await sb.rpc(
        'get_order_by_id',
        params: {'p_order_id': widget.orderId},
      );
      if (rows is! List || rows.isEmpty) throw Exception('order_not_found');
      final row = Map<String, dynamic>.from(rows.first as Map);
      if (!mounted) return;
      setState(() {
        _order = row;
        _loading = false;
      });
      unawaited(_loadSubstitutions(row));
      unawaited(_loadDriverWalletNumbers(row));
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  List<Map<String, dynamic>> get _items {
    final raw = _order?['items'];
    if (raw is List) return raw.whereType<Map<String, dynamic>>().toList();
    return [];
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.mutedSurface,
      body: SafeArea(
        child: Column(
          children: [
            BrandedHeader(title: context.tr('order_invoice_title')),
            Expanded(
              child: SafeArea(
                top: false,
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : _error != null
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Text('⚠️', style: TextStyle(fontSize: 40)),
                              const SizedBox(height: 12),
                              Text(
                                _error!,
                                style: const TextStyle(
                                  fontSize: 11,
                                  color: AppColors.error,
                                ),
                                textAlign: TextAlign.center,
                              ),
                              const SizedBox(height: 16),
                              OutlinedButton(
                                onPressed: _load,
                                child: Text(context.tr('order_invoice_retry')),
                              ),
                            ],
                          ),
                        ),
                      )
                    : _buildInvoice(_order!),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildInvoice(Map<String, dynamic> o) {
    final status = o['status'] as String? ?? 'pending';
    if (status == 'delivered') {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _maybePromptRating(o),
      );
    }
    final total = (o['total'] as num?) ?? 0;
    final subtotal = (o['subtotal'] as num?) ?? total;
    final deliveryFee = (o['delivery_fee'] as num?) ?? (total - subtotal);
    final createdAt = DateTime.tryParse(o['created_at'] as String? ?? '');

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [AppColors.primary, Color(0xFF0E4D3D)],
                begin: Alignment.topRight,
                end: Alignment.bottomLeft,
              ),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.tr('order_invoice_brand'),
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w900,
                    fontSize: 13,
                    letterSpacing: 0.5,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  '${context.tr('order_invoice_order_from_prefix')} ${o['store_name'] ?? context.tr('order_invoice_default_store')}',
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w900,
                    fontSize: 16,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '#${_orderCode(o)}',
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                ),
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      statusAr[status] ?? status,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w800,
                        fontSize: 13,
                      ),
                    ),
                    if (createdAt != null)
                      Text(
                        arDateTime(createdAt),
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 11,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
          if (_pendingSubstitutions.isNotEmpty) ...[
            const SizedBox(height: 12),
            ..._pendingSubstitutions.map(
              (sub) => _SubstitutionCard(
                sub: sub,
                busy: _respondingToSubstitution,
                onChoose: (productId) => _respondToSubstitution(
                  sub,
                  'approved',
                  chosenProductId: productId,
                ),
                onReject: () => _respondToSubstitution(sub, 'rejected'),
              ),
            ),
          ],
          if (_driverWalletNumbers != null &&
              _driverWalletNumbers!.isNotEmpty) ...[
            const SizedBox(height: 12),
            _DriverWalletCard(numbers: _driverWalletNumbers!),
          ],
          if (_showOtp(o)) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 16),
              decoration: BoxDecoration(
                color: const Color(0xFFDCFCE7),
                border: Border.all(color: const Color(0xFF86EFAC), width: 1.5),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                children: [
                  Text(
                    context.tr('order_invoice_otp_label'),
                    style: const TextStyle(
                      fontSize: 12,
                      color: Color(0xFF166534),
                      fontWeight: FontWeight.w800,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '${o['delivery_otp']}',
                    style: const TextStyle(
                      fontSize: 26,
                      color: Color(0xFF15803D),
                      fontWeight: FontWeight.w900,
                      letterSpacing: 4,
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 16),
          if (_items.isNotEmpty) ...[
            _sectionTitle(context.tr('order_invoice_items_title')),
            Container(
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: context.surfaceColor,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: context.borderColor),
              ),
              child: Column(
                children: _items.map((it) {
                  final qty = it['qty'] ?? 1;
                  final name = it['name'] ?? '';
                  final emoji = it['emoji'] ?? '';
                  final price = it['price'];
                  return ListTile(
                    dense: true,
                    leading: Text(
                      '$emoji',
                      style: const TextStyle(fontSize: 20),
                    ),
                    title: Text(
                      '$name',
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 13,
                      ),
                    ),
                    trailing: Text(
                      price != null ? '$qty× $price ج.م' : '$qty×',
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 12,
                        color: AppColors.textFaint,
                      ),
                    ),
                  );
                }).toList(),
              ),
            ),
            const SizedBox(height: 16),
          ] else if ((o['items_summary'] as String?)?.isNotEmpty == true) ...[
            _sectionTitle(context.tr('order_invoice_items_title')),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: context.surfaceColor,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: context.borderColor),
              ),
              child: Text(
                o['items_summary'] as String,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(height: 16),
          ],
          _sectionTitle(context.tr('order_invoice_details_title')),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: context.surfaceColor,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: context.borderColor),
            ),
            child: Column(
              children: [
                _row(
                  context.tr('order_invoice_subtotal'),
                  '${subtotal.toStringAsFixed(0)} ج.م',
                ),
                _row(
                  context.tr('order_invoice_delivery_fee'),
                  '${deliveryFee.toStringAsFixed(0)} ج.م',
                ),
                const Divider(height: 20),
                _row(
                  context.tr('order_invoice_total'),
                  '${total.toStringAsFixed(0)} ج.م',
                  bold: true,
                ),
                const SizedBox(height: 6),
                _row(
                  context.tr('order_invoice_payment_method'),
                  (o['payment'] as String?) ?? context.tr('order_invoice_cash'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          _sectionTitle(context.tr('order_invoice_delivery_title')),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: context.surfaceColor,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: context.borderColor),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if ((o['customer_name'] as String?)?.isNotEmpty == true) ...[
                  Text(
                    '${context.tr('order_invoice_customer_label')} ${o['customer_name']}',
                    style: const TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 13,
                    ),
                  ),
                  const SizedBox(height: 4),
                ],
                if ((o['customer_phone'] as String?)?.isNotEmpty == true) ...[
                  Text(
                    '${context.tr('order_invoice_phone_label')} ${o['customer_phone']}',
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.textFaint,
                    ),
                  ),
                  const SizedBox(height: 4),
                ],
                Text(
                  '${o['area'] ?? ''} — ${o['address'] ?? ''}',
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.textFaint,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () =>
                      shareTextViaWhatsApp(buildOrderInvoiceText(o)),
                  icon: const Icon(
                    Icons.chat_bubble_outline,
                    size: 18,
                    color: Color(0xFF25D366),
                  ),
                  label: Text(context.tr('order_invoice_whatsapp_text')),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => printInvoice(buildOrderInvoiceData(o)),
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
                  onPressed: () => downloadInvoicePdf(buildOrderInvoiceData(o)),
                  icon: const Icon(Icons.download_outlined, size: 18),
                  label: Text(context.tr('order_invoice_download_pdf')),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () =>
                      shareInvoicePdfViaWhatsApp(buildOrderInvoiceData(o)),
                  icon: const Icon(
                    Icons.picture_as_pdf_outlined,
                    size: 18,
                    color: Color(0xFF25D366),
                  ),
                  label: Text(context.tr('order_invoice_whatsapp_pdf')),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _sectionTitle(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 8, right: 4),
    child: Text(
      text,
      style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 13),
    ),
  );

  // Delegates to KeyValueRow (shared/widgets/key_value_row.dart) — see
  // that widget's doc comment for why.
  Widget _row(String label, String value, {bool bold = false}) => KeyValueRow(
    label: label,
    value: value,
    labelStyle: TextStyle(
      fontSize: bold ? 14 : 12,
      color: bold ? context.bodyText : AppColors.textFaint,
      fontWeight: bold ? FontWeight.w900 : FontWeight.w600,
    ),
    valueStyle: TextStyle(
      fontSize: bold ? 14 : 12,
      color: bold ? AppColors.primary : context.bodyText,
      fontWeight: FontWeight.w800,
    ),
  );

  bool _showOtp(Map<String, dynamic> o) {
    final otp = o['delivery_otp'];
    final status = o['status'] as String? ?? '';
    return otp != null &&
        '$otp'.isNotEmpty &&
        status != 'delivered' &&
        status != 'rejected' &&
        status != 'cancelled';
  }

  String _orderCode(Map<String, dynamic> o) {
    final code = o['code'] as String?;
    if (code != null && code.isNotEmpty) return code;
    final id = widget.orderId;
    return id.length > 8 ? id.substring(id.length - 8) : id;
  }
}

/// One pending merchant-suggested substitution (db/security-231) — the
/// unavailable item plus 1+ real alternatives the customer can pick from,
/// or an explicit "ship without it" reject. Nothing changes server-side
/// until one of these is tapped.
class _SubstitutionCard extends StatelessWidget {
  final Map<String, dynamic> sub;
  final bool busy;
  final ValueChanged<String> onChoose;
  final VoidCallback onReject;
  const _SubstitutionCard({
    required this.sub,
    required this.busy,
    required this.onChoose,
    required this.onReject,
  });

  @override
  Widget build(BuildContext context) {
    final suggested =
        (sub['suggested_products'] as List?)?.cast<Map<String, dynamic>>() ??
        [];
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFFFFBEB),
        border: Border.all(color: const Color(0xFFFDE68A), width: 1.5),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${context.tr('order_invoice_substitution_unavailable_prefix')} ${sub['item_name'] ?? ''}',
            style: const TextStyle(
              fontWeight: FontWeight.w900,
              fontSize: 13,
              color: Color(0xFF92400E),
            ),
          ),
          if ((sub['merchant_note'] as String?)?.isNotEmpty == true) ...[
            const SizedBox(height: 4),
            Text(
              sub['merchant_note'] as String,
              style: const TextStyle(
                fontSize: 11.5,
                color: AppColors.textFaint,
                fontStyle: FontStyle.italic,
              ),
            ),
          ],
          const SizedBox(height: 10),
          Text(
            context.tr('order_invoice_substitution_pick_alternative'),
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          ...suggested.map(
            (p) => Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: OutlinedButton(
                onPressed: busy ? null : () => onChoose(p['id'] as String),
                style: OutlinedButton.styleFrom(
                  alignment: Alignment.centerRight,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                ),
                child: Row(
                  children: [
                    Text(
                      '${p['emoji'] ?? ''}',
                      style: const TextStyle(fontSize: 18),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '${p['name'] ?? ''}',
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 13,
                        ),
                      ),
                    ),
                    Text(
                      '${p['price'] ?? ''} ج.م',
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 12,
                        color: AppColors.textFaint,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: busy ? null : onReject,
              child: Text(
                context.tr('order_invoice_substitution_reject'),
                style: const TextStyle(
                  color: AppColors.error,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// db/security-233 — the assigned driver's own wallet number(s), shown
/// alongside (not instead of) the merchant's own numbers from checkout —
/// sometimes it's the driver, not the merchant, who collects a wallet
/// payment and settles with the merchant separately.
class _DriverWalletCard extends StatelessWidget {
  final Map<String, String> numbers;
  const _DriverWalletCard({required this.numbers});

  String _providerLabel(BuildContext context, String key) {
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

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFEFF6FF),
        border: Border.all(color: const Color(0xFFBFDBFE), width: 1.5),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.tr('order_invoice_driver_wallet_title'),
            style: const TextStyle(
              fontWeight: FontWeight.w900,
              fontSize: 13,
              color: Color(0xFF1E40AF),
            ),
          ),
          const SizedBox(height: 8),
          ...numbers.entries.map(
            (e) => Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                children: [
                  Icon(
                    walletProviderIcon(e.key),
                    size: 16,
                    color: walletProviderColor(e.key),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '${_providerLabel(context, e.key)}: ${e.value}',
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(
                      Icons.copy,
                      size: 16,
                      color: Color(0xFF1E40AF),
                    ),
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: e.value));
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            context.tr('checkout_wallet_number_copied'),
                          ),
                          duration: const Duration(seconds: 2),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
