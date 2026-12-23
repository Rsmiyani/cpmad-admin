// FILE OVERVIEW:
// Collection of shared helper tools for talking to the API and cleaning JSON data.
// Converts messy server errors into readable messages, safely parses numbers/colors/lists
// from JSON so the app doesn't crash on unexpected types, and formats dates/times for display.
// Connects to: used by feature repositories and data models across orders, customers, and inquiries.

import 'package:dio/dio.dart';

// WHAT: Custom error object carrying a clean human-readable message and optional HTTP status code.
// WHY: Lets UI screens show friendly text instead of ugly raw exception traces.
// INPUTS/STATE: `message` (text shown to the user), `statusCode` (optional HTTP code like 404/500).
// HOW: Overrides `toString()` to return just `message`.
/// User-facing exception thrown by API repositories when a request fails.
class ApiException implements Exception {
  const ApiException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  // Returns only the readable message whenever this exception is converted to text.
  @override
  String toString() => message;
}

// WHAT: Translates a low-level `DioException` into our clean `ApiException`.
// WHY: Backend errors come in different shapes (nested JSON, plain text, timeouts); this handles all of them.
// INPUTS/STATE: `error` (from Dio), `fallback` (default message if no detail is found).
// HOW:
//   1. Check if the server JSON has `detail.message`, string `detail`, or `message`.
//   2. Check if it was a timeout or network connection problem.
//   3. Otherwise attach the HTTP status code or return `fallback`.
/// Converts a [DioException] into a clear user-facing [ApiException].
ApiException mapApiDioError(
  DioException error, {
  String fallback = 'Request failed. Please try again.',
}) {
  final data = error.response?.data;
  final statusCode = error.response?.statusCode;

  // Inspect JSON body if the server sent back a Map (key-value object).
  if (data is Map<String, dynamic>) {
    final detail = data['detail'];
    // FastAPI structured error: `{ "detail": { "code": "...", "message": "..." } }`.
    if (detail is Map<String, dynamic> && detail['message'] != null) {
      return ApiException(
        detail['message'].toString(),
        statusCode: statusCode,
      );
    }
    // Simple FastAPI error: `{ "detail": "Some error text" }`.
    if (detail is String && detail.trim().isNotEmpty) {
      return ApiException(detail.trim(), statusCode: statusCode);
    }
    // Alternative error format: `{ "message": "Some error text" }`.
    if (data['message'] is String && (data['message'] as String).isNotEmpty) {
      return ApiException(
        (data['message'] as String).trim(),
        statusCode: statusCode,
      );
    }
  }

  // Handle network issues where the server couldn't be reached at all.
  if (error.type == DioExceptionType.connectionTimeout ||
      error.type == DioExceptionType.sendTimeout ||
      error.type == DioExceptionType.receiveTimeout ||
      error.type == DioExceptionType.connectionError) {
    return const ApiException(
      'Unable to reach the BakeBridge API server. Please check your connection and try again.',
    );
  }

  // If the server responded with an HTTP code (e.g., 500), include it for debugging.
  if (statusCode != null) {
    return ApiException(
      '$fallback (HTTP $statusCode)',
      statusCode: statusCode,
    );
  }
  return ApiException(fallback);
}

// WHAT: Safely converts any JSON value (int, double, string, null) into a `double`.
// WHY: Prevents type-cast crashes if a backend sends `"120.5"` or `120` instead of `120.5`.
// INPUTS/STATE: `value` (raw JSON value), `fallback` (default if missing/invalid, defaults to 0).
// HOW: Returns fallback for null, converts any `num` directly, or tries parsing text.
double parseJsonDouble(dynamic value, {double fallback = 0}) {
  if (value == null) return fallback;
  if (value is num) return value.toDouble();
  return double.tryParse(value.toString().trim()) ?? fallback;
}

// WHAT: Safely converts any JSON value into a nullable `double?`.
// WHY: Useful for optional prices/weights where "not set" (`null`) is different from `0`.
// INPUTS/STATE: `value` (raw JSON value).
// HOW: Returns `null` for null or empty strings; otherwise converts number or parses text.
double? parseJsonNullableDouble(dynamic value) {
  if (value == null) return null;
  if (value is num) return value.toDouble();
  final raw = value.toString().trim();
  if (raw.isEmpty) return null;
  return double.tryParse(raw);
}

// WHAT: Safely converts any JSON value into a whole number (`int`).
// WHY: Protects counts/quantities from crashing if JSON sends a string like `"5"` or decimal `5.0`.
// INPUTS/STATE: `value` (raw JSON value), `fallback` (default 0).
// HOW: Returns int directly, rounds any `num`, or parses text as int/rounded double.
int parseJsonInt(dynamic value, {int fallback = 0}) {
  if (value == null) return fallback;
  if (value is int) return value;
  if (value is num) return value.round();
  return int.tryParse(value.toString().trim()) ??
      double.tryParse(value.toString().trim())?.round() ??
      fallback;
}

// WHAT: Converts color values from JSON (like `"#FF8A00"`, `"0xFFFF8A00"`, or integer) into Flutter ARGB int.
// WHY: Flutter `Color(...)` expects a 32-bit integer including alpha opacity (`0xFF......`).
// INPUTS/STATE: `value` (raw JSON color), `fallback` (BakeBridge orange `0xFFFF8A00`).
// HOW: Handles ints, `#RRGGBB`, `0x...`, decimal strings, and plain hex; adds `0xFF000000` (100% opaque) when alpha is missing.
int parseJsonColorHex(dynamic value, {int fallback = 0xFFFF8A00}) {
  if (value == null) return fallback;
  if (value is int) {
    // Bitwise OR with `0xFF000000` sets opacity to fully visible if only RGB was supplied.
    return value <= 0xFFFFFF ? (0xFF000000 | value) : value;
  }
  final raw = value.toString().trim();
  if (raw.isEmpty) return fallback;
  // Format like `"#FF8A00"`.
  if (raw.startsWith('#')) {
    final hex = raw.substring(1);
    final parsed = int.tryParse(hex, radix: 16);
    if (parsed == null) return fallback;
    return hex.length <= 6 ? (0xFF000000 | parsed) : parsed;
  }
  // Format like `"0xFFFF8A00"` or `"0xFF8A00"`.
  if (raw.startsWith('0x') || raw.startsWith('0X')) {
    final parsed = int.tryParse(raw.substring(2), radix: 16);
    if (parsed == null) return fallback;
    return parsed <= 0xFFFFFF ? (0xFF000000 | parsed) : parsed;
  }
  // Plain decimal integer string.
  final parsedInt = int.tryParse(raw);
  if (parsedInt != null) {
    return parsedInt <= 0xFFFFFF ? (0xFF000000 | parsedInt) : parsedInt;
  }
  // Plain hex string without `#` or `0x`.
  final parsedHex = int.tryParse(raw, radix: 16);
  if (parsedHex != null) {
    return raw.length <= 6 ? (0xFF000000 | parsedHex) : parsedHex;
  }
  return fallback;
}

// Short English month names indexed 0 (Jan) through 11 (Dec).
const _monthNames = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

// WHAT: Formats a `DateTime`'s clock time into readable 12-hour format (e.g. `"2:05 PM"`).
// WHY: Easier for bakery admins to read than 24-hour time like `"14:05"`.
// INPUTS/STATE: `dt` (DateTime).
// HOW: Converts hour 0->12 and >12->hour-12, pads minutes with a leading zero, appends AM/PM.
String _formatTime12h(DateTime dt) {
  final hour12 = dt.hour == 0 ? 12 : (dt.hour > 12 ? dt.hour - 12 : dt.hour);
  final minute = dt.minute.toString().padLeft(2, '0');
  final period = dt.hour >= 12 ? 'PM' : 'AM';
  return '$hour12:$minute $period';
}

// WHAT: Turns a date into `"Today"`, `"Tomorrow"`, `"Yesterday"`, or `"22 Dec"`.
// WHY: Friendly date labels help admins quickly spot urgent cake orders.
// INPUTS/STATE: `dt` (target date), `now` (reference current date).
// HOW: Compares calendar days (ignoring hours/minutes) using `.difference(...).inDays`.
String _formatDayLabel(DateTime dt, DateTime now) {
  final local = dt.toLocal();
  final today = DateTime(now.year, now.month, now.day);
  final target = DateTime(local.year, local.month, local.day);
  final diff = target.difference(today).inDays;
  if (diff == 0) return 'Today';
  if (diff == 1) return 'Tomorrow';
  if (diff == -1) return 'Yesterday';
  return '${local.day} ${_monthNames[local.month - 1]}';
}

// WHAT: Converts a backend ISO timestamp string into `"22 Dec, 2:14 PM"`.
// WHY: Databases send UTC ISO strings that look technical to users; this makes them readable in local time.
// INPUTS/STATE: `value` (ISO string or dynamic), `fallback` (`'—'` if empty).
// HOW: Tries `DateTime.tryParse`; if it's already human text, returns it unchanged; otherwise formats it.
/// Formats an ISO-8601 timestamp like `"2026-12-22T14:14:00Z"` as `"22 Dec, 2:14 PM"`.
/// Returns already-formatted non-ISO strings untouched.
String formatIsoDateTime(dynamic value, {String fallback = '—'}) {
  if (value == null) return fallback;
  final raw = value.toString().trim();
  if (raw.isEmpty) return fallback;
  final parsed = DateTime.tryParse(raw);
  if (parsed == null) return raw;
  final local = parsed.toLocal();
  return '${local.day} ${_monthNames[local.month - 1]}, ${_formatTime12h(local)}';
}

// WHAT: Converts a timestamp into short "how long ago" text like `"Just now"`, `"8m ago"`, or `"2d ago"`.
// WHY: Great for notifications, recent inquiries, and activity feeds.
// INPUTS/STATE: `value` (ISO string), optional `now` (useful for tests), `fallback`.
// HOW: Subtracts timestamp from `now` and picks the best unit (future -> day+time, <60s, mins, hours, days, date).
/// Formats an ISO-8601 timestamp into a concise relative string like `"8m ago"`.
String formatIsoRelative(dynamic value, {DateTime? now, String fallback = '—'}) {
  if (value == null) return fallback;
  final raw = value.toString().trim();
  if (raw.isEmpty) return fallback;
  final parsed = DateTime.tryParse(raw);
  if (parsed == null) return raw;
  final local = parsed.toLocal();
  final ref = (now ?? DateTime.now()).toLocal();
  final diff = ref.difference(local);
  // If the timestamp is in the future, show the day and time instead of a negative "ago".
  if (diff.isNegative) {
    return '${_formatDayLabel(local, ref)}, ${_formatTime12h(local)}';
  }
  if (diff.inSeconds < 60) return 'Just now';
  if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
  if (diff.inHours < 24) return '${diff.inHours}h ago';
  if (diff.inDays == 1) return 'Yesterday';
  if (diff.inDays < 7) return '${diff.inDays}d ago';
  return '${local.day} ${_monthNames[local.month - 1]}';
}

// WHAT: Splits a timestamp (or `"Date · Slot"` text) into a 2-item pair `(scheduledDate, scheduledSlot)`.
// WHY: Order cards display the pickup date and time slot separately.
// INPUTS/STATE: `value` (ISO string or pre-formatted string), optional `now`.
// HOW: If it parses as ISO, returns `(dayLabel, 12hTime)`. Otherwise splits on `·` or `,`.
/// Splits an ISO-8601 datetime into `(scheduledDate, scheduledSlot)`.
(String, String) parseIsoDateAndSlot(dynamic value, {DateTime? now}) {
  if (value == null) return ('TBD', 'Not set');
  final raw = value.toString().trim();
  if (raw.isEmpty) return ('TBD', 'Not set');
  final parsed = DateTime.tryParse(raw);
  // If it is not a machine-readable ISO date, try splitting readable text like `"24 Dec · 4 PM"`.
  if (parsed == null) {
    final dotParts = raw.split('·').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    if (dotParts.length >= 2) {
      return (dotParts[0], dotParts.sublist(1).join(' · '));
    }
    final commaParts = raw.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    if (commaParts.length >= 2) {
      return (commaParts[0], commaParts.sublist(1).join(', '));
    }
    return (raw, 'Scheduled');
  }
  // Valid ISO date: convert to local timezone and return friendly day + clock time.
  final local = parsed.toLocal();
  final dateLabel = _formatDayLabel(local, (now ?? DateTime.now()).toLocal());
  return (dateLabel, _formatTime12h(local));
}

// WHAT: Converts admin-typed date and time slot text back into a UTC ISO-8601 string for the API.
// WHY: Forms let admins type friendly dates like `"Tomorrow"` and `"4:30 PM"`, while the backend prefers ISO format.
// INPUTS/STATE: `scheduledDate`, `scheduledSlot`, optional `fallbackIso`.
// HOW:
//   1. If `scheduledDate` is already ISO, return it in UTC.
//   2. Understand `"today"`, `"tomorrow"`, or `"25 Dec"`.
//   3. Parse time like `"4:30 pm"` into 24-hour clock hours/minutes.
//   4. Combine date + time into UTC ISO; if unparseable, join them with ` · `.
/// Converts a user-entered date & slot into an ISO-8601 string when possible,
/// otherwise returns the trimmed combined string.
String buildRequestedDateTimePayload({
  required String scheduledDate,
  required String scheduledSlot,
  String? fallbackIso,
}) {
  final dateText = scheduledDate.trim();
  final slotText = scheduledSlot.trim();

  // Direct ISO string entered by user
  final directDate = DateTime.tryParse(dateText);
  if (directDate != null) {
    return directDate.toUtc().toIso8601String();
  }

  final now = DateTime.now();
  DateTime? baseDate;
  final lowerDate = dateText.toLowerCase();
  if (lowerDate == 'today') {
    baseDate = DateTime(now.year, now.month, now.day);
  } else if (lowerDate == 'tomorrow') {
    baseDate = DateTime(now.year, now.month, now.day + 1);
  } else {
    // Regex matches a day number followed by a 3+ letter month name (e.g., "25 Dec").
    final match = RegExp(r'^(\d{1,2})\s+([A-Za-z]{3,})').firstMatch(dateText);
    if (match != null) {
      final day = int.tryParse(match.group(1)!);
      final monStr = match.group(2)!.substring(0, 3).toLowerCase();
      final monIdx = _monthNames.indexWhere((m) => m.toLowerCase() == monStr);
      if (day != null && monIdx >= 0) {
        baseDate = DateTime(now.year, monIdx + 1, day);
      }
    }
  }

  // If we understood the date, try extracting hour, minute, and AM/PM from the slot text.
  if (baseDate != null) {
    final timeMatch =
        RegExp(r'(\d{1,2})(?::(\d{2}))?\s*(am|pm)?', caseSensitive: false)
            .firstMatch(slotText);
    // Default to 12:00 PM if no time was matched.
    var hour = 12;
    var minute = 0;
    if (timeMatch != null) {
      hour = int.tryParse(timeMatch.group(1)!) ?? 12;
      minute = int.tryParse(timeMatch.group(2) ?? '0') ?? 0;
      final period = timeMatch.group(3)?.toLowerCase();
      // Convert 12-hour clock to 24-hour clock (e.g. 2 PM -> 14, 12 AM -> 0).
      if (period == 'pm' && hour < 12) hour += 12;
      if (period == 'am' && hour == 12) hour = 0;
    }
    return DateTime(baseDate.year, baseDate.month, baseDate.day, hour, minute)
        .toUtc()
        .toIso8601String();
  }

  // Could not parse as a date: keep original fallback or combine text cleanly.
  if (slotText.isEmpty) return fallbackIso ?? dateText;
  return '$dateText · $slotText';
}

// WHAT: Safely converts a JSON list into `List<Map<String, dynamic>>`.
// WHY: Prevents crashes if a field is null, not a list, or contains non-object items.
// INPUTS/STATE: `value` (raw JSON value).
// HOW: Returns empty list if not a List; otherwise keeps only Map entries and copies them safely.
List<Map<String, dynamic>> parseJsonMapList(dynamic value) {
  if (value is! List) return const [];
  return value
      .whereType<Map>()
      .map((item) => Map<String, dynamic>.from(item))
      .toList();
}

// WHAT: Safely converts a JSON list into `List<String>`, skipping nulls and blank strings.
// WHY: Useful for tags, photo URLs, or notes arrays coming from the API.
// INPUTS/STATE: `value` (raw JSON value).
// HOW: Filters out nulls, converts items to strings, and removes empty/whitespace-only entries.
List<String> parseJsonStringList(dynamic value) {
  if (value is! List) return const [];
  return value
      .where((item) => item != null)
      .map((item) => item.toString())
      .where((s) => s.trim().isNotEmpty)
      .toList();
}
