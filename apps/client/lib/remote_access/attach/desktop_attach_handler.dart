// Target side of `attach.desktop` (protocol §14.3, design §7.8, §8.3, §8.4,
// §9 "Desktop attach codec"). A viewer gets one full RGBA snapshot, then BGRA
// dirty regions copied synchronously out of DesktopSession.frameUpdates, each
// zlib (level 1) compressed, cut into records of at most 32 KiB and closed by
// a `frame end`. At most `max_fps` frames per second and at most 2
// unacknowledged frames; while it waits, a viewer keeps at most 8 MiB of
// copied regions, and on overflow drops them for a snapshot (latest wins).
// Key, mouse, wheel and paste are relayed only from the lease holder, after
// DesktopFrameFeed's validation; the clipboard goes to the holder only.
// Detaching, a lost link, revocation or Remote Access off end the channel
// only: the DesktopSession is never closed here. Only sessions a direct
// engine drives (RDP engine, RFB) are attachable; guacd paths have no
// frameUpdates.
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';

import '../../desktop/desktop_clipboard_sync.dart'
    show desktopClipboardMaxBytes;
import '../../desktop/desktop_frame_feed.dart';
import '../../desktop/desktop_session.dart';
import '../../desktop/direct/connection.dart' show DesktopFrame;
import '../contracts.dart';
import 'control_lease.dart';
import 'desktop_frame_codec.dart';
import 'session_reporter.dart';
import 'terminal_attach_handler.dart' show RemoteAttachCloseCode;

/// One desktop session (a tab) of this target instance, as attach sees it.
abstract interface class RemoteAttachableDesktop {
  /// The tab id; it is the `session_id` of the state entry.
  String get sessionId;

  /// [RemoteSessionProtocol.rdp], [RemoteSessionProtocol.vnc] or [RemoteSessionProtocol.adb].
  RemoteSessionProtocol get protocol;
  DesktopSession get session;

  /// Connected, driven by a direct engine this process owns, and not a moved
  /// mirror or a view of another device's session.
  bool get attachable;

  /// A's tab is shown in A's window (the `local` controller value).
  bool get visible;
}

abstract interface class RemoteDesktopAttachHost implements Listenable {
  /// The desktop session with id [sessionId] in this instance, or null.
  RemoteAttachableDesktop? desktop(String sessionId);
}

/// Deflates the pixels of one rect (zlib); injectable for tests.
typedef DesktopRectDeflater = Future<Uint8List> Function(Uint8List pixels);

/// Every desktop viewer of this target instance and the leases of their
/// sessions. Notifies when viewer counts or controllers change (the session
/// reporter listens).
class RemoteDesktopAttachments extends ChangeNotifier
    implements RemoteAttachmentCounts {
  RemoteDesktopAttachments({
    required this.host,
    this.maxViewers = 4,
    this.maxPendingBytes = 8 * 1024 * 1024,
    this.maxPendingRegions = 4096,
    this.maxUnacked = 2,
    this.runTimeout = const Duration(seconds: 30),
    this.maxRectBytes = DesktopAttachCodec.maxRectBytes,
    DesktopSnapshotter? snapshotter,
    DesktopRectDeflater? deflate,
  }) : snapshotter = snapshotter ?? takeDesktopSnapshot,
       deflate = deflate ?? deflateDesktopPixels {
    host.addListener(_onHostChanged);
  }

  final RemoteDesktopAttachHost host;
  final int maxViewers;

  /// Copied regions a viewer keeps while it waits (8 MiB, design §9).
  final int maxPendingBytes;
  final int maxPendingRegions;
  final int maxUnacked;
  final Duration runTimeout;

  /// Largest rect sent; larger regions are split into bands.
  final int maxRectBytes;
  final DesktopSnapshotter snapshotter;
  final DesktopRectDeflater deflate;

  final Map<String, List<_DesktopViewer>> _viewers = {};
  final Map<String, RemoteControlLease> _leases = {};
  bool _disposed = false;

  /// Viewers of [sessionId], previews (design §7.8a) left out.
  @override
  int viewerCount(String sessionId) =>
      _viewers[sessionId]?.where((viewer) => !viewer.preview).length ?? 0;

  int _previewCount(String sessionId) =>
      _viewers[sessionId]?.where((viewer) => viewer.preview).length ?? 0;

  @override
  bool remoteController(String sessionId) => _leases[sessionId]?.held ?? false;

  @override
  String? spawnedBy(String sessionId) => null;

  RemoteControlLease _lease(String sessionId) =>
      _leases.putIfAbsent(sessionId, RemoteControlLease.new);

  /// What the viewer of [requesterDeviceId] on [sessionId] holds back.
  @visibleForTesting
  ({int pendingBytes, int pendingRegions, bool snapshotDue, int outstanding})?
  viewerStateForTesting(String sessionId, String requesterDeviceId) {
    for (final viewer in _viewers[sessionId] ?? const <_DesktopViewer>[]) {
      if (viewer.requesterDeviceId != requesterDeviceId) continue;
      return (
        pendingBytes: viewer._pendingBytes,
        pendingRegions: viewer._pending.length,
        snapshotDue: viewer._snapshotDue,
        outstanding: viewer.feed.outstandingFrames,
      );
    }
    return null;
  }

  /// Prepares one viewer for an OPEN that passed the handler's checks.
  RemoteChannelAcceptance attach({
    required RemoteInboundOpen open,
    required RemoteAttachableDesktop desktop,
    required bool control,
    required int maxFps,
    required bool deflate,
  }) {
    if (_disposed) {
      throw const RemoteAccessException(RemoteErrorCode.remoteAccessOff);
    }
    final session = desktop.session;
    final size = session.display.size;
    final width = size.width.toInt(), height = size.height.toInt();
    if (width < 1 ||
        height < 1 ||
        width > DesktopAttachCodec.maxDimension ||
        height > DesktopAttachCodec.maxDimension ||
        width * height > DesktopAttachCodec.maxArea) {
      throw const RemoteAccessException(RemoteErrorCode.sessionNotAttachable);
    }
    final sessionId = desktop.sessionId;
    final preview = open.tier == RemoteRequesterTier.preview;
    // A newer channel from the same device replaces the older (§8.4); a
    // preview only replaces a preview of the same link.
    for (final older in List.of(
      _viewers[sessionId] ?? const <_DesktopViewer>[],
    )) {
      if (older.requesterDeviceId == open.requesterDeviceId &&
          older.preview == preview &&
          (!preview || older.linkId == open.linkId)) {
        older.close(RemoteAttachCloseCode.replaced);
      }
    }
    if (preview
        ? _previewCount(sessionId) >= maxViewers * 2
        : viewerCount(sessionId) >= maxViewers) {
      throw const RemoteAccessException(RemoteErrorCode.channelLimit);
    }
    final viewer = _DesktopViewer(
      this,
      desktop,
      requesterDeviceId: open.requesterDeviceId,
      linkId: open.linkId,
      tier: open.tier,
      maxFps: maxFps,
      deflate: deflate,
      width: width,
      height: height,
    );
    final lease = _lease(sessionId);
    var granted = false;
    if (control && open.tier == RemoteRequesterTier.strong) {
      // OPEN in control mode never takes over: that needs an explicit CTRL
      // request after the user confirmed it on the requester.
      granted = lease.request(viewer, takeover: false).granted;
    }
    _viewers.putIfAbsent(sessionId, () => []).add(viewer);
    if (granted) viewer._broadcastHolder(except: viewer);
    viewer._startRunGuard();
    _notify();
    return RemoteChannelAcceptance(
      info: {
        'width': width,
        'height': height,
        'encoding': deflate ? 'deflate' : 'raw',
        'controller': lease.holderFor(viewer, localVisible: desktop.visible),
        'protocol': desktop.protocol.name,
      },
      // The requester sends no DATA on a desktop channel (input is CTRL).
      window: 4096,
      run: viewer.run,
    );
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
    if (_disposed || _viewers.isEmpty) return;
    for (final entry in _viewers.entries.toList()) {
      final desktop = host.desktop(entry.key);
      final session = desktop?.session;
      final gone =
          desktop == null ||
          session == null ||
          !identical(session, entry.value.firstOrNull?.session) ||
          session.state == 'disconnected' ||
          !session.directEngineActive;
      if (!gone) continue;
      for (final viewer in List.of(entry.value)) {
        viewer._sessionEnded();
      }
    }
  }

  void _viewerGone(_DesktopViewer viewer) {
    final sessionId = viewer.desktop.sessionId;
    final viewers = _viewers[sessionId];
    viewers?.remove(viewer);
    if (viewers != null && viewers.isEmpty) _viewers.remove(sessionId);
    final lease = _leases[sessionId];
    if (lease != null && lease.release(viewer)) {
      for (final other in List.of(
        _viewers[sessionId] ?? const <_DesktopViewer>[],
      )) {
        other._sendHolder(state: 'none');
      }
    }
    if (lease != null && !lease.held && !_viewers.containsKey(sessionId)) {
      _leases.remove(sessionId);
    }
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    host.removeListener(_onHostChanged);
    closeAll();
    _disposed = true;
    super.dispose();
  }
}

class _Region {
  _Region(this.x, this.y, this.width, this.height, this.bgra);
  final int x, y, width, height;
  final Uint8List bgra;
}

/// One remote viewer of one desktop session.
class _DesktopViewer {
  _DesktopViewer(
    this.owner,
    this.desktop, {
    required this.requesterDeviceId,
    required this.linkId,
    required this.tier,
    required this.maxFps,
    required this.deflate,
    required this._width,
    required this._height,
  }) : session = desktop.session {
    feed = DesktopFrameFeed(
      session,
      maxOutstandingFrames: owner.maxUnacked,
      // Bytes in flight are bounded by the channel's credit window.
      maxOutstandingBytes: 1 << 52,
      snapshotter: owner.snapshotter,
    );
  }

  final RemoteDesktopAttachments owner;
  final RemoteAttachableDesktop desktop;
  final DesktopSession session;
  final String requesterDeviceId;
  final String linkId;
  final RemoteRequesterTier tier;
  final int maxFps;
  final bool deflate;
  late final DesktopFrameFeed feed;

  /// A thumbnail on a preview link (design §7.8a).
  bool get preview => tier == RemoteRequesterTier.preview;

  /// The size announced to the viewer (ACCEPT, then CTRL `size`).
  int _width, _height;
  RemoteChannel? _channel;
  bool _closed = false;
  String _closeCode = RemoteAttachCloseCode.closed;
  Timer? _runGuard;
  Timer? _paceTimer;
  StreamSubscription<DesktopFrame>? _frames;
  StreamSubscription<Uint8List>? _data;
  StreamSubscription<Map<String, Object?>>? _control;
  final _finished = Completer<void>();

  final List<_Region> _pending = [];
  int _pendingBytes = 0;

  /// The first frame, and the one after every refresh, overflow or size
  /// change, is a full snapshot.
  bool _snapshotDue = true;
  bool _sizeDue = false;
  bool _sending = false;
  bool _ending = false;
  DateTime? _lastFrameAt;
  DateTime? _lastDenied;

  RemoteControlLease get _lease => owner._lease(desktop.sessionId);
  bool get _holding => _lease.isHeldBy(this);
  Duration get _interval => Duration(microseconds: 1000000 ~/ maxFps);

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
    // Input is CTRL; DATA from the requester is a violation.
    _data = channel.data.listen(
      (_) => close(RemoteErrorCode.protocolError),
      onError: (Object _) {},
    );
    _control = channel.control.listen(_onControl, onError: (Object _) {});
    // Subscribe first, then snapshot: regions painted after the snapshot
    // follow it; regions painted before are in it.
    _frames = session.frameUpdates.listen(
      _onFrame,
      onDone: _sessionEnded,
      onError: (Object _) {},
    );
    session.addListener(_onSessionChanged);
    if (session.state == 'disconnected' || !session.directEngineActive) {
      _sessionEnded();
    } else {
      _sendClipboard();
      _schedule();
    }
    return _finished.future;
  }

  // -------------------------------------------------------------- frames

  void _dropPending() {
    _pending.clear();
    _pendingBytes = 0;
  }

  void _onFrame(DesktopFrame frame) {
    if (_closed) return;
    if (frame.width != _width || frame.height != _height) {
      // The desktop changed size: announce it, then a snapshot.
      _sizeDue = true;
      _snapshotDue = true;
      _dropPending();
      _schedule();
      return;
    }
    if (_snapshotDue) {
      // The coming snapshot covers it.
      _schedule();
      return;
    }
    final w = frame.regionWidth, h = frame.regionHeight;
    final bytes = frame.bgra;
    if (w < 1 ||
        h < 1 ||
        frame.x + w > _width ||
        frame.y + h > _height ||
        bytes.length != w * h * 4) {
      return;
    }
    // A full desktop's worth of regions is better sent as one snapshot, and
    // keeps every frame within the requester's bound (2 x the desktop).
    final cap = math.min(owner.maxPendingBytes, _width * _height * 4);
    if (_pendingBytes + bytes.length > cap ||
        _pending.length >= owner.maxPendingRegions) {
      _dropPending();
      _snapshotDue = true;
      _schedule();
      return;
    }
    // Copied now: the engine releases its buffer right after the event.
    _pending.add(_Region(frame.x, frame.y, w, h, Uint8List.fromList(bytes)));
    _pendingBytes += bytes.length;
    _schedule();
  }

  void _schedule() {
    final channel = _channel;
    if (_closed ||
        _ending ||
        channel == null ||
        _sending ||
        _paceTimer != null) {
      return;
    }
    if (!_snapshotDue && _pending.isEmpty) return;
    if (feed.outstandingFrames >= owner.maxUnacked) return; // wait for an ack
    // A snapshot (and a size change before it) starts with nothing in
    // flight, so CTRL `size` never overtakes frames of the old size.
    if (_snapshotDue && feed.outstandingFrames > 0) return;
    final last = _lastFrameAt;
    if (last != null) {
      final wait = _interval - clock.now().difference(last);
      if (wait > Duration.zero) {
        _paceTimer = Timer(wait, () {
          _paceTimer = null;
          _schedule();
        });
        return;
      }
    }
    unawaited(_sendFrame(channel));
  }

  Future<void> _sendFrame(RemoteChannel channel) async {
    _sending = true;
    _lastFrameAt = clock.now();
    final frame = feed.nextSequence;
    var bytes = 0;
    try {
      if (_snapshotDue) {
        _snapshotDue = false;
        _dropPending();
        final snapshot = await feed.snapshot();
        if (_closed) return;
        if (snapshot == null) {
          // Nothing painted yet: try again with the next update.
          _snapshotDue = true;
          return;
        }
        final w = snapshot.width, h = snapshot.height;
        if (w > DesktopAttachCodec.maxDimension ||
            h > DesktopAttachCodec.maxDimension ||
            w * h > DesktopAttachCodec.maxArea ||
            snapshot.rgba.length != w * h * 4) {
          close(RemoteErrorCode.sessionNotAttachable);
          return;
        }
        if (_sizeDue || w != _width || h != _height) {
          _sizeDue = false;
          _width = w;
          _height = h;
          await channel.sendControl({'t': 'size', 'width': w, 'height': h});
        }
        bytes += await _sendRegion(
          channel,
          frame: frame,
          rect: 0,
          x: 0,
          y: 0,
          width: w,
          height: h,
          format: DesktopAttachCodec.formatRgba,
          pixels: snapshot.rgba,
        );
      } else {
        final regions = List.of(_pending);
        _dropPending();
        var rect = 0;
        for (final region in regions) {
          if (_closed) return;
          final sent = await _sendRegion(
            channel,
            frame: frame,
            rect: rect,
            x: region.x,
            y: region.y,
            width: region.width,
            height: region.height,
            format: DesktopAttachCodec.formatBgra,
            pixels: region.bgra,
          );
          bytes += sent;
          rect += desktopRectBands(
            region.width,
            region.height,
            maxBytes: owner.maxRectBytes,
          ).length;
        }
      }
      if (_closed) return;
      // Recorded before the frame end: the ack can come back at once.
      feed.record(bytes + DesktopAttachCodec.frameEndBytes);
      await channel.send(encodeDesktopFrameEnd(frame, _width, _height));
    } on Object {
      close(RemoteErrorCode.linkClosed);
    } finally {
      _sending = false;
      _schedule();
    }
  }

  /// Sends one region as rects of whole-row bands; returns the bytes sent.
  Future<int> _sendRegion(
    RemoteChannel channel, {
    required int frame,
    required int rect,
    required int x,
    required int y,
    required int width,
    required int height,
    required int format,
    required Uint8List pixels,
  }) async {
    var sent = 0;
    var index = rect;
    for (final band in desktopRectBands(
      width,
      height,
      maxBytes: owner.maxRectBytes,
    )) {
      final raw = Uint8List.sublistView(
        pixels,
        band.y * width * 4,
        (band.y + band.height) * width * 4,
      );
      var encoding = DesktopAttachCodec.encodingRaw;
      var payload = raw;
      if (deflate) {
        final compressed = await owner.deflate(raw);
        if (_closed) return sent;
        // Never larger than the pixels: such rects go raw.
        if (compressed.length < raw.length) {
          encoding = DesktopAttachCodec.encodingDeflate;
          payload = compressed;
        }
      }
      for (final record in desktopRectRecords(
        frame: frame,
        rect: index,
        x: x,
        y: y + band.y,
        width: width,
        height: band.height,
        encoding: encoding,
        format: format,
        payload: payload,
      )) {
        if (_closed) return sent;
        await channel.send(record);
        sent += record.length;
      }
      index++;
    }
    return sent;
  }

  // ------------------------------------------------------------- control

  void _onControl(Map<String, Object?> message) {
    if (_closed) return;
    if (!feed.admitMessage()) {
      close(RemoteErrorCode.protocolError);
      return;
    }
    try {
      switch (message['t']) {
        case 'ack':
          feed.acknowledge(message['frame']);
          _schedule();
        case 'refresh':
          _snapshotDue = true;
          _dropPending();
          _schedule();
        case 'key':
          if (!_admitInput()) return;
          final down = message['down'];
          if (down is! bool) throw const FormatException('Invalid key');
          feed.key(message['keysym'], down ? 1 : 0);
        case 'mouse':
          if (!_admitInput()) return;
          feed.mouse(message['x'], message['y'], message['buttons']);
        case 'wheel':
          if (!_admitInput()) return;
          feed.wheel(message['x'], message['y'], message['dx'], message['dy']);
        case 'paste':
          final text = message['text'];
          if (text is! String ||
              utf8.encode(text).length > desktopClipboardMaxBytes) {
            throw const FormatException('Invalid paste');
          }
          if (!_admitInput()) return;
          // A refusal of the session (clipboard text off) stays on A.
          feed.paste(text);
        case 'control':
          switch (message['action']) {
            case 'request':
              _requestControl(takeover: message['takeover'] == true);
            case 'release':
              if (_lease.release(this)) {
                feed.releaseInput();
                _sendHolder(state: 'none');
                _broadcastHolder(except: this);
                owner._notify();
              } else {
                _sendHolder(state: 'none');
              }
          }
      }
    } on FormatException {
      close(RemoteErrorCode.protocolError);
    }
  }

  /// Input only from the lease holder (protocol §14.3); anything else is
  /// dropped and answered at most once a second.
  bool _admitInput() {
    if (_holding) return true;
    final now = clock.now();
    final last = _lastDenied;
    if (last == null || now.difference(last) >= const Duration(seconds: 1)) {
      _lastDenied = now;
      _sendHolder(state: 'denied', code: RemoteErrorCode.controlBusy);
    }
    return false;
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
        if (previous is _DesktopViewer) {
          previous.feed.releaseInput();
          previous._sendHolder(state: 'revoked');
        }
      case RemoteLeaseOutcome.granted:
        break;
    }
    _sendHolder(state: 'granted');
    for (final other in List.of(
      owner._viewers[desktop.sessionId] ?? const <_DesktopViewer>[],
    )) {
      if (!identical(other, this) && !identical(other, result.previous)) {
        other._sendHolder(state: 'none');
      }
    }
    _sendClipboard();
    owner._notify();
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
      'holder': _lease.holderFor(this, localVisible: desktop.visible),
      'code': ?code,
    });
  }

  void _broadcastHolder({required _DesktopViewer except}) {
    for (final other in List.of(
      owner._viewers[desktop.sessionId] ?? const <_DesktopViewer>[],
    )) {
      if (!identical(other, except)) other._sendHolder(state: 'none');
    }
  }

  /// The remote clipboard goes to the lease holder only.
  void _sendClipboard() {
    if (!_holding) return;
    final text = feed.clipboardChange();
    if (text == null || text.isEmpty) return;
    final message = {'t': 'clipboard', 'text': text};
    // One CTRL frame carries at most 32 KiB of JSON.
    if (utf8.encode(jsonEncode(message)).length >
        DesktopAttachCodec.maxRecordBytes) {
      return;
    }
    _sendControl(message);
  }

  void _onSessionChanged() {
    if (_closed) return;
    if (session.state == 'disconnected' || !session.directEngineActive) {
      _sessionEnded();
      return;
    }
    _sendClipboard();
  }

  void _sessionEnded() {
    if (_closed || _ending) return;
    _ending = true;
    final channel = _channel;
    if (channel == null || channel.isClosed) {
      close(RemoteAttachCloseCode.ended);
      return;
    }
    unawaited(() async {
      try {
        await channel.sendControl({'t': 'ended'});
      } on Object {
        // Closing anyway.
      }
      close(RemoteAttachCloseCode.ended);
    }());
  }

  /// Ends this viewer's channel with [code]. Never touches the session
  /// beyond releasing the input this viewer holds.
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
    _paceTimer?.cancel();
    _paceTimer = null;
    session.removeListener(_onSessionChanged);
    unawaited(_frames?.cancel());
    unawaited(_data?.cancel());
    unawaited(_control?.cancel());
    _dropPending();
    feed.releaseInput();
    feed.clearOutstanding();
    owner._viewerGone(this);
    if (!_finished.isCompleted) _finished.complete();
  }
}

/// `attach.desktop` (protocol §14.3).
class DesktopAttachHandler implements RemoteChannelHandler {
  DesktopAttachHandler(this.attachments);

  final RemoteDesktopAttachments attachments;

  @override
  String get kind => RemoteChannelKind.attachDesktop;

  @override
  Future<RemoteChannelAcceptance> accept(RemoteInboundOpen open) async {
    // Only egress.tcp ever runs on a server-terminated link (§10.6).
    if (open.serverTerminated) {
      throw const RemoteAccessException(RemoteErrorCode.unsupportedKind);
    }
    final params = open.params;
    final sessionId = params['session_id'];
    final mode = params['mode'] ?? 'view';
    final maxFps = params['max_fps'] ?? 8;
    final encodings = params['encodings'] ?? const ['raw'];
    if (sessionId is! String ||
        sessionId.isEmpty ||
        sessionId.length > 64 ||
        (mode != 'view' && mode != 'control') ||
        maxFps is! int ||
        maxFps < 1 ||
        maxFps > 15 ||
        encodings is! List ||
        encodings.length > 8 ||
        !encodings.any((value) => value == 'deflate' || value == 'raw')) {
      throw const RemoteAccessException(RemoteErrorCode.protocolError);
    }
    // `limited` (Web) grants are view-only (design §7.13).
    if (mode == 'control' && open.tier != RemoteRequesterTier.strong) {
      throw const RemoteAccessException(RemoteErrorCode.featureOff);
    }
    final desktop = attachments.host.desktop(sessionId);
    if (desktop == null) {
      throw const RemoteAccessException(RemoteErrorCode.sessionNotFound);
    }
    // No direct engine on this device: no frame stream (guacd paths).
    if (!desktop.attachable || !desktop.session.directEngineActive) {
      throw const RemoteAccessException(RemoteErrorCode.sessionNotAttachable);
    }
    return attachments.attach(
      open: open,
      desktop: desktop,
      control: mode == 'control',
      maxFps: maxFps,
      deflate: encodings.contains('deflate'),
    );
  }
}
