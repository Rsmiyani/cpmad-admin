import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:bakebridge_admin/features/auth/presentation/providers/auth_provider.dart';
import 'package:bakebridge_admin/features/customers/data/customers_repository.dart';
import 'package:bakebridge_admin/features/customers/data/models/customer_record.dart';

final customersRepositoryProvider = Provider<CustomersRepository>(
  (ref) => ApiCustomersRepository(ref.watch(apiClientProvider)),
);

final customersSearchProvider = StateProvider<String>((ref) => '');

class CustomersController
    extends StateNotifier<AsyncValue<List<CustomerRecord>>> {
  CustomersController(this._repository) : super(const AsyncValue.loading()) {
    loadCustomers();
  }

  final CustomersRepository _repository;

  Future<void> loadCustomers() async {
    state = const AsyncValue.loading();
    try {
      final customers = await _repository.fetchCustomers();
      if (!mounted) return;
      state = AsyncValue.data(customers);
    } catch (err, st) {
      if (!mounted) return;
      state = AsyncValue.error(err, st);
    }
  }

  Future<void> refreshSilently() async {
    if (!state.hasValue) {
      await loadCustomers();
      return;
    }
    try {
      final customers = await _repository.fetchCustomers();
      if (!mounted) return;
      state = AsyncValue.data(customers);
    } catch (_) {
      // Keep existing customers on transient background refresh error.
    }
  }
}

final customersControllerProvider = StateNotifierProvider<CustomersController,
    AsyncValue<List<CustomerRecord>>>(
  (ref) => CustomersController(ref.watch(customersRepositoryProvider)),
);

final customersListProvider = Provider<AsyncValue<List<CustomerRecord>>>((ref) {
  return ref.watch(customersControllerProvider);
});

final filteredCustomersProvider =
    Provider<AsyncValue<List<CustomerRecord>>>((ref) {
  final customersAsync = ref.watch(customersListProvider);
  final query = ref.watch(customersSearchProvider).trim().toLowerCase();

  return customersAsync.whenData((customers) {
    if (query.isEmpty) return customers;
    final compactQuery = query.replaceAll(' ', '');
    return customers.where((c) {
      final matchesName = c.name.toLowerCase().contains(query);
      final matchesPhone =
          c.phone.replaceAll(' ', '').toLowerCase().contains(compactQuery);
      return matchesName || matchesPhone;
    }).toList();
  });
});
