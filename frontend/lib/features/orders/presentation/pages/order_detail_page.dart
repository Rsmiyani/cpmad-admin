// ============================================================================
// FILE OVERVIEW:
// This file builds the "Order Detail" screen for a single order (e.g.,
// `/orders/BB-1048`) in BakeBridge.
// What this screen does:
//   - Immediately marks the order as "checked/read" so its orange unread dot
//     and sidebar badge count decrease automatically.
//   - Shows a guided, step-by-step "Quick Actions" bar (Confirm -> Payment ->
//     Start Preparing -> Mark Ready -> Pickup Reminder/Dispatch -> Delivered)
//     with a live "Sending message..." spinner lock so buttons can't be double-clicked.
//   - Shows "Other Actions" (Modify, Reschedule, Cancel, Refund) that open
//     popup dialogs from `order_action_dialogs.dart`.
//   - Displays a responsive desktop/mobile grid of cards: Cake Details & Totals,
//     Customer Info, Fulfilment & Schedule (+ Google Maps link via `url_launcher`),
//     Custom Cake Reference Photos (tap to enlarge), and Message & Notes.
// ============================================================================

// Core Flutter UI widgets (Container, Row, Column, Wrap, CircularProgressIndicator).
import 'package:flutter/material.dart';
// Riverpod widgets so this page stays live-synced with `ordersControllerProvider`.
import 'package:flutter_riverpod/flutter_riverpod.dart';
// GoRouter for back navigation (`context.go('/orders')`).
import 'package:go_router/go_router.dart';
// Package that opens external links (Google Maps pin) in the browser or Maps app.
import 'package:url_launcher/url_launcher.dart';

// BakeBridge brand theme colors, shadows, and rounded corners.
import 'package:bakebridge_admin/core/theme/app_theme.dart';
// Shared portal layout wrapper + notice/error snackbar helpers (`showAdminNotice`).
import 'package:bakebridge_admin/features/admin_shell/presentation/widgets/admin_portal_shell.dart';
// Shared thumbnail widget and full-screen zoomable photo preview dialog.
import 'package:bakebridge_admin/features/admin_shell/presentation/widgets/image_preview_dialog.dart';
// Money formatter helper (`formatInr()`).
import 'package:bakebridge_admin/features/dashboard/data/dashboard_overview_repository.dart';
// Order data models and status/payment/fulfilment enums.
import 'package:bakebridge_admin/features/orders/data/models/order_record.dart';
// Riverpod providers for reading one order, running actions, and marking it read.
import 'package:bakebridge_admin/features/orders/presentation/providers/orders_provider.dart';
// Popup dialogs for Modify, Reschedule, Cancel, and Refund actions.
import 'package:bakebridge_admin/features/orders/presentation/widgets/order_action_dialogs.dart';
// Reusable colored status/payment/fulfilment pill chips.
import 'package:bakebridge_admin/features/orders/presentation/widgets/order_status_badges.dart';

// ----------------------------------------------------------------------------
// WIDGET: OrderDetailPage (ConsumerStatefulWidget)
// WHAT: Full detail & action screen for one specific order number.
// WHY: Needs local state (`_sendingTemplate`) to lock action buttons and show
//      a spinning loader while an API + WhatsApp notification call is in flight.
// INPUTS/STATE: `orderNumber` (passed from the route URL, e.g., "BB-1048").
// HOW: Delegates lifecycle, action handling, and layout to `_OrderDetailPageState`.
// ----------------------------------------------------------------------------
class OrderDetailPage extends ConsumerStatefulWidget {
  const OrderDetailPage({super.key, required this.orderNumber});

  // Order code extracted from the URL path `/orders/:orderNumber`.
  final String orderNumber;

  @override
  ConsumerState<OrderDetailPage> createState() => _OrderDetailPageState();
}

// ----------------------------------------------------------------------------
// STATE: _OrderDetailPageState
// WHAT: Marks the opened order as checked, launches Google Maps links, runs
//       order actions safely with spinner/error handling, and builds the UI.
// WHY: Prevents accidental double-clicks that could send duplicate WhatsApp
//      messages to a customer.
// INPUTS/STATE:
//   - `_sendingTemplate`: Name of the template currently being sent (null = idle).
// HOW:
//   - `initState()` and `didUpdateWidget()` mark the order as read.
//   - `_runOrderAction()` locks all buttons, awaits the API call, shows a green
//     success notice or red error banner, then always unlocks in `finally`.
// ----------------------------------------------------------------------------
class _OrderDetailPageState extends ConsumerState<OrderDetailPage> {
  // Tracks which WhatsApp action is currently running (null when no call is active).
  String? _sendingTemplate;

  @override
  void initState() {
    super.initState();
    // Opening this page immediately marks the order as seen/checked.
    _markCurrentOrderChecked();
  }

  @override
  void didUpdateWidget(covariant OrderDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // If the user jumped directly from one order URL to another, mark the new one read too.
    if (oldWidget.orderNumber != widget.orderNumber) {
      _markCurrentOrderChecked();
    }
  }

  // Schedules marking the order checked right after the current build tick
  // (Riverpod forbids modifying providers directly inside initState).
  void _markCurrentOrderChecked() {
    Future.microtask(() {
      if (mounted) {
        ref
            .read(checkedOrdersProvider.notifier)
            .markChecked(widget.orderNumber);
      }
    });
  }

  // Opens the customer's shared delivery pin in Google Maps / external browser.
  Future<void> _openMapsUrl(BuildContext context, String url) async {
    // Parse text into a valid Uri object; stop silently if malformed.
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    // Ask the OS/browser to open the map externally (outside the dashboard app).
    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    // If opening failed and the page is still visible, show a fallback notice.
    if (!launched && context.mounted) {
      showAdminNotice(context, 'Could not open map link: $url');
    }
  }

  // --------------------------------------------------------------------------
  // METHOD: _runOrderAction
  // WHAT: Central wrapper for executing ANY order update button safely.
  // WHY: Guarantees only one WhatsApp update runs at a time, shows a loading
  //      spinner on the exact clicked button, handles errors cleanly, and
  //      always unlocks the UI even if the server fails.
  // INPUTS/STATE: `action` async callback, friendly `label`, and `templateName`.
  // HOW: Sets `_sendingTemplate` -> `await action()` -> success notice OR
  //      `catch` error toast -> `finally` clears `_sendingTemplate`.
  // --------------------------------------------------------------------------
  Future<void> _runOrderAction(
    Future<OrderRecord> Function() action, {
    required String label,
    required String templateName,
  }) async {
    // Guard against double-taps while another request is already running.
    if (_sendingTemplate != null) return;
    // Trigger rebuild to disable buttons and display the sending spinner.
    setState(() => _sendingTemplate = templateName);
    try {
      // Wait for the backend API update + WhatsApp trigger to finish.
      await action();
      // Bail out if user navigated away before the request returned.
      if (!mounted) return;
      // Show green confirmation toast at the bottom/top of the portal shell.
      showAdminNotice(
        context,
        '$label · Customer notified on WhatsApp',
      );
    } catch (err) {
      if (!mounted) return;
      // Show clear red error banner if anything went wrong.
      showAdminError(context, err.toString());
    } finally {
      // `finally` always runs (success or error) so buttons never get stuck locked.
      if (mounted) {
        setState(() => _sendingTemplate = null);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final orderNumber = widget.orderNumber;
    // Watch just this single order so the UI updates automatically after actions.
    final orderAsync = ref.watch(orderByNumberProvider(orderNumber));
    // Grab the controller notifier to invoke action methods on button taps.
    final notifier = ref.read(ordersControllerProvider.notifier);
    final textTheme = Theme.of(context).textTheme;
    // True whenever ANY action button is waiting on the backend.
    final isSending = _sendingTemplate != null;

    return AdminPortalShell(
      activeSection: AdminNavSection.orders,
      pageTitle: 'Order $orderNumber',
      pageSubtitle: 'Full order details & quick customer updates',
      mobileTitle: orderNumber,
      // Back button returning directly to the Orders list page.
      headerLeading: OutlinedButton.icon(
        key: const Key('back_to_orders_button'),
        onPressed: () => context.go('/orders'),
        icon: const Icon(Icons.arrow_back_rounded, size: 17),
        label: const Text('Orders'),
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(0, 40),
          padding: const EdgeInsets.symmetric(horizontal: 14),
        ),
      ),
      headerActions: [
        // Manual reload icon button fetching fresh data from the backend.
        IconButton(
          key: const Key('order_detail_refresh_button'),
          tooltip: 'Refresh order',
          onPressed: orderAsync.isLoading ? null : () => notifier.loadOrders(),
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
      // Handle all 3 async states: loading, error, and loaded (including null/not found).
      body: orderAsync.when(
        loading: () => const Center(
          child: CircularProgressIndicator(color: BakeBridgeColors.primary),
        ),
        error: (err, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  err.toString(),
                  textAlign: TextAlign.center,
                  style: textTheme.bodyMedium?.copyWith(
                    color: BakeBridgeColors.error,
                  ),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: () => notifier.loadOrders(),
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('Retry'),
                ),
              ],
            ),
          ),
        ),
        data: (order) {
          // Friendly empty view if the URL contains an unknown order number.
          if (order == null) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.receipt_long_outlined,
                      size: 48,
                      color: BakeBridgeColors.textSubtle,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Order $orderNumber not found',
                      style: textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 12),
                    ElevatedButton.icon(
                      onPressed: () => context.go('/orders'),
                      icon: const Icon(Icons.arrow_back_rounded, size: 18),
                      label: const Text('Back to Orders'),
                      style: ElevatedButton.styleFrom(
                        minimumSize: const Size(0, 44),
                        padding: const EdgeInsets.symmetric(horizontal: 20),
                      ),
                    ),
                  ],
                ),
              ),
            );
          }

          // Boolean flags used to enable/disable buttons in strict sequential order.
          final isCancelled = order.orderStatus == OrdersStatus.cancelled;
          final isCompleted = order.orderStatus == OrdersStatus.completed;
          final isPaid = order.paymentStatus == OrderPaymentStatus.paid;
          final isRefunded = order.paymentStatus == OrderPaymentStatus.refunded;
          final isPickup = order.fulfillmentType == OrderFulfillmentType.pickup;
          // Convert status enum to a numeric step index so we know which steps are done.
          final statusRank = switch (order.orderStatus) {
            OrdersStatus.pending => 0,
            OrdersStatus.confirmed => 1,
            OrdersStatus.preparing => 2,
            OrdersStatus.ready => 3,
            OrdersStatus.dispatched => 4,
            OrdersStatus.completed => 5,
            OrdersStatus.cancelled => -1,
          };
          // Pickup has 5 workflow steps; Delivery has 6 (includes Dispatch).
          final totalSteps = isPickup ? 5 : 6;
          // Checkmark flags showing completed steps in green.
          final confirmDone = !isCancelled && statusRank >= 1;
          // Payment step unlocks right after Confirm while order is still unpaid.
          final paymentActive = !isCancelled &&
              order.orderStatus == OrdersStatus.confirmed &&
              !isPaid &&
              !isRefunded;
          final paymentDone = !isCancelled && (isPaid || statusRank >= 2);
          final preparingDone = !isCancelled && statusRank >= 2;
          final readyDone = !isCancelled && statusRank >= 3;
          final dispatchedDone = !isCancelled && statusRank >= 4;
          // Badge text displayed on the top-right of the Quick Actions card.
          final stepLabel = isCancelled
              ? 'Order Cancelled'
              : isCompleted
                  ? 'Order Completed'
                  : order.orderStatus == OrdersStatus.pending
                      ? 'Step 1 of $totalSteps · Confirm Order'
                      : paymentActive
                          ? 'Step 2 of $totalSteps · Collect Payment'
                          : order.orderStatus == OrdersStatus.confirmed
                              ? 'Step 3 of $totalSteps · Start Preparing'
                              : order.orderStatus == OrdersStatus.preparing
                                  ? 'Step 4 of $totalSteps · Mark Ready'
                                  : order.orderStatus == OrdersStatus.ready
                                      ? (isPickup
                                          ? 'Step 5 of 5 · Pickup Handover'
                                          : 'Step 5 of 6 · Dispatch')
                                      : 'Step 6 of 6 · Mark Delivered';

          return SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1240),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Sequential quick actions card
                    Container(
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        color: BakeBridgeColors.card,
                        borderRadius: BorderRadius.circular(BakeBridgeTheme.radius),
                        border: Border.all(color: BakeBridgeColors.border),
                        boxShadow: BakeBridgeTheme.softShadow,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  'Quick Actions',
                                  style: textTheme.titleMedium?.copyWith(
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                              // Swap the step badge with a live "Sending message..." pill while loading.
                              if (isSending)
                                Container(
                                  key: const Key('action_sending_banner'),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: BakeBridgeColors.primarySoft,
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const SizedBox(
                                        width: 12,
                                        height: 12,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: BakeBridgeColors.primaryHover,
                                        ),
                                      ),
                                      const SizedBox(width: 7),
                                      Text(
                                        'Sending message...',
                                        style: textTheme.labelSmall?.copyWith(
                                          color: BakeBridgeColors.primaryHover,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                    ],
                                  ),
                                )
                              else
                                // Shows current progress like "Step 2 of 6 · Collect Payment".
                                Container(
                                  key: const Key('order_step_badge'),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: isCompleted
                                        ? BakeBridgeColors.successSoft
                                        : isCancelled
                                            ? BakeBridgeColors.errorSoft
                                            : BakeBridgeColors.background,
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(
                                      color: isCompleted
                                          ? BakeBridgeColors.success.withValues(alpha: 0.3)
                                          : isCancelled
                                              ? BakeBridgeColors.error.withValues(alpha: 0.3)
                                              : BakeBridgeColors.divider,
                                    ),
                                  ),
                                  child: Text(
                                    stepLabel,
                                    style: textTheme.labelSmall?.copyWith(
                                      color: isCompleted
                                          ? BakeBridgeColors.success
                                          : isCancelled
                                              ? BakeBridgeColors.error
                                              : BakeBridgeColors.textMuted,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Follow the steps in order. Each action updates the order and notifies the customer on WhatsApp.',
                            style: textTheme.bodySmall?.copyWith(
                              color: BakeBridgeColors.textMuted,
                            ),
                          ),
                          const SizedBox(height: 16),
                          // Row 1: Strict sequential Order Flow with arrows
                          // Each button unlocks ONLY when the previous stage is finished.
                          Wrap(
                            spacing: 6,
                            runSpacing: 10,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              // Step 1: Confirm Order (enabled only while Pending).
                              _TemplateActionButton(
                                key: const Key('action_confirm_order'),
                                label: 'Confirm',
                                templateName: 'order_confirmation',
                                icon: Icons.check_circle_outline_rounded,
                                isDone: confirmDone,
                                isPrimary: order.orderStatus == OrdersStatus.pending,
                                isLoading: _sendingTemplate == 'order_confirmation',
                                onPressed: isSending ||
                                        isCancelled ||
                                        order.orderStatus != OrdersStatus.pending
                                    ? null
                                    : () => _runOrderAction(
                                          () => notifier.confirmOrder(order.orderNumber),
                                          label: 'Confirmed',
                                          templateName: 'order_confirmation',
                                        ),
                              ),
                              _FlowArrow(isDone: confirmDone),
                              // Step 2: Grouped Payment buttons (Reminder + Payment Received).
                              _StepGroup(
                                isActive: paymentActive,
                                isDone: paymentDone,
                                children: [
                                  _TemplateActionButton(
                                    key: const Key('action_payment_pending'),
                                    label: 'Payment Reminder',
                                    templateName: 'payment_pending',
                                    icon: Icons.notifications_active_outlined,
                                    isLoading: _sendingTemplate == 'payment_pending',
                                    onPressed: isSending || !paymentActive
                                        ? null
                                        : () => _runOrderAction(
                                              () => notifier.sendPaymentReminder(
                                                order.orderNumber,
                                              ),
                                              label: 'Payment reminder',
                                              templateName: 'payment_pending',
                                            ),
                                  ),
                                  _TemplateActionButton(
                                    key: const Key('action_mark_paid'),
                                    label: 'Payment Received',
                                    templateName: 'payment_received',
                                    icon: Icons.payments_outlined,
                                    isDone: paymentDone,
                                    isSuccess: paymentActive,
                                    isLoading: _sendingTemplate == 'payment_received',
                                    onPressed: isSending || !paymentActive
                                        ? null
                                        : () => _runOrderAction(
                                              () => notifier.markPaymentReceived(
                                                order.orderNumber,
                                              ),
                                              label: 'Payment received',
                                              templateName: 'payment_received',
                                            ),
                                  ),
                                ],
                              ),
                              _FlowArrow(isDone: paymentDone),
                              // Step 3: Start Preparing (requires Confirmed + Paid).
                              _TemplateActionButton(
                                key: const Key('action_start_preparing'),
                                label: 'Start Preparing',
                                templateName: 'order_preparing',
                                icon: Icons.bakery_dining_outlined,
                                isDone: preparingDone,
                                isPrimary:
                                    order.orderStatus == OrdersStatus.confirmed && isPaid,
                                isLoading: _sendingTemplate == 'order_preparing',
                                onPressed: isSending ||
                                        order.orderStatus != OrdersStatus.confirmed ||
                                        !isPaid
                                    ? null
                                    : () => _runOrderAction(
                                          () => notifier.startPreparing(order.orderNumber),
                                          label: 'Preparing started',
                                          templateName: 'order_preparing',
                                        ),
                              ),
                              _FlowArrow(isDone: preparingDone),
                              // Step 4: Mark Ready (requires Preparing).
                              _TemplateActionButton(
                                key: const Key('action_mark_ready'),
                                label: 'Mark Ready',
                                templateName: 'order_ready',
                                icon: Icons.inventory_2_outlined,
                                isDone: readyDone,
                                isPrimary: order.orderStatus == OrdersStatus.preparing,
                                isLoading: _sendingTemplate == 'order_ready',
                                onPressed: isSending ||
                                        order.orderStatus != OrdersStatus.preparing
                                    ? null
                                    : () => _runOrderAction(
                                          () => notifier.markReady(order.orderNumber),
                                          label: 'Marked ready',
                                          templateName: 'order_ready',
                                        ),
                              ),
                              _FlowArrow(isDone: readyDone),
                              // Step 5/6 branch: Pickup orders show Reminder + Mark Delivered;
                              // Delivery orders show Dispatch -> Mark Delivered.
                              if (isPickup)
                                _StepGroup(
                                  isActive: order.orderStatus == OrdersStatus.ready,
                                  isDone: isCompleted,
                                  children: [
                                    _TemplateActionButton(
                                      key: const Key('action_pickup_reminder'),
                                      label: 'Pickup Reminder',
                                      templateName: 'pickup_reminder',
                                      icon: Icons.alarm_outlined,
                                      isLoading: _sendingTemplate == 'pickup_reminder',
                                      onPressed: isSending ||
                                              order.orderStatus != OrdersStatus.ready
                                          ? null
                                          : () => _runOrderAction(
                                                () => notifier.sendPickupReminder(
                                                  order.orderNumber,
                                                ),
                                                label: 'Pickup reminder',
                                                templateName: 'pickup_reminder',
                                              ),
                                    ),
                                    _TemplateActionButton(
                                      key: const Key('action_mark_delivered'),
                                      label: 'Mark Delivered',
                                      templateName: 'order_delivered',
                                      icon: Icons.task_alt_rounded,
                                      isDone: isCompleted,
                                      isSuccess: order.orderStatus == OrdersStatus.ready,
                                      isLoading: _sendingTemplate == 'order_delivered',
                                      onPressed: isSending ||
                                              order.orderStatus != OrdersStatus.ready
                                          ? null
                                          : () => _runOrderAction(
                                                () => notifier.markDelivered(
                                                  order.orderNumber,
                                                ),
                                                label: 'Marked delivered',
                                                templateName: 'order_delivered',
                                              ),
                                    ),
                                  ],
                                )
                              else ...[
                                _TemplateActionButton(
                                  key: const Key('action_dispatch'),
                                  label: 'Dispatch',
                                  templateName: 'order_dispatched',
                                  icon: Icons.delivery_dining_outlined,
                                  isDone: dispatchedDone,
                                  isPrimary: order.orderStatus == OrdersStatus.ready,
                                  isLoading: _sendingTemplate == 'order_dispatched',
                                  onPressed: isSending ||
                                          order.orderStatus != OrdersStatus.ready
                                      ? null
                                      : () => _runOrderAction(
                                            () => notifier.dispatchOrder(
                                              order.orderNumber,
                                            ),
                                            label: 'Dispatched',
                                            templateName: 'order_dispatched',
                                          ),
                                ),
                                _FlowArrow(isDone: dispatchedDone),
                                _TemplateActionButton(
                                  key: const Key('action_mark_delivered'),
                                  label: 'Mark Delivered',
                                  templateName: 'order_delivered',
                                  icon: Icons.task_alt_rounded,
                                  isDone: isCompleted,
                                  isSuccess:
                                      order.orderStatus == OrdersStatus.dispatched,
                                  isLoading: _sendingTemplate == 'order_delivered',
                                  onPressed: isSending ||
                                          order.orderStatus != OrdersStatus.dispatched
                                      ? null
                                      : () => _runOrderAction(
                                            () => notifier.markDelivered(
                                              order.orderNumber,
                                            ),
                                            label: 'Marked delivered',
                                            templateName: 'order_delivered',
                                          ),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 16),
                          const Divider(height: 1),
                          const SizedBox(height: 14),
                          // Row 2: Secondary order actions (Modify, Reschedule, Cancel, Refund).
                          // Each opens a confirmation/form dialog before making an API call.
                          Wrap(
                            spacing: 10,
                            runSpacing: 10,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Padding(
                                padding: const EdgeInsets.only(right: 4),
                                child: Text(
                                  'Other Actions',
                                  style: textTheme.labelMedium?.copyWith(
                                    color: BakeBridgeColors.textMuted,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                              // Opens ModifyOrderDialog (cake message, notes, price).
                              _TemplateActionButton(
                                key: const Key('action_modify'),
                                label: 'Modify',
                                templateName: 'order_modified',
                                icon: Icons.edit_outlined,
                                isLoading: _sendingTemplate == 'order_modified',
                                onPressed: isSending || isCancelled || isCompleted
                                    ? null
                                    : () async {
                                        final res = await showModifyOrderDialog(
                                          context,
                                          order,
                                        );
                                        // Stop if user clicked Cancel or navigated away.
                                        if (res == null || !context.mounted) return;
                                        await _runOrderAction(
                                          () => notifier.modifyOrder(
                                            order.orderNumber,
                                            cakeMessage: res.cakeMessage,
                                            notes: res.notes,
                                            finalTotal: res.finalTotal,
                                          ),
                                          label: 'Modified',
                                          templateName: 'order_modified',
                                        );
                                      },
                              ),
                              // Opens RescheduleOrderDialog (new date & time slot).
                              _TemplateActionButton(
                                key: const Key('action_reschedule'),
                                label: 'Reschedule',
                                templateName: 'order_rescheduled',
                                icon: Icons.event_repeat_outlined,
                                isLoading: _sendingTemplate == 'order_rescheduled',
                                onPressed: isSending || isCancelled || isCompleted
                                    ? null
                                    : () async {
                                        final res = await showRescheduleOrderDialog(
                                          context,
                                          order,
                                        );
                                        if (res == null || !context.mounted) return;
                                        await _runOrderAction(
                                          () => notifier.rescheduleOrder(
                                            order.orderNumber,
                                            scheduledDate: res.scheduledDate,
                                            scheduledSlot: res.scheduledSlot,
                                          ),
                                          label: 'Rescheduled',
                                          templateName: 'order_rescheduled',
                                        );
                                      },
                              ),
                              // Red destructive button opening the reusable reason dialog for Cancel.
                              _TemplateActionButton(
                                key: const Key('action_cancel'),
                                label: 'Cancel',
                                templateName: 'order_cancelled',
                                icon: Icons.cancel_outlined,
                                isDestructive: true,
                                isLoading: _sendingTemplate == 'order_cancelled',
                                onPressed: isSending || isCancelled || isCompleted
                                    ? null
                                    : () async {
                                        final reason = await showReasonConfirmDialog(
                                          context,
                                          title: 'Cancel ${order.orderNumber}?',
                                          description:
                                              'Marks the order as Cancelled and notifies the customer on WhatsApp.',
                                          fieldLabel: 'Cancellation Reason (optional)',
                                          fieldHint: 'e.g., Customer requested cancellation',
                                          confirmLabel: 'Cancel Order',
                                          isDestructive: true,
                                        );
                                        if (reason == null || !context.mounted) return;
                                        await _runOrderAction(
                                          () => notifier.cancelOrder(
                                            order.orderNumber,
                                            reason: reason,
                                          ),
                                          label: 'Cancelled',
                                          templateName: 'order_cancelled',
                                        );
                                      },
                              ),
                              // Red destructive button for Refund (allowed only if Paid or Cancelled, and not already refunded).
                              _TemplateActionButton(
                                key: const Key('action_refund'),
                                label: 'Refund',
                                templateName: 'refund_processed',
                                icon: Icons.currency_exchange_rounded,
                                isDestructive: true,
                                isLoading: _sendingTemplate == 'refund_processed',
                                onPressed: isSending ||
                                        isRefunded ||
                                        (!isPaid && !isCancelled)
                                    ? null
                                    : () async {
                                        final note = await showReasonConfirmDialog(
                                          context,
                                          title: 'Mark Refund Processed?',
                                          description:
                                              'Marks payment as Refunded and notifies the customer on WhatsApp.',
                                          fieldLabel: 'Refund Note (optional)',
                                          fieldHint: 'e.g., UPI Ref #481290',
                                          confirmLabel: 'Confirm Refund',
                                          isDestructive: true,
                                        );
                                        if (note == null || !context.mounted) return;
                                        await _runOrderAction(
                                          () => notifier.refundOrder(
                                            order.orderNumber,
                                            note: note,
                                          ),
                                          label: 'Refund processed',
                                          templateName: 'refund_processed',
                                        );
                                      },
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),

                    // Responsive balanced detail layout
                    // Uses 2 columns on desktop (>= 900px) and 1 stacked column on mobile.
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final wide = constraints.maxWidth >= 900;
                        // Shared fulfilment card reused in both desktop and mobile trees.
                        final fulfillmentCard = _FulfillmentCard(
                          order: order,
                          onOpenMaps: order.deliveryMapsUrl == null
                              ? null
                              : () => _openMapsUrl(context, order.deliveryMapsUrl!),
                        );

                        // Desktop layout: 60% left column / 40% right column, equal card heights via IntrinsicHeight.
                        if (wide) {
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              IntrinsicHeight(
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: [
                                    Expanded(
                                      flex: 60,
                                      child: _CakeDetailsCard(
                                        order: order,
                                        stretchFooter: true,
                                      ),
                                    ),
                                    const SizedBox(width: 20),
                                    Expanded(
                                      flex: 40,
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          _CustomerInfoCard(order: order),
                                          const SizedBox(height: 16),
                                          Expanded(child: fulfillmentCard),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 20),
                              // If custom cake photos exist, split row 60/40 with Notes; else Notes takes full width.
                              if (order.customCake != null)
                                IntrinsicHeight(
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      Expanded(
                                        flex: 60,
                                        child: _CustomCakeReferenceCard(
                                          custom: order.customCake!,
                                        ),
                                      ),
                                      const SizedBox(width: 20),
                                      Expanded(
                                        flex: 40,
                                        child: _NotesCard(order: order),
                                      ),
                                    ],
                                  ),
                                )
                              else
                                _NotesCard(order: order, wideLayout: true),
                            ],
                          );
                        }

                        // Mobile/tablet layout: stack every card cleanly top-to-bottom.
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _CakeDetailsCard(order: order),
                            if (order.customCake != null) ...[
                              const SizedBox(height: 16),
                              _CustomCakeReferenceCard(custom: order.customCake!),
                            ],
                            const SizedBox(height: 16),
                            _NotesCard(order: order),
                            const SizedBox(height: 16),
                            _CustomerInfoCard(order: order),
                            const SizedBox(height: 16),
                            fulfillmentCard,
                          ],
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

// ----------------------------------------------------------------------------
// WIDGET: _FlowArrow (private)
// WHAT: Draws a tiny horizontal connector line + chevron arrow between steps.
// WHY: Visually guides the bakery owner left-to-right through the workflow.
// INPUTS/STATE: `isDone` (turns green when the previous step is complete).
// HOW: Uses a `Stack` layering a thin horizontal Container and an arrow Icon.
// ----------------------------------------------------------------------------
class _FlowArrow extends StatelessWidget {
  const _FlowArrow({required this.isDone});

  final bool isDone;

  @override
  Widget build(BuildContext context) {
    final color = isDone
        ? BakeBridgeColors.success.withValues(alpha: 0.75)
        : BakeBridgeColors.border;
    return SizedBox(
      width: 24,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned(
            left: 0,
            right: 7,
            child: Container(height: 1.8, color: color),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: Icon(Icons.chevron_right_rounded, size: 17, color: color),
          ),
        ],
      ),
    );
  }
}

// ----------------------------------------------------------------------------
// WIDGET: _StepGroup (private)
// WHAT: Soft tinted pill box grouping two buttons that belong to the same step
//       (e.g., Payment Reminder + Payment Received, or Pickup Reminder + Delivered).
// WHY: Shows the user that both buttons sit inside the same workflow step.
// INPUTS/STATE: `children`, `isActive` (primary tint), `isDone` (green tint).
// HOW: Picks background/border color based on done/active/idle state.
// ----------------------------------------------------------------------------
class _StepGroup extends StatelessWidget {
  const _StepGroup({
    required this.children,
    this.isActive = false,
    this.isDone = false,
  });

  final List<Widget> children;
  final bool isActive;
  final bool isDone;

  @override
  Widget build(BuildContext context) {
    final bg = isDone
        ? BakeBridgeColors.successSoft.withValues(alpha: 0.45)
        : isActive
            ? BakeBridgeColors.primarySoft.withValues(alpha: 0.45)
            : BakeBridgeColors.background;
    final border = isDone
        ? BakeBridgeColors.success.withValues(alpha: 0.35)
        : isActive
            ? BakeBridgeColors.primary.withValues(alpha: 0.45)
            : BakeBridgeColors.divider;
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: border),
      ),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: children,
      ),
    );
  }
}

// ----------------------------------------------------------------------------
// WIDGET: _TemplateActionButton (private)
// WHAT: Smart reusable button for every Quick Action and Other Action.
// WHY: Handles 4 visual states automatically:
//   1. Done (`isDone`): Disabled green button with a checkmark icon.
//   2. Loading (`isLoading`): Disabled button with spinning wheel + "Sending...".
//   3. Primary active (`isPrimary`): Highlighted filled button for the next step.
//   4. Normal / Success / Destructive / Disabled outlined button.
// INPUTS/STATE: label, templateName, icon, onPressed, and style state flags.
// HOW: Checks flags in priority order (`isDone`, then `isPrimary`, then outlined)
//      to render the right button appearance.
// ----------------------------------------------------------------------------
class _TemplateActionButton extends StatelessWidget {
  const _TemplateActionButton({
    super.key,
    required this.label,
    required this.templateName,
    required this.icon,
    required this.onPressed,
    this.isPrimary = false,
    this.isSuccess = false,
    this.isDestructive = false,
    this.isLoading = false,
    this.isDone = false,
  });

  final String label;
  final String templateName;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool isPrimary;
  final bool isSuccess;
  final bool isDestructive;
  final bool isLoading;
  final bool isDone;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;

    // Visual State 1: Completed step — soft green disabled button with checkmark.
    if (isDone && !isLoading) {
      return OutlinedButton.icon(
        onPressed: null,
        icon: const Icon(
          Icons.check_circle_rounded,
          size: 16,
          color: BakeBridgeColors.success,
        ),
        label: Text(label),
        style: OutlinedButton.styleFrom(
          disabledForegroundColor: BakeBridgeColors.success,
          backgroundColor: BakeBridgeColors.successSoft.withValues(alpha: 0.65),
          side: BorderSide(color: BakeBridgeColors.success.withValues(alpha: 0.3)),
          minimumSize: const Size(0, 38),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
        ),
      );
    }

    // Visual State 2: Highlighted main next step (or spinning while sending).
    if (isPrimary && (enabled || isLoading)) {
      return Tooltip(
        message: 'Updates order & notifies customer',
        child: ElevatedButton.icon(
          onPressed: isLoading ? null : onPressed,
          icon: isLoading
              ? const SizedBox(
                  width: 15,
                  height: 15,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: BakeBridgeColors.primaryHover,
                  ),
                )
              : Icon(icon, size: 17),
          label: Text(isLoading ? 'Sending...' : label),
          style: ElevatedButton.styleFrom(
            minimumSize: const Size(0, 38),
            padding: const EdgeInsets.symmetric(horizontal: 13),
            textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
            disabledBackgroundColor: isLoading ? BakeBridgeColors.primarySoft : null,
            disabledForegroundColor: isLoading ? BakeBridgeColors.primaryHover : null,
          ),
        ),
      );
    }

    // Compute foreground & border color for standard/success/destructive/disabled buttons.
    final fg = (!enabled && !isLoading)
        ? BakeBridgeColors.textSubtle
        : isDestructive
            ? BakeBridgeColors.error
            : isSuccess
                ? BakeBridgeColors.success
                : BakeBridgeColors.text;
    final sideColor = (!enabled && !isLoading)
        ? BakeBridgeColors.divider
        : isDestructive
            ? BakeBridgeColors.error.withValues(alpha: 0.45)
            : isSuccess
                ? BakeBridgeColors.success.withValues(alpha: 0.5)
                : isLoading
                    ? BakeBridgeColors.primaryHover
                    : BakeBridgeColors.border;

    // Visual State 3/4: Outlined button (with spinner when `isLoading` is true).
    return Tooltip(
      message: 'Updates order & notifies customer',
      child: OutlinedButton.icon(
        onPressed: isLoading ? null : onPressed,
        icon: isLoading
            ? SizedBox(
                width: 15,
                height: 15,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: fg,
                ),
              )
            : Icon(icon, size: 16, color: fg),
        label: Text(isLoading ? 'Sending...' : label),
        style: OutlinedButton.styleFrom(
          foregroundColor: fg,
          disabledForegroundColor: fg,
          side: BorderSide(color: sideColor),
          backgroundColor: isLoading ? BakeBridgeColors.primarySoft : null,
          minimumSize: const Size(0, 38),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
        ),
      ),
    );
  }
}

// ----------------------------------------------------------------------------
// WIDGET: _DetailCard (private reusable card wrapper)
// WHAT: White rounded card with an icon, bold title, optional trailing badge,
//       divider line, and child content.
// WHY: Keeps every section card on Order Detail looking uniform and clean.
// INPUTS/STATE: title, icon, child, optional trailing widget, expandChild flag.
// HOW: When `expandChild` is true (desktop mode), wraps `child` in `Expanded`
//      so totals push neatly to the bottom of tall stretched cards.
// ----------------------------------------------------------------------------
class _DetailCard extends StatelessWidget {
  const _DetailCard({
    required this.title,
    required this.icon,
    required this.child,
    this.trailing,
    this.expandChild = false,
  });

  final String title;
  final IconData icon;
  final Widget child;
  final Widget? trailing;
  final bool expandChild;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: BakeBridgeColors.card,
        borderRadius: BorderRadius.circular(BakeBridgeTheme.radius),
        border: Border.all(color: BakeBridgeColors.border),
        boxShadow: BakeBridgeTheme.softShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 19, color: BakeBridgeColors.primaryHover),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w800,
                    color: BakeBridgeColors.text,
                  ),
                ),
              ),
              ?trailing,
            ],
          ),
          const SizedBox(height: 14),
          const Divider(height: 1),
          const SizedBox(height: 14),
          if (expandChild) Expanded(child: child) else child,
        ],
      ),
    );
  }
}

// ----------------------------------------------------------------------------
// WIDGET: _CakeDetailsCard (private)
// WHAT: Lists every cake item ordered (product code, name, weight, qty × price)
//       plus the Final Total, Amount Paid, and Balance Due summary box.
// WHY: Gives bakers and billing staff a complete invoice-style breakdown.
// INPUTS/STATE: `order` and `stretchFooter` (aligns totals box on desktop).
// HOW: Shows green "Eggless" pill if applicable, payment badge, maps items,
//      and displays ₹0 balance due if the order was refunded.
// ----------------------------------------------------------------------------
class _CakeDetailsCard extends StatelessWidget {
  const _CakeDetailsCard({
    required this.order,
    this.stretchFooter = false,
  });

  final OrderRecord order;
  final bool stretchFooter;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return _DetailCard(
      title: 'Cake Details (${order.totalQuantity} item${order.totalQuantity == 1 ? '' : 's'})',
      icon: Icons.cake_outlined,
      expandChild: stretchFooter,
      trailing: Wrap(
        spacing: 6,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          // Only show the green Eggless tag when requested by the customer.
          if (order.isEggless)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
              decoration: BoxDecoration(
                color: BakeBridgeColors.successSoft,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                'Eggless',
                style: textTheme.labelSmall?.copyWith(
                  color: BakeBridgeColors.success,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          OrderPaymentChip(status: order.paymentStatus),
        ],
      ),
      child: Column(
        children: [
          // Renders one line-item row for each cake inside `order.items`.
          ...order.items.map(
            (item) => Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: BakeBridgeColors.primarySoft,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      item.productCode,
                      style: textTheme.labelSmall?.copyWith(
                        color: BakeBridgeColors.primaryHover,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item.name,
                          style: textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          '${item.selectedWeight} · ${item.quantity} × ${formatInr(item.unitPrice)}',
                          style: textTheme.bodySmall?.copyWith(
                            color: BakeBridgeColors.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    formatInr(item.lineTotal),
                    style: textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
            ),
          ),
          // Push the price summary box to the bottom on stretched desktop cards.
          if (stretchFooter) const Spacer() else const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: BakeBridgeColors.background,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: BakeBridgeColors.divider),
            ),
            child: Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Final Total',
                      style: textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    Text(
                      formatInr(order.finalTotal),
                      style: textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                        color: BakeBridgeColors.primaryHover,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                const Divider(height: 1),
                const SizedBox(height: 10),
                _InfoRow(label: 'Amount Paid', value: formatInr(order.amountPaid)),
                const SizedBox(height: 6),
                // Show ₹0 balance due for refunded orders instead of misleadingly showing full price.
                _InfoRow(
                  label: 'Balance Due',
                  value: order.paymentStatus == OrderPaymentStatus.refunded
                      ? formatInr(0)
                      : formatInr(order.amountDue),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ----------------------------------------------------------------------------
// WIDGET: _CustomCakeReferenceCard (private)
// WHAT: Displays custom cake request code, flavour, photo captions, and
//       clickable reference photo thumbnails (online URLs + local preview assets).
// WHY: Bakers need to zoom in on customer inspiration photos when decorating
//      custom-designed cakes.
// INPUTS/STATE: `custom` (a CustomCakeReference object).
// HOW: Uses `List.generate` to create `ClickableCakeThumbnail` widgets; tapping
//      any thumbnail opens `showImagePreviewDialog()` starting at that exact
//      photo index (`imageUrls.length + i` for asset photos).
// ----------------------------------------------------------------------------
class _CustomCakeReferenceCard extends StatelessWidget {
  const _CustomCakeReferenceCard({required this.custom});

  final CustomCakeReference custom;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return _DetailCard(
      title: 'Custom Cake Reference (${custom.requestCode})',
      icon: Icons.photo_library_outlined,
      trailing: custom.totalPhotoCount > 0
          ? Text(
              'Tap photo to enlarge',
              style: textTheme.labelSmall?.copyWith(
                color: BakeBridgeColors.textMuted,
              ),
            )
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Flavour: ${custom.flavour}',
            style: textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700),
          ),
          // Show customer captions in quotes when available.
          if (custom.photoCaptions.isNotEmpty) ...[
            const SizedBox(height: 6),
            ...custom.photoCaptions.map(
              (c) => Text(
                '“$c”',
                style: textTheme.bodySmall?.copyWith(
                  color: BakeBridgeColors.textMuted,
                  fontStyle: FontStyle.italic,
                ),
              ),
            ),
          ],
          if (custom.totalPhotoCount > 0) ...[
            const SizedBox(height: 14),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                // Live backend photo URLs (production).
                ...List.generate(
                  custom.imageUrls.length,
                  (i) => ClickableCakeThumbnail(
                    key: Key('order_custom_photo_$i'),
                    imageUrl: custom.imageUrls[i],
                    onTap: () => showImagePreviewDialog(
                      context,
                      imageUrls: custom.imageUrls,
                      imageAssets: custom.imageAssets,
                      initialIndex: i,
                      title: 'Custom Cake ${custom.requestCode}',
                      captions: custom.photoCaptions,
                    ),
                  ),
                ),
                // Local bundled asset photos (sample/preview mode).
                ...List.generate(
                  custom.imageAssets.length,
                  (i) => ClickableCakeThumbnail(
                    key: Key('order_custom_asset_$i'),
                    imageAsset: custom.imageAssets[i],
                    onTap: () => showImagePreviewDialog(
                      context,
                      imageUrls: custom.imageUrls,
                      imageAssets: custom.imageAssets,
                      // Offset index so asset photos start right after URL photos in the viewer.
                      initialIndex: custom.imageUrls.length + i,
                      title: 'Custom Cake ${custom.requestCode}',
                      captions: custom.photoCaptions,
                    ),
                  ),
                ),
              ],
            ),
          ] else ...[
            const SizedBox(height: 10),
            Text(
              'No reference images attached.',
              style: textTheme.bodySmall?.copyWith(
                color: BakeBridgeColors.textMuted,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// ----------------------------------------------------------------------------
// WIDGET: _NotesCard (private)
// WHAT: Shows "Message on Cake" and "Special Instructions".
// WHY: Keeps baking-critical notes easy to read and impossible to miss.
// INPUTS/STATE: `order` and `wideLayout` (side-by-side split on desktop when
//               there is no custom cake photo card beside it).
// HOW: Displays friendly fallbacks ("None provided" / "No extra notes.") when empty.
// ----------------------------------------------------------------------------
class _NotesCard extends StatelessWidget {
  const _NotesCard({
    required this.order,
    this.wideLayout = false,
  });

  final OrderRecord order;
  final bool wideLayout;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final messageBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Message on Cake',
          style: textTheme.labelSmall?.copyWith(
            color: BakeBridgeColors.textMuted,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          order.cakeMessage.isEmpty ? 'None provided' : order.cakeMessage,
          style: textTheme.bodyMedium?.copyWith(
            color: BakeBridgeColors.text,
            fontWeight:
                order.cakeMessage.isEmpty ? FontWeight.w500 : FontWeight.w700,
          ),
        ),
      ],
    );

    final instructionsBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Special Instructions',
          style: textTheme.labelSmall?.copyWith(
            color: BakeBridgeColors.textMuted,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          order.notes.isEmpty ? 'No extra notes.' : order.notes,
          style: textTheme.bodyMedium?.copyWith(color: BakeBridgeColors.text),
        ),
      ],
    );

    return _DetailCard(
      title: 'Message & Notes',
      icon: Icons.sticky_note_2_outlined,
      // Split side-by-side with a vertical divider on wide full-width rows.
      child: wideLayout
          ? IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: messageBlock),
                  const VerticalDivider(width: 32, thickness: 1),
                  Expanded(child: instructionsBlock),
                ],
              ),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                messageBlock,
                const SizedBox(height: 14),
                instructionsBlock,
              ],
            ),
    );
  }
}

// ----------------------------------------------------------------------------
// WIDGET: _CustomerInfoCard (private)
// WHAT: Compact card displaying the customer's name and WhatsApp phone number.
// WHY: Lets bakery staff quickly identify or call the customer if needed.
// INPUTS/STATE: `order`.
// HOW: Reuses `_DetailCard` and two `_InfoRow` widgets.
// ----------------------------------------------------------------------------
class _CustomerInfoCard extends StatelessWidget {
  const _CustomerInfoCard({required this.order});

  final OrderRecord order;

  @override
  Widget build(BuildContext context) {
    return _DetailCard(
      title: 'Customer',
      icon: Icons.person_outline_rounded,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _InfoRow(label: 'Name', value: order.customerName),
          const SizedBox(height: 10),
          _InfoRow(label: 'WhatsApp Phone', value: order.customerPhone),
        ],
      ),
    );
  }
}

// ----------------------------------------------------------------------------
// WIDGET: _FulfillmentCard (private)
// WHAT: Shows Pickup vs Delivery badge, due date, time slot, delivery address
//       label, and an "Open in Google Maps" button for delivery orders.
// WHY: Gives dispatchers exact timing and one-click GPS navigation.
// INPUTS/STATE: `order` and optional `onOpenMaps` callback.
// HOW: Conditionally displays address & Maps button only when fulfillmentType
//      is `delivery` and a map URL exists.
// ----------------------------------------------------------------------------
class _FulfillmentCard extends StatelessWidget {
  const _FulfillmentCard({required this.order, this.onOpenMaps});

  final OrderRecord order;
  final VoidCallback? onOpenMaps;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return _DetailCard(
      title: 'Fulfilment & Schedule',
      // Truck icon for delivery, storefront icon for store pickup.
      icon: order.fulfillmentType == OrderFulfillmentType.delivery
          ? Icons.local_shipping_outlined
          : Icons.storefront_outlined,
      trailing: OrderFulfillmentChip(type: order.fulfillmentType),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _InfoRow(label: 'Date', value: order.scheduledDate),
          const SizedBox(height: 10),
          _InfoRow(label: 'Time Slot', value: order.scheduledSlot),
          // Delivery-only section: address text + Google Maps pin launcher.
          if (order.fulfillmentType == OrderFulfillmentType.delivery) ...[
            const SizedBox(height: 12),
            Text(
              'Shared Delivery Location',
              style: textTheme.labelSmall?.copyWith(
                color: BakeBridgeColors.textMuted,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            if (order.deliveryPlaceLabel != null &&
                order.deliveryPlaceLabel!.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  order.deliveryPlaceLabel!,
                  style: textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
            // Opens the shared map link using `url_launcher`.
            if (onOpenMaps != null)
              OutlinedButton.icon(
                key: const Key('open_delivery_maps_button'),
                onPressed: onOpenMaps,
                icon: const Icon(Icons.location_on_outlined, size: 17),
                label: const Text('Open in Google Maps'),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 40),
                ),
              ),
          ],
        ],
      ),
    );
  }
}

// ----------------------------------------------------------------------------
// WIDGET: _InfoRow (private)
// WHAT: Simple two-column label/value line (muted label on left, bold value on right).
// WHY: Reused across Cake Details, Customer Info, and Fulfilment cards.
// INPUTS/STATE: `label` and `value` strings.
// HOW: Wraps value in `Flexible` with right alignment so long addresses or
//      phone numbers wrap cleanly instead of causing overflow errors.
// ----------------------------------------------------------------------------
class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          label,
          style: textTheme.bodySmall?.copyWith(
            color: BakeBridgeColors.textMuted,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(width: 12),
        Flexible(
          child: Text(
            value,
            textAlign: TextAlign.end,
            style: textTheme.bodySmall?.copyWith(
              color: BakeBridgeColors.text,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
      ],
    );
  }
}
