import 'package:flutter/material.dart';

import '../services/auth_service.dart';
import '../widgets/auth/gabay_auth_scaffold.dart';

class ForgotPasswordPage extends StatefulWidget {
  const ForgotPasswordPage({
    super.key,
    this.initialEmail = '',
    this.authService,
  });

  final String initialEmail;
  final AuthService? authService;

  @override
  State<ForgotPasswordPage> createState() => _ForgotPasswordPageState();
}

class _ForgotPasswordPageState extends State<ForgotPasswordPage> {
  final _form = GlobalKey<FormState>();
  late final _email = TextEditingController(text: widget.initialEmail);
  bool _sending = false;
  String? _message;
  String? _error;

  Future<void> _send() async {
    if (_sending || !_form.currentState!.validate()) return;
    setState(() {
      _sending = true;
      _message = null;
      _error = null;
    });
    try {
      final auth = widget.authService ?? AuthService.instance;
      final message = await auth.requestPasswordReset(_email.text);
      if (mounted) setState(() => _message = message);
    } on AuthException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'The reset request could not be confirmed. Try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => GabayAuthScaffold(
    title: 'Forgot Password',
    subtitle: 'Enter the email address you registered with AKAY.',
    onBack: () => Navigator.of(context).maybePop(),
    child: Form(
      key: _form,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          GabayAuthField(
            label: 'Email address',
            icon: Icons.email_outlined,
            controller: _email,
            keyboardType: TextInputType.emailAddress,
            enabled: !_sending,
            validator: (value) {
              final email = value?.trim() ?? '';
              if (email.length > 254 ||
                  !RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email)) {
                return 'Enter a valid email address.';
              }
              return null;
            },
          ),
          const SizedBox(height: 16),
          if (_error != null || _message != null) ...[
            Semantics(
              liveRegion: true,
              child: Text(
                _error ?? _message!,
                style: _error == null
                    ? null
                    : TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
            const SizedBox(height: 12),
          ],
          GabayAuthPrimaryButton(
            onPressed: _sending ? null : _send,
            child: Text(
              _sending ? 'Requesting reset link…' : 'Send reset link',
            ),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).maybePop(),
            child: const Text('Back to sign in'),
          ),
        ],
      ),
    ),
  );
}
