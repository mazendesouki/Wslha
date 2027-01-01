import 'package:flutter/material.dart';
import '../../core/api_session.dart';
import '../../core/i18n.dart';
import '../../core/theme.dart';
import '../../shared/widgets/branded_header.dart';
import '../../shared/widgets/reauth_prompt.dart';
import 'used_goods_models.dart';
import 'used_goods_repository.dart';

/// Customer order/shipment-status screen (security-323) — mirrors
/// src/pages/used-goods/orders.astro. Until now there was no way for a
/// customer to see where their marketplace order stood (pending review,
/// in progress, searching for a driver, on the way, received) on either
/// the website or this app.
class UsedGoodsOrdersScreen extends StatefulWidget {
  const UsedGoodsOrdersScreen({super.key});

  @override
  State<UsedGoodsOrdersScreen> createState() => _UsedGoodsOrdersScreenState();
}

class _UsedGoodsOrdersScreenState extends State<UsedGoodsOrdersScreen> {
  final _repo = UsedGoodsRepository();
  List<UsedMyOrder> _orders = [];
  bool _loading = true;
  bool _needsReauth = false;

  // Generic 4-stage sequence every order (wslha or seller-managed) maps
  // onto — searching_driver and in_progress occupy the same slot since
  // each delivery method only ever produces one of the two.
  static const _steps = [
    ('pending_review', '📝'),
    ('in_progress', '📦'),
    ('on_the_way', '🚚'),
    ('received', '✅'),
  ];
  static const _stepIndex = <String, int>{
    'pending_review': 0, 'in_progress': 1, 'searching_driver': 1, 'on_the_way': 2, 'received': 3,
    'cancelled': -1, 'returned': -1,
  };

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final orders = await _repo.getMyOrders();
    // An empty list here is indistinguishable from "really no orders" —
    // unless this device has no API session at all (a locally-"remembered"
    // login predating api_session.dart's token layer, see
    // ApiSession.hasNoSessionAtAll()), which getMyOrders() silently maps
    // to the same empty list. Check that specifically so a signed-in-
    // looking user who genuinely can't load orders sees why, instead of
    // a misleading "no orders yet".
    final needsReauth = orders.isEmpty && await ApiSession.hasNoSessionAtAll();
    if (!mounted) return;
    setState(() {
      _orders = orders;
      _needsReauth = needsReauth;
      _loading = false;
    });
  }

  String _stepLabel(String key, String deliveryMethod) {
    if (key == 'in_progress') return deliveryMethod == 'wslha' ? 'جاري البحث عن سائق' : 'قيد التنفيذ';
    return const {'pending_review': 'قيد المراجعة', 'on_the_way': 'في الطريق', 'received': 'تم الاستلام'}[key] ?? key;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.mutedSurface,
      body: SafeArea(
        child: Column(
          children: [
            const BrandedHeader(title: '📦 طلباتي'),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _orders.isEmpty
                      ? Center(
                          child: _needsReauth
                              ? const ReauthRequiredView(message: 'يجب تسجيل الدخول مرة أخرى لعرض طلباتك')
                              : const Text('لا توجد طلبات بعد', style: TextStyle(color: AppColors.textFaint)),
                        )
                      : RefreshIndicator(
                          onRefresh: _load,
                          child: ListView.builder(
                            padding: const EdgeInsets.all(16),
                            itemCount: _orders.length,
                            itemBuilder: (_, i) => _orderCard(_orders[i]),
                          ),
                        ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _orderCard(UsedMyOrder o) {
    final itemsText = o.items.map((it) => '${it.title} × ${it.quantity}').join('، ');
    final curIdx = _stepIndex[o.customerStatus] ?? 0;

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: context.surfaceColor, borderRadius: BorderRadius.circular(16), border: Border.all(color: context.borderColor)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(child: Text(o.sellerDisplayName ?? o.sellerPhone, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13), overflow: TextOverflow.ellipsis)),
              Text(o.createdAt.split('T').first, style: const TextStyle(fontSize: 11, color: AppColors.textFaint)),
            ],
          ),
          const SizedBox(height: 6),
          Text(itemsText, style: const TextStyle(fontSize: 12, color: AppColors.textFaint)),
          const SizedBox(height: 6),
          Text('الإجمالي: ${o.total.toStringAsFixed(0)} ج.م', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
          const SizedBox(height: 10),
          if (curIdx == -1)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 10),
              decoration: BoxDecoration(
                color: o.customerStatus == 'returned' ? const Color(0xFFFFF7ED) : const Color(0xFFFEF2F2),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                o.customerStatus == 'returned' ? '↩️ تم إرجاع الطلب' : '❌ تم إلغاء الطلب',
                textAlign: TextAlign.center,
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12, color: o.customerStatus == 'returned' ? const Color(0xFFC2410C) : AppColors.error),
              ),
            )
          else
            Row(
              children: [
                for (var i = 0; i < _steps.length; i++) ...[
                  if (i > 0) Expanded(child: Container(height: 2, color: i <= curIdx ? AppColors.primary : context.borderColor)),
                  Column(
                    children: [
                      Container(
                        width: 24,
                        height: 24,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: i < curIdx ? AppColors.primary : Colors.transparent,
                          border: Border.all(color: i <= curIdx ? AppColors.primary : context.borderColor, width: 2),
                        ),
                        child: Text(
                          i < curIdx ? '✓' : _steps[i].$2,
                          style: TextStyle(fontSize: 10, color: i < curIdx ? Colors.white : null),
                        ),
                      ),
                      const SizedBox(height: 4),
                      SizedBox(
                        width: 52,
                        child: Text(
                          _stepLabel(_steps[i].$1, o.deliveryMethod),
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 9, fontWeight: i <= curIdx ? FontWeight.w700 : FontWeight.w400, color: i <= curIdx ? null : AppColors.textFaint),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          if (o.deliveryMethod == 'wslha' && o.driverPhone != null) ...[
            const SizedBox(height: 10),
            Text('🛵 السائق: ${o.driverName ?? ''} (${o.driverPhone})', style: const TextStyle(fontSize: 12, color: AppColors.textFaint)),
          ],
          if (o.deliveryMethod == 'wslha' && o.deliveryOtp != null && o.deliveryOtp!.isNotEmpty) ...[
            const SizedBox(height: 10),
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
                    style: const TextStyle(fontSize: 12, color: Color(0xFF166534), fontWeight: FontWeight.w800),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    o.deliveryOtp!,
                    style: const TextStyle(fontSize: 26, color: Color(0xFF15803D), fontWeight: FontWeight.w900, letterSpacing: 4),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
