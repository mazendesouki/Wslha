import 'package:flutter/material.dart';
import '../../core/i18n.dart';
import '../../core/theme.dart';
import 'branded_header.dart';

/// Explicit "coming soon" screen for the features not built in this pass
/// (courier, delivery, orders history, profile, settings, merchant/driver
/// dashboards) — deliberately shown instead of a broken/dead link, per the
/// plan's phased scope.
class PlaceholderScreen extends StatelessWidget {
  final String title;
  final String emoji;

  const PlaceholderScreen({super.key, required this.title, required this.emoji});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            BrandedHeader(title: title),
            Expanded(
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(emoji, style: const TextStyle(fontSize: 56)),
                    const SizedBox(height: 16),
                    Text(
                      title,
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      context.tr('placeholder_coming_soon'),
                      style: const TextStyle(color: AppColors.textFaint),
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
}
