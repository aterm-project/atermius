import 'dart:async';

import 'package:flutter/foundation.dart';

import 'admin/accounts.dart';
import 'admin/jobs.dart';
import 'admin/vaults_and_audit.dart';
import 'auth/session_credentials.dart';
import 'cloud/offline_workspace.dart';
import 'controller/cloud_workspace.dart';
import 'controller/credential_workspace.dart';
import 'controller/import_workspace.dart';
import 'controller/navigation_workspace.dart';
import 'controller/terminal_workspace.dart';
import 'controller/wallpaper_workspace.dart';
import 'controller/workspace_types.dart';
import 'domain/models.dart';
import 'l10n/l10n.dart';
import 'remote_access/core/control_socket.dart' show RemoteSocketConnector;
import 'remote_access/core/remote_access_api.dart' show RemoteAccessApi;
import 'remote_access/core/remote_access_host.dart';
import 'remote_access/core/remote_security_suite.dart';
import 'src/controller/account/account_deletion.dart';
import 'src/controller/account/account_security.dart';
import 'src/controller/account/recovery_settings.dart';
import 'src/controller/devices/device_directory.dart';
import 'src/controller/devices/device_enrollment.dart';
import 'src/controller/layout/saved_workspaces.dart';
import 'src/controller/layout/workspace_preferences.dart';
import 'src/controller/records/host_attachments.dart';
import 'src/controller/records/host_edits.dart';
import 'src/controller/records/host_trust.dart';
import 'src/controller/records/record_projection.dart';
import 'src/controller/records/reference_edits.dart';
import 'src/controller/records/revision_history.dart';
import 'src/controller/session/credential_refresh.dart';
import 'src/controller/session/server_selection.dart';
import 'src/controller/session/session_exit.dart';
import 'src/controller/session/session_restore.dart';
import 'src/controller/session/sign_in.dart';
import 'src/controller/session/workspace_lock.dart';
import 'src/controller/sync/activity_log.dart';
import 'src/controller/sync/background_sync.dart';
import 'src/controller/sync/conflicts.dart';
import 'src/controller/sync/portable_archive.dart';
import 'src/controller/sync/snapshot_recovery.dart';
import 'src/controller/sync/synchronization.dart';
import 'src/controller/terminal/collaboration.dart';
import 'src/controller/terminal/commands.dart';
import 'src/controller/terminal/connection_sources.dart';
import 'src/controller/terminal/remote_bindings.dart';
import 'src/controller/terminal/remote_sessions.dart';
import 'src/controller/terminal/server_sessions.dart';
import 'src/controller/terminal/ssh_connections.dart';
import 'src/controller/terminal/tab_lifecycle.dart';
import 'src/controller/terminal/transports.dart';
import 'src/controller/vault/home_directory.dart';
import 'src/controller/vault/membership.dart';
import 'src/controller/vault/membership_refresh.dart';
import 'src/controller/vault/vault_loading.dart';
import 'src/controller/vault/vault_management.dart';
import 'src/controller/vault/vault_selection.dart';
import 'src/controller/workspace_dependencies.dart';
import 'src/controller/workspace_navigation.dart';
import 'src/controller/workspace_support.dart';
import 'storage/database_quarantine.dart';
import 'storage/offline_host_directory_cache.dart';
import 'storage/offline_vault_catalog.dart';
import 'storage/sync_preference_store.dart';

export 'auth/account_recovery_settings.dart' show AccountRecoverySetupResult;
export 'auth/full_account_recovery.dart' show AccountRecoveryPreparation;
export 'auth/instance_trust.dart'
    show
        InstanceIdentityRecoveryRequiredException,
        InstanceReplacedException,
        PendingInstanceIdentityRecovery,
        PendingInstanceReplacement;
export 'auth/password_keyring.dart' show PasswordVaultKeyUnavailableException;
export 'controller/workspace_types.dart';
export 'domain/host_credential.dart'
    show HostCredentialResolution, HostCredentialSource;
export 'ssh/known_host_trust.dart' show KnownHostTrustStatusForTesting;
export 'ssh/native_ssh_connection.dart'
    show
        SshConnectorForTesting,
        SshConnectorWithJumpForTesting,
        SshConnectorWithRouteForTesting,
        SshConnectorWithUserInfoForTesting,
        SshConnectorWithCancellationForTesting;
export 'sync/automatic_sync_preference.dart' show AutomaticSyncPreferenceState;
export 'sync/sync_now.dart' show SyncNowOutcome, SyncNowResult;
export 'terminal/snippet_execution_service.dart'
    show SnippetBatchTargetOutcome, SnippetExecCompletionUnknownException;
export 'terminal/terminal_tab_session.dart'
    show
        KnownHostApprovalRequest,
        RemoteSpawnOtherQuestion,
        TerminalTabSession,
        VerifiedTerminalHostKey;
export 'workspace/preference_state.dart' show WorkspacePreferenceSaveOutcome;

/// Composes the workspace, installs its observers and owns final teardown.
class AppController extends WorkspaceDependencies
    with
        CredentialRefresh,
        ServerSelection,
        SessionRestore,
        AccountSignIn,
        AccountSecurity,
        AccountDeletion,
        RecoverySettings,
        WorkspaceLock,
        WorkspaceExit,
        VaultLoading,
        HomeDirectory,
        VaultSelection,
        MembershipActions,
        MembershipRefresh,
        VaultManagement,
        DeviceDirectory,
        DeviceEnrollment,
        RecordProjection,
        HostEdits,
        ReferenceEdits,
        HostAttachments,
        RevisionHistory,
        HostTrust,
        SavedWorkspaces,
        WorkspaceSettings,
        Synchronization,
        ConflictResolution,
        SnapshotRecovery,
        PortableArchives,
        ActivityLog,
        BackgroundSync,
        RemoteSessions,
        SessionCollaboration,
        ConnectionSources,
        SshConnections,
        TabLifecycle,
        WorkspaceTransports,
        ServerSessions,
        TerminalCommands,
        WorkspaceNavigation,
        RemoteBindings
    implements
        MigrationWorkspace,
        RecordImportWorkspace,
        WallpaperWorkspace,
        CredentialVisibilityWorkspace,
        CredentialEscrowAdminWorkspace,
        NavigationWorkspace,
        TerminalWorkspace,
        CloudAccessWorkspace {
  // Preserve the existing page-size constants for consumers of this facade.
  static const int adminVaultPageSize = AdminVaultsAndAudit.adminVaultPageSize;

  static const int adminMaintenanceJobsPageSize =
      AdminJobs.adminMaintenanceJobsPageSize;

  static const int adminRestoreSourcePageSize =
      AdminJobs.adminRestoreSourcePageSize;

  static const int adminAccountPageSize = AdminAccounts.adminAccountPageSize;

  static const int adminAccountInvitationsPageSize =
      AdminAccounts.adminAccountInvitationsPageSize;

  AppController({
    required super.sodium,
    required super.database,
    required super.secureStore,
    @visibleForTesting super.repositoryForTesting,
    @visibleForTesting super.shellHistoryVaultKeyForTesting,
    @visibleForTesting super.knownHostDecisionLockForTesting,
    @visibleForTesting super.loadRecordsForTesting,
    @visibleForTesting super.beforeHostEditorSaveForTesting,
    @visibleForTesting super.beforeVaultReferenceWriteForTesting,
    @visibleForTesting super.sessionUpdateNotifierForTesting,
    @visibleForTesting super.sessionRefreshLockForTesting,
    @visibleForTesting super.sshConnectorForTesting,
    @visibleForTesting super.sshConnectorWithJumpForTesting,
    @visibleForTesting super.sshConnectorWithRouteForTesting,
    @visibleForTesting super.sshConnectorWithUserInfoForTesting,
    @visibleForTesting super.sshConnectorWithCancellationForTesting,
    @visibleForTesting super.knownHostTrustStatusForTesting,
    @visibleForTesting super.tmuxServiceForTesting,
    @visibleForTesting super.nowForTesting,
    @visibleForTesting super.vaultPresenceHeartbeatIntervalForTesting,
    @visibleForTesting super.membersPresenceRefreshIntervalForTesting,
    @visibleForTesting super.adminRestorePollIntervalForTesting,
    @visibleForTesting super.adminRestorePollMaxAttemptsForTesting,
    @visibleForTesting super.apiClientFactoryForTesting,
    @visibleForTesting super.insecureApiClientFactoryForTesting,
    @visibleForTesting super.mobilePushRegistrationForTesting,
    @visibleForTesting super.mobilePushAutoSyncForTesting,
    @visibleForTesting super.desktopConnectionForTesting,
    @visibleForTesting super.remoteAccessStoragePathForTesting,
    @visibleForTesting
    RemoteSecuritySuiteFactory? remoteSecuritySuiteFactoryForTesting,
    @visibleForTesting
    RemoteAccessApi Function(RemoteAccessHost host)? remoteAccessApiForTesting,
    @visibleForTesting RemoteSocketConnector? remoteSocketConnectorForTesting,
    @visibleForTesting super.remoteEgressRequesterForTesting,
    @visibleForTesting super.serverSourceAckStoreForTesting,
    SyncPreferenceStore? syncPreferenceStore,
  }) : remoteAccessApiFactory = remoteAccessApiForTesting {
    configureBackgroundSync(syncPreferenceStore, syncOverride);
    databaseQuarantineRegistry.addListener(onDatabaseQuarantineChanged);
    addListener(syncHostActivity);
    addListener(syncTerminalJoin);
    onDatabaseQuarantineChanged();
    observeCredentials();
    if (syncPreferenceStore != null) {
      unawaited(automaticSyncSettings.load());
    }
    initializeRemoteAccess(
      security: remoteSecuritySuiteFactoryForTesting,
      connector: remoteSocketConnectorForTesting,
    );
  }

  @protected
  @override
  final RemoteAccessApi Function(RemoteAccessHost host)? remoteAccessApiFactory;

  @protected
  @override
  late final offlineDirectory = OfflineHostDirectoryCache(
    secureStore,
    sessionRefreshLock,
  );

  late final _offlineWorkspace = OfflineWorkspaceRestore<_CachedWorkspace>(
    store: secureStore,
    lock: sessionRefreshLock,
    createView: (base, grant, catalog) =>
        _CachedWorkspace(this, base, grant, catalog),
    isWaiting: () =>
        !workspaceDisposed && waitingForSessionRestore && session == null,
    onChanged: notifyListenersIfAlive,
    onRevoked: offlineDirectory.hide,
    onLogout: () {
      // The cached view can sign out while a scheduled retry is in flight.
      endOfflineRestore();
      notifyListenersIfAlive();
    },
    onRevocationError: () {
      if (workspaceDisposed) return;
      endOfflineRestore();
      errorMessage = currentL10n.theWorkspaceIsLockedButThis;
      notifyListeners();
    },
  );

  @protected
  @override
  OfflineRestoreLifecycle get offlineRestore => _offlineWorkspace;

  @override
  AppController? get cachedWorkspace => _offlineWorkspace.visible;

  /// The protocol a terminal pane opens for a multi-protocol host.
  static HostRecord terminalViewOf(HostRecord host) =>
      terminalProtocolView(host);

  bool _disposed = false;
  @protected
  @override
  bool get workspaceDisposed => _disposed;

  Future<void> _disposeComplete = Future<void>.value();

  /// Stops this window's cloud activity before opening another workspace mode.
  Future<void>? _workspaceClose;

  Future<void> closeWorkspace() => _workspaceClose ??= _closeWorkspace();

  Future<void> _closeWorkspace() async {
    await disposeAndDrain();
    await database.close();
  }

  /// Retire this controller without closing the database shared with a
  /// replacement workspace. Await this before handing off its storage.
  Future<void> disposeAndDrain() {
    dispose();
    return _disposeComplete;
  }

  @override
  void dispose() {
    if (workspaceDisposed) return;
    final pendingSync = syncPasses.activeCompletion;
    final signOut = logoutRevocation?.run();
    _disposed = true;
    cancelVaultReads();
    stopBackgroundSync();
    endOfflineRestore();
    terminalJoinHost?.dispose();
    if (hostActivityStarted) hostActivity.dispose();
    sessionLogScope.dispose();
    vaultLoadsBlocked = true;
    verifiedSignerDirectoryCache.invalidate();
    offlineDirectory.invalidate();
    ++loginGeneration;
    ++vaultLoadGeneration;
    recoverySyncRequested = false;
    clearHomeVaults();
    ++selectionRequestGeneration;
    ++selectionGenerationCounter;
    ++repositoryBuildGeneration;
    syncing = false;
    syncPasses.detach();
    final pushShutdown = mobilePush.invalidate();
    instanceTrust.discard();
    databaseQuarantineRegistry.removeListener(onDatabaseQuarantineChanged);
    automaticSync.stop();
    syncHints.stop();
    deviceActivity.stop();
    stopRemoteAccess();
    stopVaultPresence(clearState: true);
    resetInstanceAdministration();
    final observerShutdown = stopCredentialObservation();
    final terminalShutdown = disconnectAllTerminalTabs();
    final recoveryShutdown = cancelPreparedAccountRecovery(
      force: true,
      clearStoredPending: false,
    );
    _disposeComplete = retireWorkspaceInBackground(
      jobs: [
        ?pendingSync,
        if (signOut != null) signOut.then<void>((_) {}),
        pushShutdown,
        observerShutdown,
        sourceAcknowledgements.close(),
        recoveryShutdown,
        terminalShutdown,
        lockedReceive.drain(),
      ],
    );
    // Synchronous Widget.dispose callers cannot await the drain. closeWorkspace
    // still observes any failure and no uncertified drain erases a live key.
    unawaited(_disposeComplete.catchError((Object _) {}));
    api?.close();
    super.dispose();
  }
}

/// Reuses the normal verifier and tab lifecycle for a borrowed local database.
class _CachedWorkspace extends AppController implements OfflineWorkspaceView {
  _CachedWorkspace(this.owner, this.base, this.grant, this.cachedVaultSource)
    : super(
        sodium: owner.sodium,
        database: owner.database,
        secureStore: owner.secureStore,
        sshConnectorForTesting: owner.sshConnectorForTesting,
      );

  final AppController owner;
  @override
  final String base;
  @override
  final String grant;
  @override
  final OfflineVaultCatalog cachedVaultSource;

  @override
  Future<void> open() async {
    final saved = await secureStore.lastServerSelection();
    if (workspaceDisposed || saved == null || saved.baseUrl != base) {
      throw const SessionRecoveryRequiredException();
    }
    serverUrl = base;
    api = offlineWorkspaceApi(base, allowInsecure: saved.allowInsecure);
    instance = cachedVaultSource.instance;
    offlineScope = authScopeToken;
    final device = await secureStore.loadDevice(base, crypto);
    if (device == null ||
        device.deviceId != cachedVaultSource.hint.deviceId ||
        workspaceDisposed) {
      device?.dispose();
      throw const SessionRecoveryRequiredException();
    }
    identity = device;
    await loadVaults(null, preferredVaultId: cachedVaultSource.selected);
    if (workspaceDisposed || activeVault == null) {
      throw const SessionRecoveryRequiredException();
    }
    stage = ClientStage.workspace;
    await buildRepository();
    if (workspaceDisposed) return;
    await reloadRecords();
    if (!workspaceDisposed) await refreshSyncStatus();
  }

  @override
  Future<void> lock() => owner._offlineWorkspace.revoke(this, logout: false);

  @override
  Future<void> logout() => owner._offlineWorkspace.revoke(this, logout: true);

  @override
  Future<void> closeWorkspace() {
    workspaceLocked = true;
    clearVaultWorkspaceProjection();
    return disposeAndDrain();
  }
}
