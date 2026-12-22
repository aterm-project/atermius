// The chooser a Host card opens while the Host already runs somewhere: a
// Server Sync window or a tab another device shares. "New session" comes
// first; every running session follows as a card with a live, view-only
// thumbnail at full resolution (design §7.8a). Watching needs no PIN; only
// entering a session to work in it does.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:xterm/xterm.dart';

import '../app_controller.dart';
import '../domain/models.dart';
import '../l10n/l10n.dart';
import '../remote_access/contracts.dart';
import '../ssh/cloud_ssh.dart';
import '../terminal/session_preview.dart';
import 'app_motion.dart';
import 'app_theme.dart';
import 'device_host_windows.dart';
import 'session_preview_view.dart';
import 'terminal_palette.dart';

/// What the user picked in [showHostSessionChooser].
sealed class HostSessionChoice {
  const HostSessionChoice();
}

/// A new connection of the Host.
class HostSessionNew extends HostSessionChoice {
  const HostSessionNew();
}

/// A running Server Sync window.
class HostSessionCloud extends HostSessionChoice {
  const HostSessionCloud(this.window);
  final CloudSshSession window;
}

/// A tab another device shares.
class HostSessionDevice extends HostSessionChoice {
  const HostSessionDevice(this.window);
  final DeviceHostWindow window;
}

/// Another member's window, to be asked to join.
class HostSessionJoin extends HostSessionChoice {
  const HostSessionJoin(this.window);
  final CloudSshJoinable window;
}

/// At most this many thumbnails are opened at once; further sessions are
/// listed without one.
const hostSessionPreviewLimit = 8;

/// Shows the running sessions of [host] ([windows], [deviceWindows]) with
/// live thumbnails, and "New session" first when [offerNew]. Null when
/// dismissed.
Future<HostSessionChoice?> showHostSessionChooser(
  BuildContext context,
  AppController app,
  HostRecord host, {
  required List<CloudSshSession> windows,
  required List<DeviceHostWindow> deviceWindows,
  required bool offerNew,
  required bool cloudLabels,
  List<CloudSshJoinable> joinable = const [],
}) => showAppDialog<HostSessionChoice>(
  context: context,
  builder: (context) => _HostSessionChooser(
    app: app,
    host: host,
    windows: windows,
    deviceWindows: deviceWindows,
    offerNew: offerNew,
    cloudLabels: cloudLabels,
    joinable: joinable,
  ),
);

class _HostSessionChooser extends StatefulWidget {
  const _HostSessionChooser({
    required this.app,
    required this.host,
    required this.windows,
    required this.deviceWindows,
    required this.offerNew,
    required this.cloudLabels,
    required this.joinable,
  });

  final AppController app;
  final HostRecord host;
  final List<CloudSshSession> windows;
  final List<DeviceHostWindow> deviceWindows;
  final bool offerNew;

  /// Server Sync windows are told apart from device tabs (both are listed).
  final bool cloudLabels;

  /// Other members' windows: no thumbnail, their starter lets people in.
  final List<CloudSshJoinable> joinable;

  @override
  State<_HostSessionChooser> createState() => _HostSessionChooserState();
}

class _HostSessionChooserState extends State<_HostSessionChooser> {
  final Map<String, SessionPreview> _previews = {};

  @override
  void initState() {
    super.initState();
    var opened = 0;
    for (final window in widget.windows) {
      if (opened++ >= hostSessionPreviewLimit) break;
      _previews[_cloudKey(window)] = widget.app.previewCloudSshSession(window);
    }
    for (final window in widget.deviceWindows) {
      if (opened++ >= hostSessionPreviewLimit) break;
      _previews[_deviceKey(window)] = widget.app.previewDeviceSession(
        window.device.deviceId,
        window.session,
      );
    }
  }

  @override
  void dispose() {
    for (final preview in _previews.values) {
      preview.dispose();
    }
    _previews.clear();
    super.dispose();
  }

  bool _choosing = false;

  /// Lets every thumbnail go before [choice] is entered: a Server Sync
  /// window then never sees this chooser's attachment beside the tab that
  /// joins it (its attachment cap, its first peer).
  Future<void> _choose(HostSessionChoice choice) async {
    if (_choosing) return;
    _choosing = true;
    await Future.wait([for (final preview in _previews.values) preview.close()])
        .timeout(const Duration(seconds: 2), onTimeout: () => const []);
    if (mounted) Navigator.pop(context, choice);
  }

  static String _cloudKey(CloudSshSession window) => 'cloud:${window.id}';
  static String _deviceKey(DeviceHostWindow window) =>
      'device:${window.device.deviceId}:${window.session.sessionId}';

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final media = MediaQuery.sizeOf(context);
    final width = (media.width - 96).clamp(280.0, 760.0);
    final cards = <Widget>[
      for (final window in widget.windows)
        _SessionCard(
          key: ValueKey('cloud-ssh-window-${window.id}'),
          preview: _previews[_cloudKey(window)],
          icon: widget.cloudLabels ? Icons.cloud_outlined : Icons.terminal,
          title: window.windowName,
          subtitle: widget.cloudLabels ? l10n.cloudSshStart : null,
          app: widget.app,
          onTap: () => _choose(HostSessionCloud(window)),
        ),
      for (final window in widget.deviceWindows)
        _SessionCard(
          key: ValueKey(
            'device-host-window-${window.device.deviceId}-'
            '${window.session.sessionId}',
          ),
          preview: _previews[_deviceKey(window)],
          icon: _deviceIcon(window.device.platform),
          title: window.session.label ?? widget.host.name,
          subtitle: [
            // Which protocol of a multi-protocol Host it shows.
            if (widget.host.isMultiProtocol) ?window.hostProtocol?.label,
            l10n.hostWindowOnDevice(window.device.name),
            if (window.session.remoteController) l10n.remoteDevicesControlled,
          ].join(' · '),
          pinToOperate: window.device.pinRequired,
          deviceName: window.device.name,
          app: widget.app,
          onTap: () => _choose(HostSessionDevice(window)),
        ),
      for (final window in widget.joinable)
        _SessionCard(
          key: ValueKey('session-join-${window.sessionId}'),
          preview: null,
          icon: Icons.group_add_outlined,
          title: l10n.sessionJoinCard(window.starter),
          app: widget.app,
          onTap: () => _choose(HostSessionJoin(window)),
        ),
    ];
    return AlertDialog(
      title: Text(l10n.hostChooseSession),
      contentPadding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      content: SizedBox(
        width: width,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final columns = constraints.maxWidth >= 520 ? 2 : 1;
            const gap = 12.0;
            final cardWidth =
                (constraints.maxWidth - gap * (columns - 1)) / columns;
            return SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (widget.offerNew)
                    _NewSessionTile(
                      onTap: () => _choose(const HostSessionNew()),
                    ),
                  if (widget.offerNew && cards.isNotEmpty)
                    const SizedBox(height: gap),
                  Wrap(
                    spacing: gap,
                    runSpacing: gap,
                    children: [
                      for (final card in cards)
                        SizedBox(width: cardWidth, child: card),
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
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
      ],
    );
  }
}

class _NewSessionTile extends StatelessWidget {
  const _NewSessionTile({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.primaryContainer,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: const ValueKey('host-window-new'),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: [
              Icon(Icons.add, color: scheme.onPrimaryContainer),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  context.l10n.hostNewSession,
                  style: TextStyle(
                    color: scheme.onPrimaryContainer,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SessionCard extends StatelessWidget {
  const _SessionCard({
    super.key,
    required this.preview,
    required this.icon,
    required this.title,
    required this.app,
    required this.onTap,
    this.subtitle,
    this.pinToOperate = false,
    this.deviceName,
  });

  final SessionPreview? preview;
  final IconData icon;
  final String title;
  final String? subtitle;
  final bool pinToOperate;
  final String? deviceName;
  final AppController app;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final muted = Theme.of(context).textTheme.bodySmall
        ?.copyWith(color: palette.muted);
    final theme = terminalColorThemeOf(context, app.terminalTheme);
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AspectRatio(
              aspectRatio: 16 / 10,
              child: _thumbnail(context, theme),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
              child: Row(
                children: [
                  Icon(icon, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        if (subtitle != null && subtitle!.isNotEmpty)
                          Text(
                            subtitle!,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: muted,
                          ),
                      ],
                    ),
                  ),
                  if (pinToOperate)
                    Tooltip(
                      message: context.l10n.hostSessionPinToOperate,
                      child: Icon(
                        Icons.lock_outline,
                        size: 16,
                        color: palette.muted,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _thumbnail(BuildContext context, TerminalTheme theme) {
    final preview = this.preview;
    if (preview == null) return _Placeholder(icon: icon, theme: theme);
    return Stack(
      fit: StackFit.expand,
      children: [
        SessionPreviewView(
          preview: preview,
          theme: theme,
          textStyle: TerminalStyle(
            fontSize: app.terminalFontSize.toDouble(),
            fontFamily: 'monospace',
          ),
          placeholder: (context, preview) => _Placeholder(
            icon: icon,
            theme: theme,
            loading: preview.status == SessionPreviewStatus.loading,
            message: _unavailableText(context, preview),
          ),
        ),
        Positioned(
          right: 8,
          top: 8,
          child: ListenableBuilder(
            listenable: preview,
            builder: (context, _) =>
                preview.status == SessionPreviewStatus.closed
                ? _Badge(text: context.l10n.sessionPreviewEnded)
                : const SizedBox.shrink(),
          ),
        ),
      ],
    );
  }

  String? _unavailableText(BuildContext context, SessionPreview preview) {
    if (preview.status != SessionPreviewStatus.unavailable) return null;
    final l10n = context.l10n;
    return switch (preview.code) {
      RemoteErrorCode.previewNotAllowed => l10n.sessionPreviewNeedsPin,
      RemoteErrorCode.featureUnavailable when deviceName != null =>
        l10n.sessionPreviewUpdate(deviceName!),
      _ => l10n.sessionPreviewUnavailable,
    };
  }
}

class _Placeholder extends StatelessWidget {
  const _Placeholder({
    required this.icon,
    required this.theme,
    this.loading = false,
    this.message,
  });

  final IconData icon;
  final TerminalTheme theme;
  final bool loading;
  final String? message;

  @override
  Widget build(BuildContext context) {
    final foreground = theme.foreground.withValues(alpha: .7);
    return ColoredBox(
      color: theme.background,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (loading)
                SizedBox.square(
                  dimension: 22,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: foreground,
                  ),
                )
              else
                Icon(
                  message == null ? icon : Icons.visibility_off_outlined,
                  color: foreground,
                ),
              if (message != null) ...[
                const SizedBox(height: 8),
                Text(
                  message!,
                  textAlign: TextAlign.center,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: foreground, fontSize: 12),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: Colors.black.withValues(alpha: .6),
      borderRadius: BorderRadius.circular(6),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      child: Text(
        text,
        style: const TextStyle(color: Colors.white, fontSize: 11),
      ),
    ),
  );
}

IconData _deviceIcon(String platform) => switch (platform) {
  'android' || 'ios' => Icons.smartphone_outlined,
  'web' => Icons.language_rounded,
  _ => Icons.computer_outlined,
};
