import 'dart:typed_data';

import 'package:cryptography/cryptography.dart' as cryptography;

import '../api/api_client.dart';
import '../crypto/vault_crypto.dart';
import '../l10n/l10n.dart';
import 'membership_signing.dart';

typedef CreatedInvitation = ({
  Map<String, dynamic> result,
  VaultDescriptor updated,
  List<Map<String, Object?>> members,
});

class MembershipInvitations {
  const MembershipInvitations(this.crypto);
  final VaultCrypto crypto;

  String exportRequest(
    DeviceIdentity? currentIdentity,
    String? accountId,
    InstanceInfo? currentInstance,
  ) {
    if (currentIdentity == null ||
        accountId == null ||
        currentInstance == null) {
      throw StateError(currentL10n.unlockTheAccountBeforeExportingA);
    }
    return crypto.createVaultShareRequest(
      accountId: accountId,
      instanceId: currentInstance.instanceId,
      identity: currentIdentity,
      name: 'Atermius Web',
    );
  }

  PublicDeviceCard verifyRequest(String json, InstanceInfo? currentInstance) {
    if (currentInstance == null) {
      throw StateError(currentL10n.noServerInstanceIsConfiguredYet);
    }
    return crypto.verifyVaultShareRequest(
      json,
      expectedInstanceId: currentInstance.instanceId,
    );
  }

  static void validateRecipient(
    PublicDeviceCard recipient,
    String role,
    String? instanceId,
    bool canManage,
  ) {
    if (!const {'editor', 'viewer'}.contains(role)) {
      throw FormatException(currentL10n.theInvitationRoleCanOnlyBe);
    }
    if (!canManage) throw StateError(currentL10n.onlyTheVaultOwnerCanInvite);
    if (recipient.instanceId != instanceId) {
      throw FormatException(currentL10n.theShareRequestComesFromA);
    }
  }

  /// Older servers omitted the counter. If supplied, it must be the exact
  /// version of the manifest this device signed, without fractional rounding.
  static int invitationVersion(Map<String, dynamic> result, int expected) {
    if (!result.containsKey('membership_version')) return expected;
    if (membershipCounter(result['membership_version']) != expected) {
      throw FormatException(currentL10n.theMembershipVersionReturnedByThe);
    }
    return expected;
  }

  Future<CreatedInvitation> create({
    required MembershipSigning signing,
    required PublicDeviceCard recipient,
    required String role,
    required int expiresInSeconds,
    required String? Function() name,
    required Uint8List Function() vaultKey,
  }) async {
    final vault = signing.vault;
    final client = signing.client;
    final currentIdentity = signing.identity;
    final history = await signing.load();
    signing.requireCurrent(false);
    final latest = history.chain.last;
    final members = (latest.manifest['members'] as List)
        .map((member) => Map<String, Object?>.from(member as Map))
        .toList(growable: true);
    final currentMembers = await client.vaultMembers(vault.id);
    signing.requireCurrent(false);
    final existingRecipient = currentMembers
        .where((member) => member['user_id'] == recipient.accountId)
        .firstOrNull;
    final targetIndex = members.indexWhere(
      (member) => member['user_id'] == recipient.accountId,
    );
    if (existingRecipient?['state'] == 'active') {
      throw StateError(currentL10n.thisAccountIsAlreadyAnActive);
    }
    final encryptionFingerprint = await cryptography.Sha256().hash(
      recipient.encryptionPublicKey,
    );
    signing.requireCurrent(false);
    final targetMember = <String, Object?>{
      'user_id': recipient.accountId,
      'role': role,
      'state': 'active',
      'encryption_key_fingerprint': encodeBase64Url(
        encryptionFingerprint.bytes,
      ),
    };
    if (targetIndex >= 0) {
      members[targetIndex] = targetMember;
    } else {
      members.add(targetMember);
    }

    final nextVersion = latest.version + 1;
    final epoch = int.parse(vault.activeKeyEpoch);
    final currentVaultName = name();
    if (currentVaultName == null || currentVaultName.trim().isEmpty) {
      throw StateError(currentL10n.theVaultNameHasntBeenVerified);
    }
    final displayNameEnvelope = await crypto.encryptVaultName(
      vaultId: vault.id,
      vaultKey: vaultKey(),
      name: currentVaultName,
    );
    final manifest = <String, Object?>{
      'key_epoch': epoch,
      'display_name_envelope': displayNameEnvelope,
      'members': members,
      'signer_device_id': currentIdentity.deviceId,
    };

    final signedMembership = signing.sign(history, manifest);
    final keyEnvelope = crypto.createDeviceKeyEnvelope(
      vaultId: vault.id,
      vaultKey: vaultKey(),
      keyEpoch: epoch,
      membershipVersion: nextVersion,
      recipientDeviceId: recipient.deviceId,
      recipientEncryptionPublicKey: recipient.encryptionPublicKey,
      signer: currentIdentity,
    )..remove('vault_id');

    signing.requireCurrent(false);
    final result = await client.invite(vault.id, {
      'role': role,
      'recipient_device_id': recipient.deviceId,
      'recipient_encryption_public_key': encodeBase64Url(
        recipient.encryptionPublicKey,
      ),
      'key_envelope': keyEnvelope,
      'membership': signedMembership,
      'expires_in_seconds': expiresInSeconds,
    });

    signing.requireCurrent(true);
    final committedVersion = invitationVersion(result, nextVersion);
    final updated = VaultDescriptor(
      id: vault.id,
      role: vault.role,
      activeKeyEpoch: vault.activeKeyEpoch,
      membershipVersion: '$committedVersion',
      encryptedDisplayNameEnvelope: displayNameEnvelope,
      keyEnvelopes: vault.keyEnvelopes,
      status: vault.status,
      requestedAt: vault.requestedAt,
      purgeAfter: vault.purgeAfter,
      canCancel: vault.canCancel,
      canWrite: vault.canWrite,
      adminVisible: vault.adminVisible,
      organizationId: vault.organizationId,
      organizationName: vault.organizationName,
    );

    return (result: result, updated: updated, members: members);
  }

  /// The caller holds the invitation barrier until the new repository has
  /// pulled its first changes. A superseded selection must never be restored.
  static Future<void> accept({
    required String token,
    required Future<void> Function() drain,
    required Future<Map<String, dynamic>> Function(String token) submit,
    required void Function(bool committed) requireCurrent,
    required Future<bool> Function(String vaultId) load,
    required Future<bool> Function(String vaultId) select,
    required Future<void> Function() pull,
  }) async {
    final invitationToken = token.trim();
    if (invitationToken.isEmpty) {
      throw FormatException(currentL10n.enterTheInvitationToken);
    }
    await drain();
    requireCurrent(false);
    final accepted = await submit(invitationToken);
    requireCurrent(true);
    final id = accepted['vault_id'] as String?;
    if (id == null || id.isEmpty) {
      throw FormatException(currentL10n.theServerDidntReturnTheVault);
    }
    final loaded = await load(id);
    requireCurrent(true);
    if (!loaded) throw StateError(currentL10n.theInvitationWasAcceptedButThis2);
    final selected = await select(id);
    requireCurrent(true);
    if (!selected) {
      throw StateError(currentL10n.theInvitationWasAcceptedButThis);
    }
    await pull();
    requireCurrent(true);
  }
}
