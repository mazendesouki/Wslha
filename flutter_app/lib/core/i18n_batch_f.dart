// Batch F — manual i18n strings for: driver/merchant registration,
// account invoices list, order invoice, ride invoice, ride chat, and
// notifications list. Merged into `_allStrings` by core/i18n.dart.
const Map<String, Map<String, String>> batchFStrings = {
  // driver_merchant_register_screen.dart
  'driver_reg_title_driver': {'ar': 'تسجيل سائق جديد', 'en': 'New driver registration'},
  'driver_reg_title_merchant': {'ar': 'تسجيل تاجر جديد', 'en': 'New merchant registration'},
  'driver_reg_success_title': {'ar': 'تم إنشاء الحساب بنجاح', 'en': 'Account created successfully'},
  'driver_reg_success_body_driver': {
    'ar': 'باقي عليك رقم البطاقة، صور الوثائق، وبيانات السيارة عشان يتراجع طلبك ويتفعّل حسابك.',
    'en': 'You still need to provide your ID number, document photos, and vehicle details for your request to be reviewed and your account activated.',
  },
  'driver_reg_success_body_merchant': {
    'ar': 'باقي عليك بيانات النشاط التجاري والوثائق عشان يتراجع طلبك ويتفعّل حسابك.',
    'en': 'You still need to provide your business details and documents for your request to be reviewed and your account activated.',
  },
  'driver_reg_continue_web': {'ar': '📝 كمّل باقي البيانات', 'en': '📝 Continue with the rest of your details'},
  'driver_reg_back_to_login': {'ar': 'رجوع لتسجيل الدخول', 'en': 'Back to login'},
  'driver_reg_err_password_mismatch': {'ar': 'كلمتا المرور غير متطابقتين.', 'en': 'Passwords do not match.'},
  'driver_reg_err_photo_required': {'ar': 'التقط صورتك الشخصية أولاً.', 'en': 'Take your personal photo first.'},
  'driver_reg_err_registration_unavailable': {'ar': '⛔ التسجيل غير متاح حاليًا، حاول تاني بعد شوية', 'en': '⛔ Registration is unavailable right now, please try again later'},
  'driver_reg_err_already_registered': {
    'ar': 'الحساب ده مسجّل بالفعل — سجّل الدخول من الشاشة الرئيسية بدل التسجيل من جديد.',
    'en': 'This account is already registered — log in from the main screen instead of registering again.',
  },
  'driver_reg_err_create_failed': {'ar': 'تعذّر إنشاء الحساب.', 'en': 'Could not create the account.'},
  'driver_reg_photo_placeholder': {'ar': 'صورة شخصية', 'en': 'Personal photo'},
  'driver_reg_capture_photo': {'ar': '📷 التقط صورتك الشخصية', 'en': '📷 Take your personal photo'},
  'driver_reg_retake_photo': {'ar': '📷 إعادة التقاط الصورة', 'en': '📷 Retake the photo'},
  'driver_reg_label_name': {'ar': 'الاسم الكامل', 'en': 'Full name'},
  'driver_reg_err_name_required': {'ar': 'أدخل اسمك', 'en': 'Enter your name'},
  'driver_reg_label_phone': {'ar': 'رقم الجوال', 'en': 'Mobile number'},
  'driver_reg_label_password': {'ar': 'كلمة المرور', 'en': 'Password'},
  'driver_reg_label_confirm_password': {'ar': 'تأكيد كلمة المرور', 'en': 'Confirm password'},
  'driver_reg_err_confirm_required': {'ar': 'أكّد كلمة المرور', 'en': 'Confirm your password'},
  'driver_reg_label_city': {'ar': 'المدينة', 'en': 'City'},
  'driver_reg_next': {'ar': 'التالي', 'en': 'Next'},

  // invoices_screen.dart
  'invoices_title': {'ar': '🧾 فواتيري', 'en': '🧾 My invoices'},
  'invoices_filter_all': {'ar': 'الكل', 'en': 'All'},
  'invoices_filter_rides': {'ar': '🚖 رحلات', 'en': '🚖 Rides'},
  'invoices_filter_airport': {'ar': '✈️ مطار', 'en': '✈️ Airport'},
  'invoices_filter_delivery': {'ar': '📦 توصيل', 'en': '📦 Delivery'},
  'invoices_period_all': {'ar': '⏳ كل الوقت', 'en': '⏳ All time'},
  'invoices_period_today': {'ar': '📅 اليوم', 'en': '📅 Today'},
  'invoices_period_week': {'ar': '🗓️ الأسبوع', 'en': '🗓️ This week'},
  'invoices_period_month': {'ar': '📆 الشهر', 'en': '📆 This month'},
  'invoices_empty': {'ar': 'مفيش فواتير في الفترة دي', 'en': 'No invoices in this period'},
  'invoices_order_prefix': {'ar': '📦 طلب من', 'en': '📦 Order from'},
  'invoices_default_store': {'ar': 'المتجر', 'en': 'the store'},
  'invoices_airport_prefix': {'ar': '✈️ توصيل مطار —', 'en': '✈️ Airport transfer —'},
  'invoices_rebook': {'ar': 'احجز تاني', 'en': 'Book again'},
  'invoices_reorder': {'ar': 'اطلب تاني', 'en': 'Order again'},
  'invoices_reorder_store_unavailable': {'ar': 'المتجر مش متاح دلوقتي', 'en': 'This store is currently unavailable'},
  'invoices_reorder_some_unavailable_prefix': {'ar': '⚠️', 'en': '⚠️'},
  'invoices_reorder_some_unavailable_suffix': {'ar': 'صنف من الطلب القديم مش متاح دلوقتي واتشال', 'en': 'item(s) from the old order are no longer available and were skipped'},

  // order_invoice_screen.dart
  'order_invoice_default_store': {'ar': 'المتجر', 'en': 'the store'},
  'order_invoice_thanks_rating': {'ar': '✅ شكرًا على تقييمك', 'en': '✅ Thanks for your rating'},
  'order_invoice_rating_failed': {'ar': 'تعذّر إرسال التقييم:', 'en': 'Could not submit the rating:'},
  'order_invoice_title': {'ar': 'فاتورة الطلب', 'en': 'Order invoice'},
  'order_invoice_retry': {'ar': 'إعادة المحاولة', 'en': 'Retry'},
  'order_invoice_brand': {'ar': '🧾 وصّلها', 'en': '🧾 Wslha'},
  'order_invoice_order_from_prefix': {'ar': '📦 طلب من', 'en': '📦 Order from'},
  'order_invoice_otp_label': {
    'ar': '🔑 كود التسليم — اديه للمندوب لما يوصلّك الطلب',
    'en': '🔑 Delivery code — give it to the courier when your order arrives',
  },
  'order_invoice_items_title': {'ar': '🧾 الأصناف', 'en': '🧾 Items'},
  'order_invoice_substitution_unavailable_prefix': {'ar': '⚠️ للأسف، مش متوفر دلوقتي:', 'en': '⚠️ Unfortunately unavailable right now:'},
  'order_invoice_driver_wallet_title': {'ar': '🛵 رقم محفظة السائق', 'en': "🛵 Driver's wallet number"},
  // ride_tracking_screen.dart's own copy of the label above — that one is
  // shared with order_invoice_screen.dart (delivery orders, where a
  // scooter icon fits), but a car ride isn't a delivery, so it got a
  // mismatched 🛵 next to a sedan's plate/model until this was split out.
  'ride_driver_wallet_title': {'ar': '🚗 رقم محفظة السائق', 'en': "🚗 Driver's wallet number"},
  'order_invoice_substitution_pick_alternative': {'ar': 'اختار بديل:', 'en': 'Pick an alternative:'},
  'order_invoice_substitution_reject': {'ar': 'لأ، كمّل الطلب من غيره', 'en': "No, proceed without it"},
  'order_invoice_substitution_respond_failed_prefix': {'ar': 'حصل خطأ:', 'en': 'Something went wrong:'},
  'order_invoice_details_title': {'ar': '💰 تفاصيل الفاتورة', 'en': '💰 Invoice details'},
  'order_invoice_subtotal': {'ar': 'المجموع الفرعي', 'en': 'Subtotal'},
  'order_invoice_delivery_fee': {'ar': 'رسوم التوصيل', 'en': 'Delivery fee'},
  'order_invoice_total': {'ar': 'الإجمالي', 'en': 'Total'},
  'order_invoice_payment_method': {'ar': 'طريقة الدفع', 'en': 'Payment method'},
  'order_invoice_cash': {'ar': 'كاش', 'en': 'Cash'},
  'order_invoice_delivery_title': {'ar': '📍 التوصيل', 'en': '📍 Delivery'},
  'order_invoice_customer_label': {'ar': 'العميل:', 'en': 'Customer:'},
  'order_invoice_phone_label': {'ar': 'الهاتف:', 'en': 'Phone:'},
  'order_invoice_whatsapp_text': {'ar': 'نص واتساب', 'en': 'WhatsApp text'},
  'order_invoice_print': {'ar': 'طباعة', 'en': 'Print'},
  'order_invoice_download_pdf': {'ar': 'تحميل PDF', 'en': 'Download PDF'},
  'order_invoice_whatsapp_pdf': {'ar': 'PDF واتساب', 'en': 'WhatsApp PDF'},

  // ride_invoice_screen.dart
  'ride_invoice_title': {'ar': 'فاتورة الرحلة', 'en': 'Ride invoice'},
  'ride_invoice_retry': {'ar': 'إعادة المحاولة', 'en': 'Retry'},
  'ride_invoice_brand': {'ar': '🧾 وصّلها', 'en': '🧾 Wslha'},
  'ride_invoice_type_airport': {'ar': '✈️ توصيل مطار', 'en': '✈️ Airport transfer'},
  'ride_invoice_type_ride': {'ar': '🚖 رحلة', 'en': '🚖 Ride'},
  'ride_invoice_route_title': {'ar': '📍 الرحلة', 'en': '📍 Trip'},
  'ride_invoice_from': {'ar': 'من', 'en': 'From'},
  'ride_invoice_to': {'ar': 'إلى', 'en': 'To'},
  'ride_invoice_driver': {'ar': 'السائق', 'en': 'Driver'},
  'ride_invoice_departure_time': {'ar': 'موعد الإقلاع', 'en': 'Departure time'},
  'ride_invoice_arrival_time': {'ar': 'موعد الهبوط', 'en': 'Arrival time'},
  'ride_invoice_details_title': {'ar': '💰 تفاصيل الفاتورة', 'en': '💰 Invoice details'},
  'ride_invoice_payment_method': {'ar': 'طريقة الدفع', 'en': 'Payment method'},
  'ride_invoice_cash': {'ar': 'كاش', 'en': 'Cash'},
  'ride_invoice_total': {'ar': 'الإجمالي', 'en': 'Total'},
  'ride_invoice_customer_title': {'ar': '👤 العميل', 'en': '👤 Customer'},
  'ride_invoice_whatsapp_text': {'ar': 'نص واتساب', 'en': 'WhatsApp text'},
  'ride_invoice_print': {'ar': 'طباعة', 'en': 'Print'},
  'ride_invoice_download_pdf': {'ar': 'تحميل PDF', 'en': 'Download PDF'},
  'ride_invoice_whatsapp_pdf': {'ar': 'PDF واتساب', 'en': 'WhatsApp PDF'},

  // ride_chat_screen.dart
  'ride_chat_send_failed': {'ar': 'تعذّر إرسال الرسالة، حاول تاني', 'en': 'Could not send the message, try again'},
  'ride_chat_empty': {
    'ar': 'ابدأ المحادثة — الرسايل هنا بس بين انت والطرف التاني في الرحلة دي',
    'en': 'Start the conversation — messages here are only between you and the other party in this ride',
  },
  'ride_chat_hint': {'ar': 'اكتب رسالة...', 'en': 'Type a message...'},
  'ride_chat_admin_label': {'ar': '👮 إدارة وصّلها', 'en': '👮 Wslha management'},

  // notifications_screen.dart
  'notif_list_clear_title': {'ar': 'مسح الإشعارات', 'en': 'Clear notifications'},
  'notif_list_clear_body': {
    'ar': 'هيتم حذف كل الإشعارات القديمة من على الجهاز ده. متأكد؟',
    'en': 'All old notifications on this device will be deleted. Are you sure?',
  },
  'notif_list_cancel': {'ar': 'إلغاء', 'en': 'Cancel'},
  'notif_list_clear_confirm': {'ar': 'مسح', 'en': 'Clear'},
  'notif_list_title': {'ar': 'الإشعارات', 'en': 'Notifications'},
  'notif_list_clear_tooltip': {'ar': 'مسح الكل', 'en': 'Clear all'},
  'notif_list_mark_all_read': {'ar': 'تحديد الكل كمقروء', 'en': 'Mark all as read'},
  'notif_list_empty_title': {'ar': 'مفيش إشعارات لسه', 'en': 'No notifications yet'},
  'notif_list_empty_body': {
    'ar': 'إشعارات مشاويرك وطلباتك هتظهر هنا أول ما توصلك.',
    'en': 'Notifications for your rides and orders will appear here as soon as they arrive.',
  },
  // Shown instead of the raw exception text (SocketException/ClientException
  // etc.) whenever an action fails from a genuine connectivity blip —
  // reported live as a raw "ClientException with SocketException: ..."
  // dump shown straight to a driver after a failed "اتصال" toggle. See
  // core/error_messages.dart's isConnectivityError().
  'network_error_friendly': {
    'ar': '⚠️ تعذّر الاتصال بالخادم — تأكد من اتصال الإنترنت وحاول تاني',
    'en': '⚠️ Could not reach the server — check your internet connection and try again',
  },
  // rides_screen.dart's pre-submit active-ride guard — see _submit()'s
  // comment for why: createRide() is never auto-retried, so this is the
  // safety net against a customer accidentally creating a second, real
  // ride after a connectivity drop made an earlier successful one look
  // like it had failed.
  'rides_active_ride_found_title': {'ar': 'عندك طلب رحلة نشط بالفعل', 'en': 'You already have an active ride request'},
  'rides_active_ride_found_body': {
    'ar': 'لقينا طلب رحلة لسه شغال على حسابك. لو كنت عملت الطلب ده قبل كده وحسّيت إنه فشل، ده هو — تقدر تتابعه دلوقتي. أو كمّل واعمل طلب جديد منفصل لو ده اللي محتاجه فعلاً.',
    'en': "You already have a ride request still active. If you submitted this earlier and it looked like it failed, this is it — you can track it now. Or continue to create a new, separate request if that's really what you want.",
  },
  'rides_active_ride_view_button': {'ar': 'تابع الطلب الحالي', 'en': 'Track existing request'},
  'rides_active_ride_new_button': {'ar': 'لأ، اعمل طلب جديد', 'en': 'No, create a new one'},
  // checkout_sheet.dart's equivalent guard before placing a store order —
  // same reasoning, 'orders' has no idempotency key either.
  'checkout_active_order_found_title': {'ar': 'عندك طلب نشط بالفعل', 'en': 'You already have an active order'},
  'checkout_active_order_found_body': {
    'ar': 'لقينا طلب لسه شغال على حسابك. لو كنت عملت الطلب ده قبل كده وحسّيت إنه فشل، ده هو — تقدر تتابعه دلوقتي. أو كمّل واعمل طلب جديد منفصل لو ده اللي محتاجه فعلاً.',
    'en': "You already have an order still active. If you submitted this earlier and it looked like it failed, this is it — you can track it now. Or continue to create a new, separate order if that's really what you want.",
  },
  'checkout_active_order_view_button': {'ar': 'تابع الطلب الحالي', 'en': 'Track existing order'},
  'checkout_active_order_new_button': {'ar': 'لأ، اعمل طلب جديد', 'en': 'No, create a new one'},
};
