import 'package:app_mobile/pages/email_verification_page.dart';
import 'package:app_mobile/services/app_session_service.dart';
import 'package:app_mobile/services/auth_service.dart';
import 'package:app_mobile/theme/gabay_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _PendingAuth implements AuthService {
  int sent = 0;
  bool offline = false;

  @override
  Future<bool> sendVerificationEmail() async {
    sent++;
    return true;
  }

  @override
  Future<AuthResult> completeVerification() async {
    if (offline) {
      throw AuthException('CORS', code: 'auth_server_unreachable');
    }
    throw AuthException('Verify your email first.', code: 'email_not_verified');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('connection feedback stays readable on a narrow dark screen', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: GabayTheme.darkTheme,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: EmailVerificationPage(
          email: 'long.example.address@example.test',
          checkOnOpen: true,
          authService: _PendingAuth()..offline = true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('connect to AKAY'), findsOneWidget);
    expect(find.textContaining('CORS'), findsNothing);
    await tester.ensureVisible(find.text('Sign out'));
    await tester.pumpAndSettle();
    expect(find.text('Sign out').hitTestable(), findsOneWidget);
  });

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
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect(find.text('Verification email sent'), findsNothing);
      final signOut = tester.widget<TextButton>(
        find.widgetWithText(TextButton, 'Sign out'),
      );
      expect(
        signOut.style!.overlayColor!.resolve({WidgetState.hovered}),
        Colors.transparent,
      );

      await tester.tap(find.text('I’ve verified my email'));
      await tester.pumpAndSettle();
      expect(find.textContaining('still unverified'), findsOneWidget);
      final close = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Close'),
      );
      expect(
        close.style!.backgroundColor!.resolve({}),
        GabayTheme.lightTheme.colorScheme.error,
      );
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect(find.textContaining('still unverified'), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Verify your email'), findsOneWidget);

      await tester.tap(find.text('Resend verification email'));
      await tester.pumpAndSettle();
      expect(auth.sent, 2);
      expect(find.textContaining('Verification email sent'), findsOneWidget);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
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
