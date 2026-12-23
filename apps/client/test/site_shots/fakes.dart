// Stand-ins for the servers the pictured pages talk to: SSH shells, one SFTP
// folder and the instance's account list.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/ssh/port_forward_runtime.dart';
import 'package:aterm_client/ssh/ssh_connection_health.dart';
import 'package:aterm_client/ssh/ssh_service.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../support/ssh_port_forward_fakes.dart';

class ShotSsh extends Fake implements SshConnection {
  final _output = StreamController<String>.broadcast(sync: true);

  @override
  final SshConnectionHealth health = SshConnectionHealth()
    ..recordProbeSuccess(const Duration(milliseconds: 3));

  @override
  final SSHClient client = ShotClient();

  @override
  late final SshPortForwardManager portForwards = SshPortForwardManager(
    client,
    platform: _Forwards(),
  );

  @override
  Stream<String> get output => _output.stream;

  void emit(String text) => _output.add(text);

  @override
  void input(String text) {}

  @override
  void resize(int columns, int rows) {}

  @override
  Future<void> close() async {
    await portForwards.closeAll();
    if (!_output.isClosed) await _output.close();
  }
}

/// Forwards that run without opening a port on this computer.
class _Forwards implements SshPortForwardPlatform {
  @override
  bool get isSupported => true;

  @override
  String? get unsupportedReason => null;

  @override
  Future<SshPortForwardHandle> start(
    SSHClient client,
    SshPortForwardProfile profile,
  ) async => _Forward(profile);
}

class _Forward implements SshPortForwardHandle {
  _Forward(this.profile);

  final SshPortForwardProfile profile;

  @override
  String get profileId => profile.id;

  @override
  int get listeningPort => profile.bindPort;

  @override
  bool get isClosed => false;

  @override
  int get activeConnections => profile.id == 'pg' ? 3 : 1;

  @override
  int get totalConnections => profile.id == 'pg' ? 28 : 6;

  @override
  String? get lastConnectionError => null;

  @override
  set onChanged(void Function()? callback) {}

  @override
  Future<void> close() async {}
}

/// Port forwards as [FakeForwardingSshClient] does them, plus the SFTP folder.
class ShotClient extends FakeForwardingSshClient {
  @override
  Future<SftpClient> sftp() async => _Sftp();
}

/// The folder the file browser shows: `/home/deploy`.
class _Sftp extends Fake implements SftpClient {
  @override
  Future<SftpHandsake> get handshake async => SftpHandsake(3, const {});

  @override
  Future<List<SftpName>> listdir(String path) async => [
    for (final (name, size, modified) in _files)
      SftpName(
        filename: name,
        longname: name,
        attr: SftpFileAttrs(
          size: size ?? 4096,
          mode: SftpFileMode.value(size == null ? 0x41ed : 0x81a4),
          modifyTime: DateTime.parse(modified).millisecondsSinceEpoch ~/ 1000,
        ),
      ),
  ];

  @override
  Stream<List<SftpName>> readdir(String path) async* {
    yield await listdir(path);
  }

  @override
  Future<SftpFileAttrs> stat(String path, {bool followLink = true}) async =>
      SftpFileAttrs(mode: const SftpFileMode.value(0x41ed));

  @override
  Future<String> absolute(String path) async => path;

  @override
  Future<void> close() async {}
}

/// Name, size (null for a folder), modification time.
const _files = <(String, int?, String)>[
  ('backups', null, '2026-11-16 17:02'),
  ('bin', null, '2026-11-20 08:31'),
  ('config', null, '2026-11-18 03:00'),
  ('logs', null, '2026-11-21 16:40'),
  ('releases', null, '2026-11-20 08:31'),
  ('scripts', null, '2026-11-19 10:45'),
  ('.bash_profile', 807, '2026-10-02 09:14'),
  ('.bashrc', 3771, '2026-11-20 08:31'),
  ('.profile', 655, '2026-11-18 03:00'),
  ('app.toml', 2318, '2026-11-16 17:02'),
  ('deploy.log', 48213, '2026-11-20 08:32'),
  ('docker-compose.yml', 1942, '2026-11-19 10:45'),
  ('inventory.yml', 4193, '2026-11-19 10:45'),
  ('Makefile', 1156, '2026-11-03 11:05'),
  ('notes.txt', 735, '2026-11-12 09:14'),
  ('package.json', 1275, '2026-11-12 09:14'),
  ('README.md', 5198, '2026-10-02 09:14'),
  ('release-2026.11.20.tar.gz', 38612480, '2026-11-20 08:30'),
];

/// The instance's Users page: a small team.
http.Client shotServer() => MockClient((request) async {
  final path = request.url.path.replaceFirst('/api/v1', '');
  Object? body;
  if (path.endsWith('/members')) {
    body = {
      'members': [
        {
          'user_id': '30000000-0000-4000-8000-000000000001',
          'username': 'ops@atermius.example',
          'role': 'owner',
          'state': 'active',
        },
      ],
    };
  } else if (path.endsWith('/presence') && request.method == 'POST') {
    body = {
      'expires_at': DateTime.now()
          .add(const Duration(seconds: 90))
          .toUtc()
          .toIso8601String(),
      'ttl_seconds': 90,
    };
  } else if (path.endsWith('/presence')) {
    body = {'devices': <Object>[], 'ttl_seconds': 90};
  } else if (path == '/admin/account-invitations') {
    body = {
      'invitations': <Object>[],
      'total': 0,
      'limit': int.parse(request.url.queryParameters['limit']!),
      'offset': 0,
    };
  } else if (path == '/admin/accounts') {
    var n = 0;
    final rows = [
      for (final (name, status, devices, sessions, created) in const [
        ('ops@atermius.example', 'active', 3, 3, '2026-09-02'),
        ('maya.chen@atermius.example', 'active', 2, 2, '2026-09-04'),
        ('tomas.novak@atermius.example', 'active', 2, 1, '2026-09-11'),
        ('aiko.sato@atermius.example', 'active', 3, 2, '2026-09-18'),
        ('lena.fischer@atermius.example', 'active', 1, 1, '2026-10-06'),
        ('sam.okafor@atermius.example', 'active', 2, 2, '2026-10-20'),
        ('priya.nair@atermius.example', 'active', 1, 0, '2026-11-03'),
        ('jonas.berg@atermius.example', 'disabled', 0, 0, '2026-11-09'),
      ])
        {
          'user_id': '30000000-0000-4000-8000-${'${++n}'.padLeft(12, '0')}',
          'username': name,
          'status': status,
          'created_at': '${created}T09:00:00Z',
          'active_device_count': devices,
          'active_session_count': sessions,
        },
    ];
    body = {
      'accounts': rows,
      'total': rows.length,
      'limit': 50,
      'offset': 0,
    };
  }
  return http.Response.bytes(
    Uint8List.fromList(
      utf8.encode(
        jsonEncode(
          body ?? {'error': {'code': 'NOT_FOUND', 'message': 'not found'}},
        ),
      ),
    ),
    body == null ? 404 : 200,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
});
