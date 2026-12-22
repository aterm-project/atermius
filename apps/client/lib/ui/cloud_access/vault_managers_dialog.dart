// Appointing Vault managers, the devices that are in the way, and the typed
// confirmation before a manager takes over.
import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_controller.dart';
import '../../domain/vault_managers.dart';
import '../../l10n/l10n.dart';
import '../app_density.dart';
import '../app_motion.dart';
import '../app_theme.dart';

Widget _cell(Widget child) =>
    Padding(padding: const EdgeInsets.fromLTRB(0, 5, 10, 5), child: child);

Future<void> showVaultUnreadyDevicesDialog(
  BuildContext context,
  List<VaultUnreadyDevice> devices,
) => showAppDialog<void>(
  context: context,
  builder: (dialogContext) {
    final l10n = dialogContext.l10n;
    final muted = TextStyle(fontSize: 12, color: dialogContext.palette.muted);
    return AlertDialog(
      key: const ValueKey('vault-manager-unready'),
      title: Text(l10n.vaultManagerDevicesTitle),
      content: SizedBox(
        width: appDialogWidth(dialogContext, 420),
        child: SingleChildScrollView(
          child: Table(
            children: [
              TableRow(
                children: [
                  _cell(Text(l10n.vaultManagerColumnPerson, style: muted)),
                  _cell(Text(l10n.vaultManagerColumnDevice, style: muted)),
                ],
              ),
              for (final device in devices)
                TableRow(
                  children: [
                    _cell(Text(device.username)),
                    _cell(Text(device.deviceName)),
                  ],
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: Text(l10n.close),
        ),
      ],
    );
  },
);

/// Appoints or removes a manager of the selected Vault. When devices are in
/// the way they are listed; other failures are thrown.
Future<void> changeVaultManager(
  BuildContext context,
  AppController app, {
  required String userId,
  required bool manager,
}) async {
  try {
    await app.setVaultManager(userId, manager);
  } on VaultManagerDevicesNotReady catch (error) {
    if (context.mounted) {
      await showVaultUnreadyDevicesDialog(context, error.devices);
    }
  }
}

/// True when the person typed the Vault's name.
Future<bool> confirmVaultTakeOver(
  BuildContext context,
  String vaultName,
) async =>
    await showAppDialog<bool>(
      context: context,
      builder: (_) => _TakeOverDialog(vaultName: vaultName),
    ) ==
    true;

class _TakeOverDialog extends StatefulWidget {
  const _TakeOverDialog({required this.vaultName});

  final String vaultName;

  @override
  State<_TakeOverDialog> createState() => _TakeOverDialogState();
}

class _TakeOverDialogState extends State<_TakeOverDialog> {
  String _typed = '';

  bool get _matches => _typed.trim() == widget.vaultName.trim();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      icon: Icon(
        Icons.admin_panel_settings_outlined,
        color: context.palette.orange,
      ),
      title: Text(l10n.vaultManagerTakeOverTitle(widget.vaultName)),
      content: SizedBox(
        width: appDialogWidth(context, 420),
        child: TextField(
          key: const ValueKey('vault-takeover-name'),
          autofocus: true,
          onChanged: (value) => setState(() => _typed = value),
          onSubmitted: (_) {
            if (_matches) Navigator.pop(context, true);
          },
          decoration: InputDecoration(
            labelText: l10n.vaultManagerTakeOverType(widget.vaultName),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(l10n.cloudAccessCancel),
        ),
        FilledButton(
          key: const ValueKey('vault-takeover-confirm'),
          style: FilledButton.styleFrom(
            backgroundColor: context.palette.orange,
          ),
          onPressed: _matches ? () => Navigator.pop(context, true) : null,
          child: Text(l10n.vaultManagerTakeOver),
        ),
      ],
    );
  }
}

/// The editors of [vaultId] with who of them is a manager. The Vault is
/// selected while the dialog is open, then the previous one again.
Future<void> showVaultManagersDialog(
  BuildContext context, {
  required AppController app,
  required String vaultId,
}) async {
  final previous = app.activeVault?.id;
  final selection = await app.selectVaultForOperation(vaultId);
  if (selection == null || !context.mounted) return;
  await showAppDialog<void>(
    context: context,
    builder: (_) => _ManagersDialog(app: app, vaultId: vaultId),
  );
  if (previous != null &&
      previous != vaultId &&
      app.vaultSelectionToken == selection) {
    await app.selectVault(previous);
  }
}

class _ManagersDialog extends StatefulWidget {
  const _ManagersDialog({required this.app, required this.vaultId});

  final AppController app;
  final String vaultId;

  @override
  State<_ManagersDialog> createState() => _ManagersDialogState();
}

class _ManagersDialogState extends State<_ManagersDialog> {
  bool _busy = true;
  Object? _error;

  AppController get app => widget.app;

  @override
  void initState() {
    super.initState();
    unawaited(_run(() => app.refreshVaultMembers(vaultId: widget.vaultId)));
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      _error = error;
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _change(String userId, bool manager) => _run(() async {
    if (app.activeVault?.id != widget.vaultId) return;
    await changeVaultManager(context, app, userId: userId, manager: manager);
    await app.refreshVaultMembers(vaultId: widget.vaultId);
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = context.palette;
    return AlertDialog(
      title: Text(
        l10n.vaultManagerDialogTitle(app.vaultNameFor(widget.vaultId)),
      ),
      content: SizedBox(
        width: appDialogWidth(context, 440),
        child: AnimatedBuilder(
          animation: app,
          builder: (context, _) {
            final editors = [
              for (final member in app.vaultMembers)
                if (app.activeVault?.id == widget.vaultId &&
                    member['role'] == 'editor' &&
                    member['state'] == 'active')
                  member,
            ];
            return SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_busy) const LinearProgressIndicator(),
                  if (_error case final error?)
                    Text(
                      app.friendlyError(error),
                      style: TextStyle(color: palette.red),
                    ),
                  if (editors.isEmpty && !_busy)
                    Text(l10n.vaultManagerNoEditors),
                  Table(
                    columnWidths: const {
                      0: FlexColumnWidth(),
                      1: IntrinsicColumnWidth(),
                    },
                    defaultVerticalAlignment: TableCellVerticalAlignment.middle,
                    children: [
                      for (final member in editors)
                        _row(context, '${member['user_id']}', member),
                    ],
                  ),
                ],
              ),
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: Text(l10n.close),
        ),
      ],
    );
  }

  TableRow _row(
    BuildContext context,
    String userId,
    Map<String, dynamic> member,
  ) {
    final l10n = context.l10n;
    final manager = app.isVaultManager(widget.vaultId, userId);
    return TableRow(
      children: [
        _cell(
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('${member['username'] ?? userId}'),
              if (manager)
                Text(
                  l10n.vaultManagerBadge,
                  style: TextStyle(fontSize: 12, color: context.palette.muted),
                ),
            ],
          ),
        ),
        TextButton(
          key: ValueKey('vault-manager-toggle-$userId'),
          onPressed: _busy ? null : () => unawaited(_change(userId, !manager)),
          child: Text(
            manager ? l10n.vaultManagerRemove : l10n.vaultManagerMake,
          ),
        ),
      ],
    );
  }
}
