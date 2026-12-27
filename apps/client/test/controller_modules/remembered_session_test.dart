import 'dart:typed_data';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/auth/remembered_session.dart';
import 'package:aterm_client/auth/session_credentials.dart';
import 'package:aterm_client/auth/session_startup.dart';
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/storage/offline_vault_catalog.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:flutter_test/flutter_test.dart';

const _base = 'https://example.test/tenant';
const _auth = AuthSession(
  accountId: 'account',
  deviceId: 'device',
  accessToken: 'access',
  refreshToken: 'refresh',
  expiresIn: 900,
  vaults: [],
);
const _instance = InstanceInfo(
  instanceId: 'instance',
  serverSpaceId: 'space',
  signingPublicKey: 'pin',
  generation: 'generation',
  protocolVersion: 1,
  setupRequired: false,
  capabilities: [],
);
const _binding = {
  'instance_id': 'instance',
  'server_space_id': 'space',
  'account_id': 'account',
  'device_id': 'device',
  'envelope_version': 3,
  'envelope_sha256': 'QyWM/3g/5wNtikMDP4MK38YOwDc4JHNUisdCuIgpJ3c=',
};

class _Crypto extends Fake implements VaultCrypto {}

class _Device extends Fake implements DeviceIdentity {
  @override
  String deviceId = _auth.deviceId;
  int disposals = 0;
  @override
  void dispose() => disposals++;
}

class _Store extends Fake implements ClientSecureStore, SessionRefreshLock {
  bool locked = false;
  String access = _auth.accessToken;
  String refresh = _auth.refreshToken;
  final key = Uint8List(32)..fillRange(0, 32, 42);
  final device = _Device();
  SessionResumeHint? hint;
  Uint8List? saved;
  void Function()? onLock;

  @override
  Future<T> run<T>(Future<T> Function() action) async {
    expect(locked, isFalse);
    onLock?.call();
    locked = true;
    try {
      return await action();
    } finally {
      locked = false;
    }
  }

  @override
  Future<void> saveSessionResumeHint(
    String baseUrl,
    SessionResumeHint hint,
  ) async {
    expect(locked, isTrue);
    expect(baseUrl, _base);
    this.hint = hint;
  }

  @override
  Future<SessionCredentials?> readSessionCredentials(
    String baseUrl,
    String username,
    String deviceId,
  ) async {
    expect(locked, isTrue);
    expect((baseUrl, username, deviceId), (_base, 'alice', _auth.deviceId));
    return SessionCredentials(
      accountId: _auth.accountId,
      deviceId: deviceId,
      accessToken: access,
      refreshToken: refresh,
      accessExpiresAt: DateTime.utc(2030),
    );
  }

  @override
  Future<void> saveRememberedAccountKey(
    String baseUrl, {
    required Map<String, Object> binding,
    required Uint8List accountKey,
  }) async {
    expect(locked, isTrue);
    expect(baseUrl, _base);
    expect(binding, _binding);
    saved = accountKey;
  }

  @override
  Future<Uint8List?> rememberedAccountKey(
    String baseUrl, {
    required Map<String, Object> binding,
  }) async {
    expect(locked, isFalse);
    expect(baseUrl, _base);
    expect(binding, _binding);
    return key;
  }

  @override
  Future<DeviceIdentity?> loadDevice(String baseUrl, VaultCrypto crypto) async {
    expect(locked, isFalse);
    expect(baseUrl, _base);
    return device;
  }
}

void main() {
  late _Store store;
  late RememberedSession service;
  late bool current;

  setUp(() {
    store = _Store();
    service = RememberedSession(store, store, _Crypto(), () => 'alice');
    current = true;
  });

  test(
    'binding uses canonical envelope bytes and needs a device and instance',
    () async {
      AccountProfile profile(String device) => AccountProfile(
        accountId: _auth.accountId,
        deviceId: device,
        accountKeyEnvelopeVersion: 3,
        accountKeyEnvelope: const {'b': 2, 'a': 1},
      );
      final valid = profile(_auth.deviceId);
      expect(await RememberedSession.keyBinding(_instance, valid), _binding);
      expect(await RememberedSession.keyBinding(null, valid), isNull);
      expect(
        await RememberedSession.keyBinding(_instance, profile('')),
        isNull,
      );
    },
  );

  test('catalog includes only verified current active vaults', () {
    VaultDescriptor vault(
      String id, {
      String epoch = '1',
      String status = 'active',
    }) => VaultDescriptor(
      id: id,
      role: 'owner',
      activeKeyEpoch: epoch,
      membershipVersion: '1',
      status: status,
    );
    final verified = {
      for (final id in ['active', 'rotated', 'removed', 'pending'])
        id: CachedVault(vault(id), [], []),
    };
    final catalog = RememberedSession.catalog(
      hint: RememberedSession.hintFor('alice', _auth),
      instance: _instance,
      descriptors: [
        vault('active'),
        vault('rotated', epoch: '2'),
        vault('pending', status: 'pending'),
        vault('unverified'),
      ],
      verified: verified,
      selected: 'active',
    );
    expect(catalog.vaults, {'active': verified['active']});
    expect(catalog.selected, 'active');
    expect(verified, hasLength(4));
  });

  test(
    'a superseded sign-in cannot replace the hint after waiting for the lock',
    () async {
      Future<void> save() => service.saveHint(
        baseUrl: _base,
        username: 'alice',
        auth: _auth,
        isCurrent: () => current,
      );
      store.onLock = () => current = false;
      await save();
      expect(store.hint, isNull);
      store.onLock = null;
      current = true;
      await save();
      expect(store.hint?.username, 'alice');
      expect(store.hint?.accountId, _auth.accountId);
      expect(store.hint?.deviceId, _auth.deviceId);
    },
  );

  test('saving a key requires the original refresh token but allows renewed access', () async {
    Future<void> save() => service.saveKey(
      baseUrl: _base,
      auth: _auth,
      binding: _binding,
      key: store.key,
      isCurrent: () => current,
    );
    store.refresh = 'replacement';
    await save();
    expect(store.saved, isNull);
    store.refresh = _auth.refreshToken;
    store.access = 'renewed';
    await save();
    expect(store.saved, same(store.key));
    expect(store.key, everyElement(42));
  });

  Future<void> restore(void Function(DeviceIdentity, Uint8List) install) =>
      service.restoreKey(
        baseUrl: _base,
        auth: _auth,
        binding: _binding,
        isCurrent: () => current,
        install: install,
      );

  test('successful restore hands off both keys inside the lock', () async {
    var installed = false;
    await restore((device, key) {
      expect(store.locked, isTrue);
      expect(device, same(store.device));
      expect(key, same(store.key));
      installed = true;
    });
    expect(installed, isTrue);
    expect(store.device.disposals, 0);
    expect(store.key, everyElement(42));
  });

  test('a foreign device is retired before reading credentials', () async {
    store.device.deviceId = 'other';
    store.onLock = () => fail('unexpected credential check');
    await restore((_, _) => fail('unexpected installation'));
    expect(store.device.disposals, 1);
    expect(store.key, everyElement(0));
  });

  for (final change in ['access', 'refresh', 'session']) {
    test(
      'a change to $change during restore retires both unclaimed keys',
      () async {
        store.onLock = () {
          switch (change) {
            case 'access':
              store.access = 'replacement';
            case 'refresh':
              store.refresh = 'replacement';
            case 'session':
              current = false;
          }
        };
        await expectLater(
          restore((_, _) => fail('unexpected installation')),
          throwsA(isA<SessionRecoveryRequiredException>()),
        );
        expect(store.device.disposals, 1);
        expect(store.key, everyElement(0));
      },
    );
  }
}
