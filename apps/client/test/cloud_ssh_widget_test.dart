import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/domain/connection_source.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/domain/vault_preference.dart';
import 'package:aterm_client/ssh/cloud_ssh.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/terminal/session_preview.dart';
import 'package:aterm_client/platform/server_hosted.dart';
import 'package:aterm_client/ui/cloud_ssh.dart';
import 'package:aterm_client/ui/workspace_tab_bar.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/l10n_fixture.dart';

const _host = HostRecord(id: 'host', name: 'Server', address: 'server.test');

class _App extends Fake implements AppController {
  final actions = <String>[];

  @override
  SessionPreview previewCloudSshSession(CloudSshSession window) =>
      SessionPreview.unavailable();

  @override
  VaultTerminalThemeChoice get terminalTheme =>
      VaultTerminalThemeChoice.atermDark;

  @override
  int get terminalFontSize => 14;
  bool preferCloud = false;
  Completer<bool>? preferenceGate;
  HostRecord savedHost = _host;
  int generation = 0;
  final tab = TerminalTabSession(id: 'tab', host: _host)
    ..cloudSession = CloudSshSession.fromJson({
      'session_id': 'cloud-window',
      'host_id': 'host',
      'host_name': 'Server',
      'window_name': 'Window',
      'state': 'running',
      'attached_devices': 2,
    });
  final ApiClient _api = ApiClient(
    baseUrl: 'https://server.test',
    client: MockClient(
      (request) async => http.Response(
        jsonEncode({
          'sessions': [
            for (final id in ['window-one', 'window-two'])
              {
                'session_id': id,
                'host_id': 'host',
                'host_name': 'Server',
                'window_name': id,
                'state': 'running',
                'attached_devices': 1,
              },
          ],
        }),
        200,
        headers: {'content-type': 'application/json'},
      ),
    ),
  );
  @override
  ({List<CloudSshSession> sessions, List<CloudSshJoinable> joinable})
  homeWindowsOf(String vaultId) => (sessions: const [], joinable: const []);
  @override
  void noteHomeWindows(
    String vaultId, {
    List<CloudSshSession>? sessions,
    List<CloudSshJoinable>? joinable,
  }) {}
  @override
  ApiClient get api => _api;
  @override
  List<HostRecord> get hosts => [savedHost];
  @override
  int get vaultSelectionGeneration => generation;
  @override
  Future<void> joinCloudSshSession(CloudSshSession session) async {
    actions.add('join:${session.id}');
  }

  @override
  bool get cloudSshAvailable => true;
  @override
  bool canStartCloudSsh(HostRecord host) => host.protocol == HostProtocol.ssh;
  @override
  Future<bool> prefersCloudSsh() async =>
      await preferenceGate?.future ?? preferCloud;
  @override
  Future<void> setPrefersCloudSsh(bool enabled) async => preferCloud = enabled;
  @override
  bool get workspaceLocked => false;
  @override
  String get currentVaultId => 'vault';
  @override
  AuthSession get session => const AuthSession(
    accountId: 'account',
    accessToken: 'test',
    expiresIn: 3600,
    refreshToken: 'test',
    deviceId: 'device',
    vaults: [],
  );
  @override
  TerminalTabSession? terminalTabFor(String? id) => id == 'tab' ? tab : null;
  @override
  Future<void> closeTerminalTab(String id) async {
    actions.add('detach:$id');
  }

  @override
  Future<void> endCloudSshTab(String id) async {
    actions.add('end:$id');
  }

  @override
  Future<void> openCloudSshTab(HostRecord host, {bool activate = true}) async {
    actions.add('cloud:${host.id}');
  }

  @override
  Future<void> openServerSyncTab(
    HostRecord host, {
    String? resumeSessionId,
    void Function(String)? onTabOpened,
    bool activate = true,
  }) async {
    actions.add('cloud:${host.id}');
  }

  @override
  Future<void> openTerminalTab(
    HostRecord host, {
    void Function(String)? onTabOpened,
    bool userStarted = true,
    bool activate = true,
    HostConnectionSource? sourceOverride,
    bool remoteSpawn = true,
  }) async {
    actions.add('dispatch:${host.id}');
  }
}

void main() {
  useAppLocaleFixture('en');
  Future<void> mount(WidgetTester tester, void Function(BuildContext) action) =>
      tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => action(context),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
  testWidgets('ending a cloud window requires explicit confirmation', (
    tester,
  ) async {
    final app = _App();
    await mount(tester, (context) {
      confirmEndCloudSshTab(context, app, 'tab');
    });
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(app.actions, isEmpty);
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('cloud-ssh-end')));
    await tester.pumpAndSettle();
    expect(app.actions, ['end:tab']);
  });
  for (final cloud in [true, false]) {
    testWidgets('an unset SSH host follows the account default cloud=$cloud', (
      tester,
    ) async {
      final app = _App()..preferCloud = cloud;
      await mount(tester, (context) {
        connectHostWithSource(context, app, _host);
      });
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      // No first-choice dialog any more: the source is the editor's field.
      expect(find.byType(AlertDialog), findsNothing);
      expect(app.savedHost.connectionSource, isNull);
      expect(app.actions, [cloud ? 'cloud:host' : 'dispatch:host']);
    });
  }

  for (final source in [
    HostConnectionSource.local,
    HostConnectionSource.server,
    HostConnectionSource.device('0f8fad5b-d9cb-469f-a165-70867728950e'),
  ]) {
    testWidgets('a saved $source always goes through the single dispatch', (
      tester,
    ) async {
      // "Server Sync by default" never applies to a Host with a source:
      // Server is the dispatch's (with its acknowledgement), a device never
      // maps to the cloud.
      final app = _App()
        ..preferCloud = true
        ..savedHost = HostConnectionSource.write(_host, source);
      await mount(
        tester,
        (context) => connectHostWithSource(context, app, _host),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(app.actions, ['dispatch:host']);
      expect(find.byType(AlertDialog), findsNothing);
    });
  }

  testWidgets('changing workspace while the default is read drops the connect', (
    tester,
  ) async {
    final gate = Completer<bool>();
    final app = _App()..preferenceGate = gate;
    await mount(
      tester,
      (context) => connectHostWithSource(context, app, _host),
    );
    await tester.tap(find.text('Open'));
    await tester.pump();
    app.generation++;
    gate.complete(true);
    await tester.pumpAndSettle();
    expect(app.actions, isEmpty);
  });

  testWidgets('hosted Web SSH goes through the dispatch without a dialog', (
    tester,
  ) async {
    debugServerHostedOverride = true;
    addTearDown(() => debugServerHostedOverride = null);
    final app = _App();
    await mount(tester, (context) {
      connectHostWithSource(context, app, _host);
    });
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    // AppController.openTerminalTab opens Server Sync for Web (§13.3).
    expect(app.actions, ['dispatch:host']);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('connection preference starts supported hosts in the cloud', (
    tester,
  ) async {
    final app = _App();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: CloudSshConnectionSetting(app: app)),
      ),
    );
    await tester.pumpAndSettle();
    final setting = find.byKey(const ValueKey('cloud-ssh-default-switch'));
    expect(tester.widget<SwitchListTile>(setting).value, isFalse);
    await tester.tap(setting);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(setting).value, isTrue);

    await mount(tester, (context) {
      connectHostWithSource(context, app, _host);
    });
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(app.actions, ['cloud:host']);
    expect(find.byType(AlertDialog), findsNothing);

    await mount(tester, (context) {
      connectHostWithSource(
        context,
        app,
        const HostRecord(
          id: 'telnet',
          name: 'Telnet server',
          address: 'server.test',
          protocol: HostProtocol.telnet,
        ),
      );
    });
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(app.actions, ['cloud:host', 'dispatch:telnet']);
  });

  test('cloud default is persisted for a single server and account', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final store = ClientSecureStore();
    const server = 'https://server.test';
    expect(await store.prefersCloudSsh(server, 'alice'), isFalse);
    await store.setPrefersCloudSsh(server, 'alice', true);
    expect(await ClientSecureStore().prefersCloudSsh(server, 'alice'), isTrue);
    expect(await store.prefersCloudSsh(server, 'bob'), isFalse);
    expect(await store.prefersCloudSsh('$server/tenant', 'alice'), isFalse);
    await store.setPrefersCloudSsh(server, 'alice', false);
    expect(await store.prefersCloudSsh(server, 'alice'), isFalse);
  });

  testWidgets('tab close and the cloud context action call separate handlers', (
    tester,
  ) async {
    final app = _App();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WorkspaceTabBar(
            tabs: const [
              WorkspaceTab(id: 'home', title: 'Hosts', isHome: true),
              WorkspaceTab(
                id: 'tab',
                title: 'Server',
                host: _host,
                canEndCloudSsh: true,
                isCloud: true,
              ),
            ],
            selectedId: 'tab',
            onSelect: (_) {},
            onClose: app.closeTerminalTab,
            onEndCloudSsh: app.endCloudSshTab,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final tab = find.byKey(const ValueKey('workspace-tab-tab'));
    expect(
      find.descendant(
        of: tab,
        matching: find.byKey(const ValueKey('host-cloud-badge-host')),
      ),
      findsOneWidget,
    );
    await tester.tap(
      find.descendant(of: tab, matching: find.byType(IconButton)),
    );
    await tester.pumpAndSettle();
    expect(app.actions, ['detach:tab']);

    final click = await tester.startGesture(
      tester.getCenter(tab),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await click.up();
    await tester.pumpAndSettle();
    expect(find.text('Close this view'), findsOneWidget);
    await tester.tap(find.text('End SSH'));
    await tester.pumpAndSettle();
    expect(app.actions, ['detach:tab', 'end:tab']);
  });
  testWidgets(
    'Home groups cloud windows by host and selects the requested window',
    (tester) async {
      final app = _App();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CloudSshHostList(
              app: app,
              builder: (context, sessions) => TextButton(
                onPressed: sessions.isEmpty
                    ? null
                    : () => openRunningCloudSshHost(
                        context,
                        app,
                        _host,
                        sessions,
                      ),
                child: const Text('Server'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Server'), findsOneWidget);
      expect(find.byKey(const ValueKey('cloud-ssh-running')), findsNothing);
      await tester.tap(find.text('Server'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('cloud-ssh-window-window-one')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('cloud-ssh-window-window-two')),
      );
      await tester.pumpAndSettle();
      expect(app.actions, ['join:window-two']);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
