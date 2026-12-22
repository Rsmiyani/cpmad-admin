import 'package:flutter/material.dart';

import 'package:bakebridge_admin/core/network/api_helpers.dart';
import 'package:bakebridge_admin/features/orders/data/models/order_record.dart';

enum InquiryType {
  customCake('Custom Cake', 'custom_cake'),
  support('Support', 'support');

  const InquiryType(this.label, this.apiValue);
  final String label;
  final String apiValue;

  static InquiryType fromApi(dynamic value) {
    final normalized = (value ?? '').toString().trim().toLowerCase();
    if (normalized == 'support') return InquiryType.support;
    return InquiryType.customCake;
  }
}

enum InquiryTabFilter {
  all('All'),
  customCakes('Custom Cake Quotes'),
  support('Support Messages');

  const InquiryTabFilter(this.label);
  final String label;
}

enum InquiryStatus {
  quotePending('New / Pending', 'QUOTE_PENDING'),
  awaitingApproval('Quote Sent', 'AWAITING_CUSTOMER_APPROVAL'),
  accepted('Accepted', 'ORDER_CREATED'),
  declined('Declined', 'REJECTED'),
  open('Open', 'OPEN'),
  resolved('Resolved', 'RESOLVED'),
  closed('Closed', 'CLOSED');

  const InquiryStatus(this.label, this.apiValue);
  final String label;
  final String apiValue;

  bool get isOpenNeedingAttention =>
      this == InquiryStatus.quotePending || this == InquiryStatus.open;

  static InquiryStatus fromApi(dynamic value) {
    final normalized = (value ?? '').toString().trim().toUpperCase();
    for (final s in InquiryStatus.values) {
      if (s.apiValue == normalized) return s;
    }
    return InquiryStatus.open;
  }
}

class InquiryRecord {
  const InquiryRecord({
    required this.id,
    required this.requestCode,
    required this.type,
    required this.status,
    required this.customerName,
    required this.customerPhone,
    required this.summary,
    required this.receivedAgo,
    required this.createdAtLabel,
    this.linkedOrderNumber,
    this.internalNote = '',
    // Custom cake quote fields
    this.weight,
    this.flavour,
    this.isEggless = false,
    this.notes = '',
    this.fulfillmentType,
    this.scheduledDate,
    this.scheduledSlot,
    this.deliveryPlaceLabel,
    this.deliveryMapsUrl,
    this.imageAssets = const [],
    this.imageUrls = const [],
    this.photoCaptions = const [],
    this.quotedPrice,
    this.quoteSummary = '',
    // Support ticket fields
    this.issueDescription = '',
    this.humanHandoffActive = false,
  });

  final int id;
  final String requestCode;
  final InquiryType type;
  final InquiryStatus status;
  final String customerName;
  final String customerPhone;
  final String summary;
  final String receivedAgo;
  final String createdAtLabel;
  final String? linkedOrderNumber;
  final String internalNote;

  // Custom cake fields
  final String? weight;
  final String? flavour;
  final bool isEggless;
  final String notes;
  final OrderFulfillmentType? fulfillmentType;
  final String? scheduledDate;
  final String? scheduledSlot;
  final String? deliveryPlaceLabel;
  final String? deliveryMapsUrl;
  final List<String> imageAssets;
  final List<String> imageUrls;
  final List<String> photoCaptions;
  final double? quotedPrice;
  final String quoteSummary;

  // Support fields
  final String issueDescription;
  final bool humanHandoffActive;

  bool get isCustomCake => type == InquiryType.customCake;

  int get totalPhotoCount => imageUrls.length + imageAssets.length;

  factory InquiryRecord.fromJson(Map<String, dynamic> json) {
    final reqDateRaw = json['required_date'];
    String? scheduledDate;
    String? scheduledSlot;
    if (reqDateRaw != null && reqDateRaw.toString().trim().isNotEmpty) {
      final rawStr = reqDateRaw.toString().trim();
      final parsed = DateTime.tryParse(rawStr);
      if (parsed != null && rawStr.contains('T')) {
        final pair = parseIsoDateAndSlot(rawStr);
        scheduledDate = pair.$1;
        scheduledSlot = pair.$2;
      } else {
        scheduledDate = rawStr;
      }
    }

    final fulfilmentRaw = json['fulfilment_type'];
    final notesStr = (json['notes'] ?? '').toString();

    return InquiryRecord(
      id: parseJsonInt(json['id']),
      requestCode: (json['request_code'] ?? '').toString(),
      type: InquiryType.fromApi(json['type']),
      status: InquiryStatus.fromApi(json['status']),
      customerName: (json['customer_name'] ?? 'Customer').toString(),
      customerPhone: (json['customer_phone'] ?? '').toString(),
      summary: (json['summary'] ?? '').toString(),
      receivedAgo: formatIsoRelative(json['created_at']),
      createdAtLabel: formatIsoDateTime(json['created_at']),
      linkedOrderNumber: json['linked_order_number']?.toString(),
      weight: json['weight']?.toString(),
      flavour: json['flavour']?.toString(),
      isEggless: notesStr.toLowerCase().contains('eggless'),
      notes: notesStr,
      fulfillmentType: fulfilmentRaw == null || fulfilmentRaw.toString().isEmpty
          ? null
          : OrderFulfillmentType.fromApi(fulfilmentRaw),
      scheduledDate: scheduledDate,
      scheduledSlot: scheduledSlot,
      deliveryMapsUrl: json['delivery_maps_url']?.toString(),
      imageUrls: parseJsonStringList(json['image_urls']),
      quotedPrice: parseJsonNullableDouble(json['quoted_price']),
      issueDescription: (json['issue_description'] ?? '').toString(),
      humanHandoffActive: json['human_handoff_active'] == true,
    );
  }

  String get whatsappDirectUrl {
    final digits = customerPhone.replaceAll(RegExp(r'[^0-9]'), '');
    return 'https://wa.me/$digits';
  }

  InquiryRecord copyWith({
    InquiryStatus? status,
    String? internalNote,
    double? quotedPrice,
    String? quoteSummary,
    bool? humanHandoffActive,
  }) {
    return InquiryRecord(
      id: id,
      requestCode: requestCode,
      type: type,
      status: status ?? this.status,
      customerName: customerName,
      customerPhone: customerPhone,
      summary: summary,
      receivedAgo: receivedAgo,
      createdAtLabel: createdAtLabel,
      linkedOrderNumber: linkedOrderNumber,
      internalNote: internalNote ?? this.internalNote,
      weight: weight,
      flavour: flavour,
      isEggless: isEggless,
      notes: notes,
      fulfillmentType: fulfillmentType,
      scheduledDate: scheduledDate,
      scheduledSlot: scheduledSlot,
      deliveryPlaceLabel: deliveryPlaceLabel,
      deliveryMapsUrl: deliveryMapsUrl,
      imageAssets: imageAssets,
      imageUrls: imageUrls,
      photoCaptions: photoCaptions,
      quotedPrice: quotedPrice ?? this.quotedPrice,
      quoteSummary: quoteSummary ?? this.quoteSummary,
      issueDescription: issueDescription,
      humanHandoffActive: humanHandoffActive ?? this.humanHandoffActive,
    );
  }
}

@immutable
class InquiriesFilterState {
  const InquiriesFilterState({
    this.tab = InquiryTabFilter.all,
    this.searchQuery = '',
    this.statusFilter,
  });

  final InquiryTabFilter tab;
  final String searchQuery;
  final InquiryStatus? statusFilter;

  bool get hasActiveFilters =>
      tab != InquiryTabFilter.all ||
      searchQuery.trim().isNotEmpty ||
      statusFilter != null;

  InquiriesFilterState copyWith({
    InquiryTabFilter? tab,
    String? searchQuery,
    InquiryStatus? statusFilter,
    bool clearStatus = false,
  }) {
    return InquiriesFilterState(
      tab: tab ?? this.tab,
      searchQuery: searchQuery ?? this.searchQuery,
      statusFilter: clearStatus ? null : (statusFilter ?? this.statusFilter),
    );
  }
}
