import 'package:flutter/material.dart';

import '../../core/contact_launcher.dart';
import '../../core/i18n.dart';
import '../../core/session.dart';
import '../../core/theme.dart';
import '../../shared/widgets/branded_header.dart';
import 'favorites_repository.dart';

class FavoriteDriversScreen extends StatefulWidget {
  const FavoriteDriversScreen({super.key});

  @override
  State<FavoriteDriversScreen> createState() => _FavoriteDriversScreenState();
}

class _FavoriteDriversScreenState extends State<FavoriteDriversScreen> {
  final _repo = FavoritesRepository();
  List<FavoriteDriver>? _drivers;
  String? _phone;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final session = await SessionStore.load();
    if (session == null) return;
    final drivers = await _repo
        .list(session.phone)
        .catchError((_) => <FavoriteDriver>[]);
    if (!mounted) return;
    setState(() {
      _phone = session.phone;
      _drivers = drivers;
    });
  }

  Future<void> _remove(FavoriteDriver d) async {
    if (_phone == null) return;
    await _repo.toggle(_phone!, d.phone);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final drivers = _drivers;
    return Scaffold(
      backgroundColor: context.mutedSurface,
      body: SafeArea(
        child: Column(
          children: [
            BrandedHeader(title: '⭐ ${context.tr('favorites_appbar_title')}'),
            Expanded(
              child: SafeArea(
                top: false,
                child: drivers == null
                    ? const Center(child: CircularProgressIndicator())
                    : drivers.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            context.tr('favorites_empty'),
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: AppColors.textFaint),
                          ),
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.all(16),
                        itemCount: drivers.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 10),
                        itemBuilder: (context, i) {
                          final d = drivers[i];
                          return Container(
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: context.surfaceColor,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(color: context.borderColor),
                            ),
                            child: Row(
                              children: [
                                const CircleAvatar(
                                  backgroundColor: AppColors.primaryLight,
                                  child: Text('🚖'),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Text(
                                    d.name.isNotEmpty
                                        ? d.name
                                        : context.tr(
                                            'favorites_driver_fallback',
                                          ),
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w900,
                                      fontSize: 14,
                                    ),
                                  ),
                                ),
                                IconButton(
                                  onPressed: () => callPhone(d.phone),
                                  icon: const Icon(
                                    Icons.call,
                                    color: AppColors.success,
                                  ),
                                ),
                                IconButton(
                                  onPressed: () => _remove(d),
                                  icon: const Icon(
                                    Icons.favorite,
                                    color: AppColors.error,
                                  ),
                                ),
                              ],
                            ),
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
}
