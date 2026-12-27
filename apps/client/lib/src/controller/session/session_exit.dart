import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../api/api_client.dart';
import '../../../auth/account_password_change.dart';
import '../../../auth/account_recovery_settings.dart';
import '../../../auth/retired_workspace_secrets.dart';
import '../../../auth/session_credentials.dart';
import '../../../auth/session_exit.dart';
import '../../../cloud/host_activity.dart';
import '../../../cloud/offline_workspace.dart';
import '../../../controller/workspace_types.dart';
import '../../../l10n/l10n.dart';
import '../../../terminal/shell_history_sync.dart';
import '../../../vault/device_activity.dart';
import '../vault/workspace_keys.dart';
import '../workspace_context.dart';
import 'session_contracts.dart';

/// Coordinates sign-out, conditional credential removal and reader retirement.
mixin WorkspaceExit on WorkspaceContext implements SessionSignals {
  @protected
  AccountRecoverySettings get recoverySettings;
  HostActivityService get hostActivity;
  @protected
  bool get hostActivityStarted;
  @protected
  Future<void>? get recoverySyncFuture;
  @protected
  ShellHistorySync get shellHistorySync;
  List<Map<String, dynamic>> get devices;
  set devices(List<Map<String, dynamic>> value);
  AuditScope get auditScope;
  set auditScope(AuditScope value);
  @protected
  AccountPasswordChange get passwordChange;
  bool get mobilePushSupported;
  @protected
  OfflineRestoreLifecycle get offlineRestore;
  @protected
  void endOfflineRestore();
  @protected
  void clearVaultWorkspaceProjection({bool preserveSyncStatus = false});
  @protected
  void clearHomeVaults();
  @protected
  Map<String, String> get recordHistoryDeviceNames;
  @protected
  DeviceActivity get deviceActivity;
  Future<void> cancelPreparedAccountRecovery({
    bool force = false,
    bool clearStoredPending = true,
  });
  Future<void> disconnectAllTerminalTabs();

  @protected
  LogoutRevocation? logoutRevocation;

  Future<void> logout() => logoutOperation.run(workspaceOwner, _logout);

  Future<void> _logout() async {
    endOfflineRestore();
    if (vaultMembershipBusy) {
      throw StateError(currentL10n.theVaultMemberKeyRotationIs2);
    }
    if (accountPasswordChangeBusy) {
      throw StateError(currentL10n.theMasterPasswordChangeIsBeing2);
    }
    ++loginGeneration;
    final client = api;
    final endingSession = session;
    final endingBase = client?.baseUrl;
    final endingUsername = signedInUsername;
    final owner = workspaceOwner;
    bool sameLogin() =>
        workspaceOwner == owner &&
        identical(api, client) &&
        identical(session, endingSession) &&
        api?.baseUrl == endingBase &&
        signedInUsername == endingUsername;
    bool logoutScopeIsCurrent() => !workspaceDisposed && sameLogin();
    final revocation = logoutRevocation = sessionExit.prepareLogout(
      base: endingBase,
      username: endingUsername,
      auth: endingSession,
      isCurrent: sameLogin,
    );
    var serverLogoutConfirmed = false;
    try {
      final recovery = snapshotRecoveryFuture;
      if (recovery != null) await recovery;
      if (!logoutScopeIsCurrent()) return;
      // Logs of the ending session never carry into a later login (even of
      // the same account on this device).
      sessionLogScope.retire();
      automaticSync.stop();
      syncHints.stop();
      deviceActivity.stop();
      unawaited(remoteAccess.stop());
      if (client != null && endingSession != null && mobilePushSupported) {
        await mobilePush.stopForSession(client: client, auth: endingSession);
      }
      if (!logoutScopeIsCurrent()) return;
      if (hostActivityStarted) {
        await terminalJoinHost?.shutdown().timeout(
          const Duration(seconds: 2),
          onTimeout: () {},
        );
        if (!logoutScopeIsCurrent()) return;
        await hostActivity.shutdown().timeout(
          const Duration(seconds: 2),
          onTimeout: () {},
        );
        if (!logoutScopeIsCurrent()) return;
      }
      if (client != null) {
        await client.logout();
        serverLogoutConfirmed = true;
      }
    } finally {
      final removed = await revocation.run(
        serverConfirmed: serverLogoutConfirmed,
      );
      if (identical(logoutRevocation, revocation)) logoutRevocation = null;
      if (logoutScopeIsCurrent()) {
        await clearLocalAuthenticatedState(
          signalRemoved: false,
          expectedSession: endingSession,
          expectedApi: client,
          expectedBase: endingBase,
          expectedUsername: endingUsername,
          expectedNoSession: endingSession == null,
          removeMobilePushEndpoint: false,
          preserveStoredSession: true,
        );
      }
      if (!workspaceDisposed &&
          removed &&
          endingSession != null &&
          endingBase != null &&
          session == null) {
        signalSessionUpdate(
          endingBase,
          sessionCredentialsFor(endingSession),
          SessionUpdateKind.removed,
        );
      }
    }
  }

  @protected
  Future<bool> clearLocalAuthenticatedState({
    bool signalRemoved = true,
    AuthSession? expectedSession,
    ApiClient? expectedApi,
    String? expectedBase,
    String? expectedUsername,
    bool expectedNoSession = false,
    bool removeMobilePushEndpoint = true,
    bool preserveStoredSession = false,
  }) async {
    final endingSession = session;
    final endingBaseUrl = api?.baseUrl;
    final endingUsername = signedInUsername;
    final endingApi = api;
    if (workspaceDisposed) return false;
    if ((expectedNoSession || expectedSession != null) &&
        (!identical(endingSession, expectedSession) ||
            !identical(endingApi, expectedApi) ||
            endingBaseUrl != expectedBase ||
            endingUsername != expectedUsername)) {
      return false;
    }
    return clearOperation.run(
      workspaceOwner,
      () => _clearWorkspace(
        signalRemoved: signalRemoved,
        removeMobilePushEndpoint: removeMobilePushEndpoint,
        preserveStoredSession: preserveStoredSession,
      ),
    );
  }

  Future<bool> _clearWorkspace({
    required bool signalRemoved,
    required bool removeMobilePushEndpoint,
    required bool preserveStoredSession,
  }) async {
    final endingSession = session;
    final endingApi = api;
    final endingBaseUrl = endingApi?.baseUrl;
    final endingUsername = signedInUsername;
    final owner = workspaceOwner;
    final stopGeneration = lockedReceive.stop();
    var fenced = false;
    bool superseded() {
      if (workspaceDisposed || lockedReceive.generation != stopGeneration) {
        return true;
      }
      if (owner == workspaceOwner &&
          identical(session, endingSession) &&
          api?.baseUrl == endingBaseUrl &&
          signedInUsername == endingUsername) {
        return false;
      }
      lockedReceive.resumeIfCurrent(stopGeneration);
      if (fenced && !workspaceLocked) vaultLoadsBlocked = false;
      return true;
    }

    verifiedSignerDirectoryCache.invalidate();
    offlineDirectory.invalidate();
    ++loginGeneration;
    ++vaultLoadGeneration;
    if (endingSession != null && endingApi != null && mobilePushSupported) {
      await mobilePush.stopForSession(
        client: endingApi,
        auth: endingSession,
        removeServerEndpoint: removeMobilePushEndpoint,
        clearPreference: removeMobilePushEndpoint,
      );
    } else {
      await mobilePush.invalidate();
    }
    if (superseded()) return false;
    vaultLoadsBlocked = true;
    fenced = true;
    ++loginGeneration;
    ++vaultLoadGeneration;
    await drainVaultLoads();
    if (superseded()) return false;
    automaticSync.stop();
    syncHints.stop();
    await lockedReceive.drain();
    if (superseded()) return false;
    stopVaultPresence(clearState: true);
    deviceActivity.stop();
    unawaited(remoteAccess.stop());
    passwordChange.clear();
    accountPasswordChangeBusy = false;
    api?.accessToken = null;
    try {
      await disconnectAllTerminalTabs();
    } catch (_) {
      // Network/terminal shutdown cannot prevent sensitive memory cleanup.
    }
    // Both terminal shutdown and archive completion can overlap another login.
    if (superseded()) return false;
    sessionLogScope.retire();
    await drainVaultLoads();
    if (superseded()) return false;
    await waitForArchiveOperations();
    if (superseded()) return false;
    clearHomeVaults();
    ++selectionRequestGeneration;
    ++selectionGenerationCounter;
    ++repositoryBuildGeneration;
    syncing = false;
    syncPasses.detach();
    await drainWorkspaceReaders();
    if (superseded()) return false;
    detachWorkspaceSecrets().wipe();
    _resetSignedOutWorkspace();
    vaultLoadsBlocked = false;
    var shouldSignalRemoved = false;
    if (!preserveStoredSession &&
        endingSession != null &&
        endingBaseUrl != null &&
        endingUsername != null) {
      shouldSignalRemoved = await sessionExit.removeCredentials(
        base: endingBaseUrl,
        username: endingUsername,
        auth: endingSession,
        serverConfirmed: false,
      );
    }
    if (!workspaceDisposed &&
        session == null &&
        signalRemoved &&
        shouldSignalRemoved &&
        endingSession != null &&
        endingBaseUrl != null) {
      signalSessionUpdate(
        endingBaseUrl,
        sessionCredentialsFor(endingSession),
        SessionUpdateKind.removed,
      );
    }
    notifyListenersIfAlive();
    return true;
  }

  @protected
  Future<void> drainWorkspaceReaders() async {
    await WorkspaceKeys.of(this).retireRepository();
    await WorkspaceKeys.of(this).retiring.wait();
    final optOut = shellHistorySync.pendingOptOut;
    if (optOut != null) await optOut;
    final recovery = recoverySyncFuture;
    if (recovery != null) {
      try {
        await recovery;
      } catch (_) {
        // An upload failure ends its key lease just as a success would.
      }
    }
  }

  @protected
  RetiredWorkspaceSecrets detachWorkspaceSecrets() {
    final secrets = RetiredWorkspaceSecrets(
      vaultKeys: WorkspaceKeys.of(this).vaults.detach(),
      accountKey: WorkspaceKeys.of(this).detachAccount(),
      recovery: recoverySettings.detachIdentity(),
      device: identity,
    );
    vaultCatalog.clearUnlocked();
    identity = null;
    localPassword.clear();
    recoverySettings.clear();
    return secrets;
  }

  @protected
  Future<void> retireWorkspaceInBackground({
    required Iterable<Future<void>> jobs,
  }) {
    unawaited(WorkspaceKeys.of(this).retireRepository());
    return detachWorkspaceSecrets().releaseAfter(
      drains: [
        ...WorkspaceKeys.of(this).retiring.pending,
        ...WorkspaceKeys.of(this).vaults.loadBarriers,
        ?archiveOperationDrained?.future,
        offlineRestore.drained,
      ],
      jobs: [...jobs, ?recoverySyncFuture, ?shellHistorySync.pendingOptOut],
    );
  }

  @protected
  void clearUnlockedWorkspace() {
    revisionIds.clear();
    recordHistoryDeviceNames.clear();
    clearVaultWorkspaceProjection();
    // The API and Drift can supply immutable snapshots.
    devices = [];
    vaultMembers = [];
    sftpEntries = [];
    connectedHost = null;
  }

  void _resetSignedOutWorkspace() {
    clearUnlockedWorkspace();
    session = null;
    workspaceLocked = false;
    lockedInboxReceivedCount = 0;
    lockedReceive.receiver = null;
    account = null;
    accountMfaEnabled = null;
    accountMfaRecoveryCodesRemaining = null;
    accountMfaBusy = false;
    resetInstanceAdministration();
    activeVault = null;
    vaultCatalog.descriptors = [];
    defaultWorkspaceAppliedForVault = false;
    auditScope = AuditScope.account;
    stage = ClientStage.login;
    signedInUsername = null;
    credentialRefresh.recordExpiry(null);
    page = WorkspacePage.hosts;
  }

  @protected
  Future<void> forceClearLocalAuthenticatedState() async {
    lockedReceive.stop();
    vaultLoadsBlocked = true;
    verifiedSignerDirectoryCache.invalidate();
    offlineDirectory.invalidate();
    ++loginGeneration;
    ++vaultLoadGeneration;
    clearHomeVaults();
    ++selectionRequestGeneration;
    ++selectionGenerationCounter;
    ++repositoryBuildGeneration;
    syncing = false;
    syncPasses.detach();
    final pushShutdown = mobilePush.invalidate();
    final terminalShutdown = disconnectAllTerminalTabs();
    sessionLogScope.retire();
    automaticSync.stop();
    syncHints.stop();
    final receiveShutdown = lockedReceive.drain();
    stopVaultPresence(clearState: true);
    deviceActivity.stop();
    unawaited(remoteAccess.stop());
    passwordChange.clear();
    final recoveryShutdown = cancelPreparedAccountRecovery(force: true);
    accountPasswordChangeBusy = false;
    api?.accessToken = null;
    // The server has already revoked this account. Detach synchronously so
    // that delayed cleanup cannot clear a replacement login.
    final retirement = retireWorkspaceInBackground(
      jobs: [pushShutdown, terminalShutdown, receiveShutdown, recoveryShutdown],
    );
    unawaited(retirement.catchError((Object _) {}));
    _resetSignedOutWorkspace();
  }
}
