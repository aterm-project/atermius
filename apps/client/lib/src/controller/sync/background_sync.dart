import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../api/api_client.dart';
import '../../../api/browser_offline_signal.dart';
import '../../../controller/workspace_types.dart';
import '../../../l10n/l10n.dart';
import '../../../mobile_push/mobile_push_controller.dart';
import '../../../mobile_push/mobile_push_registration.dart';
import '../../../storage/sync_preference_store.dart';
import '../../../sync/auto_sync.dart';
import '../../../sync/automatic_sync_preference.dart';
import '../../../sync/sync_hint_client.dart';
import '../../../sync/sync_hint_dispatcher.dart';
import '../../../sync/sync_hint_socket_factory.dart';
import '../../../sync/sync_now.dart';
import '../../../vault/device_activity.dart';
import '../session/session_contracts.dart';
import '../vault/workspace_keys.dart';
import '../workspace_context.dart';
import '../workspace_support.dart';

/// Drives foreground, background and push-triggered synchronization.
mixin BackgroundSync on WorkspaceContext implements RestoreSession {
  @protected
  MobilePushRegistration get mobilePushRegistration;
  @protected
  Future<void> activateConfiguredServer(
    ApiClient candidate,
    InstanceInfo candidateInfo,
  );
  @protected
  Future<void> reloadVaultsForMembershipHint();
  bool get restoringStoredSession;
  @protected
  Timer? get offlineRestoreDeadline;
  @protected
  void showOfflineRestore(String? base);

  late final void Function() _stopConnectivityListener;

  @protected
  @override
  late final AutoSyncCoordinator automaticSync;

  @protected
  @override
  late final SyncHintClient syncHints;

  @protected
  late final AutomaticSyncPreference automaticSyncSettings;

  @protected
  void configureBackgroundSync(
    SyncPreferenceStore? syncPreferenceStore,
    Future<void> Function()? overrideSync,
  ) {
    automaticSyncSettings = AutomaticSyncPreference(
      store: syncPreferenceStore,
      applyGate: (active) => automaticSync.setUserEnabled(active),
      onChanged: notifyListeners,
    );
    automaticSync = AutoSyncCoordinator(
      isEnabled: () =>
          authenticated &&
          stage == ClientStage.workspace &&
          !databaseRecoveryRequired &&
          syncStatus != 'snapshot_too_large',
      synchronize: () => overrideSync?.call() ?? synchronizeAutomatically(),
      initialUserEnabled: automaticSyncActive,
    );
    syncHints = SyncHintClient(
      fetchTicket: () async =>
          (await requireApi().createNotificationTicket()).ticket,
      onHint: handleSyncHint,
      onTerminalJoin: () => terminalJoinHost?.wake(),
      refreshSession: refreshSessionForSyncHint,
      // The hint socket goes to the account server, so it gets the same
      // development-only permission. It is scoped to that server's origin and
      // is ignored for any other address.
      connect: (uri, {required origin}) => connectSyncHintSocket(
        uri,
        origin: origin,
        insecure: api?.insecureServer,
      ),
    );
    _stopConnectivityListener = listenToBrowserConnectivity((online) {
      if (workspaceDisposed) return;
      if (online && waitingForSessionRestore) {
        unawaited(restoreLastServer());
      } else if (online && authenticated && !restoringStoredSession) {
        unawaited(automaticSync.foregroundResumed());
      } else if (!online &&
          restoringStoredSession &&
          offlineRestoreDeadline != null) {
        showOfflineRestore(serverUrl);
      }
      notifyListeners();
    });
  }

  @protected
  void stopBackgroundSync() {
    automaticSyncSettings.dispose();
    syncNowCoordinator.dispose();
    _stopConnectivityListener();
  }

  @protected
  @override
  late final mobilePush = MobilePushController(
    registration: mobilePushRegistration,
    secureStore: secureStore,
    current: () => (
      api: api,
      session: session,
      deviceId: identity?.deviceId,
      authenticated: authenticated,
      disposed: workspaceDisposed,
    ),
    onChanged: notifyListenersIfAlive,
    onNotice: showNotice,
    onSyncAvailable: () => handleSyncHint(SyncHint(vaultId: activeVault?.id)),
  );

  bool get mobilePushEnabled => mobilePush.enabled;

  @visibleForTesting
  set mobilePushEnabled(bool value) => mobilePush.enabled = value;

  bool get mobilePushBusy => mobilePush.busy;

  Future<void> setMobilePushEnabled(bool enabled) =>
      mobilePush.setEnabled(enabled);

  bool get mobilePushSupported => mobilePushRegistration.supported;

  bool get mobilePushConfigured => mobilePushRegistration.configured;

  @protected
  void startSyncHints() {
    if (usingCachedWorkspace) return;
    unawaited(remoteAccess.start());
    mobilePush.reconcile();
    deviceActivity.start();
    if (workspaceDisposed || lockedReceive.unlocking) {
      syncHints.stop();
      return;
    }
    final client = api;
    final info = instance;
    final auth = session;
    final currentIdentity = identity;
    final vault = activeVault;
    if (client == null ||
        info == null ||
        auth == null ||
        (currentIdentity == null && !workspaceLocked) ||
        vault == null ||
        stage != ClientStage.workspace ||
        !info.capabilities.contains('notifications')) {
      syncHints.stop();
      return;
    }
    syncHints.start(
      SyncHintScope(
        serverSpaceId: info.serverSpaceId,
        accountId: auth.accountId,
        deviceId: auth.deviceId,
        vaultId: vault.id,
        websocketUri: client.notificationsWebSocketUri(),
        origin: client.notificationsOrigin,
      ),
    );
  }

  @protected
  late final deviceActivity = DeviceActivity(
    current: () {
      final client = api;
      final auth = session;
      if (client == null ||
          auth == null ||
          stage != ClientStage.workspace ||
          workspaceDisposed ||
          instance?.capabilities.contains('device_activity') != true) {
        return null;
      }
      return (client: client, auth: auth);
    },
    controlAuthenticated: () => remoteAccess.controlAuthenticated,
    deviceName: () => remoteAccess.activityDeviceName,
    refreshSession: refreshSessionForSyncHint,
  );

  @protected
  late final hintDispatcher = SyncHintDispatcher(
    inWorkspace: () => authenticated && stage == ClientStage.workspace,
    isLocked: () => workspaceLocked,
    membershipBusy: () => vaultMembershipBusy || vaultMembershipChangeActive,
    pendingInvitation: () => vaultInvitationAcceptanceCompletion?.future,
    requireUnlock: () {
      syncStatus = 'unlock_required';
      errorMessage = currentL10n.vaultMembershipChangedUnlockToVerify;
      automaticSync.stop();
      notifyListeners();
    },
    reloadMembership: reloadVaultsForMembershipHint,
    restartSubscriptions: () {
      startSyncHints();
      startVaultPresence();
    },
    requestSync: automaticSync.hintReceived,
    onReplayError: (error) {
      traceTeamLifecycle('rotation.hint_replay.error', error);
      if (!authenticated || stage != ClientStage.workspace) return;
      syncStatus = error is ApiException
          ? error.code.toLowerCase()
          : 'retry_wait';
      errorMessage = friendlyError(error);
      notifyListeners();
    },
  );

  @protected
  Future<void> handleSyncHint(SyncHint hint) => hintDispatcher.handle(hint);

  /// Lists the account's Vaults again after a membership change made here,
  /// the way a change from another device is; the selected Vault stays.
  Future<void> refreshVaultMemberships() => reloadVaultsForMembershipHint();

  @visibleForTesting
  Future<void> reloadVaultsForTesting() => reloadVaultsForMembershipHint();

  @visibleForTesting
  Future<void> loadVaultsForTesting() {
    final auth = session;
    if (auth == null) {
      return Future<void>.error(StateError(currentL10n.noAuthenticatedSession));
    }
    return loadVaults(auth);
  }

  @visibleForTesting
  Future<void> activateConfiguredServerForTesting(
    ApiClient candidate,
    InstanceInfo candidateInfo,
  ) => activateConfiguredServer(candidate, candidateInfo);

  @visibleForTesting
  Future<void> handleSyncHintForTesting(SyncHint hint) => handleSyncHint(hint);

  @visibleForTesting
  Future<void> restoreMobilePushRegistrationForTesting() =>
      mobilePush.restore();

  @visibleForTesting
  bool get membershipRefreshActiveForTesting => membershipRefreshActive;

  @visibleForTesting
  Uint8List? vaultKeyForTesting(String vaultId) =>
      WorkspaceKeys.of(this).vaults.active[vaultId];

  @visibleForTesting
  Future<void>? get deferredSyncHintReplayForTesting =>
      hintDispatcher.lastReplay;

  AutomaticSyncPreferenceState get automaticSyncPreference =>
      automaticSyncSettings.state;

  set automaticSyncPreference(AutomaticSyncPreferenceState value) =>
      automaticSyncSettings.state = value;

  bool get automaticSyncEnabled => automaticSyncSettings.enabled;

  set automaticSyncEnabled(bool value) => automaticSyncSettings.enabled = value;

  bool get automaticSyncSaving => automaticSyncSettings.saving;

  set automaticSyncSaving(bool value) => automaticSyncSettings.saving = value;

  bool get automaticSyncSaveFailed => automaticSyncSettings.saveFailed;

  set automaticSyncSaveFailed(bool value) =>
      automaticSyncSettings.saveFailed = value;

  bool get automaticSyncActive => automaticSyncSettings.active;

  @protected
  Future<void> synchronizeAutomatically() =>
      syncPasses.invoke(automatic: true, background: true);

  Future<bool> setAutomaticSyncEnabled(bool enabled) =>
      automaticSyncSettings.setEnabled(enabled);

  Future<void> retryAutomaticSyncPreference() => automaticSyncSettings.retry();

  @protected
  late final syncNowCoordinator = SyncNowCoordinator(
    readState: () => (
      scope: syncNowScope(),
      authenticated: authenticated,
      locked: workspaceLocked,
      status: syncStatus,
      unavailableCount: unavailableRecordCount,
      pendingCount: pendingCount,
    ),
    synchronize: () => synchronize(suppressSuccessNotice: true),
    onChanged: notifyListeners,
  );

  bool get syncNowRunning => syncNowCoordinator.running;

  set syncNowRunning(bool value) => syncNowCoordinator.running = value;

  Future<SyncNowResult> syncNow() => syncNowCoordinator.syncNow();
}
