import 'dart:async';
import 'dart:typed_data';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/auth/full_account_recovery.dart';
import 'package:aterm_client/crypto/account_recovery_crypto.dart'
    show AccountRecoveryCrypto;
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

const _accountId = '11111111-1111-4111-8111-111111111111';
const _instance = InstanceInfo(
  instanceId: '22222222-2222-4222-8222-222222222222',
  serverSpaceId: '33333333-3333-4333-8333-333333333333',
  generation: '1',
  protocolVersion: 1,
  setupRequired: false,
  capabilities: [],
);

class _PendingStore extends ClientSecureStore {
  final read = Completer<PendingAccountRecoveryStorageData>();
  final cleared = <String>[];

  @override
  Future<PendingAccountRecoveryStorageData?> loadPendingFullAccountRecovery(
    String baseUrl,
  ) => read.future;

  @override
  Future<void> clearPendingFullAccountRecovery(String baseUrl) async {
    cleared.add(baseUrl);
  }
}

void main() {
  late SodiumSumo sodium;
  late _PendingStore store;
  late ApiClient api;
  late FullAccountRecovery recovery;
  late bool current;
  late int restored;

  setUpAll(() async {
    sodium = await SodiumSumoInit.init();
  });
  setUp(() {
    api = ApiClient(baseUrl: 'https://recovery.example.test');
    addTearDown(api.close);
    store = _PendingStore();
    current = true;
    restored = 0;
    recovery = FullAccountRecovery(
      crypto: VaultCrypto(sodium),
      recoveryCrypto: AccountRecoveryCrypto(sodium),
      secureStore: store,
    );
    addTearDown(() => recovery.cancel(force: true));
  });

  Future<void> restore() => recovery.restore(
    currentApi: api,
    currentInstance: _instance,
    restoreScopeIsCurrent: () => current,
    onRestored: () => restored++,
  );

  PendingAccountRecoveryStorageData snapshot({
    bool attempted = true,
    String signedFor = _accountId,
  }) {
    final device = DeviceIdentity.create(sodium);
    try {
      final proof = device.registrationProof(sodium, accountId: signedFor)
        ..remove('account_id');
      return PendingAccountRecoveryStorageData(
        request: {
          'account_id': _accountId,
          'instance_id': _instance.instanceId,
          'server_space_id': _instance.serverSpaceId,
          'recovery_generation': 1,
          'challenge_id': '44444444-4444-4444-8444-444444444444',
          'operation_id': '55555555-5555-4555-8555-555555555555',
          'challenge': encodeBase64Url(Uint8List(32)),
          'device': proof,
          'recovery_signature': 'stored',
          'next_recovery': {
            'recovery_public_signing_key': 'signing',
            'recovery_public_encryption_key': 'encryption',
            'recovery_envelope': {},
            'recovery_identity_envelope': {},
            'key_envelopes': [],
            'recovery_identity_proof_signature': 'proof',
          },
        },
        device: device.toStorageJson(),
        completionAttempted: attempted,
        challengeExpiresAt: DateTime.utc(2026),
      );
    } finally {
      device.dispose();
    }
  }

  test(
    'discard an unsubmitted preparation only in the original scope',
    () async {
      store.read.complete(snapshot(attempted: false));
      await restore();
      expect(store.cleared, [api.baseUrl]);
      expect(recovery.hasPending, isFalse);
      expect(restored, 0);
    },
  );

  for (final attempted in [false, true]) {
    test(
      'a superseded read cannot install or delete state (attempted=$attempted)',
      () async {
        final pendingRead = restore();
        current = false;
        store.read.complete(snapshot(attempted: attempted));
        await pendingRead;
        expect(store.cleared, isEmpty);
        expect(recovery.hasPending, isFalse);
        expect(restored, 0);
      },
    );
  }

  test('device proof must be signed for the requested account', () async {
    store.read.complete(
      snapshot(signedFor: '66666666-6666-4666-8666-666666666666'),
    );
    await expectLater(restore(), throwsFormatException);
    expect(recovery.hasPending, isFalse);
    expect(restored, 0);
    expect(store.cleared, isEmpty);
  });

  test(
    'an attempted recovery survives cancellation and scope teardown',
    () async {
      store.read.complete(snapshot());
      await restore();
      await restore();
      expect(restored, 1);
      expect(recovery.hasPending, isTrue);
      expect(
        () => recovery.confirmation(requireApi: () => api, signedIn: true),
        throwsStateError,
      );
      await recovery.cancel();
      expect(recovery.hasPending, isTrue);
      await recovery.cancel(force: true);
      expect(recovery.hasPending, isFalse);
      expect(store.cleared, isEmpty);
    },
  );
}
