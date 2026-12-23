// FILE OVERVIEW:
// Central settings file that stores environment variables and fixed URLs for the app.
// Values like the Supabase URL, Supabase key, and backend API address are read here
// at build time using `--dart-define=...`.
// Connects to: `main.dart` (Supabase init), `api_client.dart` (API base URL),
// `auth_provider.dart` (config checks & reset redirect URL), and `login_form_section.dart`.

// WHAT: A container class holding all app-wide configuration constants and helper getters.
// WHY: Keeping URLs and environment keys in one place avoids hardcoding them across many files.
// INPUTS/STATE: Reads compile-time values passed via `--dart-define` (no mutable state).
// HOW: Uses `static const` fields and `static get` computed properties so you call `AppConfig.apiBaseUrl` directly.
class AppConfig {
  // Private constructor (`_`) prevents anyone from creating an `AppConfig()` object;
  // it is only meant to be used through its static members.
  const AppConfig._();

  // Supabase project URL passed at build time via `--dart-define=SUPABASE_URL=...`.
  static const String supabaseUrl = String.fromEnvironment(
    'SUPABASE_URL',
    defaultValue: '',
  );

  // Supabase public anonymous key passed at build time via `--dart-define=SUPABASE_ANON_KEY=...`.
  static const String supabaseAnonKey = String.fromEnvironment(
    'SUPABASE_ANON_KEY',
    defaultValue: '',
  );

  // Base address of our FastAPI backend server. Defaults to local dev server if not provided.
  static const String apiBaseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'http://localhost:8000',
  );

  // Optional web origin (e.g. https://admin.bakebridge.shop) used to build password-reset links.
  static const String appOrigin = String.fromEnvironment(
    'APP_ORIGIN',
    defaultValue: '',
  );

  // Public customer-facing BakeBridge website opened by the "Back to Website" link on login.
  static const String publicWebsiteUrl = 'https://www.bakebridge.shop/';

  // WHAT: Quick check to tell if both Supabase settings were filled in.
  // WHY: Prevents the app from crashing if someone runs it without `--dart-define` keys.
  // INPUTS/STATE: Uses `supabaseUrl` and `supabaseAnonKey`.
  // HOW: Trims spaces and returns `true` only when both strings are non-empty.
  static bool get isSupabaseConfigured =>
      supabaseUrl.trim().isNotEmpty && supabaseAnonKey.trim().isNotEmpty;

  // WHAT: Builds the full URL where Supabase should send an admin after clicking a password-reset email link.
  // WHY: Reset links must return the user to our `/reset-password` screen on the right host (local or production).
  // INPUTS/STATE: Checks `appOrigin` first, then the browser's current address (`Uri.base`).
  // HOW:
  //   1. If `APP_ORIGIN` is set, remove trailing `/` slashes and append `/reset-password`.
  //   2. Otherwise, if running in a browser with a scheme and host, use `Uri.base.origin`.
  //   3. Otherwise, fall back to the production admin domain.
  static String get resetPasswordRedirectUrl {
    // Priority 1: Use explicit APP_ORIGIN if provided at build time.
    if (appOrigin.trim().isNotEmpty) {
      // Regex `/+$` strips one or more trailing slashes so we never get `//reset-password`.
      return '${appOrigin.trim().replaceAll(RegExp(r'/+$'), '')}/reset-password';
    }
    // Priority 2: Detect the current browser origin (works automatically on localhost or staging).
    final base = Uri.base;
    if (base.hasScheme && base.host.isNotEmpty) {
      return '${base.origin}/reset-password';
    }
    // Priority 3: Safe production fallback URL.
    return 'https://admin.bakebridge.shop/reset-password';
  }
}
