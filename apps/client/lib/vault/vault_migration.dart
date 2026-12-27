import 'dart:convert';

import '../api/api_client.dart';
import '../crypto/jcs.dart';
import '../crypto/vault_crypto.dart';
import '../l10n/l10n.dart';

/// The source journal stores the exact signed request. A retry must reconcile
/// that request with the server, never generate another ID or key.
class VaultMigration {
  const VaultMigration(this.crypto);
  final VaultCrypto crypto;

  Future<({String vaultId, String payloadJson})> prepare({
    required String accountId,
    required DeviceIdentity identity,
    required String name,
  }) async {
    if (name.trim().isEmpty) {
      throw FormatException(currentL10n.enterANameForTheNew);
    }
    final material = await crypto.createInitialVault(
      accountId: accountId,
      name: name.trim(),
      identity: identity,
    );
    try {
      return (
        vaultId: material.vaultId,
        payloadJson: canonicalJson(material.payload),
      );
    } finally {
      material.vaultKey.fillRange(0, material.vaultKey.length, 0);
    }
  }

  Future<void> ensureCreated({
    required ApiClient client,
    required String vaultId,
    required String payloadJson,
    required String? Function() deviceId,
  }) async {
    final decoded = jsonDecode(payloadJson);
    if (decoded is! Map || decoded.keys.any((key) => key is! String)) {
      throw FormatException(currentL10n.theStagedVaultCreationDataHas);
    }
    final payload = Map<String, Object?>.from(decoded);
    if (payload['vault_id'] != vaultId ||
        payload['key_epoch'] != 1 ||
        payload['membership_version'] != 1 ||
        payload['name_envelope'] is! Map ||
        payload['key_envelope'] is! Map ||
        payload['membership'] is! Map) {
      throw FormatException(currentL10n.theStagedVaultCreationDataDoesnt);
    }

    var exists = await _matches(client, vaultId, payload, deviceId);
    if (!exists) {
      try {
        final response = await client.createVault(payload);
        if (response['vault_id'] != vaultId) {
          throw FormatException(
            currentL10n.theServerReturnedADifferentMigration,
          );
        }
      } on FormatException {
        rethrow;
      } on Object catch (createError, stackTrace) {
        // POST can commit even when its response is lost. Reconcile against
        // the exact signed creation material before deciding whether a retry
        // is safe. A missing Vault leaves the journal resumable; a mismatch
        // fails closed and is never overwritten.
        try {
          exists = await _matches(client, vaultId, payload, deviceId);
        } on FormatException {
          rethrow;
        } on Object {
          throw StateError(currentL10n.theVaultCreationResultCantBe);
        }
        if (!exists) Error.throwWithStackTrace(createError, stackTrace);
      }
    }

    if (!exists) {
      exists = await _matches(client, vaultId, payload, deviceId);
      if (!exists) {
        throw StateError(currentL10n.vaultCreationReturnedSuccessButThe);
      }
    }
  }

  Future<bool> _matches(
    ApiClient client,
    String vaultId,
    Map<String, Object?> payload,
    String? Function() deviceId,
  ) async {
    final listed = await client.vaults();
    final matches = listed.where((item) => item.id == vaultId).toList();
    if (matches.isEmpty) return false;
    if (matches.length != 1) {
      throw FormatException(
        currentL10n.theServerReturnedDuplicateMigrationDestination,
      );
    }
    final descriptor = matches.single;
    if (descriptor.status != 'active' ||
        descriptor.role != 'owner' ||
        !descriptor.canWrite ||
        canonicalJson(descriptor.encryptedDisplayNameEnvelope) !=
            canonicalJson(payload['name_envelope'])) {
      throw FormatException(currentL10n.aVaultWithThisIdAlready);
    }

    final expectedKey = Map<String, dynamic>.from(
      payload['key_envelope']! as Map,
    );
    final matchingKeyEnvelopes = descriptor.keyEnvelopes.where((envelope) {
      for (final field in const [
        'recipient_device_id',
        'key_epoch',
        'membership_version',
        'envelope',
        'signature',
      ]) {
        if (canonicalJson(envelope[field]) !=
            canonicalJson(expectedKey[field])) {
          return false;
        }
      }
      return true;
    });
    if (!matchingKeyEnvelopes.any(
      (envelope) => envelope['recipient_device_id'] == deviceId(),
    )) {
      throw FormatException(currentL10n.theServerVaultKeyEnvelopeDoesnt);
    }

    final membershipResponse = await client.membership(vaultId);
    final rawManifests = membershipResponse['manifests'];
    if (rawManifests is! List ||
        rawManifests.isEmpty ||
        rawManifests.first is! Map) {
      throw FormatException(currentL10n.theMigrationDestinationVaultIsMissing);
    }
    final serverMembership = Map<String, dynamic>.from(
      rawManifests.first as Map,
    );
    if (serverMembership['membership_version'] != 1) {
      throw FormatException(currentL10n.theServerMembershipChainBelongsTo);
    }
    final expectedMembership = Map<String, dynamic>.from(
      payload['membership']! as Map,
    );
    final expectedManifestBody = expectedMembership['manifest'];
    final rawServerRecord = serverMembership['manifest'];
    if (expectedManifestBody is! Map ||
        expectedManifestBody.keys.any((key) => key is! String) ||
        rawServerRecord is! Map ||
        rawServerRecord.keys.any((key) => key is! String)) {
      throw FormatException(currentL10n.theServersInitialVaultMembershipRecord);
    }
    // The membership API wraps each signed record in a page row whose
    // `manifest` field is itself the signed wrapper. Compare that complete
    // inner record with the durably staged creation material; comparing the
    // outer `manifest` map directly to the raw body rejects every new Vault.
    final expectedSignedRecord = <String, Object?>{
      'vault_id': vaultId,
      'membership_version': expectedMembership['membership_version'],
      'previous_digest': expectedMembership['previous_digest'],
      'manifest': expectedManifestBody,
      'signature': expectedMembership['signature'],
    };
    final actualSignedRecord = Map<String, Object?>.from(rawServerRecord);
    if (serverMembership['membership_version'] !=
            expectedMembership['membership_version'] ||
        serverMembership['previous_digest'] !=
            expectedMembership['previous_digest'] ||
        serverMembership['signature'] != expectedMembership['signature'] ||
        serverMembership['signer_device_id'] !=
            expectedManifestBody['signer_device_id'] ||
        canonicalJson(actualSignedRecord) !=
            canonicalJson(expectedSignedRecord)) {
      throw FormatException(currentL10n.theServerVaultMembershipChainDoesnt);
    }
    return true;
  }
}
