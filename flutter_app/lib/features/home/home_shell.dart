import 'package:flutter/material.dart';
import '../../core/flavor.dart';
import '../../core/i18n.dart';
import '../../core/session.dart';
import '../../core/theme.dart';
import '../../core/update_check_controller.dart';
import '../../core/update_checker.dart';
import '../../shared/widgets/update_required_screen.dart';
import '../account/account_screen.dart';
import '../orders/orders_screen.dart';
import '../promotions/promotion_popup.dart';
import '../rides/rides_screen.dart';
import '../settings/settings_screen.dart';
import '../wallet/wallet_screen.dart';
import 'home_tab.dart';

/// Mirrors BottomNav.astro's 6 tabs and order:
/// 🏠 الرئيسية · 💳 المحفظة · 👤 حسابي · 📦 الطلبات · 🚖 رحلات · ⚙️ الإعدادات
class HomeShell extends StatefulWidget {
  final UserSession session;
  const HomeShell({super.key, required this.session});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _index = 0;
  final _accountKey = GlobalKey<AccountScreenState>();
  UpdateInfo? _requiredUpdate;
  late final _updateCheck = UpdateCheckController(
    flavor: AppFlavor.customer,
    onUpdateFound: (info) {
      if (mounted) setState(() => _requiredUpdate = info);
    },
  );

  @override
  void initState() {
    super.initState();
    _updateCheck.start();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) maybeShowPromotion(context, 'customer');
    });
  }

  @override
  void dispose() {
    _updateCheck.dispose();
    super.dispose();
  }

  void _goToTab(int i) {
    setState(() => _index = i);
    // AccountScreen lives inside the IndexedStack below, so switching back to
    // it doesn't re-run initState() — refresh its stats/addresses/reviews
    // explicitly whenever the customer taps "حسابي", e.g. right after a ride
    // or order just finished elsewhere in the app.
    if (i == 2) _accountKey.currentState?.refresh();
  }

  late final List<Widget> _tabs = [
    HomeTab(session: widget.session),
    const WalletScreen(),
    AccountScreen(key: _accountKey),
    const OrdersScreen(),
    const RidesScreen(),
    SettingsScreen(onNavigateTab: _goToTab, flavor: AppFlavor.customer),
  ];

  @override
  Widget build(BuildContext context) {
    if (_requiredUpdate != null) {
      return UpdateRequiredScreen(info: _requiredUpdate!);
    }
    return Scaffold(
      body: IndexedStack(index: _index, children: _tabs),
      // Material 3 NavigationBar (pill indicator behind the selected tab)
      // instead of the classic BottomNavigationBar — part of the customer
      // app's "modern" visual trial (core/theme.dart's navigationBarTheme).
      // Wrapped in the same brand gradient as BrandedHeader's top ribbon,
      // rounded on the top corners so it reads as the bottom half of the
      // same bracket the header forms at the top.
      bottomNavigationBar: ClipRRect(
        borderRadius: const BorderRadius.only(topLeft: Radius.circular(24), topRight: Radius.circular(24)),
        child: Container(
          decoration: const BoxDecoration(
            gradient: kBottomNavGradient,
            boxShadow: [BoxShadow(color: Colors.black26, blurRadius: 12, offset: Offset(0, -2))],
          ),
          child: NavigationBar(
            selectedIndex: _index,
            onDestinationSelected: _goToTab,
            destinations: [
              NavigationDestination(icon: const Text('🏠', style: TextStyle(fontSize: 20)), label: context.tr('nav_home')),
              NavigationDestination(icon: const Text('💳', style: TextStyle(fontSize: 20)), label: context.tr('nav_wallet')),
              NavigationDestination(icon: const Text('👤', style: TextStyle(fontSize: 20)), label: context.tr('nav_account')),
              NavigationDestination(icon: const Text('📦', style: TextStyle(fontSize: 20)), label: context.tr('nav_orders')),
              NavigationDestination(icon: const Text('🚖', style: TextStyle(fontSize: 20)), label: context.tr('nav_rides')),
              NavigationDestination(icon: const Text('⚙️', style: TextStyle(fontSize: 20)), label: context.tr('nav_settings')),
            ],
          ),
        ),
      ),
    );
  }
}
