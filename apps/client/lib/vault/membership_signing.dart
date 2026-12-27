import 'dart:typed_data';

import '../api/api_client.dart';
import '../crypto/membership_rules.dart';
import '../crypto/vault_crypto.dart';
import '../domain/canonical_uuid.dart';
import '../l10n/l10n.dart';
import 'vault_hydrator.dart';

typedef MembershipHistory = ({
  List<VerifiedMembership> chain,
  Map<String, Map<String, dynamic>> directory,
});

int? membershipCounter(Object? value) {
  if (value is int && value > 0) return value;
  if (value is num && value.isFinite && value > 0 && value == value.round()) {
    return value.toInt();
  }
  return null;
}

/// Pinned for a single write. Never look up a new client or signing identity
/// after an await. A successful server response changes how expiry is reported.
class MembershipSigning {
  const MembershipSigning({
    required this.client,
    required this.crypto,
    required this.vault,
    required this.identity,
    required this.accountId,
    required this.requireCurrent,
  });

  final ApiClient client;
  final VaultCrypto crypto;
  final VaultDescriptor vault;
  final DeviceIdentity identity;
  final String accountId;
  final void Function(bool serverCommitted) requireCurrent;

  Future<MembershipHistory> load({bool rotating = false}) async {
    requireCurrent(false);
    final ownDevices = await client.devices();
    requireCurrent(false);
    final devices = await client.vaultDevices(vault.id);
    requireCurrent(false);
    final directory = <String, Map<String, dynamic>>{};
    final signerKeys = <String, Uint8List>{};
    for (final device in [...ownDevices, ...devices]) {
      // Rotation also uses this directory to distribute a new key.
      if (!rotating) {
        final id = device['device_id'] as String?;
        final key = device['signing_public_key'] as String?;
        if (id == null || key == null) continue;
        directory[id] = device;
        signerKeys[id] = decodeBase64Url(key);
        continue;
      }
      final deviceId = device['device_id'];
      final ownerId = device['user_id'];
      final signingText = device['signing_public_key'];
      if (deviceId is! String ||
          !isCanonicalUuid(deviceId) ||
          ownerId is! String ||
          !isCanonicalUuid(ownerId) ||
          signingText is! String) {
        throw FormatException(currentL10n.theVaultDeviceDirectoryIsMissing);
      }
      final signingKey = decodeBase64Url(signingText);
      if (signingKey.length != 32) {
        throw FormatException(
          currentL10n.theSigningPublicKeyOfDevice(deviceId),
        );
      }
      final existing = directory[deviceId];
      if (existing != null &&
          (existing['user_id'] != ownerId ||
              existing['signing_public_key'] != signingText ||
              existing['encryption_public_key'] !=
                  device['encryption_public_key'])) {
        throw FormatException(
          currentL10n.thePublicKeysForDeviceDeviceid(deviceId),
        );
      }
      directory[deviceId] = device;
      signerKeys[deviceId] = signingKey;
    }

    signerKeys[identity.deviceId] = identity.signing.publicKey;
    final membershipResponse = await client.membership(vault.id);
    requireCurrent(false);
    final rawEntries =
        (membershipResponse['manifests'] ??
                membershipResponse['memberships'] ??
                membershipResponse['entries'] ??
                membershipResponse['chain'])
            as List<dynamic>? ??
        const [];
    final entries = rawEntries
        .map((item) => Map<String, dynamic>.from(item as Map))
        .toList(growable: false);

    final currentVersion = int.tryParse(vault.membershipVersion);
    if (currentVersion == null ||
        (rotating && int.tryParse(vault.activeKeyEpoch) == null)) {
      throw FormatException(currentL10n.theVaultsCurrentEpochOrMembership);
    }
    final chain = await crypto.verifyMembershipChain(
      vaultId: vault.id,
      entries: entries,
      signerPublicKeys: signerKeys,
      expectedLatestVersion: currentVersion,
    );
    requireCurrent(false);
    validateVaultOwnerChain(
      vaultId: vault.id,
      chain: chain,
      directory: directory,
    );

    return (chain: chain, directory: directory);
  }

  /// Refuses, before anything is sent, a step this or any other client would
  /// refuse to accept.
  Map<String, Object?> sign(
    MembershipHistory history,
    Map<String, Object?> manifest,
  ) {
    requireCurrent(false);
    final chain = history.chain;
    final directory = history.directory;
    final signer = identity;
    try {
      validateMembershipChainRules(
        chain: [
          ...chain,
          VerifiedMembership(
            version: chain.last.version + 1,
            digest: '',
            signerDeviceId: signer.deviceId,
            manifest: Map<String, dynamic>.from(manifest),
          ),
        ],
        signerUserId: (deviceId) => deviceId == signer.deviceId
            ? accountId
            : directory[deviceId]?['user_id'] as String?,
      );
    } on MembershipRuleException {
      throw StateError(currentL10n.vaultManagerStepRefused);
    }
    return crypto.createMembershipGrant(
      vaultId: vault.id,
      membershipVersion: chain.last.version + 1,
      previousDigest: chain.last.digest,
      manifest: manifest,
      signer: signer,
    );
  }
}
