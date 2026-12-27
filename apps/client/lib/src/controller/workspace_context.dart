import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:sodium/sodium_sumo.dart';

import '../../admin/admin_session.dart';
import '../../api/api_client.dart';
import '../../auth/session_credentials.dart';
import '../../auth/session_exit.dart';
import '../../auth/session_refresh_service.dart';
import '../../cloud/host_writeback.dart';
import '../../crypto/account_recovery_crypto.dart'
    hide decodeBase64Url, encodeBase64Url;
import '../../domain/host_sort.dart';
import '../../domain/models.dart';
import '../../l10n/l10n.dart';
import '../../mobile_push/mobile_push_controller.dart';
import '../../remote_access/core/remote_access_controller.dart';
import '../../storage/client_database.dart';
import '../../storage/database_quarantine.dart';
import '../../storage/offline_host_directory_cache.dart';
import '../../storage/secure_store.dart';
import '../../sync/auto_sync.dart';
import '../../sync/sync_hint_client.dart';
import '../../sync/sync_repository.dart';
import '../../terminal/terminal_join_host.dart';
import '../../workspace/workspace_panes.dart';
import 'records/record_state.dart';
import 'session/messages.dart';
import 'session/session_state.dart';
import 'sync/sync_state.dart';
import 'terminal/tab_state.dart';
import 'vault/vault_state.dart';
import 'vault/workspace_keys.dart';

/// State and operations shared by the feature controllers of one window.
abstract class WorkspaceContext extends ChangeNotifier
    with
        AdminSession,
        WorkspaceMessages,
        SessionState,
        VaultState,
        WorkspaceKeyOwner,
        RecordState,
        SyncState,
        TabState
    implements CloudHostWriteback {
  RemoteAccessController get remoteAccess;
  SodiumSumo get sodium;
  AccountRecoveryCrypto get recoveryCrypto;
  ClientDatabase get database;
  ClientSecureStore get secureStore;
  @protected
  MobilePushController get mobilePush;
  @protected
  TerminalJoinHost? get terminalJoinHost;
  @protected
  set terminalJoinHost(TerminalJoinHost? value);
  @protected
  WorkspacePanes get workspacePanes;
  @protected
  SessionRefreshService get credentialRefresh;
  @protected
  AutoSyncCoordinator get automaticSync;
  @protected
  SyncHintClient get syncHints;
  @protected
  SessionRefreshLock get sessionRefreshLock;
  @protected
  OfflineHostDirectoryCache get offlineDirectory;
  @protected
  Future<void> cacheOfflineHosts({bool force = false});
  @protected
  Future<void> loadVaults(
    AuthSession? auth, {
    String? preferredVaultId,
    Object? expectedSelection,
  });
  @protected
  Future<void> refreshRecoveryContextsAndUpload();
  @protected
  Future<void> buildRepository({
    bool waitForPreviousRepositoryDrain = true,
    int? expectedVaultSelectionGeneration,
  });
  Future<void> reloadRecords();
  @protected
  SessionCredentials sessionCredentialsFor(AuthSession auth);
  @internal
  Future<bool> refreshSessionForSyncHint({
    bool duringUnlock = false,
    bool force = true,
  });
  Future<void> refreshSyncStatus({bool keepStatus = false});

  String? get hostSortScope => hostSortScopeFor(activeVault?.id);

  String? hostSortScopeFor(String? vaultId) {
    final accountId = currentAccountId;
    final server = api?.baseUrl ?? serverUrl;
    if (accountId == null || vaultId == null || server == null) return null;
    return cloudHostSortScope(server, accountId, vaultId);
  }

  void noteHostRequested(HostRecord host) {
    if (workspaceLocked) return;
    HostSortController.instance.requested(hostSortScope, [host.id]);
  }

  @protected
  @override
  SessionScope? currentSessionScope() {
    final base = api?.baseUrl;
    final current = session;
    if (base == null || current == null) return null;
    return SessionScope(
      serverNamespace: secureStorageNamespace(base),
      accountId: current.accountId,
      deviceId: current.deviceId,
    );
  }

  /// A login owns all its Vaults. Rotation of the access token keeps it alive.
  /// Locking and unlocking the same account still expires the operation.
  @protected
  bool Function() pinUnlockedSession() {
    final owner = workspaceOwner;
    final generation = authScopeToken;
    final principal = vaultPrincipal?.accountId;
    final device = identity?.deviceId;
    final receiver = lockedReceive.generation;
    final available = !workspaceDisposed && !workspaceLocked;
    return () =>
        available &&
        !workspaceDisposed &&
        !workspaceLocked &&
        owner == workspaceOwner &&
        generation == authScopeToken &&
        vaultPrincipal?.accountId == principal &&
        identity?.deviceId == device &&
        lockedReceive.generation == receiver;
  }

  /// Capture before waiting. Returning to the same Vault is a new selection.
  @protected
  bool Function() pinWorkspaceScope() {
    final currentLogin = pinUnlockedSession();
    final selected = selectionGenerationCounter;
    final vaultId = activeVault?.id;
    return () =>
        currentLogin() &&
        selected == selectionGenerationCounter &&
        activeVault?.id == vaultId;
  }

  @protected
  final logoutOperation = SessionOperation<void>();

  @protected
  final lockOperation = SessionOperation<void>();

  @protected
  final clearOperation = SessionOperation<bool>();

  @protected
  bool get exiting =>
      logoutOperation.active(workspaceOwner) != null ||
      clearOperation.active(workspaceOwner) != null;

  @protected
  late final sessionExit = SessionExit(secureStore, sessionRefreshLock);

  @protected
  SyncRepository requireRepository() =>
      WorkspaceKeys.of(this).repository ??
      (throw StateError(currentL10n.unlockTheVaultFirst));

  @protected
  void assertEditsAllowed({bool requireWritableVault = false}) {
    if (workspaceLocked) {
      throw StateError(currentL10n.localChangesAreBlockedWhileThe);
    }
    if (snapshotRecoveryActive) {
      throw StateError(currentL10n.localChangesArePausedDuringSnapshot);
    }
    if (membershipRefreshActive) {
      throw StateError(currentL10n.refreshingVaultMembershipTryChangingIt);
    }
    if (vaultMembershipBusy || vaultMembershipChangeActive) {
      throw StateError(currentL10n.localChangesArePausedDuringThe);
    }
    if (requireWritableVault && activeVault?.canWrite == false) {
      throw StateError(currentL10n.thisVaultIsInItsDeletion2);
    }
  }

  @protected
  Object? syncNowScope() => (
    api,
    session?.accountId,
    identity?.deviceId,
    activeVault?.id,
    selectionGenerationCounter,
  );

  @protected
  void onDatabaseQuarantineChanged() {
    if (!databaseRecoveryRequired) return;
    automaticSync.stop();
    syncHints.stop();
    stopVaultPresence(clearState: true);
    syncPasses.cancelFollowUp();
    errorMessage = const DatabaseRecoveryRequiredException().toString();
    notifyListeners();
  }
}
