import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../controller/workspace_types.dart';
import '../../../l10n/l10n.dart';
import '../../../ssh/ssh_keepalive_policy.dart';
import '../../../ssh/ssh_service.dart';
import '../../../storage/database_quarantine.dart';
import '../../../sync/locked_receive_coordinator.dart';
import '../../../sync/locked_sync_receiver.dart';
import '../../../sync/sync_cycle.dart';
import '../../../sync/sync_now.dart';
import '../session/session_contracts.dart';
import '../vault/workspace_keys.dart';
import '../workspace_context.dart';

/// Runs a sync pass and applies its result only to the captured workspace.
mixin Synchronization on WorkspaceContext implements RestoreSession {
  @protected
  Future<void> reloadVaultsForMembershipHint();
  @protected
  Future<void> startSnapshotRecovery({required bool duringSync});
  @protected
  Future<void> loadConflictSummaries();
  Future<void> refreshVaultLifecycle();
  @protected
  LockedSyncReceiver? createLockedSyncReceiver();
  bool get automaticSyncActive;
  @protected
  SyncNowCoordinator get syncNowCoordinator;

  @protected
  Future<void> receiveWhileLocked({required bool background}) async {
    if (!authenticated) return;
    return lockedReceive.receive(
      background: background,
      isLocked: () => workspaceLocked,
      resolve: (receiver) {
        if (receiver != null &&
            receiver.vaultId == activeVault?.id &&
            receiver.serverGeneration == instance?.generation &&
            identical(receiver.api, api)) {
          return receiver;
        }
        return createLockedSyncReceiver();
      },
      onNoVault: () {
        syncStatus = 'locked_no_vault';
        notifyListeners();
      },
      onStart: () {
        syncing = true;
        syncStatus = 'locked_receiving';
        errorMessage = null;
        notifyListeners();
      },
      onReady: () {
        offlineScope = null;
        syncStatus = 'locked_ready';
        syncNowCoordinator.recordServerResult();
      },
      onFailure: (error) {
        syncStatus = LockedReceiveCoordinator.failureStatus(
          error,
          syncFailureStatus,
        );
        if (syncStatus == 'unlock_required') automaticSync.stop();
        errorMessage = error is LockedSyncGenerationChangedException
            ? currentL10n.theServerSyncGenerationChangedUnlock
            : background
            ? null
            : friendlyError(error);
      },
      onFinish: () {
        syncing = false;
        if (workspaceLocked) notifyListeners();
      },
    );
  }

  @override
  Future<void> synchronize({
    bool background = false,
    bool suppressSuccessNotice = false,
  }) async {
    final cycle = SyncCycle(
      passes: syncPasses,
      selection: () => (
        repository: WorkspaceKeys.of(this).repository,
        vaultId: activeVault?.id,
        generation: selectionGenerationCounter,
        request: selectionRequestGeneration,
      ),
      access: () => (
        authenticated: authenticated,
        inWorkspace: stage == ClientStage.workspace,
        automaticEnabled: automaticSyncActive,
        databaseRecovery: databaseRecoveryRequired,
        locked: workspaceLocked,
        snapshotRecovery: snapshotRecoveryActive,
        changingMembership: vaultMembershipChangeActive,
        refreshingMembership: membershipRefreshActive,
        refresh: membershipRefreshFuture,
      ),
      reloadMembership: reloadVaultsForMembershipHint,
      notify: notifyListeners,
      background: background,
      suppressSuccessNotice: suppressSuccessNotice,
    );
    if (databaseRecoveryRequired) {
      syncPasses.cancelFollowUp();
      errorMessage = const DatabaseRecoveryRequiredException().toString();
      notifyListeners();
      return;
    }
    if (syncStatus == 'snapshot_too_large') {
      if (!background) {
        errorMessage = currentL10n.errorSnapshotTooLarge;
        notifyListeners();
      }
      return;
    }
    if (snapshotRecoveryActive) return;
    if (workspaceLocked) {
      await receiveWhileLocked(background: background);
      return;
    }
    if (membershipRefreshActive) {
      return cycle.waitForMembership((error) {
        syncStatus = syncFailureStatus(error);
      });
    }
    final selected = cycle.selectedRepository;
    if (selected == null) return;
    final joined = syncPasses.join(
      selected,
      selectionGenerationCounter,
      automatic: cycle.automatic,
    );
    if (joined != null) {
      await joined;
      return;
    }
    // A retiring Vault must not delay the selected Vault's transfer.
    if (cycle.refreshDue && WorkspaceKeys.of(this).retiring.isEmpty) {
      final previous = syncStatus;
      syncStatus = 'syncing';
      errorMessage = null;
      notifyListeners();
      try {
        // The signed refresh waits for active content transfers to drain.
        await reloadVaultsForMembershipHint();
      } catch (error) {
        if (!cycle.sameSelection) return;
        if (cycle.inWorkspace) {
          syncStatus = syncFailureStatus(error);
          errorMessage = background ? null : friendlyError(error);
          notifyListeners();
        }
        if (!background) rethrow;
        return;
      }
      final action = cycle.afterRefresh();
      if (action != SyncRefreshAction.proceed) {
        if (action == SyncRefreshAction.restoreStatus &&
            syncStatus == 'syncing') {
          syncStatus = previous;
          notifyListeners();
        }
        return;
      }
    }
    final pass = cycle.begin();
    if (pass == null) return;
    syncStatus = 'syncing';
    errorMessage = null;
    var retry = false;
    notifyListeners();
    try {
      final result = await pass.repository.synchronize();
      if (!cycle.isCurrent(pass)) return;
      offlineScope = null;
      syncNowCoordinator.recordServerResult();
      if (cycle.shouldRecoverSnapshot(pass, result)) {
        await startSnapshotRecovery(duringSync: true);
        return;
      }
      syncStatus = result.status;
      if (result.status != 'resnapshot_required') {
        syncPasses.clearSnapshotBlock();
      }
      pendingCount = result.pendingCount;
      receivedCount = result.receivedCount;
      conflictCount = result.conflictCount;
      await reloadRecords();
      if (!cycle.isCurrent(pass)) return;
      await loadConflictSummaries();
      if (!cycle.isCurrent(pass)) return;
      if (result.status == 'deletion_pending') {
        try {
          await refreshVaultLifecycle();
        } catch (_) {
          // Keep the non-retry deletion state if the refresh fails.
        }
        if (!cycle.isCurrent(pass)) return;
      }
      final notice = cycle.successNotice(result, unavailableRecordCount);
      if (notice != null) showNotice(notice);
    } catch (error) {
      if (!cycle.isCurrent(pass)) return;
      switch (cycle.failureAction(error)) {
        case SyncFailureAction.refreshMembership:
          retry = true;
          syncStatus = 'epoch_update_required';
          errorMessage = null;
        case SyncFailureAction.missingKey:
          syncStatus = 'epoch_update_required';
          errorMessage = background
              ? null
              : currentL10n.theVaultKeyStateStillCant;
        case SyncFailureAction.report:
          syncStatus = syncFailureStatus(error);
          errorMessage = background ? null : friendlyError(error);
          if (!background) rethrow;
      }
    } finally {
      await cycle.finish(pass, () => refreshSyncStatus(keepStatus: true));
    }
    if (retry) {
      return cycle.retry(
        pass,
        markRevoked: () => syncStatus = 'revoked',
        clearError: () => errorMessage = null,
      );
    }
  }

  /// Migration checks each staged receipt separately. Require a fresh server
  /// view here so a stale checkpoint cannot certify the target after a reset.
  Future<void> synchronizeMigrationTarget(String targetVaultId) async {
    final verified = await syncPasses.refreshMigrationTarget(() {
      final repository = WorkspaceKeys.of(this).repository;
      if (activeVault?.id != targetVaultId ||
          repository == null ||
          repository.vaultId != targetVaultId) {
        throw StateError(currentL10n.theSyncVaultWasSwitchedMigration);
      }
      return (
        repository: repository,
        revision: repository.verifiedServerViewRevision,
        needsSnapshot:
            snapshotRecoveryActive ||
            syncStatus == 'resnapshot_required' ||
            syncStatus == 'snapshot_too_large',
      );
    });
    if (!verified) {
      throw StateError(currentL10n.theDestinationVaultsCurrentServerState);
    }
  }

  Future<void> onForegroundResumed() async {
    if (waitingForSessionRestore) {
      await restoreLastServer();
      return;
    }
    await automaticSync.foregroundResumed();
    await mobilePush.restore();
    if (SshKeepaliveController.instance.policy.probeOnResume) {
      unawaited(probeConnectedSshSessions());
    }
  }

  /// 对当前所有在线 SSH 标签并行发起即时探活，快速识别休眠/切网后的半开僵尸链路。
  Future<void> probeConnectedSshSessions({
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final probes = <Future<void>>[];
    for (final tab in terminalTabs) {
      final connection = tab.connection;
      if (connection == null || tab.state != 'connected') continue;
      probes.add(
        probeSshConnectionLiveness(
          connection,
          timeout: timeout,
        ).then<void>((_) {}).catchError((Object _) {}),
      );
    }
    if (probes.isEmpty) return;
    await Future.wait<void>(probes);
  }
}
