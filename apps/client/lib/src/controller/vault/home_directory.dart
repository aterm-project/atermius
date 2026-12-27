import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../api/api_client.dart';
import '../../../cloud/vault_reference_catalog.dart';
import '../../../controller/workspace_types.dart';
import '../../../crypto/vault_crypto.dart';
import '../../../domain/models.dart';
import '../../../l10n/l10n.dart';
import '../../../ssh/cloud_ssh.dart';
import '../../../sync/sync_repository.dart';
import '../workspace_context.dart';
import 'workspace_keys.dart';

/// Aggregates per-Vault directories while preserving the selected repository.
mixin HomeDirectory on WorkspaceContext {
  @protected
  SyncRepository vaultRepository(
    VaultDescriptor vault,
    ApiClient buildApi,
    ({String accountId, String deviceId}) auth,
    DeviceIdentity currentIdentity,
    InstanceInfo info, {
    bool homeOnly = false,
  });
  Future<void> selectVault(String vaultId);
  Future<Object?> selectVaultForOperation(String vaultId);
  Future<void> waitForMembershipRefresh();
  bool get sessionJoinAvailable;
  Future<List<CloudSshJoinable>> joinableSessions(String vaultId);
  void showWorkspacePage(WorkspacePage value);
  bool get automaticSyncActive;

  @protected
  void rememberVaultOrganizations(
    Iterable<VaultDescriptor> remote, {
    bool notify = true,
  }) {
    if (!vaultCatalog.updateOrganizations(remote)) return;
    if (notify) {
      defaultHomeSource();
      notifyListeners();
    }
  }

  /// Re-reads which Vaults are attached to an organization. Best effort:
  /// labels keep their last value when the request fails or the session
  /// changed meanwhile.
  Future<void> refreshVaultOrganizations() async {
    final client = api;
    final auth = authScopeToken;
    if (client == null || client.accessToken == null) return;
    try {
      final remote = await client.vaults();
      if (!identical(api, client) || authScopeToken != auth) return;
      rememberVaultOrganizations(remote);
    } on Object {
      // Keep the cached mapping.
    }
  }

  /// Home is a view over the unlocked Vaults. The active repository remains
  /// the only source for edits, credentials, jump routes and connections.
  Object? _homeAccount;

  bool _homeSourceChosen = false;

  VaultScopeFilter _homeFilter = VaultScopeFilter.all;

  bool get hasHomeTeams =>
      canMixHomeVaults &&
      vaults.any(
        (v) => v.status == 'active' && vaultOrganization(v.id) != null,
      );

  VaultScopeFilter get homeFilter =>
      allHomeVaults && hasHomeTeams ? _homeFilter : VaultScopeFilter.all;

  bool homeIncludesVault(String id) => switch (homeFilter) {
    VaultScopeFilter.all => true,
    VaultScopeFilter.personal => vaultOrganization(id) == null,
    VaultScopeFilter.team => vaultOrganization(id) != null,
  };

  // Filtering reuses the unlocked catalog. It must never switch the active
  // repository, cancel another Vault's sync, or change write permissions.
  void filterHomeVaults(VaultScopeFilter filter) {
    if (!canMixHomeVaults ||
        workspaceLocked ||
        stage != ClientStage.workspace) {
      return;
    }
    _homeSourceChosen = true;
    _homeAccount = (authScopeToken, currentAccountId);
    _homeFilter = filter;
    showWorkspacePage(WorkspacePage.hosts);
  }

  @protected
  void defaultHomeSource() {
    if (!_homeSourceChosen && hasHomeTeams) {
      _homeAccount = (authScopeToken, currentAccountId);
    }
  }

  bool get canMixHomeVaults =>
      vaults.where((v) => v.status == 'active').take(2).length == 2;

  bool get allHomeVaults =>
      _homeAccount == (authScopeToken, currentAccountId) &&
      !workspaceLocked &&
      stage == ClientStage.workspace &&
      canMixHomeVaults;

  int _homeRequest = 0;

  Object? _homeRefreshScope;

  bool homeVaultsLoading = false;

  final _loadingHomeVaults = <String>{};

  bool get visibleHomeVaultsLoading =>
      !workingOffline &&
      homeVaultsLoading &&
      _loadingHomeVaults.any(homeIncludesVault);

  final _homeCatalog = <String, HomeVaultHosts>{};

  final homeVaultFailures = <String>{};

  Iterable<HomeVaultHosts> get otherHomeVaults sync* {
    if (!allHomeVaults) return;
    for (final vault in vaults) {
      if (vault.id == currentVaultId || vault.status != 'active') continue;
      if (!homeIncludesVault(vault.id)) continue;
      final catalog = _homeCatalog[vault.id];
      if (catalog != null && identical(catalog.vault, vault)) yield catalog;
    }
  }

  Iterable<HomeVaultHosts> get homeVaults sync* {
    final active = activeVault;
    if (active != null &&
        (!allHomeVaults ||
            (active.status == 'active' && homeIncludesVault(active.id)))) {
      yield (
        vault: active,
        hosts: hosts,
        groups: groups,
        sessions: const <CloudSshSession>[],
        joinable: const <CloudSshJoinable>[],
      );
    }
    yield* otherHomeVaults;
  }

  /// Resolve the displayed revision again after switching, before any
  /// operation can use the selected Vault's credentials or permissions.
  Future<HostRecord?> resolveHomeHost(
    VaultDescriptor vault,
    HostRecord displayed,
  ) async {
    final account = _homeAccount;
    if (!allHomeVaults ||
        !vaults.contains(vault) ||
        !homeIncludesVault(vault.id)) {
      return null;
    }
    if (currentVaultId != vault.id) {
      final token = await selectVaultForOperation(vault.id);
      if (token == null || token != vaultSelectionToken) return null;
    }
    if (!allHomeVaults ||
        account != _homeAccount ||
        !homeIncludesVault(vault.id) ||
        currentVaultId != vault.id ||
        activeVault?.status != 'active') {
      return null;
    }
    final current = hosts.where((h) => h.id == displayed.id).firstOrNull;
    if (current == null || current.revisionId != displayed.revisionId) {
      throw StateError(currentL10n.hostUnavailable);
    }
    return current;
  }

  @protected
  void clearHomeVaults() {
    _homeFilter = VaultScopeFilter.all;
    _homeSourceChosen = false;
    _homeRefreshScope = null;
    _homeAccount = null;
    _homeRequest++;
    homeVaultsLoading = false;
    _loadingHomeVaults.clear();
    homeVaultFailures.clear();
    _homeCatalog.clear();
  }

  Future<void> selectHomeVault(String? vaultId) async {
    if (vaultId == null && allHomeVaults) {
      filterHomeVaults(VaultScopeFilter.all);
      return;
    }
    clearHomeVaults();
    _homeSourceChosen = true;
    if (vaultId != null) {
      notifyListeners();
      await selectVault(vaultId);
      return;
    }
    if (workspaceLocked || stage != ClientStage.workspace) return;
    _homeAccount = (authScopeToken, currentAccountId);
    showWorkspacePage(WorkspacePage.hosts);
  }

  Future<void> refreshHomeVaults({bool manual = false}) async {
    if (!allHomeVaults || workspaceDisposed) return;
    final auth = authScopeToken;
    final selection = vaultSelectionGeneration;
    final list = vaults;
    // A successful foreground sync can arrive while a large background
    // Vault is still loading. Let its results reach Home before refreshing.
    final scope = (auth, selection, list, currentVaultId, automaticSyncActive);
    if (!manual && homeVaultsLoading && _homeRefreshScope == scope) return;
    _homeRefreshScope = scope;
    final request = ++_homeRequest;
    bool current() =>
        !workspaceDisposed &&
        allHomeVaults &&
        stage == ClientStage.workspace &&
        authScopeToken == auth &&
        selection == vaultSelectionGeneration &&
        request == _homeRequest &&
        identical(list, vaults);
    _homeCatalog.removeWhere(
      (id, entry) => id == currentVaultId || !list.contains(entry.vault),
    );
    homeVaultFailures.clear();
    homeVaultsLoading = true;
    // A large personal import can take several minutes to catch up. Start
    // organization Vaults first, with at most two independent readers. Keep
    // the display order independent of which reader finishes first.
    final pending = [
      for (final team in [true, false])
        for (final vault in list)
          if (vault.id != currentVaultId &&
              vault.status == 'active' &&
              (vaultOrganization(vault.id) != null) == team)
            vault,
    ];
    _loadingHomeVaults
      ..clear()
      ..addAll(pending.map((vault) => vault.id));
    notifyListeners();
    var index = 0;
    Future<void> readNext() async {
      while (current() && index < pending.length) {
        final vault = pending[index++];
        try {
          final pull = manual || (automaticSyncActive && !workingOffline);
          HomeVaultHosts catalog;
          try {
            catalog = await loadHomeVault(vault, pull: pull);
          } catch (error) {
            // Authentication, membership and integrity errors must still drop
            // the cards. Only a transport outage can use the local projection.
            if (!current() || !pull || !isConnectionFailure(error)) rethrow;
            offlineScope = authScopeToken;
            notifyListeners();
            catalog = await loadHomeVault(vault, pull: false);
          }
          if (!current()) return;
          _homeCatalog[vault.id] = catalog;
        } catch (_) {
          if (!current()) return;
          _homeCatalog.remove(vault.id);
          homeVaultFailures.add(vault.id);
        }
        _loadingHomeVaults.remove(vault.id);
        notifyListeners();
      }
    }

    try {
      await Future.wait([readNext(), if (pending.length > 1) readNext()]);
    } finally {
      if (request == _homeRequest && !workspaceDisposed) {
        _homeRefreshScope = null;
        _loadingHomeVaults.clear();
        homeVaultsLoading = false;
        notifyListeners();
      }
    }
  }

  Future<HomeVaultHosts> loadHomeVault(
    VaultDescriptor vault, {
    required bool pull,
  }) async {
    final scope = authScopeToken;
    final selection = vaultSelectionToken;
    final request = _homeRequest;
    await waitForMembershipRefresh();
    await WorkspaceKeys.of(this).retiring.wait(vaultId: vault.id);
    final auth = vaultPrincipal;
    final client = api;
    final device = identity;
    final info = instance;
    if (workspaceDisposed ||
        request != _homeRequest ||
        !allHomeVaults ||
        scope != authScopeToken ||
        selection != vaultSelectionToken ||
        auth == null ||
        client == null ||
        info == null ||
        device == null ||
        device.deviceId != auth.deviceId ||
        !vaultCatalog.descriptors.contains(vault) ||
        vault.status != 'active' ||
        !WorkspaceKeys.of(this).vaults.active.containsKey(vault.id) ||
        vault.id == currentVaultId ||
        WorkspaceKeys.of(this).repository?.vaultId == vault.id ||
        membershipRefreshActive) {
      throw StateError(currentL10n.theWorkspaceWasSwitchedTryAgain);
    }
    final reader = vaultRepository(
      vault,
      client,
      auth,
      device,
      info,
      homeOnly: true,
    );
    final loading = reader.loadHomeRecords(pull: pull && !usingCachedWorkspace);
    // The operation already owns its lease. Seal the reader immediately so
    // selection, lock and key replacement all wait for the very same drain.
    unawaited(WorkspaceKeys.of(this).retiring.retire(reader));
    final rows = await loading;
    final catalog = hostReferenceCatalog(rows);
    // Session discovery is optional. Failure must not hide a saved machine.
    bool current() =>
        !workspaceDisposed &&
        allHomeVaults &&
        scope == authScopeToken &&
        request == _homeRequest &&
        selection == vaultSelectionToken &&
        identical(api, client);
    List<CloudSshSession> sessions = const [];
    List<CloudSshJoinable> joinable = const [];
    if (pull &&
        current() &&
        vault.canWrite &&
        info.capabilities.contains('cloud_ssh')) {
      try {
        sessions = (await CloudSshApi(
          client,
          vault.id,
        ).list()).where((s) => s.state == 'running').toList();
      } on Exception {
        // The selected Vault's normal live poll takes over on activation.
      }
    }
    if (pull && current() && sessionJoinAvailable && vaultIsShared(vault.id)) {
      try {
        joinable = await joinableSessions(vault.id);
      } on Exception {
        // Sharing may have been disabled by the server.
      }
    }
    return (
      vault: vault,
      hosts: catalog.hosts,
      groups: catalog.groups,
      sessions: sessions,
      joinable: joinable,
    );
  }
}
