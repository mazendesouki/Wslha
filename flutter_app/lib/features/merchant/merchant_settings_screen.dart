import 'dart:async';

import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/app_updater.dart';
import '../../core/error_messages.dart';
import '../../core/feature_flags.dart';
import '../../core/flavor.dart';
import '../../core/i18n.dart';
import '../../core/session.dart';
import '../../core/theme.dart';
import '../../core/update_checker.dart';
import '../../shared/widgets/branded_header.dart';
import '../../shared/widgets/payment_icons.dart';
import '../auth/auth_repository.dart';
import '../support/support_screen.dart';
import 'merchant_repository.dart';

/// Merchant's settings — store profile (name/open-closed/tagline/delivery
/// fee/min order) plus the same app-level prefs the customer settings
/// screen offers (notifications/dark-mode/language/support/logout/version),
/// since the merchant flavor otherwise had no settings screen at all.
class MerchantSettingsScreen extends StatefulWidget {
  final UserSession session;
  final Map<String, dynamic> store;
  const MerchantSettingsScreen({super.key, required this.session, required this.store});

  @override
  State<MerchantSettingsScreen> createState() => _MerchantSettingsScreenState();
}

class _MerchantSettingsScreenState extends State<MerchantSettingsScreen> {
  static const _notifKey = 'wslha_notif';
  final _repo = MerchantRepository();
  final _authRepo = AuthRepository();
  bool _togglingOpen = false;
  StreamSubscription<List<Map<String, dynamic>>>? _storeSub;
  final _nameCtrl = TextEditingController();
  final _taglineCtrl = TextEditingController();
  final _feeCtrl = TextEditingController();
  final _minOrderCtrl = TextEditingController();
  final _vodafoneCtrl = TextEditingController();
  final _orangeCtrl = TextEditingController();
  final _etisalatCtrl = TextEditingController();
  final _instapayCtrl = TextEditingController();
  bool _savingWallets = false;
  late bool _isOpen;
  bool _saving = false;
  bool _notifEnabled = true;
  String? _versionLabel;
  UpdateInfo? _updateInfo;
  bool _downloadingUpdate = false;
  double? _updateProgress;

  @override
  void initState() {
    super.initState();
    _nameCtrl.text = widget.store['name'] as String? ?? '';
    _taglineCtrl.text = widget.store['tagline'] as String? ?? '';
    _feeCtrl.text = '${widget.store['delivery_fee'] ?? ''}';
    _minOrderCtrl.text = '${widget.store['min_order'] ?? ''}';
    _isOpen = widget.store['is_open'] as bool? ?? true;
    _loadWalletNumbers();
    _load();
    // Only is_open is synced live here, not name/tagline/fee/min order —
    // those are plain TextEditingControllers mid-edit on this very screen,
    // and overwriting them out from under a merchant who's half-typed a
    // change would be worse than the staleness this is fixing.
    final storeId = widget.store['id']?.toString();
    if (storeId != null) {
      _storeSub = _repo.watchStore(storeId).listen((rows) {
        if (!mounted || rows.isEmpty || _togglingOpen) return;
        final liveOpen = rows.first['is_open'] as bool? ?? _isOpen;
        if (liveOpen != _isOpen) setState(() => _isOpen = liveOpen);
      });
    }
  }

  Future<void> _loadWalletNumbers() async {
    final storeId = widget.store['id']?.toString();
    if (storeId == null) return;
    final walletNumbers = await _repo.getWalletNumbers(storeId, widget.session.phone).catchError((_) => <String, String>{});
    if (!mounted) return;
    setState(() {
      _vodafoneCtrl.text = walletNumbers['vodafone'] ?? '';
      _orangeCtrl.text = walletNumbers['orange'] ?? '';
      _etisalatCtrl.text = walletNumbers['etisalat'] ?? '';
      _instapayCtrl.text = walletNumbers['instapay'] ?? '';
    });
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() => _notifEnabled = prefs.getBool(_notifKey) ?? true);
    final info = await PackageInfo.fromPlatform();
    if (!mounted) return;
    setState(() => _versionLabel = '${info.version}+${info.buildNumber}');
    final update = await UpdateChecker().checkForUpdate(AppFlavor.merchant);
    if (!mounted) return;
    setState(() => _updateInfo = update);
  }

  // Downloads + hands the APK to Android's installer in-app
  // (core/app_updater.dart) instead of only opening the download in the
  // browser — see update_required_screen.dart's doc comment for the full
  // reasoning. Falls back to the old browser-open on any failure here.
  Future<void> _openUpdateLink() async {
    final url = _updateInfo?.apkUrl;
    if (url == null) return;
    setState(() {
      _downloadingUpdate = true;
      _updateProgress = null;
    });
    try {
      await downloadAndInstallApk(
        url,
        onProgress: (p) {
          if (mounted) setState(() => _updateProgress = p);
        },
      );
      if (mounted) setState(() => _downloadingUpdate = false);
    } catch (e) {
      if (!mounted) return;
      setState(() => _downloadingUpdate = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(isConnectivityError(e) ? context.tr('network_error_friendly') : context.tr('update_required_install_failed')),
          backgroundColor: AppColors.error,
          duration: const Duration(seconds: 6),
        ),
      );
      await _openInBrowserFallback(url);
    }
  }

  Future<void> _openInBrowserFallback(String url) async {
    await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  }

  Future<void> _toggleNotif(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_notifKey, value);
    setState(() => _notifEnabled = value);
  }

  /// The store's open/closed state (unlike name/tagline/fee below) has
  /// real, immediate business impact if flipped by whoever happens to be
  /// holding the device — a restaurant's POS tablet is typically logged in
  /// once by the owner/manager and left out for any staff member to use.
  /// Requires re-entering the account password (verified server-side via
  /// AuthRepository.verifyPassword) and applies the change right away via
  /// merchant_set_store_open, instead of waiting for the "حفظ" button at
  /// the bottom like the other fields — so there's no window where someone
  /// flips the switch, something interrupts them before Save, and it quietly
  /// never took effect (or worse, took effect only because it happened to
  /// get saved along with an unrelated edit).
  Future<void> _confirmAndToggleOpen(bool requestedValue) async {
    final password = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        final ctrl = TextEditingController();
        return AlertDialog(
          title: Text(context.tr('merchant_settings_confirm_password_title')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(context.tr('merchant_settings_confirm_password_body'), style: const TextStyle(fontSize: 12.5, color: AppColors.textFaint)),
              const SizedBox(height: 12),
              TextField(
                controller: ctrl,
                obscureText: true,
                autofocus: true,
                decoration: InputDecoration(labelText: context.tr('login_password_label')),
                onSubmitted: (v) => Navigator.of(dialogContext).pop(v),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(dialogContext).pop(), child: Text(context.tr('store_detail_cancel'))),
            FilledButton(onPressed: () => Navigator.of(dialogContext).pop(ctrl.text), child: Text(context.tr('merchant_settings_confirm_button'))),
          ],
        );
      },
    );
    if (password == null || password.isEmpty || !mounted) return;

    setState(() => _togglingOpen = true);
    final ok = await _authRepo.verifyPassword(widget.session.phone, password);
    if (!mounted) return;
    if (!ok) {
      setState(() => _togglingOpen = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.tr('merchant_settings_confirm_password_wrong')), backgroundColor: AppColors.error),
      );
      return;
    }

    try {
      await _repo.updateStoreInfo(widget.store['id'].toString(), widget.session.phone, isOpen: requestedValue, password: password);
      if (!mounted) return;
      setState(() {
        _isOpen = requestedValue;
        _togglingOpen = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _togglingOpen = false);
      final msg = isConnectivityError(e) ? context.tr('network_error_friendly') : '${context.tr('merchant_settings_save_failed_prefix')} $e';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg), backgroundColor: AppColors.error, duration: const Duration(seconds: 6)));
    }
  }

  Future<void> _saveStore() async {
    setState(() => _saving = true);
    try {
      await _repo.updateStoreInfo(
        widget.store['id'].toString(),
        widget.session.phone,
        name: _nameCtrl.text.trim().isEmpty ? null : _nameCtrl.text.trim(),
        tagline: _taglineCtrl.text.trim(),
        // Not isOpen — that's applied immediately, password-confirmed, by
        // _confirmAndToggleOpen as soon as the switch is tapped, not held
        // back for this button (see that method's doc comment for why).
        deliveryFee: num.tryParse(_feeCtrl.text.trim()),
        minOrder: num.tryParse(_minOrderCtrl.text.trim()),
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.tr('merchant_settings_save_success')), backgroundColor: AppColors.success),
      );
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      final msg = isConnectivityError(e) ? context.tr('network_error_friendly') : '${context.tr('merchant_settings_save_failed_prefix')} $e';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg), backgroundColor: AppColors.error, duration: const Duration(seconds: 6)),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// Kept separate from _saveStore — a distinct concern/RPC
  /// (merchant_set_wallet_numbers, db/security-232), not folded into the
  /// name/tagline/fee save above.
  Future<void> _saveWalletNumbers() async {
    setState(() => _savingWallets = true);
    try {
      await _repo.setWalletNumbers(widget.store['id'].toString(), widget.session.phone, {
        'vodafone': _vodafoneCtrl.text.trim(),
        'orange': _orangeCtrl.text.trim(),
        'etisalat': _etisalatCtrl.text.trim(),
        'instapay': _instapayCtrl.text.trim(),
      });
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.tr('merchant_settings_save_success')), backgroundColor: AppColors.success),
      );
    } catch (e) {
      if (!mounted) return;
      final msg = isConnectivityError(e) ? context.tr('network_error_friendly') : '${context.tr('merchant_settings_save_failed_prefix')} $e';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg), backgroundColor: AppColors.error, duration: const Duration(seconds: 6)),
      );
    } finally {
      if (mounted) setState(() => _savingWallets = false);
    }
  }

  Future<void> _logout() async {
    await SessionStore.clear();
    if (!mounted) return;
    Navigator.of(context).pushNamedAndRemoveUntil('/home', (route) => false);
  }

  @override
  void dispose() {
    _storeSub?.cancel();
    _nameCtrl.dispose();
    _taglineCtrl.dispose();
    _feeCtrl.dispose();
    _minOrderCtrl.dispose();
    _vodafoneCtrl.dispose();
    _orangeCtrl.dispose();
    _etisalatCtrl.dispose();
    _instapayCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.mutedSurface,
      body: SafeArea(
        child: Column(
          children: [
            BrandedHeader(title: context.tr('merchant_settings_title')),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (_updateInfo != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 14),
                      child: Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: const Color(0xFFEFF6FF),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: const Color(0xFFBFDBFE)),
                        ),
                        child: Row(
                          children: [
                            const Text('🎉', style: TextStyle(fontSize: 24)),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(context.tr('settings_new_version_title'), style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 13)),
                                  Text(context.tr('settings_new_version_body').replaceAll('VERSION', _updateInfo!.versionName), style: const TextStyle(fontSize: 11, color: AppColors.textFaint)),
                                ],
                              ),
                            ),
                            ElevatedButton(
                              onPressed: _downloadingUpdate ? null : _openUpdateLink,
                              style: ElevatedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10)),
                              child: _downloadingUpdate
                                  ? Text(_updateProgress != null
                                      ? '${(_updateProgress! * 100).toStringAsFixed(0)}%'
                                      : context.tr('update_required_downloading'))
                                  : Text(context.tr('settings_update_now')),
                            ),
                          ],
                        ),
                      ),
                    ),
                  Text(context.tr('merchant_settings_store_section'), style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14)),
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: context.surfaceColor,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: context.borderColor),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        TextField(
                          controller: _nameCtrl,
                          decoration: InputDecoration(labelText: context.tr('merchant_settings_store_name')),
                        ),
                        const SizedBox(height: 10),
                        TextField(
                          controller: _taglineCtrl,
                          decoration: InputDecoration(labelText: context.tr('merchant_settings_store_tagline')),
                        ),
                        const SizedBox(height: 4),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            context.tr(_isOpen ? 'merchant_settings_store_open' : 'merchant_settings_store_closed'),
                            style: TextStyle(color: _isOpen ? AppColors.success : AppColors.error, fontWeight: FontWeight.w800),
                          ),
                          subtitle: Text(context.tr('merchant_settings_store_open_hint'), style: const TextStyle(fontSize: 10.5, color: AppColors.textFaint)),
                          value: _isOpen,
                          activeThumbColor: AppColors.primary,
                          onChanged: _togglingOpen ? null : _confirmAndToggleOpen,
                        ),
                        if (_togglingOpen)
                          const Padding(
                            padding: EdgeInsets.only(bottom: 8),
                            child: LinearProgressIndicator(minHeight: 2),
                          ),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _feeCtrl,
                                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                decoration: InputDecoration(labelText: context.tr('merchant_settings_delivery_fee')),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: TextField(
                                controller: _minOrderCtrl,
                                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                decoration: InputDecoration(labelText: context.tr('merchant_settings_min_order')),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        ElevatedButton(
                          onPressed: _saving ? null : _saveStore,
                          child: _saving
                              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                              : Text(context.tr('merchant_settings_save')),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(context.tr('merchant_settings_wallets_section'), style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14)),
                  const SizedBox(height: 4),
                  Text(
                    context.tr('merchant_settings_wallets_hint'),
                    style: const TextStyle(fontSize: 11, color: AppColors.textFaint),
                  ),
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: context.surfaceColor,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: context.borderColor),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        TextField(
                          controller: _vodafoneCtrl,
                          keyboardType: TextInputType.phone,
                          decoration: InputDecoration(
                            labelText: context.tr('merchant_settings_wallet_vodafone'),
                            prefixIcon: Icon(walletProviderIcon('vodafone'), color: walletProviderColor('vodafone')),
                          ),
                        ),
                        const SizedBox(height: 10),
                        TextField(
                          controller: _orangeCtrl,
                          keyboardType: TextInputType.phone,
                          decoration: InputDecoration(
                            labelText: context.tr('merchant_settings_wallet_orange'),
                            prefixIcon: Icon(walletProviderIcon('orange'), color: walletProviderColor('orange')),
                          ),
                        ),
                        const SizedBox(height: 10),
                        TextField(
                          controller: _etisalatCtrl,
                          keyboardType: TextInputType.phone,
                          decoration: InputDecoration(
                            labelText: context.tr('merchant_settings_wallet_etisalat'),
                            prefixIcon: Icon(walletProviderIcon('etisalat'), color: walletProviderColor('etisalat')),
                          ),
                        ),
                        const SizedBox(height: 10),
                        TextField(
                          controller: _instapayCtrl,
                          decoration: InputDecoration(
                            labelText: context.tr('merchant_settings_wallet_instapay'),
                            prefixIcon: Icon(walletProviderIcon('instapay'), color: walletProviderColor('instapay')),
                          ),
                        ),
                        const SizedBox(height: 12),
                        ElevatedButton(
                          onPressed: _savingWallets ? null : _saveWalletNumbers,
                          child: _savingWallets
                              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                              : Text(context.tr('merchant_settings_save')),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 32),
                  SwitchListTile(
                    secondary: const Text('🔔', style: TextStyle(fontSize: 20)),
                    title: Text(context.tr('settings_notifications')),
                    value: _notifEnabled,
                    activeThumbColor: AppColors.primary,
                    onChanged: _toggleNotif,
                  ),
                  if (FeatureFlags.darkModeEnabled)
                    ValueListenableBuilder<ThemeMode>(
                      valueListenable: ThemeController.mode,
                      builder: (context, mode, _) => ListTile(
                        leading: const Text('🌙', style: TextStyle(fontSize: 20)),
                        title: Text(context.tr('settings_dark_mode')),
                        trailing: DropdownButton<ThemeMode>(
                          value: mode,
                          underline: const SizedBox.shrink(),
                          items: [
                            DropdownMenuItem(value: ThemeMode.system, child: Text(context.tr('settings_dark_mode_system'))),
                            DropdownMenuItem(value: ThemeMode.light, child: Text(context.tr('settings_dark_mode_light'))),
                            DropdownMenuItem(value: ThemeMode.dark, child: Text(context.tr('settings_dark_mode_dark'))),
                          ],
                          onChanged: (v) {
                            if (v != null) ThemeController.set(v);
                          },
                        ),
                      ),
                    ),
                  if (FeatureFlags.languageSwitchEnabled)
                    ValueListenableBuilder<Locale>(
                      valueListenable: LocaleController.locale,
                      builder: (context, locale, _) => ListTile(
                        leading: const Text('🌐', style: TextStyle(fontSize: 20)),
                        title: Text(context.tr('settings_language')),
                        trailing: DropdownButton<Locale>(
                          value: locale,
                          underline: const SizedBox.shrink(),
                          items: [
                            DropdownMenuItem(value: const Locale('ar'), child: Text(context.tr('settings_language_ar'))),
                            DropdownMenuItem(value: const Locale('en'), child: Text(context.tr('settings_language_en'))),
                          ],
                          onChanged: (v) {
                            if (v != null) LocaleController.set(v);
                          },
                        ),
                      ),
                    ),
                  ListTile(
                    leading: const Text('🛟', style: TextStyle(fontSize: 20)),
                    title: Text(context.tr('settings_support')),
                    trailing: const Icon(Icons.chevron_left),
                    onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SupportScreen())),
                  ),
                  const Divider(height: 24),
                  ListTile(
                    leading: const Icon(Icons.logout, color: AppColors.error),
                    title: Text(context.tr('settings_logout'), style: const TextStyle(color: AppColors.error, fontWeight: FontWeight.w700)),
                    onTap: _logout,
                  ),
                  const SizedBox(height: 24),
                  Center(
                    child: Text(
                      context.tr('settings_app_version_label').replaceAll('VERSION', _versionLabel ?? '...'),
                      style: const TextStyle(fontSize: 11, color: AppColors.textFaint),
                    ),
                  ),
                  const SizedBox(height: 24),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
