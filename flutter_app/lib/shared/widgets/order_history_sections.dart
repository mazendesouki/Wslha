import 'package:flutter/material.dart';
import '../../core/theme.dart';

/// Shared pieces of the order/ride history stats section, used by both the
/// customer's OrdersScreen and the driver's DriverOrdersScreen — identical
/// structure in both screens; each screen supplies its own colors/text
/// (which differ: themed vs hardcoded palette, currency label, etc.) so the
/// existing visual differences between the two are preserved exactly.

Widget summaryStat(String value, String label) {
  return Column(
    children: [
      Text(value, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 18)),
      const SizedBox(height: 2),
      Text(label, style: const TextStyle(color: Colors.white70, fontSize: 11, fontWeight: FontWeight.w700)),
    ],
  );
}

/// A single-line horizontally-scrolling chip row.
Widget chipScrollRow(List<Widget> chips) {
  return SizedBox(
    height: 40,
    child: ListView.separated(
      scrollDirection: Axis.horizontal,
      itemCount: chips.length,
      separatorBuilder: (_, _) => const SizedBox(width: 8),
      itemBuilder: (_, i) => chips[i],
    ),
  );
}

Widget weekRow(String label, String valueText, {Color valueColor = Colors.black87}) {
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(label, style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: AppColors.textFaint)),
        Text(valueText, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: valueColor)),
      ],
    ),
  );
}

Widget statusTile(
  String emoji,
  String label,
  int count,
  Color color, {
  required Color background,
  required Color borderColor,
  required String totalText,
  bool selected = false,
  VoidCallback? onTap,
}) {
  return Material(
    color: Colors.transparent,
    child: InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: borderColor, width: selected ? 1.6 : 1),
        ),
        child: Column(
          children: [
            Text('$emoji $count', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 19, color: color)),
            const SizedBox(height: 2),
            Text(label, style: const TextStyle(fontSize: 10, color: AppColors.textFaint, fontWeight: FontWeight.w700)),
            Text(totalText, style: TextStyle(fontSize: 10, color: color, fontWeight: FontWeight.w700)),
          ],
        ),
      ),
    ),
  );
}

Widget typeTile(
  String emoji,
  String label,
  int count, {
  required Color background,
  required Color borderColor,
  required Color countColor,
  required Color labelColor,
  bool selected = false,
  VoidCallback? onTap,
}) {
  return Material(
    color: Colors.transparent,
    child: InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: borderColor, width: selected ? 1.6 : 1),
        ),
        child: Column(
          children: [
            Text(emoji, style: const TextStyle(fontSize: 15)),
            const SizedBox(height: 3),
            Text('$count', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 18, color: countColor)),
            const SizedBox(height: 2),
            Text(label, style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: labelColor)),
          ],
        ),
      ),
    ),
  );
}
