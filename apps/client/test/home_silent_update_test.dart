// Home stays as it is while its records are read again: a membership refresh
// (every 45 seconds of automatic sync), a switch of the selected Vault and the
// refresh of the other Vaults replace the cards, they never blank the page.
import 'dart:async';
import 'dart:typed_data';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/domain/host_sort.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/src/controller/vault/workspace_keys.dart';
import 'package:aterm_client/ssh/cloud_ssh.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/sync/sync_repository.dart';
import 'package:aterm_client/ui/cloud_workspace/hosts_page.dart';
import 'package:aterm_client/ui/cloud_workspace/page_widgets.dart';
import 'package:aterm_client/ui/host_card_motion.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sodium/sodium_sumo.dart';

import 'support/l10n_fixture.dart';

const _first = '11111111-1111-4111-8111-111111111111';
const _second = '22222222-2222-4222-8222-222222222222';
const _space = '33333333-3333-4333-8333-333333333333';

/// A new descriptor every time, as every answer of the server brings one.
VaultDescriptor _vault(String id, {bool canWrite = true}) => VaultDescriptor(
  id: id,
  role: 'owner',
  activeKeyEpoch: '1',
  membershipVersion: '1',
  canWrite: canWrite,
);

HostRecord _host(String vaultId, int index) => HostRecord(
  id: '${vaultId.substring(0, 8)}-0000-4000-8000-${'$index'.padLeft(12, '0')}',
  name: '${vaultId == _first ? 'alpha' : 'beta'}-$index',
  address: '10.0.0.$index',
  username: 'ops',
);

class _App extends AppController {
  _App(SodiumSumo sodium, ClientDatabase database, this.count)
    : super(
        sodium: sodium,
        database: database,
        secureStore: ClientSecureStore(),
        repositoryForTesting: null,
        loadRecordsForTesting: null,
      ) {
    api = ApiClient(
      baseUrl: 'https://home.test',
      client: MockClient((_) async => http.Response('{}', 503)),
    );
    identity = DeviceIdentity.create(sodium);
    session = AuthSession(
      accountId: 'account',
      accessToken: 'access',
      expiresIn: 900,
      refreshToken: 'refresh',
      deviceId: identity!.deviceId,
      vaults: const [],
    );
    vaultCatalog.descriptors = [_vault(_first), _vault(_second)];
    activeVault = vaultCatalog.descriptors.first;
    WorkspaceKeys.of(this).vaults.replace({
      for (final id in [_first, _second]) id: Uint8List(32),
    }, const {});
    stage = ClientStage.workspace;
    page = WorkspacePage.hosts;
  }

  final int count;

  /// Holds the read of the selected Vault's records.
  Completer<void>? reading;
  Completer<void>? otherReading;
  bool refused = false;
  final loaded = <String>[];

  void replaceVaults(List<VaultDescriptor> next) =>
      vaultCatalog.descriptors = next;
  void reselect() {
    selectionGenerationCounter++;
    notifyListeners();
  }

  void lockHome() {
    clearHomeVaults();
    workspaceLocked = true;
  }

  @override
  ({String id, String name})? vaultOrganization(String vaultId) => null;

  @override
  Future<void> loadShellHistorySyncPreference({
    bool Function()? isCurrent,
  }) async {}

  @override
  Future<void> loadVaults(
    AuthSession? auth, {
    String? preferredVaultId,
    Object? expectedSelection,
  }) async {
    vaultLoadGeneration++;
    vaultCatalog.descriptors = [_vault(_first), _vault(_second)];
    activeVault = vaults.firstWhere((v) => v.id == preferredVaultId);
  }

  @override
  Future<void> buildRepository({
    bool waitForPreviousRepositoryDrain = true,
    int? expectedVaultSelectionGeneration,
  }) async {
    WorkspaceKeys.of(this).repository = SyncRepository(
      api: api!,
      database: database,
      crypto: VaultCrypto(sodium),
      identity: identity!,
      serverSpaceId: _space,
      instanceId: _space,
      vaultId: activeVault!.id,
      keyEpoch: '1',
      membershipVersion: '1',
      serverGeneration: _space,
      vaultKey: Uint8List(32),
      canWrite: true,
    );
  }

  @override
  Future<List<Map<String, dynamic>>> Function(SyncRepository repository)?
  get loadRecordsForTesting => (repository) async {
    await reading?.future;
    if (refused) throw StateError('records cannot be read');
    return [
      for (var i = 0; i < count; i++)
        {
          ..._host(repository.vaultId, i).toJson(),
          'type': 'host',
          '_record_id': _host(repository.vaultId, i).id,
          '_revision_id': 'r1',
        },
    ];
  };

  @override
  Future<void> refreshSyncStatus({bool keepStatus = false}) async {}

  @override
  void startSyncHints() {}

  @override
  void startVaultPresence() {}

  @override
  Future<HomeVaultHosts> loadHomeVault(
    VaultDescriptor vault, {
    required bool pull,
  }) async {
    loaded.add(vault.id);
    await otherReading?.future;
    if (refused) throw StateError('refused');
    return (
      vault: vault,
      hosts: [
        for (var i = 0; i < count; i++)
          _host(vault.id, i).copyWith(revisionId: 'r1'),
      ],
      groups: const <GroupRecord>[],
      sessions: const <CloudSshSession>[],
      joinable: const <CloudSshJoinable>[],
    );
  }
}

List<String> _names(AppController app) => [
  for (final vault in app.homeVaults)
    for (final host in vault.hosts) host.name,
]..sort();

void main() {
  useAppLocaleFixture('en');
  TestWidgetsFlutterBinding.ensureInitialized();
  late SodiumSumo sodium;
  late ClientDatabase database;
  setUpAll(() async => sodium = await SodiumSumoInit.init());
  setUp(() {
    database = ClientDatabase.forTesting(NativeDatabase.memory());
    HostSortController.debugInstance = HostSortController()
      ..order = HostSortOrder.nameAscending;
  });
  tearDown(() async {
    HostSortController.debugInstance = null;
    await database.close();
  });

  Future<_App> open({int count = 2}) async {
    final app = _App(sodium, database, count);
    await app.buildRepository();
    await app.reloadRecords();
    return app;
  }

  /// Everything Home showed at any notification until [work] ended.
  Future<Set<String>> watch(_App app, Future<void> Function() work) async {
    final seen = <String>{};
    void record() => seen.add(_names(app).join(' '));
    app.addListener(record);
    try {
      await work();
    } finally {
      app.removeListener(record);
    }
    record();
    return seen;
  }

  Future<void> settle() async {
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  test('a membership refresh keeps the cards of the selected Vault', () async {
    final app = await open();
    final seen = await watch(app, () async {
      app.reading = Completer<void>();
      final refresh = app.reloadVaultsForTesting();
      await settle();
      expect(app.hosts, isEmpty, reason: 'the projection is being read');
      expect(app.homeRecordsLoading, isTrue);
      expect(app.homeRecords.hosts, hasLength(2));
      app.notifyListeners();
      var settled = false;
      unawaited(app.homeRecordsSettled.then((_) => settled = true));
      await settle();
      expect(settled, isFalse);
      app.reading!.complete();
      await refresh;
      await settle();
      expect(settled, isTrue);
    });
    expect(seen, {'alpha-0 alpha-1'});
    expect(app.homeRecordsLoading, isFalse);
    expect(app.homeRecords.hosts, same(app.hosts));
    app.dispose();
  });

  test('"All" keeps every card through refresh and Vault switch', () async {
    final app = await open();
    await app.selectHomeVault(null);
    await app.refreshHomeVaults();
    const all = 'alpha-0 alpha-1 beta-0 beta-1';
    expect(_names(app).join(' '), all);
    final seen = await watch(app, () async {
      // New descriptors, then the read of the others that follows.
      await app.reloadVaultsForTesting();
      app.otherReading = Completer<void>();
      final others = app.refreshHomeVaults();
      expect(app.homeVaultsLoading, isTrue);
      expect(
        app.visibleHomeVaultsLoading,
        isFalse,
        reason: 'a refresh nobody asked for is silent',
      );
      app.otherReading!.complete();
      await others;

      // A card of another Vault selects that Vault first.
      app.reading = Completer<void>();
      final other = app.vaults.last;
      final opening = app.resolveHomeHost(
        other,
        _host(_second, 1).copyWith(revisionId: 'r1'),
      );
      await settle();
      expect(app.currentVaultId, _second);
      expect(app.hosts, isEmpty);
      app.notifyListeners();
      app.reading!.complete();
      expect((await opening)?.name, 'beta-1');
      await app.refreshHomeVaults();
    });
    expect(seen, {all});
    expect(app.homeVaultFailures, isEmpty);
    app.dispose();
  });

  test('only an explicit or a first load shows progress', () async {
    final app = await open();
    app.otherReading = Completer<void>();
    await app.selectHomeVault(null);
    var refresh = app.refreshHomeVaults();
    expect(app.visibleHomeVaultsLoading, isTrue, reason: 'nothing shown yet');
    app.otherReading!.complete();
    await refresh;
    app.otherReading = Completer<void>();
    refresh = app.refreshHomeVaults(manual: true);
    expect(app.visibleHomeVaultsLoading, isTrue, reason: 'asked for');
    app.otherReading!.complete();
    await refresh;
    expect(app.visibleHomeVaultsLoading, isFalse);
    app.dispose();
  });

  test('a Vault that is gone or refused leaves no card behind', () async {
    final app = await open();
    await app.selectHomeVault(null);
    await app.refreshHomeVaults();
    app.replaceVaults([app.activeVault!, _vault('other')]);
    expect(_names(app), ['alpha-0', 'alpha-1']);
    app.replaceVaults([app.activeVault!, _vault(_second)]);
    app.refused = true;
    await app.refreshHomeVaults();
    expect(_names(app), ['alpha-0', 'alpha-1']);
    expect(app.homeVaultFailures, {_second});
    app.dispose();
  });

  test('a failed read does not leave old cards on Home', () async {
    final app = await open();
    app.refused = true;
    await expectLater(app.reloadVaultsForTesting(), throwsStateError);
    expect(app.homeRecordsLoading, isFalse);
    expect(app.homeRecords.hosts, isEmpty);
    app.dispose();
  });

  test('locking drops what Home kept', () async {
    final app = await open();
    await app.selectHomeVault(null);
    await app.refreshHomeVaults();
    app.reading = Completer<void>();
    final refresh = app.reloadVaultsForTesting();
    await settle();
    expect(app.homeRecords.hosts, isNotEmpty);
    app.lockHome();
    expect(app.homeRecords.hosts, isEmpty);
    expect(app.homeVaults.expand((vault) => vault.hosts), isEmpty);
    await app.homeRecordsSettled;
    app.reading!.complete();
    await refresh;
    app.dispose();
  });

  testWidgets('the page neither blanks, remounts nor scrolls back', (
    tester,
  ) async {
    tester.view
      ..physicalSize = const Size(1000, 600)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final app = (await tester.runAsync(() => open(count: 60)))!;
    final connected = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListenableBuilder(
            listenable: app,
            builder: (context, _) => CloudHostsPage(
              app: app,
              onQuickConnect: (_) {},
              onOpenWindowCombination: (_) async {},
              openingCombination: false,
              onOpenFiles: (host, _) async => connected.add(host.name),
              onOpenGroup: (_) async {},
              onSaveGroupLayout: (_) async {},
              onResetGroupLayout: (_) async {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final scroll = tester.state<ScrollableState>(
      find
          .descendant(
            of: find.byType(CustomScrollView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    scroll.position.jumpTo(300);
    await tester.pump();
    final shown = tester
        .widgetList<Text>(find.textContaining('alpha-'))
        .map((text) => text.data)
        .toList();
    expect(shown, isNotEmpty);

    app.reading = Completer<void>();
    late Future<void> refresh;
    await tester.runAsync(() async {
      refresh = app.reloadVaultsForTesting();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    expect(app.hosts, isEmpty);
    app.notifyListeners();
    await tester.pump();
    expect(find.byType(WorkspaceEmptyState), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(
      tester
          .widgetList<Text>(find.textContaining('alpha-'))
          .map((text) => text.data),
      shown,
    );
    app.reading!.complete();
    await tester.runAsync(() => refresh);
    // A new selection generation (a Vault switch and back) as well.
    app.reselect();
    await tester.pumpAndSettle();
    expect(scroll.mounted, isTrue);
    expect(scroll.position.pixels, 300);

    // Sorted the other way: a card on its way is hit where it is painted,
    // also beyond the bounds of its final place.
    scroll.position.jumpTo(0);
    await tester.pumpAndSettle();
    final cards = find.descendant(
      of: find.byType(HostCardMotion),
      matching: find.byType(InkWell),
    );
    final place = tester.getRect(cards.first);
    HostSortController.instance.order = HostSortOrder.nameDescending;
    app.notifyListeners();
    await tester.pump();
    final painted = tester.getRect(cards.first);
    expect(painted.top, greaterThan(place.top + 4));
    final hit = tester.hitTestOnBinding(painted.bottomCenter.translate(0, -2));
    expect(
      hit.path.map((entry) => entry.target),
      contains(tester.renderObject(cards.first)),
    );
    await tester.pumpAndSettle();
    expect(tester.getRect(cards.first), place);
    await tester.pumpWidget(const SizedBox.shrink());
    app.dispose();
    await tester.pump(const Duration(seconds: 1));
  });
}
