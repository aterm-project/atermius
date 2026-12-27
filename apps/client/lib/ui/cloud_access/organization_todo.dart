// What waits for an organization's owners and admins. Shown only when the
// server lists something.
import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_controller.dart';
import '../../cloud/cloud_access_service.dart';
import '../../l10n/l10n.dart';
import '../admin_reauth.dart';
import '../app_theme.dart';
import 'organization_dialog.dart';
import 'team_vaults.dart' show showVaultAccessDialog;
import 'vault_managers_dialog.dart';

typedef _Item = ({
  String kind,
  String vaultId,
  String owner,
  List<String> people,

  /// Managers who can take over, when the server names them.
  List<String>? managers,
});

const _kinds = [
  'waiting_for_owner',
  'rotations',
  'single_key_holder',
  'inactive_owner',
];

class OrganizationTodoSection extends StatefulWidget {
  const OrganizationTodoSection({
    required this.service,
    required this.orgId,
    required this.generation,
    super.key,
  });

  final CloudAccessService<AppController> service;
  final String orgId;

  /// Changes whenever the page read the organization again.
  final int generation;

  @override
  State<OrganizationTodoSection> createState() =>
      _OrganizationTodoSectionState();
}

class _OrganizationTodoSectionState extends State<OrganizationTodoSection> {
  List<_Item> _items = const [];
  Object? _error;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant OrganizationTodoSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.generation != widget.generation) unawaited(_load());
  }

  Future<void> _load() async {
    final request = ++_request;
    try {
      final json = await widget.service.api.orgTodo(widget.orgId);
      final items = <_Item>[
        for (final kind in _kinds)
          for (final entry in (json[kind] as List? ?? const []).cast<Map>())
            (
              kind: kind,
              vaultId: entry['vault_id'] as String,
              owner: entry['owner_username'] as String,
              people: (entry['usernames'] as List? ?? const []).cast<String>(),
              managers: (entry['managers'] as List?)?.cast<String>(),
            ),
      ];
      if (!mounted || request != _request) return;
      setState(() {
        _items = items;
        _error = null;
      });
    } catch (error) {
      if (!mounted || request != _request) return;
      setState(() => _error = error);
    }
  }

  String _kind(AppLocalizations l10n, String kind) => switch (kind) {
    'waiting_for_owner' => l10n.offboardTodoWaiting,
    'rotations' => l10n.offboardTodoRotation,
    'single_key_holder' => l10n.offboardTodoSingleHolder,
    _ => l10n.offboardTodoInactiveOwner,
  };

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = context.palette;
    if (_items.isEmpty && _error == null) return const SizedBox.shrink();
    return OrganizationSection(
      key: const ValueKey('org-todo'),
      title: l10n.offboardTodoTitle,
      icon: Icons.task_alt_rounded,
      tone: palette.complement,
      children: [
        if (_error case final error?)
          Text(
            adminErrorText(context, error),
            style: TextStyle(color: palette.red),
          ),
        if (_items.isNotEmpty)
          LayoutBuilder(
            builder: (context, constraints) =>
                constraints.maxWidth < 600 ? _list(context) : _table(context),
          ),
      ],
    );
  }

  String _people(AppLocalizations l10n, _Item item) => switch (item.managers) {
    final names? when widget.service.app.vaultManagersAvailable =>
      names.isEmpty
          ? l10n.vaultManagerNobodyCanTakeOver
          : l10n.vaultManagerCanTakeOver(names.join(', ')),
    _ => item.people.join(', '),
  };

  /// Four columns leave a few letters each on a phone.
  Widget _list(BuildContext context) {
    final l10n = context.l10n;
    final muted = TextStyle(
      fontSize: 12,
      color: context.palette.navigationLabel,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final item in _items)
          Padding(
            key: ValueKey('org-todo-${item.kind}-${item.vaultId}'),
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _kind(l10n, item.kind),
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                Text(widget.service.app.vaultNameFor(item.vaultId)),
                Text(l10n.offboardOwner(item.owner), style: muted),
                if (_people(l10n, item).isNotEmpty)
                  Text(_people(l10n, item), style: muted),
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: _actions(context, item),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _table(BuildContext context) {
    final l10n = context.l10n;
    final muted = TextStyle(
      fontSize: 12,
      color: context.palette.navigationLabel,
    );
    final showPeople = _items.any((item) => _people(l10n, item).isNotEmpty);
    return Table(
      columnWidths: {(showPeople ? 3 : 2): const IntrinsicColumnWidth()},
      defaultVerticalAlignment: TableCellVerticalAlignment.middle,
      children: [
        TableRow(
          children: [
            for (final title in [
              l10n.offboardTodoColumnIssue,
              l10n.offboardTodoColumnVault,
              if (showPeople) l10n.offboardTodoColumnPeople,
              '',
            ])
              _cell(Text(title, style: muted)),
          ],
        ),
        for (final item in _items)
          TableRow(
            key: ValueKey('org-todo-${item.kind}-${item.vaultId}'),
            children: [
              _cell(
                Text(
                  _kind(l10n, item.kind),
                  style: const TextStyle(fontSize: 13),
                ),
              ),
              _cell(
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.service.app.vaultNameFor(item.vaultId),
                      style: const TextStyle(fontSize: 13),
                    ),
                    Text(l10n.offboardOwner(item.owner), style: muted),
                  ],
                ),
              ),
              if (showPeople) _cell(Text(_people(l10n, item), style: muted)),
              _actions(context, item),
            ],
          ),
      ],
    );
  }

  /// Only the Vault's owner or a manager can act on it.
  Widget _actions(BuildContext context, _Item item) {
    final l10n = context.l10n;
    final app = widget.service.app;
    final vault = app.vaults
        .where((vault) => vault.id == item.vaultId)
        .firstOrNull;
    final owns = vault?.role == 'owner';
    if (!owns && !app.isActingVaultManager(vault)) {
      return const SizedBox.shrink();
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        TextButton(
          onPressed: () async {
            await showVaultAccessDialog(
              context,
              service: widget.service,
              vaultId: item.vaultId,
            );
            if (mounted) await _load();
          },
          child: Text(l10n.offboardOpen),
        ),
        if (owns &&
            item.kind == 'single_key_holder' &&
            app.vaultManagersAvailable)
          TextButton(
            key: ValueKey('org-todo-appoint-${item.vaultId}'),
            onPressed: () async {
              await showVaultManagersDialog(
                context,
                app: app,
                vaultId: item.vaultId,
              );
              if (mounted) await _load();
            },
            child: Text(l10n.vaultManagerAppoint),
          ),
      ],
    );
  }

  Widget _cell(Widget child) =>
      Padding(padding: const EdgeInsets.fromLTRB(0, 5, 10, 5), child: child);
}
