import 'dart:convert';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/domain/connection_source.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/ssh/cloud_ssh.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/ui/app_shell.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/cloud_ssh_collaboration.dart';
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sodium/sodium_sumo.dart';

import 'support/l10n_fixture.dart';

const _hostId = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
const _vaultId = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const _plain = HostRecord(
  id: _hostId,
  name: 'Shared host',
  address: 'host.test',
  username: 'root',
);

// A source this server does not offer: connecting opens an error tab and
// dials nothing.
final _host = HostConnectionSource.write(_plain, HostConnectionSource.server);

/// What the fake server answers.
class _Cloud {
  List<Map<String, Object?>> usage = [];
  List<Map<String, Object?>> maintenance = [];
  List<Map<String, Object?>> joinable = [];
  var joinStatus = 'pending';
  var joinCode = 200;
  final requests = <String>[];
  final bodies = <Map<String, dynamic>>[];

  Future<http.Response> answer(http.Request request) async {
    final path = request.url.path;
    requests.add('${request.method} ${path.split('/v1/').last}');
    if (request.method == 'PUT' && path.endsWith('/maintenance')) {
      bodies.add(jsonDecode(request.body) as Map<String, dynamic>);
    }
    if (path.contains('/join-requests')) {
      if (joinCode != 200) {
        return http.Response(
          jsonEncode({'code': 'CLOUD_SSH_BUSY', 'message': 'busy'}),
          joinCode,
          headers: {'content-type': 'application/json'},
        );
      }
      return _json(
        request.method == 'POST'
            ? {
                'request_id': 'request',
                'expires_at': DateTime.now()
                    .add(const Duration(seconds: 60))
                    .toUtc()
                    .toIso8601String(),
              }
            : {'status': joinStatus},
      );
    }
    if (path.endsWith('/joinable')) return _json({'sessions': joinable});
    if (path.contains('/cloud-ssh')) return _json({'sessions': []});
    return _json({
      'ttl_seconds': 90,
      'usage': usage,
      'maintenance': maintenance,
    });
  }

  static http.Response _json(Object body) => http.Response(
    jsonEncode(body),
    200,
    headers: {'content-type': 'application/json'},
  );

  void use(String user) => usage.add({
    'host_id': _hostId,
    'user_id': user,
    'username': '$user@example.test',
    'device_name': 'laptop',
    'via': 'direct',
    'started_at': DateTime.now().toUtc().toIso8601String(),
    'this_device': false,
  });

  void mark(String by, {Duration left = const Duration(hours: 1)}) =>
      maintenance = [
        {
          'host_id': _hostId,
          'set_by': by,
          'set_at': DateTime.now().toUtc().toIso8601String(),
          'until': DateTime.now().add(left).toUtc().toIso8601String(),
          'note_envelope': null,
        },
      ];
}

const _capabilities = [
  'cloud_ssh',
  'cloud_ssh_join_v1',
  'host_activity_v1',
];

void main() {
  useAppLocaleFixture('en');

  Future<AppController> mount(
    WidgetTester tester,
    _Cloud cloud, {
    String role = 'editor',
    List<String> capabilities = _capabilities,
    int members = 3,
  }) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final db = ClientDatabase.forTesting(NativeDatabase.memory());
    final app =
        AppController(
            sodium: await SodiumSumoInit.init(),
            database: db,
            secureStore: ClientSecureStore(),
          )
          ..stage = ClientStage.workspace
          ..page = WorkspacePage.hosts
          ..session = const AuthSession(
            accountId: 'me',
            deviceId: 'device',
            accessToken: 'test',
            refreshToken: 'refresh',
            expiresIn: 600,
            vaults: [],
          )
          ..api = ApiClient(
            baseUrl: 'https://server.test',
            client: MockClient(cloud.answer),
          )
          ..instance = InstanceInfo(
            instanceId: 'instance',
            serverSpaceId: 'space',
            generation: '1',
            protocolVersion: 1,
            setupRequired: false,
            capabilities: capabilities,
          )
          ..activeVault = VaultDescriptor(
            id: _vaultId,
            role: role,
            activeKeyEpoch: '1',
            membershipVersion: '1',
            canWrite: role != 'viewer',
          );
    app.hosts.add(_host);
    app.setVaultActiveMembersForTesting(_vaultId, members);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizationSetup.delegates,
        supportedLocales: AppLocalizationSetup.locales,
        theme: buildAppTheme(),
        home: AppShell(controller: app),
      ),
    );
    await tester.pumpAndSettle();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await app.disconnectAllTerminalTabs();
      app.dispose();
      await tester.pump(const Duration(seconds: 6));
      await db.close();
    });
    return app;
  }

  const sign = ValueKey('host-in-use-$_hostId');
  const wrench = ValueKey('host-maintenance-$_hostId');
  const card = ValueKey('host_connect_$_hostId');
  const prompt = ValueKey('host-maintenance-confirm');

  Future<void> openMenu(WidgetTester tester) async {
    // On the name: a long press on the sign shows who is there instead.
    await tester.longPress(find.text('Shared host'));
    await tester.pumpAndSettle();
  }

  testWidgets('the card shows others, not my own other device', (tester) async {
    final cloud = _Cloud()..use('me');
    await mount(tester, cloud);
    expect(find.byKey(sign), findsNothing);
    cloud
      ..use('ann')
      ..use('bob');
    await tester.pump(const Duration(seconds: 30));
    await tester.pumpAndSettle();
    expect(find.byKey(sign), findsOneWidget);
    expect(
      find.descendant(of: find.byKey(sign), matching: find.text('2')),
      findsOneWidget,
    );
    final tooltip = tester.widget<Tooltip>(find.byKey(sign)).message!;
    expect(tooltip, contains('ann@example.test · since'));
    expect(tooltip, isNot(contains('me@example.test')));
    await openMenu(tester);
    await tester.tap(find.text('Properties'));
    await tester.pumpAndSettle();
    expect(find.textContaining('bob@example.test · since'), findsOneWidget);
  });

  testWidgets('nothing is shown or asked on an old server or alone', (
    tester,
  ) async {
    for (final (capabilities, members) in [
      (const ['cloud_ssh'], 3),
      (_capabilities, 1),
    ]) {
      final cloud = _Cloud()
        ..use('ann')
        ..mark('ann@example.test');
      await mount(
        tester,
        cloud,
        capabilities: capabilities,
        members: members,
      );
      expect(find.byKey(sign), findsNothing);
      expect(find.byKey(wrench), findsNothing);
      expect(
        cloud.requests.where((r) => r.contains('host-activity')),
        isEmpty,
      );
      await openMenu(tester);
      expect(find.text('Maintenance…'), findsNothing);
      await tester.tapAt(const Offset(2, 2));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('an editor sets maintenance and ends it', (tester) async {
    final cloud = _Cloud();
    await mount(tester, cloud);
    await openMenu(tester);
    await tester.tap(find.text('Maintenance…'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('host-maintenance-end')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('host-maintenance-for-240')));
    cloud.mark('me@example.test', left: const Duration(hours: 4));
    await tester.tap(find.byKey(const ValueKey('host-maintenance-set')));
    await tester.pumpAndSettle();
    final until = DateTime.parse(cloud.bodies.single['until'] as String);
    expect(
      until.difference(DateTime.now()).inMinutes,
      inInclusiveRange(238, 240),
    );
    expect(cloud.bodies.single['note_envelope'], isNull);
    expect(find.byKey(wrench), findsOneWidget);
    await openMenu(tester);
    await tester.tap(find.text('Maintenance…'));
    await tester.pumpAndSettle();
    cloud.maintenance = [];
    await tester.tap(find.byKey(const ValueKey('host-maintenance-end')));
    await tester.pumpAndSettle();
    expect(
      cloud.requests,
      contains('DELETE vaults/$_vaultId/hosts/$_hostId/maintenance'),
    );
    expect(find.byKey(wrench), findsNothing);
  });

  testWidgets('a viewer sees the mark but cannot set it, and is asked', (
    tester,
  ) async {
    final cloud = _Cloud()..mark('ann@example.test');
    final app = await mount(tester, cloud, role: 'viewer');
    expect(find.byKey(wrench), findsOneWidget);
    await openMenu(tester);
    expect(find.text('Maintenance…'), findsNothing);
    await tester.tapAt(const Offset(2, 2));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(card));
    await tester.pumpAndSettle();
    expect(find.byKey(prompt), findsOneWidget);
    expect(find.textContaining('ann@example.test · until'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey('host-maintenance-cancel')));
    await tester.pumpAndSettle();
    expect(app.terminalTabs, isEmpty);

    await tester.tap(find.byKey(card));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('host-maintenance-connect')));
    await tester.pumpAndSettle();
    expect(find.byKey(prompt), findsNothing);
    expect(app.terminalTabs, hasLength(1));
  });

  testWidgets('own and expired maintenance ask nothing', (tester) async {
    for (final (by, left) in [
      ('me@example.test', const Duration(hours: 1)),
      ('ann@example.test', const Duration(seconds: -1)),
    ]) {
      final cloud = _Cloud()..mark(by, left: left);
      // No Server Sync here, so connecting stays on the unavailable source.
      final app = await mount(
        tester,
        cloud,
        capabilities: const ['host_activity_v1'],
      );
      // The signed-in name is what tells my own mark from another's.
      app.authenticatedUsernameForTesting = 'me@example.test';
      await tester.tap(find.byKey(card));
      await tester.pumpAndSettle();
      expect(find.byKey(prompt), findsNothing, reason: by);
      expect(app.terminalTabs, hasLength(1), reason: by);
      await app.disconnectAllTerminalTabs();
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('a colleague\'s window is offered in the chooser', (tester) async {
    final cloud = _Cloud()
      ..joinable = [
        {
          'session_id': 'window',
          'host_id': _hostId,
          'starter_username': 'ann@example.test',
          'created_at': DateTime.now().toUtc().toIso8601String(),
          'columns': 80,
          'rows': 24,
          'participants': 1,
        },
      ];
    await mount(tester, cloud, role: 'viewer');
    await tester.tap(find.byKey(card));
    await tester.pumpAndSettle();
    expect(find.text("Join ann@example.test's session"), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('session-join-window')));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Waiting for ann@example.test…'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('session-join-cancel')));
    await tester.pumpAndSettle();
    expect(
      cloud.requests,
      contains(
        'DELETE vaults/$_vaultId/cloud-ssh/window/join-requests/request',
      ),
    );
  });

  testWidgets('a refused, unanswered or busy request says so', (tester) async {
    for (final (status, code, text) in [
      ('denied', 200, 'Request refused'),
      ('expired', 200, 'No answer'),
      ('pending', 429, 'Cannot ask right now'),
      ('pending', 404, 'Session ended'),
    ]) {
      final cloud = _Cloud()
        ..joinStatus = status
        ..joinCode = code;
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizationSetup.delegates,
          supportedLocales: AppLocalizationSetup.locales,
          theme: buildAppTheme(),
          home: Builder(
            builder: (c) {
              context = c;
              return const SizedBox();
            },
          ),
        ),
      );
      final approved = showCloudSshJoinDialog(
        context,
        CloudSshApi(
          ApiClient(
            baseUrl: 'https://server.test',
            client: MockClient(cloud.answer),
          ),
          'vault',
        ),
        const CloudSshJoinable(
          sessionId: 'window',
          hostId: _hostId,
          starter: 'ann',
          columns: 80,
          rows: 24,
          participants: 1,
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
      expect(find.text(text), findsOneWidget, reason: text);
      await tester.tap(find.byKey(const ValueKey('session-join-cancel')));
      await tester.pumpAndSettle();
      expect(await approved, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  group('participants', () {
    CloudSshRoster roster({
      required String you,
      String controller = 'ann',
      bool canControl = true,
      List<CloudSshRequest> requests = const [],
    }) => CloudSshRoster(
      controller: controller,
      you: you,
      participants: [
        const CloudSshParticipant(
          userId: 'ann',
          username: 'ann',
          starter: true,
          canControl: true,
        ),
        CloudSshParticipant(
          userId: 'bob',
          username: 'bob',
          starter: false,
          canControl: canControl,
        ),
      ],
      requests: requests,
    );

    Future<_Attachment> show(WidgetTester tester, CloudSshRoster roster) async {
      final attachment = _Attachment();
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizationSetup.delegates,
          supportedLocales: AppLocalizationSetup.locales,
          theme: buildAppTheme(),
          home: Scaffold(
            body: Center(
              child: CloudSshParticipants(
                roster: roster,
                attachment: () => attachment,
              ),
            ),
          ),
        ),
      );
      return attachment;
    }

    const open = ValueKey('session-participants');
    Finder key(String value) => find.byKey(ValueKey(value));

    testWidgets('the tooltip does not cover the open list', (tester) async {
      await show(tester, roster(you: 'bob'));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(find.byKey(open)));
      await tester.pumpAndSettle(const Duration(seconds: 1));
      expect(find.text('Participants'), findsOneWidget);
      await tester.tap(find.byKey(open), kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle(const Duration(seconds: 1));
      expect(find.text('ann · Host of the session'), findsOneWidget);
      expect(find.text('Participants'), findsNothing);
      // A screen reader still gets the name of the button.
      expect(find.bySemanticsLabel(RegExp('^2\\s+Watching')), findsOneWidget);
      expect(
        tester.getSemantics(find.byKey(open)).tooltip,
        'Participants',
      );
    });

    testWidgets('the starter answers, takes control back and removes', (
      tester,
    ) async {
      final attachment = await show(
        tester,
        roster(
          you: 'ann',
          controller: 'bob',
          requests: const [
            CloudSshRequest(id: 'j', username: 'cat', wantsControl: false),
            CloudSshRequest(id: 'c', username: 'bob', wantsControl: true),
          ],
        ),
      );
      expect(find.text('cat asks to join'), findsOneWidget);
      expect(find.text('bob asks for the keyboard'), findsOneWidget);
      expect(find.text('bob has the keyboard'), findsOneWidget);
      await tester.tap(key('session-allow-j'));
      await tester.tap(key('session-refuse-c'));
      await tester.tap(find.byKey(open));
      await tester.pumpAndSettle();
      await tester.tap(key('session-take-control'));
      await tester.tap(key('session-remove-bob'));
      expect(key('session-remove-ann'), findsNothing);
      expect(key('session-ask-control'), findsNothing);
      expect(attachment.sent, [
        'allow j',
        'refuse c',
        'take',
        'remove bob',
      ]);
    });

    testWidgets('a viewer only watches', (tester) async {
      await show(tester, roster(you: 'bob', canControl: false));
      expect(find.text('Watching'), findsOneWidget);
      await tester.tap(find.byKey(open));
      await tester.pumpAndSettle();
      expect(key('session-ask-control'), findsNothing);
      expect(key('session-remove-ann'), findsNothing);
      expect(key('session-take-control'), findsNothing);
    });

    testWidgets('an editor guest asks for control and gives it back', (
      tester,
    ) async {
      final attachment = await show(tester, roster(you: 'bob'));
      await tester.tap(find.byKey(open));
      await tester.pumpAndSettle();
      await tester.tap(key('session-ask-control'));
      await tester.pumpAndSettle();
      expect(find.text('Asked'), findsOneWidget);
      // Nothing came of it: it can be asked again.
      await tester.pump(const Duration(seconds: 60));
      expect(find.text('Ask for control'), findsOneWidget);
      expect(attachment.sent, ['ask']);
      final holding = await show(
        tester,
        roster(you: 'bob', controller: 'bob'),
      );
      await tester.pumpAndSettle();
      expect(find.text('You have the keyboard'), findsOneWidget);
      await tester.tap(key('session-give-back'));
      expect(holding.sent, ['release']);
    });
  });
}

class _Attachment extends Fake implements CloudSshAttachment {
  @override
  bool canRemove(String userId) => true;
  final sent = <String>[];
  @override
  void decide(String requestId, {required bool allow}) =>
      sent.add('${allow ? 'allow' : 'refuse'} $requestId');
  @override
  void takeControl() => sent.add('take');
  @override
  void removeGuest(String userId) => sent.add('remove $userId');
  @override
  void requestControl() => sent.add('ask');
  @override
  void releaseControl() => sent.add('release');
}
