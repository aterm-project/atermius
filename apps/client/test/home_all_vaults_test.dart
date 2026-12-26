import 'dart:async';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/domain/connection_source.dart';
import 'package:aterm_client/domain/host_sort.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/platform/window_tab_transfer.dart';
import 'package:aterm_client/ssh/cloud_ssh.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/ui/app_shell.dart';
import 'package:aterm_client/ui/home_add_sharing_row.dart';
import 'package:aterm_client/ui/home_vault_switch.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

import 'ui_review/support.dart';

const personal = VaultDescriptor(
  id: 'personal',
  role: 'owner',
  activeKeyEpoch: '1',
  membershipVersion: '1',
);
const team = VaultDescriptor(
  id: 'team-ops',
  role: 'viewer',
  activeKeyEpoch: '1',
  membershipVersion: '1',
  canWrite: false,
);
const deleting = VaultDescriptor(
  id: 'deleting',
  role: 'owner',
  activeKeyEpoch: '1',
  membershipVersion: '1',
  status: 'deleting',
);
const privateHost = HostRecord(
  id: 'shared-id',
  name: 'Zulu',
  address: 'p.example',
  username: 'ops',
  groupId: 'g',
);
const teamHost = HostRecord(
  id: 'shared-id',
  name: 'Alpha',
  address: 't.example',
  username: 'root',
  groupId: 'g',
);
const privateGroup = GroupRecord(id: 'g', name: 'Private', color: 0x112233);
const teamGroup = GroupRecord(id: 'g', name: 'Operations', color: 0x334455);

class _App extends AppController {
  _App({
    required super.sodium,
    required super.database,
    required super.secureStore,
  });
  @override
  final vaults = [personal, team, deleting];
  final connected = <(String, String)>[];
  final loaded = <String>[];
  Completer<void>? gate;
  Completer<void>? personalGate;
  bool failTeam = false;
  bool offline = false;
  bool running = false;
  @override
  String? hostSortScopeFor(String? vaultId) => vaultId;
  @override
  ({String id, String name})? vaultOrganization(String vaultId) =>
      vaultId == team.id ? (id: 'org', name: 'Ops') : null;
  @override
  String vaultNameFor(String vaultId) =>
      vaultId == team.id ? 'Infra' : 'My machines';
  @override
  Future<HomeVaultHosts> loadHomeVault(
    VaultDescriptor vault, {
    required bool pull,
  }) async {
    loaded.add(vault.id);
    if (vault.id == 'imported') await personalGate?.future;
    await gate?.future;
    if (offline && pull) throw TimeoutException('connection lost');
    if (vault == team && failTeam) throw StateError('lost access');
    return (
      vault: vault,
      hosts: [vault == personal ? privateHost : teamHost],
      groups: [vault == personal ? privateGroup : teamGroup],
      sessions: <CloudSshSession>[
        if (running && vault == team)
          CloudSshSession.fromJson({
            'session_id': 's',
            'host_id': teamHost.id,
            'host_name': teamHost.name,
            'window_name': 'Ops',
            'state': 'running',
            'attached_devices': 1,
          }),
      ],
      joinable: const <CloudSshJoinable>[],
    );
  }

  @override
  Future<void> selectVault(String vaultId) async {
    activeVault = vaults.firstWhere((v) => v.id == vaultId);
    hosts
      ..clear()
      ..add(vaultId == personal.id ? privateHost : teamHost);
    groups
      ..clear()
      ..add(vaultId == personal.id ? privateGroup : teamGroup);
    setStage(ClientStage.workspace);
  }

  @override
  Future<Object?> selectVaultForOperation(String vaultId) async {
    await selectVault(vaultId);
    return vaultSelectionToken;
  }

  @override
  Future<void> openTerminalTab(
    HostRecord host, {
    void Function(String)? onTabOpened,
    bool userStarted = true,
    bool activate = true,
    HostConnectionSource? sourceOverride,
    bool remoteSpawn = true,
  }) async {
    connected.add((currentVaultId, host.address));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadUiFonts);
  late _App app;
  late HostSortController sort;
  setUp(() async {
    sort = HostSortController();
    HostSortController.debugInstance = sort;
    app = _App(
      sodium: await SodiumSumoInit.init(),
      database: ClientDatabase.forTesting(NativeDatabase.memory()),
      secureStore: ClientSecureStore(),
    )..page = WorkspacePage.hosts;
    await app.selectVault(personal.id);
  });
  tearDown(() async {
    app.dispose();
    await app.database.close();
    HostSortController.debugInstance = null;
  });
  test('team colors stay distinct across reordered sources and collisions', () {
    final ids = List.generate(50, (i) => 'team-$i');
    final colors = homeTeamColors(ids);
    expect(colors.values.toSet(), hasLength(ids.length));
    expect(homeTeamColors(ids.reversed), colors);
  });

  for (final v in [
    ...uiVariants.where(
      (v) => v.language == 'zh' || v.name == 'phone_narrow_ru_large',
    ),
    const UiVariant(
      'large_text_en',
      Size(1800, 900),
      TargetPlatform.macOS,
      language: 'en',
      textScale: 1.3,
    ),
    const UiVariant(
      'wide_en',
      Size(2000, 854),
      TargetPlatform.linux,
      language: 'en',
    ),
  ]) {
    testWidgets('All keeps equal IDs and groups separate ${v.name}', (
      tester,
    ) async {
      final errors = await reviewUi(
        tester,
        name: 'all_home',
        variant: v,
        home: () => AppShell(controller: app),
        act: () async {
          Future<void> tap(String key) async {
            await tester.tap(find.byKey(ValueKey(key)));
            await tester.pumpAndSettle();
          }

          expect(
            find.byKey(const ValueKey('home_organizations')),
            findsOneWidget,
          );
          final compact = v.size.width < 600;
          if (compact) {
            expect(find.byTooltip(RegExp('Ops')), findsOneWidget);
          } else {
            expect(find.text('Ops'), findsOneWidget);
          }
          Future<void> scope(String name) async {
            if (compact) await tap('home_vault_switch');
            await tap(
              compact && name == 'all' ? 'home_vault_all' : 'home_scope_$name',
            );
          }

          await tap('home_vault_switch');
          await tap('home_vault_all');
          if (v.name == 'desktop_dark_zh') {
            await tap('workspace_host_search_button');
            await tester.enterText(
              find.byKey(const ValueKey('cloud_host_search')),
              'Operations',
            );
            await tester.pumpAndSettle();
            expect(
              find.byKey(
                const ValueKey('host-search-result-team-ops/shared-id'),
              ),
              findsOneWidget,
            );
            expect(
              find.byKey(
                const ValueKey('host-search-result-personal/shared-id'),
              ),
              findsNothing,
            );
            await tester.binding.handlePopRoute();
            await tester.pumpAndSettle();
          }
          await scope('team');
          expect(find.text('Zulu'), findsNothing);
          expect(find.text('Alpha'), findsOneWidget);
          await scope('personal');
          expect(find.text('Zulu'), findsOneWidget);
          expect(find.text('Alpha'), findsNothing);
          await scope('all');
          expect(app.loaded, [team.id]);
          expect(app.currentVaultId, personal.id);
          expect(
            find.descendant(
              of: find.byType(HomeVaultSwitch),
              matching: find.text(
                tester.element(find.byType(HomeVaultSwitch)).l10n.all,
              ),
            ),
            findsOneWidget,
          );
          final field = find.byKey(const ValueKey('cloud_home_search'));
          void checkToolbar() {
            final search = tester.getRect(field);
            final input = find.descendant(
              of: field,
              matching: find.byType(EditableText),
            );
            final fill = InputDecorator.containerOf(tester.element(input))!;
            expect(fill.size.height, search.height);
            if (v.platform == TargetPlatform.android) {
              expect(
                search.height,
                greaterThanOrEqualTo(kMinInteractiveDimension),
              );
            } else if (v.textScale == 1) {
              expect(search.height, 36);
            } else {
              expect(search.height, greaterThan(36));
            }
            final picker = tester.getRect(
              find.byKey(const ValueKey('home_vault_switch')),
            );
            final row = tester.getRect(find.byType(HomeSearchRow));
            if (tester.view.physicalSize == v.size) {
              expect(picker.top, compact ? row.bottom + 8 : search.top);
            } else {
              expect(picker.top, anyOf(search.top, row.bottom + 8));
            }
            void aligned(String name, double top) {
              final rect = tester.getRect(find.byKey(ValueKey(name)));
              expect(rect.height, search.height, reason: name);
              expect(rect.top, top, reason: name);
            }

            aligned('home_host_sort', search.top);
            aligned('cloud_home_add', search.top);
            aligned('home_vault_switch', picker.top);
            aligned('home_organizations', picker.top);
            aligned('home_members', picker.top);
            aligned('home_refresh', picker.top);
            final scope = find.byType(VaultScopeSwitch);
            if (scope.evaluate().isNotEmpty) {
              final track = tester.getRect(scope);
              expect(track.height, search.height);
              expect(track.top, picker.top);
              for (final name in ['all', 'personal', 'team']) {
                final segment = tester.getRect(
                  find.byKey(ValueKey('home_scope_$name')),
                );
                expect(segment.center.dy, track.center.dy);
                expect(segment.height, track.height - 6);
              }
            }
          }

          checkToolbar();
          expect(find.byType(HomeVaultBadge), findsNWidgets(2));
          final badges = tester
              .widgetList<HomeVaultBadge>(find.byType(HomeVaultBadge))
              .toList();
          expect(badges.map((b) => b.team), [true, false]);
          expect(badges.first.label, contains('Ops'));
          sort.requested(personal.id, [privateHost.id]);
          await tester.pumpAndSettle();
          expect(
            tester
                .widgetList<HomeVaultBadge>(find.byType(HomeVaultBadge))
                .first
                .team,
            isFalse,
          );
          app.running = true;
          await app.refreshHomeVaults();
          await tester.pumpAndSettle();
          expect(
            tester
                .widgetList<HomeVaultBadge>(find.byType(HomeVaultBadge))
                .first
                .team,
            isTrue,
          );
          app.running = false;
          await app.refreshHomeVaults();
          await sort.select(HostSortOrder.nameAscending);
          await tester.pumpAndSettle();
          expect(
            tester
                .widgetList<HomeVaultBadge>(find.byType(HomeVaultBadge))
                .first
                .team,
            isTrue,
          );
          await tester.enterText(field, 'ssh root@edge.test');
          await tester.pumpAndSettle();
          checkToolbar();
          expect(
            tester
                .getRect(find.byKey(const ValueKey('quick_connect_action')))
                .top,
            greaterThan(tester.getRect(field).bottom),
          );
          await tester.enterText(field, 'Operations');
          await tester.pumpAndSettle();
          if (v.name == 'wide_en') {
            final input = tester.element(field);
            final editor = tester.widget<TextField>(field);
            expect(editor.focusNode!.hasFocus, isTrue);
            for (final width in [
              1440.0,
              1024.0,
              800.0,
              640.0,
              390.0,
              320.0,
              2000.0,
            ]) {
              tester.view.physicalSize = Size(width, v.size.height);
              await tester.pumpAndSettle();
              checkToolbar();
              expect(tester.element(field), same(input));
              expect(editor.controller!.text, 'Operations');
              expect(editor.focusNode!.hasFocus, isTrue);
              expect(tester.takeException(), isNull);
              expect(find.text('Alpha'), findsOneWidget);
            }
          }
          expect(find.text('Zulu'), findsNothing);
          expect(find.text('Alpha'), findsOneWidget);
          await tester.tap(find.text('Alpha'));
          await tester.pumpAndSettle();
          expect(app.connected, [(team.id, teamHost.address)]);
          expect(app.allHomeVaults, isTrue);
          await tester.enterText(field, '');
          await tester.pumpAndSettle();
          checkToolbar();
          await tap('home_vault_switch');
          await tap('home_vault_personal');
          expect(app.allHomeVaults, isFalse);
          expect(find.byType(HomeVaultBadge), findsNothing);
          await tap('home_vault_switch');
          await tap('home_vault_all');
          if (v.name == 'wide_en') {
            await sort.select(HostSortOrder.recentRequested);
            await tester.pumpAndSettle();
          }
        },
      );
      // AppShell unregisters the desktop transfer listener on disposal.
      // Allow its real socket and file I/O to finish before checking timers.
      var closed = false;
      final close = WindowTabTransfer.instance.close().then(
        (_) => closed = true,
      );
      for (var i = 0; i < 100 && !closed; i++) {
        await tester.pump();
        if (!closed) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
        }
      }
      expect(closed, isTrue);
      await close;
      expect(errors.where((e) => e.startsWith('EXCEPTION')), isEmpty);
    });
  }
  test(
    'a slow import does not delay the organization or change source order',
    () async {
      const imported = VaultDescriptor(
        id: 'imported',
        role: 'owner',
        activeKeyEpoch: '1',
        membershipVersion: '1',
      );
      app.vaults.insert(1, imported);
      app.personalGate = Completer<void>();
      await app.selectHomeVault(null);
      final loading = app.refreshHomeVaults();
      await Future<void>.delayed(Duration.zero);
      expect(app.loaded, [team.id, imported.id]);
      expect(app.otherHomeVaults.single.vault.id, team.id);
      expect(app.homeVaultsLoading, isTrue);
      app.filterHomeVaults(VaultScopeFilter.team);
      expect(app.visibleHomeVaultsLoading, isFalse);
      expect(app.homeVaults.single.vault.id, team.id);
      app.filterHomeVaults(VaultScopeFilter.all);
      expect(app.visibleHomeVaultsLoading, isTrue);
      app.personalGate!.complete();
      await loading;
      expect(app.homeVaults.map((item) => item.vault.id), [
        personal.id,
        imported.id,
        team.id,
      ]);
      expect(app.homeVaultsLoading, isFalse);
    },
  );

  test('scope changes reuse the catalog and exclude stale actions', () async {
    await app.selectHomeVault(null);
    await app.refreshHomeVaults();
    app.filterHomeVaults(VaultScopeFilter.personal);
    expect(app.homeVaults.single.vault.id, personal.id);
    expect(await app.resolveHomeHost(team, teamHost), isNull);
    app.filterHomeVaults(VaultScopeFilter.team);
    expect(app.homeVaults.single.vault.id, team.id);
    expect(await app.resolveHomeHost(personal, privateHost), isNull);
    expect(app.currentVaultId, personal.id);
    await app.selectHomeVault(null);
    expect(app.homeVaults, hasLength(2));
    expect(app.loaded, [team.id]);
  });

  test('automatic sync does not supersede the same pending catalog', () async {
    app.gate = Completer<void>();
    await app.selectHomeVault(null);
    final loading = app.refreshHomeVaults();
    final next = app.refreshHomeVaults();
    app.gate!.complete();
    await Future.wait([loading, next]);
    expect(app.loaded, [team.id]);
    expect(app.otherHomeVaults.single.vault.id, team.id);
  });

  test('a late result cannot restore All after switching back', () async {
    app.gate = Completer<void>();
    await app.selectHomeVault(null);
    final load = app.refreshHomeVaults();
    await app.selectHomeVault(personal.id);
    app.gate!.complete();
    await load;
    expect(app.allHomeVaults, isFalse);
    expect(app.otherHomeVaults, isEmpty);
  });
  test(
    'Home falls back to the local catalog only for transport failures',
    () async {
      await app.selectHomeVault(null);
      app.offline = true;
      await app.refreshHomeVaults(manual: true);
      expect(app.loaded, [team.id, team.id]);
      expect(app.homeVaultFailures, isEmpty);
      expect(app.visibleHomeVaultsLoading, isFalse);
      expect(app.syncDisplayStatus, 'offline');
      expect(app.otherHomeVaults.single.hosts.single, teamHost);
    },
  );

  test('a refused refresh drops old team cards', () async {
    await app.selectHomeVault(null);
    await app.refreshHomeVaults();
    expect(app.otherHomeVaults.single.hosts.single, teamHost);
    app.failTeam = true;
    await app.refreshHomeVaults();
    expect(app.otherHomeVaults, isEmpty);
    expect(app.homeVaultFailures, {team.id});
  });
}
