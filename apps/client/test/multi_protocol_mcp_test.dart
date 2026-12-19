import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/import/termius_export_file.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/mcp/mcp_access_policy_store.dart';
import 'package:aterm_client/mcp/mcp_protocol.dart';
import 'package:aterm_client/mcp/mcp_service.dart';
import 'package:aterm_client/mcp/mcp_token_store.dart';
import 'package:aterm_client/mcp/mcp_tools.dart';
import 'package:aterm_client/mcp/mcp_workspace.dart';
import 'package:aterm_client/ssh/ssh_service.dart';
import 'package:aterm_client/ui/mcp_password_export.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/xterm.dart';

/// One machine offering RDP (its default), SSH and VNC, each with its own
/// port and login.
const _workstation = HostRecord(
  id: 'ws',
  name: 'Workstation',
  address: '10.0.0.5',
  protocol: HostProtocol.rdp,
  username: 'Administrator',
  credentialId: 'cred-rdp',
  login: HostLogin(kind: AuthKind.password, password: 'rdp-secret'),
  tags: ['office'],
  otherEndpoints: [
    HostEndpoint(
      protocol: HostProtocol.ssh,
      username: 'root',
      login: HostLogin(kind: AuthKind.password, password: 'ssh-secret'),
      portForwardProfiles: [
        SshPortForwardProfile(
          id: 'f1',
          name: 'Admin UI',
          type: SshPortForwardType.local,
          bindAddress: '127.0.0.1',
          bindPort: 8080,
          destinationAddress: 'localhost',
          destinationPort: 80,
        ),
      ],
    ),
    HostEndpoint(
      protocol: HostProtocol.vnc,
      login: HostLogin(kind: AuthKind.password, password: 'vnc-secret'),
    ),
  ],
);

const _desk = HostRecord(
  id: 'desk',
  name: 'desk',
  address: '10.0.0.8',
  protocol: HostProtocol.rdp,
  username: 'admin',
);

const _web = HostRecord(
  id: 'web',
  name: 'web',
  address: '10.0.0.9',
  username: 'deploy',
);

const _hidden = HostRecord(
  id: 'hidden',
  name: 'hidden',
  address: '10.0.0.10',
  otherEndpoints: [HostEndpoint(protocol: HostProtocol.vnc)],
);

int _nextId = 1;

Map<String, Object?> _call(
  String tool, [
  Map<String, Object?> args = const {},
]) => {
  'jsonrpc': '2.0',
  'id': _nextId++,
  'method': 'tools/call',
  'params': {'name': tool, 'arguments': args},
};

class _Connection implements SshConnection {
  final commands = <String>[];

  @override
  Future<SshExecResult> executeRemoteCommand(
    String command, {
    required SshExecCancellation cancellation,
    List<int>? stdinData,
    Duration timeout = const Duration(minutes: 2),
    int maxOutputBytes = 65536,
    String bashUnavailableMarker = '__ATERMIUS_BASH_UNAVAILABLE__',
  }) async {
    commands.add(command);
    final watch = cancellation is SshExecWatch ? cancellation : null;
    watch?.onOutput(utf8.encode('ok\n'), stderr: false);
    return const SshExecResult(
      stdout: 'ok\n',
      stderr: '',
      exitCode: 0,
      exitSignal: null,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Harness {
  final access = <String, McpAccessMode>{
    'ws': McpAccessMode.readWrite,
    'desk': McpAccessMode.readWrite,
    'web': McpAccessMode.readWrite,
    mcpLocalDeviceHostId: McpAccessMode.readWrite,
  };
  final connection = _Connection();

  /// What each `connect` received, in order.
  final connects = <HostRecord>[];
  final sessions = <String, McpSession>{};

  /// What opening a host does; by default a connected tab of the protocol
  /// it was asked for.
  late void Function(HostRecord host) onConnect = (host) =>
      add('s-${host.id}-${host.protocol.name}', host.id, host.protocol);

  /// Password export requests: the record and the protocol asked for.
  final exports = <(HostRecord, HostProtocol?)>[];

  McpSession add(
    String id,
    String? hostId,
    HostProtocol? protocol, {
    String state = 'connected',
  }) => sessions[id] = McpSession(
    id: id,
    name: id,
    kind: protocol?.name ?? 'console',
    hostId: hostId,
    state: state,
    isAlive: () => sessions.containsKey(id),
    focus: () {},
    close: () async => sessions.remove(id),
    input: (_) {},
    terminal: protocol == null || protocol.isTerminal ? Terminal() : null,
    connection: protocol == HostProtocol.ssh && state == 'connected'
        ? connection
        : null,
  );

  late final workspace = McpWorkspace(
    scope: () => 'fixture:multi',
    describe: () => {'mode': 'fixture'},
    hosts: () => const [_workstation, _desk, _web, _hidden],
    sessions: () => sessions.values.toList(),
    connect: (host) async {
      connects.add(host);
      onConnect(host);
    },
    openConsole: () async {},
    requestPasswordExport: (host, context, {protocol}) async {
      exports.add((host, protocol));
      return true;
    },
  );

  late final protocol = McpProtocol(
    workspace: workspace,
    validateAccess: () {},
    access: (id) => access[id] ?? McpAccessMode.denied,
    allowPasswordExport: () => true,
  );

  Future<Map<String, dynamic>> call(
    String tool, [
    Map<String, Object?> args = const {},
  ]) async {
    final reply = await protocol.handle(_call(tool, args));
    return ((reply.body!['result'] as Map)['structuredContent'] as Map)
        .cast<String, dynamic>();
  }
}

List<Object?> _ids(Map<String, dynamic> page) => [
  for (final item in page['items'] as List) (item as Map)['id'],
];

Map _item(Map<String, dynamic> page, String id) =>
    (page['items'] as List).cast<Map>().firstWhere((item) => item['id'] == id);

void main() {
  setUpAll(FilePickerIO.registerWith);
  setUp(() => McpToolRunner.connectWait = const Duration(milliseconds: 400));
  tearDown(() => McpToolRunner.connectWait = const Duration(seconds: 25));

  group('host metadata', () {
    test('every protocol is listed, default first, with its own port and '
        'username; the top level stays the default; no login leaks', () async {
      final h = _Harness();
      final page = await h.call('hosts_list');
      expect(_ids(page), ['ws', 'desk', 'web']);
      final ws = _item(page, 'ws');
      expect(ws['protocol'], 'rdp');
      expect(ws['port'], 3389);
      expect(ws['username'], 'Administrator');
      expect(ws['default_protocol'], 'rdp');
      expect(ws['protocols'], [
        {'protocol': 'rdp', 'port': 3389, 'username': 'Administrator'},
        {'protocol': 'ssh', 'port': 22, 'username': 'root'},
        {'protocol': 'vnc', 'port': 5900, 'username': ''},
      ]);
      // A single-protocol host has the same shape.
      final web = _item(page, 'web');
      expect(web['default_protocol'], 'ssh');
      expect(web['protocols'], [
        {'protocol': 'ssh', 'port': 22, 'username': 'deploy'},
      ]);
      final encoded = jsonEncode(page);
      for (final secret in ['secret', 'cred-rdp', 'login', 'endpoints']) {
        expect(encoded, isNot(contains(secret)), reason: secret);
      }
    });

    test('a protocol view is reported as the whole host', () {
      final view = _workstation.forProtocol(HostProtocol.vnc);
      expect(mcpHostMetadata(view), mcpHostMetadata(_workstation));
      expect(mcpHostMetadata(view)['protocol'], 'rdp');
    });

    test('host_get shows the port forwards of the SSH protocol', () async {
      final h = _Harness();
      h.add('s-rdp', 'ws', HostProtocol.rdp);
      h.add('s-ssh', 'ws', HostProtocol.ssh);
      final ws = await h.call('host_get', {'host_id': 'ws'});
      expect(ws['default_protocol'], 'rdp');
      expect(ws['port_forwards'], [
        {
          'name': 'Admin UI',
          'type': 'local',
          'bind_address': '127.0.0.1',
          'bind_port': 8080,
          'destination_address': 'localhost',
          'destination_port': 80,
          'expose_to_network': false,
        },
      ]);
      // Sessions of every protocol, each saying which.
      expect(
        [
          for (final s in (ws['sessions'] as List).cast<Map>())
            (s['id'], s['protocol']),
        ],
        [('s-rdp', 'rdp'), ('s-ssh', 'ssh')],
      );
      expect(jsonEncode(ws), isNot(contains('secret')));
    });

    test('the protocol filter and the query look at every protocol', () async {
      final h = _Harness();
      Future<List<Object?>> ids(Map<String, Object?> args) async =>
          _ids(await h.call('hosts_list', args));
      expect(await ids({'protocol': 'ssh'}), ['ws', 'web']);
      expect(await ids({'protocol': 'rdp'}), ['ws', 'desk']);
      expect(await ids({'protocol': 'vnc'}), ['ws']);
      expect(await ids({'protocol': 'telnet'}), isEmpty);
      // The SSH protocol's username, not the default's.
      expect(await ids({'query': 'root'}), ['ws']);
      expect(await ids({'query': 'ADMINISTRATOR'}), ['ws']);
      // A hidden machine is never matched by its protocols either.
      expect(await ids({'protocol': 'vnc', 'query': 'hidden'}), isEmpty);
    });

    test('sessions say which protocol they use', () async {
      final h = _Harness();
      h.add('s-rdp', 'ws', HostProtocol.rdp);
      h.add('s-vnc', 'ws', HostProtocol.vnc);
      h.add('c1', null, null);
      final page = await h.call('sessions_list');
      final rows = (page['items'] as List).cast<Map>();
      expect(
        [for (final r in rows) (r['id'], r['protocol'])],
        [('s-rdp', 'rdp'), ('s-vnc', 'vnc'), ('c1', null)],
      );
      expect(rows.last.containsKey('protocol'), isFalse);
      expect(_ids(await h.call('sessions_list', {'host_id': 'ws'})), [
        's-rdp',
        's-vnc',
      ]);
    });
  });

  group('host_connect', () {
    test('opens the chosen protocol of the same host', () async {
      final h = _Harness();
      final opened = await h.call('host_connect', {
        'host_id': 'ws',
        'protocol': 'vnc',
        'wait_seconds': 1,
      });
      final view = h.connects.single;
      expect(view.id, 'ws');
      expect(view.protocol, HostProtocol.vnc);
      expect(view.port, 5900);
      expect(view.defaultProtocol, HostProtocol.rdp);
      // That protocol's own login: never the RDP one.
      expect(view.login?.password, 'vnc-secret');
      expect(view.credentialId, isNull);
      // Saving it would store the whole host unchanged.
      expect(view.toJson(), _workstation.toJson());
      final session = (opened['sessions'] as List).single as Map;
      expect(session['id'], 's-ws-vnc');
      expect(session['protocol'], 'vnc');
      expect(session['host_id'], 'ws');
    });

    test('without protocol it opens the default', () async {
      final h = _Harness();
      await h.call('host_connect', {'host_id': 'ws', 'wait_seconds': 1});
      expect(h.connects.single.protocol, HostProtocol.rdp);
      expect(h.connects.single.isProtocolView, isFalse);
      await h.call('host_connect', {
        'host_id': 'ws',
        'protocol': 'ssh',
        'wait_seconds': 1,
      });
      final ssh = h.connects.last;
      expect(
        (ssh.protocol, ssh.port, ssh.username),
        (HostProtocol.ssh, 22, 'root'),
      );
      expect(ssh.login?.password, 'ssh-secret');
      expect(ssh.portForwardProfiles.single.id, 'f1');
    });

    test('a protocol the host does not offer names those it does', () async {
      final h = _Harness();
      final missing = await h.call('host_connect', {
        'host_id': 'ws',
        'protocol': 'telnet',
      });
      expect(missing['error'], 'protocol_unavailable');
      expect(missing['message'], contains('rdp, ssh, vnc'));
      expect(missing['protocols'], ['rdp', 'ssh', 'vnc']);
      expect(missing['host_id'], 'ws');
      final single = await h.call('host_connect', {
        'host_id': 'desk',
        'protocol': 'ssh',
      });
      expect(single['error'], 'protocol_unavailable');
      expect(single['protocols'], ['rdp']);
      expect(h.connects, isEmpty);

      // Access is checked first: nothing about a hidden or read-only host's
      // protocols is revealed or opened.
      final hidden = await h.call('host_connect', {
        'host_id': 'hidden',
        'protocol': 'telnet',
      });
      expect(hidden['error'], 'host_unavailable');
      h.access['ws'] = McpAccessMode.readOnly;
      expect(
        (await h.call('host_connect', {
          'host_id': 'ws',
          'protocol': 'telnet',
        }))['error'],
        'read_only',
      );
      expect(h.connects, isEmpty);
    });

    test(
      'only a new tab of the chosen protocol is the one it opened',
      () async {
        final h = _Harness();
        // The user opens the host's RDP desktop at the same moment.
        h.onConnect = (host) {
          h.add('user-rdp', 'ws', HostProtocol.rdp);
          h.add('ai-ssh', 'ws', host.protocol);
        };
        final opened = await h.call('host_connect', {
          'host_id': 'ws',
          'protocol': 'ssh',
          'wait_seconds': 1,
        });
        expect(
          [for (final s in (opened['sessions'] as List).cast<Map>()) s['id']],
          ['ai-ssh'],
        );
      },
    );
  });

  group('ssh_run on a multi-protocol host', () {
    test('uses the SSH protocol of a host whose default is RDP, and only its '
        'SSH tabs', () async {
      final h = _Harness();
      // An RDP tab of the same machine is connected: not an SSH connection,
      // never reused or waited for.
      h.add('s-ws-rdp', 'ws', HostProtocol.rdp);
      final ran = await h.call('ssh_run', {
        'host': 'Workstation',
        'command': 'uname',
      });
      expect(ran['exit_code'], 0, reason: '$ran');
      expect(ran['session_id'], 's-ws-ssh');
      expect(ran['host_id'], 'ws');
      final view = h.connects.single;
      expect(
        (view.id, view.protocol, view.port, view.username),
        ('ws', HostProtocol.ssh, 22, 'root'),
      );
      expect(view.login?.password, 'ssh-secret');
      expect(h.connection.commands, ['uname']);

      // The SSH tab it opened is reused.
      await h.call('ssh_run', {'host': 'ws', 'command': 'id'});
      expect(h.connects, hasLength(1));
      expect(h.connection.commands, ['uname', 'id']);
    });

    test('an RDP tab that is still connecting is not waited for', () async {
      final h = _Harness();
      h.add('s-ws-rdp', 'ws', HostProtocol.rdp, state: 'connecting');
      final ran = await h.call('ssh_run', {'host': 'ws', 'command': 'true'});
      expect(ran['session_id'], 's-ws-ssh');
      expect(h.connects.single.protocol, HostProtocol.ssh);
    });

    test(
      'a host is named by its SSH login first, by any protocol after',
      () async {
        final h = _Harness();
        for (final reference in [
          'root@10.0.0.5',
          '10.0.0.5:22',
          'root@10.0.0.5:22',
          '10.0.0.5',
          // One machine, whatever protocol's port or login is named.
          '10.0.0.5:3389',
          'administrator@10.0.0.5',
        ]) {
          final ran = await h.call('ssh_run', {
            'host': reference,
            'command': 'true',
          });
          expect(ran['host_id'], 'ws', reason: '$reference: $ran');
        }
        expect(h.connects, hasLength(1));
      },
    );

    test('hosts and tabs without SSH say what to use instead', () async {
      final h = _Harness();
      final desk = await h.call('ssh_run', {'host': 'desk', 'command': 'true'});
      expect(desk['error'], 'ssh_required');
      expect(desk['message'], contains('only rdp'));

      h.add('s-ws-rdp', 'ws', HostProtocol.rdp);
      h.add('s-desk', 'desk', HostProtocol.rdp);
      for (final (tool, args) in [
        ('ssh_run', {'command': 'true'}),
        ('ssh_exec', {'command': 'true'}),
        ('sftp_list', {'path': '/'}),
        ('sftp_stat', {'path': '/'}),
        ('ssh_system_overview', <String, Object?>{}),
      ]) {
        final viaRdp = await h.call(tool, {'session_id': 's-ws-rdp', ...args});
        expect(viaRdp['error'], 'ssh_required', reason: tool);
        expect(
          viaRdp['message'],
          allOf(
            contains('RDP'),
            contains('ssh_run'),
            contains('protocol: "ssh"'),
          ),
          reason: tool,
        );
        expect(viaRdp['host_id'], 'ws', reason: tool);
        final noSsh = await h.call(tool, {'session_id': 's-desk', ...args});
        expect(noSsh['error'], 'ssh_required', reason: tool);
        expect(noSsh['message'], contains('does not offer SSH'), reason: tool);
      }
      expect(h.connects, isEmpty);
      expect(h.connection.commands, isEmpty);
    });
  });

  group('host_password_export', () {
    test('asks for the chosen protocol of the saved record', () async {
      final h = _Harness();
      expect(await h.call('host_password_export', {'host_id': 'ws'}), {
        'saved': true,
      });
      await h.call('host_password_export', {
        'host_id': 'ws',
        'protocol': 'ssh',
      });
      expect(
        [for (final (_, protocol) in h.exports) protocol],
        [HostProtocol.rdp, HostProtocol.ssh],
      );
      // The record as the host list holds it, so a change while the user
      // decides is noticed.
      for (final (host, _) in h.exports) {
        expect(host, same(_workstation));
      }
      final missing = await h.call('host_password_export', {
        'host_id': 'ws',
        'protocol': 'telnet',
      });
      expect(missing['error'], 'protocol_unavailable');
      expect(h.exports, hasLength(2));
    });

    testWidgets('exports the chosen protocol\'s login and says which', (
      tester,
    ) async {
      if (!supportsProtectedExport) return;
      final root = Directory.systemTemp.createTempSync('mp-export-');
      addTearDown(() => root.deleteSync(recursive: true));
      final destination = File('${root.path}/password.json');
      final previous = FilePicker.platform;
      FilePicker.platform = _SavePicker(destination.path);
      addTearDown(() => FilePicker.platform = previous);
      late BuildContext window;
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizationSetup.delegates,
          supportedLocales: AppLocalizationSetup.locales,
          home: Scaffold(
            body: Builder(
              builder: (context) {
                window = context;
                return const SizedBox();
              },
            ),
          ),
        ),
      );
      final asked = <HostRecord>[];
      final export = mcpPasswordExport(
        () => window,
        currentHost: (_) => _workstation,
        credentialFor: (host) {
          asked.add(host);
          final login = host.login!;
          return CredentialRecord(
            id: 'inline',
            name: 'inline',
            username: '',
            secret: login.password,
          );
        },
      )!;
      bool? saved;
      Object? failure;
      unawaited(
        export(
          _workstation,
          McpCallContext(() {}),
          protocol: HostProtocol.ssh,
        ).then((value) => saved = value, onError: (Object e) => failure = e),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('SSH 10.0.0.5:22'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('mcp_password_export_request_accept')),
      );
      await tester.pump();
      // The file is written with real I/O.
      for (var i = 0; i < 200 && saved == null && failure == null; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(failure, isNull);
      expect(saved, isTrue);
      expect(asked.single.protocol, HostProtocol.ssh);
      expect(asked.single.id, 'ws');
      final written = jsonDecode(destination.readAsStringSync()) as Map;
      expect(written, {
        'host': '10.0.0.5',
        'protocol': 'ssh',
        'port': 22,
        'username': 'root',
        'password': 'ssh-secret',
      });
    });
  });

  test('the access settings list a multi-protocol host once', () async {
    final service =
        McpService(
          policyStore: MemoryMcpAccessPolicyStore(),
          tokenStore: MemoryMcpTokenStore(),
        )..attach(
          McpWorkspace(
            scope: () => 'fixture:multi',
            describe: () => const {},
            hosts: () => [
              _workstation,
              // A view of the same host, as a caller might hold one.
              _workstation.forProtocol(HostProtocol.ssh),
              _web,
            ],
            sessions: () => const [],
            connect: (_) async {},
            openConsole: () async {},
          ),
        );
    addTearDown(service.dispose);
    await service.reloadPermissions();
    final hosts = service.permissionHosts;
    expect(hosts.map((host) => host.id), ['ws', 'web']);
    expect(hosts.first.protocol, HostProtocol.rdp);
    expect(hosts.first.protocols, [
      HostProtocol.rdp,
      HostProtocol.ssh,
      HostProtocol.vnc,
    ]);
  });
}

class _SavePicker extends FilePicker {
  _SavePicker(this.path);

  final String? path;

  @override
  Future<String?> saveFile({
    String? dialogTitle,
    String? fileName,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Uint8List? bytes,
    bool lockParentWindow = false,
  }) async => path;
}
