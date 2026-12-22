// Session logs, the port forwarding page and its per-Host dialog.
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/ssh/port_forward_runtime.dart';
import 'package:aterm_client/terminal/session_log.dart';
import 'package:aterm_client/ui/session_logs_page.dart';
import 'package:aterm_client/ui/ssh_forwarding_page.dart';
import 'package:aterm_client/ui/ssh_port_forwarding_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/ssh_port_forward_fakes.dart';
import 'library_common.dart';
import 'support.dart';

SessionLogEntry _entry(
  String id,
  String host,
  String endpoint,
  SessionLogStatus status, {
  required Duration ago,
  Duration? length,
  SessionLogFailure? failure,
  SessionLogEndReason? end,
  bool transcript = false,
  bool jump = false,
  String protocol = 'ssh',
}) {
  final started = DateTime.now().toUtc().subtract(ago);
  return SessionLogEntry(
    id: id,
    hostId: id,
    hostName: host,
    endpoint: endpoint,
    protocol: protocol,
    startedAt: started,
    connectedAt: status == SessionLogStatus.failed
        ? null
        : started.add(const Duration(seconds: 2)),
    endedAt: length == null ? null : started.add(length),
    status: status,
    failure: failure,
    endReason: end,
    viaJump: jump,
    transcriptSlot: transcript ? 1 : null,
    transcriptBytes: transcript ? 2048 : 0,
  );
}

Future<SessionLogBook> _book({bool empty = false}) async {
  final storage = MemorySessionLogStorage();
  if (!empty) {
    final rows = [
      _entry(
        'closed',
        'api-gateway-01.production.a-very-long-domain.example',
        'deployment-operator@api01.production.a-very-long-domain.example:22022',
        SessionLogStatus.closed,
        ago: const Duration(minutes: 42),
        length: const Duration(minutes: 18, seconds: 7),
        end: SessionLogEndReason.user,
        transcript: true,
      ),
      _entry(
        'failed',
        'build-win',
        'Administrator@10.0.3.40:3389',
        SessionLogStatus.failed,
        ago: const Duration(hours: 2),
        failure: SessionLogFailure.hostKeyChanged,
        protocol: 'rdp',
      ),
      _entry(
        'remote',
        '核心交换机',
        '192.168.10.1:23',
        SessionLogStatus.closed,
        ago: const Duration(hours: 5),
        length: const Duration(minutes: 3),
        end: SessionLogEndReason.remote,
        protocol: 'telnet',
      ),
      _entry(
        'lost',
        'grafana',
        'ops@grafana.staging.example.test:22',
        SessionLogStatus.closed,
        ago: const Duration(days: 40),
        length: const Duration(hours: 1, minutes: 4),
        end: SessionLogEndReason.error,
        jump: true,
      ),
    ];
    await storage.update(
      'index',
      (_) => {
        'entries': [for (final row in rows) row.toJson()],
      },
    );
  }
  final book = SessionLogBook(storage: storage);
  await book.load();
  if (!empty) {
    book
        .begin(
          host: const HostRecord(
            id: 'live',
            name: 'db-primary',
            address: '10.0.1.21',
            username: 'postgres',
          ),
        )
        .markConnected();
  }
  await book.flush();
  return book;
}

const _pg = SshPortForwardProfile(
  id: 'pg',
  name: 'Postgres read replica for the European reporting cluster',
  type: SshPortForwardType.local,
  bindAddress: '127.0.0.1',
  bindPort: 15432,
  destinationAddress: 'replica.db.internal.a-very-long-domain.example.test',
  destinationPort: 5432,
);
const _socks = SshPortForwardProfile(
  id: 'socks',
  name: 'SOCKS',
  type: SshPortForwardType.dynamic,
  bindAddress: '0.0.0.0',
  bindPort: 1080,
  exposeToNetwork: true,
);
const _hook = SshPortForwardProfile(
  id: 'hook',
  name: 'Webhook 接收',
  type: SshPortForwardType.remote,
  bindAddress: '127.0.0.1',
  bindPort: 9000,
  destinationAddress: 'localhost',
  destinationPort: 8080,
);
const _push = SshPortForwardProfile(
  id: 'push',
  name: 'Metrics push',
  type: SshPortForwardType.remote,
  bindAddress: '127.0.0.1',
  bindPort: 9100,
  destinationAddress: 'localhost',
  destinationPort: 9100,
);

const _hosts = [
  HostRecord(
    id: 'db',
    name: 'db-primary.production.a-very-long-domain.example',
    address: '10.0.1.21',
    username: 'postgres',
    portForwardProfiles: [_pg, _socks],
  ),
  HostRecord(
    id: 'bastion',
    name: 'bastion',
    address: 'bastion.example.test',
    username: 'ops',
    portForwardProfiles: [_hook, _push],
  ),
  HostRecord(id: 'plain', name: 'grafana', address: 'grafana.example.test'),
];

class _Forwarding {
  _Forwarding({this.hosts = _hosts, this.canEdit = true, this.failSave = false});

  final List<HostRecord> hosts;
  final bool canEdit;
  final bool failSave;
  final first = SshPortForwardManager(FakeForwardingSshClient());
  final second = SshPortForwardManager(
    FakeForwardingSshClient()..rejectRemoteForward = true,
  );
  final controller = SshForwardingController(runtimeSupported: true);

  late final source = CallbackSshForwardingSource(
    scopeKey: () => 'vault',
    hosts: () => hosts,
    sessions: () => hosts.isEmpty
        ? const []
        : [
            SshForwardingSessionInfo(
              id: 'bastion-1',
              hostId: 'bastion',
              label: 'bastion #1',
              phase: SshForwardingSessionPhase.connected,
              manager: first,
            ),
            SshForwardingSessionInfo(
              id: 'bastion-2',
              hostId: 'bastion',
              label: 'bastion #2',
              phase: SshForwardingSessionPhase.connected,
              manager: second,
            ),
          ],
    saveRule: (_, _, _, _) async {
      if (failSave) throw StateError('save failed');
    },
    connect: (_) async => null,
    storageDescription: '',
    canEdit: canEdit ? null : () => false,
    readOnlyReason: canEdit ? null : 'Read-only Vault.',
  );

  Future<void> start(WidgetTester tester) async {
    controller.selectSession('bastion', 'bastion-2');
    await tester.runAsync(() async {
      await first.start(_hook);
      try {
        await second.start(_push);
      } on Object {
        // Recorded as the rule's failed status.
      }
    });
    await settleUi(tester);
  }

  Future<void> close(WidgetTester tester) => tester.runAsync(
    () => Future.wait([first.closeAll(), second.closeAll()]),
  );
}

void _logs(
  String name, {
  bool empty = false,
  List<UiVariant> variants = uiVariants,
  Act? act,
}) {
  for (final variant in variants) {
    testWidgets('$name ${variant.name}', (tester) async {
      final book = (await tester.runAsync(() => _book(empty: empty)))!;
      final found = await reviewUi(
        tester,
        name: name,
        variant: variant,
        home: () => Scaffold(body: SafeArea(child: SessionLogsPage(book: book))),
        act: act == null ? null : () => act(tester),
      );
      book.dispose();
      expect(found.where((f) => f.startsWith('EXCEPTION')), isEmpty);
    });
  }
}

void _forwarding(
  String name, {
  List<HostRecord> hosts = _hosts,
  bool canEdit = true,
  bool failSave = false,
  bool start = true,
  List<UiVariant> variants = uiVariants,
  Act? act,
}) {
  for (final variant in variants) {
    testWidgets('$name ${variant.name}', (tester) async {
      final forwarding = _Forwarding(
        hosts: hosts,
        canEdit: canEdit,
        failSave: failSave,
      );
      final found = await reviewUi(
        tester,
        name: name,
        variant: variant,
        home: () => Scaffold(
          body: SafeArea(
            child: SshForwardingPage(
              source: forwarding.source,
              controller: forwarding.controller,
            ),
          ),
        ),
        act: () async {
          if (start && hosts.isNotEmpty) await forwarding.start(tester);
          if (act != null) await act(tester);
        },
      );
      await forwarding.close(tester);
      expect(found.where((f) => f.startsWith('EXCEPTION')), isEmpty);
    });
  }
}

void _dialog(
  String name, {
  List<SshPortForwardProfile> profiles = const [_pg, _socks, _hook, _push],
  bool connected = true,
  bool canEdit = true,
  List<UiVariant>? variants,
  Act? act,
}) {
  for (final variant in variants ?? dialogVariants) {
    testWidgets('$name ${variant.name}', (tester) async {
      final manager = SshPortForwardManager(
        FakeForwardingSshClient()..rejectRemoteForward = false,
      );
      final changes = SshPortForwardChangeRelay();
      final found = await reviewUi(
        tester,
        name: name,
        variant: variant,
        home: () => Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                key: const ValueKey('open'),
                onPressed: () => showSshPortForwardingDialog(
                  context,
                  hostName: 'db-primary.production.a-very-long-domain.example',
                  profiles: () => profiles,
                  saveProfiles: (_) async {},
                  manager: () => connected ? manager : null,
                  storageDescription: '',
                  changes: changes,
                  canEdit: () => canEdit,
                  readOnlyReason: 'Read-only Vault.',
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
        act: () async {
          await tester.tap(find.byKey(const ValueKey('open')));
          await settleUi(tester);
          if (connected) {
            await tester.runAsync(() async {
              try {
                await manager.start(_hook);
              } on Object {
                // Shown as the rule's failed status.
              }
            });
            await settleUi(tester);
          }
          if (act != null) await act(tester);
        },
      );
      await tester.runAsync(manager.closeAll);
      expect(found.where((f) => f.startsWith('EXCEPTION')), isEmpty);
    });
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadLibraryFonts);

  _logs('logs');
  _logs('logs_empty', empty: true);
  _logs(
    'logs_nomatch',
    variants: dialogVariants,
    act: (tester) => tester.enterText(
      find.byKey(const ValueKey('session_logs_search')),
      'nothing-like-this',
    ),
  );
  _logs(
    'logs_detail',
    variants: dialogVariants,
    act: (tester) async {
      await tapIfShown(tester, find.byKey(const ValueKey('session_log_closed')));
    },
  );
  _logs(
    'logs_detail_failed',
    variants: dialogVariants,
    act: (tester) async {
      await tapIfShown(tester, find.byKey(const ValueKey('session_log_failed')));
    },
  );
  _logs(
    'logs_clear',
    variants: dialogVariants,
    act: (tester) async {
      await tapIfShown(
        tester,
        find.byKey(const ValueKey('session_logs_clear')),
      );
    },
  );

  _forwarding('forwarding');
  _forwarding('forwarding_no_hosts', hosts: const []);
  _forwarding(
    'forwarding_no_rules',
    hosts: const [
      HostRecord(id: 'plain', name: 'grafana', address: 'grafana.example.test'),
    ],
    start: false,
  );
  _forwarding(
    'forwarding_readonly',
    canEdit: false,
    start: false,
    variants: dialogVariants,
  );
  _forwarding(
    'forwarding_all_hosts',
    variants: dialogVariants,
    act: (tester) async {
      await tapIfShown(tester, find.byKey(const ValueKey('r7fwd-show-all')));
    },
  );
  _forwarding(
    'forwarding_menu',
    start: false,
    variants: dialogVariants,
    act: (tester) async {
      await tapIfShown(
        tester,
        find.byKey(const ValueKey('r7fwd-menu-db-socks')),
      );
    },
  );
  _forwarding(
    'forwarding_delete',
    start: false,
    variants: dialogVariants,
    act: (tester) async {
      await tapIfShown(
        tester,
        find.byKey(const ValueKey('r7fwd-menu-db-socks')),
      );
      await tapIfShown(tester, find.byKey(const ValueKey('r7fwd-delete')));
    },
  );
  _forwarding(
    'forwarding_host_picker',
    start: false,
    variants: dialogVariants,
    act: (tester) async {
      await tapIfShown(tester, find.byKey(const ValueKey('r7fwd-new-rule')));
    },
  );
  _forwarding(
    'forwarding_editor_error',
    start: false,
    variants: dialogVariants,
    act: (tester) async {
      await tapIfShown(tester, find.byKey(const ValueKey('r7fwd-add-db')));
      await tapIfShown(
        tester,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(FilledButton),
        ),
      );
    },
  );

  _dialog('fwd_dialog', variants: uiVariants);
  _dialog('fwd_dialog_empty', profiles: const []);
  _dialog('fwd_dialog_offline', connected: false);
  _dialog('fwd_dialog_readonly', canEdit: false, connected: false);
  for (final type in SshPortForwardType.values) {
    _dialog(
      'fwd_editor_${type.name}',
      connected: false,
      profiles: [
        switch (type) {
          SshPortForwardType.local => _pg,
          SshPortForwardType.remote => _hook,
          SshPortForwardType.dynamic => _socks,
        },
      ],
      act: (tester) async {
        final edit = find.byIcon(Icons.edit_outlined);
        if (edit.evaluate().isNotEmpty) {
          await tapIfShown(tester, edit);
        }
      },
    );
  }
}
