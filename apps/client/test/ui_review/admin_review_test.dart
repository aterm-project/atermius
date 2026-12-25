// Screenshots and automatic findings of the admin console; see support.dart.
import 'dart:async';

import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/ui/app_shell.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/settings_navigation.dart';
import 'admin_fake.dart';
import 'support.dart';

const _sections = [
  'instance',
  'users',
  'roles',
  'organizations',
  'access',
  'security',
  'workspace-agents',
  'instance-vaults',
  'backup',
  'audit',
];

/// The whole of a long section on one picture.
const _tall = [
  UiVariant('tall_desktop_zh', Size(1440, 2400), TargetPlatform.windows),
  UiVariant(
    'tall_window_ru',
    Size(900, 3000),
    TargetPlatform.windows,
    language: 'ru',
  ),
  UiVariant(
    'tall_phone_zh',
    Size(390, 3200),
    TargetPlatform.android,
    brightness: Brightness.light,
  ),
];

UiVariant _v(String name) =>
    [...uiVariants, ..._tall].firstWhere((v) => v.name == name);

Finder _key(String value) => find.byKey(ValueKey(value));

Future<void> _show(WidgetTester tester, AppController app, String id) async {
  await openSettingsCategory(tester, id, ifAvailable: true);
  await settleUi(tester);
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  if (finder.evaluate().isEmpty) {
    fail('nothing to tap: $finder');
  }
  await tester.ensureVisible(finder.first);
  await settleUi(tester);
  await tester.tap(finder.first);
  await settleUi(tester);
}

void _scene(
  String name,
  String section, {
  required List<UiVariant> variants,
  AdminData data = AdminData.many,
  String role = 'root',
  Future<void> Function(WidgetTester tester, AppController app)? then,
  bool audit = true,
}) {
  for (final variant in variants) {
    testWidgets('$name ${variant.name}', (tester) async {
      final (app, database) = await adminController(data: data, role: role);
      final found = await reviewUi(
        tester,
        name: name,
        variant: variant,
        audit: audit,
        home: () => AppShell(controller: app),
        act: () async {
          await _show(tester, app, section);
          await then?.call(tester, app);
        },
      );
      await tester.pump(const Duration(seconds: 30));
      app.dispose();
      await database.close();
      expect(found.where((f) => f.startsWith('EXCEPTION')), isEmpty);
    });
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadUiFonts);

  for (final section in _sections) {
    _scene('s_$section', section, variants: uiVariants);
    _scene('tall_$section', section, variants: _tall, audit: false);
  }

  final states = [_v('tall_desktop_zh'), _v('tall_phone_zh')];
  for (final data in [
    AdminData.empty,
    AdminData.one,
    AdminData.error,
    AdminData.loading,
  ]) {
    for (final section in _sections) {
      _scene(
        '${data.name}_$section',
        section,
        variants: states,
        data: data,
        audit: false,
      );
    }
  }

  for (final role in ['admin', 'auditor']) {
    for (final section in _sections) {
      _scene(
        '${role}_$section',
        section,
        variants: [_v('tall_desktop_zh')],
        role: role,
        audit: false,
      );
    }
  }

  final dialogs = [
    _v('desktop_dark_zh'),
    _v('desktop_light_en'),
    _v('phone_light_zh'),
    _v('phone_narrow_ru_large'),
  ];
  Future<void> account(WidgetTester tester, int n) =>
      _tap(tester, _key('admin_account_${uid(n)}'));

  _scene(
    'd_account',
    'users',
    variants: dialogs,
    then: (tester, app) => account(tester, 3),
  );
  _scene(
    'd_account_tall',
    'users',
    variants: states,
    then: (tester, app) async {
      await account(tester, 3);
      unawaited(app.toggleAdminAccountSessions(userId: uid(3)));
      await settleUi(tester);
    },
  );
  _scene(
    'd_account_long_disabled',
    'users',
    variants: states,
    then: (tester, app) => account(tester, 2),
  );
  _scene(
    'd_account_self',
    'users',
    variants: states,
    then: (tester, app) => account(tester, 1),
  );
  _scene(
    'd_account_auditor',
    'users',
    variants: states,
    role: 'auditor',
    then: (tester, app) => account(tester, 3),
  );
  _scene(
    'd_disable',
    'users',
    variants: dialogs,
    then: (tester, app) async {
      await account(tester, 3);
      final l10n = find.byIcon(Icons.block_outlined);
      await _tap(tester, l10n);
    },
  );
  _scene(
    'd_invite',
    'users',
    variants: dialogs,
    then: (tester, app) => _tap(tester, _key('admin_accounts_invite')),
  );
  Future<void> invitations(WidgetTester tester) async {
    await _tap(
      tester,
      find.descendant(
        of: _key('admin_users_tabs'),
        matching: find.byType(Text),
      ).last,
    );
  }

  _scene(
    's_invitations',
    'users',
    variants: uiVariants,
    then: (tester, app) => invitations(tester),
  );
  for (final data in [AdminData.empty, AdminData.error, AdminData.loading]) {
    _scene(
      '${data.name}_invitations',
      'users',
      variants: states,
      data: data,
      audit: false,
      then: (tester, app) => invitations(tester),
    );
  }
  _scene(
    'd_invite',
    'users',
    variants: dialogs,
    then: (tester, app) => _tap(tester, _key('admin_accounts_invite')),
  );
  _scene(
    'd_invite_errors',
    'users',
    variants: dialogs,
    then: (tester, app) async {
      await _tap(tester, _key('admin_accounts_invite'));
      await tester.enterText(_key('admin_account_username'), '张三');
      await _tap(tester, find.byType(FilledButton).last);
    },
  );
  _scene(
    'd_edit_names',
    'users',
    variants: dialogs,
    then: (tester, app) async {
      await account(tester, 3);
      await _tap(tester, _key('admin_account_edit_names'));
    },
  );
  _scene(
    'd_edit_names_root',
    'users',
    variants: dialogs,
    then: (tester, app) async {
      await account(tester, 1);
      await _tap(tester, _key('admin_account_edit_names'));
    },
  );
  _scene(
    'd_invite_token',
    'users',
    variants: dialogs,
    then: (tester, app) async {
      await _tap(tester, _key('admin_accounts_invite'));
      await tester.enterText(
        _key('admin_account_email'),
        'new.person@example.test',
      );
      await _tap(tester, find.byType(FilledButton).last);
    },
  );
  _scene(
    'd_offboard',
    'users',
    variants: dialogs,
    then: (tester, app) async {
      await account(tester, 3);
      await _tap(tester, _key('admin_account_offboard'));
    },
  );
  _scene(
    'd_role',
    'roles',
    variants: dialogs,
    then: (tester, app) => _tap(tester, _key('admin_role_${uid(2)}')),
  );
  _scene(
    'd_org',
    'organizations',
    variants: dialogs,
    then: (tester, app) =>
        _tap(tester, _key('admin_org_10000000-0000-4000-8000-000000000001')),
  );
  _scene(
    'd_org_add',
    'organizations',
    variants: dialogs,
    then: (tester, app) async {
      await _tap(tester, _key('admin_org_10000000-0000-4000-8000-000000000001'));
      await _tap(tester, _key('admin_org_add'));
      await _tap(tester, _key('admin_org_account_${uid(4)}'));
      await _tap(tester, _key('admin_org_team_choice_t1'));
    },
  );
  Future<void> first(WidgetTester tester, String prefix) => _tap(
    tester,
    find.byWidgetPredicate(
      (widget) => widget.key.toString().startsWith("[<'$prefix"),
    ),
  );
  _scene(
    'd_agent_node',
    'workspace-agents',
    variants: dialogs,
    then: (tester, app) =>
        first(tester, 'workspace_node_'),
  );
  _scene(
    'd_agent_cluster',
    'workspace-agents',
    variants: dialogs,
    then: (tester, app) => first(tester, 'workspace_cluster_'),
  );
  for (final (name, section, prefix) in [
    ('d_vault', 'instance-vaults', 'admin_vault_'),
    ('d_audit', 'audit', 'admin_audit_'),
    ('d_job', 'backup', 'admin_job_'),
  ]) {
    _scene(
      name,
      section,
      variants: dialogs,
      then: (tester, app) => first(tester, prefix),
    );
  }
  _scene(
    'd_invitation',
    'users',
    variants: dialogs,
    then: (tester, app) async {
      await invitations(tester);
      await first(tester, 'admin_account_invitation_30');
    },
  );
  _scene(
    'd_quota',
    'instance-vaults',
    variants: dialogs,
    then: (tester, app) async {
      await first(tester, 'admin_vault_');
      await _tap(tester, find.byIcon(Icons.storage_rounded));
    },
  );
}
