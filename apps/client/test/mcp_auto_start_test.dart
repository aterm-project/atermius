import 'dart:convert';
import 'dart:io';

import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/mcp/mcp_access_policy_store.dart';
import 'package:aterm_client/mcp/mcp_listen_settings_store.dart';
import 'package:aterm_client/mcp/mcp_listener.dart';
import 'package:aterm_client/mcp/mcp_service.dart';
import 'package:aterm_client/mcp/mcp_token_store.dart';
import 'package:aterm_client/mcp/mcp_workspace.dart';
import 'package:aterm_client/remote_access/contracts.dart'
    show AppBackgroundSettingsApi;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

McpWorkspace _workspace(String? Function() scope) => McpWorkspace(
  scope: scope,
  describe: () => {'mode': 'fixture'},
  hosts: () => const <HostRecord>[],
  sessions: () => const <McpSession>[],
  connect: (_) async {},
  openConsole: () async {},
);

Future<int> _freePort() async {
  final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = socket.port;
  await socket.close();
  return port;
}

/// The app's Background Service and Auto Start (AppBackgroundController),
/// which MCP only reports.
class _Background extends ChangeNotifier implements AppBackgroundSettingsApi {
  @override
  bool background = false;
  @override
  bool autoStart = false;
  @override
  bool get backgroundSupported => true;
  @override
  bool get autoStartSupported => true;
  @override
  String? get platformNote => null;
  @override
  Future<bool> setBackground(bool enabled) async {
    background = enabled;
    if (!enabled) autoStart = false;
    return true;
  }

  @override
  Future<bool> setAutoStart(bool enabled) async {
    if (enabled && !background) return false;
    autoStart = enabled;
    return true;
  }
}

String _authorization(McpService service) =>
    ((jsonDecode(service.connectionConfiguration()) as Map)['mcpServers']
            as Map)['atermius']['headers']['Authorization']
        as String;

Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 200 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  late MemoryMcpListenSettingsStore listen;
  late _Background background;
  final services = <McpService>[];

  setUp(() {
    listen = MemoryMcpListenSettingsStore();
    background = _Background();
  });

  tearDown(() async {
    for (final service in services) {
      await service.stop();
      service.dispose();
    }
    services.clear();
  });

  McpService create({bool autoStart = true}) {
    final service = McpService(
      policyStore: MemoryMcpAccessPolicyStore(),
      tokenStore: MemoryMcpTokenStore(),
      listenStore: listen,
      background: background,
    )..autoStart = autoStart;
    services.add(service);
    return service;
  }

  McpListenSettings saved() => McpListenSettings.parse(listen.value);

  test('enable remembers MCP on this device; disable forgets it', () async {
    final service = create()..attach(_workspace(() => 'local:one'));
    await service.reloadPermissions();
    final port = await _freePort();
    await service.enable(port: port, bind: const McpBind.loopback());
    expect(service.running, isTrue);
    var saved = McpListenSettings.parse(listen.value);
    expect(saved.enabled, isTrue);
    expect(saved.port, port);

    // A lock, a restart or the platform pausing it is not the user stopping.
    await service.stop();
    expect(McpListenSettings.parse(listen.value).enabled, isTrue);

    await service.enable(port: port, bind: const McpBind.loopback());
    await service.disable();
    expect(service.running, isFalse);
    saved = McpListenSettings.parse(listen.value);
    expect(saved.enabled, isFalse);
    expect(saved.port, port, reason: 'the port choice is kept');
  });

  test(
    'an enabled MCP starts by itself when a workspace is unlocked',
    () async {
      final port = await _freePort();
      listen.value = McpListenSettings(port: port, enabled: true).encode();
      String? scope;
      final service = create()..attach(_workspace(() => scope));
      await service.reloadPermissions();
      expect(service.running, isFalse, reason: 'locked: nothing to serve');

      scope = 'local:one';
      service.workspaceChanged();
      await _until(() => service.running);
      expect(service.running, isTrue);
      expect(service.endpoint!.port, port);

      // Locking stops it; unlocking brings it back on the same port.
      scope = null;
      service.workspaceChanged();
      await _until(() => !service.running);
      expect(service.running, isFalse);
      scope = 'local:one';
      service.workspaceChanged();
      await _until(() => service.running);
      expect(service.endpoint!.port, port);
    },
  );

  test('unlocking right after a lock waits for the port', () async {
    final port = await _freePort();
    listen.value = McpListenSettings(port: port, enabled: true).encode();
    String? scope = 'local:one';
    final service = create()..attach(_workspace(() => scope));
    await service.reloadPermissions();
    await _until(() => service.running);
    for (var round = 0; round < 20; round++) {
      scope = null;
      service.workspaceChanged();
      scope = 'local:one';
      service.workspaceChanged();
      await _until(() => service.running || service.autoStartFailed);
      expect(service.autoStartFailed, isFalse, reason: 'round $round');
      expect(service.endpoint!.port, port);
    }
  });

  test(
    'nothing starts by itself when MCP is off or in other windows',
    () async {
      final port = await _freePort();
      listen.value = McpListenSettings(port: port).encode();
      final off = create()..attach(_workspace(() => 'local:one'));
      await off.reloadPermissions();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(off.running, isFalse);

      listen.value = McpListenSettings(port: port, enabled: true).encode();
      final child = create(autoStart: false)
        ..attach(_workspace(() => 'local:one'));
      await child.reloadPermissions();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(child.running, isFalse);
    },
  );

  test('a taken port is reported instead of failing silently', () async {
    final taken = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(taken.close);
    listen.value = McpListenSettings(port: taken.port, enabled: true).encode();
    final service = create()..attach(_workspace(() => 'local:one'));
    await service.reloadPermissions();
    await _until(() => service.autoStartFailed);
    expect(service.autoStartFailed, isTrue);
    expect(service.running, isFalse);

    await taken.close();
    await service.enable(port: taken.port);
    expect(service.autoStartFailed, isFalse);
  });

  group('device settings', () {
    test('the service owns them: loaded once, lazily, and announced', () async {
      listen.value = const McpListenSettings(
        port: 9100,
        bind: McpBind.lan(),
        enabled: true,
        resident: false,
      ).encode();
      final service = create(autoStart: false);
      var notified = 0;
      service.addListener(() => notified++);
      // Defaults until read; asking starts the read.
      expect(service.settingsLoaded, isFalse);
      expect(service.enabled, isFalse);
      await service.loadSettings();
      expect(service.settingsLoaded, isTrue);
      expect(notified, 1);
      expect(service.enabled, isTrue);
      expect(service.listenSettings.port, 9100);
      expect(service.listenSettings.bind, const McpBind.lan());
      // Loading again reads nothing new and says nothing.
      await service.loadSettings();
      expect(notified, 1);
    });

    test('an unreadable or damaged settings file never throws', () async {
      final broken = McpService(
        policyStore: MemoryMcpAccessPolicyStore(),
        tokenStore: MemoryMcpTokenStore(),
        listenStore: _BrokenListenStore(),
        background: background,
      );
      services.add(broken);
      await broken.loadSettings();
      expect(broken.settingsLoaded, isTrue);
      expect(broken.listenSettings, const McpListenSettings());

      listen.value = '{"v":1,"port":';
      final damaged = create(autoStart: false);
      await damaged.loadSettings();
      expect(damaged.listenSettings, const McpListenSettings());
    });

    test('resident mode and start at login are the app\'s Background '
        'Service and Auto Start', () async {
      // What an earlier version kept here is no longer what MCP reports.
      listen.value = const McpListenSettings(
        enabled: true,
        resident: true,
        startAtLogin: true,
      ).encode();
      final service = create(autoStart: false);
      await service.loadSettings();
      expect(service.resident, isFalse);
      expect(service.startAtLogin, isFalse);
      await background.setBackground(true);
      await background.setAutoStart(true);
      expect(service.resident, isTrue);
      expect(service.startAtLogin, isTrue);
    });

    test(
      'enabling and disabling keep the earlier fields for older builds',
      () async {
        listen.value = const McpListenSettings(
          resident: false,
          startAtLogin: false,
        ).encode();
        final service = create(autoStart: false)
          ..attach(_workspace(() => 'local:one'));
        await service.reloadPermissions();
        final port = await _freePort();
        await service.enable(port: port);
        expect(service.enabled, isTrue);
        expect(
          saved(),
          McpListenSettings(port: port, enabled: true, resident: false),
        );
        await service.disable();
        expect(service.enabled, isFalse);
        expect(saved(), McpListenSettings(port: port, resident: false));
      },
    );
  });

  test(
    'nothing starts by itself after the background Stop of this run',
    () async {
      final port = await _freePort();
      listen.value = McpListenSettings(port: port, enabled: true).encode();
      var stopped = true;
      String? scope = 'local:one';
      final service = create()
        ..autoStartSuppressed = (() => stopped)
        ..attach(_workspace(() => scope));
      await service.reloadPermissions();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(service.running, isFalse);
      // Locked and unlocked again: still not by itself in this run.
      scope = null;
      service.workspaceChanged();
      scope = 'local:one';
      service.workspaceChanged();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(service.running, isFalse);
      // The next run works as before.
      stopped = false;
      scope = null;
      service.workspaceChanged();
      scope = 'local:one';
      service.workspaceChanged();
      await _until(() => service.running);
      expect(service.running, isTrue);
    },
  );

  group('reconfigure', () {
    test('a running MCP moves to the new port with the same token', () async {
      final service = create(autoStart: false)
        ..attach(_workspace(() => 'local:one'));
      await service.reloadPermissions();
      final first = await _freePort();
      await service.enable(port: first);
      final token = service.token;
      final authorization = _authorization(service);
      final end = service.debugBeginCall('hosts_list', const {});
      end(true);

      final second = await _freePort();
      await service.reconfigure(port: second, bind: const McpBind.loopback());
      expect(service.running, isTrue);
      expect(service.endpoint!.port, second);
      expect(service.token, token);
      expect(_authorization(service), authorization);
      expect(service.audit, hasLength(1), reason: 'recent calls stay listed');
      expect(saved().port, second);
      expect(saved().enabled, isTrue);
      // The old port is free again.
      final probe = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        first,
      );
      await probe.close();

      // The same address again is nothing to do.
      await service.reconfigure(port: second, bind: const McpBind.loopback());
      expect(service.endpoint!.port, second);
    });

    test('a port that cannot be used is reported and MCP goes back', () async {
      final service = create(autoStart: false)
        ..attach(_workspace(() => 'local:one'));
      await service.reloadPermissions();
      final port = await _freePort();
      await service.enable(port: port);
      final authorization = _authorization(service);
      final taken = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(taken.close);

      await expectLater(
        service.reconfigure(port: taken.port, bind: const McpBind.loopback()),
        throwsA(anything),
      );
      expect(service.running, isTrue);
      expect(service.endpoint!.port, port);
      expect(_authorization(service), authorization);
      expect(saved().port, port, reason: 'the failed choice is not saved');
    });

    test('while MCP is off only the choice is saved', () async {
      final service = create(autoStart: false)
        ..attach(_workspace(() => 'local:one'));
      await service.reloadPermissions();
      await service.reconfigure(port: 9400, bind: const McpBind.lan());
      expect(service.running, isFalse);
      expect(saved().port, 9400);
      expect(saved().bind, const McpBind.lan());
      expect(saved().enabled, isFalse);
    });
  });
}

class _BrokenListenStore implements McpListenSettingsStore {
  @override
  Future<String?> read() => Future.error(const FileSystemException('denied'));

  @override
  Future<void> write(String value) =>
      Future.error(const FileSystemException('denied'));
}
