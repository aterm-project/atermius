import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/ssh/cloud_ssh.dart';
import 'package:aterm_client/ssh/scp_transfer_types.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/cloud_workspace/host_card.dart';
import 'package:aterm_client/ui/cloud_workspace/hosts_page.dart';
import 'package:aterm_client/ui/home_sidebar.dart';
import 'package:aterm_client/ui/ios_native/ios_group_detail_page.dart';
import 'package:aterm_client/ui/ios_native/ios_hosts_tab.dart';
import 'package:aterm_client/ui/ios_native/ios_native.dart';
import 'package:drift/native.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

import '../support/l10n_fixture.dart';

const _owner = VaultDescriptor(
  id: 'personal',
  role: 'owner',
  activeKeyEpoch: '1',
  membershipVersion: '1',
);
const _viewer = VaultDescriptor(
  id: 'team-ops',
  role: 'viewer',
  canWrite: false,
  activeKeyEpoch: '1',
  membershipVersion: '1',
);
const _primary = HostRecord(
  id: 'same-id',
  name: 'Alpha',
  address: 'alpha.test',
  groupId: 'group',
);
const _other = HostRecord(
  id: 'same-id',
  name: 'Beta',
  address: 'beta.test',
  groupId: 'group',
);

class _Controller extends AppController {
  _Controller({
    required super.sodium,
    required super.database,
    required super.secureStore,
  });

  @override
  final vaults = [_owner, _viewer];

  HostRecord otherHost = _other;

  @override
  Future<HomeVaultHosts> loadHomeVault(
    VaultDescriptor vault, {
    required bool pull,
  }) async => (
    vault: vault,
    hosts: [vault == _owner ? _primary : otherHost],
    groups: [
      GroupRecord(
        id: 'group',
        name: vault == _owner ? 'Operations' : 'Team folder',
      ),
    ],
    sessions: const <CloudSshSession>[],
    joinable: const <CloudSshJoinable>[],
  );

  @override
  Future<Object?> selectVaultForOperation(String vaultId) async {
    select(vaults.firstWhere((v) => v.id == vaultId));
    return vaultSelectionToken;
  }

  void select(VaultDescriptor vault) {
    activeVault = vault;
    hosts
      ..clear()
      ..add(vault == _owner ? _primary : otherHost);
    groups
      ..clear()
      ..add(const GroupRecord(id: 'group', name: 'Operations'));
    setStage(ClientStage.workspace);
  }
}

void main() {
  useAppLocaleFixture('en');
  late _Controller app;
  late List<(String, String, SshTransferProtocol)> files;
  late List<String> opened;
  setUp(() async {
    app = _Controller(
      sodium: await SodiumSumoInit.init(),
      database: ClientDatabase.forTesting(NativeDatabase.memory()),
      secureStore: ClientSecureStore(),
    )..select(_owner);
    files = [];
    opened = [];
  });
  tearDown(() async {
    app.dispose();
    await app.database.close();
  });

  Future<void> pump(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(375, 812);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizationSetup.delegates,
        supportedLocales: AppLocalizationSetup.locales,
        theme: buildAppTheme().copyWith(platform: TargetPlatform.iOS),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: app,
            builder: (context, _) => IosHomeShell(
              destinations: const [
                HomeDestination.hosts,
                HomeDestination.files,
              ],
              selected: app.page == WorkspacePage.sftp
                  ? HomeDestination.files
                  : HomeDestination.hosts,
              onSelect: (tab) => app.showWorkspacePage(
                tab == HomeDestination.files
                    ? WorkspacePage.sftp
                    : WorkspacePage.hosts,
              ),
              tabWrapper: (_, tab, navigator) => CloudHostsPage(
                iosNavigator: navigator,
                app: app,
                files: tab == HomeDestination.files,
                onQuickConnect: (_) {},
                onOpenWindowCombination: (_) async {},
                openingCombination: false,
                onOpenFiles: (host, protocol) async =>
                    files.add((app.currentVaultId, host.address, protocol)),
                onOpenGroup: (group) async => opened.add(group.id),
                onSaveGroupLayout: (_) async {},
                onResetGroupLayout: (_) async {},
              ),
              tabBuilder: (_, tab) =>
                  IosHostsTab(files: tab == HomeDestination.files),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String id) async {
    await tester.tap(find.byKey(ValueKey(id)));
    await tester.pumpAndSettle();
  }

  testWidgets('live cloud folders keep the iPhone tab navigation stack', (
    tester,
  ) async {
    await pump(tester);
    expect(find.byType(CloudHostCard), findsNothing);
    expect(find.byType(CupertinoSearchTextField), findsOneWidget);
    expect(find.byType(IosHostRow), findsOneWidget);
    await tap(tester, 'cloud_host_group_group');
    expect(find.byType(IosGroupDetailPage), findsOneWidget);
    await tap(tester, 'ios_group_connect_all_group');
    expect(opened, ['group']);
    app.hosts[0] = _primary.copyWith(name: 'Renamed');
    app.setStage(ClientStage.workspace);
    await tester.pumpAndSettle();
    expect(find.text('Renamed'), findsOneWidget);
    await tap(tester, 'ios_tab_files');
    expect(find.byKey(const ValueKey('cloud_files_search')), findsOneWidget);
    await tap(tester, 'cloud_host_same-id');
    expect(find.byType(CupertinoActionSheet), findsOneWidget);
    await tap(tester, 'files-open-scp');
    expect(files, [(_owner.id, _primary.address, SshTransferProtocol.scp)]);
    await tap(tester, 'ios_tab_hosts');
    expect(find.byType(IosGroupDetailPage), findsOneWidget);
    await tap(tester, 'ios_tab_hosts');
    expect(find.byType(IosGroupDetailPage), findsNothing);
  });

  testWidgets('Add group opens an iPhone sheet with the cloud form fields', (
    tester,
  ) async {
    await pump(tester);
    await tap(tester, 'ios_hosts_add_button');
    await tap(tester, 'ios_menu_cloud_add_group');
    expect(find.byType(IosSheetScaffold), findsOneWidget);
    expect(find.byKey(const ValueKey('server_group_parent')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('server_group_default_credential')),
      findsOneWidget,
    );
    await tap(tester, 'server_group_cancel');
    expect(find.byType(IosSheetScaffold), findsNothing);
  });

  testWidgets('read-only cloud rows and groups offer no write gestures', (
    tester,
  ) async {
    app.select(_viewer);
    await pump(tester);
    final cell = tester.widget<IosSwipeActionCell>(
      find.descendant(
        of: find.byType(IosHostRow),
        matching: find.byType(IosSwipeActionCell),
      ),
    );
    expect(cell.trailing, isEmpty);
    expect(find.byKey(const ValueKey('ios_host_info_same-id')), findsNothing);
    final data = tester
        .widget<IosWorkspaceScope>(find.byType(IosWorkspaceScope))
        .data;
    expect(data.editGroup, isNull);
    expect(data.deleteGroup, isNull);
    expect(
      data.addMenu
          .expand((section) => section)
          .where((action) => action.enabled),
      isEmpty,
    );
    expect(
      data.hostActions(_other).where((a) => a.enabled && a.destructive),
      isEmpty,
    );
    await tap(tester, 'ios_tab_files');
    await tap(tester, 'cloud_host_same-id');
    app.select(_owner);
    await tester.pumpAndSettle();
    await tap(tester, 'files-open-sftp');
    expect(
      files,
      isEmpty,
      reason: 'The file engine prompt belonged to another Vault.',
    );
  });

  testWidgets(
    'Vault picker keeps identical copied records independently writable',
    (tester) async {
      app.otherHost = _primary;
      await pump(tester);
      await tap(tester, 'home_vault_switch');
      await tap(tester, 'ios_menu_cloud-vault-all');
      expect(find.byType(IosHostRow), findsNWidgets(2));
      final rows = tester.widgetList<IosHostRow>(find.byType(IosHostRow));
      expect(rows.where((r) => r.canWrite), hasLength(1));
      rows.singleWhere((r) => !r.canWrite).onOpenFiles!();
      await tester.pumpAndSettle();
      expect(files, [(_viewer.id, _primary.address, SshTransferProtocol.sftp)]);
    },
  );

  testWidgets(
    'mixed Vault search and SFTP retain the exact source of equal host IDs',
    (tester) async {
      await app.selectHomeVault(null);
      await pump(tester);
      expect(find.byType(IosHostRow), findsNWidgets(2));
      expect(
        find.byKey(const ValueKey('ios_host_info_same-id')),
        findsOneWidget,
      );
      // The Cupertino search header intercepts the first tap to expand.
      await tester.tapAt(
        tester.getCenter(find.byKey(const ValueKey('cloud_home_search'))),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('cloud_home_search')),
        'Team folder',
      );
      await tester.pumpAndSettle();
      final scope = tester
          .widget<IosWorkspaceScope>(find.byType(IosWorkspaceScope))
          .data;
      expect(scope.search.text, 'Team folder');
      expect(scope.hostGroupLabel!(_primary), 'Operations');
      expect(scope.hostGroupLabel!(_other), 'Team folder');
      expect(find.text('Alpha'), findsNothing);
      expect(find.text('Beta'), findsOneWidget);
      final row = tester.widget<IosHostRow>(find.byType(IosHostRow));
      expect(row.canWrite, isFalse);
      row.onOpenFiles!();
      await tester.pumpAndSettle();
      expect(files, [(_viewer.id, _other.address, SshTransferProtocol.sftp)]);
    },
  );
}
