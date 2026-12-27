import 'dart:async';

import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/domain/workspace_layout.dart';
import 'package:aterm_client/terminal/terminal_tab_session.dart';
import 'package:aterm_client/workspace/workspace_catalog.dart';
import 'package:aterm_client/workspace/workspace_panes.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/l10n_fixture.dart';

const _host = HostRecord(
  id: '11111111-1111-4111-8111-111111111111',
  name: 'test',
  address: 'example.invalid',
);

void main() {
  useAppLocaleFixture('en');
  final record = WorkspaceRecord.fromHostIds(
    name: 'saved',
    hostIds: [_host.id],
  );
  final id = record.id;
  final pane = record.activePaneId;
  late WorkspacePanes panes;
  late String vault;
  late Map<String, TerminalTabSession> tabs;
  late List<String> activated;
  late Completer<void>? gate;

  setUp(() {
    vault = 'original';
    tabs = {};
    activated = [];
    gate = null;
    final catalog = WorkspaceCatalog(
      vaultId: () => vault,
      host: (id) => id == _host.id ? _host : null,
    )..records.add(record);
    panes = WorkspacePanes(
      catalog: catalog,
      tabById: (id) => tabs[id],
      selectTerminal: () {},
      activate: activated.add,
      openTerminal: (host, expectedVault, opened) async {
        final tab = TerminalTabSession(
          id: '$expectedVault-${tabs.length}',
          host: host,
        )..state = 'connecting';
        tabs[tab.id] = tab;
        await gate?.future;
        opened(tab.id);
      },
    );
  });

  test(
    'staging is passive, duplicate connects join, a connected tab is reused',
    () async {
      panes.stage(id);
      expect(tabs, isEmpty);
      gate = Completer<void>();
      final first = panes.connect(id, pane);
      expect(panes.connect(id, pane), same(first));
      gate!.complete();
      await first;
      await panes.connect(id, pane);
      expect(activated, [tabs.keys.single]);
      expect(panes.terminalTab(id, pane), same(tabs.values.single));
      panes.unbindTab(tabs.keys.single);
      expect(panes.terminalTab(id, pane), isNull);
    },
  );

  test('a delayed callback cannot replace the new Vault binding', () async {
    final wait = gate = Completer<void>();
    final pending = panes.connect(id, pane);
    panes.reset();
    vault = 'other';
    gate = null;
    await panes.connect(id, pane);
    wait.complete();
    await pending;
    expect(tabs, hasLength(2));
    expect(panes.terminalTab(id, pane)?.id, 'other-1');
  });

  test('failed connections release the reservation for retry', () async {
    gate = Completer<void>();
    final failed = panes.connect(id, pane);
    gate!.completeError(StateError('cancelled'));
    await expectLater(failed, throwsStateError);
    gate = null;
    await panes.connect(id, pane);
    expect(panes.terminalTab(id, pane)?.id, 'original-1');
  });

  test('membership restore honors explicit clearing and closed tabs', () async {
    await panes.connect(id, pane);
    final staged = panes.capture();
    panes.reset();
    panes.restore(staged, 'other');
    expect(panes.selected, isNull);
    panes.restore(staged, vault);
    expect(panes.terminalTab(id, pane), same(tabs.values.single));
    panes.reset();
    tabs.values.single.closed = true;
    panes.restore(staged, vault);
    expect(panes.selected, same(record));
    expect(panes.terminalTab(id, pane), isNull);
    panes.stage(null);
    panes.restore(staged, vault);
    expect(panes.selected, isNull);
  });
}
