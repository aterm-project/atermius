import 'dart:typed_data';

import '../api/api_client.dart';
import '../crypto/vault_crypto.dart';
import '../domain/canonical_uuid.dart';
import '../l10n/l10n.dart';
import 'membership_authority.dart';
import 'membership_commit.dart';
import 'membership_managers.dart';
import 'membership_signing.dart';

enum RotationKind { roleChange, revoke, transfer, succession }

/// One requested membership transition. A missing account in the unsigned
/// roster does not authorize a manager to edit its signed entry.
class MembershipRotation {
  const MembershipRotation._(this.userId, this.kind, [this.role]);

  factory MembershipRotation.changeRole(String userId, String role) {
    if (!const {'editor', 'viewer'}.contains(role)) {
      throw FormatException(currentL10n.theMemberRoleCanOnlyBe);
    }
    return MembershipRotation._(userId, RotationKind.roleChange, role);
  }

  const MembershipRotation.revoke(String userId)
    : this._(userId, RotationKind.revoke);
  const MembershipRotation.transfer(String userId)
    : this._(userId, RotationKind.transfer);
  const MembershipRotation.succeed(String userId)
    : this._(userId, RotationKind.succession);

  final String userId;
  final RotationKind kind;
  final String? role;
  bool get revoke => kind == RotationKind.revoke;
  bool get transferOwnership => kind == RotationKind.transfer;
  bool get succession => kind == RotationKind.succession;

  void validateActor(
    VaultDescriptor vault,
    String accountId, {
    required bool actingManager,
  }) {
    if (succession
        ? !actingManager
        : vault.role != 'owner' && (transferOwnership || !actingManager)) {
      throw StateError(currentL10n.onlyTheVaultOwnerCanManage2);
    }
    if (vault.status != 'active' || !vault.canWrite) {
      throw StateError(currentL10n.thisVaultIsCurrentlyReadOnly);
    }
    if (!isCanonicalUuid(userId)) {
      throw FormatException(currentL10n.invalidMemberAccountIdFormat);
    }
    if (!succession && userId == accountId) {
      throw StateError(currentL10n.theCurrentVaultOwnerCantBe);
    }

    if (succession && userId != accountId) {
      throw StateError(currentL10n.onlyTheVaultOwnerCanManage2);
    }
  }

  static Map<String, Map<String, dynamic>> indexMembers(
    Iterable<Map<String, dynamic>> rawMembers,
  ) {
    final membersByUser = <String, Map<String, dynamic>>{};
    for (final member in rawMembers) {
      final memberId = member['user_id'];
      final memberRole = member['role'];
      final memberState = member['state'];
      if (memberId is! String ||
          !isCanonicalUuid(memberId) ||
          memberRole is! String ||
          !const {'owner', 'editor', 'viewer'}.contains(memberRole) ||
          memberState is! String ||
          !const {'active', 'invited', 'revoked'}.contains(memberState) ||
          membersByUser.containsKey(memberId)) {
        throw FormatException(currentL10n.theServersVaultMembershipListHas);
      }
      membersByUser[memberId] = member;
    }

    return membersByUser;
  }

  /// A null role means the requested change is already in effect.
  String? nextRole(Map<String, Map<String, dynamic>> membersByUser) {
    final target = membersByUser[userId];
    if (target == null) {
      throw StateError(currentL10n.thisAccountIsntAMemberOf);
    }
    final targetRole = target['role']! as String;
    final targetState = target['state']! as String;
    if (!succession && targetRole == 'owner') {
      throw StateError(currentL10n.theVaultOwnerCantBeRevoked);
    }
    if (targetState == 'revoked') {
      throw StateError(currentL10n.thisMembersAccessWasRevokedTo);
    }
    if (!revoke && targetState != 'active') {
      throw StateError(currentL10n.theRoleOfAPendingInvitation);
    }
    if (revoke && !const {'editor', 'viewer'}.contains(targetRole)) {
      throw StateError(currentL10n.theCurrentMemberRoleCantBe);
    }
    if (transferOwnership && targetState != 'active') {
      throw StateError(currentL10n.ownershipCanOnlyBeTransferredTo);
    }
    if (!succession && !transferOwnership && !revoke && targetRole == role) {
      return null;
    }
    return transferOwnership || succession
        ? 'owner'
        : revoke
        ? targetRole
        : role!;
  }

  List<Map<String, Object?>> nextMembers({
    required Object? signedMembers,
    required Map<String, Map<String, dynamic>> membersByUser,
    required String signedOwner,
    required String accountId,
    required bool actingManager,
    required String targetRole,
  }) {
    if (signedMembers is! List) {
      throw FormatException(currentL10n.theSignedMembershipListDoesntMatch2);
    }
    final memberEntries = <Map<String, Object?>>[];
    final seenMembers = <String>{};
    for (final raw in signedMembers) {
      if (raw is! Map) {
        throw FormatException(currentL10n.theSignedMembershipEntryHasAn);
      }
      final signedMember = Map<String, Object?>.from(raw);
      final memberId = signedMember['user_id'];
      final memberRole = signedMember['role'];
      final memberState = signedMember['state'];
      if (memberId is! String ||
          memberRole is! String ||
          memberState is! String ||
          !seenMembers.add(memberId)) {
        throw FormatException(
          currentL10n.theSignedMembershipListContainsInvalid,
        );
      }
      // The server no longer lists purged accounts; their entries stay.
      final serverMember = membersByUser[memberId];
      if (serverMember != null &&
          (serverMember['role'] != memberRole ||
              memberState !=
                  (serverMember['state'] == 'revoked'
                      ? 'revoked'
                      : 'active'))) {
        throw FormatException(currentL10n.theSignedMembershipListDoesntMatch);
      }
      if (succession) {
        if (memberId == signedOwner) {
          signedMember['role'] = 'editor';
          signedMember['state'] = 'revoked';
          signedMember.remove('manager');
        } else if (memberId == accountId) {
          signedMember['role'] = 'owner';
          signedMember.remove('manager');
        }
      } else if (memberId == userId) {
        signedMember['role'] = targetRole;
        signedMember['state'] = revoke ? 'revoked' : 'active';
        // Only an active editor can stay a Vault manager.
        if (transferOwnership || revoke || role != 'editor') {
          signedMember.remove('manager');
        }
      } else if (transferOwnership && memberId == accountId) {
        signedMember['role'] = 'editor';
        signedMember['state'] = 'active';
      } else if (serverMember == null && !transferOwnership && !actingManager) {
        signedMember['state'] = 'revoked';
        signedMember.remove('manager');
      }
      memberEntries.add(signedMember);
    }
    if (!seenMembers.containsAll(membersByUser.keys)) {
      throw FormatException(currentL10n.theSignedMembershipListIsMissing);
    }

    return memberEntries;
  }

  Future<String?> run({
    required MembershipSigning signing,
    required bool actingManager,
    required String? Function() name,
    required Future<void> Function() reload,
    required Future<void> Function() refreshMembers,
    required bool Function(RotationExpectation) visible,
    required Future<Never> Function(Object error) onUnverified,
    required void Function(String phase, [Object? error]) trace,
  }) async {
    final client = signing.client;
    final vault = signing.vault;
    final accountId = signing.accountId;
    final currentIdentity = signing.identity;
    final crypto = signing.crypto;
    final requireCurrent = signing.requireCurrent;
    requireCurrent(false);
    trace('rotation.members.before.start');
    final rawMembers = await client.vaultMembers(vault.id);
    trace('rotation.members.before.done');
    requireCurrent(false);
    final membersByUser = indexMembers(rawMembers);
    final expectedTargetRole = nextRole(membersByUser);
    if (expectedTargetRole == null) return null;

    final history = await signing.load(rotating: true);
    requireCurrent(false);
    final directory = history.directory;
    final latest = history.chain.last;
    final currentVersion = latest.version;
    final currentEpoch = int.parse(vault.activeKeyEpoch);
    final latestEpoch = latest.manifest['key_epoch'];
    if (latestEpoch != currentEpoch) {
      throw FormatException(currentL10n.theVaultsCurrentKeyEpochDoesnt);
    }
    final signedOwner = MembershipAuthority.fromSigned(latest).owner;
    var unavailable = const <String>{};
    if (succession) {
      final overview = await loadVaultManagersOverview(client, vault.id);
      requireCurrent(false);
      if (!overview.canSucceed) {
        throw StateError(currentL10n.vaultManagerCantTakeOver);
      }
      unavailable = overview.unavailableUserIds;
    }

    final memberEntries = nextMembers(
      signedMembers: latest.manifest['members'],
      membersByUser: membersByUser,
      signedOwner: signedOwner,
      accountId: accountId,
      actingManager: actingManager,
      targetRole: expectedTargetRole,
    );
    final nextEpoch = currentEpoch + 1;
    final nextVersion = currentVersion + 1;
    return withRotationKey(crypto.randomBytes(32), (nextVaultKey) async {
      final currentVaultName = name();
      if (currentVaultName == null || currentVaultName.trim().isEmpty) {
        throw StateError(currentL10n.theVaultNameHasntBeenVerified2);
      }
      final nextDisplayNameEnvelope = await crypto.encryptVaultName(
        vaultId: vault.id,
        vaultKey: nextVaultKey,
        name: currentVaultName,
      );
      final nextManifest = Map<String, Object?>.from(latest.manifest)
        ..remove('ownership_transfer')
        ..remove('succession');
      // A manager's step carries only the fields every client allows in it.
      if (actingManager) nextManifest.clear();
      nextManifest
        ..['key_epoch'] = nextEpoch
        ..['display_name_envelope'] = nextDisplayNameEnvelope
        ..['members'] = memberEntries
        ..['signer_device_id'] = currentIdentity.deviceId;
      if (transferOwnership) {
        nextManifest['ownership_transfer'] = {
          'from_user_id': accountId,
          'to_user_id': userId,
        };
      }
      if (succession) {
        nextManifest['succession'] = {
          'from_user_id': signedOwner,
          'to_user_id': accountId,
        };
      }

      final signedMembership = signing.sign(history, nextManifest);
      final keyEnvelopes = <Map<String, Object?>>[];
      final recipientIds = <String>{};
      for (final member in memberEntries) {
        if (member['state'] != 'active') continue;
        final memberId = member['user_id']! as String;
        if (unavailable.contains(memberId)) continue;
        for (final device in directory.values) {
          if (device['user_id'] != memberId || device['status'] != 'active') {
            continue;
          }
          final deviceId = device['device_id']! as String;
          final encryptionText = device['encryption_public_key'];
          if (encryptionText is! String || !recipientIds.add(deviceId)) {
            throw FormatException(
              currentL10n.theKeyEnvelopeTargetForDevice(deviceId),
            );
          }
          final encryptionKey = decodeBase64Url(encryptionText);
          if (encryptionKey.length != 32) {
            throw FormatException(
              currentL10n.theEncryptionPublicKeyOfDevice(deviceId),
            );
          }
          final envelope = crypto.createDeviceKeyEnvelope(
            vaultId: vault.id,
            vaultKey: nextVaultKey,
            keyEpoch: nextEpoch,
            membershipVersion: nextVersion,
            recipientDeviceId: deviceId,
            recipientEncryptionPublicKey: encryptionKey,
            signer: currentIdentity,
          )..remove('vault_id');
          keyEnvelopes.add({
            ...envelope,
            'signer_device_id': currentIdentity.deviceId,
          });
        }
      }
      if (!recipientIds.contains(currentIdentity.deviceId)) {
        throw FormatException(currentL10n.theCurrentOwnerDeviceIsntIn);
      }
      if (transferOwnership &&
          !recipientIds.any(
            (deviceId) => directory[deviceId]?['user_id'] == userId,
          )) {
        throw StateError(currentL10n.theTargetMemberHasNoActive);
      }
      final pendingInvitations = membersByUser.values
          .where(
            (member) =>
                member['state'] == 'invited' &&
                (!revoke || member['user_id'] != userId),
          )
          .length;

      final expected = RotationExpectation(
        vaultId: vault.id,
        userId: userId,
        targetRole: expectedTargetRole,
        targetState: revoke ? 'revoked' : 'active',
        currentActorRole: transferOwnership
            ? 'editor'
            : succession
            ? 'owner'
            : vault.role,
        epoch: nextEpoch,
        version: nextVersion,
        key: nextVaultKey,
        displayNameEnvelope: nextDisplayNameEnvelope,
      );
      Future<bool> verify() async {
        trace('rotation.reload.start');
        await reload();
        trace('rotation.reload.done');
        requireCurrent(true);
        trace('rotation.members.after.start');
        await refreshMembers();
        trace('rotation.members.after.done');
        requireCurrent(true);
        return visible(expected);
      }

      final rotationBody = <String, Object?>{
        'new_epoch': nextEpoch,
        'membership': signedMembership,
        'key_envelopes': keyEnvelopes,
      };
      final result = await expected.commit(
        ownerId: transferOwnership || succession ? userId : signedOwner,
        submit: () => transferOwnership
            ? client.transferVaultOwnership(vault.id, {
                ...rotationBody,
                'new_owner_user_id': userId,
              })
            : succession
            ? client.succeedVaultOwner(vault.id, rotationBody)
            : client.rotateVaultKey(vault.id, rotationBody),
        readVaults: client.vaults,
        refreshMembers: refreshMembers,
        verify: verify,
        requireCurrent: requireCurrent,
        onUnverified: onUnverified,
        trace: trace,
      );
      if (result == RotationResult.recovered) {
        return succession
            ? currentL10n.vaultManagerTakeOverDone
            : transferOwnership
            ? currentL10n.theServerCommittedTheVaultOwnership
            : revoke
            ? currentL10n.memberAccessWasRevokedAndThe2
            : currentL10n.memberRoleUpdatedTheServerCommitted;
      }
      return succession
          ? currentL10n.vaultManagerTakeOverDone
          : transferOwnership
          ? currentL10n.vaultOwnershipWasTransferredThisAccount
          : revoke
          ? pendingInvitations == 0
                ? currentL10n.memberAccessWasRevokedAndThe3
                : currentL10n.memberAccessWasRevokedAndThe
          : pendingInvitations == 0
          ? currentL10n.theMemberRoleWasUpdatedAnd
          : currentL10n.theMemberRoleWasUpdatedAnd2;
    });
  }

  /// Only the verified reload can install keys. Always destroy the temporary
  /// key, including when preparation fails before any request was made.
  static Future<T> withRotationKey<T>(
    Uint8List key,
    Future<T> Function(Uint8List key) operation,
  ) async {
    try {
      return await operation(key);
    } finally {
      key.fillRange(0, key.length, 0);
    }
  }
}
