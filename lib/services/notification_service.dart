import 'dart:async';
import 'package:flutter/foundation.dart';
import '../models/gabay_notification.dart';
import '../models/cane_incident.dart';
import '../models/destination_request.dart';
import '../models/user_role.dart';
import 'app_session_service.dart';
import 'secure_api.dart';

class NotificationService extends ChangeNotifier {
  NotificationService._() : api = SecureApi.instance;
  @visibleForTesting
  NotificationService.forTest(this.api);
  static final NotificationService instance = NotificationService._();
  final SecureApi api;
  final List<GabayNotification> _notifications = [];
  StreamSubscription<Map<String, dynamic>>? _subscription;
  StreamSubscription<Map<String, dynamic>>? _destinationSubscription;
  bool _initialized = false;
  final _emergencyEvents = StreamController<CaneIncident>.broadcast(sync: true);
  Stream<CaneIncident> get emergencyEvents => _emergencyEvents.stream;
  final _destinationEvents = StreamController<String>.broadcast(sync: true);
  Stream<String> get destinationEvents => _destinationEvents.stream;
  final _seenDestinationEvents = <String>{};
  DestinationRequest? destinationRequest;
  String? destinationRequestError;
  final Map<String, bool> _incidentStates = {};
  int _generation = 0;
  String? _sessionKey;
  String? errorMessage;
  List<GabayNotification> get notifications =>
      List.unmodifiable(_notifications);
  int get unreadCount =>
      _notifications.where((n) => !n.isRead).length +
      (destinationRequest?.isRead == false ? 1 : 0);
  bool get isEmpty => _notifications.isEmpty;
  List<GabayNotification> grouped(NotificationDateGroup group) =>
      _notifications.where((n) => n.dateGroup == group).toList();
  void initialize() {
    if (_initialized) return;
    _initialized = true;
    AppSessionService.instance.addListener(_sessionChanged);
    _sessionChanged();
  }

  void _sessionChanged() {
    final session = AppSessionService.instance;
    final key = session.isLoggedIn && session.role != null
        ? '${session.identityRevision}:${session.userId}'
        : null;
    if (key == _sessionKey) return;
    _sessionKey = key;
    reset();
    if (key == null) return;
    final generation = _generation;
    if (session.role == UserRole.navigator) {
      _destinationSubscription = api
          .watchGet(_requestPath, interval: const Duration(seconds: 3))
          .listen(
            (data) {
              if (generation == _generation) _applyRequest(data);
            },
            onError: (Object error) {
              if (generation != _generation) return;
              if (error is SecureApiException &&
                  (error.status == 401 || error.status == 403)) {
                destinationRequest = null;
              }
              destinationRequestError = 'Destination requests are unavailable.';
              notifyListeners();
            },
          );
      return;
    }
    _destinationSubscription = api
        .watchGet(
          '/v2/destination-notifications',
          interval: const Duration(seconds: 3),
        )
        .listen(
          (data) {
            if (generation == _generation) _applyDestinations(data);
          },
          onError: (Object _) {
            if (generation != _generation) return;
            _notifications.removeWhere((n) => n.id.startsWith('destination:'));
            notifyListeners();
          },
        );
    _subscription = api
        .watchGet('/v2/alerts', interval: const Duration(seconds: 3))
        .listen(
          (data) {
            if (generation != _generation) return;
            try {
              _apply(data);
            } catch (_) {
              _unavailable();
            }
          },
          onError: (Object error) {
            if (generation != _generation) return;
            _unavailable(error);
          },
        );
  }

  void _unavailable([Object? error]) {
    if (error is SecureApiException &&
        (error.status == 401 || error.status == 403)) {
      _notifications.removeWhere((n) => n.incident != null);
    }
    errorMessage =
        'Emergency alerts unavailable. Check your connection and retry.';
    notifyListeners();
  }

  void _apply(Map<String, dynamic> data) {
    final incidents = (data['alerts'] as List)
        .map(
          (row) => CaneIncident.fromJson(Map<String, dynamic>.from(row as Map)),
        )
        .toList();
    final events = <CaneIncident>[];
    for (final incident in incidents) {
      final previous = _incidentStates[incident.id];
      if ((incident.unresolved && previous == null) ||
          (!incident.unresolved &&
              (previous == true || (previous == null && !incident.isRead)))) {
        events.add(incident);
      }
      _incidentStates[incident.id] = incident.unresolved;
    }
    _notifications.removeWhere((n) => n.incident != null);
    _notifications.insertAll(
      0,
      incidents.map(
        (incident) => GabayNotification(
          id: incident.id,
          category: NotificationCategory.emergency,
          title: incident.title,
          description:
              '${incident.status} · ${incident.kind == 'sos' ? 'Assistance requested from cane.' : 'Cane detected unusual movement. Please check on this navigator.'}',
          createdAt: incident.createdAt,
          isRead: incident.isRead,
          destination: NotificationDestination.emergency,
          incident: incident,
        ),
      ),
    );
    errorMessage = null;
    notifyListeners();
    for (final incident in events) {
      _emergencyEvents.add(incident);
    }
  }

  Future<void> refresh() async {
    final generation = _generation;
    try {
      final data = await api.request('GET', '/v2/alerts');
      if (generation == _generation) _apply(data);
    } catch (error) {
      if (generation == _generation) _unavailable(error);
      rethrow;
    }
    try {
      final destinations = await api.request(
        'GET',
        '/v2/destination-notifications',
      );
      if (generation == _generation) _applyDestinations(destinations);
    } catch (_) {
      if (generation == _generation) {
        _notifications.removeWhere((n) => n.id.startsWith('destination:'));
        notifyListeners();
      }
      rethrow;
    }
  }

  Future<void> respond(String id, String action) async {
    final generation = _generation;
    final result = await api.request(
      'POST',
      '/v2/alerts/${Uri.encodeComponent(id)}/respond',
      {'action': action},
    );
    if (result['accepted'] != true) {
      throw const SecureApiException('Alert response was not confirmed.');
    }
    if (generation == _generation) await refresh();
  }

  void markAsRead(String id) {
    final index = _notifications.indexWhere((n) => n.id == id);
    if (index < 0 || _notifications[index].isRead) return;
    if (id.startsWith('destination:')) {
      unawaited(_destinationResponse(id, 'read'));
      return;
    }
    if (_notifications[index].incident != null) {
      unawaited(_quietResponse(id, 'read'));
      return;
    }
    _notifications[index] = _notifications[index].copyWith(isRead: true);
    notifyListeners();
  }

  Future<void> _quietResponse(String id, String action) async {
    final generation = _generation;
    try {
      await respond(id, action);
    } catch (_) {
      if (generation == _generation) {
        errorMessage = 'Alert update not confirmed. Please retry.';
        notifyListeners();
      }
    }
  }

  void markAllAsRead() {
    for (final n in List.of(_notifications)) {
      markAsRead(n.id);
    }
  }

  void markDestinationAsUnread(String id) {
    if (id.startsWith('destination:')) {
      unawaited(_destinationResponse(id, 'unread'));
    }
  }

  void clearAll() {
    for (final n in List.of(_notifications)) {
      delete(n.id);
    }
  }

  void delete(String id) {
    final index = _notifications.indexWhere((n) => n.id == id);
    if (index < 0) return;
    if (id.startsWith('destination:')) {
      unawaited(_destinationResponse(id, 'dismiss'));
      return;
    }
    final incident = _notifications[index].incident;
    if (incident != null) {
      unawaited(_quietResponse(id, 'dismiss'));
      return;
    }
    _notifications.removeAt(index);
    notifyListeners();
  }

  /// Identity reset differs from the user clearing resolved notifications.
  void reset() {
    _generation++;
    unawaited(_subscription?.cancel());
    _subscription = null;
    unawaited(_destinationSubscription?.cancel());
    _destinationSubscription = null;
    _notifications.clear();
    _incidentStates.clear();
    _seenDestinationEvents.clear();
    destinationRequest = null;
    destinationRequestError = null;
    errorMessage = null;
    notifyListeners();
  }

  void _applyDestinations(Map<String, dynamic> data) {
    final rows = data['notifications'] as List? ?? [];
    final notifications = <GabayNotification>[];
    for (final row in rows.whereType<Map>()) {
      if (row['dismissed'] == true ||
          row['id'] is! String ||
          row['createdAt'] is! num) {
        continue;
      }
      final arrived = row['status'] == 'arrived';
      final decision =
          row['status'] == 'accepted' || row['status'] == 'declined';
      final name = row['navigatorName'] ?? 'Your navigator';
      final title = decision
          ? 'Destination request ${row['status']}'
          : arrived
          ? 'Navigator arrived'
          : 'Navigator has not arrived';
      final description = decision
          ? '$name ${row['status']} the request for ${row['destinationName']}.'
          : arrived
          ? '$name reached the assigned destination.'
          : '$name cancelled navigation to the assigned destination before arrival.';
      notifications.add(
        GabayNotification(
          id: 'destination:${row['id']}',
          category: NotificationCategory.location,
          title: title,
          description: description,
          createdAt: DateTime.fromMillisecondsSinceEpoch(
            (row['createdAt'] as num).toInt(),
          ),
          isRead: row['isRead'] == true,
          destination: decision
              ? NotificationDestination.none
              : NotificationDestination.track,
        ),
      );
    }
    _notifications.removeWhere((n) => n.id.startsWith('destination:'));
    _notifications.addAll(notifications);
    notifyListeners();
    for (final notification in notifications) {
      if (_seenDestinationEvents.add(notification.id) && !notification.isRead) {
        _destinationEvents.add(notification.description);
      }
    }
  }

  static const _requestPath = '/v2/destination-requests/current';

  void _applyRequest(Map<String, dynamic> data) {
    final raw = data['request'];
    final request = raw is Map<String, dynamic>
        ? DestinationRequest.fromJson(raw)
        : null;
    destinationRequest = request;
    destinationRequestError = null;
    notifyListeners();
    if (request != null &&
        request.isPending &&
        _seenDestinationEvents.add(request.id) &&
        !request.isRead) {
      _destinationEvents.add(
        '${request.caregiverName} sent you a destination: ${request.destinationName}.',
      );
    }
  }

  Future<void> reloadDestinationRequest() async {
    final generation = _generation;
    final data = await api.request('GET', _requestPath);
    if (generation == _generation) _applyRequest(data);
  }

  Future<void> respondToDestinationRequest(String id, String action) async {
    final generation = _generation;
    final data = await api.request(
      'POST',
      '/v2/destination-requests/${Uri.encodeComponent(id)}/respond',
      {'action': action},
    );
    if (generation == _generation) _applyRequest(data);
  }

  Future<void> _destinationResponse(String id, String action) async {
    final generation = _generation;
    try {
      final result = await api.request(
        'POST',
        '/v2/destination-notifications/${Uri.encodeComponent(id.substring('destination:'.length))}/respond',
        {'action': action},
      );
      if (result['accepted'] != true) {
        throw const SecureApiException('Notification update not confirmed.');
      }
      if (generation != _generation) return;
      final data = await api.request('GET', '/v2/destination-notifications');
      if (generation == _generation) _applyDestinations(data);
    } catch (_) {
      if (generation == _generation) {
        errorMessage = 'Notification update not confirmed. Please retry.';
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    AppSessionService.instance.removeListener(_sessionChanged);
    _generation++;
    unawaited(_subscription?.cancel());
    unawaited(_destinationSubscription?.cancel());
    unawaited(_emergencyEvents.close());
    unawaited(_destinationEvents.close());
    super.dispose();
  }
}
