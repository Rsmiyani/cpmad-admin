import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:bakebridge_admin/core/network/api_helpers.dart';
import 'package:bakebridge_admin/features/auth/presentation/providers/auth_provider.dart';
import 'package:bakebridge_admin/features/inquiries/data/inquiries_repository.dart';
import 'package:bakebridge_admin/features/inquiries/data/models/inquiry_record.dart';

final inquiriesRepositoryProvider = Provider<InquiriesRepository>(
  (ref) => ApiInquiriesRepository(ref.watch(apiClientProvider)),
);

final inquiriesFilterProvider = StateProvider<InquiriesFilterState>(
  (ref) => const InquiriesFilterState(),
);

class InquiriesController
    extends StateNotifier<AsyncValue<List<InquiryRecord>>> {
  InquiriesController(this._repository) : super(const AsyncValue.loading()) {
    loadInquiries();
  }

  final InquiriesRepository _repository;

  Future<void> loadInquiries() async {
    state = const AsyncValue.loading();
    try {
      final data = await _repository.fetchInquiries();
      if (!mounted) return;
      state = AsyncValue.data(data);
    } catch (err, st) {
      if (!mounted) return;
      state = AsyncValue.error(err, st);
    }
  }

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

  InquiryRecord? _findByCode(String requestCode) {
    final list = state.valueOrNull;
    if (list == null) return null;
    for (final item in list) {
      if (item.requestCode == requestCode) return item;
    }
    return null;
  }

  void _applyUpdated(InquiryRecord updated) {
    final list = state.valueOrNull;
    if (list == null) {
      state = AsyncValue.data([updated]);
      return;
    }
    var replaced = false;
    final next = list.map((item) {
      if (item.requestCode == updated.requestCode ||
          (item.type == updated.type && item.id == updated.id)) {
        replaced = true;
        return updated;
      }
      return item;
    }).toList();
    if (!replaced) {
      next.insert(0, updated);
    }
    state = AsyncValue.data(next);
  }

  Future<InquiryRecord> sendQuotation(
    String requestCode, {
    required double price,
    String summary = '',
  }) async {
    final existing = _findByCode(requestCode);
    final resolvedSummary = summary.trim().isNotEmpty
        ? summary.trim()
        : (existing == null
            ? 'Custom Cake'
            : '${existing.weight ?? ''} ${existing.flavour ?? 'Custom Cake'}'
                .trim());
    final updated = await _repository.sendQuotation(
      requestCode,
      quotedPrice: price,
      cakeSummary: resolvedSummary,
    );
    _applyUpdated(updated);
    return updated;
  }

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

  InquiryRecord? saveInternalNote(String requestCode, String note) {
    final list = state.valueOrNull;
    if (list == null) return null;
    InquiryRecord? updated;
    final next = list.map((item) {
      if (item.requestCode != requestCode) return item;
      updated = item.copyWith(internalNote: note.trim());
      return updated!;
    }).toList();
    if (updated != null) {
      state = AsyncValue.data(next);
    }
    return updated;
  }
}

final inquiriesControllerProvider =
    StateNotifierProvider<InquiriesController, AsyncValue<List<InquiryRecord>>>(
  (ref) => InquiriesController(ref.watch(inquiriesRepositoryProvider)),
);

final openInquiriesCountProvider = Provider<int>((ref) {
  final list = ref.watch(inquiriesControllerProvider).valueOrNull ?? const [];
  return list.where((i) => i.status.isOpenNeedingAttention).length;
});

final filteredInquiriesProvider =
    Provider<AsyncValue<List<InquiryRecord>>>((ref) {
  final asyncList = ref.watch(inquiriesControllerProvider);
  final filter = ref.watch(inquiriesFilterProvider);

  return asyncList.whenData((items) {
    final q = filter.searchQuery.trim().toLowerCase();
    final compactQ = q.replaceAll(' ', '');
    return items.where((item) {
      if (filter.tab == InquiryTabFilter.customCakes && !item.isCustomCake) {
        return false;
      }
      if (filter.tab == InquiryTabFilter.support && item.isCustomCake) {
        return false;
      }
      if (filter.statusFilter != null && item.status != filter.statusFilter) {
        return false;
      }
      if (q.isNotEmpty) {
        final matchCode = item.requestCode.toLowerCase().contains(q);
        final matchName = item.customerName.toLowerCase().contains(q);
        final matchPhone =
            item.customerPhone.replaceAll(' ', '').toLowerCase().contains(compactQ);
        final matchSummary = item.summary.toLowerCase().contains(q);
        if (!matchCode && !matchName && !matchPhone && !matchSummary) {
          return false;
        }
      }
      return true;
    }).toList();
  });
});
