import 'dart:async';

/// Each invocation owns its own waiter. Replacing the selected repository
/// detaches the old pass without completing it or allowing it to release a
/// newer pass, even if the same Vault is selected again.
class SyncPass<R extends Object> {
  SyncPass._(this.repository, this.selection, this.request);

  final R repository;
  final int selection;
  final int request;
  final _completion = Completer<void>();
  bool? _automaticFollowUp;

  bool matches(R? current, int generation) =>
      selection == generation && identical(repository, current);
}

typedef Synchronize = Future<void> Function({
  required bool background,
  required bool suppressSuccessNotice,
});

/// Serializes content transfers and their status refresh. The controller
/// retains ownership of the repository, Vault selection and presentation.
class SyncPassScheduler<R extends Object> {
  SyncPassScheduler({required this.synchronize, DateTime Function()? now})
    : _now = now ?? DateTime.now;

  final Synchronize synchronize;
  final DateTime Function() _now;
  DateTime? _lastRefresh;
  SyncPass<R>? _active;
  bool _nextAutomatic = false;
  bool syncing = false;
  bool retryingMembership = false;
  (int, String)? _blockedSnapshot;

  /// A snapshot that failed verification needs an explicit retry. Do not
  /// suppress automatic work for a different selection or server generation.
  void blockAutomaticSnapshot(int selection, String generation) {
    _blockedSnapshot = (selection, generation);
  }

  void clearSnapshotBlock() => _blockedSnapshot = null;

  bool snapshotBlocked(int selection, String generation) =>
      _blockedSnapshot == (selection, generation);

  Future<void>? get activeCompletion => _active?._completion.future;

  void recordMembershipRefresh() => _lastRefresh = _now();

  bool get membershipRefreshDue {
    final last = _lastRefresh;
    if (last == null) return false;
    final now = _now();
    return now.isBefore(last) ||
        now.difference(last) >= const Duration(seconds: 45);
  }

  // Keep the public synchronize signature overridable. Only the synchronous
  // entry to this invocation may consume the marker, even on an early throw.
  Future<void> invoke({
    required bool automatic,
    required bool background,
    bool suppressSuccessNotice = false,
  }) {
    _nextAutomatic = automatic;
    try {
      return synchronize(
        background: background,
        suppressSuccessNotice: suppressSuccessNotice,
      );
    } finally {
      _nextAutomatic = false;
    }
  }

  bool takeAutomatic() {
    final automatic = _nextAutomatic;
    _nextAutomatic = false;
    return automatic;
  }

  void cancelFollowUp() => _active?._automaticFollowUp = null;

  void detach() {
    _active = null;
  }

  /// Returns null when the caller may proceed immediately. An explicit
  /// request always survives a later opt-out, regardless of arrival order.
  Future<void>? join(R repository, int selection, {required bool automatic}) {
    if (!syncing) return null;
    final active = _active;
    if (active == null || !active.matches(repository, selection)) {
      detach();
      syncing = false;
      return null;
    }
    active._automaticFollowUp =
        automatic && (active._automaticFollowUp ?? true);
    return _waitForPasses(active);
  }

  Future<void> _waitForPasses(SyncPass<R> pass) async {
    while (true) {
      await pass._completion.future;
      final next = _active;
      if (next == null || identical(next, pass)) return;
      pass = next;
    }
  }

  SyncPass<R> begin(R repository, int selection, int request) {
    syncing = true;
    return _active = SyncPass._(repository, selection, request);
  }

  /// A migration needs a fresh verified pull for its exact target, even
  /// when unrelated outbox entries or conflicts remain. [readTarget] throws
  /// if the selected Vault or its repository no longer matches the target.
  Future<bool> refreshMigrationTarget(
    ({R repository, int revision, bool needsSnapshot}) Function() readTarget,
  ) async {
    final start = readTarget();
    final active = activeCompletion;
    if (syncing && active != null) {
      await active.timeout(const Duration(seconds: 30));
    }
    readTarget();
    await synchronize(background: true, suppressSuccessNotice: false);
    final foreground = activeCompletion;
    if (syncing && foreground != null) {
      await foreground.timeout(const Duration(seconds: 30));
    }
    final current = readTarget();
    // A replacement repository starts its own revision sequence at zero.
    final previous = identical(start.repository, current.repository)
        ? start.revision
        : 0;
    return !current.needsSnapshot && current.revision > previous;
  }

  /// Keep the completion pending through status refresh and the serialized
  /// follow-up. A retired pass may only finish its own waiter.
  Future<void> finish(
    SyncPass<R> pass, {
    required bool background,
    required bool Function() isCurrent,
    required Future<void> Function() refreshStatus,
    required bool Function(bool automatic) canFollowUp,
    required void Function() onFinished,
  }) async {
    var publish = false;
    try {
      if (!identical(_active, pass) || !isCurrent()) return;
      try {
        await refreshStatus();
      } catch (_) {
        if (!background && identical(_active, pass)) rethrow;
      } finally {
        if (identical(_active, pass) && isCurrent()) {
          final automatic = pass._automaticFollowUp;
          syncing = false;
          detach();
          if (automatic != null && canFollowUp(automatic)) {
            try {
              await invoke(automatic: automatic, background: true);
            } catch (_) {
              // The background pass reports its own retry state.
            }
          }
          publish = true;
        }
      }
    } finally {
      if (identical(_active, pass)) {
        syncing = false;
        detach();
      }
      pass._completion.complete();
      if (publish && isCurrent()) onFinished();
    }
  }
}
