import '../crypto/vault_crypto.dart';
import '../storage/client_database.dart';
import 'encrypted_shell_history_repository.dart';

/// The login token changes even when the same account signs in again.
/// A cached offline workspace has no signed-in account and stays memory-only.
typedef ShellHistoryScope = ({
  Object login,
  String? baseUrl,
  String? accountId,
  DeviceIdentity? identity,
});

class ShellHistoryStorage {
  const ShellHistoryStorage({
    required this.database,
    required this.crypto,
    required this.scope,
    required this.available,
  });

  final ClientDatabase database;
  final VaultCrypto crypto;
  final ShellHistoryScope Function() scope;
  final bool Function() available;

  EncryptedShellHistoryRepository? open() {
    if (!available()) return null;
    final (:baseUrl, :accountId, :identity, login: _) = scope();
    if (baseUrl == null || accountId == null || identity == null) return null;
    try {
      return EncryptedShellHistoryRepository(
        database: database,
        crypto: crypto,
        identity: identity,
        baseUrl: baseUrl,
        accountId: accountId,
      );
    } on Object {
      // A malformed or unavailable namespace must not interrupt SSH setup.
      return null;
    }
  }
}
