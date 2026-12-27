// Waiting-for-access, device and invitation states; see support.dart.
import 'dart:async';
import 'dart:typed_data';

import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/cloud/cloud_access_service.dart';
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/domain/vault_managers.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/ui/app_shell.dart';
import 'package:aterm_client/ui/cloud_access/organizations_page.dart';
import 'package:aterm_client/ui/cloud_access/vault_managers_dialog.dart';
import 'package:aterm_client/ui/home_add_sharing_row.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

import '../support/settings_navigation.dart';
import '../support/workspace_menu_driver.dart';
import 'support.dart';
import 'teams_fakes.dart';

class _App extends TeamApp {
  _App({
    required super.sodium,
    required super.database,
    required super.secureStore,
  });
  List<VaultUnreadyDevice> blocking = const [], dormant = const [];
  @override
  Future<VaultManagersOverview> loadVaultManagers(String vaultId) async =>
      VaultManagersOverview(
        unreadyDevices: blocking,
        dormantDevices: dormant,
        canSucceed: false,
        ownerUsername: longMail,
      );
  @override
  bool get authenticated => true;
  @override
  PublicDeviceCard verifyVaultShareRequest(String json) => PublicDeviceCard(
    accountId: dee,
    instanceId: reviewVaultId,
    deviceId: cy,
    name: longMail,
    signingPublicKey: Uint8List(32),
    encryptionPublicKey: Uint8List(32),
    device: const {},
  );
  @override
  Future<Map<String, dynamic>> createVaultInvitation({
    required PublicDeviceCard recipient,
    required String role,
    int expiresInSeconds = 7 * 24 * 3600,
  }) async => {
    'token': 'a' * 43,
    'expires_at': '2026-12-30T12:00:00Z',
    'vault_id': reviewVaultId,
  };
}

const _pending = [
  PendingVaultAccess(
    vaultId: '40000000-0000-4000-8000-000000000002',
    ownerUsername: longMail,
    organizationId: orgId,
    organizationName: longOrg,
  ),
];

const _variants = {
  'desktop_dark_zh',
  'desktop_light_en',
  'phone_light_zh',
  'phone_narrow_ru_large',
};

typedef _Act =
    Future<void> Function(
      WidgetTester tester,
      TeamApp app,
      CloudAccessService service,
      BuildContext context,
    );

void _screen(
  String name, {
  Widget Function(TeamApp app, CloudAccessService<TeamApp> service)? page,
  bool base = false,
  void Function(TeamApp app)? prepare,
  _Act? act,
}) {
  for (final variant in uiVariants) {
    if (!_variants.contains(variant.name)) continue;
    testWidgets('$name ${variant.name}', (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final (shared, database) = await teamApp(OrgServer());
      final own =
          _App(
              sodium: await SodiumSumoInit.init(),
              database: database,
              secureStore: shared.secureStore,
            )
            ..stage = ClientStage.workspace
            ..page = WorkspacePage.hosts
            ..activeVault = shared.activeVault
            ..list = shared.list
            ..api = shared.api
            ..instance = shared.instance
            ..account = shared.account;
      own.vaultMembers = shared.vaultMembers;
      final app = base ? shared : own;
      prepare?.call(app);
      final service = CloudAccessService(app);
      BuildContext? opener;
      final found = await reviewUi(
        tester,
        name: name,
        variant: variant,
        home: () =>
            page?.call(app, service) ?? Launcher(onContext: (c) => opener = c),
        act: act == null
            ? null
            : () => act(
                tester,
                app,
                service,
                opener ?? tester.element(find.byType(Material).first),
              ),
      );
      app.api!.close();
      own.dispose();
      shared.dispose();
      await database.close();
      await tester.pump(const Duration(minutes: 10));
      expect(found.where((f) => f.startsWith('EXCEPTION')), isEmpty);
    });
  }
}

Widget _shell(TeamApp app, CloudAccessService _) => AppShell(controller: app);

Future<void> _vaults(WidgetTester tester, TeamApp app) async {
  app.showWorkspacePage(WorkspacePage.settings);
  await settleUi(tester);
  final picker = find.byWidgetPredicate(
    (w) =>
        w is DropdownButton<String> &&
        (w.items?.any((i) => i.value == 'vaults') ?? false),
  );
  if (picker.evaluate().isNotEmpty) {
    tester.widget<DropdownButton<String>>(picker).onChanged!('vaults');
  } else {
    await openSettingsCategory(tester, 'vaults', ifAvailable: true);
  }
  await settleUi(tester);
}

Future<void> _invite(WidgetTester tester, TeamApp app) async {
  await _vaults(tester, app);
  await tapShown(tester, find.text(currentL10n.inviteMember).last);
  await tapShown(tester, find.text(currentL10n.verifyAndReview).last);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadUiFonts);

  _screen(
    'pending_switcher',
    page: _shell,
    prepare: (app) => app.api!.pendingVaultAccess = _pending,
    act: (t, app, s, c) => revealWorkspaceMenuItem(
      t,
      'cloud-vault-pending-${_pending.first.vaultId}',
    ),
  );
  _screen(
    'pending_no_vault',
    page: _shell,
    prepare: (app) => app
      ..activeVault = null
      ..list = []
      ..api!.pendingVaultAccess = _pending,
  );
  _screen(
    'pending_org',
    page: (app, s) => OrganizationDetailPage(service: s, orgId: orgId),
    prepare: (app) => app.api!.pendingVaultAccess = _pending,
    act: (t, app, s, c) async {
      await t.scrollUntilVisible(
        find.text(currentL10n.vaultAccessPending),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await settleUi(t);
    },
  );
  _screen(
    'pending_member',
    base: true,
    page: _shell,
    prepare: (app) => app.vaultMembers = [
      for (final member in app.vaultMembers)
        if (member['state'] == 'invited')
          {...member, 'invitation': null, 'waiting_for_access': true}
        else
          member,
    ],
    act: (t, app, s, c) async {
      await _vaults(t, app);
      // The page's own language: the first variant runs before currentL10n
      // follows it.
      final l10n = t.element(find.byType(Scaffold).first).l10n;
      await tapShown(t, find.text(l10n.manageVaultMembers).last);
      await t.scrollUntilVisible(
        find.textContaining(l10n.vaultAccessPending),
        120,
        scrollable: find.byType(Scrollable).last,
      );
      await settleUi(t);
    },
  );
  final blocking = [
    VaultUnreadyDevice(
      username: longMail,
      deviceName: 'Alexandra’s old Android phone',
      lastUsed: DateTime.utc(2026, 12, 20),
    ),
    VaultUnreadyDevice(
      username: 'ada@example.test',
      deviceName: 'Office laptop in the second floor meeting room',
      lastUsed: DateTime.utc(2026, 12, 1),
      deviceId: dee,
    ),
  ];
  final dormant = [
    VaultUnreadyDevice(
      username: 'cy@example.test',
      deviceName: 'Spare tablet',
      lastUsed: DateTime.utc(2026, 9, 3),
    ),
  ];
  _screen(
    'managers_devices',
    prepare: (app) => (app as _App)
      ..blocking = blocking
      ..dormant = dormant,
    act: (t, app, s, c) async {
      unawaited(
        showVaultUnreadyDevicesDialog(
          c,
          blocking,
          app: app,
          vaultId: reviewVaultId,
        ),
      );
    },
  );
  _screen(
    'managers_dormant',
    prepare: (app) => (app as _App).dormant = dormant,
    act: (t, app, s, c) async {
      unawaited(showVaultManagersDialog(c, app: app, vaultId: reviewVaultId));
    },
  );
  _screen(
    'invite_verified',
    page: _shell,
    act: (t, app, s, c) => _invite(t, app),
  );
  _screen(
    'invite_created',
    page: _shell,
    act: (t, app, s, c) async {
      await _invite(t, app);
      await tapShown(t, find.byKey(const ValueKey('vault_invite_sign')));
    },
  );
  _screen(
    'serial_unavailable',
    act: (t, app, s, c) async {
      unawaited(showHomeSerialConsoleUnavailable(c));
    },
  );
  _screen(
    'serial_dialog',
    act: (t, app, s, c) async {
      unawaited(
        showHomeSerialConsoleDialog(c, listPorts: () async => ['COM3', 'COM12']),
      );
    },
  );
  _screen(
    'sharing_local',
    act: (t, app, s, c) async {
      unawaited(showHomeLocalSharingDetails(c));
    },
  );
}
