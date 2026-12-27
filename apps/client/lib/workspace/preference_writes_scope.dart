import '../api/api_client.dart';
import '../domain/open_workspace_snapshot.dart';
import '../l10n/l10n.dart';
import '../sync/sync_pass_scheduler.dart';
import '../sync/sync_repository.dart';
import 'preference_state.dart';

/// A point-in-time view. Read it again after each await before publishing a
/// result. Regular preferences and repairs also pin the selection generation.
class PreferenceSelection {
  const PreferenceSelection({
    required this.vault,
    required this.repository,
    required this.generation,
    required this.open,
    required this.loadedFor,
  });

  final VaultDescriptor? vault;
  final SyncRepository? repository;
  final int generation;
  final bool open;
  final String? loadedFor;

  bool get writable => vault?.canWrite == true && vault?.status == 'active';

  bool sameVault(PreferenceSelection next) =>
      vault?.id == next.vault?.id && identical(repository, next.repository);

  bool sameOpenVault(PreferenceSelection next) => next.open && sameVault(next);

  SyncRepository get writeRepository =>
      repository ?? (throw StateError(currentL10n.unlockTheVaultFirst));

  bool sameSelection(PreferenceSelection next) =>
      generation == next.generation && sameVault(next);

  bool current(PreferenceSelection next) => next.open && sameSelection(next);

  bool canSettle(SyncRepository target) =>
      open &&
      identical(repository, target) &&
      vault?.id == target.vaultId &&
      vault?.canWrite == true;

  String? openWorkspaceId(String? accountId) {
    final id = vault?.id;
    return accountId == null || id == null
        ? null
        : openWorkspaceRecordId(accountId: accountId, vaultId: id);
  }

  SnapshotWriteTarget? snapshotTarget({
    required String? accountId,
    required Object authToken,
    required Object selectionToken,
  }) {
    final target = repository;
    if (target == null ||
        !canSettle(target) ||
        vault?.status != 'active' ||
        loadedFor != target.vaultId) {
      return null;
    }
    final id = openWorkspaceId(accountId);
    if (id == null) return null;
    return SnapshotWriteTarget._(target, id, authToken, selectionToken);
  }

  SyncRepository requireRepairRepository(WorkspaceSetting setting) {
    final target = repository;
    if (!writable ||
        target == null ||
        target.vaultId != vault?.id ||
        !target.canWrite ||
        target.deletionPending) {
      throw StateError(
        currentL10n.theCurrentVaultIsntWritableSo(setting.label),
      );
    }
    return target;
  }

  void ensureRepairCurrent(PreferenceSelection next) {
    if (!current(next) || next.repository?.vaultId != vault?.id) {
      throw StateError(currentL10n.theVaultWasSwitchedThePreference);
    }
  }
}

/// A queued browser save also expires on re-authentication or a requested
/// Vault switch, even if the same repository is still visible.
class SnapshotWriteTarget {
  const SnapshotWriteTarget._(
    this.repository,
    this.recordId,
    this._auth,
    this._selection,
  );

  final SyncRepository repository;
  final String recordId;
  final Object _auth;
  final Object _selection;

  bool matches(SnapshotWriteTarget? next) =>
      next != null &&
      identical(repository, next.repository) &&
      recordId == next.recordId &&
      _auth == next._auth &&
      _selection == next._selection;
}

/// Repair requires a newly verified server view and an empty local outbox.
/// Joining the current pass and requesting a new one are separate operations.
class PreferenceRepairSync {
  PreferenceRepairSync(this.selection, WorkspaceSetting setting)
    : repository = selection.requireRepairRepository(setting);

  final SyncRepository repository;
  final PreferenceSelection selection;

  Future<void>? pending(SyncPassScheduler<SyncRepository> passes) {
    if (!passes.syncing) return null;
    final active = passes.activeCompletion;
    if (active == null) throw StateError(currentL10n.aSyncIsStillRunningRetry);
    return active.timeout(const Duration(seconds: 30));
  }

  int begin(PreferenceSelection next, {required bool syncing}) {
    if (syncing) throw StateError(currentL10n.anotherSyncTaskIsStillRunning);
    selection.ensureRepairCurrent(next);
    return repository.verifiedServerViewRevision;
  }

  Future<void> verify(int before, {required bool idle}) async {
    if (repository.verifiedServerViewRevision <= before ||
        !idle ||
        await repository.database.countPending(
              repository.vaultId,
              instanceId: repository.instanceId,
              serverSpaceId: repository.serverSpaceId,
            ) !=
            0) {
      throw StateError(currentL10n.theVaultHasntFinishedFullySyncing);
    }
  }
}
