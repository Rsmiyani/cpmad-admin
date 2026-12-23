// FILE OVERVIEW:
// The `/reset-password` screen reached when an admin clicks the reset link from their email.
// If the recovery link is missing/expired, it shows an "Expired" screen with a button to request a new link.
// If valid, it shows New Password + Confirm Password inputs with show/hide eye buttons and validation.
// Connects to: `app_router.dart` (`/reset-password`) and `auth_provider.dart`.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:bakebridge_admin/core/theme/app_theme.dart';
import 'package:bakebridge_admin/features/auth/presentation/providers/auth_provider.dart';
import 'package:bakebridge_admin/features/auth/presentation/widgets/bakebridge_logo.dart';

// WHAT: Page where admins set a brand-new password after clicking their email reset link.
// WHY: Completes the password recovery flow securely before returning to `/login`.
// INPUTS/STATE: Watches `authControllerProvider` and checks if a valid recovery session exists.
class ResetPasswordPage extends ConsumerStatefulWidget {
  const ResetPasswordPage({super.key});

  @override
  ConsumerState<ResetPasswordPage> createState() => _ResetPasswordPageState();
}

// State class holding the form key, two password controllers, visibility toggles, and validation flag.
class _ResetPasswordPageState extends ConsumerState<ResetPasswordPage> {
  // Coordinates validation of both password fields together.
  final _formKey = GlobalKey<FormState>();
  // Reads the new password input.
  final _passwordController = TextEditingController();
  // Reads the confirmation password input.
  final _confirmController = TextEditingController();
  // When true, dots hide the typed password characters.
  bool _obscurePassword = true;
  bool _obscureConfirm = true;
  // Delays live error validation until after the user presses Update Password once.
  bool _hasSubmitted = false;

  // Frees both text controllers when leaving the screen to avoid memory leaks.
  @override
  void dispose() {
    _passwordController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  // WHAT: Validates both password fields, calls `completePasswordReset`, and returns to `/login` on success.
  // INPUTS/STATE: Reads `_formKey` and `_passwordController.text`.
  // HOW: Checks `mounted` after `await` before calling `context.go('/login')` so we never navigate a dead widget.
  Future<void> _submit() async {
    setState(() {
      _hasSubmitted = true;
    });
    if (!(_formKey.currentState?.validate() ?? false)) return;

    final updated = await ref
        .read(authControllerProvider.notifier)
        .completePasswordReset(_passwordController.text);
    if (updated && mounted) {
      context.go('/login');
    }
  }

  @override
  Widget build(BuildContext context) {
    // `ref.watch` listens to auth state updates (busy spinner, error banner, recovery status).
    final authState = ref.watch(authControllerProvider);
    // Verify the user actually came from a valid recovery link (either status or active Supabase session).
    final hasRecoverySession =
        authState.status == AuthStatus.passwordRecovery ||
            ref.read(authRepositoryProvider).hasCurrentSession;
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
              // Branch 1: No valid recovery session -> show "Reset Link Expired" message.
              child: !hasRecoverySession
                  ? Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Center(child: BakeBridgeLogo(height: 76)),
                        const SizedBox(height: 24),
                        Text(
                          'Reset Link Expired',
                          textAlign: TextAlign.center,
                          style: textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w800,
                            color: BakeBridgeColors.text,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          'This password reset link is invalid or has expired. Please request a new link to reset your administrator password.',
                          textAlign: TextAlign.center,
                          style: textTheme.bodyMedium?.copyWith(
                            color: BakeBridgeColors.textMuted,
                            height: 1.45,
                          ),
                        ),
                        const SizedBox(height: 24),
                        ElevatedButton(
                          onPressed: () => context.go('/forgot-password'),
                          child: const Text('Request New Reset Link'),
                        ),
                        const SizedBox(height: 12),
                        TextButton(
                          onPressed: () => context.go('/login'),
                          child: const Text('Back to Sign In'),
                        ),
                      ],
                    )
                  // Branch 2: Valid recovery session -> show the New Password form.
                  : Form(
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
                            'Set New Password',
                            textAlign: TextAlign.center,
                            style: textTheme.headlineSmall?.copyWith(
                              fontWeight: FontWeight.w800,
                              color: BakeBridgeColors.text,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'Choose a strong new password for your BakeBridge administrator account.',
                            textAlign: TextAlign.center,
                            style: textTheme.bodyMedium?.copyWith(
                              color: BakeBridgeColors.textMuted,
                              height: 1.45,
                            ),
                          ),
                          const SizedBox(height: 24),

                          // Show error banner if password update fails on the server.
                          if (authState.errorMessage != null) ...[
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 12,
                              ),
                              decoration: BoxDecoration(
                                color: BakeBridgeColors.errorSoft,
                                borderRadius: BorderRadius.circular(
                                  BakeBridgeTheme.radius,
                                ),
                                border: Border.all(
                                  color: BakeBridgeColors.error.withValues(
                                    alpha: 0.28,
                                  ),
                                ),
                              ),
                              child: Text(
                                authState.errorMessage!,
                                style: textTheme.bodySmall?.copyWith(
                                  color: BakeBridgeColors.error,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            const SizedBox(height: 16),
                          ],

                          Text(
                            'New Password',
                            style: textTheme.labelLarge?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 8),
                          // New Password field with eye toggle and minimum 8-character rule.
                          TextFormField(
                            key: const Key('reset_new_password_field'),
                            controller: _passwordController,
                            enabled: !authState.isBusy,
                            obscureText: _obscurePassword,
                            textInputAction: TextInputAction.next,
                            decoration: InputDecoration(
                              hintText: 'Minimum 8 characters',
                              prefixIcon: const Icon(
                                Icons.lock_outline_rounded,
                                color: BakeBridgeColors.textMuted,
                                size: 20,
                              ),
                              suffixIcon: IconButton(
                                onPressed: () => setState(() {
                                  _obscurePassword = !_obscurePassword;
                                }),
                                icon: Icon(
                                  _obscurePassword
                                      ? Icons.visibility_outlined
                                      : Icons.visibility_off_outlined,
                                  size: 20,
                                  color: BakeBridgeColors.textMuted,
                                ),
                              ),
                            ),
                            validator: (value) {
                              if (value == null || value.isEmpty) {
                                return 'Please enter a new password.';
                              }
                              if (value.length < 8) {
                                return 'Password must be at least 8 characters.';
                              }
                              return null;
                            },
                          ),
                          const SizedBox(height: 18),

                          Text(
                            'Confirm New Password',
                            style: textTheme.labelLarge?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 8),
                          // Confirm Password field validating it matches `_passwordController.text` exactly.
                          TextFormField(
                            key: const Key('reset_confirm_password_field'),
                            controller: _confirmController,
                            enabled: !authState.isBusy,
                            obscureText: _obscureConfirm,
                            textInputAction: TextInputAction.done,
                            onFieldSubmitted: (_) => _submit(),
                            decoration: InputDecoration(
                              hintText: 'Re-enter your new password',
                              prefixIcon: const Icon(
                                Icons.lock_reset_rounded,
                                color: BakeBridgeColors.textMuted,
                                size: 20,
                              ),
                              suffixIcon: IconButton(
                                onPressed: () => setState(() {
                                  _obscureConfirm = !_obscureConfirm;
                                }),
                                icon: Icon(
                                  _obscureConfirm
                                      ? Icons.visibility_outlined
                                      : Icons.visibility_off_outlined,
                                  size: 20,
                                  color: BakeBridgeColors.textMuted,
                                ),
                              ),
                            ),
                            validator: (value) {
                              if (value == null || value.isEmpty) {
                                return 'Please confirm your new password.';
                              }
                              if (value != _passwordController.text) {
                                return 'Passwords do not match.';
                              }
                              return null;
                            },
                          ),
                          const SizedBox(height: 24),

                          // Submit button — disabled with loading spinner while updating password.
                          ElevatedButton(
                            key: const Key('update_password_button'),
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
                                : const Text('Update Password'),
                          ),
                          const SizedBox(height: 16),
                          Center(
                            child: TextButton(
                              onPressed: authState.isBusy
                                  ? null
                                  : () => context.go('/login'),
                              child: const Text('Back to Sign In'),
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
