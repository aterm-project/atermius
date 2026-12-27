import '../api/api_client.dart';
import '../domain/vault_managers.dart';
import '../l10n/l10n.dart';
import 'membership_signing.dart';

Future<VaultManagersOverview> loadVaultManagersOverview(
  ApiClient client,
  String vaultId,
) async => VaultManagersOverview.fromJson(await client.vaultManagers(vaultId));

/// Manager appointments keep the current epoch and change only one flag.
class MembershipManagers {
  const MembershipManagers(this.signing);
  final MembershipSigning signing;

  static void validateActor(VaultDescriptor vault, {required bool available}) {
    if (vault.role != 'owner' || !available) {
      throw StateError(currentL10n.onlyTheVaultOwnerCanManage2);
    }
    if (vault.status != 'active' || !vault.canWrite) {
      throw StateError(currentL10n.thisVaultIsCurrentlyReadOnly);
    }
  }

  static Map<String, Object?>? manifestFor({
    required Map<String, dynamic> previous,
    required String userId,
    required bool manager,
    required String signerDeviceId,
  }) {
    var found = false;
    final members = <Map<String, Object?>>[];
    for (final raw in previous['members'] as List) {
      final member = Map<String, Object?>.from(raw as Map);
      if (member['user_id'] == userId) {
        if ((member['manager'] == true) == manager) return null;
        if (member['role'] != 'editor' || member['state'] != 'active') {
          throw StateError(currentL10n.vaultManagerStepRefused);
        }
        found = true;
        if (manager) {
          member['manager'] = true;
        } else {
          member.remove('manager');
        }
      }
      members.add(member);
    }
    if (!found) throw StateError(currentL10n.thisAccountIsntAMemberOf);
    return Map<String, Object?>.from(previous)
      ..remove('ownership_transfer')
      ..remove('succession')
      ..['members'] = members
      ..['signer_device_id'] = signerDeviceId;
  }

  Future<void> setManager(
    String userId,
    bool manager, {
    required Future<void> Function() reload,
  }) async {
    final client = signing.client;
    final vault = signing.vault;
    if (manager) {
      final overview = await loadVaultManagersOverview(client, vault.id);
      signing.requireCurrent(false);
      if (overview.unreadyDevices.isNotEmpty) {
        throw VaultManagerDevicesNotReady(overview.unreadyDevices);
      }
    }
    final history = await signing.load();
    final latest = history.chain.last;
    final manifest = manifestFor(
      previous: latest.manifest,
      userId: userId,
      manager: manager,
      signerDeviceId: signing.identity.deviceId,
    );
    if (manifest == null) return;
    final signed = signing.sign(history, manifest);
    var committed = false;
    try {
      final Map<String, dynamic> result;
      try {
        result = await client.putVaultManagers(vault.id, {
          'membership': signed,
        });
        committed = true;
      } on ApiException catch (error) {
        signing.requireCurrent(false);
        if (error.code == 'MANAGER_LIMIT') {
          throw StateError(currentL10n.vaultManagerLimit);
        }
        if (error.code == 'MANAGER_NOT_ELIGIBLE') {
          throw StateError(currentL10n.vaultManagerNotEligible);
        }
        if (error.code != 'MANAGER_DEVICES_NOT_READY') rethrow;
        // A device was added or changed since the check above.
        throw VaultManagerDevicesNotReady(
          (await loadVaultManagersOverview(client, vault.id)).unreadyDevices,
        );
      }
      if (membershipCounter(result['membership_version']) !=
          latest.version + 1) {
        throw FormatException(currentL10n.theMembershipVersionReturnedByThe);
      }
    } finally {
      // Also after a failure: the server may have stored the step.
      signing.requireCurrent(committed);
      await reload();
      signing.requireCurrent(committed);
    }
  }
}
