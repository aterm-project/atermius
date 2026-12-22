// The list of credentials to replace, read from an in-memory fake of the
// server with really signed and encrypted data.
import 'dart:convert';
import 'dart:typed_data';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/cloud/credential_replacement_reader.dart';
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/domain/credential_replacement.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sodium/sodium_sumo.dart';

const _owner = '11111111-1111-4111-8111-111111111111';
const _gone = '22222222-2222-4222-8222-222222222222';
const _stranger = '33333333-3333-4333-8333-333333333333';
const _vault = '44444444-4444-4444-8444-444444444444';
const _space = '55555555-5555-4555-8555-555555555555';

String _id(int n) => '00000000-0000-4000-8000-${'$n'.padLeft(12, '0')}';

/// One signed version of a record, written under [membership] (1 while the
/// person was a member, 2 afterwards).
typedef _Version = ({
  int membership,
  String operation,
  Map<String, Object?> plain,
});

_Version _v(int membership, Map<String, Object?> plain, [String? operation]) =>
    (membership: membership, operation: operation ?? 'update', plain: plain);

Map<String, Object?> _credential(int n, String secret, {String? name}) => {
  'type': 'credential',
  'id': _id(n),
  'name': name ?? 'credential $n',
  'username': 'root',
  'kind': 'password',
  'secret': secret,
};

Map<String, Object?> _host(
  int n, {
  String? password,
  String? credential,
  String? group,
  String? name,
}) => {
  'type': 'host',
  'id': _id(n),
  'name': name ?? 'host $n',
  'address': 'h$n.example.test',
  'port': 22,
  'protocol': 'ssh',
  'credential_id': ?credential,
  'group_id': ?group,
  if (password != null) 'login': {'kind': 'password', 'password': password},
};

void main() {
  late SodiumSumo sodium;
  late VaultCrypto crypto;
  late DeviceIdentity identity;
  late Uint8List key;

  setUpAll(() async {
    sodium = await SodiumSumoInit.init();
    crypto = VaultCrypto(sodium);
    identity = DeviceIdentity.create(sodium);
    key = Uint8List.fromList(List.filled(32, 7));
  });

  Future<VaultReplacementReading?> read(
    List<List<_Version>> records, {
    String person = _gone,
    bool removed = true,
  }) async {
    final envelopes = <String, List<Map<String, Object?>>>{};
    var sequence = 0;
    for (final versions in records) {
      for (final version in versions) {
        final id = version.plain['id']! as String;
        envelopes
            .putIfAbsent(id, () => [])
            .add(
              await crypto.encryptRecord(
                vaultKey: key,
                serverSpaceId: _space,
                vaultId: _vault,
                recordId: id,
                baseRevisionId: null,
                deviceId: identity.deviceId,
                deviceSequence: '${++sequence}',
                keyEpoch: '1',
                membershipVersion: '${version.membership}',
                operation: version.operation,
                plaintext: version.plain,
                identity: identity,
              ),
            );
      }
    }

    final chain = <Map<String, Object?>>[];
    String? previous;
    for (var version = 1; version <= (removed ? 2 : 1); version++) {
      final grant = crypto.createMembershipGrant(
        vaultId: _vault,
        membershipVersion: version,
        previousDigest: previous,
        manifest: {
          'key_epoch': 1,
          'members': [
            {'user_id': _owner, 'role': 'owner', 'state': 'active'},
            {
              'user_id': _gone,
              'role': 'editor',
              'state': version == 1 ? 'active' : 'revoked',
            },
          ],
          'signer_device_id': identity.deviceId,
        },
        signer: identity,
      );
      chain.add({...grant, 'signer_device_id': identity.deviceId});
      previous = (await crypto.verifyMembershipChain(
        vaultId: _vault,
        entries: [for (final row in chain) Map<String, dynamic>.from(row)],
        signerPublicKeys: {identity.deviceId: identity.signing.publicKey},
        expectedLatestVersion: version,
      )).last.digest;
    }

    Map<String, Object?> header(Map<String, Object?> envelope) =>
        envelope['header']! as Map<String, Object?>;

    Object? answer(http.Request request) {
      final path = request.url.path.replaceFirst('/api/v1', '');
      final device = {
        'device_id': identity.deviceId,
        'user_id': _owner,
        'signing_public_key': encodeBase64Url(identity.signing.publicKey),
      };
      if (path.endsWith('/devices')) {
        return {
          'devices': [device],
        };
      }
      if (path.endsWith('/memberships') || path.endsWith('/membership')) {
        return {'manifests': chain};
      }
      if (request.method == 'POST' && path.endsWith('/snapshots')) {
        return {'snapshot_id': _id(999)};
      }
      if (path.startsWith('/snapshots/')) {
        return {
          'has_more': false,
          'manifest': [
            for (final MapEntry(key: id, value: versions) in envelopes.entries)
              {
                'record_id': id,
                'revision_id': header(versions.last)['revision_id'],
                'deleted': false,
                'envelope': versions.last,
              },
          ],
        };
      }
      final history = RegExp(r'/records/([^/]+)/revisions$').firstMatch(path);
      if (history != null) {
        return {
          'revisions': [
            for (final envelope in envelopes[history.group(1)]!.reversed)
              {
                'revision_id': header(envelope)['revision_id'],
                'envelope': envelope,
              },
          ],
        };
      }
      return null;
    }

    final writes = <String>[];
    final api = ApiClient(
      baseUrl: 'https://vault.example.test',
      client: MockClient((request) async {
        if (request.method != 'GET') writes.add(request.url.path);
        final body = answer(request);
        return http.Response(
          jsonEncode(body ?? {}),
          body == null ? 404 : 200,
          headers: {'content-type': 'application/json'},
        );
      }),
    )..accessToken = 'test-token';

    final result = await readVaultForReplacement(
      api: api,
      crypto: crypto,
      identity: identity,
      serverSpaceId: _space,
      vault: VaultDescriptor(
        id: _vault,
        role: 'owner',
        activeKeyEpoch: '1',
        membershipVersion: '${chain.length}',
      ),
      keys: {'': key},
      userId: person,
    );
    // Only the read snapshot is asked for; nothing about the list is sent.
    expect(writes, everyElement('/api/v1/vaults/$_vault/snapshots'));
    return result;
  }

  Map<String, ReplacementRow> byName(VaultReplacementReading reading) => {
    for (final row in reading.rows) row.name: row,
  };

  test('done only when the secret changed after access ended', () async {
    final rows = byName(
      (await read([
        [_v(1, _credential(1, 'old', name: 'untouched'))],
        [
          _v(1, _credential(2, 'old', name: 'renamed only')),
          _v(2, _credential(2, 'old', name: 'renamed only')),
        ],
        [
          _v(1, _credential(3, 'old', name: 'replaced')),
          _v(2, _credential(3, 'new', name: 'replaced')),
        ],
        [
          _v(1, _credential(4, 'first', name: 'changed while a member')),
          _v(1, _credential(4, 'second', name: 'changed while a member')),
        ],
        [
          _v(1, _credential(5, 'old', name: 'put back')),
          _v(2, _credential(5, 'new', name: 'put back')),
          _v(2, _credential(5, 'old', name: 'put back')),
        ],
        [_v(2, _credential(6, 'x', name: 'created later'), 'create')],
        [_v(2, _credential(7, 'x', name: 'history gone'))],
        [_v(1, _host(8, password: 'old', name: 'own login'))],
        [
          _v(1, _host(9, password: 'old', name: 'own login replaced')),
          _v(2, _host(9, password: 'new', name: 'own login replaced')),
        ],
      ]))!,
    );
    expect(
      {
        for (final row in rows.values)
          if (row.changed) row.name,
      },
      {'replaced', 'own login replaced'},
    );
    expect(rows, hasLength(9));
    expect(rows.values.map((row) => row.lostAt).toSet(), {2});
    expect(rows['created later']!.addedLater, isTrue);
    expect(rows['history gone']!.addedLater, isFalse);
    expect(rows['own login']!.hosts.single.address, 'h8.example.test:22');
  });

  test(
    'one row per credential names the Hosts, group default included',
    () async {
      final reading = (await read([
        [_v(1, _credential(1, 'pw', name: 'shared'))],
        [
          _v(1, {
            'type': 'group',
            'id': _id(2),
            'name': 'parent',
            'color': 0,
            'parent_id': null,
            'default_credential_id': _id(1),
          }),
        ],
        [
          _v(1, {
            'type': 'group',
            'id': _id(3),
            'name': 'child',
            'color': 0,
            'parent_id': _id(2),
          }),
        ],
        [_v(1, _host(4, credential: _id(1), name: 'linked'))],
        [_v(1, _host(5, group: _id(3), name: 'inherits'))],
        [_v(1, _host(6, name: 'no login'))],
      ]))!;
      final row = reading.rows.single;
      expect(row.name, 'shared');
      expect(row.hosts.map((host) => host.name).toSet(), {
        'linked',
        'inherits',
      });
    },
  );

  test('nothing is done while the person still has access', () async {
    final rows = (await read([
      [_v(1, _credential(1, 'old')), _v(1, _credential(1, 'new'))],
    ], removed: false))!.rows;
    expect(rows.single.changed, isFalse);
    expect(rows.single.lostAt, isNull);
  });

  test('a Vault the person was never in is left out', () async {
    expect(
      await read([
        [_v(1, _credential(1, 'old'))],
      ], person: _stranger),
      isNull,
    );
  });

  test(
    'a private key saved under another passphrase is not replaced',
    () async {
      OpenSSHEd25519KeyPair pair(int seed) {
        final keys = sodium.crypto.sign.seedKeyPair(
          sodium.secureCopy(Uint8List.fromList(List.filled(32, seed))),
        );
        return OpenSSHEd25519KeyPair(
          Uint8List.fromList(keys.publicKey),
          keys.secretKey.extractBytes(),
          'test',
        );
      }

      VersionedRecord version(int membership, String pem, String passphrase) =>
          VersionedRecord(
            membershipVersion: membership,
            plaintext: {
              'type': 'credential',
              'id': _id(1),
              'name': 'key',
              'username': 'root',
              'kind': 'privateKey',
              'private_key': pem,
              'passphrase': passphrase,
            },
          );
      Future<bool> changed(VersionedRecord head, VersionedRecord old) async =>
          (await replacementRows(
            vaultId: _vault,
            records: [head],
            lostAt: 2,
            versions: (_) async => [head, old],
          )).rows.single.changed;

      final old = version(1, pair(1).toPem(), 'a');
      expect(
        await changed(version(2, '${pair(1).toPem()}\n', 'b'), old),
        isFalse,
      );
      expect(await changed(version(2, pair(2).toPem(), 'a'), old), isTrue);
      expect(await changed(version(2, 'not a key', 'a'), old), isFalse);
    },
  );

  test('a version this device cannot open leaves the row open', () async {
    VersionedRecord version(int membership, String secret) => VersionedRecord(
      membershipVersion: membership,
      plaintext: Map<String, dynamic>.from(_credential(1, secret)),
    );
    final result = await replacementRows(
      vaultId: _vault,
      records: [version(2, 'new')],
      lostAt: 2,
      versions: (_) async => [version(2, 'new'), null, version(1, 'old')],
    );
    expect(result.rows.single.changed, isFalse);
  });
}
