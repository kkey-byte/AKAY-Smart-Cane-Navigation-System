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
  bool _sent = false;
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
      _show(switch (error.code) {
        'email_not_verified' =>
          'Your email is still unverified. Check your inbox or spam folder.',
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

  void _show(String message, {bool sent = false}) {
    if (mounted) {
      setState(() {
        _message = message;
        _sent = sent;
      });
    }
  }

  Future<void> _send() => _run(() async {
    final sent = await _auth.sendVerificationEmail();
    if (sent) {
      _show(
        'Verification email sent. Check your spam folder if it’s missing.',
        sent: true,
      );
    } else {
      await _continue();
    }
  });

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
    final foreground = _sent
        ? colors.onPrimaryContainer
        : colors.onErrorContainer;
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
                    color: _sent
                        ? colors.primaryContainer
                        : colors.errorContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        _sent ? Icons.check_circle_outline : Icons.info_outline,
                        size: 20,
                        color: foreground,
                      ),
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
              child: const Text('Sign out'),
            ),
          ],
        ),
      ),
    );
  }
}
