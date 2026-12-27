part of '../app_controller.dart';

/// The startup verifier owns the network and credentials. The cached workspace
/// borrows its encrypted database, but cannot send even an anonymous request to
/// the account server. Native direct transports do not use this HTTP client.
class _OfflineTransport extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    throw ApiTransportException(method: request.method, path: request.url.path);
  }
}

class _CachedWorkspace extends AppController {
  _CachedWorkspace(this.owner, this.base, this.grant, this._cacheSource)
    : super(
        sodium: owner.app.sodium,
        database: owner.app.database,
        secureStore: owner.app.secureStore,
        sshConnectorForTesting: owner.app.sshConnectorForTesting,
      );

  final _OfflineWorkspaceRestore owner;
  final String base;
  final String grant;
  @override
  final OfflineVaultCatalog _cacheSource;

  Future<void> open() async {
    final saved = await secureStore.lastServerSelection();
    if (_controllerDisposed || saved == null || saved.baseUrl != base) {
      throw const SessionRecoveryRequiredException();
    }
    serverUrl = base;
    api = ApiClient(
      baseUrl: base,
      client: _OfflineTransport(),
      allowInsecure: saved.allowInsecure,
    );
    instance = _cacheSource.instance;
    _offlineScope = authScopeToken;
    final device = await secureStore.loadDevice(base, crypto);
    if (device == null ||
        device.deviceId != _cacheSource.hint.deviceId ||
        _controllerDisposed) {
      device?.dispose();
      throw const SessionRecoveryRequiredException();
    }
    identity = device;
    await _loadVaults(null, preferredVaultId: _cacheSource.selected);
    if (_controllerDisposed || activeVault == null) {
      throw const SessionRecoveryRequiredException();
    }
    stage = ClientStage.workspace;
    await _buildRepository();
    if (_controllerDisposed) return;
    await reloadRecords();
    if (!_controllerDisposed) await refreshSyncStatus();
  }

  @override
  Future<void> lock() => owner.revoke(this, logout: false);

  @override
  Future<void> logout() => owner.revoke(this, logout: true);

  @override
  Future<void> closeWorkspace() {
    workspaceLocked = true;
    _clearVaultWorkspaceProjection();
    dispose();
    return _disposeComplete;
  }
}

class _OfflineWorkspaceRestore {
  _OfflineWorkspaceRestore(this.app);
  final AppController app;
  int _generation = 0;
  _CachedWorkspace? visible;
  _CachedWorkspace? _opening;
  Future<void> drained = Future.value();
  StreamSubscription<SessionUpdateEvent>? _changes;

  void _retire(_CachedWorkspace? workspace) {
    if (workspace == null) return;
    final closing = workspace.closeWorkspace();
    drained = Future.wait([drained, closing]).then<void>((_) {});
  }

  void hide() {
    ++_generation;
    unawaited(_changes?.cancel());
    _changes = null;
    _retire(_opening);
    _opening = null;
    _retire(visible);
    visible = null;
  }

  Future<void> show(String? base) async {
    if (base == null || app._controllerDisposed) {
      hide();
      return;
    }
    if (_opening?.base == base) return;
    final generation = ++_generation;
    bool current() =>
        generation == _generation &&
        !app._controllerDisposed &&
        app.waitingForSessionRestore &&
        app.session == null;
    try {
      // An optional cache read must never hold up live session rotation.
      final saved = await app.secureStore.offlineVaults(base);
      if (!current()) return;
      if (saved == null) {
        hide();
        app._notifyListenersIfAlive();
        return;
      }
      if (visible?.base == base && visible?.grant == saved.grant) return;
      if (visible != null || _opening != null) {
        hide();
        app._notifyListenersIfAlive();
        await show(base);
        return;
      }
      await drained;
      if (!current()) return;
      final workspace = _opening = _CachedWorkspace(
        this,
        base,
        saved.grant,
        saved.catalog,
      );
      await workspace.open();
      if (!current()) return;
      // A lock, logout or account change can race keychain I/O and database
      // reads. No decrypted projection is published until the second check.
      await app._sessionRefreshLock.run(() async {
        if (!current()) return;
        final confirmed = await app.secureStore.offlineVaults(base);
        if (!current()) return;
        if (confirmed?.grant != saved.grant) {
          hide();
          return;
        }
        final scope = SessionScope(
          serverNamespace: secureStorageNamespace(base),
          accountId: saved.catalog.hint.accountId,
          deviceId: saved.catalog.hint.deviceId,
        );
        final notifier = workspace._sessionUpdateNotifier;
        if (notifier is ScopedSessionUpdateNotifier) {
          (notifier as ScopedSessionUpdateNotifier).watchScope(scope);
        }
        _changes = notifier.updates.listen((event) {
          if (event.scope == scope && identical(visible, workspace)) {
            unawaited(show(base));
          }
        });
        _opening = null;
        visible = workspace;
      });
      if (!current()) return;
      app._notifyListenersIfAlive();
    } on Object {
      if (!current()) return;
      hide();
      app._notifyListenersIfAlive();
    }
  }

  Future<void> revoke(
    _CachedWorkspace workspace, {
    required bool logout,
  }) async {
    if (!identical(workspace, visible)) return;
    final base = workspace.base;
    final hint = workspace._cacheSource.hint;
    hide();
    app._offlineDirectory.hide();
    app._notifyListenersIfAlive();
    try {
      await app._sessionRefreshLock.run(() async {
        final store = app.secureStore;
        if ((await store.offlineVaults(base))?.grant != workspace.grant) return;
        await store.clearRememberedAccountKey(
          base,
          accountId: hint.accountId,
          deviceId: hint.deviceId,
        );
        if (logout) {
          await store.clearSessionResumeHint(
            base,
            accountId: hint.accountId,
            deviceId: hint.deviceId,
          );
          final credentials = (await store.readSessionSnapshot(
            base,
            hint.username,
            hint.deviceId,
          )).credentials;
          if (credentials != null) {
            await store.deleteSessionCredentialsIfCurrent(
              base,
              hint.username,
              deviceId: hint.deviceId,
              expectedRefreshToken: credentials.refreshToken,
            );
          }
        }
      });
    } on Object {
      if (!app._controllerDisposed) {
        app._endOfflineRestore();
        app.errorMessage = currentL10n.theWorkspaceIsLockedButThis;
        app._notifyListenersIfAlive();
      }
    } finally {
      if (logout && !app._controllerDisposed) {
        app.cancelSessionRestoreRetry();
      }
      await drained;
    }
  }
}
