// merchant_settings_screen.dart + merchant_home_screen.dart's new refresh/
// settings icons. Kept as its own file per the established parallel-batch
// pattern (see i18n.dart's merge comment).
const Map<String, Map<String, String>> batchPStrings = {
  'merchant_settings_tooltip': {'ar': 'الإعدادات', 'en': 'Settings'},
  'merchant_refresh_tooltip': {'ar': 'تحديث', 'en': 'Refresh'},
  'merchant_refresh_done': {'ar': '✅ البيانات محدّثة', 'en': '✅ Up to date'},
  'merchant_settings_title': {'ar': '⚙️ الإعدادات', 'en': '⚙️ Settings'},
  'merchant_settings_store_section': {'ar': '🏬 بيانات المتجر', 'en': '🏬 Store info'},
  'merchant_settings_store_name': {'ar': 'اسم المتجر', 'en': 'Store name'},
  'merchant_settings_store_tagline': {'ar': 'وصف قصير للمتجر', 'en': 'Short store description'},
  'merchant_settings_store_open': {'ar': 'المتجر مفتوح دلوقتي', 'en': 'Store is open now'},
  'merchant_settings_store_closed': {'ar': 'المتجر مغلق دلوقتي', 'en': 'Store is closed now'},
  'merchant_settings_store_open_hint': {'ar': 'لازم تأكيد كلمة المرور — عشان أي شخص في المحل مالوش يقفل المتجر غصب عنك', 'en': "Requires your password — so not just anyone in the restaurant can close the store"},
  'merchant_settings_confirm_password_title': {'ar': 'تأكيد كلمة المرور', 'en': 'Confirm password'},
  'merchant_settings_confirm_password_body': {'ar': 'لحماية متجرك، أكّد كلمة مرور حسابك قبل تغيير حالة الفتح/الغلق.', 'en': "To protect your store, confirm your account password before changing the open/closed state."},
  'merchant_settings_confirm_password_wrong': {'ar': 'كلمة المرور غلط — لم يتم تغيير حالة المتجر.', 'en': "Wrong password — the store's status was not changed."},
  'merchant_settings_confirm_button': {'ar': 'تأكيد', 'en': 'Confirm'},
  'merchant_settings_delivery_fee': {'ar': 'رسوم التوصيل (ج.م)', 'en': 'Delivery fee (EGP)'},
  'merchant_settings_min_order': {'ar': 'أقل قيمة للطلب (ج.م)', 'en': 'Minimum order (EGP)'},
  'merchant_settings_save': {'ar': '💾 حفظ بيانات المتجر', 'en': '💾 Save store info'},
  'merchant_settings_wallets_section': {'ar': '📱 أرقام المحافظ الإلكترونية', 'en': '📱 Mobile wallet numbers'},
  'merchant_settings_wallets_hint': {
    'ar': 'اتركها فاضية لو مش بتقبل الدفع بيها — هتظهر للعميل بس لو كتبت رقم.',
    'en': "Leave blank if you don't accept it — only shown to customers once you fill in a number.",
  },
  'merchant_settings_wallet_vodafone': {'ar': 'فودافون كاش', 'en': 'Vodafone Cash'},
  'merchant_settings_wallet_orange': {'ar': 'أورنج كاش', 'en': 'Orange Cash'},
  'merchant_settings_wallet_etisalat': {'ar': 'اتصالات كاش', 'en': 'Etisalat Cash'},
  'merchant_settings_wallet_instapay': {'ar': 'إنستاباي', 'en': 'InstaPay'},
  'merchant_settings_save_success': {'ar': '✅ تم حفظ بيانات المتجر', 'en': '✅ Store info saved'},
  'merchant_settings_save_failed_prefix': {'ar': 'فشل الحفظ:', 'en': 'Save failed:'},
};
