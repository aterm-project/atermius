import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../../../api/api_client.dart';
import '../../../controller/workspace_types.dart';
import '../../../vault/vault_hydrator.dart';
import '../records/record_contracts.dart';
import '../session/session_contracts.dart';
import '../workspace_context.dart';
import '../workspace_support.dart';
import 'home_directory.dart' show HomeRecordsHold;
import 'workspace_keys.dart';

/// Reconciles updated membership without discarding newer selections.
mixin MembershipRefresh on WorkspaceContext
    implements SessionRemoval, VaultDeviceRefresh {
  @protected
  Future<void>? get recoverySyncFuture;
  @protected
  void clearVaultWorkspaceProjection({bool preserveSyncStatus = false});
  Future<void> loadAudit({bool reset = false});
  @protected
  void resetAuditState();
  @protected
  HomeRecordsHold? holdHomeRecords();
  @protected
  void releaseHomeRecords([HomeRecordsHold? hold]);

  @protected
  Future<void> reloadVaultsForMembershipHint() async {
    if (workspaceDisposed) return;
    // Member rotation performs its own direct reload after commit. A wrapper
    // refresh during the operation could read one side of the signed control
    // plane before commit and the other side after commit.
    if (vaultMembershipBusy || vaultMembershipChangeActive) return;
    final pending = membershipRefreshFuture;
    if (pending != null) return pending;
    final reload = reloadVaultsForMembershipHintInternal();
    membershipRefreshFuture = reload;
    membershipRefreshActive = true;
    knownHostDecisionGeneration++;
    notifyListeners();
    try {
      await reload;
    } finally {
      if (identical(membershipRefreshFuture, reload)) {
        membershipRefreshFuture = null;
      }
      membershipRefreshActive = false;
      syncPasses.cancelFollowUp();
      if (!workspaceDisposed) notifyListeners();
    }
  }

  @protected
  Future<void> reloadVaultsForMembershipHintInternal() async {
    traceTeamLifecycle('reload.wait.start');
    await _waitForSyncAndRecovery();
    traceTeamLifecycle('reload.wait.done');
    await waitForArchiveOperations();
    final auth = session;
    if (auth == null) return;
    final previousIdentity = identity;
    final previousApi = api;
    final previousBase = api?.baseUrl;
    final previousUsername = signedInUsername;
    final previousAuthContextGeneration = loginGeneration;
    final expectedLoadGeneration = vaultLoadGeneration + 1;
    bool loadScopeIsCurrent() =>
        !workspaceDisposed &&
        vaultLoadGeneration == expectedLoadGeneration &&
        loginGeneration == previousAuthContextGeneration &&
        session?.accountId == auth.accountId &&
        session?.deviceId == auth.deviceId &&
        identical(identity, previousIdentity) &&
        identical(api, previousApi);
    final previousActive = activeVault;
    final previousVaultKeys = Map<String, Uint8List>.from(
      WorkspaceKeys.of(this).vaults.active,
    );
    final previousEpochKeys = <String, Map<String, Uint8List>>{
      for (final entry in WorkspaceKeys.of(this).vaults.byVersion.entries)
        entry.key: Map<String, Uint8List>.from(entry.value),
    };
    try {
      traceTeamLifecycle('reload.load.start');
      // The selected Vault stays selected while the list loads. Without the
      // preference the load selected the first listed Vault until this
      // method put the previous one back, and everything that follows the
      // selection (open tabs' splits, file tabs, a reconnect finishing
      // meanwhile) saw a Vault change in between.
      await loadVaults(auth, preferredVaultId: previousActive?.id);
      traceTeamLifecycle('reload.load.done');
      if (!loadScopeIsCurrent()) return;
    } on VaultLoadSuperseded {
      traceTeamLifecycle('reload.load.superseded');
      return;
    } on ApiException {
      traceTeamLifecycle('reload.load.api_error');
      if (!loadScopeIsCurrent()) return;
      rethrow;
    } on ApiTransportException {
      traceTeamLifecycle('reload.load.transport_error');
      if (!loadScopeIsCurrent()) return;
      rethrow;
    } on SyncReadTransportUnavailableException {
      traceTeamLifecycle('reload.load.offline_error');
      if (!loadScopeIsCurrent()) return;
      rethrow;
    } on http.ClientException {
      traceTeamLifecycle('reload.load.transport_error');
      if (!loadScopeIsCurrent()) return;
      rethrow;
    } on TimeoutException {
      traceTeamLifecycle('reload.load.timeout');
      if (!loadScopeIsCurrent()) return;
      rethrow;
    } catch (error) {
      traceTeamLifecycle('reload.load.trust_error', error);
      if (!loadScopeIsCurrent()) return;
      // A malformed membership chain or no remaining accessible Vault is a
      // trust-boundary failure. Lock this client instead of continuing with
      // stale permissions or stale decryption keys.
      final cleared = await clearLocalAuthenticatedState(
        expectedSession: auth,
        expectedApi: previousApi,
        expectedBase: previousBase,
        expectedUsername: previousUsername,
      );
      if (!cleared) return;
      rethrow;
    }

    final retained = vaultCatalog.reconcileSelection(previousActive);
    if (retained != null) activeVault = retained;

    traceTeamLifecycle('reload.repository.start');
    await buildRepository();
    traceTeamLifecycle('reload.repository.done');
    final recoveryRefresh = recoverySyncFuture;
    if (recoveryRefresh != null) {
      traceTeamLifecycle('reload.recovery.start');
      await recoveryRefresh;
      traceTeamLifecycle('reload.recovery.done');
    }
    final heldBuffers = <Uint8List>{
      ...WorkspaceKeys.of(this).vaults.active.values,
      for (final versions in WorkspaceKeys.of(this).vaults.byVersion.values)
        ...versions.values,
    };
    final oldBuffers = <Uint8List>{
      ...previousVaultKeys.values,
      for (final versions in previousEpochKeys.values) ...versions.values,
    };
    for (final key in oldBuffers) {
      if (!heldBuffers.contains(key)) key.fillRange(0, key.length, 0);
    }
    WorkspaceKeys.of(this).repository
        ?.authorizeStaleOutboxRewrapAfterMembershipRefresh();
    final stagedWorkspace = workspacePanes.capture();
    // The projection reset drops the selected host; the reload below brings
    // the same Vault's records back, so the selection follows the host id.
    final selectedHostIdBeforeRefresh = selectedHost?.id;
    // Home keeps its cards until the same Vault's records are back.
    final hold = activeVault?.id == previousActive?.id
        ? holdHomeRecords()
        : null;
    clearVaultWorkspaceProjection(preserveSyncStatus: true);
    if (activeVault == null) {
      unawaited(cacheOfflineHosts());
    } else {
      traceTeamLifecycle('reload.records.start');
      try {
        await reloadRecords();
      } finally {
        if (hold != null) releaseHomeRecords(hold);
      }
      traceTeamLifecycle('reload.records.done');
      if (selectedHost == null &&
          selectedHostIdBeforeRefresh != null &&
          previousActive != null &&
          activeVault?.id == previousActive.id) {
        selectedHost = hosts
            .where((host) => host.id == selectedHostIdBeforeRefresh)
            .firstOrNull;
      }
      workspacePanes.restore(stagedWorkspace, previousActive?.id);
      traceTeamLifecycle('reload.status.start');
      await refreshSyncStatus(keepStatus: syncStatus == 'syncing');
      traceTeamLifecycle('reload.status.done');
    }
    resetAuditState();
    if (page == WorkspacePage.audit) await loadAudit();
    if (page == WorkspacePage.devices && activeVault != null) {
      // Membership reload replaces the active Vault projection and clears
      // its device roster. Keep the Devices page's Vault-scoped readiness
      // view current after the replacement has finished.
      await refreshVaultDeviceRows(background: true);
    }
  }

  Future<void> _waitForSyncAndRecovery() async {
    while (true) {
      final recovery = snapshotRecoveryFuture;
      if (recovery != null) {
        await recovery;
        continue;
      }
      if (syncing) {
        final currentSync = syncPasses.activeCompletion;
        if (currentSync != null) {
          await currentSync;
        } else {
          await Future<void>.delayed(const Duration(milliseconds: 1));
        }
        continue;
      }
      // A Vault switch releases the controller's selected-sync gate before
      // the old repository's network operation necessarily finishes. Key
      // replacement and account cleanup must also wait for those retired
      // operations, which still hold references to the source key buffers.
      await WorkspaceKeys.of(this).retiring.wait();
      if (!syncing && WorkspaceKeys.of(this).retiring.isEmpty) return;
    }
  }
}
