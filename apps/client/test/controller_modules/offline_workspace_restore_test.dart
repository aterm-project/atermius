import 'dart:async';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/auth/session_credentials.dart';
import 'package:aterm_client/auth/session_startup.dart';
import 'package:aterm_client/cloud/offline_workspace.dart';
import 'package:aterm_client/storage/offline_vault_catalog.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:flutter_test/flutter_test.dart';

const base = 'https://offline.invalid';
final catalog = OfflineVaultCatalog(
  const SessionResumeHint(
    username: 'owner',
    accountId: 'account',
    deviceId: 'device',
  ),
  const InstanceInfo(
    instanceId: 'instance',
    serverSpaceId: 'space',
    generation: '1',
    protocolVersion: 1,
    setupRequired: false,
    capabilities: [],
  ),
  const {},
  null,
);

class _Store extends Fake implements ClientSecureStore {
  String? grant = 'first';
  final clearing = Completer<void>();
  final release = Completer<void>();
  @override
  Future<void> clearRememberedAccountKey(
    String baseUrl, {
    String? accountId,
    String? deviceId,
  }) async {
    clearing.complete();
    await release.future;
    grant = null;
  }

  @override
  Future<void> clearSessionResumeHint(
    String baseUrl, {
    String? accountId,
    String? deviceId,
  }) async {}

  @override
  Future<SessionSnapshotRead> readSessionSnapshot(
    String baseUrl,
    String username,
    String deviceId,
  ) async => const SessionSnapshotRead.missing();

  @override
  Future<({OfflineVaultCatalog catalog, String grant})?> offlineVaults(
    String url,
  ) async {
    final value = grant;
    return value == null ? null : (catalog: catalog, grant: value);
  }
}

class _Lock implements SessionRefreshLock {
  @override
  Future<T> run<T>(Future<T> Function() action) => action();
}

class _Events extends Fake implements SessionUpdateNotifier {
  @override
  Stream<SessionUpdateEvent> get updates => const Stream.empty();
}

class _View implements OfflineWorkspaceView {
  _View(this.base, this.grant, this.cachedVaultSource);
  @override
  final String base;
  @override
  final String grant;
  @override
  final OfflineVaultCatalog cachedVaultSource;
  @override
  final sessionUpdateNotifier = _Events();
  final opened = Completer<void>();
  final closeGate = Completer<void>();
  int closes = 0;
  @override
  Future<void> open() => opened.future;
  @override
  Future<void> closeWorkspace() {
    closes++;
    return closeGate.future;
  }
}

void main() {
  late _Store store;
  late OfflineWorkspaceRestore<_View> restore;
  late List<_View> views;
  late bool waiting;
  late List<String> events;
  setUp(() {
    waiting = true;
    events = [];
    views = [];
    store = _Store();
    restore = OfflineWorkspaceRestore(
      store: store,
      lock: _Lock(),
      createView: (base, grant, catalog) {
        final view = _View(base, grant, catalog);
        views.add(view);
        return view;
      },
      isWaiting: () => waiting,
      onChanged: () {},
      onRevoked: () {},
      onLogout: () => events.add('logout'),
      onRevocationError: () => events.add('failed'),
    );
  });
  tearDown(() async {
    if (!store.release.isCompleted) store.release.complete();
    restore.hide();
    for (final view in views) {
      if (!view.opened.isCompleted) view.opened.complete();
      if (!view.closeGate.isCompleted) view.closeGate.complete();
    }
    await restore.drained;
  });

  Future<_View> open() async {
    final opening = restore.show(base);
    await pumpEventQueue();
    final view = views.single;
    view.opened.complete();
    await opening;
    view.closeGate.complete();
    return view;
  }

  test(
    'retry cannot invalidate logout while the device store is busy',
    () async {
      final logout = restore.revoke(await open(), logout: true);
      await store.clearing.future;
      final retry = restore.show(base);
      await pumpEventQueue();
      store.release.complete();
      await logout;
      expect(events, ['logout']);
      expect(views, hasLength(1));
      await retry;
      expect(restore.visible, isNull);
    },
  );

  test(
    'a failed offline lock reports failure and cannot re-open the grant',
    () async {
      final locking = restore.revoke(await open(), logout: false);
      await store.clearing.future;
      final retry = restore.show(base);
      await pumpEventQueue();
      store.release.completeError(StateError('storage unavailable'));
      await locking;
      expect(events, ['failed']);
      expect(views, hasLength(1));
      await retry;
      expect(restore.visible, isNull);
    },
  );

  test('a later live login does not receive stale revocation errors', () async {
    final logout = restore.revoke(await open(), logout: true);
    await store.clearing.future;
    waiting = false;
    restore.hide();
    var drained = false;
    final closing = restore.drained.then((_) => drained = true);
    await pumpEventQueue();
    expect(drained, isFalse);
    store.release.completeError(StateError('previous account unavailable'));
    await logout;
    await closing;
    expect(events, isEmpty);
    expect(drained, isTrue);
  });

  test('offline API denies requests before any network dispatch', () async {
    final api = offlineWorkspaceApi(base, allowInsecure: false);
    addTearDown(api.close);
    await expectLater(
      api.accountProfile(),
      throwsA(isA<ApiTransportException>()),
    );
    expect(api.accessToken, isNull);
  });

  test(
    'only the grant confirmed after opening can publish an offline view',
    () async {
      final opening = restore.show(base);
      await pumpEventQueue();
      final first = views.single;
      store.grant = 'second';
      first.opened.complete();
      await opening;
      expect(first.closes, 1);
      expect(restore.visible, isNull);
      final next = restore.show(base);
      await pumpEventQueue();
      expect(views, hasLength(1));
      first.closeGate.complete();
      await pumpEventQueue();
      expect(views.last.grant, 'second');
      views.last.opened.complete();
      await next;
      expect(restore.visible, same(views.last));
    },
  );

  test('a login retires the half-open view and never publishes it', () async {
    final opening = restore.show(base);
    await pumpEventQueue();
    waiting = false;
    views.single.opened.complete();
    await opening;
    expect(restore.visible, isNull);
    expect(views.single.closes, 1);
    restore.hide();
    expect(views.single.closes, 1);
  });

  test('concurrent requests for the same catalog open one view', () async {
    final first = restore.show(base);
    await pumpEventQueue();
    final view = views.single;
    await restore.show(base);
    view.opened.complete();
    await first;
    await restore.show(base);
    expect(views, hasLength(1));
    expect(restore.visible, same(view));
    restore.hide();
    expect(restore.visible, isNull);
    expect(view.closes, 1);
  });
}
