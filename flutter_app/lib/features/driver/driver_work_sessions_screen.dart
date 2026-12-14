import 'package:flutter/material.dart';

import '../../core/date_format_ar.dart';
import '../../core/i18n.dart';
import '../../core/theme.dart';
import '../../shared/widgets/branded_header.dart';
import 'driver_repository.dart';

/// db/security-267 — each continuous online session (go-online to
/// go-offline) as its own row, with the trip earnings settled while it was
/// open. Answers the live question "how are my hours counted — from when
/// the app opens, or something else?": it's purely the online/offline
/// toggle, and this screen is the evidence — ten hours straight, then
/// offline, then three more hours shows up as two separate rows here
/// instead of one blended daily total.
class DriverWorkSessionsScreen extends StatefulWidget {
  final String phone;
  const DriverWorkSessionsScreen({super.key, required this.phone});

  @override
  State<DriverWorkSessionsScreen> createState() => _DriverWorkSessionsScreenState();
}

class _DriverWorkSessionsScreenState extends State<DriverWorkSessionsScreen> {
  final _repo = DriverRepository();
  List<Map<String, dynamic>>? _sessions;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final rows = await _repo.fetchOnlineSessions(widget.phone).catchError((_) => <Map<String, dynamic>>[]);
    if (!mounted) return;
    setState(() => _sessions = rows);
  }

  String _formatDuration(int minutes) {
    final h = minutes ~/ 60;
    final m = minutes % 60;
    return '$hس $mد';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.mutedSurface,
      body: SafeArea(
        child: Column(
          children: [
            BrandedHeader(title: context.tr('driver_sessions_screen_title')),
            Expanded(
              child: _sessions == null
                  ? const Center(child: CircularProgressIndicator())
                  : _sessions!.isEmpty
                      ? Center(
                          child: Text(
                            context.tr('driver_sessions_empty'),
                            style: const TextStyle(color: AppColors.textFaint),
                          ),
                        )
                      : RefreshIndicator(
                          onRefresh: _load,
                          child: ListView.separated(
                            padding: const EdgeInsets.all(16),
                            itemCount: _sessions!.length,
                            separatorBuilder: (_, _) => const SizedBox(height: 10),
                            itemBuilder: (context, i) => _SessionCard(
                              session: _sessions![i],
                              durationLabel: _formatDuration((_sessions![i]['duration_minutes'] as num).toInt()),
                            ),
                          ),
                        ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SessionCard extends StatelessWidget {
  final Map<String, dynamic> session;
  final String durationLabel;
  const _SessionCard({required this.session, required this.durationLabel});

  @override
  Widget build(BuildContext context) {
    final startedAt = DateTime.parse(session['started_at'] as String);
    final endedAtRaw = session['ended_at'] as String?;
    final ongoing = endedAtRaw == null;
    final earnings = (session['earnings'] as num).toDouble();
    final trips = (session['trips'] as num).toInt();

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: context.surfaceColor,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: context.borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  ongoing
                      ? '${arDate(startedAt)} — ${arTime(startedAt)}'
                      : '${arDate(startedAt)} — ${arTime(startedAt)} ← ${arTime(DateTime.parse(endedAtRaw))}',
                  style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5),
                ),
              ),
              if (ongoing)
                Text(
                  context.tr('driver_sessions_ongoing'),
                  style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: AppColors.success),
                ),
            ],
          ),
          const Divider(height: 18),
          Row(
            children: [
              Expanded(child: _stat(durationLabel, context.tr('driver_sessions_duration_label'))),
              Expanded(child: _stat('$trips', context.tr('driver_sessions_trips_label'))),
              Expanded(
                child: _stat(
                  '${earnings.toStringAsFixed(0)} ج.م',
                  context.tr('driver_sessions_earnings_label'),
                  highlight: true,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _stat(String value, String label, {bool highlight = false}) {
    return Column(
      children: [
        Text(
          value,
          style: TextStyle(
            fontWeight: FontWeight.w900,
            fontSize: highlight ? 15 : 13,
            color: highlight ? AppColors.success : Colors.black87,
          ),
        ),
        const SizedBox(height: 3),
        Text(label, style: const TextStyle(fontSize: 10, color: AppColors.textFaint, fontWeight: FontWeight.w700)),
      ],
    );
  }
}
