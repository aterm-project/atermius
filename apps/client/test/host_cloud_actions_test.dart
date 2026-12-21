import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/domain/connection_source.dart';
import 'package:aterm_client/domain/host_sort.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/terminal/session_preview.dart';
import 'package:aterm_client/ui/app_shell.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/connection_source_field.dart';
import 'package:aterm_client/ui/host_editor_panel.dart';
import 'package:aterm_client/ui/ios_native/ios_form.dart';
import 'package:aterm_client/ui/ios_native/ios_mode.dart';
import 'package:aterm_client/ssh/cloud_ssh.dart';
import 'package:aterm_client/ui/workspace_controls.dart';
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _host = HostRecord(
  id: 'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
  name: 'Saved SSH host',
  address: 'host.test',
  username: 'root',
  login: HostLogin(kind: AuthKind.password, password: 'fixture'),
);

class _Controller extends AppController {
  _Controller({
    required super.sodium,
    required super.database,
    required super.secureStore,
  });
  final connections = <HostRecord>[];
  HostRecord? saved;
  bool cloudEnabled = true;
  bool runningCloudAvailable = false;
  bool windowRunning = true;
  final joined = <String>[];
  @override
  bool get cloudSshAvailable => runningCloudAvailable;
  @override
  Future<void> setHostConnectionSource(
    HostRecord host,
    HostConnectionSource? source,
  ) => saveHostFromEditor(
    original: host,
    edited: HostConnectionSource.write(host, source),
  );
  @override
  bool serverSourceAvailable(HostProtocol protocol) =>
      cloudEnabled && protocol == HostProtocol.ssh;
  @override
  Future<void> joinCloudSshSession(CloudSshSession session) async {
    joined.add(session.id);
  }

  final previewed = <String>[];
  @override
  SessionPreview previewCloudSshSession(CloudSshSession window) {
    previewed.add(window.id);
    return SessionPreview.unavailable();
  }

  @override
  bool canStartCloudSsh(HostRecord host) =>
      cloudEnabled && host.protocol == HostProtocol.ssh;

  @override
  Future<void> openServerSyncTab(
    HostRecord host, {
    String? resumeSessionId,
    void Function(String)? onTabOpened,
    bool activate = true,
  }) async {
    connections.add(host);
  }

  @override
  Future<void> saveHostFromEditor({
    required HostRecord original,
    required HostRecord edited,
  }) async {
    saved = edited;
    hosts
      ..removeWhere((host) => host.id == original.id)
      ..add(edited);
  }
}

void main() {
  Future<_Controller> mount(
    WidgetTester tester, {
    bool runningCloud = false,
    bool cloudSetting = false,
  }) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final db = ClientDatabase.forTesting(NativeDatabase.memory());
    final app =
        _Controller(
            sodium: await SodiumSumoInit.init(),
            database: db,
            secureStore: ClientSecureStore(),
          )
          ..stage = ClientStage.workspace
          ..page = WorkspacePage.hosts
          ..activeVault = const VaultDescriptor(
            id: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
            role: 'owner',
            activeKeyEpoch: '1',
            membershipVersion: '1',
          );
    app.hosts.add(_host);
    if (runningCloud || cloudSetting) {
      app.runningCloudAvailable = true;
      if (runningCloud) {
        app.hosts.add(
          const HostRecord(
            id: 'direct',
            name: 'Alpha direct',
            address: 'direct.test',
          ),
        );
      }
      app.api = ApiClient(
        baseUrl: 'https://server.test',
        client: MockClient(
          (request) async => http.Response(
            jsonEncode({
              'sessions': [
                if (runningCloud && app.windowRunning)
                  {
                    'session_id': 'running-window',
                    'host_id': _host.id,
                    'host_name': _host.name,
                    'window_name': 'Window',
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
    }
    addTearDown(() async {
      app.dispose();
      await db.close();
    });
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizationSetup.delegates,
        supportedLocales: AppLocalizationSetup.locales,
        theme: buildAppTheme(),
        home: AppShell(controller: app),
      ),
    );
    await tester.pumpAndSettle();
    return app;
  }

  Finder card() => find.byKey(
    const ValueKey('host_connect_cccccccc-cccc-4ccc-8ccc-cccccccccccc'),
  );

  for (final trigger in ['right click', 'long press', 'more']) {
    testWidgets('$trigger offers explicit cloud connection', (tester) async {
      final app = await mount(tester);
      switch (trigger) {
        case 'right click':
          await tester.tap(card(), buttons: kSecondaryMouseButton);
        case 'long press':
          await tester.longPress(card());
        case 'more':
          await tester.tap(
            find
                .descendant(
                  of: card(),
                  matching: find.byType(WorkspaceOverflowMenu),
                )
                .first,
          );
      }
      await tester.pumpAndSettle();
      await tester.tap(find.text('Connect via cloud'));
      await tester.pumpAndSettle();
      expect(app.connections.single.id, _host.id);
      // The explicit action keeps the remembered origin: Server from now on.
      expect(app.saved?.connectionSource, HostConnectionSource.server);
      expect(app.saved?.prefersCloudSsh, isTrue);
      expect(find.byKey(const ValueKey('ssh-connect-device')), findsNothing);
      expect(find.byKey(const ValueKey('ssh-connect-cloud')), findsNothing);
    });
  }

  testWidgets('editor saves the Server source without starting a connection', (
    tester,
  ) async {
    final app = await mount(tester, cloudSetting: true);
    await tester.tap(card(), buttons: kSecondaryMouseButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    expect(find.byType(HostEditorPanel), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('host_editor_name')),
      'Updated SSH host',
    );
    final field = find.byKey(const ValueKey('host_editor_connection_source'));
    await tester.ensureVisible(field);
    await tester.tap(field);
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('connection_source_item_server')).last,
    );
    await tester.pumpAndSettle();
    expect(app.saved, isNull);
    expect(app.connections, isEmpty);
    await tester.tap(find.byKey(const ValueKey('host_editor_save')));
    await tester.pumpAndSettle();
    expect(app.saved?.name, 'Updated SSH host');
    expect(app.saved?.connectionSource, HostConnectionSource.server);
    expect(app.saved?.prefersCloudSsh, isTrue);
    expect(app.connections, isEmpty);
    expect(find.byType(HostEditorPanel), findsNothing);
  });

  testWidgets('cloud windows use ordinary cards, rank first and reattach', (
    tester,
  ) async {
    final sort = HostSortController()..select(HostSortOrder.nameAscending);
    HostSortController.debugInstance = sort;
    addTearDown(() {
      HostSortController.debugInstance = null;
      sort.dispose();
    });
    final app = await mount(tester, runningCloud: true);
    final direct = find.byKey(const ValueKey('host_connect_direct'));
    expect(
      tester.getTopLeft(card()).dy,
      lessThanOrEqualTo(tester.getTopLeft(direct).dy),
    );
    expect(
      tester.getTopLeft(card()).dx,
      lessThan(tester.getTopLeft(direct).dx),
    );
    final cloudCard = tester.widget<Card>(
      find.ancestor(of: card(), matching: find.byType(Card)).first,
    );
    final directCard = tester.widget<Card>(
      find.ancestor(of: direct, matching: find.byType(Card)).first,
    );
    expect(cloudCard.color, isNotNull);
    expect(cloudCard.color, isNot(directCard.color));
    expect(
      find.byKey(ValueKey('host-cloud-badge-${_host.id}')),
      findsOneWidget,
    );
    expect(find.text('Cloud running servers'), findsNothing);
    // One running window is not re-entered at once: the chooser offers it
    // with its thumbnail, and a new session first.
    await tester.tap(card());
    await tester.pumpAndSettle();
    expect(app.joined, isEmpty);
    expect(app.previewed, ['running-window']);
    expect(find.byKey(const ValueKey('host-window-new')), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('cloud-ssh-window-running-window')),
    );
    await tester.pumpAndSettle();
    expect(app.joined, ['running-window']);
    expect(app.connections, isEmpty);
    app.windowRunning = false;
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.byKey(ValueKey('host-cloud-badge-${_host.id}')), findsNothing);
    expect(
      tester
          .widget<Card>(
            find.ancestor(of: card(), matching: find.byType(Card)).first,
          )
          .color,
      directCard.color,
    );
    expect(
      tester.getTopLeft(direct).dx,
      lessThan(tester.getTopLeft(card()).dx),
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final viaCloud in [true, false]) {
    testWidgets('iPhone editor saves connection mode viaCloud=$viaCloud', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      HostRecord? result;
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizationSetup.delegates,
          supportedLocales: AppLocalizationSetup.locales,
          theme: ThemeData(platform: TargetPlatform.iOS),
          home: IosNativeScope(
            enabled: true,
            child: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () async {
                    result = await showHostEditorPanel(
                      context,
                      existing:
                          result ?? _host.copyWithCloudSshPreference(!viaCloud),
                      groups: [],
                      hosts: [_host],
                      connectionSources: ConnectionSourceOptions(
                        serverAvailable: (_) => true,
                      ),
                    );
                  },
                  child: const Text('Open editor'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open editor'));
      await tester.pumpAndSettle();
      final option = find.byKey(const ValueKey('host_editor_connection_source'));
      String shown() => tester.widget<IosPickerRow<String>>(
        find.ancestor(of: option, matching: find.byType(IosPickerRow<String>)),
      ).value!;
      expect(shown(), viaCloud ? 'local' : 'server');
      await tester.ensureVisible(option);
      await tester.tap(option);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(ValueKey('ios_selection_${viaCloud ? 'server' : 'local'}')),
      );
      await tester.pumpAndSettle();
      expect(shown(), viaCloud ? 'server' : 'local');
      final action = find.byKey(const ValueKey('host_editor_save'));
      await tester.ensureVisible(action);
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(result?.id, _host.id);
      expect(result?.prefersCloudSsh, viaCloud);
      expect(find.byType(HostEditorPanel), findsNothing);
      await tester.tap(find.text('Open editor'));
      await tester.pumpAndSettle();
      expect(shown(), viaCloud ? 'server' : 'local');
      expect(
        find.byKey(const ValueKey('host_editor_connect_cloud')),
        findsNothing,
      );
    });
  }

  testWidgets('cloud action is hidden when this workspace cannot use it', (
    tester,
  ) async {
    final app = await mount(tester);
    app.cloudEnabled = false;
    app.showWorkspacePage(WorkspacePage.hosts);
    await tester.pumpAndSettle();
    await tester.longPress(card());
    await tester.pumpAndSettle();
    expect(find.text('Connect via cloud'), findsNothing);
    expect(find.text('Edit'), findsOneWidget);
  });
}
