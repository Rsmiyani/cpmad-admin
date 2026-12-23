import 'package:flutter/material.dart';

import 'package:bakebridge_admin/core/theme/app_theme.dart';
import 'package:bakebridge_admin/features/dashboard/data/models/dashboard_overview.dart';

class AlertsAndScheduleCard extends StatefulWidget {
  const AlertsAndScheduleCard({
    super.key,
    required this.alerts,
    required this.schedule,
  });

  final List<QuickAlertItem> alerts;
  final List<UpcomingScheduleSummary> schedule;

  @override
  State<AlertsAndScheduleCard> createState() => _AlertsAndScheduleCardState();
}

class _AlertsAndScheduleCardState extends State<AlertsAndScheduleCard> {
  final ScrollController _scrollController = ScrollController();

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final alerts = widget.alerts;
    final schedule = widget.schedule;

    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: BakeBridgeColors.card,
        borderRadius: BorderRadius.circular(BakeBridgeTheme.radius),
        border: Border.all(color: BakeBridgeColors.border),
        boxShadow: BakeBridgeTheme.softShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Quick Alerts',
            style: textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w800,
              color: BakeBridgeColors.text,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            'Inquiries, payments & reminders',
            style: textTheme.bodySmall?.copyWith(
              color: BakeBridgeColors.textMuted,
            ),
          ),
          const SizedBox(height: 14),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 265),
            child: Scrollbar(
              controller: _scrollController,
              thumbVisibility: true,
              radius: const Radius.circular(999),
              child: SingleChildScrollView(
                key: const Key('alerts_schedule_scroll_view'),
                controller: _scrollController,
                padding: const EdgeInsets.only(right: 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ...alerts.map(
                      (alert) => Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: _AlertTile(alert: alert),
                      ),
                    ),
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 10),
                      child: Divider(height: 1),
                    ),
                    Text(
                      '2-Day Fulfillment Snapshot',
                      style: textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w800,
                        color: BakeBridgeColors.text,
                      ),
                    ),
                    const SizedBox(height: 10),
                    ...schedule.map(
                      (day) => Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: BakeBridgeColors.background,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: BakeBridgeColors.border),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Wrap(
                                alignment: WrapAlignment.spaceBetween,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                spacing: 8,
                                runSpacing: 4,
                                children: [
                                  Text(
                                    day.dayLabel,
                                    style: textTheme.labelLarge?.copyWith(
                                      fontWeight: FontWeight.w800,
                                      color: BakeBridgeColors.text,
                                    ),
                                  ),
                                  Text(
                                    '${day.pickups} Pickups · ${day.deliveries} Deliveries',
                                    style: textTheme.labelSmall?.copyWith(
                                      color: BakeBridgeColors.primaryHover,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 4),
                              Text(
                                day.nextSlot,
                                style: textTheme.bodySmall?.copyWith(
                                  color: BakeBridgeColors.textMuted,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AlertTile extends StatelessWidget {
  const _AlertTile({required this.alert});

  final QuickAlertItem alert;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final (bg, fg, icon) = switch (alert.severity) {
      AlertSeverity.urgent => (
          BakeBridgeColors.errorSoft,
          BakeBridgeColors.error,
          Icons.mark_chat_unread_outlined,
        ),
      AlertSeverity.warning => (
          BakeBridgeColors.primarySoft,
          BakeBridgeColors.primaryHover,
          Icons.account_balance_wallet_outlined,
        ),
      AlertSeverity.info => (
          BakeBridgeColors.secondarySoft,
          BakeBridgeColors.secondaryAccent,
          Icons.notifications_active_outlined,
        ),
    };

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: bg.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: fg.withValues(alpha: 0.22)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: fg),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  alert.title,
                  style: textTheme.labelMedium?.copyWith(
                    color: BakeBridgeColors.text,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  alert.subtitle,
                  style: textTheme.labelSmall?.copyWith(
                    color: BakeBridgeColors.textMuted,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          Text(
            alert.timeAgo,
            style: textTheme.labelSmall?.copyWith(
              color: BakeBridgeColors.textSubtle,
              fontSize: 10.5,
            ),
          ),
        ],
      ),
    );
  }
}
