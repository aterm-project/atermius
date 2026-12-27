import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../api/api_client.dart';
import '../../../controller/workspace_types.dart';
import '../../../crypto/vault_crypto.dart';
import '../../../domain/vault_managers.dart';
import '../../../l10n/l10n.dart';
import '../../../sync/sync_hint_dispatcher.dart';
import '../../../vault/membership_invitations.dart';
import '../../../vault/membership_managers.dart';
import '../../../vault/membership_rotation.dart';
import '../../../vault/membership_signing.dart';
import '../../../vault/vault_hydrator.dart';
import '../../../vault/vault_key_store.dart';
import '../session/session_contracts.dart';
import '../workspace_context.dart';
import '../workspace_support.dart';
import 'workspace_keys.dart';

/// Membership invitations, role changes and ownership transitions.
mixin MembershipActions on WorkspaceContext implements SessionRemoval {
  @protected
  bool serverUnavailable(Object error);
  Future<void> selectVault(String vaultId);
  @protected
  Future<void> membershipRefreshSettled({bool andSync = false});
  @protected
  SyncHintDispatcher get hintDispatcher;
  @protected
  Future<void> reloadVaultsForMembershipHint();
  @protected
  Future<void> reloadVaultsForMembershipHintInternal();
  @protected
  Future<void> lockWorkspace({
    bool forgetRememberedKey = true,
    bool duringRotation = false,
  });

  String exportVaultShareRequest() =>
      MembershipInvitations(crypto)
          .exportRequest(identity, account?.accountId, instance);

  PublicDeviceCard verifyVaultShareRequest(String json) =>
      MembershipInvitations(crypto).verifyRequest(json, instance);

  // Refreshing credentials for the same principal is allowed. A new sign-in,
  // server, lock, or replacement device ends the operation.
  @protected
  @override
  bool Function() membershipSession(ApiClient client) {
    final auth = authScopeToken;
    final signer = identity;
    final accountId = account?.accountId;
    final principal = (session?.accountId, session?.deviceId);
    return () =>
        !workspaceDisposed &&
        !workspaceLocked &&
        identical(api, client) &&
        identical(identity, signer) &&
        authScopeToken == auth &&
        account?.accountId == accountId &&
        (session?.accountId, session?.deviceId) == principal;
  }

  Future<void> _waitForMembershipWrite({bool andSync = false}) async {
    final selection = vaultSelectionToken;
    await membershipRefreshSettled(andSync: andSync);
    if (selection != vaultSelectionToken) {
      throw const OperationScopeEndedException(serverCommitted: false);
    }
  }

  MembershipSigning _membershipSigning({bool inviting = false}) {
    final vault = activeVault;
    final signer = identity;
    final accountId = account?.accountId;
    if (vault == null || signer == null || accountId == null) {
      throw StateError(currentL10n.unlockTheVaultFirst2);
    }
    final client = requireApi();
    final current = membershipSession(client);
    // A rotation blocks switching, so a rejected request cannot interrupt
    // recovery. Invitations allow switching and must detect away-and-back.
    Object selection() =>
        inviting ? vaultSelectionToken : selectionGenerationCounter;
    final selected = selection();
    return MembershipSigning(
      client: client,
      crypto: crypto,
      vault: vault,
      identity: signer,
      accountId: accountId,
      requireCurrent: (committed) {
        if (current() &&
            selection() == selected &&
            activeVault?.id == vault.id) {
          return;
        }
        if (committed && inviting && current()) {
          unawaited(reloadVaultsForMembershipHint());
        }
        throw OperationScopeEndedException(serverCommitted: committed);
      },
    );
  }

  Future<Map<String, dynamic>> createVaultInvitation({
    required PublicDeviceCard recipient,
    required String role,
    int expiresInSeconds = 7 * 24 * 3600,
  }) async {
    if (membershipRefreshActive) await _waitForMembershipWrite();
    assertEditsAllowed(requireWritableVault: true);
    final signing = _membershipSigning(inviting: true);
    final vault = signing.vault;
    MembershipInvitations.validateRecipient(
      recipient,
      role,
      instance?.instanceId,
      canManageVaultMembers(vault),
    );
    if (syncing) throw StateError(currentL10n.theCurrentSyncHasntFinishedWait);
    automaticSync.stop();
    try {
      await synchronize();
      signing.requireCurrent(false);
      await refreshSyncStatus();
      signing.requireCurrent(false);
      if (pendingCount != 0) {
        throw StateError(currentL10n.thereAreUncommittedLocalChangesCreate);
      }
      final invitation = await MembershipInvitations(crypto).create(
        signing: signing,
        recipient: recipient,
        role: role,
        expiresInSeconds: expiresInSeconds,
        name: () => vaultCatalog.nameOf(vault.id),
        vaultKey: () => WorkspaceKeys.of(this).vaults.active[vault.id]!,
      );
      signing.requireCurrent(true);
      final updated = invitation.updated;
      vaultCatalog.invitationCommitted(updated, invitation.members);
      activeVault = updated;
      unawaited(cacheOfflineHosts());
      await buildRepository();
      signing.requireCurrent(true);
      await refreshSyncStatus();
      signing.requireCurrent(true);
      showNotice(currentL10n.invitationCreatedGiveTheOneTime);
      return invitation.result;
    } finally {
      if (!workspaceDisposed) automaticSync.start();
    }
  }

  Future<void> changeVaultMemberRole({
    required String userId,
    required String role,
  }) async {
    await _rotateVaultMembership(MembershipRotation.changeRole(userId, role));
  }

  Future<void> revokeVaultMember(String userId) =>
      _rotateVaultMembership(MembershipRotation.revoke(userId));

  Future<void> transferVaultOwnership({required String newOwnerUserId}) =>
      _rotateVaultMembership(MembershipRotation.transfer(newOwnerUserId));

  /// A manager replaces an owner whose account is disabled. The server alone
  /// knows that it is, so every member is told afterwards.
  Future<void> takeOverVault() async {
    final accountId = account?.accountId;
    if (accountId == null) throw StateError(currentL10n.unlockTheVaultFirst2);
    await _rotateVaultMembership(MembershipRotation.succeed(accountId));
  }

  Future<VaultManagersOverview> loadVaultManagers(String vaultId) async =>
      loadVaultManagersOverview(requireApi(), vaultId);

  Future<void> setVaultManager(String userId, bool manager) =>
      _changeMembership(
        validate: (signing) => MembershipManagers.validateActor(
          signing.vault,
          available: vaultManagersAvailable,
        ),
        write: (signing) => MembershipManagers(signing).setManager(
          userId,
          manager,
          reload: reloadVaultsForMembershipHintInternal,
        ),
      );

  Future<void> _rotateVaultMembership(MembershipRotation rotation) {
    late final bool actingManager;
    return _changeMembership(
      rotating: true,
      validate: (signing) {
        actingManager = isActingVaultManager(signing.vault);
        rotation.validateActor(
          signing.vault,
          signing.accountId,
          actingManager: actingManager,
        );
      },
      write: (signing) async {
        final id = signing.vault.id;
        final notice = await rotation.run(
          signing: signing,
          actingManager: actingManager,
          name: () => vaultCatalog.nameOf(id),
          reload: reloadVaultsForMembershipHintInternal,
          refreshMembers: () => refreshVaultMembers(vaultId: id),
          visible: (expected) => expected.matches(
            descriptor: vaultCatalog.descriptors
                .where((item) => item.id == id)
                .firstOrNull,
            loadedKey:
                WorkspaceKeys.of(this).vaults.byVersion[id]?[vaultVersionKey(
                  '${expected.epoch}',
                  '${expected.version}',
                )],
            vaultMembers: vaultMembers,
          ),
          onUnverified: _retireUnverifiedRotation,
          trace: traceTeamLifecycle,
        );
        if (notice == null) return;
        signing.requireCurrent(true);
        errorMessage = null;
        showNotice(notice);
      },
    );
  }

  Future<Never> _retireUnverifiedRotation(Object error) async {
    if (serverUnavailable(error)) {
      // The change may have committed. Retire keys until a verified reload.
      final auth = authScopeToken;
      await lockWorkspace(forgetRememberedKey: false, duringRotation: true);
      if (!workspaceDisposed && authScopeToken == auth && workspaceLocked) {
        errorMessage = currentL10n.couldntConnectToTheServer;
        notifyListeners();
      }
      throw error;
    }
    final cleared = await clearLocalAuthenticatedState(
      expectedSession: session,
      expectedApi: api,
      expectedBase: api?.baseUrl,
      expectedUsername: signedInUsername,
    );
    final recoveryError = currentL10n.theMemberRotationResultCantBe;
    if (cleared && !workspaceDisposed && session == null) {
      errorMessage = recoveryError;
      notifyListeners();
    }
    throw StateError(recoveryError);
  }

  /// Serialize the final sync, signed write and verified reload. Do not
  /// publish an idle workspace until all proposed key material is retired.
  Future<void> _changeMembership({
    bool rotating = false,
    required void Function(MembershipSigning) validate,
    required Future<void> Function(MembershipSigning) write,
  }) async {
    if (membershipRefreshActive || syncing) {
      await _waitForMembershipWrite(andSync: true);
    }
    assertEditsAllowed(requireWritableVault: true);
    final signing = _membershipSigning();
    validate(signing);
    if (syncing) {
      throw StateError(currentL10n.theCurrentSyncHasntFinishedWait2);
    }

    final current = membershipSession(signing.client);
    final selection = selectionGenerationCounter;
    vaultMembershipBusy = true;
    automaticSync.stop();
    notifyListeners();
    try {
      signing.requireCurrent(false);
      if (rotating) traceTeamLifecycle('rotation.sync.start');
      await synchronize();
      signing.requireCurrent(false);
      if (rotating) traceTeamLifecycle('rotation.sync.done');
      await refreshSyncStatus();
      signing.requireCurrent(false);
      if (rotating) traceTeamLifecycle('rotation.status.done');
      if (pendingCount != 0) {
        throw StateError(currentL10n.thereAreUncommittedLocalChangesRotate);
      }
      if (syncing) {
        throw StateError(currentL10n.aSyncIsStillRunningThe);
      }
      vaultMembershipChangeActive = true;
      if (rotating) knownHostDecisionGeneration++;
      await write(signing);
    } catch (error) {
      if (rotating &&
          current() &&
          selection == selectionGenerationCounter &&
          activeVault?.id == signing.vault.id &&
          error is! OperationScopeEndedException) {
        errorMessage = friendlyError(error);
        notifyListeners();
      }
      rethrow;
    } finally {
      if (rotating) traceTeamLifecycle('rotation.finally.start');
      final deferred = hintDispatcher.takeDeferred();
      vaultMembershipChangeActive = false;
      vaultMembershipBusy = false;
      if (!workspaceDisposed) {
        automaticSync.start();
        notifyListeners();
        if (current()) hintDispatcher.replay(deferred);
      }
      if (rotating) traceTeamLifecycle('rotation.finally.done');
    }
  }

  Future<void> acceptVaultInvitation(String token) async {
    if (token.trim().isEmpty) {
      throw FormatException(currentL10n.enterTheInvitationToken);
    }
    if (membershipRefreshActive) await _waitForMembershipWrite();
    assertEditsAllowed();
    if (session == null || identity == null || account == null) {
      throw StateError(currentL10n.signInAndUnlockTheAccount);
    }
    if (vaultInvitationAcceptanceCompletion != null) {
      throw StateError(currentL10n.anotherVaultMemberInvitationIsBeing);
    }
    final client = requireApi();
    final current = membershipSession(client);
    var selection = vaultSelectionToken;
    void requireCurrent(bool committed) {
      if (!current() || vaultSelectionToken != selection) {
        throw OperationScopeEndedException(serverCommitted: committed);
      }
    }

    // Hints must not start a pass on the old repository during acceptance.
    final acceptance = Completer<void>();
    vaultInvitationAcceptanceCompletion = acceptance;
    automaticSync.stop();
    try {
      await MembershipInvitations.accept(
        token: token,
        drain: () => synchronize(),
        submit: (token) => client.acceptInvitation(token, const {}),
        requireCurrent: requireCurrent,
        load: (id) async {
          try {
            // Leave the current Vault selected until selectVault can also
            // switch its repository. Even reselecting it cancels this load.
            await loadVaults(
              session!,
              preferredVaultId: activeVault?.id ?? id,
              expectedSelection: selection,
            );
          } on VaultLoadSuperseded {
            throw const OperationScopeEndedException(serverCommitted: true);
          }
          return vaultCatalog.descriptors.any((vault) => vault.id == id);
        },
        select: (id) async {
          final selecting = selectVault(id);
          final request = selectionRequestGeneration;
          await selecting;
          if (request != selectionRequestGeneration) {
            throw const OperationScopeEndedException(serverCommitted: true);
          }
          selection = vaultSelectionToken;
          return activeVault?.id == id &&
              WorkspaceKeys.of(this).repository?.vaultId == id;
        },
        pull: () => synchronize(background: true),
      );
      requireCurrent(true);
      showNotice(currentL10n.memberInvitationAcceptedTheVaultIs);
    } finally {
      if (identical(vaultInvitationAcceptanceCompletion, acceptance)) {
        vaultInvitationAcceptanceCompletion = null;
      }
      if (!acceptance.isCompleted) acceptance.complete();
      if (!workspaceDisposed) automaticSync.start();
    }
  }
}
