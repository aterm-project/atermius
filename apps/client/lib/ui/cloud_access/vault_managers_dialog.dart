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
import 'cloud_access_common.dart';

/// The devices in the way of appointing a manager. With [app] and [vaultId]
/// the list is read again, so that one of this account's own can be revoked
/// from here.
Future<void> showVaultUnreadyDevicesDialog(
  BuildContext context,
  List<VaultUnreadyDevice> devices, {
  AppController? app,
  String? vaultId,
}) => showAppDialog<void>(
  context: context,
  builder: (_) =>
      _UnreadyDevicesDialog(devices: devices, app: app, vaultId: vaultId),
);

class _UnreadyDevicesDialog extends StatefulWidget {
  const _UnreadyDevicesDialog({required this.devices, this.app, this.vaultId});

  final List<VaultUnreadyDevice> devices;
  final AppController? app;
  final String? vaultId;

  @override
  State<_UnreadyDevicesDialog> createState() => _UnreadyDevicesDialogState();
}

class _UnreadyDevicesDialogState extends State<_UnreadyDevicesDialog> {
  late List<VaultUnreadyDevice> _devices = widget.devices;
  List<VaultUnreadyDevice> _dormant = const [];
  bool _busy = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_reload());
  }

  /// A failed read keeps what is shown.
  Future<void> _reload() async {
    final app = widget.app, vaultId = widget.vaultId;
    if (app == null || vaultId == null) return;
    try {
      final overview = await app.loadVaultManagers(vaultId);
      if (!mounted) return;
      if (overview.unreadyDevices.isEmpty && _devices.isNotEmpty) {
        // Nothing is in the way any more.
        Navigator.pop(context);
        return;
      }
      setState(() {
        _devices = overview.unreadyDevices;
        _dormant = overview.dormantDevices;
      });
    } catch (_) {}
  }

  Future<void> _revoke(VaultUnreadyDevice device) async {
    final l10n = context.l10n;
    if (!await confirmCloudAction(
      context,
      title: l10n.revokeDevice2,
      message: l10n.nameWillLoseAccountAccessAnd(device.deviceName),
      action: l10n.revokeDevice,
    )) {
      return;
    }
    if (!mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.app!.revokeDevice(device.deviceId!);
      await _reload();
    } catch (error) {
      _error = error;
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final app = widget.app;
    return AlertDialog(
      key: const ValueKey('vault-manager-unready'),
      title: Text(l10n.vaultManagerDevicesTitle),
      content: SizedBox(
        width: appDialogWidth(context, 440),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_busy) const LinearProgressIndicator(),
              if (_error case final error?)
                Text(
                  app!.friendlyError(error),
                  style: TextStyle(color: context.palette.red),
                ),
              for (final device in _devices)
                _deviceRow(
                  context,
                  device,
                  onRevoke:
                      app != null &&
                          device.deviceId != null &&
                          device.deviceId != app.identity?.deviceId
                      ? () => unawaited(_revoke(device))
                      : null,
                  enabled: !_busy,
                ),
              ..._dormantDevices(context, _dormant),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.close),
        ),
      ],
    );
  }
}

/// Whose it is, which one and when it was last used.
Widget _deviceRow(
  BuildContext context,
  VaultUnreadyDevice device, {
  VoidCallback? onRevoke,
  bool enabled = true,
}) {
  final l10n = context.l10n;
  final used = device.lastUsed;
  return CloudRow(
    title: Text(device.username),
    subtitle: Text(
      [
        device.deviceName,
        if (used != null)
          l10n.devicesLastActive(
            MaterialLocalizations.of(context).formatShortDate(used.toLocal()),
          ),
      ].join(' · '),
    ),
    actions: [
      if (onRevoke != null)
        TextButton(
          key: ValueKey('vault-manager-revoke-${device.deviceId}'),
          style: TextButton.styleFrom(foregroundColor: context.palette.red),
          onPressed: enabled ? onRevoke : null,
          child: Text(l10n.revokeDevice),
        ),
    ],
  );
}

List<Widget> _dormantDevices(
  BuildContext context,
  List<VaultUnreadyDevice> devices,
) => [
  if (devices.isNotEmpty) ...[
    Padding(
      padding: const EdgeInsets.only(top: 14, bottom: 4),
      child: Text(
        context.l10n.vaultManagerDormantTitle,
        style: TextStyle(fontSize: 12, color: context.palette.muted),
      ),
    ),
    for (final device in devices) _deviceRow(context, device),
  ],
];

/// Appoints or removes a manager of the selected Vault. When devices are in
/// the way they are listed; other failures are thrown.
Future<void> changeVaultManager(
  BuildContext context,
  AppController app, {
  required String userId,
  required bool manager,
}) async {
  final vaultId = app.activeVault?.id;
  try {
    await app.setVaultManager(userId, manager);
  } on VaultManagerDevicesNotReady catch (error) {
    if (context.mounted) {
      await showVaultUnreadyDevicesDialog(
        context,
        error.devices,
        app: app,
        vaultId: vaultId,
      );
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
      scrollable: true,
      icon: Icon(
        Icons.admin_panel_settings_outlined,
        color: context.palette.orange,
      ),
      title: Text(l10n.vaultManagerTakeOverTitle(widget.vaultName)),
      content: SizedBox(
        width: appDialogWidth(context, 420),
        // Above the field: a label would cut a long name.
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(l10n.vaultManagerTakeOverType(widget.vaultName)),
            const SizedBox(height: 8),
            TextField(
              key: const ValueKey('vault-takeover-name'),
              autofocus: true,
              onChanged: (value) => setState(() => _typed = value),
              onSubmitted: (_) {
                if (_matches) Navigator.pop(context, true);
              },
            ),
          ],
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
  List<VaultUnreadyDevice> _dormant = const [];

  AppController get app => widget.app;

  @override
  void initState() {
    super.initState();
    unawaited(
      _run(() async {
        await app.refreshVaultMembers(vaultId: widget.vaultId);
        try {
          _dormant = (await app.loadVaultManagers(widget.vaultId))
              .dormantDevices;
        } catch (_) {
          // Only for information.
        }
      }),
    );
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
                  for (final member in editors)
                    _row(context, '${member['user_id']}', member),
                  ..._dormantDevices(context, _dormant),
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

  Widget _row(
    BuildContext context,
    String userId,
    Map<String, dynamic> member,
  ) {
    final l10n = context.l10n;
    final manager = app.isVaultManager(widget.vaultId, userId);
    return CloudRow(
      title: Text('${member['username'] ?? userId}'),
      subtitle: manager ? Text(l10n.vaultManagerBadge) : null,
      actions: [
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
