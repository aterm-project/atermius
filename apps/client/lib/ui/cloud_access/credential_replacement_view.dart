import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_controller.dart';
import '../../domain/credential_replacement.dart';
import '../../domain/models.dart';
import '../../l10n/l10n.dart';
import '../../storage/replacement_ticks_store.dart';
import '../admin_reauth.dart';
import '../app_notice.dart';
import '../app_theme.dart';

class ReplacementList {
  const ReplacementList({
    this.rows = const [],
    this.unopenedVaults = 0,
    this.unreadableRecords = 0,
  });

  final List<ReplacementRow> rows;
  final int unopenedVaults;
  final int unreadableRecords;
}

typedef ReplacementLoader = Future<ReplacementList> Function();

class CredentialReplacementPanel extends StatefulWidget {
  const CredentialReplacementPanel({
    required this.app,
    required this.userId,
    required this.load,
    required this.onEdit,
    required this.vaultName,
    this.store,
    super.key,
  });

  final AppController app;
  final String userId;
  final ReplacementLoader load;
  final String Function(String vaultId) vaultName;
  final ReplacementTicksStore? store;

  /// Called after the row's Vault is selected. Open the editor with the
  /// detail sheet's context so it stays in that sheet's dialog frame.
  final Future<void> Function(BuildContext context, ReplacementRow row) onEdit;

  @override
  State<CredentialReplacementPanel> createState() =>
      _CredentialReplacementPanelState();
}

class _CredentialReplacementPanelState
    extends State<CredentialReplacementPanel> {
  late final ReplacementTicksStore _store =
      widget.store ?? createReplacementTicksStore();

  /// Row key to the membership version the access ended with when ticked, so
  /// that a tick does not outlive a later removal of the same person.
  final _ticks = ValueNotifier<Map<String, int>>(const {});
  ReplacementList? _list;
  Object? _error;
  bool _loading = false;
  bool _showDone = false;

  AppController get app => widget.app;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _ticks.dispose();
    super.dispose();
  }

  Future<Map<String, int>> _readTicks() async {
    try {
      final json = jsonDecode(await _store.read() ?? '{}') as Map;
      return json.cast<String, int>();
    } catch (_) {
      return {};
    }
  }

  Future<void> _load() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    final ticks = await _readTicks();
    ReplacementList? list;
    Object? error;
    try {
      list = await widget.load();
    } catch (caught) {
      error = caught;
    }
    if (!mounted) return;
    _ticks.value = ticks;
    setState(() {
      _loading = false;
      _error = error;
      _list = list ?? _list;
    });
  }

  bool _ticked(ReplacementRow row) =>
      row.lostAt != null &&
      _ticks.value[row.tickKey(widget.userId)] == row.lostAt;

  bool _done(ReplacementRow row) => row.changed || _ticked(row);

  Future<void> _tick(ReplacementRow row, bool done) async {
    final key = row.tickKey(widget.userId);
    // Another panel may have written since this one opened.
    final ticks = await _readTicks();
    if (done) {
      ticks[key] = row.lostAt!;
    } else {
      ticks.remove(key);
    }
    try {
      await _store.write(jsonEncode(ticks));
    } catch (error) {
      if (mounted) AppNotices.of(context).show(app.friendlyError(error));
      return;
    }
    if (!mounted) return;
    _ticks.value = ticks;
    setState(() {});
  }

  String _vaultName(ReplacementRow row) => widget.vaultName(row.vaultId);

  String _status(AppLocalizations l10n, ReplacementRow row) => row.changed
      ? l10n.credReplaceChanged
      : _ticked(row)
      ? l10n.credReplaceTicked
      : row.lostAt == null
      ? l10n.credReplaceStillHasAccess
      : row.addedLater
      ? l10n.credReplaceAddedLater
      : l10n.credReplacePending;

  /// Names, addresses and Vaults only.
  Future<void> _copy(List<ReplacementRow> rows) async {
    final text = [
      for (final row in rows) ...[
        '${row.name} [${_vaultName(row)}]',
        for (final host in row.hosts) '  ${host.name}  ${host.address}',
      ],
    ].join('\n');
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) AppNotices.of(context).show(context.l10n.credReplaceCopied);
  }

  bool _canEdit(ReplacementRow row) => app.vaults.any(
    (vault) =>
        vault.id == row.vaultId && vault.canWrite && vault.status == 'active',
  );

  /// Pressing Edit is the only thing that selects another Vault: the existing
  /// editors work on the open one.
  Future<void> _edit(BuildContext context, ReplacementRow row) async {
    try {
      if (app.activeVault?.id != row.vaultId &&
          await app.selectVaultForOperation(row.vaultId) == null) {
        return;
      }
      if (!context.mounted) return;
      await widget.onEdit(context, row);
      // The list is read from the server, so the change has to be there.
      await app.syncNow();
    } catch (error) {
      if (context.mounted) {
        AppNotices.of(context).show(app.friendlyError(error));
      }
    }
    if (mounted) await _load();
  }

  Future<void> _openRow(ReplacementRow row) => showAdminSideSheet(
    context: context,
    app: app,
    title: row.name,
    closeKey: 'cred_replace_detail_close',
    builder: (context) => ValueListenableBuilder(
      valueListenable: _ticks,
      builder: (context, _, _) {
        final l10n = context.l10n;
        final muted = TextStyle(fontSize: 12, color: context.palette.muted);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _status(l10n, row),
              key: const ValueKey('cred_replace_status'),
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Text(
              row.kind == AuthKind.password
                  ? l10n.credReplacePassword
                  : l10n.credReplaceKey,
            ),
            Text(_vaultName(row), style: muted),
            const SizedBox(height: 12),
            for (final host in row.hosts)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(host.name),
                    Text(host.address, style: muted),
                  ],
                ),
              ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (_canEdit(row))
                  FilledButton(
                    key: const ValueKey('cred_replace_edit'),
                    onPressed: () => unawaited(_edit(context, row)),
                    child: Text(l10n.credReplaceEdit),
                  ),
                if (!row.changed && row.lostAt != null)
                  FilledButton.tonal(
                    key: const ValueKey('cred_replace_tick'),
                    onPressed: () => unawaited(_tick(row, !_ticked(row))),
                    child: Text(
                      _ticked(row)
                          ? l10n.credReplaceMarkOpen
                          : l10n.credReplaceMarkDone,
                    ),
                  ),
              ],
            ),
          ],
        );
      },
    ),
  );

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = context.palette;
    final muted = TextStyle(fontSize: 12, color: palette.muted);
    final list = _list;
    final all = list?.rows ?? const <ReplacementRow>[];
    final done = all.where(_done).length;
    final rows = [
      for (final row in all)
        if (_done(row) == _showDone) row,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          alignment: WrapAlignment.spaceBetween,
          children: [
            SegmentedButton<bool>(
              key: const ValueKey('cred_replace_filter'),
              showSelectedIcon: false,
              segments: [
                ButtonSegment(
                  value: false,
                  label: Text(l10n.credReplaceOpen('${all.length - done}')),
                ),
                ButtonSegment(
                  value: true,
                  label: Text(l10n.credReplaceDone('$done')),
                ),
              ],
              selected: {_showDone},
              onSelectionChanged: (value) =>
                  setState(() => _showDone = value.first),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  key: const ValueKey('cred_replace_copy'),
                  tooltip: l10n.credReplaceCopy,
                  onPressed: rows.isEmpty ? null : () => unawaited(_copy(rows)),
                  icon: const Icon(Icons.copy_outlined, size: 18),
                ),
                IconButton(
                  key: const ValueKey('cred_replace_refresh'),
                  tooltip: l10n.credReplaceRefresh,
                  onPressed: _loading ? null : () => unawaited(_load()),
                  icon: const Icon(Icons.restart_alt_rounded, size: 18),
                ),
              ],
            ),
          ],
        ),
        if (_loading) const LinearProgressIndicator(),
        if (_error case final error?)
          Text(
            adminErrorText(context, error),
            key: const ValueKey('cred_replace_error'),
            style: TextStyle(color: palette.red),
          ),
        if (list != null && list.unopenedVaults > 0)
          Text(
            l10n.credReplaceUnopened('${list.unopenedVaults}'),
            key: const ValueKey('cred_replace_unopened'),
            style: muted,
          ),
        if (list != null && list.unreadableRecords > 0)
          Text(
            l10n.credReplaceUnreadable('${list.unreadableRecords}'),
            key: const ValueKey('cred_replace_unreadable'),
            style: muted,
          ),
        const SizedBox(height: 8),
        if (list != null && rows.isEmpty)
          Text(l10n.credReplaceEmpty, style: muted)
        else if (rows.isNotEmpty)
          LayoutBuilder(
            builder: (context, constraints) {
              // Three columns leave a few letters each on a phone.
              final columns = constraints.maxWidth >= 480;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (columns)
                    _line([
                      Text(l10n.credReplaceColumnName, style: muted),
                      Text(l10n.credReplaceColumnHosts, style: muted),
                      Text(l10n.credReplaceColumnVault, style: muted),
                    ]),
                  for (final row in rows) _entry(context, row, columns),
                ],
              );
            },
          ),
      ],
    );
  }

  Widget _entry(BuildContext context, ReplacementRow row, bool columns) {
    final l10n = context.l10n;
    final muted = TextStyle(fontSize: 12, color: context.palette.muted);
    final cells = [
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(row.name, style: const TextStyle(fontSize: 13)),
          Text(_status(l10n, row), style: muted),
        ],
      ),
      Text(row.hosts.map((host) => host.name).join(', '), style: muted),
      Text(_vaultName(row), style: muted),
    ];
    return InkWell(
      key: ValueKey('cred_replace_row_${row.tickKey(widget.userId)}'),
      onTap: () => unawaited(_openRow(row)),
      child: columns
          ? _line(cells)
          : Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: cells,
              ),
            ),
    );
  }

  Widget _line(List<Widget> cells) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Row(
      children: [
        for (final cell in cells)
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(right: 10),
              child: cell,
            ),
          ),
      ],
    ),
  );
}
