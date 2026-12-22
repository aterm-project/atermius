import 'dart:convert';
import 'dart:typed_data';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/cloud/host_activity.dart';
import 'package:aterm_client/cloud/host_activity_note.dart';
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sodium/sodium_sumo.dart';

class _Backend implements HostActivityBackend {
  final puts = <(String, List<Map<String, Object?>>)>[];
  final gets = <String>[];
  final marks = <(String, String, DateTime, String?)>[];
  final cleared = <String>[];
  Object? failPut;
  Object? failGet;
  Map<String, dynamic> body = {
    'ttl_seconds': 90,
    'usage': const [],
    'maintenance': const [],
  };

  @override
  Future<Map<String, dynamic>> get(String vaultId) async {
    gets.add(vaultId);
    if (failGet case final error?) throw error;
    return body;
  }

  @override
  Future<Map<String, dynamic>> put(
    String vaultId,
    List<Map<String, Object?>> connections,
  ) async {
    puts.add((vaultId, connections));
    if (failPut case final error?) throw error;
    return body;
  }

  @override
  Future<Map<String, dynamic>> setMaintenance(
    String vaultId,
    String hostId,
    DateTime until,
    String? noteEnvelope,
  ) async {
    marks.add((vaultId, hostId, until, noteEnvelope));
    return body;
  }

  @override
  Future<Map<String, dynamic>> clearMaintenance(
    String vaultId,
    String hostId,
  ) async {
    cleared.add(hostId);
    return body;
  }

  @override
  Future<String> sealNote(String vaultId, String hostId, String note) async =>
      'sealed:$vaultId:$hostId:$note';
  @override
  Future<String?> openNote(
    String vaultId,
    String hostId,
    String envelope,
  ) async => envelope.split(':').last;
}

class _World {
  final backend = _Backend();
  String? key = 'server|me|device';
  bool active = true;
  String vault = 'team';
  Set<String> shared = {'team'};
  List<HostActivityConnection> connections = [];
  var _ids = 0;
  late final service = HostActivityService(
    backend: backend,
    newId: () => 'connection-${_ids++}',
    scope: () => key == null
        ? HostActivityScope.none
        : HostActivityScope(
            key: key,
            active: active,
            selfUserId: 'me',
            selfUsername: 'me@example.test',
            currentVaultId: vault,
            sharedVaults: shared,
            connections: connections,
          ),
  );

  void connect(String tab, {String host = 'host', String vaultId = 'team'}) {
    connections = [
      ...connections,
      HostActivityConnection(
        tabKey: tab,
        vaultId: vaultId,
        hostId: host,
        via: 'direct',
      ),
    ];
    service.sync();
  }

  void disconnect(String tab) {
    connections = connections.where((c) => c.tabKey != tab).toList();
    service.sync();
  }
}

const _second = Duration(seconds: 1);

ApiException _error(int status, {int? retryAfter}) => ApiException(
  statusCode: status,
  code: 'X',
  message: 'refused',
  retryAfterSeconds: retryAfter,
);

void main() {
  group('reporting', () {
    testWidgets('only shared Vaults, and only ids, route and start', (
      tester,
    ) async {
      final world = _World();
      world.connect('solo-tab', vaultId: 'solo');
      await tester.pump(_second);
      expect(world.backend.puts, isEmpty);
      world.connect('tab');
      await tester.pump();
      final (vault, connections) = world.backend.puts.single;
      expect(vault, 'team');
      expect(connections.single.keys, {
        'connection_id',
        'host_id',
        'via',
        'started_at',
      });
      world.service.dispose();
    });

    testWidgets('at most one report per 5 s, renewed every 30 s', (
      tester,
    ) async {
      final world = _World()..connect('one');
      await tester.pump(_second);
      world.connect('two', host: 'other');
      await tester.pump(_second * 3);
      expect(world.backend.puts, hasLength(1));
      await tester.pump(_second);
      expect(world.backend.puts, hasLength(2));
      expect(world.backend.puts.last.$2, hasLength(2));
      await tester.pump(_second * 29);
      expect(world.backend.puts, hasLength(2));
      await tester.pump(_second);
      expect(world.backend.puts, hasLength(3));
      // A connection keeps its id and start across renewals.
      expect(world.backend.puts[2].$2, world.backend.puts[1].$2);
      world.service.dispose();
    });

    testWidgets('clears when the last connection closes, then stays quiet', (
      tester,
    ) async {
      final world = _World()..connect('one');
      await tester.pump(_second);
      world.disconnect('one');
      await tester.pump();
      expect(world.backend.puts.last.$2, isEmpty);
      await tester.pump(const Duration(minutes: 3));
      expect(world.backend.puts, hasLength(2));
      world.service.dispose();
    });

    testWidgets('locking clears once; unlocking reports again', (tester) async {
      final world = _World()..connect('one');
      await tester.pump(_second);
      world.active = false;
      world.service.sync();
      await tester.pump();
      expect(world.backend.puts.last.$2, isEmpty);
      await tester.pump(const Duration(minutes: 2));
      expect(world.backend.puts, hasLength(2));
      world.active = true;
      world.service.sync();
      await tester.pump(_second * 5);
      expect(world.backend.puts.last.$2, hasLength(1));
      world.service.dispose();
    });

    testWidgets('sign-out takes the report back and reports no more', (
      tester,
    ) async {
      final world = _World()..connect('one');
      await tester.pump(_second);
      await world.service.shutdown();
      expect(world.backend.puts.last.$2, isEmpty);
      world.service.sync();
      await tester.pump(const Duration(minutes: 2));
      expect(world.backend.puts, hasLength(2));
      world.key = null;
      world.service.sync();
      world.key = 'server|me|device';
      world.service.sync();
      await tester.pump(_second * 5);
      expect(world.backend.puts.last.$2, hasLength(1));
      world.service.dispose();
    });

    testWidgets('closing the app clears what was reported', (tester) async {
      final world = _World()..connect('one');
      await tester.pump(_second);
      world.service.dispose();
      expect(world.backend.puts.last.$2, isEmpty);
      await tester.pump(const Duration(minutes: 2));
      expect(world.backend.puts, hasLength(2));
    });

    testWidgets('503 stops everything, 404 stops that Vault', (tester) async {
      for (final status in [503, 404]) {
        final world = _World();
        world.backend.failPut = _error(status);
        world.connect('one');
        await tester.pump(_second);
        expect(world.service.available, isFalse);
        world.connect('two');
        await tester.pump(const Duration(minutes: 5));
        expect(world.backend.puts, hasLength(1), reason: '$status');
        world.service.dispose();
      }
    });

    testWidgets('other failures wait before the next try', (tester) async {
      final world = _World();
      world.backend.failPut = _error(429, retryAfter: 12);
      world.connect('one');
      await tester.pump(_second);
      world.connect('two');
      await tester.pump(_second * 10);
      expect(world.backend.puts, hasLength(1));
      world.backend.failPut = StateError('offline');
      await tester.pump(_second * 2);
      expect(world.backend.puts, hasLength(2));
      // Sent at 12 s, so the next try is at 42 s.
      await tester.pump(_second * 28);
      expect(world.backend.puts, hasLength(2));
      world.backend.failPut = null;
      await tester.pump(_second * 2);
      expect(world.backend.puts, hasLength(3));
      world.service.dispose();
    });
  });

  group('reading', () {
    testWidgets('polls every 30 s only while a shared Vault is shown', (
      tester,
    ) async {
      final world = _World()..service.sync();
      await tester.pump(const Duration(minutes: 2));
      expect(world.backend.gets, isEmpty);
      final release = world.service.watch();
      await tester.pump();
      expect(world.backend.gets, hasLength(1));
      await tester.pump(_second * 30);
      expect(world.backend.gets, hasLength(2));
      world.vault = 'solo';
      world.service.sync();
      await tester.pump(const Duration(minutes: 2));
      expect(world.backend.gets, hasLength(2));
      world.vault = 'team';
      world.service.sync();
      await tester.pump();
      expect(world.backend.gets, hasLength(3));
      world.active = false;
      world.service.sync();
      await tester.pump(const Duration(minutes: 2));
      expect(world.backend.gets, hasLength(3));
      release();
      world.service.dispose();
    });

    testWidgets('503 and 404 end the polling', (tester) async {
      for (final status in [503, 404]) {
        final world = _World()..service.sync();
        world.backend.failGet = _error(status);
        world.service.watch();
        await tester.pump(const Duration(minutes: 5));
        expect(world.backend.gets, hasLength(1), reason: '$status');
        world.service.dispose();
      }
    });

    testWidgets('others, own other devices, maintenance and its expiry', (
      tester,
    ) async {
      final world = _World()..service.sync();
      Map<String, Object?> use(String user, String device, int minute) => {
        'host_id': 'host',
        'user_id': user,
        'username': '$user@example.test',
        'device_name': device,
        'via': 'direct',
        'started_at': DateTime.utc(2026, 1, 1, 0, minute).toIso8601String(),
        'this_device': false,
      };
      world.backend.body = {
        'ttl_seconds': 90,
        'usage': [
          use('me', 'my phone', 0),
          use('ann', 'laptop', 9),
          use('ann', 'desk', 5),
          use('bob', 'desk', 7),
        ],
        'maintenance': [
          {
            'host_id': 'host',
            'set_by': 'ann@example.test',
            'set_at': clock.now().toIso8601String(),
            'until': clock.now().add(const Duration(minutes: 1))
                .toIso8601String(),
            'note_envelope': 'sealed:disk swap',
          },
        ],
      };
      await world.service.refresh('team');
      final people = world.service.othersOn('host');
      expect(people.map((p) => p.userId), ['ann', 'bob']);
      expect(people.first.since, DateTime.utc(2026, 1, 1, 0, 5));
      expect(world.service.maintenanceOn('host')!.note, 'disk swap');
      expect(
        (await world.service.maintenanceBeforeConnecting('host'))!.setBy,
        'ann@example.test',
      );
      await tester.pump(_second * 61);
      expect(world.service.maintenanceOn('host'), isNull);
      // Leases age out when nothing was read for longer than they live.
      await tester.pump(_second * 30);
      expect(world.service.othersOn('host'), isEmpty);
      world.service.dispose();
    });

    testWidgets('sets with a sealed note and ends early', (tester) async {
      final world = _World()..service.sync();
      final until = DateTime.utc(2030);
      await world.service.setMaintenance('host', until, note: ' patching ');
      await world.service.setMaintenance('host', until, note: '  ');
      await world.service.clearMaintenance('host');
      expect(world.backend.marks.map((mark) => mark.$4), [
        'sealed:team:host:patching',
        null,
      ]);
      expect(world.backend.cleared, ['host']);
      world.service.dispose();
    });
  });

  test('the note opens only with the Vault key, for its Vault and Host', () async {
    final vault = VaultCrypto(await SodiumSumoInit.init());
    final key = Uint8List.fromList(List.filled(32, 7));
    final other = Uint8List.fromList(List.filled(32, 8));
    final sealed = await sealHostMaintenanceNote(
      vault,
      vaultKey: key,
      vaultId: 'vault',
      hostId: 'host',
      note: 'x' * hostMaintenanceNoteLimit,
    );
    expect(utf8.encode(sealed).length, lessThan(2048));
    expect((jsonDecode(sealed) as Map).keys, {
      'version',
      'nonce',
      'ciphertext',
    });
    Future<String?> open({
      Iterable<Uint8List>? keys,
      String vaultId = 'vault',
      String hostId = 'host',
    }) => openHostMaintenanceNote(
      vault,
      vaultKeys: keys ?? [other, key],
      vaultId: vaultId,
      hostId: hostId,
      envelope: sealed,
    );
    expect(await open(), 'x' * hostMaintenanceNoteLimit);
    expect(await open(keys: [other]), isNull);
    expect(await open(vaultId: 'elsewhere'), isNull);
    expect(await open(hostId: 'another'), isNull);
    // The longest note in a four-byte script still fits the server's limit.
    final wide = await sealHostMaintenanceNote(
      vault,
      vaultKey: key,
      vaultId: 'vault',
      hostId: 'host',
      note: '\u{1F6E0}' * (hostMaintenanceNoteLimit ~/ 2),
    );
    expect(utf8.encode(wide).length, lessThan(2048));
  });

  test('windows of one login name themselves apart in their reports', () async {
    final bodies = <Map<String, dynamic>>[];
    final api = ApiClient(
      baseUrl: 'https://sync.example.test',
      client: MockClient((request) async {
        expect(request.url.path, '/api/v1/vaults/vault/host-activity');
        bodies.add(jsonDecode(request.body) as Map<String, dynamic>);
        return http.Response('{}', 200);
      }),
    )..accessToken = 'token';
    addTearDown(api.close);
    HostActivityHttpBackend window() => HostActivityHttpBackend(
      api: () => api,
      seal: (_, _, note) async => note,
      open: (_, _, envelope) async => envelope,
    );
    final first = window(), second = window();
    await first.put('vault', const []);
    await first.put('vault', const []);
    await second.put('vault', const []);
    expect(bodies.first.keys, {'client_id', 'connections'});
    expect(bodies[0]['client_id'], bodies[1]['client_id']);
    expect(bodies[2]['client_id'], isNot(bodies[0]['client_id']));
  });
}
