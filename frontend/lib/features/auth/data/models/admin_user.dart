// FILE OVERVIEW:
// Plain Dart data models representing authentication and admin data returned by the FastAPI server.
// Each class has a `fromJson` factory constructor that safely turns raw JSON maps into typed Dart objects.
// Connects to: `auth_repository.dart`, `auth_provider.dart`, and `admin_portal_shell.dart`.

// WHAT: Holds details of an active 2-factor authentication (2FA) challenge.
// WHY: After password login succeeds, the server sends back a `challengeId` needed to finish step 2.
// INPUTS/STATE: `challengeId` (unique server lock ID), `email` (masked/target email), `expiresInSeconds` (default 600s = 10m).
// HOW: Created from backend JSON via `TwoFactorChallenge.fromJson(...)`.
class TwoFactorChallenge {
  const TwoFactorChallenge({
    required this.challengeId,
    required this.email,
    required this.expiresInSeconds,
  });

  final String challengeId;
  final String email;
  final int expiresInSeconds;

  // Converts raw JSON from `POST /api/v1/auth/2fa/start` into a typed `TwoFactorChallenge`.
  factory TwoFactorChallenge.fromJson(Map<String, dynamic> json) {
    return TwoFactorChallenge(
      challengeId: json['challenge_id']?.toString() ?? '',
      email: json['email']?.toString() ?? '',
      expiresInSeconds: (json['expires_in_seconds'] as num?)?.toInt() ?? 600,
    );
  }
}

// WHAT: Represents a logged-in BakeBridge administrator profile.
// WHY: Used to show the admin's name, email, role, and avatar initials in the sidebar and dashboard.
// INPUTS/STATE: `id`, `email`, `fullName`, `role`, `isActive`, optional `lastLoginAt`, and `createdAt`.
// HOW: Immutable data class parsed from FastAPI JSON via `AdminUser.fromJson(...)`.
class AdminUser {
  const AdminUser({
    required this.id,
    required this.email,
    required this.fullName,
    required this.role,
    required this.isActive,
    required this.createdAt,
    this.lastLoginAt,
  });

  final String id;
  final String email;
  final String fullName;
  final String role;
  final bool isActive;
  final DateTime? lastLoginAt;
  final DateTime createdAt;

  // Turns internal role codes like `'super_admin'` into clean display titles.
  String get displayRole {
    switch (role) {
      case 'super_admin':
        return 'Super Administrator';
      case 'admin':
      default:
        return 'Administrator';
    }
  }

  // Computes 1- or 2-letter uppercase initials (e.g. "Jane Doe" -> "JD") for the circular avatar.
  String get initials {
    final parts = fullName.trim().split(RegExp(r'\s+'));
    if (parts.isEmpty || parts.first.isEmpty) {
      return email.isNotEmpty ? email[0].toUpperCase() : 'A';
    }
    if (parts.length == 1) {
      return parts.first[0].toUpperCase();
    }
    return '${parts.first[0]}${parts.last[0]}'.toUpperCase();
  }

  // Converts raw backend JSON into a typed `AdminUser`, using safe defaults if optional fields are missing.
  factory AdminUser.fromJson(Map<String, dynamic> json) {
    return AdminUser(
      id: json['id']?.toString() ?? '',
      email: json['email']?.toString() ?? '',
      fullName: json['full_name']?.toString() ?? 'BakeBridge Admin',
      role: json['role']?.toString() ?? 'admin',
      isActive: json['is_active'] as bool? ?? true,
      lastLoginAt: json['last_login_at'] != null
          ? DateTime.tryParse(json['last_login_at'].toString())
          : null,
      createdAt: json['created_at'] != null
          ? (DateTime.tryParse(json['created_at'].toString()) ?? DateTime.now())
          : DateTime.now(),
    );
  }
}

// WHAT: Describes a single module card returned inside `DashboardSummary`.
// WHY: Represents upcoming or active admin modules sent by the backend summary API.
// INPUTS/STATE: `key`, `title`, `description`, `status` (defaults to `'coming_soon'`).
// HOW: Parsed from JSON array items via `DashboardModulePlaceholder.fromJson`.
class DashboardModulePlaceholder {
  const DashboardModulePlaceholder({
    required this.key,
    required this.title,
    required this.description,
    required this.status,
  });

  final String key;
  final String title;
  final String description;
  final String status;

  factory DashboardModulePlaceholder.fromJson(Map<String, dynamic> json) {
    return DashboardModulePlaceholder(
      key: json['key']?.toString() ?? '',
      title: json['title']?.toString() ?? '',
      description: json['description']?.toString() ?? '',
      status: json['status']?.toString() ?? 'coming_soon',
    );
  }
}

// WHAT: Top-level response object for `GET /api/v1/dashboard/summary`.
// WHY: Bundles the admin user info, environment label, welcome message, and list of modules.
// INPUTS/STATE: `admin`, `environment`, `message`, `modules`.
// HOW: Parsed from JSON, filtering `modules` to valid Maps and converting each item.
class DashboardSummary {
  const DashboardSummary({
    required this.admin,
    required this.environment,
    required this.message,
    required this.modules,
  });

  final AdminUser admin;
  final String environment;
  final String message;
  final List<DashboardModulePlaceholder> modules;

  factory DashboardSummary.fromJson(Map<String, dynamic> json) {
    final rawModules = json['modules'] as List<dynamic>? ?? const [];
    return DashboardSummary(
      admin: AdminUser.fromJson(json['admin'] as Map<String, dynamic>),
      environment: json['environment']?.toString() ?? 'production',
      message: json['message']?.toString() ?? '',
      modules: rawModules
          .whereType<Map<String, dynamic>>()
          .map(DashboardModulePlaceholder.fromJson)
          .toList(),
    );
  }
}
