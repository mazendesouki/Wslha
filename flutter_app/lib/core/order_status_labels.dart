/// Order/ride status → Arabic label and display color, shared by invoices,
/// order/ride history lists, and the invoice PDF/WhatsApp text builders.
/// Lives in core (not features/orders) so core/invoice_text.dart can use it
/// without core depending on a feature module — see
/// architecture-audit-2026-12-17.md §4/§6.1. Kept as two separate maps
/// (not a unified status model/enum) to limit this move's diff size; see
/// the audit's finding #7 for the follow-up recommendation to unify them.
const Map<String, String> statusAr = {
  'pending': 'قيد الانتظار',
  'preparing': 'قيد التجهيز',
  'on_the_way': 'في الطريق',
  'delivered': 'تم التسليم',
  'rejected': 'مرفوض',
  'cancelled': 'ملغاة',
  'accepted': 'تم القبول',
  'arrived': 'وصل السائق',
  'in_progress': 'جارية',
  'completed': 'مكتملة',
};

// ARGB ints matching AppColors (core/theme.dart) — kept as plain ints here
// (not importing Flutter's Color) so this stays usable from the PDF
// builder without pulling in package:flutter.
const int colorPrimary = 0xFF0E4B49;
const int colorSuccess = 0xFF16A34A;
const int colorError = 0xFFDC2626;
const int colorFaint = 0xFF9CA3AF;

const Map<String, int> statusColor = {
  'delivered': colorSuccess,
  'completed': colorSuccess,
  'rejected': colorError,
  'cancelled': colorError,
  'pending': colorFaint,
  'preparing': colorPrimary,
  'on_the_way': colorPrimary,
  'accepted': colorPrimary,
  'arrived': colorPrimary,
  'in_progress': colorPrimary,
};
