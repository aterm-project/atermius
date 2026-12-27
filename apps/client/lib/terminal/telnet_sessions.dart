import 'dart:async';

import 'package:dartssh2/dartssh2.dart' show SSHSocket;

import '../api/api_client.dart';
import '../domain/connection_source.dart';
import '../domain/models.dart';
import '../l10n/l10n.dart';
import '../remote_access/contracts.dart';
import '../remote_access/egress/source_router.dart';
import '../telnet/telnet_errors.dart';
import '../telnet/telnet_session.dart';
import '../telnet/telnet_transport.dart';
import 'connect_progress.dart';
import 'session_log.dart';
import 'terminal_output_coalescer.dart';
import 'terminal_session_reset.dart';
import 'terminal_tab_session.dart';
import 'transport_tabs.dart';

class TelnetSessions {
  const TelnetSessions({
    required this.tabs,
    required this.savedHostFor,
    required this.beginLog,
    required this.openEgress,
    required this.friendlyError,
    required this.noteReconnectFailure,
    required this.noteRemoteEgressRefusal,
    required this.setNotice,
    required this.setError,
  });

  final TransportTabs tabs;
  final HostRecord? Function(HostRecord) savedHostFor;
  final SessionLogRecorder Function(HostRecord) beginLog;
  final Future<SSHSocket> Function(
    String deviceId,
    String host,
    int port, {
    required String protocol,
    required String tabId,
    required Future<void> cancel,
  })
  openEgress;
  final String Function(Object) friendlyError;
  final void Function(TerminalTabSession, String, {required bool remoteRefusal})
  noteReconnectFailure;
  final void Function(TerminalTabSession) noteRemoteEgressRefusal;
  final void Function(String) setNotice;
  final void Function(String) setError;

  /// Opens a plaintext Telnet terminal tab (RFC 854) for [host].
  ///
  /// Login is interactive in the terminal: no credential is resolved, no
  /// saved password or key is sent and login prompts are never parsed.
  /// Native platforms connect directly over TCP; browsers use the
  /// authenticated server Relay (same ticket, target checks and audit policy
  /// as SSH) and fail with an explicit unsupported error without one.
  Future<void> open(
    HostRecord host, {
    required ApiClient? client,
    required bool signedIn,
    TelnetChannelConnector? connectorOverride,
    String? expectedVaultId,
    void Function(String tabId)? onTabOpened,
    TerminalTabSession? reuseTab,
    bool activate = true,
    required RemoteSourcePlan sourcePlan,
    HostConnectionSource? sourceOverride,
  }) async {
    final issue = host.validate();
    if (issue != null) throw StateError(issue);
    // Saved-workspace restore binds the request to the Vault it was prepared
    // for and to a Host that still exists there (same guard as SSH).
    if (expectedVaultId != null) {
      if (tabs.scope().vaultId != expectedVaultId) {
        throw StateError(currentL10n.theVaultWasSwitchedWhilePreparing);
      }
      if (savedHostFor(host) == null) {
        throw StateError(currentL10n.theWorkspaceHostWasRemovedFrom);
      }
    }
    final viaDevice = sourcePlan.route == RemoteSourceRoute.device;
    final testConnector = viaDevice ? null : connectorOverride;
    final deviceId = tabs.scope().deviceId;
    // Server source: the relay. A remote client: its egress (any platform).
    final useRelay =
        !viaDevice &&
        testConnector == null &&
        (sourcePlan.route == RemoteSourceRoute.server ||
            !telnetDirectTcpSupported);
    if (useRelay && (client == null || deviceId == null || !signedIn)) {
      throw const TelnetException(TelnetFailure.unsupportedPlatform);
    }
    final tab = reuseTab ?? tabs.create(host, activate: activate);
    if (reuseTab == null) tab.sourceOverride = sourceOverride;
    tab.remoteDeviceId = sourcePlan.deviceId;
    tab.sourceRoute = sourcePlan.route;
    tab.remoteEgress = null;
    tab.sourceErrorCode = null;
    final connectionGeneration = ++tab.connectionGeneration;
    tab.resetOutputCoalescer(flushPending: false);
    tab.host = host;
    tab.state = 'connecting';
    tab.errorMessage = null;
    // New tabs and retries from the progress surface show their stage; a
    // recovery reconnect of a once-connected tab keeps its own overlay.
    final progressAttempt =
        reuseTab == null || reuseTab.connectProgress.isVisible
        ? tab.connectProgress.begin(ConnectStage.connecting)
        : null;
    final scopeCurrent = tabs.capture(tab, tabs.scope());
    bool ownsTab() =>
        tabs.isOpen(tab) && tab.connectionGeneration == connectionGeneration;
    bool current() => ownsTab() && scopeCurrent();
    void endStaleAttempt() {
      if (!ownsTab()) return;
      tab.telnetCancellation = null;
      tab.state = 'failed';
      final message = currentL10n.theWorkspaceChanged;
      tab.errorMessage = message;
      tab.log?.markFailed(StateError(message));
      tab.recovery?.update(connected: false);
      if (progressAttempt != null) {
        tab.connectProgress.fail(progressAttempt, message);
      }
      tabs.changed();
    }

    final cancellation = TelnetConnectCancellation();
    tab.telnetCancellation = cancellation;
    tab.connectionCancellation = null;
    tab.log = beginLog(host);
    // Once per tab (and per retry from the progress surface), not for every
    // automatic reconnect attempt of a dropped session.
    if (progressAttempt != null) {
      tab.terminal.write(telnetPlaintextTerminalNotice(host.endpoint));
    }
    onTabOpened?.call(tab.id);
    tabs.changed();
    // TelnetSession reports connector errors as "unreachable"; the remote
    // client's own reason is kept for the pane.
    RemoteAccessException? remoteFailure;
    try {
      final telnet = await TelnetSession.connect(
        host: host.address,
        port: host.port,
        connector: viaDevice
            ? (address, port) async {
                try {
                  return RelayTelnetChannel(
                    await openEgress(
                      sourcePlan.deviceId!,
                      address,
                      port,
                      protocol: 'telnet',
                      tabId: tab.id,
                      cancel: cancellation.whenCancelled,
                    ),
                  );
                } on RemoteAccessException catch (error) {
                  remoteFailure = error;
                  rethrow;
                }
              }
            : testConnector ??
                  (useRelay
                      ? (address, port) => connectTelnetViaRelay(
                          api: client!,
                          deviceId: deviceId!,
                          host: address,
                          port: port,
                        )
                      : connectTelnetDirect),
        cancellation: cancellation,
        // A remote client may ask for its PIN first (handshake ≤ 150 s).
        timeout: viaDevice
            ? const Duration(seconds: 150)
            : const Duration(seconds: 20),
        columns: tab.terminal.viewWidth,
        rows: tab.terminal.viewHeight,
      );
      if (!current() || cancellation.isCancelled) {
        // Closed, locked or switched scope while connecting: never attach a
        // late connection to a stale or reused tab.
        await telnet.close();
        endStaleAttempt();
        return;
      }
      tab.telnet = telnet;
      tab.telnetCancellation = null;
      tab.state = 'connected';
      tab.errorMessage = null;
      if (progressAttempt != null) {
        tab.connectProgress.succeed(progressAttempt);
      }
      tab.clearReconnectFailure();
      tab.recovery?.update(connected: true);
      tab.log?.markConnected();
      _listen(tab, telnet, current);
      setNotice(currentL10n.telnetConnectedToEndpoint(host.endpoint));
      tabs.changed();
    } catch (caught) {
      if (!current()) {
        endStaleAttempt();
        return;
      }
      final Object error = remoteFailure ?? caught;
      tab.telnetCancellation = null;
      tab.log?.markFailed(error);
      tab.state = 'failed';
      tab.errorMessage = friendlyError(error);
      tab.recovery?.update(connected: false);
      if (progressAttempt != null) {
        tab.connectProgress.fail(progressAttempt, tab.errorMessage!);
      } else if (tab.recovery?.everConnected == true) {
        noteReconnectFailure(
          tab,
          tab.errorMessage!,
          remoteRefusal: error is RemoteAccessException,
        );
      }
      setError(friendlyError(error));
      rethrow;
    }
  }

  void _listen(
    TerminalTabSession tab,
    TelnetSession telnet,
    bool Function() current,
  ) {
    // Check both enqueue and flush. A scope change can happen between them.
    bool attached() => current() && identical(tab.telnet, telnet);
    // A reconnect reuses the tab's terminal; start from default modes.
    resetTerminalForNewSession(tab.terminal);
    tab.resetOutputCoalescer(flushPending: false);
    final coalescer = TerminalOutputCoalescer(
      onFlush: (batch) {
        if (!attached()) return;
        tab.terminal.write(batch);
        tab.log?.output(batch);
        tab.publishOutputToFanout(batch);
      },
    );
    tab.outputCoalescer = coalescer;
    tab.outputSubscription = telnet.output.listen(
      (text) {
        if (!attached()) return;
        coalescer.add(text);
      },
      onError: (Object error) => _ended(tab, telnet, error: error),
      onDone: () => _ended(tab, telnet),
    );
    // The view may have been laid out while connecting.
    telnet.resize(tab.terminal.viewWidth, tab.terminal.viewHeight);
  }

  void _ended(TerminalTabSession tab, TelnetSession telnet, {Object? error}) {
    if (!tabs.isOpen(tab) || !identical(tab.telnet, telnet)) return;
    tab.resetOutputCoalescer(flushPending: true);
    final subscription = tab.outputSubscription;
    tab.outputSubscription = null;
    tab.telnet = null;
    tab.state = 'disconnected';
    tab.recovery?.update(
      connected: false,
      disconnectReason: error != null ? 'transport_error' : 'remote_closed',
    );
    tab.log?.markClosed(
      error == null ? SessionLogEndReason.remote : SessionLogEndReason.error,
      error: error,
    );
    if (error != null) tab.errorMessage = friendlyError(error);
    resetTerminalForNewSession(tab.terminal);
    tab.terminal.write(currentL10n.telnetConnectionClosedTerminal);
    noteRemoteEgressRefusal(tab);
    tabs.changed();
    unawaited(() async {
      try {
        await subscription?.cancel();
      } catch (_) {}
      await telnet.close();
    }());
  }
}
