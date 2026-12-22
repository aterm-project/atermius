import 'dart:convert';
import 'dart:io';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/platform/server_hosted.dart';
import 'package:aterm_client/ssh/cloud_ssh.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

import 'support/l10n_fixture.dart';

const _room = '22222222-2222-4222-8222-222222222222';
const _host = HostRecord(
  id: 'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
  name: 'Shared shell',
  address: 'server.test',
);
const _ticket = 'BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB';
const _window = CloudSshJoinable(
  sessionId: _room,
  hostId: 'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
  starter: 'ann@example.test',
  columns: 100,
  rows: 30,
  participants: 1,
);

class _Server {
  _Server(this.server) {
    server.listen((request) async {
      final path = request.uri.path;
      if (WebSocketTransformer.isUpgradeRequest(request)) {
        final socket = await WebSocketTransformer.upgrade(request);
        socket.listen((dynamic message) {
          if (message == _ticket) {
            sockets.add(socket);
            socket.add(
              jsonEncode({
                'type': 'snapshot',
                'sequence': 1,
                'columns': 100,
                'rows': 30,
                'data': base64Encode(utf8.encode('shared\r\n')),
              }),
            );
          } else {
            frames.add(jsonDecode(message as String) as Map<String, dynamic>);
          }
        });
        return;
      }
      final body = await utf8.decoder.bind(request).join();
      requests.add('${request.method} $path');
      if (path.endsWith('/ticket')) tickets.add(body);
      if (path.endsWith('/host-activity') && request.method == 'PUT') {
        reports.add((jsonDecode(body) as Map)['connections'] as List);
      }
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode(
          path.endsWith('/ticket')
              ? {'ticket': _ticket}
              : path.endsWith('/host-activity')
              ? {'ttl_seconds': 90, 'usage': [], 'maintenance': []}
              : {'sessions': []},
        ),
      );
      await request.response.close();
    });
  }

  final HttpServer server;
  final sockets = <WebSocket>[];
  final frames = <Map<String, dynamic>>[];
  final requests = <String>[];
  final tickets = <String>[];
  final reports = <List<dynamic>>[];

  String get url => 'http://127.0.0.1:${server.port}';

  void send(Map<String, Object?> frame) => sockets.last.add(jsonEncode(frame));

  void participants({
    required String you,
    required String controller,
    bool canControl = true,
    List<Map<String, Object?>>? requests,
  }) => send({
    'type': 'participants',
    'controller': controller,
    'you': you,
    'participants': [
      {
        'user_id': 'ann',
        'username': 'ann@example.test',
        'starter': true,
        'can_control': true,
      },
      {
        'user_id': 'me',
        'username': 'me@example.test',
        'starter': false,
        'can_control': canControl,
      },
    ],
    'requests': ?requests,
  });

  List<String> get types => [for (final frame in frames) '${frame['type']}'];

  Future<void> close() async {
    for (final socket in sockets) {
      await socket.close();
    }
    await server.close(force: true);
  }
}

Future<void> _until(bool Function() check, String what) async {
  final end = DateTime.now().add(const Duration(seconds: 3));
  while (!check()) {
    if (DateTime.now().isAfter(end)) fail('Timed out waiting for $what.');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 300));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useAppLocaleFixture('en');
  late _Server server;

  setUp(() async {
    final previousHttp = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = previousHttp);
    debugServerHostedOverride = true;
    addTearDown(() => debugServerHostedOverride = null);
    server = _Server(await HttpServer.bind('127.0.0.1', 0));
    addTearDown(server.close);
  });

  CloudSshApi api() => CloudSshApi(ApiClient(baseUrl: server.url), 'vault');

  test('a socket that did not opt in is as before', () async {
    final attachment = await api().attach(_room, onResize: (_, _) {});
    addTearDown(attachment.close);
    expect(server.tickets.single, '{}');
    attachment.input('a', automatic: true);
    attachment.decide('request', allow: true);
    attachment.takeControl();
    await _until(() => server.frames.isNotEmpty, 'the input');
    await _settle();
    expect(server.types, ['input']);
    // A frame it never asked for ends the attachment, as before.
    server.participants(you: 'me', controller: 'ann');
    await attachment.done.timeout(const Duration(seconds: 3));
    expect(attachment.roster.value, isNull);
  });

  test('a guest types only with the keyboard and never automatically', () async {
    final attachment = await api().attach(
      _room,
      onResize: (_, _) {},
      collaboration: true,
    );
    addTearDown(attachment.close);
    expect(jsonDecode(server.tickets.single), {'collaboration': 1});
    server.participants(you: 'me', controller: 'ann');
    await _until(() => attachment.roster.value != null, 'the roster');
    attachment.input('dropped');
    attachment.requestControl();
    server.participants(you: 'me', controller: 'me');
    await _until(() => attachment.roster.value!.youControl, 'control');
    attachment.input('reply', automatic: true);
    attachment.input('typed');
    attachment.releaseControl();
    await _until(() => server.frames.length == 3, 'three frames');
    expect(server.types, ['request_control', 'input', 'release_control']);
    expect(utf8.decode(base64Decode('${server.frames[1]['data']}')), 'typed');
    server.send({'type': 'removed'});
    await attachment.done.timeout(const Duration(seconds: 3));
    expect(attachment.removed, isTrue);
    expect(attachment.remoteEnded, isFalse);
  });

  Future<AppController> client({List<String>? capabilities}) async {
    final database = ClientDatabase.forTesting(NativeDatabase.memory());
    final app =
        AppController(
            sodium: await SodiumSumoInit.init(),
            database: database,
            secureStore: ClientSecureStore(),
          )
          ..stage = ClientStage.workspace
          ..api = (ApiClient(baseUrl: server.url)..accessToken = 'test')
          ..session = const AuthSession(
            accountId: 'me',
            deviceId: 'device',
            accessToken: 'test',
            refreshToken: 'refresh',
            expiresIn: 600,
            vaults: [],
          )
          ..instance = InstanceInfo(
            instanceId: 'instance',
            serverSpaceId: 'space',
            generation: '1',
            protocolVersion: 1,
            setupRequired: false,
            capabilities:
                capabilities ??
                const ['cloud_ssh', 'cloud_ssh_join_v1', 'host_activity_v1'],
          )
          // A viewer: joining needs no write access.
          ..activeVault = const VaultDescriptor(
            id: 'vault',
            role: 'viewer',
            activeKeyEpoch: '1',
            membershipVersion: '1',
            canWrite: false,
          );
    app.hosts.add(_host);
    addTearDown(() async {
      await app.disconnectAllTerminalTabs();
      app.dispose();
      await database.close();
    });
    return app;
  }

  test('a guest follows the size, takes it with control, and is removed', () async {
    final app = await client();
    await app.openGuestCloudSshTab(_window);
    final tab = app.activeTerminalTab!;
    expect(tab.cloudGuest, isTrue);
    expect(tab.canEndCloudSsh, isFalse);
    app.terminalViewGridChanged(tab.id, 60, 20);
    server.participants(you: 'me', controller: 'ann');
    await _until(() => tab.cloudRoster.value != null, 'the roster');
    expect(tab.sizeFollow.value?.canTake, isFalse);
    expect((tab.terminal.viewWidth, tab.terminal.viewHeight), (100, 30));
    app.takeTerminalSize(tab.id);
    app.sendTerminalInputFor(tab.id, 'ignored');
    await _settle();
    expect(server.frames, isEmpty);

    server.participants(you: 'me', controller: 'me');
    await _until(() => server.frames.isNotEmpty, 'the guest size');
    expect(server.frames.single, {
      'type': 'resize',
      'columns': 60,
      'rows': 20,
    });
    expect(tab.sizeFollow.value, isNull);

    server.send({'type': 'removed'});
    await _until(() => tab.cloudEnded, 'the removal');
    expect(tab.cloudRoster.value, isNull);
    expect(
      tab.terminal.buffer.getText(),
      contains('You were removed from the session'),
    );
  });

  test('the starter keeps the size until a guest has the keyboard', () async {
    final app = await client();
    app.activeVault = const VaultDescriptor(
      id: 'vault',
      role: 'owner',
      activeKeyEpoch: '1',
      membershipVersion: '1',
    );
    await app.joinCloudSshSession(
      CloudSshSession.fromJson({
        'session_id': _room,
        'host_id': _host.id,
        'host_name': _host.name,
        'window_name': 'Window',
        'state': 'running',
        'attached_devices': 0,
      }),
    );
    final tab = app.activeTerminalTab!;
    expect(jsonDecode(server.tickets.single), {'collaboration': 1});
    app.terminalViewGridChanged(tab.id, 120, 40);
    await _until(() => server.frames.isNotEmpty, 'the first size');
    server.frames.clear();
    server.participants(
      you: 'ann',
      controller: 'me',
      requests: [
        {'request_id': 'r', 'username': 'bob@example.test', 'kind': 'join'},
      ],
    );
    await _until(() => tab.cloudRoster.value != null, 'the roster');
    expect(tab.cloudSizeOwner, isFalse);
    expect(tab.sizeFollow.value?.canTake, isFalse);
    expect(tab.cloudRoster.value!.requests.single.wantsControl, isFalse);
    server.participants(you: 'ann', controller: 'ann');
    await _until(() => tab.cloudSizeOwner, 'the size back');
    expect(tab.sizeFollow.value, isNull);
  });

  test('a server without joining gets no opt-in and offers no joining', () async {
    final app = await client(capabilities: ['cloud_ssh']);
    expect(app.cloudSshJoinAvailable, isFalse);
    await expectLater(app.openGuestCloudSshTab(_window), throwsStateError);
  });

  test('a shared Vault reports the connection and takes it back', () async {
    final app = await client();
    app.setVaultActiveMembersForTesting('vault', 2);
    await app.openGuestCloudSshTab(_window);
    await _until(() => server.reports.isNotEmpty, 'the report');
    final connection = server.reports.first.single as Map;
    expect(connection['host_id'], _host.id);
    expect(connection['via'], 'server');
    expect(connection.keys, {'connection_id', 'host_id', 'via', 'started_at'});
    await app.disconnectTerminalTab(app.activeTerminalTab!.id);
    await _until(() => server.reports.length == 2, 'the clear');
    expect(server.reports.last, isEmpty);
  });

  test('locking takes the report back', () async {
    final app = await client();
    app.setVaultActiveMembersForTesting('vault', 2);
    await app.openGuestCloudSshTab(_window);
    await _until(() => server.reports.isNotEmpty, 'the report');
    await app.lock();
    await _until(() => server.reports.length == 2, 'the clear');
    expect(server.reports.last, isEmpty);
    await _settle();
    expect(server.reports, hasLength(2));
  });

  test('a Vault with one member reports nothing', () async {
    final app = await client();
    app.setVaultActiveMembersForTesting('vault', 1);
    await app.openGuestCloudSshTab(_window);
    await _settle();
    expect(server.reports, isEmpty);
  });
}
