import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';

import '../../../api/api_client.dart';
import '../../../auth/account_deletion.dart';
import '../../../auth/session_credentials.dart';
import '../../../controller/workspace_types.dart';
import '../../../l10n/l10n.dart';
import '../session/session_contracts.dart';
import '../workspace_context.dart';

/// Schedules or cancels deletion and retires only the affected login.
mixin AccountDeletion on WorkspaceContext
    implements SessionRemoval, SessionSignals {
  bool get accountPasswordChangePending;
  @protected
  void startSyncHints();
  @protected
  Future<void> forceClearLocalAuthenticatedState();

  Future<AccountDeletionState> scheduleAccountDeletion({
    required String username,
    required String password,
  }) async {
    if (accountLifecycleBusy) {
      throw StateError(currentL10n.anAccountStateActionIsIn);
    }
    if (accountPasswordChangeBusy) {
      throw StateError(currentL10n.aMasterPasswordChangeIsIn);
    }
    if (accountPasswordChangePending) {
      throw StateError(currentL10n.retryThePendingMasterPasswordChange);
    }
    if (syncing || snapshotRecoveryActive) {
      throw StateError(currentL10n.theAccountCantBeDeletedDuring);
    }
    final currentAccount = account;
    final currentSession = session;
    if (currentAccount == null || currentSession == null) {
      throw StateError(currentL10n.noAccountIsSignedIn);
    }
    final normalizedUsername = username.trim().toLowerCase();
    if (normalizedUsername.isEmpty || password.isEmpty) {
      throw FormatException(currentL10n.enterTheCurrentAccountNameAnd);
    }
    if (signedInUsername != null && !isCurrentAccountName(normalizedUsername)) {
      throw FormatException(currentL10n.theReVerifiedAccountMustMatch);
    }
    if (password.length < 12) {
      throw FormatException(currentL10n.theMasterPasswordMustBeAt3);
    }

    final client = requireApi();
    final owner = workspaceOwner;
    bool current() => !workspaceDisposed && owner == workspaceOwner;
    final deletion = AccountDeletionRequest(
      crypto,
      checkCurrent: () {
        if (!current()) {
          throw const OperationScopeEndedException(serverCommitted: false);
        }
      },
    );
    accountLifecycleBusy = true;
    automaticSync.stop();
    syncHints.stop();
    errorMessage = null;
    noticeMessage = null;
    notifyListeners();
    var refreshTokenCleanupFailed = false;
    var localCleanupFailed = false;
    late final Future<bool> Function() removeToken;
    try {
      removeToken = await sessionExit.prepareAccountRemoval(
        base: client.baseUrl,
        username: normalizedUsername,
        isCurrent: current,
      );
      if (!current()) {
        throw const OperationScopeEndedException(serverCommitted: false);
      }
      final lifecycle = await deletion.schedule(
        client: client,
        normalizedUsername: normalizedUsername,
        password: password,
        accountId: currentAccount.accountId,
        prelogin: signedInUsername == null ? null : preloginCurrentAccount,
      );
      if (!current()) {
        throw const OperationScopeEndedException(serverCommitted: true);
      }
      accountDeletionPurgeAfter = lifecycle.purgeAfter;
      return lifecycle;
    } catch (error) {
      if (current()) errorMessage = friendlyError(error);
      rethrow;
    } finally {
      try {
        if (current() && deletion.accepted) {
          final endingSession = session;
          final endingBaseUrl = api?.baseUrl;
          if (endingSession != null && endingBaseUrl != null) {
            signalSessionUpdate(
              endingBaseUrl,
              sessionCredentialsFor(endingSession),
              SessionUpdateKind.removed,
            );
          }
          api?.accessToken = null;
          refreshTokenCleanupFailed = !await removeToken();
          try {
            if (current()) {
              await clearLocalAuthenticatedState(signalRemoved: false);
            }
          } catch (_) {
            // The server has already revoked this session. Preserve that
            // result even if a local cleanup adapter unexpectedly fails.
            localCleanupFailed = true;
          } finally {
            // A successful clear already changed the login lifetime. Only
            // force out the original account if teardown failed partway.
            if (current()) await forceClearLocalAuthenticatedState();
          }
          if (!workspaceDisposed && session == null && identical(api, client)) {
            final purge = deletion.lifecycle?.purgeAfter;
            final purgeTime = purge == null ? null : DateTime.tryParse(purge);
            final deadline = purgeTime == null
                ? purge
                : DateFormat.yMMMd(currentL10n.localeName)
                      .add_jm()
                      .format(purgeTime.toLocal());
            noticeMessage = deadline == null
                ? currentL10n.theServerAcceptedTheDeletionRequest
                : currentL10n.theAccountEnteredItsDeletionGrace(
                    deadline,
                    refreshTokenCleanupFailed
                        ? currentL10n.thisDevicesSecureStorageCouldntDelete
                        : '',
                    localCleanupFailed
                        ? currentL10n.someLocalStateCleanupHitAn
                        : '',
                  );
          }
        } else if (current() &&
            session != null &&
            stage == ClientStage.workspace) {
          automaticSync.start();
          startSyncHints();
        }
      } finally {
        // Keep the dialog and controller from remaining busy even if any
        // best-effort cleanup step above throws.
        accountLifecycleBusy = false;
        notifyListenersIfAlive();
      }
    }
  }

  Future<AccountDeletionState> cancelAccountDeletion({
    required String username,
    required String password,
  }) async {
    if (accountLifecycleBusy) {
      throw StateError(currentL10n.anAccountStateActionIsIn);
    }
    if (session != null) {
      throw StateError(currentL10n.toCancelAccountDeletionSignOut);
    }
    final normalizedUsername = username.trim().toLowerCase();
    if (normalizedUsername.isEmpty || password.isEmpty) {
      throw FormatException(currentL10n.enterTheAccountNameAndMaster);
    }
    if (password.length < 12) {
      throw FormatException(currentL10n.theMasterPasswordMustBeAt3);
    }

    final client = requireApi();
    final owner = workspaceOwner;
    bool current() => !workspaceDisposed && owner == workspaceOwner;
    final deletion = AccountDeletionRequest(
      crypto,
      checkCurrent: () {
        if (!current()) {
          throw const OperationScopeEndedException(serverCommitted: false);
        }
      },
    );
    accountLifecycleBusy = true;
    errorMessage = null;
    noticeMessage = null;
    // The cancel route is intentionally sessionless; discard any stale token
    // before prelogin so no later request can accidentally reuse it.
    client.accessToken = null;
    notifyListeners();
    var refreshTokenCleanupFailed = false;
    try {
      final removeToken = await sessionExit.prepareAccountRemoval(
        base: client.baseUrl,
        username: normalizedUsername,
        isCurrent: current,
      );
      if (!current()) {
        throw const OperationScopeEndedException(serverCommitted: false);
      }
      final lifecycle = await deletion.cancel(
        client: client,
        normalizedUsername: normalizedUsername,
        password: password,
      );
      if (!current()) {
        throw const OperationScopeEndedException(serverCommitted: true);
      }
      refreshTokenCleanupFailed = !await removeToken();
      if (!current()) {
        throw const OperationScopeEndedException(serverCommitted: true);
      }
      accountDeletionPurgeAfter = null;
      noticeMessage = currentL10n.theAccountDeletionWasCancelledThe(
        refreshTokenCleanupFailed
            ? currentL10n.thisDevicesSecureStorageCouldntDelete
            : '',
      );
      errorMessage = null;
      return lifecycle;
    } catch (error) {
      if (current()) errorMessage = friendlyError(error);
      rethrow;
    } finally {
      if (current() && deletion.accepted) {
        // Do not trust response shape to recreate a session after the server
        // accepted a sessionless restore request.
        vaultLoadsBlocked = true;
        final generation = ++loginGeneration;
        ++vaultLoadGeneration;
        await drainVaultLoads();
        if (current() && loginGeneration == generation) {
          account = null;
          resetInstanceAdministration();
          identity?.dispose();
          identity = null;
          vaultLoadsBlocked = false;
          signedInUsername = null;
          stage = ClientStage.login;
          client.accessToken = null;
          noticeMessage ??= currentL10n.theServerAcceptedTheRevocationRequest;
        }
      }
      accountLifecycleBusy = false;
      notifyListenersIfAlive();
    }
  }
}
