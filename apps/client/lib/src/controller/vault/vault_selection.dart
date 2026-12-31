import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../api/api_client.dart' show VaultDescriptor;
import '../../../controller/workspace_types.dart';
import '../../../l10n/l10n.dart';
import '../workspace_context.dart';
import 'home_directory.dart' show HomeRecordsHold;
import 'workspace_keys.dart';

/// Changes the selected Vault after checking for conflicting operations.
mixin VaultSelection on WorkspaceContext {
  Future<void> loadShellHistorySyncPreference({bool Function()? isCurrent});
  Future<void> waitForMembershipRefresh();
  Future<void> loadAudit({bool reset = false});
  @protected
  void resetAuditState();
  @protected
  void startSyncHints();
  @protected
  HomeRecordsHold? holdHomeVaultSwitch(VaultDescriptor? previous);
  @protected
  void releaseHomeRecords([HomeRecordsHold? hold]);

  String? get currentSyncInstanceId {
    final repository = WorkspaceKeys.of(this).repository;
    return repository?.vaultId == currentVaultId
        ? repository!.instanceId
        : null;
  }

  String? get currentSyncServerSpaceId {
    final repository = WorkspaceKeys.of(this).repository;
    return repository?.vaultId == currentVaultId
        ? repository!.serverSpaceId
        : null;
  }

  Future<void> selectVault(String vaultId) async {
    final requestGeneration = ++selectionRequestGeneration;
    bool requestIsCurrent() => requestGeneration == selectionRequestGeneration;
    void requireSwitchAllowed() {
      if (vaultMembershipBusy || vaultMembershipChangeActive) {
        throw StateError(currentL10n.youCantSwitchVaultsWhileThe);
      }
      if (snapshotRecoveryActive) {
        throw StateError(currentL10n.youCantSwitchVaultsDuringSnapshot);
      }
    }

    requireSwitchAllowed();
    do {
      if (membershipRefreshActive || membershipRefreshFuture != null) {
        await waitForMembershipRefresh();
        if (!requestIsCurrent()) return;
        requireSwitchAllowed();
      }
      if (!WorkspaceKeys.of(this).vaults.active.containsKey(vaultId)) return;
      if (activeVault?.id == vaultId &&
          WorkspaceKeys.of(this).repository?.vaultId == vaultId) {
        return;
      }

      // Keep the current projection until the old queue for this Vault has
      // drained. A rotation or refresh may have started during that wait.
      await WorkspaceKeys.of(this).retiring.wait(vaultId: vaultId);
      if (!requestIsCurrent()) return;
      requireSwitchAllowed();
    } while (membershipRefreshActive || membershipRefreshFuture != null);

    // Resolve access against the latest verified list, after all waits.
    final next = vaultCatalog.descriptors
        .where((item) => item.id == vaultId)
        .firstOrNull;
    if (next == null ||
        !WorkspaceKeys.of(this).vaults.active.containsKey(vaultId)) {
      return;
    }
    selectionGenerationCounter++;
    final selectionGeneration = selectionGenerationCounter;
    final previous = activeVault;
    activeVault = next;
    final hold = holdHomeVaultSwitch(previous);
    lastSuccessfulSyncAt = null;
    syncCheckpointServerGeneration = null;
    // The selected sync gate belongs to one repository. Let a new Vault sync
    // immediately while a retired repository finishes its own request; its
    // completion will only complete its local waiter and cannot clear this
    // new pass's state.
    syncing = false;
    syncPasses.detach();
    syncStatus = 'idle';
    errorMessage = null;
    noticeMessage = null;
    pendingCount = 0;
    receivedCount = 0;
    conflictCount = 0;
    unavailableRecordCount = 0;
    hosts.clear();
    routeIssuesByHost.clear();
    referenceIssuesByHost.clear();
    unavailableGroupIds.clear();
    credentials.clear();
    groups.clear();
    snippets.clear();
    shellHistoryRecords.clear();
    savedWorkspaces.clear();
    openWorkspaceSync.records.clear();
    vaultRecordsLoadedFor = null;
    workspacePanes.reset();
    knownHosts.clear();
    pendingKnownHostRecordIds.clear();
    preferenceState.reset();
    wallpaperRecords.clear();
    resetAuditState();
    stopVaultPresence(clearState: true);
    defaultWorkspaceAppliedForVault = false;
    notifyListeners();
    try {
      final repositoryBuild = buildRepository(
        waitForPreviousRepositoryDrain: false,
        expectedVaultSelectionGeneration: selectionGeneration,
      );
      await loadShellHistorySyncPreference();
      if (!requestIsCurrent() ||
          selectionGeneration != selectionGenerationCounter) {
        return;
      }
      await repositoryBuild;
      if (!requestIsCurrent() ||
          selectionGeneration != selectionGenerationCounter) {
        return;
      }
      await reloadRecords();
    } finally {
      releaseHomeRecords(hold);
    }
    if (!requestIsCurrent() ||
        selectionGeneration != selectionGenerationCounter) {
      return;
    }
    await refreshSyncStatus();
    if (!requestIsCurrent() ||
        selectionGeneration != selectionGenerationCounter) {
      return;
    }
    startSyncHints();
    startVaultPresence();
    if (page == WorkspacePage.audit) unawaited(loadAudit());
    notifyListeners();
  }
}
