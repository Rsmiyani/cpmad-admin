import 'package:flutter/material.dart';

import 'package:bakebridge_admin/core/theme/app_theme.dart';
import 'package:bakebridge_admin/features/orders/data/models/order_record.dart';

class ModifyOrderResult {
  const ModifyOrderResult({
    required this.cakeMessage,
    required this.notes,
    required this.finalTotal,
  });

  final String cakeMessage;
  final String notes;
  final double finalTotal;
}

class RescheduleOrderResult {
  const RescheduleOrderResult({
    required this.scheduledDate,
    required this.scheduledSlot,
  });

  final String scheduledDate;
  final String scheduledSlot;
}

Future<ModifyOrderResult?> showModifyOrderDialog(
  BuildContext context,
  OrderRecord order,
) {
  final msgCtrl = TextEditingController(text: order.cakeMessage);
  final notesCtrl = TextEditingController(text: order.notes);
  final totalCtrl = TextEditingController(text: order.finalTotal.round().toString());
  final formKey = GlobalKey<FormState>();

  return showDialog<ModifyOrderResult>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: BakeBridgeColors.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(BakeBridgeTheme.radius),
      ),
      title: const Text(
        'Modify Order',
        style: TextStyle(fontWeight: FontWeight.w800, color: BakeBridgeColors.text),
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Form(
          key: formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Updates ${order.orderNumber} and previews WhatsApp template order_modified.',
                  style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                        color: BakeBridgeColors.textMuted,
                      ),
                ),
                const SizedBox(height: 16),
                TextFormField(
                  controller: msgCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Message on Cake',
                    hintText: 'e.g., Happy Birthday Riya!',
                  ),
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: notesCtrl,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText: 'Special Notes',
                    hintText: 'Frosting preference, toppers, etc.',
                  ),
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: totalCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                    labelText: 'Updated Total (₹)',
                  ),
                  validator: (value) {
                    final parsed = double.tryParse((value ?? '').trim());
                    if (parsed == null || parsed <= 0) {
                      return 'Enter a valid amount greater than 0.';
                    }
                    return null;
                  },
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: () {
            if (!formKey.currentState!.validate()) return;
            Navigator.of(ctx).pop(
              ModifyOrderResult(
                cakeMessage: msgCtrl.text,
                notes: notesCtrl.text,
                finalTotal: double.parse(totalCtrl.text.trim()),
              ),
            );
          },
          style: ElevatedButton.styleFrom(
            minimumSize: const Size(0, 44),
            padding: const EdgeInsets.symmetric(horizontal: 20),
          ),
          child: const Text('Save & Notify'),
        ),
      ],
    ),
  );
}

Future<RescheduleOrderResult?> showRescheduleOrderDialog(
  BuildContext context,
  OrderRecord order,
) {
  final dateCtrl = TextEditingController(text: order.scheduledDate);
  final slotCtrl = TextEditingController(text: order.scheduledSlot);
  final formKey = GlobalKey<FormState>();

  return showDialog<RescheduleOrderResult>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: BakeBridgeColors.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(BakeBridgeTheme.radius),
      ),
      title: const Text(
        'Reschedule Order',
        style: TextStyle(fontWeight: FontWeight.w800, color: BakeBridgeColors.text),
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Form(
          key: formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Updates ${order.orderNumber} slot and previews WhatsApp template order_rescheduled.',
                style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                      color: BakeBridgeColors.textMuted,
                    ),
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: dateCtrl,
                decoration: const InputDecoration(
                  labelText: 'New Date',
                  hintText: 'e.g., Tomorrow / 25 Dec',
                ),
                validator: (v) =>
                    (v == null || v.trim().isEmpty) ? 'Date is required.' : null,
              ),
              const SizedBox(height: 14),
              TextFormField(
                controller: slotCtrl,
                decoration: const InputDecoration(
                  labelText: 'New Time Slot',
                  hintText: 'e.g., 5:00 PM – 6:00 PM',
                ),
                validator: (v) =>
                    (v == null || v.trim().isEmpty) ? 'Time slot is required.' : null,
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: () {
            if (!formKey.currentState!.validate()) return;
            Navigator.of(ctx).pop(
              RescheduleOrderResult(
                scheduledDate: dateCtrl.text,
                scheduledSlot: slotCtrl.text,
              ),
            );
          },
          style: ElevatedButton.styleFrom(
            minimumSize: const Size(0, 44),
            padding: const EdgeInsets.symmetric(horizontal: 20),
          ),
          child: const Text('Reschedule'),
        ),
      ],
    ),
  );
}

Future<String?> showReasonConfirmDialog(
  BuildContext context, {
  required String title,
  required String description,
  required String fieldLabel,
  required String fieldHint,
  required String confirmLabel,
  bool isDestructive = false,
}) {
  final reasonCtrl = TextEditingController();

  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: BakeBridgeColors.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(BakeBridgeTheme.radius),
      ),
      title: Text(
        title,
        style: const TextStyle(fontWeight: FontWeight.w800, color: BakeBridgeColors.text),
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              description,
              style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                    color: BakeBridgeColors.textMuted,
                  ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: reasonCtrl,
              maxLines: 2,
              decoration: InputDecoration(
                labelText: fieldLabel,
                hintText: fieldHint,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('Back'),
        ),
        ElevatedButton(
          onPressed: () => Navigator.of(ctx).pop(reasonCtrl.text),
          style: ElevatedButton.styleFrom(
            minimumSize: const Size(0, 44),
            padding: const EdgeInsets.symmetric(horizontal: 20),
            backgroundColor:
                isDestructive ? BakeBridgeColors.error : BakeBridgeColors.primary,
          ),
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
}
