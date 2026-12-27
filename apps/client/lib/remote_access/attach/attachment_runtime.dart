import 'package:flutter/foundation.dart';

import '../../desktop/desktop_session.dart';
import '../contracts.dart';
import '../core/remote_access_controller.dart';
import '../egress/egress_dialer.dart' show remoteEgressDialSupported;
import '../egress/egress_tcp_handler.dart';
import 'attach_host.dart';
import 'desktop_attach_handler.dart';
import 'serial_ports_handler.dart';
import 'session_end_handler.dart';
import 'session_reporter.dart';
import 'spawn_console_handler.dart';
import 'spawn_session.dart';
import 'terminal_attach_handler.dart';

/// Registers a target's handlers and session source for the lifetime of one
/// Remote Access controller. The tab owner retains the local transports.
class RemoteAttachmentRuntime {
  RemoteAttachmentRuntime({
    required this.core,
    required RemoteAttachHost terminalHost,
    required RemoteDesktopAttachHost desktopHost,
    required RemoteSessionReporterHost reporterHost,
    required RemoteSessionSpawnHost spawnHost,
    required RemoteSessionVia? Function(String id) viaOf,
    required this.onViewersChanged,
  }) : terminals = RemoteTerminalAttachments(host: terminalHost),
       desktops = RemoteDesktopAttachments(host: desktopHost) {
    core
      ..registerHandler(TerminalAttachHandler(terminals))
      ..registerHandler(SpawnConsoleHandler(terminals))
      ..registerHandler(SerialPortsHandler(terminals))
      ..registerHandler(SessionEndHandler(terminals));
    // Browsers may request a saved host but must never run one for a peer.
    if (!kIsWeb) {
      final handler = SpawnSessionHandler(terminals, spawnHost);
      spawnHandler = handler;
      core.registerHandler(handler);
      terminals.addListener(onViewersChanged);
    }
    if (remoteEgressDialSupported) core.registerHandler(EgressTcpHandler());
    core.registerHandler(DesktopAttachHandler(desktops));
    reporter = SessionReporter(reporterHost, attachments: [terminals, desktops])
      ..viaOf = viaOf
      ..desktopAttachable = (session) =>
          (session as DesktopSession).directEngineActive;
    core
      ..sessionSource = reporter
      ..addListener(_accessChanged);
  }

  final RemoteAccessController core;
  final RemoteTerminalAttachments terminals;
  final RemoteDesktopAttachments desktops;
  final VoidCallback onViewersChanged;
  late final SessionReporter reporter;
  SpawnSessionHandler? spawnHandler;
  bool _wasEnabled = false;

  void _accessChanged() {
    final enabled = core.remoteAccessEnabled;
    if (_wasEnabled && !enabled) {
      // Turning off Remote Access keeps spawned consoles as local tabs.
      terminals.convertAllSpawned();
    }
    _wasEnabled = enabled;
  }

  /// Stop channel dispatch before disposing the listeners used by handlers.
  void dispose() {
    core.removeListener(_accessChanged);
    terminals.removeListener(onViewersChanged);
    core.dispose();
    reporter.dispose();
    terminals.dispose();
    desktops.dispose();
  }
}
