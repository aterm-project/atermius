import 'dart:convert';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/ui/admin_account_names.dart';
import 'package:aterm_client/ui/app_shell.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sodium/sodium_sumo.dart';

import 'support/settings_navigation.dart';

const _rootId = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const _userId = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const _invitationId = '55555555-5555-4555-8555-555555555555';
final _token = base64Url
    .encode(List<int>.generate(32, (index) => index))
    .replaceAll('=', '');

final _username = find.byKey(const ValueKey('admin_account_username'));
final _email = find.byKey(const ValueKey('admin_account_email'));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SodiumSumo sodium;
  setUpAll(() async => sodium = await SodiumSumoInit.init());

  group('what the two fields accept', () {
    final l10n = lookupAppLocalizations(const Locale('en'));

    ({String username, String? email})? read(
      String username,
      String email, {
      bool withEmail = true,
      AdminAccountMetadata? current,
      bool fixed = false,
      void Function(AccountNamesDraft draft)? then,
    }) {
      final draft = AccountNamesDraft(
        withEmail: withEmail,
        current: current,
        usernameFixed: fixed,
      );
      if (!fixed) draft.usernameController.text = username;
      draft.emailController.text = email;
      final names = draft.read(l10n);
      then?.call(draft);
      draft.dispose();
      return names;
    }

    test('either name, or both', () {
      expect(read(' AlexRiver ', ''), (username: 'alexriver', email: null));
      expect(read('alexriver', 'River@Example.test'), (
        username: 'alexriver',
        email: 'river@example.test',
      ));
      expect(read('', 'river@example.test'), (
        username: 'river@example.test',
        email: 'river@example.test',
      ));
      expect(read('river@example.test', ''), (
        username: 'river@example.test',
        email: 'river@example.test',
      ));
    });

    test('a mistake is named beside its own field', () {
      void refused(String username, String email, {String? name, String? mail}) =>
          expect(
            read(
              username,
              email,
              then: (draft) {
                expect(draft.usernameError, name);
                expect(draft.emailError, mail);
              },
            ),
            isNull,
          );
      refused('', '', name: l10n.accountNameOrEmailRequired);
      for (final bad in ['a', '-river', 'river.', 'ri ver', '河', 'x' * 65]) {
        refused(bad, '', name: l10n.accountNameInvalid);
      }
      refused('river', 'example.test', mail: l10n.accountEmailInvalid);
      refused('a@b.test', 'c@d.test', name: l10n.accountNameEmailMismatch);
      refused(
        'ri ver',
        'example.test',
        name: l10n.accountNameInvalid,
        mail: l10n.accountEmailInvalid,
      );
    });

    test('an older server takes an email address only', () {
      expect(read('', 'river@example.test', withEmail: false), (
        username: 'river@example.test',
        email: 'river@example.test',
      ));
      expect(
        read(
          '',
          'alexriver',
          withEmail: false,
          then: (draft) => expect(draft.emailError, l10n.accountEmailInvalid),
        ),
        isNull,
      );
    });

    test('an account keeps the username it has', () {
      final account = _metadata('old@example.test', 'new@example.test');
      expect(
        read('old@example.test', 'new@example.test', current: account),
        (username: 'old@example.test', email: 'new@example.test'),
      );
      final root = _metadata('root@example.test', 'root@example.test');
      expect(read('', '', current: root, fixed: true), (
        username: 'root@example.test',
        email: null,
      ));
    });

    test('a refusal lands on the field that was filled in', () {
      final draft = AccountNamesDraft(withEmail: true);
      addTearDown(draft.dispose);
      draft.emailController.text = 'river@example.test';
      expect(draft.refuse(l10n, 'USERNAME_TAKEN'), isTrue);
      expect(draft.emailError, l10n.accountEmailTaken);
      expect(draft.usernameError, isNull);
      draft.usernameController.text = 'river';
      expect(draft.refuse(l10n, 'USERNAME_TAKEN'), isTrue);
      expect(draft.usernameError, l10n.accountNameTaken);
      expect(draft.refuse(l10n, 'RATE_LIMITED'), isFalse);
      expect(draft.refuse(l10n, null), isFalse);
    });
  });

  Future<_Server> open(WidgetTester tester, {bool emails = true}) async {
    final server = _Server(emails: emails);
    final database = ClientDatabase.forTesting(NativeDatabase.memory());
    final api = ApiClient(
      baseUrl: 'https://names.example.test',
      client: MockClient(server.handle),
    )..accessToken = 'token';
    final app =
        AppController(
            sodium: sodium,
            database: database,
            secureStore: ClientSecureStore(),
          )
          ..api = api
          ..stage = ClientStage.workspace
          ..authenticatedUsernameForTesting = 'root@example.test'
          ..instance = InstanceInfo(
            instanceId: 'i',
            serverSpaceId: 's',
            generation: '1',
            protocolVersion: 1,
            setupRequired: false,
            capabilities: [if (emails) 'account_email_v1'],
          )
          ..account = AccountProfile.fromJson(server.me)
          ..page = WorkspacePage.admin;
    server.app = app;
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: AppShell(controller: app),
      ),
    );
    await tester.pump();
    await openSettingsCategory(tester, 'users', ifAvailable: true);
    await tester.pumpAndSettle();
    return server;
  }

  Future<void> close(WidgetTester tester, _Server server) async {
    await tester.pumpWidget(const SizedBox.shrink());
    server.app.dispose();
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets('an invitation carries a short username and an email', (
    tester,
  ) async {
    final server = await open(tester);
    await tester.tap(find.byKey(const ValueKey('admin_accounts_invite')));
    await tester.pumpAndSettle();
    await tester.enterText(_username, 'river!');
    await tester.tap(find.text('Create invitation'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Use 2 to 64 letters'), findsOneWidget);
    expect(server.issued, isEmpty);

    await tester.enterText(_username, 'AlexRiver');
    await tester.enterText(_email, 'alex@example.test');
    server.refuse = (409, 'EMAIL_TAKEN');
    await tester.tap(find.text('Create invitation'));
    await tester.pumpAndSettle();
    expect(find.text('Another account already uses this email.'), findsOneWidget);

    await tester.tap(find.text('Create invitation'));
    await tester.pumpAndSettle();
    expect(server.issued.last['username'], 'alexriver');
    expect(server.issued.last['email'], 'alex@example.test');
    expect(find.text(_token), findsOneWidget);
    expect(find.text('alexriver'), findsOneWidget);
    expect(find.text('alex@example.test'), findsOneWidget);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    await close(tester, server);
  });

  testWidgets('an older server is never sent an email', (tester) async {
    final server = await open(tester, emails: false);
    await tester.tap(find.byKey(const ValueKey('admin_accounts_invite')));
    await tester.pumpAndSettle();
    expect(_username, findsNothing);
    await tester.enterText(_email, 'river@example.test');
    await tester.tap(find.text('Create invitation'));
    await tester.pumpAndSettle();
    expect(server.issued.single.keys, isNot(contains('email')));
    expect(server.issued.single['username'], 'river@example.test');
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    await close(tester, server);
  });

  testWidgets('an account gets a username beside its email', (tester) async {
    final server = await open(tester);
    await tester.tap(find.byKey(const ValueKey('admin_account_$_userId')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('admin_account_edit_names')));
    await tester.pumpAndSettle();
    // The username that is the email shows once.
    expect(tester.widget<TextField>(_username).controller!.text, isEmpty);
    expect(
      tester.widget<TextField>(_email).controller!.text,
      'river@example.test',
    );
    await tester.enterText(_username, 'alexriver');
    await tester.tap(find.byKey(const ValueKey('admin_account_names_save')));
    await tester.pumpAndSettle();
    expect(server.renamed.single, {
      'username': 'alexriver',
      'email': 'river@example.test',
    });
    expect(
      find.byKey(const ValueKey('admin_account_names_dialog')),
      findsNothing,
    );
    expect(find.text('Username and email saved.'), findsOneWidget);
    // Table and panel both show the new name.
    expect(find.text('alexriver'), findsNWidgets(2));
    await tester.tap(find.byKey(const ValueKey('admin_account_drawer_close')));
    await tester.pumpAndSettle();
    await close(tester, server);
  });

  testWidgets('a root administrator changes only the email', (tester) async {
    final server = await open(tester);
    await tester.tap(find.byKey(const ValueKey('admin_account_$_rootId')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('admin_account_edit_names')));
    await tester.pumpAndSettle();
    expect(_username, findsNothing);
    expect(
      find.byKey(const ValueKey('admin_account_username_fixed')),
      findsOneWidget,
    );
    await tester.enterText(_email, 'me@example.test');
    await tester.tap(find.byKey(const ValueKey('admin_account_names_save')));
    await tester.pumpAndSettle();
    expect(server.renamed.single, {
      'username': 'root@example.test',
      'email': 'me@example.test',
    });
    expect(server.app.account!.email, 'me@example.test');
    await tester.tap(find.byKey(const ValueKey('admin_account_drawer_close')));
    await tester.pumpAndSettle();
    await close(tester, server);
  });

  test('a renamed account still finds its own password parameters', () async {
    final asked = <String>[];
    final server = _Server(emails: true)..me['username'] = 'alexriver';
    final app =
        AppController(
            sodium: sodium,
            database: ClientDatabase.forTesting(NativeDatabase.memory()),
            secureStore: ClientSecureStore(),
          )
          ..authenticatedUsernameForTesting = 'river@old.test'
          ..account = AccountProfile.fromJson({
            ...server.me,
            'username': 'river@old.test',
          });
    addTearDown(app.dispose);
    final api = ApiClient(
      baseUrl: 'https://names.example.test',
      client: MockClient((request) async {
        if (!request.url.path.endsWith('/prelogin')) {
          return server.handle(request);
        }
        final name = (jsonDecode(request.body) as Map)['username'] as String;
        asked.add(name);
        return _json({
          'account_id': name == 'alexriver' ? _rootId : _userId,
          'kdf': const <String, Object?>{},
        });
      }),
    );
    final prelogin = await app.preloginCurrentAccount(api);
    expect(prelogin['account_id'], _rootId);
    expect(asked, ['river@old.test', 'alexriver']);
    expect(app.authenticatedUsername, 'alexriver');
    await app.preloginCurrentAccount(api);
    expect(asked.last, 'alexriver');
    expect(asked, hasLength(3));
  });
}

AdminAccountMetadata _metadata(String username, String? email) =>
    AdminAccountMetadata(
      userId: _userId,
      username: username,
      email: email,
      status: 'active',
      createdAt: DateTime.utc(2026, 9),
      activeDeviceCount: 1,
      activeSessionCount: 1,
    );

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: const {'content-type': 'application/json'},
);

/// The routes of the users section, for a root administrator and one user.
class _Server {
  _Server({required this.emails});

  final bool emails;
  late AppController app;
  final issued = <Map<String, dynamic>>[];
  final renamed = <Map<String, dynamic>>[];
  (int, String)? refuse;

  final me = <String, dynamic>{
    'account_id': _rootId,
    'device_id': 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
    'account_key_envelope_version': 1,
    'account_key_envelope': <String, Object?>{},
    'username': 'root@example.test',
    'email': 'root@example.test',
    'policy': {'instance_admin': true},
  };
  final user = <String, dynamic>{
    'username': 'river@example.test',
    'email': 'river@example.test',
  };

  Map<String, dynamic> _row(String id, Map<String, dynamic> names) => {
    'user_id': id,
    'username': names['username'],
    if (emails) 'email': names['email'],
    'status': 'active',
    'created_at': '2026-09-01T00:00:00Z',
    'active_device_count': 1,
    'active_session_count': 1,
  };

  Future<http.Response> handle(http.Request request) async {
    if (refuse case (final status, final code)?
        when request.method != 'GET') {
      refuse = null;
      return _json({
        'error': {'code': code, 'message': 'refused'},
      }, status);
    }
    switch ((request.method, request.url.path)) {
      case ('GET', '/api/v1/me'):
        return _json(me);
      case ('GET', '/api/v1/admin/accounts'):
        expect(request.url.queryParameters['with_email'], 'true');
        return _json({
          'accounts': [_row(_rootId, me), _row(_userId, user)],
          'total': 2,
          'limit': 50,
          'offset': 0,
        });
      case ('GET', '/api/v1/admin/account-invitations'):
        return _json({
          'invitations': <Object>[],
          'total': 0,
          'limit': 50,
          'offset': 0,
        });
      case ('POST', '/api/v1/admin/account-invitations'):
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        issued.add(body);
        return _json({
          'invitation': {
            'invitation_id': _invitationId,
            'username': body['username'],
            if (body.containsKey('email')) 'email': body['email'],
            'created_at': '2026-10-01T09:00:00Z',
            'expires_at': '2026-10-08T09:00:00Z',
            'token': _token,
          },
        }, 201);
      case ('PUT', final path) when path.endsWith('/names'):
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        renamed.add(body);
        (path.contains(_rootId) ? me : user).addAll(body);
        return _json({...body, 'changed': true});
    }
    return _json({
      'error': {'code': 'NOT_FOUND', 'message': request.url.path},
    }, 404);
  }
}
