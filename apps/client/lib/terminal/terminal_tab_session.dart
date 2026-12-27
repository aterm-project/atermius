import 'dart:async';
import 'dart:convert';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart';

import '../console/local_console.dart';
import '../desktop/desktop_session.dart';
import '../desktop/window/desktop_window.dart';
import '../domain/connection_source.dart';
import '../domain/known_host.dart';
import '../domain/models.dart';
import '../platform/window_tab_merge.dart';
import '../remote_access/attach/remote_tab_binding.dart';
import '../remote_access/attach/terminal_attach_client.dart';
import '../remote_access/egress/remote_egress_socket.dart';
import '../remote_access/egress/source_router.dart';
import '../ssh/cloud_ssh.dart';
import '../ssh/ssh_service.dart';
import '../telnet/telnet_session.dart';
import 'connect_progress.dart';
import 'encrypted_shell_history_repository.dart';
import 'live_terminal_window.dart';
import 'mirrored_terminal.dart';
import 'session_log.dart';
import 'session_recovery.dart';
import 'shell_integration_protocol.dart';
import 'shell_integration_session.dart';
import 'terminal_output_coalescer.dart';
import 'terminal_scrollback.dart';
import 'terminal_scrollback_tiers.dart';
import 'terminal_size_follow.dart';

const maxShellIntegrationHistoryCommands = 500;

/// Runtime-only state for one interactive SSH terminal tab.
///
/// The Terminal model stays with the connection so output received while the
/// Terminal page is not mounted remains in that tab's scrollback.
class TerminalTabSession {
  TerminalTabSession({
    required this.id,
    required this.host,
    this.shellHistoryVaultId,
    this.onShellHistoryChanged,
  }) : terminal = MirroredTerminal(
         maxLines: terminalScrollbackLines,
         scrollback: newTerminalScrollback(),
       );

  final String id;
  final String? shellHistoryVaultId;
  HostRecord? host;

  /// Whether the touch key bar belongs under this tab: an SSH session, here,
  /// through the server, or on another device (Remote Access).
  bool get takesTerminalKeybar =>
      connection != null ||
      cloudSsh != null ||
      console is RemoteAttachedConsole;
  final MirroredTerminal terminal;
  SshConnection? connection;
  CloudSshSession? cloudSession;
  CloudSshAttachment? cloudSsh;
  String? cloudVaultId;
  String? cloudAccountId;
  String? cloudServerUrl;
  bool cloudEnded = false;

  /// This tab joined another member's Server Sync window: it can leave it,
  /// never end it.
  bool cloudGuest = false;

  /// Who is in this Server Sync window and who has the keyboard; null on a
  /// server without joining, and before the first frame.
  final ValueNotifier<CloudSshRoster?> cloudRoster = ValueNotifier(null);
  bool get canEndCloudSsh =>
      cloudSession != null && !cloudGuest && !cloudEnded && !closed;
  bool cloudRenderingOutput = false;

  /// Set while this tab shows a shared session at a size another device
  /// decides: the view keeps that grid and scales it to fit instead of
  /// reflowing the session to its own width. Null while this tab sizes the
  /// session to its view. Server Sync windows follow unless
  /// [cloudSizeOwner]; Remote Access views always follow the target, and a
  /// target's tab follows the viewer that took its size
  /// ([viewerOwnsSize]).
  final ValueNotifier<TerminalSizeFollow?> sizeFollow = ValueNotifier(null);

  /// Remote Access target: the controlling viewer took this tab's size, so
  /// the session has that viewer's size and this tab shows it scaled, until
  /// A's user types here or takes the size back (or the viewer lets go).
  bool viewerOwnsSize = false;

  /// A colleague joining this directly connected terminal typed at their size.
  bool joinSized = false;

  /// A guest in a colleague's directly connected terminal.
  bool directJoin = false;

  /// Server Sync: whether this window decides the shared PTY size. Decided
  /// at the first attach (no other device attached), and taken by "Fit to
  /// this window" or by typing here; lost when another device resizes the
  /// PTY.
  bool cloudSizeOwner = false;
  bool cloudSizeDecided = false;

  /// Server Sync: sizes this window sent that the server has not echoed.
  /// Kept when ownership is lost: an echo that comes after the other
  /// device's size means this window wrote last, and owns the size again.
  final List<(int, int)> cloudSizesInFlight = [];

  /// Server Sync: the PTY size as this window last saw it, and the last size
  /// it saw while owning it (to tell, after a dropped link, whether another
  /// device resized the PTY in the meantime).
  (int, int)? cloudSize;
  (int, int)? cloudOwnedSize;
  (int, int)? cloudPendingSize;
  Timer? cloudResizeDebounce;

  /// The grid this tab's view can show at its current size and font.
  (int, int)? viewGrid;

  /// Set while the controller applies a followed size to [terminal], so the
  /// terminal's onResize does not send that size back as this tab's own.
  bool applyingFollowedSize = false;
  LocalConsole? console;
  String? consoleSerialPort;
  int? consoleBaudRate;

  /// Non-secret launch metadata of an embedded local shell (null for serial
  /// consoles and every non-Console tab). Used by duplicate/split/window sets.
  LocalShellLaunch? consoleShell;
  DesktopSession? desktop;

  /// A terminal tab that was moved here from another Atermius window: the
  /// session is that window's, and [console] passes on what is typed.
  LiveTerminalWindowClient? moved;

  /// A view of a session of another device (remote attach, design §9): the
  /// session is that device's, and [console] is a RemoteAttachedConsole.
  /// Such tabs are never reported or attachable themselves.
  RemoteTabBinding? remote;

  /// A saved SSH/Telnet Host that runs on [remote]'s device (`spawn.session`,
  /// design §7.7a): that device opened it as a tab of its own and this tab
  /// is attached to it in control mode, answering the questions its
  /// connection asks there. Closing this tab only detaches; retries and
  /// reconnects attach to the same tab again while it is open there,
  /// otherwise open the Host there again.
  bool remoteSpawnedHost = false;

  /// False for tabs that need this device's own SSH connection (MCP
  /// `host_connect`/`ssh_run`, the Files page, forwarding): a Host whose
  /// Connection Source is another device connects through its egress.
  bool remoteSpawnAllowed = true;

  /// Why this tab runs on this device through its remote client's egress
  /// instead of on that device (design §7.7a fallback). Kept for the tab's
  /// retries and reconnects, so the reason is written once.
  String? remoteSpawnFallback;

  /// Target side: the device this tab was opened for by `spawn.session`. The
  /// tab is an ordinary tab of this device; this only shows the remote badge
  /// while that device is attached and lets it attach again.
  String? remoteOpenedFor;

  /// The saved Host a moved tab belongs to in the window it came from.
  String? movedHostId;

  /// The protocol of [movedHostId] the moved session uses, when known.
  HostProtocol? movedHostProtocol;

  /// Shown here for another window, which keeps the session (a terminal
  /// through [moved], a desktop through its mirror).
  bool get isMoved => moved != null || desktop is MirroredDesktopSession;

  WindowTabMergeClient? get tabMerge {
    final remoteDesktop = desktop;
    return moved?.tabMerge ??
        (remoteDesktop is MirroredDesktopSession
            ? remoteDesktop.tabMerge
            : null);
  }

  /// Plaintext Telnet session for a [HostProtocol.telnet] tab. Never set for
  /// SSH or Console tabs; SSH-only features check [connection] instead.
  TelnetSession? telnet;
  TelnetConnectCancellation? telnetCancellation;

  /// A Console that is still opening (an Android USB adapter waiting for
  /// Android's USB access prompt). Stop, disconnect and close end it at once
  /// so the port is never opened for a tab that no longer wants it.
  LocalConsole? pendingConsole;

  /// The live interactive transport (SSH, Telnet or Console), used for
  /// terminal focus/keyboard decisions. SSH-only features use [connection].
  Object? get liveTerminalTransport =>
      cloudSsh ?? connection ?? telnet ?? console;
  SshConnectCancellation? connectionCancellation = SshConnectCancellation();
  StreamSubscription<String>? outputSubscription;
  TerminalOutputCoalescer? outputCoalescer;
  void resetOutputCoalescer({bool flushPending = false}) {
    final active = outputCoalescer;
    outputCoalescer = null;
    active?.close(flushPending: flushPending);
  }

  final Map<Object, void Function(String text)> _outputFanout = {};
  SftpClient? sftp;
  Future<SftpClient>? sftpOpening;
  List<SftpName> sftpEntries = [];
  String sftpPath = '/';
  bool detached = false;
  String state = 'connecting';
  String? errorMessage;
  bool closed = false;
  SessionRecovery? recovery;
  int connectionGeneration = 0;
  String? _reconnectFailure;

  void clearReconnectFailure() => _reconnectFailure = null;

  int get viewColumns => viewGrid?.$1 ?? terminal.viewWidth;
  int get viewRows => viewGrid?.$2 ?? terminal.viewHeight;

  /// Why reconnecting this once-connected tab failed, written to its terminal
  /// (the "Connection lost" card stays above it). Automatic attempts repeat,
  /// so the same reason is written once per interruption.
  void noteReconnectFailure(String message) {
    if (closed || _reconnectFailure == message) return;
    _reconnectFailure = message;
    terminal.write('\r\n\x1b[31m$message\x1b[0m\r\n');
  }

  /// Initial-connection surface (loading / failed / stopped). Idle once the
  /// tab has connected; later drops use [recovery] instead.
  final ConnectProgress connectProgress = ConnectProgress();

  /// SSH Host this tab connects through instead of the target's saved Jump
  /// Host. Chosen from the failed-connection surface, kept only for this tab
  /// (its retries and reconnects) and never written to the Host record.
  String? temporaryJumpHostId;

  /// Connection Source the tab was opened with instead of the Host's own
  /// (`openTerminalTab(sourceOverride:)`); retries and reconnects keep it.
  HostConnectionSource? sourceOverride;

  /// The remote client this tab connects through (Connection Source
  /// `device:<id>`), null for Local and Server.
  String? remoteDeviceId;

  /// Who dials for this tab's current attempt (null before the first).
  RemoteSourceRoute? sourceRoute;

  /// The `egress.tcp` socket of the current attempt through [remoteDeviceId]:
  /// its close code says why the connection ended.
  RemoteEgressSocket? remoteEgress;

  /// Why the tab's Connection Source could not be used (a RemoteErrorCode
  /// or RemoteSourceError); nothing was dialled. Null otherwise.
  String? sourceErrorCode;

  /// False for tabs that must stay client-side connections (saved Workspace
  /// panes): retrying a [sourceErrorCode] tab never picks Server Sync.
  bool sourceAllowsServerSync = true;

  /// Session-log lifecycle row for this SSH tab (sanitized; transcript only
  /// when the user enabled recording before the tab opened).
  SessionLogRecorder? log;
  Completer<void> sshAuthenticationCancelled = Completer<void>();
  final Map<String, String> connectionCredentialFingerprints = {};
  final Map<String, String> connectionHostSnapshots = {};
  final Map<String, VerifiedTerminalHostKey> verifiedHostKeys = {};
  ShellIntegrationSession? shellIntegration;
  final List<ShellIntegrationCompletedCommand> _shellIntegrationHistory = [];
  void Function()? onShellHistoryChanged;
  void Function(List<ShellIntegrationCompletedCommand> commands)?
  onShellCommandsCompleted;
  EncryptedShellHistoryRepository? shellHistoryRepository;
  Future<void> shellHistoryPersistenceQueue = Future<void>.value();
  Future<void> shellHistoryRestoration = Future<void>.value();
  int shellHistoryRestorationGeneration = 0;

  List<ShellIntegrationCompletedCommand> get shellIntegrationHistory =>
      List.unmodifiable(_shellIntegrationHistory);

  void appendShellIntegrationHistory(
    Iterable<ShellIntegrationCompletedCommand> commands,
  ) {
    final added = List<ShellIntegrationCompletedCommand>.unmodifiable(commands);
    if (added.isEmpty) return;
    _shellIntegrationHistory.addAll(added);
    final overflow =
        _shellIntegrationHistory.length - maxShellIntegrationHistoryCommands;
    if (overflow > 0) _shellIntegrationHistory.removeRange(0, overflow);
    onShellCommandsCompleted?.call(added);
    onShellHistoryChanged?.call();
  }

  void replaceShellIntegrationHistory(
    Iterable<ShellIntegrationCompletedCommand> commands,
  ) {
    _shellIntegrationHistory
      ..clear()
      ..addAll(commands);
    final overflow =
        _shellIntegrationHistory.length - maxShellIntegrationHistoryCommands;
    if (overflow > 0) _shellIntegrationHistory.removeRange(0, overflow);
    onShellHistoryChanged?.call();
  }

  void clearShellIntegrationHistory() {
    _shellIntegrationHistory.clear();
    onShellHistoryChanged?.call();
  }

  String enableShellIntegration() {
    final existing = shellIntegration;
    if (existing != null && existing.isActive) {
      return existing.bootstrapCommand;
    }
    existing?.close();
    final integration = ShellIntegrationSession(terminalId: id);
    shellIntegration = integration;
    terminal.onPrivateOSC = (code, args) {
      if (closed || !identical(shellIntegration, integration)) return;
      final completed = integration.accept(code, args);
      if (completed.isNotEmpty) appendShellIntegrationHistory(completed);
      if (!integration.isActive) {
        shellIntegration = null;
        terminal.onPrivateOSC = null;
        onShellHistoryChanged?.call();
      }
    };
    onShellHistoryChanged?.call();
    return integration.bootstrapCommand;
  }

  void disableShellIntegration({bool clearHistory = false}) {
    shellIntegration?.close();
    shellIntegration = null;
    terminal.onPrivateOSC = null;
    if (clearHistory) clearShellIntegrationHistory();
    onShellHistoryChanged?.call();
  }

  Object addOutputFanout(void Function(String text) listener) {
    final token = Object();
    _outputFanout[token] = listener;
    return token;
  }

  void removeOutputFanout(Object token) => _outputFanout.remove(token);

  void publishOutputToFanout(String text) {
    for (final listener in _outputFanout.values.toList(growable: false)) {
      try {
        listener(text);
      } catch (_) {
        // An optional observer must never interrupt the SSH output stream.
      }
    }
  }

  void cancelPendingSshAuthentication() {
    if (!sshAuthenticationCancelled.isCompleted) {
      sshAuthenticationCancelled.complete();
    }
  }
}

class VerifiedTerminalHostKey {
  const VerifiedTerminalHostKey({
    required this.host,
    required this.port,
    required this.algorithm,
    required this.fingerprint,
  });

  final String host;
  final int port;
  final String algorithm;
  final String fingerprint;

  String get endpoint => endpointKey(host: host, port: port);
  String get key => '$endpoint|$algorithm';

  /// Includes the presented fingerprint so a changed key cannot consume a
  /// proof for another key at the same endpoint and algorithm.
  String get proofKey => jsonEncode([host, port, algorithm, fingerprint]);
}

class KnownHostApprovalRequest {
  const KnownHostApprovalRequest({
    required this.host,
    required this.port,
    required this.algorithm,
    required this.fingerprint,
    required this.previouslyRevoked,
    this.legacyAlgorithms = const [],
    this.offlineTransportUnavailable = false,
    this.tabId,
  });

  final String host;
  final int port;
  final String algorithm;
  final String fingerprint;
  final bool previouslyRevoked;
  final List<String> legacyAlgorithms;
  final bool offlineTransportUnavailable;

  /// The tab whose connection asks: the review is shown inside that tab's
  /// pane, which is never selected for it (its tab shows a yellow dot).
  final String? tabId;

  String get endpoint => endpointKey(host: host, port: port);
}

/// A question a Host session opened on another device waits on that this
/// build cannot show (`spawn.session` prompt kind `other`, design §7.7a): its
/// pane only offers to reject it; that device's user can answer it there.
class RemoteSpawnOtherQuestion {
  const RemoteSpawnOtherQuestion({required this.deviceName});

  final String deviceName;
}
