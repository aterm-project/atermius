import 'dart:async';

import '../api/api_client.dart';
import '../l10n/l10n.dart';
import '../storage/secure_store.dart';
import 'mobile_push_registration.dart';

/// The active identity can change during a permission prompt or native call.
/// Read it again before committing a result. No Vault keys enter this module.
typedef MobilePushSession = ({
  ApiClient? api,
  AuthSession? session,
  String? deviceId,
  bool authenticated,
  bool disposed,
});

typedef _Binding = ({
  int generation,
  ApiClient client,
  String accountId,
  String deviceId,
});

/// Owns the native subscriptions, registration queue and durable opt-out.
/// A message only asks the caller to refresh from its authoritative source.
class MobilePushController {
  MobilePushController({
    required this.registration,
    required this.secureStore,
    required this.current,
    required this.onChanged,
    required this.onNotice,
    required this.onSyncAvailable,
  });

  final MobilePushRegistration registration;
  final ClientSecureStore secureStore;
  final MobilePushSession Function() current;
  final void Function() onChanged;
  final void Function(String message) onNotice;
  final Future<void> Function() onSyncAvailable;

  bool enabled = false;
  bool get busy => _busy != null;
  _Binding? _busy;
  _Binding? _listening;
  int _generation = 0;
  StreamSubscription<MobilePushToken>? _tokens;
  StreamSubscription<Map<String, dynamic>>? _messages;
  Future<void> _writes = Future<void>.value();

  bool _matches(_Binding scope) {
    final now = current();
    return !now.disposed &&
        now.authenticated &&
        identical(now.api, scope.client) &&
        now.session?.accountId == scope.accountId &&
        now.session?.deviceId == scope.deviceId &&
        now.deviceId == scope.deviceId;
  }

  bool _isCurrent(_Binding scope) =>
      scope.generation == _generation && _matches(scope);

  void reconcile() {
    final pending = _busy;
    final listening = _listening;
    if ((pending == null || _matches(pending)) &&
        (listening == null || _matches(listening))) {
      return;
    }
    unawaited(invalidate());
  }

  /// Retire in-flight callbacks synchronously, before waiting for native
  /// subscriptions to close. Locking keeps the saved opt-in for next unlock.
  Future<void> invalidate() {
    ++_generation;
    enabled = false;
    _busy = null;
    return _cancelListeners();
  }

  Future<void> _cancelListeners() async {
    final tokens = _tokens;
    final messages = _messages;
    _tokens = null;
    _messages = null;
    _listening = null;
    await Future.wait<void>([
      if (tokens != null) tokens.cancel(),
      if (messages != null) messages.cancel(),
    ]);
  }

  Future<void> _registerToken({
    required MobilePushToken endpoint,
    required _Binding scope,
  }) {
    final (:client, :deviceId, :accountId, generation: _) = scope;
    if (endpoint.value.length < 16 ||
        endpoint.value.length > 4096 ||
        endpoint.value.codeUnits.any((unit) => unit < 0x21 || unit > 0x7e) ||
        (endpoint.provider != MobilePushToken.fcmProvider &&
            endpoint.provider != MobilePushToken.apnsProvider)) {
      return Future.error(FormatException(currentL10n.invalidMobilePushToken));
    }
    final operation = _writes.then((_) async {
      if (!_isCurrent(scope)) {
        return;
      }
      var provider = endpoint.provider;
      try {
        await client.registerMobilePushEndpoint(
          deviceId: deviceId,
          provider: provider,
          token: endpoint.value,
        );
      } on ApiException catch (error) {
        if (provider != MobilePushToken.apnsProvider ||
            error.code != 'PUSH_DELIVERY_DISABLED') {
          rethrow;
        }
        final fallback = await registration.getFcmFallbackToken();
        if (!_isCurrent(scope)) {
          return;
        }
        if (fallback == null) rethrow;
        provider = MobilePushToken.fcmProvider;
        await client.registerMobilePushEndpoint(
          deviceId: deviceId,
          provider: provider,
          token: fallback,
        );
      }
      if (!_isCurrent(scope)) {
        return;
      }
      for (final previousProvider in const [
        MobilePushToken.apnsProvider,
        MobilePushToken.fcmProvider,
      ]) {
        if (previousProvider == provider) continue;
        if (!_isCurrent(scope)) {
          return;
        }
        try {
          await client.removeMobilePushEndpoint(
            deviceId: deviceId,
            provider: previousProvider,
          );
        } catch (_) {
          if (!_isCurrent(scope)) {
            return;
          }
          try {
            await client.removeMobilePushEndpoint(
              deviceId: deviceId,
              provider: provider,
            );
          } catch (_) {}
          rethrow;
        }
      }
    });
    _writes = operation.catchError((Object _) {});
    return operation;
  }

  Future<MobilePushAuthorizationStatus> _authorization() async {
    try {
      return await registration.notificationAuthorizationStatus();
    } catch (_) {
      return MobilePushAuthorizationStatus.unknown;
    }
  }

  Future<void> _onTokenRefresh({
    required MobilePushToken endpoint,
    required _Binding scope,
  }) async {
    if (!enabled || !_isCurrent(scope)) {
      return;
    }
    final authorization = await _authorization();
    if (!enabled || !_isCurrent(scope)) {
      return;
    }
    if (authorization == MobilePushAuthorizationStatus.denied) {
      await _disableIfDenied(scope: scope);
      return;
    }
    if (authorization != MobilePushAuthorizationStatus.authorized) return;
    await _registerToken(endpoint: endpoint, scope: scope);
  }

  Future<void> _listen({required _Binding scope}) async {
    await _cancelListeners();
    if (!_isCurrent(scope) || !enabled) {
      return;
    }
    final refreshes = await registration.tokenRefreshes();
    final messages = await registration.incomingMessages();
    if (!_isCurrent(scope) || !enabled) {
      return;
    }
    _listening = scope;
    _tokens = refreshes.listen(
      (endpoint) => unawaited(
        _onTokenRefresh(
          endpoint: endpoint,
          scope: scope,
        ).catchError((Object _) {}),
      ),
      onError: (Object _, StackTrace _) {},
    );
    _messages = messages.listen(
      (data) => _onMessage(data: data, scope: scope),
      onError: (Object _, StackTrace _) {},
    );
  }

  void _onMessage({
    required Map<String, dynamic> data,
    required _Binding scope,
  }) {
    if (current().disposed) return;
    if (data.length != 1 || data['type'] != 'sync_available') return;
    // A prior subscription may still deliver while a newer opt-in attempt is
    // awaiting permission/token/API work. Its callback must not invalidate the
    // newer generation or cancel listeners that belong to the new lifecycle.
    if (scope.generation != _generation) return;
    if (!enabled || !_isCurrent(scope)) {
      unawaited(invalidate());
      if (!current().disposed) onChanged();
      return;
    }
    // AutoSyncCoordinator coalesces concurrent hints into at most one extra
    // authoritative pull after the active sync finishes. No payload fields or
    // message IDs are retained beyond this exact check.
    unawaited(onSyncAvailable().catchError((Object _) {}));
  }

  Future<void> restore() async {
    final now = current();
    final client = now.api;
    final auth = now.session;
    if (!registration.supported ||
        client == null ||
        auth == null ||
        now.deviceId != auth.deviceId ||
        !now.authenticated ||
        busy ||
        now.disposed) {
      return;
    }
    final accountId = auth.accountId;
    final deviceId = auth.deviceId;
    final listener = _listening;
    final hasCurrentListeners = listener != null && _isCurrent(listener);
    if (listener != null && !hasCurrentListeners) {
      unawaited(_cancelListeners());
    }
    _Binding freshScope() => (
      generation: ++_generation,
      client: client,
      accountId: accountId,
      deviceId: deviceId,
    );
    final scope = hasCurrentListeners ? listener : freshScope();
    bool wasEnabled;
    bool cleanupPending;
    try {
      wasEnabled = await secureStore.mobilePushEnabled(
        baseUrl: client.baseUrl,
        accountId: accountId,
        deviceId: deviceId,
      );
      cleanupPending = await secureStore.mobilePushCleanupPending(
        baseUrl: client.baseUrl,
        accountId: accountId,
        deviceId: deviceId,
      );
    } catch (_) {
      return;
    }
    if (!_isCurrent(scope)) {
      return;
    }
    if (cleanupPending) {
      final cleanup = hasCurrentListeners ? freshScope() : scope;
      enabled = false;
      _busy = cleanup;
      onChanged();
      try {
        await _cancelListeners();
        var disabledPersisted = false;
        try {
          await secureStore.setMobilePushEnabled(
            baseUrl: client.baseUrl,
            accountId: accountId,
            deviceId: deviceId,
            enabled: false,
          );
          disabledPersisted = true;
        } catch (_) {}
        await _writes.catchError((Object _) {});
        if (!_isCurrent(cleanup)) {
          return;
        }
        final removed = await _removeEndpoints(
          client,
          deviceId,
          canContinue: () => _isCurrent(cleanup),
        );
        if (removed && disabledPersisted && _isCurrent(cleanup)) {
          try {
            await secureStore.setMobilePushCleanupPending(
              baseUrl: client.baseUrl,
              accountId: accountId,
              deviceId: deviceId,
              pending: false,
            );
          } catch (_) {}
        }
      } finally {
        _finish(cleanup);
      }
      return;
    }
    enabled = wasEnabled;
    if (!wasEnabled) {
      enabled = false;
      if (hasCurrentListeners) {
        ++_generation;
        await _cancelListeners();
      }
      onChanged();
      return;
    }
    if (!registration.configured) {
      onChanged();
      return;
    }
    onChanged();
    final authorization = await _authorization();
    if (!_isCurrent(scope)) {
      return;
    }
    if (authorization == MobilePushAuthorizationStatus.denied) {
      await _disableIfDenied(scope: scope);
      return;
    }
    if (authorization != MobilePushAuthorizationStatus.authorized) return;
    try {
      await _listen(scope: scope);
      final endpoint = await registration.getTokenIfAuthorized();
      if (endpoint != null && _isCurrent(scope)) {
        await _registerToken(endpoint: endpoint, scope: scope);
      } else if (endpoint == null && _isCurrent(scope)) {
        final refreshedAuthorization = await _authorization();
        if (refreshedAuthorization == MobilePushAuthorizationStatus.denied) {
          await _disableIfDenied(scope: scope);
        }
      }
    } catch (_) {
      // FCM is a best-effort wake-up path. WebSocket and polling remain the
      // synchronization sources and are not affected by native FCM failures.
    }
  }

  Future<void> setEnabled(bool value) async {
    final now = current();
    final client = now.api;
    final auth = now.session;
    if (!now.authenticated ||
        client == null ||
        auth == null ||
        now.deviceId == null ||
        now.disposed) {
      throw StateError(currentL10n.signInBeforeManagingThisDevices);
    }
    if (!registration.supported) {
      throw StateError(currentL10n.mobilePushIsntSupportedOnThis);
    }
    if (busy) return;
    if (now.deviceId != auth.deviceId) {
      throw StateError(currentL10n.theCurrentDeviceIdentityDoesntMatch);
    }
    final accountId = auth.accountId;
    final deviceId = auth.deviceId;
    final scope = (
      generation: ++_generation,
      client: client,
      accountId: accountId,
      deviceId: deviceId,
    );
    _busy = scope;
    onChanged();
    try {
      if (value) {
        if (!registration.configured) {
          throw StateError(currentL10n.thisAppBuildDoesntHaveFirebase);
        }
        final endpoint = await registration.requestPermissionAndGetToken();
        if (endpoint == null) {
          throw StateError(
            currentL10n.notificationPermissionWasntGrantedBackgroundSync,
          );
        }
        if (!_isCurrent(scope)) {
          throw StateError(currentL10n.theSignInStateChangedTry);
        }
        await _registerToken(endpoint: endpoint, scope: scope);
        if (!_isCurrent(scope)) {
          throw StateError(currentL10n.theSignInStateChangedTry);
        }
        await secureStore.setMobilePushEnabled(
          baseUrl: client.baseUrl,
          accountId: accountId,
          deviceId: deviceId,
          enabled: true,
        );
        await secureStore.setMobilePushCleanupPending(
          baseUrl: client.baseUrl,
          accountId: accountId,
          deviceId: deviceId,
          pending: false,
        );
        if (!_isCurrent(scope)) {
          throw StateError(currentL10n.theSignInStateChangedTry);
        }
        enabled = true;
        await _listen(scope: scope);
        if (_isCurrent(scope)) {
          onNotice(currentL10n.backgroundSyncNotificationsAreOnFor);
        }
      } else {
        await _optOut(scope: scope);
        if (_isCurrent(scope)) {
          onNotice(currentL10n.backgroundSyncNotificationsAreTurnedOff);
        }
      }
    } catch (error) {
      final isCurrent = _isCurrent(scope);
      if (!isCurrent) return;
      if (value && isCurrent) {
        enabled = false;
        try {
          await _optOut(scope: scope);
        } catch (_) {}
      }
      if (error is ApiException ||
          error is StateError ||
          error is FormatException) {
        rethrow;
      }
      throw StateError(
        value
            ? currentL10n.couldNotEnableBackgroundSyncNotifications
            : currentL10n.couldNotDisableBackgroundSyncNotifications,
      );
    } finally {
      _finish(scope);
    }
  }

  void _finish(_Binding scope) {
    if (_busy?.generation != scope.generation) return;
    _busy = null;
    if (!current().disposed) onChanged();
  }

  Future<void> _disableIfDenied({required _Binding scope}) async {
    if (!enabled || !_isCurrent(scope)) {
      return;
    }
    final cleanup = (
      generation: ++_generation,
      client: scope.client,
      accountId: scope.accountId,
      deviceId: scope.deviceId,
    );
    enabled = false;
    _busy = cleanup;
    onChanged();
    try {
      await _optOut(scope: cleanup);
    } catch (_) {
      // Keep the durable cleanup marker so a later authenticated resume can
      // retry both provider removals without reopening the permission prompt.
    } finally {
      _finish(cleanup);
    }
  }

  Future<void> _optOut({required _Binding scope}) async {
    final (:client, :accountId, :deviceId, generation: _) = scope;
    enabled = false;
    await _cancelListeners();
    Object? storageError;
    var cleanupPendingPersisted = false;
    var disabledPersisted = false;
    try {
      await secureStore.setMobilePushCleanupPending(
        baseUrl: client.baseUrl,
        accountId: accountId,
        deviceId: deviceId,
        pending: true,
      );
      cleanupPendingPersisted = true;
    } catch (error) {
      storageError = error;
    }
    try {
      await secureStore.setMobilePushEnabled(
        baseUrl: client.baseUrl,
        accountId: accountId,
        deviceId: deviceId,
        enabled: false,
      );
      disabledPersisted = true;
    } catch (error) {
      storageError ??= error;
    }
    await _writes.catchError((Object _) {});
    if (!_isCurrent(scope)) {
      return;
    }
    final removed = await _removeEndpoints(
      client,
      deviceId,
      canContinue: () => _isCurrent(scope),
    );
    if (!_isCurrent(scope)) {
      return;
    }
    if (removed && cleanupPendingPersisted && disabledPersisted) {
      try {
        await secureStore.setMobilePushCleanupPending(
          baseUrl: client.baseUrl,
          accountId: accountId,
          deviceId: deviceId,
          pending: false,
        );
      } catch (error) {
        storageError ??= error;
      }
    }
    if (!removed) {
      throw StateError(currentL10n.couldNotRemoveThisDevicesPush);
    }
    if (storageError != null) {
      throw StateError(currentL10n.couldNotPersistTheMobilePush);
    }
  }

  Future<void> stopForSession({
    required ApiClient client,
    required AuthSession auth,
    bool removeServerEndpoint = true,
    bool clearPreference = true,
  }) async {
    bool authScopeIsCurrent() {
      final now = current();
      return !now.disposed &&
          identical(now.api, client) &&
          identical(now.session, auth) &&
          now.deviceId == auth.deviceId;
    }

    if (!authScopeIsCurrent()) return;
    final stopped = invalidate();
    final generation = _generation;
    await stopped;
    await _writes.catchError((Object _) {});
    var cleanupPendingPersisted = false;
    var disabledPersisted = false;
    if (clearPreference && current().deviceId == auth.deviceId) {
      try {
        await secureStore.setMobilePushCleanupPending(
          baseUrl: client.baseUrl,
          accountId: auth.accountId,
          deviceId: auth.deviceId,
          pending: true,
        );
        cleanupPendingPersisted = true;
      } catch (_) {}
      try {
        await secureStore.setMobilePushEnabled(
          baseUrl: client.baseUrl,
          accountId: auth.accountId,
          deviceId: auth.deviceId,
          enabled: false,
        );
        disabledPersisted = true;
      } catch (_) {}
    }
    bool sessionIsCurrent() =>
        generation == _generation && authScopeIsCurrent();
    if (removeServerEndpoint && sessionIsCurrent()) {
      final removed = await _removeEndpoints(
        client,
        auth.deviceId,
        canContinue: sessionIsCurrent,
      );
      if (removed &&
          cleanupPendingPersisted &&
          disabledPersisted &&
          sessionIsCurrent()) {
        try {
          await secureStore.setMobilePushCleanupPending(
            baseUrl: client.baseUrl,
            accountId: auth.accountId,
            deviceId: auth.deviceId,
            pending: false,
          );
        } catch (_) {}
      }
    }
  }

  Future<bool> _removeEndpoints(
    ApiClient client,
    String deviceId, {
    required bool Function() canContinue,
  }) async {
    var succeeded = true;
    for (final provider in const [
      MobilePushToken.apnsProvider,
      MobilePushToken.fcmProvider,
    ]) {
      if (!canContinue()) return false;
      try {
        await client.removeMobilePushEndpoint(
          deviceId: deviceId,
          provider: provider,
        );
      } catch (_) {
        succeeded = false;
        // Best effort: try to remove the other provider even if one request
        // fails, and never block local opt-out/session cleanup.
      }
    }
    return succeeded && canContinue();
  }
}
