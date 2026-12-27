import '../domain/workspace_layout.dart';
import '../l10n/l10n.dart';
import 'workspace_catalog.dart';

/// Captured synchronously after checking edit permissions. The repository can
/// be replaced while its encrypted write is being committed to the outbox.
typedef WorkspaceWriteTarget = ({
  Future<Map<String, Object?>> Function({
    required String recordId,
    required Map<String, Object?> plaintext,
    required String? baseRevisionId,
    required String operation,
  })
  saveRecord,
  bool Function() isCurrent,
  String? baseRevisionId,
});

class WorkspaceLayouts {
  WorkspaceLayouts({
    required this.catalog,
    required this.beginWrite,
    required this.applyRevision,
    required this.reloadRecords,
    required this.scheduleSync,
    required this.refreshSyncStatus,
    required this.notice,
    required this.changed,
  });

  final WorkspaceCatalog catalog;
  final WorkspaceWriteTarget Function(String id) beginWrite;
  final void Function(String id, String? revision) applyRevision;
  final Future<void> Function() reloadRecords;
  final void Function() scheduleSync;
  final Future<void> Function() refreshSyncStatus;
  final void Function(String) notice;
  final void Function() changed;

  /// Capture host identities in tab order. Runtime tab IDs never reach storage.
  Future<void> saveCurrent(
    String name,
    List<String?> tabHosts,
    int activeIndex,
  ) async {
    if (tabHosts.isEmpty) {
      throw StateError(currentL10n.openAtLeastOneTerminalTab);
    }
    final hostIds = <String>[];
    for (final id in tabHosts) {
      if (id == null || catalog.host(id) == null) {
        throw StateError(currentL10n.aHostReferencedByTheTerminal);
      }
      hostIds.add(id);
    }
    await save(
      WorkspaceRecord.fromHostIds(
        name: name,
        hostIds: hostIds,
        activeIndex: activeIndex < 0 ? 0 : activeIndex,
      ),
    );
  }

  /// Saves a disconnected two-pane split as a new encrypted Workspace.
  ///
  /// [hostIds] are ordered from the first pane to the second. The split
  /// direction and bounded divider ratio are layout intent only; this does
  /// not start SSH or Relay work.
  Future<void> saveSplitWorkspace({
    required String name,
    required List<String> hostIds,
    required WorkspaceSplitAxis axis,
    int splitRatioBasisPoints = 5000,
    int activeIndex = 0,
  }) async {
    if (hostIds.length != 2) {
      throw FormatException(currentL10n.splitWorkspacesRequireExactlyTwoHosts);
    }
    final record = WorkspaceRecord.fromSplitHostIds(
      name: name,
      hostIds: hostIds,
      axis: axis,
      splitRatioBasisPoints: splitRatioBasisPoints,
      activeIndex: activeIndex,
    );
    await save(record);
  }

  /// Saves a disconnected nested split layout to the active encrypted Vault.
  ///
  /// This records Host references and geometry only. It does not create SSH
  /// sessions or contact the Relay; each terminal pane remains explicit.
  Future<void> saveWorkspaceLayout({
    required String name,
    required WorkspaceLayoutNode layoutTree,
    required String activePaneId,
  }) async {
    final record = WorkspaceRecord.fromSplitTree(
      name: name,
      layoutTree: layoutTree,
      activePaneId: activePaneId,
    );
    for (final hostId in record.hostRefs) {
      if (catalog.host(hostId) == null) {
        throw StateError(currentL10n.nestedWorkspacesCanOnlyReferenceExisting);
      }
    }
    await save(record);
  }

  Future<void> renameWorkspace(String workspaceId, String name) async {
    final record = catalog.require(workspaceId);
    await save(record.copyWith(name: name));
  }

  Future<void> duplicateWorkspace(String workspaceId, String name) async {
    final source = catalog.require(workspaceId);
    final copy = source.duplicateWithNewIdentity(name: name);
    await save(copy, inheritedHostRefs: source.hostRefs.toSet());
  }

  Future<void> replaceWorkspaceHost(
    String workspaceId,
    String paneId,
    String replacementHostId,
  ) async {
    final record = catalog.require(workspaceId);
    if (catalog.host(replacementHostId) == null) {
      throw StateError(currentL10n.onlyExistingHostsInTheCurrent);
    }
    final index = record.panes.indexWhere((pane) => pane.paneId == paneId);
    if (index < 0) throw StateError(currentL10n.theWorkspacePaneNoLongerExists);
    final hostIds = record.hostIds.toList();
    hostIds[index] = replacementHostId;
    await save(
      record.copyWith(hostIds: hostIds, activeIndex: record.activeIndex),
    );
  }

  Future<void> removeWorkspacePane(String workspaceId, String paneId) async {
    final record = catalog.require(workspaceId);
    try {
      await save(record.withoutPane(paneId));
    } on FormatException catch (error) {
      throw StateError(error.message);
    }
  }

  Future<void> delete(String id) async {
    final target = beginWrite(id);
    await _commit(target, catalog.require(id), 'delete');
  }

  Future<void> save(
    WorkspaceRecord workspace, {
    Set<String> inheritedHostRefs = const {},
    void Function()? onLocalCommit,
  }) async {
    final target = beginWrite(workspace.id);
    final existing = catalog.find(workspace.id);
    final allowedMissing = <String>{
      ...?existing?.hostRefs,
      ...inheritedHostRefs,
    };
    for (final hostId in workspace.hostRefs) {
      if (catalog.host(hostId) == null && !allowedMissing.contains(hostId)) {
        throw StateError(currentL10n.workspacesCanOnlyAddReferencesTo);
      }
    }
    await _commit(
      target,
      workspace,
      existing == null ? 'create' : 'update',
      onLocalCommit: onLocalCommit,
    );
  }

  Future<void> _commit(
    WorkspaceWriteTarget target,
    WorkspaceRecord workspace,
    String operation, {
    void Function()? onLocalCommit,
  }) async {
    final vault = catalog.vaultId();
    if (vault == null) throw StateError(currentL10n.chooseAVaultFirst);
    final id = workspace.id;
    final deleted = operation == 'delete';
    final envelope = await target.saveRecord(
      recordId: id,
      plaintext: deleted
          ? {'id': id, 'type': 'workspace', 'deleted': true}
          : workspace.toJson(),
      baseRevisionId: target.baseRevisionId ?? workspace.revisionId,
      operation: operation,
    );
    // Mark the local commit even if the user has already switched Vaults.
    // tmux compensation must never kill a session referenced by the outbox.
    onLocalCommit?.call();
    if (catalog.vaultId() != vault) return;
    if (!target.isCurrent()) {
      await reloadRecords();
      return;
    }
    final records = catalog.records;
    if (deleted) {
      records.removeWhere((item) => item.id == id);
      applyRevision(id, null);
    } else {
      final revision =
          (envelope['header'] as Map<String, dynamic>)['revision_id'] as String;
      applyRevision(id, revision);
      final saved = workspace.copyWith(revisionId: revision);
      final index = records.indexWhere((item) => item.id == id);
      if (index < 0) {
        records.add(saved);
      } else {
        records[index] = saved;
      }
    }
    notice(
      deleted
          ? currentL10n.theWorkspaceDeletionWasSavedEncrypted
          : currentL10n.workspaceSavedEncryptedWaitingToSync,
    );
    scheduleSync();
    bool current() => catalog.vaultId() == vault && target.isCurrent();
    try {
      await refreshSyncStatus();
    } catch (_) {
      if (!current()) return;
      notice(
        deleted
            ? currentL10n.theWorkspaceDeletionWasAddedTo
            : currentL10n.theWorkspaceWasSavedEncryptedAnd,
      );
    }
    if (current()) changed();
  }
}
