// Target side of `attach.terminal` (protocol §14.2, design §7.8, §8.3,
// §8.4): history then live output through TerminalAttachFeed (subscribe
// first, then snapshot: no gap, no duplicate), at most 4 viewers per session,
// duplicate-attach replacement, the controller lease with takeover, the
// resize policy (A's visible tab is authoritative unless the controller took
// the size), input caps and a 512 KiB
// per-viewer backlog (SLOW_CONSUMER). Detaching, a lost link, revocation or
// Remote Access off only end the channel: the session on A is never closed
// here. Spawned sessions (spawn.console) are kept 30 min while detached.
import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';

import '../../terminal/terminal_attach_feed.dart';
import '../contracts.dart';
import 'attach_host.dart';
import 'control_lease.dart';
import 'session_reporter.dart';

/// Close codes of an attach channel (protocol §13).
abstract final class RemoteAttachCloseCode {
  static const closed = 'closed';
  static const replaced = 'replaced';
  static const ended = 'ended';
  static const detached = 'detached';
}

/// Validated `columns` / `rows` (protocol §14.2: 1–500 and 1–300).
({int columns, int rows})? remoteTerminalSize(Object? columns, Object? rows) {
  if (columns is! int || rows is! int) return null;
  if (columns < 1 || columns > 500 || rows < 1 || rows > 300) return null;
  return (columns: columns, rows: rows);
}

/// More CTRL traffic on one attach channel than attach itself has: the
/// connect state and prompts of a `spawn.session` (design §7.7a). The
/// viewer starts it once its channel runs, hands it every CTRL message it
/// does not handle itself, and stops it when the channel ends.
abstract interface class RemoteAttachExtension {
  /// The channel runs; [send] sends a CTRL message on it (dropped once the
  /// channel is closed).
  void start(void Function(Map<String, Object?> message) send);

  /// A CTRL message from the requester that attach does not handle.
  void onControl(Map<String, Object?> message);

  /// The viewer is gone (closed, replaced, the link ended).
  void stop();
}

/// Every terminal viewer of this target instance, the leases of their
/// sessions and the sessions remote requesters spawned. Notifies when viewer
/// counts, controllers or spawned sessions change (the session reporter
/// listens).
class RemoteTerminalAttachments extends ChangeNotifier
    implements RemoteAttachmentCounts {
  RemoteTerminalAttachments({
    required this.host,
    this.maxViewers = 4,
    this.maxPreviews = 8,
    this.maxSpawned = 8,
    this.spawnTtl = const Duration(minutes: 30),
    this.backlogBytes = 512 * 1024,
    this.inputCaps = TerminalInputCaps.remote,
    this.inputWindow = 64 * 1024,
    this.endFlushTimeout = const Duration(seconds: 5),
    this.runTimeout = const Duration(seconds: 30),
  }) {
    host.addListener(_onHostChanged);
  }

  final RemoteAttachHost host;
  final int maxViewers;

  /// Preview viewers (design §7.8a) per session, besides [maxViewers].
  final int maxPreviews;
  final int maxSpawned;
  final Duration spawnTtl;
  final int backlogBytes;
  final TerminalInputCaps inputCaps;

  /// Receive window for viewer input (ACCEPT `window`).
  final int inputWindow;
  final Duration endFlushTimeout;

  /// An accepted channel whose run never started (the link closed while
  /// the dispatcher decided) is let go after this.
  final Duration runTimeout;

  final Map<String, List<_Viewer>> _viewers = {};
  final Map<String, RemoteControlLease> _leases = {};
  final Map<String, _Spawned> _spawned = {};

  /// The viewer whose size a session has: it holds the lease and took the
  /// size (`resize` with `take`). Without one, A's shown tab decides.
  final Map<String, _Viewer> _sizeTakers = {};
  bool _disposed = false;

  /// Viewers of [sessionId], previews (thumbnails, design §7.8a) left out:
  /// they are neither reported nor shown as watching.
  @override
  int viewerCount(String sessionId) =>
      _viewers[sessionId]?.where((viewer) => !viewer.preview).length ?? 0;

  int _previewCount(String sessionId) =>
      _viewers[sessionId]?.where((viewer) => viewer.preview).length ?? 0;

  /// Whether a viewer has taken [sessionId]'s size.
  @visibleForTesting
  bool sizeTaken(String sessionId) => _sizeTakers.containsKey(sessionId);

  /// A's user took [sessionId]'s size back (typed in its tab, or chose Fit
  /// to this window there). The viewer that had it follows A's size again,
  /// until it takes the size once more.
  void localTookSize(String sessionId) => _sizeTakers.remove(sessionId);

  /// [viewer] no longer decides the size (it lost the lease or left).
  void _dropSizeTaker(_Viewer viewer) {
    final sessionId = viewer.session.sessionId;
    if (!identical(_sizeTakers[sessionId], viewer)) return;
    _sizeTakers.remove(sessionId);
    viewer.session.endFollowViewer();
  }

  /// The devices attached to [sessionId] now.
  Set<String> viewerDevices(String sessionId) => {
    for (final viewer in _viewers[sessionId] ?? const <_Viewer>[])
      if (!viewer.preview) viewer.requesterDeviceId,
  };

  @override
  bool remoteController(String sessionId) => _leases[sessionId]?.held ?? false;

  /// The requester device that spawned [sessionId], while it is still a
  /// spawned session (not focused by A's user, Remote Access on).
  @override
  String? spawnedBy(String sessionId) => _spawned[sessionId]?.spawnedBy;

  int get spawnedCount => _spawned.length;
  Iterable<String> get spawnedSessionIds => _spawned.keys;

  /// Whether [sessionId]'s spawn TTL is running (no viewer attached).
  @visibleForTesting
  bool spawnDetached(String sessionId) => _spawned[sessionId]?.ttl != null;

  RemoteControlLease _lease(String sessionId) =>
      _leases.putIfAbsent(sessionId, RemoteControlLease.new);

  /// Prepares one viewer for an OPEN that passed the handler's checks:
  /// replaces an older viewer of the same requester device, enforces the
  /// viewer cap, subscribes, snapshots and decides the lease. The returned
  /// acceptance streams history, then CTRL `live`, then live output.
  RemoteChannelAcceptance attach({
    required RemoteInboundOpen open,
    required RemoteAttachableTerminal session,
    required bool control,
    required bool raw,
    ({int columns, int rows})? size,
    Map<String, Object?> extraInfo = const {},
    RemoteAttachExtension? extension,
  }) {
    if (_disposed) {
      throw const RemoteAccessException(RemoteErrorCode.remoteAccessOff);
    }
    final sessionId = session.sessionId;
    final preview = open.tier == RemoteRequesterTier.preview;
    // A newer channel from the same device replaces the older (§8.4); a
    // preview only replaces a preview of the same link (one window's
    // chooser), so a thumbnail never ends a tab or another window's
    // thumbnail.
    for (final older in List.of(_viewers[sessionId] ?? const <_Viewer>[])) {
      if (older.requesterDeviceId == open.requesterDeviceId &&
          older.preview == preview &&
          (!preview || older.linkId == open.linkId)) {
        older.close(RemoteAttachCloseCode.replaced);
      }
    }
    if (preview
        ? _previewCount(sessionId) >= maxPreviews
        : viewerCount(sessionId) >= maxViewers) {
      throw const RemoteAccessException(RemoteErrorCode.channelLimit);
    }
    final viewer = _Viewer(
      this,
      session,
      requesterDeviceId: open.requesterDeviceId,
      linkId: open.linkId,
      tier: open.tier,
      raw: raw,
      extension: extension,
    );
    final lease = _lease(sessionId);
    var granted = false;
    if (control && open.tier == RemoteRequesterTier.strong) {
      // OPEN in control mode never takes over: that needs an explicit
      // CTRL request after the user confirmed it on C.
      granted = lease.request(viewer, takeover: false).granted;
    }
    if (granted && size != null && !session.visible) {
      session.resize(size.columns, size.rows);
    }
    viewer.subscribe();
    _viewers.putIfAbsent(sessionId, () => []).add(viewer);
    if (!preview) _spawned[sessionId]?.attached();
    if (granted) viewer._broadcastHolder(except: viewer);
    final terminal = session.terminal;
    viewer._sentSize = (columns: terminal.viewWidth, rows: terminal.viewHeight);
    viewer._startRunGuard();
    _notify();
    return RemoteChannelAcceptance(
      info: {
        ...extraInfo,
        'columns': terminal.viewWidth,
        'rows': terminal.viewHeight,
        'history_bytes': viewer._history.length,
        'sequence': viewer._snapshotSequence,
        'controller': lease.holderFor(viewer, localVisible: session.visible),
        'protocol': session.protocol.name,
      },
      window: inputWindow,
      run: viewer.run,
    );
  }

  /// Marks [sessionId] as spawned by [spawnedBy] (spawn.console). Its
  /// detached clock runs until a viewer attaches.
  void registerSpawned(String sessionId, String spawnedBy) {
    _spawned.remove(sessionId)?.cancel();
    final spawned = _Spawned(this, sessionId, spawnedBy);
    _spawned[sessionId] = spawned;
    if (viewerCount(sessionId) == 0) spawned.detached();
    _notify();
  }

  /// session.end: forgets the spawned session and closes it on this device.
  Future<void> endSpawned(String sessionId) async {
    _spawned.remove(sessionId)?.cancel();
    _notify();
    await host.closeSession(sessionId);
  }

  /// A spawned session becomes an ordinary local tab: A's user focused it,
  /// or Remote Access was turned off (design I17, §7.3).
  void convertSpawned(String sessionId) {
    final spawned = _spawned.remove(sessionId);
    if (spawned == null) return;
    spawned.cancel();
    _notify();
  }

  void convertAllSpawned() {
    if (_spawned.isEmpty) return;
    for (final spawned in _spawned.values) {
      spawned.cancel();
    }
    _spawned.clear();
    _notify();
  }

  /// A's tab of [sessionId] was resized (AppController.resizeTerminalFor):
  /// tells every viewer the authoritative size.
  void sessionResized(String sessionId, int columns, int rows) {
    for (final viewer in List.of(_viewers[sessionId] ?? const <_Viewer>[])) {
      viewer._sendSize(columns, rows);
    }
  }

  /// Ends every viewer channel (never a session). Used on dispose.
  void closeAll([String code = RemoteAttachCloseCode.closed]) {
    for (final viewers in _viewers.values.toList()) {
      for (final viewer in List.of(viewers)) {
        viewer.close(code);
      }
    }
  }

  void _onHostChanged() {
    if (_disposed || (_viewers.isEmpty && _spawned.isEmpty)) return;
    // A dropped SSH/Telnet transport keeps its tab and mirror open. Plain
    // attachments would otherwise look live indefinitely. A spawn.session
    // viewer has its own state and retry messages and must stay attached.
    for (final entry in _viewers.entries.toList()) {
      final session = host.terminal(entry.key);
      if (session == null ||
          session.attachable ||
          (session.protocol != RemoteSessionProtocol.ssh &&
              session.protocol != RemoteSessionProtocol.telnet)) {
        continue;
      }
      for (final viewer in entry.value.toList()) {
        if (viewer.extension == null) {
          viewer.close(RemoteErrorCode.sessionNotAttachable);
        }
      }
    }
    if (_spawned.isEmpty) return;
    final focused = host.focusedSessionId;
    var changed = false;
    for (final id in _spawned.keys.toList()) {
      if (host.terminal(id) == null) {
        // A's user (or anything else) closed the tab.
        _spawned.remove(id)?.cancel();
        changed = true;
      } else if (id == focused) {
        _spawned.remove(id)?.cancel();
        changed = true;
      }
    }
    if (changed) _notify();
  }

  void _viewerGone(_Viewer viewer) {
    final sessionId = viewer.session.sessionId;
    _dropSizeTaker(viewer);
    final viewers = _viewers[sessionId];
    viewers?.remove(viewer);
    if (viewers != null && viewers.isEmpty) _viewers.remove(sessionId);
    final lease = _leases[sessionId];
    if (lease != null && lease.release(viewer)) {
      for (final other in List.of(_viewers[sessionId] ?? const <_Viewer>[])) {
        other._sendHolder(state: 'none');
      }
    }
    if (lease != null && !lease.held && !_viewers.containsKey(sessionId)) {
      _leases.remove(sessionId);
    }
    // A preview never held the spawned session's clock (design §7.8a).
    if (!viewer.preview && viewerCount(sessionId) == 0) {
      _spawned[sessionId]?.detached();
    }
    _notify();
  }

  void _spawnExpired(_Spawned spawned) {
    if (!identical(_spawned[spawned.sessionId], spawned)) return;
    _spawned.remove(spawned.sessionId);
    _notify();
    unawaited(host.closeSession(spawned.sessionId).catchError((Object _) {}));
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    host.removeListener(_onHostChanged);
    closeAll();
    for (final spawned in _spawned.values) {
      spawned.cancel();
    }
    _spawned.clear();
    _disposed = true;
    super.dispose();
  }
}

class _Spawned {
  _Spawned(this.owner, this.sessionId, this.spawnedBy);
  final RemoteTerminalAttachments owner;
  final String sessionId;
  final String spawnedBy;
  Timer? ttl;

  void attached() {
    ttl?.cancel();
    ttl = null;
  }

  void detached() {
    ttl?.cancel();
    ttl = Timer(owner.spawnTtl, () {
      ttl = null;
      owner._spawnExpired(this);
    });
  }

  void cancel() {
    ttl?.cancel();
    ttl = null;
  }
}

enum _Phase { waiting, history, live }

class _TextInputSink implements Sink<String> {
  _TextInputSink(this.onText);
  final void Function(String text) onText;

  @override
  void add(String data) {
    if (data.isNotEmpty) onText(data);
  }

  @override
  void close() {}
}

/// One remote viewer of one session.
class _Viewer {
  _Viewer(
    this.owner,
    this.session, {
    required this.requesterDeviceId,
    required this.linkId,
    required this.tier,
    required this.raw,
    this.extension,
  }) : _backlog = TerminalOutputBacklog(maxBytes: owner.backlogBytes),
       _meter = TerminalInputMeter(owner.inputCaps, now: clock.now);

  final RemoteTerminalAttachments owner;
  final RemoteAttachableTerminal session;
  final String requesterDeviceId;
  final String linkId;
  final RemoteRequesterTier tier;
  final bool raw;
  final RemoteAttachExtension? extension;
  bool _extensionStarted = false;

  /// A thumbnail on a preview link (design §7.8a).
  bool get preview => tier == RemoteRequesterTier.preview;

  final TerminalOutputBacklog _backlog;
  final TerminalInputMeter _meter;
  TerminalAttachFeed<Object?, Object?>? _feed;
  Uint8List _history = Uint8List(0);
  int _snapshotSequence = 0;
  RemoteChannel? _channel;
  _Phase _phase = _Phase.waiting;
  final Queue<Uint8List> _pending = Queue();
  int _pendingBytes = 0;
  int _sendSequence = 0;
  Future<void> _lastSend = Future.value();
  bool _closed = false;
  String _closeCode = RemoteAttachCloseCode.closed;
  bool _endRequested = false;
  int? _exitCode;
  Timer? _runGuard;
  Timer? _inputResume;
  StreamSubscription<Uint8List>? _input;
  StreamSubscription<Map<String, Object?>>? _control;
  ByteConversionSink? _textInput;
  ({int columns, int rows})? _sentSize;
  ({int columns, int rows})? _requestedSize;
  DateTime? _lastDenied;
  final _finished = Completer<void>();

  RemoteControlLease get _lease => owner._lease(session.sessionId);

  void subscribe() {
    final source = session.raw;
    if (raw && source != null) {
      final feed = TerminalAttachFeed.raw(
        source,
        onChunk: (chunk) => _onLive(chunk.bytes),
        onDone: () => _sessionEnded(null),
        onError: (_) => _sessionEnded(null),
      );
      _feed = feed;
      _history = feed.snapshot.bytes;
      _snapshotSequence = feed.snapshot.sequence;
    } else {
      final feed = TerminalAttachFeed.mirrored(
        session.terminal,
        onChunk: (chunk) =>
            _onLive(Uint8List.fromList(utf8.encode(chunk.data))),
        onDone: () => _sessionEnded(null),
        onError: (_) => _sessionEnded(null),
      );
      _feed = feed;
      _history = Uint8List.fromList(utf8.encode(feed.snapshot.history.join()));
      _snapshotSequence = feed.snapshot.sequence;
    }
    session.exited?.then(_sessionEnded, onError: (Object _) {});
  }

  void _startRunGuard() {
    _runGuard = Timer(owner.runTimeout, () {
      if (_channel == null) close(RemoteAttachCloseCode.closed);
    });
  }

  /// Drives the accepted channel until it ends (RemoteChannelAcceptance.run).
  Future<void> run(RemoteChannel channel) async {
    _runGuard?.cancel();
    _runGuard = null;
    if (_closed || _channel != null) {
      if (!channel.isClosed) await channel.close(_closeCode);
      return;
    }
    _channel = channel;
    unawaited(channel.done.then((_) => _release()));
    if (channel.isClosed) {
      _release();
      return;
    }
    _input = channel.data.listen(_onInput, onError: (Object _) {});
    _control = channel.control.listen(_onControl, onError: (Object _) {});
    final extension = this.extension;
    if (extension != null) {
      _extensionStarted = true;
      extension.start(_sendControl);
    }
    if (_pendingBytes > owner.backlogBytes) {
      close(RemoteErrorCode.slowConsumer);
      return _finished.future;
    }
    try {
      _phase = _Phase.history;
      if (_history.isNotEmpty) await channel.send(_history);
      if (_closed) return await _finished.future;
      await channel.sendControl({'t': 'live', 'sequence': _snapshotSequence});
      _phase = _Phase.live;
      while (_pending.isNotEmpty && !_closed) {
        final chunk = _pending.removeFirst();
        _pendingBytes -= chunk.length;
        _sendLive(chunk);
      }
      if (_endRequested && !_closed) unawaited(_finishEnded());
    } on Object {
      close(RemoteErrorCode.linkClosed);
    }
    return _finished.future;
  }

  void _onLive(Uint8List bytes) {
    if (_closed || _endRequested || bytes.isEmpty) return;
    if (_phase != _Phase.live) {
      // Output during the history: queued under the same bound.
      _pending.addLast(bytes);
      _pendingBytes += bytes.length;
      if (_pendingBytes > owner.backlogBytes && _channel != null) {
        close(RemoteErrorCode.slowConsumer);
      }
      return;
    }
    _sendLive(bytes);
  }

  void _sendLive(Uint8List bytes) {
    final channel = _channel;
    if (channel == null || _closed) return;
    final sequence = ++_sendSequence;
    if (!_backlog.tryAdd(sequence, bytes.length)) {
      // Never block A's session for a viewer that does not keep up.
      close(RemoteErrorCode.slowConsumer);
      return;
    }
    _checkSize();
    _lastSend = channel
        .send(bytes)
        .then((_) => _backlog.acknowledge(sequence), onError: (Object _) {});
  }

  void _checkSize() {
    final terminal = session.terminal;
    _sendSize(terminal.viewWidth, terminal.viewHeight);
  }

  void _sendSize(int columns, int rows) {
    final sent = _sentSize;
    if (sent != null && sent.columns == columns && sent.rows == rows) return;
    _sentSize = (columns: columns, rows: rows);
    _sendControl({'t': 'size', 'columns': columns, 'rows': rows});
  }

  void _sendControl(Map<String, Object?> message) {
    final channel = _channel;
    if (channel == null || _closed || channel.isClosed) return;
    unawaited(channel.sendControl(message).catchError((Object _) {}));
  }

  void _sendHolder({required String state, String? code}) {
    _sendControl({
      't': 'control',
      'state': state,
      'holder': _lease.holderFor(this, localVisible: session.visible),
      'code': ?code,
    });
  }

  /// Tells the other viewers of the session who holds the lease now.
  void _broadcastHolder({required _Viewer except}) {
    for (final other in List.of(
      owner._viewers[session.sessionId] ?? const <_Viewer>[],
    )) {
      if (!identical(other, except)) other._sendHolder(state: 'none');
    }
  }

  void _sessionEnded(int? exitCode) {
    if (_closed || _endRequested) return;
    _endRequested = true;
    _exitCode = exitCode;
    if (_phase == _Phase.live) unawaited(_finishEnded());
  }

  Future<void> _finishEnded() async {
    final channel = _channel;
    if (channel == null || _closed) return;
    // Everything printed before the end goes out first, within reason.
    try {
      await _lastSend.timeout(owner.endFlushTimeout);
    } on Object {
      // A viewer that stopped reading still gets the end.
    }
    if (_closed) return;
    final exitCode = _exitCode;
    try {
      await channel.sendControl({'t': 'ended', 'exit_code': ?exitCode});
    } on Object {
      // Closing anyway.
    }
    close(RemoteAttachCloseCode.ended);
  }

  void _onInput(Uint8List chunk) {
    if (_closed || chunk.isEmpty) return;
    if (chunk.length > owner.inputCaps.maxFrameBytes) {
      close(RemoteErrorCode.protocolError);
      return;
    }
    if (!_lease.isHeldBy(this)) {
      // Dropped (protocol §14.2), answered at most once a second.
      final now = clock.now();
      final last = _lastDenied;
      if (last == null || now.difference(last) >= const Duration(seconds: 1)) {
        _lastDenied = now;
        _sendHolder(state: 'denied', code: RemoteErrorCode.controlBusy);
      }
      return;
    }
    switch (_meter.admit(chunk.length)) {
      case TerminalInputVerdict.accepted:
        _deliver(chunk);
      case TerminalInputVerdict.frameTooLarge:
        close(RemoteErrorCode.protocolError);
      case TerminalInputVerdict.overRate:
        // Over 64 KiB/s: stop reading until the next window. Credit is
        // returned only for what is read, so the requester waits too.
        _input?.pause();
        _inputResume = Timer(_meter.untilNextWindow, () {
          _inputResume = null;
          if (_closed) return;
          _input?.resume();
          _onInput(chunk);
        });
    }
  }

  void _deliver(Uint8List chunk) {
    if (raw && session.raw != null) {
      session.inputBytes(chunk);
      return;
    }
    (_textInput ??= const Utf8Decoder(
      allowMalformed: true,
    ).startChunkedConversion(_TextInputSink(session.input))).add(chunk);
  }

  void _onControl(Map<String, Object?> message) {
    if (_closed) return;
    switch (message['t']) {
      case 'resize':
        final size = remoteTerminalSize(message['columns'], message['rows']);
        if (size == null) return;
        _requestedSize = size;
        if (!_lease.isHeldBy(this)) return;
        // A's visible tab owns the size; while hidden the controller's
        // size applies (I16). The controller that took the size ("Fit to
        // this window", or typing there) has it also while A's tab is shown:
        // A's tab then keeps that grid scaled until A's user takes it back.
        final sessionId = session.sessionId;
        if (message['take'] == true) owner._sizeTakers[sessionId] = this;
        if (identical(owner._sizeTakers[sessionId], this)) {
          session.followViewer(size.columns, size.rows);
        } else if (!session.visible) {
          session.resize(size.columns, size.rows);
        }
      case 'control':
        switch (message['action']) {
          case 'request':
            _requestControl(takeover: message['takeover'] == true);
          case 'release':
            if (_lease.release(this)) {
              owner._dropSizeTaker(this);
              _sendHolder(state: 'none');
              _broadcastHolder(except: this);
              owner._notify();
            } else {
              _sendHolder(state: 'none');
            }
        }
      default:
        extension?.onControl(message);
    }
  }

  void _requestControl({required bool takeover}) {
    if (tier != RemoteRequesterTier.strong) {
      _sendHolder(state: 'denied', code: RemoteErrorCode.featureOff);
      return;
    }
    final result = _lease.request(this, takeover: takeover);
    switch (result.outcome) {
      case RemoteLeaseOutcome.busy:
        _sendHolder(state: 'denied', code: RemoteErrorCode.controlBusy);
        return;
      case RemoteLeaseOutcome.takenOver:
        final previous = result.previous;
        if (previous is _Viewer) {
          owner._dropSizeTaker(previous);
          previous._sendHolder(state: 'revoked');
        }
      case RemoteLeaseOutcome.granted:
        break;
    }
    _sendHolder(state: 'granted');
    for (final other in List.of(
      owner._viewers[session.sessionId] ?? const <_Viewer>[],
    )) {
      if (!identical(other, this) && !identical(other, result.previous)) {
        other._sendHolder(state: 'none');
      }
    }
    final size = _requestedSize;
    if (size != null && !session.visible) {
      session.resize(size.columns, size.rows);
    }
    owner._notify();
  }

  /// Ends this viewer's channel with [code]. Never touches the session.
  void close(String code) {
    if (_closed) return;
    _closeCode = code;
    final channel = _channel;
    _release();
    if (channel != null && !channel.isClosed) {
      unawaited(channel.close(code).catchError((Object _) {}));
    }
  }

  void _release() {
    if (_closed) return;
    _closed = true;
    _runGuard?.cancel();
    _runGuard = null;
    _inputResume?.cancel();
    _inputResume = null;
    unawaited(_feed?.cancel());
    unawaited(_input?.cancel());
    unawaited(_control?.cancel());
    _pending.clear();
    _pendingBytes = 0;
    _backlog.clear();
    if (_extensionStarted) {
      _extensionStarted = false;
      try {
        extension?.stop();
      } on Object {
        // The viewer goes anyway.
      }
    }
    owner._viewerGone(this);
    if (!_finished.isCompleted) _finished.complete();
  }
}

/// `attach.terminal` (protocol §14.2).
class TerminalAttachHandler implements RemoteChannelHandler {
  TerminalAttachHandler(this.attachments);

  final RemoteTerminalAttachments attachments;

  @override
  String get kind => RemoteChannelKind.attachTerminal;

  @override
  Future<RemoteChannelAcceptance> accept(RemoteInboundOpen open) async {
    // Only egress.tcp ever runs on a server-terminated link (§10.6).
    if (open.serverTerminated) {
      throw const RemoteAccessException(RemoteErrorCode.unsupportedKind);
    }
    final params = open.params;
    final sessionId = params['session_id'];
    final mode = params['mode'] ?? 'view';
    final encoding = params['encoding'] ?? 'utf8';
    if (sessionId is! String ||
        sessionId.isEmpty ||
        sessionId.length > 64 ||
        (mode != 'view' && mode != 'control') ||
        (encoding != 'utf8' && encoding != 'raw')) {
      throw const RemoteAccessException(RemoteErrorCode.protocolError);
    }
    ({int columns, int rows})? size;
    if (params.containsKey('columns') || params.containsKey('rows')) {
      size = remoteTerminalSize(params['columns'], params['rows']);
      if (size == null) {
        throw const RemoteAccessException(RemoteErrorCode.protocolError);
      }
    }
    // `limited` (Web) grants are view-only (design §7.13).
    if (mode == 'control' && open.tier != RemoteRequesterTier.strong) {
      throw const RemoteAccessException(RemoteErrorCode.featureOff);
    }
    final session = attachments.host.terminal(sessionId);
    if (session == null) {
      throw const RemoteAccessException(RemoteErrorCode.sessionNotFound);
    }
    if (!session.attachable) {
      throw const RemoteAccessException(RemoteErrorCode.sessionNotAttachable);
    }
    return attachments.attach(
      open: open,
      session: session,
      control: mode == 'control',
      raw: encoding == 'raw' && session.raw != null,
      size: size,
    );
  }
}
