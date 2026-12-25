import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/platform/server_hosted.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/terminal/terminal_size_follow.dart';
import 'package:aterm_client/ui/app_shell.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

import 'support/l10n_fixture.dart';

const _room = '22222222-2222-4222-8222-222222222222';
const _host = HostRecord(
  id: 'host',
  name: 'Shared shell',
  address: 'server.test',
);
const _ticket = 'BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB';

/// A Server Sync room as server/src/cloud_ssh.rs runs it: one PTY size, any
/// attachment may send a resize, and every resize is broadcast to all.
class _Server {
  _Server(this.server) {
    server.listen((request) async {
      if (WebSocketTransformer.isUpgradeRequest(request)) {
        final socket = await WebSocketTransformer.upgrade(request);
        socket.listen((message) {
          if (message == _ticket) {
            sockets.add(socket);
            socket.add(
              jsonEncode({
                'type': 'snapshot',
                'sequence': sequence,
                'columns': columns,
                'rows': rows,
                'data': base64Encode(utf8.encode('shared shell\r\n')),
              }),
            );
            return;
          }
          final frame = jsonDecode(message as String) as Map;
          if (frame['type'] == 'resize') {
            final size = (frame['columns'] as int, frame['rows'] as int);
            if (hold) {
              held.add(size);
            } else {
              _resize(size);
            }
          } else if (frame['type'] == 'input') {
            inputs.add(utf8.decode(base64Decode(frame['data'] as String)));
          }
        }, onDone: () => sockets.remove(socket));
        return;
      }
      request.response.headers.contentType = ContentType.json;
      if (request.uri.path.endsWith('/ticket')) {
        request.response.write(jsonEncode({'ticket': _ticket}));
      } else {
        request.response.write(
          jsonEncode({
            'sessions': [
              {
                'session_id': _room,
                'host_id': _host.id,
                'host_name': _host.name,
                'window_name': 'Shared shell',
                'state': 'running',
                'attached_devices': sockets.length,
              },
            ],
          }),
        );
      }
      await request.response.close();
    });
  }

  final HttpServer server;
  final sockets = <WebSocket>[];
  final resizes = <(int, int)>[];
  final inputs = <String>[];

  /// While set, resizes wait in [held] until [release] applies them in the
  /// order given (to play two windows asking at once).
  var hold = false;
  final held = <(int, int)>[];
  var sequence = 0;
  var columns = 80;
  var rows = 24;

  void _resize((int, int) size) {
    columns = size.$1;
    rows = size.$2;
    resizes.add(size);
    sequence++;
    for (final peer in sockets.toList()) {
      peer.add(
        jsonEncode({
          'type': 'resize',
          'sequence': sequence,
          'columns': columns,
          'rows': rows,
        }),
      );
    }
  }

  void release(List<(int, int)> order) {
    expect(held.toSet(), order.toSet());
    held.clear();
    hold = false;
    order.forEach(_resize);
  }

  void output(String text) {
    sequence++;
    for (final peer in sockets.toList()) {
      peer.add(
        jsonEncode({
          'type': 'output',
          'sequence': sequence,
          'data': base64Encode(utf8.encode(text)),
        }),
      );
    }
  }

  /// The link of the [index]th attachment drops (the room keeps running).
  Future<void> drop(int index) => sockets[index].close();

  Future<void> close() async {
    for (final socket in sockets.toList()) {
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
    Future<void>.delayed(const Duration(milliseconds: 400));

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

  Future<AppController> client() async {
    final database = ClientDatabase.forTesting(NativeDatabase.memory());
    final app =
        AppController(
            sodium: await SodiumSumoInit.init(),
            database: database,
            secureStore: ClientSecureStore(),
          )
          ..stage = ClientStage.workspace
          ..api = (ApiClient(baseUrl: 'http://127.0.0.1:${server.server.port}')
            ..accessToken = 'test')
          ..session = const AuthSession(
            accountId: 'account',
            deviceId: 'device',
            accessToken: 'test',
            refreshToken: 'refresh',
            expiresIn: 600,
            vaults: [],
          )
          ..instance = const InstanceInfo(
            instanceId: 'instance',
            serverSpaceId: 'space',
            generation: '1',
            protocolVersion: 1,
            setupRequired: false,
            capabilities: ['cloud_ssh'],
          )
          ..activeVault = const VaultDescriptor(
            id: 'vault',
            role: 'owner',
            activeKeyEpoch: '1',
            membershipVersion: '1',
          );
    app.hosts.add(_host);
    addTearDown(() async {
      await app.disconnectAllTerminalTabs();
      app.dispose();
      await database.close();
    });
    return app;
  }

  /// A desktop that owns the size at 120×40, and a phone (view 50×30) that
  /// joined its window.
  Future<(AppController, TerminalTabSession, AppController, TerminalTabSession)>
  desktopAndPhone() async {
    final desktop = await client();
    await desktop.openTerminalTab(_host);
    final a = desktop.activeTerminalTab!;
    expect(a.cloudSizeOwner, isTrue);
    expect(a.sizeFollow.value, isNull);
    desktop.terminalViewGridChanged(a.id, 120, 40);
    await _until(() => server.columns == 120, 'the owner size');
    expect(server.resizes, [(120, 40)]);
    // The window takes the size when the server's answer arrives.
    await _until(() => a.terminal.viewWidth == 120, 'the answer');
    expect((a.terminal.viewWidth, a.terminal.viewHeight), (120, 40));

    final phone = await client();
    await phone.openTerminalTab(_host);
    final b = phone.activeTerminalTab!;
    phone.terminalViewGridChanged(b.id, 50, 30);
    return (desktop, a, phone, b);
  }

  test(
    'the window nobody else has open owns the size; a joining device '
    'keeps that grid and never resizes the PTY until it takes the size',
    () async {
      final (desktop, a, phone, b) = await desktopAndPhone();
      expect(b.cloudSizeOwner, isFalse);
      expect(
        b.sizeFollow.value,
        const TerminalSizeFollow(120, 40, canTake: true),
      );
      // A new tab starts at 80×24: the joining window took the PTY's size.
      expect((b.terminal.viewWidth, b.terminal.viewHeight), (120, 40));
      phone.resizeTerminalFor(b.id, 50, 30);
      await _settle();
      expect(server.resizes, [(120, 40)]);

      // "Fit to this window" on the phone: the desktop follows from now on.
      phone.takeTerminalSize(b.id);
      await _until(() => a.sizeFollow.value != null, 'the desktop to follow');
      expect(server.resizes.last, (50, 30));
      expect(b.cloudSizeOwner, isTrue);
      expect(b.sizeFollow.value, isNull);
      expect(a.cloudSizeOwner, isFalse);
      expect(
        a.sizeFollow.value,
        const TerminalSizeFollow(50, 30, canTake: true),
      );
      expect((a.terminal.viewWidth, a.terminal.viewHeight), (50, 30));
      // The desktop's own view no longer resizes the PTY.
      desktop.resizeTerminalFor(a.id, 130, 45);
      desktop.terminalViewGridChanged(a.id, 130, 45);
      await _settle();
      expect(server.resizes.last, (50, 30));

      // A burst of sizes from the owner (a window drag) sends only the last.
      final before = server.resizes.length;
      for (var columns = 51; columns <= 58; columns++) {
        phone.resizeTerminalFor(b.id, columns, 30);
      }
      await _until(() => server.columns == 58, 'the settled size');
      await _settle();
      expect(server.resizes.sublist(before), [(58, 30)]);
      expect(
        a.sizeFollow.value,
        const TerminalSizeFollow(58, 30, canTake: true),
      );
      expect(b.cloudSizeOwner, isTrue);

      // The desktop takes the size back.
      desktop.takeTerminalSize(a.id);
      await _until(() => server.columns == 130, 'the desktop size');
      await _until(() => b.sizeFollow.value != null, 'the phone to follow');
      expect(a.cloudSizeOwner, isTrue);
      expect(a.sizeFollow.value, isNull);
      expect(b.cloudSizeOwner, isFalse);
      expect(
        b.sizeFollow.value,
        const TerminalSizeFollow(130, 45, canTake: true),
      );
    },
  );

  test('typing in a following window takes the size; replies the terminal '
      'sends while rendering output do not', () async {
    final (_, a, _, b) = await desktopAndPhone();
    // A cursor position query: every attached terminal answers it.
    server.output('\x1b[6n');
    await _until(
      () => server.inputs.where((input) => input.endsWith('R')).length >= 2,
      'both terminals to answer',
    );
    await _settle();
    expect(b.cloudSizeOwner, isFalse);
    expect(server.resizes, [(120, 40)]);

    // The person at the phone types.
    b.terminal.textInput('y');
    await _until(() => server.columns == 50, 'the phone size');
    expect(server.inputs.last, 'y');
    expect(b.cloudSizeOwner, isTrue);
    await _until(() => a.sizeFollow.value != null, 'the desktop to follow');
    expect(a.cloudSizeOwner, isFalse);
    expect(a.sizeFollow.value, const TerminalSizeFollow(50, 30, canTake: true));
    // Typing in the window that owns the size changes nothing.
    final count = server.resizes.length;
    b.terminal.textInput('z');
    await _settle();
    expect(server.resizes.length, count);
  });

  test('a window back after a dropped link does not take the size back from '
      'the device that took it meanwhile', () async {
    final (desktop, a, phone, b) = await desktopAndPhone();
    await server.drop(0);
    await _until(() => a.state == 'disconnected', 'the desktop link to drop');
    phone.takeTerminalSize(b.id);
    await _until(() => server.columns == 50, 'the phone size');
    await desktop.reconnectTerminalTab(a.id);
    await _until(() => a.state == 'connected', 'the desktop to reconnect');
    await _settle();
    expect(server.resizes.last, (50, 30));
    expect(a.cloudSizeOwner, isFalse);
    expect(a.sizeFollow.value, const TerminalSizeFollow(50, 30, canTake: true));
    expect(b.cloudSizeOwner, isTrue);

    // A following window's link drops: it keeps the grid, and cannot take
    // the size until it is back.
    await server.drop(server.sockets.length - 1);
    await _until(() => a.state == 'disconnected', 'the desktop link to drop');
    expect(a.sizeFollow.value, const TerminalSizeFollow(50, 30));
    desktop.takeTerminalSize(a.id);
    expect(a.cloudSizeOwner, isFalse);
  });

  test('an owner back after a dropped link keeps the size when nobody '
      'changed it', () async {
    final (desktop, a, _, b) = await desktopAndPhone();
    await server.drop(0);
    await _until(() => a.state == 'disconnected', 'the desktop link to drop');
    await desktop.reconnectTerminalTab(a.id);
    await _until(() => a.state == 'connected', 'the desktop to reconnect');
    expect(a.cloudSizeOwner, isTrue);
    desktop.terminalViewGridChanged(a.id, 100, 35);
    await _until(() => server.columns == 100, 'the desktop size');
    await _until(
      () => b.sizeFollow.value?.columns == 100,
      'the phone to follow',
    );
    expect(b.cloudSizeOwner, isFalse);
    expect(a.cloudSizeOwner, isTrue);
  });

  for (final phoneLast in [true, false]) {
    test('two windows asking for the size at once: the one the PTY took '
        'last owns it on both (phone last: $phoneLast)', () async {
      final (desktop, a, phone, b) = await desktopAndPhone();
      server.hold = true;
      desktop.terminalViewGridChanged(a.id, 110, 38);
      phone.takeTerminalSize(b.id);
      await _until(() => server.held.length == 2, 'both sizes');
      server.release(phoneLast ? [(110, 38), (50, 30)] : [(50, 30), (110, 38)]);
      final last = phoneLast ? (50, 30) : (110, 38);
      final follower = phoneLast ? a : b;
      await _until(
        () =>
            follower.sizeFollow.value ==
            TerminalSizeFollow(last.$1, last.$2, canTake: true),
        'the other window to follow',
      );
      await _settle();
      expect(b.cloudSizeOwner, phoneLast);
      expect(a.cloudSizeOwner, !phoneLast);
      expect((phoneLast ? b : a).sizeFollow.value, isNull);
      // Nobody fought over the size afterwards.
      expect(server.resizes, hasLength(3));
    });
  }

  testWidgets('in the app: the badge on a following window takes the size; '
      'the PTY, this window and the other device keep it', (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 600));
    final devices = <(AppController, ClientDatabase)>[];
    Future<AppController> device() async {
      final sodium = await SodiumSumoInit.init();
      final database = ClientDatabase.forTesting(NativeDatabase.memory());
      final identity = DeviceIdentity.create(sodium);
      final app =
          AppController(
              sodium: sodium,
              database: database,
              secureStore: ClientSecureStore(),
            )
            ..stage = ClientStage.workspace
            ..identity = identity
            ..api = (ApiClient(
              baseUrl: 'http://127.0.0.1:${server.server.port}',
            )..accessToken = 'test')
            ..session = AuthSession(
              accountId: 'account',
              deviceId: identity.deviceId,
              accessToken: 'test',
              refreshToken: 'refresh',
              expiresIn: 600,
              vaults: const [],
            )
            ..instance = const InstanceInfo(
              instanceId: 'instance',
              serverSpaceId: 'space',
              generation: '1',
              protocolVersion: 1,
              setupRequired: false,
              capabilities: ['cloud_ssh'],
            )
            ..activeVault = const VaultDescriptor(
              id: '11111111-1111-4111-8111-111111111111',
              role: 'owner',
              activeKeyEpoch: '1',
              membershipVersion: '1',
            );
      app.hosts.add(_host);
      devices.add((app, database));
      return app;
    }

    // Real sockets: let them run, then build what changed.
    Future<void> flow([int rounds = 15]) async {
      for (var i = 0; i < rounds; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 40));
      }
    }

    late AppController phone;
    late TerminalTabSession a;
    await tester.runAsync(() async {
      final desktop = await device();
      await desktop.openTerminalTab(_host);
      a = desktop.activeTerminalTab!;
      desktop.terminalViewGridChanged(a.id, 200, 60);
      await _until(() => server.columns == 200, 'the owner size');
      phone = await device();
      await phone.openTerminalTab(_host);
    });
    try {
      final b = phone.activeTerminalTab!;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: AppShell(controller: phone),
        ),
      );
      await flow();
      expect(
        b.sizeFollow.value,
        const TerminalSizeFollow(200, 60, canTake: true),
      );
      final grid = b.viewGrid!;
      expect(grid, isNot((200, 60)));
      final badge = find.byKey(const ValueKey('terminal-size-take'));
      expect(badge, findsOneWidget);

      await tester.tap(badge);
      await flow(30);
      expect((server.columns, server.rows), grid);
      expect(server.resizes.last, grid);
      expect(b.cloudSizeOwner, isTrue);
      expect(b.sizeFollow.value, isNull);
      expect((b.terminal.viewWidth, b.terminal.viewHeight), grid);
      expect(badge, findsNothing);
      expect(a.cloudSizeOwner, isFalse);
      expect(
        a.sizeFollow.value,
        TerminalSizeFollow(grid.$1, grid.$2, canTake: true),
      );
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() async {
        for (final (app, database) in devices) {
          await app.disconnectAllTerminalTabs();
          app.dispose();
          await database.close();
        }
      });
      await tester.binding.setSurfaceSize(null);
    }
  });
}
