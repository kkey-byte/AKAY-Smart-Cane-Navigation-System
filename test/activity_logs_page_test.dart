import 'dart:convert';

import 'package:app_mobile/pages/shared/activity_logs_page.dart';
import 'package:app_mobile/services/secure_api.dart';
import 'package:app_mobile/theme/gabay_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  testWidgets('activity viewer searches and filters read-only records', (
    tester,
  ) async {
    final queries = <Map<String, String>>[];
    final api = SecureApi(
      idToken: () async => 'synthetic-token',
      bases: ['https://api.example.test/api'],
      client: MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.path, '/api/v2/activity-logs');
        queries.add(request.url.queryParameters);
        return http.Response(
          jsonEncode({
            'events': [
              {
                'id': 'test-log',
                'actor_id': 'navigator-id',
                'actor_name': 'Alex',
                'actor_role': 'visually_impaired',
                'action': 'destination_responded',
                'module': 'navigation',
                'description': 'Accepted a walking destination request.',
                'status': 'accepted',
                'created_at': '2026-12-10T08:00:00.000Z',
              },
            ],
          }),
          200,
        );
      }),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: GabayTheme.lightTheme,
        home: ActivityLogsPage(api: api),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.text('Accepted a walking destination request.'),
      findsOneWidget,
    );
    expect(find.textContaining('Alex'), findsOneWidget);
    expect(find.text('Edit'), findsNothing);
    expect(find.text('Delete'), findsNothing);

    await tester.enterText(find.byType(TextField), 'walking');
    await tester.tap(find.byTooltip('Search'));
    await tester.pumpAndSettle();
    expect(queries.last['search'], 'walking');

    await tester.tap(find.text('Filters'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DropdownButtonFormField<String>).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Navigation').last);
    await tester.pumpAndSettle();
    expect(queries.last, {'search': 'walking', 'module': 'navigation'});
  });
}
