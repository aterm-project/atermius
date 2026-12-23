// The guest's side of joining a directly connected terminal. It offers what a
// Server Sync window's attachment offers, so the tab, the participants control
// and the size rules treat both alike.
import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';

import '../ssh/cloud_ssh.dart';
import 'terminal_collaboration_crypto.dart';
import 'terminal_collaboration_websocket.dart';
import 'terminal_join_api.dart';
import 'terminal_join_host.dart';
import 'terminal_join_socket.dart';

const _inputBytes = 8 * 1024;
const _maxQueuedInputBytes = 1024 * 1024;

/// The server's one second buckets: stay below them across their edges.
const _inputBytesPerSecond = 60 * 1024;
const _inputFramesPerSecond = 120;

class _Control {
  _Control(this.context, this.secret, this.socket);

  final TerminalControlContext context;
  final Uint8List secret;
  final TerminalJoinSocket socket;
  int sequence = 0;
  bool ready = false;
}

class TerminalJoinAttachment implements CloudSshAttachment {
  TerminalJoinAttachment._(
    this._join,
    this._sessionId,
    this.columns,
    this.rows,
    this._onResize,
    this._channelFactory,
  );

  /// Takes an approved request: checks the starter's device against the
  /// Vault's signed history, opens the keybox and starts watching.
  static Future<TerminalJoinAttachment> attach({
    required TerminalJoinContext join,
    required String sessionId,
    required int columns,
    required int rows,
    required void Function(int columns, int rows) onResize,
    TerminalJoinChannelFactory? channelFactory,
  }) async {
    final response = await join.api.terminalCollaborationTicket(
      vaultId: join.vaultId,
      sessionId: sessionId,
    );
    final ticket = response['ticket'], path = response['connect_path'];
    final raw = response['keybox'];
    if (ticket is! String || path is! String || raw is! Map) {
      throw const FormatException('Invalid terminal collaboration ticket.');
    }
    final keybox = Map<String, dynamic>.from(raw);
    final hostUser = keybox['host_user_id'], device = keybox['host_device_id'];
    if (hostUser is! String || device is! String) {
      throw const FormatException('Terminal collaboration keybox is invalid.');
    }
    final host = await join.trust(hostUser, device);
    final context = TerminalCollaborationContext(
      sessionId: sessionId,
      vaultId: join.vaultId,
      membershipVersion: join.membershipVersion,
      hostUserId: hostUser,
      hostDeviceId: device,
      observerUserId: join.accountId,
      observerDeviceId: join.identity.deviceId,
    );
    final crypto = TerminalCollaborationCrypto(join.crypto.sodium);
    final secret = crypto.openKeybox(
      keybox: keybox,
      observerIdentity: join.identity,
      hostSigningPublicKey: host.signingKey,
      expectedContext: context,
      now: clock.now().toUtc(),
    );
    final attachment = TerminalJoinAttachment._(
      join,
      sessionId,
      columns,
      rows,
      onResize,
      channelFactory,
    );
    attachment
      .._context = context
      .._secret = secret
      .._hostSigningKey = host.signingKey
      .._expiresAt = DateTime.parse(keybox['expires_at'] as String);
    final uri = join.api.terminalCollaborationWebSocketUri(path);
    final channel =
        channelFactory?.call(uri) ?? openTerminalJoinChannel(join.api, uri);
    final socket = attachment._socket = TerminalJoinSocket(
      channel: channel,
      sessionId: sessionId,
      role: 'observer',
      bufferedAmount: () =>
          terminalCollaborationWebSocketBufferedAmount(channel),
      uplinkWaitTimeout: const Duration(seconds: 3),
      onMessage: attachment._receive,
      onDone: () => unawaited(attachment.close()),
    );
    try {
      await socket.authenticate(ticket);
    } catch (_) {
      await attachment.close();
      rethrow;
    }
    return attachment;
  }

  final TerminalJoinContext _join;
  final String _sessionId;
  final void Function(int, int) _onResize;
  final TerminalJoinChannelFactory? _channelFactory;
  late final TerminalCollaborationContext _context;
  late final Uint8List _secret;
  late final Uint8List _hostSigningKey;
  late final DateTime _expiresAt;
  late final TerminalJoinSocket _socket;
  late final TerminalCollaborationCrypto _crypto = TerminalCollaborationCrypto(
    _join.crypto.sodium,
  );
  final _output = StreamController<String>();
  final _done = Completer<void>();
  final Map<String, int> _sequence = {};
  CloudSshRoster? _server;
  _Control? _control;
  String? _leaseId;
  Future<void> _inputQueue = Future<void>.value();
  int _queuedInput = 0;
  final List<(DateTime, int)> _sent = [];
  bool _closed = false;

  @override
  final roster = ValueNotifier<CloudSshRoster?>(null);
  @override
  bool removed = false;
  @override
  bool remoteEnded = false;
  @override
  int columns;
  @override
  int rows;
  @override
  bool get collaboration => true;
  @override
  Stream<String> get output => _output.stream;
  @override
  Future<void> get done => _done.future;

  bool get _typing => _control?.ready == true;

  Future<void> _receive(Map<String, dynamic> message) async {
    if (_closed) return;
    switch (message['type']) {
      case 'frame':
        await _frame(Map<String, dynamic>.from(message['frame'] as Map));
      case 'roster':
        _readRoster(message);
      case 'controller_lease_granted':
        // Its own turn: output must not wait for the input socket.
        unawaited(_takeControl(message));
      case 'controller_lease_ended':
        if (message['lease_id'] == _leaseId) await _dropControl();
    }
  }

  Future<void> _frame(Map<String, dynamic> frame) async {
    final kind = frame['kind'], sequence = frame['sequence'];
    if ((kind != 'output' && kind != 'resize') || sequence is! int) {
      throw const FormatException('Invalid terminal collaboration frame.');
    }
    final previous = _sequence[kind];
    if (previous != null && sequence != previous + 1) {
      throw const FormatException('A terminal frame was replayed or dropped.');
    }
    final clear = await _crypto.decryptFrame(
      sessionSecret: _secret,
      hostSigningPublicKey: _hostSigningKey,
      expectedContext: _context,
      frame: frame,
      expectedSequence: sequence,
      expectedKind: kind as String,
    );
    _sequence[kind] = sequence;
    if (_closed) return;
    if (kind == 'output') {
      _output.add(utf8.decode(clear, allowMalformed: true));
    } else {
      final size = TerminalCollaborationCrypto.decodeResize(clear);
      columns = size['cols']!;
      rows = size['rows']!;
      _onResize(columns, rows);
    }
  }

  void _readRoster(Map<String, dynamic> message) {
    final people = <CloudSshParticipant>[];
    var controller = '', starter = '';
    for (final item in (message['participants'] as List).whereType<Map>()) {
      final user = item['user_id'];
      if (user is! String) continue;
      final isStarter = item['role'] == 'starter';
      if (isStarter) starter = user;
      if (item['controller'] == true) controller = user;
      people.add(
        CloudSshParticipant(
          userId: user,
          username: item['username'] is String
              ? item['username'] as String
              : '',
          starter: isStarter,
          canControl: item['can_write'] == true,
        ),
      );
    }
    _server = CloudSshRoster(
      controller: controller.isEmpty ? starter : controller,
      you: _join.accountId,
      participants: people,
    );
    _publish();
  }

  /// This device has the keyboard only once its input socket is open.
  void _publish() {
    final server = _server;
    if (server == null || _closed) return;
    final starter =
        server.participants
            .where((person) => person.starter)
            .firstOrNull
            ?.userId ??
        '';
    roster.value = CloudSshRoster(
      controller: _typing
          ? server.you
          : server.controller == server.you
          ? starter
          : server.controller,
      you: server.you,
      participants: server.participants,
    );
  }

  Future<void> _takeControl(Map<String, dynamic> message) async {
    final leaseId = message['lease_id'], epoch = message['control_epoch'];
    if (leaseId is! String || epoch is! int || leaseId == _leaseId) return;
    await _dropControl();
    _leaseId = leaseId;
    _Control? control;
    try {
      final response = await _join.api.terminalControllerTicket(
        vaultId: _join.vaultId,
        sessionId: _sessionId,
      );
      if (_closed || _leaseId != leaseId) return;
      final context = TerminalControlContext(
        sessionId: _sessionId,
        vaultId: _context.vaultId,
        membershipVersion: _context.membershipVersion,
        hostUserId: _context.hostUserId,
        hostDeviceId: _context.hostDeviceId,
        controllerUserId: _join.accountId,
        controllerDeviceId: _join.identity.deviceId,
        leaseId: leaseId,
        controlEpoch: epoch,
      );
      final left = _expiresAt.difference(clock.now().toUtc());
      final secret = _crypto.openControlKeybox(
        keybox: Map<String, dynamic>.from(response['control_keybox'] as Map),
        controllerIdentity: _join.identity,
        hostSigningPublicKey: _hostSigningKey,
        expectedContext: context,
        now: clock.now().toUtc(),
        maxLifetime: left + const Duration(seconds: 1),
      );
      final uri = _join.api.terminalCollaborationWebSocketUri(
        response['connect_path'] as String,
      );
      final channel =
          _channelFactory?.call(uri) ?? openTerminalJoinChannel(_join.api, uri);
      late final _Control opened;
      final socket = TerminalJoinSocket(
        channel: channel,
        sessionId: _sessionId,
        role: 'controller',
        expectedLeaseId: leaseId,
        expectedControlEpoch: epoch,
        bufferedAmount: () =>
            terminalCollaborationWebSocketBufferedAmount(channel),
        uplinkWaitTimeout: const Duration(seconds: 3),
        onMessage: (_) async {},
        onDone: () {
          if (identical(_control, opened)) unawaited(_dropControl());
        },
      );
      control = opened = _Control(context, secret, socket);
      _control = opened;
      await socket.authenticate(response['ticket'] as String);
      if (!identical(_control, opened)) return;
      opened.ready = true;
      _publish();
    } catch (_) {
      if (control != null && identical(_control, control)) {
        await _dropControl();
      }
    }
  }

  Future<void> _dropControl() async {
    final control = _control;
    _control = null;
    _leaseId = null;
    if (control == null) return;
    control.secret.fillRange(0, control.secret.length, 0);
    _publish();
    await control.socket.close();
  }

  /// A guest never answers terminal queries, and types only with the keyboard.
  @override
  void input(String text, {bool automatic = false}) {
    if (automatic || text.isEmpty) return;
    _enqueue(utf8.encode(text));
  }

  /// The size of this view while it has the keyboard; the starter's terminal
  /// takes it and sends it back to everybody.
  @override
  void resize(int width, int height) {
    width = width.clamp(1, 500);
    height = height.clamp(1, 300);
    if (!_typing || (width == columns && height == rows)) return;
    columns = width;
    rows = height;
    _enqueue(utf8.encode(terminalJoinSizeInput(width, height)));
  }

  void _enqueue(Uint8List bytes) {
    final control = _control;
    if (_closed ||
        control == null ||
        !control.ready ||
        bytes.length > _maxQueuedInputBytes - _queuedInput) {
      return;
    }
    _queuedInput += bytes.length;
    _inputQueue = _inputQueue
        .then((_) async {
          for (var start = 0; start < bytes.length;) {
            var end = start + _inputBytes;
            if (end >= bytes.length) {
              end = bytes.length;
            } else {
              while (bytes[end] & 0xc0 == 0x80) {
                end--;
              }
            }
            await _sendInput(control, bytes.sublist(start, end));
            start = end;
          }
        })
        .catchError((Object _) {
          if (identical(_control, control)) unawaited(_dropControl());
        })
        .whenComplete(() {
          _queuedInput -= bytes.length;
          bytes.fillRange(0, bytes.length, 0);
        });
  }

  Future<void> _sendInput(_Control control, Uint8List bytes) async {
    while (true) {
      if (!identical(_control, control)) return;
      final since = clock.now().subtract(const Duration(seconds: 1));
      _sent.removeWhere((frame) => !frame.$1.isAfter(since));
      final total = _sent.fold(0, (sum, frame) => sum + frame.$2);
      if (_sent.length < _inputFramesPerSecond &&
          total + bytes.length + 16 <= _inputBytesPerSecond) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    final sequence = control.sequence + 1;
    final frame = await _crypto.encryptInputFrame(
      controlSecret: control.secret,
      controllerIdentity: _join.identity,
      context: control.context,
      sequence: sequence,
      plaintext: bytes,
    );
    if (!identical(_control, control)) return;
    await control.socket.send(jsonEncode({'type': 'input', 'frame': frame}));
    control.sequence = sequence;
    _sent.add((clock.now(), bytes.length + 16));
  }

  @override
  void requestControl() {
    if (_closed) return;
    unawaited(
      TerminalJoinApi(
        _join.api,
        _join.vaultId,
      ).requestControl(_sessionId).then((_) {}, onError: (Object _) {}),
    );
  }

  @override
  void releaseControl() => unawaited(_dropControl());

  // Only the starter decides and removes.
  @override
  void decide(String requestId, {required bool allow}) {}
  @override
  void takeControl() {}
  @override
  bool canRemove(String userId) => false;
  @override
  void removeGuest(String userId) {}

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    removed = _socket.closeReason == 'REMOVED';
    remoteEnded = _socket.closeReason == 'SESSION_ENDED';
    await _dropControl();
    await _socket.close();
    _secret.fillRange(0, _secret.length, 0);
    unawaited(_output.close());
    if (!_done.isCompleted) _done.complete();
  }
}
