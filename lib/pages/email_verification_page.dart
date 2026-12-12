import 'package:flutter/material.dart';

import '../navigation/role_router.dart';
import '../services/app_session_service.dart';
import '../services/auth_service.dart';
import '../widgets/auth/gabay_auth_scaffold.dart';
import '../widgets/shared/gabay_detail_page_scaffold.dart';
import 'login_page.dart';

class EmailVerificationPage extends StatefulWidget {
  const EmailVerificationPage({
    super.key,
    required this.email,
    this.sendOnOpen = false,
    this.checkOnOpen = false,
    this.authService,
  });

  final String email;
  final bool sendOnOpen;
  final bool checkOnOpen;
  final AuthService? authService;

  @override
  State<EmailVerificationPage> createState() => _EmailVerificationPageState();
}

class _EmailVerificationPageState extends State<EmailVerificationPage> {
  bool _busy = false;
  String? _message;
  late final _auth = widget.authService ?? AuthService.instance;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.sendOnOpen) {
        _send();
      } else if (widget.checkOnOpen) {
        _check();
      }
    });
  }

  Future<void> _run(Future<void> Function() task) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await task();
    } on AuthException catch (error) {
      if (error.code == 'email_not_verified') {
        _showVerificationDialog(
          isError: true,
          icon: Icons.error_outline_rounded,
          title: 'Your email is still unverified',
          message:
              'Open the verification link in your inbox or spam folder, then try again.',
        );
        return;
      }
      _show(switch (error.code) {
        'auth_server_unreachable' =>
          'We couldn’t connect to AKAY. Please try again in a moment.',
        _ => error.message,
      });
    } catch (_) {
      _show('That action could not be confirmed. Please try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _show(String message) {
    if (mounted) setState(() => _message = message);
  }

  Future<void> _send() => _run(() async {
    final sent = await _auth.sendVerificationEmail();
    if (sent) {
      _showVerificationDialog(
        icon: Icons.mark_email_read_outlined,
        title: 'Verification email sent',
        message:
            'Check your inbox for the verification link. If you don’t see it, check your spam folder.',
      );
    } else {
      await _continue();
    }
  });

  void _showVerificationDialog({
    bool isError = false,
    required IconData icon,
    required String title,
    required String message,
  }) {
    if (!mounted) return;
    final colors = Theme.of(context).colorScheme;
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        backgroundColor: isError
            ? Color.alphaBlend(
                colors.error.withValues(alpha: .05),
                colors.surface,
              )
            : null,
        icon: Icon(
          icon,
          size: 40,
          color: isError ? colors.error : colors.primary,
        ),
        title: Text(
          title,
          style: isError ? TextStyle(color: colors.error) : null,
        ),
        content: Text(message, textAlign: TextAlign.center),
        actionsAlignment: MainAxisAlignment.center,
        actions: [
          FilledButton(
            style: isError
                ? FilledButton.styleFrom(
                    backgroundColor: colors.error,
                    foregroundColor: colors.onError,
                  )
                : null,
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> _check() => _run(_continue);

  Future<void> _continue() async {
    final result = await _auth.completeVerification();
    if (!mounted) return;
    await _auth.storeVerifiedSession(result);
    if (!mounted) return;
    RoleRouter.routeBasedOnRole(result.user.role.backendValue, context);
  }

  Future<void> _signOut() => _run(() async {
    await AppSessionService.instance.logout();
    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute<void>(builder: (_) => const LoginPage()),
      (_) => false,
    );
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final foreground = colors.onErrorContainer;
    return GabayAuthScaffold(
      compactHeader: true,
      title: 'Verify your email',
      subtitle: 'Open the link in your email, then return here to continue.',
      child: GabayContentCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.mail_outline_rounded, color: colors.primary),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(widget.email, style: theme.textTheme.titleMedium),
                ),
              ],
            ),
            const SizedBox(height: 16),
            if (_busy) ...[
              const LinearProgressIndicator(
                semanticsLabel: 'Updating email verification',
              ),
              const SizedBox(height: 16),
            ],
            if (_message != null) ...[
              Semantics(
                liveRegion: true,
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: colors.errorContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.info_outline, size: 20, color: foreground),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          _message!,
                          style: TextStyle(color: foreground),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
            ],
            FilledButton(
              onPressed: _busy ? null : _check,
              child: const Text(
                'I’ve verified my email',
                textAlign: TextAlign.center,
              ),
            ),
            const SizedBox(height: 12),
            OutlinedButton(
              onPressed: _busy ? null : _send,
              child: const Text(
                'Resend verification email',
                textAlign: TextAlign.center,
              ),
            ),
            const SizedBox(height: 4),
            TextButton(
              onPressed: _busy ? null : _signOut,
              style: ButtonStyle(
                overlayColor: WidgetStateProperty.resolveWith(
                  (states) =>
                      states.contains(WidgetState.hovered) &&
                          !states.contains(WidgetState.focused) &&
                          !states.contains(WidgetState.pressed)
                      ? Colors.transparent
                      : null,
                ),
              ),
              child: const Text('Sign out'),
            ),
          ],
        ),
      ),
    );
  }
}
