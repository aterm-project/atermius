// Organizations, sharing and Vault member screens; see support.dart.
import 'dart:async';

import 'package:aterm_client/cloud/cloud_access_service.dart';
import 'package:aterm_client/domain/vault_managers.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/ui/app_shell.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/ui/cloud_access/credential_replacement_panel.dart';
import 'package:aterm_client/domain/credential_replacement.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/storage/replacement_ticks_store.dart';
import 'package:aterm_client/ui/cloud_access/organization_activity.dart';
import 'package:aterm_client/ui/cloud_access/organizations_page.dart';
import 'package:aterm_client/ui/cloud_access/share_host_dialog.dart';
import 'package:aterm_client/ui/cloud_access/team_vaults.dart';
import 'package:aterm_client/ui/cloud_access/vault_managers_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';
import 'teams_fakes.dart';

const _small = {
  'desktop_dark_zh',
  'desktop_light_en',
  'phone_light_zh',
  'phone_narrow_ru_large',
};

typedef _Act =
    Future<void> Function(
      WidgetTester tester,
      TeamApp app,
      CloudAccessService<TeamApp> service,
      BuildContext context,
    );

void _screen(
  String name, {
  Widget Function(CloudAccessService<TeamApp> service)? page,
  _Act? act,
  void Function(OrgServer server)? server,
  String role = 'owner',
  bool manager = false,
  bool small = false,
}) {
  for (final variant in uiVariants) {
    if (small && !_small.contains(variant.name)) continue;
    testWidgets('$name ${variant.name}', (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final fake = OrgServer();
      server?.call(fake);
      final (app, database) = await teamApp(fake, role: role, manager: manager);
      final service = CloudAccessService(app);
      BuildContext? opener;
      final found = await reviewUi(
        tester,
        name: name,
        variant: variant,
        home: () =>
            page?.call(service) ?? Launcher(onContext: (c) => opener = c),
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
      app.dispose();
      await database.close();
      await tester.pump(const Duration(minutes: 10));
      expect(found.where((f) => f.startsWith('EXCEPTION')), isEmpty);
    });
  }
}

Future<void> reach(WidgetTester tester, Finder finder) async {
  // Lazy lists build a row only once it is near; `.first` of nothing throws.
  for (var i = 0; i < 60 && finder.evaluate().isEmpty; i++) {
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -200));
    await settleUi(tester);
  }
}

Future<void> _scroll(WidgetTester tester, double by) async {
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

  // Organizations page.
  Widget orgs(CloudAccessService<TeamApp> s) => OrganizationsPage(service: s);
  _screen('orgs', page: orgs);
  _screen('orgs_empty', page: orgs, server: (s) => s.empty = true, small: true);
  _screen('orgs_error', page: orgs, server: (s) => s.down = true, small: true);
  _screen('orgs_loading', page: orgs, server: (s) => s.slow = true, small: true);
  _screen(
    'orgs_join',
    page: (s) =>
        OrganizationsPage(service: s, initialJoinToken: 'a' * 43),
    small: true,
  );
  _screen(
    'orgs_new',
    page: orgs,
    small: true,
    act: (t, app, s, c) => tapShown(t, find.byIcon(Icons.add)),
  );

  Widget detail(CloudAccessService<TeamApp> s) =>
      OrganizationDetailPage(service: s, orgId: orgId);
  _screen('org', page: detail);
  _screen(
    'org_from_home',
    page: (service) {
      service.app.page = WorkspacePage.hosts;
      return AppShell(controller: service.app);
    },
    act: (tester, app, service, context) async {
      await tapShown(tester, find.byKey(const ValueKey('home_organizations')));
      expect(find.byType(OrganizationDetailPage), findsOneWidget);
      expect(find.byKey(const ValueKey('organization-dialog')), findsOneWidget);
      expect(find.byType(AppShell), findsOneWidget);
    },
  );
  _screen('org_2', page: detail, act: (t, a, s, c) => _scroll(t, 600));
  _screen('org_3', page: detail, act: (t, a, s, c) => _scroll(t, 3000));
  _screen(
    'org_member_view',
    page: detail,
    server: (s) => s.role = 'member',
    role: 'viewer',
    small: true,
  );
  _screen('org_empty', page: detail, server: (s) => s.empty = true, small: true);
  _screen('org_error', page: detail, server: (s) => s.down = true, small: true);
  _screen(
    'org_member_menu',
    page: detail,
    small: true,
    act: (t, a, s, c) async {
      final f = find.byTooltip(currentL10n.cloudAccessRole);
      await reach(t, f);
      await tapShown(t, f.first);
    },
  );
  _screen(
    'org_actions_menu',
    page: detail,
    small: true,
    act: (t, a, s, c) =>
        tapShown(t, find.byKey(const ValueKey('org-actions'))),
  );
  _screen(
    'org_delete',
    page: detail,
    small: true,
    act: (t, a, s, c) async {
      await tapShown(t, find.byKey(const ValueKey('org-actions')));
      await tapShown(t, find.text(currentL10n.orgManageDeleteOrg));
    },
  );
  _screen(
    'org_rename',
    page: detail,
    small: true,
    act: (t, a, s, c) async {
      await tapShown(t, find.byKey(const ValueKey('org-actions')));
      await tapShown(t, find.text(currentL10n.orgManageRename));
    },
  );
  _screen(
    'org_invite',
    page: detail,
    small: true,
    act: (t, a, s, c) async {
      final f = find.byIcon(Icons.person_add_alt);
      await reach(t, f);
      await tapShown(t, f.first);
    },
  );
  _screen(
    'org_invite_ready',
    page: detail,
    small: true,
    act: (t, a, s, c) async {
      final f = find.byIcon(Icons.person_add_alt);
      await reach(t, f);
      await tapShown(t, f.first);
      await tapShown(t, find.text(currentL10n.cloudAccessCreateInvitation));
    },
  );
  Future<void> teamMenu(WidgetTester t) async {
    final f = find.byKey(const ValueKey('org-team-actions-$teamA'));
    await t.scrollUntilVisible(
      f,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tapShown(t, f);
  }

  _screen(
    'org_team_menu',
    page: detail,
    small: true,
    act: (t, a, s, c) => teamMenu(t),
  );
  _screen(
    'org_team_members',
    page: detail,
    small: true,
    act: (t, a, s, c) async {
      await teamMenu(t);
      await tapShown(t, find.text(currentL10n.orgManageMembers).last);
    },
  );
  _screen(
    'org_team_delete',
    page: detail,
    small: true,
    act: (t, a, s, c) async {
      await teamMenu(t);
      await tapShown(t, find.text(currentL10n.orgManageDelete).last);
    },
  );

  Widget activity(CloudAccessService<TeamApp> s) =>
      OrganizationActivityPage(service: s, orgId: orgId);
  _screen('activity', page: activity);
  _screen(
    'activity_empty',
    page: activity,
    server: (s) => s.empty = true,
    small: true,
  );
  _screen(
    'activity_error',
    page: activity,
    server: (s) => s.down = true,
    small: true,
  );

  // Team Vaults.
  _screen(
    'put_in_vault',
    small: true,
    act: (t, app, s, c) async {
      unawaited(showPutHostsInVaultDialog(c, app: app, hosts: app.hosts));
    },
  );
  _screen(
    'team_vault_new',
    act: (t, app, s, c) async {
      unawaited(showCreateTeamVaultDialog(c, service: s, orgId: orgId));
      await settleUi(t);
      await t.enterText(
        find.byKey(const ValueKey('team-vault-name')),
        longVault,
      );
    },
  );
  _screen(
    'team_vault_new_no_org',
    server: (s) => s.empty = true,
    small: true,
    act: (t, app, s, c) async {
      unawaited(showCreateTeamVaultDialog(c, service: s));
    },
  );
  _screen(
    'vault_access',
    act: (t, app, s, c) async {
      unawaited(
        showVaultAccessDialog(c, service: s, vaultId: reviewVaultId),
      );
    },
  );
  _screen(
    'vault_access_2',
    small: true,
    act: (t, app, s, c) async {
      unawaited(
        showVaultAccessDialog(c, service: s, vaultId: reviewVaultId),
      );
      await settleUi(t);
      await _scroll(t, 500);
    },
  );
  _screen(
    'vault_access_3',
    small: true,
    act: (t, app, s, c) async {
      unawaited(
        showVaultAccessDialog(c, service: s, vaultId: reviewVaultId),
      );
      await settleUi(t);
      await _scroll(t, 3000);
    },
  );
  _screen(
    'vault_access_attach',
    server: (s) => s.attached = false,
    small: true,
    act: (t, app, s, c) async {
      unawaited(
        showVaultAccessDialog(c, service: s, vaultId: reviewVaultId),
      );
    },
  );

  // Sharing a Host.
  Future<void> share(WidgetTester t, TeamApp app, BuildContext c) async {
    unawaited(showCloudShareDialog(c, app: app, host: app.hosts.first));
    await settleUi(t);
  }

  _screen('share_links', act: (t, app, s, c) => share(t, app, c));
  _screen(
    'share_links_empty',
    server: (s) => s.empty = true,
    small: true,
    act: (t, app, s, c) => share(t, app, c),
  );
  _screen(
    'share_links_error',
    server: (s) => s.down = true,
    small: true,
    act: (t, app, s, c) => share(t, app, c),
  );
  _screen(
    'share_links_viewer',
    role: 'viewer',
    small: true,
    act: (t, app, s, c) => share(t, app, c),
  );
  _screen(
    'share_link_menu',
    small: true,
    act: (t, app, s, c) async {
      await share(t, app, c);
      await reach(t, find.byTooltip(currentL10n.cloudAccessMore));
      await tapShown(t, find.byTooltip(currentL10n.cloudAccessMore).first);
    },
  );
  Future<void> linkAction(
    WidgetTester t,
    TeamApp app,
    BuildContext c,
    String label,
  ) async {
    await share(t, app, c);
    await reach(t, find.byTooltip(currentL10n.cloudAccessMore));
    await tapShown(t, find.byTooltip(currentL10n.cloudAccessMore).first);
    await tapShown(t, find.text(label).last);
  }

  _screen(
    'share_link_revoke',
    small: true,
    act: (t, app, s, c) =>
        linkAction(t, app, c, currentL10n.cloudAccessRevoke),
  );
  _screen(
    'share_link_activity',
    small: true,
    act: (t, app, s, c) =>
        linkAction(t, app, c, currentL10n.cloudAccessActivity),
  );
  Future<void> newLink(WidgetTester t, TeamApp app, BuildContext c) async {
    await share(t, app, c);
    await reach(t, find.byIcon(Icons.add_link));
    await tapShown(t, find.byIcon(Icons.add_link));
  }

  _screen('share_new', act: (t, app, s, c) => newLink(t, app, c));
  _screen(
    'share_new_2',
    small: true,
    act: (t, app, s, c) async {
      await newLink(t, app, c);
      await _scroll(t, 420);
    },
  );
  _screen(
    'share_new_3',
    small: true,
    act: (t, app, s, c) async {
      await newLink(t, app, c);
      await _scroll(t, 3000);
    },
  );
  _screen(
    'share_members',
    act: (t, app, s, c) async {
      await share(t, app, c);
      await tapShown(t, find.text(currentL10n.cloudAccessTabMembers));
    },
  );
  _screen(
    'share_members_2',
    small: true,
    act: (t, app, s, c) async {
      await share(t, app, c);
      await tapShown(t, find.text(currentL10n.cloudAccessTabMembers));
      await _scroll(t, 3000);
    },
  );

  // Credentials to replace.
  _screen(
    'replace',
    act: (t, app, s, c) async {
      unawaited(
        showDialog<void>(
          context: c,
          builder: (_) => Dialog(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: SingleChildScrollView(
                child: CredentialReplacementPanel(
                  app: app,
                  vaultName: (id) => teamVaultDisplayName(app, id),
                  onEdit: (context, row) => editRecordOfOpenVault(
                    context,
                    app,
                    recordId: row.recordId,
                    hostProtocol: row.protocol,
                  ),
                  userId: bea,
                  store: MemoryReplacementTicksStore(),
                  load: () async => ReplacementList(
                    unopenedVaults: 2,
                    unreadableRecords: 1,
                    rows: [
                      for (final (name, lost) in [
                        ('Operations deploy key for all database hosts', 2),
                        ('Windows', 2),
                        ('root', null),
                      ])
                        ReplacementRow(
                          vaultId: reviewVaultId,
                          recordId: name,
                          name: name,
                          kind: AuthKind.password,
                          hosts: [
                            (
                              name: 'a-very-long-host-name.internal.example',
                              address: 'web.example.test:22',
                            ),
                          ],
                          lostAt: lost,
                          changed: false,
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );

  // Vault managers.
  _screen(
    'managers_appoint',
    small: true,
    act: (t, app, s, c) async {
      unawaited(
        showVaultManagersDialog(c, app: app, vaultId: reviewVaultId),
      );
    },
  );
  _screen(
    'managers',
    small: true,
    act: (t, app, s, c) async {
      unawaited(
        showVaultUnreadyDevicesDialog(c, const [
          VaultUnreadyDevice(
            username: longMail,
            deviceName: 'Alexandra’s old Android phone',
          ),
        ]),
      );
    },
  );
  _screen(
    'takeover',
    small: true,
    act: (t, app, s, c) async {
      unawaited(confirmVaultTakeOver(c, longVault));
    },
  );
}
