import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../api/api_client.dart';
import '../../../controller/workspace_types.dart';
import '../../../domain/canonical_uuid.dart';
import '../../../l10n/l10n.dart';
import '../../../storage/client_database.dart';
import '../../../vault/vault_key_store.dart';
import '../../../vault/vault_lifecycle.dart';
import '../../../vault/vault_migration.dart';
import '../workspace_context.dart';
import 'workspace_keys.dart';

/// Vault creation, migration and deletion requests.
mixin VaultManagement on WorkspaceContext {
  @protected
  void rememberVaultOrganizations(
    Iterable<VaultDescriptor> remote, {
    bool notify = true,
  });
  Future<void> selectVault(String vaultId);
  Future<Object?> selectVaultForOperation(String vaultId);
  @protected
  Future<void> membershipRefreshSettled({bool andSync = false});

  /// Creates the signed, device-encrypted payload for a migration destination
  /// without sending it to the server. The source LocalVault journal must
  /// durably stage this exact payload before [createOrResumeMigrationVault]
  /// performs the first network write.
  Future<({String vaultId, String payloadJson})> prepareMigrationVaultCreation(
    String name,
  ) async {
    assertEditsAllowed();
    final currentAccount = account;
    final currentIdentity = identity;
    if (!authenticated || currentAccount == null || currentIdentity == null) {
      throw StateError(currentL10n.signInAndUnlockTheSync);
    }
    return VaultMigration(crypto).prepare(
      accountId: currentAccount.accountId,
      identity: currentIdentity,
      name: name,
    );
  }

  /// Ensures a staged new-Vault payload exists on the server. If the create
  /// request had an uncertain response, the method lists Vaults and verifies
  /// the exact signed membership, name envelope, and this device's key
  /// envelope before accepting the existing result. It never generates a
  /// replacement Vault ID or submits different creation bytes.
  Future<void> createOrResumeMigrationVault({
    required String vaultId,
    required String payloadJson,
  }) async {
    assertEditsAllowed();
    if (!isCanonicalUuid(vaultId)) {
      throw FormatException(currentL10n.invalidMigrationDestinationVaultId);
    }
    final currentSession = session;
    final currentAccount = account;
    final currentIdentity = identity;
    if (!authenticated ||
        currentSession == null ||
        currentAccount == null ||
        currentIdentity == null) {
      throw StateError(currentL10n.signInAndUnlockTheSync);
    }
    await VaultMigration(crypto).ensureCreated(
      client: requireApi(),
      vaultId: vaultId,
      payloadJson: payloadJson,
      deviceId: () => identity?.deviceId,
    );
    await loadVaults(currentSession);
    final verified = vaultCatalog.descriptors
        .where((item) => item.id == vaultId)
        .firstOrNull;
    if (verified == null ||
        verified.role != 'owner' ||
        !verified.canWrite ||
        verified.status != 'active') {
      throw StateError(currentL10n.theMigrationDestinationVaultCouldntBe);
    }
    await selectVault(vaultId);
    if (activeVault?.id != vaultId ||
        WorkspaceKeys.of(this).repository?.vaultId != vaultId) {
      throw StateError(currentL10n.theMigrationDestinationVaultCouldntBe2);
    }
  }

  /// Encrypts one local business record under the active migration target
  /// Vault. The caller must stage the returned exact envelope in the source
  /// journal before inserting it into the destination outbox.
  Future<Map<String, Object?>> encryptMigrationRecord({
    required String targetVaultId,
    required String recordId,
    required Map<String, Object?> plaintext,
  }) async {
    assertEditsAllowed(requireWritableVault: true);
    if (activeVault?.id != targetVaultId ||
        WorkspaceKeys.of(this).repository?.vaultId != targetVaultId ||
        activeVault?.status != 'active') {
      throw StateError(currentL10n.theSyncVaultWasSwitchedOr);
    }
    if (!isCanonicalUuid(recordId)) {
      throw FormatException(currentL10n.invalidMigrationRecordId);
    }
    return requireRepository().encryptOperation(
      recordId: recordId,
      plaintext: plaintext,
      baseRevisionId: null,
      operation: 'create',
    );
  }

  /// Replays a source-journaled exact encrypted create into the target outbox.
  /// This deliberately avoids normal saveRecord compaction and is safe to call
  /// after crashes, ambiguous network responses, or a prior successful commit.
  Future<ExactCreateOperationResult> enqueueMigrationEnvelope({
    required String targetVaultId,
    required Map<String, Object?> envelope,
  }) async {
    assertEditsAllowed(requireWritableVault: true);
    final currentIdentity = identity;
    if (activeVault?.id != targetVaultId ||
        WorkspaceKeys.of(this).repository?.vaultId != targetVaultId ||
        currentIdentity == null ||
        activeVault?.status != 'active') {
      throw StateError(currentL10n.theSyncVaultWasSwitchedOr);
    }
    final result = await database.putExactCreateOperation(
      vaultId: targetVaultId,
      deviceId: currentIdentity.deviceId,
      envelope: envelope,
      instanceId: requireRepository().instanceId,
      serverSpaceId: requireRepository().serverSpaceId,
    );
    await refreshSyncStatus();
    if (result != ExactCreateOperationResult.committed) {
      automaticSync.scheduleEdit();
    }
    notifyListeners();
    return result;
  }

  Future<void> createVault(String name) async {
    await createVaultInScope(name);
  }

  /// Creates a Vault for the signed-in session that started the call and
  /// selects it unless the user requested another selection meanwhile.
  ///
  /// The client, account and device are captured before any await. If the
  /// session ends or the server/account changes before dispatch, nothing is
  /// sent; if it changes while the request is in flight, the generated key
  /// is wiped and nothing is installed into the newer session
  /// ([OperationScopeEndedException.serverCommitted] reports the created
  /// Vault honestly). `selection` is the token of this call's own selection
  /// ([vaultSelectionToken]) or null when it did not select the Vault.
  Future<({String vaultId, Object? selection})> createVaultInScope(
    String name,
  ) async {
    if (membershipRefreshActive) await membershipRefreshSettled();
    assertEditsAllowed();
    if (name.trim().isEmpty) throw FormatException(currentL10n.enterAVaultName);
    final client = requireApi();
    final currentAccount = account!;
    final currentIdentity = identity!;
    final auth = authScopeToken;
    final selectionAtStart = vaultSelectionToken;
    bool sessionIsCurrent() =>
        !workspaceDisposed &&
        identical(api, client) &&
        authScopeToken == auth &&
        account?.accountId == currentAccount.accountId &&
        identity?.deviceId == currentIdentity.deviceId;
    return VaultLifecycle(crypto).create(
      name: name,
      accountId: currentAccount.accountId,
      identity: currentIdentity,
      submit: client.createVault,
      requireCurrent: (committed) {
        if (!sessionIsCurrent()) {
          throw OperationScopeEndedException(serverCommitted: committed);
        }
      },
      publish: (vault, key) {
        final id = vault.descriptor.id;
        WorkspaceKeys.of(this).vaults.active[id] = key;
        WorkspaceKeys.of(this).vaults.byVersion[id] = {
          vaultVersionKey('1', '1'): key,
        };
        vaultCatalog.addCreated(vault, name);
      },
      select: (id) async {
        unawaited(refreshRecoveryContextsAndUpload());
        showNotice(currentL10n.vaultCreatedItsKeyWasGenerated);
        // A newer selection request always wins.
        if (vaultSelectionToken != selectionAtStart) return null;
        return selectVaultForOperation(id);
      },
    );
  }

  Future<VaultDescriptor> scheduleVaultDeletion({
    required String vaultId,
    required String username,
    required String password,
  }) => _changeVaultDeletionState(
    vaultId: vaultId,
    username: username,
    password: password,
    cancel: false,
  );

  Future<VaultDescriptor> cancelVaultDeletion({
    required String vaultId,
    required String username,
    required String password,
  }) => _changeVaultDeletionState(
    vaultId: vaultId,
    username: username,
    password: password,
    cancel: true,
  );

  Future<void> refreshVaultLifecycle() async {
    assertEditsAllowed();
    final remoteVaults = await requireApi().vaults();
    rememberVaultOrganizations(remoteVaults, notify: false);
    final updated = VaultLifecycle.mergeLifecycle(
      vaultCatalog.descriptors.isEmpty && activeVault != null
          ? [activeVault!]
          : vaultCatalog.descriptors,
      remoteVaults,
    );
    vaultCatalog.descriptors = updated;
    final selected = activeVault;
    if (selected != null) {
      activeVault = updated
          .where((vault) => vault.id == selected.id)
          .firstOrNull;
    }
    final currentVault = activeVault;
    if (currentVault != null) {
      await WorkspaceKeys.of(this).repository?.updateVaultAccess(
        canWrite: currentVault.canWrite,
        deletionPending: currentVault.status == 'deleting',
      );
    }
    await cacheOfflineHosts();
    notifyListenersIfAlive();
  }

  Future<VaultDescriptor> _changeVaultDeletionState({
    required String vaultId,
    required String username,
    required String password,
    required bool cancel,
  }) async {
    if (membershipRefreshActive) await membershipRefreshSettled();
    assertEditsAllowed();
    if (vaultLifecycleBusy) throw StateError(currentL10n.aVaultStateActionIsIn);
    final vault =
        vaultCatalog.descriptors
            .where((item) => item.id == vaultId)
            .firstOrNull ??
        (activeVault?.id == vaultId ? activeVault : null);
    final request = VaultLifecycle.validateDeletion(
      vault: vault,
      cancel: cancel,
      username: username,
      password: password,
      accountId: account?.accountId,
      isCurrentAccountName: signedInUsername == null
          ? null
          : isCurrentAccountName,
    );
    vaultLifecycleBusy = true;
    notifyListeners();
    var submittedRequest = false;
    try {
      final client = requireApi();
      final updated = await VaultLifecycle(crypto).changeDeletion(
        client: client,
        vault: request.vault,
        cancel: cancel,
        password: password,
        preloginAccount: () => signedInUsername == null
            ? client.prelogin(request.username)
            : preloginCurrentAccount(client),
        accountId: () => account!.accountId,
        onSubmit: () => submittedRequest = true,
      );
      _replaceVaultDescriptor(updated);
      unawaited(cacheOfflineHosts());
      if (activeVault?.id == updated.id) {
        await WorkspaceKeys.of(this).repository?.updateVaultAccess(
          canWrite: updated.canWrite,
          deletionPending: updated.status == 'deleting',
        );
        if (cancel) automaticSync.scheduleEdit();
      }
      errorMessage = null;
      showNotice(
        cancel
            ? currentL10n.theVaultDeletionScheduleWasCancelled
            : currentL10n.theVaultDeletionScheduleWasCreated,
      );
      return updated;
    } catch (error) {
      if (submittedRequest &&
          !(error is ApiException && error.code == 'REAUTH_REQUIRED')) {
        try {
          await refreshVaultLifecycle();
        } catch (_) {
          // The action error remains visible; a later manual refresh retries.
        }
      }
      errorMessage = friendlyError(error);
      notifyListeners();
      rethrow;
    } finally {
      vaultLifecycleBusy = false;
      notifyListeners();
    }
  }

  void _replaceVaultDescriptor(VaultDescriptor updated) {
    vaultCatalog.replaceDescriptor(updated);
    if (activeVault?.id == updated.id) activeVault = updated;
  }
}
