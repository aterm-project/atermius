import 'package:aterm_client/domain/known_host.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/domain/vault_preference.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/ssh/ssh_service.dart';
import 'package:aterm_client/storage/local_host_repository.dart';
import 'package:aterm_client/terminal/connect_progress.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/local_profile/group_editor_dialog.dart';
import 'package:aterm_client/ui/local_profile/group_list.dart';
import 'package:aterm_client/ui/local_profile/known_hosts_dialog.dart';
import 'package:aterm_client/ui/local_profile/password_dialogs.dart';
import 'package:aterm_client/ui/local_profile/record_page.dart';
import 'package:aterm_client/ui/local_profile/snippet_list.dart';
import 'package:aterm_client/ui/local_profile/ssh_terminal_view.dart';
import 'package:aterm_client/ui/local_profile/terminal_session.dart';
import 'package:aterm_client/ui/local_profile/terminal_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/l10n_fixture.dart';

Finder _key(String value) => find.byKey(ValueKey(value));

Widget _app(Widget child) => MaterialApp(
  theme: buildAppTheme(),
  locale: const Locale('en'),
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(body: child),
);

LocalGroupRecord _group(String id, [String? parent]) => LocalGroupRecord(
  group: GroupRecord(id: id, name: id, parentId: parent),
  revisionId: 'rev-$id',
);

void main() {
  useAppLocaleFixture('en');

  test(
    'stopping a pending tab cancels review and leaves the tab reusable',
    () async {
      const host = HostRecord(id: 'h', name: 'host', address: 'host.test');
      final session = LocalTerminalSession.pending(host);
      final other = LocalTerminalSession.pending(host);
      addTearDown(session.close);
      addTearDown(other.close);
      final key = session.viewKey;
      final cancellation = SshConnectCancellation();
      session.sshCancellation = cancellation;
      final first = session.progress.begin();
      final answer = session.progress.ask('review');

      await session.stopConnecting();
      expect(await answer, isFalse);
      expect(cancellation.isCancelled, isTrue);
      expect(session.progress.phase, ConnectPhase.cancelled);
      expect(session.progress.succeed(first), isFalse);
      expect(session.isClosed, isFalse);
      final retry = session.progress.begin();
      expect(session.viewKey, key);
      expect(other.viewKey, isNot(key));
      expect(session.progress.isCurrent(retry), isTrue);
      final closing = session.close();
      expect(session.close(), same(closing));
      await closing;
      expect(session.isClosed, isTrue);
      expect(session.progress.retired, isTrue);
    },
  );

  test(
    'group order includes orphans and cycles once after sorted subtrees',
    () {
      final rows = flattenLocalGroups([
        _group('orphan', 'missing'),
        _group('Z'),
        _group('leaf', 'b'),
        _group('b', 'a'),
        _group('a'),
        _group('cycle1', 'cycle2'),
        _group('cycle2', 'cycle1'),
      ]);
      expect(rows.map((row) => (row.$1.id, row.$2)), [
        ('a', 0),
        ('b', 1),
        ('leaf', 2),
        ('Z', 0),
        ('orphan', 0),
        ('cycle1', 0),
        ('cycle2', 0),
      ]);
    },
  );

  testWidgets('group editor excludes the edited group and its descendants', (
    tester,
  ) async {
    final root = _group('root');
    await tester.pumpWidget(
      _app(
        LocalGroupEditorDialog(
          groups: [
            root,
            _group('child', 'root'),
            _group('leaf', 'child'),
            _group('peer'),
          ],
          credentials: const [],
          existing: root.group,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final dropdown = tester.widget<DropdownButton<String>>(
      find.descendant(
        of: _key('local_group_parent'),
        matching: find.byType(DropdownButton<String>),
      ),
    );
    expect(dropdown.items!.map((item) => item.value), ['', 'peer']);
  });

  testWidgets(
    'snippet rows use immutable display metadata and retain the revision for edit',
    (tester) async {
      final tags = ['deploy'];
      final snippets = localSnippetSummaries([
        LocalSnippetRecord(
          snippet: SnippetRecord(
            id: 's',
            title: 'Deploy',
            body: 'private body',
            tags: tags,
          ),
          revisionId: 'original',
        ),
      ]);
      tags.clear();
      expect(snippets.single.tags, ['deploy']);
      expect(() => snippets.single.tags.clear(), throwsUnsupportedError);
      String? edited;
      await tester.pumpWidget(
        _app(
          LocalSnippetList(
            snippets: snippets,
            busy: false,
            onEdit: (item) => edited = item.revisionId,
            onDelete: (_) => fail('unexpected delete'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('private body'), findsNothing);
      await tester.tap(_key('local_snippet_s'));
      expect(edited, 'original');
    },
  );

  testWidgets(
    'record page hides stale rows and disables actions during retry',
    (tester) async {
      var retries = 0;
      Widget page(bool busy) => _app(
        LocalRecordPage(
          kind: LocalRecordKind.group,
          busy: busy,
          error: 'refresh failed',
          onAdd: () => fail('unexpected add'),
          onRetry: () => retries++,
          onLock: () => fail('unexpected lock'),
          child: const Text('stale'),
        ),
      );
      await tester.pumpWidget(page(false));
      await tester.pumpAndSettle();
      expect(find.text('stale'), findsNothing);
      await tester.tap(_key('local_group_list_retry'));
      expect(retries, 1);
      await tester.pumpWidget(page(true));
      await tester.pump();
      for (final key in [
        'local_group_list_retry',
        'local_group_add',
        'local_profile_lock_button',
      ]) {
        expect(tester.widget<ButtonStyleButton>(_key(key)).enabled, isFalse);
      }
    },
  );

  testWidgets(
    'archive passphrase counts UTF-8 bytes before checking confirmation',
    (tester) async {
      await tester.pumpWidget(
        _app(const LocalArchivePasswordDialog(confirm: true, creating: true)),
      );
      await tester.pumpAndSettle();
      await tester.enterText(_key('local_archive_password'), '密' * 3);
      await tester.tap(_key('local_archive_password_continue'));
      await tester.pump();
      expect(
        find.text(currentL10n.theLocalArchivePassphraseMustBe),
        findsOneWidget,
      );
      await tester.enterText(_key('local_archive_password'), '密' * 4);
      await tester.tap(_key('local_archive_password_continue'));
      await tester.pump();
      expect(
        find.text(currentL10n.theLocalArchivePassphrasesDontMatch),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'invalid shortcuts block saving while defaults remain available',
    (tester) async {
      final controllers = {
        for (final action in TerminalShortcutAction.values)
          action: TextEditingController(
            text: TerminalShortcutBindings.defaults.chordFor(action),
          ),
      };
      addTearDown(() {
        for (final controller in controllers.values) {
          controller.dispose();
        }
      });
      var restores = 0;
      await tester.pumpWidget(
        _app(
          SingleChildScrollView(
            child: LocalShortcutSettings(
              controllers: controllers,
              error: null,
              valid: false,
              onChanged: () {},
              onSave: () => fail('unexpected save'),
              onRestore: () => restores++,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(_key('local_terminal_shortcuts_validation_error'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(_key('local_terminal_shortcuts_save'))
            .enabled,
        isFalse,
      );
      final restore = _key('local_terminal_shortcuts_restore_defaults');
      await tester.ensureVisible(restore);
      await tester.tap(restore);
      expect(restores, 1);
    },
  );

  testWidgets(
    'archived host keys require confirmation and refresh only after approval',
    (tester) async {
      final record = KnownHostRecord.approve(
        host: 'host.test',
        port: 22,
        algorithm: 'ssh-ed25519',
        fingerprint: 'SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
        approvalSource: KnownHostApprovalSource.interactiveConfirmation,
        approvedByDeviceId: '11111111-1111-4111-8111-111111111111',
        approvedAt: DateTime.utc(2026, 9, 27),
      );
      final approvals = <String>[];
      await tester.pumpWidget(
        _app(
          LocalKnownHostsDialog(
            initial: (
              records: const [],
              candidates: [
                LocalKnownHostArchiveCandidate(
                  record: record,
                  sourceRevisionId: 'rev',
                ),
              ],
            ),
            onApprove: (id) async {
              approvals.add(id);
              return (
                records: [record],
                candidates: const <LocalKnownHostArchiveCandidate>[],
              );
            },
            onRevoke: (_) => fail('unexpected revocation'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final review = _key('local-known-host-review-${record.id}');
      await tester.tap(review);
      await tester.pumpAndSettle();
      await tester.tap(find.text(currentL10n.cancel));
      await tester.pumpAndSettle();
      expect(approvals, isEmpty);
      await tester.tap(review);
      await tester.pumpAndSettle();
      await tester.tap(_key('local-known-host-confirm-${record.id}'));
      await tester.pumpAndSettle();
      expect(approvals, [record.id]);
      expect(review, findsNothing);
      expect(find.text(record.endpoint), findsOneWidget);
    },
  );
}
