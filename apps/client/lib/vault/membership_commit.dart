import 'dart:typed_data';

import '../api/api_client.dart';
import '../auth/key_comparison.dart';
import '../crypto/jcs.dart';
import '../l10n/l10n.dart';
import 'membership_signing.dart';

enum RotationResult { confirmed, recovered }

/// The verified reload must agree with the submitted intent in every field.
/// The proposed key is borrowed for this check only and never installed here.
class RotationExpectation {
  const RotationExpectation({
    required this.vaultId,
    required this.userId,
    required this.targetRole,
    required this.targetState,
    required this.currentActorRole,
    required this.epoch,
    required this.version,
    required this.key,
    required this.displayNameEnvelope,
  });
  final String vaultId;
  final String userId;
  final String targetRole;
  final String targetState;
  final String currentActorRole;
  final int epoch;
  final int version;
  final Uint8List key;
  final Map<String, Object?> displayNameEnvelope;

  bool matches({
    required VaultDescriptor? descriptor,
    required Uint8List? loadedKey,
    required List<Map<String, dynamic>> vaultMembers,
  }) {
    if (descriptor == null ||
        descriptor.id != vaultId ||
        descriptor.role != currentActorRole ||
        descriptor.activeKeyEpoch != '$epoch' ||
        descriptor.membershipVersion != '$version' ||
        descriptor.encryptedDisplayNameEnvelope == null ||
        canonicalJson(descriptor.encryptedDisplayNameEnvelope) !=
            canonicalJson(displayNameEnvelope)) {
      return false;
    }
    if (loadedKey == null || !constantTimeBytesEqual(loadedKey, key)) {
      return false;
    }
    final member = vaultMembers
        .where((item) => item['user_id'] == userId)
        .firstOrNull;
    return member != null &&
        member['role'] == targetRole &&
        member['state'] == targetState;
  }

  /// A lost reply can mean a committed step. Never retry the write or trust
  /// the counters alone. Verify the reloaded key and membership in both paths.
  Future<RotationResult> commit({
    required String ownerId,
    required Future<Map<String, dynamic>> Function() submit,
    required Future<List<VaultDescriptor>> Function() readVaults,
    required Future<void> Function() refreshMembers,
    required Future<bool> Function() verify,
    required void Function(bool committed) requireCurrent,
    required Future<Never> Function(Object error) onUnverified,
    required void Function(String phase, [Object? error]) trace,
  }) async {
    requireCurrent(false);
    var committed = false;
    try {
      trace('rotation.commit.start');
      final response = await submit();
      committed = true;
      requireCurrent(true);
      trace('rotation.commit.done');
      if (response['vault_id'] != vaultId ||
          membershipCounter(response['active_key_epoch']) != epoch ||
          membershipCounter(response['membership_version']) != version ||
          response['owner_user_id'] != ownerId) {
        throw FormatException(currentL10n.theServerRotationResultDoesntMatch);
      }
      if (!await verify()) {
        throw FormatException(currentL10n.theServerCommittedTheMemberRotation);
      }
      return RotationResult.confirmed;
    } catch (error) {
      trace('rotation.error', error);
      requireCurrent(committed);
      try {
        final remoteVault = (await readVaults())
            .where((item) => item.id == vaultId)
            .firstOrNull;
        requireCurrent(committed);
        final remoteEpoch = int.tryParse(remoteVault?.activeKeyEpoch ?? '');
        final remoteVersion = int.tryParse(
          remoteVault?.membershipVersion ?? '',
        );
        if (remoteEpoch == epoch - 1 && remoteVersion == version - 1) {
          try {
            await refreshMembers();
          } catch (_) {}
        } else if (remoteEpoch == epoch && remoteVersion == version) {
          committed = true;
          if (!await verify()) {
            throw FormatException(currentL10n.serverCommittedTheRotationButThe);
          }
          return RotationResult.recovered;
        } else {
          throw FormatException(
            currentL10n.serverStateAdvancedUnexpectedlyDuringRotation,
          );
        }
      } catch (verificationError) {
        requireCurrent(committed);
        await onUnverified(verificationError);
      }
      rethrow;
    }
  }
}
