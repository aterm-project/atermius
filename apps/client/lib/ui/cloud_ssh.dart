import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../app_controller.dart';
import '../domain/models.dart';
import '../l10n/l10n.dart';
import '../mcp/mcp_ui.dart';
import '../ssh/cloud_ssh.dart';
import 'app_motion.dart';
import 'app_notice.dart';
import 'app_theme.dart';
import 'device_host_windows.dart';

/// Connects [host] by its Connection Source through the single dispatch
/// (`AppController.openTerminalTab`, design §13.3), which shows an
/// unavailable source as an error tab and never falls back.
///
/// The one rule kept here, because it is a preference of this account on
/// this device: an SSH Host whose source is unset follows "Use Server Sync
/// by default" (I4).
Future<void> connectHostWithSource(
  BuildContext context,
  AppController app,
  HostRecord host,
) async {
  // As saved now, for the protocol chosen ([host] may be a protocol view of
  // a multi-protocol Host; a plain record is its default protocol).
  final wanted = host;
  host =
      app.hosts
          .where((saved) => saved.id == wanted.id)
          .firstOrNull
          ?.tryForProtocol(wanted.protocol) ??
      wanted;
  if (host.protocol != HostProtocol.ssh ||
      host.connectionSource != null ||
      !app.canStartCloudSsh(host)) {
    await app.openTerminalTab(host);
    return;
  }
  final vaultId = app.currentVaultId;
  final accountId = app.session?.accountId;
  final api = app.api;
  final generation = app.vaultSelectionGeneration;
  bool current() =>
      !app.workspaceLocked &&
      app.currentVaultId == vaultId &&
      app.session?.accountId == accountId &&
      app.vaultSelectionGeneration == generation &&
      identical(app.api, api);
  final preferCloud = await app.prefersCloudSsh();
  if (!context.mounted || !current()) return;
  if (preferCloud && app.canStartCloudSsh(host)) {
    await app.openServerSyncTab(host);
  } else {
    await app.openTerminalTab(host);
  }
}

Future<void> confirmEndCloudSshTab(
  BuildContext context,
  AppController app,
  String id,
) async {
  final tab = app.terminalTabFor(id);
  if (tab?.canEndCloudSsh != true) return;
  final end = await showAppDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(context.l10n.cloudSshCloseTitle),
      content: Text(context.l10n.cloudSshCloseNotice),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(context.l10n.cancel),
        ),
        FilledButton(
          key: const ValueKey('cloud-ssh-end'),
          onPressed: () => Navigator.pop(context, true),
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(context).colorScheme.error,
            foregroundColor: Theme.of(context).colorScheme.onError,
          ),
          child: Text(context.l10n.cloudSshCloseWindow),
        ),
      ],
    ),
  );
  if (end != true ||
      !context.mounted ||
      !identical(app.terminalTabFor(id), tab)) {
    return;
  }
  await app.endCloudSshTab(id);
}

class CloudSshConnectionSetting extends StatefulWidget {
  const CloudSshConnectionSetting({super.key, required this.app});

  final AppController app;

  @override
  State<CloudSshConnectionSetting> createState() =>
      _CloudSshConnectionSettingState();
}

class _CloudSshConnectionSettingState extends State<CloudSshConnectionSetting> {
  late final _initialValue = widget.app.prefersCloudSsh();
  bool? _savedValue;
  bool _saving = false;

  Future<void> _save(bool value) async {
    setState(() => _saving = true);
    try {
      await widget.app.setPrefersCloudSsh(value);
      if (mounted) setState(() => _savedValue = value);
    } catch (error) {
      if (mounted) AppNotices.of(context).show(widget.app.friendlyError(error));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<bool>(
    future: _initialValue,
    builder: (context, snapshot) => SwitchListTile(
      key: const ValueKey('cloud-ssh-default-switch'),
      contentPadding: EdgeInsets.zero,
      title: Text(context.l10n.cloudSshDefaultTitle),
      subtitle: Text(context.l10n.cloudSshDefaultDescription),
      value: _savedValue ?? snapshot.data ?? false,
      onChanged: snapshot.hasData && !_saving ? _save : null,
    ),
  );
}

/// Supplies running cloud windows to the ordinary Host list.
class CloudSshHostList extends StatefulWidget {
  const CloudSshHostList({super.key, required this.app, required this.builder});
  final AppController app;
  final Widget Function(BuildContext, List<CloudSshSession>) builder;

  @override
  State<CloudSshHostList> createState() => _CloudSshHostListState();
}

class _CloudSshHostListState extends State<CloudSshHostList> {
  List<CloudSshSession> _sessions = [];
  Timer? _timer;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
    _timer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => unawaited(_refresh()),
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    final app = widget.app;
    if (_loading || app.workspaceLocked || !app.cloudSshAvailable) return;
    _loading = true;
    final vault = app.currentVaultId;
    final account = app.session?.accountId;
    final generation = app.vaultSelectionGeneration;
    final api = app.api!;
    bool current() =>
        mounted &&
        !app.workspaceLocked &&
        app.currentVaultId == vault &&
        app.session?.accountId == account &&
        app.vaultSelectionGeneration == generation &&
        identical(app.api, api);
    try {
      final sessions = await CloudSshApi(api, vault).list();
      if (current()) {
        setState(
          () => _sessions = sessions
              .where((session) => session.state == 'running')
              .toList(),
        );
      }
    } catch (_) {
      // Keep the last successful snapshot during a temporary network outage.
    } finally {
      _loading = false;
    }
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _sessions);
}

/// Re-enters a window behind an ordinary Host card: a Server Sync window
/// ([windows]) or a tab another device shares ([deviceWindows]). One window
/// opens at once; several show a chooser that also offers a new connection.
Future<void> openRunningCloudSshHost(
  BuildContext context,
  AppController app,
  HostRecord host,
  List<CloudSshSession> windows, {
  List<DeviceHostWindow> deviceWindows = const [],
}) async {
  if (windows.isEmpty && deviceWindows.isEmpty) return;
  if (windows.length == 1 && deviceWindows.isEmpty) {
    await app.joinCloudSshSession(windows.single);
    return;
  }
  if (windows.isEmpty && deviceWindows.length == 1) {
    await _openDeviceWindow(app, host, deviceWindows.single);
    return;
  }
  final vault = app.currentVaultId;
  final account = app.session?.accountId;
  final generation = app.vaultSelectionGeneration;
  final api = app.api;
  // Only Server Sync windows: the chooser and its new window stay as they
  // were. With another device's tabs the new connection follows the Host's
  // Connection Source.
  final cloudOnly = deviceWindows.isEmpty;
  final newCloudWindow = windows.isNotEmpty && app.canStartCloudSsh(host);
  final selection = await showAppDialog<String>(
    context: context,
    builder: (context) {
      final l10n = context.l10n;
      final muted = Theme.of(
        context,
      ).textTheme.bodySmall?.copyWith(color: context.palette.muted);
      return AlertDialog(
        title: Text(
          cloudOnly ? l10n.cloudSshChooseWindow : l10n.hostChooseWindow,
        ),
        content: SizedBox(
          width: 420,
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final window in windows)
                ListTile(
                  key: ValueKey('cloud-ssh-window-${window.id}'),
                  leading: Icon(
                    cloudOnly ? Icons.terminal : Icons.cloud_outlined,
                  ),
                  title: Text(window.windowName),
                  subtitle: cloudOnly
                      ? null
                      : Text(l10n.cloudSshStart, style: muted),
                  onTap: () => Navigator.pop(context, 'cloud:${window.id}'),
                ),
              for (final (index, window) in deviceWindows.indexed)
                ListTile(
                  key: ValueKey(
                    'device-host-window-${window.device.deviceId}-'
                    '${window.session.sessionId}',
                  ),
                  leading: Icon(_deviceIcon(window.device.platform)),
                  title: Text(
                    window.session.label ?? host.name,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    [
                      // Which protocol of a multi-protocol Host it shows.
                      if (host.isMultiProtocol)
                        ?window.hostProtocol?.label,
                      l10n.hostWindowOnDevice(window.device.name),
                      if (window.session.remoteController)
                        l10n.remoteDevicesControlled,
                    ].join(' · '),
                    overflow: TextOverflow.ellipsis,
                    style: muted,
                  ),
                  onTap: () => Navigator.pop(context, 'device:$index'),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l10n.cancel),
          ),
          if (!cloudOnly || newCloudWindow)
            FilledButton(
              key: const ValueKey('host-window-new'),
              onPressed: () => Navigator.pop(context, 'new'),
              child: Text(
                cloudOnly ? l10n.cloudSshNewWindow : l10n.hostNewConnection,
              ),
            ),
        ],
      );
    },
  );
  if (!context.mounted ||
      selection == null ||
      app.workspaceLocked ||
      app.currentVaultId != vault ||
      app.session?.accountId != account ||
      app.vaultSelectionGeneration != generation ||
      !identical(app.api, api)) {
    return;
  }
  if (selection == 'new') {
    if (newCloudWindow) {
      await app.openCloudSshTab(host);
    } else {
      await connectHostWithSource(context, app, host);
    }
  } else if (selection.startsWith('device:')) {
    final index = int.parse(selection.substring('device:'.length));
    await _openDeviceWindow(app, host, deviceWindows[index]);
  } else {
    final id = selection.substring('cloud:'.length);
    final session = windows.where((s) => s.id == id).firstOrNull;
    if (session != null) await app.joinCloudSshSession(session);
  }
}

/// Attaches to another device's tab, asking for control: the user opened
/// the Host to work in it. Web requesters (view-only grants, design §7.13)
/// and AI-driven actions (I29) only view.
Future<String?> _openDeviceWindow(
  AppController app,
  HostRecord host,
  DeviceHostWindow window,
) => app.openDeviceHostWindow(
  window.device.deviceId,
  window.session,
  host: host,
  control: !kIsWeb && !McpUiGuard.active,
);

IconData _deviceIcon(String platform) => switch (platform) {
  'android' || 'ios' => Icons.smartphone_outlined,
  'web' => Icons.language_rounded,
  _ => Icons.computer_outlined,
};
