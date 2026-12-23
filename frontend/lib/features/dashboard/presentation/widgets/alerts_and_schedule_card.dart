// ============================================================================
// FILE OVERVIEW: alerts_and_schedule_card.dart
// What this file does: Displays the "Quick Alerts" panel (urgent inquiries,
// pending payments, reminders) stacked above a "2-Day Fulfillment Snapshot"
// (Today's and Tomorrow's pickup & delivery counts) inside a scrollable card.
// How it fits into BakeBridge: Sits right beside the Orders Over Time chart on
// desktop (or below it on mobile) so the baker immediately sees what needs
// attention right now.
// ============================================================================

import 'package:flutter/material.dart';

import 'package:bakebridge_admin/core/theme/app_theme.dart';
import 'package:bakebridge_admin/features/dashboard/data/models/dashboard_overview.dart';

// ----------------------------------------------------------------------------
// WHAT: A StatefulWidget card showing Quick Alerts and a 2-day schedule preview.
// WHY:  Needs to be "Stateful" solely to own and properly clean up a
//       ScrollController for the visible scrollbar inside the card.
// INPUTS/STATE: Receives `alerts` (List<QuickAlertItem>) and `schedule`
//               (List<UpcomingScheduleSummary>).
// HOW:  Creates `_AlertsAndScheduleCardState` which holds the ScrollController
//       and renders a bounded scrollable area so the card never grows too tall.
// ----------------------------------------------------------------------------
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

// ----------------------------------------------------------------------------
// WHAT: Companion State class that manages the scrollbar controller and UI.
// WHY:  A ScrollController allocates resources and must be disposed when the
//       widget leaves the screen to prevent memory leaks.
// INPUTS/STATE: Owns `_scrollController`; reads `widget.alerts` & `widget.schedule`.
// HOW:  Links `_scrollController` to both Scrollbar and SingleChildScrollView,
//       then disposes it inside `dispose()`.
// ----------------------------------------------------------------------------
class _AlertsAndScheduleCardState extends State<AlertsAndScheduleCard> {
  // Connects the visible scrollbar thumb to the scrolling list inside the card.
  final ScrollController _scrollController = ScrollController();

  // --------------------------------------------------------------------------
  // WHAT: Frees the ScrollController when this card is removed from screen.
  // WHY:  Prevents wasted memory / leaks — always pair controllers with dispose().
  // INPUTS/STATE: `_scrollController`.
  // HOW:  Calls `_scrollController.dispose()` then `super.dispose()`.
  // --------------------------------------------------------------------------
  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  // --------------------------------------------------------------------------
  // WHAT: Builds the rounded card, header, scrollable alerts, and 2-day snapshot.
  // WHY:  Draws the alerts panel with a capped height so it aligns neatly next
  //       to the chart on desktop screens.
  // INPUTS/STATE: Uses `widget.alerts` and `widget.schedule`.
  // HOW:  Places alerts above a horizontal Divider and maps each upcoming day
  //       into a light summary box showing pickups, deliveries, and next slot.
  // --------------------------------------------------------------------------
  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    // Shorthand references to the lists passed into the parent StatefulWidget.
    final alerts = widget.alerts;
    final schedule = widget.schedule;

    // Outer white rounded card container.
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
          // Cap the inner list at 265px tall so long alert lists scroll inside
          // the card instead of pushing the whole dashboard page downward.
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 265),
            // Keeps the scrollbar visibly shown so the user knows they can scroll.
            child: Scrollbar(
              controller: _scrollController,
              thumbVisibility: true,
              radius: const Radius.circular(999),
              child: SingleChildScrollView(
                key: const Key('alerts_schedule_scroll_view'),
                controller: _scrollController,
                // Right padding gives breathing room between cards and scrollbar.
                padding: const EdgeInsets.only(right: 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Render one colored _AlertTile for every alert item.
                    ...alerts.map(
                      (alert) => Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: _AlertTile(alert: alert),
                      ),
                    ),
                    // Thin line separating Alerts from the 2-Day Snapshot section.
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
                    // Render one compact box per day (Today, Tomorrow).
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
                              // Wrap lets the pickup/delivery text drop to the next
                              // line cleanly on narrow screens instead of overflowing.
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

// ----------------------------------------------------------------------------
// WHAT: Private helper widget that displays a single color-coded alert box.
// WHY:  Urgent alerts (red), warnings (orange), and info (pink/secondary) need
//       distinct visual styling so the admin notices critical items first.
// INPUTS/STATE: `alert` — a QuickAlertItem containing title, subtitle, timeAgo, severity.
// HOW:  Uses a Dart switch expression with a record `(bg, fg, icon)` to pick
//       background color, foreground/border color, and icon from severity,
//       then lays out [icon | title+subtitle | timeAgo] in a Row.
// ----------------------------------------------------------------------------
class _AlertTile extends StatelessWidget {
  const _AlertTile({required this.alert});

  final QuickAlertItem alert;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    // Record destructuring picks 3 matching values (bg, fg, icon) at once.
    final (bg, fg, icon) = switch (alert.severity) {
      // Red theme + chat icon for urgent WhatsApp inquiries.
      AlertSeverity.urgent => (
          BakeBridgeColors.errorSoft,
          BakeBridgeColors.error,
          Icons.mark_chat_unread_outlined,
        ),
      // Orange theme + wallet icon for pending payment warnings.
      AlertSeverity.warning => (
          BakeBridgeColors.primarySoft,
          BakeBridgeColors.primaryHover,
          Icons.account_balance_wallet_outlined,
        ),
      // Soft accent theme + bell icon for general reminders.
      AlertSeverity.info => (
          BakeBridgeColors.secondarySoft,
          BakeBridgeColors.secondaryAccent,
          Icons.notifications_active_outlined,
        ),
    };

    // Slightly see-through (70% opacity) colored box with a faint matching border.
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
