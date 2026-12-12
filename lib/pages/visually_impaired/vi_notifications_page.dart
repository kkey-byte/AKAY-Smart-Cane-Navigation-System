import 'package:flutter/material.dart';

import '../../models/destination_request.dart';
import '../../services/notification_service.dart';
import '../../theme/gabay_theme.dart';
import '../../widgets/notifications/notification_empty_state.dart';
import '../../widgets/shared/gabay_detail_page_scaffold.dart';

Future<bool?> showDestinationRequestDialog(
  BuildContext context,
  NotificationService service,
) => showDialog<bool>(
  context: context,
  builder: (_) => Dialog(
    insetPadding: const EdgeInsets.all(16),
    constraints: const BoxConstraints(maxWidth: 440),
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: _RequestContent(service: service, details: true),
    ),
  ),
);

class ViNotificationsPage extends StatelessWidget {
  const ViNotificationsPage({super.key, this.service});
  final NotificationService? service;

  @override
  Widget build(BuildContext context) => GabayDetailPageScaffold(
    title: 'Notifications',
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _RequestContent(service: service ?? NotificationService.instance),
      ],
    ),
  );
}

class _RequestContent extends StatefulWidget {
  const _RequestContent({required this.service, this.details = false});
  final NotificationService service;
  final bool details;

  @override
  State<_RequestContent> createState() => _RequestContentState();
}

class _RequestContentState extends State<_RequestContent> {
  bool _busy = false;
  String? _error;

  Future<void> _run(
    Future<void> Function() action, {
    bool accept = false,
  }) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
      if (accept && mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context, true);
      }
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

  Future<void> _viewAll() async {
    final accepted = await showDestinationRequestDialog(
      context,
      widget.service,
    );
    if (accepted == true &&
        mounted &&
        ModalRoute.of(context)?.isCurrent == true) {
      Navigator.of(context).maybePop();
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.service,
    builder: (context, _) {
      final request = widget.service.destinationRequest;
      final error = _error ?? widget.service.destinationRequestError;
      if (!widget.details && request == null && error == null) {
        return const NotificationEmptyState();
      }
      final title = switch (request?.status) {
        'accepted' => 'Destination accepted',
        'declined' => 'Destination declined',
        _ => 'Destination request',
      };
      final theme = Theme.of(context);
      final content = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              CircleAvatar(
                radius: 19,
                backgroundColor: theme.colorScheme.primaryContainer,
                foregroundColor: theme.colorScheme.onPrimaryContainer,
                child: const Icon(Icons.place_outlined, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    title,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
              if (widget.details)
                IconButton(
                  tooltip: 'Close',
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close),
                ),
            ],
          ),
          if (error != null)
            Semantics(
              liveRegion: true,
              child: Text(
                error,
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
          if (_busy) const LinearProgressIndicator(),
          if (request == null)
            if (error == null)
              const Text('This request is no longer available.')
            else
              TextButton(
                onPressed: _busy
                    ? null
                    : () => _run(widget.service.reloadDestinationRequest),
                child: const Text('Retry'),
              )
          else if (widget.details)
            ..._details(request)
          else ...[
            const SizedBox(height: 10),
            Text(
              request.destinationName,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyLarge,
            ),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  request.isRead ? 'Read' : 'Unread',
                  style: theme.textTheme.labelLarge,
                ),
                TextButton.icon(
                  onPressed: _viewAll,
                  label: const Text('View all'),
                  icon: const Icon(Icons.chevron_right),
                  iconAlignment: IconAlignment.end,
                ),
              ],
            ),
          ],
        ],
      );
      return widget.details
          ? content
          : GabayContentCard(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
              child: content,
            );
    },
  );

  List<Widget> _details(DestinationRequest request) {
    VoidCallback? respond(String action) => _busy
        ? null
        : () => _run(
            () =>
                widget.service.respondToDestinationRequest(request.id, action),
            accept: action == 'accept',
          );
    final name = request.destinationName.trim();
    final address = request.address.trim();
    final extra = address.startsWith('$name,')
        ? address.substring(name.length + 1).trimLeft()
        : address;
    return [
      const Divider(height: 28),
      Text('From ${request.caregiverName}'),
      const SizedBox(height: 12),
      Text(name, style: GabayTheme.sectionTitle(context)),
      if (extra.isNotEmpty && extra != name) ...[
        const SizedBox(height: 4),
        Text(extra),
      ],
      const SizedBox(height: 20),
      if (request.isPending) ...[
        FilledButton(onPressed: respond('accept'), child: const Text('Accept')),
        const SizedBox(height: 8),
        OutlinedButton(
          onPressed: respond('decline'),
          child: const Text('Decline'),
        ),
      ],
      TextButton(
        onPressed: respond(request.isRead ? 'unread' : 'read'),
        child: Text(request.isRead ? 'Mark as unread' : 'Mark as read'),
      ),
    ];
  }
}
