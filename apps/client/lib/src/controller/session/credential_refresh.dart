import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../api/api_client.dart';
import '../../../auth/session_credentials.dart';
import '../../../auth/session_refresh_service.dart';
import '../../../l10n/l10n.dart';
import '../../../storage/secure_store.dart';
import '../workspace_context.dart';
import 'session_contracts.dart';

/// Adopts credentials and handles session events from other windows.
mixin CredentialRefresh on WorkspaceContext
    implements SessionRemoval, SessionSignals {
  @protected
  @override
  late final credentialRefresh = SessionRefreshService(
    lock: sessionRefreshLock,
    updates: sessionUpdateNotifier,
    secureStore: secureStore,
    live: () => (
      client: api,
      session: session,
      username: signedInUsername,
      profileAccountId: account?.accountId,
      supportsRetry:
          instance?.capabilities.contains('refresh_retry_v1') == true,
    ),
    replaceSession: (value) => setSession(value, rotating: true),
    clearSession: (client, base, username, auth) =>
        clearLocalAuthenticatedState(
          expectedApi: client,
          expectedBase: base,
          expectedUsername: username,
          expectedSession: auth,
        ),
    setNotice: (message) => noticeMessage = message,
    onChanged: notifyListeners,
  );

  late final SessionCredentialsObserver _sessionCredentialsObserver;

  @protected
  void observeCredentials() {
    _sessionCredentialsObserver = SessionCredentialsObserver(
      updates: sessionUpdateNotifier.updates,
      readLatest: _readSharedSessionCredentials,
      currentScope: currentSessionScope,
      currentCredentials: () {
        final current = session;
        return current == null ? null : sessionCredentialsFor(current);
      },
      apply: credentialRefresh.applyShared,
      onExpiredSnapshot: () => unawaited(refreshSessionForSyncHint()),
      onSessionRemoved: (expectedCredentials) => _handleRemoteSessionEnd(
        removed: true,
        expectedCredentials: expectedCredentials,
      ),
      onRefreshUnrecoverable: (expectedCredentials) => _handleRemoteSessionEnd(
        removed: false,
        expectedCredentials: expectedCredentials,
      ),
    );
  }

  @protected
  Future<void> stopCredentialObservation() {
    final stopped = _sessionCredentialsObserver.dispose();
    final notifier = sessionUpdateNotifier;
    notifier.dispose();
    if (notifier is! ScopedSessionUpdateNotifier) return stopped;
    return Future.wait<void>([
      stopped,
      (notifier as ScopedSessionUpdateNotifier).drained,
    ]).then<void>((_) {});
  }

  Future<SessionSnapshotRead> _readSharedSessionCredentials() {
    final base = api?.baseUrl;
    final username = signedInUsername;
    final current = session;
    if (base == null || username == null || current == null) {
      return Future<SessionSnapshotRead>.value(
        const SessionSnapshotRead.missing(),
      );
    }
    return secureStore.readSessionSnapshot(base, username, current.deviceId);
  }

  @override
  @protected
  void signalSessionUpdate(
    String baseUrl,
    SessionCredentials credentials,
    SessionUpdateKind kind,
  ) {
    sessionUpdateNotifier.signal(
      SessionUpdateEvent(
        scope: SessionScope(
          serverNamespace: secureStorageNamespace(baseUrl),
          accountId: credentials.accountId,
          deviceId: credentials.deviceId,
        ),
        kind: kind,
      ),
    );
  }

  void _handleRemoteSessionEnd({
    required bool removed,
    required SessionCredentials expectedCredentials,
  }) {
    final current = session;
    final client = api;
    final base = client?.baseUrl;
    final username = signedInUsername;
    if (current == null ||
        client == null ||
        base == null ||
        username == null ||
        current.accountId != expectedCredentials.accountId ||
        current.deviceId != expectedCredentials.deviceId ||
        current.accessToken != expectedCredentials.accessToken ||
        current.refreshToken != expectedCredentials.refreshToken) {
      return;
    }
    unawaited(() async {
      final cleared = await clearLocalAuthenticatedState(
        signalRemoved: false,
        expectedSession: current,
        expectedApi: client,
        expectedBase: base,
        expectedUsername: username,
      );
      if (!cleared) return;
      noticeMessage = removed
          ? currentL10n.thisSessionWasSignedOutIn
          : currentL10n.thisSessionsRefreshTokenStateCant;
      notifyListeners();
    }());
  }

  @protected
  @override
  SessionCredentials sessionCredentialsFor(AuthSession auth) =>
      credentialRefresh.credentialsFor(auth);

  @protected
  Future<void> saveSessionCredentials(
    String baseUrl,
    String username,
    AuthSession auth,
  ) => credentialRefresh.save(baseUrl, username, auth);

  @visibleForTesting
  Future<bool> refreshSessionForTesting() => refreshSessionForSyncHint();

  @internal
  @override
  Future<bool> refreshSessionForSyncHint({
    bool duringUnlock = false,
    bool force = true,
  }) {
    if (lockedReceive.unlocking && !duringUnlock) {
      return Future<bool>.value(false);
    }
    return credentialRefresh.refresh(force: force);
  }
}
