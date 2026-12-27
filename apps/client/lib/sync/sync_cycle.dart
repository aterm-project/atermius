import '../api/api_client.dart';
import '../l10n/l10n.dart';
import 'sync_pass_scheduler.dart';
import 'sync_repository.dart';

/// Selection changes invalidate results. A queued switch also prevents a new
/// transfer or recovery, even while the original repository is still selected.
typedef SyncSelection = ({
  SyncRepository? repository,
  String? vaultId,
  int generation,
  int request,
});

typedef SyncAccess = ({
  bool authenticated,
  bool inWorkspace,
  bool automaticEnabled,
  bool databaseRecovery,
  bool locked,
  bool snapshotRecovery,
  bool changingMembership,
  bool refreshingMembership,
  Future<void>? refresh,
});

enum SyncRefreshAction { proceed, stop, restoreStatus }

enum SyncFailureAction { refreshMembership, missingKey, report }

/// One trigger, including any wait for an existing signed membership refresh
/// and the single replay allowed after a rejected transfer. Read live inputs
/// at each boundary. Only the initial selection and the pass itself are pinned.
class SyncCycle {
  SyncCycle({
    required this.passes,
    required this.selection,
    required this.access,
    required this.reloadMembership,
    required this.notify,
    required this.background,
    required this.suppressSuccessNotice,
  }) : automatic = passes.takeAutomatic(),
       _initialSelection = selection().generation;

  final SyncPassScheduler<SyncRepository> passes;
  final SyncSelection Function() selection;
  final SyncAccess Function() access;
  final Future<void> Function() reloadMembership;
  final void Function() notify;
  final bool background;
  final bool suppressSuccessNotice;
  final bool automatic;
  final int _initialSelection;

  bool get sameSelection => selection().generation == _initialSelection;

  bool get inWorkspace {
    final state = access();
    return state.authenticated && state.inWorkspace;
  }

  /// A wake-up during refresh must run against the rebuilt repository. The
  /// refresh may itself be replaced before its waiter resumes.
  Future<void> waitForMembership(void Function(Object) onFailure) async {
    while (access().refreshingMembership) {
      final pending = access().refresh;
      try {
        await (pending ??
            Future<void>.delayed(const Duration(milliseconds: 5)));
      } catch (error) {
        if (!sameSelection) return;
        if (!background) rethrow;
        if (inWorkspace) {
          onFailure(error);
          notify();
        }
        return;
      }
    }
    if (afterRefresh(waited: true) != SyncRefreshAction.proceed) return;
    await passes.invoke(automatic: automatic, background: background);
  }

  SyncRefreshAction afterRefresh({bool waited = false}) {
    if (!sameSelection) return SyncRefreshAction.stop;
    final state = access();
    if (!state.authenticated ||
        !state.inWorkspace ||
        state.snapshotRecovery ||
        (waited && state.changingMembership)) {
      return SyncRefreshAction.stop;
    }
    if (automatic && !state.automaticEnabled) {
      // Only the caller that published a provisional label may restore it.
      return waited || passes.syncing
          ? SyncRefreshAction.stop
          : SyncRefreshAction.restoreStatus;
    }
    return SyncRefreshAction.proceed;
  }

  /// During a switch the old repository may remain visible under the new
  /// Vault identity. Skip synchronously without joining its in-flight pass.
  SyncRepository? get selectedRepository {
    if (access().changingMembership) return null;
    final current = selection();
    final repository = current.repository;
    return repository?.vaultId == current.vaultId ? repository : null;
  }

  bool get refreshDue => inWorkspace && passes.membershipRefreshDue;

  SyncPass<SyncRepository>? begin() {
    final current = selection();
    final repository = current.repository;
    if (repository == null ||
        (automatic &&
            passes.snapshotBlocked(
              current.generation,
              repository.serverGeneration,
            ))) {
      return null;
    }
    return passes.begin(repository, current.generation, current.request);
  }

  bool isCurrent(SyncPass<SyncRepository> pass) {
    final current = selection();
    return pass.matches(current.repository, current.generation) &&
        pass.repository.vaultId == current.vaultId;
  }

  bool _sameRequest(SyncPass<SyncRepository> pass) =>
      pass.request == selection().request;

  bool shouldRecoverSnapshot(SyncPass<SyncRepository> pass, SyncResult result) {
    if (result.status != 'resnapshot_required' || !_sameRequest(pass)) {
      return false;
    }
    final state = access();
    return state.authenticated &&
        !state.databaseRecovery &&
        !state.locked &&
        !state.refreshingMembership &&
        state.refresh == null &&
        !state.changingMembership &&
        (!automatic || state.automaticEnabled);
  }

  String? successNotice(SyncResult result, int unavailable) {
    if (result.status != 'idle' || background || suppressSuccessNotice) {
      return null;
    }
    return unavailable > 0
        ? currentL10n.unavailablerecordcountEncryptedRecordSCouldNot(
            unavailable,
          )
        : currentL10n.syncCompleteReceivedcountChangesReceived(
            result.receivedCount,
          );
  }

  SyncFailureAction failureAction(Object error) {
    // Revocation and absence look identical on read routes. Recheck the
    // signed roster before retrying a rejected Vault's encrypted outbox.
    final missingKey = error is SyncControlPlaneRefreshRequiredException;
    final rejected =
        error is ApiException &&
        switch ((error.statusCode, error.code)) {
          (409, 'KEY_EPOCH_OUTDATED' || 'MEMBERSHIP_VERSION_CONFLICT') ||
          (404, 'NOT_FOUND') => true,
          _ => false,
        };
    if ((missingKey || rejected) && !passes.retryingMembership) {
      return SyncFailureAction.refreshMembership;
    }
    return missingKey ? SyncFailureAction.missingKey : SyncFailureAction.report;
  }

  Future<void> finish(
    SyncPass<SyncRepository> pass,
    Future<void> Function() refreshStatus,
  ) => passes.finish(
    pass,
    background: background,
    isCurrent: () => isCurrent(pass),
    refreshStatus: refreshStatus,
    canFollowUp: (nextAutomatic) =>
        (!nextAutomatic || access().automaticEnabled) &&
        _sameRequest(pass) &&
        inWorkspace,
    onFinished: notify,
  );

  /// Drain the rejected pass before reloading. The new repository may have a
  /// different identity, but the replay must target the rejected Vault only.
  Future<void> retry(
    SyncPass<SyncRepository> pass, {
    required void Function() markRevoked,
    required void Function() clearError,
  }) async {
    if (!isCurrent(pass) || !_sameRequest(pass)) return;
    final vaultId = pass.repository.vaultId;
    passes.retryingMembership = true;
    try {
      await reloadMembership();
      final current = selection();
      if (pass.request != current.request) return;
      if (current.vaultId != vaultId) {
        if (current.vaultId == null && _sameRequest(pass)) {
          markRevoked();
          clearError();
          notify();
        }
        return;
      }
      if (current.repository?.vaultId != vaultId) {
        markRevoked();
        notify();
        return;
      }
      if (automatic && !access().automaticEnabled) return;
      await passes.invoke(
        automatic: automatic,
        background: background,
        suppressSuccessNotice: suppressSuccessNotice,
      );
    } catch (error) {
      if (!_sameRequest(pass) || selection().vaultId != vaultId) return;
      if (!background) rethrow;
      clearError();
    } finally {
      passes.retryingMembership = false;
      final current = selection();
      if (pass.request == current.request &&
          (current.vaultId == vaultId ||
              current.repository?.vaultId == vaultId)) {
        notify();
      }
    }
  }
}
