import 'package:flutter/material.dart';

import '../../core/i18n.dart';
import '../../core/session.dart';
import '../../core/theme.dart';
import '../../shared/widgets/app_network_image.dart';
import '../../shared/widgets/branded_header.dart';
import '../stores/store_detail_screen.dart';
import '../stores/stores_models.dart';
import 'favorites_repository.dart';

/// Dedicated list of stores a customer has favorited (security-298,
/// stores 2027 spec section 8) -- same screen shape as the existing
/// FavoriteDriversScreen (same repository file, same remove-via-
/// re-toggle pattern), just for stores instead of drivers.
class FavoriteStoresScreen extends StatefulWidget {
  const FavoriteStoresScreen({super.key});

  @override
  State<FavoriteStoresScreen> createState() => _FavoriteStoresScreenState();
}

class _FavoriteStoresScreenState extends State<FavoriteStoresScreen> {
  final _repo = FavoritesRepository();
  List<StoreRow>? _stores;
  String? _phone;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final session = await SessionStore.load();
    if (session == null) {
      if (mounted) setState(() => _stores = const []);
      return;
    }
    final stores = await _repo.listFavoriteStores(session.phone).catchError((_) => <StoreRow>[]);
    if (!mounted) return;
    setState(() {
      _phone = session.phone;
      _stores = stores;
    });
  }

  Future<void> _remove(StoreRow s) async {
    final phone = _phone;
    if (phone == null) return;
    await _repo.toggleFavoriteStore(phone, s.id);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final stores = _stores;
    return Scaffold(
      backgroundColor: context.mutedSurface,
      body: SafeArea(
        child: Column(
          children: [
            BrandedHeader(title: '⭐ ${context.tr('favorite_stores_appbar_title')}'),
            Expanded(
              child: SafeArea(
                top: false,
                child: stores == null
                    ? const Center(child: CircularProgressIndicator())
                    : stores.isEmpty
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Text('🏪', style: TextStyle(fontSize: 40)),
                                  const SizedBox(height: 12),
                                  Text(
                                    context.tr('favorite_stores_empty'),
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(color: AppColors.textFaint),
                                  ),
                                ],
                              ),
                            ),
                          )
                        : ListView.separated(
                            padding: const EdgeInsets.all(16),
                            itemCount: stores.length,
                            separatorBuilder: (_, _) => const SizedBox(height: 10),
                            itemBuilder: (context, i) {
                              final s = stores[i];
                              return Container(
                                padding: const EdgeInsets.all(14),
                                decoration: BoxDecoration(
                                  color: context.surfaceColor,
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(color: context.borderColor),
                                ),
                                child: Row(
                                  children: [
                                    if (s.coverImageUrl != null && s.coverImageUrl!.isNotEmpty)
                                      AppNetworkImage(
                                        url: s.coverImageUrl!,
                                        width: 48,
                                        height: 48,
                                        borderRadius: BorderRadius.circular(12),
                                        onTapOpenFullScreen: false,
                                      )
                                    else
                                      CircleAvatar(backgroundColor: AppColors.primaryLight, child: Text(s.emoji)),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: InkWell(
                                        onTap: () => Navigator.of(context).push(
                                          MaterialPageRoute(builder: (_) => StoreDetailScreen(store: s)),
                                        ),
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(s.name, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14)),
                                            const SizedBox(height: 2),
                                            Text(
                                              s.tagline.isNotEmpty ? s.tagline : s.category,
                                              style: const TextStyle(fontSize: 11, color: AppColors.textFaint),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                    IconButton(
                                      onPressed: () => _remove(s),
                                      icon: const Icon(Icons.favorite, color: AppColors.error),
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
