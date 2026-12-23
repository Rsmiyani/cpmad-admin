// FILE OVERVIEW:
// The `/verify-2fa` screen where an administrator enters the 6-digit one-time code (OTP)
// emailed to them after passing step 1 (email + password) login.
// Includes digit-only validation, a 60-second resend cooldown timer, error/info banners,
// and a "Back to Sign In" cancel button.
// Connects to: `app_router.dart` (`/verify-2fa`) and `auth_provider.dart`.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:bakebridge_admin/core/theme/app_theme.dart';
import 'package:bakebridge_admin/features/auth/presentation/providers/auth_provider.dart';
import 'package:bakebridge_admin/features/auth/presentation/widgets/bakebridge_logo.dart';

// WHAT: Second-step login page asking for the 6-digit email verification code.
// WHY: Protects the admin portal with Two-Factor Authentication (2FA) even if a password leaks.
// INPUTS/STATE: Reads `authControllerProvider` for `pendingChallenge.email`, `isBusy`, and banners.
// HOW: Uses `ConsumerStatefulWidget` because it needs Riverpod (`ref`) plus local form/timer state.
class VerifyTwoFactorPage extends ConsumerStatefulWidget {
  const VerifyTwoFactorPage({super.key});

  @override
  ConsumerState<VerifyTwoFactorPage> createState() => _VerifyTwoFactorPageState();
}

// State class holding the form key, code input controller, validation flag, and resend timer.
class _VerifyTwoFactorPageState extends ConsumerState<VerifyTwoFactorPage> {
  // `GlobalKey<FormState>` lets us trigger validation across all fields inside the `Form` at once.
  final _formKey = GlobalKey<FormState>();
  // Reads and controls the text typed into the 6-digit code input box.
  final _codeController = TextEditingController();
  // Tracks whether the user clicked Submit once (so live error checking only turns on after first attempt).
  bool _hasSubmitted = false;
  // Seconds remaining before the "Resend Code" button becomes clickable again.
  int _resendCooldown = 60;
  // Repeating 1-second timer powering the resend countdown.
  Timer? _cooldownTimer;

  // Runs once when this screen opens: immediately starts the 60s resend cooldown.
  @override
  void initState() {
    super.initState();
    _startCooldown();
  }

  // WHAT: Starts (or restarts) a 60-second countdown before "Resend Code" can be tapped again.
  // WHY: Prevents spamming Supabase with repeated OTP email requests and hitting rate limits.
  // INPUTS/STATE: Updates `_resendCooldown` and manages `_cooldownTimer`.
  // HOW: Cancels any old timer, resets to 60, and ticks down every second with `Timer.periodic`.
  void _startCooldown() {
    _cooldownTimer?.cancel();
    setState(() {
      _resendCooldown = 60;
    });
    _cooldownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_resendCooldown <= 1) {
        timer.cancel();
        setState(() => _resendCooldown = 0);
      } else {
        setState(() => _resendCooldown -= 1);
      }
    });
  }

  // Runs when leaving this screen: cancels the timer and disposes the text controller to avoid memory leaks.
  @override
  void dispose() {
    _cooldownTimer?.cancel();
    _codeController.dispose();
    super.dispose();
  }

  // WHAT: Validates the 6-digit code and submits it to `AuthController`.
  // WHY: Checks locally that 6 digits were typed before making a network call.
  // INPUTS/STATE: Reads `_formKey` and `_codeController.text`.
  // HOW: Turns on live validation, checks `validate()`, closes keyboard, and calls `verifyTwoFactorCode`.
  Future<void> _submit() async {
    setState(() {
      _hasSubmitted = true;
    });
    if (!(_formKey.currentState?.validate() ?? false)) return;

    FocusScope.of(context).unfocus();
    await ref
        .read(authControllerProvider.notifier)
        .verifyTwoFactorCode(_codeController.text.trim());
  }

  // WHAT: Requests a brand-new 6-digit code via email and restarts the 60s timer if sent.
  // WHY: Helps admins recover if the first email took too long or expired.
  Future<void> _resend() async {
    final sent =
        await ref.read(authControllerProvider.notifier).resendTwoFactorCode();
    if (sent && mounted) {
      _startCooldown();
    }
  }

  @override
  Widget build(BuildContext context) {
    // `ref.watch` listens for auth state changes (spinner, error/info messages, pending email).
    final authState = ref.watch(authControllerProvider);
    final textTheme = Theme.of(context).textTheme;
    final email = authState.pendingChallenge?.email ?? 'your email';
    // Smaller padding on narrow phone screens so the card fits comfortably.
    final cardPadding = MediaQuery.sizeOf(context).width < 480 ? 24.0 : 36.0;

    return Scaffold(
      backgroundColor: BakeBridgeColors.background,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 32),
            child: Container(
              constraints: const BoxConstraints(maxWidth: 460),
              padding: EdgeInsets.all(cardPadding),
              decoration: BoxDecoration(
                color: BakeBridgeColors.card,
                borderRadius: BorderRadius.circular(BakeBridgeTheme.radius),
                border: Border.all(color: BakeBridgeColors.border),
                boxShadow: BakeBridgeTheme.softShadow,
              ),
              // `Form` links together validation rules using `_formKey`.
              child: Form(
                key: _formKey,
                autovalidateMode: _hasSubmitted
                    ? AutovalidateMode.onUserInteraction
                    : AutovalidateMode.disabled,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Center(child: BakeBridgeLogo(height: 72)),
                    const SizedBox(height: 20),
                    Center(
                      child: Container(
                        padding: const EdgeInsets.all(12),
                        decoration: const BoxDecoration(
                          color: BakeBridgeColors.primarySoft,
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          Icons.mark_email_read_outlined,
                          color: BakeBridgeColors.primary,
                          size: 28,
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Two-Factor Verification',
                      textAlign: TextAlign.center,
                      style: textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w800,
                        color: BakeBridgeColors.text,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Enter the 6-digit verification code sent to $email to finish signing in.',
                      textAlign: TextAlign.center,
                      style: textTheme.bodyMedium?.copyWith(
                        color: BakeBridgeColors.textMuted,
                        height: 1.45,
                      ),
                    ),
                    const SizedBox(height: 22),

                    // Optional red error banner (e.g. wrong or expired 6-digit code).
                    if (authState.errorMessage != null) ...[
                      _TwoFactorBanner(
                        message: authState.errorMessage!,
                        isError: true,
                      ),
                      const SizedBox(height: 16),
                    ],

                    // Optional green info banner (e.g. "A new 6-digit code has been sent").
                    if (authState.infoMessage != null) ...[
                      _TwoFactorBanner(
                        message: authState.infoMessage!,
                        isError: false,
                      ),
                      const SizedBox(height: 16),
                    ],

                    Text(
                      '6-Digit Verification Code',
                      style: textTheme.labelLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: BakeBridgeColors.text,
                      ),
                    ),
                    const SizedBox(height: 8),
                    // Input field restricted to digits 0-9 and maximum length 6.
                    TextFormField(
                      key: const Key('two_factor_code_field'),
                      controller: _codeController,
                      enabled: !authState.isBusy,
                      autofocus: true,
                      keyboardType: TextInputType.number,
                      textInputAction: TextInputAction.done,
                      textAlign: TextAlign.center,
                      maxLength: 6,
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                      ],
                      style: textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w800,
                        letterSpacing: 10,
                        color: BakeBridgeColors.text,
                      ),
                      onFieldSubmitted: (_) => _submit(),
                      decoration: const InputDecoration(
                        hintText: '••••••',
                        counterText: '',
                        hintStyle: TextStyle(
                          letterSpacing: 10,
                          color: BakeBridgeColors.textSubtle,
                        ),
                      ),
                      // Client-side validation: must be non-empty and exactly 6 digits.
                      validator: (value) {
                        final digits = value?.trim() ?? '';
                        if (digits.isEmpty) {
                          return 'Please enter the 6-digit verification code.';
                        }
                        if (digits.length != 6) {
                          return 'Verification code must be exactly 6 digits.';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 24),

                    // Primary submit button — shows a spinner and disables clicks while verifying.
                    ElevatedButton(
                      key: const Key('verify_2fa_button'),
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
                          : const Text('Verify & Sign In'),
                    ),
                    const SizedBox(height: 16),

                    // Footer actions: Resend Code (disabled during countdown) and Back to Sign In.
                    Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        TextButton(
                          key: const Key('resend_2fa_button'),
                          onPressed:
                              (authState.isBusy || _resendCooldown > 0)
                                  ? null
                                  : _resend,
                          child: Text(
                            _resendCooldown > 0
                                ? 'Resend Code (${_resendCooldown}s)'
                                : 'Resend Code',
                          ),
                        ),
                        TextButton.icon(
                          key: const Key('cancel_2fa_button'),
                          onPressed: authState.isBusy
                              ? null
                              : () => ref
                                  .read(authControllerProvider.notifier)
                                  .cancelTwoFactorLogin(),
                          icon: const Icon(Icons.arrow_back_rounded, size: 17),
                          label: const Text('Back to Sign In'),
                          style: TextButton.styleFrom(
                            foregroundColor: BakeBridgeColors.textMuted,
                          ),
                        ),
                      ],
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

// WHAT: Small colored message box displaying either a red error or green info notice.
// WHY: Gives clear visual feedback right above the 6-digit code field.
// INPUTS/STATE: `message` (text) and `isError` (`true` = red, `false` = green).
class _TwoFactorBanner extends StatelessWidget {
  const _TwoFactorBanner({required this.message, required this.isError});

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
            isError ? Icons.error_outline_rounded : Icons.info_outline_rounded,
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
