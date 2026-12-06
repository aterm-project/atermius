import 'package:aterm_client/ssh/scp_transfer_types.dart';

import 'dart:async';
import 'dart:io';

import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/platform/native_coordination.dart';
import 'package:aterm_client/storage/database_quarantine.dart';
import 'package:aterm_client/storage/local_profile_catalog.dart';
import 'package:aterm_client/storage/local_profile_service.dart';
import 'package:aterm_client/storage/local_vault_database.dart';
import 'package:aterm_client/terminal/live_terminal_window_contract.dart';
import 'package:aterm_client/terminal/moved_tab.dart';
import 'package:aterm_client/platform/window_tab_merge.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/local_profile_flow.dart';
import 'package:aterm_client/ui/tab_throw.dart';
import 'package:aterm_client/ui/workspace_controls.dart';
import 'package:aterm_client/ui/workspace_tab_bar.dart';
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';
import 'package:xterm/xterm.dart';

import 'support/fake_local_console.dart';
import 'support/l10n_fixture.dart';

const _password = 'correct horse battery staple';

/// The window's end of a moved tab, without a socket: records what the
/// workspace does with it. Like the real client, ending it from here
/// ([requestUserClose], [close]) also ends the mirror ([done]).
class _FakeMovedClient extends LiveTerminalWindowClient {
  @override
  WindowTabMergeClient? tabMerge;
  _FakeMovedClient({this.replay = ''});

  @override
  String get title => 'web-01';

  /// What the session printed before the tab was moved.
  final String replay;
  @override
  String? get hostId => null;
  @override
  bool connected = true;
  @override
  bool historyTruncated = false;
  @override
  bool canOpenFiles = false;

  final _done = Completer<void>();
  final attached = <Terminal>[];

  /// `attach` and `confirmReady`, in the order they were called.
  final shown = <String>[];
  final inputs = <String>[];
  final resizes = <(int, int)>[];
  int closeCalls = 0, userCloseCalls = 0;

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
    if (replay.isNotEmpty) terminal.write(replay);
  }

  @override
  void input(String text) => inputs.add(text);
  @override
  void resize(
    int columns,
    int rows, [
    int pixelWidth = 0,
    int pixelHeight = 0,
  ]) => resizes.add((columns, rows));
  @override
  void confirmReady() => shown.add('confirmReady');
  @override
  void openFiles([SshTransferProtocol protocol = SshTransferProtocol.sftp]) {}
  @override
  Future<void> close() async {
    closeCalls++;
    endMirror();
  }

  @override
  Future<void> requestUserClose() async {
    userCloseCalls++;
    endMirror();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useAppLocaleFixture('en');

  // The harness of local_shell_local_profile_widget_test: a local profile on
  // disk that the flow unlocks, here in a window started for a moved tab.
  late Directory directory;
  late LocalProfileCatalog catalog;
  late LocalProfileService profileService;
  late VaultCrypto crypto;
  late LocalProfileRecord profileRecord;
  late List<LocalVaultDatabase> openedDatabases;
  late FakeConsoleFactory consoles;

  setUpAll(() async {
    crypto = VaultCrypto(await SodiumSumoInit.init());
  });

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('atermius-moved-tab-');
    coordinationDirectory = () async =>
        Directory('${directory.path}/coordination');
    catalog = LocalProfileCatalog.forTesting(
      NativeDatabase(File('${directory.path}/catalog.sqlite')),
    );
    profileService = LocalProfileService(catalog: catalog, crypto: crypto);
    final profile = await profileService.create(password: _password);
    profileRecord = profile.record;
    final seed = await LocalVaultDatabase.openForTesting(
      executor: NativeDatabase(File('${directory.path}/vault.sqlite')),
      profileId: profileRecord.profileId,
      localDataDomainId: profileRecord.localDataDomainId,
      localVaultId: profileRecord.localVaultId,
    );
    await seed.close();
    await profile.lock();
    openedDatabases = [];
    consoles = FakeConsoleFactory();
    localProfileConsoleOpenerForTesting = consoles.call;
  });

  tearDown(() async {
    localProfileConsoleOpenerForTesting = null;
    for (final database in openedDatabases.reversed) {
      try {
        await database.close();
      } on Object {
        // Already closed by the flow.
      }
    }
    await catalog.close();
    if (await directory.exists()) await directory.delete(recursive: true);
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
    }
    await tester.pumpAndSettle();
  }

  Future<void> unlock(WidgetTester tester, _FakeMovedClient client) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: LocalProfileFlow(
          catalog: catalog,
          service: profileService,
          crypto: crypto,
          onExit: () {},
          quarantineRegistry: DatabaseQuarantineRegistry(),
          movedTab: MovedTab.forTesting(
            workspace: movedTabLocalWorkspace,
            terminal: Future.value(client),
          ),
          databaseFactory: (profile, {required mode}) async {
            final record = profile.record;
            final database = await LocalVaultDatabase.openForTesting(
              executor: NativeDatabase(File('${directory.path}/vault.sqlite')),
              profileId: record.profileId,
              localDataDomainId: record.localDataDomainId,
              localVaultId: record.localVaultId,
              mode: mode,
            );
            openedDatabases.add(database);
            return database;
          },
        ),
      ),
    );
    await settle(tester);
    // No profile is open yet, so there is nowhere to show the tab.
    expect(client.shown, isEmpty);
    await tester.tap(
      find.byKey(ValueKey('local_profile_${profileRecord.profileId}')),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('local_profile_unlock_password')),
      _password,
    );
    await tester.tap(find.byKey(const ValueKey('local_profile_unlock_button')));
    for (var attempt = 0; attempt < 200; attempt++) {
      await tester.pump(const Duration(milliseconds: 50));
      final bars = find.byType(WorkspaceTabBar).evaluate();
      if (bars.isNotEmpty &&
          flattenWorkspaceActions(
            (bars.single.widget as WorkspaceTabBar).homeMenuActions,
          ).any((a) => a.id == 'local_new_console')) {
        await settle(tester);
        return;
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
    }
    fail('local profile did not unlock');
  }

  WorkspaceTabBar bar(WidgetTester tester) =>
      tester.widget<WorkspaceTabBar>(find.byType(WorkspaceTabBar));
  List<String> tabIds(WidgetTester tester) => [
    for (final tab in bar(tester).tabs)
      if (!tab.isHome) tab.id,
  ];

  testWidgets(
    'local Profile: merging a moved tab preserves the other session',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final client = _FakeMovedClient();
      client.tabMerge = WindowTabMergeClient((request) {
        client.tabMerge!.receive({
          'type': 'tab_merge_reply',
          'request': request['request'],
          'accepted': true,
        });
        client.endMirror();
      });
      await unlock(tester, client);
      final moved = bar(tester).tabs.singleWhere((tab) => !tab.isHome);
      expect(moved.canMergeBack, isTrue);
      await tester.runAsync(
        () async =>
            flattenWorkspaceActions(bar(tester).homeMenuActions)
                .firstWhere((action) => action.id == 'local_new_console')
                .run(),
      );
      await settle(tester);
      final ownId = bar(tester).selectedId;
      bar(tester).onMergeBack!(moved.id);
      await settle(tester);
      expect(tabIds(tester), [ownId]);
      expect(consoles.opened.single.closed, isFalse);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await settle(tester);
    },
  );

  testWidgets('local Profile: the tab this window was started for is shown as '
      'one of its tabs, and closing it ends the session', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final client = _FakeMovedClient(replay: 'user@web-01:~\$ ');
    await unlock(tester, client);

    // One tab, named like the session, in front and connected.
    final moved = bar(tester).tabs.singleWhere((tab) => !tab.isHome);
    expect(moved.title, 'web-01');
    expect(moved.isConnected, isTrue);
    expect(bar(tester).selectedId, moved.id);
    final chip = find.byKey(ValueKey('workspace-tab-${moved.id}'));
    expect(
      find.descendant(of: chip, matching: find.text('web-01')),
      findsOneWidget,
    );

    // The terminal on screen is the one the client replays into; the other
    // window is told only once the tab is there.
    final view = find.descendant(
      of: find.byKey(ValueKey('session-pane-${moved.id}')),
      matching: find.byType(TerminalView),
    );
    final terminal = tester.widget<TerminalView>(view).terminal;
    expect(client.attached, [same(terminal)]);
    expect(terminal.buffer.lines[0].toString(), contains('user@web-01:~\$'));
    expect(client.shown, ['attach', 'confirmReady']);
    expect(client.resizes, isNotEmpty);

    // What is typed in the tab goes to the session.
    await tester.tap(view);
    await tester.pump();
    tester.testTextInput.updateEditingValue(const TextEditingValue(text: 'ls'));
    await tester.pump();
    expect(client.inputs.join(), 'ls');

    // The tab's menu has no way to move it out again. (Where tabs cannot be
    // moved out at all, as on a Linux test host, no tab offers it.)
    expect(moved.canDetach, isFalse);
    await tester.tap(
      chip,
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    expect(find.text('Close tab'), findsOneWidget);
    expect(find.text('Move to new window…'), findsNothing);
    await tester.tapAt(const Offset(700, 700));
    await tester.pumpAndSettle();
    expect(find.text('Close tab'), findsNothing);
    expect(client.userCloseCalls, 0);

    // The tab's close button ends the session in the window it came from.
    await tester.tap(find.byTooltip('Close web-01'));
    await settle(tester);
    expect(client.userCloseCalls, 1);
    expect(client.closeCalls, 0);
    expect(tabIds(tester), isEmpty);
    expect(bar(tester).selectedId, 'hosts');
    expect(find.byTooltip('Close web-01'), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
    expect(client.userCloseCalls, 1);
  });

  testWidgets('local Profile: a moved tab stays in this window until the '
      'window it came from ends the mirror, then leaves the tab bar', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final client = _FakeMovedClient();
    await unlock(tester, client);
    final movedId = tabIds(tester).single;

    // A tab of this window's own, next to it.
    await tester.runAsync(
      () async =>
          flattenWorkspaceActions(bar(tester).homeMenuActions)
              .firstWhere((a) => a.id == 'local_new_console')
              .run(),
    );
    await settle(tester);
    final ownId = bar(tester).selectedId;
    expect(tabIds(tester), unorderedEquals([movedId, ownId]));

    // Dragged out of the tab bar, the window's own tab starts to leave (no
    // window opens for it in a test); the moved tab does not.
    final detach = bar(tester).onDetach!;
    detach(movedId);
    expect(TabThrow.leaving.value, isNot(contains(movedId)));
    detach(ownId);
    expect(TabThrow.leaving.value, contains(ownId));
    await settle(tester);
    expect(TabThrow.leaving.value, isEmpty);
    expect(tabIds(tester), unorderedEquals([movedId, ownId]));
    expect(client.userCloseCalls, 0);

    client.endMirror();
    await settle(tester);

    expect(tabIds(tester), [ownId]);
    expect(find.byTooltip('Close web-01'), findsNothing);
    expect(bar(tester).selectedId, ownId);
    expect(consoles.opened.single.closed, isFalse);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
  });
}
