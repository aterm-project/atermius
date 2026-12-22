// Vault pages and dialogs a member meets rarely; see support.dart.
import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/crypto/membership_rules.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/ui/app_shell.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

import '../support/settings_navigation.dart';
import 'support.dart';
import 'teams_fakes.dart';

class _App extends TeamApp {
  _App({
    required super.sodium,
    required super.database,
    required super.secureStore,
  });
  bool succession = false;

  @override
  List<MembershipSuccession> vaultSuccessions(String vaultId) => [
    if (succession && vaultId == reviewVaultId)
      const MembershipSuccession(
        membershipVersion: 7,
        fromUserId: bea,
        toUserId: me,
      ),
  ];
  @override
  bool get authenticated => true;
}

void _screen(
  String name, {
  void Function(_App app)? prepare,
  Future<void> Function(WidgetTester tester, _App app)? act,
}) {
  for (final variant in uiVariants) {
    testWidgets('$name ${variant.name}', (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final (base, database) = await teamApp(
        OrgServer(),
        page: WorkspacePage.hosts,
      );
      final second = ClientDatabase.forTesting(NativeDatabase.memory());
      final app =
          _App(
              sodium: await SodiumSumoInit.init(),
              database: second,
              secureStore: ClientSecureStore(),
            )
            ..stage = ClientStage.workspace
            ..page = WorkspacePage.hosts
            ..activeVault = base.activeVault
            ..list = base.list
            ..api = base.api
            ..instance = base.instance
            ..account = base.account;
      prepare?.call(app);
      final found = await reviewUi(
        tester,
        name: name,
        variant: variant,
        home: () => AppShell(controller: app),
        act: () async => act?.call(tester, app),
      );
      app.api!.close();
      app.dispose();
      base.dispose();
      await database.close();
      await second.close();
      await tester.pump(const Duration(minutes: 10));
      expect(found.where((f) => f.startsWith('EXCEPTION')), isEmpty);
    });
  }
}

Future<void> _vaults(WidgetTester tester, _App app) async {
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadUiFonts);

  _screen(
    'vault_none',
    prepare: (app) => app
      ..activeVault = null
      ..list = [],
  );
  _screen(
    'vault_succession_notice',
    prepare: (app) => app.succession = true,
    act: (tester, _) async {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await settleUi(tester);
      expect(
        find.byKey(const ValueKey('vault-succession-notice')),
        findsOneWidget,
      );
    },
  );
  void deleting(_App app) {
    app.list = [
      app.list.first,
      const VaultDescriptor(
        id: vault2,
        role: 'owner',
        activeKeyEpoch: '1',
        membershipVersion: '1',
        status: 'deleting',
        purgeAfter: '2026-12-29T12:30:00Z',
        canCancel: true,
      ),
    ];
  }

  _screen('vault_deleting', prepare: deleting, act: _vaults);
  Future<void> cancel(WidgetTester tester, _App app) async {
    await _vaults(tester, app);
    await tapShown(tester, find.text(currentL10n.cancelDeletion).last);
  }

  _screen('vault_delete_cancel', prepare: deleting, act: cancel);
  _screen(
    'vault_delete_cancel_password',
    prepare: deleting,
    act: (tester, app) async {
      await cancel(tester, app);
      await tapShown(tester, find.text(currentL10n.continueLabel).last);
    },
  );
}
