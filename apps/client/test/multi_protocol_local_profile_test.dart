import 'dart:async';
import 'dart:io';

import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/domain/host_merge.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/platform/native_coordination.dart';
import 'package:aterm_client/storage/database_quarantine.dart';
import 'package:aterm_client/storage/local_host_repository.dart';
import 'package:aterm_client/storage/local_profile_catalog.dart';
import 'package:aterm_client/storage/local_profile_host_merge.dart';
import 'package:aterm_client/storage/local_profile_service.dart';
import 'package:aterm_client/storage/local_vault_database.dart';
import 'package:aterm_client/telnet/telnet_transport.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/local_profile_flow.dart';
import 'package:aterm_client/ui/workspace_tab_bar.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';
import 'package:uuid/uuid.dart';
import 'package:xterm/xterm.dart';

import 'support/l10n_fixture.dart';

const _password = 'correct horse battery staple';
const _sshSecret = 'ssh-only-secret';
const _rdpSecret = 'rdp-only-secret';

class _MemoryChannel implements TelnetByteChannel {
  final StreamController<Uint8List> incoming = StreamController<Uint8List>();
  final List<int> sent = [];

  @override
  Stream<Uint8List> get stream => incoming.stream;

  @override
  void add(Uint8List bytes) => sent.addAll(bytes);

  @override
  Future<void> close() async {
    if (!incoming.isClosed) unawaited(incoming.close());
  }
}

const _sshLogin = HostLogin(kind: AuthKind.password, password: _sshSecret);
const _rdpLogin = HostLogin(kind: AuthKind.password, password: _rdpSecret);

/// One machine: SSH by default, RDP and Telnet on their own ports and
/// logins.
HostRecord _workstation(String id) => HostRecord(
  id: id,
  name: 'Workstation',
  address: '192.0.2.40',
  username: 'root',
  login: _sshLogin,
  otherEndpoints: const [
    HostEndpoint(
      protocol: HostProtocol.rdp,
      username: 'Administrator',
      login: _rdpLogin,
    ),
    HostEndpoint(protocol: HostProtocol.telnet, port: 2323),
  ],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useAppLocaleFixture('en');

  late VaultCrypto crypto;

  setUpAll(() async {
    crypto = VaultCrypto(await SodiumSumoInit.init());
  });

  group('adding protocols to a saved Host', () {
    const ssh = HostRecord(
      id: 'ssh-host',
      name: 'Server',
      address: '10.0.0.5',
      username: 'root',
      login: _sshLogin,
      tags: ['lab'],
      revisionId: 'rev-1',
    );

    test('adds the new protocol and keeps the saved Host as it is', () {
      const draft = HostRecord(
        id: 'draft',
        name: 'Desktop',
        address: '10.0.0.5',
        protocol: HostProtocol.rdp,
        username: 'Administrator',
        login: _rdpLogin,
        tags: ['windows'],
        manifest: {
          'rdp_settings_v1': {'width': 1280},
        },
      );
      final merged = localHostWithAddedProtocols(ssh, draft)!;
      expect(merged.id, 'ssh-host');
      expect(merged.revisionId, 'rev-1');
      expect(merged.name, 'Server');
      expect(merged.defaultProtocol, HostProtocol.ssh);
      expect(merged.protocols, [HostProtocol.ssh, HostProtocol.rdp]);
      expect(merged.login, _sshLogin);
      final rdp = merged.forProtocol(HostProtocol.rdp);
      expect(rdp.port, 3389);
      expect(rdp.username, 'Administrator');
      expect(rdp.login, _rdpLogin);
      expect(merged.tags, ['lab', 'windows']);
      expect(merged.manifest?['rdp_settings_v1'], {'width': 1280});
      expect(merged.validate(), isNull);
    });

    test('never replaces a login the saved Host already has', () {
      const draft = HostRecord(
        id: 'draft',
        name: 'Server',
        address: '10.0.0.5',
        username: 'other',
        login: HostLogin(kind: AuthKind.password, password: 'new'),
        otherEndpoints: [HostEndpoint(protocol: HostProtocol.vnc, port: 5901)],
      );
      final merged = localHostWithAddedProtocols(ssh, draft)!;
      expect(merged.protocols, [HostProtocol.ssh, HostProtocol.vnc]);
      expect(merged.username, 'root');
      expect(merged.login, _sshLogin);
      expect(merged.forProtocol(HostProtocol.vnc).port, 5901);
    });

    test('adds nothing for an offered protocol or another address', () {
      expect(
        localHostWithAddedProtocols(
          ssh,
          ssh.copyWith(name: 'Again', username: 'admin'),
        ),
        isNull,
      );
      expect(
        localHostWithAddedProtocols(
          ssh,
          const HostRecord(
            id: 'draft',
            name: 'Elsewhere',
            address: '10.0.0.6',
            protocol: HostProtocol.rdp,
          ),
        ),
        isNull,
      );
    });

    test('a protocol view of the saved Host keeps its default', () {
      final multi = _workstation('w').copyWith(revisionId: 'rev-2');
      const draft = HostRecord(
        id: 'draft',
        name: 'Workstation',
        address: '192.0.2.40',
        protocol: HostProtocol.vnc,
      );
      final merged = localHostWithAddedProtocols(
        multi.forProtocol(HostProtocol.rdp),
        draft,
      )!;
      expect(merged.isProtocolView, isFalse);
      expect(merged.defaultProtocol, HostProtocol.ssh);
      expect(merged.protocols, [
        HostProtocol.ssh,
        HostProtocol.rdp,
        HostProtocol.vnc,
        HostProtocol.telnet,
      ]);
    });
  });

  group('local repository', () {
    late Directory directory;
    late LocalProfileCatalog catalog;
    late LocalProfileService service;
    late UnlockedLocalProfile profile;
    late LocalVaultDatabase database;
    late LocalHostRepository repository;

    Future<LocalHostRepository> open() async {
      final record = profile.record;
      database = await LocalVaultDatabase.openForTesting(
        executor: NativeDatabase(File('${directory.path}/vault.sqlite')),
        profileId: record.profileId,
        localDataDomainId: record.localDataDomainId,
        localVaultId: record.localVaultId,
      );
      return LocalHostRepository(
        database: database,
        profile: profile,
        crypto: crypto,
      );
    }

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('atermius-mp-local-');
      catalog = LocalProfileCatalog.forTesting(
        NativeDatabase(File('${directory.path}/catalog.sqlite')),
      );
      service = LocalProfileService(catalog: catalog, crypto: crypto);
      profile = await service.create(password: _password);
      repository = await open();
    });

    tearDown(() async {
      await database.close();
      await profile.lock();
      await catalog.close();
      if (await directory.exists()) await directory.delete(recursive: true);
    });

    test('a multi-protocol Host round-trips with every endpoint', () async {
      final saved = await repository.createHost(_workstation('draft'));
      await database.close();
      repository = await open();
      final reopened = (await repository.listHosts()).single;
      expect(reopened.id, saved.id);
      expect(reopened.defaultProtocol, HostProtocol.ssh);
      expect(reopened.protocols, [
        HostProtocol.ssh,
        HostProtocol.rdp,
        HostProtocol.telnet,
      ]);
      expect(reopened.login, _sshLogin);
      expect(reopened.forProtocol(HostProtocol.rdp).login, _rdpLogin);
      expect(reopened.forProtocol(HostProtocol.telnet).port, 2323);
      // Each protocol resolves its own login, never another one's.
      final rdp = await repository.resolveCredentialForHost(
        reopened.forProtocol(HostProtocol.rdp),
      );
      expect(rdp?.secret, _rdpSecret);
      expect(rdp?.username, 'Administrator');
      final ssh = await repository.resolveCredentialForHost(reopened);
      expect(ssh?.secret, _sshSecret);

      // Saving a protocol view stores the whole Host, default unchanged.
      final rdpView = reopened.forProtocol(HostProtocol.rdp);
      await repository.updateHost(
        host: rdpView.copyWith(port: 3390),
        baseRevisionId: reopened.revisionId!,
      );
      final updated = (await repository.getHost(saved.id))!;
      expect(updated.defaultProtocol, HostProtocol.ssh);
      expect(updated.port, 22);
      expect(updated.forProtocol(HostProtocol.rdp).port, 3390);
      expect(updated.supports(HostProtocol.telnet), isTrue);
    });

    test('a merge adds the protocols and repoints Jump Hosts', () async {
      final sshHost = await repository.createHost(
        const HostRecord(
          id: 'draft',
          name: 'Server SSH',
          address: '10.0.0.5',
          username: 'root',
          login: _sshLogin,
        ),
      );
      final rdpHost = await repository.createHost(
        const HostRecord(
          id: 'draft',
          name: 'Server desktop',
          address: '10.0.0.5',
          protocol: HostProtocol.rdp,
          username: 'Administrator',
          login: _rdpLogin,
        ),
      );
      final behind = await repository.createHost(
        HostRecord(
          id: 'draft',
          name: 'Behind',
          address: '10.0.1.9',
          username: 'ops',
          login: _sshLogin,
          jumpHostId: sshHost.id,
        ),
      );
      // The RDP Host absorbs the SSH one: Hosts that jumped through the SSH
      // Host now jump through the merged Host's SSH endpoint.
      final plan = planHostMerge(rdpHost, [sshHost]);
      expect(plan.canMerge, isTrue);
      final merged = await storeLocalHostMerge(
        repository,
        plan,
        hosts: [sshHost, rdpHost, behind],
      );
      expect(merged.id, rdpHost.id);
      final hosts = await repository.listHosts();
      expect(
        hosts.map((host) => host.id),
        unorderedEquals([rdpHost.id, behind.id]),
      );
      final stored = hosts.firstWhere((host) => host.id == rdpHost.id);
      expect(stored.defaultProtocol, HostProtocol.rdp);
      expect(stored.protocols, [HostProtocol.rdp, HostProtocol.ssh]);
      expect(stored.forProtocol(HostProtocol.ssh).login, _sshLogin);
      expect(
        hosts.firstWhere((host) => host.id == behind.id).jumpHostId,
        rdpHost.id,
      );
    });
  });

  group('local profile workspace', () {
    late Directory directory;
    late LocalProfileCatalog catalog;
    late LocalProfileService profileService;
    late LocalProfileRecord profileRecord;
    late String workstationId;
    late String labId;
    late String buildSshId;
    late String buildVncId;
    late List<LocalVaultDatabase> openedDatabases;
    late List<_MemoryChannel> channels;
    late List<(String, int)> dialed;
    LocalHostRepository? flowRepository;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('atermius-mp-flow-');
      coordinationDirectory = () async =>
          Directory('${directory.path}/coordination');
      catalog = LocalProfileCatalog.forTesting(
        NativeDatabase(File('${directory.path}/catalog.sqlite')),
      );
      profileService = LocalProfileService(catalog: catalog, crypto: crypto);
      final profile = await profileService.create(password: _password);
      profileRecord = profile.record;
      final seedDatabase = await LocalVaultDatabase.openForTesting(
        executor: NativeDatabase(File('${directory.path}/vault.sqlite')),
        profileId: profileRecord.profileId,
        localDataDomainId: profileRecord.localDataDomainId,
        localVaultId: profileRecord.localVaultId,
      );
      final repository = LocalHostRepository(
        database: seedDatabase,
        profile: profile,
        crypto: crypto,
      );
      workstationId = (await repository.createHost(
        _workstation(const Uuid().v4()),
      )).id;
      labId = (await repository.createHost(
        HostRecord(
          id: const Uuid().v4(),
          name: 'Lab',
          address: '192.0.2.50',
          username: 'root',
          login: _sshLogin,
        ),
      )).id;
      // One machine saved twice, once per protocol.
      buildSshId = (await repository.createHost(
        HostRecord(
          id: const Uuid().v4(),
          name: 'Build',
          address: '192.0.2.60',
          username: 'ci',
          login: _sshLogin,
          tags: const ['ci'],
        ),
      )).id;
      buildVncId = (await repository.createHost(
        HostRecord(
          id: const Uuid().v4(),
          name: 'Build screen',
          address: '192.0.2.60',
          protocol: HostProtocol.vnc,
          port: 5901,
          tags: const ['screen'],
        ),
      )).id;
      await seedDatabase.close();
      await profile.lock();
      openedDatabases = [];
      channels = [];
      dialed = [];
      flowRepository = null;
      telnetConnectorOverrideForTesting = (host, port) async {
        dialed.add((host, port));
        final channel = _MemoryChannel();
        channels.add(channel);
        return channel;
      };
    });

    tearDown(() async {
      telnetConnectorOverrideForTesting = null;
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

    Future<void> pumpUntil(
      WidgetTester tester,
      bool Function() condition,
    ) async {
      for (var attempt = 0; attempt < 100; attempt++) {
        await tester.pump(const Duration(milliseconds: 50));
        if (condition()) return;
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
      }
      fail('condition not met');
    }

    Future<void> unlock(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1600, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme().copyWith(platform: TargetPlatform.windows),
          home: LocalProfileFlow(
            catalog: catalog,
            service: profileService,
            crypto: crypto,
            onExit: () {},
            quarantineRegistry: DatabaseQuarantineRegistry(),
            repositoryFactory:
                ({required database, required profile, required crypto}) =>
                    flowRepository = LocalHostRepository(
                      database: database,
                      profile: profile,
                      crypto: crypto,
                    ),
            databaseFactory: (profile, {required mode}) async {
              final record = profile.record;
              final database = await LocalVaultDatabase.openForTesting(
                executor: NativeDatabase(
                  File('${directory.path}/vault.sqlite'),
                ),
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
      await pumpUntil(
        tester,
        () => find
            .byKey(ValueKey('local_profile_${profileRecord.profileId}'))
            .evaluate()
            .isNotEmpty,
      );
      await tester.tap(
        find.byKey(ValueKey('local_profile_${profileRecord.profileId}')),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('local_profile_unlock_password')),
        _password,
      );
      await tester.tap(
        find.byKey(const ValueKey('local_profile_unlock_button')),
      );
      await pumpUntil(
        tester,
        () => find
            .byKey(ValueKey('local_host_$workstationId'))
            .evaluate()
            .isNotEmpty,
      );
    }

    WorkspaceTabBar tabBar(WidgetTester tester) =>
        tester.widget<WorkspaceTabBar>(find.byType(WorkspaceTabBar));

    Finder telnetView() => find.byWidgetPredicate(
      (widget) =>
          widget is TerminalView &&
          widget.key is ValueKey<String> &&
          (widget.key! as ValueKey<String>).value.startsWith(
            'local_telnet_view_',
          ),
    );

    testWidgets(
      'a multi-protocol Host shows its protocols and opens each with its own endpoint',
      (tester) async {
        await unlock(tester);
        // Only the Host with several protocols has protocol labels.
        expect(
          find.byKey(ValueKey('local_host_protocols_$workstationId')),
          findsOneWidget,
        );
        expect(
          find.byKey(ValueKey('local_host_protocols_$labId')),
          findsNothing,
        );
        for (final protocol in ['ssh', 'rdp', 'telnet']) {
          expect(
            find.byKey(
              ValueKey('host-protocol-badge-$workstationId-$protocol'),
            ),
            findsOneWidget,
          );
        }
        // The card shows the default endpoint.
        expect(find.text('root@192.0.2.40:22'), findsOneWidget);

        // The menu offers the other protocols; a click opens the default.
        await tester.tap(
          find.descendant(
            of: find.byKey(ValueKey('local_host_$workstationId')),
            matching: find.byTooltip(currentL10n.hostActions),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text(currentL10n.mpLocalOpenWith('RDP')), findsOneWidget);
        expect(
          find.text(currentL10n.mpLocalOpenWith('Telnet')),
          findsOneWidget,
        );
        expect(find.text(currentL10n.mpLocalOpenWith('SSH')), findsNothing);
        expect(find.text(currentL10n.sftpFileManager), findsOneWidget);
        await tester.tap(find.text(currentL10n.mpLocalOpenWith('Telnet')));
        await pumpUntil(tester, () => telnetView().evaluate().isNotEmpty);
        await pumpUntil(tester, () => channels.isNotEmpty);
        // The Telnet endpoint's port; no login of another protocol is sent.
        expect(dialed.single, ('192.0.2.40', 2323));
        final wire = String.fromCharCodes(channels.single.sent);
        expect(wire, isNot(contains(_sshSecret)));
        expect(wire, isNot(contains(_rdpSecret)));
        expect(wire, isNot(contains('root')));

        // Back on Home, the RDP label opens the Host's RDP endpoint in a tab
        // of its own, while the Host stays SSH by default.
        tabBar(tester).onSelect('hosts');
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(ValueKey('host-protocol-badge-$workstationId-rdp')),
        );
        await pumpUntil(
          tester,
          () => find.text('RDP · 192.0.2.40:3389').evaluate().isNotEmpty,
        );
        final tabs = tabBar(tester).tabs.where((tab) => !tab.isHome).toList();
        expect(tabs, hasLength(2));
        expect(tabs.every((tab) => tab.title == 'Workstation'), isTrue);
        final stored = await tester.runAsync(
          () => flowRepository!.getHost(workstationId),
        );
        expect(stored!.defaultProtocol, HostProtocol.ssh);
        expect(stored.supports(HostProtocol.rdp), isTrue);
        expect(tester.takeException(), isNull);
        // The documentation address has no RDP server. Let the Windows
        // connection reach its setup deadline while the tab is still open.
        await tester.pump(const Duration(seconds: 35));
        expect(tester.takeException(), isNull);
        for (final tab in tabs.reversed) {
          tabBar(tester).onClose(tab.id);
          await pumpUntil(
            tester,
            () => !tabBar(tester).tabs.any((entry) => entry.id == tab.id),
          );
        }
        // The native RDP worker has up to two seconds to acknowledge close.
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 1));
      },
    );

    testWidgets(
      'connecting to a new protocol at a saved address adds it to that Host',
      (tester) async {
        await unlock(tester);
        await tester.enterText(
          find.byKey(const ValueKey('local_home_search')),
          'rdp 192.0.2.50',
        );
        await tester.pump();
        await tester.testTextInput.receiveAction(TextInputAction.go);
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<TextField>(
                find.byKey(const ValueKey('local_host_address')),
              )
              .controller!
              .text,
          '192.0.2.50',
        );
        await tester.tap(find.byKey(const ValueKey('local_host_save')));
        await pumpUntil(
          tester,
          () => find
              .byKey(const ValueKey('same-address-host-prompt'))
              .evaluate()
              .isNotEmpty,
        );
        await tester.tap(find.byKey(ValueKey('same-address-add-$labId')));
        await pumpUntil(
          tester,
          () => find.text('RDP · 192.0.2.50:3389').evaluate().isNotEmpty,
        );
        final hosts = await tester.runAsync(() => flowRepository!.listHosts());
        // No new Host: the protocol joined the saved one.
        expect(hosts, hasLength(4));
        final lab = hosts!.firstWhere((host) => host.id == labId);
        expect(lab.defaultProtocol, HostProtocol.ssh);
        expect(lab.protocols, [HostProtocol.ssh, HostProtocol.rdp]);
        expect(lab.login, _sshLogin);
        expect(lab.forProtocol(HostProtocol.rdp).port, 3389);
        // The Home card now lists both protocols.
        tabBar(tester).onSelect('hosts');
        await tester.pumpAndSettle();
        expect(
          find.byKey(ValueKey('local_host_protocols_$labId')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 1));
      },
    );

    testWidgets('Hosts saved once per protocol merge into one Host', (
      tester,
    ) async {
      await unlock(tester);
      // Only Hosts with a mergeable same-address partner offer the merge.
      Future<void> openMenu(String id) async {
        await tester.tap(
          find.descendant(
            of: find.byKey(ValueKey('local_host_$id')),
            matching: find.byTooltip(currentL10n.hostActions),
          ),
        );
        await tester.pumpAndSettle();
      }

      await openMenu(labId);
      expect(find.text(currentL10n.mpLocalMergeHosts), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await openMenu(buildSshId);
      await tester.tap(find.text(currentL10n.mpLocalMergeHosts));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('merge-hosts-dialog')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('merge-hosts-confirm')));
      await pumpUntil(
        tester,
        () => find.byKey(ValueKey('local_host_$buildVncId')).evaluate().isEmpty,
      );
      expect(
        find.byKey(ValueKey('local_host_protocols_$buildSshId')),
        findsOneWidget,
      );
      expect(
        find.text(currentL10n.mpLocalMergedNotice('Build')),
        findsOneWidget,
      );
      final hosts = (await tester.runAsync(() => flowRepository!.listHosts()))!;
      expect(hosts.map((host) => host.id), isNot(contains(buildVncId)));
      final merged = hosts.firstWhere((host) => host.id == buildSshId);
      expect(merged.name, 'Build');
      expect(merged.defaultProtocol, HostProtocol.ssh);
      expect(merged.protocols, [HostProtocol.ssh, HostProtocol.vnc]);
      expect(merged.forProtocol(HostProtocol.vnc).port, 5901);
      expect(merged.tags, ['ci', 'screen']);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });
  });
}
