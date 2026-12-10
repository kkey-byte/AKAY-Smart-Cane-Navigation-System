import 'package:flutter/material.dart';

import '../navigation/role_router.dart';
import '../services/app_session_service.dart';
import '../services/auth_service.dart';
import '../widgets/auth/gabay_auth_scaffold.dart';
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
      _show(
        error.code == 'email_not_verified'
            ? 'Your email is still unverified. Open the link from your inbox and try again.'
            : error.message,
      );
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
      _show('Verification email sent. Check your inbox or spam folder.');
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
  Widget build(BuildContext context) => GabayAuthScaffold(
    title: 'Verify your email',
    subtitle:
        'Open the verification link in your inbox at ${widget.email}. '
        'Then return to AKAY to continue.',
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_busy)
          const LinearProgressIndicator(
            semanticsLabel: 'Updating email verification',
          ),
        if (_message != null) ...[
          Semantics(liveRegion: true, child: Text(_message!)),
          const SizedBox(height: 12),
        ],
        FilledButton(
          onPressed: _busy ? null : _check,
          child: const Text('I’ve verified my email'),
        ),
        OutlinedButton(
          onPressed: _busy ? null : _send,
          child: const Text('Resend verification email'),
        ),
        TextButton(
          onPressed: _busy ? null : _signOut,
          child: const Text('Sign out'),
        ),
      ],
    ),
  );
}
