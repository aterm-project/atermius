import '../api/api_client.dart';
import '../l10n/l10n.dart';
import '../storage/secure_store.dart';
import 'session_credentials.dart';
import 'session_startup.dart';

typedef LiveSession = ({
  ApiClient? client,
  AuthSession? session,
  String? username,
  String? profileAccountId,
  bool supportsRetry,
});

class _ActiveSessionRefresh {
  const _ActiveSessionRefresh({
    required this.client,
    required this.base,
    required this.username,
    required this.session,
    required this.future,
  });

  final ApiClient client;
  final String base;
  final String username;
  final AuthSession session;
  final Future<bool> future;

  bool matches({
    required ApiClient candidateClient,
    required String candidateBase,
    required String candidateUsername,
    required AuthSession candidateSession,
  }) =>
      identical(client, candidateClient) &&
      base == candidateBase &&
      username == candidateUsername &&
      identical(session, candidateSession);
}

/// Owns refresh flights and expiry tracking for one controller. A storage
/// lock serializes token rotation across controllers and browser tabs.
class SessionRefreshService {
  SessionRefreshService({
    required this.lock,
    required this.updates,
    required this.secureStore,
    required this.live,
    required this.replaceSession,
    required this.clearSession,
    required this.setNotice,
    required this.onChanged,
  });

  final SessionRefreshLock lock;
  final SessionUpdateNotifier updates;
  final ClientSecureStore secureStore;
  final LiveSession Function() live;
  final void Function(AuthSession auth) replaceSession;
  final Future<bool> Function(
    ApiClient client,
    String base,
    String username,
    AuthSession auth,
  )
  clearSession;
  final void Function(String message) setNotice;
  final void Function() onChanged;

  _ActiveSessionRefresh? _active;
  DateTime? _sessionAccessExpiresAt;
  DateTime? _sessionCredentialsAdoptedAt;

  void recordExpiry(DateTime? expiry, {bool adopted = false}) {
    _sessionAccessExpiresAt = expiry;
    _sessionCredentialsAdoptedAt = adopted ? DateTime.now().toUtc() : null;
  }

  RecoverableRotation? _rotationRecovery(
    ApiClient client,
    String username,
    bool Function() current,
  ) {
    if (!live().supportsRetry) {
      return null;
    }
    return (
      prepare: (credentials, secret) => secureStore.savePendingRotation(
        client.baseUrl,
        username,
        credentials,
        secret,
      ),
      send: (token, secret) async {
        if (!current()) throw const SessionRotationUncertainException();
        return credentialsFor(await client.refreshWithSecret(token, secret));
      },
    );
  }

  /// The final snapshot check and publication must share the same lock.
  Future<AccountProfile?> resume({
    required ApiClient client,
    required SessionResumeHint hint,
    required bool Function() isCurrent,
    required void Function(String? token) onCheckedToken,
    required void Function(SessionCredentials credentials) publish,
  }) async {
    final scope = SessionScope(
      serverNamespace: secureStorageNamespace(client.baseUrl),
      accountId: hint.accountId,
      deviceId: hint.deviceId,
    );
    String? checkedToken;
    Future<SessionSnapshotRead> read() async {
      if (!isCurrent()) throw const SessionRecoveryRequiredException();
      final snapshot = await secureStore.readSessionSnapshot(
        client.baseUrl,
        hint.username,
        hint.deviceId,
      );
      if (checkedToken == null) {
        checkedToken = snapshot.credentials?.refreshToken;
        onCheckedToken(checkedToken);
      }
      return snapshot;
    }

    final coordinator = SessionRefreshCoordinator(
      lock: lock,
      scope: scope,
      readLatest: read,
      recovery: _rotationRecovery(client, hint.username, isCurrent),
      markRotationPending: () => secureStore.markSessionRotationPending(
        client.baseUrl,
        hint.username,
        scope,
      ),
      writeLatest: (value) => secureStore.saveSessionCredentials(
        client.baseUrl,
        hint.username,
        value,
      ),
      refresh: (token) async {
        if (!isCurrent()) throw const SessionRecoveryRequiredException();
        final refreshed = credentialsFor(await client.refresh(token));
        return refreshed;
      },
      signalOtherTabs: (kind) =>
          updates.signal(SessionUpdateEvent(scope: scope, kind: kind)),
    );
    AccountProfile? verifiedProfile;
    final credentials = await resumeStoredSession(
      hint: hint,
      coordinator: coordinator,
      readSnapshot: read,
      verify: (credentials) async {
        if (!isCurrent()) throw const SessionRecoveryRequiredException();
        onCheckedToken(credentials.refreshToken);
        client.accessToken = credentials.accessToken;
        final profile = await client.accountProfile();
        if (!isCurrent() ||
            profile.accountId != hint.accountId ||
            profile.deviceId != hint.deviceId) {
          throw const SessionRecoveryRequiredException();
        }
        verifiedProfile = profile;
      },
    );
    if (!isCurrent()) return null;
    // A logout in another window can remove the snapshot during the HTTP
    // account check. Re-read it under the same credential lock before publish.
    await lock.run(() async {
      final latest = await read();
      if (!isCurrent() ||
          latest.status != SessionSnapshotStatus.ready ||
          latest.credentials?.accessToken != credentials.accessToken ||
          latest.credentials?.refreshToken != credentials.refreshToken) {
        throw const SessionRecoveryRequiredException();
      }
      publish(credentials);
    });
    return verifiedProfile;
  }

  SessionCredentials credentialsFor(AuthSession auth) {
    final session = live().session;
    return SessionCredentials(
      accountId: auth.accountId,
      deviceId: auth.deviceId,
      accessToken: auth.accessToken,
      refreshToken: auth.refreshToken,
      accessExpiresAt:
          session?.deviceId == auth.deviceId &&
              session?.refreshToken == auth.refreshToken &&
              session?.accessToken == auth.accessToken
          ? _sessionAccessExpiresAt ??
                DateTime.now().toUtc().add(Duration(seconds: auth.expiresIn))
          : DateTime.now().toUtc().add(Duration(seconds: auth.expiresIn)),
    );
  }

  AuthSession _authSessionWithCredentials(
    AuthSession existing,
    SessionCredentials credentials,
  ) {
    final remaining = credentials.accessExpiresAt
        .difference(DateTime.now().toUtc())
        .inSeconds
        .clamp(0, 86400)
        .toInt();
    return AuthSession(
      accountId: credentials.accountId,
      accessToken: credentials.accessToken,
      expiresIn: remaining,
      refreshToken: credentials.refreshToken,
      deviceId: credentials.deviceId,
      vaults: existing.vaults,
    );
  }

  void applyShared(SessionCredentials credentials) {
    final context = live();
    final existing = context.session;
    final client = context.client;
    if (existing == null ||
        client == null ||
        existing.accountId != credentials.accountId ||
        existing.deviceId != credentials.deviceId) {
      return;
    }
    replaceSession(_authSessionWithCredentials(existing, credentials));
    client.accessToken = credentials.accessToken;
    _sessionAccessExpiresAt = credentials.accessExpiresAt;
    _sessionCredentialsAdoptedAt = DateTime.now().toUtc();
    onChanged();
  }

  Future<void> save(String baseUrl, String username, AuthSession auth) async {
    final credentials = credentialsFor(auth);
    try {
      await lock.run(
        () =>
            secureStore.saveSessionCredentials(baseUrl, username, credentials),
      );
    } on SessionCoordinationUnavailableException {
      // Login can still proceed in older browsers. Refresh itself remains
      // fail-closed there, because it cannot safely consume a single-use token.
      await secureStore.saveSessionCredentials(baseUrl, username, credentials);
    }
  }

  void restoreAccessToken(ApiClient capturedClient) {
    final context = live();
    if (identical(context.client, capturedClient)) {
      // ApiClient.refresh assigns its response token before completing its
      // Future. If a logout/login or tab adoption won while it was in flight,
      // restore the access token belonging to the controller's live session.
      capturedClient.accessToken = context.session?.accessToken;
    }
  }

  Future<bool>? inFlight(
    ApiClient client,
    String username,
    AuthSession session,
  ) {
    final active = _active;
    if (active == null ||
        !active.matches(
          candidateClient: client,
          candidateBase: client.baseUrl,
          candidateUsername: username,
          candidateSession: session,
        )) {
      return null;
    }
    return active.future;
  }

  Future<bool> refresh({bool force = true}) {
    final context = live();
    final client = context.client;
    final base = client?.baseUrl;
    final username = context.username;
    final current = context.session;
    if (client == null || base == null || username == null || current == null) {
      return Future<bool>.value(false);
    }
    final existing = inFlight(client, username, current);
    if (existing != null) return existing;
    late final _ActiveSessionRefresh flight;
    late final Future<bool> refresh;
    refresh =
        _perform(
          client,
          base,
          username,
          current,
          context.profileAccountId,
          force,
        ).whenComplete(() {
          if (identical(_active, flight)) {
            _active = null;
          }
        });
    flight = _ActiveSessionRefresh(
      client: client,
      base: base,
      username: username,
      session: current,
      future: refresh,
    );
    _active = flight;
    return refresh;
  }

  Future<bool> _perform(
    ApiClient client,
    String base,
    String username,
    AuthSession current,
    String? capturedProfileAccountId,
    bool force,
  ) async {
    final accountId = current.accountId;
    final deviceId = current.deviceId;
    final refreshToken = current.refreshToken;
    final accessToken = current.accessToken;
    bool sameOwner(LiveSession value) =>
        identical(value.client, client) &&
        client.baseUrl == base &&
        value.username == username &&
        value.profileAccountId == capturedProfileAccountId;

    bool attemptIsCurrent() {
      final value = live();
      final auth = value.session;
      return sameOwner(value) &&
          identical(auth, current) &&
          auth?.accountId == accountId &&
          auth?.deviceId == deviceId &&
          auth?.refreshToken == refreshToken &&
          auth?.accessToken == accessToken;
    }

    final adoptedAt = _sessionCredentialsAdoptedAt;
    if (adoptedAt != null &&
        DateTime.now().toUtc().difference(adoptedAt) <=
            const Duration(seconds: 10)) {
      // A 4001 from a socket carrying the old ticket can arrive after another
      // tab's new access token was already applied. Reconnect once with that
      // current credential before considering another refresh rotation.
      _sessionCredentialsAdoptedAt = null;
      return true;
    }
    try {
      final scope = SessionScope(
        serverNamespace: secureStorageNamespace(base),
        accountId: current.accountId,
        deviceId: current.deviceId,
      );
      final coordinator = SessionRefreshCoordinator(
        lock: lock,
        scope: scope,
        recovery: _rotationRecovery(client, username, attemptIsCurrent),
        readLatest: () =>
            secureStore.readSessionSnapshot(base, username, current.deviceId),
        markRotationPending: () =>
            secureStore.markSessionRotationPending(base, username, scope),
        writeLatest: (credentials) async {
          // Keep older same-origin app tabs from seeing the consumed token:
          // update the legacy key first, then atomically publish this key as
          // ready. If either write fails, the durable pending marker remains.
          await secureStore.saveRefreshToken(
            base,
            username,
            credentials.refreshToken,
          );
          await secureStore.saveSessionSnapshot(base, username, credentials);
        },
        refresh: (refreshToken) async {
          final refreshed = await client.refresh(refreshToken);
          return credentialsFor(refreshed);
        },
        signalOtherTabs: (kind) =>
            updates.signal(SessionUpdateEvent(scope: scope, kind: kind)),
      );
      final outcome = await coordinator.refreshIfNeeded(
        credentialsFor(current),
        force: force,
      );
      if (!attemptIsCurrent()) {
        restoreAccessToken(client);
        // Another same-origin tab may have rotated and published the shared
        // session while this attempt waited for the Web Lock. Keep the sync
        // hint transport alive when this controller still has the same
        // authenticated account/device and has adopted newer credentials.
        final value = live();
        final adoptedAt = _sessionCredentialsAdoptedAt;
        final auth = value.session;
        return sameOwner(value) &&
            adoptedAt != null &&
            DateTime.now().toUtc().difference(adoptedAt) <=
                const Duration(seconds: 10) &&
            auth != null &&
            auth.accountId == accountId &&
            auth.deviceId == deviceId &&
            auth.refreshToken != refreshToken &&
            auth.accessToken != accessToken;
      }
      final currentSession = live().session;
      if (currentSession == null) {
        restoreAccessToken(client);
        return false;
      }
      if (outcome.rotated) {
        replaceSession(
          _authSessionWithCredentials(currentSession, outcome.credentials),
        );
        client.accessToken = outcome.credentials.accessToken;
        _sessionAccessExpiresAt = outcome.credentials.accessExpiresAt;
        _sessionCredentialsAdoptedAt = null;
      } else {
        applyShared(outcome.credentials);
      }
      if (!outcome.persisted) {
        setNotice(currentL10n.theSessionWasRefreshedButThe);
      }
      onChanged();
      return true;
    } on SessionCoordinationUnavailableException {
      if (!attemptIsCurrent()) {
        restoreAccessToken(client);
        return false;
      }
      setNotice(currentL10n.thisBrowserCantSafelyCoordinateSession);
      onChanged();
      return false;
    } on SessionRotationUncertainException {
      restoreAccessToken(client);
      if (attemptIsCurrent()) {
        setNotice(currentL10n.thisSessionsRefreshTokenStateCant);
        onChanged();
      }
      return false;
    } on SessionRecoveryRequiredException {
      if (!attemptIsCurrent()) {
        restoreAccessToken(client);
        return false;
      }
      final cleared = await clearSession(client, base, username, current);
      if (cleared) {
        setNotice(currentL10n.thisDeviceHasNoCurrentSession);
        onChanged();
      }
      return false;
    } on SessionSnapshotPersistenceException {
      if (!attemptIsCurrent()) {
        restoreAccessToken(client);
        return false;
      }
      setNotice(currentL10n.theRefreshRequestStateCouldntBe);
      onChanged();
      return false;
    } on ApiException catch (error) {
      if (!attemptIsCurrent()) {
        restoreAccessToken(client);
        return false;
      }
      if (error.rejectsSession) {
        await clearSession(client, base, username, current);
      }
      return false;
    } catch (_) {
      restoreAccessToken(client);
      return false;
    }
  }
}
