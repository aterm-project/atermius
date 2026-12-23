// Whose key a collaboration secret may be sealed to (and whose signature a
// guest believes): a device of an account the Vault's signed membership
// history names as an active member.
import 'dart:typed_data';

import '../api/api_client.dart';
import '../crypto/membership_rules.dart';
import '../crypto/vault_crypto.dart';
import '../sync/sync_repository.dart' show validatedSignerDirectory;

class TerminalJoinUntrusted implements Exception {
  const TerminalJoinUntrusted();
}

class TrustedDevice {
  const TrustedDevice({
    required this.userId,
    required this.deviceId,
    required this.encryptionKey,
    required this.signingKey,
  });

  final String userId;
  final String deviceId;
  final Uint8List encryptionKey;
  final Uint8List signingKey;
}

/// Throws [TerminalJoinUntrusted] unless the membership chain verifies up to
/// [membershipVersion], names [userId] as an active member, and the Vault's
/// device directory holds one active, well formed [deviceId] of that account.
/// The chain names accounts, not devices: device keys come from the directory,
/// as for every other key of this app.
Future<TrustedDevice> trustedVaultDevice({
  required ApiClient api,
  required VaultCrypto crypto,
  required DeviceIdentity identity,
  required String vaultId,
  required int membershipVersion,
  required String userId,
  required String deviceId,
}) async {
  final devices = [...await api.devices(), ...await api.vaultDevices(vaultId)];
  final response = await api.membership(vaultId);
  try {
    final signers = validatedSignerDirectory(
      identity: identity,
      devices: devices,
    );
    final entries =
        (response['manifests'] ??
                response['memberships'] ??
                response['entries'] ??
                response['chain'])
            as List? ??
        const [];
    final chain = await crypto.verifyMembershipChain(
      vaultId: vaultId,
      entries: [
        for (final entry in entries) Map<String, dynamic>.from(entry as Map),
      ],
      signerPublicKeys: signers,
      expectedLatestVersion: membershipVersion,
    );
    final accounts = {
      for (final device in devices)
        if (device['device_id'] case final String id)
          id: device['user_id'] as String?,
    };
    validateMembershipChainRules(
      chain: chain,
      signerUserId: (deviceId) => accounts[deviceId],
    );
    final member = (chain.last.manifest['members'] as List).any(
      (member) =>
          member is Map &&
          member['user_id'] == userId &&
          member['state'] == 'active',
    );
    if (!member) throw const TerminalJoinUntrusted();
    for (final device in devices) {
      if (device['device_id'] != deviceId || device['user_id'] != userId) {
        continue;
      }
      if (device['status'] != 'active' ||
          (device['membership_status'] ?? 'active') != 'active') {
        continue;
      }
      final encryption = decodeBase64Url(
        device['encryption_public_key'] as String,
      );
      final signing = signers[deviceId];
      if (encryption.length != 32 || signing == null) break;
      return TrustedDevice(
        userId: userId,
        deviceId: deviceId,
        encryptionKey: encryption,
        signingKey: signing,
      );
    }
    throw const TerminalJoinUntrusted();
  } on TerminalJoinUntrusted {
    rethrow;
  } on Object {
    throw const TerminalJoinUntrusted();
  }
}
