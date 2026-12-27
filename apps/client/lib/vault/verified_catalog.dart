import '../api/api_client.dart';
import '../crypto/membership_rules.dart';
import '../storage/offline_vault_catalog.dart';
import 'membership_authority.dart';
import 'vault_hydrator.dart';

typedef VaultOrganization = ({String id, String name});

/// The membership projection of one login. Raw key buffers belong to
/// VaultKeyStore. Labels and authority are replaced as one synchronous step
/// once the loader has verified every manifest.
final class VerifiedVaultCatalog {
  List<VaultDescriptor> descriptors = [];
  Map<String, CachedVault> _verified = {};
  final _names = <String, String>{};
  final _solo = <String>{};
  final _activeMembers = <String, int>{};
  final _successions = <String, List<MembershipSuccession>>{};
  final _authority = <String, VaultAuthority>{};
  Map<String, VaultOrganization> _organizations = const {};

  /// A replacement snapshot invalidates delayed offline cache writes.
  Map<String, CachedVault> get verified => _verified;

  String? nameOf(String id) => _names[id];
  bool hasSoleOwner(String id) => _solo.contains(id);
  bool isShared(String id) => (_activeMembers[id] ?? 0) > 1;
  VaultOrganization? organization(String id) => _organizations[id];
  List<MembershipSuccession> successions(String id) =>
      List.unmodifiable(_successions[id] ?? const []);

  MembershipAuthority authority(String? accountId, InstanceInfo? instance) =>
      MembershipAuthority(_authority, accountId, instance);

  static int _count(Iterable<Object?> members) =>
      members.where((row) => row is Map && row['state'] == 'active').length;

  void publish(HydratedVaults loaded) {
    final authority = <String, VaultAuthority>{};
    final counts = <String, int>{};
    for (final entry in loaded.latest.entries) {
      authority[entry.key] = MembershipAuthority.fromSigned(entry.value);
      counts[entry.key] = _count(entry.value.manifest['members'] as List);
    }
    _solo
      ..clear()
      ..addAll(loaded.soloOwned);
    _successions
      ..clear()
      ..addAll(loaded.successions);
    _authority
      ..clear()
      ..addAll(authority);
    _activeMembers
      ..clear()
      ..addAll(counts);
    _names
      ..removeWhere((id, _) => !loaded.keys.containsKey(id))
      ..addAll(loaded.names);
    _verified = loaded.verifiedVaults;
    descriptors = loaded.descriptors;
  }

  bool updateOrganizations(Iterable<VaultDescriptor> remote) {
    final next = <String, VaultOrganization>{
      for (final vault in remote)
        if (vault.organizationId case final id?)
          vault.id: (id: id, name: vault.organizationName ?? ''),
    };
    if (next.length == _organizations.length &&
        next.entries.every((e) => _organizations[e.key] == e.value)) {
      return false;
    }
    _organizations = next;
    return true;
  }

  void addCreated(CachedVault vault, String name) {
    final id = vault.descriptor.id;
    _names[id] = name.trim();
    _verified = {..._verified, id: vault};
    descriptors = [...descriptors, vault.descriptor];
  }

  void replaceDescriptor(VaultDescriptor updated) {
    final next = [...descriptors];
    final index = next.indexWhere((item) => item.id == updated.id);
    if (index < 0) {
      next.add(updated);
    } else {
      next[index] = updated;
    }
    descriptors = next;
  }

  void invitationCommitted(VaultDescriptor updated, Iterable<Object?> members) {
    _solo.remove(updated.id);
    _activeMembers[updated.id] = _count(members);
    descriptors = descriptors
        .map((item) => item.id == updated.id ? updated : item)
        .toList(growable: false);
  }

  /// A changed selection during a refresh wins over the loader's default.
  VaultDescriptor? reconcileSelection(VaultDescriptor? previous) {
    final ids = descriptors.map((item) => item.id).toSet();
    _names.removeWhere((id, _) => !ids.contains(id));
    if (previous == null || !ids.contains(previous.id)) return null;
    return descriptors.firstWhere((item) => item.id == previous.id);
  }

  /// Keep only encrypted-receive routing while locked.
  void clearUnlocked() {
    _verified = {};
    _solo.clear();
    _successions.clear();
    _authority.clear();
    _activeMembers.clear();
    _names.clear();
    _organizations = const {};
  }

  void setMemberCountForTesting(String vaultId, int members) =>
      _activeMembers[vaultId] = members;
  void setAuthorityForTesting(String vaultId, VaultAuthority authority) =>
      _authority[vaultId] = authority;
}
