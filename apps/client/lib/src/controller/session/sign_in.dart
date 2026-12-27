import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../api/api_client.dart';
import '../../../auth/password_keyring.dart';
import '../../../auth/registration.dart';
import '../../../auth/session_credentials.dart';
import '../../../auth/sign_in_attempt.dart';
import '../../../controller/workspace_types.dart';
import '../../../crypto/vault_crypto.dart';
import '../../../l10n/l10n.dart';
import '../vault/workspace_keys.dart';
import '../workspace_context.dart';
import 'session_contracts.dart';

/// Registration, sign-in and MFA handoff for one server selection.
mixin AccountSignIn on WorkspaceContext
    implements SessionSignals, RecoveryStatus {
  bool get hasPreparedFullAccountRecovery;
  @protected
  Future<void> rememberAccountKey();
  @protected
  Future<void> rememberAuthenticatedSession(
    String username,
    AuthSession auth,
    ApiClient client,
  );
  @protected
  void clearVaultWorkspaceProjection({bool preserveSyncStatus = false});
  @protected
  Future<void> verifyPendingApproval(String approvalJson);
  @protected
  void startSyncHints();
  @protected
  Future<void> saveSessionCredentials(
    String baseUrl,
    String username,
    AuthSession auth,
  );
  Future<void> logout();

  Future<void> register({
    required String username,
    required String password,
    String? bootstrapToken,
    String? instanceInvitationToken,
    String deviceName = 'Atermius Web',
    String vaultName = 'Personal vault',
  }) async {
    // The form displays errorMessage after a failed submission. Keep input
    // validation in the same error path as account creation.
    noticeMessage = null;
    errorMessage = null;
    setBusy(true);
    RegisteredAccount? registration;
    var creatingOwner = false;
    try {
      final client = requireApi();
      final instanceInfo = instance ?? await client.fetchInstance();
      creatingOwner = instanceInfo.setupRequired;
      if (password.length < 12) {
        throw FormatException(currentL10n.theMasterPasswordMustBeAt2);
      }
      if (creatingOwner && (bootstrapToken?.trim().isEmpty ?? true)) {
        throw FormatException(currentL10n.enterTheBootstrapToken);
      }
      if (!creatingOwner && (instanceInvitationToken?.trim().isEmpty ?? true)) {
        throw FormatException(
          instanceInfo.capabilities.contains('online_center_v1')
              ? currentL10n.registrationEnterCode
              : currentL10n.enterTheAccountInvitationTokenIssued,
        );
      }
      registration = await registerAccount(
        client: client,
        crypto: crypto,
        secureStore: secureStore,
        instanceInfo: instanceInfo,
        username: username,
        password: password,
        bootstrapToken: bootstrapToken,
        instanceInvitationToken: instanceInvitationToken,
        deviceName: deviceName,
        vaultName: vaultName,
      );
      final registered = registration.session;
      await saveSessionCredentials(client.baseUrl, username, registered);
      vaultLoadsBlocked = true;
      verifiedSignerDirectoryCache.invalidate();
      offlineDirectory.invalidate();
      ++loginGeneration;
      ++vaultLoadGeneration;
      await drainVaultLoads();
      identity?.dispose();
      identity = registration.takeDevice();
      vaultLoadsBlocked = false;
      lockedReceive.resumeSession();
      session = registered;
      if (instanceInfo.setupRequired && identical(instance, instanceInfo)) {
        // The first account now exists. The instance answer from before
        // still said "setup required", so after a sign-out in the same
        // page the sign-in form hid its invitation link and the
        // registration form asked for a bootstrap token again.
        instance = InstanceInfo(
          instanceId: instanceInfo.instanceId,
          serverSpaceId: instanceInfo.serverSpaceId,
          generation: instanceInfo.generation,
          protocolVersion: instanceInfo.protocolVersion,
          setupRequired: false,
          capabilities: instanceInfo.capabilities,
          restoreRetentionDays: instanceInfo.restoreRetentionDays,
          limits: instanceInfo.limits,
          signingPublicKey: instanceInfo.signingPublicKey,
          signingKeyTransitions: instanceInfo.signingKeyTransitions,
          credentialVisibilityDefault: instanceInfo.credentialVisibilityDefault,
        );
      }
      credentialRefresh.recordExpiry(
        sessionCredentialsFor(registered).accessExpiresAt,
      );
      resetInstanceAdministration();
      account = await client.accountProfile();
      // Registration intentionally returns only vault identifiers and roles.
      // Load the canonical signed membership and device-addressed envelopes
      // from the authenticated Vault endpoints before treating this device as
      // able to unlock or approve access to any Vault.
      await loadVaults(registered);
      WorkspaceKeys.of(this).replaceAccount(registration.takeAccountKey());
      accountRecoveryStatus = account?.recoveryStatus ?? 'disabled';
      unawaited(refreshRecoveryContextsAndUpload());
      signedInUsername = username.trim().toLowerCase();
      signalSessionUpdate(
        client.baseUrl,
        sessionCredentialsFor(registered),
        SessionUpdateKind.updated,
      );
      await afterUnlock(registration.params);
      await rememberAuthenticatedSession(username, registered, client);
      showNotice(currentL10n.thePersonalVaultWasGeneratedAnd);
    } catch (error) {
      errorMessage = switch (error) {
        ApiException(statusCode: 401, code: 'AUTH_REQUIRED')
            when creatingOwner && registration == null =>
          currentL10n.registrationInvalidBootstrap,
        ApiException(code: 'ACCOUNT_INVITATION_INVALID')
            when !creatingOwner && registration == null =>
          currentL10n.registrationInvalidInvite,
        _ => friendlyError(error),
      };
      rethrow;
    } finally {
      registration?.dispose();
      setBusy(false);
    }
  }

  Future<MfaLoginChallenge?> login({
    required String username,
    required String password,
  }) async {
    if (hasPreparedFullAccountRecovery) {
      throw StateError(currentL10n.retryThePendingAccountRecoveryCompletion);
    }
    final client = requireApi();
    setBusy(true);
    noticeMessage = null;
    final attempt = SignInAttempt(client, crypto, secureStore);
    var mustVerifyImportedApproval = false;
    try {
      final result = await attempt.password(
        username: username,
        password: password,
        supportsEnrollment: () =>
            instance?.capabilities.contains('password_device_enrollment') ??
            false,
      );
      if (result is MfaLoginChallenge) {
        errorMessage = null;
        notifyListeners();
        return result;
      }
      final loggedIn = (result as AuthenticatedLogin).session;
      await _finishAuthenticatedLogin(
        client: client,
        username: username,
        password: password,
        attempt: attempt,
        loggedIn: loggedIn,
        pendingApprovalCallback: (pending) {
          mustVerifyImportedApproval = pending;
        },
      );
      showNotice(currentL10n.unlockedLocallyTheServerStillStores);
      return null;
    } catch (error) {
      if (mustVerifyImportedApproval && session != null) {
        try {
          await logout();
        } catch (_) {
          // The validation error remains the user-visible failure. logout
          // clears all in-memory keys even if the server is unreachable.
        }
      }
      // On the sign-in form this code means the credentials were rejected;
      // "your session expired" would send the user in circles.
      errorMessage = error is ApiException && error.code == 'AUTH_REQUIRED'
          ? currentL10n.signInCredentialsRejected
          : friendlyError(error);
      rethrow;
    } finally {
      attempt.dispose();
      setBusy(false);
    }
  }

  Future<void> completeMfaLogin({
    required String username,
    required String password,
    required MfaLoginChallenge challenge,
    required String code,
    required bool useRecoveryCode,
  }) async {
    if (accountLifecycleBusy) {
      throw StateError(currentL10n.anAccountStateActionIsIn);
    }
    if (code.trim().isEmpty ||
        (useRecoveryCode && !challenge.methods.contains('recovery_code')) ||
        (!useRecoveryCode && !challenge.methods.contains('totp'))) {
      throw FormatException(currentL10n.enterAnMfaCodeValidFor);
    }
    final client = requireApi();
    setBusy(true);
    noticeMessage = null;
    final attempt = SignInAttempt(client, crypto, secureStore);
    var mustVerifyImportedApproval = false;
    try {
      final loggedIn = await attempt.completeMfa(
        username: username,
        challenge: challenge,
        code: code,
        useRecoveryCode: useRecoveryCode,
      );
      await _finishAuthenticatedLogin(
        client: client,
        username: username,
        password: password,
        attempt: attempt,
        loggedIn: loggedIn,
        pendingApprovalCallback: (pending) {
          mustVerifyImportedApproval = pending;
        },
      );
      showNotice(currentL10n.mfaVerifiedAndUnlockedLocallyThe);
      errorMessage = null;
    } catch (error) {
      if (mustVerifyImportedApproval && session != null) {
        try {
          await logout();
        } catch (_) {
          // Cleanup in logout clears local credentials even if the network
          // request fails; keep the original validation error for the user.
        }
      }
      errorMessage = attempt.mfaChallengeRejected
          ? friendlyMfaLoginError(error)
          : friendlyError(error);
      rethrow;
    } finally {
      attempt.dispose();
      setBusy(false);
    }
  }

  @protected
  Future<bool> installAccountVaultKeys(
    ApiClient client,
    AuthSession auth,
    Uint8List accountKey, {
    Set<String>? missingVaults,
    bool Function()? stillCurrent,
  }) async {
    final currentIdentity = identity!;
    bool current() =>
        identical(api, client) &&
        identical(identity, currentIdentity) &&
        (stillCurrent?.call() ?? identical(session, auth));
    return installPasswordVaultKeys(
      client: client,
      crypto: crypto,
      auth: auth,
      accountKey: accountKey,
      currentIdentity: currentIdentity,
      missingVaults: missingVaults,
      requireCurrent: () {
        if (!current()) {
          throw const OperationScopeEndedException(serverCommitted: false);
        }
      },
    );
  }

  @protected
  Future<void> uploadAccountVaultKeys(
    ApiClient client,
    AuthSession auth,
    Uint8List accountKey,
  ) async {
    if (instance?.capabilities.contains('password_device_enrollment') != true) {
      return;
    }
    return uploadPasswordVaultKeys(
      client: client,
      crypto: crypto,
      auth: auth,
      accountKey: accountKey,
      keysForVault: (vaultId) =>
          WorkspaceKeys.of(this).vaults.byVersion[vaultId],
      sessionIsCurrent: () => identical(session, auth),
    );
  }

  Future<void> _finishAuthenticatedLogin({
    required ApiClient client,
    required String username,
    required String password,
    required SignInAttempt attempt,
    required AuthSession loggedIn,
    required void Function(bool pending) pendingApprovalCallback,
  }) async {
    final params = attempt.params;
    await saveSessionCredentials(client.baseUrl, username, loggedIn);
    vaultLoadsBlocked = true;
    verifiedSignerDirectoryCache.invalidate();
    offlineDirectory.invalidate();
    ++loginGeneration;
    ++vaultLoadGeneration;
    await drainVaultLoads();
    identity?.dispose();
    identity = attempt.takeDevice();
    vaultLoadsBlocked = false;
    lockedReceive.resumeSession();
    session = loggedIn;
    credentialRefresh.recordExpiry(
      sessionCredentialsFor(loggedIn).accessExpiresAt,
    );
    resetInstanceAdministration();
    Uint8List? accountKey;
    try {
      account = await client.accountProfile();
      accountKey = await crypto.unwrapAccountKey(
        password: password,
        params: params,
        envelope: account!.accountKeyEnvelope,
      );
      if (accountKey.length != 32) {
        throw FormatException(currentL10n.invalidAccountKeyLength);
      }
      if (instance?.capabilities.contains('password_device_enrollment') ??
          false) {
        await installAccountVaultKeys(client, loggedIn, accountKey);
      }
      final pendingApproval = await secureStore.pendingDeviceApproval(
        client.baseUrl,
      );
      pendingApprovalCallback(pendingApproval != null);
      await loadVaults(loggedIn);
      WorkspaceKeys.of(this).replaceAccount(accountKey);
      accountKey = null;
      accountRecoveryStatus = account?.recoveryStatus ?? 'disabled';
      accountMfaEnabled = null;
      accountMfaRecoveryCodesRemaining = null;
      unawaited(refreshRecoveryContextsAndUpload());
      if (pendingApproval != null) {
        await verifyPendingApproval(pendingApproval);
        pendingApprovalCallback(false);
      }
      signedInUsername = username.trim().toLowerCase();
      signalSessionUpdate(
        client.baseUrl,
        sessionCredentialsFor(loggedIn),
        SessionUpdateKind.updated,
      );
      await afterUnlock(params);
      await rememberAuthenticatedSession(username, loggedIn, client);
    } finally {
      accountKey?.fillRange(0, accountKey.length, 0);
    }
  }

  @protected
  Future<void> afterUnlock(
    KdfParameters params, {
    void Function()? checkSession,
  }) async {
    localPassword.remember(params);
    await finishUnlockedWorkspace(checkSession: checkSession);
    checkSession?.call();
    await rememberAccountKey();
  }

  @protected
  Future<void> finishUnlockedWorkspace({void Function()? checkSession}) async {
    workspaceLocked = false;
    lockedReceive.receiver = null;
    vaultLoadsBlocked = false;
    stage = ClientStage.workspace;
    page = WorkspacePage.hosts;
    defaultWorkspaceAppliedForVault = false;
    await buildRepository();
    checkSession?.call();
    if (activeVault == null) {
      clearVaultWorkspaceProjection();
      unawaited(cacheOfflineHosts());
    } else {
      await reloadRecords();
      checkSession?.call();
      await refreshSyncStatus();
      checkSession?.call();
    }
    automaticSync.start();
    startSyncHints();
    startVaultPresence();
    unawaited(mobilePush.restore());
    notifyListeners();
  }
}
