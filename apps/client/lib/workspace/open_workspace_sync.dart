import '../domain/open_workspace_snapshot.dart';
import '../domain/workspace_layout.dart';
import '../l10n/l10n.dart';
import '../sync/sync_repository.dart';

/// The caller captures the account, device, Vault and repository before
/// queuing. An old browser tab must never be saved into a new workspace.
class OpenWorkspaceSync {
  final records = <WorkspaceRecord>[];
  Future<void> _writes = Future.value();
  final _settling = Expando<Set<String>>();

  bool carries(String recordId, String? ownId) =>
      recordId == ownId || records.any((record) => record.id == recordId);

  WorkspaceRecord? _record(String id) =>
      records.where((record) => record.id == id).firstOrNull;

  OpenWorkspaceSnapshot? snapshot(String id) =>
      openWorkspaceSnapshotOf(_record(id));

  Future<bool> save({
    required SyncRepository repository,
    required String recordId,
    required OpenWorkspaceSnapshot snapshot,
    required bool Function() isCurrent,
    required void Function(String revisionId) onSaved,
  }) {
    final write = _writes
        .then((_) async {
          if (!isCurrent()) return false;
          // Each queued snapshot builds on the previous local head, including
          // an unsent revision produced by another window.
          final head = await repository.database.cachedEnvelope(
            repository.vaultId,
            recordId,
            instanceId: repository.instanceId,
            serverSpaceId: repository.serverSpaceId,
          );
          if (!isCurrent() || head?.isDeleted == true) return false;
          final record = openWorkspaceRecord(
            id: recordId,
            name: currentL10n.openTabsAutomaticWorkspaceName,
            snapshot: snapshot,
            previous: _record(recordId),
          );
          if (record == null) return false;
          final envelope = await repository.saveRecord(
            recordId: recordId,
            plaintext: record.toJson(),
            baseRevisionId: head?.revisionId,
            operation: head == null ? 'create' : 'update',
          );
          if (isCurrent()) {
            final revisionId =
                (envelope['header'] as Map)['revision_id'] as String;
            records
              ..removeWhere((item) => item.id == recordId)
              ..add(record.copyWith(revisionId: revisionId));
            onSaved(revisionId);
          }
          return true;
        })
        .catchError((Object _) => false);
    _writes = write.then<void>((_) {});
    return write;
  }

  /// Concurrent browser snapshots keep the current head. Track only the
  /// operations in progress so read-only periods and failures remain retryable.
  Future<void> settle(
    SyncRepository repository, {
    required Iterable<String> local,
    required Iterable<String> feed,
    required bool Function() isCurrent,
    required void Function() onSaved,
  }) async {
    if (!isCurrent()) return;
    final busy = _settling[repository] ??= <String>{};
    final localIds = local.where(busy.add).toList();
    final feedIds = feed.where(busy.add).toList();
    if (localIds.isEmpty && feedIds.isEmpty) return;
    var changed = false;
    try {
      for (final id in localIds) {
        if (!isCurrent()) return;
        try {
          await repository.resolveConflictBranch(
            conflictId: id,
            keepLocal: false,
          );
          changed = true;
        } on Object {
          // Reconsider it when the next conflict page arrives.
        }
      }
      for (final id in feedIds) {
        if (!isCurrent()) return;
        try {
          await repository.retainCurrentConflictHead(id);
          changed = true;
        } on Object {
          // A later refresh can retry a transient failure.
        }
      }
      if (changed && isCurrent()) onSaved();
    } finally {
      busy.removeAll(localIds);
      busy.removeAll(feedIds);
    }
  }
}
