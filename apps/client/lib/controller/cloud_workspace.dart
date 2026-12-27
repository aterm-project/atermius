import 'package:sodium/sodium_sumo.dart';

import '../api/api_client.dart';
import '../crypto/vault_crypto.dart';
import '../domain/known_host.dart';
import '../domain/models.dart';

/// Workspace capabilities used by cloud sharing and team key delivery.
abstract interface class CloudAccessWorkspace {
  ApiClient? get api;
  InstanceInfo? get instance;
  AccountProfile? get account;
  DeviceIdentity? get identity;
  SodiumSumo get sodium;
  bool get authenticated;
  bool get workspaceLocked;

  /// These tokens distinguish new sessions and selections even when the
  /// account, device and Vault IDs are unchanged.
  Object get authScopeToken;
  Object get vaultSelectionToken;
  VaultDescriptor? get activeVault;
  List<VaultDescriptor> get vaults;
  bool canManageVaultMembers(VaultDescriptor? vault);
  Future<void> selectVault(String vaultId);
  Future<Object?> selectVaultForOperation(String vaultId);
  Future<({String vaultId, Object? selection})> createVaultInScope(String name);

  String exportVaultShareRequest();
  PublicDeviceCard verifyVaultShareRequest(String json);
  Future<Map<String, Object?>> createVaultInvitation({
    required PublicDeviceCard recipient,
    required String role,
  });
  Future<void> changeVaultMemberRole({
    required String userId,
    required String role,
  });
  Future<void> revokeVaultMember(String userId);
  Future<void> waitForMembershipRefresh();
  Future<void> refreshVaultMemberships();
  Future<void> refreshVaultOrganizations();

  List<HostRecord> get hosts;
  List<CredentialRecord> get credentials;
  List<GroupRecord> get groups;
  List<KnownHostRecord> get knownHosts;

  /// A membership refresh may replace the record repository without changing
  /// the Vault selection. Bind each copy to the current repository.
  Object? get recordWriteScope;
  Future<String> createHostInScope(HostRecord host, {required Object scope});
  Future<String> createCredentialInScope(
    CredentialRecord credential, {
    required Object scope,
  });
  Future<KnownHostRecord> approveKnownHost({
    required String host,
    required int port,
    required String algorithm,
    required String fingerprint,
    required KnownHostApprovalSource approvalSource,
  });
  Future<void> deleteHost(HostRecord host);
  Future<void> synchronize();
  Future<void> refreshSyncStatus();
  int get pendingCount;
}
