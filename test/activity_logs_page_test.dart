import 'dart:async';
import 'dart:convert';

import 'package:app_mobile/pages/shared/activity_logs_page.dart';
import 'package:app_mobile/services/secure_api.dart';
import 'package:app_mobile/theme/gabay_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  testWidgets('loading, retry, empty search and reset', (tester) async {
    final pending = Completer<http.Response>();
    final queries = <Uri>[];
    final api = SecureApi(
      idToken: () async => 'test',
      bases: ['https://api.example.test/api'],
      client: MockClient((call) async {
        queries.add(call.url);
        if (queries.length == 1) return pending.future;
        return http.Response('{"events":[]}', 200);
      }),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: GabayTheme.lightTheme,
        home: ActivityLogsPage(api: api),
      ),
    );
    await tester.pump();
    expect(find.bySemanticsLabel('Loading activity logs'), findsOneWidget);
    pending.complete(http.Response('{}', 400));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('No activities found'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'empty');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reset search and filters'));
    await tester.pumpAndSettle();
    expect(queries.last.queryParameters, isEmpty);
  });

  testWidgets('large text, long IDs and pagination on narrow screens', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const id = 'example-very-long-unbroken-identifier-01234567890123456789';
    final api = SecureApi(
      idToken: () async => 'test',
      bases: ['https://api.example.test/api'],
      client: MockClient((call) async {
        final more = call.url.queryParameters['before'] == 'cursor';
        return http.Response(
          jsonEncode({
            'events': [
              {
                'description': more
                    ? 'Older activity'
                    : 'Navigation session status changed to active.',
                'actor_id': id,
                'actor_role': 'visually_impaired',
                'module': 'navigation',
                'status': 'acknowledged',
                'created_at': '2026-01-02T10:00:00Z',
              },
            ],
            if (!more) 'next': 'cursor',
          }),
          200,
        );
      }),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: GabayTheme.darkTheme,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: ActivityLogsPage(api: api),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Filters'));
    await tester.pumpAndSettle();
    expect(find.text('Date range'), findsOneWidget);
    await tester.tap(find.text('Filters'));
    await tester.pumpAndSettle();
    expect(find.textContaining(id), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Load more'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Load more'));
    await tester.pumpAndSettle();
    expect(find.text('Older activity'), findsOneWidget);
  });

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
    await tester.tap(find.text('Navigation').hitTestable().last);
    await tester.pumpAndSettle();
    expect(queries.last, {'search': 'walking', 'module': 'navigation'});
    await tester.tap(find.byType(DropdownButtonFormField<String>).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Active').hitTestable().last);
    await tester.pumpAndSettle();
    expect(queries.last['status'], 'active');
    await tester.tap(find.text('Date range'));
    await tester.pumpAndSettle();
    final range = DateTimeRange(
      start: DateTime(2025, 1, 1),
      end: DateTime(2025, 1, 2),
    );
    Navigator.of(tester.element(find.byType(DateRangePickerDialog))).pop(range);
    await tester.pumpAndSettle();
    expect(queries.last['from'], range.start.toUtc().toIso8601String());
    expect(
      queries.last['until'],
      DateTime(2025, 1, 3).toUtc().toIso8601String(),
    );
    await tester.tap(find.text('Clear filters'));
    await tester.pumpAndSettle();
    expect(queries.last, {'search': 'walking'});
  });
}
