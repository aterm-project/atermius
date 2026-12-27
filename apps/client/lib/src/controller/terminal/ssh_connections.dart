import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../api/api_client.dart';
import '../../../domain/connection_source.dart';
import '../../../domain/models.dart';
import '../../../l10n/l10n.dart';
import '../../../remote_access/attach/host_requester.dart';
import '../../../remote_access/attach/opened_hosts.dart';
import '../../../remote_access/contracts.dart';
import '../../../remote_access/egress/source_router.dart';
import '../../../ssh/known_host_trust.dart' show KnownHostScope;
import '../../../ssh/native_ssh_connection.dart';
import '../../../ssh/ssh_host_key_verifier.dart';
import '../../../ssh/ssh_route.dart';
import '../../../ssh/ssh_service.dart';
import '../../../ssh/ssh_tab_attempt.dart';
import '../../../sync/known_host_decision_lock.dart';
import '../../../terminal/connect_progress.dart';
import '../../../terminal/terminal_tab_session.dart';
import '../workspace_context.dart';
import 'connection_contracts.dart';

/// Starts a scoped SSH attempt and connects it to a terminal tab.
mixin SshConnections on WorkspaceContext
    implements DesktopLaunch, ReconnectFeedback, EgressRouting {
  @protected
  RemoteHostRequester get remoteHostRequester;
  @protected
  RemoteOpenedHosts get remoteOpenedHosts;
  @protected
  KnownHostDecisionLock get decisionLock;
  SshConnectorForTesting? get sshConnectorForTesting;
  SshConnectorWithJumpForTesting? get sshConnectorWithJumpForTesting;
  SshConnectorWithRouteForTesting? get sshConnectorWithRouteForTesting;
  SshConnectorWithUserInfoForTesting? get sshConnectorWithUserInfoForTesting;
  SshConnectorWithCancellationForTesting?
  get sshConnectorWithCancellationForTesting;
  @protected
  SshRouteResolver get sshRoutes;
  @protected
  @override
  void installTerminalRecovery(TerminalTabSession tab);
  @protected
  TerminalTabSession openPendingSshTab(
    HostRecord host,
    void Function(String tabId)? onTabOpened, {
    bool activate = true,
  });
  @protected
  void failTerminalConnectAttempt(
    TerminalTabSession tab,
    int? progressAttempt,
    Object error,
  );
  @protected
  String connectFailureMessage(Object error);
  @protected
  Future<void> openTelnetTab(
    HostRecord host, {
    String? expectedVaultId,
    void Function(String tabId)? onTabOpened,
    TerminalTabSession? reuseTab,
    bool activate = true,
    required RemoteSourcePlan sourcePlan,
    HostConnectionSource? sourceOverride,
  });
  @protected
  SshHostKeyVerifier get sshHostKeys;
  @protected
  void handleTerminalConnectionEnded(
    TerminalTabSession tab,
    SshConnection connection, {
    Object? error,
  });
  @protected
  Future<void> restoreTerminalShellHistory(TerminalTabSession tab);

  late final _nativeSsh = NativeSshConnection(
    verifier: sshHostKeys,
    decisionLock: decisionLock,
    decisionScope: () => requireRepository().knownHostDecisionScope,
    direct: sshConnectorForTesting,
    jump: sshConnectorWithJumpForTesting,
    route: sshConnectorWithRouteForTesting,
    userInfo: sshConnectorWithUserInfoForTesting,
    cancellable: sshConnectorWithCancellationForTesting,
  );

  @protected
  Future<void> connectTerminalTab(
    HostRecord host, {
    String? expectedVaultId,
    void Function(String tabId)? onTabOpened,
    TerminalTabSession? reuseTab,
    bool userStarted = true,
    bool activate = true,
    RemoteSourcePlan? sourcePlan,
    HostConnectionSource? sourceOverride,
    bool remoteSpawn = true,
  }) async {
    if (reuseTab == null &&
        userStarted &&
        (expectedVaultId == null || expectedVaultId == activeVault?.id)) {
      noteHostRequested(host);
    }
    // Retries and reconnects decide the source again (no plan handed in).
    final plan =
        sourcePlan ??
        checkedSourcePlan(
          host,
          reuseTab: reuseTab,
          sourceOverride: sourceOverride,
          onTabOpened: onTabOpened,
          activate: activate,
        );
    if (plan == null) return;
    final request = _TabRequest(
      host: host,
      plan: plan,
      expectedVaultId: expectedVaultId,
      onTabOpened: onTabOpened,
      reuseTab: reuseTab,
      activate: activate,
      sourceOverride: sourceOverride,
    );
    return _dispatch(
      request,
      userStarted: userStarted,
      remoteSpawn: remoteSpawn,
    );
  }

  Future<void> _dispatch(
    _TabRequest request, {
    required bool userStarted,
    required bool remoteSpawn,
  }) {
    final host = request.host;
    if (_prepareRemoteSpawn(request, remoteSpawn)) {
      return remoteHostRequester.open(
        host,
        plan: request.plan,
        expectedVaultId: request.expectedVaultId,
        onTabOpened: request.onTabOpened,
        reuseTab: request.reuseTab,
        activate: request.activate,
        sourceOverride: request.sourceOverride,
      );
    }
    if (host.protocol == HostProtocol.ssh) return _connectSsh(request);
    if (host.protocol == HostProtocol.telnet) {
      return openTelnetTab(
        host,
        expectedVaultId: request.expectedVaultId,
        onTabOpened: request.onTabOpened,
        reuseTab: request.reuseTab,
        activate: request.activate,
        sourcePlan: request.plan,
        sourceOverride: request.sourceOverride,
      );
    }
    return openDesktopTab(
      host,
      onTabOpened: request.onTabOpened,
      reuseTab: request.reuseTab,
      userStarted: userStarted,
      activate: request.activate,
      sourcePlan: request.plan,
      sourceOverride: request.sourceOverride,
    );
  }

  bool _prepareRemoteSpawn(_TabRequest request, bool remoteSpawn) {
    final reuse = request.reuseTab;
    final plan = request.plan;
    final viaDevice = plan.route == RemoteSourceRoute.device;
    if (reuse != null &&
        reuse.remoteSpawnedHost &&
        (!viaDevice || !remoteSpawn)) {
      // Switching source detaches the tab but leaves the remote session alive.
      remoteHostRequester.dropLink(reuse);
      reuse.remoteSpawnedHost = false;
      reuse.remote = null;
    }
    final deviceId = plan.deviceId;
    final protocol = request.host.protocol;
    if (!viaDevice ||
        deviceId == null ||
        (protocol != HostProtocol.ssh && protocol != HostProtocol.telnet)) {
      return false;
    }
    if (!remoteSpawn || reuse?.remoteSpawnAllowed == false) {
      request.configure(tabsById, (tab) => tab.remoteSpawnAllowed = false);
      return false;
    }
    final fallback =
        reuse?.remoteSpawnFallback ??
        remoteHostRequester.staticFallback(request.host, plan);
    if (fallback == null) return true;
    // Run here through the device's egress and show the reason once.
    request.configure(tabsById, (tab) {
      remoteHostRequester.noteFallback(tab, deviceId, fallback);
    });
    return false;
  }

  Future<void> _connectSsh(_TabRequest request) async {
    final reuse = request.reuseTab;
    final generation = reuse?.connectionGeneration;
    final knownHostScope = (
      accountId: vaultPrincipal?.accountId,
      deviceId: identity?.deviceId,
      vaultId: activeVault?.id,
    );
    final route = sshRoutes.resolve(
      request.host,
      temporaryJumpHostId: reuse?.temporaryJumpHostId,
    );
    SshTabPreparation? early;
    if (reuse != null) {
      early = SshTabPreparation.retry(tabRegistry, reuse, generation!);
    } else if (_canOpenEarly(route)) {
      early = _openPending(request);
    }
    final scopeCurrent = pinWorkspaceScope();
    late final Map<String, String> fingerprints;
    late final ApiClient? client;
    try {
      fingerprints = await sshRoutes.prepare(
        route,
        expectedVaultId: request.expectedVaultId,
      );
      _nativeSsh.checkRoute(route);
      client = _nativeSsh.usesOverride ? api : requireApi();
      if (vaultPrincipal == null || identity == null) {
        throw StateError(currentL10n.unlockTheVaultFirst2);
      }
    } catch (error) {
      if (early != null && early.ownsPendingTab) {
        if (request.expectedVaultId != null) {
          // Saved Workspace restores must not leave an unprepared pane.
          await closeTerminalTab(early.tab.id);
        } else {
          failTerminalConnectAttempt(early.tab, early.progressAttempt, error);
        }
      } else {
        early?.failRetry(error, connectFailureMessage);
      }
      rethrow;
    }
    if (early != null && early.ownsPendingTab && !scopeCurrent()) {
      failTerminalConnectAttempt(
        early.tab,
        early.progressAttempt,
        StateError(currentL10n.theWorkspaceChanged),
      );
      return;
    }
    final attempt = (early ?? _openPending(request)).start(
      route: route,
      fingerprints: fingerprints,
      plan: request.plan,
      sourceOverride: request.sourceOverride,
      scopeCurrent: scopeCurrent,
    );
    if (attempt == null) return;
    _beginSession(attempt, request, route);
    return _handshake(attempt, route, knownHostScope, client, request.plan);
  }

  // Open before fingerprinting when possible. A failed precondition is
  // reported only after preparation, in the same order as a late open.
  bool _canOpenEarly(SshRoute route) {
    try {
      _nativeSsh.checkRoute(route);
      if (!_nativeSsh.usesOverride) requireApi();
    } on StateError {
      return false;
    }
    return vaultPrincipal != null && identity != null;
  }

  SshTabPreparation _openPending(_TabRequest request) {
    final tab = openPendingSshTab(
      request.host,
      request.onTabOpened,
      activate: request.activate,
    );
    tab.sourceOverride = request.sourceOverride;
    tab.remoteDeviceId = request.plan.deviceId;
    tab.sourceRoute = request.plan.route;
    return SshTabPreparation.pending(tabRegistry, tab);
  }

  void _beginSession(
    SshTabAttempt attempt,
    _TabRequest request,
    SshRoute route,
  ) {
    final tab = attempt.tab;
    installTerminalRecovery(tab);
    tab.log = sessionLogs.begin(
      host: request.host,
      viaJump: route.jumps.isNotEmpty,
    );
    tab.shellHistoryRestoration = restoreTerminalShellHistory(tab);
    unawaited(tab.shellHistoryRestoration);
    if (request.reuseTab != null) request.onTabOpened?.call(tab.id);
    attempt.advance(ConnectStage.connecting);
    notifyListeners();
  }

  Future<void> _handshake(
    SshTabAttempt attempt,
    SshRoute route,
    KnownHostScope knownHostScope,
    ApiClient? client,
    RemoteSourcePlan plan,
  ) async {
    final tab = attempt.tab;
    try {
      final connection = await _nativeSsh.connect(
        api: client,
        deviceId: identity!.deviceId,
        resolved: route,
        tabId: tab.id,
        scope: knownHostScope,
        current: attempt.current,
        advance: attempt.advance,
        onVerified: attempt.verified,
        cancellation: attempt.cancellation,
        authenticationCancelled: attempt.authenticationCancelled,
        prompt: () => remoteOpenedHosts[tab.id]?.askUserInfo ?? askSshUserInfo,
        useRelay: () => sshUseRelay(plan),
        socketConnector: () => sourceSocketConnector(
          plan,
          tabId: tab.id,
          protocol: 'ssh',
          cancel: attempt.cancellation.whenCancelled,
        ),
      );
      if (!attempt.attach(connection, ended: handleTerminalConnectionEnded)) {
        await connection.close();
        // The tab may have been replaced again while closing the transport.
        if (attempt.ownsTab) {
          failTerminalConnectAttempt(
            tab,
            attempt.progressAttempt,
            StateError(currentL10n.theWorkspaceChanged),
          );
        }
        return;
      }
      showNotice(
        currentL10n.sshConnectedToEndpoint(route.target.host.endpoint),
      );
      notifyListeners();
    } catch (error) {
      if (!_reportFailure(attempt, error)) return;
      rethrow;
    } finally {
      attempt.finish();
    }
  }

  bool _reportFailure(SshTabAttempt attempt, Object error) {
    final reported = attempt.fail(
      error,
      friendlyError: friendlyError,
      progressMessage: connectFailureMessage,
    );
    if (!reported) return false;
    final tab = attempt.tab;
    if (attempt.progressAttempt == null &&
        tab.recovery?.everConnected == true) {
      noteReconnectFailure(
        tab,
        tab.errorMessage!,
        remoteRefusal: error is RemoteAccessException,
      );
    }
    showError(friendlyError(error));
    return true;
  }
}

/// Source fallback applies to a reused tab immediately or to a newly
/// registered tab before the caller observes it.
final class _TabRequest {
  _TabRequest({
    required this.host,
    required this.plan,
    required this.expectedVaultId,
    required this.onTabOpened,
    required this.reuseTab,
    required this.activate,
    required this.sourceOverride,
  });

  final HostRecord host;
  final RemoteSourcePlan plan;
  final String? expectedVaultId;
  void Function(String)? onTabOpened;
  final TerminalTabSession? reuseTab;
  final bool activate;
  final HostConnectionSource? sourceOverride;

  void configure(
    Map<String, TerminalTabSession> tabs,
    void Function(TerminalTabSession) configureTab,
  ) {
    if (reuseTab case final tab?) {
      configureTab(tab);
      return;
    }
    final opened = onTabOpened;
    onTabOpened = (id) {
      final tab = tabs[id];
      if (tab != null) configureTab(tab);
      opened?.call(id);
    };
  }
}
