import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:bakebridge_admin/core/network/api_client.dart';
import 'package:bakebridge_admin/core/network/api_helpers.dart';
import 'package:bakebridge_admin/features/customers/data/customers_repository.dart';
import 'package:bakebridge_admin/features/dashboard/data/dashboard_overview_repository.dart';
import 'package:bakebridge_admin/features/dashboard/data/models/dashboard_overview.dart';
import 'package:bakebridge_admin/features/inquiries/data/inquiries_repository.dart';
import 'package:bakebridge_admin/features/inquiries/data/models/inquiry_record.dart';
import 'package:bakebridge_admin/features/orders/data/models/order_record.dart';
import 'package:bakebridge_admin/features/orders/data/orders_repository.dart';

class _StubHttpAdapter implements HttpClientAdapter {
  _StubHttpAdapter(this._handler);

  final Future<ResponseBody> Function(RequestOptions options) _handler;
  final List<RequestOptions> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    requests.add(options);
    return _handler(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _jsonResponse(Object payload, {int statusCode = 200}) {
  return ResponseBody.fromString(
    jsonEncode(payload),
    statusCode,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );
}

ApiClient _makeTestApiClient(_StubHttpAdapter adapter) {
  final client = ApiClient(supabaseClient: null, baseUrl: 'https://api.test');
  client.dio.httpClientAdapter = adapter;
  return client;
}

Map<String, dynamic> _sampleOrderJson({
  int id = 101,
  String orderStatus = 'PENDING',
  String paymentStatus = 'PAYMENT_PENDING',
}) =>
    {
      'id': id,
      'order_number': 'BB-2001',
      'customer_id': 7,
      'customer_name': 'Aarav Patel',
      'customer_phone': '+91 98250 11234',
      'total_quantity': 2,
      'subtotal': 2000,
      'additional_charges': 100,
      'discount': 50,
      'final_total': 2050,
      'amount_paid': 500,
      'fulfilment_type': 'delivery',
      'delivery_address': 'Navrangpura, Ahmedabad',
      'delivery_place_label': 'Home Gate',
      'delivery_maps_url': 'https://www.google.com/maps?q=23.0225,72.5714',
      'requested_datetime': '2026-12-25T13:00:00Z',
      'payment_status': paymentStatus,
      'order_status': orderStatus,
      'order_source': 'WhatsApp',
      'created_at': '2026-12-22T09:00:00Z',
      'updated_at': '2026-12-22T09:15:00Z',
      'items': [
        {
          'product_code': 'GK-01',
          'product_name_snapshot': 'Chocolate Truffle',
          'selected_weight': '1 KG',
          'quantity': 2,
          'unit_price_snapshot': 1000,
          'line_total': 2000,
        },
      ],
      'template_history': [
        {
          'template_name': 'order_received',
          'action_label': 'Order Received',
          'status': 'read',
          'sent_at': '2026-12-22T09:00:00Z',
          'note': 'Initial confirmation',
        },
      ],
    };

void main() {
  group('ApiOrdersRepository & OrderRecord.fromJson', () {
    test('parses enriched orders and calls mutation endpoints with expected payloads',
        () async {
      final adapter = _StubHttpAdapter((options) async {
        if (options.method == 'GET' && options.path == '/api/v1/orders') {
          return _jsonResponse([_sampleOrderJson()]);
        }
        if (options.method == 'PATCH' &&
            options.path == '/api/v1/orders/101/status') {
          return _jsonResponse(_sampleOrderJson(orderStatus: 'CONFIRMED'));
        }
        if (options.method == 'PATCH' &&
            options.path == '/api/v1/orders/101/payment') {
          return _jsonResponse(_sampleOrderJson(paymentStatus: 'PAID'));
        }
        if (options.method == 'POST' &&
            options.path == '/api/v1/orders/101/modify') {
          return _jsonResponse(_sampleOrderJson());
        }
        if (options.method == 'POST' &&
            options.path == '/api/v1/orders/101/reschedule') {
          return _jsonResponse(_sampleOrderJson());
        }
        if (options.method == 'POST' &&
            options.path == '/api/v1/orders/101/pickup-reminder') {
          return _jsonResponse(_sampleOrderJson());
        }
        if (options.method == 'POST' &&
            options.path == '/api/v1/orders/101/cancel') {
          return _jsonResponse(_sampleOrderJson(orderStatus: 'CANCELLED'));
        }
        return _jsonResponse({'detail': 'Unexpected route'}, statusCode: 404);
      });

      final repo = ApiOrdersRepository(_makeTestApiClient(adapter));

      final orders = await repo.fetchOrders();
      expect(orders, hasLength(1));
      final order = orders.first;
      expect(order.id, 101);
      expect(order.orderNumber, 'BB-2001');
      expect(order.customerId, 7);
      expect(order.customerName, 'Aarav Patel');
      expect(order.fulfillmentType, OrderFulfillmentType.delivery);
      expect(order.paymentStatus, OrderPaymentStatus.pending);
      expect(order.orderStatus, OrdersStatus.pending);
      expect(order.additionalCharges, 100);
      expect(order.discount, 50);
      expect(order.finalTotal, 2050);
      expect(order.amountPaid, 500);
      expect(order.deliveryPlaceLabel, 'Home Gate');
      expect(order.items, hasLength(1));
      expect(order.items.first.name, 'Chocolate Truffle');
      expect(order.items.first.lineTotal, 2000);
      expect(order.templateHistory, hasLength(1));
      expect(order.templateHistory.first.templateName, 'order_received');

      final confirmed = await repo.updateOrderStatus(
        101,
        status: OrdersStatus.confirmed,
        reason: 'Verified slot',
      );
      expect(confirmed.orderStatus, OrdersStatus.confirmed);
      expect(adapter.requests.last.data, {
        'status': 'CONFIRMED',
        'reason': 'Verified slot',
      });

      final paid = await repo.updateOrderPayment(
        101,
        paymentStatus: OrderPaymentStatus.paid,
        sendReminder: false,
        note: 'UPI received',
      );
      expect(paid.paymentStatus, OrderPaymentStatus.paid);
      expect(adapter.requests.last.data, {
        'payment_status': 'PAID',
        'send_reminder': false,
        'note': 'UPI received',
      });

      await repo.modifyOrder(
        101,
        finalTotal: 2200,
        requestedDatetime: '2026-12-25T13:00:00Z',
        deliveryAddress: 'New Address',
        note: 'Add candles',
      );
      expect(adapter.requests.last.data, {
        'final_total': 2200.0,
        'requested_datetime': '2026-12-25T13:00:00Z',
        'delivery_address': 'New Address',
        'note': 'Add candles',
      });

      await repo.rescheduleOrder(
        101,
        requestedDatetime: '2026-12-26T10:00:00Z',
      );
      expect(adapter.requests.last.data, {
        'requested_datetime': '2026-12-26T10:00:00Z',
      });

      await repo.sendPickupReminder(101);
      expect(adapter.requests.last.path, '/api/v1/orders/101/pickup-reminder');

      final cancelled = await repo.cancelOrder(101, reason: 'Customer request');
      expect(cancelled.orderStatus, OrdersStatus.cancelled);
      expect(adapter.requests.last.data, {'reason': 'Customer request'});
    });

    test('maps FastAPI DioException detail into ApiException', () async {
      final adapter = _StubHttpAdapter((_) async {
        return _jsonResponse({'detail': 'Order cannot be modified'}, statusCode: 400);
      });
      final repo = ApiOrdersRepository(_makeTestApiClient(adapter));

      await expectLater(
        () => repo.fetchOrders(),
        throwsA(
          isA<ApiException>().having(
            (e) => e.message,
            'message',
            'Order cannot be modified',
          ),
        ),
      );
    });
  });

  group('ApiCustomersRepository & CustomerRecord.fromJson', () {
    test('parses customers with saved locations and order numbers', () async {
      final adapter = _StubHttpAdapter((options) async {
        expect(options.path, '/api/v1/customers');
        return _jsonResponse([
          {
            'id': 12,
            'whatsapp_number': '+91 98250 11234',
            'name': 'Aarav Patel',
            'address': 'Navrangpura',
            'email': 'aarav@example.com',
            'total_orders': 3,
            'active_orders': 1,
            'total_spent': 5400,
            'last_order_at': '2026-12-22T09:00:00Z',
            'last_active_at': '2026-12-22T09:30:00Z',
            'saved_locations': [
              {
                'label': 'Home',
                'maps_url': 'https://www.google.com/maps?q=23.02,72.57',
                'order_number': 'BB-2001',
              },
            ],
            'order_numbers': ['BB-2001', 'BB-1999', 'BB-1990'],
          },
        ]);
      });

      final repo = ApiCustomersRepository(_makeTestApiClient(adapter));
      final customers = await repo.fetchCustomers();

      expect(customers, hasLength(1));
      final c = customers.first;
      expect(c.id, 12);
      expect(c.customerKey, '+919825011234');
      expect(c.name, 'Aarav Patel');
      expect(c.totalOrders, 3);
      expect(c.completedOrActiveOrders, 1);
      expect(c.totalSpent, 5400);
      expect(c.savedLocations, hasLength(1));
      expect(c.savedLocations.first.label, 'Home');
      expect(c.orderNumbers, ['BB-2001', 'BB-1999', 'BB-1990']);
    });
  });

  group('ApiInquiriesRepository & InquiryRecord.fromJson', () {
    test('parses custom cake + support inquiries and posts actions', () async {
      final customJson = {
        'id': 5,
        'request_code': 'BB-CUSTOM-9911',
        'type': 'custom_cake',
        'status': 'QUOTE_PENDING',
        'customer_name': 'Riya Verma',
        'customer_phone': '+91 98255 77102',
        'summary': '2 KG Eggless Red Velvet',
        'created_at': '2026-12-22T08:00:00Z',
        'linked_order_number': null,
        'weight': '2 KG',
        'flavour': 'Red Velvet',
        'notes': 'Eggless floral design',
        'fulfilment_type': 'delivery',
        'required_date': '2026-12-25',
        'delivery_maps_url': 'https://www.google.com/maps?q=23.01,72.50',
        'image_urls': ['https://example.supabase.co/storage/v1/signed/cake.png'],
        'quoted_price': null,
        'issue_description': '',
        'human_handoff_active': false,
      };
      final supportJson = {
        'id': 9,
        'request_code': 'SUP-1099',
        'type': 'support',
        'status': 'OPEN',
        'customer_name': 'Rohan Joshi',
        'customer_phone': '+91 99044 23876',
        'summary': 'Change delivery note',
        'created_at': '2026-12-22T08:15:00Z',
        'linked_order_number': 'BB-2001',
        'image_urls': <String>[],
        'issue_description': 'Please call before gate 2.',
        'human_handoff_active': true,
      };

      final adapter = _StubHttpAdapter((options) async {
        if (options.method == 'GET' && options.path == '/api/v1/inquiries') {
          return _jsonResponse([customJson, supportJson]);
        }
        if (options.method == 'POST' &&
            options.path == '/api/v1/inquiries/custom-cakes/BB-CUSTOM-9911/quote') {
          return _jsonResponse({
            ...customJson,
            'status': 'AWAITING_CUSTOMER_APPROVAL',
            'quoted_price': 2800,
          });
        }
        if (options.method == 'POST' &&
            options.path == '/api/v1/inquiries/custom-cakes/BB-CUSTOM-9911/decline') {
          return _jsonResponse({
            ...customJson,
            'status': 'REJECTED',
          });
        }
        if (options.method == 'POST' &&
            options.path == '/api/v1/inquiries/support/9/resolve') {
          return _jsonResponse({
            ...supportJson,
            'status': 'RESOLVED',
            'human_handoff_active': false,
          });
        }
        return _jsonResponse({'detail': 'Not found'}, statusCode: 404);
      });

      final repo = ApiInquiriesRepository(_makeTestApiClient(adapter));

      final list = await repo.fetchInquiries();
      expect(list, hasLength(2));
      expect(list[0].isCustomCake, isTrue);
      expect(list[0].isEggless, isTrue);
      expect(list[0].imageUrls, hasLength(1));
      expect(list[0].totalPhotoCount, 1);
      expect(list[1].isCustomCake, isFalse);
      expect(list[1].humanHandoffActive, isTrue);

      final quoted = await repo.sendQuotation(
        'BB-CUSTOM-9911',
        quotedPrice: 2800,
        cakeSummary: '2 KG Eggless Red Velvet',
      );
      expect(quoted.status, InquiryStatus.awaitingApproval);
      expect(quoted.quotedPrice, 2800);

      final declined = await repo.declineCustomCake(
        'BB-CUSTOM-9911',
        reason: 'Fully booked',
      );
      expect(declined.status, InquiryStatus.declined);

      final resolved = await repo.resolveSupportTicket(
        9,
        resumeBot: true,
        note: 'Handled on call',
      );
      expect(resolved.status, InquiryStatus.resolved);
      expect(resolved.humanHandoffActive, isFalse);
    });
  });

  group('ApiDashboardOverviewRepository & DashboardOverviewData.fromJson', () {
    test('parses overview data including string & int color hexes', () async {
      final adapter = _StubHttpAdapter((options) async {
        expect(options.path, '/api/v1/dashboard/overview');
        expect(options.queryParameters['range'], 'weekly');
        return _jsonResponse({
          'pending_confirmations_count': 3,
          'orders_today_count': 8,
          'orders_today_delta_text': '+2 vs yesterday',
          'two_day_pickups_count': 4,
          'two_day_deliveries_count': 5,
          'monthly_revenue': 94500.5,
          'monthly_revenue_delta_text': '+12.1% vs last month',
          'pending_payments_amount': 6200,
          'open_inquiries_count': 2,
          'orders_series': [
            {'label': 'W1', 'orders': 18, 'revenue': 24000},
          ],
          'top_categories': [
            {
              'name': 'Chocolate',
              'orders': 12,
              'percentage': 40,
              'color_hex': '#542D17',
            },
            {
              'name': 'Birthday',
              'orders': 10,
              'percentage': 33.3,
              'color_hex': 0xFFFF8A00,
            },
          ],
          'pending_orders': [
            {
              'id': 'BB-2001',
              'customer_name': 'Aarav Patel',
              'phone': '+91 98250 11234',
              'cake_summary': 'Chocolate Truffle · 1 kg',
              'fulfilment_type': 'delivery',
              'scheduled_slot': 'Today, 6:30 PM',
              'amount': 1850,
              'received_ago': '5m ago',
            },
          ],
          'quick_alerts': [
            {
              'id': 'a1',
              'title': '2 inquiries waiting',
              'subtitle': 'Needs quote',
              'time_ago': '10m ago',
              'severity': 'urgent',
            },
          ],
          'upcoming_schedule': [
            {
              'day_label': 'Today',
              'pickups': 2,
              'deliveries': 3,
              'next_slot': 'Next: 5:00 PM Pickup',
            },
          ],
          'recent_orders': [
            {
              'id': 'BB-2001',
              'customer_name': 'Aarav Patel',
              'cake_name': 'Chocolate Truffle',
              'fulfilment_type': 'delivery',
              'order_status': 'COMPLETED',
              'payment_status': 'REFUNDED',
              'scheduled_date': 'Today, 6:30 PM',
              'amount': 1850,
            },
          ],
        });
      });

      final repo = ApiDashboardOverviewRepository(_makeTestApiClient(adapter));
      final data = await repo.fetchOverview(TimeRangeFilter.weekly);

      expect(data.isSampleData, isFalse);
      expect(data.pendingConfirmationsCount, 3);
      expect(data.ordersTodayCount, 8);
      expect(data.monthlyRevenue, 94500.5);
      expect(data.topCategories[0].colorHex, 0xFF542D17);
      expect(data.topCategories[1].colorHex, 0xFFFF8A00);
      expect(data.quickAlerts.first.severity, AlertSeverity.urgent);
      expect(data.recentOrders.first.orderStatus, OrderStatus.completed);
      expect(data.recentOrders.first.paymentStatus, PaymentStatus.refunded);
    });
  });
}
