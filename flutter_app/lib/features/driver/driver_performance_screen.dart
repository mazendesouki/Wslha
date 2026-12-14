import 'package:flutter/material.dart';

import '../../core/date_format_ar.dart';
import '../../core/i18n.dart';
import '../../core/theme.dart';
import '../../shared/widgets/branded_header.dart';
import '../../shared/widgets/selectable_pill.dart';
import 'driver_repository.dart';
import 'driver_work_sessions_screen.dart';

/// db/security-268 — "Daily Work Summary & Performance Analytics" (Phase 1,
/// on-demand only — not yet shown automatically on every offline toggle,
/// see the task history for why). Reached by tapping the driver home
/// screen's ⏱️ stat tile. All numbers come from one RPC that aggregates
/// data this app already records (online sessions, settled earnings,
/// dispatch offers, cancellations, vehicle expenses) per Cairo-local day —
/// nothing new is tracked here, this is a report.
class DriverPerformanceScreen extends StatefulWidget {
  final String phone;
  const DriverPerformanceScreen({super.key, required this.phone});

  @override
  State<DriverPerformanceScreen> createState() => _DriverPerformanceScreenState();
}

enum _Period { daily, weekly, monthly }

class _DriverPerformanceScreenState extends State<DriverPerformanceScreen> {
  final _repo = DriverRepository();
  List<Map<String, dynamic>>? _days;
  _Period _period = _Period.daily;
  int _selectedDay = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final rows = await _repo.fetchDailySummaries(widget.phone, days: 30).catchError((_) => <Map<String, dynamic>>[]);
    if (!mounted) return;
    setState(() => _days = rows);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.mutedSurface,
      body: SafeArea(
        child: Column(
          children: [
            BrandedHeader(title: context.tr('driver_perf_screen_title')),
            if (_days != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: Wrap(
                  spacing: 8,
                  children: [
                    SelectablePill(
                      label: context.tr('driver_perf_tab_daily'),
                      selected: _period == _Period.daily,
                      onTap: () => setState(() => _period = _Period.daily),
                    ),
                    SelectablePill(
                      label: context.tr('driver_perf_tab_weekly'),
                      selected: _period == _Period.weekly,
                      onTap: () => setState(() => _period = _Period.weekly),
                    ),
                    SelectablePill(
                      label: context.tr('driver_perf_tab_monthly'),
                      selected: _period == _Period.monthly,
                      onTap: () => setState(() => _period = _Period.monthly),
                    ),
                  ],
                ),
              ),
            Expanded(
              child: _days == null
                  ? const Center(child: CircularProgressIndicator())
                  : _days!.isEmpty
                      ? Center(child: Text(context.tr('driver_perf_empty'), style: const TextStyle(color: AppColors.textFaint)))
                      : RefreshIndicator(onRefresh: _load, child: _buildBody(context)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_period == _Period.weekly) return _aggregateView(context, _days!.take(7).toList());
    if (_period == _Period.monthly) return _aggregateView(context, _days!);
    // Daily: full card for the selected day, then tappable rows for the rest.
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        _DailySummaryCard(phone: widget.phone, day: _days![_selectedDay], isToday: _selectedDay == 0),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => DriverWorkSessionsScreen(phone: widget.phone)),
          ),
          icon: const Icon(Icons.history_outlined),
          label: Text(context.tr('driver_perf_view_sessions')),
        ),
        const SizedBox(height: 16),
        ..._days!.asMap().entries.where((e) => e.key != _selectedDay).map(
              (e) => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: _DaySummaryRow(day: e.value, onTap: () => setState(() => _selectedDay = e.key)),
              ),
            ),
      ],
    );
  }

  Widget _aggregateView(BuildContext context, List<Map<String, dynamic>> days) {
    num sum(String key) => days.fold<num>(0, (acc, d) => acc + ((d[key] as num?) ?? 0));
    final onlineMinutes = sum('online_minutes');
    final activeMinutes = sum('active_minutes');
    final netEarnings = sum('net_earnings');
    final trips = sum('completed_rides') + sum('completed_orders');
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        _AggregateSummaryCard(
          days: days.length,
          onlineMinutes: onlineMinutes.toInt(),
          activeMinutes: activeMinutes.toInt(),
          completedRides: sum('completed_rides').toInt(),
          completedOrders: sum('completed_orders').toInt(),
          grossEarnings: sum('gross_earnings').toDouble(),
          netEarnings: netEarnings.toDouble(),
          commission: sum('commission_deducted').toDouble(),
          expenses: sum('registered_expenses').toDouble(),
          avgPerHour: onlineMinutes > 0 ? netEarnings / (onlineMinutes / 60.0) : 0,
          avgPerTrip: trips > 0 ? netEarnings / trips : 0,
          utilization: onlineMinutes > 0 ? activeMinutes / onlineMinutes : 0,
        ),
      ],
    );
  }
}

String _fmtHours(num minutes) {
  final h = minutes ~/ 60;
  final m = (minutes % 60).round();
  return '$hس $mد';
}

String _evalLabelKey(String evaluation) => switch (evaluation) {
      'excellent' => 'driver_perf_eval_excellent',
      'good' => 'driver_perf_eval_good',
      'average' => 'driver_perf_eval_average',
      'poor' => 'driver_perf_eval_poor',
      _ => 'driver_perf_eval_insufficient_data',
    };

Color _evalColor(String evaluation) => switch (evaluation) {
      'excellent' => const Color(0xFF15803D),
      'good' => AppColors.success,
      'average' => const Color(0xFFB45309),
      'poor' => AppColors.error,
      _ => AppColors.textFaint,
    };

class _DailySummaryCard extends StatefulWidget {
  final String phone;
  final Map<String, dynamic> day;
  final bool isToday;
  const _DailySummaryCard({required this.phone, required this.day, required this.isToday});

  @override
  State<_DailySummaryCard> createState() => _DailySummaryCardState();
}

class _DailySummaryCardState extends State<_DailySummaryCard> {
  final _repo = DriverRepository();
  List<Map<String, dynamic>>? _sessions;

  @override
  void initState() {
    super.initState();
    _loadSessions();
  }

  @override
  void didUpdateWidget(covariant _DailySummaryCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.day['summary_date'] != widget.day['summary_date']) {
      setState(() => _sessions = null);
      _loadSessions();
    }
  }

  Future<void> _loadSessions() async {
    final date = DateTime.parse(widget.day['summary_date'] as String);
    final rows = await _repo.fetchOnlineSessions(widget.phone, limit: 50, date: date).catchError((_) => <Map<String, dynamic>>[]);
    if (!mounted) return;
    setState(() => _sessions = rows);
  }

  @override
  Widget build(BuildContext context) {
    final day = widget.day;
    final isToday = widget.isToday;
    final date = DateTime.parse(day['summary_date'] as String);
    final evaluation = day['evaluation'] as String;
    final onlineMinutes = (day['online_minutes'] as num).toInt();
    final activeMinutes = (day['active_minutes'] as num).toInt();
    final idleMinutes = (day['idle_minutes'] as num).toInt();
    final utilization = (day['utilization_rate'] as num).toDouble();
    final netEarnings = (day['net_earnings'] as num).toDouble();
    final grossEarnings = (day['gross_earnings'] as num).toDouble();
    final commission = (day['commission_deducted'] as num).toDouble();
    final expenses = (day['registered_expenses'] as num).toDouble();
    final avgPerHour = (day['avg_per_online_hour'] as num).toDouble();
    final avgPerTrip = (day['avg_per_trip'] as num).toDouble();
    final rides = (day['completed_rides'] as num).toInt();
    final orders = (day['completed_orders'] as num).toInt();
    final accepted = (day['accepted_offers'] as num).toInt();
    final rejected = (day['rejected_offers'] as num).toInt();
    final expired = (day['expired_offers'] as num).toInt();
    final cancellations = (day['driver_cancellations'] as num).toInt();

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: context.surfaceColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: context.borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  isToday ? context.tr('driver_perf_today_label') : arDate(date),
                  style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: _evalColor(evaluation).withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  context.tr(_evalLabelKey(evaluation)),
                  style: TextStyle(fontWeight: FontWeight.w900, fontSize: 12, color: _evalColor(evaluation)),
                ),
              ),
            ],
          ),
          const Divider(height: 22),
          Text(context.tr('driver_perf_section_time'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5, color: AppColors.textFaint)),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(child: _stat(_fmtHours(onlineMinutes), context.tr('driver_perf_online_label'))),
              Expanded(child: _stat(_fmtHours(activeMinutes), context.tr('driver_perf_active_label'))),
              Expanded(child: _stat(_fmtHours(idleMinutes), context.tr('driver_perf_idle_label'))),
              Expanded(child: _stat('${(utilization * 100).toStringAsFixed(0)}%', context.tr('driver_perf_utilization_label'))),
            ],
          ),
          if (_sessions != null && _sessions!.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(context.tr('driver_perf_sessions_title'), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: AppColors.textFaint)),
            const SizedBox(height: 6),
            ..._sessions!.map((s) => _SessionLine(session: s)),
          ],
          const Divider(height: 22),
          Text(context.tr('driver_perf_section_activity'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5, color: AppColors.textFaint)),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(child: _stat('$rides', context.tr('driver_perf_rides_label'))),
              Expanded(child: _stat('$orders', context.tr('driver_perf_orders_label'))),
              Expanded(child: _stat('$accepted', context.tr('driver_perf_accepted_label'))),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(child: _stat('$rejected', context.tr('driver_perf_rejected_label'))),
              Expanded(child: _stat('$expired', context.tr('driver_perf_expired_label'))),
              Expanded(child: _stat('$cancellations', context.tr('driver_perf_cancellations_label'))),
            ],
          ),
          const Divider(height: 22),
          Text(context.tr('driver_perf_section_earnings'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5, color: AppColors.textFaint)),
          const SizedBox(height: 8),
          _moneyRow(context.tr('driver_perf_gross_label'), grossEarnings),
          _moneyRow(context.tr('driver_perf_commission_label'), -commission),
          _moneyRow(context.tr('driver_perf_net_label'), netEarnings, highlight: true),
          _moneyRow(context.tr('driver_perf_expenses_label'), expenses, muted: true),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(child: _stat('${avgPerHour.toStringAsFixed(0)} ج.م', context.tr('driver_perf_per_hour_label'))),
              Expanded(child: _stat('${avgPerTrip.toStringAsFixed(0)} ج.م', context.tr('driver_perf_per_trip_label'))),
            ],
          ),
          ..._recommendations(context, day),
        ],
      ),
    );
  }

  Widget _moneyRow(String label, double amount, {bool highlight = false, bool muted = false}) {
    final sign = amount < 0 ? '-' : '';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: TextStyle(fontSize: 12.5, color: muted ? AppColors.textFaint : Colors.black87, fontWeight: highlight ? FontWeight.w800 : FontWeight.w600)),
          Text(
            '$sign${amount.abs().toStringAsFixed(0)} ج.م',
            style: TextStyle(
              fontSize: highlight ? 15 : 12.5,
              fontWeight: highlight ? FontWeight.w900 : FontWeight.w700,
              color: highlight ? AppColors.success : (muted ? AppColors.textFaint : Colors.black87),
            ),
          ),
        ],
      ),
    );
  }

  Widget _stat(String value, String label) {
    return Column(
      children: [
        Text(value, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 13)),
        const SizedBox(height: 3),
        Text(label, style: const TextStyle(fontSize: 9.5, color: AppColors.textFaint, fontWeight: FontWeight.w700), textAlign: TextAlign.center),
      ],
    );
  }

  List<Widget> _recommendations(BuildContext context, Map<String, dynamic> day) {
    final evaluation = day['evaluation'] as String;
    final onlineMinutes = (day['online_minutes'] as num).toInt();
    final utilization = (day['utilization_rate'] as num).toDouble();
    final accepted = (day['accepted_offers'] as num).toInt();
    final rejected = (day['rejected_offers'] as num).toInt();
    final expired = (day['expired_offers'] as num).toInt();
    final cancellations = (day['driver_cancellations'] as num).toInt();
    final totalOffers = accepted + rejected + expired;

    final tips = <String>[];
    if (evaluation == 'insufficient_data') {
      tips.add(context.tr('driver_perf_tip_insufficient'));
    } else {
      if (onlineMinutes >= 60 && utilization < 0.15) tips.add(context.tr('driver_perf_tip_low_utilization'));
      if (accepted > 0 && cancellations / accepted > 0.15) tips.add(context.tr('driver_perf_tip_high_cancellations'));
      if (totalOffers >= 3 && rejected / totalOffers > 0.3) tips.add(context.tr('driver_perf_tip_high_rejection'));
      if (evaluation == 'poor' && utilization >= 0.15) tips.add(context.tr('driver_perf_tip_low_rate'));
      if (evaluation == 'excellent' || evaluation == 'good') tips.add(context.tr('driver_perf_tip_good'));
    }
    if (tips.isEmpty) return const [];

    return [
      const Divider(height: 22),
      Text(context.tr('driver_perf_recommendations_title'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5, color: AppColors.textFaint)),
      const SizedBox(height: 6),
      ...tips.map((t) => Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text('• $t', style: const TextStyle(fontSize: 12, height: 1.5)),
          )),
    ];
  }
}

/// One row per continuous online→offline block that makes up the day's
/// total — the actual "broken down by session" view: a 10-hour session
/// then, after going offline and back online, a separate 3-hour session
/// both show up here individually instead of only as one blended number.
class _SessionLine extends StatelessWidget {
  final Map<String, dynamic> session;
  const _SessionLine({required this.session});

  @override
  Widget build(BuildContext context) {
    final startedAt = DateTime.parse(session['started_at'] as String);
    final endedAtRaw = session['ended_at'] as String?;
    final ongoing = endedAtRaw == null;
    final duration = (session['duration_minutes'] as num).toInt();
    final earnings = (session['earnings'] as num).toDouble();
    final timeRange = ongoing
        ? '${arTime(startedAt)} ← ${context.tr('driver_sessions_ongoing')}'
        : '${arTime(startedAt)} ← ${arTime(DateTime.parse(endedAtRaw))}';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          const Text('•  ', style: TextStyle(fontSize: 11, color: AppColors.textFaint)),
          Expanded(child: Text(timeRange, style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700))),
          Text(_fmtHours(duration), style: const TextStyle(fontSize: 11, color: AppColors.textFaint, fontWeight: FontWeight.w700)),
          if (earnings > 0) ...[
            const SizedBox(width: 8),
            Text('${earnings.toStringAsFixed(0)} ج.م', style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w900, color: AppColors.success)),
          ],
        ],
      ),
    );
  }
}

class _DaySummaryRow extends StatelessWidget {
  final Map<String, dynamic> day;
  final VoidCallback onTap;
  const _DaySummaryRow({required this.day, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final date = DateTime.parse(day['summary_date'] as String);
    final evaluation = day['evaluation'] as String;
    final netEarnings = (day['net_earnings'] as num).toDouble();
    final onlineMinutes = (day['online_minutes'] as num).toInt();
    return Material(
      color: context.surfaceColor,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), border: Border.all(color: context.borderColor)),
          child: Row(
            children: [
              Container(width: 8, height: 8, decoration: BoxDecoration(color: _evalColor(evaluation), shape: BoxShape.circle)),
              const SizedBox(width: 10),
              Expanded(
                child: Text(arDate(date), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5)),
              ),
              Text(_fmtHours(onlineMinutes), style: const TextStyle(fontSize: 11, color: AppColors.textFaint, fontWeight: FontWeight.w700)),
              const SizedBox(width: 10),
              Text('${netEarnings.toStringAsFixed(0)} ج.م', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 12.5, color: AppColors.success)),
            ],
          ),
        ),
      ),
    );
  }
}

class _AggregateSummaryCard extends StatelessWidget {
  final int days;
  final int onlineMinutes;
  final int activeMinutes;
  final int completedRides;
  final int completedOrders;
  final double grossEarnings;
  final double netEarnings;
  final double commission;
  final double expenses;
  final double avgPerHour;
  final double avgPerTrip;
  final double utilization;
  const _AggregateSummaryCard({
    required this.days,
    required this.onlineMinutes,
    required this.activeMinutes,
    required this.completedRides,
    required this.completedOrders,
    required this.grossEarnings,
    required this.netEarnings,
    required this.commission,
    required this.expenses,
    required this.avgPerHour,
    required this.avgPerTrip,
    required this.utilization,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: context.surfaceColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: context.borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: _stat(_fmtHours(onlineMinutes), context.tr('driver_perf_online_label'))),
              Expanded(child: _stat(_fmtHours(activeMinutes), context.tr('driver_perf_active_label'))),
              Expanded(child: _stat('${(utilization * 100).toStringAsFixed(0)}%', context.tr('driver_perf_utilization_label'))),
            ],
          ),
          const Divider(height: 22),
          Row(
            children: [
              Expanded(child: _stat('$completedRides', context.tr('driver_perf_rides_label'))),
              Expanded(child: _stat('$completedOrders', context.tr('driver_perf_orders_label'))),
            ],
          ),
          const Divider(height: 22),
          _moneyRow(context.tr('driver_perf_gross_label'), grossEarnings),
          _moneyRow(context.tr('driver_perf_commission_label'), -commission),
          _moneyRow(context.tr('driver_perf_net_label'), netEarnings, highlight: true),
          _moneyRow(context.tr('driver_perf_expenses_label'), expenses, muted: true),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(child: _stat('${avgPerHour.toStringAsFixed(0)} ج.م', context.tr('driver_perf_per_hour_label'))),
              Expanded(child: _stat('${avgPerTrip.toStringAsFixed(0)} ج.م', context.tr('driver_perf_per_trip_label'))),
            ],
          ),
        ],
      ),
    );
  }

  Widget _moneyRow(String label, double amount, {bool highlight = false, bool muted = false}) {
    final sign = amount < 0 ? '-' : '';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: TextStyle(fontSize: 12.5, color: muted ? AppColors.textFaint : Colors.black87, fontWeight: highlight ? FontWeight.w800 : FontWeight.w600)),
          Text(
            '$sign${amount.abs().toStringAsFixed(0)} ج.م',
            style: TextStyle(
              fontSize: highlight ? 15 : 12.5,
              fontWeight: highlight ? FontWeight.w900 : FontWeight.w700,
              color: highlight ? AppColors.success : (muted ? AppColors.textFaint : Colors.black87),
            ),
          ),
        ],
      ),
    );
  }

  Widget _stat(String value, String label) {
    return Column(
      children: [
        Text(value, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 13)),
        const SizedBox(height: 3),
        Text(label, style: const TextStyle(fontSize: 9.5, color: AppColors.textFaint, fontWeight: FontWeight.w700), textAlign: TextAlign.center),
      ],
    );
  }
}
