import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../api/api_client.dart';
import '../../../auth/retired_workspace_secrets.dart';
import '../../../auth/workspace_unlock.dart';
import '../../../crypto/vault_crypto.dart';
import '../../../l10n/l10n.dart';
import '../../../remote_access/contracts.dart';
import '../../../sync/locked_sync_receiver.dart';
import '../vault/workspace_keys.dart';
import '../workspace_context.dart';
import 'session_contracts.dart';

/// Locks a workspace, keeps its encrypted inbox, and resumes the same login.
mixin WorkspaceLock on WorkspaceContext implements RecoveryStatus {
  @protected
  void syncHostActivity();
  @protected
  Future<void> afterUnlock(
    KdfParameters params, {
    void Function()? checkSession,
  });
  @protected
  void clearHomeVaults();
  @protected
  void startSyncHints();
  Future<void> disconnectAllTerminalTabs();
  Future<void> logout();
  @protected
  Future<void> drainWorkspaceReaders();
  @protected
  RetiredWorkspaceSecrets detachWorkspaceSecrets();
  @protected
  void clearUnlockedWorkspace();

  /// Locks the decrypted workspace while keeping the authenticated account
  /// session available for pull-only encrypted change receipt. Use [logout]
  /// for explicit sign-out or server-side session revocation.
  Future<void> lock() => lockWorkspace();

  @protected
  Future<void> lockWorkspace({
    bool forgetRememberedKey = true,
    bool duringRotation = false,
  }) {
    final owner = workspaceOwner;
    // A local lock must never restart the encrypted inbox in the middle
    // of a sign-out, account removal or terminal refresh failure.
    final logout = logoutOperation.active(owner);
    if (logout != null) return logout;
    final clear = clearOperation.active(owner);
    if (clear != null) return clear.then<void>((_) {});
    return lockOperation.run(
      owner,
      () => _performLock(
        forgetRememberedKey: forgetRememberedKey,
        duringRotation: duringRotation,
      ),
    );
  }

  Future<void> _performLock({
    required bool forgetRememberedKey,
    required bool duringRotation,
  }) async {
    if (workspaceLocked || session == null) return;
    if (!duringRotation &&
        (vaultMembershipBusy || vaultMembershipChangeActive)) {
      throw StateError(currentL10n.theVaultMemberKeyRotationIs);
    }
    if (accountPasswordChangeBusy) {
      throw StateError(currentL10n.theMasterPasswordChangeIsBeing);
    }
    if (archiveBusy) {
      throw StateError(currentL10n.lockTheWorkspaceAfterTheArchive);
    }

    final owner = workspaceOwner;
    final scope = authScopeToken;
    bool lockScopeIsCurrent() =>
        !workspaceDisposed &&
        workspaceOwner == owner &&
        authScopeToken == scope;
    final recovery = snapshotRecoveryFuture;
    if (recovery != null) await recovery;
    if (!lockScopeIsCurrent() || session == null || workspaceLocked) return;

    offlineDirectory.invalidate();
    final lockingClient = api;
    clearHomeVaults();
    workspaceLocked = true;
    resetInstanceAdministration();
    // Takes back the reported connections while the session still can.
    syncHostActivity();
    terminalJoinHost?.sync();
    // Remote Access goes offline before the keys are retired (I31, §7.3b).
    await remoteAccess.suspend(RemoteErrorCode.deviceLocked);
    if (!lockScopeIsCurrent()) return;
    var rememberedKeyRevocationFailed = false;
    if (forgetRememberedKey && lockingClient != null) {
      rememberedKeyRevocationFailed = !await sessionExit.forgetRememberedKey(
        base: lockingClient.baseUrl,
        username: signedInUsername,
        auth: session!,
        isCurrent: lockScopeIsCurrent,
      );
    }
    if (!lockScopeIsCurrent()) return;
    final lockGeneration = lockedReceive.stop();
    workspaceLocked = true;
    syncStatus = 'locked_receiving';
    errorMessage = null;
    automaticSync.stop();
    syncHints.stop();
    stopVaultPresence();
    ++repositoryBuildGeneration;
    ++vaultLoadGeneration;
    vaultLoadsBlocked = true;
    ++knownHostDecisionGeneration;
    bool stillLocking() =>
        lockScopeIsCurrent() &&
        lockedReceive.generation == lockGeneration &&
        workspaceLocked;
    await mobilePush.invalidate();
    if (!stillLocking()) return;
    syncPasses.detach();
    // Register the old repository before yielding so even a superseding
    // sign-out or dispose will include its readers in the drain barrier.
    unawaited(WorkspaceKeys.of(this).retireRepository());
    try {
      await disconnectAllTerminalTabs();
    } catch (_) {
      // Terminal shutdown cannot prevent the key cleanup below.
    }
    if (!stillLocking()) return;
    sessionLogScope.retire();
    await drainVaultLoads();
    if (!stillLocking()) return;
    await waitForArchiveOperations();
    if (!stillLocking()) return;
    await drainWorkspaceReaders();
    if (!stillLocking()) return;
    syncing = false;
    detachWorkspaceSecrets().wipe();
    clearUnlockedWorkspace();
    lockedReceive.resumeIfCurrent(lockGeneration);
    lockedInboxReceivedCount = 0;
    lockedReceive.receiver = createLockedSyncReceiver();
    syncStatus = activeVault == null ? 'locked_no_vault' : 'locked_ready';
    startSyncHints();
    if (activeVault != null) automaticSync.start();
    if (rememberedKeyRevocationFailed) {
      errorMessage = currentL10n.theWorkspaceIsLockedButThis;
    }
    notifyListeners();
  }

  @protected
  LockedSyncReceiver? createLockedSyncReceiver() {
    final client = api;
    final info = instance;
    final vault = activeVault;
    if (client == null ||
        info == null ||
        vault == null ||
        workspaceLocked == false) {
      return null;
    }
    return LockedSyncReceiver(
      api: client,
      database: database,
      crypto: crypto,
      instanceId: info.instanceId,
      serverSpaceId: info.serverSpaceId,
      vaultId: vault.id,
      serverGeneration: info.generation,
      trustedInstanceSigningPublicKey: info.signingPublicKey,
    );
  }

  /// Restores local keys for the existing authenticated session after the user
  /// re-enters the account password. Unlock does not create a new login; it may
  /// safely rotate the existing refresh token when the session needs refresh.
  Future<void> unlockLockedWorkspace({required String password}) async {
    final owner = workspaceOwner;
    final locking = lockOperation.active(owner);
    if (locking != null) await locking;
    if (workspaceDisposed ||
        exiting ||
        owner != workspaceOwner ||
        !workspaceLocked ||
        session == null) {
      throw StateError(currentL10n.theWorkspaceIsntLockedRightNow);
    }
    if (password.isEmpty) {
      throw FormatException(currentL10n.enterTheAccountPassword);
    }
    final client = requireApi();
    final username = signedInUsername;
    final auth = session!;
    if (username == null) {
      throw StateError(currentL10n.theCurrentSessionIsMissingThe);
    }
    if (lockedReceive.unlocking) return;
    final scope = authScopeToken;
    final receiveGeneration = lockedReceive.generation;
    bool current() =>
        !workspaceDisposed &&
        workspaceOwner == owner &&
        authScopeToken == scope &&
        lockedReceive.generation == receiveGeneration;
    void checkSession() {
      if (!current()) {
        throw StateError(currentL10n.theAccountSessionChangedSignIn);
      }
    }

    lockedReceive.unlocking = true;
    syncHints.stop();
    final inFlightHintRefresh = credentialRefresh.inFlight(
      client,
      username,
      auth,
    );
    automaticSync.stop();
    setBusy(true);
    final busyGeneration = busyOwnerGeneration;
    final unlock = WorkspaceUnlock(client, crypto, secureStore);
    try {
      await lockedReceive.drain();
      checkSession();
      if (!workspaceLocked) {
        throw StateError(currentL10n.theAccountSessionChangedSignIn);
      }
      final hintRefreshSucceeded = inFlightHintRefresh == null
          ? false
          : await inFlightHintRefresh;
      checkSession();
      if (!hintRefreshSucceeded &&
          !await refreshSessionForSyncHint(duringUnlock: true)) {
        if (session != null) {
          throw StateError(
            noticeMessage == currentL10n.thisSessionsRefreshTokenStateCant
                ? noticeMessage!
                : currentL10n.couldntConnectToTheServer,
          );
        }
        throw ApiException(
          statusCode: 401,
          code: 'AUTH_REQUIRED',
          message: currentL10n.currentAccountSessionExpired,
          details: {},
        );
      }
      checkSession();
      final profile = await unlock.load(
        auth: auth,
        password: password,
        prelogin: preloginCurrentAccount,
        checkSession: checkSession,
      );
      checkSession();
      account = profile;
      final keys = unlock.takeKeys();
      identity?.dispose();
      identity = keys.device;
      WorkspaceKeys.of(this).replaceAccount(keys.key);
      accountRecoveryStatus = profile.recoveryStatus;
      vaultLoadsBlocked = false;
      lockedReceive.receiver = null;
      await loadVaults(session!, preferredVaultId: activeVault?.id);
      checkSession();
      workspaceLocked = false;
      unawaited(refreshRecoveryContextsAndUpload());
      await afterUnlock(unlock.params, checkSession: checkSession);
      checkSession();
      lockedInboxReceivedCount = 0;
      errorMessage = null;
    } catch (error) {
      // Session refresh can sign the account out. A later sign-in can also
      // finish first. Neither case leaves this attempt in charge of cleanup.
      if (!current()) rethrow;
      workspaceLocked = true;
      vaultLoadsBlocked = true;
      await drainWorkspaceReaders();
      if (!current()) rethrow;
      detachWorkspaceSecrets().wipe();
      clearUnlockedWorkspace();
      lockedReceive.receiver ??= createLockedSyncReceiver();
      if (activeVault != null) automaticSync.start();
      errorMessage = friendlyError(error);
      rethrow;
    } finally {
      unlock.dispose();
      lockedReceive.unlocking = false;
      if (busyOwnerGeneration == busyGeneration) setBusy(false);
      if (current() && authenticated) startSyncHints();
    }
  }
}
