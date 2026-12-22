// Vault list, members, invitations and lifecycle dialogs; see support.dart.
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/ui/app_shell.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/settings_navigation.dart';
import 'support.dart';
import 'teams_fakes.dart';

const _small = {
  'desktop_dark_zh',
  'desktop_light_en',
  'phone_light_zh',
  'phone_narrow_ru_large',
};

typedef _Act = Future<void> Function(WidgetTester tester, TeamApp app);

void _screen(
  String name, {
  _Act? act,
  void Function(OrgServer server)? server,
  String role = 'owner',
  bool manager = false,
  bool small = true,
}) {
  for (final variant in uiVariants) {
    if (small && !_small.contains(variant.name)) continue;
    testWidgets('$name ${variant.name}', (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final fake = OrgServer();
      server?.call(fake);
      final (app, database) = await teamApp(fake, role: role, manager: manager);
      app.canSucceed = manager;
      final found = await reviewUi(
        tester,
        name: name,
        variant: variant,
        home: () => AppShell(controller: app),
        act: () async {
          await _openVaults(tester);
          await act?.call(tester, app);
        },
      );
      app.api!.close();
      app.dispose();
      await database.close();
      await tester.pump(const Duration(minutes: 10));
      expect(found.where((f) => f.startsWith('EXCEPTION')), isEmpty);
    });
  }
}

Future<void> _openVaults(WidgetTester tester) async {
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

Future<void> _press(WidgetTester tester, String label) =>
    tapShown(tester, find.text(label).last);

Future<void> _members(WidgetTester tester, TeamApp app) => _press(
  tester,
  app.canManageVaultMembers(app.activeVault)
      ? currentL10n.manageVaultMembers
      : currentL10n.viewVaultMembers,
);

Future<void> _scrollDialog(WidgetTester tester, double by) async {
  await tester.drag(
    find.byType(Scrollable).last,
    Offset(0, -by),
    warnIfMissed: false,
  );
  await settleUi(tester);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadUiFonts);

  _screen('vaults', small: false);
  _screen('vaults_viewer', role: 'viewer');
  _screen('members', small: false, act: _members);
  _screen(
    'members_2',
    act: (t, a) async {
      await _members(t, a);
      await _scrollDialog(t, 420);
    },
  );
  _screen(
    'members_3',
    act: (t, a) async {
      await _members(t, a);
      await _scrollDialog(t, 3000);
    },
  );
  _screen('members_viewer', role: 'viewer', act: _members);
  _screen('members_manager', role: 'editor', manager: true, act: _members);
  _screen('members_empty', server: (s) => s.empty = true, act: _members);
  Future<void> memberAction(
    WidgetTester t,
    TeamApp a,
    String Function() label,
  ) async {
    await _members(t, a);
    final f = find.text(label());
    if (f.evaluate().isEmpty) {
      await t.scrollUntilVisible(
        f,
        120,
        scrollable: find.byType(Scrollable).last,
      );
    }
    await tapShown(t, f.first);
  }

  _screen(
    'member_role',
    act: (t, a) => memberAction(t, a, () => currentL10n.makeViewer),
  );
  _screen(
    'member_revoke',
    act: (t, a) => memberAction(t, a, () => currentL10n.revokeAccess),
  );
  _screen(
    'member_transfer',
    act: (t, a) => memberAction(t, a, () => currentL10n.transferOwnership),
  );
  _screen(
    'member_takeover',
    role: 'editor',
    manager: true,
    act: (t, a) =>
        memberAction(t, a, () => currentL10n.vaultManagerTakeOver),
  );
  _screen(
    'vault_create',
    act: (t, a) => _press(t, currentL10n.createAnotherVault),
  );
  _screen('vault_invite', act: (t, a) => _press(t, currentL10n.inviteMember));
  _screen(
    'vault_accept',
    act: (t, a) => _press(t, currentL10n.acceptInvitation),
  );
  Future<void> delete(WidgetTester t, TeamApp a) async {
    await tapShown(t, find.byIcon(Icons.delete_outline_rounded).first);
  }

  _screen('vault_delete', act: delete);
  _screen(
    'vault_delete_2',
    act: (t, a) async {
      await delete(t, a);
      await _press(t, currentL10n.continueToReAuthenticate);
    },
  );
}
