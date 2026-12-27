// Organization management UI against an in-memory fake of the server API.
import 'dart:convert';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/cloud/cloud_access_service.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/cloud_access/organization_dialog.dart';
import 'package:aterm_client/ui/cloud_access/organizations_page.dart';
import 'package:aterm_client/ui/cloud_access/share_host_dialog.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sodium/sodium_sumo.dart';

const _org = '10000000-0000-4000-8000-000000000001';
const _team = '20000000-0000-4000-8000-000000000001';
const _owner = '30000000-0000-4000-8000-000000000001';
const _bea = '30000000-0000-4000-8000-000000000002';
const _cy = '30000000-0000-4000-8000-000000000003';
const _vault = '40000000-0000-4000-8000-000000000001';

/// The part of the server these screens talk to.
class _Server {
  String role = 'owner';
  bool attached = true;
  final List<http.Request> requests = [];

  /// `METHOD /path` to the error code it answers with.
  final Map<String, String> failures = {};
  List<Map<String, Object?>> grants = [];
  List<Map<String, Object?>> Function(String? before)? events;

  List<http.Request> get writes =>
      requests.where((r) => r.method != 'GET').toList();

  Future<http.Response> handle(http.Request request) async {
    requests.add(request);
    final path = request.url.path.replaceFirst('/api/v1', '');
    final failure = failures['${request.method} $path'];
    if (failure != null) {
      return _json({
        'error': {'code': failure, 'message': 'x'},
      }, 409);
    }
    if (request.method == 'DELETE' && path.endsWith('/organization')) {
      attached = false;
    }
    if (request.method != 'GET') return _json({});
    return switch (path) {
      '/orgs' => _json({
        'organizations': [
          {
            'org_id': _org,
            'name': 'Operations',
            'role': role,
            'member_count': 3,
          },
        ],
        'can_create': true,
      }),
      '/orgs/$_org' => _json({
        'org_id': _org,
        'name': 'Operations',
        'revision': 7,
        'role': role,
        'members': [
          {'user_id': _owner, 'username': 'ada', 'role': 'owner'},
          {'user_id': _bea, 'username': 'bea', 'role': 'member'},
          {'user_id': _cy, 'username': 'cy', 'role': 'member'},
        ],
        'teams': [
          {
            'team_id': _team,
            'name': 'On call',
            'revision': 4,
            'member_user_ids': [_bea],
          },
        ],
        'vaults': [
          {'vault_id': _vault, 'owner_username': 'ada'},
        ],
      }),
      '/orgs/$_org/invitations' => _json({
        'invitations': [
          {
            'invitation_id': 'i1',
            'intended_username': 'dee',
            'role': 'member',
            'status': 'accepted',
            'expires_at': '2026-12-30T00:00:00Z',
          },
        ],
      }),
      '/orgs/$_org/audit' => _audit(request.url.queryParameters['before']),
      '/vaults/$_vault/grants' => _json(
        attached
            ? {
                'organization': {'org_id': _org, 'name': 'Operations'},
                'grants_revision': 2,
                'caller_is_vault_owner': true,
                'grants': grants,
              }
            : {'organization': null, 'grants': <Object>[]},
      ),
      '/vaults/$_vault/key-distribution' => _json({
        'pending_additions': <Object>[],
        'pending_removals': <Object>[],
      }),
      '/vaults' => _json({'vaults': <Object>[]}),
      _ => _json({}, 404),
    };
  }

  http.Response _audit(String? before) {
    final list = events?.call(before) ?? const [];
    return _json({
      'events': list,
      'next_before': before == null && list.isNotEmpty ? 5 : null,
    });
  }

  static http.Response _json(Object body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );
}

void main() {
  late SodiumSumo sodium;
  late AppLocalizations l10n;

  setUpAll(() async {
    FlutterSecureStorage.setMockInitialValues({});
    sodium = await SodiumSumoInit.init();
    l10n = await AppLocalizations.delegate.load(const Locale('en'));
  });

  Future<CloudAccessService> open(
    WidgetTester tester,
    _Server server,
    Widget Function(CloudAccessService<AppController>) page, {
    bool v2 = true,
    Size size = const Size(800, 1400),
    Locale locale = const Locale('en'),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final database = ClientDatabase.forTesting(NativeDatabase.memory());
    final api = ApiClient(
      baseUrl: 'https://orgs.example.test',
      client: MockClient(server.handle),
    )..accessToken = 'test-token';
    final app =
        AppController(
            sodium: sodium,
            database: database,
            secureStore: ClientSecureStore(),
          )
          ..api = api
          ..instance = InstanceInfo(
            instanceId: 'i',
            serverSpaceId: 's',
            generation: 'g',
            protocolVersion: 1,
            setupRequired: false,
            capabilities: ['organizations', if (v2) 'organizations_v2'],
          );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      // Let notices time out before their timers count as pending.
      await tester.pump(const Duration(seconds: 30));
      app.dispose();
      api.close();
      await database.close();
    });
    final service = CloudAccessService(app);
    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizationSetup.delegates,
        supportedLocales: AppLocalizationSetup.locales,
        theme: buildAppTheme(locale: locale),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context)
                  .push(MaterialPageRoute<void>(builder: (_) => page(service))),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return service;
  }

  Widget detail(CloudAccessService<AppController> service) =>
      OrganizationDetailPage(service: service, orgId: _org);
  Widget panel(CloudAccessService<AppController> service) => Scaffold(
    body: SingleChildScrollView(
      child: VaultGrantsPanel(service: service, vaultId: _vault),
    ),
  );

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<void> teamAction(WidgetTester tester, String label) async {
    await tap(tester, find.byKey(const ValueKey('org-team-actions-$_team')));
    await tap(tester, find.text(label).last);
  }

  testWidgets('organization dialogs keep their opener and use opaque fills', (
    tester,
  ) async {
    await open(
      tester,
      _Server(),
      (service) => Scaffold(body: CloudAccessAccountCard(service: service)),
      size: const Size(1440, 900),
    );
    final opener = find.byType(CloudAccessAccountCard);
    final original = tester.element(opener);
    await tap(tester, opener);
    final list = find.byType(OrganizationsPage);
    expect(list, findsOneWidget);
    expect(tester.element(opener), same(original));
    await tap(tester, find.text('Operations'));
    final detail = find.byType(OrganizationDetailPage);
    final dialog = find.descendant(of: detail, matching: find.byType(Dialog));
    expect(ModalRoute.of(tester.element(detail))!.opaque, isFalse);
    final frame = tester.widget<Dialog>(dialog);
    expect(frame.backgroundColor!.a, 1);
    expect((frame.shape! as OutlinedBorder).side, BorderSide.none);
    final title = find.descendant(
      of: detail,
      matching: find.text('Operations'),
    );
    final panel = find
        .ancestor(of: title, matching: find.byType(Material))
        .last;
    final rect = tester.getRect(panel);
    expect(rect.width, lessThanOrEqualTo(840));
    expect(rect.center, const Offset(720, 450));
    final sections = find.descendant(
      of: detail,
      matching: find.byType(OrganizationSection),
    );
    expect(sections, findsWidgets);
    for (final section in sections.evaluate()) {
      final material = tester.widget<Material>(
        find
            .descendant(
              of: find.byWidget(section.widget),
              matching: find.byType(Material),
            )
            .first,
      );
      expect(material.color!.a, 1);
      expect(material.color, isNot(frame.backgroundColor));
      expect((material.shape! as OutlinedBorder).side, BorderSide.none);
    }
    final close = find.descendant(
      of: detail,
      matching: find.byType(CloseButton),
    );
    final location = tester.getCenter(close);
    await tap(tester, find.byKey(const ValueKey('org-activity')));
    expect(tester.getCenter(close), location);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(detail, findsOneWidget);
    await tap(tester, close);
    expect(detail, findsNothing);
    expect(list, findsOneWidget);
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(list, findsNothing);
    expect(tester.element(opener), same(original));
  });

  testWidgets('team deletion asks first and cancelling sends nothing', (
    tester,
  ) async {
    final server = _Server();
    await open(tester, server, detail);
    await teamAction(tester, l10n.orgManageDelete);
    expect(
      find.text(l10n.orgManageDeleteTeamMessage('On call')),
      findsOneWidget,
    );
    await tap(tester, find.text(l10n.cloudAccessCancel));
    expect(server.writes, isEmpty);

    await teamAction(tester, l10n.orgManageDelete);
    await tap(tester, find.widgetWithText(FilledButton, l10n.orgManageDelete));
    expect(server.writes.single.method, 'DELETE');
    expect(server.writes.single.url.path, '/api/v1/orgs/$_org/teams/$_team');
  });

  testWidgets('renaming sends the loaded revision and reports a conflict', (
    tester,
  ) async {
    final server = _Server();
    await open(tester, server, detail);
    await tap(tester, find.byKey(const ValueKey('org-actions')));
    await tap(tester, find.text(l10n.orgManageRename));
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'Operations',
    );
    await tester.enterText(find.byType(TextField), 'Platform');
    await tap(tester, find.text(l10n.cloudAccessSave));
    expect(jsonDecode(server.writes.single.body), {
      'name': 'Platform',
      'expected_revision': 7,
    });

    server.requests.clear();
    server.failures['PUT /orgs/$_org/teams/$_team'] = 'TEAM_REVISION_CONFLICT';
    await teamAction(tester, l10n.orgManageRename);
    await tester.enterText(find.byType(TextField), 'Night shift');
    await tap(tester, find.text(l10n.cloudAccessSave));
    expect(jsonDecode(server.writes.single.body), {
      'name': 'Night shift',
      'expected_revision': 4,
    });
    expect(find.text(l10n.orgManageErrorTeamConflict), findsOneWidget);
    expect(
      server.requests.where((r) => r.url.path == '/api/v1/orgs/$_org'),
      isNotEmpty,
      reason: 'reloaded after the conflict',
    );
  });

  testWidgets('a refused organization deletion says why and stays', (
    tester,
  ) async {
    final server = _Server()..failures['DELETE /orgs/$_org'] = 'ORG_HAS_VAULTS';
    await open(tester, server, detail);
    Future<void> delete() async {
      await tap(tester, find.byKey(const ValueKey('org-actions')));
      await tap(tester, find.text(l10n.orgManageDeleteOrg));
      await tap(
        tester,
        find.widgetWithText(FilledButton, l10n.orgManageDelete),
      );
    }

    await delete();
    expect(find.text(l10n.orgManageErrorHasVaults), findsOneWidget);
    expect(find.byType(OrganizationDetailPage), findsOneWidget);

    server.failures.clear();
    // The notice sits over the app bar's menu until it times out.
    await tester.pump(const Duration(seconds: 30));
    await tester.pumpAndSettle();
    await delete();
    expect(find.byType(OrganizationDetailPage), findsNothing);
  });

  testWidgets('admins rename but cannot delete the organization', (
    tester,
  ) async {
    await open(tester, _Server()..role = 'admin', detail);
    await tap(tester, find.byKey(const ValueKey('org-actions')));
    expect(find.text(l10n.orgManageRename), findsOneWidget);
    expect(find.text(l10n.orgManageDeleteOrg), findsNothing);
  });

  testWidgets('plain members see no management actions', (tester) async {
    await open(tester, _Server()..role = 'member', detail);
    expect(find.text('On call'), findsOneWidget);
    expect(find.byKey(const ValueKey('org-actions')), findsNothing);
    expect(find.byKey(const ValueKey('org-team-actions-$_team')), findsNothing);
    expect(find.byKey(const ValueKey('org-activity')), findsNothing);
    expect(find.text(l10n.cloudAccessInvitations), findsNothing);
  });

  testWidgets('activity is hidden without the capability', (tester) async {
    await open(tester, _Server(), detail, v2: false);
    expect(find.byKey(const ValueKey('org-activity')), findsNothing);
    expect(find.textContaining(l10n.orgManageStatusAccepted), findsOneWidget);
  });

  testWidgets('activity lists events and loads older ones', (tester) async {
    Map<String, Object?> event(int id, String action, {String? subject}) => {
      'event_id': id,
      'action': action,
      'actor_username': 'ada',
      'subject_type': 'user',
      'subject_name': subject,
      'subject_id': _vault,
      'role': null,
      'occurred_at': '2026-12-21T10:00:00Z',
    };
    final server = _Server()
      ..events = (before) => before == null
          ? [
              event(9, 'org.member_removed', subject: 'bea'),
              {...event(8, 'org.vault_attached'), 'subject_type': 'vault'},
              {
                ...event(7, 'org.grant_set', subject: 'cy'),
                'vault_id': _vault,
                'role': 'editor',
              },
              event(5, 'org.something_new'),
              {...event(6, 'org.created'), 'actor_username': null},
            ]
          : [event(4, 'team.created', subject: 'On call')];
    await open(tester, server, detail);
    await tap(tester, find.byKey(const ValueKey('org-activity')));
    expect(
      find.text(l10n.orgManageEventMemberRemoved('ada', 'bea')),
      findsOneWidget,
    );
    expect(
      find.text(l10n.orgManageEventVaultAttached('ada', '40000000')),
      findsOneWidget,
    );
    // Whose access, to what, and to which Vault.
    expect(find.text(l10n.orgManageEventGrantSet('ada', 'cy')), findsOneWidget);
    final vault = l10n.vaultSubstring('40000000');
    expect(
      find.textContaining('${l10n.cloudAccessRoleEditor} · $vault'),
      findsOneWidget,
    );
    expect(find.text('org.something_new'), findsOneWidget);
    expect(find.text(l10n.orgManageEventCreated('—')), findsOneWidget);
    await tap(tester, find.byKey(const ValueKey('org-activity-more')));
    expect(server.requests.last.url.queryParameters['before'], '5');
    expect(
      find.text(l10n.orgManageEventTeamCreated('ada', 'On call')),
      findsOneWidget,
    );
    expect(
      find.text(l10n.orgManageEventMemberRemoved('ada', 'bea')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('org-activity-more')), findsNothing);
  });

  testWidgets('add grant leaves out the Vault owner and existing grantees', (
    tester,
  ) async {
    final server = _Server()
      ..grants = [
        {
          'principal_type': 'user',
          'principal_id': _bea,
          'role': 'viewer',
          'name': 'bea',
        },
      ];
    await open(tester, server, panel);
    await tap(tester, find.byKey(const ValueKey('vault-add-grant')));
    final items = find.byWidgetPredicate((w) => w is PopupMenuItem);
    Finder item(String text) =>
        find.descendant(of: items, matching: find.text(text));
    expect(item('cy'), findsOneWidget);
    expect(item(l10n.cloudAccessTeamLabel('On call')), findsOneWidget);
    expect(item('ada'), findsNothing);
    expect(item('bea'), findsNothing);
  });

  testWidgets('add grant is disabled when nobody is left', (tester) async {
    final server = _Server()
      ..grants = [
        for (final (type, id) in [
          ('team', _team),
          ('user', _bea),
          ('user', _cy),
        ])
          {'principal_type': type, 'principal_id': id, 'role': 'viewer'},
      ];
    await open(tester, server, panel);
    expect(
      tester
          .widget<PopupMenuButton<(String, String)>>(
            find.byKey(const ValueKey('vault-add-grant')),
          )
          .enabled,
      isFalse,
    );
  });

  testWidgets('the Vault owner removes the Vault from its organization', (
    tester,
  ) async {
    final server = _Server();
    await open(tester, server, panel);
    final remove = find.byKey(const ValueKey('vault-remove-from-org'));
    await tap(tester, remove);
    expect(find.text(l10n.orgManageDetachMessage), findsOneWidget);
    await tap(tester, find.text(l10n.cloudAccessCancel));
    expect(server.writes, isEmpty);

    await tap(tester, remove);
    await tap(
      tester,
      find.widgetWithText(FilledButton, l10n.cloudAccessRemove),
    );
    expect(server.writes.single.method, 'DELETE');
    expect(
      server.writes.single.url.path,
      '/api/v1/vaults/$_vault/organization',
    );
    expect(find.text(l10n.cloudAccessAttachOrg), findsOneWidget);
    expect(
      server.requests.where((r) => r.url.path == '/api/v1/vaults'),
      isNotEmpty,
      reason: 'the team Vault mapping is refreshed',
    );
  });

  for (final language in ['en', 'zh', 'ja', 'ru']) {
    testWidgets('360 px wide layouts do not overflow ($language)', (
      tester,
    ) async {
      final server = _Server()
        ..events = (_) => [
          {
            'event_id': 1,
            'action': 'org.owner_set_by_admin',
            'actor_username': 'a-rather-long-account-name@example.test',
            'subject_name': 'another-long-account-name@example.test',
            'role': 'owner',
            'occurred_at': '2026-12-21T10:00:00Z',
          },
        ];
      final locale = Locale(language);
      const size = Size(360, 760);
      await open(tester, server, detail, size: size, locale: locale);
      expect(tester.takeException(), isNull);
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('org-activity')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tap(tester, find.byKey(const ValueKey('org-activity')));
      expect(tester.takeException(), isNull);
    });

    testWidgets('360 px wide access panel does not overflow ($language)', (
      tester,
    ) async {
      final server = _Server()
        ..grants = [
          {
            'principal_type': 'user',
            'principal_id': _bea,
            'role': 'editor',
            'name': 'a-rather-long-account-name@example.test',
          },
        ];
      await open(
        tester,
        server,
        panel,
        size: const Size(360, 760),
        locale: Locale(language),
      );
      expect(tester.takeException(), isNull);
    });
  }
}
