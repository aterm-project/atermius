import 'dart:typed_data';

import '../api/api_client.dart';
import '../crypto/vault_crypto.dart';
import '../l10n/l10n.dart';
import '../storage/offline_vault_catalog.dart';

/// Generate, submit and transfer ownership in one operation. No key escapes
/// on a failed request or a change of account, even if the write committed.
class VaultLifecycle {
  const VaultLifecycle(this.crypto);
  final VaultCrypto crypto;

  Future<({String vaultId, Object? selection})> create({
    required String name,
    required String accountId,
    required DeviceIdentity identity,
    required Future<Map<String, dynamic>> Function(Map<String, Object?>) submit,
    required void Function(bool serverCommitted) requireCurrent,
    required void Function(CachedVault vault, Uint8List key) publish,
    required Future<Object?> Function(String vaultId) select,
  }) async {
    final material = await crypto.createInitialVault(
      accountId: accountId,
      name: name.trim(),
      identity: identity,
    );
    var transferred = false;
    try {
      requireCurrent(false);
      await submit(material.payload);
      requireCurrent(true);
      final vault = initialCatalogEntry(material, accountId, identity);
      publish(vault, material.vaultKey);
      transferred = true;
      return (
        vaultId: material.vaultId,
        selection: await select(material.vaultId),
      );
    } finally {
      if (!transferred) {
        material.vaultKey.fillRange(0, material.vaultKey.length, 0);
      }
    }
  }

  static CachedVault initialCatalogEntry(
    InitialVaultMaterial material,
    String accountId,
    DeviceIdentity currentIdentity,
  ) {
    final payload = material.payload;
    final descriptor = VaultDescriptor(
      id: material.vaultId,
      role: 'owner',
      activeKeyEpoch: '1',
      membershipVersion: '1',
      encryptedDisplayNameEnvelope: Map<String, dynamic>.from(
        payload['name_envelope'] as Map,
      ),
      keyEnvelopes: [Map<String, dynamic>.from(payload['key_envelope'] as Map)],
    );
    return CachedVault(
      descriptor,
      [
        {
          'device_id': currentIdentity.deviceId,
          'user_id': accountId,
          'signing_public_key': encodeBase64Url(
            currentIdentity.signing.publicKey,
          ),
        },
      ],
      [
        {
          ...Map<String, dynamic>.from(payload['membership'] as Map),
          'signer_device_id': currentIdentity.deviceId,
        },
      ],
    );
  }

  /// Refresh access flags only. An unverified remote descriptor must never
  /// replace the signed local name, epoch, membership or key envelopes.
  static List<VaultDescriptor> mergeLifecycle(
    Iterable<VaultDescriptor> currentDescriptors,
    Iterable<VaultDescriptor> remoteVaults,
  ) {
    final remoteById = {for (final vault in remoteVaults) vault.id: vault};
    final updated = <VaultDescriptor>[];
    for (final local in currentDescriptors) {
      final remote = remoteById[local.id];
      updated.add(
        remote == null
            ? VaultDescriptor(
                id: local.id,
                role: local.role,
                activeKeyEpoch: local.activeKeyEpoch,
                membershipVersion: local.membershipVersion,
                encryptedDisplayNameEnvelope:
                    local.encryptedDisplayNameEnvelope,
                keyEnvelopes: local.keyEnvelopes,
                status: 'unavailable',
                canCancel: false,
                canWrite: false,
              )
            : local.withLifecycleFrom(remote),
      );
    }
    return updated;
  }

  static ({VaultDescriptor vault, String username}) validateDeletion({
    required VaultDescriptor? vault,
    required bool cancel,
    required String username,
    required String password,
    required String? accountId,
    required bool Function(String)? isCurrentAccountName,
  }) {
    if (vault == null) {
      throw StateError(currentL10n.theVaultOnThisDeviceCouldnt);
    }
    if (vault.role != 'owner') {
      throw StateError(currentL10n.onlyTheVaultOwnerCanManage);
    }
    if (cancel) {
      if (vault.status != 'deleting' || !vault.canCancel) {
        throw StateError(currentL10n.thisVaultHasNoDeletionSchedule);
      }
    } else if (vault.status != 'active' || !vault.canWrite) {
      throw StateError(currentL10n.thisVaultIsntCurrentlyInAn);
    }
    final normalizedUsername = username.trim().toLowerCase();
    if (normalizedUsername.isEmpty || password.isEmpty) {
      throw FormatException(currentL10n.enterTheCurrentAccountNameAnd);
    }
    if (isCurrentAccountName != null &&
        !isCurrentAccountName(normalizedUsername)) {
      throw FormatException(currentL10n.theReVerifiedAccountMustMatch);
    }
    if (accountId == null) {
      throw StateError(currentL10n.theCurrentAccountIdentityIsUnavailable);
    }
    if (password.length < 12) {
      throw FormatException(currentL10n.theMasterPasswordMustBeAt3);
    }

    return (vault: vault, username: normalizedUsername);
  }

  Future<VaultDescriptor> changeDeletion({
    required ApiClient client,
    required VaultDescriptor vault,
    required bool cancel,
    required String password,
    required Future<Map<String, dynamic>> Function() preloginAccount,
    required String Function() accountId,
    required void Function() onSubmit,
  }) async {
    Uint8List? verifier;
    try {
      final prelogin = await preloginAccount();
      if (prelogin['account_id'] != accountId()) {
        throw FormatException(currentL10n.thisAccountNameDoesntMatchThe);
      }
      final params = KdfParameters.fromJson(
        Map<String, dynamic>.from(prelogin['kdf'] as Map),
      );
      verifier = await crypto.deriveLoginVerifier(password, params);
      final body = <String, Object?>{
        'login_verifier': encodeBase64Url(verifier),
      };
      onSubmit();
      final response = cancel
          ? await client.cancelVaultDeletion(vault.id, body)
          : await client.deleteVault(vault.id, body);
      return validateResponse(vault, response, cancel: cancel);
    } finally {
      verifier?.fillRange(0, verifier.length, 0);
    }
  }

  static VaultDescriptor validateResponse(
    VaultDescriptor vault,
    Map<String, dynamic> response, {
    required bool cancel,
  }) {
    final updated = vault.withLifecycleResponse(response);
    if (updated.role != 'owner') {
      throw FormatException(currentL10n.theVaultOwnerStateReturnedBy);
    }
    if (cancel) {
      if (updated.status != 'active' ||
          !updated.canWrite ||
          updated.requestedAt != null ||
          updated.purgeAfter != null) {
        throw FormatException(currentL10n.theRevocationStateReturnedByThe);
      }
    } else {
      if (updated.status != 'deleting' ||
          updated.canWrite ||
          !updated.canCancel ||
          !_validRfc3339(updated.requestedAt) ||
          !_validRfc3339(updated.purgeAfter)) {
        throw FormatException(currentL10n.theServerDidntReturnAValid);
      }
    }
    return updated;
  }

  static bool _validRfc3339(String? value) =>
      value != null && DateTime.tryParse(value)?.isUtc == true;
}
