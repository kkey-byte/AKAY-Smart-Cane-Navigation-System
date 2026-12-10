import 'package:app_mobile/pages/email_verification_page.dart';
import 'package:app_mobile/services/app_session_service.dart';
import 'package:app_mobile/services/auth_service.dart';
import 'package:app_mobile/theme/gabay_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _PendingAuth implements AuthService {
  int sent = 0;

  @override
  Future<bool> sendVerificationEmail() async {
    sent++;
    return true;
  }

  @override
  Future<AuthResult> completeVerification() async {
    throw AuthException('Verify your email first.', code: 'email_not_verified');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'sends on signup, resends on request, and stays gated until verified',
    (tester) async {
      final auth = _PendingAuth();
      await tester.pumpWidget(
        MaterialApp(
          theme: GabayTheme.lightTheme,
          home: EmailVerificationPage(
            email: 'navigator@example.test',
            sendOnOpen: true,
            authService: auth,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(auth.sent, 1);
      expect(find.textContaining('Verification email sent'), findsOneWidget);

      await tester.tap(find.text('I’ve verified my email'));
      await tester.pumpAndSettle();
      expect(find.textContaining('still unverified'), findsOneWidget);
      expect(find.text('Verify your email'), findsOneWidget);

      await tester.tap(find.text('Resend verification email'));
      await tester.pumpAndSettle();
      expect(auth.sent, 2);
      expect(find.textContaining('Verification email sent'), findsOneWidget);
    },
  );

  test(
    'restored preferences cannot grant an unverified account access',
    () async {
      SharedPreferences.setMockInitialValues({
        'isLoggedIn': true,
        'userEmail': 'caregiver@example.test',
        'userRole': 'caregiver',
        'userId': 'synthetic-profile',
      });
      final session = AppSessionService.instance;
      await session.init();
      expect(session.isLoggedIn, isFalse);
    },
  );
}
