// FILE OVERVIEW:
// This is the starting point (entry point) of the entire BakeBridge Admin Flutter app.
// When you open the website or run the app, Flutter runs `main()` here first.
// It sets up clean web URLs, connects to Supabase (our login/auth service),
// turns on Riverpod state management (`ProviderScope`), and displays the app
// using our theme (`app_theme.dart`) and page router (`app_router.dart`).

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_web_plugins/url_strategy.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:bakebridge_admin/core/config/app_config.dart';
import 'package:bakebridge_admin/core/router/app_router.dart';
import 'package:bakebridge_admin/core/theme/app_theme.dart';

// WHAT: The main startup function where the app begins running.
// WHY: We must initialize Flutter, clean URLs, and Supabase BEFORE drawing the first screen.
// INPUTS/STATE: None. Uses `AppConfig` to check if Supabase keys were provided.
// HOW (step-by-step):
//   1. `async` + `Future<void>` means this function can wait for slow setup steps (`await`).
//   2. Ensure Flutter's engine is ready.
//   3. Remove the `#` symbol from web browser URLs (so `/login` instead of `/#/login`).
//   4. Connect to Supabase if configured.
//   5. Start the app wrapped in `ProviderScope` so Riverpod providers work everywhere.
Future<void> main() async {
  // Makes sure Flutter's internal bindings are ready before calling plugins or async setup.
  WidgetsFlutterBinding.ensureInitialized();
  // Enables clean browser URLs like `/dashboard` instead of hash URLs like `/#/dashboard`.
  usePathUrlStrategy();

  // Only try to connect to Supabase if SUPABASE_URL and SUPABASE_ANON_KEY were provided.
  if (AppConfig.isSupabaseConfigured) {
    // `await` pauses startup here until Supabase finishes initializing.
    await Supabase.initialize(
      // Project URL from AppConfig (points to our Supabase backend).
      url: AppConfig.supabaseUrl,
      // Public "anon/publishable" key safe to use in the frontend app.
      publishableKey: AppConfig.supabaseAnonKey,
      // Auth settings for keeping admin sessions secure and active.
      authOptions: const FlutterAuthClientOptions(
        // PKCE is a safer login/recovery flow designed for web and mobile apps.
        authFlowType: AuthFlowType.pkce,
        // Automatically renew the login token before it expires so admins stay signed in.
        autoRefreshToken: true,
      ),
    );
  }

  // Starts rendering our UI. `ProviderScope` creates the shared storage container
  // that lets every Riverpod provider in the app work and share state.
  runApp(const ProviderScope(child: BakeBridgeAdminApp()));
}

// WHAT: The root widget that wraps the whole BakeBridge Admin portal.
// WHY: Flutter needs a top-level widget to hold the app title, visual theme, and navigation router.
// INPUTS/STATE: Reads `appRouterProvider` via `WidgetRef ref` (because it extends `ConsumerWidget`).
// HOW: Watches the router provider and passes it into `MaterialApp.router`.
class BakeBridgeAdminApp extends ConsumerWidget {
  const BakeBridgeAdminApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // `ref.watch` listens to `appRouterProvider` so this widget gets the configured GoRouter
    // and rebuilds if the router instance ever changes.
    final router = ref.watch(appRouterProvider);

    // `MaterialApp.router` is the top-level Material Design shell controlled by GoRouter.
    return MaterialApp.router(
      // Title shown in the browser tab or app switcher.
      title: 'BakeBridge Admin',
      // Hides the red "DEBUG" ribbon in the top-right corner during development.
      debugShowCheckedModeBanner: false,
      // Applies our warm cream-and-orange BakeBridge colors, fonts, and button styles globally.
      theme: BakeBridgeTheme.light(),
      // Connects GoRouter so URL changes and auth redirects decide which page is shown.
      routerConfig: router,
    );
  }
}
