import 'package:flutter/material.dart';

import '../../services/app_session_service.dart';
import '../../services/secure_api.dart';
import '../../theme/gabay_theme.dart';
import '../../widgets/shared/gabay_page_header.dart';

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

  bool get _filtered => _module != null || _status != null || _dates != null;

  void _clearFilters({bool includeSearch = false}) {
    _module = null;
    _status = null;
    _dates = null;
    if (includeSearch) {
      _search.clear();
      _query = '';
    }
    _load();
  }

  Widget _filter(
    String label,
    List<String> values,
    String? selected,
    ValueChanged<String?> change,
  ) {
    final g = context.gabay;
    return DropdownButtonFormField<String>(
      key: ValueKey('$label:$selected'),
      initialValue: selected ?? '',
      isExpanded: true,
      itemHeight: null,
      borderRadius: BorderRadius.circular(16),
      dropdownColor: g.surface,
      decoration: InputDecoration(
        labelText: label,
        filled: true,
        fillColor: g.chipBackground,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 14,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: selected == null ? g.border : g.accent),
        ),
      ),
      items: [
        const DropdownMenuItem(value: '', child: Text('All')),
        for (final value in values)
          DropdownMenuItem(value: value, child: Text(_label(value))),
      ],
      onChanged: _sameAccount
          ? (value) => change(value == '' ? null : value)
          : null,
    );
  }

  Widget _controls(BuildContext context) {
    final g = context.gabay;
    final dates = _dates;
    final format = MaterialLocalizations.of(context).formatCompactDate;
    final filters = [
      if (_module != null) _label(_module!),
      if (_status != null) _label(_status!),
      if (dates != null) '${format(dates.start)} – ${format(dates.end)}',
    ];
    final module = _filter('Module', _modules, _module, (value) {
      _module = value;
      _load();
    });
    final status = _filter('Status', _statuses, _status, (value) {
      _status = value;
      _load();
    });
    return _Panel(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: TextField(
              controller: _search,
              enabled: _sameAccount,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _submitSearch(),
              decoration: InputDecoration(
                hintText: 'Search activities...',
                filled: true,
                fillColor: g.chipBackground,
                contentPadding: const EdgeInsets.symmetric(vertical: 14),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: BorderSide(color: g.border),
                ),
                prefixIcon: IconButton(
                  tooltip: 'Search',
                  onPressed: _sameAccount ? _submitSearch : null,
                  icon: const Icon(Icons.search_rounded),
                ),
                suffixIcon: ValueListenableBuilder(
                  valueListenable: _search,
                  builder: (context, value, _) => value.text.isEmpty
                      ? const SizedBox.shrink()
                      : IconButton(
                          tooltip: 'Clear search',
                          icon: const Icon(Icons.close_rounded),
                          onPressed: _sameAccount
                              ? () {
                                  _search.clear();
                                  _submitSearch();
                                }
                              : null,
                        ),
                ),
              ),
            ),
          ),
          Divider(height: 1, color: g.border, indent: 16, endIndent: 16),
          ExpansionTile(
            key: const PageStorageKey('activityFilters'),
            leading: Icon(Icons.tune_rounded, color: g.accent),
            title: const Text(
              'Filters',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
            subtitle: filters.isEmpty
                ? null
                : Text(filters.join(' · '), style: TextStyle(color: g.heading)),
            shape: const Border(),
            childrenPadding: const EdgeInsets.fromLTRB(12, 10, 12, 14),
            children: [
              LayoutBuilder(
                builder: (context, size) {
                  final stacked =
                      size.maxWidth <
                      MediaQuery.textScalerOf(context).scale(16) * 23;
                  return Flex(
                    direction: stacked ? Axis.vertical : Axis.horizontal,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (stacked) module else Expanded(child: module),
                      const SizedBox(width: 12, height: 16),
                      if (stacked) status else Expanded(child: status),
                    ],
                  );
                },
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: _sameAccount ? _pickDates : null,
                  icon: const Icon(Icons.date_range_outlined, size: 20),
                  label: Text(
                    dates == null
                        ? 'Date range'
                        : '${format(dates.start)} – ${format(dates.end)}',
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
              if (_filtered)
                TextButton(
                  onPressed: _sameAccount ? _clearFilters : null,
                  child: const Text('Clear filters'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _feedback(BuildContext context) {
    final error = _error;
    final reset = _filtered || _query.isNotEmpty;
    final g = context.gabay;
    return Semantics(
      liveRegion: true,
      child: _Panel(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            children: [
              Icon(
                error == null
                    ? Icons.manage_search_rounded
                    : Icons.error_outline_rounded,
                size: 42,
                color: error == null ? g.accent : g.danger,
              ),
              const SizedBox(height: 12),
              Text(
                error == null ? 'No activities found' : 'Activity unavailable',
                textAlign: TextAlign.center,
                style: GabayTheme.sectionTitle(context),
              ),
              const SizedBox(height: 6),
              Text(
                error ??
                    (reset
                        ? 'Try another search or clear your filters.'
                        : 'New activity will appear here.'),
                textAlign: TextAlign.center,
                style: GabayTheme.bodyMedium(context),
              ),
              if (_sameAccount && (error != null || reset)) ...[
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: error != null
                      ? _load
                      : () => _clearFilters(includeSearch: true),
                  child: Text(
                    error != null ? 'Retry' : 'Reset search and filters',
                    textAlign: TextAlign.center,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final g = context.gabay;
    return Scaffold(
      backgroundColor: Color.alphaBlend(
        g.surface.withValues(alpha: .3),
        g.scaffoldBackground,
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: Column(
            children: [
              const GabayPageHeader(title: 'Activity Logs'),
              Expanded(
                child: SafeArea(
                  top: false,
                  child: ListView(
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                    children: [
                      _controls(context),
                      const SizedBox(height: 20),
                      if (_events.isNotEmpty) ...[
                        Semantics(
                          header: true,
                          child: Text(
                            _filtered || _query.isNotEmpty
                                ? 'Results'
                                : 'Recent activity',
                            style: GabayTheme.sectionTitle(context),
                          ),
                        ),
                        const SizedBox(height: 12),
                      ],
                      for (final event in _events)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: _ActivityCard(event),
                        ),
                      if (_loading)
                        const _ActivitySkeleton()
                      else if (_events.isEmpty)
                        _feedback(context)
                      else if (_next != null)
                        OutlinedButton(
                          onPressed: () => _load(more: true),
                          child: const Text('Load more'),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Panel extends StatelessWidget {
  const _Panel({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final g = context.gabay;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: g.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: g.border),
        boxShadow: [
          BoxShadow(
            color: g.shadow.withValues(alpha: .05),
            offset: const Offset(0, 4),
            blurRadius: 12,
          ),
        ],
      ),
      child: child,
    );
  }
}

class _ActivityCard extends StatelessWidget {
  const _ActivityCard(this.event);
  final Map<String, dynamic> event;

  static const _icons = {
    'account': Icons.manage_accounts_outlined,
    'navigation': Icons.near_me_outlined,
    'profile': Icons.badge_outlined,
    'connections': Icons.people_outline_rounded,
    'devices': Icons.devices_rounded,
    'safety': Icons.shield_outlined,
  };

  Widget _badge(String label, Color color, Color background) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
    decoration: BoxDecoration(
      color: background,
      borderRadius: BorderRadius.circular(12),
    ),
    child: Text(
      label,
      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: color),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final g = context.gabay;
    final type = Theme.of(context).textTheme;
    final module = event['module'] as String;
    final status = event['status'] as String;
    final tone = switch (status) {
      'accepted' || 'completed' || 'arrived' || 'resolved' => g.success,
      'pending' || 'paused' || 'open' => g.warning,
      'declined' || 'revoked' || 'not_arrived' || 'cancelled' => g.danger,
      _ => g.heading,
    };
    final date = DateTime.tryParse(
      event['created_at'] as String? ?? '',
    )?.toLocal();
    final strings = MaterialLocalizations.of(context);
    final actor = (event['actor_name'] as String?)?.trim();
    final id = event['actor_id'] as String?;
    final role = _label(event['actor_role'] as String? ?? 'system');
    final secondary = type.bodyMedium?.copyWith(color: g.textSecondary);
    Widget detail(IconData icon, String text) => Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(icon, size: 17, color: g.textSecondary),
        ),
        const SizedBox(width: 8),
        Expanded(child: Text(text, style: secondary)),
      ],
    );
    return _Panel(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: g.accentTint,
                    borderRadius: BorderRadius.circular(13),
                  ),
                  child: Icon(
                    _icons[module] ?? Icons.history_rounded,
                    color: g.accent,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        event['description'] as String,
                        style: type.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                          height: 1.35,
                          color: g.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 9),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          _badge(_label(module), g.heading, g.chipBackground),
                          _badge(
                            _label(status),
                            Color.alphaBlend(
                              g.textPrimary.withValues(alpha: .16),
                              tone,
                            ),
                            tone.withValues(alpha: .09),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
            Divider(height: 24, color: g.border),
            detail(
              Icons.person_outline_rounded,
              actor != null && actor.isNotEmpty ? '$actor · $role' : role,
            ),
            if (id != null && id.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(left: 25, top: 3),
                child: Text(
                  'ID: $id',
                  style: secondary?.copyWith(fontSize: 13, height: 1.4),
                ),
              ),
            if (date != null) ...[
              const SizedBox(height: 6),
              detail(
                Icons.schedule_rounded,
                '${strings.formatMediumDate(date)} · ${strings.formatTimeOfDay(TimeOfDay.fromDateTime(date))}',
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ActivitySkeleton extends StatelessWidget {
  const _ActivitySkeleton();

  @override
  Widget build(BuildContext context) {
    Widget line(double width) => FractionallySizedBox(
      widthFactor: width,
      child: Container(
        height: 14,
        decoration: BoxDecoration(
          color: context.gabay.chipBackground,
          borderRadius: BorderRadius.circular(8),
        ),
      ),
    );
    return Semantics(
      label: 'Loading activity logs',
      liveRegion: true,
      child: Column(
        children: [
          for (var i = 0; i < 3; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: _Panel(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          CircleAvatar(
                            radius: 20,
                            backgroundColor: context.gabay.accentTint,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                line(.9),
                                const SizedBox(height: 12),
                                line(.55),
                              ],
                            ),
                          ),
                        ],
                      ),
                      Divider(height: 24, color: context.gabay.border),
                      line(.75),
                      const SizedBox(height: 12),
                      line(.45),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

String _label(String token) {
  if (token == 'visually_impaired') return 'Navigator';
  return token
      .split('_')
      .where((part) => part.isNotEmpty)
      .map((part) => '${part[0].toUpperCase()}${part.substring(1)}')
      .join(' ');
}
