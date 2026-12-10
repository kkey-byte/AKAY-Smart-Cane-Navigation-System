import 'package:flutter/material.dart';

import '../../services/app_session_service.dart';
import '../../services/secure_api.dart';
import '../../widgets/shared/gabay_detail_page_scaffold.dart';

class ActivityLogsPage extends StatefulWidget {
  const ActivityLogsPage({super.key, this.api});

  final SecureApi? api;

  @override
  State<ActivityLogsPage> createState() => _ActivityLogsPageState();
}

class _ActivityLogsPageState extends State<ActivityLogsPage> {
  static const _modules = [
    'account',
    'profile',
    'connections',
    'devices',
    'navigation',
    'safety',
  ];
  static const _statuses = [
    'active',
    'paused',
    'pending',
    'accepted',
    'declined',
    'revoked',
    'completed',
    'cancelled',
    'arrived',
    'not_arrived',
    'open',
    'acknowledged',
    'resolved',
    'false_alarm',
  ];
  final _session = AppSessionService.instance;
  late final _revision = _session.identityRevision;
  final _search = TextEditingController();
  final _events = <Map<String, dynamic>>[];
  String _query = '';
  String? _module;
  String? _status;
  DateTimeRange? _dates;
  String? _next;
  String? _error;
  bool _loading = false;
  int _request = 0;

  bool get _sameAccount => _revision == _session.identityRevision;

  @override
  void initState() {
    super.initState();
    _session.addListener(_accountChanged);
    _load();
  }

  void _accountChanged() {
    if (_sameAccount) return;
    setState(() {
      _events.clear();
      _next = null;
      _loading = false;
      _error = 'Your account changed. Reopen Activity Logs.';
    });
  }

  Future<void> _load({bool more = false}) async {
    if (!_sameAccount || (more && (_loading || _next == null))) return;
    final request = ++_request;
    final dates = _dates;
    final cursor = _next;
    setState(() {
      if (!more) {
        _events.clear();
        _next = null;
      }
      _loading = true;
      _error = null;
    });
    try {
      final uri = Uri(
        path: '/v2/activity-logs',
        queryParameters: {
          if (_query.isNotEmpty) 'search': _query,
          'module': ?_module,
          'status': ?_status,
          if (dates != null) 'from': dates.start.toUtc().toIso8601String(),
          if (dates != null)
            'until': DateTime(
              dates.end.year,
              dates.end.month,
              dates.end.day + 1,
            ).toUtc().toIso8601String(),
          if (more && cursor != null) 'before': cursor,
        },
      );
      final result = await (widget.api ?? SecureApi.instance).request(
        'GET',
        uri.toString(),
      );
      if (!mounted || !_sameAccount || request != _request) return;
      setState(() {
        _events.addAll((result['events'] as List).cast<Map<String, dynamic>>());
        _next = result['next'] as String?;
        _loading = false;
      });
    } catch (_) {
      if (!mounted || !_sameAccount || request != _request) return;
      setState(() {
        _events.clear();
        _next = null;
        _loading = false;
        _error = 'Activity logs could not be loaded. Try again.';
      });
    }
  }

  @override
  void dispose() {
    _session.removeListener(_accountChanged);
    _search.dispose();
    super.dispose();
  }

  void _submitSearch() {
    _query = _search.text.trim();
    _load();
  }

  Future<void> _pickDates() async {
    final dates = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2000),
      lastDate: DateTime.now(),
      initialDateRange: _dates,
    );
    if (!mounted || !_sameAccount || dates == null) return;
    _dates = dates;
    await _load();
  }

  String _label(String token) {
    if (token == 'visually_impaired') return 'Navigator';
    return token
        .split('_')
        .where((part) => part.isNotEmpty)
        .map((part) => '${part[0].toUpperCase()}${part.substring(1)}')
        .join(' ');
  }

  Widget _filter(
    String label,
    List<String> values,
    String? selected,
    ValueChanged<String?> change,
  ) => DropdownButtonFormField<String>(
    key: ValueKey('$label:$selected'),
    initialValue: selected ?? '',
    isExpanded: true,
    decoration: InputDecoration(labelText: label),
    items: [
      const DropdownMenuItem(value: '', child: Text('All')),
      for (final value in values)
        DropdownMenuItem(value: value, child: Text(_label(value))),
    ],
    onChanged: _sameAccount
        ? (value) => change(value == '' ? null : value)
        : null,
  );

  Widget _event(BuildContext context, Map<String, dynamic> event) {
    final type = Theme.of(context).textTheme;
    final localizations = MaterialLocalizations.of(context);
    final date = DateTime.tryParse(
      event['created_at'] as String? ?? '',
    )?.toLocal();
    final role = _label(event['actor_role'] as String? ?? 'system');
    final actor = (event['actor_name'] as String?)?.trim();
    final actorId = event['actor_id'] as String?;
    final who = actor != null && actor.isNotEmpty ? actor : actorId ?? role;
    return GabayContentCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(event['description'] as String, style: type.titleMedium),
          const SizedBox(height: 6),
          Text(
            '${_label(event['module'] as String)} · ${_label(event['status'] as String)}',
          ),
          Text(who == role ? role : '$who · $role'),
          if (date != null)
            Text(
              '${localizations.formatMediumDate(date)} · ${localizations.formatTimeOfDay(TimeOfDay.fromDateTime(date))}',
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dates = _dates;
    final localizations = MaterialLocalizations.of(context);
    return GabayDetailPageScaffold(
      title: 'Activity Logs',
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          TextField(
            controller: _search,
            enabled: _sameAccount,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => _submitSearch(),
            decoration: InputDecoration(
              labelText: 'Search activity',
              suffixIcon: IconButton(
                tooltip: 'Search',
                onPressed: _sameAccount ? _submitSearch : null,
                icon: const Icon(Icons.search),
              ),
            ),
          ),
          ExpansionTile(
            title: const Text('Filters'),
            children: [
              _filter('Module', _modules, _module, (value) {
                _module = value;
                _load();
              }),
              const SizedBox(height: 8),
              _filter('Status', _statuses, _status, (value) {
                _status = value;
                _load();
              }),
              Wrap(
                spacing: 8,
                children: [
                  TextButton(
                    onPressed: _sameAccount ? _pickDates : null,
                    child: Text(
                      dates == null
                          ? 'Date range'
                          : '${localizations.formatCompactDate(dates.start)} to ${localizations.formatCompactDate(dates.end)}',
                    ),
                  ),
                  if (_module != null || _status != null || dates != null)
                    TextButton(
                      onPressed: _sameAccount
                          ? () {
                              _module = null;
                              _status = null;
                              _dates = null;
                              _load();
                            }
                          : null,
                      child: const Text('Clear filters'),
                    ),
                ],
              ),
            ],
          ),
          if (_loading)
            const LinearProgressIndicator(
              semanticsLabel: 'Loading activity logs',
            ),
          if (_error != null) ...[
            Semantics(liveRegion: true, child: Text(_error!)),
            if (_sameAccount)
              TextButton(onPressed: _load, child: const Text('Retry')),
          ],
          if (!_loading && _error == null && _events.isEmpty)
            const Text('No matching activity.'),
          for (final event in _events)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: _event(context, event),
            ),
          if (_next != null)
            TextButton(
              onPressed: _loading ? null : () => _load(more: true),
              child: const Text('Load more'),
            ),
        ],
      ),
    );
  }
}
