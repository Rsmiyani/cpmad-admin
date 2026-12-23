// ============================================================================
// FILE OVERVIEW: customers_provider.dart
// What this file does: Manages all state for the Customers page using Riverpod:
// the repository, the search bar text, the async customer loader controller,
// and the automatically filtered customer list.
// How it fits into BakeBridge: Acts as the "brain" between CustomersRepository
// and CustomersPage. When the user types in the search box, Riverpod instantly
// filters the already-loaded list without making any extra server calls.
// ============================================================================

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:bakebridge_admin/features/auth/presentation/providers/auth_provider.dart';
import 'package:bakebridge_admin/features/customers/data/customers_repository.dart';
import 'package:bakebridge_admin/features/customers/data/models/customer_record.dart';

// ----------------------------------------------------------------------------
// WHAT: Provides the CustomersRepository (real API client by default).
// WHY:  Centralizes creation and lets tests override it with SampleCustomersRepository.
// INPUTS/STATE: Watches `apiClientProvider`.
// HOW:  Constructs ApiCustomersRepository using the active ApiClient.
// ----------------------------------------------------------------------------
final customersRepositoryProvider = Provider<CustomersRepository>(
  (ref) => ApiCustomersRepository(ref.watch(apiClientProvider)),
);

// ----------------------------------------------------------------------------
// WHAT: StateProvider holding whatever text is currently typed in Search.
// WHY:  Keeps the search query reactive and preserved if the page rebuilds.
// INPUTS/STATE: Plain String, initially empty `''`.
// HOW:  Updated when the user types into the search TextField or clicks Clear.
// ----------------------------------------------------------------------------
final customersSearchProvider = StateProvider<String>((ref) => '');

// ----------------------------------------------------------------------------
// WHAT: StateNotifier controller that loads, stores, and refreshes customers.
// WHY:  Gives finer control than a basic FutureProvider — especially silent
//       background refreshing that updates the list without flashing a spinner.
// INPUTS/STATE: Holds `AsyncValue<List<CustomerRecord>>` (loading/data/error)
//               and receives `_repository`.
// HOW:  Starts in the loading state and immediately kicks off `loadCustomers()`.
// ----------------------------------------------------------------------------
class CustomersController
    extends StateNotifier<AsyncValue<List<CustomerRecord>>> {
  CustomersController(this._repository) : super(const AsyncValue.loading()) {
    // Automatically fetch customers the moment this controller is created.
    loadCustomers();
  }

  final CustomersRepository _repository;

  // --------------------------------------------------------------------------
  // WHAT: Loads customers from the server while showing a loading spinner.
  // WHY:  Used on initial load and when the user taps the manual Refresh button.
  // INPUTS/STATE: Updates `state` to loading -> data or error.
  // HOW:  Sets loading state, awaits `_repository.fetchCustomers()`, checks
  //       `mounted` (to avoid updating a closed controller), then saves result.
  // --------------------------------------------------------------------------
  Future<void> loadCustomers() async {
    // Tell the UI to show a spinner while fetching.
    state = const AsyncValue.loading();
    try {
      // Wait for the API call to return the list of customers.
      final customers = await _repository.fetchCustomers();
      // Safety check: don't update state if Riverpod already disposed this controller.
      if (!mounted) return;
      state = AsyncValue.data(customers);
    } catch (err, st) {
      // Catch any failure and store both error and stack trace for the UI.
      if (!mounted) return;
      state = AsyncValue.error(err, st);
    }
  }

  // --------------------------------------------------------------------------
  // WHAT: Refreshes customers quietly in the background without hiding old data.
  // WHY:  Gives fresh data when revisiting CustomersPage without annoying flicker.
  // INPUTS/STATE: Reads `state.hasValue` to decide if data is already on screen.
  // HOW:  If nothing is loaded yet, falls back to normal `loadCustomers()`.
  //       Otherwise fetches silently and swaps in new data; ignores transient errors.
  // --------------------------------------------------------------------------
  Future<void> refreshSilently() async {
    // First visit with no cached data yet: do a normal visible load instead.
    if (!state.hasValue) {
      await loadCustomers();
      return;
    }
    try {
      final customers = await _repository.fetchCustomers();
      if (!mounted) return;
      // Quietly replace old list with fresh data.
      state = AsyncValue.data(customers);
    } catch (_) {
      // Keep existing customers on transient background refresh error.
    }
  }
}

// ----------------------------------------------------------------------------
// WHAT: Riverpod StateNotifierProvider exposing CustomersController + its state.
// WHY:  Lets widgets watch customer data AND call controller methods like
//       `loadCustomers()` or `refreshSilently()`.
// INPUTS/STATE: Watches `customersRepositoryProvider`.
// HOW:  Instantiates CustomersController with the active repository.
// ----------------------------------------------------------------------------
final customersControllerProvider = StateNotifierProvider<CustomersController,
    AsyncValue<List<CustomerRecord>>>(
  (ref) => CustomersController(ref.watch(customersRepositoryProvider)),
);

// ----------------------------------------------------------------------------
// WHAT: Read-only alias exposing just the `AsyncValue<List<CustomerRecord>>`.
// WHY:  Simplifies UI code when a widget only wants to read the list.
// INPUTS/STATE: Watches `customersControllerProvider`.
// HOW:  Simply forwards the current AsyncValue unchanged.
// ----------------------------------------------------------------------------
final customersListProvider = Provider<AsyncValue<List<CustomerRecord>>>((ref) {
  return ref.watch(customersControllerProvider);
});

// ----------------------------------------------------------------------------
// WHAT: Derived provider that filters customers instantly by name or phone.
// WHY:  Keeps search logic out of the UI widget and recalculates only when
//       either the customer list or the search query changes.
// INPUTS/STATE: Watches `customersListProvider` and `customersSearchProvider`.
// HOW:
//   1. Uses `whenData` so loading/error states pass straight through untouched.
//   2. If query is empty, returns the full list immediately.
//   3. Otherwise keeps any customer whose name OR space-stripped phone number
//      contains the lowercased search text.
// ----------------------------------------------------------------------------
final filteredCustomersProvider =
    Provider<AsyncValue<List<CustomerRecord>>>((ref) {
  final customersAsync = ref.watch(customersListProvider);
  // Trim outer spaces and lowercase so searches are case-insensitive.
  final query = ref.watch(customersSearchProvider).trim().toLowerCase();

  // `whenData` runs the callback ONLY when customersAsync actually holds data.
  return customersAsync.whenData((customers) {
    // Empty search box -> show everyone.
    if (query.isEmpty) return customers;
    // Strip spaces so searching "9825011234" still matches "+91 98250 11234".
    final compactQuery = query.replaceAll(' ', '');
    return customers.where((c) {
      // Check if customer name contains the typed text.
      final matchesName = c.name.toLowerCase().contains(query);
      // Check if customer phone (with spaces removed) contains the typed text.
      final matchesPhone =
          c.phone.replaceAll(' ', '').toLowerCase().contains(compactQuery);
      // Keep the customer if either name OR phone matches.
      return matchesName || matchesPhone;
    }).toList();
  });
});
