/// "Credentials to replace" after somebody lost access to shared Vaults. The
/// list is made on this device from the Vaults it can open; no secret is
/// shown, copied or stored, and ticks stay on this device.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_controller.dart';
import '../../cloud/credential_replacement_reader.dart';
import '../../domain/credential_replacement.dart';
import '../../domain/models.dart';
import '../../l10n/l10n.dart';
import '../../storage/replacement_ticks_store.dart';
import '../admin_reauth.dart';
import '../app_notice.dart';
import '../app_shell.dart' show editRecordOfOpenVault;
import '../app_theme.dart';
import 'team_vaults.dart' show teamVaultDisplayName;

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

/// Reads every Vault this device has open, the selected one left as it is.
/// [knownVaultIds] are Vaults the person is known to have had, so that the
/// ones this device cannot open are counted.
Future<ReplacementList> loadCredentialReplacements(
  AppController app, {
  required String userId,
  Set<String> knownVaultIds = const {},
}) async {
  try {
    await app.refreshVaultMemberships();
  } catch (_) {
    // An out-of-date membership makes that Vault count as not readable.
  }
  final api = app.api;
  final identity = app.identity;
  final instance = app.instance;
  if (api == null || identity == null || instance == null) {
    return ReplacementList(unopenedVaults: knownVaultIds.length);
  }
  final scope = app.authScopeToken;
  final rows = <ReplacementRow>[];
  final opened = <String>{};
  final failed = <String>{};
  Object? failure;
  var read = 0;
  var unreadable = 0;
  for (final vault in app.vaults.toList()) {
    opened.add(vault.id);
    final keys = app.vaultReadKeys(vault.id);
    try {
      if (keys.isEmpty) {
        failed.add(vault.id);
        continue;
      }
      final reading = await readVaultForReplacement(
        api: api,
        crypto: app.crypto,
        identity: identity,
        serverSpaceId: instance.serverSpaceId,
        vault: vault,
        keys: keys,
        userId: userId,
      );
      read++;
      if (reading == null) continue;
      rows.addAll(reading.rows);
      unreadable += reading.unreadable;
    } catch (error) {
      failure = error;
      failed.add(vault.id);
    } finally {
      for (final key in keys.values) {
        key.fillRange(0, key.length, 0);
      }
    }
    if (app.authScopeToken != scope || app.workspaceLocked) {
      throw StateError(_workspaceChanged);
    }
  }
  // Nothing at all could be read: say why instead of showing an empty list.
  if (read == 0 && failure != null) throw failure;
  return ReplacementList(
    rows: rows,
    unopenedVaults: {...knownVaultIds.difference(opened), ...failed}.length,
    unreadableRecords: unreadable,
  );
}

/// Never shown: the panel closes itself when its account or lock state goes.
const _workspaceChanged = 'The workspace changed while the list was made.';

Future<void> showCredentialReplacementPanel(
  BuildContext context, {
  required AppController app,
  required String userId,
  required String username,
  Set<String> knownVaultIds = const {},
}) => showAdminSideSheet(
  context: context,
  app: app,
  title: context.l10n.credReplaceTitle(username),
  closeKey: 'cred_replace_close',
  builder: (_) => CredentialReplacementPanel(
    app: app,
    userId: userId,
    load: () => loadCredentialReplacements(
      app,
      userId: userId,
      knownVaultIds: knownVaultIds,
    ),
  ),
);

class CredentialReplacementPanel extends StatefulWidget {
  const CredentialReplacementPanel({
    required this.app,
    required this.userId,
    required this.load,
    this.store,
    super.key,
  });

  final AppController app;
  final String userId;
  final ReplacementLoader load;
  final ReplacementTicksStore? store;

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

  String _vaultName(ReplacementRow row) =>
      teamVaultDisplayName(app, row.vaultId);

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
      await editRecordOfOpenVault(
        context,
        app,
        recordId: row.recordId,
        hostProtocol: row.protocol,
      );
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
