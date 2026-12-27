import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../api/api_client.dart';
import '../../../api/browser_offline_signal.dart';
import '../../../api/insecure_server.dart';
import '../../../auth/instance_trust.dart';
import '../../../auth/remembered_session.dart';
import '../../../auth/session_startup.dart';
import '../../../cloud/offline_workspace.dart';
import '../../../controller/workspace_types.dart';
import '../../../crypto/vault_crypto.dart';
import '../../../l10n/l10n.dart';
import '../../../platform/server_hosted.dart';
import '../../../storage/offline_host_directory.dart';
import '../vault/workspace_keys.dart';
import '../workspace_context.dart';
import '../workspace_support.dart';
import 'session_contracts.dart';

/// Restores a saved session, with bounded offline retries and device key checks.
mixin SessionRestore on WorkspaceContext
    implements SessionRemoval, RecoveryStatus {
  PendingInstanceIdentityRecovery? get pendingInstanceIdentityRecovery;
  PendingInstanceReplacement? get pendingInstanceReplacement;
  @protected
  OfflineRestoreLifecycle get offlineRestore;
  WorkspaceContext? get cachedWorkspace;
  Future<void> configureServer(String value, {bool showBusy = true});
  Future<void> configureInsecureServer(String value, {bool showBusy = true});
  Future<void> configureHostedServer({bool showBusy = true});
  @protected
  Future<void> finishUnlockedWorkspace({void Function()? checkSession});
  @protected
  Future<void> lockWorkspace({
    bool forgetRememberedKey = true,
    bool duringRotation = false,
  });

  @protected
  void showOfflineRestore(String? base) {
    if (workspaceDisposed || offlineRestore.revoking) return;
    _offlineRestoreVisible = true;
    unawaited(offlineDirectory.read(base, notifyListenersIfAlive));
    if (session == null) unawaited(offlineRestore.show(base));
    notifyListeners();
  }

  @protected
  void endOfflineRestore() {
    ++_restoreGeneration;
    offlineRestoreDeadline?.cancel();
    offlineRestoreDeadline = null;
    _restoreRetry?.cancel();
    _restoreRetry = null;
    _restoreRetrySeconds = 3;
    _offlineRestoreVisible = false;
    offlineRestore.hide();
    offlineDirectory.hide();
  }

  bool restoringStoredSession = false;

  /// Whether it is known if a session was saved here. It stays false when
  /// the server or this device's storage couldn't be asked.
  bool storedSessionChecked = false;

  /// The account this device was last used with when the app started.
  String? lastDeviceAccountId;

  /// Whether [lastDeviceAccountId] is still being read.
  bool readingLastDeviceAccount = false;

  /// Restoring a saved session neither waits for this nor fails with it.
  Future<void> _readLastDeviceAccount(String baseUrl) async {
    readingLastDeviceAccount = true;
    try {
      lastDeviceAccountId =
          await secureStore.deviceAccountId(baseUrl) ??
          (await secureStore.sessionResumeHint(baseUrl))?.accountId;
    } on Object {
      lastDeviceAccountId = null;
    }
    readingLastDeviceAccount = false;
    if (!workspaceDisposed) notifyListeners();
  }

  Timer? _restoreRetry;
  int _restoreGeneration = 0;

  int _restoreRetrySeconds = 3;

  // Keep the offline view mounted while a retry is in flight. A slow
  // request can finish normally, without a second concurrent token rotation.
  @protected
  Timer? offlineRestoreDeadline;

  bool _offlineRestoreVisible = false;

  bool get waitingForSessionRestore => _offlineRestoreVisible;

  OfflineHostDirectory? get offlineHosts => offlineDirectory.visible;

  void cancelSessionRestoreRetry() {
    if (restoringStoredSession) return;
    endOfflineRestore();
    notifyListeners();
  }

  @protected
  bool serverUnavailable(Object error) =>
      isConnectionFailure(error) ||
      (error is ApiException &&
          !error.rejectsSession &&
          error.code != 'VAULT_ACCESS_REVOKED' &&
          (error.isRetryable ||
              error.statusCode == 401 ||
              error.statusCode == 403 ||
              error.code == 'INVALID_RESPONSE'));

  // Keep the sign-in form out of the way while a saved session awaits
  // verification. A retry always repeats instance pinning and the live check.
  void _waitForSessionRestore(String? base) {
    final generation = authScopeToken;
    errorMessage = currentL10n.couldntConnectToTheServer;
    showOfflineRestore(base);
    _restoreRetry = Timer(Duration(seconds: _restoreRetrySeconds), () {
      _restoreRetry = null;
      if (!workspaceDisposed &&
          authScopeToken == generation &&
          session == null) {
        unawaited(restoreLastServer());
      }
    });
    _restoreRetrySeconds = (_restoreRetrySeconds * 2).clamp(3, 30);
  }

  Future<void> restoreLastServer() async {
    if (offlineRestore.revoking) {
      await offlineRestore.drained;
      if (!waitingForSessionRestore) return;
    }
    if (restoringStoredSession || workspaceDisposed || session != null) {
      return;
    }
    final generation = _restoreGeneration;
    bool current() => !workspaceDisposed && generation == _restoreGeneration;
    _restoreRetry?.cancel();
    _restoreRetry = null;
    String? resumeBase;
    restoringStoredSession = true;
    notifyListeners();
    try {
      final saved = await secureStore.lastServerSelection();
      if (!current()) return;
      if (saved != null &&
          (!serverHostedClient ||
              serverOriginOf(saved.baseUrl) == serverHostedOrigin)) {
        resumeBase = saved.baseUrl;
        unawaited(_readLastDeviceAccount(saved.baseUrl));
      }
      if (resumeBase != null || serverHostedClient) {
        serverUrl = resumeBase ?? serverHostedOrigin;
        if (browserReportsOffline) {
          showOfflineRestore(resumeBase);
        } else if (!_offlineRestoreVisible) {
          offlineRestoreDeadline = Timer(const Duration(seconds: 4), () {
            if (restoringStoredSession) showOfflineRestore(resumeBase);
          });
        }
      }
      if (serverHostedClient) {
        // The browser build signs in to the server it was served by, never
        // to an address remembered from somewhere else. A session saved for
        // another address is left alone and simply not used here.
        await configureHostedServer(showBusy: false);
        if (!current()) return;
        if (resumeBase != null) await _restoreStoredSessionLocked();
        storedSessionChecked = true;
        return;
      }
      serverUrl = saved?.baseUrl;
      if (saved != null) {
        // The insecure-option choice is restored only together with the exact
        // address it was saved for.
        if (saved.allowInsecure) {
          await configureInsecureServer(saved.baseUrl, showBusy: false);
        } else {
          await configureServer(saved.baseUrl, showBusy: false);
        }
        if (!current()) return;
        await _restoreStoredSessionLocked();
      } else {
        notifyListeners();
      }
      storedSessionChecked = true;
    } on Object catch (error) {
      if (!current()) return;
      if (pendingInstanceIdentityRecovery != null) {
        errorMessage = instanceIdentityRecoveryMessage;
        notifyListeners();
        return;
      }
      if (error is InstanceReplacedException) {
        // Not a storage problem: say what actually happened so the user is
        // not sent to check browser settings.
        errorMessage = error.message;
        notifyListeners();
        return;
      }
      if (session == null &&
          (resumeBase != null || serverHostedClient) &&
          serverUnavailable(error)) {
        // An HTTP denial is not permission to display the cached directory.
        final unavailable =
            isConnectionFailure(error) ||
            (error is ApiException &&
                (error.statusCode >= 500 || error.statusCode == 408));
        _waitForSessionRestore(unavailable ? resumeBase : null);
        return;
      }
      // Keep implementation or platform details out of user-visible startup
      // errors. A storage failure should leave the server onboarding screen
      // available so the user can retry after adjusting browser settings.
      errorMessage = switch (error) {
        ApiTransportException() ||
        SyncReadTransportUnavailableException() ||
        TimeoutException() => currentL10n.couldntConnectToTheServer,
        ApiException(isRetryable: true) =>
          currentL10n.couldntConnectToTheServer,
        _ => currentL10n.couldntReadLocalSecuritySettingsCheck,
      };
      notifyListeners();
    } finally {
      offlineRestoreDeadline?.cancel();
      offlineRestoreDeadline = null;
      if (offlineRestore.revoking) await offlineRestore.drained;
      if (current() && _restoreRetry == null) endOfflineRestore();
      restoringStoredSession = false;
      if (!workspaceDisposed) notifyListeners();
    }
  }

  Future<void> _restoreStoredSessionLocked() async {
    final client = api;
    if (workspaceDisposed ||
        client == null ||
        stage != ClientStage.login ||
        pendingInstanceIdentityRecovery != null ||
        pendingInstanceReplacement != null ||
        session != null) {
      return;
    }
    final apiGeneration = serverSelectionGeneration;
    final authGeneration = loginGeneration;
    final restoreGeneration = _restoreGeneration;
    bool isCurrent() =>
        !workspaceDisposed &&
        !offlineRestore.revoking &&
        restoreGeneration == _restoreGeneration &&
        identical(api, client) &&
        serverSelectionGeneration == apiGeneration &&
        loginGeneration == authGeneration &&
        stage == ClientStage.login &&
        session == null;
    final hint = await secureStore.sessionResumeHint(client.baseUrl);
    if (hint == null || !isCurrent()) return;
    String? checkedToken;
    AccountProfile? verifiedProfile;
    try {
      verifiedProfile = await credentialRefresh.resume(
        client: client,
        hint: hint,
        isCurrent: isCurrent,
        onCheckedToken: (token) => checkedToken = token,
        publish: (credentials) {
          offlineDirectory.hide();
          signedInUsername = hint.username.trim().toLowerCase();
          session = AuthSession(
            accountId: credentials.accountId,
            deviceId: credentials.deviceId,
            accessToken: credentials.accessToken,
            refreshToken: credentials.refreshToken,
            expiresIn: credentials.accessExpiresAt
                .difference(DateTime.now().toUtc())
                .inSeconds
                .clamp(0, 86400),
            vaults: const [],
          );
          credentialRefresh.recordExpiry(credentials.accessExpiresAt);
          client.accessToken = credentials.accessToken;
          workspaceLocked = true;
          vaultLoadsBlocked = true;
          stage = ClientStage.workspace;
          errorMessage = null;
          noticeMessage = currentL10n.theSignInSessionWasRestored;
          notifyListeners();
        },
      );
    } catch (error) {
      if (!isCurrent()) {
        credentialRefresh.restoreAccessToken(client);
        return;
      }
      client.accessToken = null;
      if (serverUnavailable(error)) rethrow;
      // Stop showing records immediately, before the secure-store cleanup.
      offlineRestore.hide();
      offlineDirectory.hide();
      notifyListenersIfAlive();
      await offlineDirectory.discard(
        client.baseUrl,
        hint,
        checkedToken,
        isCurrent: isCurrent,
      );
      if (!isCurrent()) return;
      noticeMessage = null;
      notifyListeners();
      return;
    }
    if (verifiedProfile != null) {
      final cached = cachedWorkspace;
      final preferred =
          cached?.currentAccountId == hint.accountId &&
              cached?.identity?.deviceId == hint.deviceId &&
              cached?.api?.baseUrl == client.baseUrl
          ? cached?.currentVaultId
          : null;
      offlineRestore.hide();
      if (cached != null) notifyListenersIfAlive();
      await offlineRestore.drained;
      if (workspaceDisposed || loginGeneration != authGeneration) {
        return;
      }
      await _restoreRememberedWorkspace(
        client,
        verifiedProfile,
        authGeneration,
        hint,
        preferred,
      );
    }
  }

  late final _remembered = RememberedSession(
    secureStore,
    sessionRefreshLock,
    crypto,
    () => signedInUsername,
  );

  Future<Map<String, Object>?> _rememberedKeyBinding(AccountProfile profile) =>
      RememberedSession.keyBinding(instance, profile);

  // Only a verified, unlocked workspace can replace the signed catalog and
  // fallback directory. Neither contains decrypted Vault records or keys.
  @protected
  @override
  Future<void> cacheOfflineHosts({bool force = false}) async {
    final client = api;
    final profile = account;
    final auth = session;
    final info = instance;
    final username = signedInUsername;
    if (client == null ||
        auth == null ||
        profile == null ||
        username == null ||
        info == null ||
        info.signingPublicKey.isEmpty ||
        workspaceLocked ||
        identity?.deviceId != auth.deviceId ||
        profile.accountId != auth.accountId ||
        profile.deviceId != auth.deviceId ||
        WorkspaceKeys.of(this).account == null ||
        vaultRecordsLoadedFor != activeVault?.id) {
      return;
    }
    final generation = authScopeToken;
    final vault = activeVault;
    final selection = selectionGenerationCounter;
    final hint = RememberedSession.hintFor(username, auth);
    final verified = vaultCatalog.verified;
    final descriptors = vaultCatalog.descriptors;
    await offlineDirectory.write(
      baseUrl: client.baseUrl,
      hint: hint,
      catalog: RememberedSession.catalog(
        hint: hint,
        instance: info,
        descriptors: descriptors,
        verified: verified,
        selected: vault?.id,
      ),
      refreshToken: auth.refreshToken,
      signingPublicKey: info.signingPublicKey,
      scope: (generation, vault?.id, verified, descriptors),
      vaultName: currentVaultName,
      hosts: vault?.status == 'active' ? hosts : const [],
      binding: () => _rememberedKeyBinding(profile),
      isCurrent: () =>
          !workspaceDisposed &&
          authScopeToken == generation &&
          selectionGenerationCounter == selection &&
          identical(activeVault, vault) &&
          identical(vaultCatalog.verified, verified) &&
          identical(vaultCatalog.descriptors, descriptors) &&
          identical(session, auth) &&
          identical(api, client) &&
          !workspaceLocked,
      force: force,
    );
  }

  @protected
  Future<void> rememberAccountKey() async {
    final client = api;
    final profile = account;
    final key = WorkspaceKeys.of(this).account;
    final auth = session;
    if (client == null ||
        profile == null ||
        key == null ||
        auth == null ||
        profile.accountId != auth.accountId ||
        profile.deviceId != auth.deviceId ||
        identity?.deviceId != auth.deviceId ||
        workspaceLocked) {
      return;
    }
    final generation = loginGeneration;
    final binding = await _rememberedKeyBinding(profile);
    if (binding == null) return;
    try {
      await _remembered.saveKey(
        baseUrl: client.baseUrl,
        auth: auth,
        binding: binding,
        key: key,
        isCurrent: () =>
            !workspaceDisposed &&
            identical(api, client) &&
            identical(session, auth) &&
            loginGeneration == generation &&
            !workspaceLocked &&
            identical(WorkspaceKeys.of(this).account, key),
      );
      await cacheOfflineHosts(force: true);
    } catch (_) {
      // OS keychain availability must not prevent a successful manual unlock.
    }
  }

  Future<void> _restoreRememberedWorkspace(
    ApiClient client,
    AccountProfile profile,
    int generation,
    SessionResumeHint hint,
    String? preferredVaultId,
  ) async {
    final auth = session;
    if (auth == null) return;
    bool current() =>
        !workspaceDisposed &&
        identical(api, client) &&
        identical(session, auth) &&
        loginGeneration == generation &&
        workspaceLocked;
    Future<void> discardDirectory() => offlineDirectory.discard(
      client.baseUrl,
      hint,
      auth.refreshToken,
      isCurrent: current,
    );
    var completed = false;
    DeviceIdentity? installedIdentity;
    try {
      final binding = await _rememberedKeyBinding(profile);
      if (binding == null || !current()) return;
      await _remembered.restoreKey(
        baseUrl: client.baseUrl,
        auth: auth,
        binding: binding,
        isCurrent: current,
        install: (device, key) {
          account = profile;
          identity?.dispose();
          identity = device;
          WorkspaceKeys.of(this).replaceAccount(key);
          installedIdentity = device;
        },
      );
      if (!current()) return;
      if (installedIdentity == null) {
        await discardDirectory();
        return;
      }
      vaultLoadsBlocked = false;
      await loadVaults(auth, preferredVaultId: preferredVaultId);
      if (!current()) return;
      accountRecoveryStatus = profile.recoveryStatus;
      await finishUnlockedWorkspace();
      completed = true;
      noticeMessage = null;
    } catch (error) {
      if (installedIdentity != null && current() && serverUnavailable(error)) {
        // The live account check succeeded, but hydration lost the network.
        // Retire the partial workspace without deleting the saved login.
        final cleared = await clearLocalAuthenticatedState(
          expectedSession: auth,
          expectedApi: client,
          expectedBase: client.baseUrl,
          expectedUsername: signedInUsername,
          removeMobilePushEndpoint: false,
          preserveStoredSession: true,
        );
        if (cleared) rethrow;
      }
      if (current()) {
        await discardDirectory();
      }
      // A missing or stale native record leaves manual unlock available.
    } finally {
      if (installedIdentity != null &&
          !completed &&
          !workspaceDisposed &&
          identical(api, client) &&
          identical(identity, installedIdentity) &&
          loginGeneration == generation) {
        // Drain a partially hydrated repository before retiring its keys, but
        // never revoke credentials that another window may have just rotated.
        workspaceLocked = false;
        await lockWorkspace(forgetRememberedKey: false);
      }
    }
  }

  @protected
  Future<void> rememberAuthenticatedSession(
    String username,
    AuthSession auth,
    ApiClient client,
  ) async {
    bool isCurrent() =>
        !workspaceDisposed &&
        identical(api, client) &&
        session?.accountId == auth.accountId &&
        session?.deviceId == auth.deviceId;
    if (!isCurrent()) return;
    try {
      await _remembered.saveHint(
        baseUrl: client.baseUrl,
        username: username,
        auth: auth,
        isCurrent: isCurrent,
      );
    } catch (_) {
      if (isCurrent()) noticeMessage = currentL10n.thisSignInCanContinueBut;
    }
    if (isCurrent()) await rememberAccountKey();
  }

  /// The development-only permission of the server in use, or null. Bound to
  /// that server's origin; a different or newly configured server never
  /// inherits it.
  InsecureServerPermission? get insecureServer => api?.insecureServer;
}
