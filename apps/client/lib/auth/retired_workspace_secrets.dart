import 'dart:typed_data';

import '../crypto/account_recovery_crypto.dart';
import '../crypto/vault_crypto.dart';

/// A detached workspace owns these buffers until all readers have released
/// them. No callbacks below reach back into the newly signed-in workspace.
class RetiredWorkspaceSecrets {
  RetiredWorkspaceSecrets({
    required Set<Uint8List> vaultKeys,
    required Uint8List? accountKey,
    required this.device,
    required this.recovery,
  }) : _keys = {...vaultKeys, ?accountKey};

  final Set<Uint8List> _keys;
  final DeviceIdentity? device;
  final RecoveryIdentity? recovery;
  bool _wiped = false;

  /// Repository drains must succeed. Network/terminal jobs need only finish.
  Future<void> releaseAfter({
    required Iterable<Future<void>> drains,
    required Iterable<Future<void>> jobs,
  }) async {
    await Future.wait<void>([
      ...drains,
      for (final job in jobs) job.then<void>((_) {}, onError: (_, _) {}),
    ]);
    wipe();
  }

  void wipe() {
    if (_wiped) return;
    _wiped = true;
    // A failed platform release must not prevent the remaining erasures.
    for (final key in _keys) {
      try {
        key.fillRange(0, key.length, 0);
      } catch (_) {}
    }
    _keys.clear();
    try {
      recovery?.dispose();
    } catch (_) {}
    try {
      device?.dispose();
    } catch (_) {}
  }
}
