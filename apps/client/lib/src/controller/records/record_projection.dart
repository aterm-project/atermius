import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../controller/workspace_types.dart';
import '../../../l10n/l10n.dart';
import '../../../records/record_projection.dart';
import '../../../sync/sync_repository.dart';
import '../../../terminal/shell_history_sync.dart';
import '../vault/workspace_keys.dart';
import '../workspace_context.dart';
import '../workspace_support.dart';
import '../vault/home_directory.dart' show HomeRecordsHold;

/// Publishes a single revision-consistent view of the active Vault.
mixin RecordProjection on WorkspaceContext {
  Future<List<Map<String, dynamic>>> Function(SyncRepository repository)?
  get loadRecordsForTesting;
  String? get activeSavedWorkspaceId;
  @protected
  ShellHistorySync get shellHistorySync;
  @protected
  WorkspacePage workspacePageForPreference(String section);
  @protected
  void resetAuditState();
  @protected
  void clearVaultDeviceRows();
  @protected
  void seedServerSourceAcks();
  @protected
  void releaseHomeRecords([HomeRecordsHold? hold]);

  // Clears only the active in-memory view. Durable encrypted rows, outbox
  // operations, and conflict history stay keyed to their original Vault IDs.
  @protected
  void clearVaultWorkspaceProjection({bool preserveSyncStatus = false}) {
    final priorSyncStatus = syncStatus;
    shellHistorySync.reset();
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
    clearVaultDeviceRows();
    selectedHost = null;
    feedConflictItems = const [];
    allFeedConflictItems = const [];
    openConflicts = [];
    pendingCount = 0;
    receivedCount = 0;
    conflictCount = 0;
    unavailableRecordCount = 0;
    lastSuccessfulSyncAt = null;
    syncCheckpointServerGeneration = null;
    syncStatus = preserveSyncStatus ? priorSyncStatus : 'idle';
    resetAuditState();
  }

  @override
  Future<void> reloadRecords() async {
    final repository = WorkspaceKeys.of(this).repository;
    if (repository == null) return;
    final loadedVaultId = activeVault?.id;
    final selectionGeneration = selectionGenerationCounter;
    final loadGeneration = ++recordsLoadGeneration;
    bool isCurrentLoad() =>
        !workspaceDisposed &&
        identical(WorkspaceKeys.of(this).repository, repository) &&
        loadedVaultId == activeVault?.id &&
        selectionGeneration == selectionGenerationCounter &&
        loadGeneration == recordsLoadGeneration;

    traceTeamLifecycle('records.load.start');
    final rows =
        await (loadRecordsForTesting?.call(repository) ??
            repository.loadRecords());
    traceTeamLifecycle('records.load.done');
    if (!isCurrentLoad()) return;

    List<PendingDefaultPreferenceRepair> pendingPreferenceRepairs = const [];
    var preferenceRepairScanFailed = false;
    try {
      traceTeamLifecycle('records.preference_repairs.start');
      pendingPreferenceRepairs = await repository
          .unconfirmedPreferenceRepairs();
      traceTeamLifecycle('records.preference_repairs.done');
    } catch (_) {
      // An unreadable repair marker cannot certify that optimistic local
      // tombstones reached the server. Keep preference changes locked.
      preferenceRepairScanFailed = true;
    }
    if (!isCurrentLoad()) return;

    traceTeamLifecycle('records.pending_operations.start');
    final pendingRecordIds = (await repository.database.allPendingOperations(
      repository.vaultId,
      instanceId: repository.instanceId,
      serverSpaceId: repository.serverSpaceId,
    )).map((operation) => operation.recordId).toSet();
    traceTeamLifecycle('records.pending_operations.done');
    if (!isCurrentLoad()) return;

    final projection = VaultRecordProjection.fromRows(
      rows,
      pendingRecordIds: pendingRecordIds,
      repositoryUnavailableCount: repository.unavailableRecordIds.length,
    );
    // Existing clients and writers hold these collection references.
    void replace<T>(List<T> target, List<T> source) {
      target
        ..clear()
        ..addAll(source);
    }

    unavailableRecordCount = projection.unavailableRecordCount;
    final unavailableGroupRecordIds = projection.unavailableGroupRecordIds;
    pendingKnownHostRecordIds
      ..clear()
      ..addAll(projection.pendingKnownHostRecordIds);
    vaultRecordsLoadedFor = null;
    routeIssuesByHost.clear();
    replace(hosts, projection.hosts);
    replace(credentials, projection.credentials);
    replace(groups, projection.groups);
    replace(snippets, projection.snippets);
    replace(shellHistoryRecords, projection.shellHistoryRecords);
    replace(savedWorkspaces, projection.savedWorkspaces);
    replace(openWorkspaceSync.records, projection.openWorkspaces);
    replace(knownHosts, projection.knownHosts);
    replace(preferences, projection.preferences);
    replace(wallpaperRecords, projection.wallpaperRecords);
    preferenceError = null;
    revisionIds
      ..clear()
      ..addAll(projection.revisionIds);
    vaultRecordsLoadedFor = loadedVaultId;
    if (activeSavedWorkspaceId != null &&
        !savedWorkspaces.any((item) => item.id == activeSavedWorkspaceId)) {
      workspacePanes.forget(activeSavedWorkspaceId!);
    }
    await preferenceState.reconcile(
      markers: pendingPreferenceRepairs,
      scanFailed: preferenceRepairScanFailed,
      unsupported: projection.hasUnsupportedPreferences
          ? currentL10n.thisVaultContainsPreferencesThatThis
          : null,
      serverRevision: repository.verifiedServerViewRevision,
      isCurrent: isCurrentLoad,
      isIdle: () => syncStatus == 'idle',
      countPending: () => database.countPending(
        loadedVaultId ?? repository.vaultId,
        instanceId: repository.instanceId,
        serverSpaceId: repository.serverSpaceId,
      ),
    );
    if (!isCurrentLoad()) return;
    traceTeamLifecycle('records.preference_projection.done');
    final initialSection = preferenceState.initialSection;
    if (!defaultWorkspaceAppliedForVault &&
        stage == ClientStage.workspace &&
        initialSection != null) {
      // A newly authorized device can receive this preference on a later
      // pull. Explicit navigation takes precedence once the page is chosen.
      defaultWorkspaceAppliedForVault = true;
      page = workspacePageForPreference(initialSection);
    }
    hosts.sort(VaultRecordProjection.compareHosts);
    rebuildJumpHostRouteIssues();
    seedServerSourceAcks();
    unavailableGroupIds
      ..clear()
      ..addAll(unavailableGroupRecordIds);
    rebuildHostGroupReferenceIssues();
    credentials.sort(VaultRecordProjection.compareCredentials);
    snippets.sort(VaultRecordProjection.compareSnippets);
    savedWorkspaces.sort(VaultRecordProjection.compareWorkspaces);
    knownHosts.sort(VaultRecordProjection.compareKnownHosts);
    shellHistoryRecords.sort(VaultRecordProjection.compareHistory);
    traceTeamLifecycle('records.notify.start');
    releaseHomeRecords();
    unawaited(cacheOfflineHosts());
    notifyListeners();
    traceTeamLifecycle('records.notify.done');
  }
}
