import 'dart:async';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/auth/session_credentials.dart';
import 'package:aterm_client/auth/session_refresh_service.dart';
import 'package:aterm_client/auth/session_update_notifier.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:flutter_test/flutter_test.dart';

/// Hold the attempt at the lock boundary, before reading any credentials.
class _BlockedLock implements SessionRefreshLock {
  final gates = <Completer<void>>[];

  @override
  Future<T> run<T>(Future<T> Function() action) async {
    final gate = Completer<void>();
    gates.add(gate);
    await gate.future;
    throw const SessionCoordinationUnavailableException();
  }
}

AuthSession _session({String access = 'old-access'}) => AuthSession(
  accountId: 'account',
  deviceId: 'device',
  accessToken: access,
  refreshToken: 'old-refresh',
  expiresIn: 60,
  vaults: const [],
);

SessionCredentials _credentials({
  String account = 'account',
  String device = 'device',
}) => SessionCredentials(
  accountId: account,
  deviceId: device,
  accessToken: 'shared-access',
  refreshToken: 'shared-refresh',
  accessExpiresAt: DateTime.now().toUtc().add(const Duration(hours: 1)),
);

void main() {
  late ApiClient api;
  late AuthSession session;
  late SessionRefreshService service;
  late _BlockedLock lock;
  late List<String> notices;
  late int changes;

  setUp(() {
    api = ApiClient(baseUrl: 'https://auth.example.test');
    session = _session();
    api.accessToken = session.accessToken;
    notices = [];
    changes = 0;
    lock = _BlockedLock();
    final updates = createSessionUpdateNotifier();
    addTearDown(updates.dispose);
    addTearDown(api.close);
    service = SessionRefreshService(
      lock: lock,
      updates: updates,
      secureStore: ClientSecureStore(),
      live: () => (
        client: api,
        session: session,
        username: 'alice',
        profileAccountId: session.accountId,
        supportsRetry: false,
      ),
      replaceSession: (value) => session = value,
      clearSession: (_, _, _, _) => fail('No session should be cleared'),
      setNotice: notices.add,
      onChanged: () => changes++,
    );
  });

  test(
    'only identical logins join a refresh and retire their own flight',
    () async {
      final old = session;
      final first = service.refresh();
      expect(service.refresh(force: false), same(first));
      expect(service.inFlight(api, 'bob', old), isNull);
      final other = ApiClient(baseUrl: api.baseUrl);
      addTearDown(other.close);
      expect(service.inFlight(other, 'alice', old), isNull);

      // Same account, device and tokens, but this is a replacement login.
      session = _session();
      final second = service.refresh();
      expect(second, isNot(same(first)));
      expect(lock.gates, hasLength(2));
      lock.gates.first.complete();
      expect(await first, isFalse);
      expect(notices, isEmpty);
      expect(changes, 0);
      expect(service.inFlight(api, 'alice', session), same(second));
      lock.gates.last.complete();
      expect(await second, isFalse);
      expect(service.inFlight(api, 'alice', session), isNull);
      expect(notices, hasLength(1));
      expect(changes, 1);
    },
  );

  test('a shared snapshot must match both account and device', () {
    final original = session;
    service.applyShared(_credentials(account: 'other'));
    service.applyShared(_credentials(device: 'other'));
    expect(session, same(original));
    expect(api.accessToken, original.accessToken);
    expect(changes, 0);
  });

  test(
    'a shared token keeps its expiry and skips exactly one rotation',
    () async {
      final old = session;
      final shared = _credentials();
      service.applyShared(shared);
      expect(session.vaults, same(old.vaults));
      expect(api.accessToken, shared.accessToken);
      expect(
        service.credentialsFor(session).accessExpiresAt,
        shared.accessExpiresAt,
      );
      expect(
        service.credentialsFor(old).accessExpiresAt,
        isNot(shared.accessExpiresAt),
      );
      expect(await service.refresh(), isTrue);
      expect(lock.gates, isEmpty);
      final next = service.refresh();
      lock.gates.single.complete();
      expect(await next, isFalse);
      expect(session.refreshToken, shared.refreshToken);
    },
  );

  test('a stale client cannot receive the new client’s access token', () {
    final old = ApiClient(baseUrl: api.baseUrl)..accessToken = 'stale';
    addTearDown(old.close);
    service.restoreAccessToken(old);
    expect(old.accessToken, 'stale');
    api.accessToken = 'obsolete';
    service.restoreAccessToken(api);
    expect(api.accessToken, session.accessToken);
  });
}
