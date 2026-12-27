import 'package:flutter/foundation.dart';

enum SyncNowOutcome {
  /// A pass reached the server and nothing is waiting to upload.
  completed,

  /// A pass reached the server but encrypted changes are still queued.
  completedWithPending,

  /// The pass failed or could not run; see [SyncNowResult.error] and the
  /// controller's sync status. Nothing is reported as synced.
  notCompleted,

  /// No signed-in account session; sync needs an account login.
  signInRequired,

  /// The account, device or Vault changed while the action ran; its result
  /// belongs to the previous scope and is not shown.
  superseded,
}

@immutable
class SyncNowResult {
  const SyncNowResult(this.outcome, {this.error});

  final SyncNowOutcome outcome;
  final Object? error;
}

/// Immutable view of the current workspace. [scope] must change when
/// switching server, account, device, Vault or selection generation.
typedef SyncNowState = ({
  Object? scope,
  bool authenticated,
  bool locked,
  String status,
  int unavailableCount,
  int pendingCount,
});

/// A manual request can join a pass but may only report success after a
/// server result for the workspace in which the action started.
class SyncNowCoordinator {
  SyncNowCoordinator({
    required this.readState,
    required this.synchronize,
    required this.onChanged,
  });

  final SyncNowState Function() readState;
  final Future<void> Function() synchronize;
  final void Function() onChanged;
  Future<SyncNowResult>? _inFlight;
  int _completions = 0;
  bool _disposed = false;
  bool running = false;

  void recordServerResult() => _completions++;
  void dispose() => _disposed = true;

  /// Manual "Sync now". Works whether or not automatic sync is on. The result
  /// is bound to the account/device/Vault scope captured at the start; if that
  /// changes while the pass runs, the result is [SyncNowOutcome.superseded]
  /// and nothing is reported for the new scope.
  Future<SyncNowResult> syncNow() {
    final inFlight = _inFlight;
    if (inFlight != null) return inFlight;
    final run = _run();
    _inFlight = run;
    return run.whenComplete(() {
      if (identical(_inFlight, run)) _inFlight = null;
    });
  }

  Future<SyncNowResult> _run() async {
    final initial = _disposed ? null : readState();
    if (initial == null || !initial.authenticated) {
      return const SyncNowResult(SyncNowOutcome.signInRequired);
    }
    final scope = initial.scope;
    final passesBefore = _completions;
    running = true;
    onChanged();
    Object? failure;
    try {
      await synchronize();
    } on Object catch (error) {
      failure = error;
    } finally {
      running = false;
      if (!_disposed) onChanged();
    }
    final state = _disposed ? null : readState();
    if (state == null || state.scope != scope) {
      return const SyncNowResult(SyncNowOutcome.superseded);
    }
    if (!state.authenticated) {
      return const SyncNowResult(SyncNowOutcome.signInRequired);
    }
    if (failure != null) {
      return SyncNowResult(SyncNowOutcome.notCompleted, error: failure);
    }
    // synchronize() returns quietly when it cannot start (no repository yet,
    // recovery or membership change in progress, size limit). Never present
    // that as a completed sync.
    if (_completions == passesBefore) {
      return const SyncNowResult(SyncNowOutcome.notCompleted);
    }
    if (state.locked) {
      return SyncNowResult(
        state.status == 'locked_ready'
            ? SyncNowOutcome.completed
            : SyncNowOutcome.notCompleted,
      );
    }
    if (state.unavailableCount > 0) {
      return const SyncNowResult(SyncNowOutcome.notCompleted);
    }
    if (state.status == 'idle' || state.status == 'pending') {
      return SyncNowResult(
        state.pendingCount > 0
            ? SyncNowOutcome.completedWithPending
            : SyncNowOutcome.completed,
      );
    }
    return const SyncNowResult(SyncNowOutcome.notCompleted);
  }
}
