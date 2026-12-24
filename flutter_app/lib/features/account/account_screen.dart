import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../../core/feature_flags.dart';
import '../../core/i18n.dart';
import '../../core/session.dart';
import '../../core/theme.dart';
import '../../shared/widgets/branded_header.dart';
import '../../shared/widgets/key_value_row.dart';
import '../favorites/favorite_drivers_screen.dart';
import '../favorites/favorite_stores_screen.dart';
import '../orders/orders_repository.dart';
import '../ratings/ratings_list_screen.dart';
import '../ratings/ratings_repository.dart';
import '../referrals/referral_screen.dart';
import 'account_repository.dart';
import 'invoices_screen.dart';

// Was a top-level const Map<String,String> keyed by role, but its values
// need translation — there's no BuildContext at const-init time, so this
// helper resolves the text at the point of use instead (same pattern as
// _paymentLabel in ride_tracking_screen.dart).
String _roleLabel(BuildContext context, String role) {
  switch (role) {
    case 'customer':
      return context.tr('account_role_customer');
    case 'driver':
      return context.tr('account_role_driver');
    case 'merchant':
      return context.tr('account_role_merchant');
    case 'admin':
      return context.tr('account_role_admin');
    default:
      return role;
  }
}

class AccountScreen extends StatefulWidget {
  const AccountScreen({super.key});

  @override
  State<AccountScreen> createState() => AccountScreenState();
}

/// Public (not `_`-prefixed) so HomeShell can hold a `GlobalKey<AccountScreenState>`
/// and call refresh() when the "حسابي" tab is (re)selected — this screen sits
/// inside an IndexedStack, so switching tabs back to it does NOT re-run
/// initState()/_load(), which is why the stats/addresses/reviews used to look
/// "frozen" even right after finishing a ride or order.
class AccountScreenState extends State<AccountScreen> {
  final _repo = AccountRepository();
  final _ordersRepo = OrdersRepository();
  final _ratingsRepo = RatingsRepository();
  final _picker = ImagePicker();

  UserSession? _session;
  Map<String, dynamic>? _account;
  HistoryStats _stats = HistoryStats(totalOrders: 0, totalRides: 0, totalSpent: 0);
  List<Map<String, dynamic>> _addresses = [];
  List<Map<String, dynamic>> _reviews = [];
  List<Map<String, dynamic>> _driverNotes = [];
  RatingSummary _reliability = RatingSummary(0, 0);
  bool _loading = true;
  bool _uploadingAvatar = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// Called by HomeShell when the "حسابي" tab is selected again.
  Future<void> refresh() => _load();

  Future<void> _load() async {
    final session = await SessionStore.load();
    if (session == null) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    final phone = session.phone;
    // Each section loads independently — a hiccup fetching e.g. saved
    // addresses shouldn't blank the whole screen (same defensive pattern
    // as DriverProfileScreen after the vehicle-card crash bug).
    final results = await Future.wait([
      _repo.lookupAccount(phone).catchError((_) => null),
      _ordersRepo.fetchStats(phone).catchError((_) => HistoryStats(totalOrders: 0, totalRides: 0, totalSpent: 0)),
      _repo.fetchSavedAddresses(phone).catchError((_) => <Map<String, dynamic>>[]),
      _ratingsRepo.customerGivenReviews(phone).catchError((_) => <Map<String, dynamic>>[]),
      _ratingsRepo.driverGivenReviews(phone).catchError((_) => <Map<String, dynamic>>[]),
      _ratingsRepo.customerReliability(phone).catchError((_) => RatingSummary(0, 0)),
    ]);
    if (!mounted) return;
    setState(() {
      _session = session;
      _account = results[0] as Map<String, dynamic>?;
      _stats = results[1] as HistoryStats;
      _addresses = results[2] as List<Map<String, dynamic>>;
      _driverNotes = results[4] as List<Map<String, dynamic>>;
      _reviews = results[3] as List<Map<String, dynamic>>;
      _reliability = results[5] as RatingSummary;
      _loading = false;
    });
  }

  Future<void> _logout() async {
    await SessionStore.clear();
    if (!mounted) return;
    Navigator.of(context).pushNamedAndRemoveUntil('/home', (route) => false);
  }

  Future<ImageSource?> _chooseImageSource() {
    return showModalBottomSheet<ImageSource>(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (sheetContext) => SafeArea(
        child: Wrap(
          children: [
            ListTile(
              leading: const Icon(Icons.camera_alt_outlined),
              title: Text(context.tr('account_camera_capture')),
              onTap: () => Navigator.pop(sheetContext, ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: Text(context.tr('account_choose_gallery')),
              onTap: () => Navigator.pop(sheetContext, ImageSource.gallery),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _pickAvatar() async {
    if (_session == null) return;
    final source = await _chooseImageSource();
    if (source == null) return;
    try {
      final shot = await _picker.pickImage(source: source, imageQuality: 85, maxWidth: 800);
      if (shot == null) return;
      setState(() => _uploadingAvatar = true);
      final bytes = await File(shot.path).readAsBytes();
      final ext = shot.path.split('.').last.toLowerCase();
      final url = await _repo.uploadAvatar(_session!.phone, bytes, ext.isEmpty ? 'jpg' : ext);
      if (!mounted) return;
      if (url == null) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.tr('account_avatar_upload_failed'))));
        return;
      }
      await _load();
    } catch (e) {
      // Without this, an exception mid-upload (e.g. the camera capture
      // never producing a readable file) left _uploadingAvatar stuck true
      // forever — an endless spinner with no error shown, since nothing
      // downstream of the throw point ever ran.
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${context.tr('account_avatar_capture_failed_prefix')} $e')));
    } finally {
      if (mounted) setState(() => _uploadingAvatar = false);
    }
  }

  Future<void> _editProfile() async {
    if (_session == null) return;
    final nameCtrl = TextEditingController(text: _account?['name'] as String? ?? _session!.name);
    final cityCtrl = TextEditingController(text: _account?['city'] as String? ?? _session!.city ?? '');
    final originalEmail = _account?['email'] as String? ?? '';
    final emailCtrl = TextEditingController(text: originalEmail);
    final passwordCtrl = TextEditingController();
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.only(
          left: 20,
          right: 20,
          top: 20,
          bottom: MediaQuery.of(sheetContext).viewInsets.bottom + 20,
        ),
        child: StatefulBuilder(
          builder: (sheetContext, setSheetState) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(context.tr('account_edit_data_title'), style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w900)),
              const SizedBox(height: 16),
              TextField(controller: nameCtrl, decoration: InputDecoration(labelText: context.tr('account_name_label'))),
              const SizedBox(height: 12),
              TextField(controller: cityCtrl, decoration: InputDecoration(labelText: context.tr('account_city_label'))),
              const SizedBox(height: 12),
              TextField(
                controller: emailCtrl,
                keyboardType: TextInputType.emailAddress,
                textDirection: TextDirection.ltr,
                decoration: InputDecoration(labelText: context.tr('account_email_label')),
                onChanged: (_) => setSheetState(() {}),
              ),
              // Changing the email needs a password check (update_account_email,
              // security-47) — an unverified email change would let someone
              // hijack the account via "forgot password".
              if (emailCtrl.text.trim().toLowerCase() != originalEmail.trim().toLowerCase()) ...[
                const SizedBox(height: 12),
                TextField(
                  controller: passwordCtrl,
                  obscureText: true,
                  decoration: InputDecoration(labelText: context.tr('account_password_confirm_email_label')),
                ),
              ],
              const SizedBox(height: 20),
              ElevatedButton(
                onPressed: () => Navigator.of(sheetContext).pop(true),
                child: Text(context.tr('account_save')),
              ),
            ],
          ),
        ),
      ),
    );
    if (saved != true) return;

    final newEmail = emailCtrl.text.trim();
    if (newEmail.toLowerCase() != originalEmail.trim().toLowerCase()) {
      if (passwordCtrl.text.isEmpty) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.tr('account_password_required_email_change'))));
        return;
      }
      final ok = await _repo.updateEmail(_session!.phone, passwordCtrl.text, newEmail);
      if (!ok) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.tr('account_wrong_password_email'))));
        return;
      }
    }
    await _repo.updateProfile(
      _session!.phone,
      name: nameCtrl.text.trim(),
      city: cityCtrl.text.trim(),
    );
    await _load();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.tr('account_changes_saved'))));
  }

  Future<void> _addOrEditAddress({Map<String, dynamic>? existing}) async {
    if (_session == null) return;
    final labelCtrl = TextEditingController(text: existing?['label'] as String? ?? '');
    final areaCtrl = TextEditingController(text: existing?['area'] as String? ?? '');
    final addressCtrl = TextEditingController(text: existing?['address'] as String? ?? '');
    bool makeDefault = existing == null && _addresses.isEmpty;
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) => Padding(
          padding: EdgeInsets.only(
            left: 20,
            right: 20,
            top: 20,
            bottom: MediaQuery.of(sheetContext).viewInsets.bottom + 20,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(existing == null ? context.tr('account_add_address_title') : context.tr('account_edit_address_title'), style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w900)),
              const SizedBox(height: 16),
              TextField(controller: labelCtrl, decoration: InputDecoration(labelText: context.tr('account_address_label_label'))),
              const SizedBox(height: 12),
              TextField(controller: areaCtrl, decoration: InputDecoration(labelText: context.tr('account_area_label'))),
              const SizedBox(height: 12),
              TextField(controller: addressCtrl, maxLines: 2, decoration: InputDecoration(labelText: context.tr('account_address_detail_label'))),
              if (existing == null) ...[
                const SizedBox(height: 8),
                Row(
                  children: [
                    Switch(value: makeDefault, onChanged: (v) => setSheetState(() => makeDefault = v)),
                    Text(context.tr('account_make_default_address'), style: const TextStyle(fontSize: 13)),
                  ],
                ),
              ],
              const SizedBox(height: 12),
              ElevatedButton(
                onPressed: () {
                  if (labelCtrl.text.trim().isEmpty || addressCtrl.text.trim().length < 5) {
                    ScaffoldMessenger.of(sheetContext).showSnackBar(SnackBar(content: Text(context.tr('account_address_incomplete_error'))));
                    return;
                  }
                  Navigator.of(sheetContext).pop(true);
                },
                child: Text(context.tr('account_save')),
              ),
            ],
          ),
        ),
      ),
    );
    if (saved != true) return;
    if (existing == null) {
      await _repo.addSavedAddress(
        _session!.phone,
        label: labelCtrl.text.trim(),
        area: areaCtrl.text.trim(),
        address: addressCtrl.text.trim(),
        makeDefault: makeDefault,
      );
    } else {
      await _repo.updateSavedAddress(
        existing['id'].toString(),
        _session!.phone,
        label: labelCtrl.text.trim(),
        area: areaCtrl.text.trim(),
        address: addressCtrl.text.trim(),
      );
    }
    await _load();
  }

  Future<void> _deleteAddress(String id) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dCtx) => AlertDialog(
        title: Text(context.tr('account_delete_address_title')),
        actions: [
          TextButton(onPressed: () => Navigator.of(dCtx).pop(false), child: Text(context.tr('account_cancel'))),
          TextButton(onPressed: () => Navigator.of(dCtx).pop(true), child: Text(context.tr('account_delete'), style: const TextStyle(color: AppColors.error))),
        ],
      ),
    );
    if (confirmed != true) return;
    await _repo.deleteSavedAddress(id, _session!.phone);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_session == null) {
      return Scaffold(body: Center(child: Text(context.tr('account_please_login'))));
    }
    final name = _account?['name'] as String? ?? _session!.name;
    final city = _account?['city'] as String? ?? _session!.city;
    final email = _account?['email'] as String?;
    final role = _account?['role'] as String? ?? _session!.role;
    final avatarUrl = _account?['avatar_url'] as String?;

    return Scaffold(
      backgroundColor: context.mutedSurface,
      body: SafeArea(
        child: Column(
          children: [
            BrandedHeader(title: context.tr('account_title')),
            Expanded(
              child: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                gradient: const LinearGradient(colors: [AppColors.primary, AppColors.primaryDark]),
                borderRadius: BorderRadius.circular(18),
              ),
              child: Column(
                children: [
                  GestureDetector(
                    onTap: _pickAvatar,
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        CircleAvatar(
                          radius: 32,
                          backgroundColor: Colors.white24,
                          backgroundImage: avatarUrl != null && avatarUrl.isNotEmpty
                              ? ResizeImage(NetworkImage(avatarUrl), width: (64 * MediaQuery.of(context).devicePixelRatio).round())
                              : null,
                          child: avatarUrl == null || avatarUrl.isEmpty
                              ? const Text('👤', style: TextStyle(fontSize: 28))
                              : null,
                        ),
                        Positioned(
                          bottom: -2,
                          left: -2,
                          child: Container(
                            padding: const EdgeInsets.all(4),
                            decoration: const BoxDecoration(color: AppColors.accent, shape: BoxShape.circle),
                            child: _uploadingAvatar
                                ? const SizedBox(height: 12, width: 12, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                                : const Icon(Icons.camera_alt, size: 14, color: Colors.white),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(name, style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w900)),
                      if (_reliability.isTrusted) ...[
                        const SizedBox(width: 6),
                        const Icon(Icons.verified, color: Color(0xFFFFD54F), size: 18),
                      ],
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(_session!.phone, style: const TextStyle(color: Colors.white70, fontSize: 12), textDirection: TextDirection.ltr),
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                    decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(999)),
                    child: Text(_roleLabel(context, role), style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w900)),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            _driverNotesSection(),
            const SizedBox(height: 12),
            _reviewsSection(),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _editProfile,
                    icon: const Icon(Icons.edit_outlined),
                    label: Text(context.tr('account_edit_data_title')),
                    style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14)),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => InvoicesScreen(customerPhone: _session!.phone),
                    )),
                    icon: const Icon(Icons.receipt_long_outlined),
                    label: Text(context.tr('account_invoices')),
                    style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14)),
                  ),
                ),
              ],
            ),
            if (FeatureFlags.favoritesEnabled || FeatureFlags.referralEnabled) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  if (FeatureFlags.favoritesEnabled)
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const FavoriteDriversScreen())),
                        icon: const Icon(Icons.favorite_border),
                        label: Text(context.tr('account_favorite_drivers')),
                        style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14)),
                      ),
                    ),
                  if (FeatureFlags.favoritesEnabled && FeatureFlags.referralEnabled) const SizedBox(width: 10),
                  if (FeatureFlags.referralEnabled)
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ReferralScreen())),
                        icon: const Icon(Icons.card_giftcard_outlined),
                        label: Text(context.tr('account_referral_code')),
                        style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14)),
                      ),
                    ),
                ],
              ),
              if (FeatureFlags.favoritesEnabled) ...[
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const FavoriteStoresScreen())),
                    icon: const Icon(Icons.storefront_outlined),
                    label: Text(context.tr('account_favorite_stores')),
                    style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14)),
                  ),
                ),
              ],
            ],
            const SizedBox(height: 16),
            _statsRow(),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: context.surfaceColor,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: context.borderColor),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _infoRow(Icons.location_city_outlined, context.tr('account_city_label'), (city?.isNotEmpty == true) ? city! : '—'),
                  const Divider(height: 20),
                  _infoRow(Icons.email_outlined, context.tr('account_email_label'), (email?.isNotEmpty == true) ? email! : '—'),
                ],
              ),
            ),
            const SizedBox(height: 24),
            _addressesSection(),
            const SizedBox(height: 24),
            OutlinedButton.icon(
              onPressed: _logout,
              icon: const Icon(Icons.logout, color: AppColors.error),
              label: Text(context.tr('account_logout'), style: const TextStyle(color: AppColors.error)),
              style: OutlinedButton.styleFrom(
                side: const BorderSide(color: AppColors.error),
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
            ),
          ],
        ),
      )
            ),
          ],
        ),
      ),
    );
  }

  Widget _statsRow() {
    return Row(
      children: [
        Expanded(child: _statTile('📦', AppColors.primary, '${_stats.totalOrders + _stats.totalRides}', context.tr('account_total_orders_label'))),
        const SizedBox(width: 10),
        Expanded(child: _statTile('💰', AppColors.accent, _stats.totalSpent.toStringAsFixed(0), context.tr('account_total_spent_label'))),
        const SizedBox(width: 10),
        Expanded(child: _statTile('🚖', AppColors.primaryDark, '${_stats.totalRides}', context.tr('account_rides_count_label'))),
      ],
    );
  }

  Widget _statTile(String emoji, Color accent, String value, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
      decoration: BoxDecoration(
        color: context.surfaceColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: context.borderColor),
      ),
      child: Column(
        children: [
          Container(
            width: 34,
            height: 34,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: accent.withValues(alpha: 0.12), shape: BoxShape.circle),
            child: Text(emoji, style: const TextStyle(fontSize: 16)),
          ),
          const SizedBox(height: 8),
          Text(value, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w900, color: accent)),
          const SizedBox(height: 2),
          Text(label, textAlign: TextAlign.center, style: const TextStyle(fontSize: 10, color: AppColors.textFaint)),
        ],
      ),
    );
  }

  Widget _addressesSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(context.tr('account_addresses_title'), style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15)),
            TextButton.icon(
              onPressed: () => _addOrEditAddress(),
              icon: const Icon(Icons.add, size: 18),
              label: Text(context.tr('account_add_button')),
            ),
          ],
        ),
        if (_addresses.isEmpty)
          _emptyStateBox(context.tr('account_no_addresses'))
        else
          ..._addresses.map(_addressTile),
      ],
    );
  }

  Widget _addressTile(Map<String, dynamic> a) {
    final isDefault = a['is_default'] == true;
    final id = a['id'].toString();
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: context.surfaceColor,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: isDefault ? AppColors.primary : context.borderColor, width: isDefault ? 1.6 : 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Text(a['label'] as String? ?? '', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                    if (isDefault) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(color: AppColors.primaryLight, borderRadius: BorderRadius.circular(999)),
                        child: Text(context.tr('account_default_badge'), style: const TextStyle(fontSize: 10, color: AppColors.primary, fontWeight: FontWeight.w900)),
                      ),
                    ],
                  ],
                ),
              ),
              IconButton(
                icon: const Icon(Icons.edit_outlined, size: 18),
                onPressed: () => _addOrEditAddress(existing: a),
                visualDensity: VisualDensity.compact,
              ),
              IconButton(
                icon: const Icon(Icons.delete_outline, size: 18, color: AppColors.error),
                onPressed: () => _deleteAddress(id),
                visualDensity: VisualDensity.compact,
              ),
            ],
          ),
          if ((a['area'] as String?)?.isNotEmpty == true) Text(a['area'] as String, style: const TextStyle(fontSize: 11, color: AppColors.textFaint)),
          const SizedBox(height: 4),
          Text(a['address'] as String? ?? '', style: const TextStyle(fontSize: 12)),
          if (!isDefault) ...[
            const SizedBox(height: 8),
            TextButton(
              onPressed: () async {
                await _repo.setDefaultAddress(id, _session!.phone);
                await _load();
              },
              style: TextButton.styleFrom(padding: EdgeInsets.zero),
              child: Text(context.tr('account_make_default_button'), style: const TextStyle(fontSize: 11)),
            ),
          ],
        ],
      ),
    );
  }

  /// Average + count of the ratings the customer themselves gave drivers —
  /// computed locally from the already-fetched _reviews list (same shape
  /// RatingsRepository._summarize produces server-side for driverTrustBadge/
  /// customerReliability), so this card follows the exact same avg/count
  /// calculation as a driver's own profile card.
  RatingSummary get _givenSummary {
    final nums = _reviews.map((r) => (r['rating'] as num?)?.toDouble()).whereType<double>().toList();
    if (nums.isEmpty) return RatingSummary(0, 0);
    return RatingSummary(nums.reduce((a, b) => a + b) / nums.length, nums.length);
  }

  Widget _reviewsSection() {
    final s = _givenSummary;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(context.tr('account_my_ratings_for_drivers_title'), style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15)),
        const SizedBox(height: 10),
        Material(
          color: context.surfaceColor,
          borderRadius: BorderRadius.circular(16),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: () => Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => RatingsListScreen(
                title: context.tr('account_my_ratings_for_drivers_title'),
                summary: s,
                reviews: _reviews,
                countLabel: context.tr('account_ratings_for_drivers_count_label'),
                emptyMessage: context.tr('account_no_ratings_given'),
              ),
            )),
            child: Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(color: context.surfaceColor, borderRadius: BorderRadius.circular(16), boxShadow: const [
                BoxShadow(color: Color(0x11000000), blurRadius: 8, offset: Offset(0, 2)),
              ]),
              child: Row(
                children: [
                  Text(
                    s.isNew ? '🆕' : (s.avg >= 4.5 ? '😍' : s.avg >= 3.5 ? '🙂' : s.avg >= 2.5 ? '😐' : '🙁'),
                    style: const TextStyle(fontSize: 32),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          s.isNew ? context.tr('account_no_ratings_given') : s.avg.toStringAsFixed(1),
                          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
                        ),
                        Text(
                          s.isNew ? context.tr('account_ratings_will_appear') : '${s.count} ${context.tr('account_ratings_for_drivers_count_label')}',
                          style: const TextStyle(fontSize: 12, color: AppColors.textFaint),
                        ),
                      ],
                    ),
                  ),
                  const Icon(Icons.chevron_left, color: AppColors.textFaint),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _driverNotesSection() {
    final s = _reliability;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(context.tr('account_drivers_notes_title'), style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15)),
        const SizedBox(height: 10),
        Material(
          color: context.surfaceColor,
          borderRadius: BorderRadius.circular(16),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: () => Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => RatingsListScreen(
                title: context.tr('account_drivers_notes_title'),
                summary: s,
                reviews: _driverNotes,
                countLabel: context.tr('account_ratings_from_drivers_count_label'),
                emptyMessage: context.tr('account_no_driver_notes_message'),
              ),
            )),
            child: Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(color: context.surfaceColor, borderRadius: BorderRadius.circular(16), boxShadow: const [
                BoxShadow(color: Color(0x11000000), blurRadius: 8, offset: Offset(0, 2)),
              ]),
              child: Row(
                children: [
                  Text(
                    s.isNew ? '🆕' : (s.avg >= 4.5 ? '😍' : s.avg >= 3.5 ? '🙂' : s.avg >= 2.5 ? '😐' : '🙁'),
                    style: const TextStyle(fontSize: 32),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          s.isNew ? context.tr('account_no_ratings_received') : s.avg.toStringAsFixed(1),
                          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
                        ),
                        Text(
                          s.isNew ? context.tr('account_ratings_will_appear_after_ride') : '${s.count} ${context.tr('account_ratings_from_drivers_count_label')}',
                          style: const TextStyle(fontSize: 12, color: AppColors.textFaint),
                        ),
                      ],
                    ),
                  ),
                  if (s.isTrusted)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(color: AppColors.success.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(999)),
                      child: Text(context.tr('account_trusted_customer_badge'), style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w900, color: AppColors.success)),
                    ),
                  const SizedBox(width: 4),
                  const Icon(Icons.chevron_left, color: AppColors.textFaint),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  // Delegates to KeyValueRow (shared/widgets/key_value_row.dart) — see
  // that widget's doc comment for why.
  Widget _infoRow(IconData icon, String label, String value) => KeyValueRow(label: label, value: value, icon: icon);

  /// Same white-bordered-card look every non-empty tile on this screen now
  /// uses, so an empty section reads as "part of the same list" rather than
  /// a leftover solid-tint box.
  Widget _emptyStateBox(String message) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: context.surfaceColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: context.borderColor),
      ),
      child: Center(
        child: Text(message, textAlign: TextAlign.center, style: const TextStyle(color: AppColors.textFaint, fontSize: 12)),
      ),
    );
  }
}
