import 'dart:convert';
import 'dart:typed_data';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/devices/cli_device_approval.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

const _account = '11111111-1111-4111-8111-111111111111';
const _authRequired = ApiException(
  statusCode: 401,
  code: 'AUTH_REQUIRED',
  message: 'expired',
);

// Stop at the outgoing request. No HTTP transport or server response is used.
class _OutgoingPost implements Exception {
  _OutgoingPost(this.path, this.body);
  final String path;
  final Map<String, Object?> body;
}

class _ClosedClient extends ApiClient {
  _ClosedClient() : super(baseUrl: 'https://offline.example.test') {
    close();
  }

  @override
  Future<Map<String, dynamic>> post(
    String path, [
    Map<String, Object?> body = const {},
  ]) => throw _OutgoingPost(path, body);
}

Future<_OutgoingPost> _capture(Future<void> operation) async {
  try {
    await operation;
  } on _OutgoingPost catch (post) {
    return post;
  }
  fail('Expected an outgoing request');
}

AuthSession _session({String account = _account, String device = 'gui'}) =>
    AuthSession(
      accountId: account,
      deviceId: device,
      accessToken: 'access',
      refreshToken: 'refresh',
      expiresIn: 600,
      vaults: const [],
    );

void main() {
  late SodiumSumo sodium;
  late ApiClient? client;
  late AuthSession? session;
  late int scope;
  late bool inWorkspace;
  late bool locked;
  late bool admin;
  late ActiveAccountRequests requests;
  late int refreshes;
  late Future<bool> Function() refresh;

  setUpAll(() async => sodium = await SodiumSumoInit.init());
  setUp(() {
    client = _ClosedClient();
    session = _session();
    scope = 1;
    inWorkspace = true;
    locked = false;
    admin = false;
    refreshes = 0;
    refresh = () async => true;
    requests = ActiveAccountRequests(
      live: () => (
        client: client,
        session: session,
        scope: scope,
        inWorkspace: inWorkspace,
        workspaceLocked: locked,
        isInstanceAdmin: admin,
      ),
      refreshSession: () {
        refreshes++;
        return refresh();
      },
    );
  });

  test(
    'locked PIN flows never consult Vault keys or send enrollment',
    () async {
      locked = true;
      final approval = CliDeviceApproval(
        requests: requests,
        crypto: VaultCrypto(sodium),
        enrollmentContext: () => fail('Unexpected access to enrollment keys'),
      );
      final inspect = await _capture(approval.inspect('ABC12345'));
      expect(inspect.path, '/api/v1/auth/cli-device/inspect');
      expect(inspect.body, {'user_code': 'ABC12345'});
      final approve = await _capture(
        approval.approve(loginId: 'id', code: 'ABC12345'),
      );
      expect(approve.path, '/api/v1/auth/cli-device/approve');
      expect(approve.body, {'login_id': 'id', 'user_code': 'ABC12345'});
      await expectLater(
        approval.approve(
          loginId: 'id',
          code: 'pin',
          encryptionPublicKey: 'bad',
        ),
        throwsStateError,
      );
      await expectLater(
        requests.run((_) async => fail('locked')),
        throwsStateError,
      );
    },
  );

  group('terminal enrollment', () {
    late VaultCrypto crypto;
    late DeviceIdentity approver;
    late DeviceIdentity terminal;
    late CliDeviceApproval approval;
    late Uint8List key;
    late List<VaultDescriptor> vaults;
    late Map<String, Map<String, Uint8List>> keys;

    setUp(() {
      crypto = VaultCrypto(sodium);
      approver = DeviceIdentity.create(sodium);
      terminal = DeviceIdentity.create(sodium);
      session = _session(device: approver.deviceId);
      key = Uint8List.fromList(List.generate(32, (i) => i));
      keys = {
        'active': {'2:7': key},
      };
      vaults = [
        for (final status in ['active', 'deleted'])
          VaultDescriptor(
            id: status,
            status: status,
            role: 'viewer',
            activeKeyEpoch: '2',
            membershipVersion: '7',
            keyEnvelopes: [
              {
                'recipient_device_id': 'someone-else',
                'key_epoch': 1,
                'membership_version': 1,
              },
              {
                'recipient_device_id': approver.deviceId,
                'key_epoch': 2,
                'membership_version': 7,
              },
            ],
          ),
      ];
      approval = CliDeviceApproval(
        requests: requests,
        crypto: crypto,
        enrollmentContext: () => (
          accountId: _account,
          approver: approver,
          serverSpaceId: 'space',
          vaults: vaults,
          epochKeys: keys,
          maxRecordSchema: 2,
          attachmentManifestVersions: const [1, 2],
          maxAttachmentBytes: 1024,
        ),
      );
    });
    tearDown(() {
      key.fillRange(0, key.length, 0);
      approver.dispose();
      terminal.dispose();
    });

    Future<void> enroll({String? publicKey, String? name}) => approval.approve(
      loginId: 'id',
      code: 'pin',
      deviceName: name,
      encryptionPublicKey: publicKey ?? terminal.encryptionPublicKey,
    );

    test(
      'wrong key length and missing version fail before submission',
      () async {
        await expectLater(
          enroll(publicKey: encodeBase64Url(Uint8List(31))),
          throwsFormatException,
        );
        keys = {
          'active': {'2:6': key},
        };
        await expectLater(enroll(), throwsStateError);
      },
    );

    test('empty account still certifies a named CLI device', () async {
      vaults = [];
      final post = await _capture(enroll(name: 'Build terminal'));
      final enrollment = post.body['enrollment'] as Map;
      expect(enrollment['vault_key_envelopes'], isEmpty);
      expect((enrollment['device'] as Map)['name'], 'Build terminal');
    });

    test(
      'signed enrollment and sealed bundle bind the same device and keys',
      () async {
        final post = await _capture(enroll());
        expect(post.path, '/api/v1/auth/cli-device/approve');
        expect(
          post.body.keys,
          unorderedEquals([
            'login_id',
            'user_code',
            'enrollment',
            'cli_bundle',
          ]),
        );
        expect(post.body['login_id'], 'id');
        expect(post.body['user_code'], 'pin');
        final enrollment = post.body['enrollment'] as Map<String, dynamic>;
        final proof = enrollment['device'] as Map<String, dynamic>;
        expect(proof.containsKey('account_id'), isFalse);
        expect(proof['name'], 'Linux CLI');
        final card = crypto.verifyDeviceProof(
          accountId: _account,
          instanceId: 'instance',
          device: proof,
        );
        expect(enrollment['approver_device_id'], approver.deviceId);
        expect(
          crypto.verifyDeviceApprovalCertificate(
            accountId: _account,
            approverDeviceId: approver.deviceId,
            device: proof,
            signature: enrollment['certificate_signature'] as String,
            approverSigningPublicKey: approver.signing.publicKey,
          ),
          isTrue,
        );
        final capability = crypto.verifyDeviceCapabilityReport(
          report: enrollment['capability_report'] as Map<String, dynamic>,
          expectedAccountId: _account,
          expectedDeviceId: card.deviceId,
          signingPublicKey: card.signingPublicKey,
        );
        expect(capability.revision, 1);
        expect(capability.maxRecordSchema, 2);
        expect(capability.hostAttachmentManifestVersions, [1, 2]);
        expect(capability.maxAttachmentBytes, 1024);

        final clear = sodium.crypto.box.sealOpen(
          cipherText: decodeBase64Url(post.body['cli_bundle'] as String),
          publicKey: terminal.encryption.publicKey,
          secretKey: terminal.encryption.secretKey,
        );
        addTearDown(() => clear.fillRange(0, clear.length, 0));
        final bundle = jsonDecode(utf8.decode(clear)) as Map<String, dynamic>;
        expect(bundle['format'], 'atermius-cli-access-v1');
        expect(bundle['login_id'], 'id');
        expect(bundle['account_id'], _account);
        expect(bundle['server_space_id'], 'space');
        final device = DeviceIdentity.fromStorage(
          sodium,
          bundle['device'] as Map<String, dynamic>,
        );
        addTearDown(device.dispose);
        expect(device.deviceId, card.deviceId);
        expect(device.signing.publicKey, card.signingPublicKey);
        expect(device.encryption.publicKey, card.encryptionPublicKey);
        expect(bundle['vaults'], [
          {
            'vault_id': 'active',
            'keys': [
              {
                'key_epoch': '2',
                'membership_version': '7',
                'key': encodeBase64Url(key),
              },
            ],
          },
        ]);
        final envelope =
            (enrollment['vault_key_envelopes'] as List).single
                as Map<String, dynamic>;
        expect(envelope['vault_id'], 'active');
        expect(envelope['key_epoch'], 2);
        expect(envelope['membership_version'], 7);
        final opened = await crypto.openVaultKeyEnvelope(
          vaultId: 'active',
          deviceId: device.deviceId,
          identity: device,
          keyEnvelope: envelope,
          signerPublicKey: approver.signing.publicKey,
        );
        addTearDown(() => opened.fillRange(0, opened.length, 0));
        expect(opened, key);
        expect(key.last, 31);
      },
    );
  });

  test('admin permission is required at dispatch and completion', () async {
    await expectLater(
      requests.run((_) async => fail('denied'), requiresInstanceAdmin: true),
      throwsStateError,
    );
    admin = true;
    await expectLater(
      requests.run((_) async {
        admin = false;
      }, requiresInstanceAdmin: true),
      throwsStateError,
    );
  });

  for (final change in [
    'client',
    'scope',
    'account',
    'device',
    'session',
    'stage',
    'lock',
  ]) {
    test('rejects completion after change of $change', () async {
      await expectLater(
        requests.run((_) async {
          switch (change) {
            case 'client':
              client = _ClosedClient();
            case 'scope':
              scope++;
            case 'account':
              session = _session(account: 'other');
            case 'device':
              session = _session(device: 'other');
            case 'session':
              session = null;
            case 'stage':
              inWorkspace = false;
            case 'lock':
              locked = true;
          }
        }),
        throwsStateError,
      );
    });
  }

  test('refresh allows token rotation and retries exactly once', () async {
    var attempts = 0;
    refresh = () async {
      session = _session();
      return true;
    };
    final result = await requests.run((api) async {
      expect(api, same(client));
      if (++attempts == 1) throw _authRequired;
      return 'ok';
    });
    expect(result, 'ok');
    expect(attempts, 2);
    expect(refreshes, 1);
    await expectLater(
      requests.run((_) async => throw _authRequired),
      throwsA(same(_authRequired)),
    );
    expect(refreshes, 2);
  });

  test('unrelated errors and refused refresh propagate unchanged', () async {
    const denied = ApiException(
      statusCode: 403,
      code: 'DEVICE_REVOKED',
      message: 'revoked',
    );
    await expectLater(
      requests.run((_) async => throw denied),
      throwsA(same(denied)),
    );
    expect(refreshes, 0);
    refresh = () async => false;
    await expectLater(
      requests.run((_) async => throw _authRequired),
      throwsA(same(_authRequired)),
    );
    expect(refreshes, 1);
  });

  for (final step in ['failure', 'refresh', 'retry']) {
    test('rechecks account scope after $step', () async {
      var attempts = 0;
      refresh = () async {
        if (step == 'refresh') scope++;
        return true;
      };
      await expectLater(
        requests.run((_) async {
          if (++attempts == 1) {
            if (step == 'failure') scope++;
            throw _authRequired;
          }
          scope++;
        }),
        throwsStateError,
      );
      expect(attempts, step == 'retry' ? 2 : 1);
      expect(refreshes, step == 'failure' ? 0 : 1);
    });
  }
}
