import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../api/api_client.dart';
import '../../../l10n/l10n.dart';
import '../../../storage/client_database.dart';
import '../vault/workspace_keys.dart';
import '../workspace_context.dart';

/// Recovers an expired cursor from a snapshot, preserving newer local changes.
mixin SnapshotRecovery on WorkspaceContext {
  Future<void> recoverFromSnapshot() =>
      startSnapshotRecovery(duringSync: false);

  @protected
  Future<void> startSnapshotRecovery({required bool duringSync}) {
    final existing = snapshotRecoveryFuture;
    if (existing != null) return existing;
    final membershipRefresh = membershipRefreshFuture;
    if (membershipRefresh != null) {
      final scope = syncNowScope();
      final selectionRequest = selectionRequestGeneration;
      return membershipRefresh.then((_) async {
        if (!workspaceDisposed &&
            scope == syncNowScope() &&
            selectionRequest == selectionRequestGeneration) {
          await startSnapshotRecovery(duringSync: duringSync);
        }
      });
    }
    final recovery = _recoverFromSnapshot(duringSync: duringSync);
    snapshotRecoveryFuture = recovery;
    return recovery.whenComplete(() {
      if (identical(snapshotRecoveryFuture, recovery)) {
        snapshotRecoveryFuture = null;
      }
    });
  }

  void _adoptRecoveredGeneration(String generation) {
    final current = instance;
    if (current == null || current.generation == generation) return;
    instance = InstanceInfo(
      instanceId: current.instanceId,
      serverSpaceId: current.serverSpaceId,
      generation: generation,
      protocolVersion: current.protocolVersion,
      setupRequired: current.setupRequired,
      capabilities: current.capabilities,
      restoreRetentionDays: current.restoreRetentionDays,
      limits: current.limits,
      signingPublicKey: current.signingPublicKey,
      signingKeyTransitions: current.signingKeyTransitions,
      credentialVisibilityDefault: current.credentialVisibilityDefault,
    );
  }

  Future<void> _recoverFromSnapshot({required bool duringSync}) async {
    final repository = WorkspaceKeys.of(this).repository;
    if (repository == null ||
        repository.vaultId != activeVault?.id ||
        workspaceLocked ||
        databaseRecoveryRequired ||
        vaultMembershipBusy ||
        vaultMembershipChangeActive) {
      errorMessage = currentL10n.unlockTheVaultFirst2;
      notifyListeners();
      return;
    }
    final selectionGeneration = selectionGenerationCounter;
    final authGeneration = loginGeneration;
    bool scopeIsCurrent() =>
        !workspaceDisposed &&
        identical(WorkspaceKeys.of(this).repository, repository) &&
        selectionGeneration == selectionGenerationCounter &&
        authGeneration == loginGeneration;
    final requiredForSync =
        duringSync ||
        const {
          'resnapshot_required',
          'snapshot_too_large',
          'redaction_restore_conflict',
        }.contains(syncStatus);
    // A sync pass already owns the gate. Restarting its coordinator here
    // would queue another pass immediately, including after a failed rebuild.
    if (!duringSync) automaticSync.stop();
    snapshotRecoveryActive = true;
    knownHostDecisionGeneration++;
    syncStatus = 'snapshot_recovering';
    errorMessage = null;
    notifyListeners();
    try {
      final result = await repository.recoverFromSnapshot(
        requiredForSync: requiredForSync,
      );
      if (!scopeIsCurrent()) return;
      final recoveredGeneration = result.serverGeneration;
      if (recoveredGeneration != null) {
        _adoptRecoveredGeneration(recoveredGeneration);
      }
      syncPasses.clearSnapshotBlock();
      offlineScope = null;
      syncStatus = result.status;
      pendingCount = result.pendingCount;
      receivedCount = result.receivedCount;
      conflictCount = result.conflictCount;
      await reloadRecords();
      if (!scopeIsCurrent()) return;
      await refreshSyncStatus(keepStatus: true);
      if (!duringSync && scopeIsCurrent()) {
        showNotice(
          unavailableRecordCount > 0
              ? currentL10n.unavailablerecordcountEncryptedRecordSCouldNot(
                  unavailableRecordCount,
                )
              : result.status == 'idle'
              ? currentL10n.snapshotRestoreCompleteReceivedcountRecordsVerified(
                  result.receivedCount,
                )
              : currentL10n.theSnapshotWasRestoredSafelySome,
        );
      }
    } catch (error) {
      if (!scopeIsCurrent()) return;
      if (repository.lastRecoveryCommitted) {
        // A later push or catch-up error does not undo the installed
        // checkpoint. A rebuilt repository must use its verified generation.
        _adoptRecoveredGeneration(repository.serverGeneration);
      }
      final retryable = error is ApiException && error.isRetryable;
      if (error is SnapshotRedactionResurrectionException) {
        syncStatus = 'redaction_restore_conflict';
      } else if (error is SnapshotBootstrapLimitException) {
        syncStatus = requiredForSync ? 'snapshot_too_large' : 'retry_wait';
      } else {
        syncStatus = switch (error) {
          ApiException(statusCode: 401) => 'auth_required',
          ApiException(code: 'DEVICE_REVOKED' || 'VAULT_ACCESS_REVOKED') =>
            'revoked',
          ApiException(code: 'VAULT_DELETION_PENDING') => 'deletion_pending',
          _ when isConnectionFailure(error) => syncFailureStatus(error),
          _
              when retryable ||
                  repository.lastRecoveryCommitted ||
                  !requiredForSync =>
            'retry_wait',
          _ => 'resnapshot_required',
        };
      }
      if (syncStatus == 'resnapshot_required' ||
          syncStatus == 'redaction_restore_conflict') {
        // Leave deliberate retries available without repeatedly downloading
        // a snapshot that this Vault could not verify or activate.
        syncPasses.blockAutomaticSnapshot(
          selectionGeneration,
          repository.serverGeneration,
        );
      }
      errorMessage = duringSync ? null : friendlyError(error);
      try {
        await refreshSyncStatus(keepStatus: true);
      } catch (_) {
        // The primary verification/network error remains visible.
      }
    } finally {
      snapshotRecoveryActive = false;
      if (scopeIsCurrent()) {
        if (syncStatus == 'snapshot_too_large' ||
            syncStatus == 'redaction_restore_conflict') {
          automaticSync.stop();
        } else if (!duringSync) {
          automaticSync.start();
        }
        notifyListeners();
      }
    }
  }
}
