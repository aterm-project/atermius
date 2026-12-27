import '../api/api_client.dart';
import '../crypto/vault_crypto.dart';

typedef VaultAuthority = ({String owner, Set<String> managers});

/// Only the verified manifest grants manager rights. The server's capability
/// gates use of those rights, but its manager overview cannot grant them.
class MembershipAuthority {
  const MembershipAuthority(this.authority, this.accountId, this.instance);
  final Map<String, VaultAuthority> authority;
  final String? accountId;
  final InstanceInfo? instance;

  bool get managersAvailable =>
      instance?.capabilities.contains('membership_roles_v2') == true;

  bool isManager(String vaultId, String userId) =>
      authority[vaultId]?.managers.contains(userId) == true;

  bool isActingManager(VaultDescriptor? vault) {
    final id = accountId;
    return vault != null &&
        id != null &&
        managersAvailable &&
        vault.role == 'editor' &&
        vault.status == 'active' &&
        vault.canWrite &&
        isManager(vault.id, id);
  }

  bool canManage(VaultDescriptor? vault) =>
      vault != null &&
      ((vault.role == 'owner' && vault.status == 'active' && vault.canWrite) ||
          isActingManager(vault));

  static VaultAuthority fromSigned(VerifiedMembership membership) {
    var owner = '';
    final managers = <String>{};
    for (final member in membership.manifest['members'] as List) {
      if (member is! Map || member['state'] != 'active') continue;
      if (member['role'] == 'owner') owner = '${member['user_id']}';
      if (member['role'] == 'editor' && member['manager'] == true) {
        managers.add('${member['user_id']}');
      }
    }
    return (owner: owner, managers: managers);
  }
}
