import 'dart:async';
import 'dart:convert';
import 'package:app_mobile/main.dart';
import 'package:app_mobile/pages/visually_impaired/vi_notifications_page.dart';
import 'package:app_mobile/theme/gabay_theme.dart';
import 'package:app_mobile/models/gabay_notification.dart';
import 'package:app_mobile/models/user_role.dart';
import 'package:app_mobile/services/app_session_service.dart';
import 'package:app_mobile/services/notification_service.dart';
import 'package:app_mobile/services/secure_api.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final decision in ['accept', 'decline']) {
    testWidgets(
      'Navigator sees the request on the current screen and can $decision',
      (tester) async {
        Map<String, dynamic>? request;
        String? submittedDecision;
        final service = await _mountNotificationApp(
          tester,
          UserRole.navigator,
          (call) {
            if (call.method == 'POST') {
              submittedDecision = jsonDecode(call.body)['action'] as String;
              request = {
                ...request!,
                'status': submittedDecision == 'accept'
                    ? 'accepted'
                    : 'declined',
                'isRead': true,
              };
            }
            return {'request': request};
          },
        );
        request = {
          'id': 'assigned-trip',
          'caregiverName': 'Morgan',
          'destination': {'name': 'Health center', 'address': ''},
          'status': 'pending',
        };
        await _pollAndShowBanner(tester);
        expect(find.text('Current screen'), findsOneWidget);
        expect(
          find.text('Morgan sent you a destination: Health center.'),
          findsOneWidget,
        );
        expect(service.unreadCount, 1);
        expect(submittedDecision, isNull);
        await tester.tap(find.text('View'));
        await tester.pumpAndSettle();
        expect(find.byType(Dialog), findsOneWidget);
        expect(find.text('Current screen'), findsOneWidget);
        expect(find.text('Accept'), findsOneWidget);
        expect(find.text('Decline'), findsOneWidget);
        await tester.tap(
          find.text(decision == 'accept' ? 'Accept' : 'Decline'),
        );
        await tester.pumpAndSettle();
        expect(submittedDecision, decision);
        expect(service.unreadCount, 0);
        expect(
          find.text(
            decision == 'accept' ? 'Current screen' : 'Destination declined',
          ),
          findsOneWidget,
        );
        await _unmountNotificationApp(tester, service);
      },
    );
  }
  testWidgets('View all reveals the address and actions at large text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final service = await _mountNotificationApp(
      tester,
      UserRole.navigator,
      (_) => {
        'request': {
          'id': 'example',
          'caregiverName': 'Morgan',
          'destination': {
            'name': 'Health center',
            'address': 'Health center, Sample district',
          },
          'status': 'pending',
          'isRead': true,
        },
      },
    );
    await service.reloadDestinationRequest();
    await tester.pumpWidget(
      MaterialApp(
        theme: GabayTheme.darkTheme,
        home: ViNotificationsPage(service: service),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Health center'), findsOneWidget);
    expect(find.textContaining('Sample district'), findsNothing);
    expect(find.text('Accept'), findsNothing);
    await tester.ensureVisible(find.text('View all'));
    await tester.tap(find.text('View all'));
    await tester.pumpAndSettle();
    expect(find.text('Sample district'), findsOneWidget);
    expect(find.text('Mark as unread'), findsOneWidget);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    await _unmountNotificationApp(tester, service);
  });
  for (final status in ['accepted', 'declined']) {
    testWidgets('Caregiver sees the $status decision on the current screen', (
      tester,
    ) async {
      final outcomes = <Map<String, dynamic>>[];
      final service = await _mountNotificationApp(
        tester,
        UserRole.caregiver,
        (call) => call.url.path.endsWith('/alerts')
            ? {'alerts': []}
            : {'notifications': outcomes},
      );
      outcomes.add({
        'id': 'response_assigned-trip',
        'status': status,
        'navigatorName': 'Alex',
        'destinationName': 'Health center',
        'createdAt': DateTime.now().millisecondsSinceEpoch,
      });
      await _pollAndShowBanner(tester);
      expect(find.text('Current screen'), findsOneWidget);
      expect(
        find.text('Alex $status the request for Health center.'),
        findsOneWidget,
      );
      expect(service.unreadCount, 1);
      await _unmountNotificationApp(tester, service);
    });
  }
  test(
    'destination outcomes appear in the existing feed and persist receipts',
    () async {
      final row = <String, dynamic>{
        'id': 'assigned-trip',
        'status': 'arrived',
        'createdAt': DateTime.now().millisecondsSinceEpoch,
      };
      final api = SecureApi(
        idToken: () async => 'synthetic-token',
        bases: ['http://synthetic.invalid/api'],
        client: MockClient((request) async {
          if (request.method == 'POST') {
            final action = jsonDecode(request.body)['action'];
            if (action == 'read') row['isRead'] = true;
            if (action == 'dismiss') row['dismissed'] = true;
            return http.Response('{"accepted":true}', 200);
          }
          return http.Response(
            jsonEncode(
              request.url.path.endsWith('/alerts')
                  ? {'alerts': []}
                  : {
                      'notifications': [row],
                    },
            ),
            200,
          );
        }),
      );
      final service = NotificationService.forTest(api);
      await service.refresh();
      expect(service.notifications.single.title, 'Navigator arrived');
      expect(
        service.notifications.single.destination,
        NotificationDestination.track,
      );
      service.markAsRead(service.notifications.single.id);
      await pumpEventQueue();
      expect(service.notifications.single.isRead, true);
      row['status'] = 'not_arrived';
      await service.refresh();
      expect(service.notifications.single.title, 'Navigator has not arrived');
      service.delete(service.notifications.single.id);
      await pumpEventQueue();
      expect(service.notifications, isEmpty);
      service.reset();
    },
  );
  test(
    'signed-in recipients see new requests and decisions through polling',
    () async {
      SharedPreferences.setMockInitialValues({});
      final session = AppSessionService.instance;
      final firstRequestRead = Completer<void>();
      final firstDecisionRead = Completer<void>();
      Map<String, dynamic>? request;
      final outcomes = <Map<String, dynamic>>[];
      final service = NotificationService.forTest(
        SecureApi(
          idToken: () async => 'synthetic-token',
          bases: ['http://synthetic.invalid/api'],
          client: MockClient((call) async {
            final path = call.url.path;
            if (path.endsWith('/alerts')) {
              return http.Response('{"alerts":[]}', 200);
            }
            if (path.endsWith('/respond')) {
              expect(jsonDecode(call.body)['action'], 'accept');
              request = {...request!, 'status': 'accepted', 'isRead': true};
            }
            if (path.contains('destination-requests')) {
              final body = jsonEncode({'request': request});
              if (!firstRequestRead.isCompleted) firstRequestRead.complete();
              return http.Response(body, 200);
            }
            final body = jsonEncode({'notifications': outcomes});
            if (!firstDecisionRead.isCompleted) firstDecisionRead.complete();
            return http.Response(body, 200);
          }),
        ),
      );
      addTearDown(service.dispose);
      await session.loginSession(
        userEmail: 'navigator@example.test',
        userRole: UserRole.navigator,
        id: 'synthetic-navigator',
      );
      service.initialize();
      await firstRequestRead.future;
      final navigatorBanner = service.destinationEvents.first;
      request = {
        'id': 'assigned-trip',
        'caregiverName': 'Morgan',
        'destination': {'name': 'Health center', 'address': ''},
        'status': 'pending',
      };
      expect(
        await navigatorBanner.timeout(const Duration(seconds: 8)),
        contains('Health center'),
      );
      expect(service.unreadCount, 1);
      await service.respondToDestinationRequest('assigned-trip', 'accept');
      expect(service.destinationRequest?.status, 'accepted');
      expect(service.unreadCount, 0);

      await session.loginSession(
        userEmail: 'caregiver@example.test',
        userRole: UserRole.caregiver,
        id: 'synthetic-caregiver',
      );
      await firstDecisionRead.future;
      final caregiverBanner = service.destinationEvents.first;
      outcomes.add({
        'id': 'response_assigned-trip',
        'status': 'accepted',
        'navigatorName': 'Alex',
        'destinationName': 'Health center',
        'createdAt': DateTime.now().millisecondsSinceEpoch,
      });
      expect(
        await caregiverBanner.timeout(const Duration(seconds: 8)),
        contains('Alex accepted'),
      );
      expect(service.destinationRequest, isNull);
      expect(
        service.notifications.single.title,
        'Destination request accepted',
      );
      expect(service.unreadCount, 1);
    },
  );
}

Future<NotificationService> _mountNotificationApp(
  WidgetTester tester,
  UserRole role,
  Map<String, dynamic> Function(http.Request) respond,
) async {
  SharedPreferences.setMockInitialValues({});
  await AppSessionService.instance.loginSession(
    userEmail: 'test@example.test',
    userRole: role,
    id: 'synthetic-${role.name}',
  );
  final service = NotificationService.forTest(
    SecureApi(
      idToken: () async => 'synthetic-token',
      bases: ['http://synthetic.invalid/api'],
      client: MockClient(
        (call) async => http.Response(jsonEncode(respond(call)), 200),
      ),
    ),
  );
  await tester.pumpWidget(
    MyApp(
      notificationService: service,
      home: const Scaffold(body: Text('Current screen')),
    ),
  );
  service.initialize();
  await tester.pump();
  return service;
}

Future<void> _unmountNotificationApp(
  WidgetTester tester,
  NotificationService service,
) async {
  await tester.pumpWidget(const SizedBox.shrink());
  service.dispose();
  await tester.pump();
}

Future<void> _pollAndShowBanner(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 3));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}
