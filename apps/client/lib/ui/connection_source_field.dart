// The Host editor's Connection Source field (design §13.2): Local, Server
// or a remote client of this account, as a Material dropdown or an iPhone
// picker row. The device list follows the remote directory live while the
// field is shown.
import 'dart:async';

import 'package:flutter/material.dart';

import '../domain/connection_source.dart';
import '../domain/models.dart';
import '../l10n/l10n.dart';
import '../remote_access/contracts.dart';
import 'app_density.dart';
import 'app_theme.dart';
import 'ios_native/ios_native.dart';

/// What the Connection Source field offers in an account workspace. The
/// field is not shown without it (local profiles).
@immutable
class ConnectionSourceOptions {
  const ConnectionSourceOptions({
    this.remoteDirectory,
    this.selfDeviceId,
    this.serverAvailable = _serverNeverAvailable,
    this.sshDefaultServer = false,
    this.web = false,
  });

  /// Remote clients of the account. Null, or a directory whose server lacks
  /// the `remote_access` capability, lists none.
  final RemoteDirectory? remoteDirectory;

  /// This device: listed as "`<name>` (this device)" and connecting locally
  /// (I28, I36).
  final String? selfDeviceId;

  /// Whether the server offers a Server source for a protocol (§7.9a).
  final bool Function(HostProtocol protocol) serverAvailable;

  /// An unset SSH Host follows "Use Server Sync by default" (I4).
  final bool sshDefaultServer;

  /// The browser client: its Local goes through the server (I5), and a
  /// desktop through a remote client runs on the server's bridge.
  final bool web;
}

bool _serverNeverAvailable(HostProtocol _) => false;

/// Dropdown value of an unset source.
const connectionSourceUnsetValue = '';

String connectionSourceValueOf(HostConnectionSource? source) =>
    source?.storageValue ?? connectionSourceUnsetValue;

HostConnectionSource? connectionSourceFromValue(String value) =>
    value == connectionSourceUnsetValue
    ? null
    : HostConnectionSource.parse(value);

/// How a remote client can be used right now.
enum ConnectionSourceStatus {
  /// Local, Server, or this device.
  none,
  online,
  offline,
  remoteAccessOff,
  locked,
  pinLocked,
  unknown,
}

/// One item of the field.
@immutable
class ConnectionSourceEntry {
  const ConnectionSourceEntry({
    required this.value,
    required this.label,
    required this.icon,
    this.subtitle,
    this.status = ConnectionSourceStatus.none,
    this.enabled = true,
    this.helper,
    this.warning = false,
    this.deviceName,
  });

  /// [connectionSourceValueOf] of the source this item selects.
  final String value;
  final String label;
  final IconData icon;

  /// Status and key fingerprint of a remote client, or why Server is off.
  final String? subtitle;
  final ConnectionSourceStatus status;

  /// False: shown but cannot be chosen (Remote access off, no Server).
  final bool enabled;

  /// The line under the field while this item is selected.
  final String? helper;

  /// [helper] warns: the source cannot be used right now (I27).
  final bool warning;
  final String? deviceName;
}

IconData remoteDevicePlatformIcon(String platform) => switch (platform) {
  'windows' => Icons.desktop_windows_outlined,
  'macos' => Icons.laptop_mac_outlined,
  'linux' => Icons.computer_outlined,
  'android' => Icons.phone_android_outlined,
  'ios' => Icons.phone_iphone_outlined,
  _ => Icons.devices_outlined,
};

ConnectionSourceStatus connectionSourceStatusOf(RemoteDeviceView view) =>
    switch (view.availability) {
      RemoteDeviceAvailability.available => ConnectionSourceStatus.online,
      RemoteDeviceAvailability.offline => ConnectionSourceStatus.offline,
      RemoteDeviceAvailability.remoteAccessOff =>
        ConnectionSourceStatus.remoteAccessOff,
      RemoteDeviceAvailability.locked => ConnectionSourceStatus.locked,
      RemoteDeviceAvailability.pinLocked => ConnectionSourceStatus.pinLocked,
      RemoteDeviceAvailability.unknownDevice => ConnectionSourceStatus.unknown,
    };

String connectionSourceStatusLabel(
  AppLocalizations l10n,
  ConnectionSourceStatus status,
) => switch (status) {
  ConnectionSourceStatus.online => l10n.connectionSourceStatusOnline,
  ConnectionSourceStatus.offline => l10n.connectionSourceStatusOffline,
  ConnectionSourceStatus.remoteAccessOff =>
    l10n.connectionSourceStatusRemoteAccessOff,
  ConnectionSourceStatus.locked => l10n.connectionSourceStatusLocked,
  ConnectionSourceStatus.pinLocked => l10n.connectionSourceStatusPinLocked,
  ConnectionSourceStatus.unknown => l10n.connectionSourceUnknownDevice,
  ConnectionSourceStatus.none => '',
};

/// Colour of a status dot; null shows no dot.
Color? connectionSourceStatusColor(ConnectionSourceStatus status) =>
    switch (status) {
      ConnectionSourceStatus.online => AppColors.online,
      ConnectionSourceStatus.offline ||
      ConnectionSourceStatus.locked => const Color(0xFF9E9E9E),
      _ => null,
    };

/// The items of the field for [protocol], with [current] always among them
/// (an unknown saved device stays selected until changed, §13.2).
List<ConnectionSourceEntry> connectionSourceEntries({
  required AppLocalizations l10n,
  required ConnectionSourceOptions options,
  required HostProtocol protocol,
  required HostConnectionSource? current,
  bool includeUnset = true,
}) {
  final ssh = protocol == HostProtocol.ssh;
  final serverAvailable = options.serverAvailable(protocol);
  final serverDefault = ssh && options.sshDefaultServer;
  final self = options.selfDeviceId?.toLowerCase();
  final directory = options.remoteDirectory;
  final listed = directory != null && directory.serverSupported;
  final entries = <ConnectionSourceEntry>[
    if (includeUnset || current == null)
      ConnectionSourceEntry(
        value: connectionSourceUnsetValue,
        label: serverDefault
            ? l10n.connectionSourceServerDefault
            : options.web
            ? l10n.connectionSourceLocalWebDefault
            : l10n.connectionSourceLocalDefault,
        icon: serverDefault ? Icons.cloud_outlined : Icons.computer_outlined,
        helper: l10n.connectionSourceHelperDefault,
      ),
    ConnectionSourceEntry(
      value: HostConnectionSource.local.storageValue,
      label: options.web
          ? l10n.connectionSourceLocalWeb
          : l10n.connectionSourceLocal,
      icon: Icons.computer_outlined,
      helper: options.web
          ? l10n.connectionSourceHelperLocalWeb
          : l10n.connectionSourceHelperLocal,
    ),
    ConnectionSourceEntry(
      value: HostConnectionSource.server.storageValue,
      label: l10n.connectionSourceServer,
      icon: Icons.cloud_outlined,
      subtitle: serverAvailable ? null : l10n.connectionSourceServerUnavailable,
      // A saved Server stays selectable so the editor shows what is stored.
      enabled: serverAvailable || current == HostConnectionSource.server,
      helper: serverAvailable
          ? l10n.cloudSshTrustNotice
          : l10n.connectionSourceServerUnavailable,
      warning: !serverAvailable,
    ),
  ];
  final devices = <ConnectionSourceEntry>[];
  ConnectionSourceEntry? selfEntry;
  final seen = <String>{};
  if (listed) {
    for (final view in directory.devices) {
      final id = view.deviceId.toLowerCase();
      if (!seen.add(id)) continue;
      final isSelf = view.isSelf || id == self;
      if (!isSelf && view.platform == 'web') continue;
      final value = 'device:$id';
      if (isSelf) {
        // This device is never offered as a source of its own: Local already
        // is that. Only a synced `device:<self>` (chosen on another device)
        // is shown, so saving here does not silently rewrite it (I36).
        if (current?.kind != HostConnectionSourceKind.device ||
            current!.deviceId != id) {
          continue;
        }
        selfEntry = ConnectionSourceEntry(
          value: value,
          label: l10n.connectionSourceThisDevice(view.name),
          icon: remoteDevicePlatformIcon(view.platform),
          subtitle: view.keyFingerprint.isEmpty ? null : view.keyFingerprint,
          helper: l10n.connectionSourceHelperLocal,
          deviceName: view.name,
        );
        continue;
      }
      final status = connectionSourceStatusOf(view);
      final statusText = connectionSourceStatusLabel(l10n, status);
      final warning = switch (status) {
        ConnectionSourceStatus.offline => l10n.connectionSourceWarningOffline(
          view.name,
        ),
        ConnectionSourceStatus.locked => l10n.connectionSourceWarningLocked(
          view.name,
        ),
        ConnectionSourceStatus.pinLocked =>
          l10n.connectionSourceWarningPinLocked(view.name),
        ConnectionSourceStatus.remoteAccessOff => l10n.remoteEgressTurnedOff(
          view.name,
        ),
        _ => null,
      };
      devices.add(
        ConnectionSourceEntry(
          value: value,
          label: view.name,
          icon: remoteDevicePlatformIcon(view.platform),
          subtitle: [
            statusText,
            if (view.keyFingerprint.isNotEmpty) view.keyFingerprint,
          ].join(' · '),
          status: status,
          // Remote access off: not selectable; a saved one stays shown.
          enabled:
              status != ConnectionSourceStatus.remoteAccessOff ||
              current?.deviceId == id,
          helper:
              warning ??
              (options.web &&
                      !protocol.isTerminal &&
                      protocol != HostProtocol.adb
                  ? l10n.connectionSourceHelperDesktopBridge(view.name)
                  : l10n.connectionSourceHelperDevice(view.name)),
          warning: warning != null,
          deviceName: view.name,
        ),
      );
    }
  }
  devices.sort(
    (a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()),
  );
  final currentDevice = current?.kind == HostConnectionSourceKind.device
      ? current!.deviceId
      : null;
  if (currentDevice != null && currentDevice == self && selfEntry == null) {
    // This device without an advert of its own: still itself (I36).
    selfEntry = ConnectionSourceEntry(
      value: 'device:$currentDevice',
      label: l10n.connectionSourceThisDevice(l10n.remoteDevicesThisDevice),
      icon: Icons.devices_outlined,
      helper: l10n.connectionSourceHelperLocal,
    );
  }
  if (currentDevice != null &&
      currentDevice != self &&
      !devices.any((entry) => entry.value == 'device:$currentDevice')) {
    devices.add(
      ConnectionSourceEntry(
        value: 'device:$currentDevice',
        label: l10n.connectionSourceUnknownDevice,
        icon: Icons.device_unknown_outlined,
        status: ConnectionSourceStatus.unknown,
        helper: listed
            ? l10n.connectionSourceWarningUnknown
            : l10n.remoteDevicesUnavailable,
        warning: true,
      ),
    );
  }
  return [...entries, ?selfEntry, ...devices];
}

/// Keeps the remote directory subscribed (`device.changed` pushes) and
/// rebuilds on its changes while the widget is mounted (I24).
mixin RemoteDirectoryListening<T extends StatefulWidget> on State<T> {
  RemoteDirectory? get listenedDirectory;
  RemoteDirectory? _directory;
  RemoteDirectorySubscription? _subscription;

  @override
  void initState() {
    super.initState();
    _attachDirectory();
  }

  @override
  void didUpdateWidget(covariant T oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(listenedDirectory, _directory)) {
      _detachDirectory();
      _attachDirectory();
    }
  }

  @override
  void dispose() {
    _detachDirectory();
    super.dispose();
  }

  void _attachDirectory() {
    final directory = _directory = listenedDirectory;
    if (directory == null) return;
    directory.addListener(_directoryChanged);
    if (!directory.serverSupported) return;
    _subscription = directory.subscribe();
    final fetched = directory.fetchedAt;
    if (fetched == null ||
        DateTime.now().difference(fetched) > const Duration(seconds: 10)) {
      unawaited(directory.refresh().catchError((Object _) {}));
    }
  }

  void _detachDirectory() {
    _directory?.removeListener(_directoryChanged);
    _subscription?.cancel();
    _subscription = null;
    _directory = null;
  }

  void _directoryChanged() {
    if (!mounted) return;
    final directory = _directory;
    if (_subscription == null &&
        directory != null &&
        directory.serverSupported) {
      _subscription = directory.subscribe();
    }
    setState(() {});
  }
}

class _StatusDot extends StatelessWidget {
  const _StatusDot(this.color);
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    width: 8,
    height: 8,
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
  );
}

/// The Material Connection Source dropdown.
class ConnectionSourceField extends StatefulWidget {
  const ConnectionSourceField({
    super.key,
    required this.options,
    required this.protocol,
    required this.value,
    required this.onChanged,
    this.initialValue,
    this.fieldKey,
    this.enabled = true,
  });

  final ConnectionSourceOptions options;
  final HostProtocol protocol;
  final HostConnectionSource? value;

  /// The value the editor opened with: an unset Host keeps offering its
  /// default item.
  final HostConnectionSource? initialValue;
  final ValueChanged<HostConnectionSource?> onChanged;
  final Key? fieldKey;
  final bool enabled;

  @override
  State<ConnectionSourceField> createState() => _ConnectionSourceFieldState();
}

class _ConnectionSourceFieldState extends State<ConnectionSourceField>
    with RemoteDirectoryListening<ConnectionSourceField> {
  @override
  RemoteDirectory? get listenedDirectory => widget.options.remoteDirectory;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = context.palette;
    final theme = Theme.of(context);
    final entries = connectionSourceEntries(
      l10n: l10n,
      options: widget.options,
      protocol: widget.protocol,
      current: widget.value,
      includeUnset: widget.initialValue == null,
    );
    final value = connectionSourceValueOf(widget.value);
    final selected = entries.firstWhere((entry) => entry.value == value);
    Widget leading(ConnectionSourceEntry entry) => Icon(
      entry.icon,
      size: 18,
      color: entry.enabled ? null : theme.disabledColor,
    );
    Widget dot(ConnectionSourceEntry entry) {
      final color = connectionSourceStatusColor(entry.status);
      return color == null ? const SizedBox(width: 8) : _StatusDot(color);
    }

    return DropdownButtonFormField<String>(
      borderRadius: dropdownRadius(context),
      key: widget.fieldKey,
      isExpanded: true,
      initialValue: value,
      itemHeight: null,
      decoration: InputDecoration(
        labelText: l10n.connectionSourceTitle,
        prefixIcon: const Icon(Icons.alt_route_rounded),
        prefixIconConstraints: dropdownIconConstraints(context),
        helperText: selected.helper,
        helperMaxLines: 2,
        // A source that cannot be used now is saved anyway (I27): the line
        // warns, the field is not in error.
        helperStyle: selected.warning
            ? theme.textTheme.bodySmall?.copyWith(color: palette.orange)
            : null,
      ),
      selectedItemBuilder: (context) => [
        for (final entry in entries)
          Row(
            children: [
              leading(entry),
              const SizedBox(width: 10),
              Expanded(
                child: Text(entry.label, overflow: TextOverflow.ellipsis),
              ),
              dot(entry),
            ],
          ),
      ],
      items: [
        for (final entry in entries)
          DropdownMenuItem<String>(
            key: ValueKey('connection_source_item_${entry.value}'),
            value: entry.value,
            enabled: entry.enabled,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  leading(entry),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          entry.label,
                          overflow: TextOverflow.ellipsis,
                          style: entry.enabled
                              ? null
                              : TextStyle(color: theme.disabledColor),
                        ),
                        if (entry.subtitle case final subtitle?)
                          Text(
                            subtitle,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: entry.enabled
                                  ? palette.muted
                                  : theme.disabledColor,
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  dot(entry),
                ],
              ),
            ),
          ),
      ],
      onChanged: widget.enabled
          ? (next) {
              if (next == null || next == value) return;
              final entry = entries.where((e) => e.value == next).firstOrNull;
              if (entry == null || !entry.enabled) return;
              widget.onChanged(connectionSourceFromValue(next));
            }
          : null,
    );
  }
}

/// The iPhone picker row of the Connection Source (inside an
/// `IosListSection`).
class ConnectionSourceIosRow extends StatefulWidget {
  const ConnectionSourceIosRow({
    super.key,
    required this.options,
    required this.protocol,
    required this.value,
    required this.onChanged,
    this.initialValue,
    this.rowKey,
    this.enabled = true,
  });

  final ConnectionSourceOptions options;
  final HostProtocol protocol;
  final HostConnectionSource? value;
  final HostConnectionSource? initialValue;
  final ValueChanged<HostConnectionSource?> onChanged;
  final Key? rowKey;
  final bool enabled;

  @override
  State<ConnectionSourceIosRow> createState() => _ConnectionSourceIosRowState();
}

class _ConnectionSourceIosRowState extends State<ConnectionSourceIosRow>
    with RemoteDirectoryListening<ConnectionSourceIosRow> {
  @override
  RemoteDirectory? get listenedDirectory => widget.options.remoteDirectory;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final value = connectionSourceValueOf(widget.value);
    final entries = [
      for (final entry in connectionSourceEntries(
        l10n: l10n,
        options: widget.options,
        protocol: widget.protocol,
        current: widget.value,
        includeUnset: widget.initialValue == null,
      ))
        // The picker has no disabled rows: what cannot be chosen is left
        // out unless it is the stored value.
        if (entry.enabled || entry.value == value) entry,
    ];
    return IosPickerRow<String>(
      rowKey: widget.rowKey,
      label: l10n.connectionSourceTitle,
      value: value,
      enabled: widget.enabled,
      // The selection page shows each device's status and key fingerprint
      // (the pull-down menu has no second line).
      forcePush: true,
      pageTitle: l10n.connectionSourceTitle,
      options: [
        for (final entry in entries)
          IosPickerOption<String>(
            value: entry.value,
            label: entry.label,
            icon: entry.icon,
            subtitle: entry.warning ? entry.helper : entry.subtitle,
          ),
      ],
      onChanged: (next) {
        if (next == value) return;
        final entry = entries.where((e) => e.value == next).firstOrNull;
        if (entry == null || !entry.enabled) return;
        widget.onChanged(connectionSourceFromValue(next));
      },
    );
  }
}
