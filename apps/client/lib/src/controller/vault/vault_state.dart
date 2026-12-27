import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../admin/admin_session.dart';
import '../../../api/api_client.dart';
import '../../../crypto/membership_rules.dart';
import '../../../domain/vault_managers.dart';
import '../../../l10n/l10n.dart';
import '../../../ssh/known_host_trust.dart';
import '../../../sync/sync_repository.dart';
import '../../../vault/membership_authority.dart';
import '../../../vault/vault_presence.dart';
import '../../../vault/verified_catalog.dart';

/// The selected Vault, verified key generations, authority and presence.
mixin VaultState on AdminSession {
  Duration get vaultPresenceHeartbeatIntervalForTesting;
  InstanceInfo? get instance;
  AuthSession? get session;
  AccountProfile? get account;
  @internal
  bool get workspaceDisposed;
  bool get workspaceLocked;
  @protected
  int get knownHostDecisionGeneration;
  @protected
  set knownHostDecisionGeneration(int value);
  @internal
  void notifyListenersIfAlive();
  bool get authenticated;
  Object get authScopeToken;
  @protected
  bool Function() membershipSession(ApiClient client);
  @protected
  ApiClient requireApi();

  VaultDescriptor? activeVault;

  @protected
  final vaultCatalog = VerifiedVaultCatalog();

  bool vaultIsShared(String vaultId) => vaultCatalog.isShared(vaultId);

  @visibleForTesting
  void setVaultActiveMembersForTesting(String vaultId, int members) {
    vaultCatalog.setMemberCountForTesting(vaultId, members);
    notifyListenersIfAlive();
  }

  List<MembershipSuccession> vaultSuccessions(String vaultId) =>
      vaultCatalog.successions(vaultId);

  MembershipAuthority get _membershipAuthority =>
      vaultCatalog.authority(account?.accountId, instance);

  bool get vaultManagersAvailable => _membershipAuthority.managersAvailable;

  /// Vaults this account waits to get back into, from the last Vault list.
  List<PendingVaultAccess> get pendingVaultAccess =>
      api?.pendingVaultAccess ?? const [];

  bool isVaultManager(String vaultId, String userId) =>
      _membershipAuthority.isManager(vaultId, userId);

  @visibleForTesting
  void setVaultAuthorityForTesting(
    String vaultId, {
    required String owner,
    Set<String> managers = const {},
  }) => vaultCatalog.setAuthorityForTesting(vaultId, (
    owner: owner,
    managers: {...managers},
  ));

  bool isActingVaultManager(VaultDescriptor? vault) =>
      _membershipAuthority.isActingManager(vault);

  bool canManageVaultMembers(VaultDescriptor? vault) =>
      _membershipAuthority.canManage(vault);

  /// The organization a Vault belongs to, or null for a personal Vault (or
  /// a server that does not report it).
  ({String id, String name})? vaultOrganization(String vaultId) =>
      vaultCatalog.organization(vaultId);

  @protected
  int selectionGenerationCounter = 0;

  @protected
  int selectionRequestGeneration = 0;

  @protected
  final VerifiedSignerDirectoryCache verifiedSignerDirectoryCache =
      VerifiedSignerDirectoryCache();

  @protected
  int vaultLoadGeneration = 0;

  @protected
  bool vaultLoadsBlocked = false;

  List<Map<String, dynamic>> vaultMembers = [];

  late final _presence = VaultPresence(
    client: requireApi,
    selectedVault: () => activeVault?.id,
    sessionScope: () => (authScopeToken, session?.accountId, session?.deviceId),
    canHeartbeat: () => !workspaceDisposed && authenticated && !workspaceLocked,
    interval: vaultPresenceHeartbeatIntervalForTesting,
    onChanged: notifyListenersIfAlive,
    describeError: friendlyError,
  );

  @protected
  void startVaultPresence() => _presence.start();

  @protected
  void stopVaultPresence({bool clearState = false}) =>
      _presence.stop(clearState: clearState);

  List<VaultPresenceDevice> get vaultPresenceDevices => _presence.devices;

  set vaultPresenceDevices(List<VaultPresenceDevice> value) =>
      _presence.devices = value;

  bool get vaultPresenceLoading => _presence.loading;

  set vaultPresenceLoading(bool value) => _presence.loading = value;

  String? get vaultPresenceError => _presence.error;

  set vaultPresenceError(String? value) => _presence.error = value;

  bool vaultMembershipBusy = false;

  @protected
  bool vaultMembershipChangeActive = false;

  bool vaultLifecycleBusy = false;

  @protected
  Future<void>? membershipRefreshFuture;

  @protected
  bool membershipRefreshActive = false;

  @protected
  Completer<void>? vaultInvitationAcceptanceCompletion;

  List<VaultDescriptor> get vaults => vaultCatalog.descriptors;

  @visibleForTesting
  void invalidateKnownHostDecisionProofsForTesting() {
    knownHostDecisionGeneration++;
  }

  String get currentVaultId => activeVault?.id ?? '';

  int get vaultSelectionGeneration => selectionGenerationCounter;

  String get currentVaultName =>
      vaultCatalog.nameOf(currentVaultId) ?? currentL10n.personalVault;

  String vaultNameFor(String vaultId) =>
      vaultCatalog.nameOf(vaultId) ??
      currentL10n.vaultSubstring(vaultId.substring(0, 8));

  /// Builds running right now. While one rebuilds the selected Vault's
  /// repository, the repository is null for a moment although nothing is
  /// locked. [KnownHostTrust] waits for it before deciding.
  @protected
  int repositoryBuildsActive = 0;

  @protected
  int repositoryBuildGeneration = 0;

  /// Equal values mean no Vault selection was requested or applied in
  /// between (select-away-and-back included). Same-Vault membership refreshes
  /// keep it.
  Object get vaultSelectionToken =>
      (selectionRequestGeneration, selectionGenerationCounter);

  Future<void> refreshVaultMembers({String? vaultId}) async {
    final selectedVaultId = vaultId ?? activeVault?.id;
    if (selectedVaultId == null || selectedVaultId.isEmpty) {
      throw StateError(currentL10n.chooseAVaultFirst);
    }
    final client = requireApi();
    final current = membershipSession(client);
    final selection = selectionGenerationCounter;
    final members = await client.vaultMembers(selectedVaultId);
    if (!current() || selection != selectionGenerationCounter) return;
    if (activeVault?.id == selectedVaultId) {
      vaultMembers = members;
      notifyListeners();
    }
    await refreshVaultPresence(vaultId: selectedVaultId);
  }

  Future<void> refreshVaultPresence({String? vaultId}) =>
      _presence.refresh(vaultId: vaultId, renewLease: true);

  /// Poll the directory without renewing the device's lease.
  Future<void> refreshVaultPresenceList({String? vaultId}) =>
      _presence.refresh(vaultId: vaultId, renewLease: false);

  @visibleForTesting
  void startVaultPresenceHeartbeatsForTesting() => _presence.start();

  @visibleForTesting
  void stopVaultPresenceHeartbeatsForTesting() =>
      _presence.stop(clearState: true);
}
