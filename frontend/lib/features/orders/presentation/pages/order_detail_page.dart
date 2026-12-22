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

class OrderDetailPage extends ConsumerWidget {
  const OrderDetailPage({super.key, required this.orderNumber});

  final String orderNumber;

  Future<void> _openMapsUrl(BuildContext context, String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!launched && context.mounted) {
      showAdminNotice(context, 'Could not open map link: $url');
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final orderAsync = ref.watch(orderByNumberProvider(orderNumber));
    final notifier = ref.read(ordersControllerProvider.notifier);
    final textTheme = Theme.of(context).textTheme;

    Future<void> runOrderAction(
      Future<OrderRecord> Function() action, {
      required String label,
      required String templateName,
    }) async {
      try {
        await action();
        if (!context.mounted) return;
        showAdminNotice(
          context,
          '$label completed · WhatsApp template: $templateName',
        );
      } catch (err) {
        if (!context.mounted) return;
        showAdminError(context, err.toString());
      }
    }

    return AdminPortalShell(
      activeSection: AdminNavSection.orders,
      pageTitle: 'Order $orderNumber',
      pageSubtitle: 'Full order details & single-click WhatsApp template actions',
      mobileTitle: orderNumber,
      headerBadgeText: 'Live Data',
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
          final isPaid = order.paymentStatus == OrderPaymentStatus.paid;
          final isRefunded = order.paymentStatus == OrderPaymentStatus.refunded;

          return SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1240),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Breadcrumb + summary header
                    Wrap(
                      spacing: 12,
                      runSpacing: 10,
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            OutlinedButton.icon(
                              key: const Key('back_to_orders_button'),
                              onPressed: () => context.go('/orders'),
                              icon: const Icon(Icons.arrow_back_rounded, size: 17),
                              label: const Text('Orders'),
                              style: OutlinedButton.styleFrom(
                                minimumSize: const Size(0, 40),
                                padding: const EdgeInsets.symmetric(horizontal: 14),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Text(
                              order.orderNumber,
                              style: textTheme.headlineSmall?.copyWith(
                                fontWeight: FontWeight.w800,
                                color: BakeBridgeColors.text,
                              ),
                            ),
                          ],
                        ),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            OrderStatusChip(status: order.orderStatus),
                            OrderPaymentChip(status: order.paymentStatus),
                            OrderFulfillmentChip(type: order.fulfillmentType),
                          ],
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Source: ${order.orderSource} · Received ${order.createdAtLabel} · Updated ${order.updatedAtLabel}',
                      style: textTheme.bodySmall?.copyWith(
                        color: BakeBridgeColors.textMuted,
                      ),
                    ),
                    const SizedBox(height: 20),

                    // Single-click WhatsApp template actions card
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
                          Text(
                            'Quick Actions & WhatsApp Templates',
                            style: textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Each button updates the order on the server and records its mapped Meta-approved WhatsApp template.',
                            style: textTheme.bodySmall?.copyWith(
                              color: BakeBridgeColors.textMuted,
                            ),
                          ),
                          const SizedBox(height: 16),
                          Wrap(
                            spacing: 10,
                            runSpacing: 10,
                            children: [
                              _TemplateActionButton(
                                key: const Key('action_confirm_order'),
                                label: 'Confirm',
                                templateName: 'order_confirmation',
                                icon: Icons.check_circle_outline_rounded,
                                isPrimary: order.orderStatus == OrdersStatus.pending,
                                onPressed: isCancelled ||
                                        order.orderStatus != OrdersStatus.pending
                                    ? null
                                    : () => runOrderAction(
                                          () => notifier.confirmOrder(order.orderNumber),
                                          label: 'Confirmed',
                                          templateName: 'order_confirmation',
                                        ),
                              ),
                              _TemplateActionButton(
                                key: const Key('action_payment_pending'),
                                label: 'Payment Reminder',
                                templateName: 'payment_pending',
                                icon: Icons.notifications_active_outlined,
                                onPressed: isCancelled || isPaid || isRefunded
                                    ? null
                                    : () => runOrderAction(
                                          () => notifier.sendPaymentReminder(
                                            order.orderNumber,
                                          ),
                                          label: 'Payment reminder',
                                          templateName: 'payment_pending',
                                        ),
                              ),
                              _TemplateActionButton(
                                key: const Key('action_mark_paid'),
                                label: 'Mark Payment Received',
                                templateName: 'payment_received',
                                icon: Icons.payments_outlined,
                                isSuccess: !isPaid && !isCancelled && !isRefunded,
                                onPressed: isCancelled || isPaid || isRefunded
                                    ? null
                                    : () => runOrderAction(
                                          () => notifier.markPaymentReceived(
                                            order.orderNumber,
                                          ),
                                          label: 'Payment received',
                                          templateName: 'payment_received',
                                        ),
                              ),
                              _TemplateActionButton(
                                key: const Key('action_start_preparing'),
                                label: 'Start Preparing',
                                templateName: 'order_preparing',
                                icon: Icons.bakery_dining_outlined,
                                isPrimary: order.orderStatus == OrdersStatus.confirmed,
                                onPressed: order.orderStatus != OrdersStatus.confirmed
                                    ? null
                                    : () => runOrderAction(
                                          () => notifier.startPreparing(order.orderNumber),
                                          label: 'Preparing started',
                                          templateName: 'order_preparing',
                                        ),
                              ),
                              _TemplateActionButton(
                                key: const Key('action_mark_ready'),
                                label: 'Mark Ready',
                                templateName: 'order_ready',
                                icon: Icons.inventory_2_outlined,
                                isPrimary: order.orderStatus == OrdersStatus.preparing,
                                onPressed: order.orderStatus != OrdersStatus.preparing
                                    ? null
                                    : () => runOrderAction(
                                          () => notifier.markReady(order.orderNumber),
                                          label: 'Marked ready',
                                          templateName: 'order_ready',
                                        ),
                              ),
                              _TemplateActionButton(
                                key: const Key('action_pickup_reminder'),
                                label: 'Send Pickup Reminder',
                                templateName: 'pickup_reminder',
                                icon: Icons.alarm_outlined,
                                onPressed: isCancelled ||
                                        order.fulfillmentType !=
                                            OrderFulfillmentType.pickup ||
                                        order.orderStatus == OrdersStatus.completed
                                    ? null
                                    : () => runOrderAction(
                                          () => notifier.sendPickupReminder(
                                            order.orderNumber,
                                          ),
                                          label: 'Pickup reminder',
                                          templateName: 'pickup_reminder',
                                        ),
                              ),
                              _TemplateActionButton(
                                key: const Key('action_dispatch'),
                                label: 'Dispatch',
                                templateName: 'order_dispatched',
                                icon: Icons.delivery_dining_outlined,
                                isPrimary: order.orderStatus == OrdersStatus.ready &&
                                    order.fulfillmentType ==
                                        OrderFulfillmentType.delivery,
                                onPressed: order.orderStatus != OrdersStatus.ready
                                    ? null
                                    : () => runOrderAction(
                                          () => notifier.dispatchOrder(order.orderNumber),
                                          label: 'Dispatched',
                                          templateName: 'order_dispatched',
                                        ),
                              ),
                              _TemplateActionButton(
                                key: const Key('action_mark_delivered'),
                                label: 'Mark Delivered',
                                templateName: 'order_delivered',
                                icon: Icons.task_alt_rounded,
                                isSuccess: order.orderStatus == OrdersStatus.dispatched ||
                                    (order.orderStatus == OrdersStatus.ready &&
                                        order.fulfillmentType ==
                                            OrderFulfillmentType.pickup),
                                onPressed: order.orderStatus != OrdersStatus.ready &&
                                        order.orderStatus != OrdersStatus.dispatched
                                    ? null
                                    : () => runOrderAction(
                                          () => notifier.markDelivered(order.orderNumber),
                                          label: 'Marked delivered',
                                          templateName: 'order_delivered',
                                        ),
                              ),
                              _TemplateActionButton(
                                key: const Key('action_modify'),
                                label: 'Modify',
                                templateName: 'order_modified',
                                icon: Icons.edit_outlined,
                                onPressed: isCancelled
                                    ? null
                                    : () async {
                                        final res = await showModifyOrderDialog(
                                          context,
                                          order,
                                        );
                                        if (res == null || !context.mounted) return;
                                        await runOrderAction(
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
                                onPressed: isCancelled
                                    ? null
                                    : () async {
                                        final res = await showRescheduleOrderDialog(
                                          context,
                                          order,
                                        );
                                        if (res == null || !context.mounted) return;
                                        await runOrderAction(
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
                                onPressed: isCancelled ||
                                        order.orderStatus == OrdersStatus.completed
                                    ? null
                                    : () async {
                                        final reason = await showReasonConfirmDialog(
                                          context,
                                          title: 'Cancel ${order.orderNumber}?',
                                          description:
                                              'Marks the order as Cancelled and logs WhatsApp template order_cancelled.',
                                          fieldLabel: 'Cancellation Reason (optional)',
                                          fieldHint: 'e.g., Customer requested cancellation',
                                          confirmLabel: 'Cancel Order',
                                          isDestructive: true,
                                        );
                                        if (reason == null || !context.mounted) return;
                                        await runOrderAction(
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
                                onPressed: isRefunded
                                    ? null
                                    : () async {
                                        final note = await showReasonConfirmDialog(
                                          context,
                                          title: 'Mark Refund Processed?',
                                          description:
                                              'Sets payment status to Refunded and logs WhatsApp template refund_processed.',
                                          fieldLabel: 'Refund Note (optional)',
                                          fieldHint: 'e.g., UPI Ref #481290',
                                          confirmLabel: 'Confirm Refund',
                                          isDestructive: true,
                                        );
                                        if (note == null || !context.mounted) return;
                                        await runOrderAction(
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

                    // Responsive 2-column detail layout
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final wide = constraints.maxWidth >= 900;

                        final leftColumn = Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _CakeDetailsCard(order: order),
                            if (order.customCake != null) ...[
                              const SizedBox(height: 20),
                              _CustomCakeReferenceCard(custom: order.customCake!),
                            ],
                            const SizedBox(height: 20),
                            _NotesCard(order: order),
                          ],
                        );

                        final rightColumn = Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _CustomerInfoCard(order: order),
                            const SizedBox(height: 20),
                            _FulfillmentCard(
                              order: order,
                              onOpenMaps: order.deliveryMapsUrl == null
                                  ? null
                                  : () => _openMapsUrl(context, order.deliveryMapsUrl!),
                            ),
                            const SizedBox(height: 20),
                            _PaymentCard(order: order),
                            const SizedBox(height: 20),
                            _TemplateHistoryCard(events: order.templateHistory),
                          ],
                        );

                        if (wide) {
                          return Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(flex: 60, child: leftColumn),
                              const SizedBox(width: 20),
                              Expanded(flex: 40, child: rightColumn),
                            ],
                          );
                        }

                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            leftColumn,
                            const SizedBox(height: 20),
                            rightColumn,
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
  });

  final String label;
  final String templateName;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool isPrimary;
  final bool isSuccess;
  final bool isDestructive;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;

    if (isPrimary && enabled) {
      return Tooltip(
        message: 'WhatsApp template: $templateName',
        child: ElevatedButton.icon(
          onPressed: onPressed,
          icon: Icon(icon, size: 17),
          label: Text(label),
          style: ElevatedButton.styleFrom(
            minimumSize: const Size(0, 42),
            padding: const EdgeInsets.symmetric(horizontal: 16),
          ),
        ),
      );
    }

    final fg = !enabled
        ? BakeBridgeColors.textSubtle
        : isDestructive
            ? BakeBridgeColors.error
            : isSuccess
                ? BakeBridgeColors.success
                : BakeBridgeColors.text;
    final sideColor = !enabled
        ? BakeBridgeColors.divider
        : isDestructive
            ? BakeBridgeColors.error.withValues(alpha: 0.45)
            : isSuccess
                ? BakeBridgeColors.success.withValues(alpha: 0.5)
                : BakeBridgeColors.border;

    return Tooltip(
      message: 'WhatsApp template: $templateName',
      child: OutlinedButton.icon(
        onPressed: onPressed,
        icon: Icon(icon, size: 17, color: fg),
        label: Text(label),
        style: OutlinedButton.styleFrom(
          foregroundColor: fg,
          side: BorderSide(color: sideColor),
          minimumSize: const Size(0, 42),
          padding: const EdgeInsets.symmetric(horizontal: 14),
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
  });

  final String title;
  final IconData icon;
  final Widget child;
  final Widget? trailing;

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
          child,
        ],
      ),
    );
  }
}

class _CakeDetailsCard extends StatelessWidget {
  const _CakeDetailsCard({required this.order});

  final OrderRecord order;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return _DetailCard(
      title: 'Cake Details (${order.totalQuantity} item${order.totalQuantity == 1 ? '' : 's'})',
      icon: Icons.cake_outlined,
      trailing: order.isEggless
          ? Container(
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
            )
          : null,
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
          const Divider(height: 20),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Final Total',
                style: textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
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
  const _NotesCard({required this.order});

  final OrderRecord order;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return _DetailCard(
      title: 'Message & Notes',
      icon: Icons.sticky_note_2_outlined,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _InfoRow(
            label: 'Message on Cake',
            value: order.cakeMessage.isEmpty ? 'None provided' : order.cakeMessage,
          ),
          const SizedBox(height: 10),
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

class _PaymentCard extends StatelessWidget {
  const _PaymentCard({required this.order});

  final OrderRecord order;

  @override
  Widget build(BuildContext context) {
    return _DetailCard(
      title: 'Payment Status',
      icon: Icons.account_balance_wallet_outlined,
      trailing: OrderPaymentChip(status: order.paymentStatus),
      child: Column(
        children: [
          _InfoRow(label: 'Order Total', value: formatInr(order.finalTotal)),
          const SizedBox(height: 8),
          _InfoRow(label: 'Amount Paid', value: formatInr(order.amountPaid)),
          const SizedBox(height: 8),
          _InfoRow(
            label: 'Balance Due',
            value: order.paymentStatus == OrderPaymentStatus.refunded
                ? formatInr(0)
                : formatInr(order.amountDue),
          ),
        ],
      ),
    );
  }
}

class _TemplateHistoryCard extends StatelessWidget {
  const _TemplateHistoryCard({required this.events});

  final List<OrderTemplateEvent> events;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return _DetailCard(
      title: 'WhatsApp Template Activity',
      icon: Icons.chat_bubble_outline_rounded,
      child: events.isEmpty
          ? Text(
              'No template events recorded yet.',
              style: textTheme.bodySmall?.copyWith(
                color: BakeBridgeColors.textMuted,
              ),
            )
          : Column(
              children: List.generate(events.length, (idx) {
                final ev = events[idx];
                final isPreview = ev.status == 'queued_preview';
                return Padding(
                  padding: EdgeInsets.only(bottom: idx == events.length - 1 ? 0 : 12),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        margin: const EdgeInsets.only(top: 5),
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: isPreview
                              ? BakeBridgeColors.primary
                              : BakeBridgeColors.success,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(
                                  ev.templateName,
                                  style: textTheme.labelMedium?.copyWith(
                                    fontWeight: FontWeight.w800,
                                    color: BakeBridgeColors.text,
                                  ),
                                ),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 7,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: isPreview
                                        ? BakeBridgeColors.primarySoft
                                        : BakeBridgeColors.background,
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    isPreview ? 'preview' : ev.status,
                                    style: textTheme.labelSmall?.copyWith(
                                      color: isPreview
                                          ? BakeBridgeColors.primaryHover
                                          : BakeBridgeColors.textMuted,
                                      fontSize: 10,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            Text(
                              '${ev.actionLabel} · ${ev.sentAtLabel}',
                              style: textTheme.labelSmall?.copyWith(
                                color: BakeBridgeColors.textMuted,
                              ),
                            ),
                            if (ev.note != null && ev.note!.isNotEmpty)
                              Text(
                                ev.note!,
                                style: textTheme.labelSmall?.copyWith(
                                  color: BakeBridgeColors.textSubtle,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              }),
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
