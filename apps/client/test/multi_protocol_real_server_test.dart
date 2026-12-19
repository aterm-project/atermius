// The released ciphertext-only server must round-trip protocol endpoints
// between real clients without a database migration or credential mixing.
import 'dart:io';

import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

import 'support/cloud_real_server.dart';

void main() {
  if (realServerBinary == null || !File(realServerBinary!).existsSync()) {
    test(
      'multi-protocol hosts on the released server',
      () {},
      skip: 'set ATERMIUS_TEST_SERVER_BINARY to the released server',
    );
    return;
  }
  late TestServer server;
  late AppController a;
  late AppController b;
  late HostRecord legacy;

  HostRecord live(AppController app) =>
      app.hosts.firstWhere((host) => host.id == legacy.id);

  Future<void> until(String description, bool Function() done) async {
    final end = DateTime.now().add(const Duration(seconds: 12));
    while (!done()) {
      if (DateTime.now().isAfter(end)) fail(description);
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }

  setUpAll(() async {
    FlutterSecureStorage.setMockInitialValues({});
    final sodium = await SodiumSumoInit.init();
    server = await TestServer.start();
    final owner = await party(
      sodium,
      server.baseUrl,
      username: 'multi@example.test',
      bootstrap: server.bootstrapToken(),
    );
    a = owner.app;
    b = AppController(
      sodium: sodium,
      database: ClientDatabase.forTesting(NativeDatabase.memory()),
      secureStore: ClientSecureStore(const PrefixedStorage('multi-second.')),
    );
    await b.configureServer(server.baseUrl);
    final request = await b.createDeviceEnrollmentRequest(
      username: 'multi@example.test',
      name: 'Second device',
    );
    await b.importDeviceApproval(await a.approveDeviceEnrollment(request));
    await b.login(username: 'multi@example.test', password: realServerPassword);
    await idle(b);
    expect(b.activeVault?.id, a.activeVault?.id);
    legacy = testHost('Legacy machine');
  });

  tearDownAll(() async {
    for (final app in [a, b]) {
      await app.disconnectAllTerminalTabs();
      await app.logout();
      app.dispose();
      await app.database.close();
    }
    await server.stop();
  });

  test(
    'legacy single-protocol data stays unchanged on the real server',
    () async {
      await a.saveHost(legacy);
      await until(
        'legacy host did not reach the other device',
        () => b.hosts.any((host) => host.id == legacy.id),
      );
      final saved = live(b);
      expect(saved.toJson().containsKey('endpoints'), isFalse);
      expect(saved.port, legacy.port);
      expect(saved.login, legacy.login);
      expect(saved.protocols, [HostProtocol.ssh]);
    },
  );

  test(
    'adding RDP and editing stale SSH fields preserves both logins',
    () async {
      final stale = live(a);
      final original = live(b);
      await b.saveHostFromEditor(
        original: original,
        edited: original.withEndpoint(
          const HostEndpoint(
            protocol: HostProtocol.rdp,
            port: 3390,
            username: 'Administrator',
            login: HostLogin(
              kind: AuthKind.password,
              password: 'RDP-TEST-ONLY',
            ),
          ),
        ),
      );
      await until(
        'RDP did not reach the first device',
        () => live(a).supports(HostProtocol.rdp),
      );
      await a.saveHostFromEditor(
        original: stale,
        edited: stale.copyWith(
          port: 2222,
          login: const HostLogin(
            kind: AuthKind.password,
            password: 'SSH-TEST-ONLY',
          ),
        ),
      );
      await until(
        'SSH edit did not reach the second device',
        () => live(b).endpointFor(HostProtocol.ssh)?.port == 2222,
      );
      for (final app in [a, b]) {
        final host = live(app);
        expect(host.defaultProtocol, HostProtocol.ssh);
        expect(
          host.forProtocol(HostProtocol.ssh).login?.password,
          'SSH-TEST-ONLY',
        );
        final rdp = host.forProtocol(HostProtocol.rdp);
        expect(rdp.port, 3390);
        expect(rdp.username, 'Administrator');
        expect(rdp.login?.password, 'RDP-TEST-ONLY');
        expect(rdp.credentialId, isNull);
        expect(host.validate(), isNull);
      }
    },
  );

  test(
    'a changed default and a stale RDP edit retain endpoint identity',
    () async {
      final stale = live(a);
      final original = live(b);
      await b.saveHostFromEditor(
        original: original,
        edited: original.withDefaultProtocol(HostProtocol.rdp),
      );
      await until(
        'new default did not reach the first device',
        () => live(a).defaultProtocol == HostProtocol.rdp,
      );
      final view = stale.forProtocol(HostProtocol.rdp).copyWith(port: 3391);
      await a.saveHostFromEditor(original: stale, edited: view.canonical);
      await until(
        'RDP edit did not reach the second device',
        () => live(b).endpointFor(HostProtocol.rdp)?.port == 3391,
      );
      for (final app in [a, b]) {
        final host = live(app);
        expect(host.defaultProtocol, HostProtocol.rdp);
        expect(host.port, 3391);
        expect(host.login?.password, 'RDP-TEST-ONLY');
        expect(host.forProtocol(HostProtocol.ssh).port, 2222);
        expect(
          host.forProtocol(HostProtocol.ssh).login?.password,
          'SSH-TEST-ONLY',
        );
      }
    },
  );

  test(
    'removing a protocol syncs without dropping the surviving login',
    () async {
      final original = live(b);
      await b.saveHostFromEditor(
        original: original,
        edited: original.withoutProtocol(HostProtocol.ssh),
      );
      await until(
        'protocol removal did not reach the first device',
        () => !live(a).supports(HostProtocol.ssh),
      );
      for (final app in [a, b]) {
        final host = live(app);
        expect(host.protocols, [HostProtocol.rdp]);
        expect(host.toJson().containsKey('endpoints'), isFalse);
        expect(host.port, 3391);
        expect(host.login?.password, 'RDP-TEST-ONLY');
      }
    },
  );
}
