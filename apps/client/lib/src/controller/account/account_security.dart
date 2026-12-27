import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../../../api/api_client.dart';
import '../../../auth/account_password_change.dart';
import '../../../auth/account_recovery_settings.dart';
import '../../../auth/account_verifier.dart';
import '../../../auth/full_account_recovery.dart';
import '../../../auth/session_credentials.dart';
import '../../../controller/workspace_types.dart';
import '../../../l10n/l10n.dart';
import '../session/session_contracts.dart';
import '../vault/workspace_keys.dart';
import '../workspace_context.dart';

const _uuid = Uuid();

/// Password changes and full account recovery for the signed-in device.
mixin AccountSecurity on WorkspaceContext
    implements SessionSignals, RecoveryStatus {
  @protected
  AccountRecoverySettings get recoverySettings;
  @protected
  void clearRecoveryIdentity();
  @protected
  Future<void> saveSessionCredentials(
    String baseUrl,
    String username,
    AuthSession auth,
  );

  late final _fullRecovery = FullAccountRecovery(
    crypto: crypto,
    recoveryCrypto: recoveryCrypto,
    secureStore: secureStore,
  );

  bool get hasPreparedFullAccountRecovery => _fullRecovery.hasPending;

  @protected
  late final passwordChange = AccountPasswordChange(
    crypto: crypto,
    requireApi: requireApi,
    preloginCurrentAccount: preloginCurrentAccount,
    onCommitted: _applyPasswordChange,
  );

  bool get accountPasswordChangePending => passwordChange.hasPending;

  Future<void> changeAccountPassword({
    required String currentPassword,
    required String newPassword,
    required String confirmationPassword,
  }) async {
    if (accountPasswordChangeBusy) {
      throw StateError(currentL10n.aMasterPasswordChangeIsIn2);
    }
    if (accountPasswordChangePending) {
      throw StateError(currentL10n.aMasterPasswordChangeIsWaiting);
    }
    if (accountLifecycleBusy) {
      throw StateError(currentL10n.anAccountStateActionIsIn);
    }
    if (syncing || snapshotRecoveryActive) {
      throw StateError(currentL10n.theMasterPasswordCantBeChanged);
    }
    if (currentPassword.length < 12) {
      throw FormatException(currentL10n.theCurrentMasterPasswordMustBe);
    }
    if (newPassword.length < 12) {
      throw FormatException(currentL10n.theNewMasterPasswordMustBe);
    }
    if (newPassword != confirmationPassword) {
      throw FormatException(currentL10n.theNewMasterPasswordsDontMatch);
    }
    if (newPassword == currentPassword) {
      throw FormatException(currentL10n.theNewMasterPasswordMustDiffer);
    }

    final currentAccount = account;
    final currentSession = session;
    final username = authenticatedUsername;
    if (currentAccount == null || currentSession == null || username == null) {
      throw StateError(currentL10n.theresNoSignedInAccountWhose);
    }

    accountPasswordChangeBusy = true;
    errorMessage = null;
    noticeMessage = null;
    notifyListeners();
    try {
      await passwordChange.change(
        currentAccount: currentAccount,
        currentSession: currentSession,
        currentPassword: currentPassword,
        newPassword: newPassword,
        onPrepared: notifyListeners,
      );
    } catch (error) {
      errorMessage = _accountPasswordChangeFriendlyError(error);
      noticeMessage = null;
      notifyListeners();
      rethrow;
    } finally {
      accountPasswordChangeBusy = false;
      notifyListeners();
    }
  }

  Future<void> retryAccountPasswordChange() async {
    if (accountPasswordChangeBusy) {
      throw StateError(currentL10n.aMasterPasswordChangeIsIn2);
    }
    final retry = passwordChange.retryFor(
      account?.accountId,
      session?.deviceId,
    );
    accountPasswordChangeBusy = true;
    errorMessage = null;
    noticeMessage = null;
    notifyListeners();
    try {
      await retry();
    } catch (error) {
      errorMessage = _accountPasswordChangeFriendlyError(error);
      noticeMessage = null;
      notifyListeners();
      rethrow;
    } finally {
      accountPasswordChangeBusy = false;
      notifyListeners();
    }
  }

  Future<AccountRecoveryPreparation> prepareFullAccountRecovery({
    required String username,
    required String recoveryCode,
    required String newPassword,
    required String confirmationPassword,
    required String deviceName,
  }) async {
    if (session != null) {
      throw StateError(currentL10n.signOutBeforeStartingFullAccount);
    }
    if (hasPreparedFullAccountRecovery) {
      throw StateError(currentL10n.aRecoveryConfirmationIsAlreadyPending);
    }
    final normalizedUsername = username.trim().toLowerCase();
    if (normalizedUsername.isEmpty) {
      throw FormatException(currentL10n.enterTheAccountName);
    }
    if (newPassword.length < 12) {
      throw FormatException(currentL10n.theNewMasterPasswordMustContain);
    }
    if (newPassword != confirmationPassword) {
      throw FormatException(currentL10n.theNewMasterPasswordsDoNot);
    }
    if (accountRecoveryBusy) {
      throw StateError(currentL10n.accountRecoveryIsBusy);
    }
    accountRecoveryBusy = true;
    errorMessage = null;
    noticeMessage = null;
    notifyListeners();
    try {
      return await _fullRecovery.prepare(
        client: requireApi(),
        currentInstance: () => instance,
        normalizedUsername: normalizedUsername,
        recoveryCode: recoveryCode,
        newPassword: newPassword,
        deviceName: deviceName,
      );
    } catch (error) {
      errorMessage = friendlyError(error);
      rethrow;
    } finally {
      accountRecoveryBusy = false;
      notifyListeners();
    }
  }

  Future<void> completePreparedAccountRecovery() async {
    final complete = _fullRecovery.confirmation(
      requireApi: requireApi,
      signedIn: session != null,
    );
    accountRecoveryBusy = true;
    notifyListeners();
    try {
      await complete();
      stage = ClientStage.login;
      accountRecoveryStatus = 'current';
      showNotice(currentL10n.accountRecoveredSignInWithThe2);
    } finally {
      accountRecoveryBusy = false;
      notifyListeners();
    }
  }

  /// Restores only an already-submitted recovery request after restart. An
  /// unsubmitted preparation is discarded because its one-time code was
  /// intentionally never persisted and cannot be shown again.
  Future<void> restorePendingFullAccountRecovery() async {
    final currentApi = api;
    final currentInstance = instance;
    if (currentApi == null || currentInstance == null || session != null) {
      return;
    }
    final currentIdentity = identity;
    final apiGeneration = serverSelectionGeneration;
    final authContextGeneration = loginGeneration;
    bool restoreScopeIsCurrent() =>
        !workspaceDisposed &&
        identical(api, currentApi) &&
        identical(instance, currentInstance) &&
        identical(identity, currentIdentity) &&
        session == null &&
        apiGeneration == serverSelectionGeneration &&
        authContextGeneration == loginGeneration;

    await _fullRecovery.restore(
      currentApi: currentApi,
      currentInstance: currentInstance,
      restoreScopeIsCurrent: restoreScopeIsCurrent,
      onRestored: notifyListeners,
    );
  }

  Future<void> cancelPreparedAccountRecovery({
    bool force = false,
    bool clearStoredPending = true,
  }) => _fullRecovery.cancel(
    force: force,
    clearStoredPending: clearStoredPending,
  );

  Future<AccountRecoverySetupResult> configureAccountRecovery({
    required String currentPassword,
  }) async {
    if (accountRecoveryBusy) {
      throw StateError(currentL10n.accountRecoverySettingsAreBeingProcessed);
    }
    final currentAccount = account;
    final currentSession = session;
    final currentDevice = identity;
    final accountKey = WorkspaceKeys.of(this).account;
    final username = authenticatedUsername;
    final instanceInfo = instance;
    if (currentAccount == null ||
        currentSession == null ||
        currentDevice == null ||
        accountKey == null ||
        username == null ||
        instanceInfo == null ||
        currentSession.accountId != currentAccount.accountId ||
        currentSession.deviceId != currentDevice.deviceId) {
      throw StateError(currentL10n.signInToThisAccountAnd);
    }
    if (currentPassword.length < 12) {
      throw FormatException(currentL10n.enterTheCurrentMasterPassword);
    }
    accountRecoveryBusy = true;
    errorMessage = null;
    noticeMessage = null;
    notifyListeners();
    try {
      return await recoverySettings.configure(
        client: requireApi(),
        currentAccount: currentAccount,
        currentDevice: currentDevice,
        accountKey: accountKey,
        instanceInfo: instanceInfo,
        currentPassword: currentPassword,
        preloginCurrentAccount: preloginCurrentAccount,
        onInstalled: () {
          notifyListeners();
          unawaited(refreshRecoveryContextsAndUpload());
        },
      );
    } catch (error) {
      errorMessage = friendlyError(error);
      notifyListeners();
      rethrow;
    } finally {
      accountRecoveryBusy = false;
      notifyListeners();
    }
  }

  Future<void> disableAccountRecovery({required String currentPassword}) async {
    if (accountRecoveryBusy) {
      throw StateError(currentL10n.accountRecoverySettingsAreBeingProcessed);
    }
    final currentAccount = account;
    final username = authenticatedUsername;
    if (currentAccount == null || username == null) {
      throw StateError(currentL10n.signInFirst);
    }
    accountRecoveryBusy = true;
    notifyListeners();
    try {
      await withAccountVerifier(
        client: requireApi(),
        accountId: currentAccount.accountId,
        crypto: crypto,
        password: currentPassword,
        prelogin: preloginCurrentAccount,
        action: (client, verifier) => client.disableAccountRecovery({
          'operation_id': _uuid.v4().toLowerCase(),
          'current_login_verifier': verifier,
        }),
      );
      clearRecoveryIdentity();
      notifyListeners();
    } finally {
      accountRecoveryBusy = false;
      notifyListeners();
    }
  }

  Future<void> refreshAccountRecoveryState() =>
      refreshRecoveryContextsAndUpload();

  Future<void> _applyPasswordChange(
    ApiClient apiClient,
    AccountProfile refreshedProfile,
    PasswordChangeReceipt receipt,
  ) async {
    account = refreshedProfile;
    if (instanceAccess.role == null) resetInstanceAdministration();
    errorMessage = null;
    noticeMessage = receipt.alreadyApplied
        ? currentL10n.thePreviouslySubmittedMasterPasswordChange
        : currentL10n.masterPasswordChangedOtherSignIn;
    final currentSession = session;
    final username = signedInUsername;
    if (currentSession != null && username != null) {
      try {
        await saveSessionCredentials(
          apiClient.baseUrl,
          username,
          currentSession,
        );
        credentialRefresh.recordExpiry(
          sessionCredentialsFor(currentSession).accessExpiresAt,
          adopted: true,
        );
        signalSessionUpdate(
          apiClient.baseUrl,
          sessionCredentialsFor(currentSession),
          SessionUpdateKind.updated,
        );
      } catch (_) {
        noticeMessage = currentL10n.noticemessageThisDeviceCouldntSaveThe(
          '$noticeMessage',
        );
      }
    }
    notifyListeners();
  }

  String _accountPasswordChangeFriendlyError(Object error) {
    if (error is ApiException) {
      if (error.code == 'REAUTH_REQUIRED') {
        return currentL10n.theCurrentMasterPasswordCouldntBe;
      }
      if (error.code == 'IDEMPOTENCY_KEY_REUSED') {
        return currentL10n.thePasswordChangeOperationStateConflicts;
      }
    }
    return friendlyError(error);
  }
}
