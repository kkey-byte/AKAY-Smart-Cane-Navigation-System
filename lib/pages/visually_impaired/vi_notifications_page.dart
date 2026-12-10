import 'package:flutter/material.dart';

import '../../services/notification_service.dart';
import '../../widgets/notifications/notification_empty_state.dart';
import '../../widgets/shared/gabay_detail_page_scaffold.dart';

class ViNotificationsPage extends StatefulWidget {
  const ViNotificationsPage({super.key, this.service});

  final NotificationService? service;

  @override
  State<ViNotificationsPage> createState() => _ViNotificationsPageState();
}

class _ViNotificationsPageState extends State<ViNotificationsPage> {
  late final _service = widget.service ?? NotificationService.instance;
  bool _busy = false;
  String? _error;

  Future<void> _run(
    Future<void> Function() action, {
    bool openRoute = false,
  }) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
      if (openRoute && mounted) Navigator.of(context).pop();
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'The update could not be confirmed. Please try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => GabayDetailPageScaffold(
    title: 'Notifications',
    body: ListenableBuilder(
      listenable: _service,
      builder: (context, _) {
        final request = _service.destinationRequest;
        final error = _error ?? _service.destinationRequestError;
        if (request == null && error == null) {
          return const NotificationEmptyState();
        }
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (error != null) Semantics(liveRegion: true, child: Text(error)),
            if (request == null)
              TextButton(
                onPressed: _busy
                    ? null
                    : () => _run(_service.reloadDestinationRequest),
                child: const Text('Retry'),
              )
            else
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        request.isPending
                            ? 'Destination request'
                            : request.status == 'accepted'
                            ? 'Destination accepted'
                            : 'Destination declined',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const SizedBox(height: 8),
                      Text('${request.caregiverName} sent you a destination.'),
                      Text(request.destinationName),
                      if (request.address.isNotEmpty) Text(request.address),
                      if (_busy) const LinearProgressIndicator(),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          if (request.isPending) ...[
                            FilledButton(
                              onPressed: _busy
                                  ? null
                                  : () => _run(
                                      () =>
                                          _service.respondToDestinationRequest(
                                            request.id,
                                            'accept',
                                          ),
                                      openRoute: true,
                                    ),
                              child: const Text('Accept'),
                            ),
                            OutlinedButton(
                              onPressed: _busy
                                  ? null
                                  : () => _run(
                                      () =>
                                          _service.respondToDestinationRequest(
                                            request.id,
                                            'decline',
                                          ),
                                    ),
                              child: const Text('Decline'),
                            ),
                          ],
                          TextButton(
                            onPressed: _busy
                                ? null
                                : () => _run(
                                    () => _service.respondToDestinationRequest(
                                      request.id,
                                      request.isRead ? 'unread' : 'read',
                                    ),
                                  ),
                            child: Text(
                              request.isRead
                                  ? 'Mark as unread'
                                  : 'Mark as read',
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    ),
  );
}
