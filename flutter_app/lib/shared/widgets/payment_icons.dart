import 'package:flutter/material.dart';

/// Shared icon/color per payment method and wallet provider — used
/// everywhere a payment method or wallet provider is picked or displayed
/// (checkout_sheet.dart, rides_screen.dart, airport_screen.dart,
/// merchant_settings_screen.dart, driver_profile_screen.dart,
/// order_invoice_screen.dart, ride_tracking_screen.dart). No real brand
/// logos (trademarked assets, not bundled with this app) — each provider
/// gets a distinct Material icon plus its commonly-recognized brand color
/// instead, just enough to tell them apart at a glance.
IconData paymentMethodIcon(String key) {
  switch (key) {
    case 'كاش':
    case 'cash':
      return Icons.payments_outlined;
    case 'تحويل بنكي':
    case 'bank':
      return Icons.account_balance_outlined;
    case 'محفظة':
    case 'wallet':
      return Icons.account_balance_wallet_outlined;
    default:
      return Icons.payment_outlined;
  }
}

Color paymentMethodColor(String key) {
  switch (key) {
    case 'كاش':
    case 'cash':
      return const Color(0xFF16A34A);
    case 'تحويل بنكي':
    case 'bank':
      return const Color(0xFF2563EB);
    case 'محفظة':
    case 'wallet':
      return const Color(0xFF7C3AED);
    default:
      return const Color(0xFF6B7280);
  }
}

IconData walletProviderIcon(String key) {
  switch (key) {
    case 'vodafone':
      return Icons.sim_card_outlined;
    case 'orange':
      return Icons.wifi_calling_3_outlined;
    case 'etisalat':
      return Icons.signal_cellular_alt_outlined;
    case 'instapay':
      return Icons.bolt_outlined;
    case 'bank':
      return Icons.account_balance_outlined;
    default:
      return Icons.account_balance_wallet_outlined;
  }
}

Color walletProviderColor(String key) {
  switch (key) {
    case 'vodafone':
      return const Color(0xFFE60000);
    case 'orange':
      return const Color(0xFFFF7900);
    case 'etisalat':
      return const Color(0xFF078930);
    case 'instapay':
      return const Color(0xFF1E40AF);
    case 'bank':
      return const Color(0xFF334155);
    default:
      return const Color(0xFF6B7280);
  }
}
