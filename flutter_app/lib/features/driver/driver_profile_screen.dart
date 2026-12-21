import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../../core/date_format_ar.dart';
import '../../core/feature_flags.dart';
import '../../core/i18n.dart';
import '../../core/pricing_settings.dart';
import '../../core/services/quality_tier.dart';
import '../../core/session.dart';
import '../../core/supabase_client.dart';
import '../../core/theme.dart';
import '../../shared/widgets/app_network_image.dart';
import '../../shared/widgets/branded_header.dart';
import '../../shared/widgets/key_value_row.dart';
import '../../shared/widgets/payment_icons.dart';
import '../account/account_repository.dart';
import '../ratings/ratings_list_screen.dart';
import '../ratings/ratings_repository.dart';
import '../referrals/referral_screen.dart';
import 'change_vehicle_screen.dart';
import 'driver_repository.dart';
import 'driver_work_sessions_screen.dart';
import 'vehicle_service_monthly_report_screen.dart';
import 'vehicle_service_repository.dart';

/// The driver's own profile tab — replaces the generic AccountScreen for
/// the driver flavor only (customer/merchant still use AccountScreen).
/// Pulls together things that previously had nowhere to show up: the
/// customer's ratings after a completed ride (bug report — the data was
/// always being saved, just never displayed anywhere in the driver app),
/// a level badge driven by rating count, the driver's own uploadable
/// profile photo (new — accounts had no avatar column before), the car
/// photo/model from driver_applications (existing KYC data, never surfaced
/// post-approval), and the trip-count breakdown by service type.
class DriverProfileScreen extends StatefulWidget {
  final UserSession session;
  const DriverProfileScreen({super.key, required this.session});

  @override
  State<DriverProfileScreen> createState() => DriverProfileScreenState();
}

/// Public (not `_`-prefixed) so DriverHomeShell can hold a
/// `GlobalKey<DriverProfileScreenState>` and call refresh() when the "حسابي"
/// tab is (re)selected — this screen sits inside an IndexedStack, so
/// switching tabs back to it does NOT re-run initState()/_load(), which is
/// why the trip totals/ratings looked frozen even right after finishing a
/// ride (same bug/fix as the customer account screen).
class DriverProfileScreenState extends State<DriverProfileScreen> {
  final _accountRepo = AccountRepository();
  final _driverRepo = DriverRepository();
  final _picker = ImagePicker();

  Map<String, dynamic>? _account;
  Map<String, dynamic>? _vehicle;
  // Wallet-number fields (db/security-233) — prefilled once from the first
  // _vehicle fetch only (see _load()), same reasoning as
  // merchant_settings_screen.dart's live-sync guard: a later refresh
  // shouldn't overwrite text the driver is mid-typing.
  bool _walletFieldsInitialized = false;
  bool _savingWallets = false;
  final _vodafoneCtrl = TextEditingController();
  final _orangeCtrl = TextEditingController();
  final _etisalatCtrl = TextEditingController();
  final _instapayCtrl = TextEditingController();
  Map<String, dynamic> _stats = {};
  (int, int) _progress = (0, 0);
  String _earningsPeriod = 'week';
  List<({DateTime periodStart, int trips, double earnings})> _earnings = [];
  bool _earningsLoading = true;
  RatingSummary _ratingSummary = RatingSummary(0, 0);
  List<Map<String, dynamic>> _reviews = [];
  // Driver Intelligence module 1 (db/security-199/201) — null means
  // either "not enough rating history yet" or "fetch failed", and the
  // card below is simply omitted in both cases, same as _vehicle.
  int? _performanceScore;
  bool _loading = true;
  bool _uploadingAvatar = false;

  // Quality-tier self-declaration (db/security-251) — dynamic, admin-
  // managed list (replaces the old fixed has_ac/is_clean/is_modern
  // toggles). _qualityTiers is every currently active tier; _myQualityTags
  // is which of them this driver currently holds.
  List<QualityTier> _qualityTiers = [];
  Set<String> _myQualityTags = {};

  // Maintenance summary (db/security-224/225, Phase 3) — this month's
  // spend/count + the single most urgent due/overdue catalog item, if
  // any. Best-effort like every other section here: a failure just
  // leaves these empty and the card hides itself rather than blocking
  // the rest of the profile from loading.
  final _vsRepo = VehicleServiceRepository();
  List<VehicleServiceMonthlyTotal> _maintenanceMonthTotals = [];
  MaintenanceDueStatus? _mostUrgentMaintenance;

  // Ratings arrive on THIS device from a rating another party (the
  // customer) submits on THEIRS — a tab-reselect refresh on the driver's
  // own phone can never see that. db/security-246 — ratings lost its open
  // SELECT grant on driver_phone (it leaked every phone/name tied to
  // every review on the platform), so the raw .stream() subscriptions
  // this used no longer work (a filter on an ungranted column is blocked
  // the same as selecting it); short-interval polling via
  // get_my_driver_reviews instead, same pattern as the wallet-updates/
  // orders-rides live views elsewhere in this app. The RPC already
  // matches both phone formats in one call, so this collapses the two
  // streams into one poll.
  List<Map<String, dynamic>> _reviewsPolled = [];
  Timer? _ratingsPollTimer;

  @override
  void initState() {
    super.initState();
    _load();
    _pollRatings();
    _ratingsPollTimer = Timer.periodic(
      const Duration(seconds: 6),
      (_) => _pollRatings(),
    );
  }

  Future<void> _pollRatings() async {
    try {
      final rows = await sb.rpc(
        'get_my_driver_reviews',
        params: {'p_phone': widget.session.phone, 'p_limit': 20},
      );
      if (!mounted) return;
      setState(
        () => _reviewsPolled = List<Map<String, dynamic>>.from(rows as List),
      );
      _recomputeRatings();
    } catch (_) {}
  }

  @override
  void dispose() {
    _ratingsPollTimer?.cancel();
    _vodafoneCtrl.dispose();
    _orangeCtrl.dispose();
    _etisalatCtrl.dispose();
    _instapayCtrl.dispose();
    super.dispose();
  }

  void _recomputeRatings() {
    // get_my_driver_reviews already filters rated_by='customer' and sorts
    // newest-first server-side.
    final rows = _reviewsPolled;
    final nums = rows
        .map((r) => (r['rating'] as num?)?.toDouble())
        .whereType<double>()
        .toList();
    if (!mounted) return;
    setState(() {
      _ratingSummary = nums.isEmpty
          ? RatingSummary(0, 0)
          : RatingSummary(
              nums.reduce((a, b) => a + b) / nums.length,
              nums.length,
            );
      _reviews = rows.take(20).toList();
    });
  }

  /// Called by DriverHomeShell when the "حسابي" tab is selected again.
  Future<void> refresh() => _load();

  Future<void> _load() async {
    final phone = widget.session.phone;
    // Each call is independently defensive — the profile as a whole
    // (photo, name, ratings) shouldn't go blank just because one section
    // (e.g. vehicle info, if a driver_applications column is missing on
    // an older row) throws. A diagnostic error banner briefly lived here to
    // chase down why trip totals/ratings read as permanently empty — root
    // cause was two real DB bugs (see db/security-33-fix-trip-stats-and-tags.sql):
    // get_driver_trip_stats() compared a text column to a uuid one without a
    // cast, and ratings.tags didn't exist yet on this project (security-24
    // had never actually been run here) — both now fixed server-side.
    // Ratings themselves are no longer fetched here — see the polled
    // _pollRatings()/_reviewsPolled started in initState().
    final results = await Future.wait([
      _accountRepo.lookupAccount(phone).catchError((_) => null),
      _driverRepo.fetchVehicleInfo(phone).catchError((_) => null),
      _driverRepo.fetchTripStats(phone).catchError((_) => <String, dynamic>{}),
      _driverRepo.fetchProgress(phone).catchError((_) => (0, 0)),
      _driverRepo.fetchPerformanceScore(phone).catchError((_) => null),
      QualityTiersRepository.getActiveTiers().catchError(
        (_) => <QualityTier>[],
      ),
      QualityTiersRepository.getDriverTags(phone).catchError((_) => <String>[]),
    ]);
    if (!mounted) return;
    setState(() {
      _account = results[0] as Map<String, dynamic>?;
      _vehicle = results[1] as Map<String, dynamic>?;
      _stats = results[2] as Map<String, dynamic>;
      _progress = results[3] as (int, int);
      _performanceScore = results[4] as int?;
      _qualityTiers = results[5] as List<QualityTier>;
      _myQualityTags = (results[6] as List<String>).toSet();
      _loading = false;
    });
    if (!_walletFieldsInitialized && _vehicle != null) {
      _walletFieldsInitialized = true;
      final w =
          (_vehicle!['wallet_numbers'] as Map?)?.cast<String, dynamic>() ?? {};
      _vodafoneCtrl.text = w['vodafone'] as String? ?? '';
      _orangeCtrl.text = w['orange'] as String? ?? '';
      _etisalatCtrl.text = w['etisalat'] as String? ?? '';
      _instapayCtrl.text = w['instapay'] as String? ?? '';
    }
    await _loadEarnings();
    await _loadMaintenanceSummary();
  }

  Future<void> _loadMaintenanceSummary() async {
    final phone = widget.session.phone;
    final now = DateTime.now();
    final results = await Future.wait([
      _vsRepo
          .getMonthlyTotals(phone, now.year, now.month)
          .catchError((_) => <VehicleServiceMonthlyTotal>[]),
      _vsRepo
          .getMaintenanceDueStatus(phone)
          .catchError((_) => <MaintenanceDueStatus>[]),
    ]);
    if (!mounted) return;
    final due = results[1] as List<MaintenanceDueStatus>;
    // Same priority order as vehicle_service_screen.dart's due-status
    // banner: overdue first (most overdue — i.e. most km/time past the
    // interval — first within that), then due_soon, else nothing shown.
    MaintenanceDueStatus? urgent;
    final overdue = due.where((i) => i.status == 'overdue').toList()
      ..sort((a, b) => (b.kmSince ?? 0).compareTo(a.kmSince ?? 0));
    final dueSoon = due.where((i) => i.status == 'due_soon').toList()
      ..sort((a, b) => (b.kmSince ?? 0).compareTo(a.kmSince ?? 0));
    if (overdue.isNotEmpty) {
      urgent = overdue.first;
    } else if (dueSoon.isNotEmpty) {
      urgent = dueSoon.first;
    }
    setState(() {
      _maintenanceMonthTotals = results[0] as List<VehicleServiceMonthlyTotal>;
      _mostUrgentMaintenance = urgent;
    });
  }

  Future<void> _loadEarnings() async {
    if (mounted) setState(() => _earningsLoading = true);
    final rows = await _driverRepo
        .fetchEarningsBreakdown(
          widget.session.phone,
          period: _earningsPeriod,
          periods: _earningsPeriod == 'month' ? 6 : 8,
        )
        .catchError(
          (_) => <({DateTime periodStart, int trips, double earnings})>[],
        );
    if (!mounted) return;
    setState(() {
      _earnings = rows;
      _earningsLoading = false;
    });
  }

  Future<ImageSource?> _chooseImageSource() {
    return showModalBottomSheet<ImageSource>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Wrap(
          children: [
            ListTile(
              leading: const Icon(Icons.camera_alt_outlined),
              title: Text(context.tr('driver_profile_pick_camera')),
              onTap: () => Navigator.pop(sheetContext, ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: Text(context.tr('driver_profile_pick_gallery')),
              onTap: () => Navigator.pop(sheetContext, ImageSource.gallery),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _pickAvatar() async {
    final source = await _chooseImageSource();
    if (source == null) return;
    try {
      final shot = await _picker.pickImage(
        source: source,
        imageQuality: 85,
        maxWidth: 800,
      );
      if (shot == null) return;
      setState(() => _uploadingAvatar = true);
      final bytes = await File(shot.path).readAsBytes();
      final ext = shot.path.split('.').last.toLowerCase();
      final url = await _accountRepo.uploadAvatar(
        widget.session.phone,
        bytes,
        ext.isEmpty ? 'jpg' : ext,
      );
      if (!mounted) return;
      if (url == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(context.tr('driver_profile_avatar_upload_failed')),
          ),
        );
        return;
      }
      await _load();
    } catch (e) {
      // Without this, an exception mid-upload (e.g. the camera capture
      // never producing a readable file) left _uploadingAvatar stuck true
      // forever — an endless spinner with no error shown, since nothing
      // downstream of the throw point ever ran.
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${context.tr('driver_profile_avatar_capture_error_prefix')} $e',
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _uploadingAvatar = false);
    }
  }

  Future<void> _editProfile() async {
    final nameCtrl = TextEditingController(
      text: _account?['name'] as String? ?? widget.session.name,
    );
    final cityCtrl = TextEditingController(
      text: _account?['city'] as String? ?? widget.session.city ?? '',
    );
    final originalEmail = _account?['email'] as String? ?? '';
    final emailCtrl = TextEditingController(text: originalEmail);
    final passwordCtrl = TextEditingController();
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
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
              Text(
                context.tr('driver_profile_edit_title'),
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: nameCtrl,
                decoration: InputDecoration(
                  labelText: context.tr('driver_profile_edit_name_label'),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: cityCtrl,
                decoration: InputDecoration(
                  labelText: context.tr('driver_profile_edit_city_label'),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: emailCtrl,
                keyboardType: TextInputType.emailAddress,
                textDirection: TextDirection.ltr,
                decoration: InputDecoration(
                  labelText: context.tr('driver_profile_edit_email_label'),
                ),
                onChanged: (_) => setSheetState(() {}),
              ),
              // Changing the email needs a password check (update_account_email,
              // security-47) — an unverified email change would let someone
              // hijack the account via "forgot password".
              if (emailCtrl.text.trim().toLowerCase() !=
                  originalEmail.trim().toLowerCase()) ...[
                const SizedBox(height: 12),
                TextField(
                  controller: passwordCtrl,
                  obscureText: true,
                  decoration: InputDecoration(
                    labelText: context.tr(
                      'driver_profile_edit_password_confirm_label',
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 20),
              ElevatedButton(
                onPressed: () => Navigator.of(sheetContext).pop(true),
                child: Text(context.tr('driver_profile_edit_save')),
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
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(context.tr('driver_profile_edit_password_required')),
          ),
        );
        return;
      }
      final ok = await _accountRepo.updateEmail(
        widget.session.phone,
        passwordCtrl.text,
        newEmail,
      );
      if (!ok) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(context.tr('driver_profile_edit_wrong_password')),
          ),
        );
        return;
      }
    }
    await _accountRepo.updateProfile(
      widget.session.phone,
      name: nameCtrl.text.trim(),
      city: cityCtrl.text.trim(),
    );
    await _load();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(context.tr('driver_profile_edit_saved'))),
    );
  }

  Future<void> _logout() async {
    await SessionStore.clear();
    if (!mounted) return;
    Navigator.of(context).pushNamedAndRemoveUntil('/home', (route) => false);
  }

  int _typeTrips(String rideType) {
    final list = (_stats['by_type'] as List?) ?? [];
    for (final row in list) {
      if (row['ride_type'] == rideType)
        return ((row['trips'] as num?) ?? 0).toInt();
    }
    return 0;
  }

  int get _storeOrderTrips =>
      ((_stats['store_orders']?['trips'] as num?) ?? 0).toInt();

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final name = _account?['name'] as String? ?? widget.session.name;
    final email = _account?['email'] as String?;
    final city = _account?['city'] as String? ?? widget.session.city;
    final avatarUrl = _account?['avatar_url'] as String?;
    final level = levelForRatingCount(_ratingSummary.count);
    final next = nextLevelFor(_ratingSummary.count);

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            BrandedHeader(title: context.tr('driver_profile_title')),
            Expanded(
              child: RefreshIndicator(
                onRefresh: _load,
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    _buildHeader(name, avatarUrl, level, next),
                    if (FeatureFlags.dailyGoalEnabled) ...[
                      const SizedBox(height: 16),
                      _buildGoalCard(),
                    ],
                    const SizedBox(height: 16),
                    _buildRatingCard(),
                    if (_performanceScore != null) ...[
                      const SizedBox(height: 16),
                      _buildPerformanceScoreCard(_performanceScore!),
                    ],
                    const SizedBox(height: 16),
                    _buildTripStats(),
                    const SizedBox(height: 16),
                    _buildEarningsReportCard(),
                    if (_vehicle != null) ...[
                      const SizedBox(height: 16),
                      _buildVehicleCard(),
                      const SizedBox(height: 16),
                      _buildMaintenanceSummaryCard(),
                    ],
                    const SizedBox(height: 16),
                    _buildWalletNumbersCard(),
                    const SizedBox(height: 16),
                    _buildInfoCard(city, email),
                    const SizedBox(height: 16),
                    OutlinedButton.icon(
                      onPressed: _editProfile,
                      icon: const Icon(Icons.edit_outlined),
                      label: Text(context.tr('driver_profile_edit_button')),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                    ),
                    const SizedBox(height: 10),
                    OutlinedButton.icon(
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => DriverWorkSessionsScreen(phone: widget.session.phone),
                        ),
                      ),
                      icon: const Icon(Icons.history_outlined),
                      label: Text(context.tr('driver_profile_sessions_button')),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                    ),
                    const SizedBox(height: 10),
                    OutlinedButton.icon(
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => ChangeVehicleScreen(phone: widget.session.phone),
                        ),
                      ),
                      icon: const Icon(Icons.directions_car_outlined),
                      label: Text(context.tr('driver_profile_vehicle_change_button')),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                    ),
                    if (FeatureFlags.referralEnabled) ...[
                      const SizedBox(height: 10),
                      OutlinedButton.icon(
                        onPressed: () => Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => const ReferralScreen(),
                          ),
                        ),
                        icon: const Icon(Icons.card_giftcard_outlined),
                        label: Text(
                          context.tr('driver_profile_referral_button'),
                        ),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    OutlinedButton.icon(
                      onPressed: _logout,
                      icon: const Icon(Icons.logout, color: AppColors.error),
                      label: Text(
                        context.tr('driver_profile_logout'),
                        style: const TextStyle(color: AppColors.error),
                      ),
                      style: OutlinedButton.styleFrom(
                        side: const BorderSide(color: AppColors.error),
                        padding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(
    String name,
    String? avatarUrl,
    DriverLevel level,
    DriverLevel? next,
  ) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [AppColors.primary, AppColors.primaryDark],
        ),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        children: [
          Stack(
            clipBehavior: Clip.none,
            children: [
              CircleAvatar(
                radius: 38,
                backgroundColor: Colors.white24,
                // ResizeImage decodes at ~76px instead of the source's full
                // resolution — this is a 38px-radius avatar, never shown
                // bigger.
                backgroundImage: avatarUrl != null
                    ? ResizeImage(
                        NetworkImage(avatarUrl),
                        width: (76 * MediaQuery.of(context).devicePixelRatio)
                            .round(),
                      )
                    : null,
                child: avatarUrl == null
                    ? const Text('👤', style: TextStyle(fontSize: 32))
                    : null,
              ),
              Positioned(
                bottom: -2,
                left: -2,
                child: GestureDetector(
                  onTap: _uploadingAvatar ? null : _pickAvatar,
                  child: Container(
                    padding: const EdgeInsets.all(6),
                    decoration: const BoxDecoration(
                      color: AppColors.accent,
                      shape: BoxShape.circle,
                    ),
                    child: _uploadingAvatar
                        ? const SizedBox(
                            height: 14,
                            width: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(
                            Icons.camera_alt,
                            size: 14,
                            color: Colors.white,
                          ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                name,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 17,
                  fontWeight: FontWeight.w900,
                ),
              ),
              if (_ratingSummary.isTrusted) ...[
                const SizedBox(width: 6),
                const Icon(Icons.verified, color: Color(0xFFFFD54F), size: 18),
              ],
            ],
          ),
          const SizedBox(height: 4),
          Text(
            widget.session.phone,
            style: const TextStyle(color: Colors.white70, fontSize: 12),
            textDirection: TextDirection.ltr,
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            decoration: BoxDecoration(
              color: Colors.white24,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              '${level.emoji} ${level.label}',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w900,
              ),
            ),
          ),
          if (next != null) ...[
            const SizedBox(height: 8),
            Text(
              '${context.tr('driver_profile_next_level_prefix')} ${next.minCount - _ratingSummary.count} ${context.tr('driver_profile_next_level_mid')} ${next.emoji} ${next.label}',
              style: const TextStyle(color: Colors.white60, fontSize: 11),
              textAlign: TextAlign.center,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildRatingCard() {
    final s = _ratingSummary;
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => RatingsListScreen(
              title: context.tr('driver_profile_ratings_title'),
              summary: s,
              reviews: _reviews,
              countLabel: context.tr('driver_profile_ratings_count_label'),
              emptyMessage: context.tr('driver_profile_ratings_empty'),
            ),
          ),
        ),
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(16),
            boxShadow: const [
              BoxShadow(
                color: Color(0x11000000),
                blurRadius: 8,
                offset: Offset(0, 2),
              ),
            ],
          ),
          child: Row(
            children: [
              Text(
                s.isNew
                    ? '🆕'
                    : (s.avg >= 4.5
                          ? '😍'
                          : s.avg >= 3.5
                          ? '🙂'
                          : s.avg >= 2.5
                          ? '😐'
                          : '🙁'),
                style: const TextStyle(fontSize: 32),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      s.isNew
                          ? context.tr('driver_profile_ratings_none_yet')
                          : s.avg.toStringAsFixed(1),
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    Text(
                      s.isNew
                          ? context.tr(
                              'driver_profile_ratings_none_yet_subtitle',
                            )
                          : '${s.count} ${context.tr('driver_profile_ratings_count_suffix')}',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.textFaint,
                      ),
                    ),
                  ],
                ),
              ),
              if (s.isTrusted)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.success.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    context.tr('driver_profile_trusted_driver'),
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w900,
                      color: AppColors.success,
                    ),
                  ),
                ),
              const SizedBox(width: 4),
              const Icon(Icons.chevron_left, color: AppColors.textFaint),
            ],
          ),
        ),
      ),
    );
  }

  /// Driver Intelligence module 1 (db/security-199/201) — only ever built
  /// when _performanceScore is non-null (see the build() call site), so no
  /// empty/placeholder state to handle here, unlike _buildRatingCard().
  Widget _buildPerformanceScoreCard(int score) {
    final color = score >= 80
        ? AppColors.success
        : score >= 60
        ? AppColors.accent
        : AppColors.error;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: const [
          BoxShadow(
            color: Color(0x11000000),
            blurRadius: 8,
            offset: Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            width: 48,
            height: 48,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.12),
              shape: BoxShape.circle,
            ),
            child: Text(
              '$score',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w900,
                color: color,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.tr('driver_profile_performance_score_title'),
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                Text(
                  context.tr('driver_profile_performance_score_subtitle'),
                  style: const TextStyle(
                    fontSize: 11,
                    color: AppColors.textFaint,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGoalCard() {
    final (today, week) = _progress;
    final dailyGoal = PricingSettings.driverDailyGoal;
    final weeklyGoal = PricingSettings.driverWeeklyGoal;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: const [
          BoxShadow(
            color: Color(0x11000000),
            blurRadius: 8,
            offset: Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.tr('driver_profile_goal_title'),
            style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14),
          ),
          const SizedBox(height: 12),
          _goalRow(context.tr('driver_profile_goal_today'), today, dailyGoal),
          const SizedBox(height: 12),
          _goalRow(context.tr('driver_profile_goal_week'), week, weeklyGoal),
        ],
      ),
    );
  }

  Widget _goalRow(String label, int done, int goal) {
    final ratio = goal > 0 ? (done / goal).clamp(0.0, 1.0) : 0.0;
    final reached = done >= goal;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              label,
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: AppColors.textFaint,
              ),
            ),
            Text(
              reached
                  ? context.tr('driver_profile_goal_reached')
                  : '$done / $goal ${context.tr('driver_profile_goal_progress_suffix')}',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w900,
                color: reached ? AppColors.success : AppColors.primary,
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        ClipRRect(
          borderRadius: BorderRadius.circular(999),
          child: LinearProgressIndicator(
            value: ratio,
            minHeight: 8,
            backgroundColor: const Color(0xFFE9ECEB),
            valueColor: AlwaysStoppedAnimation(
              reached ? AppColors.success : AppColors.primary,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildTripStats() {
    final overall = (_stats['overall'] as Map?) ?? {};
    final totalTrips = ((overall['trips'] as num?) ?? 0).toInt();
    final tiles = [
      ('🏙️', context.tr('driver_profile_trips_local'), _typeTrips('local')),
      (
        '🛣️',
        context.tr('driver_profile_trips_external'),
        _typeTrips('external'),
      ),
      ('✈️', context.tr('driver_profile_trips_airport'), _typeTrips('airport')),
      (
        '🛍️',
        context.tr('driver_profile_trips_store_orders'),
        _storeOrderTrips,
      ),
    ];
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: const [
          BoxShadow(
            color: Color(0x11000000),
            blurRadius: 8,
            offset: Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                context.tr('driver_profile_total_trips'),
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w900,
                ),
              ),
              Text(
                '${totalTrips + _storeOrderTrips}',
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w900,
                  color: AppColors.primary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          GridView.count(
            crossAxisCount: 2,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            crossAxisSpacing: 10,
            mainAxisSpacing: 10,
            childAspectRatio: 2.2,
            children: tiles.map((t) => _statTile(t.$1, t.$2, t.$3)).toList(),
          ),
        ],
      ),
    );
  }

  Widget _buildEarningsReportCard() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: const [
          BoxShadow(
            color: Color(0x11000000),
            blurRadius: 8,
            offset: Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                context.tr('driver_profile_earnings_title'),
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w900,
                ),
              ),
              _earningsPeriodToggle(),
            ],
          ),
          const SizedBox(height: 12),
          if (_earningsLoading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 24),
              child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
            )
          else if (_earnings.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Text(
                context.tr('driver_profile_earnings_empty'),
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.textFaint,
                ),
                textAlign: TextAlign.center,
              ),
            )
          else
            Column(children: _earnings.map(_earningsRow).toList()),
        ],
      ),
    );
  }

  Widget _earningsPeriodToggle() {
    Widget seg(String value, String label) {
      final selected = _earningsPeriod == value;
      return GestureDetector(
        onTap: selected
            ? null
            : () {
                setState(() => _earningsPeriod = value);
                _loadEarnings();
              },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: selected ? AppColors.primary : AppColors.primaryLight,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w900,
              color: selected ? Colors.white : AppColors.primaryDark,
            ),
          ),
        ),
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        seg('week', context.tr('driver_profile_earnings_weekly')),
        const SizedBox(width: 6),
        seg('month', context.tr('driver_profile_earnings_monthly')),
      ],
    );
  }

  Widget _earningsRow(
    ({DateTime periodStart, int trips, double earnings}) row,
  ) {
    final maxEarn = _earnings
        .map((e) => e.earnings)
        .fold<double>(0, (a, b) => a > b ? a : b);
    final ratio = maxEarn > 0 ? (row.earnings / maxEarn).clamp(0.0, 1.0) : 0.0;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                arDate(row.periodStart),
                style: const TextStyle(
                  fontSize: 11,
                  color: AppColors.textFaint,
                ),
              ),
              Text(
                '${row.earnings.toStringAsFixed(0)} ج.م · ${row.trips} ${context.tr('driver_profile_earnings_trips_suffix')}',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w900,
                  color: AppColors.primaryDark,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              value: ratio,
              minHeight: 6,
              backgroundColor: AppColors.primaryLight,
              valueColor: const AlwaysStoppedAnimation(AppColors.primary),
            ),
          ),
        ],
      ),
    );
  }

  Widget _statTile(String emoji, String label, int count) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: AppColors.primaryLight,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Text(emoji, style: const TextStyle(fontSize: 20)),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '$count',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w900,
                    color: AppColors.primaryDark,
                  ),
                ),
                Text(
                  label,
                  style: const TextStyle(
                    fontSize: 10,
                    color: AppColors.primaryDark,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// "ملخص الصيانة" — this month's spend/count (db/security-225) plus the
  /// single most urgent due/overdue catalog item, if any
  /// (get_maintenance_due_status, same source as vehicle_service_screen.dart's
  /// own due-status banner — this is just a compact one-item summary of
  /// it, not a duplicate of that full banner). Hidden entirely if there's
  /// nothing to show yet (no entries this month and nothing due) so it
  /// never displays an empty-looking card.
  Widget _buildMaintenanceSummaryCard() {
    final monthTotal = _maintenanceMonthTotals.fold<double>(
      0,
      (s, t) => s + t.totalCost,
    );
    final monthCount = _maintenanceMonthTotals.fold<int>(
      0,
      (s, t) => s + t.entriesCount,
    );
    final urgent = _mostUrgentMaintenance;
    if (monthCount == 0 && urgent == null) return const SizedBox.shrink();

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: const [
          BoxShadow(
            color: Color(0x11000000),
            blurRadius: 8,
            offset: Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '🔧 ملخص الصيانة',
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w900),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _statTile(
                  '💰',
                  'مصاريف الشهر: ${monthTotal.toStringAsFixed(0)} ج.م',
                  monthCount,
                ),
              ),
            ],
          ),
          if (urgent != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: urgent.status == 'overdue'
                    ? AppColors.error.withValues(alpha: 0.08)
                    : const Color(0xFFFFEDD5),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${urgent.status == 'overdue' ? '⛔' : '⏰'} الصيانة القادمة: ${urgent.labelAr}',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      color: urgent.status == 'overdue'
                          ? AppColors.error
                          : const Color(0xFFB45309),
                    ),
                  ),
                  if (urgent.intervalKm != null && urgent.kmSince != null) ...[
                    const SizedBox(height: 6),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(999),
                      child: LinearProgressIndicator(
                        value: (urgent.kmSince! / urgent.intervalKm!).clamp(
                          0.0,
                          1.0,
                        ),
                        minHeight: 6,
                        backgroundColor: Colors.white,
                        valueColor: AlwaysStoppedAnimation(
                          urgent.status == 'overdue'
                              ? AppColors.error
                              : const Color(0xFFB45309),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => VehicleServiceMonthlyReportScreen(
                    repo: _vsRepo,
                    driverPhone: widget.session.phone,
                  ),
                ),
              ),
              child: const Text('📊 التقارير التفصيلية'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildVehicleCard() {
    final v = _vehicle!;
    final photo =
        (v['vehicle_front_url'] as String?) ??
        (v['plate_photo_url'] as String?);
    // vehicle_year/vehicle_reg_number are numeric in some driver_applications
    // rows and text in others (depending on when the row was created) — use
    // toString() instead of an `as String?` cast, which threw
    // "type 'int' is not a subtype of type 'String?'" and blanked this whole
    // tab (an uncaught exception inside build() renders as an empty grey
    // box in release mode, not a crash dialog).
    final regNumber = v['vehicle_reg_number']?.toString();
    final year = v['vehicle_year']?.toString();
    final model = v['vehicle_model']?.toString();
    final color = v['vehicle_color']?.toString();
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: const [
          BoxShadow(
            color: Color(0x11000000),
            blurRadius: 8,
            offset: Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: photo != null
                    ? AppNetworkImage(url: photo, width: 72, height: 72)
                    : Container(
                        width: 72,
                        height: 72,
                        color: AppColors.primaryLight,
                        child: const Center(
                          child: Text('🚗', style: TextStyle(fontSize: 28)),
                        ),
                      ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.tr('driver_profile_vehicle_label'),
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.textFaint,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      [
                        model,
                        color,
                      ].where((e) => e != null && e.isNotEmpty).join(' — '),
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    if (regNumber != null && regNumber.isNotEmpty)
                      Text(
                        '${context.tr('driver_profile_vehicle_plate_prefix')} $regNumber',
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.textFaint,
                        ),
                      ),
                    if (year != null && year.isNotEmpty)
                      Text(
                        '${context.tr('driver_profile_vehicle_model_year_prefix')} $year',
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.textFaint,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
          const Divider(height: 22),
          for (int i = 0; i < _qualityTiers.length; i++) ...[
            if (i > 0) const SizedBox(height: 14),
            _qualityToggle(_qualityTiers[i]),
          ],
        ],
      ),
    );
  }

  /// db/security-233 — shown to a customer on the order tracking screen
  /// once this driver is assigned to a wallet-payment order, as an
  /// alternative to the merchant's own wallet numbers (security-232,
  /// already shown at checkout). Shown regardless of whether _vehicle
  /// exists yet (unlike the vehicle/maintenance cards above) since a
  /// driver can set these before their application is even approved.
  Widget _buildWalletNumbersCard() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: const [
          BoxShadow(
            color: Color(0x11000000),
            blurRadius: 8,
            offset: Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            context.tr('driver_profile_wallets_title'),
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w900),
          ),
          const SizedBox(height: 4),
          Text(
            context.tr('driver_profile_wallets_hint'),
            style: const TextStyle(fontSize: 11, color: AppColors.textFaint),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _vodafoneCtrl,
            keyboardType: TextInputType.phone,
            decoration: InputDecoration(
              labelText: context.tr('merchant_settings_wallet_vodafone'),
              prefixIcon: Icon(
                walletProviderIcon('vodafone'),
                color: walletProviderColor('vodafone'),
              ),
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _orangeCtrl,
            keyboardType: TextInputType.phone,
            decoration: InputDecoration(
              labelText: context.tr('merchant_settings_wallet_orange'),
              prefixIcon: Icon(
                walletProviderIcon('orange'),
                color: walletProviderColor('orange'),
              ),
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _etisalatCtrl,
            keyboardType: TextInputType.phone,
            decoration: InputDecoration(
              labelText: context.tr('merchant_settings_wallet_etisalat'),
              prefixIcon: Icon(
                walletProviderIcon('etisalat'),
                color: walletProviderColor('etisalat'),
              ),
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _instapayCtrl,
            decoration: InputDecoration(
              labelText: context.tr('merchant_settings_wallet_instapay'),
              prefixIcon: Icon(
                walletProviderIcon('instapay'),
                color: walletProviderColor('instapay'),
              ),
            ),
          ),
          const SizedBox(height: 12),
          ElevatedButton(
            onPressed: _savingWallets ? null : _saveWalletNumbers,
            child: _savingWallets
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : Text(context.tr('driver_profile_wallets_save')),
          ),
        ],
      ),
    );
  }

  Future<void> _saveWalletNumbers() async {
    setState(() => _savingWallets = true);
    try {
      await _driverRepo.setWalletNumbers(widget.session.phone, {
        'vodafone': _vodafoneCtrl.text.trim(),
        'orange': _orangeCtrl.text.trim(),
        'etisalat': _etisalatCtrl.text.trim(),
        'instapay': _instapayCtrl.text.trim(),
      });
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(context.tr('driver_profile_wallets_save_success')),
          backgroundColor: AppColors.success,
        ),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(context.tr('driver_profile_wallets_save_failed')),
          backgroundColor: AppColors.error,
        ),
      );
    } finally {
      if (mounted) setState(() => _savingWallets = false);
    }
  }

  /// A single quality tier (db/security-251, driver_quality_tags). Every
  /// tier except 'modern' is still self-declared — each toggle adds/
  /// removes this driver's tag and determines whether they're offered
  /// that tier's rides (accept_dispatch_offer() checks the same table
  /// server-side); the red warning is the only guard against a driver
  /// lying, since AC/cleanliness genuinely can't be verified automatically.
  ///
  /// 'modern' (db/security-264) is different: it's derived automatically
  /// from the driver's actual registered vehicle_year (>=
  /// get_min_vehicle_year(), synced server-side whenever their vehicle
  /// info changes) since that's real stored data, not something that
  /// needs an honor system — so it renders as a read-only status instead
  /// of an editable Switch, and set_driver_quality_tag rejects trying to
  /// toggle it directly anyway.
  Widget _qualityToggle(QualityTier tier) {
    final value = _myQualityTags.contains(tier.id);
    final label = LocaleController.locale.value.languageCode == 'ar'
        ? tier.labelAr
        : tier.labelEn;
    if (tier.id == 'modern') {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                '${tier.icon} $label'.trim(),
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: (value ? AppColors.success : AppColors.textFaint).withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  value
                      ? context.tr('driver_profile_modern_eligible_badge')
                      : context.tr('driver_profile_modern_not_eligible_badge'),
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: value ? AppColors.success : AppColors.textFaint,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            context.tr('driver_profile_modern_auto_note'),
            style: const TextStyle(fontSize: 10.5, color: AppColors.textFaint, fontWeight: FontWeight.w700),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              '${tier.icon} $label'.trim(),
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
            ),
            Switch(
              value: value,
              onChanged: (val) async {
                setState(() {
                  if (val) {
                    _myQualityTags = {..._myQualityTags, tier.id};
                  } else {
                    _myQualityTags = {..._myQualityTags}..remove(tier.id);
                  }
                });
                final ok = await QualityTiersRepository.setDriverTag(
                  widget.session.phone,
                  tier.id,
                  val,
                );
                if (!ok) {
                  if (!mounted) return;
                  setState(() {
                    if (value) {
                      _myQualityTags = {..._myQualityTags, tier.id};
                    } else {
                      _myQualityTags = {..._myQualityTags}..remove(tier.id);
                    }
                  });
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        context.tr('driver_profile_quality_toggle_save_failed'),
                      ),
                    ),
                  );
                }
              },
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          context.tr('driver_profile_quality_toggle_warning'),
          style: const TextStyle(
            fontSize: 10.5,
            color: Colors.red,
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    );
  }

  Widget _buildInfoCard(String? city, String? email) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: const [
          BoxShadow(
            color: Color(0x11000000),
            blurRadius: 8,
            offset: Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _infoRow(
            context.tr('driver_profile_info_city'),
            (city?.isNotEmpty == true)
                ? city!
                : context.tr('driver_profile_info_empty'),
          ),
          const Divider(height: 20),
          _infoRow(
            context.tr('driver_profile_info_email'),
            (email?.isNotEmpty == true)
                ? email!
                : context.tr('driver_profile_info_empty'),
          ),
        ],
      ),
    );
  }

  // Delegates to KeyValueRow (shared/widgets/key_value_row.dart) — see
  // that widget's doc comment for why.
  Widget _infoRow(String label, String value) =>
      KeyValueRow(label: label, value: value);
}
