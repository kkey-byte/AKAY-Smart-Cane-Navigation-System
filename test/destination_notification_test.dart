import 'dart:async';
import 'dart:convert';
import 'package:app_mobile/models/gabay_notification.dart';
import 'package:app_mobile/models/user_role.dart';
import 'package:app_mobile/services/app_session_service.dart';
import 'package:app_mobile/services/notification_service.dart';
import 'package:app_mobile/services/secure_api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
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
