import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:bakebridge_admin/core/theme/app_theme.dart';
import 'package:bakebridge_admin/features/admin_shell/presentation/widgets/admin_portal_shell.dart';
import 'package:bakebridge_admin/features/admin_shell/presentation/widgets/image_preview_dialog.dart';
import 'package:bakebridge_admin/features/dashboard/data/dashboard_overview_repository.dart';
import 'package:bakebridge_admin/features/orders/data/models/order_record.dart';
import 'package:bakebridge_admin/features/orders/presentation/providers/orders_provider.dart';
import 'package:bakebridge_admin/features/orders/presentation/widgets/order_action_dialogs.dart';
import 'package:bakebridge_admin/features/orders/presentation/widgets/order_status_badges.dart';

class OrderDetailPage extends ConsumerStatefulWidget {
  const OrderDetailPage({super.key, required this.orderNumber});

  final String orderNumber;

  @override
  ConsumerState<OrderDetailPage> createState() => _OrderDetailPageState();
}

class _OrderDetailPageState extends ConsumerState<OrderDetailPage> {
  String? _sendingTemplate;

  @override
  void initState() {
    super.initState();
    _markCurrentOrderChecked();
  }

  @override
  void didUpdateWidget(covariant OrderDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.orderNumber != widget.orderNumber) {
      _markCurrentOrderChecked();
    }
  }

  void _markCurrentOrderChecked() {
    Future.microtask(() {
      if (mounted) {
        ref
            .read(checkedOrdersProvider.notifier)
            .markChecked(widget.orderNumber);
      }
    });
  }

  Future<void> _openMapsUrl(BuildContext context, String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!launched && context.mounted) {
      showAdminNotice(context, 'Could not open map link: $url');
    }
  }

  Future<void> _runOrderAction(
    Future<OrderRecord> Function() action, {
    required String label,
    required String templateName,
  }) async {
    if (_sendingTemplate != null) return;
    setState(() => _sendingTemplate = templateName);
    try {
      await action();
      if (!mounted) return;
      showAdminNotice(
        context,
        '$label · Customer notified on WhatsApp',
      );
    } catch (err) {
      if (!mounted) return;
      showAdminError(context, err.toString());
    } finally {
      if (mounted) {
        setState(() => _sendingTemplate = null);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final orderNumber = widget.orderNumber;
    final orderAsync = ref.watch(orderByNumberProvider(orderNumber));
    final notifier = ref.read(ordersControllerProvider.notifier);
    final textTheme = Theme.of(context).textTheme;
    final isSending = _sendingTemplate != null;

    return AdminPortalShell(
      activeSection: AdminNavSection.orders,
      pageTitle: 'Order $orderNumber',
      pageSubtitle: 'Full order details & quick customer updates',
      mobileTitle: orderNumber,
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
        IconButton(
          key: const Key('order_detail_refresh_button'),
          tooltip: 'Refresh order',
          onPressed: orderAsync.isLoading ? null : () => notifier.loadOrders(),
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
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

          final isCancelled = order.orderStatus == OrdersStatus.cancelled;
          final isCompleted = order.orderStatus == OrdersStatus.completed;
          final isPaid = order.paymentStatus == OrderPaymentStatus.paid;
          final isRefunded = order.paymentStatus == OrderPaymentStatus.refunded;
          final isPickup = order.fulfillmentType == OrderFulfillmentType.pickup;
          final statusRank = switch (order.orderStatus) {
            OrdersStatus.pending => 0,
            OrdersStatus.confirmed => 1,
            OrdersStatus.preparing => 2,
            OrdersStatus.ready => 3,
            OrdersStatus.dispatched => 4,
            OrdersStatus.completed => 5,
            OrdersStatus.cancelled => -1,
          };
          final totalSteps = isPickup ? 5 : 6;
          final confirmDone = !isCancelled && statusRank >= 1;
          final paymentActive = !isCancelled &&
              order.orderStatus == OrdersStatus.confirmed &&
              !isPaid &&
              !isRefunded;
          final paymentDone = !isCancelled && (isPaid || statusRank >= 2);
          final preparingDone = !isCancelled && statusRank >= 2;
          final readyDone = !isCancelled && statusRank >= 3;
          final dispatchedDone = !isCancelled && statusRank >= 4;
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
                          Wrap(
                            spacing: 6,
                            runSpacing: 10,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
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
                          // Row 2: Secondary order actions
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
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final wide = constraints.maxWidth >= 900;
                        final fulfillmentCard = _FulfillmentCard(
                          order: order,
                          onOpenMaps: order.deliveryMapsUrl == null
                              ? null
                              : () => _openMapsUrl(context, order.deliveryMapsUrl!),
                        );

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
                ...List.generate(
                  custom.imageAssets.length,
                  (i) => ClickableCakeThumbnail(
                    key: Key('order_custom_asset_$i'),
                    imageAsset: custom.imageAssets[i],
                    onTap: () => showImagePreviewDialog(
                      context,
                      imageUrls: custom.imageUrls,
                      imageAssets: custom.imageAssets,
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

class _FulfillmentCard extends StatelessWidget {
  const _FulfillmentCard({required this.order, this.onOpenMaps});

  final OrderRecord order;
  final VoidCallback? onOpenMaps;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return _DetailCard(
      title: 'Fulfilment & Schedule',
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
