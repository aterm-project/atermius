// Screenshots and automatic findings of the frame around the pages: tab bar,
// sidebar, menus, search palette, saved workspaces, notices; see support.dart.
import 'dart:async';
import 'dart:io';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/domain/workspace_layout.dart';
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/ssh/port_forward_runtime.dart';
import 'package:aterm_client/ssh/ssh_service.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/ssh/ssh_connection_health.dart';
import 'package:aterm_client/ui/app_notice.dart';
import 'package:aterm_client/ui/app_shell.dart';
import 'package:aterm_client/ui/local_shell_menu.dart';
import 'package:aterm_client/console/local_console.dart';
import 'package:aterm_client/ui/workspace_controls.dart';
import 'package:aterm_client/ui/workspace_status_bar.dart';
import 'package:aterm_client/ui/workspace_tab_bar.dart';
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

import 'support.dart';

/// support.dart loads the Simplified Chinese face only under its own names.
Future<void> _loadMoreCjk() async {
  final file = File('/root/.local/share/fonts/NotoSansSC-Regular.otf');
  if (!file.existsSync()) return;
  for (final family in [
    'PingFang SC',
    'Microsoft YaHei UI',
    'Yu Gothic UI',
    'Noto Sans JP',
  ]) {
    final loader = FontLoader(family)
      ..addFont(Future.value(ByteData.sublistView(file.readAsBytesSync())));
    await loader.load();
  }
}

class _Connection implements SshConnection {
  final _output = StreamController<String>.broadcast(sync: true);

  @override
  late final portForwards = SshPortForwardManager(
    _FakeSshClient(),
    platform: const _NoPortForwards(),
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

class _NoPortForwards implements SshPortForwardPlatform {
  const _NoPortForwards();

  @override
  bool get isSupported => false;

  @override
  String? get unsupportedReason => 'No local listeners in this test.';

  @override
  Future<SshPortForwardHandle> start(
    SSHClient client,
    SshPortForwardProfile profile,
  ) => throw UnsupportedError('No local listeners in this test.');
}

const _names = [
  'db-primary',
  'a-very-long-host-name-that-people-really-type.internal.example',
  '网关',
  'build-windows-runner',
  'European customer databases and their read replicas',
];

List<WorkspaceTab> _tabs(int count) => [
  const WorkspaceTab(id: 'hosts', title: 'Home', isHome: true),
  for (var i = 0; i < count; i++)
    WorkspaceTab(
      id: 't$i',
      title: _names[i % _names.length],
      isConnected: i.isEven,
      needsAttention: i == 3,
      isFile: i == 4,
    ),
];

List<WorkspaceAction> _menu() => [
  WorkspaceAction.submenu('workspace_menu_new', 'New', Icons.add_rounded, [
    WorkspaceAction('a', 'SSH host', Icons.terminal, () {}),
    WorkspaceAction('b', 'RDP host', Icons.monitor, () {}),
  ]),
  WorkspaceAction('c', 'New window', Icons.open_in_new, () {}),
];

Future<(AppController, ClientDatabase)> _app({
  WorkspacePage page = WorkspacePage.hosts,
  bool canWrite = true,
  bool seed = true,
  List<String> open = const [],
}) async {
  final (base, database) = await reviewController(
    page: page,
    canWrite: canWrite,
    seed: seed,
  );
  if (open.isEmpty) return (base, database);
  final sodium = await SodiumSumoInit.init();
  final identity = DeviceIdentity.create(sodium);
  final app =
      AppController(
          sodium: sodium,
          database: database,
          secureStore: ClientSecureStore(),
          sshConnectorForTesting:
              ({required host, required credential, required verifyHostKey}) async {
                if (host.id == 'h3') await Completer<Never>().future;
                return _Connection();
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
        ..page = page
        ..activeVault = base.activeVault;
  app.hosts.addAll([
    for (final host in base.hosts) host.copyWith(credentialId: 'c-key'),
  ]);
  app.groups.addAll(base.groups);
  app.credentials.addAll(const [
    CredentialRecord(
      id: 'c-key',
      name: 'Deploy',
      username: 'deploy',
      secret: 'ephemeral-test-secret',
    ),
  ]);
  base.dispose();
  return (app, database);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadUiFonts();
    await _loadMoreCjk();
  });

  Future<void> check(
    WidgetTester tester, {
    required String name,
    required UiVariant variant,
    required Widget Function() home,
    Future<void> Function()? act,
  }) async {
    final found = await reviewUi(
      tester,
      name: name,
      variant: variant,
      home: home,
      act: act,
    );
    expect(found.where((f) => f.startsWith('EXCEPTION')), isEmpty);
  }

  Widget barPage(List<WorkspaceTab> tabs, String selected) => Scaffold(
    body: SafeArea(
      child: Column(
        children: [
          WorkspaceTabBar(
            tabs: tabs,
            selectedId: selected,
            onSelect: (_) {},
            onClose: (_) {},
            onReorder: (_, _) {},
            onSplit: (_, _) {},
            onDuplicate: (_) {},
            onSftp: (_) {},
            onDisconnect: (_) {},
            onProperties: (_) {},
            onSearch: () {},
            onToggleTools: () {},
            homeMenuActions: _menu(),
          ),
          const Expanded(child: ColoredBox(color: Color(0x11888888))),
        ],
      ),
    ),
  );

  for (final variant in uiVariants) {
    for (final (label, count, selected) in [
      ('one', 1, 't0'),
      ('many', 14, 't9'),
    ]) {
      testWidgets('bar_$label ${variant.name}', (tester) async {
        await check(
          tester,
          name: 'bar_$label',
          variant: variant,
          home: () => barPage(_tabs(count), selected),
        );
      });
    }
    testWidgets('bar_tablist ${variant.name}', (tester) async {
      await check(
        tester,
        name: 'bar_tablist',
        variant: variant,
        home: () => barPage(_tabs(8), 't1'),
        act: () async {
          final compact = find.byKey(
            const ValueKey('workspace-tab-list-button'),
          );
          await tester.tap(
            compact.evaluate().isNotEmpty
                ? compact
                : find.byKey(const ValueKey('workspace-more-tabs-button')),
          );
        },
      );
    });
    testWidgets('bar_tabmenu ${variant.name}', (tester) async {
      await check(
        tester,
        name: 'bar_tabmenu',
        variant: variant,
        home: () => barPage(_tabs(3), 't0'),
        act: () async {
          final tab = find.byKey(const ValueKey('workspace-tab-t0'));
          if (tab.evaluate().isEmpty) return;
          await tester.tap(tab, buttons: kSecondaryButton);
        },
      );
    });
    testWidgets('menu ${variant.name}', (tester) async {
      final (app, database) = await _app();
      await check(
        tester,
        name: 'menu',
        variant: variant,
        home: () => AppShell(controller: app),
        act: () async {
          await tester.tap(find.byKey(const ValueKey('workspace_host_menu')));
        },
      );
      app.dispose();
      await database.close();
    });
    testWidgets('submenu ${variant.name}', (tester) async {
      final (app, database) = await _app();
      await check(
        tester,
        name: 'submenu',
        variant: variant,
        home: () => AppShell(controller: app),
        act: () async {
          await tester.tap(find.byKey(const ValueKey('workspace_host_menu')));
          await settleUi(tester);
          await tester.tap(find.byKey(const ValueKey('workspace_menu_new')));
        },
      );
      app.dispose();
      await database.close();
    });
    testWidgets('search ${variant.name}', (tester) async {
      final (app, database) = await _app();
      await check(
        tester,
        name: 'search',
        variant: variant,
        home: () => AppShell(controller: app),
        act: () async {
          await tester.tap(
            find.byKey(const ValueKey('workspace_host_search_button')),
          );
        },
      );
      app.dispose();
      await database.close();
    });
    testWidgets('search_none ${variant.name}', (tester) async {
      final (app, database) = await _app();
      await check(
        tester,
        name: 'search_none',
        variant: variant,
        home: () => AppShell(controller: app),
        act: () async {
          await tester.tap(
            find.byKey(const ValueKey('workspace_host_search_button')),
          );
          await settleUi(tester);
          await tester.enterText(
            find.descendant(
              of: find.byKey(const ValueKey('host_search_palette')),
              matching: find.byType(EditableText),
            ),
            'zzzz',
          );
        },
      );
      app.dispose();
      await database.close();
    });
    if (variant.platform == TargetPlatform.android) {
      testWidgets('search_keyboard ${variant.name}', (tester) async {
        final (app, database) = await _app();
        addTearDown(tester.view.resetViewInsets);
        await check(
          tester,
          name: 'search_keyboard',
          variant: variant,
          home: () => AppShell(controller: app),
          act: () async {
            await tester.tap(
              find.byKey(const ValueKey('workspace_host_search_button')),
            );
            await settleUi(tester);
            tester.view.viewInsets = const FakeViewPadding(bottom: 300);
          },
        );
        app.dispose();
        await database.close();
      });
    }
    testWidgets('sidebar_open ${variant.name}', (tester) async {
      final (app, database) = await _app();
      await check(
        tester,
        name: 'sidebar_open',
        variant: variant,
        home: () => AppShell(controller: app),
        act: () async {
          final toggle = find.byKey(const ValueKey('home_nav_toggle'));
          if (toggle.evaluate().isNotEmpty) await tester.tap(toggle);
        },
      );
      app.dispose();
      await database.close();
    });
    testWidgets('layouts_empty ${variant.name}', (tester) async {
      final (app, database) = await _app(page: WorkspacePage.savedWorkspaces);
      await check(
        tester,
        name: 'layouts_empty',
        variant: variant,
        home: () => AppShell(controller: app),
      );
      app.dispose();
      await database.close();
    });
    testWidgets('layouts ${variant.name}', (tester) async {
      final (app, database) = await _app(page: WorkspacePage.savedWorkspaces);
      app.savedWorkspaces.addAll(_workspaces());
      app.hosts.addAll(_layoutHosts());
      await check(
        tester,
        name: 'layouts',
        variant: variant,
        home: () => AppShell(controller: app),
      );
      app.dispose();
      await database.close();
    });
    testWidgets('layouts_readonly ${variant.name}', (tester) async {
      final (app, database) = await _app(
        page: WorkspacePage.savedWorkspaces,
        canWrite: false,
      );
      app.savedWorkspaces.addAll(_workspaces());
      app.hosts.addAll(_layoutHosts());
      await check(
        tester,
        name: 'layouts_readonly',
        variant: variant,
        home: () => AppShell(controller: app),
      );
      app.dispose();
      await database.close();
    });
    testWidgets('layouts_staged ${variant.name}', (tester) async {
      final (app, database) = await _app(page: WorkspacePage.savedWorkspaces);
      app.savedWorkspaces.addAll(_workspaces());
      app.hosts.addAll(_layoutHosts());
      await check(
        tester,
        name: 'layouts_staged',
        variant: variant,
        home: () => ListenableBuilder(
          listenable: app,
          builder: (_, _) => AppShell(controller: app),
        ),
        act: () async => app.stageWorkspace(app.savedWorkspaces.first.id),
      );
      app.dispose();
      await database.close();
    });
    testWidgets('sessions ${variant.name}', (tester) async {
      final (app, database) = await _app(open: const ['h1', 'h3']);
      await check(
        tester,
        name: 'sessions',
        variant: variant,
        home: () => ListenableBuilder(
          listenable: app,
          builder: (_, _) => AppShell(controller: app),
        ),
        act: () async {
          for (final id in ['h4', 'h1', 'h3']) {
            unawaited(
              app.openTerminalTab(app.hosts.firstWhere((h) => h.id == id)),
            );
            await settleUi(tester);
          }
        },
      );
      app.dispose();
      await database.close();
    });
  }

  const dialogVariants = [0, 1, 3, 4];
  for (final index in dialogVariants) {
    final variant = uiVariants[index];
    for (final (name, tapKey) in [
      ('dialog_split', 'workspace-create-split'),
    ]) {
      testWidgets('$name ${variant.name}', (tester) async {
        final (app, database) = await _app(page: WorkspacePage.savedWorkspaces);
        await check(
          tester,
          name: name,
          variant: variant,
          home: () => AppShell(controller: app),
          act: () async => tester.tap(find.byKey(ValueKey(tapKey))),
        );
        app.dispose();
        await database.close();
      });
    }
    for (final item in ['rename', 'delete']) {
      testWidgets('dialog_layout_$item ${variant.name}', (tester) async {
        final (app, database) = await _app(page: WorkspacePage.savedWorkspaces);
        app.savedWorkspaces.addAll(_workspaces());
      app.hosts.addAll(_layoutHosts());
        await check(
          tester,
          name: 'dialog_layout_$item',
          variant: variant,
          home: () => AppShell(controller: app),
          act: () async {
            final menu = find.descendant(
              of: find.byKey(
                const ValueKey(
                  'saved-workspace-22222222-2222-4222-8222-222222222221',
                ),
              ),
              matching: find.byWidgetPredicate(
                (w) => w is PopupMenuButton<String>,
              ),
            );
            await tester.ensureVisible(menu);
            await settleUi(tester);
            await tester.tap(menu);
            await settleUi(tester);
            await tester.tap(
              find
                  .byWidgetPredicate(
                    (w) => w is PopupMenuItem<String> && w.value == item,
                  )
                  .first,
            );
          },
        );
        app.dispose();
        await database.close();
      });
    }
    testWidgets('dialog_shell_options ${variant.name}', (tester) async {
      await check(
        tester,
        name: 'dialog_shell_options',
        variant: variant,
        home: () => Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showLocalShellOptionsDialog(
                context,
                kinds: LocalShellKind.values,
              ),
              child: const Text('open'),
            ),
          ),
        ),
        act: () async => tester.tap(find.text('open')),
      );
    });
  }

  for (final variant in uiVariants) {
    testWidgets('notices ${variant.name}', (tester) async {
      await check(
        tester,
        name: 'notices',
        variant: variant,
        home: () => Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () {
                  final notices = AppNotices.of(context);
                  notices.show('已保存');
                  notices.show(
                    'The connection to a-very-long-host-name-that-people-'
                    'really-type.internal.example was closed by the server.',
                    tone: AppNoticeTone.error,
                    icon: Icons.error_outline,
                    action: AppNoticeAction(label: 'Retry', onPressed: () {}),
                  );
                  notices.show(
                    'Список хостов обновлён с другого устройства.',
                    tone: AppNoticeTone.warning,
                    icon: Icons.warning_amber_rounded,
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
        act: () async => tester.tap(find.text('open')),
      );
    });
    testWidgets('statusbar ${variant.name}', (tester) async {
      final health = SshConnectionHealth();
      addTearDown(health.dispose);
      await check(
        tester,
        name: 'statusbar',
        variant: variant,
        home: () => Scaffold(
          body: Column(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              for (final (status, detail) in [
                ('SSH 已断开', '个人保险库 · 尚未验证同步 · 0 项待处理'),
                ('SSH отключён', 'Личный сейф · Синхронизация не проверена'),
                (
                  'Connected',
                  'operations-team@2001:db8:85a3::8a2e:370:7334:22022',
                ),
              ])
                WorkspaceStatusBar(
                  status: status,
                  detail: detail,
                  sessionCount: 3,
                  health: status == 'Connected' ? health : null,
                  onProbeHealth: () {},
                ),
            ],
          ),
        ),
      );
    });
  }
}

const _h1 = '33333333-3333-4333-8333-333333333331';
const _h2 = '33333333-3333-4333-8333-333333333332';
const _h3 = '33333333-3333-4333-8333-333333333333';
const _h4 = '33333333-3333-4333-8333-333333333334';
const _h9 = '33333333-3333-4333-8333-333333333339';

List<HostRecord> _layoutHosts() => const [
  HostRecord(id: _h1, name: 'db-primary', address: '10.0.1.21', username: 'root'),
  HostRecord(id: _h2, name: 'build-windows-runner', address: '10.0.3.40', username: 'ops'),
  HostRecord(
    id: _h3,
    name: 'a-very-long-host-name-that-people-really-type.internal.example',
    address: '2001:db8::1',
    username: 'ops',
  ),
  HostRecord(id: _h4, name: '网关', address: '192.0.2.1', username: 'root'),
];

List<WorkspaceRecord> _workspaces() => [
  WorkspaceRecord.fromHostIds(
    id: '22222222-2222-4222-8222-222222222221',
    name: 'Staging layout',
    hostIds: const [_h1, _h2, _h9],
    activeIndex: 1,
  ),
  WorkspaceRecord.fromSplitTree(
    id: '22222222-2222-4222-8222-222222222222',
    name: 'European customer databases, their read replicas and the gateway',
    activePaneId: '77777777-7777-4777-8777-777777777771',
    layoutTree: WorkspaceSplitNode(
      axis: WorkspaceSplitAxis.vertical,
      splitRatioBasisPoints: 6500,
      first: WorkspaceSplitNode(
        axis: WorkspaceSplitAxis.horizontal,
        splitRatioBasisPoints: 4000,
        first: WorkspaceTerminalNode(
          paneId: '77777777-7777-4777-8777-777777777771',
          hostId: _h1,
        ),
        second: WorkspaceTerminalNode(
          paneId: '77777777-7777-4777-8777-777777777772',
          hostId: _h3,
        ),
      ),
      second: WorkspaceTerminalNode(
        paneId: '77777777-7777-4777-8777-777777777773',
        hostId: _h4,
      ),
    ),
  ),
];
