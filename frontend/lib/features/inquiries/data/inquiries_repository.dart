// =============================================================================
// FILE OVERVIEW: inquiries_repository.dart
// =============================================================================
// Plain-English Summary:
//   This file is the "messenger" between the BakeBridge admin app and the
//   backend server for everything related to customer inquiries. It handles
//   fetching the list of inquiries, sending price quotes for custom cakes,
//   declining impossible custom cake requests, and resolving WhatsApp support
//   tickets.
//
// How it fits into BakeBridge:
//   Instead of letting UI widgets make raw HTTP network calls directly, all
//   API calls live here behind a clean contract (`InquiriesRepository`).
//   That way:
//     - `ApiInquiriesRepository` talks to the real live backend server.
//     - `SampleInquiriesRepository` uses fake in-memory sample data for tests.
// =============================================================================

import 'package:dio/dio.dart';

import 'package:bakebridge_admin/core/network/api_client.dart';
import 'package:bakebridge_admin/core/network/api_helpers.dart';
import 'package:bakebridge_admin/features/inquiries/data/models/inquiry_record.dart';
import 'package:bakebridge_admin/features/orders/data/models/order_record.dart';

// -----------------------------------------------------------------------------
// ABSTRACT CLASS: InquiriesRepository
// WHAT: Defines the "contract" (list of actions) any inquiry data source must
//       support, without saying HOW it gets the data.
// WHY:  Allows swapping the real API repository with a fake sample repository
//       during testing without changing a single line in the UI or Provider.
// INPUTS/STATE: None — this is only an interface blueprint.
// HOW:  Declares 4 async methods (returning `Future` because network calls
//       take time and finish later).
// -----------------------------------------------------------------------------
abstract class InquiriesRepository {
  // Loads all custom cake quote requests and WhatsApp support tickets.
  Future<List<InquiryRecord>> fetchInquiries();

  // Sends a baker's price quote (and summary) for a custom cake request.
  Future<InquiryRecord> sendQuotation(
    String requestCode, {
    required double quotedPrice,
    required String cakeSummary,
  });

  // Marks a custom cake request as declined when the bakery cannot fulfill it.
  Future<InquiryRecord> declineCustomCake(
    String requestCode, {
    required String reason,
  });

  // Marks a support ticket resolved and optionally hands chat back to the bot.
  Future<InquiryRecord> resolveSupportTicket(
    int ticketId, {
    required bool resumeBot,
    required String note,
  });
}

// -----------------------------------------------------------------------------
// CLASS: ApiInquiriesRepository
// WHAT: Real implementation that talks to the BakeBridge FastAPI backend over
//       HTTP using Dio (a popular networking library for Flutter).
// WHY:  Connects the admin dashboard to the live database and WhatsApp bot.
// INPUTS/STATE: `_apiClient` — shared HTTP client pre-configured with the base
//               URL and admin auth headers.
// HOW:  Each method calls an API endpoint with `await`, converts the JSON
//       response into `InquiryRecord` objects, and catches `DioException`
//       errors to turn ugly network failures into friendly error messages.
// -----------------------------------------------------------------------------
class ApiInquiriesRepository implements InquiriesRepository {
  const ApiInquiriesRepository(this._apiClient);

  final ApiClient _apiClient;

  // ---------------------------------------------------------------------------
  // METHOD: fetchInquiries
  // WHAT: Downloads the full list of custom cake requests and support tickets.
  // WHY:  Populates the Inquiries page table, KPI counters, and sidebar badge.
  // INPUTS/STATE: No arguments; uses `_apiClient.dio`.
  // HOW:
  //   1. `try` sending an HTTP GET request to `/api/v1/inquiries`.
  //   2. `await` pauses only this function until the server replies.
  //   3. Convert the raw JSON list into `List<InquiryRecord>` via `.fromJson`.
  //   4. If Dio fails (no internet, 401, 500, timeout), `catch` it and throw
  //      a clean `ApiException` via `mapApiDioError`.
  // ---------------------------------------------------------------------------
  @override
  Future<List<InquiryRecord>> fetchInquiries() async {
    try {
      // Wait for the server to return a JSON array of inquiry objects.
      final response =
          await _apiClient.dio.get<List<dynamic>>('/api/v1/inquiries');
      // Safely convert each raw JSON map into a strongly-typed InquiryRecord.
      return parseJsonMapList(response.data)
          .map(InquiryRecord.fromJson)
          .toList();
    } on DioException catch (e) {
      // Translate low-level HTTP errors into a user-friendly message.
      throw mapApiDioError(e, fallback: 'Unable to load inquiries.');
    }
  }

  // ---------------------------------------------------------------------------
  // METHOD: sendQuotation
  // WHAT: Sends the baker's quoted price to the backend so the WhatsApp bot can
  //       forward the quotation (with Accept / Reject buttons) to the customer.
  // WHY:  Custom cakes don't have fixed catalog prices; admins quote them manually.
  // INPUTS/STATE:
  //   - `requestCode`: Unique code like "BB-CUSTOM-2A6137".
  //   - `quotedPrice`: Price in INR (e.g. 2400.0).
  //   - `cakeSummary`: Short description of the cake being quoted.
  // HOW:
  //   1. URL-encode `requestCode` so special characters can't break the URL path.
  //   2. POST `quoted_price` and trimmed `cake_summary` to `/quote`.
  //   3. If the server sends back an empty body, throw a clear `ApiException`.
  //   4. Parse and return the updated `InquiryRecord` from the response JSON.
  // ---------------------------------------------------------------------------
  @override
  Future<InquiryRecord> sendQuotation(
    String requestCode, {
    required double quotedPrice,
    required String cakeSummary,
  }) async {
    try {
      // Make requestCode safe to place inside a URL path.
      final encoded = Uri.encodeComponent(requestCode);
      // Send HTTP POST with the quote payload as JSON body.
      final response = await _apiClient.dio.post<Map<String, dynamic>>(
        '/api/v1/inquiries/custom-cakes/$encoded/quote',
        data: {
          'quoted_price': quotedPrice,
          'cake_summary': cakeSummary.trim(),
        },
      );
      // Guard against unexpected empty responses before using `response.data!`.
      if (response.data == null) {
        throw const ApiException('Empty response after sending quotation.');
      }
      // Convert the updated server record back into an InquiryRecord object.
      return InquiryRecord.fromJson(response.data!);
    } on DioException catch (e) {
      throw mapApiDioError(e, fallback: 'Unable to send quotation.');
    }
  }

  // ---------------------------------------------------------------------------
  // METHOD: declineCustomCake
  // WHAT: Tells the backend to reject/decline a custom cake quote request.
  // WHY:  Lets the bakery politely inform the customer if a design/date cannot
  //       be fulfilled.
  // INPUTS/STATE:
  //   - `requestCode`: Custom cake request identifier.
  //   - `reason`:      Optional explanation note typed by the admin.
  // HOW:
  //   1. URL-encode `requestCode`.
  //   2. POST the trimmed `reason` to the `/decline` endpoint.
  //   3. Validate the response is not null and convert it with `fromJson`.
  //   4. Catch Dio errors and turn them into a readable error message.
  // ---------------------------------------------------------------------------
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

  // ---------------------------------------------------------------------------
  // METHOD: resolveSupportTicket
  // WHAT: Marks a WhatsApp support ticket as RESOLVED on the backend server.
  // WHY:  Closes out the customer issue and controls whether the automated
  //       WhatsApp bot should turn back on (`resumeBot = true`) or stay paused.
  // INPUTS/STATE:
  //   - `ticketId`:  Numeric database ID of the support ticket.
  //   - `resumeBot`: If true, sets human handoff off so the bot replies again.
  //   - `note`:      Internal admin note saved with the resolution.
  // HOW:
  //   1. POST `resume_bot` and trimmed `note` to `/support/$ticketId/resolve`.
  //   2. Guard against an empty response body.
  //   3. Parse and return the updated `InquiryRecord`.
  // ---------------------------------------------------------------------------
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

// -----------------------------------------------------------------------------
// CLASS: SampleInquiriesRepository
// WHAT: Fake in-memory version of InquiriesRepository pre-loaded with demo data.
// WHY:  Used in widget tests and local UI previews so tests run fast and don't
//       depend on a live backend server or internet connection.
// INPUTS/STATE: `_items` — mutable list of seeded `InquiryRecord` demo entries.
// HOW:  Each method updates `_items` directly in RAM instead of making HTTP calls.
// -----------------------------------------------------------------------------
/// Sample repository kept strictly for widget tests and local preview overrides.
class SampleInquiriesRepository implements InquiriesRepository {
  // Constructor immediately populates `_items` using `_seedInquiries()`.
  SampleInquiriesRepository() : _items = _seedInquiries();

  final List<InquiryRecord> _items;

  // Returns a read-only copy so callers can't accidentally mutate `_items`.
  @override
  Future<List<InquiryRecord>> fetchInquiries() async {
    return List<InquiryRecord>.unmodifiable(_items);
  }

  // Simulates sending a quote in memory by switching status to awaitingApproval.
  @override
  Future<InquiryRecord> sendQuotation(
    String requestCode, {
    required double quotedPrice,
    required String cakeSummary,
  }) async {
    // Find the matching inquiry index; -1 means it wasn't found.
    final idx = _items.indexWhere((i) => i.requestCode == requestCode);
    if (idx < 0) throw ApiException('Inquiry $requestCode not found.');
    final item = _items[idx];
    // Create a modified copy with the quoted price and default summary if blank.
    final updated = item.copyWith(
      status: InquiryStatus.awaitingApproval,
      quotedPrice: quotedPrice,
      quoteSummary: cakeSummary.trim().isEmpty
          ? '${item.weight ?? ''} ${item.flavour ?? 'Custom Cake'}'.trim()
          : cakeSummary.trim(),
    );
    // Replace the old item inside the in-memory list.
    _items[idx] = updated;
    return updated;
  }

  // Simulates declining a custom cake request in memory.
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
      // Keep the old note if no new reason was typed.
      internalNote: reason.trim().isEmpty ? item.internalNote : reason.trim(),
    );
    _items[idx] = updated;
    return updated;
  }

  // Simulates resolving a support ticket in memory.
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
      // Turn off human handoff when resumeBot is true so the bot can take over.
      humanHandoffActive: resumeBot ? false : item.humanHandoffActive,
      internalNote: note.trim().isEmpty ? item.internalNote : note.trim(),
    );
    _items[idx] = updated;
    return updated;
  }

  // ---------------------------------------------------------------------------
  // METHOD: _seedInquiries
  // WHAT: Returns 6 realistic demo inquiries (3 custom cakes + 3 support tickets).
  // WHY:  Gives tests and previews sample rows covering every major status
  //       (quotePending, awaitingApproval, open, resolved) and photo previews.
  // INPUTS/STATE: None.
  // HOW:  Builds and returns a hardcoded List<InquiryRecord>.
  // ---------------------------------------------------------------------------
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
