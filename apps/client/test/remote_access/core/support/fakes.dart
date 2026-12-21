// Test doubles for the remote-access core: in-memory WebSockets, a fake
// server (HTTP API, control sockets, link pairing), a fake C1 security suite
// that follows the gate decision table, and a fake host.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/api/insecure_server.dart';
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/remote_access/contracts.dart';
import 'package:aterm_client/remote_access/core/control_socket.dart';
import 'package:aterm_client/remote_access/core/link_frames.dart';
import 'package:aterm_client/remote_access/core/remote_access_api.dart';
import 'package:aterm_client/remote_access/core/remote_access_host.dart';
import 'package:aterm_client/remote_access/core/remote_security_suite.dart';
import 'package:clock/clock.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import 'fake_pin_file.dart';

final _random = Random(7);

extension FakePinRecordStatus on FakePinRecord {
  RemotePinStatus get status {
    final until = lockedUntil;
    final locked = enabled && until != null && until.isAfter(clock.now());
    return RemotePinStatus(
      state: !enabled
          ? RemotePinState.off
          : locked
          ? RemotePinState.locked
          : RemotePinState.on,
      lockedUntil: locked ? until : null,
      generation: generation,
    );
  }
}

String fakeTicket() => base64Url
    .encode(List<int>.generate(32, (_) => _random.nextInt(256)))
    .replaceAll('=', '');

String fakeUuid() {
  final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

/// Lets pending microtasks and zero-delay timers run.
Future<void> pump([int turns = 20]) async {
  for (var i = 0; i < turns; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// Polls [condition] until it holds or [timeout] passes.
Future<void> waitUntil(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
  String? reason,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('waitUntil: ${reason ?? 'condition'}');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

// ---------------------------------------------------------------------------
// In-memory WebSocket

class MemorySocket implements RemoteSocket {
  MemorySocket._(this.label);

  static (MemorySocket, MemorySocket) pair([String label = 'socket']) {
    final a = MemorySocket._('$label/client');
    final b = MemorySocket._('$label/server');
    a._peer = b;
    b._peer = a;
    return (a, b);
  }

  final String label;
  late MemorySocket _peer;

  /// The other end (the client end of a server socket).
  MemorySocket get peer => _peer;
  final _incoming = StreamController<Object?>();
  final sentText = <String>[];
  final sentBytes = <Uint8List>[];
  bool closed = false;
  @override
  int? closeCode;
  @override
  String? closeReason;
  final _closedCompleter = Completer<int?>();

  Future<int?> get whenClosed => _closedCompleter.future;

  @override
  Future<void> get ready => Future.value();

  @override
  Stream<Object?> get stream => _incoming.stream;

  @override
  void sendText(String text) {
    if (closed) return;
    sentText.add(text);
    _peer._deliver(text);
  }

  @override
  void sendBytes(Uint8List bytes) {
    if (closed) return;
    final copy = Uint8List.fromList(bytes);
    sentBytes.add(copy);
    _peer._deliver(copy);
  }

  void _deliver(Object message) {
    if (closed) return;
    _incoming.add(message);
  }

  @override
  Future<void> close([int code = 1000, String? reason]) async {
    if (closed) return;
    _finish(code, reason);
    _peer._finish(code, reason);
  }

  void _finish(int code, String? reason) {
    if (closed) return;
    closed = true;
    closeCode = code;
    closeReason = reason;
    unawaited(_incoming.close());
    if (!_closedCompleter.isCompleted) _closedCompleter.complete(code);
  }
}

// ---------------------------------------------------------------------------
// Fake server

class FakeControlConnection {
  FakeControlConnection(this.server, this.deviceId, this.socket) {
    socket.stream.listen(_onMessage, onDone: _onDone);
  }

  final FakeRemoteServer server;
  final String deviceId;
  final MemorySocket socket;
  Map<String, Object?>? hello;
  final frames = <Map<String, Object?>>[];
  bool closed = false;

  String? get instanceId => hello?['instance_id'] as String?;
  bool get primary => hello?['primary'] == true;
  Set<String> get roles => {
    for (final role in (hello?['roles'] as List? ?? const [])) '$role',
  };

  List<Map<String, Object?>> framesOf(String type) => [
    for (final frame in frames)
      if (frame['type'] == type) frame,
  ];

  void send(Map<String, Object?> frame) => socket.sendText(jsonEncode(frame));

  void _onDone() {
    closed = true;
    server.controls.remove(this);
    server._changed();
  }

  void _onMessage(Object? message) {
    if (message is! String) {
      unawaited(socket.close(4400));
      return;
    }
    final frame = jsonDecode(message) as Map<String, Object?>;
    if (hello == null) {
      final ticket = frame['ticket'];
      if (frame['type'] != 'hello' ||
          ticket is! String ||
          server._controlTickets.remove(ticket) != deviceId) {
        unawaited(socket.close(4401));
        return;
      }
      hello = frame;
      for (final other in server.controls.toList()) {
        if (other != this && other.instanceId == instanceId) {
          unawaited(other.socket.close(4409));
        }
      }
      server.helloCount++;
      send({
        'type': 'welcome',
        'v': 1,
        'connection_id': fakeUuid(),
        'account_id': server.accountId,
        'device_id': deviceId,
        'heartbeat_seconds': 40,
        'server_time': clock.now().toUtc().toIso8601String(),
        'limits': {
          'max_message_bytes': 65536,
          'max_sessions_per_instance': 64,
          'state_min_interval_ms': 250,
        },
      });
      server._changed();
      return;
    }
    frames.add(frame);
    server.allFrames.add((deviceId, frame));
    final id = frame['id'];
    if (id is! String) {
      unawaited(socket.close(4400));
      return;
    }
    if (server.dropRequest?.call(this, frame) ?? false) {
      server._changed();
      return;
    }
    final override = server.onRequest?.call(this, frame);
    if (override != null) {
      send({'type': 'error', 'id': id, ...override});
      server._changed();
      return;
    }
    switch (frame['type']) {
      case 'advertise':
        final advert = frame['advert'] as Map<String, Object?>;
        final seq = advert['seq'] as int;
        final stored = server.adverts[deviceId];
        if (!roles.contains('target')) {
          send({'type': 'error', 'id': id, 'code': 'NOT_TARGET'});
        } else if (!primary) {
          send({'type': 'error', 'id': id, 'code': 'NOT_PRIMARY'});
        } else if (stored != null && seq <= (stored['seq'] as int)) {
          send({
            'type': 'error',
            'id': id,
            'code': 'STALE_ADVERT',
            'current_seq': stored['seq'],
          });
        } else {
          server.adverts[deviceId] = advert;
          server.advertSignatures[deviceId] = frame['signature'] as String;
          send({'type': 'ack', 'id': id});
        }
      case 'link.decline':
        server._decline(frame['link_id'] as String, frame['code'] as String);
        send({'type': 'ack', 'id': id});
      default:
        send({'type': 'ack', 'id': id});
    }
    server._changed();
  }
}

class FakeLink {
  FakeLink({
    required this.linkId,
    required this.requesterDeviceId,
    required this.targetDeviceId,
    required this.terminator,
    this.requesterInstanceId,
  });

  final String linkId;
  final String requesterDeviceId;
  final String targetDeviceId;
  final String terminator;
  final String? requesterInstanceId;
  String? targetInstanceId;
  MemorySocket? requester;
  MemorySocket? target;
  FakeLinkPeer? serverPeer;
  bool linked = false;
  String? declined;
  final requesterFrames = <LinkFrame>[];
  final targetFrames = <LinkFrame>[];
  int? requesterCloseCode;
  int? targetCloseCode;
}

/// The server endpoint of a server-terminated link (or a scripted device
/// peer): sends plaintext frames with its own seq and records what arrives.
class FakeLinkPeer {
  FakeLinkPeer(this._send);

  final void Function(Uint8List frame) _send;
  int _seq = 0;
  final frames = <LinkFrame>[];
  final _arrivals = StreamController<LinkFrame>.broadcast();
  final _closed = Completer<int?>();

  Future<int?> get closed => _closed.future;
  bool get isClosed => _closed.isCompleted;

  void send(int type, int channel, List<int> body) {
    final header = encodeLinkHeader(type, channel, _seq++);
    _send(Uint8List.fromList([...header, ...body]));
  }

  void sendJson(int type, int channel, Map<String, Object?> body) =>
      send(type, channel, encodeJsonBody(body));

  Future<LinkFrame> next(bool Function(LinkFrame frame) where) async {
    for (final frame in frames) {
      if (where(frame)) return frame;
    }
    return _arrivals.stream.firstWhere(where);
  }

  void _receive(LinkFrame frame) {
    frames.add(frame);
    _arrivals.add(frame);
  }

  void _close(int? code) {
    if (!_closed.isCompleted) _closed.complete(code);
  }
}

class FakeRemoteServer {
  FakeRemoteServer({this.accountId = 'acc-1'});

  final String accountId;
  final controls = <FakeControlConnection>[];
  final Map<String, String> _controlTickets = {};
  final Map<String, (FakeLink, String)> _linkTickets = {};
  final links = <String, FakeLink>{};
  final adverts = <String, Map<String, Object?>>{};
  final advertSignatures = <String, String>{};
  final allFrames = <(String, Map<String, Object?>)>[];
  final accountDevices = <String, Map<String, dynamic>>{};
  final deletedLinks = <String>[];
  int helloCount = 0;

  /// False: DELETE /remote/links/{id} is recorded but closes nothing (the
  /// close_links path then has to do the work).
  bool honourDeletes = true;
  int controlTicketCount = 0;
  int createLinkCount = 0;
  final _changes = StreamController<void>.broadcast();

  /// Returns an error body (`code`, `current_seq`, ...) to answer a request
  /// with, or null for the default handling.
  Map<String, Object?>? Function(
    FakeControlConnection connection,
    Map<String, Object?> frame,
  )?
  onRequest;

  /// Returns true to leave a request unanswered.
  bool Function(FakeControlConnection connection, Map<String, Object?> frame)?
  dropRequest;

  /// Throws to fail ticket creation (backoff tests).
  void Function()? onControlTicket;

  Stream<void> get changes => _changes.stream;

  void _changed() {
    if (!_changes.isClosed) _changes.add(null);
  }

  void addDevice(
    String deviceId, {
    String platform = 'linux',
    String? name,
    List<int>? signingPublicKey,
  }) {
    accountDevices[deviceId] = {
      'device_id': deviceId,
      'user_id': accountId,
      'status': 'active',
      'signing_public_key': base64Url
          .encode(
            signingPublicKey ??
                sha256.convert(utf8.encode('key:$deviceId')).bytes,
          )
          .replaceAll('=', ''),
      'platform': platform,
      'activity': {'platform': platform},
      'name': name ?? 'Device $deviceId',
    };
  }

  List<FakeControlConnection> controlsOf(String deviceId) => [
    for (final control in controls)
      if (control.deviceId == deviceId && control.hello != null) control,
  ];

  FakeControlConnection? primaryOf(String deviceId) {
    for (final control in controlsOf(deviceId)) {
      if (control.primary && control.roles.contains('target')) return control;
    }
    return null;
  }

  bool accepting(String deviceId) {
    final advert = adverts[deviceId];
    return primaryOf(deviceId) != null &&
        advert != null &&
        advert['remote_access'] == true &&
        advert['locked'] == false;
  }

  RemoteAccessApi api(String deviceId) => _FakeDeviceApi(this, deviceId);

  RemoteSocketConnector connector(String deviceId) =>
      (uri, {InsecureServerPermission? insecure}) async {
        final (client, server) = MemorySocket.pair(uri.path);
        if (uri.path.endsWith(RemoteAccessProtocol.controlPath)) {
          controls.add(FakeControlConnection(this, deviceId, server));
        } else if (uri.path.endsWith(RemoteAccessProtocol.linkPath)) {
          _acceptLinkSocket(deviceId, server);
        } else {
          throw StateError('unknown path ${uri.path}');
        }
        return client;
      };

  Map<String, Object?> deviceItem(String deviceId, {bool self = false}) {
    final advert = adverts[deviceId];
    final online = controlsOf(deviceId).isNotEmpty;
    return {
      'device_id': deviceId,
      'self': self,
      'name': advert?['device_name'] ?? accountDevices[deviceId]?['name'],
      'platform': advert?['platform'] ?? 'linux',
      'online': online,
      'accepting': accepting(deviceId),
      'last_online_at': null,
      'instances': [
        for (final control in controlsOf(deviceId))
          {
            'instance_id': control.instanceId,
            'primary': control.primary,
            'connected_at': clock.now().toUtc().toIso8601String(),
          },
      ],
      'advert': advert,
      'advert_signature': advertSignatures[deviceId],
      'sessions': const [],
    };
  }

  RemoteLinkTicket _createLink(
    String requester, {
    required String targetDeviceId,
    required String? targetInstanceId,
    required String? requesterInstanceId,
  }) {
    createLinkCount++;
    if (requester == targetDeviceId) {
      throw const RemoteAccessException(RemoteErrorCode.loop);
    }
    if (!accountDevices.containsKey(targetDeviceId)) {
      throw const RemoteAccessException(RemoteErrorCode.deviceNotFound);
    }
    final primary = primaryOf(targetDeviceId);
    if (primary == null) {
      throw const RemoteAccessException(RemoteErrorCode.targetOffline);
    }
    if (!accepting(targetDeviceId)) {
      throw const RemoteAccessException(RemoteErrorCode.remoteAccessOff);
    }
    var target = primary;
    if (targetInstanceId != null) {
      final named = controlsOf(targetDeviceId)
          .where((control) => control.instanceId == targetInstanceId);
      if (named.isEmpty) {
        throw const RemoteAccessException(RemoteErrorCode.instanceGone);
      }
      target = named.first;
    }
    final link = FakeLink(
      linkId: fakeUuid(),
      requesterDeviceId: requester,
      targetDeviceId: targetDeviceId,
      terminator: 'device',
      requesterInstanceId: requesterInstanceId,
    )..targetInstanceId = target.instanceId;
    links[link.linkId] = link;
    final requesterTicket = fakeTicket();
    final targetTicket = fakeTicket();
    _linkTickets[requesterTicket] = (link, 'requester');
    _linkTickets[targetTicket] = (link, 'target');
    target.send({
      'type': 'link.offer',
      'link_id': link.linkId,
      'ticket': targetTicket,
      'requester': {
        'device_id': requester,
        'instance_id': requesterInstanceId,
        'kind': 'device',
      },
      'terminator': 'device',
      'expires_at': clock
          .now()
          .add(const Duration(seconds: 30))
          .toIso8601String(),
    });
    return RemoteLinkTicket(
      linkId: link.linkId,
      ticket: requesterTicket,
      terminator: 'device',
      targetDeviceId: targetDeviceId,
      targetInstanceId: target.instanceId,
    );
  }

  /// Offers a server-terminated link to [targetDeviceId]'s primary on
  /// behalf of [onBehalfOf]; the returned peer is the server endpoint.
  FakeLink offerServerLink(String targetDeviceId, String onBehalfOf) {
    final primary = primaryOf(targetDeviceId)!;
    final link = FakeLink(
      linkId: fakeUuid(),
      requesterDeviceId: onBehalfOf,
      targetDeviceId: targetDeviceId,
      terminator: 'server',
    )..targetInstanceId = primary.instanceId;
    links[link.linkId] = link;
    final ticket = fakeTicket();
    _linkTickets[ticket] = (link, 'target');
    link.serverPeer = FakeLinkPeer((frame) {
      final target = link.target;
      if (target != null) target.sendBytes(frame);
    });
    primary.send({
      'type': 'link.offer',
      'link_id': link.linkId,
      'ticket': ticket,
      'requester': {
        'device_id': onBehalfOf,
        'instance_id': null,
        'kind': 'server',
      },
      'terminator': 'server',
      'expires_at': clock
          .now()
          .add(const Duration(seconds: 30))
          .toIso8601String(),
    });
    return link;
  }

  /// Sends an offer with a scripted device-terminated requester peer.
  FakeLink offerScriptedLink(String targetDeviceId, String requesterId) {
    // Any socket of the device when none is primary (gate tests).
    final primary =
        primaryOf(targetDeviceId) ?? controlsOf(targetDeviceId).first;
    final link = FakeLink(
      linkId: fakeUuid(),
      requesterDeviceId: requesterId,
      targetDeviceId: targetDeviceId,
      terminator: 'device',
    )..targetInstanceId = primary.instanceId;
    links[link.linkId] = link;
    final ticket = fakeTicket();
    _linkTickets[ticket] = (link, 'target');
    link.serverPeer = FakeLinkPeer((frame) {
      final target = link.target;
      if (target != null) target.sendBytes(frame);
    });
    primary.send({
      'type': 'link.offer',
      'link_id': link.linkId,
      'ticket': ticket,
      'requester': {
        'device_id': requesterId,
        'instance_id': null,
        'kind': 'device',
      },
      'terminator': 'device',
      'expires_at': clock
          .now()
          .add(const Duration(seconds: 30))
          .toIso8601String(),
    });
    return link;
  }

  void _acceptLinkSocket(String deviceId, MemorySocket socket) {
    var first = true;
    FakeLink? link;
    String? role;
    socket.stream.listen(
      (message) {
        if (first) {
          first = false;
          final frame = jsonDecode(message as String) as Map<String, Object?>;
          final entry = _linkTickets.remove(frame['ticket']);
          if (entry == null) {
            unawaited(socket.close(4401));
            return;
          }
          link = entry.$1;
          role = entry.$2;
          final expectedDevice = role == 'requester'
              ? link!.requesterDeviceId
              : link!.targetDeviceId;
          if (expectedDevice != deviceId) {
            unawaited(socket.close(4401));
            return;
          }
          if (link!.declined != null) {
            // Declined before this socket arrived (protocol §6.3).
            unawaited(socket.close(4403));
            return;
          }
          if (role == 'requester') {
            link!.requester = socket;
          } else {
            link!.target = socket;
          }
          _maybePair(link!);
          return;
        }
        if (message is! Uint8List) {
          unawaited(socket.close(4400));
          return;
        }
        final decoded = decodeLinkFrame(message);
        if (role == 'requester') {
          link!.requesterFrames.add(decoded);
          link!.target?.sendBytes(message);
        } else {
          link!.targetFrames.add(decoded);
          final peer = link!.serverPeer;
          if (peer != null) {
            peer._receive(decoded);
          } else {
            link!.requester?.sendBytes(message);
          }
        }
      },
      onDone: () {
        final current = link;
        if (current == null) return;
        final code = socket.closeCode;
        final mapped = const {1000, 4400, 4403, 4408, 4500}.contains(code)
            ? code!
            : 4410;
        if (role == 'requester') {
          current.requesterCloseCode = code;
          unawaited(current.target?.close(mapped));
        } else {
          current.targetCloseCode = code;
          unawaited(current.requester?.close(mapped));
          current.serverPeer?._close(code);
        }
        _changed();
      },
    );
  }

  void _maybePair(FakeLink link) {
    final scripted = link.serverPeer != null;
    if (link.target == null || (!scripted && link.requester == null)) {
      link.target?.sendText(jsonEncode({'type': 'waiting'}));
      return;
    }
    link.linked = true;
    link.target!.sendText(
      jsonEncode({
        'type': 'linked',
        'link_id': link.linkId,
        'role': 'target',
        'terminator': link.terminator,
        'peer': {
          'device_id': link.requesterDeviceId,
          'instance_id': link.requesterInstanceId,
          'kind': link.terminator == 'server' ? 'server' : 'device',
        },
        'max_frame_body': LinkLimits.maxBody,
      }),
    );
    link.requester?.sendText(
      jsonEncode({
        'type': 'linked',
        'link_id': link.linkId,
        'role': 'requester',
        'terminator': 'device',
        'peer': {
          'device_id': link.targetDeviceId,
          'instance_id': link.targetInstanceId,
          'kind': 'device',
        },
        'max_frame_body': LinkLimits.maxBody,
      }),
    );
    _changed();
  }

  void _decline(String linkId, String code) {
    final link = links[linkId];
    if (link == null) return;
    link.declined = code;
    unawaited(link.requester?.close(4403));
  }

  Future<void> close() async {
    for (final control in controls.toList()) {
      await control.socket.close(1001);
    }
    await _changes.close();
  }
}

class _FakeDeviceApi implements RemoteAccessApi {
  _FakeDeviceApi(this.server, this.deviceId);

  final FakeRemoteServer server;
  final String deviceId;

  @override
  InsecureServerPermission? get insecure => null;

  @override
  Uri webSocketUri(String path) => Uri.parse('wss://server.test/$path');

  @override
  Future<RemoteControlTicket> createControlTicket(String instanceId) async {
    server.controlTicketCount++;
    server.onControlTicket?.call();
    final ticket = fakeTicket();
    server._controlTickets[ticket] = deviceId;
    return RemoteControlTicket(ticket);
  }

  @override
  Future<RemoteLinkTicket> createLink({
    required String targetDeviceId,
    required String? targetInstanceId,
    required String? requesterInstanceId,
    required String requestId,
  }) async => server._createLink(
    deviceId,
    targetDeviceId: targetDeviceId,
    targetInstanceId: targetInstanceId,
    requesterInstanceId: requesterInstanceId,
  );

  @override
  Future<void> deleteLink(String linkId) async {
    server.deletedLinks.add(linkId);
    if (!server.honourDeletes) return;
    final link = server.links[linkId];
    if (link == null) {
      throw const RemoteAccessException('REMOTE_LINK_NOT_FOUND');
    }
    await link.requester?.close(4410);
    await link.target?.close(4410);
  }

  @override
  Future<List<Map<String, dynamic>>> listLinks() async => const [];

  @override
  Future<List<Map<String, dynamic>>> devices() async => [
    for (final id in server.adverts.keys)
      server.deviceItem(id, self: id == deviceId),
  ];

  @override
  Future<RemoteDesktopTicket> createDesktopTicket({
    required String targetDeviceId,
    required String? targetInstanceId,
    required String serverGrant,
    required String protocol,
    required String requestId,
  }) async => RemoteDesktopTicket(fakeTicket());
}

// ---------------------------------------------------------------------------
// Fake C1 suite

class FakeCipher implements RemoteFrameCipher {
  FakeCipher(String linkId, {required bool requester})
    : _key = sha256.convert(utf8.encode('key|$linkId')).bytes,
      _send = requester ? 'r2t' : 't2r',
      _receive = requester ? 't2r' : 'r2t';

  final List<int> _key;
  final String _send;
  final String _receive;
  int sealed = 0;

  List<int> _tag(String direction, Uint8List header, List<int> data) =>
      Hmac(sha256, _key)
          .convert([...utf8.encode(direction), ...header, ...data])
          .bytes
          .sublist(0, 16);

  @override
  Uint8List seal(Uint8List header, Uint8List plaintext) {
    sealed++;
    final masked = [for (final byte in plaintext) byte ^ 0x5a];
    return Uint8List.fromList([...masked, ..._tag(_send, header, masked)]);
  }

  @override
  Uint8List open(Uint8List header, Uint8List body) {
    if (body.length < 16) {
      throw const RemoteAccessException(RemoteErrorCode.protocolError);
    }
    final masked = body.sublist(0, body.length - 16);
    final tag = body.sublist(body.length - 16);
    final expected = _tag(_receive, header, masked);
    for (var i = 0; i < 16; i++) {
      if (tag[i] != expected[i]) {
        throw const RemoteAccessException(RemoteErrorCode.protocolError);
      }
    }
    return Uint8List.fromList([for (final byte in masked) byte ^ 0x5a]);
  }
}

class FakeGrantBook extends ChangeNotifier implements RemoteGrantBook {
  final Map<String, RemoteGrantView> _grants = {};
  final _revoked = StreamController<String>.broadcast();
  int _next = 0;
  int revokeAllCount = 0;

  String issue(String requester, RemoteRequesterTier tier, {bool web = false}) {
    final id = 'grant-${++_next}-${requester.hashCode.abs()}';
    final now = clock.now();
    _grants[id] = RemoteGrantView(
      grantId: id,
      requesterDeviceId: requester,
      issuedAt: now,
      expiresAt: now.add(const Duration(hours: 8)),
      lastUsedAt: now,
      pinVerified: false,
      tier: tier,
      resumable: !web,
    );
    notifyListeners();
    return id;
  }

  @override
  List<RemoteGrantView> get active => _grants.values.toList();

  @override
  bool isValid(String grantId, String requesterDeviceId) =>
      _grants[grantId]?.requesterDeviceId == requesterDeviceId;

  @override
  RemoteGrantView? grant(String grantId) => _grants[grantId];

  @override
  void touch(String grantId) {}

  /// Open links per grant (linkOpened / linkClosed bookkeeping).
  final openLinks = <String, int>{};

  @override
  void linkOpened(String grantId) =>
      openLinks[grantId] = (openLinks[grantId] ?? 0) + 1;

  @override
  void linkClosed(String grantId) =>
      openLinks[grantId] = (openLinks[grantId] ?? 0) - 1;

  @override
  void revoke(String grantId) {
    if (_grants.remove(grantId) != null) _revoked.add(grantId);
  }

  @override
  void revokeDevice(String requesterDeviceId) {
    for (final entry in _grants.entries.toList()) {
      if (entry.value.requesterDeviceId == requesterDeviceId) {
        revoke(entry.key);
      }
    }
  }

  @override
  void revokeAll() {
    revokeAllCount++;
    for (final id in _grants.keys.toList()) {
      revoke(id);
    }
  }

  @override
  Stream<String> get revoked => _revoked.stream;
}

/// The fake handshake (HELLO JSON), following the §7.13 decision table.
class FakeLinkSecurity implements RemoteLinkSecurity {
  FakeLinkSecurity(this.suite);

  final FakeSecuritySuite suite;
  @override
  final FakeGrantBook grants = FakeGrantBook();
  final forgotten = <String?>[];
  int requesterHandshakes = 0;
  int targetHandshakes = 0;

  static Map<String, Object?> _json(Uint8List body) =>
      jsonDecode(utf8.decode(body)) as Map<String, Object?>;

  static void _send(
    RemoteHandshakeTransport transport,
    Map<String, Object?> m,
  ) => transport.sendHello(Uint8List.fromList(utf8.encode(jsonEncode(m))));

  @override
  Future<RemoteSecuredLink> requester({
    required RemoteLinkContext context,
    required RemoteHandshakeTransport transport,
    required RemotePeerExpectation expectation,
    RemotePinPrompt? pinPrompt,
  }) async {
    requesterHandshakes++;
    _send(transport, {
      'msg': 'client_hello',
      'device_id': context.selfDeviceId,
      'platform': context.selfPlatform,
      'link_id': context.linkId,
    });
    var auth = RemoteLinkAuth.none;
    var tier = RemoteRequesterTier.strong;
    var peerPlatform = 'unknown';
    while (true) {
      final message = _json(await transport.receiveHello());
      switch (message['msg']) {
        case 'reject':
          throw RemoteAccessException(
            message['code'] as String,
            attemptsLeft: message['attempts_left'] as int?,
          );
        case 'target_hello':
          peerPlatform = message['platform'] as String;
          tier = message['tier'] == 'limited'
              ? RemoteRequesterTier.limited
              : RemoteRequesterTier.strong;
          final mode = message['auth'];
          if (mode == 'none') {
            if (expectation.advertPinRequired) {
              throw const RemoteAccessException(RemoteErrorCode.pinRequired);
            }
            _send(transport, {'msg': 'finished'});
          } else if (mode == 'pin') {
            auth = RemoteLinkAuth.pin;
            final pin = await pinPrompt?.call(
              RemotePinRequest(
                kind: RemotePromptKind.pin,
                deviceId: context.peerDeviceId,
                deviceName: expectation.peerName,
                keyFingerprint: 'SHA256:fake',
              ),
            );
            if (pin == null) {
              throw const RemoteAccessException(RemoteErrorCode.pinCancelled);
            }
            _send(transport, {'msg': 'pin_proof', 'pin': pin});
          } else {
            auth = RemoteLinkAuth.approval;
            unawaited(
              pinPrompt
                      ?.call(
                        RemotePinRequest(
                          kind: RemotePromptKind.awaitingApproval,
                          deviceId: context.peerDeviceId,
                          deviceName: expectation.peerName,
                          keyFingerprint: 'SHA256:fake',
                        ),
                      )
                      .catchError((Object _) => null) ??
                  Future.value(),
            );
          }
        case 'pin_ok':
        case 'approval_ok':
          _send(transport, {'msg': 'finished'});
        case 'finished':
          return RemoteSecuredLink(
            cipher: FakeCipher(context.linkId, requester: true),
            auth: auth,
            tier: tier,
            peerPlatform: peerPlatform,
            grantId: null,
            acceptGrant: (grant) =>
                suite.acceptedGrants.add(grant['grant_id']! as String),
          );
      }
    }
  }

  @override
  Future<RemoteSecuredLink> target({
    required RemoteLinkContext context,
    required RemoteHandshakeTransport transport,
    required RemoteRequesterGate gate,
  }) async {
    targetHandshakes++;
    final hello = _json(await transport.receiveHello());
    Never reject(String code) {
      _send(transport, {'msg': 'reject', 'code': code});
      throw RemoteAccessException(code);
    }

    if (hello['msg'] != 'client_hello' ||
        hello['link_id'] != context.linkId ||
        hello['device_id'] != context.peerDeviceId) {
      reject(RemoteErrorCode.badSignature);
    }
    final platform = hello['platform'] as String;
    final web = platform == 'web';
    final decision = await gate.decision(context.peerDeviceId);
    if (decision == RemoteRequesterDecision.denied) {
      reject(RemoteErrorCode.peerDenied);
    }
    final request = RemoteAllowRequest(
      deviceId: context.peerDeviceId,
      deviceName: suite.peerNames[context.peerDeviceId] ?? context.peerDeviceId,
      platform: platform,
      keyFingerprint: 'SHA256:${context.peerDeviceId}',
    );
    await gate.remember(request);
    final pin = await suite.pinStore.read();
    RemoteLinkAuth auth;
    RemoteRequesterTier tier;
    if (hello['preview'] == true) {
      // A preview (design §7.8a): no PIN, only after a full handshake under
      // this PIN generation, or with the PIN off for an allowed device.
      final trusted =
          !web &&
          ((!pin.enabled && decision == RemoteRequesterDecision.allowed) ||
              await gate.previewTrusted(
                context.peerDeviceId,
                epoch: 0,
                generation: pin.generation,
              ));
      if (!trusted) reject(RemoteErrorCode.previewNotAllowed);
      _send(transport, {
        'msg': 'target_hello',
        'auth': 'preview',
        'platform': context.selfPlatform,
        'tier': RemoteRequesterTier.preview.name,
      });
      final finished = _json(await transport.receiveHello());
      if (finished['msg'] != 'finished') reject(RemoteErrorCode.protocolError);
      _send(transport, {'msg': 'finished'});
      final grantId = grants.issue(
        context.peerDeviceId,
        RemoteRequesterTier.preview,
        web: web,
      );
      grants.linkOpened(grantId);
      return RemoteSecuredLink(
        cipher: FakeCipher(context.linkId, requester: false),
        auth: RemoteLinkAuth.preview,
        tier: RemoteRequesterTier.preview,
        peerPlatform: platform,
        grantId: grantId,
      );
    }
    if (pin.status.state == RemotePinState.locked) {
      // Rejected before any PIN is asked for (§7.11).
      reject(RemoteErrorCode.pinLocked);
    }
    if (pin.enabled) {
      auth = RemoteLinkAuth.pin;
      tier = decision == RemoteRequesterDecision.allowed || !web
          ? RemoteRequesterTier.strong
          : RemoteRequesterTier.limited;
      _send(transport, {
        'msg': 'target_hello',
        'auth': 'pin',
        'platform': context.selfPlatform,
        'tier': tier.name,
      });
      final proof = _json(await transport.receiveHello());
      final current = await suite.pinStore.read();
      if (current.generation != pin.generation) {
        reject(RemoteErrorCode.pinChanged);
      }
      if (proof['pin'] != current.pin) reject(RemoteErrorCode.pinInvalid);
      _send(transport, {'msg': 'pin_ok'});
    } else if (decision == RemoteRequesterDecision.allowed) {
      auth = RemoteLinkAuth.none;
      tier = RemoteRequesterTier.strong;
      _send(transport, {
        'msg': 'target_hello',
        'auth': 'none',
        'platform': context.selfPlatform,
        'tier': tier.name,
      });
    } else {
      auth = RemoteLinkAuth.approval;
      tier = RemoteRequesterTier.strong;
      _send(transport, {
        'msg': 'target_hello',
        'auth': 'approval',
        'platform': context.selfPlatform,
        'tier': tier.name,
      });
      final answer = await gate.approve(request);
      if (answer == null) reject(RemoteErrorCode.peerNotAllowed);
      if (answer == false) reject(RemoteErrorCode.peerDenied);
      _send(transport, {'msg': 'approval_ok'});
    }
    final finished = _json(await transport.receiveHello());
    if (finished['msg'] != 'finished') reject(RemoteErrorCode.protocolError);
    _send(transport, {'msg': 'finished'});
    if (!web) {
      await gate.trustPreview(
        context.peerDeviceId,
        epoch: 0,
        generation: pin.generation,
      );
    }
    final grantId = grants.issue(context.peerDeviceId, tier, web: web);
    grants.linkOpened(grantId);
    return RemoteSecuredLink(
      cipher: FakeCipher(context.linkId, requester: false),
      auth: auth,
      tier: tier,
      peerPlatform: platform,
      grantId: grantId,
      grantExpiresAt: clock.now().add(const Duration(hours: 8)),
    );
  }

  @override
  void forgetResumption([String? peerDeviceId]) => forgotten.add(peerDeviceId);
}

class FakePinAuthority implements RemotePinAuthority {
  FakePinAuthority(this.store);

  final FakePinStore store;

  @override
  Stream<RemotePinStatus> get changes =>
      store.changes.map((record) => record.status);

  @override
  Future<RemotePinStatus> status() async => (await store.read()).status;

  @override
  Future<void> setPin(String pin) async {
    if (pin.length < 6) throw const FormatException('PIN too short');
    await store.update((record) => record.copyWith(enabled: true, pin: pin));
  }

  @override
  Future<bool> verify(String pin) async {
    final record = await store.read();
    return record.enabled && record.pin == pin;
  }

  @override
  Future<void> disable() =>
      store.update((record) => record.copyWith(enabled: false, pin: ''));

  @override
  Future<void> reset() =>
      store.update((record) => record.copyWith(enabled: false, pin: ''));
}

class FakePeerPins implements RemotePeerPins {
  final pins = <String, RemotePeerPinView>{};
  final adverts = <String, RemoteVerifiedAdvert>{};
  final seeded = <String>[];

  @override
  Future<void> seedFromEnrollment(
    String deviceId,
    String signingPublicKey,
    String platform,
  ) async {
    seeded.add(deviceId);
    pins[deviceId] = RemotePeerPinView(
      deviceId: deviceId,
      keyFingerprint: 'SHA256:$deviceId',
      platform: platform,
      confirmed: true,
      pinSeen: false,
    );
  }

  @override
  Future<RemotePeerPinView> observeDirectoryKey(
    String deviceId,
    String signingPublicKey,
    String platform,
  ) async => pins.putIfAbsent(
    deviceId,
    () => RemotePeerPinView(
      deviceId: deviceId,
      keyFingerprint: 'SHA256:$deviceId',
      platform: platform,
      confirmed: false,
      pinSeen: false,
    ),
  );

  @override
  Future<RemotePeerPinView?> lookup(String deviceId) async => pins[deviceId];

  @override
  Future<RemoteVerifiedAdvert?> acceptAdvert(
    String deviceId,
    Map<String, Object?> advert,
    String signature,
  ) async {
    if (signature != fakeAdvertSignature(advert)) return adverts[deviceId];
    final seq = advert['seq'] as int;
    final stored = adverts[deviceId];
    if (stored != null && stored.seq >= seq) return stored;
    return adverts[deviceId] = RemoteVerifiedAdvert(
      advert: advert,
      signature: signature,
      seq: seq,
    );
  }
}

String fakeAdvertSignature(Map<String, Object?> advert) {
  final keys = advert.keys.toList()..sort();
  return base64Url
      .encode(
        sha512
            .convert(
              utf8.encode(jsonEncode({for (final k in keys) k: advert[k]})),
            )
            .bytes,
      )
      .replaceAll('=', '');
}

class FakeSecuritySuite implements RemoteSecuritySuite {
  FakeSecuritySuite(this.context, this.pinStore) {
    linkSecurity = FakeLinkSecurity(this);
    pinAuthority = FakePinAuthority(pinStore);
  }

  final RemoteSecurityContext context;
  final FakePinStore pinStore;
  @override
  late final FakeLinkSecurity linkSecurity;
  @override
  late final FakePinAuthority pinAuthority;
  @override
  final FakePeerPins peerPins = FakePeerPins();
  final Map<String, String> peerNames = {};
  final acceptedGrants = <String>[];
  final signedAdverts = <Map<String, Object?>>[];
  bool closed = false;

  @override
  Future<({Map<String, Object?> advert, String signature})> signAdvert(
    Map<String, Object?> advert,
  ) async {
    if (context.identity() == null) {
      throw StateError('locked');
    }
    signedAdverts.add(advert);
    return (advert: advert, signature: fakeAdvertSignature(advert));
  }

  @override
  String? openSessionLabel({
    required Uint8List labelKey,
    required String deviceId,
    required String sessionId,
    required String labelCt,
  }) => null;

  @override
  Future<void> close() async {
    closed = true;
  }
}

/// Suites built per controller; PIN state shared per scope (pin.json).
class FakeSuiteFactory {
  final suites = <String, FakeSecuritySuite>{};

  /// One PIN record per device scope across every factory of the process.
  static final _memoryPins = <String, FakePinStore>{};

  static void reset() => _memoryPins.clear();

  Future<RemoteSecuritySuite> call(RemoteSecurityContext context) async {
    final directory = context.scopeDirectory;
    final store = directory != null
        ? FakePinStore.file(directory)
        : _memoryPins.putIfAbsent(
            '${context.scopeName}|${context.deviceId}',
            FakePinStore.memory,
          );
    final suite = FakeSecuritySuite(context, store);
    suites[context.deviceId] = suite;
    return suite;
  }
}

// ---------------------------------------------------------------------------
// Fake host

class FakeIdentity implements DeviceIdentity {
  FakeIdentity(this.deviceId);

  @override
  final String deviceId;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class FakeHost implements RemoteAccessHost {
  FakeHost({
    required this.deviceIdValue,
    this.accountIdValue = 'acc-1',
    this.serverSpaceIdValue = 'space-1',
    this.platform = 'linux',
    this.storage,
    Set<String>? capabilities,
    this.server,
  }) : serverCapabilities = capabilities ?? {RemoteAccessProtocol.capability};

  final String deviceIdValue;
  final String accountIdValue;
  final String serverSpaceIdValue;
  final FakeRemoteServer? server;
  @override
  final String platform;
  String? storage;
  @override
  Set<String> serverCapabilities;
  final changes = ChangeNotifier();
  bool locked = false;
  bool signedIn = true;
  final notices = <String>[];
  int refreshes = 0;
  Future<bool?> Function(RemoteAllowRequest request)? allow;
  Future<String?> Function(String? tabId, RemotePinRequest request)? pin;
  final allowRequests = <RemoteAllowRequest>[];
  String password = 'correct horse';

  void lock() {
    locked = true;
    changes.notifyListeners();
  }

  void unlock() {
    locked = false;
    changes.notifyListeners();
  }

  @override
  ApiClient? get api =>
      signedIn ? ApiClient(baseUrl: 'https://server.test') : null;

  @override
  String? get accountId => signedIn ? accountIdValue : null;

  @override
  String? get deviceId => signedIn ? deviceIdValue : null;

  @override
  String? get serverSpaceId => signedIn ? serverSpaceIdValue : null;

  @override
  /// Like AppController: the identity outlives the lock flag long enough
  /// for the locked advert to be signed.
  DeviceIdentity? get deviceIdentity =>
      signedIn ? realIdentity ?? FakeIdentity(deviceIdValue) : null;

  /// A real identity (C1 wiring tests); a stub otherwise.
  DeviceIdentity? realIdentity;

  @override
  bool get accountWorkspace => signedIn;

  @override
  Listenable get workspaceUnlocked => changes;

  @override
  bool get unlocked => signedIn && !locked;

  @override
  Future<String?> storagePath() async => storage;

  @override
  Future<List<Map<String, dynamic>>> accountDevices() async =>
      server?.accountDevices.values.toList() ?? const [];

  @override
  Future<bool> verifyAccountPasswordLocally(String value) async =>
      value == password;

  @override
  Future<Uint8List?> sessionLabelKey() async => null;

  /// Saved Host names by `address:port` (this device's Vault).
  final savedHosts = <String, String>{};

  @override
  String? savedHostLabel({
    required String address,
    int? port,
    String? protocol,
  }) => savedHosts['$address:$port'];

  final secrets = <String, String>{};

  @override
  Future<String?> readDeviceSecret(String name) async => secrets[name];

  @override
  Future<void> writeDeviceSecret(String name, String value) async =>
      secrets[name] = value;

  @override
  String defaultDeviceName() => 'Host $deviceIdValue';

  @override
  void showNotice(String text, {bool error = false}) => notices.add(text);

  @override
  Future<void> refreshSession() async => refreshes++;

  @override
  Future<String?> askRemotePin(String? tabId, RemotePinRequest request) =>
      pin?.call(tabId, request) ?? Future.value();

  @override
  Future<bool?> askRemoteAllow(RemoteAllowRequest request) async {
    allowRequests.add(request);
    final handler = allow;
    if (handler == null) return null;
    return handler(request);
  }
}

/// A target-side handler that accepts and echoes DATA.
class EchoHandler implements RemoteChannelHandler {
  EchoHandler(this.kind, {this.window = 65536});

  @override
  final String kind;
  final int window;
  final opens = <RemoteInboundOpen>[];
  final channels = <RemoteChannel>[];

  @override
  Future<RemoteChannelAcceptance> accept(RemoteInboundOpen open) async {
    if (open.serverTerminated && kind != RemoteChannelKind.egressTcp) {
      throw const RemoteAccessException(RemoteErrorCode.unsupportedKind);
    }
    opens.add(open);
    return RemoteChannelAcceptance(
      info: const {},
      window: window,
      run: (channel) async {
        channels.add(channel);
        await for (final chunk in channel.data) {
          await channel.send(chunk);
        }
      },
    );
  }
}

RemoteSecurityContext fakeSecurityContext({
  String deviceId = 'dev-a',
  String? directory,
}) => RemoteSecurityContext(
  scopeName: 'scope-$deviceId',
  scopeDirectory: directory,
  serverSpaceId: 'space-1',
  accountId: 'acc-1',
  deviceId: deviceId,
  platform: 'linux',
  identity: () => FakeIdentity(deviceId),
  readDeviceSecret: (_) async => null,
  writeDeviceSecret: (_, _) async {},
  revocationEpoch: () => 0,
  accountDevices: () async => const [],
);

String tempDirectory(String prefix) {
  final base = Platform.environment['TMPDIR'] ?? Directory.systemTemp.path;
  return Directory(base).createTempSync(prefix).path;
}
