import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show RealtimeChannel;
import '../../core/flavor.dart';
import '../../core/i18n.dart';
import '../../core/session.dart';
import '../../core/supabase_client.dart';
import '../../core/theme.dart';
import '../../core/update_check_controller.dart';
import '../../core/update_checker.dart';
import '../../shared/widgets/update_required_screen.dart';
import '../promotions/promotion_popup.dart';
import '../settings/settings_screen.dart';
import '../wallet/wallet_screen.dart';
import 'driver_home_screen.dart';
import 'driver_online_status.dart';
import 'driver_order_reception_screen.dart';
import 'driver_orders_screen.dart';
import 'driver_profile_screen.dart';
import 'driver_repository.dart';

/// Matches the customer HomeShell's pattern (IndexedStack + bottom nav) —
/// driver-dashboard.astro's own tab bar (رحلات/حساب/سجل) inspired the tab
/// set. The حسابي tab uses DriverProfileScreen (driver-specific, with
/// ratings/level/vehicle info) instead of the generic AccountScreen that
/// customer/merchant still use; WalletScreen/SettingsScreen stay shared.
class DriverHomeShell extends StatefulWidget {
  final UserSession session;
  const DriverHomeShell({super.key, required this.session});

  @override
  State<DriverHomeShell> createState() => _DriverHomeShellState();
}

class _DriverHomeShellState extends State<DriverHomeShell> {
  int _index = 0;
  final _repo = DriverRepository();
  final _profileKey = GlobalKey<DriverProfileScreenState>();
  bool _loadingStatus = true;
  String? _status;
  String? _rejectionReason;
  RealtimeChannel? _vehicleStatusChannel;
  UpdateInfo? _requiredUpdate;
  late final _updateCheck = UpdateCheckController(
    flavor: AppFlavor.driver,
    onUpdateFound: (info) {
      if (mounted) setState(() => _requiredUpdate = info);
    },
  );

  @override
  void initState() {
    super.initState();
    _loadStatus();
    _subscribeVehicleStatusUpdates(widget.session.phone);
    // Checked independently of (and rendered ahead of) the approval-status
    // gate below — see update_required_screen.dart's doc comment for why
    // that gate alone isn't a safe place to surface this. Re-checked on
    // every resume + periodically (UpdateCheckController), not just here
    // at cold start — see its doc comment for why that one-shot check
    // used to miss a build published while the app stayed open.
    _updateCheck.start();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) maybeShowPromotion(context, 'driver');
    });
  }

  @override
  void dispose() {
    _updateCheck.dispose();
    final vehicleStatusChannel = _vehicleStatusChannel;
    if (vehicleStatusChannel != null) sb.removeChannel(vehicleStatusChannel);
    super.dispose();
  }

  static const _statusCacheKey = 'wslha_driver_status_cache';

  Future<void> _loadStatus() async {
    // An already-approved driver's status essentially never changes, so
    // making them stare at a blank spinner on every single cold start —
    // purely waiting on a network round-trip to re-confirm something
    // already known — reads as the app "freezing" for a few seconds.
    // Show the last-known status immediately, then quietly re-verify.
    final prefs = await SharedPreferences.getInstance();
    final cached = prefs.getString(_statusCacheKey);
    if (cached != null && mounted) {
      setState(() {
        _status = cached;
        _loadingStatus = false;
      });
    }
    try {
      final vehicleStatus = await _repo.fetchVehicleStatus(widget.session.phone);
      if (!mounted) return;
      final status = vehicleStatus?.status;
      if (status != null) {
        await prefs.setString(_statusCacheKey, status);
      } else {
        await prefs.remove(_statusCacheKey);
      }
      setState(() {
        _status = status;
        _rejectionReason = vehicleStatus?.rejectionReason;
        _loadingStatus = false;
      });
    } catch (_) {
      // A flaky connection on cold start used to leave this screen spinning
      // forever (setState never ran) — fall back to whatever's already
      // known (cached status, or null on a genuine first launch) instead.
      if (mounted) setState(() => _loadingStatus = false);
    }
  }

  /// Auto-refreshes this gate the instant admin_review_application approves
  /// or rejects a pending application while this screen is already open —
  /// without this, a driver stuck on the "قيد المراجعة" screen had no way
  /// to find out except manually tapping "تحديث" or relaunching. Same plain
  /// broadcast-channel pattern as wallet_screen.dart's 'wallet-updates'
  /// (db/security-291 fires this one).
  void _subscribeVehicleStatusUpdates(String phone) {
    if (_vehicleStatusChannel != null) return;
    final variants = <String>{
      phone,
      if (phone.startsWith('+20')) '0${phone.substring(3)}',
      if (phone.startsWith('0')) '+2$phone',
    };
    _vehicleStatusChannel = sb.channel('vehicle-status-updates')
      ..onBroadcast(
        event: 'update',
        callback: (payload) {
          final data = payload['payload'];
          final changedPhone = data is Map ? data['phone'] as String? : null;
          if (changedPhone == null || !variants.contains(changedPhone)) return;
          if (!mounted) return;
          _loadStatus();
        },
      )
      ..subscribe();
  }

  void _goToTab(int i) {
    setState(() => _index = i);
    // DriverProfileScreen lives inside the IndexedStack below, so switching
    // back to it doesn't re-run initState() — refresh its trip totals/
    // ratings explicitly whenever the driver taps "حسابي".
    if (i == 2) _profileKey.currentState?.refresh();
  }

  late final List<Widget> _tabs = [
    DriverHomeScreen(session: widget.session, onNavigateTab: _goToTab),
    const WalletScreen(isDriver: true),
    DriverProfileScreen(key: _profileKey, session: widget.session),
    DriverOrdersScreen(onNavigateTab: _goToTab),
    SettingsScreen(onNavigateTab: _goToTab, flavor: AppFlavor.driver),
    // Index 5 — not one of the 5 BottomNavigationBar items below; reached
    // only via the center FAB. Kept in the IndexedStack like every other
    // tab so its offer/realtime subscriptions and timers start immediately
    // and survive switching away, same as the other tabs.
    DriverOrderReceptionScreen(session: widget.session, onNavigateTab: _goToTab),
  ];

  @override
  Widget build(BuildContext context) {
    if (_requiredUpdate != null) {
      return UpdateRequiredScreen(info: _requiredUpdate!);
    }
    if (_loadingStatus) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    // The real enforcement is server-side (accept_dispatch_offer rejects
    // any accept from a non-approved driver regardless) — this is just so
    // an unapproved driver sees a clear reason instead of a normal-looking
    // app where every "قبول" silently fails.
    if (_status != 'approved') {
      return _PendingApprovalScreen(status: _status, rejectionReason: _rejectionReason, onRefresh: () {
        setState(() => _loadingStatus = true);
        _loadStatus();
      });
    }
    return Scaffold(
      body: IndexedStack(index: _index, children: _tabs),
      // Reaches the order-reception screen (index 5, not one of the 5
      // BottomNavigationBar items below) from anywhere in the app without
      // disturbing the existing 5 tabs/items. Colored green/grey via
      // DriverOnlineStatus — set by the reception screen's own toggle — so
      // a driver can see at a glance whether they're receiving requests
      // even while sitting on a different tab.
      floatingActionButton: ListenableBuilder(
        listenable: DriverOnlineStatus.instance,
        builder: (context, _) {
          final online = DriverOnlineStatus.instance.online;
          return FloatingActionButton(
            onPressed: () => _goToTab(5),
            backgroundColor: online ? AppColors.success : AppColors.primary,
            tooltip: context.tr('driver_reception_title'),
            child: Text(online ? '🟢' : '🚗', style: const TextStyle(fontSize: 22)),
          );
        },
      ),
      // centerFloat (not centerDocked): with a plain BottomNavigationBar
      // (no BottomAppBar notch), centerDocked would sit squarely on top of
      // the middle nav item (حسابي, index 2 of 5) instead of cutting a
      // notch around it. Floating just above the bar keeps it centered and
      // near the bottom — "in the middle of the bar" — without covering
      // any of the existing 5 items.
      floatingActionButtonLocation: FloatingActionButtonLocation.centerFloat,
      // Wrapped in the same brand gradient as BrandedHeader's top ribbon
      // (core/theme.dart's kBottomNavGradient), rounded on the top corners
      // so it reads as the bottom half of the same bracket the header forms
      // at the top — matches home_shell.dart's customer-app bottom bar.
      bottomNavigationBar: ClipRRect(
        borderRadius: const BorderRadius.only(topLeft: Radius.circular(24), topRight: Radius.circular(24)),
        child: Container(
          decoration: const BoxDecoration(
            gradient: kBottomNavGradient,
            boxShadow: [BoxShadow(color: Colors.black26, blurRadius: 12, offset: Offset(0, -2))],
          ),
          child: BottomNavigationBar(
            // Index 5 (the FAB's reception screen) isn't one of these 5
            // items — BottomNavigationBar asserts currentIndex < items
            // .length, so clamp instead of letting it throw when _index
            // is 5. None of these items actually highlight while the
            // reception screen is open; that's expected, since it isn't
            // one of them.
            currentIndex: _index.clamp(0, 4),
            onTap: _goToTab,
            type: BottomNavigationBarType.fixed,
            items: [
              BottomNavigationBarItem(icon: const Text('🚗', style: TextStyle(fontSize: 20)), label: context.tr('nav_home')),
              BottomNavigationBarItem(icon: const Text('💳', style: TextStyle(fontSize: 20)), label: context.tr('nav_wallet')),
              BottomNavigationBarItem(icon: const Text('👤', style: TextStyle(fontSize: 20)), label: context.tr('nav_account')),
              BottomNavigationBarItem(icon: const Text('📦', style: TextStyle(fontSize: 20)), label: context.tr('nav_orders')),
              BottomNavigationBarItem(
                icon: const Text('⚙️', style: TextStyle(fontSize: 20)),
                label: context.tr('nav_settings'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PendingApprovalScreen extends StatelessWidget {
  final String? status; // null (no application yet) | 'pending' | 'rejected'
  final String? rejectionReason;
  final VoidCallback onRefresh;
  const _PendingApprovalScreen({required this.status, required this.rejectionReason, required this.onRefresh});

  @override
  Widget build(BuildContext context) {
    final rejected = status == 'rejected';
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(rejected ? '❌' : '⏳', style: const TextStyle(fontSize: 48)),
                const SizedBox(height: 16),
                Text(
                  rejected ? context.tr('driver_shell_rejected_title') : context.tr('driver_shell_pending_title'),
                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 8),
                Text(
                  rejected ? context.tr('driver_shell_rejected_body') : context.tr('driver_shell_pending_body'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: AppColors.textFaint),
                ),
                // Previously a rejected application only showed this generic
                // message — the actual reason an admin typed in was already
                // being fetched and silently discarded, same gap as the
                // suspension banner on the home screen.
                if (rejected && rejectionReason != null && rejectionReason!.trim().isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    '${context.tr('driver_shell_rejected_reason_prefix')}$rejectionReason',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: AppColors.error, fontWeight: FontWeight.w700),
                  ),
                ],
                const SizedBox(height: 24),
                ElevatedButton(onPressed: onRefresh, child: Text(context.tr('driver_shell_refresh_status'))),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
