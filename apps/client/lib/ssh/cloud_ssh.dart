import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show ValueNotifier, immutable;
import 'package:web_socket_channel/web_socket_channel.dart';

import '../api/api_client.dart';
import '../api/server_transport.dart';
import '../domain/models.dart';

/// One independent PTY, owned by the signed-in account on the cloud server.
class CloudSshSession {
  CloudSshSession.fromJson(Map<String, dynamic> json)
    : id = json['session_id'] as String,
      hostId = json['host_id'] as String,
      hostName = json['host_name'] as String,
      windowName = json['window_name'] as String,
      state = json['state'] as String,
      attachedDevices = json['attached_devices'] as int;

  final String id;
  final String hostId;
  final String hostName;
  final String windowName;
  final String state;
  final int attachedDevices;
}

/// The server lets members join each other's running windows.
const cloudSshJoinCapability = 'cloud_ssh_join_v1';

/// What the participants control of a shared window can ask for, whether the
/// window is hosted by the server or by a member's own device.
abstract interface class SharedWindowActions {
  /// Starter only.
  void decide(String requestId, {required bool allow});
  void takeControl();
  void removeGuest(String userId);

  /// Whether [removeGuest] can put out this one person.
  bool canRemove(String userId);

  /// Guest only.
  void requestControl();
  void releaseControl();
}

/// Asking to be let into a colleague's window.
abstract interface class SharedJoinApi {
  Future<({String id, DateTime expiresAt})> requestJoin(String sessionId);
  Future<CloudSshJoinStatus> joinStatus(String sessionId, String requestId);
  Future<void> withdrawJoin(String sessionId, String requestId);
}

/// Another member's running window that can be asked to join.
@immutable
class CloudSshJoinable {
  const CloudSshJoinable({
    required this.sessionId,
    required this.hostId,
    required this.starter,
    required this.columns,
    required this.rows,
    required this.participants,
    this.createdAt,
    this.direct = false,
  });

  CloudSshJoinable.fromJson(Map<String, dynamic> json, {this.direct = false})
    : sessionId = json['session_id'] as String,
      hostId = json['host_id'] as String,
      starter = json['starter_username'] as String? ?? '',
      columns = json['columns'] as int,
      rows = json['rows'] as int,
      participants = json['participants'] as int,
      createdAt = DateTime.tryParse('${json['created_at']}');

  final String sessionId;
  final String hostId;
  final String starter;
  final int columns, rows, participants;
  final DateTime? createdAt;

  /// The starter's own device runs the SSH connection.
  final bool direct;

  /// Both kinds in one list, newest first.
  static List<CloudSshJoinable> merged(
    Iterable<CloudSshJoinable> first,
    Iterable<CloudSshJoinable> second,
  ) {
    final epoch = DateTime.fromMillisecondsSinceEpoch(0);
    return [...first, ...second]..sort(
      (a, b) => (b.createdAt ?? epoch).compareTo(a.createdAt ?? epoch),
    );
  }
}

/// Somebody in a shared window.
@immutable
class CloudSshParticipant {
  const CloudSshParticipant({
    required this.userId,
    required this.username,
    required this.starter,
    required this.canControl,
  });

  final String userId;
  final String username;
  final bool starter;
  final bool canControl;
}

/// A request waiting for the starter's answer.
@immutable
class CloudSshRequest {
  const CloudSshRequest({
    required this.id,
    required this.username,
    required this.wantsControl,
  });

  final String id;
  final String username;

  /// Asks for the keyboard; otherwise asks to join.
  final bool wantsControl;
}

/// Who is in a window and who has the keyboard (the `participants` frame).
@immutable
class CloudSshRoster {
  const CloudSshRoster({
    required this.controller,
    required this.you,
    required this.participants,
    this.requests = const [],
  });

  factory CloudSshRoster.fromJson(Map<String, dynamic> json) => CloudSshRoster(
    controller: json['controller'] as String,
    you: json['you'] as String,
    participants: [
      for (final item in json['participants'] as List)
        CloudSshParticipant(
          userId: (item as Map)['user_id'] as String,
          username: item['username'] as String? ?? '',
          starter: item['starter'] == true,
          canControl: item['can_control'] == true,
        ),
    ],
    requests: [
      for (final item in json['requests'] as List? ?? const [])
        CloudSshRequest(
          id: (item as Map)['request_id'] as String,
          username: item['username'] as String? ?? '',
          wantsControl: item['kind'] == 'control',
        ),
    ],
  );

  final String controller;
  final String you;
  final List<CloudSshParticipant> participants;
  final List<CloudSshRequest> requests;

  CloudSshParticipant? _of(String userId) {
    for (final participant in participants) {
      if (participant.userId == userId) return participant;
    }
    return null;
  }

  bool get youControl => controller == you;
  bool get youAreStarter => _of(you)?.starter == true;
  bool get youMayControl => _of(you)?.canControl == true;
  String get controllerName => _of(controller)?.username ?? '';

  /// Somebody besides you is here, or is asking to be.
  bool get shared => participants.length > 1 || requests.isNotEmpty;
}

enum CloudSshJoinStatus { pending, approved, denied, expired }

class CloudSshApi implements SharedJoinApi {
  CloudSshApi(this.api, this.vaultId);
  final ApiClient api;
  final String vaultId;
  String get _path => '/api/v1/vaults/$vaultId/cloud-ssh';

  Uri get socketUri {
    // Reuse the account transport's HTTPS/development-origin policy and
    // preserve a deployment's URL prefix.
    final relay = api.relayUri();
    final segments = relay.pathSegments.toList();
    segments.replaceRange(segments.length - 3, segments.length, [
      'cloud-ssh',
      'v1',
      'connect',
    ]);
    return relay.replace(pathSegments: segments);
  }

  Future<List<CloudSshSession>> list() async {
    final response = await api.get(_path);
    return (response['sessions'] as List)
        .map(
          (j) => CloudSshSession.fromJson(Map<String, dynamic>.from(j as Map)),
        )
        .toList();
  }

  Future<Map<String, dynamic>> probe(HostRecord host) {
    socketUri; // Reject an insecure endpoint before sending any login data.
    return api.post('$_path/probe', {
      'target_host': host.address,
      'target_port': host.port,
    });
  }

  Future<CloudSshSession> start({
    required String id,
    required HostRecord host,
    required CredentialRecord credential,
    required String fingerprint,
    required String windowName,
  }) async {
    socketUri;
    final json = await api.post(_path, {
      'session_id': id,
      'host_id': host.id,
      'host_name': host.name,
      'window_name': windowName,
      'target_host': host.address,
      'target_port': host.port,
      'username': credential.username.isEmpty
          ? host.username
          : credential.username,
      'fingerprint': fingerprint,
      if (credential.kind == AuthKind.password) 'password': credential.secret,
      if (credential.kind == AuthKind.privateKey) ...{
        'private_key': credential.privateKey,
        'passphrase': credential.passphrase,
      },
      'columns': 80,
      'rows': 24,
    });
    return CloudSshSession.fromJson(json);
  }

  Future<void> stop(String id) async {
    await api.delete('$_path/$id');
  }

  Future<List<CloudSshJoinable>> joinable() async {
    final response = await api.get('$_path/joinable');
    return (response['sessions'] as List)
        .map(
          (j) => CloudSshJoinable.fromJson(Map<String, dynamic>.from(j as Map)),
        )
        .toList();
  }

  @override
  Future<({String id, DateTime expiresAt})> requestJoin(String sessionId) async {
    final response = await api.post('$_path/$sessionId/join-requests', {});
    return (
      id: response['request_id'] as String,
      expiresAt: DateTime.parse(response['expires_at'] as String),
    );
  }

  @override
  Future<CloudSshJoinStatus> joinStatus(
    String sessionId,
    String requestId,
  ) async {
    final response = await api.get(
      '$_path/$sessionId/join-requests/$requestId',
    );
    return switch (response['status']) {
      'pending' => CloudSshJoinStatus.pending,
      'approved' => CloudSshJoinStatus.approved,
      'denied' => CloudSshJoinStatus.denied,
      _ => CloudSshJoinStatus.expired,
    };
  }

  @override
  Future<void> withdrawJoin(String sessionId, String requestId) async {
    await api.delete('$_path/$sessionId/join-requests/$requestId');
  }

  /// [collaboration] opts this socket into the participants frames; only for
  /// a server with [cloudSshJoinCapability].
  Future<CloudSshAttachment> attach(
    String id, {
    required void Function(int, int) onResize,
    bool collaboration = false,
  }) async {
    final uri = socketUri;
    final response = await api.post('$_path/$id/ticket', {
      if (collaboration) 'collaboration': 1,
    });
    final ticket = response['ticket'];
    if (ticket is! String || !RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(ticket)) {
      throw const FormatException('Invalid cloud SSH ticket.');
    }
    final attachment = CloudSshAttachment._(
      connectServerWebSocket(uri, insecure: api.insecureServer),
      onResize,
      collaboration,
    );
    try {
      await attachment._channel.ready.timeout(const Duration(seconds: 15));
      attachment._channel.sink.add(ticket);
      await attachment._ready.future.timeout(const Duration(seconds: 15));
      return attachment;
    } catch (_) {
      await attachment.close();
      rethrow;
    }
  }
}

/// Closing an attachment only leaves the window. Ending the PTY is an
/// explicit, separately authenticated HTTP operation on [CloudSshApi].
class CloudSshAttachment implements SharedWindowActions {
  CloudSshAttachment._(this._channel, this._onResize, this.collaboration) {
    _ready.future.ignore();
    _subscription = _channel.stream.listen(
      _receive,
      onError: (Object error) {
        _fail(error);
      },
      onDone: () {
        _fail(StateError('Cloud SSH attachment disconnected.'));
      },
    );
  }

  final WebSocketChannel _channel;
  final void Function(int, int) _onResize;
  final bool collaboration;

  /// Null until the server's first `participants` frame.
  final roster = ValueNotifier<CloudSshRoster?>(null);

  /// The starter (or the server) removed this guest.
  bool removed = false;
  final _bytes = StreamController<List<int>>();
  final _ready = Completer<void>();
  final _done = Completer<void>();
  late final StreamSubscription<dynamic> _subscription;
  late final Stream<String> output = _bytes.stream.transform(
    const Utf8Decoder(allowMalformed: true),
  );
  bool _closed = false;
  bool remoteEnded = false;
  int columns = 80, rows = 24;
  int? _sequence;
  Future<void> get done => _done.future;

  void _receive(dynamic raw) {
    if (_closed) return;
    try {
      if (raw is! String) {
        throw const FormatException('Invalid cloud SSH frame.');
      }
      final frame = jsonDecode(raw) as Map<String, dynamic>;
      final type = frame['type'];
      if (type == 'ended') {
        remoteEnded = true;
        unawaited(close());
        return;
      }
      // These two carry no output sequence and only reach sockets that
      // opted in.
      if (collaboration && type == 'participants') {
        roster.value = CloudSshRoster.fromJson(frame);
        return;
      }
      if (collaboration && type == 'removed') {
        removed = true;
        unawaited(close());
        return;
      }
      final sequence = frame['sequence'] as int;
      if (_sequence == null) {
        if (type != 'snapshot') {
          throw const FormatException('Missing cloud SSH snapshot.');
        }
      } else if (sequence != _sequence! + 1) {
        throw const FormatException('Cloud SSH output sequence interrupted.');
      }
      _sequence = sequence;
      if (type == 'snapshot' || type == 'resize') {
        columns = frame['columns'] as int;
        rows = frame['rows'] as int;
        _onResize(columns, rows);
      }
      if (type == 'snapshot' || type == 'output') {
        _bytes.add(base64Decode(frame['data'] as String));
      } else if (type != 'resize') {
        throw const FormatException('Unknown cloud SSH frame.');
      }
      if (!_ready.isCompleted) _ready.complete();
    } catch (error) {
      _fail(error);
    }
  }

  void _fail(Object error) {
    if (!_ready.isCompleted) _ready.completeError(error);
    unawaited(close());
  }

  void input(String text, {bool automatic = false}) {
    if (_closed || !_ready.isCompleted || text.isEmpty) return;
    final who = roster.value;
    if (who != null && !who.youAreStarter) {
      // A guest never answers terminal queries, and types only with the
      // keyboard.
      if (automatic || !who.youControl) return;
    }
    final data = utf8.encode(text);
    // Bound pastes, preserving UTF-8 across frames on the byte stream.
    for (var offset = 0; offset < data.length; offset += 16 * 1024) {
      final end = (offset + 16 * 1024).clamp(0, data.length);
      _channel.sink.add(
        jsonEncode({
          'type': 'input',
          'automatic': automatic,
          'data': base64Encode(data.sublist(offset, end)),
        }),
      );
    }
  }

  void resize(int width, int height) {
    width = width.clamp(1, 300);
    height = height.clamp(1, 200);
    if (_closed || (width == columns && height == rows)) return;
    columns = width;
    rows = height;
    _channel.sink.add(
      jsonEncode({'type': 'resize', 'columns': width, 'rows': height}),
    );
  }

  void _command(Map<String, Object?> frame) {
    if (_closed || !collaboration || !_ready.isCompleted) return;
    _channel.sink.add(jsonEncode(frame));
  }

  @override
  void decide(String requestId, {required bool allow}) =>
      _command({'type': 'decide', 'request_id': requestId, 'allow': allow});
  @override
  void takeControl() => _command({'type': 'take_control'});
  @override
  bool canRemove(String userId) => true;
  @override
  void removeGuest(String userId) =>
      _command({'type': 'remove', 'user_id': userId});

  @override
  void requestControl() => _command({'type': 'request_control'});
  @override
  void releaseControl() => _command({'type': 'release_control'});

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    if (!_ready.isCompleted) {
      _ready.completeError(
        StateError('Cloud SSH window closed before attachment.'),
      );
    }
    // Cleanup must complete even if the peer never answers the close frame.
    unawaited(
      _channel.sink
          .close()
          .timeout(const Duration(seconds: 2))
          .catchError((Object _) {}),
    );
    await _subscription.cancel();
    unawaited(_bytes.close());
    if (!_done.isCompleted) _done.complete();
  }
}
