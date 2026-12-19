import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/domain/connection_source.dart';
import 'package:aterm_client/domain/host_sort.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/ui/app_shell.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/host_editor_panel.dart';
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

const _rdpEndpoint = HostEndpoint(
  protocol: HostProtocol.rdp,
  username: 'Administrator',
  login: HostLogin(kind: AuthKind.password, password: 'rdp-secret'),
);

const _ssh = HostRecord(
  id: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  name: 'Workstation',
  address: '10.0.0.5',
  username: 'root',
  login: HostLogin(kind: AuthKind.password, password: 'ssh-secret'),
);

class _Controller extends AppController {
  _Controller({
    required super.sodium,
    required super.database,
    required super.secureStore,
  });

  final opened = <HostRecord>[];
  final edits = <({HostRecord original, HostRecord edited})>[];
  final created = <HostRecord>[];
  final deleted = <String>[];

  void refresh() => notifyListeners();

  @override
  bool get cloudSshAvailable => false;

  @override
  bool canStartCloudSsh(HostRecord host) => false;

  @override
  bool serverSourceAvailable(HostProtocol protocol) => false;

  @override
  Future<void> openTerminalTab(
    HostRecord host, {
    void Function(String tabId)? onTabOpened,
    bool userStarted = true,
    bool activate = true,
    HostConnectionSource? sourceOverride,
    bool remoteSpawn = true,
  }) async {
    opened.add(host);
  }

  @override
  Future<void> saveHost(HostRecord host) async {
    created.add(host);
    hosts.add(host.canonical);
    notifyListeners();
  }

  @override
  Future<void> saveHostFromEditor({
    required HostRecord original,
    required HostRecord edited,
  }) async {
    edits.add((original: original, edited: edited));
    final index = hosts.indexWhere((host) => host.id == original.id);
    hosts[index] = edited.canonical;
    notifyListeners();
  }

  @override
  Future<void> deleteHost(HostRecord host) async {
    deleted.add(host.id);
    hosts.removeWhere((candidate) => candidate.id == host.id);
    notifyListeners();
  }
}

void main() {
  Future<_Controller> mount(
    WidgetTester tester,
    List<HostRecord> hosts,
  ) async {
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
    app.hosts.addAll(hosts);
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

  Finder card(String id) => find.byKey(ValueKey('host_connect_$id'));

  testWidgets('a multi-protocol card shows its protocols and opens each', (
    tester,
  ) async {
    final host = _ssh.withEndpoint(_rdpEndpoint);
    final app = await mount(tester, [host]);
    expect(find.byKey(ValueKey('host-protocols-${host.id}')), findsOne);

    await tester.tap(card(host.id), buttons: kSecondaryMouseButton);
    await tester.pumpAndSettle();
    expect(find.text('Open with SSH'), findsNothing);
    await tester.tap(find.text('Open with RDP'));
    await tester.pumpAndSettle();
    final view = app.opened.single;
    expect(view.id, host.id);
    expect(view.protocol, HostProtocol.rdp);
    expect(view.username, 'Administrator');
    expect(view.login?.password, 'rdp-secret');
    expect(view.toJson(), host.toJson());

    // The RDP badge opens RDP as well.
    await tester.tap(
      find.byKey(ValueKey('host-protocol-badge-${host.id}-rdp')),
    );
    await tester.pumpAndSettle();
    expect(app.opened.last.protocol, HostProtocol.rdp);
  });

  testWidgets('SSH-only actions follow SSH support, not the default', (
    tester,
  ) async {
    final rdpFirst = _ssh.withEndpoint(_rdpEndpoint).withDefaultProtocol(
      HostProtocol.rdp,
    );
    await mount(tester, [rdpFirst]);
    await tester.tap(card(rdpFirst.id), buttons: kSecondaryMouseButton);
    await tester.pumpAndSettle();
    final sftp = tester.widget<PopupMenuItem<Object?>>(
      find.ancestor(
        of: find.text('SFTP file manager'),
        matching: find.byWidgetPredicate((w) => w is PopupMenuItem),
      ),
    );
    expect(sftp.enabled, isTrue);
    expect(find.text('Open with SSH'), findsOne);
  });

  testWidgets('a new host at a saved address can join that host', (
    tester,
  ) async {
    final app = await mount(tester, [_ssh]);
    await tester.tap(find.byKey(const ValueKey('cloud_home_add')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('cloud_home_add_rdp')).last);
    await tester.pumpAndSettle();
    expect(find.byType(HostEditorPanel), findsOne);
    await tester.enterText(
      find.byKey(const ValueKey('host_editor_name')),
      'Workstation desktop',
    );
    await tester.enterText(
      find.byKey(const ValueKey('host_editor_address')),
      '10.0.0.5',
    );
    final username = find.byKey(const ValueKey('host_editor_username'));
    if (username.evaluate().isNotEmpty) {
      await tester.enterText(username, 'Administrator');
    }
    final save = find.byKey(const ValueKey('host_editor_save'));
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('same-address-host-prompt')), findsOne);
    expect(find.text('Add RDP to “Workstation”'), findsOne);
    await tester.tap(find.byKey(ValueKey('same-address-add-${_ssh.id}')));
    await tester.pumpAndSettle();

    expect(app.created, isEmpty);
    expect(app.hosts, hasLength(1));
    final merged = app.hosts.single;
    expect(merged.id, _ssh.id);
    expect(merged.name, 'Workstation');
    expect(merged.protocols, [HostProtocol.ssh, HostProtocol.rdp]);
    expect(merged.endpointFor(HostProtocol.ssh), _ssh.activeEndpoint);
    expect(merged.endpointFor(HostProtocol.rdp)!.port, 3389);
  });

  testWidgets('cancelling the prompt returns to the editor', (tester) async {
    final app = await mount(tester, [_ssh]);
    await tester.tap(find.byKey(const ValueKey('cloud_home_add')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('cloud_home_add_vnc')).last);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('host_editor_name')),
      'Screen',
    );
    await tester.enterText(
      find.byKey(const ValueKey('host_editor_address')),
      '10.0.0.5',
    );
    final save = find.byKey(const ValueKey('host_editor_save'));
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('same-address-cancel')));
    await tester.pumpAndSettle();
    // Back in the editor with what was typed.
    expect(find.byType(HostEditorPanel), findsOne);
    expect(find.text('Screen'), findsOne);
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('same-address-separate')));
    await tester.pumpAndSettle();
    expect(app.created.single.name, 'Screen');
    expect(app.created.single.protocol, HostProtocol.vnc);
    expect(app.hosts, hasLength(2));
    expect(app.hosts.first, _ssh);
  });

  testWidgets('hosts with the same address merge from the menus', (
    tester,
  ) async {
    const rdp = HostRecord(
      id: 'dddddddd-dddd-4ddd-8ddd-dddddddddddd',
      name: 'Workstation RDP',
      address: '10.0.0.5',
      protocol: HostProtocol.rdp,
      username: 'Administrator',
      tags: ['desk'],
    );
    const through = HostRecord(
      id: 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
      name: 'Behind',
      address: '10.9.9.9',
      protocol: HostProtocol.rdp,
      jumpHostId: 'ffffffff-ffff-4fff-8fff-ffffffffffff',
    );
    const sshJump = HostRecord(
      id: 'ffffffff-ffff-4fff-8fff-ffffffffffff',
      name: 'Workstation jump',
      address: '10.0.0.5',
      port: 2200,
      username: 'jump',
    );
    final app = await mount(tester, [_ssh, rdp, through]);
    // The sort menu offers the merge while two Hosts share an address.
    await tester.tap(find.byKey(const ValueKey('home_host_sort')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('home_host_merge_same_address')),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('merge-hosts-dialog')), findsOne);
    expect(find.text('Adds RDP from “Workstation RDP”'), findsOne);
    await tester.tap(find.byKey(const ValueKey('merge-hosts-confirm')));
    await tester.pumpAndSettle();

    expect(app.deleted, [rdp.id]);
    final merged = app.hosts.firstWhere((host) => host.id == _ssh.id);
    expect(merged.protocols, [HostProtocol.ssh, HostProtocol.rdp]);
    expect(merged.endpointFor(HostProtocol.ssh), _ssh.activeEndpoint);
    expect(merged.endpointFor(HostProtocol.rdp), rdp.activeEndpoint);
    expect(merged.tags, ['desk']);
    expect(find.text('Merged into “Workstation”'), findsOne);

    // Nothing left to merge: the entry is gone (once the notice is).
    await tester.pump(const Duration(seconds: 8));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('home_host_sort')));
    await tester.pumpAndSettle();
    expect(find.byType(CheckedPopupMenuItem<HostSortOrder>), findsWidgets);
    expect(
      find.byKey(const ValueKey('home_host_merge_same_address')),
      findsNothing,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    // A Host's own menu merges its address; Jump Host referrers follow.
    app.hosts
      ..clear()
      ..addAll([rdp, sshJump, through]);
    app.refresh();
    await tester.pumpAndSettle();
    await tester.tap(card(rdp.id), buttons: kSecondaryMouseButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Merge with hosts at this address'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('merge-hosts-confirm')));
    await tester.pumpAndSettle();
    expect(app.deleted.last, sshJump.id);
    final second = app.hosts.firstWhere((host) => host.id == rdp.id);
    expect(second.defaultProtocol, HostProtocol.rdp);
    expect(second.endpointFor(HostProtocol.ssh)!.port, 2200);
    expect(
      app.hosts.firstWhere((host) => host.id == through.id).jumpHostId,
      rdp.id,
    );
  });
}
