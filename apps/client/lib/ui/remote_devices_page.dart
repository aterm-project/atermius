// Remote devices (design §7.7, §7.8, I33, I29): this account's devices with
// remote access, their status and key fingerprints, the sessions they share
// (View / Control, Files for a Host of this Vault) and console or serial
// sessions started on them. Starting a console or a serial session and
// taking control are out of reach of the MCP ui_* tools (McpUiProtected and
// McpUiGuard); viewing is not.
import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';

import '../app_controller.dart';
import '../domain/models.dart';
import '../l10n/l10n.dart';
import '../mcp/mcp_ui.dart';
import '../remote_access/attach/remote_session_host_protocol.dart';
import '../remote_access/attach/remote_tab_binding.dart';
import '../remote_access/contracts.dart';
import '../remote_access/core/remote_access_l10n.dart';
import 'app_density.dart';
import 'app_motion.dart';
import 'app_notice.dart';
import 'app_theme.dart';
import 'connection_source_field.dart';
import 'mcp_ui_protected.dart';
import 'surfaces.dart';

/// What the Remote devices page needs from the app.
abstract interface class RemoteDevicesHost {
  /// The account's remote clients, kept subscribed while the page is open.
  RemoteDirectory get directory;

  String? get selfDeviceId;

  /// This device's key fingerprint, to compare out of band (I19).
  String get selfKeyFingerprint;

  /// Desktop sessions can be attached (C5's opener is installed).
  bool get desktopAttachAvailable;

  /// The Host of this Vault a session on another device was opened for, as
  /// its view for the session's protocol, or null (quick connect, consoles,
  /// another Vault, a protocol the Host no longer offers): Files is offered
  /// only for such a Host that offers SSH (I33).
  HostRecord? hostOf(RemoteSessionInfo session);

  /// Opens [session] of [target] in a tab here. With [takeover] another
  /// device's control is taken (after the user confirmed).
  Future<void> openSession(
    RemoteTargetRef target,
    RemoteSessionInfo session, {
    required bool control,
    bool takeover = false,
  });

  /// Starts a shell, or opens [serialPort], on [deviceId] in a tab here.
  Future<void> openConsole(
    String deviceId, {
    String? serialPort,
    int baudRate = 115200,
  });

  Future<List<RemoteSerialPort>> listSerialPorts(String deviceId);

  /// Opens the files of [host] with this device's own SSH connection
  /// through [deviceId] (I33).
  Future<void> openFiles(HostRecord host, String deviceId);

  /// What the user is told when an action fails.
  String errorText(Object error, {String? deviceName});
}

/// [RemoteDevicesHost] over the app controller. [openFiles] belongs to the
/// shell, which owns the file tabs.
class AppRemoteDevicesHost implements RemoteDevicesHost {
  AppRemoteDevicesHost(this.app, {required this.onOpenFiles});

  final AppController app;
  final Future<void> Function(HostRecord host, String deviceId) onOpenFiles;

  @override
  RemoteDirectory get directory => app.remoteDirectory;

  @override
  String? get selfDeviceId => app.session?.deviceId ?? app.identity?.deviceId;

  @override
  String get selfKeyFingerprint {
    try {
      return app.remoteAccess.keyFingerprint;
    } on Object {
      return '';
    }
  }

  @override
  bool get desktopAttachAvailable => app.remoteDesktopAttachOpener != null;

  @override
  HostRecord? hostOf(RemoteSessionInfo session) {
    final hostId = session.hostId;
    final vaultId = session.vaultId;
    if (hostId == null || (vaultId != null && vaultId != app.currentVaultId)) {
      return null;
    }
    return hostViewForRemoteSession(
      app.hosts.where((host) => host.id == hostId).firstOrNull,
      session.protocol,
    );
  }

  @override
  Future<void> openSession(
    RemoteTargetRef target,
    RemoteSessionInfo session, {
    required bool control,
    bool takeover = false,
  }) async {
    final tabId = await app.openRemoteSession(
      target,
      session,
      control: control,
    );
    if (takeover && tabId != null) {
      await app.takeRemoteControl(tabId, takeover: true);
    }
  }

  @override
  Future<void> openConsole(
    String deviceId, {
    String? serialPort,
    int baudRate = 115200,
  }) => app.openRemoteConsole(
    deviceId,
    serialPort: serialPort,
    baudRate: baudRate,
  );

  @override
  Future<List<RemoteSerialPort>> listSerialPorts(String deviceId) =>
      app.listRemoteSerialPorts(deviceId);

  @override
  Future<void> openFiles(HostRecord host, String deviceId) =>
      onOpenFiles(host, deviceId);

  @override
  String errorText(Object error, {String? deviceName}) =>
      error is RemoteAccessException
      ? remoteAccessErrorText(error, deviceName: deviceName)
      : app.friendlyError(error);
}

/// Opens the Remote devices page as a side sheet of the current frame.
/// [consoleOnly] lists only devices that can start a console or serial
/// session ("Console on another device").
Future<void> showRemoteDevicesPage(
  BuildContext context,
  RemoteDevicesHost host, {
  bool consoleOnly = false,
}) => showAppDialog<void>(
  context: context,
  motion: AppDialogMotion.sideSheet,
  builder: (_) => RemoteDevicesPage(host: host, consoleOnly: consoleOnly),
);

const _baudRates = [
  1200,
  2400,
  4800,
  9600,
  19200,
  38400,
  57600,
  115200,
  230400,
  460800,
  921600,
];

class RemoteDevicesPage extends StatefulWidget {
  const RemoteDevicesPage({
    super.key,
    required this.host,
    this.consoleOnly = false,
    this.embedded = false,
  });

  final RemoteDevicesHost host;
  final bool consoleOnly;

  /// Without the side-sheet frame (tests and other containers).
  final bool embedded;

  @override
  State<RemoteDevicesPage> createState() => _RemoteDevicesPageState();
}

class _RemoteDevicesPageState extends State<RemoteDevicesPage>
    with RemoteDirectoryListening<RemoteDevicesPage> {
  final Set<String> _busy = {};
  bool _refreshing = false;

  RemoteDevicesHost get _host => widget.host;

  @override
  RemoteDirectory? get listenedDirectory => _host.directory;

  Future<void> _refresh() async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    try {
      await _host.directory.refresh();
    } on Object catch (error) {
      _notice(error);
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  void _notice(Object error, {String? deviceName}) {
    if (!mounted) return;
    AppNotices.of(context).show(
      _host.errorText(error, deviceName: deviceName),
      tone: AppNoticeTone.error,
    );
  }

  /// Runs [action] once at a time per [key]; errors become notices. With
  /// [opens], the sheet closes once the tab is open.
  Future<void> _run(
    String key,
    Future<void> Function() action, {
    String? deviceName,
    bool opens = true,
  }) async {
    if (!_busy.add(key)) return;
    setState(() {});
    var done = false;
    try {
      await action();
      done = true;
    } on Object catch (error) {
      _notice(error, deviceName: deviceName);
    } finally {
      _busy.remove(key);
      if (mounted) setState(() {});
    }
    if (done && opens && !widget.embedded && mounted) {
      unawaited(Navigator.of(context).maybePop());
    }
  }

  /// Spawning and taking control are the user's own actions (I29).
  bool get _refusedForAi => McpUiGuard.active;

  void _newConsole(RemoteDeviceView device) {
    if (_refusedForAi) return;
    unawaited(
      _run(
        'console:${device.deviceId}',
        () => _host.openConsole(device.deviceId),
        deviceName: device.name,
      ),
    );
  }

  Future<void> _serialPort(RemoteDeviceView device) async {
    if (_refusedForAi) return;
    List<RemoteSerialPort>? ports;
    await _run(
      'serial:${device.deviceId}',
      () async {
        ports = await _host.listSerialPorts(device.deviceId);
      },
      deviceName: device.name,
      opens: false,
    );
    final listed = ports;
    if (listed == null || !mounted) return;
    final choice = await showAppDialog<(String, int)>(
      context: context,
      builder: (_) => McpUiProtected(
        child: _SerialPortDialog(device: device, ports: listed),
      ),
    );
    if (choice == null || !mounted || _refusedForAi) return;
    await _run(
      'serial:${device.deviceId}',
      () => _host.openConsole(
        device.deviceId,
        serialPort: choice.$1,
        baudRate: choice.$2,
      ),
      deviceName: device.name,
    );
  }

  void _view(RemoteDeviceView device, RemoteSessionInfo session) => unawaited(
    _run(
      'session:${session.sessionId}',
      () => _host.openSession(
        RemoteTargetRef(device.deviceId, instanceId: session.instanceId),
        session,
        control: false,
      ),
      deviceName: device.name,
    ),
  );

  Future<void> _control(
    RemoteDeviceView device,
    RemoteSessionInfo session,
  ) async {
    if (_refusedForAi) return;
    final takeover = session.remoteController;
    if (takeover) {
      final confirmed = await showAppDialog<bool>(
        context: context,
        builder: (dialog) => McpUiProtected(
          child: AlertDialog(
            title: Text(dialog.l10n.remoteSessionTakeOverTitle),
            content: Text(dialog.l10n.remoteSessionTakeOverMessage),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog),
                child: Text(dialog.l10n.cancel),
              ),
              FilledButton(
                key: const ValueKey('remote_devices_takeover_confirm'),
                onPressed: () {
                  if (!McpUiGuard.active) Navigator.pop(dialog, true);
                },
                child: Text(dialog.l10n.remoteSessionTakeOver),
              ),
            ],
          ),
        ),
      );
      if (confirmed != true || !mounted || _refusedForAi) return;
    }
    await _run(
      'session:${session.sessionId}',
      () => _host.openSession(
        RemoteTargetRef(device.deviceId, instanceId: session.instanceId),
        session,
        control: true,
        takeover: takeover,
      ),
      deviceName: device.name,
    );
  }

  void _files(RemoteDeviceView device, HostRecord host) => unawaited(
    _run(
      'files:${device.deviceId}:${host.id}',
      () => _host.openFiles(host, device.deviceId),
      deviceName: device.name,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final density = AppDensity.of(context);
    final directory = _host.directory;
    final self = _host.selfDeviceId?.toLowerCase();
    final all = directory.devices;
    final selfView = all
        .where((d) => d.isSelf || d.deviceId.toLowerCase() == self)
        .firstOrNull;
    final devices = [
      for (final device in all)
        if (!identical(device, selfView) &&
            device.platform != 'web' &&
            (!widget.consoleOnly || _canSpawn(device)))
          device,
    ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    final fingerprint = _host.selfKeyFingerprint;
    final body = ListView(
      key: const ValueKey('remote_devices_list'),
      children: [
        _SelfRow(
          name: selfView?.name,
          fingerprint: fingerprint.isNotEmpty
              ? fingerprint
              : selfView?.keyFingerprint,
        ),
        SizedBox(height: density.space3),
        if (!directory.serverSupported)
          _Message(l10n.remoteDevicesUnavailable)
        else if (devices.isEmpty)
          _Message(l10n.remoteDevicesEmpty)
        else
          for (final device in devices) ...[
            _deviceBlock(context, device),
            SizedBox(height: density.space3),
          ],
      ],
    );
    final header = Row(
      children: [
        Expanded(
          child: Text(
            widget.consoleOnly
                ? l10n.connectionSourceConsoleOnDevice.replaceAll('…', '')
                : l10n.remoteDevicesTitle,
            style: Theme.of(context).textTheme.titleLarge,
          ),
        ),
        IconButton(
          key: const ValueKey('remote_devices_refresh'),
          tooltip: l10n.refresh,
          onPressed: _refreshing || !directory.serverSupported
              ? null
              : () => unawaited(_refresh()),
          icon: const Icon(Icons.refresh_rounded),
        ),
        if (!widget.embedded)
          IconButton(
            tooltip: l10n.close,
            onPressed: () => Navigator.pop(context),
            icon: const Icon(Icons.close),
          ),
      ],
    );
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        header,
        SizedBox(height: density.space4),
        Expanded(child: body),
      ],
    );
    if (widget.embedded) return content;
    return Dialog(
      insetPadding: EdgeInsets.zero,
      alignment: Alignment.centerRight,
      child: SizedBox(
        width: density.dialogMd + density.space7,
        height: double.infinity,
        child: Padding(padding: density.dialogPadding, child: content),
      ),
    );
  }

  static bool _canSpawn(RemoteDeviceView device) =>
      device.features.contains(RemoteFeature.console) ||
      device.features.contains(RemoteFeature.serial);

  Widget _deviceBlock(BuildContext context, RemoteDeviceView device) {
    final l10n = context.l10n;
    final palette = context.palette;
    final theme = Theme.of(context);
    final status = connectionSourceStatusOf(device);
    final available = status == ConnectionSourceStatus.online;
    final dot = connectionSourceStatusColor(status);
    final id = device.deviceId;
    final console = device.features.contains(RemoteFeature.console);
    final serial = device.features.contains(RemoteFeature.serial);
    return AppBlock(
      key: ValueKey('remote_device_$id'),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(remoteDevicePlatformIcon(device.platform), size: 22),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  device.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall,
                ),
              ),
              if (dot != null) ...[
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
                ),
                const SizedBox(width: 6),
              ],
              Text(
                connectionSourceStatusLabel(l10n, status),
                key: ValueKey('remote_device_status_$id'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: available ? null : palette.muted,
                ),
              ),
            ],
          ),
          // A line of its own, whole: it is compared by eye with the key
          // the other device shows.
          if (device.keyFingerprint.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 32),
              child: Text(
                l10n.remoteDevicesKey(device.keyFingerprint),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: palette.muted,
                ),
              ),
            ),
          if (console || serial) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (console)
                  McpUiProtected(
                    child: OutlinedButton.icon(
                      key: ValueKey('remote_device_console_$id'),
                      onPressed: available && !_busy.contains('console:$id')
                          ? () => _newConsole(device)
                          : null,
                      icon: const Icon(Icons.terminal_rounded, size: 18),
                      label: Text(l10n.remoteDevicesNewConsole),
                    ),
                  ),
                if (serial)
                  McpUiProtected(
                    child: OutlinedButton.icon(
                      key: ValueKey('remote_device_serial_$id'),
                      onPressed: available && !_busy.contains('serial:$id')
                          ? () => unawaited(_serialPort(device))
                          : null,
                      icon: const Icon(Icons.cable_rounded, size: 18),
                      label: Text(l10n.remoteDevicesSerialPort),
                    ),
                  ),
              ],
            ),
          ],
          if (!widget.consoleOnly) ..._sessions(context, device, available),
        ],
      ),
    );
  }

  List<Widget> _sessions(
    BuildContext context,
    RemoteDeviceView device,
    bool available,
  ) {
    final l10n = context.l10n;
    final palette = context.palette;
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(color: palette.muted);
    if (!device.remoteAccessEnabled) return const [];
    if (!device.sessionSync) {
      return [
        const SizedBox(height: 8),
        Text(l10n.remoteDevicesSessionSyncOff, style: muted),
      ];
    }
    if (device.sessions.isEmpty) {
      return [
        const SizedBox(height: 8),
        Text(l10n.remoteDevicesNoSessions, style: muted),
      ];
    }
    final terminalAttach = device.features.contains(
      RemoteFeature.attachTerminal,
    );
    final desktopAttach =
        device.features.contains(RemoteFeature.attachDesktop) &&
        _host.desktopAttachAvailable;
    return [
      const SizedBox(height: 4),
      for (final session in device.sessions) ...[
        const Divider(height: 12),
        _sessionRow(
          context,
          device,
          session,
          canAttach:
              available &&
              session.attachable &&
              session.via != RemoteSessionVia.server &&
              switch (session.protocol) {
                RemoteSessionProtocol.rdp ||
                RemoteSessionProtocol.adb ||
                RemoteSessionProtocol.vnc => desktopAttach,
                _ => terminalAttach,
              },
          muted: muted,
        ),
      ],
    ];
  }

  Widget _sessionRow(
    BuildContext context,
    RemoteDeviceView device,
    RemoteSessionInfo session, {
    required bool canAttach,
    required TextStyle? muted,
  }) {
    final l10n = context.l10n;
    final host = _host.hostOf(session);
    // Files use the Host's SSH view, whatever protocol the session uses.
    final sshHost = host?.tryForProtocol(HostProtocol.ssh);
    final label =
        host?.name ?? session.label ?? session.protocol.name.toUpperCase();
    final details = [
      session.protocol.name.toUpperCase(),
      if (session.via == RemoteSessionVia.server) l10n.remoteDevicesViaServer,
      if (session.viewers > 0) l10n.remoteDevicesViewers(session.viewers),
      if (session.remoteController) l10n.remoteDevicesControlled,
      if (!session.attachable || session.via == RemoteSessionVia.server)
        l10n.remoteDevicesNotAttachable,
    ].join(' · ');
    final id = session.sessionId;
    final busy = _busy.contains('session:$id');
    final available =
        connectionSourceStatusOf(device) == ConnectionSourceStatus.online;
    final info = Row(
      children: [
        Icon(_sessionIcon(session.protocol), size: 18),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, maxLines: 2, overflow: TextOverflow.ellipsis),
              Text(
                details,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: muted,
              ),
            ],
          ),
        ),
      ],
    );
    final actions = [
      if (canAttach) ...[
        TextButton(
          key: ValueKey('remote_session_view_$id'),
          onPressed: busy ? null : () => _view(device, session),
          child: Text(l10n.remoteDevicesView),
        ),
        McpUiProtected(
          child: TextButton(
            key: ValueKey('remote_session_control_$id'),
            onPressed: busy
                ? null
                : () => unawaited(_control(device, session)),
            child: Text(
              session.remoteController
                  ? l10n.remoteSessionTakeControl
                  : l10n.remoteDevicesControl,
            ),
          ),
        ),
      ],
      if (sshHost != null &&
          available &&
          device.features.contains(RemoteFeature.egress))
        TextButton(
          key: ValueKey('remote_session_files_$id'),
          onPressed: _busy.contains('files:${device.deviceId}:${sshHost.id}')
              ? null
              : () => _files(device, sshHost),
          child: Text(l10n.remoteDevicesFiles),
        ),
    ];
    return LayoutBuilder(
      key: ValueKey('remote_session_$id'),
      builder: (context, constraints) {
        // Three buttons beside the name leave a phone no room for it.
        if (constraints.maxWidth >= 480 || actions.isEmpty) {
          return Row(
            children: [
              Expanded(child: info),
              ...actions,
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            info,
            Wrap(alignment: WrapAlignment.end, children: actions),
          ],
        );
      },
    );
  }

  static IconData _sessionIcon(RemoteSessionProtocol protocol) =>
      switch (protocol) {
        RemoteSessionProtocol.ssh => Icons.terminal_rounded,
        RemoteSessionProtocol.telnet => Icons.lan_outlined,
        RemoteSessionProtocol.rdp ||
        RemoteSessionProtocol.vnc => Icons.desktop_windows_outlined,
        RemoteSessionProtocol.adb => Icons.android_rounded,
        RemoteSessionProtocol.console => Icons.keyboard_alt_outlined,
        RemoteSessionProtocol.serial => Icons.cable_rounded,
      };
}

class _SelfRow extends StatelessWidget {
  const _SelfRow({this.name, this.fingerprint});
  final String? name;
  final String? fingerprint;

  static IconData _selfIcon() {
    if (kIsWeb) return Icons.language_rounded;
    return switch (defaultTargetPlatform) {
      TargetPlatform.android || TargetPlatform.iOS => Icons.smartphone_outlined,
      _ => Icons.computer_outlined,
    };
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = context.palette;
    final theme = Theme.of(context);
    // The same block as the other devices below.
    return AppBlock(
      key: const ValueKey('remote_devices_self'),
      padding: const EdgeInsets.all(12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(_selfIcon(), size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name == null
                      ? l10n.remoteDevicesThisDevice
                      : l10n.connectionSourceThisDevice(name!),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall,
                ),
                if (fingerprint case final key? when key.isNotEmpty)
                  Text(
                    l10n.remoteDevicesKey(key),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: palette.muted,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 24),
    child: Text(
      text,
      textAlign: TextAlign.center,
      style: Theme.of(context).textTheme.bodyMedium
          ?.copyWith(color: context.palette.muted),
    ),
  );
}

/// Picks a serial port of [device] and a baud rate. Ports that are busy or
/// not usable there are shown but cannot be chosen.
class _SerialPortDialog extends StatefulWidget {
  const _SerialPortDialog({required this.device, required this.ports});
  final RemoteDeviceView device;
  final List<RemoteSerialPort> ports;

  @override
  State<_SerialPortDialog> createState() => _SerialPortDialogState();
}

class _SerialPortDialogState extends State<_SerialPortDialog> {
  String? _port;
  int _baud = 115200;

  @override
  void initState() {
    super.initState();
    _port = widget.ports
        .where((port) => port.available && !port.busy)
        .firstOrNull
        ?.path;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = context.palette;
    return AlertDialog(
      title: Text(l10n.remoteDevicesSerialTitle(widget.device.name)),
      content: SizedBox(
        width: 420,
        child: widget.ports.isEmpty
            ? Text(l10n.remoteDevicesSerialNone)
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Flexible(
                    child: RadioGroup<String>(
                      groupValue: _port,
                      onChanged: (value) => setState(() => _port = value),
                      child: ListView(
                        shrinkWrap: true,
                        children: [
                          for (final port in widget.ports)
                            RadioListTile<String>(
                              key: ValueKey('remote_serial_${port.path}'),
                              value: port.path,
                              enabled: port.available && !port.busy,
                              contentPadding: EdgeInsets.zero,
                              title: Text(
                                port.label,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                [
                                  if (port.label != port.path) port.path,
                                  if (port.busy)
                                    l10n.remoteDevicesSerialBusy
                                  else if (!port.available)
                                    l10n.remoteDevicesSerialUnavailable,
                                ].join(' · '),
                                style: TextStyle(color: palette.muted),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<int>(
                    borderRadius: dropdownRadius(context),
                    key: const ValueKey('remote_serial_baud'),
                    initialValue: _baud,
                    decoration: InputDecoration(
                      labelText: l10n.homeAddSerialConsoleBaud,
                    ),
                    items: [
                      for (final rate in _baudRates)
                        DropdownMenuItem(value: rate, child: Text('$rate')),
                    ],
                    onChanged: (value) {
                      if (value != null) setState(() => _baud = value);
                    },
                  ),
                ],
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          key: const ValueKey('remote_serial_open'),
          onPressed: _port == null
              ? null
              : () {
                  if (McpUiGuard.active) return;
                  Navigator.pop(context, (_port!, _baud));
                },
          child: Text(l10n.remoteDevicesOpen),
        ),
      ],
    );
  }
}
