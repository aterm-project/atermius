import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../api/api_client.dart';
import '../../../cloud/vault_reference_catalog.dart';
import '../../../controller/workspace_types.dart';
import '../../../crypto/vault_crypto.dart';
import '../../../domain/models.dart';
import '../../../domain/window_combination.dart';
import '../../../l10n/l10n.dart';
import '../../../ssh/cloud_ssh.dart';
import '../../../sync/sync_repository.dart';
import '../workspace_context.dart';
import 'workspace_keys.dart';

/// What Home lists of the selected Vault, all read at the same moment.
@immutable
class HomeRecords {
  const HomeRecords({
    this.hosts = const [],
    this.groups = const [],
    this.windowCombinations = const [],
    this.jumpHostRouteIssues = const {},
    this.hostGroupReferenceIssues = const {},
    this.hostsNeedingGroupRepair = const [],
  });

  final List<HostRecord> hosts;
  final List<GroupRecord> groups;
  final List<WindowCombination> windowCombinations;
  final Map<String, String> jumpHostRouteIssues;
  final Map<String, String> hostGroupReferenceIssues;
  final List<HostRecord> hostsNeedingGroupRepair;
}

/// Home while the records of [vaultId] are read again. [records] is what it
/// showed before, or null when it has shown nothing of this Vault yet.
class HomeRecordsHold {
  HomeRecordsHold._(this._auth, this.vaultId, this.records);

  final Object _auth;
  final String vaultId;
  final HomeRecords? records;
  final _done = Completer<void>();
}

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
  List<WindowCombination> get windowCombinations;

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

  bool _homeRefreshRequested = false;

  final _loadingHomeVaults = <String>{};

  /// Whether Home says that it is loading: the user asked for a refresh, or a
  /// Vault has no cards here yet. The refresh after every sync is silent.
  bool get visibleHomeVaultsLoading =>
      !workingOffline &&
      homeVaultsLoading &&
      _loadingHomeVaults.any(
        (id) =>
            homeIncludesVault(id) &&
            (_homeRefreshRequested || !_homeCatalog.containsKey(id)),
      );

  final _homeCatalog = <String, HomeVaultHosts>{};

  final homeVaultFailures = <String>{};

  Iterable<HomeVaultHosts> get otherHomeVaults sync* {
    if (!allHomeVaults) return;
    for (final vault in vaults) {
      if (vault.id == currentVaultId || vault.status != 'active') continue;
      if (!homeIncludesVault(vault.id)) continue;
      final catalog = _homeCatalog[vault.id];
      if (catalog == null) continue;
      // A membership refresh replaces every descriptor. The cards stay and
      // take the current one, and with it the current permissions, until this
      // Vault has been read again.
      yield (
        vault: vault,
        hosts: catalog.hosts,
        groups: catalog.groups,
        sessions: catalog.sessions,
        joinable: catalog.joinable,
      );
    }
  }

  HomeRecordsHold? _homeHold;

  HomeRecordsHold? get _currentHomeHold {
    final hold = _homeHold;
    return hold != null &&
            !workspaceLocked &&
            hold.vaultId == activeVault?.id &&
            hold._auth == authScopeToken
        ? hold
        : null;
  }

  /// The selected Vault as Home shows it. A membership refresh (every 45
  /// seconds of automatic sync) and a Vault switch empty the projection and
  /// then read it back; until it is complete again this is the last complete
  /// one, so an update never blanks the page.
  HomeRecords get homeRecords =>
      _currentHomeHold?.records ?? _liveHomeRecords();

  /// The projection is being read again: an empty Home does not mean an empty
  /// Vault, and an action has to wait for [homeRecordsSettled].
  bool get homeRecordsLoading => _currentHomeHold != null;

  Future<void> get homeRecordsSettled async {
    for (
      var hold = _currentHomeHold;
      hold != null;
      hold = _currentHomeHold
    ) {
      await hold._done.future;
    }
  }

  HomeRecords _liveHomeRecords() => HomeRecords(
    hosts: hosts,
    groups: groups,
    windowCombinations: windowCombinations,
    jumpHostRouteIssues: jumpHostRouteIssues,
    hostGroupReferenceIssues: hostGroupReferenceIssues,
    hostsNeedingGroupRepair: hostsNeedingGroupRepair,
  );

  /// The records shown for [vaultId], if they are complete.
  HomeRecords? _shownHomeRecords(String vaultId) {
    final hold = _homeHold;
    if (hold != null &&
        hold.vaultId == vaultId &&
        hold._auth == authScopeToken &&
        hold.records != null) {
      return hold.records;
    }
    if (vaultRecordsLoadedFor != vaultId) return null;
    final live = _liveHomeRecords();
    // The projection reuses its lists.
    return HomeRecords(
      hosts: List.of(live.hosts),
      groups: List.of(live.groups),
      windowCombinations: live.windowCombinations,
      jumpHostRouteIssues: live.jumpHostRouteIssues,
      hostGroupReferenceIssues: live.hostGroupReferenceIssues,
      hostsNeedingGroupRepair: live.hostsNeedingGroupRepair,
    );
  }

  /// Call right before the projection of the selected Vault is emptied to be
  /// read again. Pass the result to [releaseHomeRecords] when that ended.
  @protected
  HomeRecordsHold? holdHomeRecords() {
    final vaultId = activeVault?.id;
    if (vaultId == null || workspaceLocked || workspaceDisposed) return null;
    return _homeHold = HomeRecordsHold._(
      authScopeToken,
      vaultId,
      _shownHomeRecords(vaultId),
    );
  }

  /// The same for a switch away from [previous]. In "All" both Vaults keep
  /// their cards: the one left behind until it is read as one of the others.
  @protected
  HomeRecordsHold? holdHomeVaultSwitch(VaultDescriptor? previous) {
    final next = activeVault;
    if (next == null || workspaceLocked || workspaceDisposed) return null;
    if (previous != null && previous.id != next.id && allHomeVaults) {
      final shown = _shownHomeRecords(previous.id);
      if (shown != null) {
        final running = homeWindowsOf(previous.id);
        _homeCatalog[previous.id] = (
          vault: previous,
          hosts: shown.hosts,
          groups: shown.groups,
          sessions: running.sessions,
          joinable: running.joinable,
        );
      }
    }
    _homeWindows = null;
    final known = _homeCatalog[next.id];
    return _homeHold = HomeRecordsHold._(
      authScopeToken,
      next.id,
      known == null
          ? null
          : HomeRecords(hosts: known.hosts, groups: known.groups),
    );
  }

  /// [hold] ended, whether the records came back or not. Without [hold]: the
  /// records of the selected Vault are complete.
  @protected
  void releaseHomeRecords([HomeRecordsHold? hold]) {
    final ended = hold ?? _homeHold;
    if (ended == null) return;
    if (identical(ended, _homeHold)) {
      _homeHold = null;
      // From here on the projection is the only source for this Vault.
      _homeCatalog.remove(ended.vaultId);
    }
    if (!ended._done.isCompleted) ended._done.complete();
  }

  ({
    String vaultId,
    List<CloudSshSession> sessions,
    List<CloudSshJoinable> joinable,
  })?
  _homeWindows;

  /// Running windows of the selected Vault as Home polled them last. They
  /// stay with its cards when Home is opened again or another Vault is
  /// selected, so running Hosts keep their place until the next poll.
  void noteHomeWindows(
    String vaultId, {
    List<CloudSshSession>? sessions,
    List<CloudSshJoinable>? joinable,
  }) {
    if (vaultId != activeVault?.id || workspaceLocked) return;
    final known = homeWindowsOf(vaultId);
    _homeWindows = (
      vaultId: vaultId,
      sessions: sessions ?? known.sessions,
      joinable: joinable ?? known.joinable,
    );
  }

  /// The running windows last known for [vaultId], see [noteHomeWindows].
  ({List<CloudSshSession> sessions, List<CloudSshJoinable> joinable})
  homeWindowsOf(String vaultId) {
    final noted = _homeWindows;
    if (noted != null && noted.vaultId == vaultId) {
      return (sessions: noted.sessions, joinable: noted.joinable);
    }
    final catalog = _homeCatalog[vaultId];
    return (
      sessions: catalog?.sessions ?? const [],
      joinable: catalog?.joinable ?? const [],
    );
  }

  Iterable<HomeVaultHosts> get homeVaults sync* {
    final active = activeVault;
    if (active != null &&
        (!allHomeVaults ||
            (active.status == 'active' && homeIncludesVault(active.id)))) {
      final shown = _currentHomeHold?.records;
      final running = homeWindowsOf(active.id);
      yield (
        vault: active,
        hosts: shown?.hosts ?? hosts,
        groups: shown?.groups ?? groups,
        sessions: running.sessions,
        joinable: running.joinable,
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
    // By ID: a membership refresh replaces the descriptor a card, or a menu
    // opened from it, was built with. The revision is checked below.
    if (!allHomeVaults ||
        !vaults.any((v) => v.id == vault.id && v.status == 'active') ||
        !homeIncludesVault(vault.id)) {
      return null;
    }
    if (currentVaultId == vault.id) {
      await homeRecordsSettled;
    } else {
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

  /// Leaves no decrypted card behind: for lock, sign-out and disposal.
  @protected
  void clearHomeVaults() {
    _resetHomeSource();
    _homeCatalog.clear();
    _homeWindows = null;
    final hold = _homeHold;
    _homeHold = null;
    if (hold != null && !hold._done.isCompleted) hold._done.complete();
  }

  void _resetHomeSource() {
    _homeFilter = VaultScopeFilter.all;
    _homeSourceChosen = false;
    _homeRefreshScope = null;
    _homeAccount = null;
    _homeRequest++;
    homeVaultsLoading = false;
    _homeRefreshRequested = false;
    _loadingHomeVaults.clear();
    homeVaultFailures.clear();
  }

  Future<void> selectHomeVault(String? vaultId) async {
    if (vaultId == null && allHomeVaults) {
      filterHomeVaults(VaultScopeFilter.all);
      return;
    }
    _resetHomeSource();
    // The chosen Vault keeps its cards while its own records load.
    _homeCatalog.removeWhere((id, _) => id != vaultId);
    _homeSourceChosen = true;
    if (vaultId != null) {
      if (activeVault?.id == vaultId) _homeCatalog.clear();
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
    final listed = {
      for (final vault in list)
        if (vault.status == 'active') vault.id,
    };
    // Cards of the other Vaults stay until their own result replaces them.
    _homeCatalog.removeWhere(
      (id, _) =>
          !listed.contains(id) || (id == currentVaultId && !homeRecordsLoading),
    );
    homeVaultFailures.removeWhere(
      (id) => id == currentVaultId || !listed.contains(id),
    );
    homeVaultsLoading = true;
    _homeRefreshRequested = manual;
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
          homeVaultFailures.remove(vault.id);
        } catch (_) {
          if (!current()) return;
          // A membership refresh took over the keys while this Vault was
          // read. It decides about the access and has Home read it again.
          if (!membershipRefreshActive) {
            _homeCatalog.remove(vault.id);
            homeVaultFailures.add(vault.id);
          }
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
        _homeRefreshRequested = false;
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
