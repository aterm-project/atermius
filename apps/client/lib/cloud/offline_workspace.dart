import 'dart:async';

import 'package:http/http.dart' as http;

import '../api/api_client.dart';
import '../auth/session_credentials.dart';
import '../storage/offline_vault_catalog.dart';
import '../storage/secure_store.dart';

/// Cached workspaces may open direct SSH connections, but cannot issue
/// authenticated or anonymous requests to the account server.
ApiClient offlineWorkspaceApi(String base, {required bool allowInsecure}) =>
    ApiClient(
      baseUrl: base,
      client: _OfflineTransport(),
      allowInsecure: allowInsecure,
    );

/// The startup verifier owns the network and credentials. The cached workspace
/// borrows its encrypted database, but cannot send even an anonymous request to
/// the account server. Native direct transports do not use this HTTP client.
class _OfflineTransport extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    throw ApiTransportException(method: request.method, path: request.url.path);
  }
}

/// A view borrows the encrypted database but has no signed-in server session.
/// Its owner remains responsible for the eventual database close.
abstract interface class OfflineWorkspaceView {
  String get base;
  String get grant;
  OfflineVaultCatalog get cachedVaultSource;
  SessionUpdateNotifier get sessionUpdateNotifier;
  Future<void> open();
  Future<void> closeWorkspace();
}

abstract interface class OfflineRestoreLifecycle {
  Future<void> get drained;
  bool get revoking;
  void hide();
  Future<void> show(String? base);
}

/// The controller handles navigation and presentation. The coordinator
/// verifies the grant again after opening and owns in-flight view teardown.
class OfflineWorkspaceRestore<T extends OfflineWorkspaceView>
    implements OfflineRestoreLifecycle {
  OfflineWorkspaceRestore({
    required this.store,
    required this.lock,
    required this.createView,
    required this.isWaiting,
    required this.onChanged,
    required this.onRevoked,
    required this.onLogout,
    required this.onRevocationError,
  });

  final ClientSecureStore store;
  final SessionRefreshLock lock;
  final T Function(String base, String grant, OfflineVaultCatalog catalog)
  createView;
  final bool Function() isWaiting;
  final void Function() onChanged;
  final void Function() onRevoked;
  final void Function() onLogout;
  final void Function() onRevocationError;

  int _generation = 0;
  T? _visible;
  T? get visible => _visible;
  T? _opening;
  Future<void> _drained = Future.value();
  @override
  Future<void> get drained => _drained;
  String? _revokingBase;
  String? _requestedBase;
  @override
  bool get revoking => _revokingBase != null;
  StreamSubscription<SessionUpdateEvent>? _changes;

  void _retire(T? workspace) {
    if (workspace == null) return;
    final closing = workspace.closeWorkspace();
    _drained = Future.wait([drained, closing]).then<void>((_) {});
  }

  @override
  void hide() {
    ++_generation;
    unawaited(_changes?.cancel());
    _changes = null;
    _retire(_opening);
    _opening = null;
    _retire(visible);
    _visible = null;
  }

  @override
  Future<void> show(String? base) async {
    if (base == null || !isWaiting()) {
      hide();
      return;
    }
    _requestedBase = base;
    // An automatic retry must not invalidate a user-initiated lock/logout
    // while the secure store still returns the grant being revoked.
    if (_revokingBase == base || _opening?.base == base) return;
    final generation = ++_generation;
    bool current() => generation == _generation && isWaiting();
    try {
      // An optional cache read must never hold up live session rotation.
      final saved = await store.offlineVaults(base);
      if (!current()) return;
      if (saved == null) {
        hide();
        onChanged();
        return;
      }
      if (visible?.base == base && visible?.grant == saved.grant) return;
      if (visible != null || _opening != null) {
        hide();
        onChanged();
        await show(base);
        return;
      }
      await drained;
      if (!current()) return;
      final workspace = _opening = createView(base, saved.grant, saved.catalog);
      await workspace.open();
      if (!current()) return;
      // A lock, logout or account change can race keychain I/O and database
      // reads. No decrypted projection is published until the second check.
      await lock.run(() async {
        if (!current()) return;
        final confirmed = await store.offlineVaults(base);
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
        final notifier = workspace.sessionUpdateNotifier;
        if (notifier is ScopedSessionUpdateNotifier) {
          (notifier as ScopedSessionUpdateNotifier).watchScope(scope);
        }
        _changes = notifier.updates.listen((event) {
          if (event.scope == scope && identical(visible, workspace)) {
            unawaited(show(base));
          }
        });
        _opening = null;
        _visible = workspace;
      });
      if (!current()) return;
      onChanged();
    } on Object {
      if (!current()) return;
      hide();
      onChanged();
    } finally {
      // A live session can win while an offline view is opening, even when
      // its caller did not explicitly hide it. Retire only our generation.
      if (generation == _generation && _opening != null && !isWaiting()) {
        hide();
      }
    }
  }

  Future<void> revoke(T workspace, {required bool logout}) async {
    if (!identical(workspace, visible)) return;
    final base = workspace.base;
    final hint = workspace.cachedVaultSource.hint;
    hide();
    _revokingBase = base;
    // Draining a closing window must cover the credential operation as well
    // as the borrowed view. The operation itself only waits for the view.
    final closing = _drained;
    bool sameOwner() => _requestedBase == base && isWaiting();
    final revoked = Completer<void>();
    _drained = Future.wait([closing, revoked.future]).then<void>((_) {});
    try {
      onRevoked();
      onChanged();
      await lock.run(() async {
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
      if (sameOwner()) onRevocationError();
    } finally {
      try {
        if (logout && sameOwner()) onLogout();
      } finally {
        _revokingBase = null;
        revoked.complete();
        await closing;
      }
    }
  }
}
