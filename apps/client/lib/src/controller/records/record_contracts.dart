import 'package:flutter/foundation.dart';

/// Orders operations that depend on other records in the current Vault.
abstract interface class RecordMutationQueue {
  @protected
  Future<T> serializeGroupMutation<T>(Future<T> Function() action);
}

/// Refreshes per-Vault device rows without replacing the account directory.
abstract interface class VaultDeviceRefresh {
  Future<void> refreshVaultDeviceRows({
    String? vaultId,
    bool background = false,
    bool recoverCurrentDevice = false,
  });
}
