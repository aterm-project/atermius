import 'package:flutter/foundation.dart';

import '../../../sync/sync_repository.dart';
import '../../../vault/repository_retirement.dart';
import '../../../vault/vault_key_store.dart';

/// The key material is library-private. Inheriting the workspace facade gives
/// a caller the copy-on-read API, never a getter for raw buffers or a setter
/// for a replacement key. Only key-owning features import this library.
mixin WorkspaceKeyOwner {
  bool get workspaceLocked;
  @protected
  Future<void> waitForArchiveOperations();
  @protected
  Future<void> waitForRecoveryContextRefreshes();

  late final _keys = WorkspaceKeys._(
    waitForArchive: waitForArchiveOperations,
    waitForRecovery: waitForRecoveryContextRefreshes,
  );

  /// The caller owns these copies and must wipe them. The empty version
  /// denotes the key for the active epoch.
  Map<String, Uint8List> vaultReadKeys(String vaultId) {
    if (workspaceLocked) return {};
    return _keys.copyVaultKeys(vaultId);
  }

  @protected
  void cancelVaultReads() => _keys.vaults.cancelSessionWaits();

  @protected
  Future<void> drainVaultLoads() {
    cancelVaultReads();
    return _keys.vaults.waitForLoads();
  }

  @visibleForTesting
  SyncRepository? get repositoryForTesting => _keys.repository;
}

/// This type is deliberately absent from the controller's public exports.
/// Retiring repositories may still read old buffers until their leases end.
@internal
final class WorkspaceKeys {
  WorkspaceKeys._({
    required Future<void> Function() waitForArchive,
    required Future<void> Function() waitForRecovery,
  }) {
    vaults = VaultKeyStore(
      repositoryKeys: () {
        final reader = repository;
        if (reader == null) return null;
        return (
          vaultId: reader.vaultId,
          buffers: [reader.vaultKey, ...reader.vaultKeysByVersion.values],
        );
      },
      waitForArchive: waitForArchive,
      waitForRecovery: waitForRecovery,
      waitForRepositories: (id) => retiring.wait(vaultId: id),
    );
    retiring = RepositoryRetirement(vaults.retryWipe);
  }

  static WorkspaceKeys of(WorkspaceKeyOwner owner) => owner._keys;

  late final VaultKeyStore vaults;
  late final RepositoryRetirement retiring;
  SyncRepository? repository;
  Uint8List? _account;
  Uint8List? get account => _account;

  void replaceAccount(Uint8List next) {
    final previous = _account;
    if (identical(previous, next)) return;
    previous?.fillRange(0, previous.length, 0);
    _account = next;
  }

  Uint8List? detachAccount() {
    final previous = _account;
    _account = null;
    return previous;
  }

  Future<void> retireRepository() {
    final old = repository;
    repository = null;
    return retiring.retire(old);
  }

  Map<String, Uint8List> copyVaultKeys(String vaultId) {
    final key = vaults.active[vaultId];
    if (key == null) return {};
    return {
      '': Uint8List.fromList(key),
      for (final entry in (vaults.byVersion[vaultId] ?? const {}).entries)
        entry.key: Uint8List.fromList(entry.value),
    };
  }
}
