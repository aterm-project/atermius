// Settings › Remote Access & Security › Sessions (design §12, I9, §7.13):
// the inbound links of every window of this device, the requester devices
// this device has seen, and Revoke Remote Access.
import 'dart:async';

import 'package:flutter/material.dart';

import '../l10n/l10n.dart';
import '../remote_access/contracts.dart';
import '../remote_access/core/remote_access_l10n.dart';
import 'app_density.dart';
import 'app_motion.dart';
import 'app_notice.dart';
import 'app_theme.dart';
import 'mcp_ui_protected.dart';
import 'remote_access_pin_dialogs.dart' show remotePlatformLabel;
import 'settings_scaffold.dart';

/// The Sessions card: Active Remote Sessions (one row per inbound link,
/// aggregated from every window), the Devices list and Revoke Remote Access.
/// [enabled] is false while the workspace is locked: rows stay readable,
/// actions are off.
class RemoteAccessSessionsView extends StatefulWidget {
  const RemoteAccessSessionsView({
    required this.api,
    this.enabled = true,
    super.key,
  });

  final RemoteAccessSettingsApi api;
  final bool enabled;

  @override
  State<RemoteAccessSessionsView> createState() =>
      _RemoteAccessSessionsViewState();
}

class _RemoteAccessSessionsViewState extends State<RemoteAccessSessionsView> {
  /// Actions in flight, by key: a second tap does nothing until it ends.
  final _running = <String>{};

  /// Reads the link list while this view is shown: the controller then
  /// refreshes the other windows' links and notifies when they changed. It
  /// keeps no timer of its own (design I15).
  Timer? _refresh;

  RemoteAccessSettingsApi get _api => widget.api;

  @override
  void initState() {
    super.initState();
    _refresh = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) _api.inboundLinks;
    });
  }

  @override
  void dispose() {
    _refresh?.cancel();
    super.dispose();
  }

  Future<void> _run(String key, Future<void> Function() body) async {
    if (_running.contains(key)) return;
    final notices = AppNotices.maybeOf(context);
    final l10n = context.l10n;
    setState(() => _running.add(key));
    try {
      await body();
    } on Object catch (error) {
      notices?.show(
        remoteAccessErrorText(error, l10n: l10n),
        tone: AppNoticeTone.error,
      );
    } finally {
      if (mounted) setState(() => _running.remove(key));
    }
  }

  bool _idle(String key) => widget.enabled && !_running.contains(key);

  Future<void> _confirmRevokeAll() async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => McpUiProtected(
        child: AlertDialog(
          key: const ValueKey('remote_access_revoke_all_dialog'),
          title: Text(dialogContext.l10n.remoteAccessSettingsRevokeAllTitle),
          content: Text(dialogContext.l10n.remoteAccessSettingsRevokeAllBody),
          actions: [
            TextButton(
              key: const ValueKey('remote_access_revoke_all_cancel'),
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(dialogContext.l10n.cancel),
            ),
            FilledButton(
              key: const ValueKey('remote_access_revoke_all_confirm'),
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(dialogContext).colorScheme.error,
                foregroundColor: Theme.of(dialogContext).colorScheme.onError,
              ),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(dialogContext.l10n.remoteAccessSettingsRevoke),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) return;
    final notices = AppNotices.maybeOf(context);
    final done = context.l10n.remoteAccessSettingsRevokeAllDone;
    await _run('revoke-all', () async {
      await _api.revokeAll();
      notices?.show(done);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = context.palette;
    final density = AppDensity.of(context);
    final links = _api.inboundLinks;
    final requesters = [..._api.requesters]
      ..sort((a, b) {
        final byName = a.name.toLowerCase().compareTo(b.name.toLowerCase());
        return byName != 0 ? byName : a.deviceId.compareTo(b.deviceId);
      });
    final states = {for (final r in requesters) r.deviceId: r.state};
    final canRevokeAll =
        links.isNotEmpty ||
        requesters.any((r) => r.state != RemoteRequesterState.denied);
    const titleStyle = TextStyle(fontWeight: FontWeight.w600, fontSize: 15);
    Widget divider() =>
        Divider(height: density.space5, color: palette.separator);
    return SettingsCard(
      // Holds buttons: keep each control its own a11y node.
      semanticContainer: false,
      child: Column(
        key: const ValueKey('remote_access_sessions'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(l10n.remoteAccessSettingsActiveSessions, style: titleStyle),
          SizedBox(height: density.space3),
          if (links.isEmpty)
            Text(
              l10n.remoteAccessSettingsNoSessions,
              key: const ValueKey('remote_sessions_empty'),
              style: TextStyle(color: palette.muted),
            )
          else
            for (var i = 0; i < links.length; i++) ...[
              if (i > 0) divider(),
              _LinkRow(
                link: links[i],
                allowed:
                    states[links[i].requesterDeviceId] ==
                    RemoteRequesterState.allowed,
                onDisconnect: _idle('link:${links[i].linkId}')
                    ? () => _run(
                        'link:${links[i].linkId}',
                        () => _api.disconnectLink(links[i].linkId),
                      )
                    : null,
                onRevoke: _idle('device:${links[i].requesterDeviceId}')
                    ? () => _run(
                        'device:${links[i].requesterDeviceId}',
                        () => _api.revokeDevice(links[i].requesterDeviceId),
                      )
                    : null,
              ),
            ],
          if (requesters.isNotEmpty) ...[
            SizedBox(height: density.space6),
            Text(l10n.remoteAccessSettingsDevices, style: titleStyle),
            SizedBox(height: density.space3),
            for (var i = 0; i < requesters.length; i++) ...[
              if (i > 0) divider(),
              _DeviceRow(
                requester: requesters[i],
                onAllow: _idle('device:${requesters[i].deviceId}')
                    ? () => _run(
                        'device:${requesters[i].deviceId}',
                        () => _api.allowDevice(requesters[i].deviceId),
                      )
                    : null,
                onDeny: _idle('device:${requesters[i].deviceId}')
                    ? () => _run(
                        'device:${requesters[i].deviceId}',
                        () => _api.revokeDevice(requesters[i].deviceId),
                      )
                    : null,
              ),
            ],
          ],
          SizedBox(height: density.space6),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: OutlinedButton.icon(
              key: const ValueKey('remote_access_revoke_all'),
              style: OutlinedButton.styleFrom(foregroundColor: palette.red),
              onPressed: canRevokeAll && _idle('revoke-all')
                  ? () => unawaited(_confirmRevokeAll())
                  : null,
              icon: const Icon(Icons.block_rounded, size: 18),
              label: Text(l10n.remoteAccessSettingsRevokeAll),
            ),
          ),
        ],
      ),
    );
  }
}

/// A small filled label (Web, via Server, PIN verified …).
class _RemoteTag extends StatelessWidget {
  const _RemoteTag({required this.text, this.color, super.key});

  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final tone = color ?? context.palette.accentText;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: tone.withValues(alpha: .12),
        borderRadius: BorderRadius.circular(AppDensity.of(context).radiusSm),
      ),
      child: Text(text, style: TextStyle(fontSize: 11, color: tone)),
    );
  }
}

String _protocolLabel(String? protocol) => switch (protocol) {
  null || '' => 'TCP',
  'telnet' => 'Telnet',
  final value => value.toUpperCase(),
};

String _channelLabel(AppLocalizations l10n, RemoteInboundChannelView channel) {
  final label = switch (channel.kind) {
    RemoteChannelKind.egressTcp || RemoteChannelKind.spawnSession =>
      channel.hostLabel == null
          ? l10n.remoteAccessSettingsChannelEgressAny(
              _protocolLabel(
                channel.protocol ??
                    (channel.kind == RemoteChannelKind.spawnSession
                        ? 'ssh'
                        : null),
              ),
            )
          : l10n.remoteAccessSettingsChannelEgress(
              _protocolLabel(
                channel.protocol ??
                    (channel.kind == RemoteChannelKind.spawnSession
                        ? 'ssh'
                        : null),
              ),
              channel.hostLabel!,
            ),
    RemoteChannelKind.attachTerminal =>
      channel.controlling
          ? l10n.remoteAccessSettingsChannelTerminalControl
          : l10n.remoteAccessSettingsChannelTerminalView,
    RemoteChannelKind.attachDesktop =>
      channel.controlling
          ? l10n.remoteAccessSettingsChannelDesktopControl
          : l10n.remoteAccessSettingsChannelDesktopView,
    RemoteChannelKind.spawnConsole => l10n.remoteAccessSettingsChannelConsole,
    RemoteChannelKind.listSerialPorts =>
      l10n.remoteAccessSettingsChannelSerialPorts,
    RemoteChannelKind.sessionEnd => l10n.remoteAccessSettingsChannelSessionEnd,
    final other => other,
  };
  final host = channel.hostLabel;
  if (channel.kind != RemoteChannelKind.egressTcp &&
      channel.kind != RemoteChannelKind.spawnSession &&
      host != null &&
      host.isNotEmpty) {
    return '$label · $host';
  }
  return label;
}

/// "Since 14:05", with the date when it is not today.
String _sinceLabel(BuildContext context, DateTime at) {
  final local = at.toLocal();
  final now = DateTime.now();
  final material = MaterialLocalizations.of(context);
  final time = material.formatTimeOfDay(
    TimeOfDay.fromDateTime(local),
    alwaysUse24HourFormat:
        MediaQuery.maybeOf(context)?.alwaysUse24HourFormat ?? false,
  );
  final sameDay =
      local.year == now.year &&
      local.month == now.month &&
      local.day == now.day;
  final when = sameDay ? time : '${material.formatShortMonthDay(local)} $time';
  return context.l10n.remoteAccessSettingsSince(when);
}

class _LinkRow extends StatelessWidget {
  const _LinkRow({
    required this.link,
    required this.allowed,
    required this.onDisconnect,
    required this.onRevoke,
  });

  final RemoteInboundLinkView link;
  final bool allowed;
  final VoidCallback? onDisconnect;
  final VoidCallback? onRevoke;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = context.palette;
    final id = link.linkId;
    final name = link.requesterName.trim().isEmpty
        ? l10n.remoteAccessErrorUnknownDevice
        : link.requesterName;
    final details = [
      if (!link.web) remotePlatformLabel(l10n, link.requesterPlatform),
      if (link.keyFingerprint.isNotEmpty) link.keyFingerprint,
      _sinceLabel(context, link.authenticatedAt),
    ].join(' · ');
    return Column(
      key: ValueKey('remote_link_$id'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(name, style: const TextStyle(fontWeight: FontWeight.w600)),
            if (link.web)
              _RemoteTag(
                key: ValueKey('remote_link_web_$id'),
                text: l10n.remoteAccessSettingsWeb,
                color: palette.orange,
              ),
            if (link.serverTerminated)
              _RemoteTag(
                key: ValueKey('remote_link_via_server_$id'),
                text: l10n.remoteAccessSettingsViaServer,
                color: palette.orange,
              ),
            if (link.pinVerified)
              _RemoteTag(text: l10n.remoteAccessSettingsPinVerified)
            else if (allowed)
              _RemoteTag(text: l10n.remoteAccessSettingsAllowedMarker),
            if (link.tier == RemoteRequesterTier.limited)
              _RemoteTag(
                text: l10n.remoteAccessSettingsLimited,
                color: palette.muted,
              ),
            if (link.tier == RemoteRequesterTier.preview)
              _RemoteTag(
                key: ValueKey('remote_link_preview_$id'),
                text: l10n.remoteAccessSettingsPreview,
                color: palette.muted,
              ),
          ],
        ),
        const SizedBox(height: 2),
        Text(
          details,
          key: ValueKey('remote_link_details_$id'),
          style: TextStyle(color: palette.muted, fontSize: 12.5),
        ),
        for (final channel in link.channels)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              _channelLabel(l10n, channel),
              style: const TextStyle(fontSize: 12.5),
            ),
          ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 4,
          runSpacing: 4,
          children: [
            TextButton(
              key: ValueKey('remote_link_disconnect_$id'),
              onPressed: onDisconnect,
              child: Text(l10n.disconnect),
            ),
            TextButton(
              key: ValueKey('remote_link_revoke_$id'),
              style: TextButton.styleFrom(foregroundColor: palette.red),
              onPressed: onRevoke,
              child: Text(l10n.remoteAccessSettingsRevoke),
            ),
          ],
        ),
      ],
    );
  }
}

class _DeviceRow extends StatelessWidget {
  const _DeviceRow({
    required this.requester,
    required this.onAllow,
    required this.onDeny,
  });

  final RemoteRequesterView requester;
  final VoidCallback? onAllow;
  final VoidCallback? onDeny;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = context.palette;
    final id = requester.deviceId;
    final name = requester.name.trim().isEmpty
        ? l10n.remoteAccessErrorUnknownDevice
        : requester.name;
    final web = requester.platform == 'web';
    final (stateText, stateColor) = switch (requester.state) {
      RemoteRequesterState.allowed => (
        l10n.remoteAccessSettingsStateAllowed,
        palette.accentText,
      ),
      RemoteRequesterState.denied => (
        l10n.remoteAccessSettingsStateDenied,
        palette.red,
      ),
      RemoteRequesterState.known => (
        l10n.remoteAccessSettingsStateKnown,
        palette.muted,
      ),
    };
    final details = [
      if (!web) remotePlatformLabel(l10n, requester.platform),
      if (requester.keyFingerprint.isNotEmpty) requester.keyFingerprint,
    ].join(' · ');
    return Column(
      key: ValueKey('remote_device_$id'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(name, style: const TextStyle(fontWeight: FontWeight.w600)),
            _RemoteTag(
              key: ValueKey('remote_device_state_$id'),
              text: stateText,
              color: stateColor,
            ),
            if (web)
              _RemoteTag(
                key: ValueKey('remote_device_web_$id'),
                text: l10n.remoteAccessSettingsWeb,
                color: palette.orange,
              ),
          ],
        ),
        if (details.isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(
            details,
            key: ValueKey('remote_device_details_$id'),
            style: TextStyle(color: palette.muted, fontSize: 12.5),
          ),
        ],
        const SizedBox(height: 4),
        Wrap(
          spacing: 4,
          runSpacing: 4,
          children: [
            switch (requester.state) {
              RemoteRequesterState.denied => TextButton(
                key: ValueKey('remote_device_allow_again_$id'),
                onPressed: onAllow,
                child: Text(l10n.remoteAccessSettingsAllowAgain),
              ),
              RemoteRequesterState.allowed => TextButton(
                key: ValueKey('remote_device_deny_$id'),
                style: TextButton.styleFrom(foregroundColor: palette.red),
                onPressed: onDeny,
                child: Text(l10n.remoteAccessSettingsDeny),
              ),
              RemoteRequesterState.known => TextButton(
                key: ValueKey('remote_device_allow_$id'),
                onPressed: onAllow,
                child: Text(l10n.remoteAccessSettingsAllow),
              ),
            },
            if (requester.state == RemoteRequesterState.known)
              TextButton(
                key: ValueKey('remote_device_deny_$id'),
                style: TextButton.styleFrom(foregroundColor: palette.red),
                onPressed: onDeny,
                child: Text(l10n.remoteAccessSettingsDeny),
              ),
          ],
        ),
      ],
    );
  }
}
