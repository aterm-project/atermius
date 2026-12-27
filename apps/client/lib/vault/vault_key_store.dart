import 'dart:async';
import 'dart:typed_data';

String vaultVersionKey(String epoch, String membershipVersion) =>
    '$epoch:$membershipVersion';

typedef RepositoryKeys = ({String vaultId, Iterable<List<int>> buffers});

/// Owns live and retiring keys for one workspace. A repository can keep the
/// previous generation alive even after the next one has been published.
class VaultKeyStore {
  VaultKeyStore({
    required this.repositoryKeys,
    required this.waitForArchive,
    required this.waitForRecovery,
    required this.waitForRepositories,
  });

  final RepositoryKeys? Function() repositoryKeys;
  final Future<void> Function() waitForArchive;
  final Future<void> Function() waitForRecovery;
  final Future<void> Function(String vaultId) waitForRepositories;

  final active = <String, Uint8List>{};
  final byVersion = <String, Map<String, Uint8List>>{};
  final _pending = <String, Set<Uint8List>>{};
  final _loads = <Future<void>>{};
  final _sessionWaits = <Completer<bool>>{};

  /// A rejected refresh clears the session and must drain every load before
  /// wiping keys. Wake just the reads waiting on that refresh so they can
  /// unwind their own finally blocks and release their leases.
  Future<bool> waitForSession(Future<bool> Function() refresh) async {
    final stopped = Completer<bool>();
    _sessionWaits.add(stopped);
    try {
      return await Future.any([stopped.future, refresh()]);
    } finally {
      _sessionWaits.remove(stopped);
    }
  }

  void cancelSessionWaits() {
    for (final waiter in _sessionWaits) {
      if (!waiter.isCompleted) waiter.complete(false);
    }
  }

  Iterable<Uint8List> get _held sync* {
    yield* active.values;
    for (final keys in byVersion.values) {
      yield* keys.values;
    }
  }

  /// Detach immediately on teardown. The caller still owns the drain barriers
  /// and must wipe the returned buffers only after those barriers settle.
  Set<Uint8List> detach() {
    final keys = <Uint8List>{
      ..._held,
      for (final pending in _pending.values) ...pending,
    };
    active.clear();
    byVersion.clear();
    _pending.clear();
    return keys;
  }

  void replace(
    Map<String, Uint8List> keys,
    Map<String, Map<String, Uint8List>> versions,
  ) {
    active
      ..clear()
      ..addAll(keys);
    byVersion
      ..clear()
      ..addAll(versions);
  }

  Map<String, Set<Uint8List>> _snapshot() {
    final snapshot = <String, Set<Uint8List>>{};
    Set<Uint8List> buffers(String id) =>
        snapshot.putIfAbsent(id, () => <Uint8List>{});
    for (final entry in active.entries) {
      buffers(entry.key).add(entry.value);
    }
    for (final entry in byVersion.entries) {
      buffers(entry.key).addAll(entry.value.values);
    }
    final repository = repositoryKeys();
    if (repository != null) {
      buffers(repository.vaultId)
          .addAll(repository.buffers.whereType<Uint8List>());
    }
    for (final entry in _pending.entries) {
      buffers(entry.key).addAll(entry.value);
    }
    return snapshot;
  }

  /// Register the snapshot even on a superseded or failed load. A live
  /// repository may still own some of it and will retry on retirement.
  Future<void> trackLoad(Future<void> Function() load) {
    final previous = _snapshot();
    late final Future<void> completion;
    completion = load().whenComplete(() {
      for (final entry in previous.entries) {
        _pending
            .putIfAbsent(entry.key, () => <Uint8List>{})
            .addAll(entry.value);
        retryWipe(entry.key);
      }
      _loads.remove(completion);
    });
    _loads.add(completion);
    return completion;
  }

  Iterable<Future<void>> get loadBarriers =>
      _loads.map((future) => future.then<void>((_) {}, onError: (_, _) {}));

  Future<void> waitForLoads() async {
    while (_loads.isNotEmpty) {
      await Future.wait<void>(loadBarriers);
    }
  }

  void retryWipe(String vaultId) {
    if (_pending[vaultId]?.isEmpty ?? true) return;
    unawaited(
      _wipeAfterDrains(vaultId).catchError((Object _) {
        // Retain the buffers when a lease cannot prove it drained.
      }),
    );
  }

  Future<void> _wipeAfterDrains(String vaultId) async {
    // A second load may retire more keys while this one is waiting. Its
    // buffers need their own drain barriers, even for the same Vault.
    final pending = _pending[vaultId];
    if (pending == null || pending.isEmpty) return;
    final candidates = pending.toSet();
    await waitForArchive();
    await waitForRecovery();
    await waitForRepositories(vaultId);
    if (!identical(pending, _pending[vaultId])) return;
    final held = <Uint8List>{
      ..._held,
      ...?repositoryKeys()?.buffers.whereType<Uint8List>(),
    };
    pending.removeWhere((key) {
      if (!candidates.contains(key) || held.contains(key)) return false;
      key.fillRange(0, key.length, 0);
      return true;
    });
    if (pending.isEmpty) _pending.remove(vaultId);
  }
}
