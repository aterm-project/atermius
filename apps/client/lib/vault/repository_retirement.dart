import 'dart:async';

import '../sync/sync_repository.dart';

/// Tracks readers of old key generations, including repositories detached
/// by Vault switching before the current lock/logout started.
class RepositoryRetirement {
  RepositoryRetirement(this.onDrained);

  final void Function(String vaultId) onDrained;
  final _drains = Map<SyncRepository, Future<void>>.identity();

  bool get isEmpty => _drains.isEmpty;
  Iterable<Future<void>> get pending => _drains.values;

  Future<void> retire(SyncRepository? repository) {
    if (repository == null) return Future<void>.value();
    final existing = _drains[repository];
    if (existing != null) return existing;
    final drain = Future.sync(repository.retireAndWaitForKeyOperations);
    _drains[repository] = drain;
    // A failed drain is retained. No later consumer can conclude the old
    // repository has stopped reading keys until it has proven it.
    unawaited(
      drain.then<void>((_) {
        _drains.remove(repository);
        onDrained(repository.vaultId);
      }, onError: (_, _) {}),
    );
    return drain;
  }

  Future<void> wait({String? vaultId}) async {
    while (true) {
      final current = _drains.entries
          .where((entry) => vaultId == null || entry.key.vaultId == vaultId)
          .map((entry) => entry.value)
          .toList(growable: false);
      if (current.isEmpty) return;
      await Future.wait<void>(current);
    }
  }
}
