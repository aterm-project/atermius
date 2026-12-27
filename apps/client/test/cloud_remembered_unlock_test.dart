// ignore_for_file: depend_on_referenced_packages
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/main.dart';
import 'package:aterm_client/ui/app_shell.dart';
import 'package:aterm_client/ui/offline_workspace_screen.dart';
import 'package:flutter/material.dart';
import 'package:aterm_client/auth/session_credentials.dart';
import 'package:aterm_client/auth/session_startup.dart';
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/crypto/jcs.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/sync/sync_repository.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/storage/offline_host_directory.dart';
import 'package:cryptography/cryptography.dart' as crypto;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/test/test_flutter_secure_storage_platform.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';
import 'support/l10n_fixture.dart';

const _account = '11111111-aaaa-4aaa-8aaa-111111111111';
const _instance = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const _space = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const _device = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
const _base = 'https://example.test/tenant';
const _info = InstanceInfo(
  instanceId: _instance,
  serverSpaceId: _space,
  generation: _instance,
  protocolVersion: 1,
  setupRequired: false,
  capabilities: [],
  signingPublicKey: 'test-pin',
);

class _Api extends ApiClient {
  _Api() : super(baseUrl: _base);
  int version = 1;
  Map<String, dynamic> envelope = {};
  KdfParameters? params;
  @override
  Future<Map<String, dynamic>> prelogin(String username) async => {
    'kdf': params!.toJson(),
  };
  @override
  Future<AuthSession> refresh(String token) async => const AuthSession(
    accountId: _account,
    deviceId: _device,
    accessToken: 'access',
    refreshToken: 'refresh',
    expiresIn: 900,
    vaults: [],
  );
  bool revoked = false;
  Completer<void>? gate;
  @override
  Future<AccountProfile> accountProfile() async {
    await gate?.future;
    if (revoked) throw StateError('revoked');
    return AccountProfile(
      accountId: _account,
      deviceId: _device,
      accountKeyEnvelopeVersion: version,
      accountKeyEnvelope: envelope,
    );
  }

  @override
  Future<List<VaultDescriptor>> vaults() async {
    if (vaultsError case final error?) throw error;
    return descriptors;
  }

  Object? connectError;
  final descriptors = <VaultDescriptor>[];
  final manifests = <String, Map<String, dynamic>>{};
  List<Map<String, dynamic>> signers = [];
  @override
  Future<List<Map<String, dynamic>>> vaultDevices(String vaultId) async =>
      signers;
  @override
  Future<Map<String, dynamic>> membership(
    String vaultId, {
    int from = 0,
  }) async => {
    'manifests': [manifests[vaultId]!],
  };

  Object? vaultsError;
  @override
  Future<List<Map<String, dynamic>>> devices() async => [];
  @override
  Future<void> logout() async {}
}

class _StoragePlatform extends TestFlutterSecureStoragePlatform {
  _StoragePlatform(super.data);
  bool failDelete = false;
  Completer<void>? deviceGate;
  final deviceRead = Completer<void>();
  @override
  Future<String?> read({
    required String key,
    required Map<String, String> options,
  }) async {
    if (key.endsWith('.device') &&
        !key.contains('.session.') &&
        deviceGate != null) {
      if (!deviceRead.isCompleted) deviceRead.complete();
      await deviceGate!.future;
    }
    return super.read(key: key, options: options);
  }

  @override
  Future<void> delete({
    required String key,
    required Map<String, String> options,
  }) async {
    if (failDelete) throw StateError('native secure deletion failed');
    await super.delete(key: key, options: options);
  }
}

class _Lock implements SessionRefreshLock {
  @override
  Future<T> run<T>(Future<T> Function() action) => action();
}

class _Controller extends AppController {
  _Controller(
    SodiumSumo sodium,
    ClientSecureStore store,
    this.client, {
    ClientDatabase? db,
    super.sshConnectorForTesting,
  }) : super(
         sodium: sodium,
         secureStore: store,
         database: db ?? ClientDatabase.forTesting(NativeDatabase.memory()),
         sessionRefreshLockForTesting: _Lock(),
       );
  final _Api client;
  InstanceInfo info = _info;
  Completer<void>? connecting;
  Completer<void>? resumeConnection;
  @override
  Future<void> configureServer(String value, {bool showBusy = true}) async {
    if (resumeConnection != null) {
      connecting!.complete();
      await resumeConnection!.future;
    }
    if (client.connectError case final error?) throw error;
    api = client;
    instance = info;
    stage = ClientStage.login;
  }
}

void main() {
  useAppLocaleFixture('zh');
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late Map<String, String> values;
  late ClientSecureStore store;
  late _StoragePlatform platform;
  late SodiumSumo sodium;
  late _Api api;
  late _Controller controller;
  late Map<String, Object> binding;
  setUpAll(() async {
    sodium = await SodiumSumoInit.init();
  });
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('cloud-resume-test');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => temp.path,
        );
    values = {};
    platform = _StoragePlatform(values);
    FlutterSecureStoragePlatform.instance = platform;
    store = ClientSecureStore();
    api = _Api();
    controller = _Controller(sodium, store, api);
    binding = {
      'instance_id': _instance,
      'server_space_id': _space,
      'account_id': _account,
      'device_id': _device,
      'envelope_version': 1,
      'envelope_sha256': base64Encode(
        (await crypto.Sha256().hash(utf8.encode('{}'))).bytes,
      ),
    };
    await store.saveLastServer(_base);
    await store.saveSessionResumeHint(
      _base,
      const SessionResumeHint(
        username: 'alice',
        accountId: _account,
        deviceId: _device,
      ),
    );
    await store.saveSessionCredentials(
      _base,
      'alice',
      SessionCredentials(
        accountId: _account,
        deviceId: _device,
        accessToken: 'access',
        refreshToken: 'refresh',
        accessExpiresAt: DateTime.now().toUtc().add(
          const Duration(minutes: 10),
        ),
      ),
    );
    final identity = DeviceIdentity(
      deviceId: _device,
      signing: sodium.crypto.sign.keyPair(),
      encryption: sodium.crypto.box.keyPair(),
    );
    await store.saveDevice(_base, identity);
    identity.dispose();
    await store.saveRememberedAccountKey(
      _base,
      binding: binding,
      accountKey: Uint8List.fromList(List.filled(32, 42)),
    );
  });
  tearDown(() async {
    await controller.closeWorkspace();
    await temp.delete(recursive: true);
  });
  const pin = ServerIdentityPin(
    instanceId: _instance,
    serverSpaceId: _space,
    signingPublicKey: 'test-pin',
  );

  Future<void> saveDirectory() async {
    await store.saveServerIdentityPin(_base, pin);
    final directory = OfflineHostDirectory.capture('Personal', [
      const HostRecord(
        id: 'host',
        name: 'Gateway',
        address: 'gateway.test',
        username: 'sensitive-user',
        credentialId: 'sensitive-id',
      ),
    ]).encode();
    expect(directory, isNot(contains('sensitive')));
    await store.saveOfflineHosts(
      _base,
      binding: binding,
      signingPublicKey: pin.signingPublicKey,
      directory: directory,
    );
    expect(
      (await store.offlineHosts(_base))?.hosts.single.address,
      'gateway.test',
    );
  }

  Future<String> addVault(String name) async {
    final identity = (await store.loadDevice(_base, controller.crypto))!;
    try {
      final material = await controller.crypto.createInitialVault(
        accountId: _account,
        name: name,
        identity: identity,
      );
      final id = material.vaultId;
      api.descriptors.add(
        VaultDescriptor(
          id: id,
          role: 'owner',
          activeKeyEpoch: '1',
          membershipVersion: '1',
          keyEnvelopes: [
            Map<String, dynamic>.from(material.payload['key_envelope'] as Map),
          ],
        ),
      );
      api.manifests[id] = Map<String, dynamic>.from(
        material.payload['membership'] as Map,
      );
      api.signers = [
        {
          'device_id': _device,
          'user_id': _account,
          'signing_public_key': encodeBase64Url(identity.signing.publicKey),
        },
      ];
      material.vaultKey.fillRange(0, material.vaultKey.length, 0);
      return id;
    } finally {
      identity.dispose();
    }
  }

  Future<void> waitUntil(bool Function() check) async {
    for (var i = 0; i < 200 && !check(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(check(), isTrue);
  }

  Future<void> prepareCache({SshConnectorForTesting? connector}) async {
    await store.saveServerIdentityPin(_base, pin);
    await addVault('Personal');
    final team = await addVault('Operations');
    await controller.setAutomaticSyncEnabled(false);
    await controller.restoreLastServer();
    expect(controller.workspaceLocked, isFalse);
    await controller.selectVault(team);
    await controller.saveCredential(
      const CredentialRecord(
        id: '11111111-1111-4111-8111-111111111111',
        name: 'Production login',
        username: 'user',
        secret: 'private-test-value',
      ),
    );
    await controller.saveGroup(
      const GroupRecord(
        id: '22222222-2222-4222-8222-222222222222',
        name: 'Routers',
      ),
    );
    await controller.saveHost(
      const HostRecord(
        id: '33333333-3333-4333-8333-333333333333',
        name: 'Gateway',
        address: 'gateway.test',
        username: 'user',
        credentialId: '11111111-1111-4111-8111-111111111111',
        groupId: '22222222-2222-4222-8222-222222222222',
      ),
    );
    await controller.approveKnownHost(
      host: 'gateway.test',
      port: 22,
      algorithm: 'ssh-ed25519',
      fingerprint: 'SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
    );
    await waitUntil(
      () => values.entries.any(
        (e) => e.key.endsWith('.offline-vaults.v1') && e.value.contains(team),
      ),
    );
    final saved = (await store.offlineVaults(_base))!;
    expect(saved.catalog.selected, team);
    expect(saved.grant, isNot(contains('private-test-value')));
    expect(saved.grant, isNot(contains('gateway.test')));
    final db = controller.database;
    await controller.disposeAndDrain();
    api.connectError = TimeoutException('offline');
    controller = _Controller(
      sodium,
      store,
      api,
      db: db,
      sshConnectorForTesting: connector,
    );
    await controller.setAutomaticSyncEnabled(false);
  }

  test('cold start opens encrypted server records and preserves offline edits on reconnect', () async {
    await prepareCache();
    await controller.restoreLastServer();
    await waitUntil(() => controller.cachedWorkspace != null);
    final cached = controller.cachedWorkspace!;
    expect(controller.session, isNull);
    expect(cached.session, isNull);
    expect(cached.authenticated, isFalse);
    expect(cached.api!.accessToken, isNull);
    await expectLater(
      cached.api!.accountProfile(),
      throwsA(isA<ApiTransportException>()),
    );
    expect(cached.syncDisplayStatus, 'offline');
    expect(cached.currentVaultName, 'Operations');
    expect(cached.hosts.single.name, 'Gateway');
    expect(cached.credentials.single.secret, 'private-test-value');
    expect(cached.groups.single.name, 'Routers');
    expect(
      await cached.knownHostTrustStatus(
        host: 'gateway.test',
        port: 22,
        algorithm: 'ssh-ed25519',
        fingerprint: 'SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
      ),
      KnownHostTrustStatus.trusted,
    );
    await cached.selectVault(api.descriptors.first.id);
    expect(cached.currentVaultName, 'Personal');
    expect(cached.hosts, isEmpty);
    expect(cached.credentials, isEmpty);
    await cached.saveSnippet(
      const SnippetRecord(
        id: '44444444-4444-4444-8444-444444444444',
        title: 'Status',
        body: 'uptime',
      ),
    );
    await controller.restoreLastServer();
    expect(controller.cachedWorkspace, same(cached));
    api.connectError = null;
    await controller.restoreLastServer();
    expect(controller.authenticated, isTrue);
    expect(controller.cachedWorkspace, isNull);
    expect(cached.identity, isNull);
    expect(controller.currentVaultName, 'Personal');
    expect(controller.snippets.single.title, 'Status');
    expect(controller.pendingCount, greaterThan(0));
  });

  testWidgets('offline startup shows the server shell and the cached host', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await prepareCache();
      await controller.restoreLastServer();
      await waitUntil(() => controller.cachedWorkspace != null);
    });
    await tester.pumpWidget(AtermiusApp(controller: controller));
    await tester.pump();
    expect(find.byType(CachedWorkspaceView), findsOneWidget);
    expect(find.byType(AppShell), findsOneWidget);
    expect(find.text('Gateway'), findsWidgets);
    expect(find.byType(OfflineWorkspaceScreen), findsNothing);
    await tester.runAsync(() => controller.closeWorkspace());
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test(
    'direct SSH uses the cached credential and still checks the saved key',
    () async {
      var trusted = false;
      final stop = StateError('stop at the SSH authentication boundary');
      await prepareCache(
        connector:
            ({
              required host,
              required credential,
              required verifyHostKey,
            }) async {
              expect(credential.secret, 'private-test-value');
              trusted = await verifyHostKey(
                'ssh-ed25519',
                'SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
              );
              throw stop;
            },
      );
      await controller.restoreLastServer();
      await waitUntil(() => controller.cachedWorkspace != null);
      final cached = controller.cachedWorkspace!;
      await expectLater(
        cached.openTerminalTab(cached.hosts.single),
        throwsA(same(stop)),
      );
      expect(trusted, isTrue);
    },
  );

  test(
    'logout from the cache removes the saved session and stops retries',
    () async {
      await prepareCache();
      await controller.restoreLastServer();
      await waitUntil(() => controller.cachedWorkspace != null);
      await controller.cachedWorkspace!.logout();
      expect(controller.waitingForSessionRestore, isFalse);
      expect(controller.cachedWorkspace, isNull);
      expect(await store.sessionResumeHint(_base), isNull);
      expect(
        await store.readSessionCredentials(_base, 'alice', _device),
        isNull,
      );
      expect(await store.offlineVaults(_base), isNull);
    },
  );

  test('an in-flight retry cannot restart recovery after cached logout', () async {
    await prepareCache();
    await controller.restoreLastServer();
    await waitUntil(() => controller.cachedWorkspace != null);
    final cached = controller.cachedWorkspace!;
    final entered = controller.connecting = Completer<void>();
    final finish = controller.resumeConnection = Completer<void>();
    final retry = controller.restoreLastServer();
    await entered.future;
    await cached.logout();
    finish.complete();
    await retry;
    expect(controller.restoringStoredSession, isFalse);
    expect(controller.waitingForSessionRestore, isFalse);
    expect(controller.cachedWorkspace, isNull);
    expect(controller.session, isNull);
    expect(await store.sessionResumeHint(_base), isNull);
  });

  test('an offline check cannot publish after another window locks', () async {
    await prepareCache();
    platform.deviceGate = Completer<void>();
    await controller.restoreLastServer();
    await platform.deviceRead.future.timeout(const Duration(seconds: 3));
    await store.clearRememberedAccountKey(
      _base,
      accountId: _account,
      deviceId: _device,
    );
    platform.deviceGate!.complete();
    await pumpEventQueue(times: 100);
    expect(controller.cachedWorkspace, isNull);
    expect(controller.session, isNull);
  });

  test(
    'a changed server pin or device owner invalidates the catalog',
    () async {
      await prepareCache();
      await store.saveServerIdentityPin(
        _base,
        const ServerIdentityPin(
          instanceId: _instance,
          serverSpaceId: _space,
          signingPublicKey: 'replacement',
        ),
      );
      expect(await store.offlineVaults(_base), isNull);
      await store.saveServerIdentityPin(_base, pin);
      await store.saveDeviceAccountId(_base, 'another-account');
      expect(await store.offlineVaults(_base), isNull);
    },
  );

  test('a damaged signed membership cannot unlock any cached Vault', () async {
    await prepareCache();
    final key = values.keys.singleWhere(
      (key) => key.endsWith('.offline-vaults.v1'),
    );
    final first = api.descriptors.first;
    final signature = api.manifests[first.id]!['signature'] as String;
    expect(values[key], contains(signature));
    values[key] = values[key]!.replaceFirst(signature, 'invalid');
    platform.deviceGate = Completer<void>();
    await controller.restoreLastServer();
    await platform.deviceRead.future.timeout(const Duration(seconds: 3));
    platform.deviceGate!.complete();
    await pumpEventQueue(times: 100);
    expect(controller.cachedWorkspace, isNull);
    expect(controller.identity, isNull);
    expect(controller.session, isNull);
  });

  test('an HTTP denial cannot open the saved Vaults', () async {
    await prepareCache();
    api.connectError = const ApiException(
      statusCode: 403,
      code: 'NETWORK_BLOCKED',
      message: '',
    );
    await controller.restoreLastServer();
    await pumpEventQueue(times: 50);
    expect(controller.cachedWorkspace, isNull);
    expect(controller.offlineHosts, isNull);
    expect(controller.identity, isNull);
  });

  test(
    'locking a cached workspace revokes the cache and the next auto-unlock',
    () async {
      await prepareCache();
      await controller.restoreLastServer();
      await waitUntil(() => controller.cachedWorkspace != null);
      await controller.cachedWorkspace!.lock();
      expect(controller.cachedWorkspace, isNull);
      expect(await store.offlineVaults(_base), isNull);
      expect(await store.offlineHosts(_base), isNull);
      api.connectError = null;
      await controller.restoreLastServer();
      expect(controller.workspaceLocked, isTrue);
      expect(controller.identity, isNull);
    },
  );

  test(
    'server rejection retires an open cache and the stored catalog',
    () async {
      await prepareCache();
      await controller.restoreLastServer();
      await waitUntil(() => controller.cachedWorkspace != null);
      api.connectError = null;
      api.revoked = true;
      await controller.restoreLastServer();
      expect(controller.session, isNull);
      expect(controller.cachedWorkspace, isNull);
      expect(await store.offlineVaults(_base), isNull);
    },
  );

  test('loss during Vault hydration retires partial keys and retries without a new login', () async {
    await saveDirectory();
    api.vaultsError = const SyncReadTransportUnavailableException(
      path: '/api/v1/devices',
    );
    await controller.restoreLastServer();
    await pumpEventQueue();
    expect(controller.waitingForSessionRestore, isTrue);
    expect(controller.session, isNull);
    expect(controller.identity, isNull);
    expect(controller.offlineHosts?.hosts.single.name, 'Gateway');
    expect(
      await store.rememberedAccountKey(_base, binding: binding),
      isNotNull,
    );
    api.vaultsError = null;
    await controller.restoreLastServer();
    expect(controller.authenticated, isTrue);
    expect(controller.workspaceLocked, isFalse);
    expect(controller.offlineHosts, isNull);
  });

  test('directory needs the saved device session, original pin and remembered unlock', () async {
    await saveDirectory();
    expect(await store.offlineHosts('https://example.test/other'), isNull);
    await store.saveServerIdentityPin(
      _base,
      const ServerIdentityPin(
        instanceId: _instance,
        serverSpaceId: _space,
        signingPublicKey: 'other-pin',
      ),
    );
    expect(await store.offlineHosts(_base), isNull);
    await store.saveServerIdentityPin(_base, pin);
    await store.saveRememberedAccountKey(
      _base,
      binding: binding,
      accountKey: Uint8List.fromList(List.filled(32, 42)),
    );
    expect(await store.offlineHosts(_base), isNull);
    await saveDirectory();
    await store.clearSessionResumeHint(_base);
    expect(await store.offlineHosts(_base), isNull);
  });

  test(
    'locking vetoes the offline directory even if native deletion fails',
    () async {
      await saveDirectory();
      platform.failDelete = true;
      await store.clearRememberedAccountKey(
        _base,
        accountId: _account,
        deviceId: _device,
      );
      expect(await store.offlineHosts(_base), isNull);
    },
  );

  test('native remembered key restores authenticated workspace without password and survives normal close', () async {
    await controller.restoreLastServer();
    expect(controller.workspaceLocked, false);
    expect(controller.stage, ClientStage.workspace);
    expect(controller.identity?.deviceId, _device);
    expect(controller.restoringStoredSession, false);
    await controller.closeWorkspace();
    expect(
      await store.rememberedAccountKey(_base, binding: binding),
      isNotNull,
    );
  });
  test(
    'successful manual unlock remembers the account key automatically',
    () async {
      await store.clearRememberedAccountKey(
        _base,
        accountId: _account,
        deviceId: _device,
      );
      api.params = KdfParameters.defaults(sodium);
      api.envelope = Map<String, dynamic>.from(
        await VaultCrypto(sodium).wrapAccountKey(
          password: 'test password for native unlock',
          params: api.params!,
          accountKey: Uint8List.fromList(List.filled(32, 42)),
        ),
      );
      binding['envelope_sha256'] = base64Encode(
        (await crypto.Sha256().hash(utf8.encode(canonicalJson(api.envelope))))
            .bytes,
      );
      await controller.restoreLastServer();
      expect(controller.workspaceLocked, true);
      await controller.unlockLockedWorkspace(
        password: 'test password for native unlock',
      );
      expect(controller.workspaceLocked, false);
      expect(
        await store.rememberedAccountKey(_base, binding: binding),
        List.filled(32, 42),
      );
    },
  );
  test(
    'explicit lock revokes remembered key and retires in-memory identity',
    () async {
      await controller.restoreLastServer();
      await controller.lock();
      expect(controller.workspaceLocked, true);
      expect(controller.identity, isNull);
      expect(await store.rememberedAccountKey(_base, binding: binding), isNull);
    },
  );
  test('explicit logout removes remembered key', () async {
    await controller.restoreLastServer();
    await controller.logout();
    expect(controller.session, isNull);
    expect(await store.rememberedAccountKey(_base, binding: binding), isNull);
  });
  test(
    'native delete failure still durably vetoes restart auto-unlock',
    () async {
      await controller.restoreLastServer();
      platform.failDelete = true;
      await controller.lock();
      expect(controller.workspaceLocked, true);
      expect(controller.identity, isNull);
      expect(
        values.keys.any((key) => key.endsWith('.remembered-account-key.v1')),
        true,
      );
      expect(await store.rememberedAccountKey(_base, binding: binding), isNull);
    },
  );
  for (final deleteFails in [false, true]) {
    test(
      'marker failure with secure delete failure=$deleteFails retires RAM and reports only double failure',
      () async {
        await controller.restoreLastServer();
        final blocker = File('${temp.path}/blocked-support');
        await blocker.writeAsString('not a directory');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('plugins.flutter.io/path_provider'),
              (_) async => blocker.path,
            );
        platform.failDelete = deleteFails;
        await controller.lock();
        expect(controller.workspaceLocked, true);
        expect(controller.identity, isNull);
        expect(
          controller.errorMessage,
          deleteFails ? contains('无法清除本机自动解锁记录') : isNull,
        );
        expect(
          values.keys.any((key) => key.endsWith('.remembered-account-key.v1')),
          deleteFails,
        );
      },
    );
  }
  test('oversized native remembered record fails closed', () async {
    final key = values.keys.singleWhere(
      (key) => key.endsWith('.remembered-account-key.v1'),
    );
    values[key] = 'x' * 8193;
    expect(await store.rememberedAccountKey(_base, binding: binding), isNull);
    await controller.restoreLastServer();
    expect(controller.workspaceLocked, true);
    expect(controller.identity, isNull);
  });
  test('credentials changed during keychain I/O cannot publish keys or erase newer login', () async {
    platform.deviceGate = Completer<void>();
    final restoring = controller.restoreLastServer();
    await platform.deviceRead.future;
    await store.saveSessionCredentials(
      _base,
      'alice',
      SessionCredentials(
        accountId: _account,
        deviceId: _device,
        accessToken: 'new-access',
        refreshToken: 'new-refresh',
        accessExpiresAt: DateTime.now().toUtc().add(
          const Duration(minutes: 10),
        ),
      ),
    );
    platform.deviceGate!.complete();
    await restoring;
    expect(controller.workspaceLocked, true);
    expect(controller.identity, isNull);
    expect(
      (await store.readSessionCredentials(
        _base,
        'alice',
        _device,
      ))?.refreshToken,
      'new-refresh',
    );
    expect(
      await store.rememberedAccountKey(_base, binding: binding),
      isNotNull,
    );
  });
  test(
    'changed password envelope version fails closed to manual unlock',
    () async {
      await saveDirectory();
      api.version = 2;
      await controller.restoreLastServer();
      expect(await store.offlineHosts(_base), isNull);
      expect(controller.workspaceLocked, true);
      expect(controller.identity, isNull);
    },
  );
  test('changed instance fails closed to manual unlock', () async {
    controller.info = const InstanceInfo(
      instanceId: 'replacement',
      serverSpaceId: _space,
      generation: _instance,
      protocolVersion: 1,
      setupRequired: false,
      capabilities: [],
    );
    await controller.restoreLastServer();
    expect(controller.workspaceLocked, true);
    expect(controller.identity, isNull);
  });
  test('revoked authenticated session cannot load remembered key', () async {
    await saveDirectory();
    api.revoked = true;
    await controller.restoreLastServer();
    expect(await store.offlineHosts(_base), isNull);
    expect(controller.session, isNull);
    expect(controller.identity, isNull);
  });
  test(
    'binding rejects another tenant, account, device, envelope or space',
    () async {
      expect(
        await store.rememberedAccountKey(
          'https://example.test/other',
          binding: binding,
        ),
        isNull,
      );
      for (final entry in binding.entries) {
        final changed = {
          ...binding,
          entry.key: entry.value is int ? 2 : 'other',
        };
        expect(
          await store.rememberedAccountKey(_base, binding: changed),
          isNull,
          reason: entry.key,
        );
      }
    },
  );
}
