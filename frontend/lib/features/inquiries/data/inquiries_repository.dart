import 'package:dio/dio.dart';

import 'package:bakebridge_admin/core/network/api_client.dart';
import 'package:bakebridge_admin/core/network/api_helpers.dart';
import 'package:bakebridge_admin/features/inquiries/data/models/inquiry_record.dart';
import 'package:bakebridge_admin/features/orders/data/models/order_record.dart';

abstract class InquiriesRepository {
  Future<List<InquiryRecord>> fetchInquiries();

  Future<InquiryRecord> sendQuotation(
    String requestCode, {
    required double quotedPrice,
    required String cakeSummary,
  });

  Future<InquiryRecord> declineCustomCake(
    String requestCode, {
    required String reason,
  });

  Future<InquiryRecord> resolveSupportTicket(
    int ticketId, {
    required bool resumeBot,
    required String note,
  });
}

class ApiInquiriesRepository implements InquiriesRepository {
  const ApiInquiriesRepository(this._apiClient);

  final ApiClient _apiClient;

  @override
  Future<List<InquiryRecord>> fetchInquiries() async {
    try {
      final response =
          await _apiClient.dio.get<List<dynamic>>('/api/v1/inquiries');
      return parseJsonMapList(response.data)
          .map(InquiryRecord.fromJson)
          .toList();
    } on DioException catch (e) {
      throw mapApiDioError(e, fallback: 'Unable to load inquiries.');
    }
  }

  @override
  Future<InquiryRecord> sendQuotation(
    String requestCode, {
    required double quotedPrice,
    required String cakeSummary,
  }) async {
    try {
      final encoded = Uri.encodeComponent(requestCode);
      final response = await _apiClient.dio.post<Map<String, dynamic>>(
        '/api/v1/inquiries/custom-cakes/$encoded/quote',
        data: {
          'quoted_price': quotedPrice,
          'cake_summary': cakeSummary.trim(),
        },
      );
      if (response.data == null) {
        throw const ApiException('Empty response after sending quotation.');
      }
      return InquiryRecord.fromJson(response.data!);
    } on DioException catch (e) {
      throw mapApiDioError(e, fallback: 'Unable to send quotation.');
    }
  }

  @override
  Future<InquiryRecord> declineCustomCake(
    String requestCode, {
    required String reason,
  }) async {
    try {
      final encoded = Uri.encodeComponent(requestCode);
      final response = await _apiClient.dio.post<Map<String, dynamic>>(
        '/api/v1/inquiries/custom-cakes/$encoded/decline',
        data: {
          'reason': reason.trim(),
        },
      );
      if (response.data == null) {
        throw const ApiException('Empty response after declining inquiry.');
      }
      return InquiryRecord.fromJson(response.data!);
    } on DioException catch (e) {
      throw mapApiDioError(e, fallback: 'Unable to decline inquiry.');
    }
  }

  @override
  Future<InquiryRecord> resolveSupportTicket(
    int ticketId, {
    required bool resumeBot,
    required String note,
  }) async {
    try {
      final response = await _apiClient.dio.post<Map<String, dynamic>>(
        '/api/v1/inquiries/support/$ticketId/resolve',
        data: {
          'resume_bot': resumeBot,
          'note': note.trim(),
        },
      );
      if (response.data == null) {
        throw const ApiException('Empty response after resolving ticket.');
      }
      return InquiryRecord.fromJson(response.data!);
    } on DioException catch (e) {
      throw mapApiDioError(e, fallback: 'Unable to resolve support ticket.');
    }
  }
}

/// Sample repository kept strictly for widget tests and local preview overrides.
class SampleInquiriesRepository implements InquiriesRepository {
  SampleInquiriesRepository() : _items = _seedInquiries();

  final List<InquiryRecord> _items;

  @override
  Future<List<InquiryRecord>> fetchInquiries() async {
    return List<InquiryRecord>.unmodifiable(_items);
  }

  @override
  Future<InquiryRecord> sendQuotation(
    String requestCode, {
    required double quotedPrice,
    required String cakeSummary,
  }) async {
    final idx = _items.indexWhere((i) => i.requestCode == requestCode);
    if (idx < 0) throw ApiException('Inquiry $requestCode not found.');
    final item = _items[idx];
    final updated = item.copyWith(
      status: InquiryStatus.awaitingApproval,
      quotedPrice: quotedPrice,
      quoteSummary: cakeSummary.trim().isEmpty
          ? '${item.weight ?? ''} ${item.flavour ?? 'Custom Cake'}'.trim()
          : cakeSummary.trim(),
    );
    _items[idx] = updated;
    return updated;
  }

  @override
  Future<InquiryRecord> declineCustomCake(
    String requestCode, {
    required String reason,
  }) async {
    final idx = _items.indexWhere((i) => i.requestCode == requestCode);
    if (idx < 0) throw ApiException('Inquiry $requestCode not found.');
    final item = _items[idx];
    final updated = item.copyWith(
      status: InquiryStatus.declined,
      internalNote: reason.trim().isEmpty ? item.internalNote : reason.trim(),
    );
    _items[idx] = updated;
    return updated;
  }

  @override
  Future<InquiryRecord> resolveSupportTicket(
    int ticketId, {
    required bool resumeBot,
    required String note,
  }) async {
    final idx = _items.indexWhere((i) => i.id == ticketId);
    if (idx < 0) throw ApiException('Support ticket $ticketId not found.');
    final item = _items[idx];
    final updated = item.copyWith(
      status: InquiryStatus.resolved,
      humanHandoffActive: resumeBot ? false : item.humanHandoffActive,
      internalNote: note.trim().isEmpty ? item.internalNote : note.trim(),
    );
    _items[idx] = updated;
    return updated;
  }

  static List<InquiryRecord> _seedInquiries() {
    return [
      const InquiryRecord(
        id: 1,
        requestCode: 'BB-CUSTOM-2A6137',
        type: InquiryType.customCake,
        status: InquiryStatus.quotePending,
        customerName: 'Riya Verma',
        customerPhone: '+91 98255 77102',
        summary: '1.5 KG Red Velvet · 2 photos',
        receivedAgo: '8m ago',
        createdAtLabel: '22 Dec, 2:18 PM',
        weight: '1.5 KG',
        flavour: 'Red Velvet',
        isEggless: true,
        notes: "Birthday, 'Happy Birthday Riya', 25 Dec, Round, eggless",
        fulfillmentType: OrderFulfillmentType.delivery,
        scheduledDate: '25 Dec',
        scheduledSlot: '6:00 PM',
        deliveryPlaceLabel: 'Prahlad Nagar, Ahmedabad',
        deliveryMapsUrl: 'https://www.google.com/maps?q=23.0125,72.5074',
        imageAssets: [
          'assets/images/cat-birthday.webp',
          'assets/images/cat-anniversary.webp',
        ],
        photoCaptions: [
          'Pastel pink floral finish with golden pearls',
          'Top lettering in cursive chocolate',
        ],
      ),
      const InquiryRecord(
        id: 2,
        requestCode: 'BB-CUSTOM-8F4019',
        type: InquiryType.customCake,
        status: InquiryStatus.quotePending,
        customerName: 'Karan Trivedi',
        customerPhone: '+91 97270 33418',
        summary: '3 KG Chocolate Truffle · 1 photo',
        receivedAgo: '26m ago',
        createdAtLabel: '22 Dec, 2:00 PM',
        weight: '3 KG',
        flavour: 'Chocolate Truffle',
        isEggless: false,
        notes: 'Two-tier anniversary theme with dark ganache drip.',
        fulfillmentType: OrderFulfillmentType.pickup,
        scheduledDate: '27 Dec',
        scheduledSlot: '11:30 AM',
        imageAssets: ['assets/images/cat-chocolate.webp'],
        photoCaptions: ['Dark chocolate drip with macarons on top'],
      ),
      const InquiryRecord(
        id: 3,
        requestCode: 'BB-CUSTOM-5C1204',
        type: InquiryType.customCake,
        status: InquiryStatus.awaitingApproval,
        customerName: 'Ananya Gupta',
        customerPhone: '+91 98980 61240',
        summary: '2 KG Black Forest · Quote ₹2,600 sent',
        receivedAgo: '1h ago',
        createdAtLabel: '22 Dec, 1:10 PM',
        weight: '2 KG',
        flavour: 'Black Forest',
        isEggless: true,
        notes: 'Include extra cherries and minimal cream.',
        fulfillmentType: OrderFulfillmentType.pickup,
        scheduledDate: '26 Dec',
        scheduledSlot: '5:00 PM',
        imageAssets: ['assets/images/cat-black-forest.webp'],
        photoCaptions: ['Classic dark forest with chocolate shards'],
        quotedPrice: 2600,
        quoteSummary: '2 KG Eggless Black Forest Custom Design',
      ),
      const InquiryRecord(
        id: 4,
        requestCode: 'SUP-1024',
        type: InquiryType.support,
        status: InquiryStatus.open,
        customerName: 'Rohan Joshi',
        customerPhone: '+91 99044 23876',
        summary: 'Need to change delivery gate note for BB-1044',
        receivedAgo: '15m ago',
        createdAtLabel: '22 Dec, 2:11 PM',
        linkedOrderNumber: 'BB-1044',
        issueDescription:
            'Hi team, for my order BB-1044 tonight please ask the rider to call 5 minutes before reaching Gate 2.',
        humanHandoffActive: true,
      ),
      const InquiryRecord(
        id: 5,
        requestCode: 'SUP-1023',
        type: InquiryType.support,
        status: InquiryStatus.open,
        customerName: 'Sneha Parekh',
        customerPhone: '+91 98240 19822',
        summary: 'Eggless fondant availability inquiry for Sunday',
        receivedAgo: '50m ago',
        createdAtLabel: '22 Dec, 1:36 PM',
        issueDescription:
            'Do you make fully eggless fondant photo cakes for a 1.5 KG baby shower order on Sunday morning?',
        humanHandoffActive: true,
      ),
      const InquiryRecord(
        id: 6,
        requestCode: 'SUP-1020',
        type: InquiryType.support,
        status: InquiryStatus.resolved,
        customerName: 'Neha Desai',
        customerPhone: '+91 98790 66211',
        summary: 'Confirmed pickup time adjustment for BB-1045',
        receivedAgo: 'Yesterday',
        createdAtLabel: '21 Dec, 6:10 PM',
        linkedOrderNumber: 'BB-1045',
        issueDescription:
            'Can I pick up BB-1045 at 7:00 PM instead of 6:00 PM?',
        internalNote: 'Confirmed with customer on call, updated slot to 7:00 PM.',
        humanHandoffActive: false,
      ),
    ];
  }
}
