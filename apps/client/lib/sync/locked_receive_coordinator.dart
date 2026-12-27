import 'dart:async';

import '../api/api_client.dart';
import 'locked_sync_receiver.dart';

/// Owns the locked inbox receiver and its drain barrier. A superseded logout
/// must not enable receives while a later logout or lock is still stopping.
class LockedReceiveCoordinator {
  LockedSyncReceiver? receiver;
  Completer<void>? _completion;
  int _generation = 0;
  bool _stopping = false;
  bool unlocking = false;
  int receivedCount = 0;

  int get generation => _generation;

  int stop() {
    _stopping = true;
    return ++_generation;
  }

  void resumeIfCurrent(int generation) {
    if (_generation == generation) _stopping = false;
  }

  void resumeSession() {
    ++_generation;
    _stopping = false;
  }

  Future<void> drain() async {
    while (true) {
      final completion = _completion;
      if (completion == null) return;
      await completion.future;
    }
  }

  Future<void> receive({
    required bool background,
    required bool Function() isLocked,
    required LockedSyncReceiver? Function(LockedSyncReceiver?) resolve,
    required void Function() onNoVault,
    required void Function() onStart,
    required void Function() onReady,
    required void Function(Object) onFailure,
    required void Function() onFinish,
  }) async {
    if (!isLocked() || _completion != null || _stopping || unlocking) return;
    final active = resolve(receiver);
    if (active == null) {
      onNoVault();
      return;
    }
    receiver = active;
    final completion = Completer<void>();
    _completion = completion;
    bool current() => isLocked() && identical(receiver, active);
    onStart();
    try {
      receivedCount = await active.receive();
      if (current()) onReady();
    } catch (error) {
      if (current()) onFailure(error);
      if (!background) rethrow;
    } finally {
      _completion = null;
      completion.complete();
      onFinish();
    }
  }

  static String failureStatus(Object error, String Function(Object) fallback) {
    if (error is LockedSyncGenerationChangedException) return 'unlock_required';
    if (error is! ApiException) return fallback(error);
    return switch (error.code) {
      'CURSOR_EXPIRED' || 'SERVER_GENERATION_CHANGED' => 'unlock_required',
      'DEVICE_REVOKED' || 'VAULT_ACCESS_REVOKED' => 'revoked',
      'AUTH_REQUIRED' => 'auth_required',
      _ => error.isRetryable ? 'retry_wait' : error.code.toLowerCase(),
    };
  }
}
