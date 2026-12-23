// Screenshots of asking into a colleague's directly connected terminal: the
// chooser, the waiting dialog, the prompt in the pane and the participants.
import 'dart:async';

import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ssh/cloud_ssh.dart';
import 'package:aterm_client/ui/cloud_ssh_collaboration.dart';
import 'package:aterm_client/ui/host_session_chooser.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'hosts_review_common.dart';
import 'support.dart';

const _host = HostRecord(
  id: 'h1',
  name: 'db-1.internal.example',
  address: '192.0.2.21',
  username: 'root',
);

CloudSshJoinable _window(String id, String starter, {required bool direct}) =>
    CloudSshJoinable(
      sessionId: id,
      hostId: 'h1',
      starter: starter,
      columns: 80,
      rows: 24,
      participants: 1,
      direct: direct,
    );

class _Waiting implements SharedJoinApi {
  @override
  Future<({String id, DateTime expiresAt})> requestJoin(
    String sessionId,
  ) async =>
      (id: 'r', expiresAt: DateTime.now().add(const Duration(seconds: 60)));
  @override
  Future<CloudSshJoinStatus> joinStatus(String sessionId, String id) async =>
      CloudSshJoinStatus.pending;
  @override
  Future<void> withdrawJoin(String sessionId, String id) async {}
}

/// The starter of a direct session with one guest.
class _Direct implements SharedWindowActions {
  final decisions = <String>[];
  @override
  void decide(String requestId, {required bool allow}) =>
      decisions.add('$requestId $allow');
  @override
  bool canRemove(String userId) => userId == 'u2';
  @override
  void removeGuest(String userId) => decisions.add('remove $userId');
  @override
  void takeControl() => decisions.add('take');
  @override
  void requestControl() {}
  @override
  void releaseControl() {}
}

const _starter = CloudSshParticipant(
  userId: 'u1',
  username: 'operations-lead',
  starter: true,
  canControl: true,
);
const _guest = CloudSshParticipant(
  userId: 'u2',
  username: 'a-colleague-with-a-very-long-account-name',
  starter: false,
  canControl: true,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadHostsFonts);

  final variants = [
    ...dialogVariants,
    const UiVariant(
      'iphone_dark_en',
      Size(390, 844),
      TargetPlatform.iOS,
      language: 'en',
    ),
  ];

  testWidgets('a direct session is answered through the same controls', (
    tester,
  ) async {
    final actions = _Direct();
    Future<void> show(CloudSshRoster roster) => tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizationSetup.delegates,
        supportedLocales: AppLocalizationSetup.locales,
        theme: buildAppTheme(
          locale: const Locale('en'),
          platform: TargetPlatform.windows,
          brightness: Brightness.dark,
        ),
        home: Scaffold(
          body: CloudSshParticipants(roster: roster, attachment: () => actions),
        ),
      ),
    );
    await show(
      const CloudSshRoster(
        controller: 'u2',
        you: 'u1',
        participants: [_starter, _guest],
        requests: [
          CloudSshRequest(id: 'r1', username: 'new', wantsControl: true),
        ],
      ),
    );
    await tester.tap(find.byKey(const ValueKey('session-allow-r1')));
    await tester.tap(find.byKey(const ValueKey('session-participants')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('session-take-control')));
    await tester.tap(find.byKey(const ValueKey('session-remove-u2')));
    expect(actions.decisions, ['r1 true', 'take', 'remove u2']);
  });

  for (final variant in variants) {
    Future<void> shoot(
      WidgetTester tester,
      String name,
      Widget Function() home,
      Future<void> Function() act,
    ) async {
      final found = await reviewUi(
        tester,
        name: name,
        variant: variant,
        home: home,
        act: act,
      );
      expect(found.where((f) => f.startsWith('EXCEPTION')), isEmpty);
    }

    testWidgets('chooser ${variant.name}', (tester) async {
      final (app, database) = await hostsController();
      await shoot(
        tester,
        'join_chooser',
        () => menuFonts(const Scaffold(body: SizedBox.expand())),
        () async {
          unawaited(
            showHostSessionChooser(
              tester.element(find.byType(SizedBox).first),
              app,
              _host,
              windows: const [],
              deviceWindows: const [],
              offerNew: true,
              cloudLabels: false,
              joinable: [
                _window('direct', 'ann', direct: true),
                _window('hosted', 'bob', direct: false),
              ],
            ),
          );
          await settleUi(tester);
          for (final id in ['direct', 'hosted']) {
            expect(find.byKey(ValueKey('session-join-$id')), findsOneWidget);
          }
        },
      );
      app.dispose();
      await tester.runAsync(database.close);
    });

    testWidgets('waiting ${variant.name}', (tester) async {
      await shoot(
        tester,
        'join_waiting',
        () => const Scaffold(body: SizedBox.expand()),
        () async {
          unawaited(
            showCloudSshJoinDialog(
              tester.element(find.byType(SizedBox).first),
              _Waiting(),
              _window('direct', 'ann', direct: true),
            ),
          );
          await settleUi(tester);
        },
      );
    });

    for (final (name, roster, open) in [
      (
        'join_prompt',
        const CloudSshRoster(
          controller: 'u1',
          you: 'u1',
          participants: [_starter],
          requests: [
            CloudSshRequest(
              id: 'r1',
              username: 'new-colleague',
              wantsControl: false,
            ),
          ],
        ),
        false,
      ),
      (
        'join_participants',
        const CloudSshRoster(
          controller: 'u2',
          you: 'u1',
          participants: [_starter, _guest],
        ),
        true,
      ),
    ]) {
      testWidgets('$name ${variant.name}', (tester) async {
        await shoot(
          tester,
          name,
          () => Scaffold(
            body: ColoredBox(
              color: const Color(0xFF0F1425),
              child: Align(
                alignment: Alignment.topRight,
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: CloudSshParticipants(
                    roster: roster,
                    attachment: _Direct.new,
                  ),
                ),
              ),
            ),
          ),
          () async {
            if (open) {
              await tester.tap(
                find.byKey(const ValueKey('session-participants')),
              );
              await settleUi(tester);
            }
          },
        );
      });
    }
  }
}
