import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api/api_client.dart';
import '../app_controller.dart';
import '../credential_visibility/sensitive_clipboard.dart';
import '../domain/instance_access.dart';
import '../l10n/l10n.dart';
import 'admin_facts.dart';
import 'admin_table.dart';
import 'app_motion.dart';
import 'settings_scaffold.dart';

bool onlineCenterAvailable(AppController app) =>
    app.instance?.capabilities.contains('online_center_v1') ?? false;

typedef _Json = Map<String, dynamic>;

class OnlineCenter extends StatefulWidget {
  OnlineCenter.forAccount(this.app, {this.admin = false})
    : super(
        key: ValueKey((
          app,
          app.api,
          app.authScopeToken,
          admin,
          app.isInstanceAdmin,
        )),
      );

  final AppController app;
  final bool admin;

  @override
  State<OnlineCenter> createState() => _OnlineCenterState();
}

class _OnlineCenterState extends State<OnlineCenter> {
  final _search = TextEditingController();
  late final _scope = widget.app.authScopeToken;
  String _filter = '';
  String _query = '';
  int _offset = 0;
  _Json? _data;
  bool _busy = false;
  String? _error;
  String? _code;
  String? _codeId;
  bool _copied = false;

  String get _path => widget.admin ? '/api/v1/admin/online' : '/api/v1/online';
  bool get _current =>
      mounted &&
      widget.app.authScopeToken == _scope &&
      !widget.app.workspaceLocked &&
      (!widget.admin ||
          widget.app.canInstance(InstanceCapability.accountsRead));

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _code = null;
    _search.dispose();
    super.dispose();
  }

  Future<void> _load({
    int? offset,
    String? filter,
    String? search,
    Future<void> Function(ApiClient api)? change,
  }) async {
    if (!_current || _busy) return;
    final start = offset ?? _offset;
    final status = filter ?? _filter;
    final term = search ?? _query;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (change != null) {
        await widget.app.withActiveAccountRequest(change);
        if (!_current) return;
      }
      final result = await widget.app.withActiveAccountRequest(
        (api) => api.get(
          _path,
          query: {
            'offset': '$start',
            if (status.isNotEmpty) 'status': status,
            if (term.isNotEmpty) 'search': term,
          },
        ),
      );
      if (!_current) return;
      setState(() {
        if (!widget.admin && result['member_daily'] == 0) {
          _code = null;
          _codeId = null;
          _copied = false;
        }
        _data = result;
        _filter = status;
        _offset = start;
        _query = term;
      });
    } catch (error) {
      if (!_current) return;
      setState(
        () => _error = switch (error) {
          ApiException(code: 'ONLINE_SETTINGS_CHANGED') =>
            context.l10n.onlineChanged,
          ApiException(code: 'ONLINE_INVITATION_LIMIT') =>
            context.l10n.onlineLimitReached,
          _ => widget.app.friendlyError(error),
        },
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _issue() => _load(
    offset: 0,
    filter: '',
    change: (api) async {
      final result = await api.post('$_path/invitations');
      if (_current) {
        setState(() {
          _code = result['token'] as String;
          _codeId = result['id'] as String;
          _copied = false;
        });
      }
    },
  );

  // Only an explicit copy action can expose the one-time code. It stays
  // out of the invitation table, widget text and accessibility snapshots.
  Future<void> _copy() async {
    final token = _code;
    if (token == null || !_current) return;
    try {
      SensitiveClipboard.markSecret(token);
      await Clipboard.setData(ClipboardData(text: token));
      if (_current && _code == token) {
        setState(() {
          _code = null;
          _copied = true;
        });
      }
    } catch (error) {
      if (_current) setState(() => _error = widget.app.friendlyError(error));
    }
  }

  Future<void> _revoke(String id) async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ctx.l10n.revokeInvitation),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(ctx.l10n.cancel2),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(ctx.l10n.confirmRevokeInvitation),
          ),
        ],
      ),
    );
    if (!_current || confirmed != true) return;
    await _load(
      offset: 0,
      change: (api) async {
        await api.post('$_path/invitations/${Uri.encodeComponent(id)}/revoke');
        if (_current && _codeId == id) {
          setState(() {
            _codeId = null;
            _code = null;
            _copied = false;
          });
        }
      },
    );
  }

  Future<void> _edit(_Json settings) async {
    final update = await showAppDialog<_Json>(
      context: context,
      builder: (_) => OnlineSettingsDialog(settings: settings),
    );
    if (update == null || !_current || !widget.app.isInstanceAdmin) return;
    await _load(
      offset: 0,
      change: (api) async {
        await api.put('$_path/settings', update);
      },
    );
  }

  String _date(int seconds) => adminDate(
    context,
    DateTime.fromMillisecondsSinceEpoch(seconds * 1000, isUtc: true),
    time: true,
  );

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final data = _data;
    final statuses = {
      '': l.all,
      'pending': l.pending,
      'redeemed': l.consumed,
      'revoked': l.revoked,
      'expired': l.expired,
    };
    final settings = data?['settings'] as _Json?;
    final rows = (data?['invitations'] as List?)?.cast<_Json>() ?? [];
    final canRevoke =
        !widget.admin ||
        widget.app.canInstance(InstanceCapability.accountsWrite);
    final heading = AdminCard(
      title: widget.admin ? l.onlineCenter : l.onlineInvites,
      actions: [
        IconButton(
          tooltip: l.refresh,
          onPressed: _busy ? null : () => _load(),
          icon: const Icon(Icons.refresh),
        ),
        if (settings != null && widget.app.isInstanceAdmin)
          IconButton(
            tooltip: l.edit,
            onPressed: _busy ? null : () => _edit(settings),
            icon: const Icon(Icons.tune),
          ),
      ],
      children: [
        if (_busy) const LinearProgressIndicator(),
        if (_error case final String message)
          Text(
            message,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        if (data != null) ...[
          if ((data['notice'] as String).isNotEmpty) ...[
            Text(l.onlineNotice, style: Theme.of(context).textTheme.titleSmall),
            Text(data['notice'] as String),
            const Divider(height: 24),
          ],
          if (widget.admin) ...[
            Wrap(
              spacing: 16,
              runSpacing: 10,
              children: [
                for (final metric in {
                  'active': l.onlineActive,
                  'new_accounts': l.onlineNew,
                  'issued': l.onlineIssued,
                  'joined': l.onlineJoined,
                  'pending': l.invitationPending,
                }.entries)
                  SizedBox(
                    width: 155,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          metric.value,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        Text(
                          adminCount(data[metric.key] as int),
                          style: Theme.of(context).textTheme.headlineSmall,
                        ),
                      ],
                    ),
                  ),
              ],
            ),
            const Divider(height: 24),
            AdminLine(label: l.onlineLimit, value: '${data['member_daily']}'),
            AdminLine(
              label: l.onlineTotalLimit,
              value: '${settings!['instance_daily']}',
            ),
          ] else ...[
            if (data['member_daily'] == 0)
              Text(l.onlineOff)
            else
              AdminLine(
                label: l.onlineRemaining,
                value: '${data['remaining']}',
              ),
          ],
          AdminLine(label: l.onlineLifetime, value: '${data['lifetime_days']}'),
          if (!widget.admin && data['member_daily'] != 0) ...[
            const SizedBox(height: 8),
            Text(l.onlineInvitationHint),
            const SizedBox(height: 12),
            if (_code != null) ...[
              Text(
                '${l.accountInvitationCreated} · ${_codeId!.split('-').first}',
              ),
              Text(l.onlineCopyOnce),
              Wrap(
                spacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: _copy,
                    icon: const Icon(Icons.copy),
                    label: Text(l.copy),
                  ),
                  TextButton(
                    onPressed: () => setState(() => _code = null),
                    child: Text(l.close),
                  ),
                ],
              ),
            ] else ...[
              if (_copied)
                Text(
                  '${l.invitationTokenCopied} · ${_codeId!.split('-').first}',
                ),
              FilledButton.icon(
                onPressed: _busy || data['remaining'] == 0 ? null : _issue,
                icon: const Icon(Icons.person_add_outlined),
                label: Text(l.createInvitation),
              ),
            ],
          ],
        ],
      ],
    );
    final history = AdminCard(
      title: widget.admin ? l.onlineInvites : l.accountInvitations,
      children: [
        if (widget.admin)
          TextField(
            controller: _search,
            enabled: !_busy,
            decoration: InputDecoration(
              labelText: l.onlineFilter,
              suffixIcon: IconButton(
                tooltip: l.search,
                icon: const Icon(Icons.search),
                onPressed: _busy
                    ? null
                    : () => _load(offset: 0, search: _search.text.trim()),
              ),
            ),
            onSubmitted: (term) => _load(offset: 0, search: term.trim()),
          ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            for (final entry in statuses.entries)
              ChoiceChip(
                label: Text(entry.value),
                selected: entry.key == _filter,
                onSelected: _busy
                    ? null
                    : (_) => _load(offset: 0, filter: entry.key),
              ),
          ],
        ),
        if (rows.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text(l.onlineNoResults),
          ),
        for (final row in rows) ...[
          const Divider(height: 20),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      [
                        if (widget.admin) row['issuer'],
                        if (row['recipient'] != null) '→ ${row['recipient']}',
                        statuses[row['status']],
                      ].join(' · '),
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    Text(
                      '${l.created} ${_date(row['created'] as int)} · ${(row['id'] as String).split('-').first}',
                    ),
                    Text(
                      '${row['redeemed'] != null
                          ? l.consumed
                          : row['revoked'] != null
                          ? l.revoked
                          : l.expires} ${_date((row['redeemed'] ?? row['revoked'] ?? row['expires']) as int)}',
                    ),
                  ],
                ),
              ),
              if (canRevoke && row['status'] == 'pending')
                IconButton(
                  tooltip: l.revokeInvitation,
                  onPressed: _busy ? null : () => _revoke(row['id'] as String),
                  icon: const Icon(Icons.block_outlined),
                ),
            ],
          ),
        ],
        AdminPager(
          hasPrevious: _offset > 0,
          hasNext: data?['has_more'] == true,
          onPrevious: _busy ? null : () => _load(offset: _offset - 20),
          onNext: _busy ? null : () => _load(offset: _offset + 20),
        ),
      ],
    );
    final children = [
      heading,
      if (data != null &&
          (widget.admin ||
              rows.isNotEmpty ||
              _filter.isNotEmpty ||
              _offset > 0))
        history,
    ];
    return widget.admin
        ? SettingsCards(children: children)
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          );
  }
}

class OnlineSettingsDialog extends StatefulWidget {
  const OnlineSettingsDialog({super.key, required this.settings});
  final Map<String, dynamic> settings;
  @override
  State<OnlineSettingsDialog> createState() => _OnlineSettingsDialogState();
}

class _OnlineSettingsDialogState extends State<OnlineSettingsDialog> {
  final _form = GlobalKey<FormState>();
  late final _values = _Json.of(widget.settings);

  Widget _number(String key, String label, int min, int max) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: TextFormField(
      key: ValueKey(key),
      initialValue: '${widget.settings[key]}',
      keyboardType: TextInputType.number,
      decoration: InputDecoration(labelText: label, helperText: '$min – $max'),
      validator: (text) {
        final value = int.tryParse(text?.trim() ?? '');
        return value == null || value < min || value > max
            ? context.l10n.onlineRange
            : null;
      },
      onSaved: (text) => _values[key] = int.parse(text!.trim()),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return AlertDialog(
      title: Text(l.onlineCenter),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Form(
            key: _form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _number('member_daily', l.onlineLimit, 0, 100),
                _number('instance_daily', l.onlineTotalLimit, 1, 10000),
                _number('lifetime_days', l.onlineLifetime, 1, 30),
                Text(l.onlineDisableWarning),
                const SizedBox(height: 16),
                TextFormField(
                  initialValue: widget.settings['notice'] as String,
                  maxLength: 1000,
                  maxLines: 4,
                  decoration: InputDecoration(labelText: l.onlineNotice),
                  onSaved: (text) => _values['notice'] = text?.trim() ?? '',
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l.cancel2),
        ),
        FilledButton(
          onPressed: () {
            if (_form.currentState!.validate()) {
              _form.currentState!.save();
              Navigator.pop(context, _values);
            }
          },
          child: Text(l.save),
        ),
      ],
    );
  }
}
