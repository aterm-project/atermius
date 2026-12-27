import 'dart:async';
import 'dart:convert';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/domain/connection_source.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/platform/files_window_launch.dart';
import 'package:aterm_client/ssh/port_forward_runtime.dart';
import 'package:aterm_client/ssh/scp_transfer_types.dart';
import 'package:aterm_client/ssh/ssh_service.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/database_quarantine.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/sync/local_vault_import.dart';
import 'package:aterm_client/ui/app_notice.dart';
import 'package:aterm_client/ui/app_shell.dart';
import 'package:aterm_client/ui/cloud_workspace/host_card.dart';
import 'package:aterm_client/ui/ios_native/ios_native.dart';
import 'package:aterm_client/ui/ios_native/ios_hosts_tab.dart';
import 'package:aterm_client/ui/ios_native/ios_snippets_tab.dart';
import 'package:aterm_client/ui/keychain_page.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/app_motion.dart';
import 'package:aterm_client/ui/dialog_frames.dart';
import 'package:aterm_client/ui/host_editor_panel.dart';
import 'package:aterm_client/ui/remote_file_workspace.dart';
import 'package:aterm_client/ui/group_session_layout.dart';
import 'package:aterm_client/ui/session_workspace.dart';
import 'package:aterm_client/ui/host_system_icon.dart';
import 'package:aterm_client/ui/settings_scaffold.dart';
import 'package:aterm_client/ui/workspace_tab_bar.dart';
import 'package:aterm_client/ui/workspace_controls.dart';
import 'package:aterm_client/ui/terminal_tools_sidebar.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:xterm/xterm.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sodium/sodium_sumo.dart';

import 'support/settings_navigation.dart';
import 'support/workspace_menu_driver.dart';

const _vault = '11111111-1111-4111-8111-111111111111';
const _a = HostRecord(
  id: 'host-a',
  name: 'Alpha',
  address: 'a.test',
  username: 'u',
  credentialId: 'credential',
);
const _b = HostRecord(
  id: 'host-b',
  name: 'Beta',
  address: 'b.test',
  username: 'u',
  credentialId: 'credential',
);

void main() {
  const iphone = TargetPlatformVariant(<TargetPlatform>{TargetPlatform.iOS});
  void viewport(WidgetTester tester, Size size) {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Finder keyed(String id) => find.byKey(ValueKey(id));
  Future<void> tap(WidgetTester tester, String id) async {
    await tester.tap(keyed(id));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'iPhone cloud home uses native tabs and preserves the Vault navigation',
    variant: iphone,
    (tester) async {
      final fixture = await _fixture();
      final app = fixture.app;
      try {
        viewport(tester, const Size(390, 844));
        app.snippets.add(
          const SnippetRecord(id: 'a', title: 'Deploy', body: 'pwd'),
        );
        await tester.pumpWidget(_shell(app));
        await tester.pumpAndSettle();
        expect(find.byType(IosGlassTabBar), findsOneWidget);
        expect(find.byType(WorkspaceTabBar, skipOffstage: false), findsNothing);
        expect(find.byType(CloudHostCard), findsNothing);
        expect(find.byType(IosLiveSessionPill), findsNothing);
        expect(find.byType(IosHostsTab), findsOneWidget);

        await tap(tester, 'ios_tab_files');
        expect(app.page, WorkspacePage.sftp);
        expect(keyed('ios_files_tab'), findsOneWidget);
        await tap(tester, 'ios_tab_snippets');
        expect(app.page, WorkspacePage.snippets);
        expect(find.byType(IosSnippetsTab), findsOneWidget);
        expect(find.text('Deploy'), findsOneWidget);
        expect(keyed('ios_tab_forwarding'), findsNothing);
        await tap(tester, 'ios_tab_keychain');
        expect(find.byType(KeychainPage), findsOneWidget);
        expect(find.text('Credential'), findsOneWidget);
        final keys = tester.widget<KeychainPage>(find.byType(KeychainPage));
        expect(keys.canDelete!(keys.entries.single), isFalse);
        await tap(tester, 'ios_tab_settings');
        expect(keyed('ios_settings_category_list'), findsOneWidget);
        await openSettingsCategory(tester, 'forwarding');
        expect(keyed('ssh-forwarding-page'), findsOneWidget);
        await tap(tester, 'ios_tab_hosts');
        await tap(tester, 'ios_hosts_more_button');
        await tap(tester, 'ios_menu_workspace_menu_go_to');
        await tap(tester, 'ios_menu_cloud-page-snippets');
        expect(app.page, WorkspacePage.snippets);
        expect(find.byType(IosSnippetsTab), findsOneWidget);
        viewport(tester, const Size(844, 390));
        await tester.pumpAndSettle();
        expect(find.byType(IosGlassTabBar), findsOneWidget);
        viewport(tester, const Size(1024, 768));
        await tester.pumpAndSettle();
        expect(find.byType(WorkspaceTabBar), findsOneWidget);
        expect(find.byType(IosGlassTabBar), findsNothing);
      } finally {
        await _cleanup(tester, fixture);
      }
    },
  );

  testWidgets(
    'iPhone cloud sessions survive back, switcher, edge swipe and SFTP resume',
    variant: iphone,
    (tester) async {
      final fixture = await _fixture();
      final app = fixture.app;
      try {
        viewport(tester, const Size(390, 844));
        await tester.pumpWidget(_shell(app));
        await tester.pumpAndSettle();
        await tester.runAsync(() => app.openTerminalTab(_a));
        await tester.pumpAndSettle();
        expect(find.byType(IosSessionBar), findsOneWidget);
        expect(find.byType(IosGlassTabBar), findsNothing);
        await tap(tester, 'ios_session_bar_more');
        expect(keyed('ios_menu_terminal-search'), findsOneWidget);
        expect(keyed('ios_menu_cloud_scp'), findsOneWidget);
        expect(keyed('ios_menu_ios_session_disconnect'), findsOneWidget);
        await tester.tapAt(const Offset(6, 200));
        await tester.pumpAndSettle();
        final first = app.activeTerminalTabId!;
        final terminal = tester.state<TerminalViewState>(
          find.byType(TerminalView),
        );
        await tap(tester, 'ios_session_bar_back');
        expect(find.byType(IosLiveSessionPill), findsOneWidget);
        expect(find.byType(IosSessionBar), findsNothing);
        await tap(tester, 'ios_live_session_pill');
        expect(
          tester.state<TerminalViewState>(find.byType(TerminalView)),
          same(terminal),
        );
        tester.view.physicalSize = const Size(820, 820);
        await tester.pumpAndSettle();
        expect(find.byType(WorkspaceTabBar), findsOneWidget);
        tester.view.physicalSize = const Size(390, 844);
        await tester.pumpAndSettle();
        expect(find.byType(IosSessionBar), findsOneWidget);
        expect(
          tester.state<TerminalViewState>(find.byType(TerminalView)),
          same(terminal),
        );
        await tester.runAsync(() => app.openTerminalTab(_b));
        await tester.pumpAndSettle();
        final second = app.activeTerminalTabId!;
        await tester.drag(
          keyed('ios_push_stack_back_edge'),
          const Offset(280, 0),
        );
        await tester.pumpAndSettle();
        await tap(tester, 'ios_live_session_pill_switcher');
        expect(keyed('ios_switcher_item_$second'), findsOneWidget);
        await tap(tester, 'ios_switcher_item_$first');
        expect(app.activeTerminalTabId, first);
        await tap(tester, 'ios_session_bar_sftp');
        expect(find.byType(RemoteFileWorkspace), findsOneWidget);
        final fileId = tester
            .widget<IosSessionBar>(find.byType(IosSessionBar))
            .selectedId;
        await tap(tester, 'ios_session_bar_back');
        expect(
          tester
              .widget<IosLiveSessionPill>(find.byType(IosLiveSessionPill))
              .currentId,
          fileId,
        );
        await tap(tester, 'ios_live_session_pill');
        expect(find.byType(RemoteFileWorkspace), findsOneWidget);
        expect(fixture.calls, [_a.id, _b.id]);
        await tap(tester, 'ios_session_bar_more');
        await tap(tester, 'ios_menu_ios_session_close');
        expect(find.byType(RemoteFileWorkspace), findsNothing);
        expect(find.byType(IosSessionBar), findsOneWidget);
        await tap(tester, 'ios_session_bar_back');
        await tester.runAsync(() => app.closeTerminalTab(first));
        await tester.runAsync(() => app.closeTerminalTab(second));
        await tester.pumpAndSettle();
        expect(find.byType(IosLiveSessionPill), findsNothing);
        expect(find.byType(IosGlassTabBar), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await _cleanup(tester, fixture);
      }
    },
  );

  testWidgets(
    'iPhone viewer can inspect keys and run snippets without write actions',
    variant: iphone,
    (tester) async {
      final fixture = await _fixture();
      final app = fixture.app;
      try {
        viewport(tester, const Size(320, 568));
        app.activeVault = const VaultDescriptor(
          id: _vault,
          role: 'viewer',
          canWrite: false,
          activeKeyEpoch: '1',
          membershipVersion: '1',
        );
        app.snippets.add(
          const SnippetRecord(id: 'a', title: 'Deploy', body: 'pwd'),
        );
        await tester.pumpWidget(_shell(app));
        await tester.pumpAndSettle();
        await tap(tester, 'ios_tab_keychain');
        final keys = tester.widget<KeychainPage>(find.byType(KeychainPage));
        expect(keys.canWrite, isFalse);
        expect(keys.onView, isNotNull);
        await tap(tester, 'ios_tab_snippets');
        final library = tester
            .widget<IosSnippetsTab>(find.byType(IosSnippetsTab))
            .library!;
        expect(library.addSnippet, isNull);
        expect(library.editSnippet, isNull);
        expect(library.deleteSnippet, isNull);
        expect(library.runSnippet, isNotNull);
        expect(library.copySnippet, isNotNull);
        app.showWorkspacePage(WorkspacePage.logs);
        await tester.pumpAndSettle();
        expect(keyed('settings_page_logs'), findsOneWidget);
        app.showWorkspacePage(WorkspacePage.sync);
        await tester.pumpAndSettle();
        expect(keyed('settings_page_sync'), findsOneWidget);
      } finally {
        await _cleanup(tester, fixture);
      }
    },
  );

  testWidgets(
    'iPhone without a Vault keeps account settings and recovery reachable',
    variant: iphone,
    (tester) async {
      final fixture = await _fixture();
      try {
        viewport(tester, const Size(375, 812));
        fixture.app.activeVault = null;
        fixture.app.vaults.clear();
        await tester.pumpWidget(_shell(fixture.app));
        await tester.pumpAndSettle();
        expect(find.text('Create encrypted Vault'), findsOneWidget);
        expect(keyed('ios_tab_files'), findsNothing);
        await tap(tester, 'ios_tab_settings');
        expect(keyed('ios_settings_category_list'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await _cleanup(tester, fixture);
      }
    },
  );

  testWidgets(
    'topbar sidebar follows focused cloud split without replacing terminals',
    (tester) async {
      final fixture = await _fixture();
      try {
        await tester.binding.setSurfaceSize(const Size(1400, 900));
        await tester.runAsync(() => fixture.app.openTerminalTab(_a));
        await tester.runAsync(() => fixture.app.openTerminalTab(_b));
        await tester.pumpWidget(_shell(fixture.app));
        await tester.pumpAndSettle();
        final layout = tester
            .widget<SessionWorkspaceView>(find.byType(SessionWorkspaceView))
            .controller;
        final ids = fixture.app.terminalTabs.map((tab) => tab.id).toList();
        layout.split(ids.first, ids.last, SessionSplitEdge.right);
        tester
            .widget<WorkspaceTabBar>(find.byType(WorkspaceTabBar))
            .onSelect(ids.last);
        await tester.pumpAndSettle();
        final terminals = {
          for (final tab in fixture.app.terminalTabs) tab.id: tab.terminal,
        };
        expect(find.byType(TerminalToolsLauncher), findsNothing);
        final toggle = find.byKey(
          const ValueKey('workspace_terminal_sidebar_button'),
        );
        expect(toggle, findsOneWidget);
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        // One sidebar is shared by every pane and follows the focused one.
        const sidebar = ValueKey('workspace-terminal-tools');
        expect(find.byKey(sidebar), findsOneWidget);
        expect(layout.selectedId, ids.last);
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(find.byType(TerminalToolsSidebar), findsNothing);
        tester
            .widget<WorkspaceTabBar>(find.byType(WorkspaceTabBar))
            .onSelect(ids.first);
        await tester.pumpAndSettle();
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(find.byKey(sidebar), findsOneWidget);
        expect(layout.selectedId, ids.first);
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(fixture.calls, [_a.id, _b.id]);
        for (final tab in fixture.app.terminalTabs) {
          expect(tab.terminal, same(terminals[tab.id]));
        }
        expect(find.byType(TerminalView), findsNWidgets(2));
        expect(tester.takeException(), isNull);
      } finally {
        await _cleanup(tester, fixture);
      }
    },
  );

  testWidgets(
    'a split stays split while the selected Vault changes and comes back',
    (tester) async {
      final fixture = await _fixture();
      try {
        await tester.binding.setSurfaceSize(const Size(1400, 900));
        await tester.runAsync(() => fixture.app.openTerminalTab(_a));
        await tester.runAsync(() => fixture.app.openTerminalTab(_b));
        await tester.pumpWidget(_shell(fixture.app));
        await tester.pumpAndSettle();
        final layout = tester
            .widget<SessionWorkspaceView>(find.byType(SessionWorkspaceView))
            .controller;
        final ids = fixture.app.terminalTabs.map((tab) => tab.id).toList();
        layout.split(ids.first, ids.last, SessionSplitEdge.right);
        await tester.pumpAndSettle();
        expect(layout.root, isA<SessionWorkspaceSplit>());
        expect(layout.groupedSessionIds, [
          [ids.last, ids.first],
        ]);
        expect(find.byType(TerminalView), findsNWidgets(2));

        // Another Vault is selected for a moment (a membership refresh used
        // to do this), then the one before. The open tabs stay, and so does
        // their split.
        const other = VaultDescriptor(
          id: '22222222-2222-4222-8222-222222222222',
          role: 'owner',
          activeKeyEpoch: '1',
          membershipVersion: '1',
        );
        final original = fixture.app.activeVault;
        fixture.app.activeVault = other;
        fixture.app.notifyListeners();
        await tester.pumpAndSettle();
        expect(fixture.app.terminalTabs.map((tab) => tab.id), ids);
        expect(layout.root, isA<SessionWorkspaceSplit>());
        fixture.app.activeVault = original;
        fixture.app.notifyListeners();
        await tester.pumpAndSettle();

        expect(layout.root, isA<SessionWorkspaceSplit>());
        expect(layout.groupedSessionIds, [
          [ids.last, ids.first],
        ]);
        expect(find.byType(TerminalView), findsNWidgets(2));
        expect(tester.takeException(), isNull);
      } finally {
        await _cleanup(tester, fixture);
      }
    },
  );

  testWidgets(
    'the Host editor of a split pane covers only that pane and stays with its tab',
    (tester) async {
      final fixture = await _fixture();
      try {
        await tester.binding.setSurfaceSize(const Size(1400, 900));
        await tester.runAsync(() => fixture.app.openTerminalTab(_a));
        await tester.runAsync(() => fixture.app.openTerminalTab(_b));
        await tester.pumpWidget(_shell(fixture.app));
        await tester.pumpAndSettle();
        final layout = tester
            .widget<SessionWorkspaceView>(find.byType(SessionWorkspaceView))
            .controller;
        final ids = fixture.app.terminalTabs.map((tab) => tab.id).toList();
        layout.split(ids.first, ids.last, SessionSplitEdge.right);
        tester
            .widget<WorkspaceTabBar>(find.byType(WorkspaceTabBar))
            .onSelect(ids.first);
        await tester.pumpAndSettle();
        Finder frame(String id) => find.byWidgetPredicate(
          (widget) => widget is DialogFrame && widget.id == id,
        );
        // ids.first was dropped on the right edge of ids.last.
        final pane = tester.getRect(frame(ids.first));
        final other = tester.getRect(frame(ids.last));
        expect(other.right, lessThanOrEqualTo(pane.left));

        final saved = showHostEditorPanel(
          tester.element(
            find.descendant(
              of: frame(ids.first),
              matching: find.byType(TerminalView),
            ),
          ),
          existing: _a,
          groups: const [],
          hosts: const [_a, _b],
        );
        await tester.pumpAndSettle();
        final editor = find.byType(HostEditorPanel);
        expect(editor, findsOneWidget);
        final sheet = tester.getRect(editor);
        expect(pane.inflate(0.5).contains(sheet.topLeft), isTrue,
            reason: 'editor $sheet inside its pane $pane');
        expect(pane.inflate(0.5).contains(sheet.bottomRight), isTrue,
            reason: 'editor $sheet inside its pane $pane');
        // The side sheet keeps to the pane's right edge, full pane height.
        expect(sheet.right, closeTo(pane.right, 1));
        expect(sheet.height, closeTo(pane.height, 1));
        // The tab row and the other pane stay usable.
        expect(find.byType(WorkspaceTabBar).hitTestable(), findsOneWidget);
        expect(
          find
              .descendant(of: frame(ids.last), matching: find.byType(TerminalView))
              .hitTestable(),
          findsOneWidget,
        );

        // Home and back: the editor waits with its tab.
        tester.widget<WorkspaceTabBar>(find.byType(WorkspaceTabBar)).onSelect('hosts');
        await tester.pumpAndSettle();
        expect(editor.hitTestable(), findsNothing);
        tester
            .widget<WorkspaceTabBar>(find.byType(WorkspaceTabBar))
            .onSelect(ids.first);
        await tester.pumpAndSettle();
        expect(editor.hitTestable(), findsOneWidget);

        Navigator.of(tester.element(editor)).pop();
        await tester.pumpAndSettle();
        expect(await saved, isNull);
        expect(editor, findsNothing);
        expect(tester.takeException(), isNull);
      } finally {
        await _cleanup(tester, fixture);
      }
    },
  );

  testWidgets('a pane menu opens its dialog in that pane, not the selected one', (
    tester,
  ) async {
    final fixture = await _fixture();
    try {
      await tester.binding.setSurfaceSize(const Size(1400, 900));
      await tester.runAsync(() => fixture.app.openTerminalTab(_a));
      await tester.runAsync(() => fixture.app.openTerminalTab(_b));
      await tester.pumpWidget(_shell(fixture.app));
      await tester.pumpAndSettle();
      final layout = tester
          .widget<SessionWorkspaceView>(find.byType(SessionWorkspaceView))
          .controller;
      final ids = fixture.app.terminalTabs.map((tab) => tab.id).toList();
      layout.split(ids.first, ids.last, SessionSplitEdge.right);
      tester.widget<WorkspaceTabBar>(find.byType(WorkspaceTabBar)).onSelect(ids.first);
      await tester.pumpAndSettle();
      final owner = tester.state(find.byType(AppShell)) as DialogFrameOwner;
      Finder frame(String id) => find.byWidgetPredicate(
        (widget) => widget is DialogFrame && widget.id == id,
      );
      // Reveal the other pane's handle actions with a mouse and open its
      // terminal menu.
      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(gesture.removePointer);
      await gesture.addPointer(location: Offset.zero);
      await gesture.moveTo(
        tester.getCenter(find.byKey(ValueKey('pane-handle-${ids.last}'))),
      );
      await tester.pumpAndSettle();
      final menu = find.descendant(
        of: frame(ids.last),
        matching: find.byKey(const ValueKey('terminal_function_menu')),
      );
      expect(menu, findsOneWidget);
      await tester.tap(menu);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Properties').last);
      await tester.pumpAndSettle();
      expect(owner.dialogFrames.hasDialogs(ids.last), isTrue);
      expect(owner.dialogFrames.hasDialogs(ids.first), isFalse);
    } finally {
      await _cleanup(tester, fixture);
    }
  });

  testWidgets('the other pane takes typing while a pane shows a dialog', (
    tester,
  ) async {
    final fixture = await _fixture();
    try {
      await tester.binding.setSurfaceSize(const Size(1400, 900));
      await tester.runAsync(() => fixture.app.openTerminalTab(_a));
      await tester.runAsync(() => fixture.app.openTerminalTab(_b));
      await tester.pumpWidget(_shell(fixture.app));
      await tester.pumpAndSettle();
      final layout = tester
          .widget<SessionWorkspaceView>(find.byType(SessionWorkspaceView))
          .controller;
      final ids = fixture.app.terminalTabs.map((tab) => tab.id).toList();
      layout.split(ids.first, ids.last, SessionSplitEdge.right);
      tester.widget<WorkspaceTabBar>(find.byType(WorkspaceTabBar)).onSelect(ids.first);
      await tester.pumpAndSettle();
      Finder frame(String id) => find.byWidgetPredicate(
        (widget) => widget is DialogFrame && widget.id == id,
      );
      unawaited(
        showAppDialog<void>(
          context: tester.element(
            find.descendant(of: frame(ids.first), matching: find.byType(TerminalView)),
          ),
          builder: (_) => const AlertDialog(
            content: TextField(key: ValueKey('dialog-field'), autofocus: true),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('dialog-field')), 'in dialog');
      await tester.pump();
      // Into the other pane's terminal.
      await tester.tap(
        find.descendant(of: frame(ids.last), matching: find.byType(TerminalView)),
      );
      await tester.pumpAndSettle();
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(text: 'typed'),
      );
      await tester.pump();
      final other = fixture.app.terminalTabFor(ids.last)!.connection! as _Connection;
      final mine = fixture.app.terminalTabFor(ids.first)!.connection! as _Connection;
      expect(other.inputs.join(), contains('typed'));
      expect(mine.inputs.join(), isNot(contains('typed')));
    } finally {
      await _cleanup(tester, fixture);
    }
  });

  testWidgets('a dialog from the tab row covers the Home area, not the tab row', (
    tester,
  ) async {
    final fixture = await _fixture();
    try {
      await tester.binding.setSurfaceSize(const Size(1400, 900));
      await tester.pumpWidget(_shell(fixture.app));
      await tester.pumpAndSettle();
      final tabs = find.byType(WorkspaceTabBar);
      unawaited(
        showHostEditorPanel(
          tester.element(tabs),
          groups: const [],
          hosts: const [_a, _b],
        ),
      );
      await tester.pumpAndSettle();
      final sheet = tester.getRect(find.byType(HostEditorPanel));
      final tabRow = tester.getRect(tabs);
      expect(sheet.top, greaterThanOrEqualTo(tabRow.bottom - 0.5));
      expect(tabs.hitTestable(), findsOneWidget);
      Navigator.of(tester.element(find.byType(HostEditorPanel))).pop();
      await tester.pumpAndSettle();
    } finally {
      await _cleanup(tester, fixture);
    }
  });

  testWidgets(
    'cloud functions stay in top tabs without duplicate page header',
    (tester) async {
      final fixture = await _fixture();
      final localImport = _RecordingLocalImport(fixture.app);
      try {
        await tester.binding.setSurfaceSize(const Size(1280, 900));
        await tester.pumpWidget(_shell(fixture.app, localImport: localImport));
        await tester.pumpAndSettle();
        expect(find.text('Hosts'), findsOneWidget); // Top Host menu only.
        expect(find.byType(ChoiceChip), findsNothing);
        expect(find.byType(FilterChip), findsNothing);
        expect(find.byKey(const ValueKey('cloud_home_search')), findsOneWidget);
        expect(find.text('Your server fleet'), findsNothing);
        expect(find.text('Add host'), findsNothing);
        expect(find.byKey(const ValueKey('cloud_add_group')), findsNothing);
        final menu = find.byKey(const ValueKey('workspace_host_menu'));
        expect(
          find.ancestor(of: menu, matching: find.byType(WorkspaceTabBar)),
          findsOneWidget,
        );
        for (final key in [
          'cloud_new_ssh',
          'cloud_add_group',
          'host_import_openssh_config',
          'host_import_ansible_inventory',
          'cloud-page-hosts',
          'cloud-page-settings',
          'cloud-sync-now',
          'cloud-vault-$_vault',
          'cloud-lock',
        ]) {
          await revealWorkspaceMenuItem(tester, key);
          expect(find.byKey(ValueKey(key)), findsOneWidget);
        }
        expect(
          find.byKey(const ValueKey('cloud_import_local_vault')),
          findsNothing,
        );
        expect(find.byKey(const ValueKey('cloud-page-sync')), findsNothing);
        expect(find.byKey(const ValueKey('home_nav_sync')), findsNothing);

        await tester.tap(find.byKey(const ValueKey('cloud-page-settings')));
        await tester.pumpAndSettle();
        await openSettingsCategory(tester, 'sync');
        final import = find.byKey(const ValueKey('local_to_sync_migration_open'));
        expect(find.text('Last successful sync'), findsOneWidget);
        expect(find.text('Import to server'), findsOneWidget);
        await tester.ensureVisible(import);
        await tester.tap(import);
        await tester.pumpAndSettle();
        expect(localImport.imports, 1);
        // The import runs in the background: no page was pushed.
        expect(find.text('Last successful sync'), findsOneWidget);

        await openSettingsCategory(tester, 'data');
        expect(import, findsNothing);

        fixture.app.showWorkspacePage(WorkspacePage.sync);
        await tester.pumpAndSettle();
        expect(import, findsOneWidget);
        SettingsScaffold.requestSection('data');
        fixture.app.showWorkspacePage(WorkspacePage.settings);
        await tester.pumpAndSettle();
        expect(import, findsNothing);
      } finally {
        await _cleanup(tester, fixture);
        localImport.dispose();
      }
    },
  );

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('Settings can import before a Vault is open on $platform', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = platform;
      final fixture = await _fixture();
      fixture.app.activeVault = null;
      final localImport = _RecordingLocalImport(fixture.app);
      try {
        viewport(tester, const Size(390, 844));
        await tester.pumpWidget(_shell(fixture.app, localImport: localImport));
        await tester.pumpAndSettle();
        await tester.tap(keyed(platform == TargetPlatform.iOS
            ? 'ios_tab_settings'
            : 'home_nav_settings'));
        await tester.pumpAndSettle();
        await openSettingsCategory(tester, 'sync');

        final import = find.byKey(const ValueKey('local_to_sync_migration_open'));
        expect(import, findsOneWidget);
        expect(find.text('Sync now'), findsNothing);
        await tester.tap(import);
        expect(localImport.imports, 1);
        expect(tester.takeException(), isNull);
      } finally {
        await _cleanup(tester, fixture);
        localImport.dispose();
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  testWidgets(
    'cloud file drag, split menus, duplication and Windows footer work together',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final fixture = await _fixture();
      try {
        await tester.binding.setSurfaceSize(const Size(1400, 900));
        await tester.runAsync(() => fixture.app.openTerminalTab(_a));
        final owner = fixture.app.activeTerminalTab!.id;
        await tester.pumpWidget(_shell(fixture.app));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('workspace_status_bar')),
          findsNothing,
        );
        WorkspaceTabBar bar() =>
            tester.widget<WorkspaceTabBar>(find.byType(WorkspaceTabBar));
        bar().onSftp!(owner);
        await tester.pumpAndSettle();
        final fileId = bar().selectedId;
        final model = tester
            .widget<RemoteFileWorkspace>(find.byType(RemoteFileWorkspace))
            .controller;
        await model.navigate('/srv/source');
        bar().onSelect(owner);
        await tester.pumpAndSettle();
        final rect = tester.getRect(
          find.byKey(ValueKey('session-pane-$owner')),
        );
        final gesture = await tester.startGesture(
          tester.getCenter(find.byKey(ValueKey('workspace-tab-$fileId'))),
          kind: PointerDeviceKind.mouse,
        );
        await gesture.moveBy(const Offset(12, 0));
        await tester.pump();
        await gesture.moveTo(Offset(rect.right - 20, rect.center.dy));
        await tester.pump();
        await gesture.up();
        await tester.pumpAndSettle();
        var layout = tester
            .widget<SessionWorkspaceView>(find.byType(SessionWorkspaceView))
            .controller;
        expect(layout.sessionIds.toSet(), {owner, fileId});
        expect(find.byType(RemoteFileWorkspace), findsOneWidget);
        expect(model.path, '/srv/source');
        // Selecting an empty file pane must retire the terminal's keyboard focus.
        await tester.tap(find.byType(TerminalView));
        await tester.pumpAndSettle();
        final terminal = tester.widget<TerminalView>(find.byType(TerminalView));
        expect(terminal.focusNode!.hasFocus, isTrue);
        await tester.tap(find.text('This folder is empty'));
        await tester.pumpAndSettle();
        expect(terminal.focusNode!.hasFocus, isFalse);
        expect(bar().groups, contains(containsAll([owner, fileId])));
        expect(find.byKey(ValueKey('workspace-group-$owner')), findsOneWidget);
        final pointer = gesture;
        await pointer.moveTo(
          tester.getCenter(find.byKey(ValueKey('pane-handle-$fileId'))),
        );
        await tester.pump();
        // The "SSH connected" notice is still up, over the pane's corner.
        AppNotices.of(tester.element(find.byType(TerminalView))).clear();
        await tester.pump();
        await tester.tap(find.byKey(ValueKey('pane-unsplit-$fileId')));
        await tester.pumpAndSettle();
        expect(layout.sessionIds, [owner]);
        expect(model.isClosed, isFalse);
        expect(fixture.connections.single.closed, isFalse);
        expect(find.byKey(ValueKey('workspace-tab-$fileId')), findsOneWidget);
        // Dragging the handle back onto the group keeps this directory and
        // its SSH connection, with the surviving terminal in front.
        layout.split(fileId, owner, SessionSplitEdge.right);
        bar().onSelect(fileId);
        await tester.pumpAndSettle();
        await pointer.down(
          tester.getCenter(find.byKey(ValueKey('pane-handle-$fileId'))),
        );
        await pointer.moveBy(const Offset(16, 0));
        await tester.pump();
        await pointer.moveTo(
          tester.getCenter(find.byKey(ValueKey('workspace-tab-$owner'))),
        );
        await tester.pump();
        await pointer.up();
        await tester.pumpAndSettle();
        expect(layout.sessionIds, [owner]);
        expect(bar().selectedId, owner);
        expect(
          bar().tabs.firstWhere((tab) => tab.id == fileId).fileController,
          same(model),
        );
        expect(model.path, '/srv/source');
        expect(fixture.connections.single.closed, isFalse);
        // Restore the group, then an independent tab must not erase it.
        layout.split(fileId, owner, SessionSplitEdge.right);
        bar().onSelect(fileId);
        await tester.pumpAndSettle();
        await pointer.removePointer();
        final inputCount = fixture.connections.single.inputs.length;
        await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
        expect(fixture.connections.single.inputs.length, inputCount);
        final tabsBefore = bar().tabs.map((tab) => tab.id).toSet();
        bar().onDuplicate!(fileId);
        await tester.pumpAndSettle();
        // The copy is only added to the tab bar; the source stays in front.
        expect(bar().selectedId, fileId);
        final copyId = bar().tabs
            .map((tab) => tab.id)
            .where((id) => !tabsBefore.contains(id))
            .single;
        bar().onSelect(copyId);
        await tester.pumpAndSettle();
        final copy = tester
            .widget<RemoteFileWorkspace>(find.byType(RemoteFileWorkspace))
            .controller;
        expect(copy.path, '/srv/source');
        expect(copy, isNot(same(model)));
        bar().onSplit!(copyId, Axis.vertical);
        await tester.pumpAndSettle();
        layout = tester
            .widget<SessionWorkspaceView>(find.byType(SessionWorkspaceView))
            .controller;
        expect(layout.root, isA<SessionWorkspaceSplit>());
        expect(find.byType(RemoteFileWorkspace), findsNWidgets(2));
        await copy.navigate('/srv/other');
        expect(model.path, '/srv/source');
        bar().onClose(copyId);
        await tester.pumpAndSettle();
        expect(copy.isClosed, isTrue);
        expect(model.isClosed, isFalse);
        expect(fixture.connections.single.closed, isFalse);
        bar().onDuplicate!(owner);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pumpAndSettle();
        expect(fixture.calls, [_a.id, _a.id]);
        expect(fixture.connections, hasLength(2));
        bar().onClose(owner);
        await tester.pumpAndSettle();
        // The original SSH connection was opened in runAsync. Let it signal
        // close, then pump the widget-side release before draining the copy.
        await tester.runAsync(() => fixture.connections.first.whenClosed);
        await tester.pumpAndSettle();
        expect(fixture.connections.first.closed, isTrue);
        expect(fixture.connections.last.closed, isFalse);
        expect(model.isClosed, isTrue);
        expect(layout.sessionIds, isNot(contains(fileId)));
        expect(tester.takeException(), isNull);
      } finally {
        await _cleanup(tester, fixture);
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets('a Host open only for files is reported as in use', (
    tester,
  ) async {
    final fixture = await _fixture();
    final reports = <List<dynamic>>[];
    try {
      final app = fixture.app
        ..api = ApiClient(
          baseUrl: 'https://server.test',
          client: MockClient((request) async {
            if (request.method == 'PUT' &&
                request.url.path.endsWith('/host-activity')) {
              reports.add(jsonDecode(request.body)['connections'] as List);
            }
            return http.Response(
              jsonEncode({'ttl_seconds': 90, 'usage': [], 'maintenance': []}),
              200,
              headers: {'content-type': 'application/json'},
            );
          }),
        )
        ..instance = const InstanceInfo(
          instanceId: 'instance',
          serverSpaceId: 'space',
          generation: '1',
          protocolVersion: 1,
          setupRequired: false,
          capabilities: ['host_activity_v1'],
        );
      app.setVaultActiveMembersForTesting(_vault, 2);
      await tester.runAsync(() => app.openTerminalTabForFiles(_a));
      await tester.pumpAndSettle();
      // The report left while the connection opened, on real time.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      expect(reports.last.single['host_id'], _a.id);
      expect((reports.last.single as Map).keys, {
        'connection_id',
        'host_id',
        'via',
        'started_at',
      });
      // The mark goes when the last use ends.
      await tester.runAsync(
        () => app.closeTerminalTab(app.terminalTabs.single.id),
      );
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(reports.last, isEmpty);
    } finally {
      await _cleanup(tester, fixture);
      await tester.pump(const Duration(seconds: 6));
    }
  });
  testWidgets('cloud SFTP and SCP tabs preserve separate paths and SSH owner', (
    tester,
  ) async {
    final fixture = await _fixture();
    try {
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      await tester.runAsync(() => fixture.app.openTerminalTab(_a));
      final source = fixture.app.activeTerminalTab!;
      await tester.pumpWidget(_shell(fixture.app));
      await tester.pumpAndSettle();
      tester.widget<WorkspaceTabBar>(find.byType(WorkspaceTabBar)).onSftp!(
        source.id,
      );
      await tester.pumpAndSettle();
      final sftp = tester
          .widget<RemoteFileWorkspace>(find.byType(RemoteFileWorkspace))
          .controller;
      await sftp.navigate('/srv/sftp');
      tester.widget<WorkspaceTabBar>(find.byType(WorkspaceTabBar)).onScp!(
        source.id,
      );
      await tester.pumpAndSettle();
      final scp = tester
          .widget<RemoteFileWorkspace>(find.byType(RemoteFileWorkspace))
          .controller;
      await scp.navigate('/srv/scp');
      expect(scp.protocol, SshTransferProtocol.scp);
      expect(identical(sftp, scp), isFalse);
      expect(sftp.path, '/srv/sftp');
      expect(scp.path, '/srv/scp');
      var bar = tester.widget<WorkspaceTabBar>(find.byType(WorkspaceTabBar));
      expect(bar.tabs.where((tab) => tab.isFile), hasLength(2));
      final sftpId = bar.tabs
          .firstWhere((tab) => tab.title == 'SFTP · Alpha')
          .id;
      bar.onSelect(sftpId);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<RemoteFileWorkspace>(find.byType(RemoteFileWorkspace))
            .controller
            .path,
        '/srv/sftp',
      );
      bar = tester.widget<WorkspaceTabBar>(find.byType(WorkspaceTabBar));
      bar.onClose(sftpId);
      await tester.pumpAndSettle();
      expect(sftp.isClosed, isTrue);
      expect(scp.isClosed, isFalse);
      expect(fixture.connections.single.closed, isFalse);
      tester
          .widget<WorkspaceTabBar>(find.byType(WorkspaceTabBar))
          .onClose(source.id);
      await tester.pumpAndSettle();
      expect(scp.isClosed, isTrue);
      await tester.runAsync(() => fixture.connections.single.whenClosed);
      expect(fixture.connections.single.closed, isTrue);
      expect(
        tester
            .widget<WorkspaceTabBar>(find.byType(WorkspaceTabBar))
            .tabs
            .where((tab) => tab.isFile),
        isEmpty,
      );
    } finally {
      await _cleanup(tester, fixture);
    }
  });

  testWidgets(
    'failed requested host launch never borrows unrelated active SSH',
    (tester) async {
      final fixture = await _fixture();
      try {
        await tester.binding.setSurfaceSize(const Size(1280, 900));
        await tester.runAsync(() => fixture.app.openTerminalTab(_b));
        fixture.app.failedHost = _a.id;
        await tester.pumpWidget(
          _shell(
            fixture.app,
            launch: FilesWindowLaunch(
              workspace: FilesWindowWorkspace.cloud,
              scopeId: _vault,
              hostId: _a.id,
              protocol: FilesWindowProtocol.scp,
              serverNamespace: 'https://server.test',
              accountId: 'account-test',
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(RemoteFileWorkspace), findsNothing);
        expect(fixture.app.attempts, [_b.id, _a.id]);
        expect(fixture.calls, [_b.id]);
        expect(
          tester
              .widget<WorkspaceTabBar>(find.byType(WorkspaceTabBar))
              .tabs
              .where((tab) => tab.isFile),
          isEmpty,
        );
      } finally {
        await _cleanup(tester, fixture);
      }
    },
  );

  testWidgets(
    'exact cloud launch opens requested protocol and path; lock retires files',
    (tester) async {
      final fixture = await _fixture();
      try {
        await tester.binding.setSurfaceSize(const Size(1280, 900));
        await tester.runAsync(() => fixture.app.openTerminalTab(_a));
        await tester.pumpWidget(
          _shell(
            fixture.app,
            launch: FilesWindowLaunch(
              workspace: FilesWindowWorkspace.cloud,
              scopeId: _vault,
              hostId: _a.id,
              protocol: FilesWindowProtocol.scp,
              serverNamespace: 'https://server.test',
              accountId: 'account-test',
              initialPath: '/srv/launch',
            ),
          ),
        );
        await tester.pumpAndSettle();
        final model = tester
            .widget<RemoteFileWorkspace>(find.byType(RemoteFileWorkspace))
            .controller;
        expect(model.protocol, SshTransferProtocol.scp);
        expect(model.path, '/srv/launch');
        expect(fixture.calls, [_a.id]);
        fixture.app.workspaceLocked = true;
        fixture.app.signal();
        await tester.pumpAndSettle();
        expect(model.isClosed, isTrue);
        expect(find.byType(RemoteFileWorkspace), findsNothing);
        expect(fixture.connections.single.closed, isFalse);
      } finally {
        await _cleanup(tester, fixture);
      }
    },
  );

  testWidgets(
    'cloud hosts are compact, searchable and retain group layout actions',
    (tester) async {
      final fixture = await _fixture();
      try {
        await tester.binding.setSurfaceSize(const Size(1280, 900));
        await tester.pumpWidget(_shell(fixture.app));
        await tester.pumpAndSettle();
        final card = find.byKey(const ValueKey('host_connect_host-a'));
        expect(tester.getSize(card).height, lessThanOrEqualTo(108));
        // Touch cards are a little wider: two 48 px buttons sit beside the name.
        expect(tester.getSize(card).width, lessThanOrEqualTo(360));
        expect(find.byType(HostSystemIcon), findsNWidgets(2));
        expect(find.byKey(const ValueKey('cloud_add_group')), findsNothing);
        expect(find.byKey(const ValueKey('cloud_host_search')), findsNothing);
        await tester.tap(
          find.byKey(const ValueKey('workspace_host_search_button')),
        );
        await tester.pumpAndSettle();
        final filters = find.byKey(const ValueKey('host_search_filters'));
        expect(filters, findsOneWidget);
        await tester.tap(
          find.descendant(of: filters, matching: find.text('RDP')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('host-search-result-host-a')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('host-search-result-host-b')),
          findsNothing,
        );
        await tester.tap(
          find.descendant(of: filters, matching: find.text('SSH')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('host-search-result-host-a')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('host-search-result-host-b')),
          findsOneWidget,
        );
        await tester.tap(find.widgetWithText(FilterChip, 'Favorites'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('host-search-result-host-a')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('host-search-result-host-b')),
          findsNothing,
        );
        await tester.tap(find.widgetWithText(FilterChip, 'Favorites'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('host-search-result-host-a')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('host-search-result-host-b')),
          findsOneWidget,
        );
        await tester.enterText(
          find.byKey(const ValueKey('cloud_host_search')),
          'Alpha',
        );
        await tester.pumpAndSettle();
        final palette = find.byKey(const ValueKey('host_search_palette'));
        expect(
          find.descendant(
            of: palette,
            matching: find.byKey(const ValueKey('host-search-result-host-a')),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: palette,
            matching: find.byKey(const ValueKey('host-search-result-host-b')),
          ),
          findsNothing,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        await tester.binding.setSurfaceSize(const Size(390, 844));
        await tester.pumpAndSettle();
        expect(
          tester
              .getSize(find.byKey(const ValueKey('host_connect_host-a')))
              .height,
          lessThanOrEqualTo(72),
        );
      } finally {
        await _cleanup(tester, fixture);
      }
    },
  );

  testWidgets(
    'group connects reuse exact hosts and restore, save and reset split geometry',
    (tester) async {
      final fixture = await _fixture();
      try {
        await tester.binding.setSurfaceSize(const Size(1280, 900));
        fixture.app.hosts
          ..clear()
          ..addAll([
            _a.copyWith(groupId: 'group'),
            _b.copyWith(groupId: 'group'),
          ]);
        final group =
            GroupSessionLayout.capture(
              root: SessionWorkspaceSplit(
                axis: Axis.vertical,
                ratio: .3,
                first: const SessionWorkspacePane('pane-b'),
                second: const SessionWorkspacePane('pane-a'),
              ),
              hostIdsBySession: {'pane-a': _a.id, 'pane-b': _b.id},
              selectedSessionId: 'pane-b',
            ).writeTo(
              const GroupRecord(
                id: 'group',
                name: 'Production',
                manifest: {'keep': 'metadata'},
              ),
            );
        fixture.app.groups.add(group);
        await tester.runAsync(
          () => fixture.app.openTerminalTab(fixture.app.hosts[0]),
        );
        final a = fixture.app.activeTerminalTab!;
        await tester.runAsync(
          () => fixture.app.openTerminalTab(fixture.app.hosts[1]),
        );
        final b = fixture.app.activeTerminalTab!;
        fixture.app.showWorkspacePage(WorkspacePage.hosts);
        await tester.pumpWidget(_shell(fixture.app));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('cloud_group_connect_group')),
        );
        await tester.pumpAndSettle();
        expect(fixture.calls, [_a.id, _b.id]);
        final workspace = tester
            .widget<SessionWorkspaceView>(find.byType(SessionWorkspaceView))
            .controller;
        expect(workspace.sessionIds, [b.id, a.id]);
        final split = workspace.root! as SessionWorkspaceSplit;
        expect(split.axis, Axis.vertical);
        expect(split.ratio, .3);
        tester
            .widget<WorkspaceTabBar>(find.byType(WorkspaceTabBar))
            .onSelect('hosts');
        await tester.pumpAndSettle();
        // Pick the menu beside the group button rather than host card menus.
        final strip = find.byKey(const ValueKey('cloud_group_tile_group'));
        await tester.tap(
          find.descendant(
            of: strip,
            matching: find.byType(WorkspaceOverflowMenu),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('cloud-group-save-layout-group')),
        );
        await tester.pumpAndSettle();
        expect(fixture.app.savedGroups, 1);
        expect(fixture.app.groups.single.manifest?['keep'], 'metadata');
        expect(
          GroupSessionLayout.read(fixture.app.groups.single)!.panes
              .map((p) => p.hostId),
          [_b.id, _a.id],
        );
        await tester.tap(
          find.descendant(
            of: strip,
            matching: find.byType(WorkspaceOverflowMenu),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('cloud-group-reset-layout-group')),
        );
        await tester.pumpAndSettle();
        expect(GroupSessionLayout.read(fixture.app.groups.single), isNull);
        expect(fixture.app.groups.single.manifest?['keep'], 'metadata');
        expect(
          fixture.connections.every((connection) => !connection.closed),
          isTrue,
        );
      } finally {
        await _cleanup(tester, fixture);
      }
    },
  );

  testWidgets(
    'a group member that cannot open is reported and does not hold back '
    'the other members',
    (tester) async {
      final fixture = await _fixture();
      try {
        await tester.binding.setSurfaceSize(const Size(1280, 900));
        fixture.app.hosts
          ..clear()
          ..addAll([
            _a.copyWith(groupId: 'group'),
            _b.copyWith(groupId: 'group'),
          ]);
        fixture.app.groups.add(
          const GroupRecord(id: 'group', name: 'Production'),
        );
        fixture.app.failedHost = _a.id;
        await tester.pumpWidget(_shell(fixture.app));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('cloud_group_connect_group')),
        );
        await tester.pumpAndSettle();
        // Members open at the same time, each in its own pane: the other
        // one connects, and the reason for the refused one is on the page.
        expect(fixture.app.attempts, [_a.id, _b.id]);
        expect(fixture.calls, [_b.id]);
        expect(fixture.app.terminalTabs.map((tab) => tab.host?.id), [_b.id]);
        expect(fixture.app.terminalTabs.single.state, 'connected');
        expect(
          find.descendant(
            of: find.byType(AppNoticeCard),
            matching: find.text('Connection denied'),
          ),
          findsOneWidget,
        );
      } finally {
        await _cleanup(tester, fixture);
      }
    },
  );

  testWidgets(
    'cloud launch with another account remains pending without connecting',
    (tester) async {
      final fixture = await _fixture();
      try {
        await tester.binding.setSurfaceSize(const Size(1280, 900));
        await tester.pumpWidget(
          _shell(
            fixture.app,
            launch: FilesWindowLaunch(
              workspace: FilesWindowWorkspace.cloud,
              scopeId: _vault,
              hostId: _a.id,
              protocol: FilesWindowProtocol.sftp,
              serverNamespace: 'https://server.test',
              accountId: 'other-account',
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(fixture.calls, isEmpty);
        expect(find.byType(RemoteFileWorkspace), findsNothing);
      } finally {
        await _cleanup(tester, fixture);
      }
    },
  );
}

Widget _shell(
  AppController app, {
  FilesWindowLaunch? launch,
  LocalVaultImport? localImport,
}) => MaterialApp(
  theme: buildAppTheme(),
  home: AppShell(
    controller: app,
    filesLaunch: launch,
    localImport: localImport,
  ),
);

/// One local profile whose key is stored; records import requests.
class _RecordingLocalImport extends LocalVaultImport {
  _RecordingLocalImport(AppController app)
    : super(
        destination: AppControllerImportDestination(app),
        crypto: app.crypto,
        openStorage: () async => null,
        quarantine: DatabaseQuarantineRegistry(),
        autoResume: false,
      );

  int imports = 0;
  static final _profile = LocalImportProfile(
    profileId: '0a000000-0000-4000-8000-00000000000a',
    createdAt: DateTime.utc(2026, 11, 1),
    keyStored: true,
    journals: const [],
  );

  @override
  Future<void> refresh() async {}

  @override
  bool get loaded => true;

  @override
  List<LocalImportProfile> get profiles => [_profile];

  @override
  String? get selectedProfileId => _profile.profileId;

  @override
  LocalImportProfile? get selectedProfile => _profile;

  @override
  Future<LocalImportAccess> importProfile(
    String profileId, {
    String? password,
  }) async {
    imports++;
    return LocalImportAccess.started;
  }
}

class _Fixture {
  _Fixture(this.app, this.database, this.connections, this.calls);
  final _TestApp app;
  final ClientDatabase database;
  final List<_Connection> connections;
  final List<String> calls;
}

class _TestApp extends AppController {
  _TestApp({
    required super.sodium,
    required super.database,
    required super.secureStore,
    super.sshConnectorForTesting,
  });
  void signal() => notifyListeners();
  String? failedHost;
  final attempts = <String>[];
  int savedGroups = 0;
  @override
  Future<void> saveGroup(
    GroupRecord group, {
    bool Function()? isCurrentContext,
  }) async {
    if (isCurrentContext != null && !isCurrentContext()) {
      throw StateError('Scope changed');
    }
    savedGroups++;
    final index = groups.indexWhere((value) => value.id == group.id);
    if (index >= 0) groups[index] = group;
    notifyListeners();
  }

  @override
  Future<void> openTerminalTab(
    HostRecord host, {
    void Function(String tabId)? onTabOpened,
    bool userStarted = true,
    bool activate = true,
    HostConnectionSource? sourceOverride,
    bool remoteSpawn = true,
  }) {
    attempts.add(host.id);
    if (host.id == failedHost) {
      return Future.error(StateError('Connection denied'));
    }
    return super.openTerminalTab(
      host,
      onTabOpened: onTabOpened,
      activate: activate,
    );
  }
}

Future<_Fixture> _fixture() async {
  final sodium = await SodiumSumoInit.init();
  final database = ClientDatabase.forTesting(NativeDatabase.memory());
  final identity = DeviceIdentity.create(sodium);
  final connections = <_Connection>[];
  final calls = <String>[];
  late _Fixture fixture;
  final app =
      _TestApp(
          sodium: sodium,
          database: database,
          secureStore: ClientSecureStore(),
          sshConnectorForTesting:
              ({
                required host,
                required credential,
                required verifyHostKey,
              }) async {
                calls.add(host.id);
                final connection = _Connection();
                connections.add(connection);
                return connection;
              },
        )
        ..api = ApiClient(baseUrl: 'https://server.test')
        ..session = AuthSession(
          accountId: 'account-test',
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
          id: _vault,
          role: 'owner',
          activeKeyEpoch: '1',
          membershipVersion: '1',
        )
        ..vaults.add(
          const VaultDescriptor(
            id: _vault,
            role: 'owner',
            activeKeyEpoch: '1',
            membershipVersion: '1',
          ),
        )
        ..credentials.add(
          const CredentialRecord(
            id: 'credential',
            name: 'Credential',
            username: 'u',
          ),
        )
        ..hosts.addAll([_a, _b]);
  fixture = _Fixture(app, database, connections, calls);
  return fixture;
}

Future<void> _cleanup(WidgetTester tester, _Fixture fixture) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.runAsync(() => fixture.app.disconnectAllTerminalTabs());
  fixture.app.dispose();
  await tester.runAsync(() => fixture.database.close());
  await tester.binding.setSurfaceSize(null);
}

class _Connection implements SshConnection {
  final _output = StreamController<String>.broadcast();
  final _Client _client = _Client();
  bool closed = false;
  final _closed = Completer<void>();
  Future<void> get whenClosed => _closed.future;
  @override
  SSHClient get client => _client;
  @override
  Stream<String> get output => _output.stream;
  @override
  late final portForwards = SshPortForwardManager(_client);
  final inputs = <String>[];
  @override
  void input(String text) => inputs.add(text);
  @override
  void resize(int columns, int rows) {}
  @override
  Future<void> close() async {
    closed = true;
    if (!_closed.isCompleted) _closed.complete();
    await _output.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Client extends Fake implements SSHClient {
  @override
  Future<SftpClient> sftp() async => _Sftp();
}

class _Sftp extends Fake implements SftpClient {
  @override
  Future<SftpHandsake> get handshake async => SftpHandsake(3, const {});
  @override
  Future<List<SftpName>> listdir(String path) async => [];
  @override
  Future<void> close() async {}
}
