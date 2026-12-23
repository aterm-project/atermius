import 'dart:async';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/ssh/cloud_ssh.dart';
import 'package:aterm_client/ssh/port_forward_runtime.dart';
import 'package:aterm_client/ssh/ssh_service.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/ui/app_shell.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/session_workspace.dart';
import 'package:aterm_client/web_update/web_app_update_monitor.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter_test/flutter_test.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sodium/sodium_sumo.dart';
import 'package:xterm/xterm.dart';

import 'support/terminal_menu.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final width in [1280.0, 320.0]) {
    testWidgets(
      'cloud handle details stay scoped to their pane at width $width',
      (tester) async {
        await tester.binding.setSurfaceSize(Size(width, 720));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        const vaultId = '11111111-1111-4111-8111-111111111111';
        final sodium = await SodiumSumoInit.init();
        final database = ClientDatabase.forTesting(NativeDatabase.memory());
        final ended = <String>[];
        final app =
            AppController(
                sodium: sodium,
                database: database,
                secureStore: ClientSecureStore(),
              )
              ..api = ApiClient(
                baseUrl: 'https://cloud.example.test',
                client: MockClient((request) async {
                  if (request.method == 'DELETE') {
                    ended.add(request.url.path);
                    return http.Response('{"ended":true}', 200);
                  }
                  if (request.method == 'GET')
                    return http.Response('{"sessions":[]}', 200);
                  return http.Response('{"code":"UNAVAILABLE"}', 503);
                }),
              )
              ..instance = const InstanceInfo(
                instanceId: 'cloud',
                serverSpaceId: 'cloud',
                generation: '1',
                protocolVersion: 1,
                setupRequired: false,
                capabilities: ['cloud_ssh'],
              )
              ..session = const AuthSession(
                accountId: 'account',
                accessToken: 'token',
                expiresIn: 3600,
                refreshToken: 'refresh',
                deviceId: 'device',
                vaults: [],
              )
              ..stage = ClientStage.workspace
              ..activeVault = const VaultDescriptor(
                id: vaultId,
                role: 'owner',
                activeKeyEpoch: '1',
                membershipVersion: '1',
              );
        final window = CloudSshSession.fromJson({
          'session_id': 'window',
          'host_id': 'host',
          'host_name': 'Server',
          'window_name': 'Cloud terminal',
          'state': 'running',
          'attached_devices': 1,
        });
        // The cloud window exists even while the local attachment is unavailable.
        Future<void> rejoin() async {
          await expectLater(
            app.joinCloudSshSession(window),
            throwsA(isA<ApiException>()),
          );
          await tester.pumpAndSettle();
        }

        try {
          await rejoin();
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(),
              home: AnimatedBuilder(
                animation: app,
                builder: (context, _) => AppShell(controller: app),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text('Server Sync · Live SSH session'), findsNothing);
          expect(
            find.byKey(ValueKey('server-sync-end-${app.activeTerminalTabId}')),
            findsNothing,
          );
          final close = find.byTooltip('Close Cloud terminal');
          if (close.evaluate().isEmpty) {
            await openTerminalAction(
              tester,
              'terminal-close-local-${app.activeTerminalTabId}',
            );
          } else {
            await tester.tap(close);
          }
          await tester.pumpAndSettle();
          expect(ended, isEmpty);
          expect(find.byType(AlertDialog), findsNothing);
          expect(app.terminalTabs, isEmpty);

          await rejoin();
          final tab = app.activeTerminalTab!;
          final handle = find.byKey(ValueKey('pane-handle-${tab.id}'));
          final details = find.byKey(ValueKey('server-sync-details-${tab.id}'));
          final end = find.byKey(ValueKey('server-sync-end-${tab.id}'));
          final mouse = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
          );
          await mouse.addPointer(location: const Offset(1, 600));
          await mouse.moveTo(tester.getCenter(handle));
          await tester.pumpAndSettle();
          await mouse.moveTo(tester.getCenter(end));
          await tester.pumpAndSettle();
          expect(details, findsOneWidget);
          await mouse.moveTo(const Offset(1, 600));
          await tester.pumpAndSettle();
          expect(details, findsNothing);
          await mouse.removePointer();
          await tester.tap(handle);
          await tester.pumpAndSettle();
          expect(find.text('Server Sync · Live SSH session'), findsOneWidget);
          expect(details, findsOneWidget);
          final card = find
              .ancestor(of: details, matching: find.byType(Material))
              .first;
          final buttons = find.descendant(
            of: card,
            matching: find.byType(Wrap),
          );
          expect(
            tester.getRect(details).top,
            greaterThanOrEqualTo(tester.getRect(buttons).bottom),
          );
          await tester.tap(handle);
          await tester.pumpAndSettle();
          expect(details, findsNothing);
          // A guest cannot end the session: the actions open without the row.
          tab.cloudGuest = true;
          await tester.tap(handle);
          await tester.pumpAndSettle();
          expect(find.byType(Wrap), findsWidgets);
          expect(details, findsNothing);
          await tester.tap(handle);
          await tester.pumpAndSettle();
          tab.cloudGuest = false;
          await tester.tap(handle);
          await tester.pumpAndSettle();
          await tester.tap(end);
          await tester.pumpAndSettle();
          expect(ended, isEmpty);
          expect(find.text('End SSH session?'), findsOneWidget);
          await tester.tap(find.text('Cancel'));
          await tester.pumpAndSettle();
          expect(ended, isEmpty);
          expect(app.terminalTabs.single.id, tab.id);

          final secondWindow = CloudSshSession.fromJson({
            'session_id': 'window-two',
            'host_id': 'host-two',
            'host_name': 'Second server',
            'window_name': 'Second cloud terminal',
            'state': 'running',
            'attached_devices': 1,
          });
          await expectLater(
            app.joinCloudSshSession(secondWindow),
            throwsA(isA<ApiException>()),
          );
          await tester.pumpAndSettle();
          final secondTab = app.activeTerminalTab!;
          final workspace = tester
              .widget<SessionWorkspaceView>(
                find.byType(SessionWorkspaceView).first,
              )
              .controller;
          workspace.split(tab.id, secondTab.id, SessionSplitEdge.right);
          workspace.activate(secondTab.id);
          app.activateTerminalTab(secondTab.id);
          await tester.pumpAndSettle();
          if (end.evaluate().isEmpty) {
            await tester.tap(handle);
            await tester.pumpAndSettle();
          }
          expect(
            find.byKey(ValueKey('server-sync-details-${secondTab.id}')),
            findsNothing,
          );
          expect(
            find.descendant(
              of: find.byKey(ValueKey('session-pane-${tab.id}')),
              matching: details,
            ),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);
          await tester.tap(end);
          await tester.pumpAndSettle();
          expect(find.text('End SSH session?'), findsOneWidget);
          await tester.tap(find.byKey(const ValueKey('cloud-ssh-end')));
          await tester.pumpAndSettle();
          expect(ended, ['/api/v1/vaults/$vaultId/cloud-ssh/window']);
          expect(app.terminalTabs.single.id, secondTab.id);
          await app.closeTerminalTab(secondTab.id);
          await tester.pumpAndSettle();
          expect(app.terminalTabs, isEmpty);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          app.dispose();
          await database.close();
        }
      },
    );
  }

  testWidgets('terminal tabs expose accessible switching and independent close', (
    tester,
  ) async {
    final sodium = await SodiumSumoInit.init();
    final database = ClientDatabase.forTesting(NativeDatabase.memory());
    final connections = <String, _RecordingConnection>{};
    final identity = DeviceIdentity.create(sodium);
    final app =
        AppController(
            sodium: sodium,
            database: database,
            secureStore: ClientSecureStore(),
            sshConnectorForTesting:
                ({
                  required host,
                  required credential,
                  required verifyHostKey,
                }) async {
                  final connection = _RecordingConnection();
                  connections[host.id] = connection;
                  return connection;
                },
          )
          ..session = AuthSession(
            accountId: 'account-test',
            accessToken: 'access-test',
            expiresIn: 3600,
            refreshToken: 'refresh-test',
            deviceId: identity.deviceId,
            vaults: const [],
          )
          ..identity = identity
          ..stage = ClientStage.workspace
          ..page = WorkspacePage.terminal
          ..activeVault = const VaultDescriptor(
            id: '11111111-1111-4111-8111-111111111111',
            role: 'owner',
            activeKeyEpoch: '1',
            membershipVersion: '1',
          )
          ..credentials.addAll([
            const CredentialRecord(
              id: 'credential-alpha',
              name: 'Alpha credential',
              username: 'tester',
              secret: 'ephemeral-test-secret',
            ),
            const CredentialRecord(
              id: 'credential-beta',
              name: 'Beta credential',
              username: 'tester',
              secret: 'ephemeral-test-secret',
            ),
          ]);
    const alphaHost = HostRecord(
      id: 'host-alpha',
      name: 'Alpha',
      address: 'alpha.example.test',
      username: 'tester',
      credentialId: 'credential-alpha',
    );
    const betaHost = HostRecord(
      id: 'host-beta',
      name: 'Beta',
      address: 'beta.example.test',
      username: 'tester',
      credentialId: 'credential-beta',
    );
    // Forwarding profiles are bound to Hosts saved in the active Vault.
    app.hosts.addAll([alphaHost, betaHost]);
    final semantics = tester.ensureSemantics();
    var shellMounted = false;
    // A newer Web build is waiting: its notice belongs to the Home tab.
    final updates = WebAppUpdateMonitor(
      currentBuildId: 'synthetic-build-a',
      probeBuildId: () async => 'synthetic-build-b',
      reload: () async {},
      checkInterval: const Duration(days: 1),
    );
    await updates.checkNow();
    expect(updates.hasUpdate, isTrue);

    try {
      await app.openTerminalTab(alphaHost);
      final alpha = app.activeTerminalTab!;
      connections['host-alpha']!.emit('\r\nALPHA-OUTPUT\r\n');
      await app.openTerminalTab(betaHost);
      final beta = app.activeTerminalTab!;
      connections['host-beta']!.emit('\r\nBETA-OUTPUT\r\n');

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: AnimatedBuilder(
            animation: app,
            builder: (context, _) =>
                AppShell(controller: app, webAppUpdateMonitor: updates),
          ),
        ),
      );
      shellMounted = true;
      await tester.pump();

      expect(find.byType(TerminalView), findsOneWidget);
      final updateBanner = find.byKey(const ValueKey('web_app_update_banner'));
      expect(updateBanner, findsNothing);
      // No header row repeating the tab's user@host above the terminal; the
      // function menu sits in the pane's white handle actions instead.
      expect(find.text('tester@beta.example.test'), findsNothing);
      expect(terminalMenu, findsNothing);
      await openTerminalMenu(tester);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('terminal-port-forwarding')),
        findsOneWidget,
      );
      await tester.tapAt(const Offset(2, 2));
      await tester.pumpAndSettle();
      expect(
        find.bySemanticsLabel('Beta terminal tab, connected, active'),
        findsOneWidget,
      );
      expect(find.byTooltip('Close Alpha'), findsOneWidget);
      app.showWorkspacePage(WorkspacePage.hosts);
      await tester.pumpAndSettle();
      expect(updateBanner, findsOneWidget);
      await tester.tap(
        find.bySemanticsLabel('Alpha terminal tab, connected, inactive'),
      );
      await tester.pump();
      expect(app.activeTerminalTabId, alpha.id);
      expect(
        find.bySemanticsLabel('Alpha terminal tab, connected, active'),
        findsOneWidget,
      );
      expect(updateBanner, findsNothing);
      expect(
        tester.widget<TerminalView>(find.byType(TerminalView)).terminal,
        same(alpha.terminal),
      );
      expect(_bufferText(alpha), contains('ALPHA-OUTPUT'));
      expect(_bufferText(beta), contains('BETA-OUTPUT'));

      await openTerminalAction(tester, 'terminal-port-forwarding');
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('ssh-port-forwarding-dialog')),
        findsOneWidget,
      );
      expect(
        find.textContaining('browser cannot open the local TCP listeners'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('ssh-forward-add')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('ssh-forward-profile-save')),
        findsOneWidget,
      );
      await tester.enterText(
        find.byKey(const ValueKey('ssh-forward-profile-name')),
        'Unsafe bind',
      );
      await tester.enterText(
        find.byKey(const ValueKey('ssh-forward-bind-address')),
        '0.0.0.0',
      );
      await tester.tap(find.byKey(const ValueKey('ssh-forward-profile-save')));
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Forward listeners must bind to loopback unless network exposure is confirmed',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();

      // Splitting reuses the two authenticated sessions; it does not reconnect.
      await tester.tap(
        find.byKey(ValueKey('workspace-tab-${alpha.id}')),
        buttons: 2,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Split left/right'));
      await tester.pumpAndSettle();
      expect(find.byType(TerminalView), findsNWidgets(2));
      expect(
        tester
            .widgetList<TerminalView>(find.byType(TerminalView))
            .map((view) => view.terminal)
            .toSet(),
        {alpha.terminal, beta.terminal},
      );
      expect(alpha.connection, same(connections['host-alpha']));
      expect(beta.connection, same(connections['host-beta']));
      connections['host-alpha']!.emit('SPLIT-ALPHA-LIVE');
      connections['host-beta']!.emit('SPLIT-BETA-LIVE');
      await tester.pump();
      expect(alpha.terminal.history.join(), contains('SPLIT-ALPHA-LIVE'));
      expect(beta.terminal.history.join(), contains('SPLIT-BETA-LIVE'));
      expect(
        find.byKey(const ValueKey('workspace_status_bar')),
        findsOneWidget,
      );
      expect(find.text('2 SSH'), findsOneWidget);

      await tester.tap(find.byKey(ValueKey('pane-handle-${alpha.id}')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('pane-close-${alpha.id}')));
      await tester.pump();
      expect(app.terminalTabs.map((tab) => tab.id), [beta.id]);
      expect(app.activeTerminalTabId, beta.id);
      expect(find.byType(TerminalView), findsOneWidget);
      expect(
        find.bySemanticsLabel('Alpha terminal tab, connected, active'),
        findsNothing,
      );
      expect(
        find.bySemanticsLabel('Beta terminal tab, connected, active'),
        findsOneWidget,
      );
      expect(
        tester.widget<TerminalView>(find.byType(TerminalView)).terminal,
        same(beta.terminal),
      );
      expect(find.byTooltip('Close Alpha'), findsNothing);

      await connections['host-beta']!.close();
      beta.connection = null;
      beta.state = 'failed';
      beta.errorMessage = 'SSH handshake failed. Check the SSH server and relay connection.';
      app.notifyListeners();
      await tester.pump();
      // A tab that had been connected keeps its terminal under the
      // "Connection lost" card; the welcome pane is for tabs without one.
      expect(find.text('SSH connection failed'), findsNothing);
      expect(find.text('Secure terminal workspace'), findsNothing);
      expect(find.text('Connection lost'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('session_restore_connection')),
        findsOneWidget,
      );
      expect(
        tester.widget<TerminalView>(find.byType(TerminalView)).terminal,
        same(beta.terminal),
      );
      expect(beta.terminal.history.join(), contains('SPLIT-BETA-LIVE'));
    } finally {
      if (shellMounted) await tester.pumpWidget(const SizedBox.shrink());
      semantics.dispose();
      updates.dispose();
      app.dispose();
      await database.close();
    }
  });
}

String _bufferText(TerminalTabSession tab) {
  final lines = tab.terminal.buffer.lines;
  return List.generate(
    lines.length,
    (index) => lines[index].toString(),
  ).join('\n');
}

class _RecordingConnection implements SshConnection {
  final StreamController<String> _output = StreamController<String>.broadcast(
    sync: true,
  );
  void emit(String text) => _output.add(text);

  @override
  late final portForwards = SshPortForwardManager(
    _FakeSshClient(),
    platform: const _UnsupportedPortForwardPlatform(),
  );

  @override
  Stream<String> get output => _output.stream;

  @override
  void input(String text) {}

  @override
  void resize(int columns, int rows) {}

  @override
  Future<void> close() async {
    await portForwards.closeAll();
    if (!_output.isClosed) await _output.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSshClient extends Fake implements SSHClient {}

class _UnsupportedPortForwardPlatform implements SshPortForwardPlatform {
  const _UnsupportedPortForwardPlatform();

  @override
  bool get isSupported => false;

  @override
  String? get unsupportedReason =>
      'This browser cannot open the local TCP listeners required to run port forwarding.';

  @override
  Future<SshPortForwardHandle> start(
    SSHClient client,
    SshPortForwardProfile profile,
  ) => throw UnsupportedError('Unsupported in this Web-like test.');
}
