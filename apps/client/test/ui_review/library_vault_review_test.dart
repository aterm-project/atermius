// Keychain, snippets, known hosts, Vault archive and audit records.
import 'dart:async';
import 'dart:typed_data';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/domain/known_host.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/ui/app_shell.dart';
import 'package:aterm_client/ui/keychain_page.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/settings_navigation.dart';
import 'library_common.dart';
import 'support.dart';

const _longName =
    'Shared break-glass credential for the European customer databases';
const _fp = 'SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
const _device = '11111111-1111-4111-8111-111111111111';

Widget _shell(AppController app) => AppShell(controller: app);

void _manyCredentials(AppController app) {
  app.credentials.addAll(const [
    CredentialRecord(
      id: 'c-long',
      name: _longName,
      username: 'operations-on-call-engineer@internal.example.test',
      secret: 'x',
    ),
    CredentialRecord(id: 'c-cn', name: '生产网关密钥', username: 'root'),
    CredentialRecord(
      id: 'c-ed',
      name: 'laptop ed25519',
      username: 'me',
      kind: AuthKind.privateKey,
      fingerprint: 'SHA256:QAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
    ),
  ]);
}

SnippetRecord _script(String id, String title, String body, [String shell = 'bash']) =>
    SnippetRecord(id: id, title: title, body: body, shell: shell);

void _snippets(AppController app) {
  app.snippets.addAll([
    _script(
      's1',
      'Restart web service and show the last log lines of every worker process',
      'set -euo pipefail\nsudo systemctl restart web.service\n'
          'sleep 2\njournalctl -u web.service --since "5 minutes ago" --no-pager\n'
          'echo done\necho more\necho lines',
    ),
    const SnippetRecord(
      id: 's2',
      title: '查找文件',
      body: '',
      executionMode: SnippetExecutionMode.bashCommand,
      program: 'grep',
      parameters: [SnippetParameter.text(name: 'pattern')],
      arguments: [
        SnippetArgument.literal('-rn'),
        SnippetArgument.reference('pattern'),
        SnippetArgument.literal('/var/log/very/long/directory/name with space'),
      ],
      tags: ['logs', 'production-incident-response', 'daily'],
    ),
    _script('s3', 'uptime', 'uptime'),
    _script('s4', 'Disk usage', 'Get-PSDrive -PSProvider FileSystem', 'powershell'),
  ]);
}

List<KnownHostRecord> _knownHosts() {
  KnownHostRecord approve(String host, int port, String fp) =>
      KnownHostRecord.approve(
        host: host,
        port: port,
        algorithm: 'ssh-ed25519',
        fingerprint: fp,
        approvalSource: KnownHostApprovalSource.interactiveConfirmation,
        approvedByDeviceId: _device,
        approvedAt: DateTime.utc(2026, 9, 27),
      );
  final other = 'SHA256:QAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
  return [
    approve('10.0.1.21', 22, _fp),
    approve('conflict.example.test', 2222, _fp),
    approve('conflict.example.test', 2222, other),
    approve(
      'a-very-long-host-name-that-people-really-type.internal.example.test',
      22022,
      _fp,
    ),
    approve('pending.example.test', 22, other),
    approve('old.example.test', 22, other).revoke(
      revokedByDeviceId: _device,
      revokedAt: DateTime.utc(2026, 10, 2, 9, 30),
    ),
  ];
}

Future<void> _openSettings(WidgetTester tester, String id) async {
  if (find.byKey(const ValueKey('cloud_settings')).evaluate().isEmpty) return;
  // The narrow layout picks its category from a menu; drive it directly.
  final picker = find.byWidgetPredicate(
    (widget) =>
        widget is DropdownButton<String> &&
        (widget.items ?? const []).any((item) => item.value == id),
  );
  if (picker.evaluate().isNotEmpty) {
    tester.widget<DropdownButton<String>>(picker.first).onChanged!(id);
  } else {
    await openSettingsCategory(tester, id, ifAvailable: true);
  }
  await settleUi(tester);
}

AuditEvent _event(
  int id,
  String action, {
  String result = 'success',
  String source = 'api',
  Duration ago = Duration.zero,
}) => AuditEvent(
  eventId: '${1000 + id}',
  scope: 'account',
  vaultId: null,
  actorUserId: '33333333-3333-4333-8333-333333333333',
  actorDeviceId: '44444444-4444-4444-8444-444444444444',
  action: action,
  resourceType: 'session',
  resourceId: '88888888-8888-4888-8888-888888888888',
  result: result,
  occurredAt: DateTime.now().toUtc().subtract(ago),
  source: source,
);

List<AuditEvent> _events() => [
  _event(9, 'auth.login_succeeded'),
  _event(8, 'auth.login_failed', result: 'failure'),
  _event(7, 'auth.refresh_reuse_detected', result: 'failure'),
  _event(6, 'auth.logout_succeeded', ago: const Duration(days: 1)),
  _event(5, 'vault.key_rotated', ago: const Duration(days: 1)),
  _event(4, 'auth.password_changed', ago: const Duration(days: 9)),
  _event(3, 'account.created', ago: const Duration(days: 40), source: 'maintenance'),
];

Future<void> _openMenu(WidgetTester tester, String credential) async {
  await tapIfShown(
    tester,
    find.descendant(
      of: find.bySemanticsIdentifier('ssh-credential-$credential'),
      matching: find.byType(PopupMenuButton<String>),
    ),
  );
}

Future<void> _newCredential(WidgetTester tester) async {
  await tapIfShown(tester, find.byIcon(Icons.add));
}

Future<void> _keyKind(WidgetTester tester) async {
  // Narrow phones show no segment icons, so choose through the control.
  tester
      .widget<SegmentedButton<AuthKind>>(find.byType(SegmentedButton<AuthKind>))
      .onSelectionChanged!({AuthKind.privateKey});
  await tester.pump();
}

class _FilePick extends FilePicker {
  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = false,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async => FilePickerResult([
    PlatformFile(name: 'a.atvlt', size: 3, bytes: Uint8List(3)),
  ]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadLibraryFonts);

  // Keychain (cloud workspace).
  scenario(
    'keychain',
    page: WorkspacePage.credentials,
    home: _shell,
    setup: _manyCredentials,
  );
  scenario(
    'keychain_empty',
    page: WorkspacePage.credentials,
    home: _shell,
    seed: false,
  );
  scenario(
    'keychain_readonly_menu',
    page: WorkspacePage.credentials,
    home: _shell,
    canWrite: false,
    act: (tester) => _openMenu(tester, 'c-pw'),
  );
  scenario(
    'keychain_menu',
    page: WorkspacePage.credentials,
    home: _shell,
    act: (tester) => _openMenu(tester, 'c-key'),
  );
  scenario(
    'keychain_nomatch',
    page: WorkspacePage.credentials,
    home: _shell,
    act: (tester) async {
      await tester.enterText(
        find.byKey(const ValueKey('keychain_search')),
        'nothing-like-this',
      );
    },
  );
  scenario(
    'credential_new',
    page: WorkspacePage.credentials,
    home: _shell,
    variants: dialogVariants,
    act: _newCredential,
  );
  scenario(
    'credential_key_error',
    page: WorkspacePage.credentials,
    home: _shell,
    variants: dialogVariants,
    act: (tester) async {
      await _newCredential(tester);
      await _keyKind(tester);
      await tester.ensureVisible(
        find.byKey(
          const ValueKey('keychain_certificate'),
          skipOffstage: false,
        ),
      );
      await tester.pump();
      await tester.enterText(
        find.byKey(const ValueKey('keychain_certificate')),
        'ssh-ed25519-cert-v01@openssh.com AAAAbroken',
      );
      await tester.pump();
      await tapIfShown(
        tester,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(FilledButton),
        ),
      );
    },
  );
  scenario(
    'credential_view_readonly',
    page: WorkspacePage.credentials,
    home: _shell,
    canWrite: false,
    variants: dialogVariants,
    setup: (app) => app.credentials.add(
      const CredentialRecord(
        id: 'c-view',
        name: 'aaa view me',
        username: 'deploy',
        kind: AuthKind.privateKey,
        privateKey:
            '-----BEGIN OPENSSH PRIVATE KEY-----\nc3ludGhldGlj\n-----END OPENSSH PRIVATE KEY-----',
        passphrase: 'synthetic',
      ),
    ),
    act: (tester) async {
      await tapIfShown(tester, find.text('aaa view me'));
    },
  );

  // Keychain page of the local Profile.
  for (final (name, entries, busy, error) in [
    ('local_keychain', true, false, null),
    ('local_keychain_empty', false, false, null),
    (
      'local_keychain_error',
      true,
      true,
      'The local database could not be read. Close other windows and retry.',
    ),
  ]) {
    scenario(
      name,
      page: WorkspacePage.credentials,
      seed: false,
      home: (app) => Scaffold(
        body: SafeArea(
          child: KeychainPage(
            entries: !entries
                ? const []
                : const [
                    KeychainEntry(
                      id: '1',
                      name: 'Operations deploy key',
                      username: 'deploy',
                      kind: AuthKind.privateKey,
                      keyFingerprint: _fp,
                      usedBy: ['Host “db-primary”', 'Group “Production”'],
                    ),
                    KeychainEntry(
                      id: '2',
                      name: _longName,
                      username: 'Administrator',
                      kind: AuthKind.password,
                    ),
                    KeychainEntry(
                      id: '3',
                      name: '网关',
                      username: 'root',
                      kind: AuthKind.password,
                    ),
                  ],
            canWrite: true,
            busy: busy,
            error: error,
            onRetry: () {},
            onAdd: () {},
            onEdit: (_) {},
            onDelete: (_) {},
          ),
        ),
      ),
    );
  }
  scenario(
    'local_keychain_menu',
    page: WorkspacePage.credentials,
    seed: false,
    variants: dialogVariants,
    home: (app) => Scaffold(
      body: KeychainPage(
        entries: const [
          KeychainEntry(
            id: '1',
            name: 'Operations deploy key',
            username: 'deploy',
            kind: AuthKind.privateKey,
            usedBy: ['Host “db-primary”'],
          ),
        ],
        canWrite: true,
        onAdd: () {},
        onEdit: (_) {},
        onDelete: (_) {},
      ),
    ),
    act: (tester) async {
      await tapIfShown(
        tester,
        find.byKey(const ValueKey('keychain_actions_1')),
      );
    },
  );

  // Snippets.
  scenario(
    'snippets',
    page: WorkspacePage.snippets,
    home: _shell,
    setup: _snippets,
  );
  scenario('snippets_empty', page: WorkspacePage.snippets, home: _shell);
  scenario(
    'snippets_readonly',
    page: WorkspacePage.snippets,
    home: _shell,
    canWrite: false,
    setup: _snippets,
  );
  scenario(
    'snippets_menu',
    page: WorkspacePage.snippets,
    home: _shell,
    setup: _snippets,
    variants: dialogVariants,
    act: (tester) async {
      await tapIfShown(
        tester,
        find.byWidgetPredicate((w) => w is PopupMenuButton).last,
      );
    },
  );
  scenario(
    'snippet_run',
    page: WorkspacePage.snippets,
    home: _shell,
    setup: _snippets,
    variants: dialogVariants,
    act: (tester) async {
      await tapIfShown(tester, find.byIcon(Icons.play_arrow_rounded));
    },
  );
  scenario(
    'snippet_new_error',
    page: WorkspacePage.snippets,
    home: _shell,
    variants: dialogVariants,
    act: (tester) async {
      await tapIfShown(tester, find.byIcon(Icons.add));
      await tapIfShown(
        tester,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(FilledButton),
        ),
      );
    },
  );
  scenario(
    'snippet_edit_structured',
    page: WorkspacePage.snippets,
    home: _shell,
    variants: dialogVariants,
    setup: (app) {
      _snippets(app);
      app.credentials.add(
        const CredentialRecord(
          id: 'pw',
          name: 'API token',
          username: 'ops',
          secret: 'synthetic',
        ),
      );
      final structured = app.snippets[1];
      app.snippets
        ..clear()
        ..add(structured);
    },
    act: (tester) async {
      if (!await tapIfShown(tester, find.byIcon(Icons.edit_outlined))) {
        await tapIfShown(
        tester,
        find.byWidgetPredicate((w) => w is PopupMenuButton).last,
      );
        await tapIfShown(tester, find.byIcon(Icons.edit_outlined));
      }
    },
  );
  scenario(
    'snippet_secret_parameter',
    page: WorkspacePage.snippets,
    home: _shell,
    variants: dialogVariants,
    setup: (app) {
      _snippets(app);
      app.credentials.add(
        const CredentialRecord(
          id: 'pw',
          name: _longName,
          username: 'ops',
          secret: 'synthetic',
        ),
      );
      final structured = app.snippets[1];
      app.snippets
        ..clear()
        ..add(structured);
    },
    act: (tester) async {
      if (!await tapIfShown(tester, find.byIcon(Icons.edit_outlined))) {
        await tapIfShown(
        tester,
        find.byWidgetPredicate((w) => w is PopupMenuButton).last,
      );
        await tapIfShown(tester, find.byIcon(Icons.edit_outlined));
      }
      await tapIfShown(
        tester,
        find.byKey(const ValueKey('add_credential_secret_parameter')),
      );
    },
  );

  // Known hosts (Settings › trust).
  scenario(
    'known_hosts',
    page: WorkspacePage.settings,
    home: _shell,
    setup: (app) {
      final records = _knownHosts();
      app.knownHosts.addAll(records);
      app.pendingKnownHostRecordIds.add(records[4].id);
    },
    act: (tester) => _openSettings(tester, 'trust'),
  );
  scenario(
    'known_hosts_empty',
    page: WorkspacePage.settings,
    home: _shell,
    variants: dialogVariants,
    act: (tester) => _openSettings(tester, 'trust'),
  );
  scenario(
    'known_hosts_revoke',
    page: WorkspacePage.settings,
    home: _shell,
    variants: dialogVariants,
    setup: (app) => app.knownHosts.addAll(_knownHosts().take(1)),
    act: (tester) async {
      await _openSettings(tester, 'trust');
      await tapIfShown(
        tester,
        find.byIcon(Icons.remove_circle_outline_rounded),
      );
    },
  );

  // Vault archive (Settings › data).
  scenario(
    'archive',
    page: WorkspacePage.settings,
    home: _shell,
    act: (tester) async {
      await _openSettings(tester, 'data');
      final export = find.byIcon(Icons.download_outlined);
      if (export.evaluate().isNotEmpty) {
        await tester.ensureVisible(export.first);
      }
    },
  );
  scenario(
    'archive_failed_busy',
    page: WorkspacePage.settings,
    home: _shell,
    variants: dialogVariants,
    setup: (app) => app
      ..archiveFailurePhase = 'signature',
    act: (tester) async {
      await _openSettings(tester, 'data');
      final export = find.byIcon(Icons.download_outlined);
      if (export.evaluate().isNotEmpty) {
        await tester.ensureVisible(export.first);
      }
    },
  );
  scenario(
    'archive_password_new',
    page: WorkspacePage.settings,
    home: _shell,
    variants: dialogVariants,
    act: (tester) async {
      await _openSettings(tester, 'data');
      await tapIfShown(tester, find.byIcon(Icons.download_outlined));
      final field = find.byKey(const ValueKey('vault_archive_password'));
      if (field.evaluate().isEmpty) return;
      await tester.enterText(field, 'short');
      await tapIfShown(
        tester,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(FilledButton),
        ),
      );
    },
  );
  scenario(
    'archive_password_unlock',
    page: WorkspacePage.settings,
    home: _shell,
    variants: dialogVariants,
    act: (tester) async {
      FilePicker.platform = _FilePick();
      await _openSettings(tester, 'data');
      await tapIfShown(tester, find.byIcon(Icons.upload_file_outlined));
    },
  );

  // Audit records.
  scenario(
    'audit',
    page: WorkspacePage.audit,
    home: _shell,
    setup: (app) => app
      ..auditPageEvents = _events()
      ..auditUserNames['33333333-3333-4333-8333-333333333333'] =
          'alex@example.test'
      ..auditDeviceRows['44444444-4444-4444-8444-444444444444'] = const {
        'name': 'Office desktop',
      }
      ..auditHasMore = true,
  );
  scenario('audit_empty', page: WorkspacePage.audit, home: _shell);
  scenario(
    'audit_loading',
    page: WorkspacePage.audit,
    home: _shell,
    variants: dialogVariants,
    setup: (app) => app.auditLoading = true,
  );
  scenario(
    'audit_error',
    page: WorkspacePage.audit,
    home: _shell,
    variants: dialogVariants,
    setup: (app) => app.auditError =
        'The server could not be reached. Check the network and try again.',
  );
  scenario(
    'audit_vault',
    page: WorkspacePage.audit,
    home: _shell,
    variants: dialogVariants,
    setup: (app) => app
      ..auditScope = AuditScope.activeVault
      ..auditPageIndex = 1,
  );
  scenario(
    'audit_vault_denied',
    page: WorkspacePage.audit,
    home: _shell,
    canWrite: false,
    variants: dialogVariants,
    setup: (app) => app.auditScope = AuditScope.activeVault,
  );
}
