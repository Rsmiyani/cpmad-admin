// FILE OVERVIEW:
// The `/forgot-password` screen where an administrator enters their email address
// to receive a secure Supabase password-reset link.
// Connects to: `app_router.dart` (`/forgot-password`) and `auth_provider.dart`.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:bakebridge_admin/core/theme/app_theme.dart';
import 'package:bakebridge_admin/features/auth/presentation/providers/auth_provider.dart';
import 'package:bakebridge_admin/features/auth/presentation/widgets/bakebridge_logo.dart';

// WHAT: Page allowing admins to request a password-reset email.
// WHY: Gives locked-out admins a safe self-service recovery flow.
// INPUTS/STATE: Watches `authControllerProvider` for loading/banner state; local form/email state.
class ForgotPasswordPage extends ConsumerStatefulWidget {
  const ForgotPasswordPage({super.key});

  @override
  ConsumerState<ForgotPasswordPage> createState() => _ForgotPasswordPageState();
}

// State class managing the email form, validation flag, and email regex pattern.
class _ForgotPasswordPageState extends ConsumerState<ForgotPasswordPage> {
  // Connects to the `Form` widget so we can validate email input before sending.
  final _formKey = GlobalKey<FormState>();
  // Reads the administrator's typed email address.
  final _emailController = TextEditingController();
  // Keeps error messages hidden until the user taps "Send Reset Link" once.
  bool _hasSubmitted = false;

  // Regular expression checking basic valid email format like `name@domain.com`.
  static final RegExp _emailRegex = RegExp(
    r'^[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}$',
  );

  // Frees the text controller when leaving the page to prevent memory leaks.
  @override
  void dispose() {
    _emailController.dispose();
    super.dispose();
  }

  // WHAT: Validates the email format and triggers `sendPasswordReset` on `AuthController`.
  // WHY: Prevents wasted network calls on empty or malformed email addresses.
  Future<void> _submit() async {
    setState(() {
      _hasSubmitted = true;
    });
    if (!(_formKey.currentState?.validate() ?? false)) return;

    await ref
        .read(authControllerProvider.notifier)
        .sendPasswordReset(_emailController.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    // `ref.watch` rebuilds this screen when loading state or error/info banners change.
    final authState = ref.watch(authControllerProvider);
    final textTheme = Theme.of(context).textTheme;

    return Scaffold(
      backgroundColor: BakeBridgeColors.background,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 32),
            child: Container(
              constraints: const BoxConstraints(maxWidth: 440),
              padding: const EdgeInsets.all(36),
              decoration: BoxDecoration(
                color: BakeBridgeColors.card,
                borderRadius: BorderRadius.circular(BakeBridgeTheme.radius),
                border: Border.all(color: BakeBridgeColors.border),
                boxShadow: BakeBridgeTheme.softShadow,
              ),
              // `Form` groups email validation under `_formKey`.
              child: Form(
                key: _formKey,
                autovalidateMode: _hasSubmitted
                    ? AutovalidateMode.onUserInteraction
                    : AutovalidateMode.disabled,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Center(child: BakeBridgeLogo(height: 76)),
                    const SizedBox(height: 24),
                    Text(
                      'Forgot Password',
                      textAlign: TextAlign.center,
                      style: textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w800,
                        color: BakeBridgeColors.text,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Enter your administrator email address and we will send you a secure password reset link.',
                      textAlign: TextAlign.center,
                      style: textTheme.bodyMedium?.copyWith(
                        color: BakeBridgeColors.textMuted,
                        height: 1.45,
                      ),
                    ),
                    const SizedBox(height: 24),

                    // Show red error banner if sending failed.
                    if (authState.errorMessage != null) ...[
                      _MessageCard(
                        message: authState.errorMessage!,
                        isError: true,
                      ),
                      const SizedBox(height: 16),
                    ],

                    // Show green confirmation banner after requesting the reset email.
                    if (authState.infoMessage != null) ...[
                      _MessageCard(
                        message: authState.infoMessage!,
                        isError: false,
                      ),
                      const SizedBox(height: 16),
                    ],

                    Text(
                      'Administrator Email',
                      style: textTheme.labelLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: BakeBridgeColors.text,
                      ),
                    ),
                    const SizedBox(height: 8),
                    // Administrator email input box with keyboard email layout and Enter-to-submit.
                    TextFormField(
                      key: const Key('forgot_email_field'),
                      controller: _emailController,
                      enabled: !authState.isBusy,
                      keyboardType: TextInputType.emailAddress,
                      textInputAction: TextInputAction.done,
                      onFieldSubmitted: (_) => _submit(),
                      decoration: const InputDecoration(
                        hintText: 'admin@bakebridge.shop',
                        prefixIcon: Icon(
                          Icons.mail_outline_rounded,
                          color: BakeBridgeColors.textMuted,
                          size: 20,
                        ),
                      ),
                      validator: (value) {
                        final trimmed = value?.trim() ?? '';
                        if (trimmed.isEmpty) {
                          return 'Please enter your email address.';
                        }
                        if (!_emailRegex.hasMatch(trimmed)) {
                          return 'Please enter a valid email address.';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 24),
                    // Primary action button — disabled with spinner while email request is running.
                    ElevatedButton(
                      key: const Key('send_reset_link_button'),
                      onPressed: authState.isBusy ? null : _submit,
                      child: authState.isBusy
                          ? const SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.5,
                                color: Colors.white,
                              ),
                            )
                          : const Text('Send Reset Link'),
                    ),
                    const SizedBox(height: 16),
                    // Clears old banners and navigates back to `/login`.
                    Center(
                      child: TextButton.icon(
                        key: const Key('back_to_login_button'),
                        onPressed: authState.isBusy
                            ? null
                            : () {
                                ref
                                    .read(authControllerProvider.notifier)
                                    .clearMessages();
                                context.go('/login');
                              },
                        icon: const Icon(Icons.arrow_back_rounded, size: 17),
                        label: const Text('Back to Sign In'),
                        style: TextButton.styleFrom(
                          foregroundColor: BakeBridgeColors.textMuted,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// WHAT: Colored alert card used to show success (green) or error (red) messages on Forgot Password.
// INPUTS/STATE: `message` (display text) and `isError` (selects red vs green colors & icon).
class _MessageCard extends StatelessWidget {
  const _MessageCard({required this.message, required this.isError});

  final String message;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    final bgColor =
        isError ? BakeBridgeColors.errorSoft : BakeBridgeColors.successSoft;
    final fgColor = isError ? BakeBridgeColors.error : BakeBridgeColors.success;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(BakeBridgeTheme.radius),
        border: Border.all(color: fgColor.withValues(alpha: 0.28)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            isError ? Icons.error_outline_rounded : Icons.mark_email_read_outlined,
            size: 20,
            color: fgColor,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: fgColor,
                    fontWeight: FontWeight.w600,
                    height: 1.4,
                  ),
            ),
          ),
        ],
      ),
    );
  }
}
