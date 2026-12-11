import 'dart:async';

import 'package:flutter/material.dart';
import '../../core/error_messages.dart';
import '../../core/flavor.dart';
import '../../core/i18n.dart';
import '../../core/notifications.dart';
import '../../core/session.dart';
import '../../core/theme.dart';
import '../../core/update_check_controller.dart';
import '../../core/update_checker.dart';
import '../../shared/widgets/branded_header.dart';
import '../../shared/widgets/logout_button.dart';
import '../../shared/widgets/update_required_screen.dart';
import '../promotions/promotion_popup.dart';
import '../stores/stores_models.dart';
import '../stores/stores_repository.dart';
import 'merchant_order_history_screen.dart';
import 'merchant_repository.dart';
import 'merchant_settings_screen.dart';

const Map<String, String> _statusKeys = {
  'pending': 'merchant_home_status_pending',
  'preparing': 'merchant_home_status_preparing',
  'on_the_way': 'merchant_home_status_on_the_way',
  'delivered': 'merchant_home_status_delivered',
  'rejected': 'merchant_home_status_rejected',
  'cancelled': 'merchant_home_status_cancelled',
};

const List<int> _prepMinuteChoices = [10, 15, 20, 30, 45];

/// Kitchen-display-style order board — cards are colored by how urgent they
/// are (age since arrival for new orders, remaining prep time for accepted
/// ones) instead of a flat list, and a genuinely-new pending order triggers
/// a strong local vibration/sound while the app is open (on top of the
/// existing FCM push for when it's backgrounded/closed — see
/// db/security-18-order-notify-merchant.sql).
class MerchantHomeScreen extends StatefulWidget {
  final UserSession session;
  const MerchantHomeScreen({super.key, required this.session});

  @override
  State<MerchantHomeScreen> createState() => _MerchantHomeScreenState();
}

class _MerchantHomeScreenState extends State<MerchantHomeScreen> {
  final _repo = MerchantRepository();
  Map<String, dynamic>? _store;
  bool _loading = true;
  Timer? _ticker;
  StreamSubscription<List<Map<String, dynamic>>>? _storeSub;
  final Set<String> _knownPendingIds = {};
  bool _firstSnapshot = true;
  UpdateInfo? _requiredUpdate;
  late final _updateCheck = UpdateCheckController(
    flavor: AppFlavor.merchant,
    onUpdateFound: (info) {
      if (mounted) setState(() => _requiredUpdate = info);
    },
  );

  @override
  void initState() {
    super.initState();
    _repo.getStoreForOwner(widget.session.phone).then((store) {
      if (!mounted) return;
      setState(() {
        _store = store;
        _loading = false;
      });
      // Live-follows is_open (and any other store field) from here on —
      // a change made on the web merchant dashboard, or from another
      // device logged into the same store, now shows up immediately
      // instead of only after this screen happens to refetch.
      final storeId = store?['id']?.toString();
      if (storeId != null) {
        _storeSub = _repo.watchStore(storeId).listen((rows) {
          if (mounted && rows.isNotEmpty) setState(() => _store = rows.first);
        });
      }
    });
    // Re-checked on every resume + periodically (UpdateCheckController),
    // not just here at cold start — see its doc comment for why a one-shot
    // check used to miss a build published while the app stayed open.
    _updateCheck.start();
    // Re-renders every 15s purely to age the elapsed-time/countdown badges
    // forward — the StreamBuilder below only fires on real data changes,
    // which won't happen just because a minute passed on an unchanged order.
    _ticker = Timer.periodic(const Duration(seconds: 15), (_) {
      if (mounted) setState(() {});
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) maybeShowPromotion(context, 'merchant');
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _storeSub?.cancel();
    _updateCheck.dispose();
    super.dispose();
  }

  void _onOrdersUpdate(List<Map<String, dynamic>> orders) {
    final pendingIds = orders.where((o) => o['status'] == 'pending').map((o) => o['id'].toString()).toSet();
    if (_firstSnapshot) {
      // Don't chime for orders that already existed before this screen
      // opened — only for ones that land while it's actively watched.
      _firstSnapshot = false;
      _knownPendingIds.addAll(pendingIds);
      return;
    }
    final freshlyArrived = pendingIds.difference(_knownPendingIds);
    _knownPendingIds
      ..clear()
      ..addAll(pendingIds);
    if (freshlyArrived.isNotEmpty) {
      AppNotifications.instance.show(
        context.tr('merchant_home_new_order_notif_title'),
        context.tr('merchant_home_new_order_notif_body'),
        channelId: 'wslha_orders',
      );
    }
  }

  Future<void> _acceptWithPrepTime(String orderId) async {
    final minutes = await showModalBottomSheet<int>(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (sheetContext) => Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(context.tr('merchant_home_prep_time_title'), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900)),
            const SizedBox(height: 16),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: _prepMinuteChoices
                  .map((m) => ActionChip(
                        label: Text('$m ${context.tr('merchant_home_prep_minutes_suffix')}'),
                        onPressed: () => Navigator.of(sheetContext).pop(m),
                      ))
                  .toList(),
            ),
          ],
        ),
      ),
    );
    // Dismissed without picking a chip (tap outside, swipe down, back
    // button) still accepts the order — just without a prep-time ETA —
    // instead of silently doing nothing, which looked like a dead button.
    try {
      await _repo.acceptOrder(orderId, widget.session.phone, prepMinutes: minutes);
    } catch (e) {
      if (!mounted) return;
      final msg = isConnectivityError(e) ? context.tr('network_error_friendly') : '${context.tr('merchant_home_accept_failed_prefix')} $e';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg), backgroundColor: AppColors.error, duration: const Duration(seconds: 6)),
      );
    }
  }

  Future<void> _reject(String orderId) async {
    try {
      await _repo.rejectOrder(orderId, widget.session.phone);
    } catch (e) {
      if (!mounted) return;
      final msg = isConnectivityError(e) ? context.tr('network_error_friendly') : '${context.tr('merchant_home_reject_failed_prefix')} $e';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg), backgroundColor: AppColors.error, duration: const Duration(seconds: 6)),
      );
    }
  }

  /// Unlike reject (only for a brand-new order the merchant never started),
  /// this is for backing out of one already in progress — including after
  /// a driver's already been dispatched ('on_the_way') — so it asks for
  /// confirmation (and an optional reason, shown later in order history)
  /// rather than firing on a single tap like the accept/reject buttons do.
  Future<void> _cancel(String orderId, {required bool driverAlreadyAssigned}) async {
    final reasonCtrl = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(context.tr('merchant_home_cancel_confirm_title')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              driverAlreadyAssigned
                  ? context.tr('merchant_home_cancel_confirm_body_dispatched')
                  : context.tr('merchant_home_cancel_confirm_body'),
              style: const TextStyle(fontSize: 12.5, color: AppColors.textFaint),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: reasonCtrl,
              decoration: InputDecoration(labelText: context.tr('merchant_home_cancel_reason_label')),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: Text(context.tr('store_detail_cancel'))),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.error),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(context.tr('merchant_home_cancel_confirm_button')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await _repo.cancelOrder(orderId, widget.session.phone, reason: reasonCtrl.text.trim().isEmpty ? null : reasonCtrl.text.trim());
    } catch (e) {
      if (!mounted) return;
      final msg = isConnectivityError(e) ? context.tr('network_error_friendly') : '${context.tr('merchant_home_cancel_failed_prefix')} $e';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg), backgroundColor: AppColors.error, duration: const Duration(seconds: 6)),
      );
    }
  }

  /// Only offered while 'preparing' (db/security-231 rejects it otherwise —
  /// once a driver's dispatched it's too late to swap an item inside the
  /// order). Opens _SubstitutionSheet to pick the unavailable item + 1+
  /// catalog substitutes + how long to wait for the customer's response,
  /// then calls the propose RPC — the customer approves/rejects from their
  /// own order screen, nothing changes here until they do.
  Future<void> _proposeSubstitution(Map<String, dynamic> order) async {
    final items = (order['items'] as List?)?.cast<Map<String, dynamic>>() ?? [];
    if (items.isEmpty) return;
    final storeId = _store?['id']?.toString();
    if (storeId == null) return;

    final result = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => _SubstitutionSheet(storeId: storeId, items: items),
    );
    if (result == null || !mounted) return;

    try {
      await _repo.proposeItemSubstitution(
        order['id'].toString(),
        widget.session.phone,
        result['itemProductId'] as String,
        (result['suggestedIds'] as List).cast<String>(),
        timeoutMinutes: result['timeoutMinutes'] as int,
        note: result['note'] as String?,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.tr('merchant_sub_propose_success')), backgroundColor: AppColors.success),
      );
    } catch (e) {
      if (!mounted) return;
      final msg = isConnectivityError(e) ? context.tr('network_error_friendly') : '${context.tr('merchant_sub_propose_failed_prefix')} $e';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg), backgroundColor: AppColors.error, duration: const Duration(seconds: 6)),
      );
    }
  }

  // The order board is already a live Supabase realtime stream, so this
  // isn't fixing staleness — it's the explicit "did it actually just
  // check?" control/reassurance a merchant expects a refresh button to
  // give, confirmed with a brief re-fetch + toast instead of a silent
  // no-op.
  Future<void> _manualRefresh() async {
    final storeId = _store?['id']?.toString();
    if (storeId == null) return;
    await _repo.getOrders(widget.session.phone, storeId);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(context.tr('merchant_refresh_done')), duration: const Duration(seconds: 2)),
    );
  }

  Future<void> _openSettings() async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => MerchantSettingsScreen(session: widget.session, store: _store!)),
    );
    if (changed == true) {
      final store = await _repo.getStoreForOwner(widget.session.phone);
      if (mounted) setState(() => _store = store);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_requiredUpdate != null) {
      return UpdateRequiredScreen(info: _requiredUpdate!);
    }
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_store == null) {
      return Scaffold(
        body: SafeArea(
          child: Column(
            children: [
              BrandedHeader(
                title: context.tr('merchant_home_title'),
                trailing: const IconTheme(data: IconThemeData(color: Colors.white), child: LogoutButton()),
              ),
              Expanded(
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(context.tr('merchant_home_no_store'), textAlign: TextAlign.center),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final storeId = _store!['id'].toString();

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            BrandedHeader(
              title: _store!['name'] as String? ?? context.tr('merchant_home_title'),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: context.tr('merchant_refresh_tooltip'),
                    icon: const Icon(Icons.refresh, color: Colors.white),
                    onPressed: _manualRefresh,
                  ),
                  IconButton(
                    tooltip: context.tr('merchant_history_tooltip'),
                    icon: const Icon(Icons.history, color: Colors.white),
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => MerchantOrderHistoryScreen(merchantPhone: widget.session.phone, storeId: storeId)),
                    ),
                  ),
                  IconButton(
                    tooltip: context.tr('merchant_settings_tooltip'),
                    icon: const Icon(Icons.settings, color: Colors.white),
                    onPressed: _openSettings,
                  ),
                  const IconTheme(data: IconThemeData(color: Colors.white), child: LogoutButton()),
                ],
              ),
            ),
            Expanded(
              child: SafeArea(
        top: false,
        child: StreamBuilder<List<Map<String, dynamic>>>(
        stream: _repo.watchOrders(widget.session.phone, storeId),
        builder: (context, snapshot) {
          if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
          final orders = snapshot.data!;
          WidgetsBinding.instance.addPostFrameCallback((_) => _onOrdersUpdate(orders));

          final pending = orders.where((o) => o['status'] == 'pending').toList();
          final active = orders.where((o) => ['preparing', 'on_the_way'].contains(o['status'])).toList();

          if (pending.isEmpty && active.isEmpty) {
            return Center(child: Text(context.tr('merchant_home_no_orders'), style: const TextStyle(color: AppColors.textFaint)));
          }

          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (pending.isNotEmpty) ..._section(context.tr('merchant_home_section_new'), pending, showActions: true),
              if (active.isNotEmpty) ..._section(context.tr('merchant_home_section_active'), active, showCancel: true),
            ],
          );
        },
        ),
      ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _section(String title, List<Map<String, dynamic>> orders, {bool showActions = false, bool showCancel = false, bool muted = false}) {
    return [
      Padding(
        padding: const EdgeInsets.only(bottom: 8, top: 8),
        child: Text(title, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15)),
      ),
      ...orders.map((o) => _OrderCard(
            order: o,
            showActions: showActions,
            muted: muted,
            onAccept: () => _acceptWithPrepTime(o['id'].toString()),
            onReject: () => _reject(o['id'].toString()),
            onCancel: showCancel ? () => _cancel(o['id'].toString(), driverAlreadyAssigned: o['status'] == 'on_the_way') : null,
            onProposeSubstitution: (showCancel && o['status'] == 'preparing') ? () => _proposeSubstitution(o) : null,
          )),
    ];
  }
}

/// Urgency tier drives the card's whole color scheme — green (fine) →
/// amber (getting close) → red (needs attention now), same three-tier
/// language a kitchen-display system uses.
enum _Urgency { calm, warning, critical }

class _OrderCard extends StatelessWidget {
  final Map<String, dynamic> order;
  final bool showActions;
  final bool muted;
  final VoidCallback onAccept;
  final VoidCallback onReject;
  final VoidCallback? onCancel;
  final VoidCallback? onProposeSubstitution;

  const _OrderCard({
    required this.order,
    required this.showActions,
    required this.onAccept,
    required this.onReject,
    this.onCancel,
    this.onProposeSubstitution,
    this.muted = false,
  });

  DateTime? _parse(String? iso) => iso == null ? null : DateTime.tryParse(iso);

  @override
  Widget build(BuildContext context) {
    final status = order['status'] as String?;
    Duration? elapsed;
    Duration? remaining;
    _Urgency urgency = _Urgency.calm;
    String? badge;

    if (status == 'pending') {
      final createdAt = _parse(order['created_at'] as String?);
      if (createdAt != null) {
        elapsed = DateTime.now().difference(createdAt);
        if (elapsed >= const Duration(minutes: 5)) {
          urgency = _Urgency.critical;
        } else if (elapsed >= const Duration(minutes: 2)) {
          urgency = _Urgency.warning;
        }
        badge = elapsed.inMinutes < 1
            ? context.tr('merchant_home_order_arrived_now')
            : '${context.tr('merchant_home_order_since_prefix')} ${elapsed.inMinutes} ${context.tr('merchant_home_order_since_suffix')}';
      }
    } else if (status == 'preparing') {
      final acceptedAt = _parse(order['accepted_at'] as String?);
      final prepMinutes = (order['prep_minutes'] as num?)?.toInt();
      if (acceptedAt != null && prepMinutes != null) {
        final deadline = acceptedAt.add(Duration(minutes: prepMinutes));
        remaining = deadline.difference(DateTime.now());
        if (remaining.isNegative) {
          urgency = _Urgency.critical;
          badge = '${context.tr('merchant_home_order_overdue_prefix')} ${remaining.abs().inMinutes} ${context.tr('merchant_home_order_overdue_suffix')}';
        } else if (remaining.inMinutes <= 3) {
          urgency = _Urgency.warning;
          badge = '${context.tr('merchant_home_order_remaining_prefix')} ${remaining.inMinutes} ${context.tr('merchant_home_order_remaining_suffix')}';
        } else {
          badge = '${context.tr('merchant_home_order_remaining_prefix')} ${remaining.inMinutes} ${context.tr('merchant_home_order_remaining_suffix')}';
        }
      }
    }

    final palette = muted
        ? _Palette(bg: context.surfaceColor, border: const Color(0xFFE5E7EB), accent: AppColors.textFaint)
        : switch (urgency) {
            _Urgency.calm => const _Palette(bg: Color(0xFFF0FDF4), border: Color(0xFFBBF7D0), accent: AppColors.success),
            _Urgency.warning => const _Palette(bg: Color(0xFFFFFBEB), border: Color(0xFFFDE68A), accent: Color(0xFFB45309)),
            _Urgency.critical => const _Palette(bg: Color(0xFFFEF2F2), border: Color(0xFFFECACA), accent: AppColors.error),
          };

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: palette.bg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.border, width: 1.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(order['customer_name'] as String? ?? context.tr('merchant_home_order_fallback_name'), style: const TextStyle(fontWeight: FontWeight.w800)),
              ),
              if (badge != null)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(color: palette.accent.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(999)),
                  child: Text(badge, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w900, color: palette.accent)),
                )
              else
                Text(
                  status != null && _statusKeys.containsKey(status) ? context.tr(_statusKeys[status]!) : (status ?? ''),
                  style: const TextStyle(fontSize: 12, color: AppColors.textFaint),
                ),
            ],
          ),
          const SizedBox(height: 4),
          if (order['code'] != null || order['store_name'] != null)
            Text(
              [
                if (order['code'] != null) '${context.tr('merchant_order_number_prefix')} #${order['code']}',
                if (order['store_name'] != null) order['store_name'] as String,
              ].join('  •  '),
              style: const TextStyle(fontSize: 11.5, color: AppColors.textFaint, fontWeight: FontWeight.w700),
            ),
          const SizedBox(height: 2),
          Text(order['items_summary'] as String? ?? '', style: const TextStyle(fontSize: 13)),
          const SizedBox(height: 6),
          Text('${order['total'] ?? ''} ${context.tr('merchant_home_currency')}', style: const TextStyle(fontWeight: FontWeight.w900, color: AppColors.primary)),
          if (showActions) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(child: OutlinedButton(onPressed: onReject, child: Text(context.tr('merchant_home_reject')))),
                const SizedBox(width: 8),
                Expanded(child: ElevatedButton(onPressed: onAccept, child: Text(context.tr('merchant_home_accept')))),
              ],
            ),
          ],
          if (onCancel != null || onProposeSubstitution != null) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 14,
              runSpacing: 4,
              children: [
                if (onProposeSubstitution != null)
                  TextButton.icon(
                    onPressed: onProposeSubstitution,
                    icon: const Icon(Icons.swap_horiz, size: 16, color: AppColors.primaryDark),
                    label: Text(context.tr('merchant_sub_propose_button'), style: const TextStyle(color: AppColors.primaryDark, fontSize: 12, fontWeight: FontWeight.w700)),
                    style: TextButton.styleFrom(padding: EdgeInsets.zero, minimumSize: Size.zero, tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                  ),
                if (onCancel != null)
                  TextButton.icon(
                    onPressed: onCancel,
                    icon: const Icon(Icons.cancel_outlined, size: 16, color: AppColors.error),
                    label: Text(context.tr('merchant_home_cancel_order'), style: const TextStyle(color: AppColors.error, fontSize: 12, fontWeight: FontWeight.w700)),
                    style: TextButton.styleFrom(padding: EdgeInsets.zero, minimumSize: Size.zero, tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _Palette {
  final Color bg;
  final Color border;
  final Color accent;
  const _Palette({required this.bg, required this.border, required this.accent});
}

const List<int> _substitutionTimeoutChoices = [5, 10, 15, 30];

/// Pops {'itemProductId', 'suggestedIds', 'timeoutMinutes', 'note'} once the
/// merchant has picked the unavailable item, 1+ real catalog substitutes,
/// and how long to let the customer respond — or null if dismissed.
class _SubstitutionSheet extends StatefulWidget {
  final String storeId;
  final List<Map<String, dynamic>> items;
  const _SubstitutionSheet({required this.storeId, required this.items});

  @override
  State<_SubstitutionSheet> createState() => _SubstitutionSheetState();
}

class _SubstitutionSheetState extends State<_SubstitutionSheet> {
  String? _selectedItemId;
  final Set<String> _selectedSubstituteIds = {};
  int _timeoutMinutes = 10;
  final _noteCtrl = TextEditingController();
  late final Future<List<ProductRow>> _productsFuture;

  @override
  void initState() {
    super.initState();
    _productsFuture = StoresRepository().fetchProducts(widget.storeId);
  }

  @override
  void dispose() {
    _noteCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: DraggableScrollableSheet(
        initialChildSize: 0.75,
        minChildSize: 0.4,
        maxChildSize: 0.92,
        expand: false,
        builder: (context, scrollController) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(context.tr('merchant_sub_sheet_title'), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900)),
              const SizedBox(height: 4),
              Text(context.tr('merchant_sub_sheet_subtitle'), style: const TextStyle(fontSize: 11.5, color: AppColors.textFaint)),
              const SizedBox(height: 14),
              Expanded(
                child: ListView(
                  controller: scrollController,
                  children: [
                    Text(context.tr('merchant_sub_which_item'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: widget.items.map((it) {
                        final id = it['id']?.toString();
                        if (id == null) return const SizedBox.shrink();
                        return ChoiceChip(
                          label: Text('${it['qty'] ?? 1}× ${it['name'] ?? ''}'),
                          selected: _selectedItemId == id,
                          onSelected: (_) => setState(() {
                            _selectedItemId = id;
                            _selectedSubstituteIds.clear();
                          }),
                        );
                      }).toList(),
                    ),
                    if (_selectedItemId != null) ...[
                      const SizedBox(height: 18),
                      Text(context.tr('merchant_sub_suggest_alternatives'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                      const SizedBox(height: 8),
                      FutureBuilder<List<ProductRow>>(
                        future: _productsFuture,
                        builder: (context, snap) {
                          if (!snap.hasData) return const Padding(padding: EdgeInsets.all(12), child: Center(child: CircularProgressIndicator()));
                          final candidates = snap.data!.where((p) => p.id != _selectedItemId && p.isAvailable).toList();
                          if (candidates.isEmpty) {
                            return Text(context.tr('merchant_sub_no_candidates'), style: const TextStyle(fontSize: 12, color: AppColors.textFaint));
                          }
                          return Column(
                            children: candidates.map((p) {
                              final selected = _selectedSubstituteIds.contains(p.id);
                              return CheckboxListTile(
                                contentPadding: EdgeInsets.zero,
                                dense: true,
                                value: selected,
                                onChanged: (v) => setState(() {
                                  if (v == true) {
                                    _selectedSubstituteIds.add(p.id);
                                  } else {
                                    _selectedSubstituteIds.remove(p.id);
                                  }
                                }),
                                title: Text('${p.emoji} ${p.name}', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                                subtitle: Text('${p.price} ${context.tr('merchant_home_currency')}', style: const TextStyle(fontSize: 11, color: AppColors.textFaint)),
                              );
                            }).toList(),
                          );
                        },
                      ),
                      const SizedBox(height: 14),
                      Text(context.tr('merchant_sub_timeout_label'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        children: _substitutionTimeoutChoices
                            .map((m) => ChoiceChip(
                                  label: Text('$m ${context.tr('merchant_home_prep_minutes_suffix')}'),
                                  selected: _timeoutMinutes == m,
                                  onSelected: (_) => setState(() => _timeoutMinutes = m),
                                ))
                            .toList(),
                      ),
                      const SizedBox(height: 14),
                      TextField(
                        controller: _noteCtrl,
                        decoration: InputDecoration(labelText: context.tr('merchant_sub_note_label')),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 12),
              ElevatedButton(
                onPressed: (_selectedItemId != null && _selectedSubstituteIds.isNotEmpty)
                    ? () => Navigator.of(context).pop({
                          'itemProductId': _selectedItemId,
                          'suggestedIds': _selectedSubstituteIds.toList(),
                          'timeoutMinutes': _timeoutMinutes,
                          'note': _noteCtrl.text.trim().isEmpty ? null : _noteCtrl.text.trim(),
                        })
                    : null,
                child: Text(context.tr('merchant_sub_submit_button')),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
