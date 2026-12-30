import 'dart:async';

import '../ssh/ssh_service.dart';
import '../ssh/tmux_service.dart';
import 'session_log.dart';
import 'terminal_session_reset.dart';
import 'terminal_tab_recovery.dart';
import 'terminal_tab_session.dart';
import 'terminal_tabs.dart';

/// A disconnect retains the terminal and history. A final close owns all
/// remaining resources, including teardown started by an earlier disconnect.
class TerminalTabResources {
  TerminalTabResources({
    required this.tabs,
    required this.locked,
    required this.invalidate,
    required this.closeTab,
    required this.detachHost,
    required this.cancelViewer,
    required this.stopRemote,
    required this.closePendingConsole,
    required this.detachTmux,
    required this.clearShell,
    required this.remoteRefusal,
    required this.cleanupEnded,
    required this.friendlyError,
    required this.changed,
  });

  final TerminalTabs tabs;
  final bool Function() locked;
  final Future<void> Function(String) closeTab;
  final Future<void> Function(TerminalTabSession) detachHost;
  final void Function(TerminalTabSession) invalidate,
      cancelViewer,
      stopRemote,
      closePendingConsole,
      remoteRefusal;
  final TmuxAttachHandle? Function(String) detachTmux;
  final void Function(TerminalTabSession, {required bool clearHistory})
  clearShell;
  final Future<void> Function(StreamSubscription<String>?, SshConnection?)
  cleanupEnded;
  final String Function(Object) friendlyError;
  final void Function() changed;

  final _settling = Expando<Future<void>>();
  final _stoppedDesktop = Expando<Future<void>>();

  Future<void> _track(TerminalTabSession tab, Future<void> cleanup) {
    final previous = _settling[tab];
    final pending = Future.wait<void>([?previous, cleanup])
        .then<void>((_) {}, onError: (Object _) {});
    _settling[tab] = pending;
    // Only live work belongs to the final drain. A completed future would
    // schedule late listeners in the zone of the earlier disconnect.
    unawaited(
      pending.then((_) {
        if (identical(_settling[tab], pending)) _settling[tab] = null;
      }),
    );
    return cleanup;
  }

  Future<void> cancel(String id) async {
    final tab = tabs.byId[id];
    if (tab == null || !tabs.isOpen(tab) || !tab.connectProgress.cancel()) {
      return;
    }
    invalidate(tab);
    if (tab.remoteSpawnedHost) return detachHost(tab);
    if (tab.remote != null) {
      cancelViewer(tab);
      return closeTab(id);
    }
    await _stop(tab, cancelling: true);
  }

  Future<void> disconnect(String id) async {
    final tab = tabs.byId[id];
    if (tab == null || !tabs.isOpen(tab) || locked()) return;
    if (tab.cloudSession != null) {
      invalidate(tab);
      tab.recovery?.blockAutomatic();
      tab.connectProgress.cancel();
      tab.connectionGeneration++;
      final cloud = tab.cloudSsh;
      final output = tab.outputSubscription;
      tab.cloudSsh = null;
      tab.outputSubscription = null;
      tab.state = 'disconnected';
      tab.recovery?.update(connected: false);
      changed();
      await _track(tab, () async {
        try {
          await cloud?.close();
        } finally {
          await output?.cancel();
        }
      }());
      return;
    }
    if (tab.remoteSpawnedHost) {
      invalidate(tab);
      return detachHost(tab);
    }
    if (tab.console != null || (tab.isRemoteViewer && tab.desktop == null)) {
      return closeTab(id);
    }
    if (tab.desktop != null) return;
    invalidate(tab);
    tab.connectProgress.cancel();
    await _stop(tab, cancelling: false);
  }

  Future<void> _stop(TerminalTabSession tab, {required bool cancelling}) async {
    tab.recovery?.blockAutomatic();
    tab.connectionGeneration++;
    tab.cancelPendingSshAuthentication();
    final cancellation = tab.connectionCancellation;
    tab.connectionCancellation = null;
    tab.telnetCancellation?.cancel();
    tab.telnetCancellation = null;
    tab.resetOutputCoalescer(flushPending: false);
    closePendingConsole(tab);
    final output = tab.outputSubscription;
    final connection = tab.connection, telnet = tab.telnet;
    final desktop = tab.desktop, console = tab.console;
    tab.outputSubscription = null;
    tab.connection = null;
    tab.telnet = null;
    tab.console = null;
    tab.sftp = null;
    tab.sftpOpening = null;
    if (!cancelling) {
      detachTmux(tab.id)?.close();
      clearShell(tab, clearHistory: false);
    }
    tab.log?.markClosed(SessionLogEndReason.user);
    tab.state = 'disconnected';
    tab.errorMessage = null;
    tab.recovery?.update(connected: false);
    changed();

    // The stopped display stays mounted until retry replaces it or the tab
    // closes. Only dispose it after its window renderers are gone.
    await _track(
      tab,
      Future.wait<void>([
        if (cancellation != null) Future.sync(cancellation.cancel),
        if (desktop != null)
          _stoppedDesktop[desktop] = Future.sync(desktop.close),
        if (console != null)
          Future<void>.sync(console.close).catchError((Object _) {}),
        cleanupEnded(output, connection),
        if (telnet != null) Future.sync(telnet.close),
      ]).then<void>((_) {}),
    );
  }

  void ended(
    TerminalTabSession tab,
    SshConnection connection, {
    Object? error,
  }) {
    bool current() => tabs.isOpen(tab) && identical(tab.connection, connection);
    if (!current()) return;
    tab.resetOutputCoalescer(flushPending: true);
    // Flushing the last output may synchronously notify other owners.
    if (!current()) return;
    // onDone is delivered after the stream has already cancelled its
    // subscription. Only a transport error can leave it listening.
    final subscription = error == null ? null : tab.outputSubscription;
    tab.outputSubscription = null;
    tab.connection = null;
    tab.sftp = null;
    tab.sftpOpening = null;
    detachTmux(tab.id)?.close();
    clearShell(tab, clearHistory: false);
    tab.state = 'disconnected';
    final disconnectReason =
        sshConnectionHealthOf(connection)?.keepaliveTimedOut == true
        ? 'keepalive_timeout'
        : error != null
        ? 'transport_error'
        : 'remote_closed';
    tab.recovery?.update(connected: false, disconnectReason: disconnectReason);
    tab.log?.markClosed(
      error == null ? SessionLogEndReason.remote : SessionLogEndReason.error,
      error: error,
    );
    if (error != null) tab.errorMessage = friendlyError(error);
    resetTerminalForNewSession(tab.terminal);
    remoteRefusal(tab);
    changed();
    unawaited(_track(tab, cleanupEnded(subscription, connection)));
  }

  static Future<void> cleanup(
    StreamSubscription<String>? subscription,
    SshConnection? connection,
  ) async {
    try {
      await subscription?.cancel();
    } catch (_) {
      // The output stream may already have ended.
    }
    try {
      await connection?.close();
    } catch (_) {
      // A transport failure was already reported by the output stream.
    }
  }

  Future<void> release(TerminalTabSession tab) async {
    tab.resetOutputCoalescer(flushPending: false);
    tab.cloudResizeDebounce?.cancel();
    stopRemote(tab);
    tab.connectProgress.retire();
    TerminalTabRecovery.release(tab);
    tab.log?.markClosed(SessionLogEndReason.user);
    closePendingConsole(tab);
    tab.telnetCancellation?.cancel();
    tab.telnetCancellation = null;
    final cloud = tab.cloudSsh;
    final desktop = tab.desktop;
    final console = tab.console;
    final telnet = tab.telnet;
    final cancellation = tab.connectionCancellation;
    final tmux = detachTmux(tab.id);
    final output = tab.outputSubscription;
    final connection = tab.connection;
    tab.cloudSsh = null;
    tab.desktop = null;
    tab.console = null;
    tab.telnet = null;
    tab.connectionCancellation = null;
    tab.outputSubscription = null;
    tab.connection = null;
    // SFTP channels are children of the SSH client. Their opening futures
    // check the tab identity and cannot reattach after removal.
    tab.sftp = null;
    tab.sftpOpening = null;

    Future<void> closeSsh() async {
      try {
        await output?.cancel();
      } finally {
        try {
          tmux?.close();
        } finally {
          await connection?.close();
        }
      }
    }

    Future<void> closeHistory() async {
      try {
        clearShell(tab, clearHistory: true);
        await tab.shellHistoryPersistenceQueue.timeout(
          const Duration(seconds: 5),
          onTimeout: () {},
        );
      } finally {
        tab.shellHistoryRepository?.close();
        tab.shellHistoryRepository = null;
        tab.onShellCommandsCompleted = null;
      }
    }

    Future<void> closeDesktop() async {
      if (desktop == null) return;
      try {
        await (_stoppedDesktop[desktop] ?? desktop.close());
      } finally {
        desktop.dispose();
      }
    }

    // Independent transports must still be released if one rejects close.
    try {
      await Future.wait<void>([
        ?_settling[tab],
        if (cloud != null) Future.sync(cloud.close),
        closeDesktop(),
        if (console != null) Future.sync(console.close),
        if (telnet != null) Future.sync(telnet.close),
        if (cancellation != null) Future.sync(cancellation.cancel),
        closeSsh(),
        closeHistory(),
      ]);
    } finally {
      await tab.terminal.closeMirror();
    }
  }
}
