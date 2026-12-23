// The product pictures of the website, drawn from the client's real pages.
// Run with site/scripts/shots.sh; skipped without ATERMIUS_SITE_SHOTS_DIR.
import 'dart:async';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/platform/server_hosted.dart';
import 'package:aterm_client/ui/app_notice.dart';
import 'package:aterm_client/ui/auth_flow.dart';
import 'package:aterm_client/ui/host_editor_panel.dart';
import 'package:aterm_client/ui/session_workspace.dart';
import 'package:aterm_client/ui/settings_scaffold.dart';
import 'package:aterm_client/ui/terminal_palette_picker.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/settings_navigation.dart';
import '../ui_review/support.dart' show settleUi;
import 'data.dart';
import 'harness.dart';
import 'journal.dart';
import 'transcripts.dart';

/// One picture of a page of the signed-in workspace.
void _page(
  String name,
  WorkspacePage page, {
  Size size = desktopSize,
  Future<void> Function(WidgetTester tester, Workspace workspace)? setup,
  Future<void> Function(WidgetTester tester, Workspace workspace)? act,
}) => testWidgets(name, (tester) async {
  late Workspace workspace;
  await tester.runAsync(() async => workspace = await Workspace.create());
  workspace.app.page = page;
  await setup?.call(tester, workspace);
  await takeShot(
    tester,
    name: name,
    size: size,
    home: workspace.shell,
    act: () async {
      await act?.call(tester, workspace);
      await settleUi(tester);
      await _dismissNotices(tester);
    },
  );
  await workspace.dispose(tester);
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  if (shotsDir == null || shotsDir!.isEmpty) {
    test('website pictures', () {}, skip: 'ATERMIUS_SITE_SHOTS_DIR is not set');
    return;
  }
  setUpAll(loadShotFonts);

  _page(
    'home',
    WorkspacePage.hosts,
    // The search field takes the focus on a desktop; no caret in the picture.
    act: (tester, _) async => FocusManager.instance.primaryFocus?.unfocus(),
  );

  _page(
    'mobile-home',
    WorkspacePage.hosts,
    size: phoneSize,
    setup: (tester, workspace) async {
      await workspace.connect(tester, host('edge-fra-01'));
      workspace.app.page = WorkspacePage.hosts;
    },
    act: (tester, _) async => FocusManager.instance.primaryFocus?.unfocus(),
  );

  _page(
    'quick-connect',
    WorkspacePage.hosts,
    act: (tester, _) async {
      await tester.tap(
        find.byKey(const ValueKey('workspace_host_search_button')),
      );
      await settleUi(tester);
      await tester.enterText(
        find.byKey(const ValueKey('cloud_host_search')),
        'edge',
      );
    },
  );

  _page(
    'terminal',
    WorkspacePage.hosts,
    setup: (tester, workspace) =>
        workspace.connect(tester, host('edge-fra-01')),
    // Longer than the screen a tab starts with: printed once the view has
    // given the terminal its size.
    act: (tester, workspace) =>
        workspace.print(tester, terminalSession('edge-fra-01')),
  );

  testWidgets('split', (tester) async {
    late Workspace workspace;
    await tester.runAsync(() async => workspace = await Workspace.create());
    final ids = <String>[
      for (final (name, output) in [
        ('edge-ams-02', '${deployOutput('edge-ams-02')}${prompt('edge-ams-02')}'),
        ('edge-sgp-03', '${statusOutput('edge-sgp-03')}${prompt('edge-sgp-03')}'),
        ('edge-fra-01', logOutput('edge-fra-01')),
        ('vpn-gateway', folderOutput('vpn-gateway')),
      ])
        await workspace.connect(tester, host(name), output),
    ];
    await takeShot(
      tester,
      name: 'split',
      home: workspace.shell,
      act: () async {
        final layout = tester
            .widget<SessionWorkspaceView>(find.byType(SessionWorkspaceView))
            .controller;
        layout.activate(ids[0]);
        layout.split(ids[1], ids[0], SessionSplitEdge.right);
        layout.split(ids[2], ids[0], SessionSplitEdge.bottom);
        layout.split(ids[3], ids[1], SessionSplitEdge.bottom);
        await settleUi(tester);
        layout.activate(ids[0]);
        await _dismissNotices(tester);
      },
    );
    await workspace.dispose(tester);
  });

  _page(
    'files',
    WorkspacePage.sftp,
    // The page lists the hosts; a click on one asks SFTP or SCP.
    act: (tester, workspace) async {
      await tester.tap(
        find.byKey(ValueKey('host_connect_${host('edge-fra-01').id}')),
      );
      await settleUi(tester);
      await tester.tap(find.byKey(const ValueKey('files-open-sftp')));
      await settleUi(tester);
      await tester.tap(find.byKey(const ValueKey('remote_file_path_display')));
      await settleUi(tester);
      await tester.enterText(
        find.byKey(const ValueKey('remote_file_path_input')),
        '/home/deploy',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settleUi(tester);
      FocusManager.instance.primaryFocus?.unfocus();
    },
  );

  _page(
    'jump-host',
    WorkspacePage.hosts,
    setup: (tester, workspace) async {
      workspace.app.hosts.add(legacyDb);
      workspace.refuse = StateError(
        'SocketException: Connection timed out, address = 10.88.40.7',
      );
      await tester.runAsync(
        () => workspace.app.openTerminalTab(legacyDb).catchError((Object _) {}),
      );
    },
    act: (tester, _) async {
      await tester.tap(
        find.byKey(const ValueKey('connect_progress_temporary_jump')),
      );
      await settleUi(tester);
      FocusManager.instance.primaryFocus?.unfocus();
    },
  );

  _page(
    'desktop-setup',
    WorkspacePage.hosts,
    act: (tester, workspace) async {
      unawaited(
        showHostEditorPanel(
          tester.element(find.byKey(const ValueKey('cloud_home_add'))),
          initialDraft: const HostRecord(
            id: 'new',
            name: 'win-analytics',
            address: '10.88.20.42',
            protocol: HostProtocol.rdp,
            username: 'Administrator',
            jumpHostId: 'edge-fra-01',
            tags: ['reporting'],
          ),
          groups: workspace.app.groups,
          hosts: workspace.app.hosts,
        ),
      );
      await settleUi(tester);
      FocusManager.instance.primaryFocus?.unfocus();
    },
  );

  _page('keychain', WorkspacePage.credentials);
  _page('snippets', WorkspacePage.snippets);

  _page(
    'session-logs',
    WorkspacePage.logs,
    setup: (tester, workspace) async => tester.runAsync(
      () async => workspace.app.journal = await shotJournal(),
    ),
  );

  _page(
    'forwarding',
    WorkspacePage.hosts,
    setup: (tester, workspace) async {
      for (final name in ['db-primary', 'monitoring']) {
        await workspace.connect(tester, host(name));
        final forwards = workspace.connections.last.portForwards;
        for (final profile in host(name).portForwardProfiles) {
          await tester.runAsync(() => forwards.start(profile));
        }
      }
      workspace.app.page = WorkspacePage.forwarding;
    },
  );

  _page(
    'settings-theme',
    WorkspacePage.settings,
    act: (tester, _) async {
      SettingsScaffold.requestSection('terminal');
      await settleUi(tester);
      await Scrollable.ensureVisible(
        tester.element(find.byType(TerminalPaletteGallery)),
      );
    },
  );

  _page(
    'sync',
    WorkspacePage.settings,
    act: (tester, _) async {
      SettingsScaffold.requestSection('sync');
      await settleUi(tester);
    },
  );

  _page(
    'admin',
    WorkspacePage.admin,
    act: (tester, _) async {
      await openSettingsCategory(tester, 'users', ifAvailable: true);
      await settleUi(tester);
    },
  );

  testWidgets('signin', (tester) async {
    late Workspace workspace;
    await tester.runAsync(() async => workspace = await Workspace.create());
    final app = workspace.app
      ..stage = ClientStage.register
      ..session = null
      ..account = null
      ..instance = const InstanceInfo(
        instanceId: 'i',
        serverSpaceId: 's',
        generation: '1',
        protocolVersion: 1,
        setupRequired: true,
        capabilities: [],
      );
    debugServerHostedOverride = true;
    debugServerHostedBase = Uri.parse('https://terminal.atermius.example/');
    addTearDown(() {
      debugServerHostedOverride = null;
      debugServerHostedBase = null;
    });
    await takeShot(
      tester,
      name: 'signin',
      home: () => AuthFlow(controller: app, webForTesting: true),
      act: () async => FocusManager.instance.primaryFocus?.unfocus(),
    );
    await workspace.dispose(tester);
  });
}

/// The "connected" notices: their timer does not run on the test's clock.
Future<void> _dismissNotices(WidgetTester tester) async {
  while (find.byType(AppNoticeCard).evaluate().isNotEmpty) {
    await tester.tap(find.byType(AppNoticeCard).first);
    await settleUi(tester);
  }
}
