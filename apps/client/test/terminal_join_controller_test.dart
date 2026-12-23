// Which terminals of a window are offered to colleagues (`terminal_join_v1`).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/ssh/ssh_service.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

import 'support/l10n_fixture.dart';

const _hostId = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';

class _Connection implements SshConnection {
  final _output = StreamController<String>.broadcast(sync: true);

  @override
  Stream<String> get output => _output.stream;
  @override
  void input(String text) {}
  @override
  void resize(int columns, int rows) {}
  @override
  Future<void> close() async {
    if (!_output.isClosed) await _output.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _until(bool Function() check, String what) async {
  final end = DateTime.now().add(const Duration(seconds: 3));
  while (!check()) {
    if (DateTime.now().isAfter(end)) fail('Timed out waiting for $what.');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useAppLocaleFixture('en');
  late HttpServer server;
  final offers = <List<dynamic>>[];

  setUp(() async {
    offers.clear();
    final previous = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = previous);
    server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      final path = request.uri.path;
      final body = await utf8.decoder.bind(request).join();
      if (path.endsWith('/terminal-offers') && request.method == 'PUT') {
        offers.add((jsonDecode(body) as Map)['sessions'] as List);
      }
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode(
          path.endsWith('/terminal-offers')
              ? {'requests': []}
              : path.endsWith('/host-activity')
              ? {'ttl_seconds': 90, 'usage': [], 'maintenance': []}
              : {},
        ),
      );
      await request.response.close();
    });
  });

  Future<AppController> client({
    int members = 2,
    String role = 'editor',
    bool canWrite = true,
    List<String> capabilities = const ['terminal_join_v1', 'host_activity_v1'],
  }) async {
    final database = ClientDatabase.forTesting(NativeDatabase.memory());
    final sodium = await SodiumSumoInit.init();
    final identity = DeviceIdentity.create(sodium);
    final app =
        AppController(
            sodium: sodium,
            database: database,
            secureStore: ClientSecureStore(),
            sshConnectorForTesting: ({
              required host,
              required credential,
              required verifyHostKey,
            }) async => _Connection(),
          )
          ..stage = ClientStage.workspace
          ..api = (ApiClient(baseUrl: 'http://127.0.0.1:${server.port}')
            ..accessToken = 'test')
          ..identity = identity
          ..session = AuthSession(
            accountId: 'me',
            deviceId: identity.deviceId,
            accessToken: 'test',
            refreshToken: 'refresh',
            expiresIn: 600,
            vaults: const [],
          )
          ..instance = InstanceInfo(
            instanceId: 'instance',
            serverSpaceId: 'space',
            generation: '1',
            protocolVersion: 1,
            setupRequired: false,
            capabilities: capabilities,
          )
          ..activeVault = VaultDescriptor(
            id: 'vault',
            role: role,
            activeKeyEpoch: '1',
            membershipVersion: '1',
            canWrite: canWrite,
          )
          ..credentials.add(
            CredentialRecord(
              id: 'credential',
              name: 'Test credential',
              username: 'tester',
              secret: 'test-secret',
            ),
          );
    app.hosts.add(
      const HostRecord(
        id: _hostId,
        name: 'Shared shell',
        address: 'server.test',
        username: 'tester',
        credentialId: 'credential',
      ),
    );
    app.setVaultActiveMembersForTesting('vault', members);
    addTearDown(() async {
      await app.disconnectAllTerminalTabs();
      app.dispose();
      await database.close();
    });
    return app;
  }

  Future<void> open(AppController app) => app.openTerminalTab(app.hosts.single);

  test('a connected terminal of a shared Vault is offered, then not', () async {
    final app = await client();
    await open(app);
    await _until(() => offers.isNotEmpty, 'the offer');
    final offer = offers.single.single as Map;
    expect(offer['host_id'], _hostId);
    expect(offer.keys, {
      'session_id',
      'host_id',
      'started_at',
      'columns',
      'rows',
    });
    await app.disconnectTerminalTab(app.activeTerminalTab!.id);
    await _until(() => offers.length == 2, 'the clear');
    expect(offers.last, isEmpty);
  });

  test('locking withdraws the offer', () async {
    final app = await client();
    await open(app);
    await _until(() => offers.isNotEmpty, 'the offer');
    await app.lock();
    await _until(() => offers.length == 2, 'the clear');
    expect(offers.last, isEmpty);
  });

  for (final (name, make) in <(String, Future<AppController> Function())>[
    ('a Vault with one member', () => client(members: 1)),
    ('a viewer', () => client(role: 'viewer', canWrite: false)),
    (
      'a server without joining',
      () => client(capabilities: const ['host_activity_v1']),
    ),
    (
      'a server without host activity',
      () => client(capabilities: const ['terminal_join_v1']),
    ),
  ]) {
    test('$name offers nothing', () async {
      final app = await make();
      await open(app);
      expect(app.activeTerminalTab!.state, 'connected');
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(offers, isEmpty);
    });
  }
}
