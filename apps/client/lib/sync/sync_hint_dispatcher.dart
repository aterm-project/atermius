import 'dart:async';

import 'sync_hint_client.dart';

/// Serializes hints with invitation acceptance and defers them across a
/// membership rotation. Membership changes still require verification when
/// the device's automatic content transfer is disabled.
class SyncHintDispatcher {
  SyncHintDispatcher({
    required this.inWorkspace,
    required this.isLocked,
    required this.membershipBusy,
    required this.pendingInvitation,
    required this.requireUnlock,
    required this.reloadMembership,
    required this.restartSubscriptions,
    required this.requestSync,
    required this.onReplayError,
  });

  final bool Function() inWorkspace;
  final bool Function() isLocked;
  final bool Function() membershipBusy;
  final Future<void>? Function() pendingInvitation;
  final void Function() requireUnlock;
  final Future<void> Function() reloadMembership;
  final void Function() restartSubscriptions;
  final Future<void> Function() requestSync;
  final void Function(Object) onReplayError;

  SyncHint? _deferred;
  Future<void>? _lastReplay;
  Future<void>? get lastReplay => _lastReplay;

  Future<void> handle(SyncHint hint) async {
    if (!inWorkspace()) return;
    if (isLocked()) {
      if (hint.membershipChanged) {
        requireUnlock();
        return;
      }
      await requestSync();
      return;
    }
    await _waitForInvitation();
    if (!inWorkspace()) return;
    if (membershipBusy()) {
      final previous = _deferred;
      _deferred = previous == null ? hint : _merge(previous, hint);
      return;
    }
    if (hint.membershipChanged) {
      await reloadMembership();
      if (!inWorkspace()) return;
      restartSubscriptions();
    }
    // An invitation may have started while the membership was reloading.
    // Do not launch an old hint between selecting a Vault and its first pull.
    await _waitForInvitation();
    if (!inWorkspace()) return;
    await requestSync();
  }

  Future<void> _waitForInvitation() async {
    while (true) {
      final pending = pendingInvitation();
      if (pending == null) return;
      await pending;
    }
  }

  SyncHint _merge(SyncHint previous, SyncHint incoming) {
    final membershipChanged =
        previous.membershipChanged || incoming.membershipChanged;
    // Never narrow a global invalidation to a later Vault-specific hint.
    return SyncHint(
      vaultId: membershipChanged || previous.vaultId == null
          ? null
          : incoming.vaultId,
      membershipChanged: membershipChanged,
    );
  }

  /// Detach before publishing the end of a rotation. Observers can start a
  /// new rotation synchronously and its hints must stay in the new queue.
  SyncHint? takeDeferred() {
    final hint = _deferred;
    _deferred = null;
    return hint;
  }

  void replay(SyncHint? hint) {
    if (hint == null || !inWorkspace()) return;
    final replay = _replay(hint);
    _lastReplay = replay;
    unawaited(replay);
  }

  Future<void> _replay(SyncHint hint) async {
    try {
      await handle(hint);
    } catch (error) {
      onReplayError(error);
    }
  }
}
