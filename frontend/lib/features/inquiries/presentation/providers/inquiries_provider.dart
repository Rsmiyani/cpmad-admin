// =============================================================================
// FILE OVERVIEW: inquiries_provider.dart
// =============================================================================
// Plain-English Summary:
//   This file is the "brain" (state manager) for the Inquiries feature using
//   Riverpod. It holds the live list of inquiries, tracks loading/error states,
//   remembers the active filter settings, talks to the Repository when the admin
//   takes an action (sending a quote, declining, resolving a ticket), and
//   calculates filtered lists and open-count badges automatically.
//
// How it fits into BakeBridge:
//   Data flow works like a loop:
//     Backend API <-> Repository <-> InquiriesController (this file) <-> UI Page
//   Whenever `state` updates here, Riverpod automatically rebuilds every widget
//   watching it (the table, KPI tiles, and navigation sidebar badge).
// =============================================================================

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:bakebridge_admin/core/network/api_helpers.dart';
import 'package:bakebridge_admin/features/auth/presentation/providers/auth_provider.dart';
import 'package:bakebridge_admin/features/inquiries/data/inquiries_repository.dart';
import 'package:bakebridge_admin/features/inquiries/data/models/inquiry_record.dart';

// -----------------------------------------------------------------------------
// PROVIDER: inquiriesRepositoryProvider
// WHAT: Gives the app a single shared instance of `InquiriesRepository`.
// WHY:  Dependency injection! Real app uses `ApiInquiriesRepository`, while
//       widget tests can easily override this provider with
//       `SampleInquiriesRepository`.
// INPUTS/STATE: Watches `apiClientProvider` (HTTP client with auth token).
// HOW:  Creates `ApiInquiriesRepository` once and passes it the API client.
// -----------------------------------------------------------------------------
final inquiriesRepositoryProvider = Provider<InquiriesRepository>(
  (ref) => ApiInquiriesRepository(ref.watch(apiClientProvider)),
);

// -----------------------------------------------------------------------------
// PROVIDER: inquiriesFilterProvider
// WHAT: Holds the currently active tab, search query, and status dropdown value.
// WHY:  `StateProvider` is Riverpod's simplest box for small editable values.
//       Keeping it here means filters stay remembered even if widgets rebuild.
// INPUTS/STATE: Starts with default `InquiriesFilterState()` (All, empty search).
// HOW:  The UI updates `.notifier.state = nextFilter`, and `filteredInquiriesProvider`
//       automatically re-runs.
// -----------------------------------------------------------------------------
final inquiriesFilterProvider = StateProvider<InquiriesFilterState>(
  (ref) => const InquiriesFilterState(),
);

// -----------------------------------------------------------------------------
// CLASS: InquiriesController
// WHAT: Manages the asynchronous list of inquiries (`AsyncValue<List<InquiryRecord>>`)
//       and handles all admin actions (load, silent refresh, send quote,
//       decline, resolve ticket, save local note).
// WHY:  `AsyncValue` cleanly represents the 3 possible states of data from the
//       internet: loading spinner, error message, or actual loaded data.
// INPUTS/STATE:
//   - `_repository`: Used to call backend API methods.
//   - `state`:       Current AsyncValue holding loading/error/List<InquiryRecord>.
// HOW:  As soon as the controller is created, it starts in `loading` state and
//       immediately calls `loadInquiries()`.
// -----------------------------------------------------------------------------
class InquiriesController
    extends StateNotifier<AsyncValue<List<InquiryRecord>>> {
  InquiriesController(this._repository) : super(const AsyncValue.loading()) {
    // Trigger initial data fetch right when the provider is first created.
    loadInquiries();
  }

  final InquiriesRepository _repository;

  // ---------------------------------------------------------------------------
  // METHOD: loadInquiries
  // WHAT: Fetches all inquiries from the server while showing a loading spinner.
  // WHY:  Used on initial load and when the admin clicks the Refresh/Retry button.
  // INPUTS/STATE: Updates `state` to loading -> data (or error).
  // HOW:
  //   1. Switch `state` to loading so the UI displays a spinner.
  //   2. `await _repository.fetchInquiries()`.
  //   3. Check `if (!mounted) return;` so we don't update a disposed controller.
  //   4. Save the fetched list into `AsyncValue.data(data)` or store any error
  //      plus stack trace (`st`) in `AsyncValue.error(err, st)`.
  // ---------------------------------------------------------------------------
  Future<void> loadInquiries() async {
    state = const AsyncValue.loading();
    try {
      final data = await _repository.fetchInquiries();
      // Safety check: stop if this controller was destroyed while waiting.
      if (!mounted) return;
      state = AsyncValue.data(data);
    } catch (err, st) {
      if (!mounted) return;
      state = AsyncValue.error(err, st);
    }
  }

  // ---------------------------------------------------------------------------
  // METHOD: refreshSilently
  // WHAT: Refreshes the list in the background WITHOUT flashing a loading spinner.
  // WHY:  Gives a smooth experience when navigating back to the Inquiries tab.
  // INPUTS/STATE: Reads `state.hasValue` and silently replaces `state` on success.
  // HOW:
  //   1. If we have never loaded data yet, do a normal `loadInquiries()`.
  //   2. Otherwise fetch fresh data in a `try/catch`.
  //   3. On success (if still mounted), swap in the fresh list.
  //   4. On error, swallow the error so the user keeps seeing the old list.
  // ---------------------------------------------------------------------------
  /// Fetches fresh inquiries in the background so newly accepted custom cake
  /// quotes and support messages stay up to date when switching tabs.
  Future<void> refreshSilently() async {
    if (!state.hasValue) {
      await loadInquiries();
      return;
    }
    try {
      final data = await _repository.fetchInquiries();
      if (!mounted) return;
      state = AsyncValue.data(data);
    } catch (_) {
      // Keep existing inquiries on transient background refresh error.
    }
  }

  // ---------------------------------------------------------------------------
  // METHOD: _findByCode
  // WHAT: Helper that looks up one inquiry in the currently loaded list by code.
  // WHY:  Avoids repeating search loops in `sendQuotation` and `markResolved`.
  // INPUTS/STATE: `requestCode` (e.g. "BB-CUSTOM-2A6137" or "SUP-1024").
  // HOW:  Checks `state.valueOrNull`; loops until matching `requestCode` is
  //       found, or returns `null` if missing / not loaded yet.
  // ---------------------------------------------------------------------------
  InquiryRecord? _findByCode(String requestCode) {
    final list = state.valueOrNull;
    if (list == null) return null;
    for (final item in list) {
      if (item.requestCode == requestCode) return item;
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // METHOD: _applyUpdated
  // WHAT: Replaces a single updated inquiry inside Riverpod's list state (or
  //       adds it at the top if it wasn't present yet).
  // WHY:  Updating only the modified record immediately keeps the UI in sync
  //       without forcing a full extra network reload.
  // INPUTS/STATE: `updated` — the newly returned `InquiryRecord`.
  // HOW:
  //   1. If the list isn't loaded yet, wrap `[updated]` as the new data list.
  //   2. Walk through every item with `.map()`: replace the match using
  //      `requestCode` OR `(type + id)`.
  //   3. If no existing match was replaced, insert `updated` at index 0 (top).
  //   4. Assign `state = AsyncValue.data(next)` (a NEW list!) so Riverpod
  //      detects the change and redraws the UI.
  // ---------------------------------------------------------------------------
  void _applyUpdated(InquiryRecord updated) {
    final list = state.valueOrNull;
    if (list == null) {
      state = AsyncValue.data([updated]);
      return;
    }
    var replaced = false;
    final next = list.map((item) {
      // Match either by unique requestCode or same type + numeric database id.
      if (item.requestCode == updated.requestCode ||
          (item.type == updated.type && item.id == updated.id)) {
        replaced = true;
        return updated;
      }
      return item;
    }).toList();
    // If somehow missing from current list, put the updated record at the top.
    if (!replaced) {
      next.insert(0, updated);
    }
    // Emit a brand-new list reference so listeners rebuild immediately.
    state = AsyncValue.data(next);
  }

  // ---------------------------------------------------------------------------
  // METHOD: sendQuotation
  // WHAT: Sends a price quote for a custom cake request and updates local state.
  // WHY:  Called when the baker submits the "Send Price Quotation" form.
  // INPUTS/STATE: `requestCode`, `price` (INR), optional `summary`.
  // HOW:
  //   1. Find the existing inquiry so we can build a sensible default summary
  //      (like "1.5 KG Red Velvet") if the admin left the summary box blank.
  //   2. Call `_repository.sendQuotation(...)` and `await` the backend response.
  //   3. Merge the returned updated record into `state` using `_applyUpdated`.
  // ---------------------------------------------------------------------------
  Future<InquiryRecord> sendQuotation(
    String requestCode, {
    required double price,
    String summary = '',
  }) async {
    final existing = _findByCode(requestCode);
    // Use the typed summary if present; otherwise auto-compose from weight + flavour.
    final resolvedSummary = summary.trim().isNotEmpty
        ? summary.trim()
        : (existing == null
            ? 'Custom Cake'
            : '${existing.weight ?? ''} ${existing.flavour ?? 'Custom Cake'}'
                .trim());
    // Send the quote to the backend API and wait for the updated record.
    final updated = await _repository.sendQuotation(
      requestCode,
      quotedPrice: price,
      cakeSummary: resolvedSummary,
    );
    // Update the in-memory list so the row immediately shows "Quote Sent".
    _applyUpdated(updated);
    return updated;
  }

  // ---------------------------------------------------------------------------
  // METHOD: declineInquiry
  // WHAT: Declines a custom cake request on the server and updates local state.
  // WHY:  Called when the admin taps "Decline / Cannot Fulfill".
  // INPUTS/STATE: `requestCode` and optional `reason`.
  // HOW:  Calls `_repository.declineCustomCake(...)`, waits for response, then
  //       calls `_applyUpdated(updated)` so the badge switches to "Declined".
  // ---------------------------------------------------------------------------
  Future<InquiryRecord> declineInquiry(
    String requestCode, {
    String reason = '',
  }) async {
    final updated = await _repository.declineCustomCake(
      requestCode,
      reason: reason.trim(),
    );
    _applyUpdated(updated);
    return updated;
  }

  // ---------------------------------------------------------------------------
  // METHOD: markResolved
  // WHAT: Marks a support ticket resolved on the server and updates local state.
  // WHY:  Called when the admin clicks "Mark Resolved" on a support message.
  // INPUTS/STATE: `requestCode`, `resumeBot` checkbox value, optional note.
  // HOW:
  //   1. Look up `existing` in memory to get its numeric `id` needed by the API.
  //   2. If not loaded, throw a clear `ApiException`.
  //   3. Call `_repository.resolveSupportTicket(...)` and update local state.
  // ---------------------------------------------------------------------------
  Future<InquiryRecord> markResolved(
    String requestCode, {
    bool resumeBot = true,
    String? internalNote,
  }) async {
    final existing = _findByCode(requestCode);
    if (existing == null) {
      throw ApiException('Support ticket $requestCode is not loaded.');
    }
    final updated = await _repository.resolveSupportTicket(
      existing.id,
      resumeBot: resumeBot,
      note: (internalNote ?? '').trim(),
    );
    _applyUpdated(updated);
    return updated;
  }

  // ---------------------------------------------------------------------------
  // METHOD: saveInternalNote
  // WHAT: Saves an admin note locally inside Riverpod state (no API call).
  // WHY:  Used on already-resolved support tickets when the admin edits notes.
  // INPUTS/STATE: `requestCode` and `note` text.
  // HOW:  Copies the matching record with the updated trimmed note and pushes
  //       a new list into `state` so the UI stays updated.
  // ---------------------------------------------------------------------------
  InquiryRecord? saveInternalNote(String requestCode, String note) {
    final list = state.valueOrNull;
    if (list == null) return null;
    InquiryRecord? updated;
    final next = list.map((item) {
      if (item.requestCode != requestCode) return item;
      updated = item.copyWith(internalNote: note.trim());
      return updated!;
    }).toList();
    // Only emit a new state if we actually found and updated the target record.
    if (updated != null) {
      state = AsyncValue.data(next);
    }
    return updated;
  }
}

// -----------------------------------------------------------------------------
// PROVIDER: inquiriesControllerProvider
// WHAT: Exposes the `InquiriesController` and its `AsyncValue<List<InquiryRecord>>`
//       state to the entire app.
// WHY:  Widgets call `ref.watch(inquiriesControllerProvider)` to read the list,
//       and `ref.read(inquiriesControllerProvider.notifier)` to trigger actions.
// INPUTS/STATE: Watches `inquiriesRepositoryProvider`.
// HOW:  Creates one `InquiriesController` wired to the active repository.
// -----------------------------------------------------------------------------
final inquiriesControllerProvider =
    StateNotifierProvider<InquiriesController, AsyncValue<List<InquiryRecord>>>(
  (ref) => InquiriesController(ref.watch(inquiriesRepositoryProvider)),
);

// -----------------------------------------------------------------------------
// PROVIDER: openInquiriesCountProvider
// WHAT: Computes how many inquiries currently need the admin's attention.
// WHY:  Used by the navigation sidebar badge so admins immediately see pending
//       quotes or open support messages from any page.
// INPUTS/STATE: Watches `inquiriesControllerProvider`.
// HOW:  Reads the loaded list (or empty list while loading) and counts items
//       where `status.isOpenNeedingAttention` is true.
// -----------------------------------------------------------------------------
final openInquiriesCountProvider = Provider<int>((ref) {
  final list = ref.watch(inquiriesControllerProvider).valueOrNull ?? const [];
  return list.where((i) => i.status.isOpenNeedingAttention).length;
});

// -----------------------------------------------------------------------------
// PROVIDER: filteredInquiriesProvider
// WHAT: Returns ONLY the inquiries matching the active tab, status dropdown,
//       and search query.
// WHY:  Keeping filter logic in a derived provider keeps the UI clean and
//       ensures filtering recalculates automatically whenever either the data
//       OR any filter changes.
// INPUTS/STATE: Watches both `inquiriesControllerProvider` and `inquiriesFilterProvider`.
// HOW:
//   1. `asyncList.whenData(...)` keeps loading/error states untouched and only
//      runs the filter function when real data is available.
//   2. Trim + lowercase the search text, and make a space-free version (`compactQ`)
//      so searching "+9198255" matches "+91 98255 77102".
//   3. For each item, reject it if it fails the tab filter, status filter, or
//      doesn't match code / customer name / phone / summary.
// -----------------------------------------------------------------------------
final filteredInquiriesProvider =
    Provider<AsyncValue<List<InquiryRecord>>>((ref) {
  // Re-run automatically whenever the inquiry list OR filter settings change.
  final asyncList = ref.watch(inquiriesControllerProvider);
  final filter = ref.watch(inquiriesFilterProvider);

  return asyncList.whenData((items) {
    // Prepare case-insensitive search text; compactQ ignores spaces for phones.
    final q = filter.searchQuery.trim().toLowerCase();
    final compactQ = q.replaceAll(' ', '');
    return items.where((item) {
      // Tab filter: on "Custom Cake Quotes", hide support tickets.
      if (filter.tab == InquiryTabFilter.customCakes && !item.isCustomCake) {
        return false;
      }
      // Tab filter: on "Support Messages", hide custom cake quote requests.
      if (filter.tab == InquiryTabFilter.support && item.isCustomCake) {
        return false;
      }
      // Status dropdown filter: if a specific status is picked, require exact match.
      if (filter.statusFilter != null && item.status != filter.statusFilter) {
        return false;
      }
      // Text search filter: keep item if ANY of code, name, phone, or summary matches.
      if (q.isNotEmpty) {
        final matchCode = item.requestCode.toLowerCase().contains(q);
        final matchName = item.customerName.toLowerCase().contains(q);
        // Strip spaces from both phone number and query so formatting never breaks search.
        final matchPhone =
            item.customerPhone.replaceAll(' ', '').toLowerCase().contains(compactQ);
        final matchSummary = item.summary.toLowerCase().contains(q);
        if (!matchCode && !matchName && !matchPhone && !matchSummary) {
          return false;
        }
      }
      // Item passed every active filter!
      return true;
    }).toList();
  });
});
