// The real cloud shell driven through MCP: host_connect returns while the
// tab is still connecting, the SSH host key review asked inside the tab's
// pane is described as a prompt and answered with session_answer_prompt (or
// by clicking its button through the ui_* tools), nothing moves the user's
// tab selection, and Home's host cards follow the per-host policy.
import 'dart:async';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/mcp/app_mcp_workspace.dart';
import 'package:aterm_client/mcp/mcp_access_policy.dart';
import 'package:aterm_client/mcp/mcp_tools.dart';
import 'package:aterm_client/mcp/mcp_workspace.dart';
import 'package:aterm_client/ssh/ssh_service.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/ui/app_shell.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/dialog_frames.dart';
import 'package:aterm_client/ui/mcp_ui_semantics.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

import 'support/l10n_fixture.dart';

const _vault = '11111111-1111-4111-8111-111111111111';
const _host = HostRecord(
  id: 'host-progress',
  name: 'Progress host',
  address: 'progress.example.test',
  username: 'tester',
  credentialId: 'credential-progress',
);
const _hidden = HostRecord(
  id: 'host-hidden',
  name: 'Vault server',
  address: 'vault.example.test',
  username: 'root',
  credentialId: 'credential-progress',
);

class _Attempt {
  _Attempt(this.cancellation);
  final SshConnectCancellation cancellation;
  final result = Completer<SshConnection>();
}

class _Fixture {
  _Fixture(this.app, this.database, this.attempts);
  final AppController app;
  final ClientDatabase database;
  final List<_Attempt> attempts;
  var defaultAccess = McpAccessMode.readWrite;
  var hosts = <String, McpAccessMode>{'host-hidden': McpAccessMode.denied};

  late final workspace = appMcpWorkspace(
    app,
    ui: McpSemanticsUi.instance,
    dialogOpen: DialogFrames.hasOpenDialog,
  );

  static Future<_Fixture> create() async {
    final sodium = await SodiumSumoInit.init();
    final database = ClientDatabase.forTesting(NativeDatabase.memory());
    final identity = DeviceIdentity.create(sodium);
    final attempts = <_Attempt>[];
    final app =
        AppController(
            sodium: sodium,
            database: database,
            secureStore: ClientSecureStore(),
            sshConnectorWithCancellationForTesting:
                ({
                  required host,
                  required credential,
                  required verifyHostKey,
                  required jumpHops,
                  required cancellation,
                  required onUserInfoRequest,
                }) {
                  final attempt = _Attempt(cancellation);
                  attempts.add(attempt);
                  return attempt.result.future;
                },
          )
          ..api = ApiClient(baseUrl: 'https://server.test')
          ..session = AuthSession(
            accountId: 'account-progress',
            accessToken: 'test',
            expiresIn: 3600,
            refreshToken: 'test',
            deviceId: identity.deviceId,
            vaults: const [],
          )
          ..identity = identity
          ..stage = ClientStage.workspace
          ..page = WorkspacePage.hosts
          ..activeVault = const VaultDescriptor(
            id: _vault,
            role: 'owner',
            activeKeyEpoch: '1',
            membershipVersion: '1',
          )
          ..vaults.add(
            const VaultDescriptor(
              id: _vault,
              role: 'owner',
              activeKeyEpoch: '1',
              membershipVersion: '1',
            ),
          )
          ..credentials.add(
            const CredentialRecord(
              id: 'credential-progress',
              name: 'Credential',
              username: 'tester',
              secret: 'ephemeral-test-secret',
            ),
          )
          ..hosts.addAll(const [_host, _hidden]);
    return _Fixture(app, database, attempts);
  }

  /// Runs a tool like a client would while the app keeps running: frames
  /// and the real asynchronous work of the controller both go on.
  Future<Map<String, Object?>> call(
    WidgetTester tester,
    String name, [
    Map<String, dynamic> args = const {},
  ]) async {
    mcpTools.firstWhere((t) => t.name == name).validate(args);
    Map<String, Object?>? result;
    Object? error;
    var done = false;
    unawaited(
      McpToolRunner(
            workspace,
            access: (id) => id == null
                ? McpAccessMode.denied
                : id == mcpAppUiAccessId
                ? defaultAccess
                : hosts[id] ?? defaultAccess,
          )
          .call(name, args, McpCallContext(() {}))
          .then<void>(
            (value) {
              result = value;
              done = true;
            },
            onError: (Object e) {
              error = e;
              done = true;
            },
          ),
    );
    for (var i = 0; i < 400 && !done; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      if (!done) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 2)),
        );
      }
    }
    if (!done) fail('$name did not return');
    if (error != null) throw error!;
    return result!;
  }

  Future<List<Map>> rows(
    WidgetTester tester, [
    Map<String, dynamic> args = const {},
  ]) async =>
      ((await call(tester, 'ui_snapshot', args))['elements'] as List).cast<Map>();

  Future<void> cleanup(WidgetTester tester) async {
    McpSemanticsUi.instance.release();
    for (final attempt in attempts) {
      if (!attempt.result.isCompleted) {
        attempt.result.completeError(const SshConnectCancelledException());
      }
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() => app.disconnectAllTerminalTabs());
    app.dispose();
    await tester.runAsync(() => database.close());
    await tester.binding.setSurfaceSize(null);
  }
}

Widget _shell(AppController app) =>
    MaterialApp(theme: buildAppTheme(), home: AppShell(controller: app));

void main() {
  useAppLocaleFixture('en');

  testWidgets('host_connect returns at once; the host key question of the '
      'tab is answered through MCP without moving the user', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    final fixture = await _Fixture.create();
    try {
      await tester.pumpWidget(_shell(fixture.app));
      await tester.pump();

      // The SSH request of this fixture never finishes by itself.
      final opened = await fixture.call(tester, 'host_connect', {
        'host_id': 'host-progress',
        'wait_seconds': 0,
      });
      final session = (opened['sessions'] as List).single as Map;
      expect(session['state'], 'connecting');
      expect(opened['pending'], isTrue);
      final tab = fixture.app.terminalTabs.single;
      expect(session['id'], tab.id);

      // The user goes back to Home; then the server presents its key.
      await tester.tap(find.byKey(const ValueKey('workspace-tab-hosts')));
      await tester.pump();
      expect(fixture.app.page, WorkspacePage.hosts);
      Future<bool> ask(String fingerprint) => fixture.app.askTrustHostApproval!(
        KnownHostApprovalRequest(
          host: 'progress.example.test',
          port: 22,
          algorithm: 'ssh-ed25519',
          fingerprint: fingerprint,
          previouslyRevoked: false,
          tabId: tab.id,
        ),
      );
      final first = ask('SHA256:progress-fingerprint');
      await tester.pump();

      final waited = await fixture.call(tester, 'session_wait', {
        'session_id': tab.id,
      });
      final waiting = waited['session'] as Map;
      expect(waited['timed_out'], isFalse);
      expect(waiting['state'], 'waiting');
      final prompt = waiting['prompt'] as Map;
      expect(prompt['kind'], 'ssh_host_key');
      expect(prompt['host'], 'progress.example.test');
      expect(prompt['fingerprint'], 'SHA256:progress-fingerprint');
      expect(prompt['key_status'], 'new');
      expect(prompt['dangerous'], isFalse);

      final answered = await fixture.call(tester, 'session_answer_prompt', {
        'session_id': tab.id,
        'prompt_id': prompt['id'],
        'approve': true,
        'wait_seconds': 0,
      });
      expect(answered['answered'], 'approved');
      expect(await first, isTrue);
      expect(tab.connectProgress.question, isNull);
      // Answering did not select the tab or leave Home.
      expect(fixture.app.page, WorkspacePage.hosts);
      expect(
        find.byKey(const ValueKey('host_connect_host-progress')).hitTestable(),
        findsOneWidget,
      );

      // The next question is another one: the old ID cannot answer it.
      final second = ask('SHA256:another-fingerprint');
      await tester.pump();
      try {
        await fixture.call(tester, 'session_answer_prompt', {
          'session_id': tab.id,
          'prompt_id': prompt['id'],
          'approve': true,
        });
        fail('a stale answer was accepted');
      } on McpToolException catch (error) {
        expect(error.code, 'prompt_changed');
      }
      expect(tab.connectProgress.question, isNotNull);

      // The same question as the user sees it, answered by clicking: the
      // review lives in the tab's own pane.
      await tester.tap(find.byKey(ValueKey('workspace-tab-${tab.id}')));
      await tester.pump();
      await tester.pump();
      expect(find.text('Verify SSH host key'), findsOneWidget);
      final pane = await fixture.rows(tester, {'session_id': tab.id});
      final labels = pane.map((row) => '${row['label']}').toList();
      expect(labels.join('\n'), contains('SHA256:another-fingerprint'));
      final reject = pane.singleWhere((row) => row['label'] == 'Reject');
      expect(reject['session_id'], tab.id);
      fixture.hosts['host-progress'] = McpAccessMode.readOnly;
      try {
        await fixture.call(tester, 'ui_click', {'ref': reject['ref']});
        fail('clicked in the pane of a read-only machine');
      } on McpToolException catch (error) {
        expect(error.code, 'read_only');
      }
      fixture.hosts['host-progress'] = McpAccessMode.readWrite;
      final again = (await fixture.rows(tester, {
        'session_id': tab.id,
      })).singleWhere((row) => row['label'] == 'Reject');
      await fixture.call(tester, 'ui_click', {'ref': again['ref']});
      expect(await second, isFalse);
      expect(find.text('Verify SSH host key'), findsNothing);
    } finally {
      await fixture.cleanup(tester);
    }
  });

  testWidgets('ssh_run reports the host key question of the tab it opened, '
      'and trusts the key on the next call without opening the host again', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    McpToolRunner.connectWait = const Duration(milliseconds: 300);
    addTearDown(() => McpToolRunner.connectWait = const Duration(seconds: 25));
    final fixture = await _Fixture.create();
    const fingerprint = 'SHA256:PPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPP';
    Future<McpToolException> run([String? hostKey]) async {
      try {
        await fixture.call(tester, 'ssh_run', {
          'host': 'Progress host',
          'command': 'true',
          'host_key': hostKey ?? 'ask',
        });
      } on McpToolException catch (error) {
        return error;
      }
      fail('the SSH request of this fixture never connects');
    }

    try {
      await tester.pumpWidget(_shell(fixture.app));
      await tester.pump();

      // The host is opened in a tab; nothing asks yet.
      final opening = await run();
      expect(opening.code, 'connecting');
      final tab = fixture.app.terminalTabs.single;
      expect(opening.data?['session_id'], tab.id);

      // The server presents its key: the review opens in the tab's pane.
      final review = fixture.app.askTrustHostApproval!(
        KnownHostApprovalRequest(
          host: 'progress.example.test',
          port: 22,
          algorithm: 'ssh-ed25519',
          fingerprint: fingerprint,
          previouslyRevoked: false,
          tabId: tab.id,
        ),
      );
      await tester.pump();
      expect(tab.connectProgress.question, isNotNull);

      final asked = await run();
      expect(asked.code, 'answer_required');
      expect(asked.data?['session_id'], tab.id);
      expect((asked.data?['prompt'] as Map)['fingerprint'], fingerprint);
      expect(asked.message, contains('host_key: "$fingerprint"'));
      // The same tab: asking again did not open the host once more.
      expect(fixture.app.terminalTabs, hasLength(1));
      expect(tab.connectProgress.question, isNotNull);

      // With the fingerprint the call answers the review itself.
      final trusted = await run(fingerprint);
      expect(await review, isTrue);
      expect(tab.connectProgress.question, isNull);
      // This fixture's connection never completes, so the command cannot
      // run: the call says the session is still on its way.
      expect(trusted.code, 'connecting');
      expect(trusted.data?['session_id'], tab.id);
      expect(fixture.app.terminalTabs, hasLength(1));
      expect(fixture.attempts, hasLength(1));
    } finally {
      await fixture.cleanup(tester);
    }
  });

  testWidgets('Home shows only the cards of machines the policy allows', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    final fixture = await _Fixture.create();
    try {
      await tester.pumpWidget(_shell(fixture.app));
      await tester.pump();
      expect(find.byKey(const ValueKey('host_connect_host-hidden')), findsOneWidget);

      var rows = await fixture.rows(tester);
      var text = rows.map((row) => '${row['label']} ${row['host_id']}').join('\n');
      expect(text, contains('Progress host'));
      expect(text, contains('host-progress'));
      // Neither the card nor anything else that names the denied machine.
      expect(text, isNot(contains('Vault server')));
      expect(text, isNot(contains('vault.example.test')));
      expect(text, isNot(contains('host-hidden')));

      // Read-only: shown, not operable.
      fixture.hosts['host-progress'] = McpAccessMode.readOnly;
      rows = await fixture.rows(tester, {'query': 'Progress host'});
      expect(rows, isNotEmpty);
      for (final row in rows) {
        expect(row['access'], 'read_only', reason: '$row');
        try {
          await fixture.call(tester, 'ui_click', {'ref': row['ref']});
          fail('operated the card of a read-only machine');
        } on McpToolException catch (error) {
          expect(error.code, 'read_only');
        }
      }
      expect(fixture.app.terminalTabs, isEmpty);

      // Read-write: clicking the card connects, as the user's click would.
      fixture.hosts['host-progress'] = McpAccessMode.readWrite;
      rows = await fixture.rows(tester, {
        'query': 'Progress host',
        'interactive_only': true,
      });
      final card = rows.firstWhere(
        (row) => (row['actions'] as List).contains('click'),
      );
      expect(card['host_id'], 'host-progress');
      final clicked = await fixture.call(tester, 'ui_click', {
        'ref': card['ref'],
      });
      expect(clicked['method'], 'pointer');
      expect(fixture.app.terminalTabs, hasLength(1));
      expect(fixture.app.terminalTabs.single.host?.id, 'host-progress');
    } finally {
      await fixture.cleanup(tester);
    }
  });
}
