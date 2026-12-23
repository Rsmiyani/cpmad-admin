// ============================================================================
// FILE OVERVIEW:
// This file contains the 3 popup dialog boxes used on the Order Detail page
// when the bakery owner needs to type extra information before updating an
// order:
//   1. Modify Order dialog (edit cake message, notes, and total price).
//   2. Reschedule Order dialog (change date and time slot).
//   3. Reason Confirmation dialog (reused for both Cancel and Refund actions).
// Each dialog returns the typed result back to the caller, or `null` if the
// user closed/cancelled the popup.
// ============================================================================

// Core Flutter UI widgets (AlertDialog, Form, TextFormField, showDialog, etc.).
import 'package:flutter/material.dart';

// BakeBridge brand colors and shared corner radius.
import 'package:bakebridge_admin/core/theme/app_theme.dart';
// OrderRecord model so dialogs can pre-fill existing order details.
import 'package:bakebridge_admin/features/orders/data/models/order_record.dart';

// ----------------------------------------------------------------------------
// CLASS: ModifyOrderResult
// WHAT: Small package holding the 3 edited values returned by the Modify dialog.
// WHY: A dialog's `Navigator.pop()` can only return one object, so bundling
//      cakeMessage, notes, and finalTotal together keeps it clean and type-safe.
// INPUTS/STATE: cakeMessage, notes, and finalTotal (all immutable).
// HOW: Returned only when the owner passes form validation and clicks
//      "Save & Notify".
// ----------------------------------------------------------------------------
class ModifyOrderResult {
  const ModifyOrderResult({
    required this.cakeMessage,
    required this.notes,
    required this.finalTotal,
  });

  // New message to write on the cake.
  final String cakeMessage;
  // Updated special instructions/notes.
  final String notes;
  // Updated total price in rupees.
  final double finalTotal;
}

// ----------------------------------------------------------------------------
// CLASS: RescheduleOrderResult
// WHAT: Small package holding the new date and time slot from the Reschedule
//       dialog.
// WHY: Lets `showRescheduleOrderDialog` return both strings neatly together.
// INPUTS/STATE: scheduledDate and scheduledSlot (both immutable strings).
// HOW: Returned when validation succeeds and the owner clicks "Reschedule".
// ----------------------------------------------------------------------------
class RescheduleOrderResult {
  const RescheduleOrderResult({
    required this.scheduledDate,
    required this.scheduledSlot,
  });

  // New pickup/delivery date text (e.g., "Tomorrow" or "25 Dec").
  final String scheduledDate;
  // New time window text (e.g., "5:00 PM – 6:00 PM").
  final String scheduledSlot;
}

// ----------------------------------------------------------------------------
// FUNCTION: showModifyOrderDialog
// WHAT: Opens a popup form to edit an order's cake message, notes, and total.
// WHY: Prevents accidental bad edits (like ₹0 or letters in the price box)
//      using Form validation before calling the backend & notifying WhatsApp.
// INPUTS/STATE:
//   - context: Needed by Flutter to know where to display the popup overlay.
//   - order: Existing order used to pre-fill the text boxes.
// HOW:
//   1. Create TextEditingControllers pre-filled with the current order data.
//   2. Create a GlobalKey<FormState> to trigger validation on Save.
//   3. Open `showDialog<ModifyOrderResult>` which returns a Future that waits
//      until the user clicks Cancel (returns null) or Save (returns result).
// ----------------------------------------------------------------------------
Future<ModifyOrderResult?> showModifyOrderDialog(
  BuildContext context,
  OrderRecord order,
) {
  // Pre-fill each text box with the order's current saved values.
  final msgCtrl = TextEditingController(text: order.cakeMessage);
  final notesCtrl = TextEditingController(text: order.notes);
  final totalCtrl = TextEditingController(text: order.finalTotal.round().toString());
  // Handle attached to the Form widget so we can call `.validate()` later.
  final formKey = GlobalKey<FormState>();

  // Shows the modal dialog and resolves to ModifyOrderResult or null when closed.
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
      // Limits dialog width on wide desktop screens so inputs don't stretch too far.
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Form(
          key: formKey,
          // Allows scrolling inside the dialog on small phones or when keyboard opens.
          child: SingleChildScrollView(
            child: Column(
              // Shrink-wrap vertically instead of stretching full screen height.
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Short reminder telling the owner which order and template are affected.
                Text(
                  'Updates ${order.orderNumber} and previews WhatsApp template order_modified.',
                  style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                        color: BakeBridgeColors.textMuted,
                      ),
                ),
                const SizedBox(height: 16),
                // Input box for the writing piped onto the cake.
                TextFormField(
                  controller: msgCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Message on Cake',
                    hintText: 'e.g., Happy Birthday Riya!',
                  ),
                ),
                const SizedBox(height: 14),
                // Multi-line input box for extra baking or frosting notes.
                TextFormField(
                  controller: notesCtrl,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText: 'Special Notes',
                    hintText: 'Frosting preference, toppers, etc.',
                  ),
                ),
                const SizedBox(height: 14),
                // Numeric input box for the updated final order total.
                TextFormField(
                  controller: totalCtrl,
                  // Opens a number keyboard with decimal point on mobile devices.
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                    labelText: 'Updated Total (₹)',
                  ),
                  // Validation rule: runs when owner taps "Save & Notify".
                  validator: (value) {
                    // Try converting the typed text to a number (null if not a number).
                    final parsed = double.tryParse((value ?? '').trim());
                    // Reject empty text, letters, zero, or negative numbers.
                    if (parsed == null || parsed <= 0) {
                      return 'Enter a valid amount greater than 0.';
                    }
                    // Returning null tells Flutter "this field is valid!".
                    return null;
                  },
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        // Closes the dialog without returning data (returns null = cancelled).
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('Cancel'),
        ),
        // Validates the form and closes the dialog while returning the new values.
        ElevatedButton(
          onPressed: () {
            // Stop right here if any field failed its validator check.
            if (!formKey.currentState!.validate()) return;
            // Pop the dialog and hand the ModifyOrderResult back to OrderDetailPage.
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

// ----------------------------------------------------------------------------
// FUNCTION: showRescheduleOrderDialog
// WHAT: Opens a popup form allowing the owner to change an order's date and
//       time slot.
// WHY: Ensures neither date nor time slot is left blank before updating the
//      backend and triggering the `order_rescheduled` WhatsApp notification.
// INPUTS/STATE: `context` for overlay placement, `order` for initial values.
// HOW: Pre-fills two validated TextFormFields and returns a
//      `RescheduleOrderResult` when submitted (or null if cancelled).
// ----------------------------------------------------------------------------
Future<RescheduleOrderResult?> showRescheduleOrderDialog(
  BuildContext context,
  OrderRecord order,
) {
  // Pre-fill date and time slot with the order's current schedule.
  final dateCtrl = TextEditingController(text: order.scheduledDate);
  final slotCtrl = TextEditingController(text: order.scheduledSlot);
  // Used to run validators on both fields together.
  final formKey = GlobalKey<FormState>();

  // Shows the modal dialog and resolves to RescheduleOrderResult or null.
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
              // Explains which order and WhatsApp template will be triggered.
              Text(
                'Updates ${order.orderNumber} slot and previews WhatsApp template order_rescheduled.',
                style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                      color: BakeBridgeColors.textMuted,
                    ),
              ),
              const SizedBox(height: 16),
              // Required date text field.
              TextFormField(
                controller: dateCtrl,
                decoration: const InputDecoration(
                  labelText: 'New Date',
                  hintText: 'e.g., Tomorrow / 25 Dec',
                ),
                // Prevent submitting a blank date.
                validator: (v) =>
                    (v == null || v.trim().isEmpty) ? 'Date is required.' : null,
              ),
              const SizedBox(height: 14),
              // Required time-slot text field.
              TextFormField(
                controller: slotCtrl,
                decoration: const InputDecoration(
                  labelText: 'New Time Slot',
                  hintText: 'e.g., 5:00 PM – 6:00 PM',
                ),
                // Prevent submitting a blank time slot.
                validator: (v) =>
                    (v == null || v.trim().isEmpty) ? 'Time slot is required.' : null,
              ),
            ],
          ),
        ),
      ),
      actions: [
        // Dismisses the popup without making any change.
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('Cancel'),
        ),
        // Checks validators, then sends the new date & slot back to the caller.
        ElevatedButton(
          onPressed: () {
            // Do not close if date or slot is empty.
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

// ----------------------------------------------------------------------------
// FUNCTION: showReasonConfirmDialog
// WHAT: Reusable confirmation popup with an optional reason/note text box.
// WHY: Cancel and Refund both follow the exact same pattern (ask "Are you
//      sure?" + optional note), so one flexible function handles both instead
//      of duplicating dialog code.
// INPUTS/STATE: title, description, fieldLabel, fieldHint, confirmLabel, and
//               isDestructive (turns the confirm button red when true).
// HOW: Returns the typed note String (can be empty "") when confirmed, or
//      `null` when the user clicks "Back" to abort.
// ----------------------------------------------------------------------------
Future<String?> showReasonConfirmDialog(
  BuildContext context, {
  required String title,
  required String description,
  required String fieldLabel,
  required String fieldHint,
  required String confirmLabel,
  bool isDestructive = false,
}) {
  // Captures whatever optional reason or reference number the admin types.
  final reasonCtrl = TextEditingController();

  // Displays the dialog and resolves to the typed text, or null if dismissed.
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
            // Explains the consequence (e.g., cancels order and notifies customer).
            Text(
              description,
              style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                    color: BakeBridgeColors.textMuted,
                  ),
            ),
            const SizedBox(height: 16),
            // Optional text input (no validator since the note can be blank).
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
        // Aborts the action by popping with null.
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('Back'),
        ),
        // Confirms the action and passes back the typed text (even if empty).
        ElevatedButton(
          onPressed: () => Navigator.of(ctx).pop(reasonCtrl.text),
          style: ElevatedButton.styleFrom(
            minimumSize: const Size(0, 44),
            padding: const EdgeInsets.symmetric(horizontal: 20),
            // Paint the button red for risky actions like Cancel or Refund.
            backgroundColor:
                isDestructive ? BakeBridgeColors.error : BakeBridgeColors.primary,
          ),
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
}
