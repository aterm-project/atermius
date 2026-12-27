// Instance roles in the admin console: what each role sees, the password
// entered again, roles, "Remove this person" and the organization to-do list,
// against an in-memory fake of the server API.
import 'dart:convert';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/cloud/cloud_access_service.dart';
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/domain/instance_access.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/ui/app_shell.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/cloud_access/organizations_page.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sodium/sodium_sumo.dart';

import 'support/settings_navigation.dart';

const _me = '30000000-0000-4000-8000-000000000001';
const _bea = '30000000-0000-4000-8000-000000000002';
const _root = '30000000-0000-4000-8000-000000000003';
const _cy = '30000000-0000-4000-8000-000000000004';
const _org = '10000000-0000-4000-8000-000000000001';
const _vault = '40000000-0000-4000-8000-000000000001';
const _direct = '40000000-0000-4000-8000-000000000002';

const _all = [
  'accounts.read',
  'accounts.write',
  'audit.read',
  'organizations.read',
  'organizations.write',
  'overview.read',
  'roles.write',
  'vaults.quota',
  'vaults.read',
];

Map<String, Object?> _policy(String kind) => switch (kind) {
  'root' => {
    'instance_admin': true,
    'instance_role': 'root',
    'instance_capabilities': [..._all, 'root'],
  },
  'admin' => {
    'instance_admin': false,
    'instance_role': 'admin',
    'instance_capabilities': [
      for (final c in _all)
        if (c != 'roles.write') c,
    ],
  },
  'auditor' => {
    'instance_admin': false,
    'instance_role': 'auditor',
    'instance_capabilities': [
      'accounts.read',
      'audit.read',
      'organizations.read',
      'overview.read',
      'vaults.read',
    ],
  },
  'blocked' => {
    'instance_admin': false,
    'instance_role': null,
    'instance_role_blocked': 'mfa',
    'instance_capabilities': <String>[],
  },
  'old' => {'instance_admin': true},
  _ => {'instance_admin': false},
};

class _Server {
  final List<http.Request> requests = [];

  /// `METHOD /path` to (status, code); taken once unless [sticky].
  final Map<String, (int, String)> failures = {};
  bool sticky = false;

  String status = 'active';
  int sessions = 2;
  bool member = true;
  bool ownsVault = true;
  bool soleOwner = false;
  bool rotationPending = true;
  String orgRole = 'owner';
  Map<String, List<Object>> todo = {};
  List<String> teams = [];
  final Map<String, String> roles = {_root: 'root'};
  bool? twoStepAvailable;

  List<http.Request> get writes => requests
      .where((r) => r.method != 'GET' && !r.url.path.endsWith('/prelogin'))
      .toList();

  Map<String, Object?> _role(String id) => {
    'user_id': id,
    'username': switch (id) {
      _me => 'ada',
      _bea => 'bea',
      _root => 'rex',
      _ => 'cy',
    },
    'role': roles[id],
    'status': 'active',
    'mfa_enabled': id != _bea,
    'granted_by_username': id == _root ? null : 'rex',
    'granted_at': id == _root ? null : '2026-12-20T00:00:00Z',
  };

  Map<String, Object?> _offboarding({required bool account}) => {
    if (account)
      'account': {
        'user_id': _bea,
        'username': 'bea',
        'status': status,
        'active_sessions': sessions,
        'active_devices': 1,
      },
    'organizations': [
      if (member)
        {
          'org_id': _org,
          'name': 'Operations',
          'role': 'member',
          'sole_active_owner': soleOwner,
        },
    ],
    'owned_team_vaults': [
      if (member && ownsVault)
        {
          'vault_id': _vault,
          'org_id': _org,
          'org_name': 'Operations',
          'other_key_holders': 0,
        },
    ],
    'rotations': [
      if (rotationPending)
        {
          'vault_id': _vault,
          'org_id': _org,
          'owner_username': 'cy',
          'state': 'pending',
        },
    ],
    if (account)
      'direct_vaults': [
        {'vault_id': _direct, 'owner_username': 'cy', 'role': 'viewer'},
      ],
  };

  Future<http.Response> handle(http.Request request) async {
    requests.add(request);
    final path = request.url.path.replaceFirst('/api/v1', '');
    final key = '${request.method} $path';
    final failure = sticky ? failures[key] : failures.remove(key);
    if (failure != null) {
      return _json({
        'error': {'code': failure.$2, 'message': 'x'},
      }, failure.$1);
    }
    if (path == '/auth/prelogin') {
      return _json({
        'account_id': _me,
        'kdf': {
          'id': 'argon2id13',
          'salt': 'AAAAAAAAAAAAAAAAAAAAAA',
          'mem_kib': 65536,
          'iterations': 3,
          'parallelism': 1,
          'version': 1,
        },
      });
    }
    if (request.method == 'POST' &&
        path == '/admin/accounts/$_bea/password-reset') {
      if ((jsonDecode(request.body) as Map).containsKey('credentials')) {
        sessions = 0;
        return _json({'account_id': _bea, 'status': 'reset'});
      }
      return _json({
        'account_id': _bea,
        'reset_code': 'abcdefghijklmnopqrstuvwxyz123456',
        'expires_at': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 900,
      });
    }
    if (request.method == 'PUT' && path == '/admin/accounts/$_bea/status') {
      status = (jsonDecode(request.body) as Map)['status'] as String;
      sessions = 0;
      return _json({
        'account_id': _bea,
        'status': status,
        'revoked_sessions': 2,
        'updated_at': '2026-12-22T00:00:00Z',
      });
    }
    if (request.method == 'DELETE' && path.endsWith('/members/$_bea')) {
      member = false;
      return _json({'removed': true});
    }
    if (request.method == 'PUT' && path.startsWith('/admin/roles/')) {
      final id = path.split('/').last;
      roles[id] = (jsonDecode(request.body) as Map)['role'] as String;
      return _json(_role(id));
    }
    if (request.method == 'DELETE' && path.startsWith('/admin/roles/')) {
      final id = path.split('/').last;
      roles.remove(id);
      return _json({'user_id': id, 'removed': true});
    }
    if (request.method == 'POST' && path == '/orgs/$_org/teams') {
      teams.add((jsonDecode(request.body) as Map)['name'] as String);
      return _json({});
    }
    if (request.method != 'GET') return _json({});
    return switch (path) {
      '/admin/roles' => _json({
        'roles': [for (final id in roles.keys) _role(id)],
        'two_step_available': ?twoStepAvailable,
      }),
      '/admin/accounts' => _json({
        'accounts': [
          for (final (id, name) in [(_me, 'ada'), (_bea, 'bea'), (_cy, 'cy')])
            {
              'user_id': id,
              'username': name,
              'status': id == _bea ? status : 'active',
              'created_at': '2026-12-01T00:00:00Z',
              'active_device_count': 1,
              'active_session_count': id == _bea ? sessions : 1,
            },
        ],
        'total': 3,
        'limit': 50,
        'offset': 0,
      }),
      '/admin/accounts/$_bea/offboarding' => _json(
        _offboarding(account: true),
      ),
      '/orgs/$_org/members/$_bea/offboarding' => _json(
        _offboarding(account: false),
      ),
      '/orgs' => _json({
        'organizations': [
          {
            'org_id': _org,
            'name': 'Operations',
            'role': orgRole,
            'member_count': 1,
          },
        ],
        'can_create': false,
      }),
      '/orgs/$_org' => _json({
        'org_id': _org,
        'name': 'Operations',
        'revision': 1,
        'role': orgRole,
        'members': [
          {'user_id': _me, 'username': 'ada', 'role': orgRole},
          if (member) {'user_id': _bea, 'username': 'bea', 'role': 'member'},
        ],
        'teams': [
          for (final (i, name) in teams.indexed)
            {
              'team_id': 'team$i',
              'name': name,
              'revision': 1,
              'member_user_ids': <String>[],
            },
        ],
        'vaults': <Object>[],
      }),
      '/orgs/$_org/invitations' => _json({'invitations': <Object>[]}),
      '/orgs/$_org/todo' => _json(todo),
      '/vaults' => _json({'vaults': <Object>[]}),
      _ => _json({
        'error': {'code': 'NOT_FOUND', 'message': 'x'},
      }, 404),
    };
  }

  static http.Response _json(Object body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );
}

typedef _Harness = ({AppController app, _Server server});

void main() {
  late SodiumSumo sodium;
  late AppLocalizations l10n;

  setUpAll(() async {
    FlutterSecureStorage.setMockInitialValues({});
    sodium = await SodiumSumoInit.init();
    l10n = await AppLocalizations.delegate.load(const Locale('en'));
  });

  Future<_Harness> start(
    WidgetTester tester, {
    String role = 'root',
    _Server? server,
    bool roles = true,
    bool direct = false,
    WorkspacePage page = WorkspacePage.admin,
    Widget Function(AppController app)? home,
  }) async {
    tester.view.physicalSize = const Size(1280, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final fake = server ?? _Server();
    final database = ClientDatabase.forTesting(NativeDatabase.memory());
    final api = ApiClient(
      baseUrl: 'https://admin.example.test',
      client: MockClient(fake.handle),
    )..accessToken = 'test-token';
    final app =
        AppController(
            sodium: sodium,
            database: database,
            secureStore: ClientSecureStore(),
          )
          ..api = api
          ..stage = ClientStage.workspace
          ..authenticatedUsernameForTesting = 'ada'
          ..instance = InstanceInfo(
            instanceId: 'i',
            serverSpaceId: 's',
            generation: '1',
            protocolVersion: 1,
            setupRequired: false,
            capabilities: [
              'organizations',
              'organizations_v2',
              if (roles) 'instance_roles_v1',
              if (roles)
                direct ? 'admin_set_password_v1' : 'admin_password_reset_v1',
            ],
          )
          ..account = AccountProfile(
            accountId: _me,
            deviceId: 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
            accountKeyEnvelopeVersion: 1,
            accountKeyEnvelope: const {},
            policy: _policy(role),
          )
          ..page = page;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 30));
      app.dispose();
      api.close();
      await database.close();
    });
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizationSetup.delegates,
        supportedLocales: AppLocalizationSetup.locales,
        theme: buildAppTheme(),
        home: home?.call(app) ?? AppShell(controller: app),
      ),
    );
    await tester.pumpAndSettle();
    return (app: app, server: fake);
  }

  Finder key(String value) => find.byKey(ValueKey(value));

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<void> section(WidgetTester tester, String id) async {
    await openSettingsCategory(tester, id);
    await tester.pumpAndSettle();
  }

  Future<void> openAccount(WidgetTester tester, String userId) async {
    await section(tester, 'users');
    await tap(tester, key('admin_account_$userId'));
  }

  Future<void> password(WidgetTester tester) async {
    expect(key('admin_password_dialog'), findsOneWidget);
    await tester.enterText(key('admin_password_field'), 'correct horse battery');
    await tester.tap(key('admin_password_confirm'));
    // The derivation runs outside the fake clock.
    for (var i = 0; i < 100; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pumpAndSettle();
      if (key('admin_password_dialog').evaluate().isEmpty) break;
    }
  }

  Map<String, dynamic> body(http.Request request) =>
      jsonDecode(request.body) as Map<String, dynamic>;

  List<String> offered(AppController app) => [
    for (final id in [
      'instance',
      'users',
      'roles',
      'organizations',
      'security',
      'instance-vaults',
      'backup',
      'audit',
    ])
      if (key('settings_category_$id').evaluate().isNotEmpty) id,
  ];

  test('policy parsing', () {
    final old = InstanceAccess.fromPolicy(_policy('old'));
    expect(old.role, 'root');
    expect(old.can(InstanceCapability.rolesWrite), isTrue);
    final admin = InstanceAccess.fromPolicy(_policy('admin'));
    expect(admin.can(InstanceCapability.accountsWrite), isTrue);
    expect(admin.can(InstanceCapability.rolesWrite), isFalse);
    expect(admin.can(InstanceCapability.root), isFalse);
    final auditor = InstanceAccess.fromPolicy(_policy('auditor'));
    expect(auditor.can(InstanceCapability.accountsRead), isTrue);
    expect(auditor.can(InstanceCapability.accountsWrite), isFalse);
    final blocked = InstanceAccess.fromPolicy(_policy('blocked'));
    expect(blocked.role, isNull);
    expect(blocked.blockedByMfa, isTrue);
    expect(blocked.opensConsole, isTrue);
    expect(InstanceAccess.fromPolicy(_policy('none')).opensConsole, isFalse);
    expect(admin.losesAnythingOf(old), isTrue);
    expect(old.losesAnythingOf(admin), isFalse);
  });

  testWidgets('root is offered every section including Roles', (tester) async {
    final h = await start(tester);
    expect(
      offered(h.app),
      containsAll([
        'instance',
        'users',
        'roles',
        'organizations',
        'security',
        'instance-vaults',
        'backup',
        'audit',
      ]),
    );
  });

  testWidgets('an admin sees no root-only section', (tester) async {
    final h = await start(tester, role: 'admin');
    final shown = offered(h.app);
    expect(shown, containsAll(['users', 'roles', 'organizations', 'audit']));
    expect(shown, isNot(contains('security')));
    expect(shown, isNot(contains('backup')));
    expect(
      h.server.requests.map((r) => r.url.path),
      isNot(contains('/api/v1/admin/push/health')),
    );
  });

  testWidgets('an auditor sees no write button', (tester) async {
    final h = await start(tester, role: 'auditor');
    expect(offered(h.app), isNot(contains('security')));
    await openAccount(tester, _bea);
    expect(find.text(l10n.disableAccount), findsNothing);
    expect(key('admin_account_reset_password'), findsNothing);
    expect(find.text(l10n.revokeAllSessions), findsNothing);
    expect(key('admin_account_offboard'), findsNothing);
    expect(key('admin_role_make_admin'), findsNothing);
    expect(key('admin_account_role'), findsOneWidget);
    // Reading sessions stays allowed.
    expect(find.text(l10n.viewSessions), findsOneWidget);
    await tap(tester, key('admin_account_drawer_close'));
    expect(key('admin_account_invitation_issue'), findsNothing);
    await section(tester, 'roles');
    expect(key('admin_roles_give'), findsNothing);
    await tap(tester, key('admin_role_$_root'));
    expect(key('admin_role_remove'), findsNothing);
    expect(h.server.writes, isEmpty);
  });

  testWidgets('a blocked role gets one notice that leads to two-step', (
    tester,
  ) async {
    final h = await start(tester, role: 'blocked');
    expect(key('admin_role_blocked'), findsOneWidget);
    expect(find.text(l10n.adminRoleBlockedTitle), findsOneWidget);
    expect(key('settings_category_users'), findsNothing);
    await tap(tester, key('admin_role_blocked_set_up'));
    expect(h.app.page, WorkspacePage.settings);
  });

  testWidgets('no role means no console and no entry', (tester) async {
    final h = await start(tester, role: 'none', page: WorkspacePage.hosts);
    expect(h.app.canShowWorkspacePage(WorkspacePage.admin), isFalse);
    expect(key('home_nav_admin_console'), findsNothing);
  });

  testWidgets('an old server: everything as before, nothing new', (
    tester,
  ) async {
    final h = await start(tester, role: 'old', roles: false);
    expect(offered(h.app), contains('security'));
    expect(offered(h.app), isNot(contains('roles')));
    await openAccount(tester, _bea);
    expect(key('admin_account_offboard'), findsNothing);
    expect(key('admin_account_role'), findsNothing);
    expect(key('admin_account_reset_password'), findsNothing);
    await tap(tester, find.text(l10n.disableAccount));
    await tap(
      tester,
      find.widgetWithText(FilledButton, l10n.disableAccount).last,
    );
    expect(key('admin_password_dialog'), findsNothing);
    expect(body(h.server.writes.single), {'status': 'disabled'});
  });

  testWidgets('cloud administrators set a password without issuing a code', (
    tester,
  ) async {
    final h = await start(tester, direct: true);
    await openAccount(tester, _bea);
    await tap(tester, key('admin_account_reset_password'));
    final first = key('admin_reset_new_password');
    final confirm = key('admin_reset_confirm_password');
    final save = key('admin_reset_save');
    expect(tester.widget<TextField>(first).obscureText, isTrue);
    expect(tester.widget<TextField>(confirm).obscureText, isTrue);
    expect(key('admin_reset_issue'), findsNothing);
    expect(find.text(l10n.resetIssueExplanation), findsNothing);
    await tester.enterText(first, 'short');
    await tap(tester, save);
    expect(find.text(l10n.theMasterPasswordMustBeAt2), findsOneWidget);
    const passwordText = 'entered by the administrator';
    await tester.enterText(first, passwordText);
    await tester.enterText(confirm, 'a different value');
    await tap(tester, save);
    expect(find.text(l10n.theNewMasterPasswordsDoNot), findsOneWidget);
    expect(h.server.writes, isEmpty);
    await tester.enterText(confirm, passwordText);
    await tap(tester, save);
    expect(h.server.writes, isEmpty);
    await password(tester);
    final request = h.server.writes.single;
    expect(request.url.path, '/api/v1/admin/accounts/$_bea/password-reset');
    expect(request.body, isNot(contains(passwordText)));
    expect(request.body, isNot(contains('correct horse battery')));
    expect(
      body(request).keys,
      unorderedEquals(['login_verifier', 'credentials']),
    );
    final credentials = body(request)['credentials'] as Map<String, dynamic>;
    final params = KdfParameters.fromJson(
      credentials['new_kdf'] as Map<String, dynamic>,
    );
    final expected = await tester.runAsync(
      () => h.app.crypto.deriveLoginVerifier(passwordText, params),
    );
    expect(credentials['new_login_verifier'], encodeBase64Url(expected!));
    expect(key('admin_password_saved'), findsOneWidget);
    expect(key('admin_reset_code'), findsNothing);
    expect(first, findsNothing);
    expect(
      h.app.adminAccountsPage!.accounts
          .firstWhere((a) => a.userId == _bea)
          .activeSessionCount,
      0,
    );
  });

  testWidgets('password reset prompts root and clears the code on lock', (
    tester,
  ) async {
    final h = await start(tester);
    await openAccount(tester, _me);
    expect(key('admin_account_reset_password'), findsNothing);
    await tap(tester, key('admin_account_drawer_close'));
    await tap(tester, key('admin_account_$_bea'));
    await tap(tester, key('admin_account_reset_password'));
    await tap(tester, key('admin_reset_issue'));
    expect(h.server.writes, isEmpty);
    await password(tester);
    final request = h.server.writes.single;
    expect(request.url.path, '/api/v1/admin/accounts/$_bea/password-reset');
    expect(body(request).keys, ['login_verifier']);
    expect(request.body, isNot(contains('correct horse battery')));
    expect(key('admin_reset_code'), findsOneWidget);
    expect(find.text(l10n.expires), findsOneWidget);
    expect(key('admin_reset_issue'), findsNothing);
    h.app.workspaceLocked = true;
    h.app.notifyListeners();
    await tester.pumpAndSettle();
    expect(key('admin_reset_code'), findsNothing);
  });

  testWidgets('disabling asks for the password, again when it is wrong', (
    tester,
  ) async {
    final server = _Server()
      ..failures['PUT /admin/accounts/$_bea/status'] = (
        401,
        'REAUTH_REQUIRED',
      );
    final h = await start(tester, server: server);
    await openAccount(tester, _bea);
    await tap(tester, find.text(l10n.disableAccount));
    await tap(
      tester,
      find.widgetWithText(FilledButton, l10n.disableAccount).last,
    );
    await password(tester);
    // Refused: asked once more, saying why.
    expect(key('admin_password_dialog'), findsOneWidget);
    expect(find.text(l10n.adminRoleWrongPassword), findsOneWidget);
    await password(tester);
    expect(key('admin_password_dialog'), findsNothing);
    expect(h.server.writes, hasLength(2));
    final sent = body(h.server.writes.last);
    expect(sent['status'], 'disabled');
    expect(sent['login_verifier'], isA<String>());
    expect(h.server.status, 'disabled');
  });

  testWidgets('cancelling the password sends nothing', (tester) async {
    final h = await start(tester);
    await openAccount(tester, _bea);
    await tap(tester, find.text(l10n.disableAccount));
    await tap(
      tester,
      find.widgetWithText(FilledButton, l10n.disableAccount).last,
    );
    await tap(tester, find.text(l10n.cloudAccessCancel));
    expect(h.server.writes, isEmpty);
  });

  testWidgets('an admin cannot touch a root account', (tester) async {
    final server = _Server()..roles[_bea] = 'auditor';
    await start(tester, role: 'admin', server: server);
    await openAccount(tester, _bea);
    expect(find.text(l10n.adminRoleProtected), findsOneWidget);
    expect(find.text(l10n.disableAccount), findsNothing);
    expect(key('admin_account_reset_password'), findsNothing);
    expect(key('admin_account_offboard'), findsNothing);
    expect(key('admin_role_make_admin'), findsNothing);
  });

  testWidgets('root gives, changes and removes a role', (tester) async {
    final h = await start(tester);
    await openAccount(tester, _cy);
    await tap(tester, key('admin_role_make_auditor'));
    await password(tester);
    expect(h.server.roles[_cy], 'auditor');
    expect(body(h.server.writes.single)['role'], 'auditor');
    // The password is asked once while the panel is open.
    await tap(tester, key('admin_role_make_admin'));
    expect(key('admin_password_dialog'), findsNothing);
    expect(h.server.roles[_cy], 'admin');
    await tap(tester, key('admin_account_drawer_close'));

    await section(tester, 'roles');
    expect(key('admin_roles_table'), findsOneWidget);
    await tap(tester, key('admin_role_$_cy'));
    await tap(tester, key('admin_role_remove'));
    await tap(
      tester,
      find.widgetWithText(FilledButton, l10n.adminRoleRemove),
    );
    // A new panel asks again.
    await password(tester);
    expect(h.server.roles.containsKey(_cy), isFalse);
    expect(h.server.writes.last.method, 'DELETE');
    expect(body(h.server.writes.last)['login_verifier'], isA<String>());
    expect(key('admin_role_$_cy'), findsNothing);
  });

  testWidgets('root rows are read only and missing two-step is marked', (
    tester,
  ) async {
    await start(tester, server: _Server()..roles[_bea] = 'admin');
    await section(tester, 'roles');
    expect(key('admin_role_no_mfa_$_bea'), findsOneWidget);
    expect(key('admin_role_no_mfa_$_root'), findsNothing);
    await tap(tester, key('admin_role_$_root'));
    expect(find.text(l10n.adminRoleServerConfigured), findsWidgets);
    expect(key('admin_role_make_admin'), findsNothing);
    expect(key('admin_role_remove'), findsNothing);
  });

  testWidgets('a server without two-step sign-in is named as such', (
    tester,
  ) async {
    await start(tester, server: _Server()..twoStepAvailable = false);
    await section(tester, 'roles');
    expect(key('admin_roles_no_two_step'), findsOneWidget);
  });

  testWidgets('no such notice otherwise', (tester) async {
    await start(tester, server: _Server()..twoStepAvailable = true);
    await section(tester, 'roles');
    expect(key('admin_roles_table'), findsOneWidget);
    expect(key('admin_roles_no_two_step'), findsNothing);
  });

  for (final (status, code, text) in [
    (429, 'RATE_LIMITED', 'rate'),
    (403, 'INSTANCE_ROLE_PROTECTED', 'protected'),
    (403, 'INSTANCE_ADMIN_MFA_REQUIRED', 'mfa'),
    (409, 'INSTANCE_ROLE_ROOT', 'root'),
  ]) {
    testWidgets('a role change refused with $code says so', (tester) async {
      final server = _Server()..failures['PUT /admin/roles/$_cy'] = (
        status,
        code,
      );
      await start(tester, server: server);
      await openAccount(tester, _cy);
      await tap(tester, key('admin_role_make_admin'));
      await password(tester);
      expect(
        find.text(switch (text) {
          'rate' => l10n.cloudAccessErrorRateLimited,
          'protected' => l10n.adminRoleProtected,
          'mfa' => l10n.adminRoleBlockedTitle,
          _ => l10n.adminRoleErrorRoot,
        }),
        findsOneWidget,
      );
      expect(server.roles.containsKey(_cy), isFalse);
    });
  }

  Future<void> openPanel(WidgetTester tester) async {
    await openAccount(tester, _bea);
    await tap(tester, key('admin_account_offboard'));
  }

  String stepState(WidgetTester tester, String id) =>
      tester.widget<Text>(key('offboard_state_$id')).data!;

  testWidgets('offboarding shows each step and runs them one at a time', (
    tester,
  ) async {
    final h = await start(tester);
    await openPanel(tester);
    for (final id in ['account', 'vaults', 'organizations', 'keys']) {
      expect(stepState(tester, id), l10n.offboardPending, reason: id);
    }
    expect(find.text(l10n.offboardOnlyKeyHolder), findsOneWidget);
    expect(key('offboard_direct_$_direct'), findsOneWidget);

    await tap(tester, key('offboard_disable'));
    await tap(
      tester,
      find.widgetWithText(FilledButton, l10n.disableAccount).last,
    );
    await password(tester);
    expect(stepState(tester, 'account'), l10n.offboardDone);
    expect(key('offboard_disable'), findsNothing);

    await tap(tester, key('offboard_remove_$_org'));
    expect(
      find.text(l10n.offboardRemoveDetachMessage('1')),
      findsOneWidget,
    );
    await tap(
      tester,
      find.widgetWithText(FilledButton, l10n.cloudAccessRemove),
    );
    // Same panel: the password is not asked again.
    expect(key('admin_password_dialog'), findsNothing);
    final removal = h.server.writes.last;
    expect(
      removal.url.path,
      '/api/v1/admin/organizations/$_org/members/$_bea',
    );
    expect(body(removal)['detach_vaults'], isTrue);
    expect(body(removal)['login_verifier'], isA<String>());
    expect(stepState(tester, 'organizations'), l10n.offboardDone);
    expect(stepState(tester, 'vaults'), l10n.offboardDone);
    expect(stepState(tester, 'keys'), l10n.offboardPending);
  });

  testWidgets('offboarding reopens where the server is', (tester) async {
    final server = _Server()
      ..status = 'disabled'
      ..sessions = 0
      ..member = false;
    await start(tester, server: server);
    await openPanel(tester);
    expect(stepState(tester, 'account'), l10n.offboardDone);
    expect(stepState(tester, 'organizations'), l10n.offboardDone);
    expect(stepState(tester, 'keys'), l10n.offboardPending);
    await tap(tester, key('offboard_close'));
    server.rotationPending = false;
    await tap(tester, key('admin_account_offboard'));
    expect(
      server.requests
          .where((r) => r.url.path.endsWith('/offboarding'))
          .length,
      2,
    );
    expect(key('offboard_rotation_$_vault'), findsNothing);
  });

  testWidgets('a disabled account with sessions can have them revoked', (
    tester,
  ) async {
    final server = _Server()..status = 'disabled';
    server.failures['POST /admin/accounts/$_bea/sessions/revoke'] = (
      429,
      'RATE_LIMITED',
    );
    await start(tester, server: server);
    await openPanel(tester);
    await tap(tester, key('offboard_revoke'));
    await tap(
      tester,
      find.widgetWithText(FilledButton, l10n.revokeSessions),
    );
    await password(tester);
    expect(find.text(l10n.cloudAccessErrorRateLimited), findsOneWidget);
    expect(body(server.writes.single)['login_verifier'], isA<String>());
  });

  for (final (status, code, message) in [
    (401, 'REAUTH_REQUIRED', 'reauth'),
    (429, 'RATE_LIMITED', 'rate'),
    (403, 'INSTANCE_ROLE_PROTECTED', 'protected'),
    (403, 'INSTANCE_ADMIN_MFA_REQUIRED', 'mfa'),
    (409, 'MEMBER_OWNS_VAULTS', 'owns'),
    (409, 'ORG_LAST_OWNER', 'last'),
  ]) {
    testWidgets('a removal refused with $code', (tester) async {
      final server = _Server()
        ..ownsVault = false
        ..failures['DELETE /admin/organizations/$_org/members/$_bea'] = (
          status,
          code,
        );
      await start(tester, server: server);
      await openPanel(tester);
      await tap(tester, key('offboard_remove_$_org'));
      await tap(
        tester,
        find.widgetWithText(FilledButton, l10n.cloudAccessRemove),
      );
      await password(tester);
      if (message == 'reauth') {
        expect(find.text(l10n.adminRoleWrongPassword), findsOneWidget);
        await tap(tester, find.text(l10n.cloudAccessCancel));
        expect(key('offboard_action_error'), findsNothing);
      } else {
        expect(
          tester.widget<Text>(key('offboard_action_error')).data,
          switch (message) {
            'rate' => l10n.cloudAccessErrorRateLimited,
            'protected' => l10n.adminRoleProtected,
            'mfa' => l10n.adminRoleBlockedTitle,
            'owns' => l10n.offboardErrorOwnsVaults,
            _ => l10n.cloudAccessErrorLastOwner,
          },
        );
      }
      expect(stepState(tester, 'organizations'), l10n.offboardPending);
    });
  }

  testWidgets('the only active owner cannot be removed', (tester) async {
    await start(tester, server: _Server()..soleOwner = true);
    await openPanel(tester);
    expect(find.textContaining(l10n.offboardSoleOwner), findsOneWidget);
    expect(
      tester.widget<TextButton>(key('offboard_remove_$_org')).onPressed,
      isNull,
    );
  });

  Widget detail(AppController app) => OrganizationDetailPage(
    service: CloudAccessService(app),
    orgId: _org,
  );

  testWidgets('organization members are removed through the panel', (
    tester,
  ) async {
    final server = _Server()..ownsVault = false;
    await start(tester, role: 'none', server: server, home: detail);
    await tap(tester, find.byTooltip(l10n.cloudAccessRole));
    await tap(tester, find.text(l10n.offboardAction));
    expect(key('offboard_state_account'), findsNothing);
    expect(stepState(tester, 'organizations'), l10n.offboardPending);
    await tap(tester, key('offboard_remove_$_org'));
    await tap(
      tester,
      find.widgetWithText(FilledButton, l10n.cloudAccessRemove),
    );
    final removal = server.writes.single;
    expect(removal.url.path, '/api/v1/orgs/$_org/members/$_bea');
    // Refuse rather than silently take Vaults out.
    expect(removal.url.queryParameters, {'detach_vaults': 'false'});
    expect(key('admin_password_dialog'), findsNothing);
  });

  testWidgets('the to-do section appears only when something waits', (
    tester,
  ) async {
    final server = _Server();
    await start(tester, role: 'none', server: server, home: detail);
    expect(key('org-todo'), findsNothing);
    await tester.pumpWidget(const SizedBox());

    server.todo = {
      'waiting_for_owner': [
        {
          'vault_id': _vault,
          'owner_username': 'cy',
          'usernames': ['bea'],
        },
      ],
      'rotations': <Object>[],
      'single_key_holder': [
        {'vault_id': _direct, 'owner_username': 'cy'},
      ],
      'inactive_owner': <Object>[],
    };
    await start(tester, role: 'none', server: server, home: detail);
    expect(key('org-todo'), findsOneWidget);
    expect(find.text(l10n.offboardTodoWaiting), findsOneWidget);
    expect(find.text(l10n.offboardTodoSingleHolder), findsOneWidget);
    expect(find.text(l10n.offboardTodoRotation), findsNothing);
    // Not this account's Vault: nothing to open.
    expect(find.text(l10n.offboardOpen), findsNothing);
  });

  testWidgets('members and old servers get no to-do request', (tester) async {
    final member = _Server()..orgRole = 'member';
    await start(tester, role: 'none', server: member, home: detail);
    expect(member.requests.map((r) => r.url.path), isNot(contains(endsWith('/todo'))));
    await tester.pumpWidget(const SizedBox());
    final old = _Server();
    await start(
      tester,
      role: 'none',
      server: old,
      roles: false,
      home: detail,
    );
    expect(old.requests.map((r) => r.url.path), isNot(contains(endsWith('/todo'))));
  });

  testWidgets('a new team keeps the button busy until it is listed', (
    tester,
  ) async {
    final server = _Server();
    await start(tester, role: 'none', server: server, home: detail);
    await tap(tester, key('org-team-new'));
    await tester.enterText(find.byType(TextField), 'Night shift');
    await tester.tap(find.text(l10n.cloudAccessSave));
    await tester.pumpAndSettle();
    expect(find.text('Night shift'), findsOneWidget);
    expect(find.text(l10n.offboardMemberCount(0)), findsOneWidget);
    expect(tester.widget<TextButton>(key('org-team-new')).onPressed, isNotNull);
  });

  testWidgets('member counts are singular for one', (tester) async {
    await start(
      tester,
      role: 'none',
      home: (app) => OrganizationsPage(service: CloudAccessService(app)),
    );
    expect(find.textContaining('1 member'), findsOneWidget);
    expect(find.textContaining('1 members'), findsNothing);
  });
}
