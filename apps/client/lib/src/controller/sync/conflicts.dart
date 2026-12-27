import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../../domain/conflict_feed.dart';
import '../../../domain/credential_conflict_merge.dart';
import '../../../domain/host_security_conflict_merge.dart';
import '../../../domain/models.dart';
import '../../../l10n/l10n.dart';
import '../../../storage/client_database.dart';
import '../../../sync/sync_repository.dart';
import '../vault/workspace_keys.dart';
import '../workspace_context.dart';

/// Loads conflict summaries and applies explicit resolution decisions.
mixin ConflictResolution on WorkspaceContext {
  @protected
  bool carriesOpenWorkspace(String id);
  @protected
  Future<void> settleOpenWorkspaceConflicts(
    SyncRepository repository, {
    required Iterable<String> local,
    required Iterable<String> feed,
  });
  String? validateHostReferences(HostRecord host);
  bool get automaticSyncActive;
  @protected
  Future<void> synchronizeAutomatically();

  /// Refreshes the active UI projection from the local database for one Vault.
  ///
  /// The Web outbox is shared by same-origin tabs through IndexedDB, so a
  /// controller's cached count may be stale even when this instance received
  /// no notification for the other tab's write.
  Future<int> refreshPendingCountForVault(String vaultId) async {
    final repository = WorkspaceKeys.of(this).repository;
    final nextPendingCount = repository?.vaultId == vaultId
        ? await database.countPending(
            vaultId,
            instanceId: repository!.instanceId,
            serverSpaceId: repository.serverSpaceId,
          )
        : 0;
    if (activeVault?.id == vaultId && pendingCount != nextPendingCount) {
      pendingCount = nextPendingCount;
      notifyListeners();
    }
    return nextPendingCount;
  }

  @override
  Future<void> refreshSyncStatus({bool keepStatus = false}) async {
    final vault = activeVault;
    if (vault == null) return;
    final vaultId = vault.id;
    final repository = WorkspaceKeys.of(this).repository;
    final nextPendingCount = repository?.vaultId == vaultId
        ? await database.countPending(
            vaultId,
            instanceId: repository!.instanceId,
            serverSpaceId: repository.serverSpaceId,
          )
        : 0;
    final everyFeedItem =
        await repository?.loadConflictFeedReviewItems() ??
        const <ConflictFeedReviewItem>[];
    final everyLocalRow = repository?.vaultId == vaultId
        ? await database.openConflicts(
            vaultId,
            instanceId: repository!.instanceId,
            serverSpaceId: repository.serverSpaceId,
          )
        : const <ConflictBranche>[];
    // Conflicting open-workspace snapshots are settled here, not by the user.
    final loadedFeedItems = everyFeedItem
        .where((item) => !carriesOpenWorkspace(item.recordId))
        .toList(growable: false);
    final localRows = everyLocalRow
        .where((item) => !carriesOpenWorkspace(item.recordId))
        .toList(growable: false);
    if (repository != null &&
        (everyLocalRow.length != localRows.length ||
            everyFeedItem.length != loadedFeedItems.length)) {
      final local = everyLocalRow
          .where((item) => carriesOpenWorkspace(item.recordId))
          .map((item) => item.conflictId)
          .toSet();
      unawaited(
        settleOpenWorkspaceConflicts(
          repository,
          local: local,
          feed: everyFeedItem
              .where(
                (item) =>
                    carriesOpenWorkspace(item.recordId) &&
                    !item.isTerminal &&
                    !local.contains(item.conflictId),
              )
              .map((item) => item.conflictId),
        ),
      );
    }
    final projection = projectConflictReviewItems(
      localOpenConflictRecords: {
        for (final item in localRows) item.conflictId: item.recordId,
      },
      feedItems: loadedFeedItems,
    );
    final nextOpenConflicts = localRows
        .where((item) => projection.localConflictIds.contains(item.conflictId))
        .map(
          (item) => {
            'conflict_id': item.conflictId,
            'record_id': item.recordId,
            'kind': item.kind,
            'created_at': item.createdAt,
            'branch_envelope': jsonDecode(item.branchEnvelopeJson),
            'remote_envelope': jsonDecode(item.remoteEnvelopeJson),
            if (item.redactionProofJson != null)
              'redaction_proof': jsonDecode(item.redactionProofJson!),
          },
        )
        .toList(growable: false);
    final checkpoint = repository?.vaultId == vaultId
        ? await database.checkpoint(
            vaultId,
            instanceId: repository!.instanceId,
            serverSpaceId: repository.serverSpaceId,
          )
        : null;
    if (activeVault?.id != vaultId ||
        !identical(repository, WorkspaceKeys.of(this).repository)) {
      return;
    }
    allFeedConflictItems = loadedFeedItems;
    feedConflictItems = projection.feedItems;
    openConflicts = nextOpenConflicts;
    pendingCount = nextPendingCount;
    conflictCount = openConflicts.length;
    lastSuccessfulSyncAt = checkpoint?.lastSuccessAt == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(
            checkpoint!.lastSuccessAt!,
            isUtc: true,
          );
    syncCheckpointServerGeneration = checkpoint?.serverGeneration;
    if (!keepStatus) {
      syncStatus =
          checkpoint?.syncStatus ?? (pendingCount > 0 ? 'pending' : 'idle');
    }
    notifyListeners();
  }

  @protected
  Future<void> loadConflictSummaries() async => refreshSyncStatus();

  Future<void> resolveConflict(
    String conflictId, {
    required bool keepLocal,
  }) async {
    assertEditsAllowed(requireWritableVault: true);
    await requireRepository().resolveConflictBranch(
      conflictId: conflictId,
      keepLocal: keepLocal,
    );
    await synchronize();
  }

  Future<bool> isPasswordCredentialMergeEligible({
    required String conflictId,
  }) async {
    if (activeVault == null || WorkspaceKeys.of(this).repository == null) {
      return false;
    }
    return WorkspaceKeys.of(this).repository!
        .isPasswordCredentialMergeEligible(conflictId: conflictId);
  }

  Future<CredentialConflictMergePreview?> loadCredentialConflictMergePreview({
    required String conflictId,
  }) async {
    if (activeVault == null || WorkspaceKeys.of(this).repository == null) {
      return null;
    }
    return WorkspaceKeys.of(this).repository!
        .loadCredentialConflictMergePreview(conflictId: conflictId);
  }

  Future<CredentialConflictMergeOutcome> mergePasswordCredentialConflict({
    required String conflictId,
    required String expectedHeadRevisionId,
    required Map<CredentialConflictMergeField, CredentialConflictMergeBranch>
    choices,
  }) async {
    assertEditsAllowed(requireWritableVault: true);
    final targetVaultId = activeVault?.id;
    if (targetVaultId == null) {
      throw StateError(currentL10n.selectAVaultBeforeResolvingThis);
    }
    final repository = requireRepository();
    final outcome = await repository.mergePasswordCredentialConflict(
      conflictId: conflictId,
      expectedHeadRevisionId: expectedHeadRevisionId,
      choices: choices,
    );
    if (activeVault?.id == targetVaultId &&
        identical(WorkspaceKeys.of(this).repository, repository)) {
      await reloadRecords();
      await refreshSyncStatus();
      if (outcome.status == CredentialConflictMergeStatus.staged) {
        automaticSync.scheduleEdit();
      }
    }
    return outcome;
  }

  Future<HostSecurityConflictMergePreview?>
  loadHostSecurityConflictMergePreview({required String conflictId}) async {
    if (activeVault == null || WorkspaceKeys.of(this).repository == null) {
      return null;
    }
    return WorkspaceKeys.of(this).repository!
        .loadHostSecurityConflictMergePreview(conflictId: conflictId);
  }

  Future<HostSecurityConflictMergeOutcome> mergeHostSecurityConflict({
    required String conflictId,
    required String expectedHeadRevisionId,
    required HostSecurityMergeBranch choice,
  }) async {
    assertEditsAllowed(requireWritableVault: true);
    final targetVaultId = activeVault?.id;
    if (targetVaultId == null) {
      throw StateError(currentL10n.selectAVaultBeforeResolvingThis2);
    }
    final repository = requireRepository();
    final outcome = await repository.mergeHostSecurityConflict(
      conflictId: conflictId,
      expectedHeadRevisionId: expectedHeadRevisionId,
      choice: choice,
      validateReferences: (candidate) {
        try {
          final host = HostRecord.fromJson(
            Map<String, dynamic>.from(candidate),
          );
          return host.validate() ?? validateHostReferences(host);
        } on Object {
          return currentL10n.theMergedHostRecordIsInvalid;
        }
      },
    );
    if (activeVault?.id == targetVaultId &&
        identical(WorkspaceKeys.of(this).repository, repository)) {
      await reloadRecords();
      await refreshSyncStatus();
    }
    // A membership/control-plane refresh can replace the repository while
    // this staged write is completing. The ciphertext is already durable in
    // the shared Vault database, so run sync against the current repository
    // whenever the user is still on that Vault. synchronize() coalesces with
    // any in-flight controller pass and retries after its post-sync refresh.
    // With automatic sync off the staged ciphertext stays in the outbox until
    // the user runs Sync now or turns automatic sync back on.
    if (activeVault?.id == targetVaultId &&
        outcome.status == HostSecurityMergeStatus.staged &&
        automaticSyncActive) {
      unawaited(synchronizeAutomatically());
    }
    return outcome;
  }

  Future<void> adoptRemoteConflict(String conflictId) async {
    assertEditsAllowed(requireWritableVault: true);
    await requireRepository().adoptRemoteConflict(conflictId);
    await synchronize();
  }

  Future<void> retainCurrentConflictHead(String conflictId) async {
    assertEditsAllowed(requireWritableVault: true);
    await requireRepository().retainCurrentConflictHead(conflictId);
    await synchronize();
  }

  Future<String> saveWorkspaceConflictBranchAsNamedCopy({
    required String conflictId,
    required String copyName,
  }) async {
    assertEditsAllowed(requireWritableVault: true);
    final targetVaultId = activeVault?.id;
    if (targetVaultId == null) throw StateError(currentL10n.chooseAVaultFirst);
    final repository = requireRepository();
    final copyId = await repository.saveWorkspaceConflictBranchAsNamedCopy(
      conflictId: conflictId,
      copyName: copyName,
    );
    if (activeVault?.id == targetVaultId &&
        identical(WorkspaceKeys.of(this).repository, repository)) {
      await reloadRecords();
      await refreshSyncStatus();
      automaticSync.scheduleEdit();
    }
    return copyId;
  }

  String labelForRecord(String id) {
    for (final host in hosts) {
      if (host.id == id) return host.name;
    }
    for (final credential in credentials) {
      if (credential.id == id) return credential.name;
    }
    for (final snippet in snippets) {
      if (snippet.id == id) return snippet.title;
    }
    for (final workspace in savedWorkspaces) {
      if (workspace.id == id) return workspace.name;
    }
    return id;
  }
}
