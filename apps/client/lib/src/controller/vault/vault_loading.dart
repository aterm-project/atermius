import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../api/api_client.dart';
import '../../../credential_visibility/credential_escrow_crypto.dart'
    show selectEscrowVaultKey;
import '../../../crypto/vault_crypto.dart';
import '../../../l10n/l10n.dart';
import '../../../sync/known_host_decision_lock.dart';
import '../../../sync/sync_repository.dart';
import '../../../sync/sync_repository_e2e_hook.dart';
import '../../../vault/device_approval.dart';
import '../../../vault/vault_hydrator.dart';
import '../workspace_context.dart';
import 'workspace_keys.dart';

/// Publishes hydrated Vaults and swaps repositories under selection and key leases.
mixin VaultLoading on WorkspaceContext {
  @protected
  Future<void> seedRemotePeerPin(
    Object? deviceId,
    Object? key,
    Object? platform,
  );
  @protected
  KnownHostDecisionLock get decisionLock;
  @protected
  void rememberVaultOrganizations(
    Iterable<VaultDescriptor> remote, {
    bool notify = true,
  });
  Future<void> loadShellHistorySyncPreference({bool Function()? isCurrent});
  @protected
  Future<bool> installAccountVaultKeys(
    ApiClient client,
    AuthSession auth,
    Uint8List accountKey, {
    Set<String>? missingVaults,
    bool Function()? stillCurrent,
  });
  @protected
  void defaultHomeSource();
  @protected
  Future<void> publishClientDeviceCapabilities();

  @protected
  Future<void> verifyPendingApproval(String approvalJson) async {
    final client = requireApi();
    final currentIdentity = identity;
    final currentAccount = account;
    final currentInstance = instance;
    if (currentIdentity == null ||
        currentAccount == null ||
        currentInstance == null) {
      throw StateError(currentL10n.couldntVerifyTheCurrentDeviceApproval);
    }
    await verifyImportedDeviceApproval(
      approvalJson: approvalJson,
      crypto: crypto,
      accountId: currentAccount.accountId,
      currentIdentity: currentIdentity,
      currentInstance: currentInstance,
      listDevices: client.devices,
      seedPeerPin: seedRemotePeerPin,
      descriptors: () => vaultCatalog.descriptors,
      epochKeys: WorkspaceKeys.of(this).vaults.byVersion,
    );
    await secureStore.clearPendingDeviceApproval(client.baseUrl);
    await secureStore.clearPendingDevice(client.baseUrl);
  }

  @protected
  @override
  Future<void> loadVaults(
    AuthSession? auth, {
    String? preferredVaultId,
    Object? expectedSelection,
  }) {
    if (workspaceDisposed || vaultLoadsBlocked) {
      return Future<void>.error(
        StateError(currentL10n.vaultKeysAreBeingCleared),
      );
    }
    final loadGeneration = ++vaultLoadGeneration;
    final authContextGeneration = loginGeneration;
    final apiGeneration = serverSelectionGeneration;
    final selectionGeneration = selectionGenerationCounter;
    return WorkspaceKeys.of(this).vaults.trackLoad(
      () => _loadVaultsAndReplaceKeys(
        auth,
        preferredVaultId: preferredVaultId,
        expectedSelection: expectedSelection,
        loadGeneration: loadGeneration,
        authContextGeneration: authContextGeneration,
        apiGeneration: apiGeneration,
        selectionGeneration: selectionGeneration,
      ),
    );
  }

  Future<void> _loadVaultsAndReplaceKeys(
    AuthSession? auth, {
    String? preferredVaultId,
    Object? expectedSelection,
    required int loadGeneration,
    required int authContextGeneration,
    required int apiGeneration,
    required int selectionGeneration,
  }) async {
    final client = requireApi();
    final source = cachedVaultSource;
    final principal = vaultPrincipal;
    if (principal == null ||
        (auth == null && source == null) ||
        (auth != null &&
            (auth.accountId != principal.accountId ||
                auth.deviceId != principal.deviceId))) {
      throw const VaultLoadSuperseded();
    }
    final currentIdentity = identity;
    if (currentIdentity == null) throw const VaultLoadSuperseded();
    bool loadIsCurrent() =>
        !workspaceDisposed &&
        !vaultLoadsBlocked &&
        loadGeneration == vaultLoadGeneration &&
        authContextGeneration == loginGeneration &&
        apiGeneration == serverSelectionGeneration &&
        selectionGeneration == selectionGenerationCounter &&
        // Only a selection-scoped load (invitation acceptance) is cancelled
        // by a request alone. A switch may be waiting for a normal refresh.
        (expectedSelection == null ||
            expectedSelection == vaultSelectionToken) &&
        vaultPrincipal == principal &&
        identical(identity, currentIdentity) &&
        identical(api, client);
    void requireCurrentLoad() {
      if (!loadIsCurrent()) throw const VaultLoadSuperseded();
    }

    await VaultHydrator(
      client: client,
      crypto: crypto,
      accountId: principal.accountId,
      currentIdentity: currentIdentity,
      instance: instance,
      signerCache: verifiedSignerDirectoryCache,
      isCurrent: loadIsCurrent,
      unlocking: () => lockedReceive.unlocking,
      refreshSession: (duringUnlock) => WorkspaceKeys.of(this).vaults
          .waitForSession(
            () => refreshSessionForSyncHint(
              duringUnlock: duringUnlock,
              force: false,
            ),
          ),
    ).hydrate(
      source: source,
      profileAccountId: () => account?.accountId,
      accountKeyForEnrollment: () =>
          auth != null &&
              account?.accountId == auth.accountId &&
              (instance?.capabilities.contains('password_device_enrollment') ??
                  false)
          ? WorkspaceKeys.of(this).account
          : null,
      installMissing: auth == null
          ? null
          : (key, missing) => installAccountVaultKeys(
              client,
              auth,
              key,
              missingVaults: missing,
              stillCurrent: loadIsCurrent,
            ),
      onListed: (listed) => rememberVaultOrganizations(listed, notify: false),
      publish: (loaded) {
        // Drop access to removed Vaults without touching encrypted rows or
        // outbox data. Selection and key publication are one synchronous step.
        WorkspaceKeys.of(this).vaults.replace(loaded.keys, loaded.byVersion);
        vaultCatalog.publish(loaded);
        activeVault = loaded.select(preferredVaultId);
        defaultHomeSource();
      },
    );
    requireCurrentLoad();
    await loadShellHistorySyncPreference(isCurrent: loadIsCurrent);
    requireCurrentLoad();
    syncPasses.recordMembershipRefresh();
    if (source == null) unawaited(refreshRecoveryContextsAndUpload());
  }

  /// A private copy of this device's Vault key for [vaultId] at [keyEpoch]
  /// (lib/credential_visibility), or null unless exactly one key value is
  /// held for that epoch. The caller must zero the returned buffer.
  Uint8List? copyVaultKeyForCredentialEscrow(String vaultId, int keyEpoch) =>
      selectEscrowVaultKey(
        WorkspaceKeys.of(this).vaults.byVersion[vaultId] ?? const {},
        keyEpoch,
      );

  /// Updates only the `adminVisible` flag of the cached Vault descriptors
  /// (and of [activeVault]) from a later `GET /vaults` answer keyed by Vault
  /// ID, so badges follow mode and membership changes made elsewhere. Vaults
  /// missing from [flags] keep their flag. Notifies only when a flag changed.
  void applyCredentialVisibilityVaultFlags(Map<String, bool> flags) {
    var changed = false;
    VaultDescriptor apply(VaultDescriptor vault) {
      final flag = flags[vault.id];
      if (flag == null || flag == vault.adminVisible) return vault;
      changed = true;
      return vault.withAdminVisible(flag);
    }

    final descriptors = vaultCatalog.descriptors
        .map(apply)
        .toList(growable: false);
    final active = activeVault;
    final updatedActive = active == null ? null : apply(active);
    if (!changed) return;
    vaultCatalog.descriptors = descriptors;
    activeVault = updatedActive;
    notifyListeners();
  }

  @protected
  @override
  Future<void> buildRepository({
    bool waitForPreviousRepositoryDrain = true,
    int? expectedVaultSelectionGeneration,
  }) async {
    repositoryBuildsActive++;
    try {
      await _buildRepositoryNow(
        waitForPreviousRepositoryDrain: waitForPreviousRepositoryDrain,
        expectedVaultSelectionGeneration: expectedVaultSelectionGeneration,
      );
    } finally {
      repositoryBuildsActive--;
    }
  }

  Future<void> _buildRepositoryNow({
    bool waitForPreviousRepositoryDrain = true,
    int? expectedVaultSelectionGeneration,
  }) async {
    final buildGeneration = ++repositoryBuildGeneration;
    final buildSelectionGeneration = selectionGenerationCounter;
    final previousRepository = WorkspaceKeys.of(this).repository;
    final auth = vaultPrincipal;
    final currentIdentity = identity;
    final buildApi = api;
    final buildAuthContextGeneration = loginGeneration;
    final buildApiGeneration = serverSelectionGeneration;
    if (auth == null || currentIdentity == null) {
      throw StateError(currentL10n.signInAndUnlockTheAccount2);
    }
    if (buildApi == null) throw StateError(currentL10n.connectToTheServerFirst);
    if (auth.deviceId != currentIdentity.deviceId) {
      throw StateError(currentL10n.theSignInSessionDeviceId);
    }
    bool buildIsCurrent() =>
        !workspaceDisposed &&
        buildGeneration == repositoryBuildGeneration &&
        buildSelectionGeneration == selectionGenerationCounter &&
        buildAuthContextGeneration == loginGeneration &&
        buildApiGeneration == serverSelectionGeneration &&
        identical(api, buildApi) &&
        vaultPrincipal == auth &&
        identical(identity, currentIdentity) &&
        (expectedVaultSelectionGeneration == null ||
            expectedVaultSelectionGeneration == selectionGenerationCounter);

    final vault = activeVault;
    if (vault == null) {
      WorkspaceKeys.of(this).repository = null;
      knownHostDecisionGeneration++;
      await WorkspaceKeys.of(this).retiring.retire(previousRepository);
      return;
    }

    // Retire the currently published repository before considering its
    // replacement. Rebuilding the same Vault must wait before creating a new
    // repository so its per-repository serial queue cannot overlap the old
    // one. A different-Vault selection may publish immediately while the old
    // repository drains in the background.
    final mustWaitForPrevious =
        waitForPreviousRepositoryDrain ||
        previousRepository?.vaultId == vault.id;
    if (previousRepository?.vaultId == vault.id) {
      WorkspaceKeys.of(this).repository = null;
    }
    final previousRepositoryDrained = WorkspaceKeys.of(this).retiring
        .retire(previousRepository);
    if (identical(WorkspaceKeys.of(this).repository, previousRepository)) {
      WorkspaceKeys.of(this).repository = null;
    }
    if (mustWaitForPrevious) await previousRepositoryDrained;
    if (!buildIsCurrent()) return;

    // A Vault can be selected again while its previous repository is still
    // draining a request. Never install a second repository for that Vault
    // until every retired instance has stopped using its shared key buffers.
    await WorkspaceKeys.of(this).retiring.wait(vaultId: vault.id);
    if (!buildIsCurrent()) return;
    final info = instance ?? await buildApi.fetchInstance();
    if (!buildIsCurrent()) return;
    instance ??= info;
    final nextRepository = vaultRepository(
      vault,
      buildApi,
      auth,
      currentIdentity,
      info,
    );
    WorkspaceKeys.of(this).repository = nextRepository;
    knownHostDecisionGeneration++;
    await nextRepository.updateVaultAccess(
      canWrite: vault.canWrite,
      deletionPending: vault.status == 'deleting',
    );
  }

  @protected
  SyncRepository vaultRepository(
    VaultDescriptor vault,
    ApiClient buildApi,
    ({String accountId, String deviceId}) auth,
    DeviceIdentity currentIdentity,
    InstanceInfo info, {
    bool homeOnly = false,
  }) => SyncRepository(
    api: buildApi,
    database: database,
    crypto: crypto,
    identity: currentIdentity,
    serverSpaceId: info.serverSpaceId,
    instanceId: info.instanceId,
    trustedInstanceSigningPublicKey: info.signingPublicKey,
    accountId: auth.accountId,
    vaultId: vault.id,
    keyEpoch: vault.activeKeyEpoch,
    membershipVersion: vault.membershipVersion,
    serverGeneration: info.generation,
    vaultKey: WorkspaceKeys.of(this).vaults.active[vault.id]!,
    vaultKeysByVersion:
        WorkspaceKeys.of(this).vaults.byVersion[vault.id] ?? const {},
    knownHostDecisionLock: decisionLock,
    canWrite: vault.canWrite,
    deletionPending: vault.status == 'deleting',
    publishDeviceCapabilities: homeOnly
        ? null
        : publishClientDeviceCapabilities,
    beforeReplaceMergedOperationForTesting:
        beforeReplaceMergedOperationForE2eTesting,
    signerDirectoryCache: verifiedSignerDirectoryCache,
    signerDirectoryScope: SignerDirectoryCacheScope(
      serverBaseUrl: buildApi.baseUrl,
      serverSpaceId: info.serverSpaceId,
      instanceId: info.instanceId,
      accountId: auth.accountId,
      vaultId: vault.id,
    ),
  );
}
