// Fake sessions for the terminal review screenshots.
import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/domain/vault_preference.dart';
import 'package:aterm_client/ssh/ssh_service.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/ui/app_shell.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

import '../support/fake_local_console.dart';
import 'support.dart';

const longHost = HostRecord(
  id: 'h-long',
  name: 'a-very-long-host-name-that-people-really-type.internal.example',
  address: '2001:db8:85a3::8a2e:370:7334',
  port: 22022,
  username: 'operations-team',
  credentialId: 'c-pw',
);
const dbHost = HostRecord(
  id: 'h-db',
  name: 'db-primary',
  address: '10.0.1.21',
  username: 'root',
  credentialId: 'c-pw',
);
const webHost = HostRecord(
  id: 'h-web',
  name: 'web-05',
  address: '192.0.2.5',
  username: 'deploy',
  credentialId: 'c-pw',
);

/// Output like a real shell session, with every ANSI colour.
const sampleOutput =
    'Last login: Tue Dec 22 09:14:02 2026 from 192.0.2.10\r\n'
    '\x1b[1;32mroot@db-primary\x1b[0m:\x1b[1;34m/var/lib/postgresql\x1b[0m\$ ls -la\r\n'
    'drwx------ 19 postgres postgres    4096 Dec 22 09:00 \x1b[1;34m.\x1b[0m\r\n'
    'drwxr-xr-x 41 root     root        4096 Dec 20 11:12 \x1b[1;34m..\x1b[0m\r\n'
    '-rwxr-xr-x  1 postgres postgres     812 Dec 18 08:30 \x1b[1;32mbackup.sh\x1b[0m\r\n'
    '-rw-------  1 postgres postgres   29012 Dec 22 08:59 postgresql.conf\r\n'
    '\x1b[31merror\x1b[0m \x1b[33mwarning\x1b[0m \x1b[35mmagenta\x1b[0m '
    '\x1b[36mcyan\x1b[0m \x1b[37mwhite\x1b[0m \x1b[30mblack\x1b[0m '
    '\x1b[90mbright black\x1b[0m\r\n'
    'http://192.0.2.21:8080/metrics  disk 91% 内存 3.2G 使用中\r\n'
    '\x1b[1;32mroot@db-primary\x1b[0m:\x1b[1;34m/var/lib/postgresql\x1b[0m\$ ';

class FakeSsh implements SshConnection {
  final _output = StreamController<String>.broadcast(sync: true);
  final inputs = <String>[];

  @override
  Stream<String> get output => _output.stream;

  void emit(String text) => _output.add(text);

  /// The server goes away: the tab is interrupted.
  Future<void> drop() => _output.close();

  @override
  void input(String text) => inputs.add(text);

  @override
  void resize(int columns, int rows) {}

  @override
  Future<void> close() async {
    if (!_output.isClosed) await _output.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class TerminalFixture {
  TerminalFixture(this.app, this.database);
  final AppController app;
  final ClientDatabase database;

  /// Connections in the order they were asked for. Set [hold] to keep the
  /// next ones pending and complete them with [pending].
  final connections = <FakeSsh>[];
  final pending = <Completer<SshConnection>>[];
  bool hold = false;
  final consoles = FakeConsoleFactory();

  static Future<TerminalFixture> create({
    VaultTerminalThemeChoice terminal = VaultTerminalThemeChoice.atermDark,
  }) async {
    final sodium = await SodiumSumoInit.init();
    final database = ClientDatabase.forTesting(NativeDatabase.memory());
    final identity = DeviceIdentity.create(sodium);
    late TerminalFixture fixture;
    final app =
        AppController(
            sodium: sodium,
            database: database,
            secureStore: ClientSecureStore(),
            sshConnectorWithCancellationForTesting:
                ({
                  required host,
                  required credential,
                  required verifyHostKey,
                  required jumpHops,
                  required cancellation,
                  required onUserInfoRequest,
                }) {
                  if (fixture.hold) {
                    final completer = Completer<SshConnection>();
                    completer.future.ignore();
                    fixture.pending.add(completer);
                    return completer.future;
                  }
                  final connection = FakeSsh();
                  fixture.connections.add(connection);
                  return Future.value(connection);
                },
          )
          ..api = ApiClient(baseUrl: 'https://server.test')
          ..session = AuthSession(
            accountId: 'account-review',
            accessToken: 'test',
            expiresIn: 3600,
            refreshToken: 'test',
            deviceId: identity.deviceId,
            vaults: const [],
          )
          ..identity = identity
          ..stage = ClientStage.workspace
          ..page = WorkspacePage.hosts
          ..activeVault = const VaultDescriptor(
            id: reviewVaultId,
            role: 'owner',
            activeKeyEpoch: '1',
            membershipVersion: '1',
          )
          ..vaults.add(
            const VaultDescriptor(
              id: reviewVaultId,
              role: 'owner',
              activeKeyEpoch: '1',
              membershipVersion: '1',
            ),
          )
          ..credentials.add(
            const CredentialRecord(
              id: 'c-pw',
              name: 'Operations',
              username: 'root',
              secret: 'ephemeral-test-secret',
            ),
          )
          ..hosts.addAll(const [dbHost, webHost, longHost])
          ..snippets.addAll(const [
            SnippetRecord(id: 's1', title: '磁盘占用', body: 'df -h'),
            SnippetRecord(
              id: 's2',
              title: 'Follow the application log of the billing service',
              body:
                  'journalctl -u billing-api.service --since "1 hour ago" -f | grep -i error',
            ),
            SnippetRecord(id: 's3', title: 'nginx reload', body: 'nginx -s reload'),
          ]);
    if (terminal != VaultTerminalThemeChoice.atermDark) {
      app.preferences.add(
        VaultPreferenceRecord.terminalTheme(theme: terminal),
      );
    }
    app.localConsoleOpenerForTesting = ({shell, serialPort, baudRate = 115200}) =>
        fixture.consoles(
          shell: shell,
          serialPort: serialPort,
          baudRate: baudRate,
        );
    return fixture = TerminalFixture(app, database);
  }

  /// Opens a connected SSH tab with [sampleOutput] on screen.
  Future<String> connect(
    WidgetTester tester, [
    HostRecord host = dbHost,
    String output = sampleOutput,
  ]) async {
    await tester.runAsync(() => app.openTerminalTab(host));
    connections.last.emit(output);
    return app.activeTerminalTabId!;
  }

  /// Opens a tab whose connection stays pending.
  Future<String> connecting(
    WidgetTester tester, [
    HostRecord host = dbHost,
  ]) async {
    hold = true;
    final before = pending.length;
    app.openTerminalTab(host).ignore();
    for (var i = 0; i < 100 && pending.length == before; i++) {
      await tester.pump(const Duration(milliseconds: 10));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
    }
    hold = false;
    return app.activeTerminalTabId!;
  }

  Widget shell() => AppShell(controller: app);

  Future<void> dispose(WidgetTester tester) async {
    for (final attempt in pending) {
      if (!attempt.isCompleted) {
        attempt.completeError(const SshConnectCancelledException());
      }
    }
    await tester.pumpWidget(const SizedBox.shrink());
    // On Windows the shell runs a local server that passes tabs between
    // windows. Stopping it takes turns of real I/O and of this test's clock.
    for (var i = 0; Platform.isWindows && i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    await tester.runAsync(() => app.disconnectAllTerminalTabs());
    app.dispose();
    await tester.runAsync(() => database.close());
  }
}

String utf8Text(List<int> bytes) => utf8.decode(bytes);
