import 'dart:async';

import '../domain/models.dart';
import '../remote_access/contracts.dart';
import '../remote_access/egress/remote_egress_socket.dart';
import '../remote_access/egress/source_router.dart';
import '../ssh/native_ssh_connection.dart';
import '../ssh/ssh_service.dart';
import 'session_recovery.dart';
import 'terminal_tab_session.dart';
import 'terminal_tabs.dart';

typedef ReopenTab = Future<void> Function(HostRecord, TerminalTabSession);

/// A tab keeps the identity and protocol of the workspace in which it was
/// opened. Retry resolves the latest host and credentials in that scope.
class TerminalTabRecovery {
  TerminalTabRecovery({
    required this.tabs,
    required this.scope,
    required this.hosts,
    required this.savedNow,
    required this.requested,
    required this.terminal,
    required this.desktop,
    required this.bySource,
    required this.console,
    required this.attachCloud,
    required this.attachRemote,
    required this.openCloud,
    required this.disconnect,
    required this.close,
    required this.friendlyError,
    required this.changed,
  });

  final TerminalTabs tabs;
  final TerminalConnectScope? Function() scope;
  final List<HostRecord> hosts;
  final HostRecord Function(HostRecord) savedNow;
  final void Function(HostRecord) requested;
  final ReopenTab terminal, desktop;
  final Future<void> Function(
    HostRecord host,
    TerminalTabSession tab,
    bool Function() isCurrent,
  )
  bySource;
  final Future<void> Function(TerminalTabSession) console,
      attachCloud,
      attachRemote;
  final Future<void> Function(HostRecord) openCloud;
  final Future<void> Function(String) disconnect, close;
  final String Function(Object) friendlyError;
  final void Function() changed;

  // A reconnect may still be preparing credentials before the transport
  // increments connectionGeneration. Supersede its callbacks immediately.
  final _operations = Expando<Object>();

  void invalidate(TerminalTabSession tab) => _operations[tab] = Object();

  void install(TerminalTabSession tab) {
    if (tab.recovery != null) return;
    final host = tab.host;
    final saved = hosts.any((h) => h.id == host?.id) ? host : null;
    final current = captureTerminalConnectScope(scope);
    tab.recovery = SessionRecovery(
      automatic: host?.protocol.isTerminal == true,
      keepSshAlive: host?.protocol == HostProtocol.ssh,
      // Disconnect invalidates the operation and transport generation before
      // its first await. Slow cleanup must not hold up a manual replacement.
      cancelExpiredAttempt: () {
        // Opening a new attachment cancels the previous OPEN. Disconnect
        // would instead close the viewer's tab and lose its history.
        if (tab.isRemoteViewer) return;
        unawaited(disconnect(tab.id).catchError((Object _) {}));
      },
      isCurrent: () =>
          tabs.isOpen(tab) &&
          current() &&
          (saved == null ||
              hosts.any((h) => h.id == saved.id && h.supports(saved.protocol))),
      onUserRetry: () {
        if (tab.isRemoteViewer) return;
        if (tab.host case final host? when host.protocol.isTerminal) {
          requested(host);
        }
      },
      reconnect: () => reconnect(tab.id),
    );
  }

  static void release(TerminalTabSession tab) {
    tab.recovery?.dispose();
    tab.recovery = null;
  }

  String failureMessage(Object error) =>
      error is StateError ? error.message : friendlyError(error);

  void fail(TerminalTabSession tab, int? attempt, Object error) {
    if (!tabs.isOpen(tab) ||
        (attempt != null && !tab.connectProgress.isCurrent(attempt))) {
      return;
    }
    tab.cancelPendingSshAuthentication();
    tab.log?.markFailed(error);
    tab.state = 'failed';
    tab.errorMessage = failureMessage(error);
    tab.recovery?.update(connected: false);
    if (attempt != null) {
      tab.connectProgress.fail(attempt, tab.errorMessage!);
    } else if (tab.recovery?.everConnected == true) {
      noteFailure(
        tab,
        tab.errorMessage!,
        remoteRefusal: error is RemoteAccessException,
      );
    }
    changed();
  }

  bool canRetry(String id) {
    final tab = tabs.byId[id];
    return tab != null &&
        tabs.isOpen(tab) &&
        !tab.isRemoteViewer &&
        !tab.cloudEnded &&
        tab.connectProgress.isVisible &&
        !tab.connectProgress.isLoading &&
        tab.recovery?.available == true;
  }

  bool canUseJump(String id) {
    final tab = tabs.byId[id];
    return tab != null &&
        tab.host?.protocol == HostProtocol.ssh &&
        !tab.remoteSpawnedHost &&
        tab.cloudVaultId == null &&
        canRetry(id);
  }

  Future<void> retryVia(String id, String? jumpHostId) async {
    if (!canUseJump(id)) return;
    tabs.byId[id]!.temporaryJumpHostId = jumpHostId;
    changed();
    await retry(id);
  }

  Future<void> retry(String id) async {
    final tab = tabs.byId[id];
    if (tab == null || !canRetry(id)) return;
    final operation = _operations[tab] = Object();
    final progress = tab.connectProgress;
    final before = progress.attempt;
    if (tab.host case final host?) requested(host);
    try {
      if (tab.cloudVaultId != null) {
        if (tab.cloudSession != null) {
          await attachCloud(tab);
        } else if (tab.host case final host?) {
          final current = captureTerminalConnectScope(scope);
          await close(id);
          if (_operations[tab] == operation && current()) {
            await openCloud(host);
          }
        }
        return;
      }
      if (tab.consoleShell != null || tab.consoleSerialPort != null) {
        await console(tab);
        return;
      }
      final saved = tab.host;
      if (saved == null) return;
      final host = savedNow(saved);
      if (tab.sourceErrorCode != null) {
        final current = captureTerminalConnectScope(scope);
        final generation = tab.connectionGeneration;
        await bySource(
          host,
          tab,
          () =>
              _operations[tab] == operation &&
              tab.connectionGeneration == generation &&
              current() &&
              tabs.isOpen(tab) &&
              canRetry(id),
        );
      } else if (host.protocol.isTerminal) {
        await terminal(host, tab);
      } else {
        await desktop(host, tab);
      }
    } on Object catch (error) {
      // Once an attempt starts, it reports its own sanitized failure.
      // Only surface preconditions that prevented it from starting.
      if (_operations[tab] != operation ||
          progress.attempt != before ||
          !canRetry(id) ||
          !tabs.isOpen(tab)) {
        return;
      }
      final message = failureMessage(error);
      if (progress.error == message) return;
      tab.state = 'failed';
      tab.errorMessage = message;
      progress.fail(progress.begin(), message);
      changed();
    }
  }

  Future<void> reconnect(String id) async {
    final tab = tabs.byId[id];
    if (tab == null ||
        tab.recovery?.available != true ||
        tab.state == 'connecting' ||
        tab.state == 'connected') {
      return;
    }
    if (tab.isRemoteViewer) return attachRemote(tab);
    final saved = tab.host;
    if (saved == null) return;
    final host = savedNow(saved);
    final operation = _operations[tab] = Object();
    bool current() =>
        _operations[tab] == operation &&
        tabs.isOpen(tab) &&
        tab.recovery?.available == true;
    try {
      if (tab.cloudSession != null) {
        await attachCloud(tab);
      } else if (tab.desktop != null) {
        await tab.desktop!.reconnect(host: host);
      } else {
        await terminal(host, tab);
      }
    } on Object catch (error) {
      if (current()) {
        if (error is SshHostKeyVerificationException) {
          tab.recovery?.blockAutomatic();
        }
        // A transport that threw before reporting its failure would leave
        // every later restore rejected by the 'connecting' guard above.
        if (tab.state == 'connecting') fail(tab, null, error);
      }
      rethrow;
    } finally {
      if (current()) {
        tab.recovery?.update(
          connected: tab.state == 'connected',
          connecting: tab.state == 'connecting',
        );
      }
    }
  }

  void noteRemoteRefusal(TerminalTabSession tab) {
    final egress = tab.remoteEgress;
    if (egress == null) return;
    tab.remoteEgress = null;
    final generation = tab.connectionGeneration;
    final operation = _operations[tab];
    void note() {
      final code = egress.closeCode;
      if (!remoteEgressEndIsRefusal(code) ||
          !tabs.isOpen(tab) ||
          tab.connectionGeneration != generation ||
          _operations[tab] != operation ||
          tab.remoteEgress != null ||
          tab.state == 'connecting' ||
          tab.state == 'connected') {
        return;
      }
      final message = friendlyError(
        RemoteAccessException(code!, deviceId: tab.remoteDeviceId),
      );
      tab.errorMessage = message;
      noteFailure(tab, message, remoteRefusal: true);
      if (remoteSourceFinalCodes.contains(code)) tab.recovery?.blockAutomatic();
      changed();
    }

    if (egress.closeCode != null) {
      note();
    } else {
      // The transport noticed the end before the channel reported its code.
      unawaited(
        egress.done
            .timeout(remoteEgressCloseGrace, onTimeout: () {})
            .then((_) => note(), onError: (Object _) {}),
      );
    }
  }

  static void noteFailure(
    TerminalTabSession tab,
    String message, {
    required bool remoteRefusal,
  }) {
    tab.noteReconnectFailure(message);
    if (remoteRefusal) tab.recovery?.noteDisconnectMessage(message);
  }
}
