import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../controller/workspace_types.dart';
import '../../../domain/host_credential.dart';
import '../../../domain/host_references.dart' as host_graph;
import '../../../domain/models.dart';
import '../../../l10n/l10n.dart';
import '../../../records/record_write_store.dart';
import '../../../records/reference_writer.dart';
import '../../../sync/sync_repository.dart';
import '../../../workspace/workspace_layouts.dart';
import '../vault/workspace_keys.dart';
import '../workspace_context.dart';

/// Serialized writes for groups, credentials, snippets and their references.
mixin ReferenceEdits on WorkspaceContext {
  Future<void> Function({required String recordId, required String operation})?
  get beforeVaultReferenceWriteForTesting;
  @protected
  WorkspaceLayouts get workspaceLayouts;
  Future<void> waitForMembershipRefresh();

  Future<void> _groupMutationTail = Future<void>.value();

  @protected
  void requireRecordWriteScope(Object scope) {
    if (!identical(WorkspaceKeys.of(this).repository, scope) ||
        activeVault?.canWrite != true ||
        activeVault?.status != 'active') {
      throw StateError(currentL10n.theWorkspaceWasSwitchedTryAgain);
    }
  }

  @protected
  void refreshTabsForHost(String hostId) {
    final stored = hosts
        .where((candidate) => candidate.id == hostId)
        .firstOrNull;
    if (stored == null) throw StateError(currentL10n.theHostCouldntBeReadBack);
    for (final tab in terminalTabs) {
      final held = tab.host;
      if (held?.id != hostId) continue;
      // Each tab keeps the protocol it connected with.
      final view = stored.tryForProtocol(held!.protocol);
      if (view != null) tab.host = view;
    }
    notifyListeners();
  }

  @protected
  ReferenceWriter referenceWriter(
    String vaultId,
    SyncRepository repository, {
    bool Function()? isCurrentContext,
  }) => ReferenceWriter(
    RecordWriteStore(repository),
    isCurrent: () =>
        activeVault?.id == vaultId &&
        identical(WorkspaceKeys.of(this).repository, repository) &&
        (isCurrentContext == null || isCurrentContext()),
    revisionOf: (id) => revisionIds[id],
    requireWritable: () => assertEditsAllowed(requireWritableVault: true),
    beforeWrite: beforeVaultReferenceWriteForTesting,
  );

  Future<void> saveCredential(CredentialRecord credential) async {
    assertEditsAllowed(requireWritableVault: true);
    final targetVaultId = activeVault?.id;
    if (targetVaultId == null) throw StateError(currentL10n.chooseAVaultFirst);
    final repository = requireRepository();
    final revision = await referenceWriter(
      targetVaultId,
      repository,
    ).saveCredential(credential);
    if (activeVault?.id != targetVaultId) return;
    if (!identical(WorkspaceKeys.of(this).repository, repository)) {
      await reloadRecords();
      return;
    }
    // A stale async Vault load must not clear this newly saved Credential.
    recordsLoadGeneration++;
    revisionIds[credential.id] = revision;
    final index = credentials.indexWhere((item) => item.id == credential.id);
    if (index < 0) {
      credentials.add(credential);
    } else {
      credentials[index] = credential;
    }
    showNotice(currentL10n.sshCredentialSavedEncryptedPlaintextIs);
    automaticSync.scheduleEdit();
    try {
      await refreshSyncStatus();
    } catch (_) {
      // A status projection failure cannot roll back this encrypted write.
      showNotice(currentL10n.theSshCredentialWasSavedEncrypted);
    }
    if (activeVault?.id == targetVaultId &&
        identical(WorkspaceKeys.of(this).repository, repository)) {
      notifyListeners();
    }
  }

  Future<void> saveGroup(
    GroupRecord group, {
    bool Function()? isCurrentContext,
  }) => serializeGroupMutation(
    () => _saveGroupLocked(group, isCurrentContext: isCurrentContext),
  );

  /// Creates a NEW Group only while [scope] is still the open repository
  /// (checked inside the mutation queue and after the write); returns the
  /// created revision, read inside the queue.
  Future<String> createGroupInScope(
    GroupRecord group, {
    required Object scope,
  }) => serializeGroupMutation(() async {
    requireRecordWriteScope(scope);
    if (revisionIds.containsKey(group.id) ||
        groups.any((candidate) => candidate.id == group.id)) {
      throw FormatException(currentL10n.thisHostChangedAfterThePreview);
    }
    await _saveGroupLocked(
      group,
      isCurrentContext: () =>
          identical(WorkspaceKeys.of(this).repository, scope),
    );
    requireRecordWriteScope(scope);
    final revision = revisionIds[group.id];
    if (revision == null) {
      throw StateError(currentL10n.theWorkspaceWasSwitchedTryAgain);
    }
    return revision;
  });

  /// Body of [saveGroup]; callers must already hold the mutation queue.
  Future<void> _saveGroupLocked(
    GroupRecord group, {
    bool Function()? isCurrentContext,
  }) async {
    if (isCurrentContext != null && !isCurrentContext()) {
      throw StateError(currentL10n.theWorkspaceWasSwitchedTryAgain);
    }
    assertEditsAllowed(requireWritableVault: true);
    if (activeVault?.canWrite != true || activeVault?.status != 'active') {
      throw StateError(currentL10n.theCurrentVaultIsReadOnly2);
    }
    final targetVaultId = activeVault?.id;
    if (targetVaultId == null) throw StateError(currentL10n.chooseAVaultFirst);
    final repository = requireRepository();
    final writer = referenceWriter(
      targetVaultId,
      repository,
      isCurrentContext: isCurrentContext,
    );
    final (:normalized, :revision) = await writer.saveGroup(group);
    // A durable write belongs to the repository it started in.
    if (activeVault?.id != targetVaultId ||
        !identical(WorkspaceKeys.of(this).repository, repository)) {
      return;
    }
    revisionIds[group.id] = revision;
    final index = groups.indexWhere((item) => item.id == group.id);
    if (index < 0) {
      groups.add(normalized);
    } else {
      groups[index] = normalized;
    }
    rebuildHostGroupReferenceIssues();
    showNotice(currentL10n.groupSavedEncryptedWaitingToSync);
    automaticSync.scheduleEdit();
    try {
      await refreshSyncStatus();
    } catch (_) {
      // saveRecord has already committed the encrypted envelope and outbox
      // operation. A derived status refresh must not turn that durable write
      // into an apparent failure that invites a duplicate retry.
      showNotice(currentL10n.theGroupWasSavedEncryptedAnd);
    }
    if (activeVault?.id != targetVaultId ||
        !identical(WorkspaceKeys.of(this).repository, repository)) {
      return;
    }
    notifyListeners();
  }

  /// Validates a Server Vault Group against the decrypted records currently
  /// loaded for this Vault. The opaque server cannot enforce graph rules.
  String? validateGroup(GroupRecord group) => host_graph.validateGroup(
    group,
    groups: groups,
    credentialIds: credentials.map((credential) => credential.id).toSet(),
  );

  /// Identifies parent links that became invalid after independently synced
  /// Group revisions were combined from multiple devices.
  List<GroupRecord> get groupsNeedingParentRepair => List.unmodifiable(
    groups.where((group) {
      final parentId = group.parentId;
      return parentId != null &&
          _groupParentValidationError(groupId: group.id, parentId: parentId) !=
              null;
    }),
  );

  /// Resolves an explicit Host override first, then the nearest Group default.
  /// Missing IDs and broken parent chains remain visible for repair; they do
  /// not silently fall through to a more distant credential.
  HostCredentialResolution resolveHostCredential({
    required String? groupId,
    required String? hostCredentialId,
    HostRecord? host,
  }) {
    if (host?.login != null) {
      if (workspaceDisposed ||
          workspaceLocked ||
          vaultLoadsBlocked ||
          stage != ClientStage.workspace ||
          activeVault == null ||
          // A protocol view carries that protocol's own login.
          !hosts.any(
            (current) =>
                current.id == host!.id &&
                current.endpointFor(host.protocol)?.login == host.login,
          )) {
        throw StateError(currentL10n.unlockTheWorkspaceThatContainsThe);
      }
      final issue = host!.validate();
      if (issue != null) throw FormatException(issue);
      return HostCredentialResolution(
        source: HostCredentialSource.hostOverride,
        credentialId: host.id,
        credential: host.login!.forHost(host),
      );
    }
    return resolveCredentialReference(
      hostCredentialId: hostCredentialId,
      groupId: groupId,
      groups: groups,
      credentials: credentials,
    );
  }

  /// Whether [parentId] can be selected without creating an invalid chain.
  bool canUseGroupAsParent({
    required String groupId,
    required String parentId,
  }) =>
      _groupParentValidationError(groupId: groupId, parentId: parentId) == null;

  String? _groupParentValidationError({
    required String groupId,
    required String? parentId,
  }) => host_graph.groupParentIssue(
    groupId: groupId,
    parentId: parentId,
    groups: groups,
  );

  Future<void> saveSnippet(SnippetRecord snippet) async {
    assertEditsAllowed(requireWritableVault: true);
    final targetVaultId = activeVault?.id;
    if (targetVaultId == null) throw StateError(currentL10n.chooseAVaultFirst);
    final repository = requireRepository();
    final revision = await referenceWriter(
      targetVaultId,
      repository,
    ).saveSnippet(snippet);
    if (activeVault?.id != targetVaultId ||
        !identical(WorkspaceKeys.of(this).repository, repository)) {
      return;
    }
    revisionIds[snippet.id] = revision;
    final index = snippets.indexWhere((item) => item.id == snippet.id);
    if (index < 0) {
      snippets.add(snippet);
    } else {
      snippets[index] = snippet;
    }
    await refreshSyncStatus();
    automaticSync.scheduleEdit();
    notifyListeners();
  }

  /// Saves the tab order using stable Host IDs and the active pane only.
  Future<void> saveCurrentWorkspace(String name) async {
    final tabs = terminalTabs;
    await workspaceLayouts.saveCurrent(name, [
      for (final tab in tabs) tab.host?.id,
    ], tabs.indexWhere((tab) => tab.id == activeTerminalTabId));
  }

  Future<void> deleteHost(HostRecord host) => serializeGroupMutation(() async {
    assertEditsAllowed(requireWritableVault: true);
    final dependants = hosts
        .where(
          (candidate) =>
              candidate.id != host.id && candidate.jumpHostId == host.id,
        )
        .length;
    if (dependants > 0) {
      throw FormatException(currentL10n.thisHostIsStillUsedAs(dependants));
    }
    await _deleteRecord(host.id, RecordKind.host);
  });

  Future<void> deleteCredential(CredentialRecord item) =>
      serializeGroupMutation(() async {
        assertEditsAllowed(requireWritableVault: true);
        final targetVaultId = activeVault?.id;
        if (targetVaultId == null) {
          throw StateError(currentL10n.chooseAVaultFirst);
        }
        final repository = requireRepository();
        await referenceWriter(
          targetVaultId,
          repository,
        ).deleteCredential(item.id);
        await projectDeletedRecord(
          item.id,
          RecordKind.credential,
          targetVaultId,
          repository,
        );
      });

  Future<void> deleteSnippet(SnippetRecord item) =>
      _deleteRecord(item.id, RecordKind.snippet);

  Future<void> deleteGroup(GroupRecord item) =>
      serializeGroupMutation(() async {
        assertEditsAllowed(requireWritableVault: true);
        if (activeVault?.canWrite != true || activeVault?.status != 'active') {
          throw StateError(currentL10n.theCurrentVaultIsReadOnly3);
        }
        final targetVaultId = activeVault?.id;
        if (targetVaultId == null) {
          throw StateError(currentL10n.chooseAVaultFirst);
        }
        final repository = requireRepository();
        await referenceWriter(targetVaultId, repository).deleteGroup(item.id);
        if (activeVault?.id != targetVaultId ||
            !identical(WorkspaceKeys.of(this).repository, repository)) {
          return;
        }
        revisionIds.remove(item.id);
        groups.removeWhere((group) => group.id == item.id);
        rebuildHostGroupReferenceIssues();
        showNotice(currentL10n.theGroupDeletionWasSavedEncrypted2);
        automaticSync.scheduleEdit();
        try {
          await refreshSyncStatus();
        } catch (_) {
          showNotice(currentL10n.theGroupDeletionWasSavedEncrypted);
        }
        if (activeVault?.id != targetVaultId ||
            !identical(WorkspaceKeys.of(this).repository, repository)) {
          return;
        }
        notifyListeners();
      });

  /// Runs relationship-changing writes in order within this controller.
  /// The opaque server still cannot enforce these graph rules across devices.
  @protected
  Future<T> serializeGroupMutation<T>(Future<T> Function() action) {
    // A same-Vault membership reload may replace the repository. The
    // selected Vault, login and lock lifetime still have to be the same.
    final current = pinWorkspaceScope();
    void requireCurrent() {
      if (!current()) {
        throw StateError(currentL10n.theWorkspaceWasSwitchedTryAgain);
      }
    }

    final previous = _groupMutationTail;
    final completion = Completer<void>();
    _groupMutationTail = completion.future;
    return () async {
      try {
        await previous;
        requireCurrent();
        if (membershipRefreshActive) {
          await membershipRefreshSettled();
          requireCurrent();
        }
        return await action();
      } finally {
        completion.complete();
      }
    }();
  }

  /// The Vault list is read again every now and then, which takes seconds on
  /// a slow network. A change made meanwhile waits for it instead of being
  /// refused, unless the refresh took the selected Vault away. With
  /// [andSync] it also waits for the pass that is running.
  @protected
  Future<void> membershipRefreshSettled({bool andSync = false}) async {
    final auth = authScopeToken;
    final vaultId = activeVault?.id;
    while (true) {
      try {
        await waitForMembershipRefresh();
      } catch (_) {
        // Whoever started the refresh reports its failure.
      }
      final sync = andSync && syncing ? syncPasses.activeCompletion : null;
      if (sync == null) break;
      await sync;
    }
    if (authScopeToken != auth || activeVault?.id != vaultId) {
      throw StateError(currentL10n.theWorkspaceChanged);
    }
  }

  Future<void> _deleteRecord(String id, RecordKind kind) async {
    assertEditsAllowed(requireWritableVault: true);
    final targetVaultId = activeVault?.id;
    if (targetVaultId == null) throw StateError(currentL10n.chooseAVaultFirst);
    final repository = requireRepository();
    await RecordWriteStore(repository)
        .delete(id, kind, baseRevisionId: revisionIds[id]);
    await projectDeletedRecord(id, kind, targetVaultId, repository);
  }

  @protected
  Future<void> projectDeletedRecord(
    String id,
    RecordKind kind,
    String targetVaultId,
    SyncRepository repository,
  ) async {
    if (activeVault?.id != targetVaultId) return;
    if (!identical(WorkspaceKeys.of(this).repository, repository)) {
      await reloadRecords();
      return;
    }
    // Prevent an in-flight pre-delete snapshot from restoring the removed row.
    recordsLoadGeneration++;
    revisionIds.remove(id);
    hosts.removeWhere((item) => item.id == id);
    if (kind == RecordKind.host) unawaited(cacheOfflineHosts());
    rebuildJumpHostRouteIssues();
    credentials.removeWhere((item) => item.id == id);
    groups.removeWhere((item) => item.id == id);
    rebuildHostGroupReferenceIssues();
    snippets.removeWhere((item) => item.id == id);
    savedWorkspaces.removeWhere((item) => item.id == id);
    workspacePanes.forget(id);
    showNotice(currentL10n.theDeletionWasSavedAsAn);
    automaticSync.scheduleEdit();
    try {
      await refreshSyncStatus();
    } catch (_) {
      showNotice(currentL10n.theDeletionTombstoneWasSavedEncrypted);
    }
    if (activeVault?.id == targetVaultId &&
        identical(WorkspaceKeys.of(this).repository, repository)) {
      notifyListeners();
    }
  }
}
