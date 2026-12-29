import 'package:flutter/material.dart';
import '../../core/session.dart';
import '../../core/theme.dart';

/// Clears the stale local session and re-enters the flavor's _SessionGate
/// at '/home' (app.dart), which falls through to LoginScreen since there's
/// no session left — same navigation LogoutButton uses.
Future<void> _reauthenticate(BuildContext context) async {
  await SessionStore.clear();
  if (context.mounted) {
    Navigator.of(context).pushNamedAndRemoveUntil('/home', (route) => false);
  }
}

/// Shown instead of a plain "please log in" toast when
/// ApiSession.hasNoSessionAtAll() is true: this device's locally-
/// "remembered" login predates the token layer those actions need, so no
/// amount of retrying — or even believing you're logged in, since the
/// rest of the app still shows you as signed in — fixes it. Only an
/// actual re-login does, so this gives the user a button that does
/// exactly that instead of a dead-end toast they have no way to act on.
void showReauthRequiredSnackBar(BuildContext context, {String? message}) {
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(message ?? 'يجب تسجيل الدخول مرة أخرى لاستخدام هذه الميزة'),
      duration: const Duration(seconds: 6),
      action: SnackBarAction(
        label: 'تسجيل الدخول',
        onPressed: () => _reauthenticate(context),
      ),
    ),
  );
}

/// Full-screen/empty-state variant of the same prompt, for a screen (e.g.
/// used_goods_orders_screen.dart) where the list came back empty
/// specifically because this device was never signed in through the
/// token layer — not because there's genuinely nothing to show — so a
/// plain "no orders yet" message would be misleading.
class ReauthRequiredView extends StatelessWidget {
  final String message;
  const ReauthRequiredView({super.key, this.message = 'يجب تسجيل الدخول مرة أخرى لعرض هذا المحتوى'});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.lock_outline, size: 40, color: AppColors.textFaint),
          const SizedBox(height: 12),
          Text(message, textAlign: TextAlign.center, style: const TextStyle(color: AppColors.textFaint)),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: () => _reauthenticate(context),
            child: const Text('تسجيل الدخول'),
          ),
        ],
      ),
    );
  }
}
