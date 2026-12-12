import 'package:aterm_client/ssh/scp_transfer_types.dart';

import 'dart:async';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/terminal/live_terminal_window_contract.dart';
import 'package:aterm_client/terminal/moved_tab.dart';
import 'package:aterm_client/platform/window_tab_merge.dart';
import 'package:aterm_client/ui/app_notice.dart';
import 'package:aterm_client/ui/app_shell.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/tab_throw.dart';
import 'package:aterm_client/ui/workspace_tab_bar.dart';
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';
import 'package:xterm/xterm.dart';

import 'support/fake_local_console.dart';
import 'support/l10n_fixture.dart';

// Signed-in workspace: a window started for a tab that was dragged out of
// another Atermius window shows that tab as one of its own. The session stays
// in the window it came from, which this window reaches through the client.

const _vault = '11111111-1111-4111-8111-111111111111';

/// A Host saved in the signed-in Vault of this window.
const _saved = HostRecord(
  id: 'host-alpha',
  name: 'Alpha host',
  address: 'alpha.example.test',
  username: 'tester',
  credentialId: 'credential-moved',
);

/// The window's end of a moved tab, without a socket: records what the
/// workspace does with it. Like the real client, ending it from here
/// ([requestUserClose], [close]) also ends the mirror ([done]), and the other
/// window is asked to end the session only while the mirror is still up.
class _FakeMovedClient extends LiveTerminalWindowClient {
  @override
  WindowTabMergeClient? tabMerge;
  _FakeMovedClient({
    this.hostId,
    this.connected = true,
    this.canOpenFiles = false,
  });

  @override
  String get title => 'web-01';
  @override
  final String? hostId;
  @override
  bool connected;
  @override
  bool historyTruncated = false;
  @override
  bool canOpenFiles;

  final _done = Completer<void>();
  final attached = <Terminal>[];

  /// `attach` and `confirmReady`, in the order they were called.
  final shown = <String>[];

  /// Runs inside [confirmReady], to look at the window at that moment.
  VoidCallback? onConfirmReady;
  int openFilesCalls = 0, closeCalls = 0, userCloseCalls = 0;
  SshTransferProtocol? lastFileProtocol;

  /// [requestUserClose] calls that reached the other window (the mirror was
  /// still up), which is what ends the session there.
  int sessionEndRequests = 0;

  /// The window the tab came from ended the mirror.
  void endMirror() {
    connected = false;
    if (!_done.isCompleted) _done.complete();
  }

  @override
  Future<void> get done => _done.future;
  @override
  void attach(Terminal terminal) {
    shown.add('attach');
    attached.add(terminal);
  }

  @override
  void input(String text) {}
  @override
  void resize(
    int columns,
    int rows, [
    int pixelWidth = 0,
    int pixelHeight = 0,
  ]) {}
  @override
  void confirmReady() {
    shown.add('confirmReady');
    onConfirmReady?.call();
  }

  @override
  void openFiles([SshTransferProtocol protocol = SshTransferProtocol.sftp]) {
    openFilesCalls++;
    lastFileProtocol = protocol;
  }

  @override
  Future<void> close() async {
    closeCalls++;
    endMirror();
  }

  @override
  Future<void> requestUserClose() async {
    userCloseCalls++;
    if (connected) sessionEndRequests++;
    endMirror();
  }
}

void main() {
  useAppLocaleFixture('en');

  WorkspaceTabBar tabBar(WidgetTester tester) =>
      tester.widget<WorkspaceTabBar>(find.byType(WorkspaceTabBar));
  List<WorkspaceTab> sessionTabs(WidgetTester tester) => [
    for (final tab in tabBar(tester).tabs)
      if (!tab.isHome) tab,
  ];

  /// The workspace of a window that was started for [moved], a few frames in:
  /// the tab is taken after the first frame, shown in the next one and
  /// confirmed after that.
  Future<_Fixture> open(WidgetTester tester, MovedTab moved) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    final fixture = await _Fixture.create();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: AppShell(controller: fixture.app, movedTab: moved),
      ),
    );
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    return fixture;
  }

  MovedTab movedTabOf(_FakeMovedClient client) => MovedTab.forTesting(
    workspace: movedTabCloudWorkspace,
    terminal: Future.value(client),
  );

  /// Closing a tab also waits on work outside the test clock. Bounded.
  Future<void> pumpUntil(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await tester.pump(const Duration(milliseconds: 20));
      if (!done()) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
      }
    }
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets(
    'the white handle returns a moved session only on an accepted drop',
    (tester) async {
      const channel = MethodChannel('atermius/window_geometry');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        channel,
        (call) async =>
            call.method == 'tabDropPosition' ? call.arguments : null,
      );
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final drops = <Offset>[];
      final client = _FakeMovedClient();
      client.tabMerge = WindowTabMergeClient((request) {
        final drop = request['action'] == 'drop';
        if (drop) {
          drops.add(
            Offset(
              (request['x'] as int).toDouble(),
              (request['y'] as int).toDouble(),
            ),
          );
        }
        final accepted = drop && drops.length == 2;
        client.tabMerge!.receive({
          'type': 'tab_merge_reply',
          'request': request['request'],
          'accepted': accepted,
        });
        if (accepted) client.endMirror();
      });
      final fixture = await open(tester, movedTabOf(client));
      try {
        final id = sessionTabs(tester).single.id;
        final handle = find.byKey(ValueKey('pane-handle-$id'));
        Future<void> drag(Offset point, {bool cancel = false}) async {
          final mouse = await tester.startGesture(
            tester.getCenter(handle),
            kind: PointerDeviceKind.mouse,
          );
          await mouse.moveBy(const Offset(0, 25));
          await tester.pump();
          await mouse.moveTo(point);
          await tester.pump();
          await (cancel ? mouse.cancel() : mouse.up());
          await tester.pump();
        }

        const outside = Offset(300, -60);
        await drag(outside, cancel: true);
        await drag(const Offset(200, 240));
        expect(drops, isEmpty);
        await drag(outside);
        expect(drops, [outside * tester.view.devicePixelRatio]);
        expect(sessionTabs(tester).single.id, id);
        expect(client.connected, isTrue);
        await drag(outside);
        await pumpUntil(tester, () => sessionTabs(tester).isEmpty);
        expect(drops, hasLength(2));
        expect(client.tabMerge!.merged, isTrue);
        expect(sessionTabs(tester), isEmpty);
        expect(client.sessionEndRequests, 0);
      } finally {
        await fixture.cleanup(tester);
      }
    },
  );

  testWidgets('merging a moved tab preserves the other cloud workspace tabs', (
    tester,
  ) async {
    final client = _FakeMovedClient();
    client.tabMerge = WindowTabMergeClient((request) {
      client.tabMerge!.receive({
        'type': 'tab_merge_reply',
        'request': request['request'],
        'accepted': true,
      });
      client.endMirror();
    });
    final fixture = await open(tester, movedTabOf(client));
    try {
      final moved = sessionTabs(tester).single;
      expect(moved.canMergeBack, isTrue);
      final other = fixture.app.showMovedTerminalTab(_FakeMovedClient());
      await tester.pump();
      tabBar(tester).onMergeBack!(moved.id);
      await pumpUntil(tester, () => sessionTabs(tester).length == 1);
      expect(sessionTabs(tester).single.id, other);
      expect(client.sessionEndRequests, 0);
      expect(tester.takeException(), isNull);
    } finally {
      await fixture.cleanup(tester);
    }
  });

  testWidgets('the tab this window was started for is shown as one of its '
      'tabs, in front, and only then confirmed to the other window', (
    tester,
  ) async {
    final client = _FakeMovedClient();
    // What the tab bar and the page show when the other window is told.
    List<String>? tabsWhenConfirmed;
    String? selectedWhenConfirmed;
    int? terminalsWhenConfirmed;
    client.onConfirmReady = () {
      tabsWhenConfirmed = [for (final tab in sessionTabs(tester)) tab.title];
      selectedWhenConfirmed = tabBar(tester).selectedId;
      terminalsWhenConfirmed = find.byType(TerminalView).evaluate().length;
    };
    final fixture = await open(tester, movedTabOf(client));
    try {
      // One tab, named like the session, in front and connected.
      final moved = sessionTabs(tester).single;
      expect(moved.title, 'web-01');
      expect(moved.isConnected, isTrue);
      expect(tabBar(tester).selectedId, moved.id);
      expect(
        find.descendant(
          of: find.byKey(ValueKey('workspace-tab-${moved.id}')),
          matching: find.text('web-01'),
        ),
        findsOneWidget,
      );

      // The terminal page shows it: the terminal on screen is the tab's own,
      // which the client was attached to.
      expect(fixture.app.page, WorkspacePage.terminal);
      expect(fixture.app.activeTerminalTabId, moved.id);
      final view = find.descendant(
        of: find.byKey(ValueKey('session-pane-${moved.id}')),
        matching: find.byType(TerminalView),
      );
      expect(view, findsOneWidget);
      expect(client.attached, [
        same(tester.widget<TerminalView>(view).terminal),
      ]);

      // Attached once, then confirmed once, and the tab was on screen when
      // the other window was told (it hides its own tab at that moment).
      expect(client.shown, ['attach', 'confirmReady']);
      expect(tabsWhenConfirmed, ['web-01']);
      expect(selectedWhenConfirmed, moved.id);
      expect(terminalsWhenConfirmed, 1);

      // Further frames do not confirm it again, and nothing ended it.
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(client.shown, ['attach', 'confirmReady']);
      expect(client.userCloseCalls, 0);
      expect(client.closeCalls, 0);
      expect(tester.takeException(), isNull);
    } finally {
      await fixture.cleanup(tester);
    }
  });

  testWidgets('a moved tab of a Host saved here is shown as that Host and '
      'cannot be moved out again', (tester) async {
    final client = _FakeMovedClient(hostId: _saved.id);
    final fixture = await open(tester, movedTabOf(client));
    try {
      final moved = sessionTabs(tester).single;
      // Named like the session, shown like the saved Host's other tabs.
      expect(moved.title, 'web-01');
      expect(moved.host, same(_saved));
      expect(moved.host!.id, 'host-alpha');
      expect(moved.canDetach, isFalse);

      // A tab of this window's own, next to it.
      final consoles = FakeConsoleFactory();
      fixture.app.localConsoleOpenerForTesting = consoles.call;
      final ownId = (await tester.runAsync(fixture.app.openLocalShellTab))!;
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      List<String> tabIds() => [for (final tab in sessionTabs(tester)) tab.id];
      expect(tabIds(), unorderedEquals([moved.id, ownId]));

      // Dragged out of the tab bar, the window's own tab starts to leave (no
      // window opens for it in a test); the moved tab does not.
      final detach = tabBar(tester).onDetach!;
      detach(moved.id);
      expect(TabThrow.leaving.value, isNot(contains(moved.id)));
      detach(ownId);
      expect(TabThrow.leaving.value, contains(ownId));
      for (var i = 0; i < 20 && TabThrow.leaving.value.isNotEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(TabThrow.leaving.value, isEmpty);
      expect(tabIds(), unorderedEquals([moved.id, ownId]));
      expect(
        sessionTabs(tester).singleWhere((tab) => tab.id == moved.id).canDetach,
        isFalse,
      );
      expect(client.userCloseCalls, 0);
      expect(client.closeCalls, 0);
      expect(consoles.opened.single.closed, isFalse);
      expect(tester.takeException(), isNull);
    } finally {
      await fixture.cleanup(tester);
    }
  });

  for (final (description, hostId) in [
    ('a Host this Vault does not have', 'host-elsewhere'),
    ('no saved Host', null),
  ]) {
    testWidgets('a moved tab of $description is a tab without a Host', (
      tester,
    ) async {
      final client = _FakeMovedClient(hostId: hostId);
      final fixture = await open(tester, movedTabOf(client));
      try {
        final moved = sessionTabs(tester).single;
        expect(moved.title, 'web-01');
        expect(moved.host, isNull);
        expect(moved.canDetach, isFalse);
        expect(tabBar(tester).selectedId, moved.id);
        expect(client.shown, ['attach', 'confirmReady']);
        expect(tester.takeException(), isNull);
      } finally {
        await fixture.cleanup(tester);
      }
    });
  }

  testWidgets("the tab's close button ends the session in the window it came "
      'from, once, and the tab is gone', (tester) async {
    final client = _FakeMovedClient();
    final fixture = await open(tester, movedTabOf(client));
    try {
      expect(sessionTabs(tester), hasLength(1));
      expect(client.userCloseCalls, 0);

      await tester.tap(find.byTooltip('Close web-01'));
      await pumpUntil(
        tester,
        () => sessionTabs(tester).isEmpty && client.userCloseCalls > 0,
      );

      expect(client.userCloseCalls, 1);
      expect(client.sessionEndRequests, 1);
      expect(client.closeCalls, 0);
      expect(sessionTabs(tester), isEmpty);
      expect(fixture.app.terminalTabs, isEmpty);
      expect(find.byTooltip('Close web-01'), findsNothing);
      expect(find.byType(TerminalView), findsNothing);
      // Home takes the place of the empty session area.
      expect(tabBar(tester).selectedId, 'hosts');
      expect(fixture.app.page, WorkspacePage.hosts);
      expect(tester.takeException(), isNull);
    } finally {
      await fixture.cleanup(tester);
    }
    // Leaving the workspace does not ask again.
    expect(client.userCloseCalls, 1);
  });

  testWidgets("the tab bar's close callback ends the session in the window it "
      'came from, once, and the tab is gone', (tester) async {
    final client = _FakeMovedClient();
    final fixture = await open(tester, movedTabOf(client));
    try {
      final moved = sessionTabs(tester).single;

      tabBar(tester).onClose(moved.id);
      await pumpUntil(
        tester,
        () => sessionTabs(tester).isEmpty && client.userCloseCalls > 0,
      );

      expect(client.userCloseCalls, 1);
      expect(client.sessionEndRequests, 1);
      expect(client.closeCalls, 0);
      expect(sessionTabs(tester), isEmpty);
      expect(fixture.app.terminalTabFor(moved.id), isNull);
      expect(tabBar(tester).selectedId, 'hosts');
      expect(tester.takeException(), isNull);
    } finally {
      await fixture.cleanup(tester);
    }
    expect(client.userCloseCalls, 1);
  });

  testWidgets('the tab leaves the tab bar when the window it came from ends '
      'the mirror', (tester) async {
    final client = _FakeMovedClient();
    final fixture = await open(tester, movedTabOf(client));
    try {
      final moved = sessionTabs(tester).single;
      expect(tabBar(tester).selectedId, moved.id);

      client.endMirror();
      await pumpUntil(tester, () => sessionTabs(tester).isEmpty);

      expect(sessionTabs(tester), isEmpty);
      expect(fixture.app.terminalTabFor(moved.id), isNull);
      expect(fixture.app.terminalTabs, isEmpty);
      expect(find.byTooltip('Close web-01'), findsNothing);
      expect(find.byType(TerminalView), findsNothing);
      expect(tabBar(tester).selectedId, 'hosts');
      expect(fixture.app.page, WorkspacePage.hosts);
      // Nobody here closed it: the other window was not asked to end the
      // session.
      expect(client.sessionEndRequests, 0);
      expect(tester.takeException(), isNull);
    } finally {
      await fixture.cleanup(tester);
    }
    expect(client.sessionEndRequests, 0);
  });

  testWidgets("a moved tab whose session can open files offers them, and they "
      'open in the window it came from', (tester) async {
    final client = _FakeMovedClient(canOpenFiles: true);
    final fixture = await open(tester, movedTabOf(client));
    try {
      final moved = sessionTabs(tester).single;
      expect(moved.canOpenFiles, isTrue);
      expect(client.openFilesCalls, 0);

      tabBar(tester).onSftp!(moved.id);
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      expect(client.openFilesCalls, 1);
      expect(client.lastFileProtocol, SshTransferProtocol.sftp);
      tabBar(tester).onScp!(moved.id);
      await tester.pump();
      expect(client.lastFileProtocol, SshTransferProtocol.scp);
      // No file tab here, and the moved tab stays in front.
      expect(sessionTabs(tester).map((tab) => tab.id), [moved.id]);
      expect(sessionTabs(tester).where((tab) => tab.isFile), isEmpty);
      expect(tabBar(tester).selectedId, moved.id);
      expect(fixture.app.page, WorkspacePage.terminal);
      expect(find.byType(TerminalView), findsOneWidget);
      expect(client.userCloseCalls, 0);
      expect(tester.takeException(), isNull);
    } finally {
      await fixture.cleanup(tester);
    }
  });

  testWidgets('a moved tab whose session cannot open files does not offer '
      'them', (tester) async {
    final client = _FakeMovedClient(canOpenFiles: false);
    final fixture = await open(tester, movedTabOf(client));
    try {
      final moved = sessionTabs(tester).single;
      expect(moved.title, 'web-01');
      expect(moved.canOpenFiles, isFalse);
      expect(client.openFilesCalls, 0);
      expect(tester.takeException(), isNull);
    } finally {
      await fixture.cleanup(tester);
    }
  });

  testWidgets('a tab that cannot be reached leaves the workspace as it is', (
    tester,
  ) async {
    // As MovedTab.start does: nobody listens yet when the connection fails.
    final unreachable = Future<LiveTerminalWindowClient>.error(
      StateError('Terminal window unavailable.'),
    )..ignore();
    final movedTab = MovedTab.forTesting(
      workspace: movedTabCloudWorkspace,
      terminal: unreachable,
    );
    final fixture = await open(tester, movedTab);
    try {
      expect(movedTab.taken, isTrue);
      expect(sessionTabs(tester), isEmpty);
      expect(fixture.app.terminalTabs, isEmpty);
      expect(tabBar(tester).selectedId, 'hosts');
      expect(fixture.app.page, WorkspacePage.hosts);
      expect(find.byType(TerminalView), findsNothing);
      expect(find.byType(AppNoticeCard), findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      await fixture.cleanup(tester);
    }
  });

  testWidgets('a tab whose mirror already ended is not shown', (tester) async {
    final client = _FakeMovedClient(connected: false);
    final movedTab = movedTabOf(client);
    final fixture = await open(tester, movedTab);
    try {
      expect(movedTab.taken, isTrue);
      // Neither attached nor confirmed: the window it came from keeps it.
      expect(client.shown, isEmpty);
      expect(client.userCloseCalls, 0);
      expect(sessionTabs(tester), isEmpty);
      expect(fixture.app.terminalTabs, isEmpty);
      expect(tabBar(tester).selectedId, 'hosts');
      expect(fixture.app.page, WorkspacePage.hosts);
      expect(find.byType(TerminalView), findsNothing);
      expect(find.byType(AppNoticeCard), findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      await fixture.cleanup(tester);
    }
  });
}

/// The signed-in workspace of open_together_cloud_widget_test, unlocked, with
/// one saved Host. Nothing in these tests connects from this window.
class _Fixture {
  _Fixture(this.app, this.database);
  final AppController app;
  final ClientDatabase database;

  static Future<_Fixture> create() async {
    final sodium = await SodiumSumoInit.init();
    final database = ClientDatabase.forTesting(NativeDatabase.memory());
    final identity = DeviceIdentity.create(sodium);
    const vault = VaultDescriptor(
      id: _vault,
      role: 'owner',
      activeKeyEpoch: '1',
      membershipVersion: '1',
    );
    final app =
        AppController(
            sodium: sodium,
            database: database,
            secureStore: ClientSecureStore(),
          )
          ..api = ApiClient(baseUrl: 'https://server.test')
          ..session = AuthSession(
            accountId: 'account-moved',
            accessToken: 'test',
            expiresIn: 3600,
            refreshToken: 'test',
            deviceId: identity.deviceId,
            vaults: const [],
          )
          ..identity = identity
          ..stage = ClientStage.workspace
          ..page = WorkspacePage.hosts
          ..activeVault = vault
          ..vaults.add(vault)
          ..credentials.add(
            const CredentialRecord(
              id: 'credential-moved',
              name: 'Credential',
              username: 'tester',
              secret: 'ephemeral-test-secret',
            ),
          )
          ..hosts.add(_saved);
    return _Fixture(app, database);
  }

  Future<void> cleanup(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() => app.disconnectAllTerminalTabs());
    app.dispose();
    await tester.runAsync(() => database.close());
    await tester.binding.setSurfaceSize(null);
  }
}
