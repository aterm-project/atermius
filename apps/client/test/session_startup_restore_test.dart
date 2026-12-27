import 'package:aterm_client/main.dart';
import 'package:aterm_client/storage/workspace_mode.dart';
import 'package:aterm_client/storage/local_profile_catalog.dart';
import 'package:flutter/material.dart';

import 'dart:async';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/auth/session_credentials.dart';
import 'package:aterm_client/auth/session_startup.dart';
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/storage/offline_host_directory.dart';
import 'package:aterm_client/storage/wallpaper_store.dart';
import 'package:aterm_client/sync/wallpaper_sync.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

const _hint = SessionResumeHint(
  username: 'alice',
  accountId: 'account-a',
  deviceId: 'device-a',
);
SessionCredentials _credentials({
  bool expired = false,
  String account = 'account-a',
}) => SessionCredentials(
  accountId: account,
  deviceId: 'device-a',
  accessToken: 'stored-access',
  refreshToken: 'stored-refresh',
  accessExpiresAt: DateTime.now().toUtc().add(
    Duration(minutes: expired ? -2 : 10),
  ),
);

class _Store extends ClientSecureStore {
  SessionResumeHint? hint = _hint;
  OfflineHostDirectory? directory;
  @override
  Future<OfflineHostDirectory?> offlineHosts(String baseUrl) async => directory;
  late SessionSnapshotRead snapshot;
  int pendingWrites = 0;
  int readyWrites = 0;

  @override
  Future<void> savePendingRotation(
    String base,
    String username,
    SessionCredentials value,
    String secret,
  ) async {
    pendingWrites++;
    snapshot = SessionSnapshotRead.retry(value, secret);
  }

  @override
  Future<void> saveSessionSnapshot(
    String base,
    String username,
    SessionCredentials value,
  ) => saveSessionCredentials(base, username, value);

  @override
  Future<void> saveRefreshToken(
    String base,
    String username,
    String token,
  ) async {}

  Future<String?> Function() deviceAccount = () async => 'account-a';
  @override
  Future<String?> deviceAccountId(String base) => deviceAccount();
  @override
  Future<String?> lastServer() async => 'https://example.test/tenant';
  @override
  Future<SessionResumeHint?> sessionResumeHint(String base) async => hint;
  @override
  Future<SessionSnapshotRead> readSessionSnapshot(
    String base,
    String username,
    String device,
  ) async {
    expect(username, 'alice');
    expect(device, 'device-a');
    return snapshot;
  }

  @override
  Future<void> markSessionRotationPending(
    String base,
    String username,
    SessionScope scope,
  ) async {
    pendingWrites++;
    snapshot = const SessionSnapshotRead.rotationPending();
  }

  @override
  Future<void> saveSessionCredentials(
    String base,
    String username,
    SessionCredentials value,
  ) async {
    readyWrites++;
    snapshot = SessionSnapshotRead.ready(value);
  }

  @override
  Future<void> clearSessionResumeHint(
    String base, {
    String? accountId,
    String? deviceId,
  }) async {
    hint = null;
  }

  @override
  Future<bool> deleteSessionCredentialsIfCurrent(
    String base,
    String username, {
    required String deviceId,
    required String expectedRefreshToken,
  }) async {
    snapshot = const SessionSnapshotRead.missing();
    return true;
  }
}

class _Lock implements SessionRefreshLock {
  Future<void>? _tail;
  @override
  Future<T> run<T>(Future<T> Function() action) async {
    final previous = _tail;
    final release = Completer<void>();
    _tail = release.future;
    if (previous != null) await previous;
    try {
      return await action();
    } finally {
      release.complete();
    }
  }
}

class _Notifier implements SessionUpdateNotifier {
  @override
  Stream<SessionUpdateEvent> get updates => const Stream.empty();
  @override
  void signal(SessionUpdateEvent event) {}
  @override
  void dispose() {}
}

class _Api extends ApiClient {
  _Api() : super(baseUrl: 'https://example.test/tenant');
  int profiles = 0;
  int refreshes = 0;
  bool rejected = false;
  Object? offline;
  Object? profileError;
  Object? refreshError;
  final secrets = <String>[];
  @override
  Future<AuthSession> refreshWithSecret(String token, String secret) async {
    secrets.add(secret);
    if (refreshError case final error?) throw error;
    return refresh(token);
  }

  bool wrongAccount = false;
  Completer<void>? profileGate;
  @override
  Future<AccountProfile> accountProfile() async {
    profiles++;
    if (profileError case final error?) throw error;
    await profileGate?.future;
    if (rejected) {
      throw const ApiException(
        statusCode: 401,
        code: 'AUTH_REQUIRED',
        message: 'private token detail',
        details: {},
      );
    }
    return AccountProfile(
      accountId: wrongAccount ? 'another-account' : 'account-a',
      deviceId: 'device-a',
      accountKeyEnvelopeVersion: 1,
      accountKeyEnvelope: const {},
    );
  }

  @override
  Future<AuthSession> refresh(String token) async {
    refreshes++;
    expect(token, 'stored-refresh');
    if (rejected) {
      throw const ApiException(
        statusCode: 401,
        code: 'AUTH_REQUIRED',
        message: 'private token detail',
        details: {},
      );
    }
    return const AuthSession(
      accountId: 'account-a',
      deviceId: 'device-a',
      accessToken: 'rotated-access',
      refreshToken: 'rotated-refresh',
      expiresIn: 900,
      vaults: [],
    );
  }

  @override
  Future<void> logout() async {}
}

class _Controller extends AppController {
  _Controller({
    required super.sodium,
    required super.database,
    required super.secureStore,
    required this.client,
  }) : super(
         sessionRefreshLockForTesting: _Lock(),
         sessionUpdateNotifierForTesting: _Notifier(),
       );
  final _Api client;
  @override
  Future<void> configureServer(String value, {bool showBusy = true}) async {
    // Instance pin verification is separately covered by instance identity
    // tests; here the activation boundary is already trusted.
    if (client.offline case final error?) throw error;
    api = client;
    serverUrl = value;
    stage = ClientStage.login;
  }
}

class _ModeStore implements WorkspaceModeStore {
  WorkspaceMode value = WorkspaceMode.local;
  @override
  Future<WorkspaceMode?> read() async => value;
  @override
  Future<void> write(WorkspaceMode value) async {
    this.value = value;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SodiumSumo sodium;
  late ClientDatabase database;
  late _Store store;
  late _Api api;
  late _Controller controller;
  setUpAll(() async => sodium = await SodiumSumoInit.init());
  setUp(() {
    database = ClientDatabase.forTesting(NativeDatabase.memory());
    store = _Store()..snapshot = SessionSnapshotRead.ready(_credentials());
    api = _Api();
    controller = _Controller(
      sodium: sodium,
      database: database,
      secureStore: store,
      client: api,
    );
  });
  tearDown(() async {
    await controller.closeWorkspace();
  });

  test('the wallpaper changes hands once the last account is known, and the session does not wait for it', () async {
    final lastAccount = Completer<String?>();
    store.deviceAccount = () => lastAccount.future;
    final wallpaper = AppWallpaperAccount(controller);
    expect(wallpaper.wallpaperOwner, isNull);
    await controller.restoreLastServer();
    expect(controller.stage, ClientStage.workspace);
    expect(wallpaper.wallpaperOwner, isNull);
    var changes = 0;
    wallpaper.addListener(() => changes++);
    lastAccount.complete('account-a');
    await pumpEventQueue();
    expect(changes, greaterThan(0));
    expect(wallpaper.wallpaperOwner, WallpaperOwner.account('account-a'));
    expect(wallpaper.wallpaperOwnerUsedDeviceLast, isTrue);
  });
  test(
    'storage that cannot name the last account leaves the session alone',
    () async {
      store.deviceAccount = () async => throw StateError('locked');
      final wallpaper = AppWallpaperAccount(controller);
      await controller.restoreLastServer();
      await pumpEventQueue();
      expect(controller.stage, ClientStage.workspace);
      expect(wallpaper.wallpaperOwner, WallpaperOwner.account('account-a'));
    },
  );
  test('restores validated session to locked workspace without device or vault keys', () async {
    await controller.restoreLastServer();
    expect(controller.stage, ClientStage.workspace);
    expect(controller.workspaceLocked, isTrue);
    expect(controller.authenticatedUsername, 'alice');
    expect(controller.session?.accessToken, 'stored-access');
    expect(controller.identity, isNull);
    expect(controller.account, isNull);
    expect(controller.hosts, isEmpty);
    expect(api.profiles, 1);
    expect(api.refreshes, 0);
    expect(store.pendingWrites, 0);
  });

  const retryInstance = InstanceInfo(
    instanceId: 'instance',
    serverSpaceId: 'space',
    generation: '1',
    protocolVersion: 1,
    setupRequired: false,
    capabilities: ['refresh_retry_v1'],
  );

  test(
    'offline startup waits for verification and recovers without signing in',
    () async {
      api.offline = const ApiTransportException(
        method: 'GET',
        path: '/api/v1/instance',
      );
      await controller.restoreLastServer();
      expect(controller.waitingForSessionRestore, isTrue);
      expect(controller.session, isNull);
      expect(api.profiles, 0);
      api.offline = null;
      api.profileError = const ApiException(
        statusCode: 503,
        code: 'UNAVAILABLE',
        message: '',
      );
      await controller.restoreLastServer();
      expect(controller.waitingForSessionRestore, isTrue);
      expect(api.accessToken, isNull);
      expect(store.hint, _hint);
      api.profileError = null;
      await controller.restoreLastServer();
      expect(controller.waitingForSessionRestore, isFalse);
      expect(controller.authenticated, isTrue);
      expect(controller.workspaceLocked, isTrue);
      expect(api.refreshes, 0);
    },
  );

  testWidgets(
    'a stalled check yields to the cached directory and retries in place',
    (tester) async {
      store.directory = const OfflineHostDirectory('My Vault', [
        (name: 'Office', address: 'office.example', port: 22, protocol: 'ssh'),
        (
          name: 'Backup',
          address: 'backup.example',
          port: 3389,
          protocol: 'rdp',
        ),
      ]);
      api.profileGate = Completer<void>();
      await tester.pumpWidget(AtermiusApp(controller: controller));
      await tester.pump();
      expect(api.profiles, 1);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
      await tester.pump();
      expect(find.text('Offline'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(find.text('Office'), findsOneWidget);
      expect(controller.session, isNull);
      expect(controller.identity, isNull);
      await tester.enterText(find.byType(TextField), 'backup');
      await tester.pump();
      expect(find.text('Office'), findsNothing);
      expect(find.text('Backup'), findsOneWidget);
      api.profileGate!.completeError(TimeoutException('interrupted'));
      await tester.pump();
      api.profileGate = Completer<void>();
      await tester.pump(const Duration(seconds: 3));
      expect(api.profiles, 2);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(find.text('Backup'), findsOneWidget);
      expect(find.text('Office'), findsNothing);
      await controller.restoreLastServer();
      expect(api.profiles, 2);
      api.profileGate!.complete();
      await tester.pump();
      await tester.pump();
      expect(controller.waitingForSessionRestore, isFalse);
      expect(controller.offlineHosts, isNull);
      expect(controller.workspaceLocked, isTrue);
      expect(find.text('Workspace locked'), findsOneWidget);
      await tester.runAsync(() => controller.closeWorkspace());
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'offline server startup never opens or advertises a local profile',
    (tester) async {
      final mode = _ModeStore()..value = WorkspaceMode.server;
      var localStarts = 0;
      api.offline = TimeoutException('offline');
      await tester.pumpWidget(
        AtermiusApp(
          controller: controller,
          modeStore: mode,
          enableProfileModeSelection: true,
          crypto: VaultCrypto(sodium),
          localProfileCatalogInitializer: () async {
            localStarts++;
            return LocalProfileCatalog.forTesting(NativeDatabase.memory());
          },
        ),
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('offline_workspace')), findsOneWidget);
      expect(find.textContaining('Local mode'), findsNothing);
      await tester.pump(const Duration(seconds: 4));
      expect(mode.value, WorkspaceMode.server);
      expect(localStarts, 0);
      await tester.runAsync(() => controller.closeWorkspace());
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'cancel stops offline retries without erasing the saved session',
    (tester) async {
      api.offline = TimeoutException('connection lost');
      await tester.pumpWidget(AtermiusApp(controller: controller));
      await tester.pump();
      expect(controller.waitingForSessionRestore, isTrue);
      controller.cancelSessionRestoreRetry();
      api.offline = null;
      await tester.pump(const Duration(seconds: 40));
      expect(controller.waitingForSessionRestore, isFalse);
      expect(api.profiles, 0);
      expect(store.hint, _hint);
      await tester.runAsync(() => controller.closeWorkspace());
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test(
    'an interrupted startup rotation is resumed with its original secret',
    () async {
      controller.instance = retryInstance;
      store.snapshot = SessionSnapshotRead.ready(_credentials(expired: true));
      api.refreshError = TimeoutException('offline');
      await controller.restoreLastServer();
      expect(controller.waitingForSessionRestore, isTrue);
      expect(controller.authenticated, isFalse);
      expect(store.snapshot.rotationSecret, api.secrets.single);
      api.refreshError = null;
      await controller.restoreLastServer();
      expect(controller.authenticated, isTrue);
      expect(api.secrets, [api.secrets.first, api.secrets.first]);
      expect(store.pendingWrites, 1);
      expect(store.snapshot.rotationSecret, isNull);
      expect(controller.session?.refreshToken, 'rotated-refresh');
    },
  );

  test(
    'repeated outages and gateway denials keep a live workspace signed in',
    () async {
      controller.instance = retryInstance;
      await controller.restoreLastServer();
      final original = controller.session;
      for (final error in [
        TimeoutException('lost response'),
        const ApiException(statusCode: 503, code: 'AUTH_REQUIRED', message: ''),
        const ApiException(statusCode: 429, code: 'RATE_LIMITED', message: ''),
        const ApiException(
          statusCode: 401,
          code: 'INVALID_RESPONSE',
          message: '',
        ),
        const ApiException(
          statusCode: 403,
          code: 'NETWORK_BLOCKED',
          message: '',
        ),
      ]) {
        api.refreshError = error;
        expect(await controller.refreshSessionForTesting(), isFalse);
        expect(controller.authenticated, isTrue);
        expect(controller.session, same(original));
        expect(api.accessToken, original!.accessToken);
        expect(store.snapshot.rotationSecret, api.secrets.first);
      }
      api.refreshError = null;
      expect(await controller.refreshSessionForTesting(), isTrue);
      expect(api.secrets.toSet(), hasLength(1));
      expect(controller.session?.refreshToken, 'rotated-refresh');
    },
  );

  test('an explicitly revoked device still ends the active session', () async {
    controller.instance = retryInstance;
    await controller.restoreLastServer();
    api.refreshError = const ApiException(
      statusCode: 403,
      code: 'DEVICE_REVOKED',
      message: '',
    );
    expect(await controller.refreshSessionForTesting(), isFalse);
    expect(controller.session, isNull);
    expect(controller.stage, ClientStage.login);
  });

  test('legacy pending request does not erase the open workspace', () async {
    await controller.restoreLastServer();
    store.snapshot = const SessionSnapshotRead.rotationPending();
    expect(await controller.refreshSessionForTesting(), isFalse);
    expect(controller.authenticated, isTrue);
    expect(api.refreshes, 0);
  });

  test(
    'expired access rotates the persisted snapshot before restoring',
    () async {
      store.snapshot = SessionSnapshotRead.ready(_credentials(expired: true));
      await controller.restoreLastServer();
      expect(controller.workspaceLocked, isTrue);
      expect(controller.session?.accessToken, 'rotated-access');
      expect(api.refreshes, 1);
      expect(store.pendingWrites, 1);
      expect(store.readyWrites, 1);
    },
  );
  test(
    'revoked refresh leaves normal login and no secret error disclosure',
    () async {
      store.snapshot = SessionSnapshotRead.ready(_credentials(expired: true));
      api.rejected = true;
      await controller.restoreLastServer();
      expect(controller.stage, ClientStage.login);
      expect(controller.session, isNull);
      expect(controller.workspaceLocked, isFalse);
      expect(api.accessToken, isNull);
      expect(controller.noticeMessage, isNull);
      expect(store.snapshot.status, SessionSnapshotStatus.rotationPending);
    },
  );
  for (final status in [
    const SessionSnapshotRead.missing(),
    const SessionSnapshotRead.invalid(),
    const SessionSnapshotRead.rotationPending(),
  ]) {
    test(
      'non-ready snapshot ${status.status} cannot authorize refresh or restore',
      () async {
        store.snapshot = status;
        await controller.restoreLastServer();
        expect(controller.stage, ClientStage.login);
        expect(controller.session, isNull);
        expect(api.refreshes, 0);
        expect(api.profiles, 0);
      },
    );
  }
  test(
    'snapshot account mismatch and live account mismatch fail closed',
    () async {
      store.snapshot = SessionSnapshotRead.ready(
        _credentials(account: 'other'),
      );
      await controller.restoreLastServer();
      expect(controller.session, isNull);
      expect(api.profiles, 0);
      store.snapshot = SessionSnapshotRead.ready(_credentials());
      api.wrongAccount = true;
      await controller.restoreLastServer();
      expect(controller.session, isNull);
      expect(api.accessToken, isNull);
    },
  );
  test(
    'logout during live startup validation cannot resurrect the session',
    () async {
      api.profileGate = Completer<void>();
      final restoring = controller.restoreLastServer();
      while (api.profiles == 0) {
        await Future<void>.delayed(Duration.zero);
      }
      await controller.logout();
      api.profileGate!.complete();
      await restoring;
      expect(controller.session, isNull);
      expect(controller.stage, ClientStage.login);
      expect(store.hint, isNull);
    },
  );
  testWidgets(
    'switching remembered local mode to server resumes the locked session without chooser',
    (tester) async {
      final mode = _ModeStore();
      await tester.pumpWidget(
        AtermiusApp(
          modeStore: mode,
          enableProfileModeSelection: true,
          crypto: VaultCrypto(sodium),
          localProfileCatalogInitializer: () async =>
              LocalProfileCatalog.forTesting(NativeDatabase.memory()),
          serverInitializer: () async => controller,
        ),
      );
      // The first launch tries to make a local profile, which needs real time.
      for (
        var i = 0;
        i < 100 && find.text('No local profiles yet').evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pumpAndSettle();
      expect(find.text('No local profiles yet'), findsOneWidget);
      expect(api.profiles, 0);
      await tester.tap(find.byTooltip('Host menu · click to open'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('local_profile_preferences_toggle')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('workspace_mode_switch')));
      await tester.pumpAndSettle();
      expect(find.text('Choose a workspace'), findsNothing);
      expect(
        controller.workspaceLocked,
        isTrue,
        reason:
            'stage=${controller.stage} profiles=${api.profiles} notice=${controller.noticeMessage} error=${controller.errorMessage}',
      );
      expect(find.text('Workspace locked'), findsOneWidget);
      expect(mode.value, WorkspaceMode.server);
      expect(controller.identity, isNull);
      expect(controller.workspaceLocked, isTrue);
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      tester.view.viewInsets = const FakeViewPadding(bottom: 240);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Unlock workspace'));
      expect(tester.takeException(), isNull);
      await tester.runAsync(() => controller.closeWorkspace());
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );
}
