import 'dart:typed_data';

import '../api/api_client.dart';
import '../crypto/vault_crypto.dart';
import '../l10n/l10n.dart';

/// Password sign-in on a new device found no password-wrapped vault key.
///
/// The key only reaches the server from a device that already holds it, so the
/// person has to sign in once on such a device before this one can open the
/// vault.
class PasswordVaultKeyUnavailableException implements Exception {
  const PasswordVaultKeyUnavailableException();

  @override
  String toString() => currentL10n.passwordVaultKeyNotSyncedYet;
}

Future<bool> installPasswordVaultKeys({
  required ApiClient client,
  required VaultCrypto crypto,
  required AuthSession auth,
  required Uint8List accountKey,
  required DeviceIdentity currentIdentity,
  required Set<String>? missingVaults,
  required void Function() requireCurrent,
}) async {
  final snapshot = await client.readPasswordKeyringForLogin();
  requireCurrent();
  // _loadVaults still verifies membership, signatures and the device's
  // actual key envelopes before allowing access. A new device without a
  // usable key cannot unlock through this fallback.
  if (snapshot == null) return false;
  final keys = <Map<String, Object?>>[];
  for (final raw in snapshot['keys'] as List) {
    final entry = Map<String, dynamic>.from(raw as Map);
    if (missingVaults != null && !missingVaults.contains(entry['vault_id'])) {
      continue;
    }
    if (entry['installed'] == true) continue;
    if (entry['envelope'] == null) {
      // Accounts created before the password keyring have no wrapped
      // vault key on the server until a device that already holds the key
      // signs in with this client and uploads it.
      if (missingVaults != null) continue;
      throw const PasswordVaultKeyUnavailableException();
    }
    final vaultKey = await crypto.unwrapPasswordVaultKey(
      accountKey: accountKey,
      accountId: auth.accountId,
      vaultId: entry['vault_id'] as String,
      keyEpoch: entry['key_epoch'] as int,
      envelope: Map<String, dynamic>.from(entry['envelope'] as Map),
    );
    try {
      keys.add(
        crypto.createDeviceKeyEnvelope(
          vaultId: entry['vault_id'] as String,
          vaultKey: vaultKey,
          keyEpoch: entry['key_epoch'] as int,
          membershipVersion: entry['membership_version'] as int,
          recipientDeviceId: currentIdentity.deviceId,
          recipientEncryptionPublicKey: currentIdentity.encryption.publicKey,
          signer: currentIdentity,
        ),
      );
    } finally {
      vaultKey.fillRange(0, vaultKey.length, 0);
    }
  }
  if (keys.isEmpty) return false;
  requireCurrent();
  await client.post('/api/v1/auth/password-keyring', {'keys': keys});
  return true;
}

Future<void> uploadPasswordVaultKeys({
  required ApiClient client,
  required VaultCrypto crypto,
  required AuthSession auth,
  required Uint8List accountKey,
  required Map<String, Uint8List>? Function(String vaultId) keysForVault,
  required bool Function() sessionIsCurrent,
}) async {
  final snapshot = await client.get('/api/v1/auth/password-keyring');
  final keys = <Map<String, Object?>>[];
  for (final raw in snapshot['keys'] as List) {
    final entry = Map<String, dynamic>.from(raw as Map);
    if (entry['envelope'] != null) continue;
    final vaultId = entry['vault_id'] as String;
    final epoch = entry['key_epoch'] as int;
    final versions = keysForVault(vaultId);
    if (versions == null) continue;
    final candidates = versions.entries.where(
      (e) => e.key.startsWith('$epoch:'),
    );
    if (candidates.isEmpty) continue;
    keys.add({
      'vault_id': vaultId,
      'key_epoch': epoch,
      'envelope': await crypto.wrapPasswordVaultKey(
        accountKey: accountKey,
        accountId: auth.accountId,
        vaultId: vaultId,
        keyEpoch: epoch,
        vaultKey: candidates.first.value,
      ),
    });
  }
  if (keys.isNotEmpty && sessionIsCurrent()) {
    await client.put('/api/v1/auth/password-keyring', {'keys': keys});
  }
}
