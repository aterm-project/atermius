import 'dart:convert';
import 'dart:typed_data';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/auth/session_startup.dart';
import 'package:aterm_client/crypto/jcs.dart';
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/storage/offline_vault_catalog.dart';
import 'package:aterm_client/sync/sync_repository.dart';
import 'package:aterm_client/vault/device_approval.dart';
import 'package:aterm_client/vault/vault_hydrator.dart';
import 'package:aterm_client/vault/vault_lifecycle.dart';
import 'package:aterm_client/vault/vault_migration.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

const _account = '11111111-1111-4111-8111-111111111111';
const _instance = InstanceInfo(
  instanceId: '22222222-2222-4222-8222-222222222222',
  serverSpaceId: '33333333-3333-4333-8333-333333333333',
  generation: '1',
  protocolVersion: 1,
  setupRequired: false,
  capabilities: [],
);

// Observe the actual buffers returned by libsodium so a test can assert that
// the service released ownership. No signing or decryption is substituted.
class _ObservedCrypto extends VaultCrypto {
  _ObservedCrypto(super.sodium);
  final opened = <Uint8List>[];
  late InitialVaultMaterial generated;

  @override
  Future<InitialVaultMaterial> createInitialVault({
    required String accountId,
    required String name,
    required DeviceIdentity identity,
  }) async => generated = await super.createInitialVault(
    accountId: accountId,
    name: name,
    identity: identity,
  );

  @override
  Future<Uint8List> openVaultKeyEnvelope({
    required String vaultId,
    required String deviceId,
    required DeviceIdentity identity,
    required Map<String, dynamic> keyEnvelope,
    required Uint8List signerPublicKey,
  }) async {
    final key = await super.openVaultKeyEnvelope(
      vaultId: vaultId,
      deviceId: deviceId,
      identity: identity,
      keyEnvelope: keyEnvelope,
      signerPublicKey: signerPublicKey,
    );
    opened.add(key);
    return key;
  }
}

void main() {
  late SodiumSumo sodium;
  late _ObservedCrypto crypto;
  late DeviceIdentity identity;
  late ApiClient client;
  late VerifiedSignerDirectoryCache signers;
  setUpAll(() async => sodium = await SodiumSumoInit.init());
  setUp(() {
    crypto = _ObservedCrypto(sodium);
    identity = DeviceIdentity.create(sodium);
    signers = VerifiedSignerDirectoryCache();
    client = ApiClient(baseUrl: 'https://offline.example.test');
    client.close(); // Any attempt to make a live request would fail.
  });
  tearDown(() => identity.dispose());

  Future<CachedVault> create(String name) async {
    final material = await crypto.createInitialVault(
      accountId: _account,
      name: name,
      identity: identity,
    );
    addTearDown(
      () => material.vaultKey.fillRange(0, material.vaultKey.length, 0),
    );
    return VaultLifecycle.initialCatalogEntry(material, _account, identity);
  }

  Future<void> load(
    List<CachedVault> vaults,
    void Function(HydratedVaults) publish, {
    bool Function()? current,
  }) {
    final source = OfflineVaultCatalog(
      SessionResumeHint(
        username: 'owner',
        accountId: _account,
        deviceId: identity.deviceId,
      ),
      _instance,
      {for (final v in vaults) v.descriptor.id: v},
      vaults.last.descriptor.id,
    );
    return VaultHydrator(
      client: client,
      crypto: crypto,
      accountId: _account,
      currentIdentity: identity,
      instance: _instance,
      signerCache: signers,
      isCurrent: current ?? () => true,
      unlocking: () => fail('cached hydration must not request a bearer'),
      refreshSession: (_) => fail('unexpected refresh'),
    ).hydrate(source: source, onListed: (_) {}, publish: publish);
  }

  Map<String, Uint8List>? directory(CachedVault vault) => signers.read(
    SignerDirectoryCacheScope(
      serverBaseUrl: client.baseUrl,
      serverSpaceId: _instance.serverSpaceId,
      instanceId: _instance.instanceId,
      accountId: _account,
      vaultId: vault.descriptor.id,
    ),
    generation: signers.generation,
  );

  test(
    'offline re-verification keeps selection and aliases same-epoch keys',
    () async {
      final first = await create('One');
      final second = await create('Two');
      final id = second.descriptor.id;
      final initial = (await crypto.verifyMembershipChain(
        vaultId: id,
        entries: second.memberships,
        signerPublicKeys: {identity.deviceId: identity.signing.publicKey},
        expectedLatestVersion: 1,
      )).single;
      final advanced = CachedVault(
        VaultDescriptor.fromJson({
          ...second.encode(identity.deviceId),
          'membership_version': 2,
        }),
        second.devices,
        [
          ...second.memberships,
          crypto.createMembershipGrant(
            vaultId: id,
            membershipVersion: 2,
            previousDigest: initial.digest,
            manifest: initial.manifest,
            signer: identity,
          ),
        ],
      );
      late HydratedVaults loaded;
      await load([first, advanced], (result) => loaded = result);
      expect(loaded.select(id)?.id, id);
      expect(loaded.select('removed')?.id, first.descriptor.id);
      expect(loaded.names[id], 'Two');
      expect(loaded.keys[id], crypto.generated.vaultKey);
      expect(loaded.byVersion[id]!['1:1'], same(loaded.byVersion[id]!['1:2']));
      expect(loaded.soloOwned, contains(id));
      expect(loaded.verifiedVaults, isEmpty);
      expect(directory(second)![identity.deviceId], identity.signing.publicKey);
      for (final key in crypto.opened) {
        key.fillRange(0, key.length, 0);
      }
    },
  );

  test(
    'a later invalid signature wipes staged keys and publishes no signers',
    () async {
      final first = await create('One');
      final second = await create('Two');
      second.memberships.single['signature'] = encodeBase64Url(Uint8List(64));
      await expectLater(
        load([first, second], (_) => fail('partial publication')),
        throwsFormatException,
      );
      expect(crypto.opened.single, everyElement(0));
      expect(directory(first), isNull);
    },
  );

  test('a superseded load wipes the key just opened', () async {
    final first = await create('One');
    await expectLater(
      load(
        [first],
        (_) => fail('superseded'),
        current: () => crypto.opened.isEmpty,
      ),
      throwsA(isA<VaultLoadSuperseded>()),
    );
    expect(crypto.opened.single, everyElement(0));
    expect(directory(first), isNull);
  });

  for (final committed in [false, true]) {
    test(
      'creation wipes generated material when scope ends, committed=$committed',
      () async {
        var sent = false;
        await expectLater(
          VaultLifecycle(crypto).create(
            name: 'New',
            accountId: _account,
            identity: identity,
            submit: (payload) async {
              sent = true;
              expect(payload, same(crypto.generated.payload));
              return {};
            },
            requireCurrent: (submitted) {
              if (submitted == committed) throw StateError('scope ended');
            },
            publish: (_, _) => fail('published to another scope'),
            select: (_) => fail('selected in another scope'),
          ),
          throwsStateError,
        );
        expect(sent, committed);
        expect(crypto.generated.vaultKey, everyElement(0));
      },
    );
  }

  test(
    'migration stages canonical signed bytes and releases the raw key',
    () async {
      final staged = await VaultMigration(crypto)
          .prepare(accountId: _account, identity: identity, name: 'Move');
      expect(staged.vaultId, crypto.generated.vaultId);
      expect(staged.payloadJson, canonicalJson(crypto.generated.payload));
      expect(crypto.generated.vaultKey, everyElement(0));
      await expectLater(
        VaultMigration(crypto).ensureCreated(
          client: client,
          vaultId: staged.vaultId,
          payloadJson: canonicalJson({
            ...crypto.generated.payload,
            'key_epoch': 2,
          }),
          deviceId: () => identity.deviceId,
        ),
        throwsFormatException,
      );
    },
  );

  test(
    'an empty approval still requires a signed certificate for this device',
    () async {
      final approver = DeviceIdentity.create(sodium);
      addTearDown(approver.dispose);
      final device = identity.registrationProof(sodium, accountId: _account);
      final certificate = {
        'account_id': _account,
        'approver_device_id': approver.deviceId,
        'device': device,
      };
      final signature = sodium.crypto.sign.detached(
        message: Uint8List.fromList(utf8.encode(canonicalJson(certificate))),
        secretKey: approver.signing.secretKey,
      );
      var pins = 0;
      Future<void> verify(Uint8List signed) => verifyImportedDeviceApproval(
        approvalJson: jsonEncode({
          ...certificate,
          'format': 'atermius-device-approval-v1',
          'certificate_signature': encodeBase64Url(signed),
          'vault_key_envelopes': [],
        }),
        crypto: crypto,
        accountId: _account,
        currentIdentity: identity,
        currentInstance: _instance,
        listDevices: () async => [
          {...device, 'user_id': _account, 'status': 'active'},
          {
            'device_id': approver.deviceId,
            'user_id': _account,
            'signing_public_key': approver.signingPublicKey,
          },
        ],
        seedPeerPin: (_, _, _) async {
          pins++;
        },
        descriptors: () => [],
        epochKeys: {},
      );
      await verify(signature);
      await expectLater(verify(Uint8List(64)), throwsFormatException);
      expect(pins, 1);
    },
  );
}
