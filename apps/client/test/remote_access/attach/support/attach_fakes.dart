// Test doubles for terminal attach (C4): in-memory channels with credit
// windows, a loopback "link" that routes OPENs to target handlers, and a fake
// attach host with scripted terminal sessions.
import 'dart:async';
import 'dart:collection';

import 'package:aterm_client/console/local_console_contract.dart';
import 'package:aterm_client/remote_access/attach/attach_host.dart';
import 'package:aterm_client/remote_access/attach/remote_tab_binding.dart';
import 'package:aterm_client/remote_access/contracts.dart';
import 'package:aterm_client/terminal/mirrored_terminal.dart';
import 'package:flutter/foundation.dart';

/// One end of an in-memory channel. Sends wait for the peer's credit (the
/// window the peer gave), and credit comes back only for chunks the peer's
/// data listener received (a paused subscription stops it), as in the mux.
/// Without a peer, [credit] is granted by the test ([grant]).
class TestChannel implements RemoteChannel {
  TestChannel({
    this.id = 1,
    this.kind = RemoteChannelKind.attachTerminal,
    Map<String, Object?> info = const {},
    int? credit,
  }) : _info = info,
       _credit = credit {
    _data = StreamController<Uint8List>(
      sync: true,
      onListen: _drainHeld,
      onResume: _drainHeld,
    );
  }

  /// A requester end and a target end.
  static ({TestChannel requester, TestChannel target}) pair({
    required String kind,
    required Map<String, Object?> open,
    required Map<String, Object?> accept,
    int id = 1,
  }) {
    final requesterWindow = open['window'] as int? ?? 262144;
    final targetWindow = accept['window'] as int? ?? 262144;
    final requester = TestChannel(
      id: id,
      kind: kind,
      info: accept,
      credit: targetWindow,
    );
    final target = TestChannel(
      id: id,
      kind: kind,
      info: open,
      credit: requesterWindow,
    );
    requester._peer = target;
    target._peer = requester;
    return (requester: requester, target: target);
  }

  @override
  final int id;
  @override
  final String kind;
  final Map<String, Object?> _info;
  TestChannel? _peer;
  int? _credit;
  late final StreamController<Uint8List> _data;
  final _control = StreamController<Map<String, Object?>>.broadcast(sync: true);
  final _done = Completer<String>();
  final Queue<Uint8List> _held = Queue();
  final List<Completer<void>> _waiters = [];
  Future<void> _sendChain = Future.value();

  /// Everything this end sent, in order: DATA as Uint8List, CTRL as Map.
  final sent = <Object>[];
  String? closeReason;

  @override
  Map<String, Object?> get info => _info;

  List<Map<String, Object?>> get sentControls =>
      sent.whereType<Map<String, Object?>>().toList();

  List<int> get sentBytes => [
    for (final item in sent)
      if (item is Uint8List) ...item,
  ];

  int get credit => _credit ?? 0;

  void grant(int bytes) {
    _credit = (_credit ?? 0) + bytes;
    final waiters = List.of(_waiters);
    _waiters.clear();
    for (final waiter in waiters) {
      if (!waiter.isCompleted) waiter.complete();
    }
  }

  @override
  Stream<Uint8List> get data => _data.stream;

  @override
  Stream<Map<String, Object?>> get control => _control.stream;

  @override
  Future<String> get done => _done.future;

  @override
  bool get isClosed => _done.isCompleted;

  @override
  Future<void> send(Uint8List bytes) {
    if (isClosed) return Future.error(StateError('closed'));
    final copy = Uint8List.fromList(bytes);
    final result = _sendChain.then((_) async {
      for (var offset = 0; offset < copy.length; offset += 32768) {
        final end = offset + 32768 < copy.length ? offset + 32768 : copy.length;
        final piece = Uint8List.sublistView(copy, offset, end);
        while (_credit != null && _credit! < piece.length) {
          if (isClosed) throw StateError('closed');
          final waiter = Completer<void>();
          _waiters.add(waiter);
          await waiter.future;
        }
        if (isClosed) throw StateError('closed');
        if (_credit != null) _credit = _credit! - piece.length;
        sent.add(Uint8List.fromList(piece));
        _peer?._receive(Uint8List.fromList(piece));
      }
    });
    _sendChain = result.catchError((Object _) {});
    return result;
  }

  /// Delivers [bytes] as if the other side sent them (no peer).
  void receive(List<int> bytes) => _receive(Uint8List.fromList(bytes));

  /// Delivers a CTRL message as if the other side sent it.
  void receiveControl(Map<String, Object?> message) {
    if (!_control.isClosed) _control.add(message);
  }

  void _receive(Uint8List bytes) {
    if (_data.isClosed) return;
    _held.addLast(bytes);
    _drainHeld();
  }

  void _drainHeld() {
    while (_held.isNotEmpty &&
        _data.hasListener &&
        !_data.isPaused &&
        !_data.isClosed) {
      final chunk = _held.removeFirst();
      _data.add(chunk);
      _peer?.grant(chunk.length);
    }
  }

  @override
  Future<void> sendControl(Map<String, Object?> message) async {
    if (isClosed) throw StateError('closed');
    sent.add(Map.of(message));
    _peer?.receiveControl(message);
  }

  @override
  Future<void> close([String reason = 'closed']) async {
    _finish(reason);
    _peer?._finish(reason);
  }

  /// Ends this side as if the link dropped.
  void drop([String reason = RemoteErrorCode.linkClosed]) {
    _finish(reason);
    _peer?._finish(reason);
  }

  void _finish(String reason) {
    if (_done.isCompleted) return;
    closeReason = reason;
    _done.complete(reason);
    for (final waiter in _waiters) {
      if (!waiter.isCompleted) waiter.complete();
    }
    _waiters.clear();
    scheduleMicrotask(() {
      if (!_data.isClosed) unawaited(_data.close());
      if (!_control.isClosed) unawaited(_control.close());
    });
  }
}

RemoteInboundOpen inboundOpen(
  Map<String, Object?> params, {
  String requester = 'dev-b',
  RemoteRequesterTier tier = RemoteRequesterTier.strong,
  bool serverTerminated = false,
  String platform = 'linux',
}) => RemoteInboundOpen(
  linkId: 'link-1',
  grantId: 'grant-1',
  requesterDeviceId: requester,
  requesterPlatform: platform,
  tier: tier,
  serverTerminated: serverTerminated,
  params: params,
);

/// Opens [open] on [handler] as [requester] and returns the requester end;
/// the handler's run drives the target end. REJECT surfaces as the
/// handler's RemoteAccessException.
Future<RemoteChannel> loopOpen(
  RemoteChannelHandler handler,
  Map<String, Object?> open, {
  String requester = 'dev-b',
  RemoteRequesterTier tier = RemoteRequesterTier.strong,
  void Function(TestChannel target)? onTarget,
}) async {
  final acceptance = await handler.accept(
    inboundOpen(open, requester: requester, tier: tier),
  );
  final ends = TestChannel.pair(
    kind: open['kind'] as String,
    open: open,
    accept: {...acceptance.info, 'window': acceptance.window},
  );
  onTarget?.call(ends.target);
  unawaited(() async {
    try {
      await acceptance.run(ends.target);
    } catch (_) {}
    if (!ends.target.isClosed) await ends.target.close();
  }());
  return ends.requester;
}

/// A raw byte ring standing in for a serial console.
class FakeRawConsole implements LocalConsoleRawBytes {
  final ring = LocalConsoleRawRing();
  final written = <int>[];

  void emit(List<int> bytes) => ring.add(bytes);

  @override
  Stream<Uint8List> get rawOutput => ring.stream;

  @override
  int get rawSequence => ring.sequence;

  @override
  ({Uint8List bytes, int sequence}) rawHistory() => ring.history();

  @override
  void inputBytes(Uint8List bytes) => written.addAll(bytes);
}

class FakeSession implements RemoteAttachableTerminal {
  FakeSession(
    this.sessionId, {
    this.protocol = RemoteSessionProtocol.ssh,
    this.raw,
    this.attachable = true,
    this.visible = false,
  });

  @override
  final String sessionId;
  @override
  final RemoteSessionProtocol protocol;
  @override
  final MirroredTerminal terminal = MirroredTerminal(maxLines: 1000);
  @override
  LocalConsoleRawBytes? raw;
  @override
  bool attachable;
  @override
  bool visible;
  final exit = Completer<int>();
  final inputs = <String>[];
  final inputBytesSeen = <int>[];
  final resizes = <(int, int)>[];
  bool closed = false;

  String get typed => inputs.join();

  @override
  Future<int>? get exited => exit.future;

  @override
  void input(String text) => inputs.add(text);

  @override
  void inputBytes(Uint8List bytes) {
    inputBytesSeen.addAll(bytes);
    raw?.inputBytes(bytes);
  }

  @override
  void resize(int columns, int rows) {
    resizes.add((columns, rows));
    terminal.resize(columns, rows);
  }

  /// Sizes a viewer applied after taking the size (A's tab followed them).
  final followed = <(int, int)>[];
  bool followingViewer = false;

  @override
  void followViewer(int columns, int rows) {
    followingViewer = true;
    followed.add((columns, rows));
    terminal.resize(columns, rows);
  }

  @override
  void endFollowViewer() => followingViewer = false;
}

class FakeAttachHost extends ChangeNotifier implements RemoteAttachHost {
  final sessions = <String, FakeSession>{};
  final closedSessions = <String>[];
  final spawnRequests = <RemoteSpawnRequest>[];
  List<RemoteSerialPort> ports = [];
  Set<String> usablePorts = {};
  @override
  bool shellSupported = true;
  @override
  bool serialSupported = true;
  @override
  String? focusedSessionId;
  Object? spawnError;
  int _next = 0;

  FakeSession add(FakeSession session) {
    sessions[session.sessionId] = session;
    notifyListeners();
    return session;
  }

  void changed() => notifyListeners();

  @override
  RemoteAttachableTerminal? terminal(String sessionId) => sessions[sessionId];

  @override
  Future<List<RemoteSerialPort>> serialPorts() async => List.of(ports);

  @override
  Future<bool> serialDeviceUsable(String path) async =>
      usablePorts.contains(path);

  @override
  Future<String> openSpawnedConsole(RemoteSpawnRequest request) async {
    spawnRequests.add(request);
    final error = spawnError;
    if (error != null) throw error;
    final id = 'spawned-${_next++}';
    add(
      FakeSession(
        id,
        protocol: request.serialPort == null
            ? RemoteSessionProtocol.console
            : RemoteSessionProtocol.serial,
        raw: request.serialPort == null ? null : FakeRawConsole(),
      ),
    );
    return id;
  }

  @override
  Future<void> closeSession(String sessionId) async {
    final session = sessions.remove(sessionId);
    if (session == null) return;
    session.closed = true;
    closedSessions.add(sessionId);
    await session.terminal.closeMirror();
    notifyListeners();
  }
}

/// What a requester end received: DATA bytes and CTRL messages in order.
class Received {
  Received(RemoteChannel channel) {
    _data = channel.data.listen((bytes) {
      events.add(Uint8List.fromList(bytes));
    });
    _control = channel.control.listen((message) => events.add(message));
  }

  final events = <Object>[];
  late final StreamSubscription<Uint8List> _data;
  late final StreamSubscription<Map<String, Object?>> _control;

  List<int> get bytes => [
    for (final event in events)
      if (event is Uint8List) ...event,
  ];

  List<Map<String, Object?>> get controls =>
      events.whereType<Map<String, Object?>>().toList();

  /// Bytes received before CTRL `live`.
  List<int> get history {
    final out = <int>[];
    for (final event in events) {
      if (event is Map && event['t'] == 'live') break;
      if (event is Uint8List) out.addAll(event);
    }
    return out;
  }

  void pause() => _data.pause();
  void resume() => _data.resume();

  Future<void> cancel() async {
    await _data.cancel();
    await _control.cancel();
  }
}

RemoteSerialPort port(
  String path, {
  bool available = true,
  bool busy = false,
}) => RemoteSerialPort(path, path, available: available, busy: busy);
