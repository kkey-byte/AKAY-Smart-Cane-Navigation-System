import 'dart:convert';

import 'package:app_mobile/pages/forgot_password_page.dart';
import 'package:app_mobile/pages/login_page.dart';
import 'package:app_mobile/services/auth_service.dart';
import 'package:app_mobile/theme/gabay_theme.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _SignedOutFirebase extends Fake implements FirebaseAuth {}

void main() {
  const confirmation =
      'If an AKAY account matches that email, you’ll receive a password reset link.';

  testWidgets('sign-in opens recovery with the entered email', (tester) async {
    await tester.pumpWidget(
      MaterialApp(theme: GabayTheme.lightTheme, home: const LoginPage()),
    );
    await tester.enterText(
      find.byType(TextFormField).first,
      'navigator@example.test',
    );
    final forgot = find.text('Forgot Password?');
    await tester.ensureVisible(forgot);
    await tester.tap(forgot);
    await tester.pumpAndSettle();
    expect(find.byType(ForgotPasswordPage), findsOneWidget);
    expect(find.text('navigator@example.test'), findsOneWidget);
  });

  testWidgets(
    'recovery validates input and shows failure and confirmation while signed out',
    (tester) async {
      int calls = 0;
      final auth = AuthService(
        firebaseAuth: _SignedOutFirebase(),
        baseUrl: 'https://api.example.test/api',
        client: MockClient((request) async {
          calls++;
          expect(request.url.path, '/api/auth/forgot-password');
          expect(request.headers['authorization'], isNull);
          expect(jsonDecode(request.body), {'email': 'caregiver@example.test'});
          return calls == 1
              ? http.Response(
                  '{"message":"Too many reset requests. Try again in 15 minutes."}',
                  429,
                )
              : http.Response(
                  jsonEncode({'message': confirmation}),
                  202,
                  headers: {'content-type': 'application/json; charset=utf-8'},
                );
        }),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: GabayTheme.lightTheme,
          home: ForgotPasswordPage(authService: auth),
        ),
      );
      final send = find.text('Send reset link');
      await tester.ensureVisible(send);
      await tester.tap(send);
      await tester.pumpAndSettle();
      expect(find.text('Enter a valid email address.'), findsOneWidget);
      expect(calls, 0);

      await tester.enterText(
        find.byType(TextFormField),
        ' Caregiver@Example.Test ',
      );
      await tester.ensureVisible(send);
      await tester.tap(send);
      await tester.pumpAndSettle();
      expect(
        find.text('Too many reset requests. Try again in 15 minutes.'),
        findsOneWidget,
      );

      await tester.ensureVisible(send);
      await tester.tap(send);
      await tester.pumpAndSettle();
      expect(find.text(confirmation), findsOneWidget);
      expect(calls, 2);
    },
  );
}
