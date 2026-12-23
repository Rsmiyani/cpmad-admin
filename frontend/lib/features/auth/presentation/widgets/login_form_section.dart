import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:bakebridge_admin/core/config/app_config.dart';
import 'package:bakebridge_admin/core/theme/app_theme.dart';
import 'package:bakebridge_admin/features/auth/presentation/providers/auth_provider.dart';
import 'package:bakebridge_admin/features/auth/presentation/widgets/bakebridge_logo.dart';

class LoginFormSection extends ConsumerStatefulWidget {
  const LoginFormSection({super.key});

  @override
  ConsumerState<LoginFormSection> createState() => _LoginFormSectionState();
}

class _LoginFormSectionState extends ConsumerState<LoginFormSection> {
  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _obscurePassword = true;
  bool _hasSubmittedOnce = false;

  static final RegExp _emailRegex = RegExp(
    r'^[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}$',
  );

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() {
      _hasSubmittedOnce = true;
    });
    if (!(_formKey.currentState?.validate() ?? false)) {
      return;
    }

    FocusScope.of(context).unfocus();
    await ref.read(authControllerProvider.notifier).signIn(
          email: _emailController.text.trim(),
          password: _passwordController.text,
        );
  }

  Future<void> _openPublicWebsite() async {
    final uri = Uri.parse(AppConfig.publicWebsiteUrl);
    await launchUrl(uri, webOnlyWindowName: '_blank');
  }

  @override
  Widget build(BuildContext context) {
    final authState = ref.watch(authControllerProvider);
    final textTheme = Theme.of(context).textTheme;
    final isBusy = authState.isBusy;

    final screenWidth = MediaQuery.sizeOf(context).width;
    final cardPadding = screenWidth < 480 ? 24.0 : 36.0;

    return Container(
      constraints: const BoxConstraints(maxWidth: 440),
      padding: EdgeInsets.all(cardPadding),
      decoration: BoxDecoration(
        color: BakeBridgeColors.card,
        borderRadius: BorderRadius.circular(BakeBridgeTheme.radius),
        border: Border.all(color: BakeBridgeColors.border),
        boxShadow: BakeBridgeTheme.softShadow,
      ),
      child: AutofillGroup(
        child: Form(
          key: _formKey,
          autovalidateMode: _hasSubmittedOnce
              ? AutovalidateMode.onUserInteraction
              : AutovalidateMode.disabled,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Center(child: BakeBridgeLogo(height: 82)),
              const SizedBox(height: 24),
              Text(
                'Welcome Back',
                textAlign: TextAlign.center,
                style: textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w800,
                  color: BakeBridgeColors.text,
                  letterSpacing: -0.2,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Sign in with your administrator credentials to manage BakeBridge.',
                textAlign: TextAlign.center,
                style: textTheme.bodyMedium?.copyWith(
                  color: BakeBridgeColors.textMuted,
                  height: 1.45,
                ),
              ),
              const SizedBox(height: 24),

              if (!AppConfig.isSupabaseConfigured) ...[
                _StatusBanner(
                  message:
                      'Supabase environment variables are not configured yet. Supply SUPABASE_URL and SUPABASE_ANON_KEY to enable live authentication.',
                  isError: true,
                ),
                const SizedBox(height: 16),
              ],

              if (authState.errorMessage != null) ...[
                _StatusBanner(
                  message: authState.errorMessage!,
                  isError: true,
                ),
                const SizedBox(height: 16),
              ],

              if (authState.infoMessage != null) ...[
                _StatusBanner(
                  message: authState.infoMessage!,
                  isError: false,
                ),
                const SizedBox(height: 16),
              ],

              Text(
                'Email Address',
                style: textTheme.labelLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: BakeBridgeColors.text,
                ),
              ),
              const SizedBox(height: 8),
              TextFormField(
                key: const Key('login_email_field'),
                controller: _emailController,
                enabled: !isBusy,
                keyboardType: TextInputType.emailAddress,
                textInputAction: TextInputAction.next,
                autofillHints: const [AutofillHints.email],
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
                    return 'Please enter your administrator email address.';
                  }
                  if (!_emailRegex.hasMatch(trimmed)) {
                    return 'Please enter a valid email address.';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 18),

              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 4,
                children: [
                  Text(
                    'Password',
                    style: textTheme.labelLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: BakeBridgeColors.text,
                    ),
                  ),
                  TextButton(
                    key: const Key('forgot_password_link'),
                    onPressed: isBusy
                        ? null
                        : () {
                            ref
                                .read(authControllerProvider.notifier)
                                .clearMessages();
                            context.go('/forgot-password');
                          },
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: const Text('Forgot Password?'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TextFormField(
                key: const Key('login_password_field'),
                controller: _passwordController,
                enabled: !isBusy,
                obscureText: _obscurePassword,
                textInputAction: TextInputAction.done,
                autofillHints: const [AutofillHints.password],
                onFieldSubmitted: (_) => _submit(),
                decoration: InputDecoration(
                  hintText: 'Enter your password',
                  prefixIcon: const Icon(
                    Icons.lock_outline_rounded,
                    color: BakeBridgeColors.textMuted,
                    size: 20,
                  ),
                  suffixIcon: IconButton(
                    key: const Key('toggle_password_visibility'),
                    tooltip: _obscurePassword ? 'Show password' : 'Hide password',
                    onPressed: () {
                      setState(() {
                        _obscurePassword = !_obscurePassword;
                      });
                    },
                    icon: Icon(
                      _obscurePassword
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                      color: BakeBridgeColors.textMuted,
                      size: 20,
                    ),
                  ),
                ),
                validator: (value) {
                  if (value == null || value.isEmpty) {
                    return 'Please enter your password.';
                  }
                  if (value.length < 6) {
                    return 'Password must be at least 6 characters.';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 24),

              ElevatedButton(
                key: const Key('sign_in_button'),
                onPressed: isBusy ? null : _submit,
                child: isBusy
                    ? const SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.5,
                          color: Colors.white,
                        ),
                      )
                    : const Text('Sign In'),
              ),
              const SizedBox(height: 20),
              const Divider(),
              const SizedBox(height: 12),

              Center(
                child: TextButton.icon(
                  key: const Key('back_to_website_link'),
                  onPressed: _openPublicWebsite,
                  icon: const Icon(Icons.arrow_back_rounded, size: 17),
                  label: const Text('Back to Website'),
                  style: TextButton.styleFrom(
                    foregroundColor: BakeBridgeColors.textMuted,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StatusBanner extends StatelessWidget {
  const _StatusBanner({
    required this.message,
    required this.isError,
  });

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
            isError ? Icons.error_outline_rounded : Icons.check_circle_outline_rounded,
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
