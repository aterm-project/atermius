import 'dart:async';

import '../domain/connection_source.dart';
import '../l10n/l10n.dart';
import '../remote_access/egress/source_router.dart';
import '../terminal/connect_progress.dart';
import '../terminal/terminal_output_coalescer.dart';
import '../terminal/terminal_session_reset.dart';
import '../terminal/terminal_tab_session.dart';
import '../terminal/terminal_tabs.dart';
import 'ssh_route.dart';
import 'ssh_service.dart';

/// A pending tab is already registered. A retry must leave the old generation
/// untouched until credential preparation has succeeded.
final class SshTabPreparation {
  SshTabPreparation.pending(this._tabs, this.tab)
    : _generation = tab.connectionGeneration,
      _reused = false,
      progressAttempt = tab.connectProgress.attempt;

  SshTabPreparation.retry(this._tabs, this.tab, this._generation)
    : _reused = true,
      progressAttempt = tab.connectProgress.isVisible
          ? tab.connectProgress.begin()
          : null;

  final TerminalTabs _tabs;
  final TerminalTabSession tab;
  final int _generation;
  final bool _reused;
  final int? progressAttempt;

  bool get ownsPendingTab =>
      !_reused && _tabs.isOpen(tab) && tab.connectionGeneration == _generation;

  bool get _canRetry =>
      tab.recovery?.available == true &&
      tab.connectionGeneration == _generation;

  void failRetry(Object error, String Function(Object) message) {
    if (_reused && progressAttempt != null) _failProgress(message(error));
  }

  void _failProgress(String message) {
    if (progressAttempt case final token?) {
      tab.connectProgress.fail(token, message);
    }
  }

  SshTabAttempt? start({
    required SshRoute route,
    required Map<String, String> fingerprints,
    required RemoteSourcePlan plan,
    required HostConnectionSource? sourceOverride,
    required bool Function() scopeCurrent,
  }) {
    if (_reused && !_canRetry) {
      _failProgress(currentL10n.theWorkspaceChanged);
      return null;
    }
    // A stop, close or replacement already owns the tab state.
    if (!_reused && !ownsPendingTab) return null;
    final attempt = SshTabAttempt._(
      this,
      _reused ? ++tab.connectionGeneration : tab.connectionGeneration,
      scopeCurrent,
    );
    tab.host = route.target.host;
    tab.state = 'connecting';
    tab.errorMessage = null;
    if (!_reused) tab.sourceOverride = sourceOverride;
    tab.remoteDeviceId = plan.deviceId;
    tab.sourceRoute = plan.route;
    tab.remoteEgress = null;
    tab.sourceErrorCode = null;
    tab.connectionCancellation = attempt.cancellation;
    tab.sshAuthenticationCancelled = attempt._authentication;

    // Only retain the revalidated host snapshots and hashes. In particular
    // output callbacks must not keep the resolved route's credentials alive.
    tab.connectionCredentialFingerprints
      ..clear()
      ..addAll(fingerprints);
    tab.connectionHostSnapshots
      ..clear()
      ..addAll(route.hostSnapshots);
    tab.verifiedHostKeys.clear();
    return attempt;
  }
}

/// Owns one SSH handshake and the output stream it hands to the tab.
/// Scope changes invalidate authentication but still allow the owner to
/// report a failure. A replaced generation must leave the new owner alone.
final class SshTabAttempt {
  SshTabAttempt._(this._preparation, this._generation, this._scopeCurrent);

  final SshTabPreparation _preparation;
  final int _generation;
  final bool Function() _scopeCurrent;
  final cancellation = SshConnectCancellation();
  final _authentication = Completer<void>();

  TerminalTabSession get tab => _preparation.tab;
  int? get progressAttempt => _preparation.progressAttempt;
  Future<void> get authenticationCancelled => _authentication.future;
  bool get ownsTab =>
      _preparation._tabs.isOpen(tab) && tab.connectionGeneration == _generation;

  bool current() => ownsTab && _scopeCurrent();

  void advance(ConnectStage stage) {
    if (!ownsTab) return;
    if (progressAttempt case final token?) {
      tab.connectProgress.advance(token, stage);
    }
  }

  void verified(VerifiedTerminalHostKey key) {
    if (current()) tab.verifiedHostKeys[key.key] = key;
  }

  /// On rejection the caller still owns the transport and must close it.
  bool attach(
    SshConnection connection, {
    required void Function(TerminalTabSession, SshConnection, {Object? error})
    ended,
  }) {
    if (!ownsTab ||
        (_preparation._reused && tab.recovery?.available != true) ||
        !_scopeCurrent()) {
      return false;
    }
    tab.connection = connection;
    transferSshConnectOwnership(connection);
    tab.connectionCancellation = null;
    tab.state = 'connected';
    tab.errorMessage = null;
    if (progressAttempt case final token?) {
      tab.connectProgress.succeed(token);
    }
    tab.clearReconnectFailure();
    tab.recovery?.update(connected: true);
    tab.log?.markConnected();
    beginTerminalSession(tab.terminal);
    // A retained terminal may never relayout. Replay its size for each PTY.
    connection.resize(tab.terminal.viewWidth, tab.terminal.viewHeight);
    _listen(connection, (error) => ended(tab, connection, error: error));
    return true;
  }

  void _listen(SshConnection connection, void Function(Object?) ended) {
    bool active() => ownsTab && identical(tab.connection, connection);
    tab.resetOutputCoalescer(flushPending: false);
    final coalescer = TerminalOutputCoalescer(
      onFlush: (batch) {
        if (!active()) return;
        tab.terminal.write(batch);
        tab.log?.output(batch);
        tab.publishOutputToFanout(batch);
      },
    );
    tab.outputCoalescer = coalescer;
    tab.outputSubscription = connection.output.listen(
      (text) {
        if (active()) coalescer.add(text);
      },
      onError: (Object error) => ended(error),
      onDone: () => ended(null),
    );
  }

  bool fail(
    Object error, {
    required String Function(Object) friendlyError,
    required String Function(Object) progressMessage,
  }) {
    if (!ownsTab) return false;
    tab.cancelPendingSshAuthentication();
    tab.log?.markFailed(error);
    tab.state = 'failed';
    tab.recovery?.update(connected: false);
    tab.errorMessage = friendlyError(error);
    if (progressAttempt != null) {
      _preparation._failProgress(progressMessage(error));
    }
    return true;
  }

  void finish() {
    final token = progressAttempt;
    if (token != null && ownsTab && tab.connectProgress.isCurrent(token)) {
      _preparation._failProgress(
        tab.errorMessage ?? currentL10n.theWorkspaceChanged,
      );
    }
  }
}
