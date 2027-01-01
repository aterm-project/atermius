// Requester side of `attach.desktop` (design §9 "Desktop attach codec",
// protocol §14.3): a DesktopSession that shows a desktop session of another
// device, with the same surface as the desktop-window mirror
// (MirroredDesktopSession), so DesktopView renders it unchanged. It
// reassembles the DATA records under the receiver bounds (any violation
// closes the channel with PROTOCOL_ERROR), paints each frame when its `frame
// end` arrives, acknowledges it, and sends key, mouse, wheel and paste input
// only while it holds the controller lease. The desktop's size is the
// target's: it never asks for a resolution change. close() only detaches;
// the session keeps running on the target.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../desktop/desktop_clipboard_sync.dart'
    show desktopClipboardMaxBytes;
import '../../desktop/desktop_session.dart';
import '../../desktop/direct/connection.dart' show DesktopFrame;
import '../../l10n/l10n.dart';
import '../contracts.dart';
import 'desktop_frame_codec.dart';
import 'terminal_attach_client.dart' show RemoteAttachControl;
import 'terminal_attach_handler.dart' show RemoteAttachCloseCode;

/// The OPEN of an `attach.desktop` channel (protocol §14.3).
Map<String, Object?> remoteDesktopAttachOpen({
  required String sessionId,
  required bool control,
  int maxFps = 8,
  int window = 4 * 1024 * 1024,
}) => {
  'kind': RemoteChannelKind.attachDesktop,
  'session_id': sessionId,
  'mode': control ? 'control' : 'view',
  'max_fps': maxFps,
  'encodings': const ['deflate', 'raw'],
  'window': window,
};

class RemoteMirroredDesktop extends DesktopSession {
  RemoteMirroredDesktop._(
    this.channel,
    this._assembler, {
    required this.protocolName,
    required this.answerTimeout,
    this.describeClose,
  }) : control = ValueNotifier(
         RemoteAttachControl(
           holding: channel.info['controller'] == 'you',
           holder: _holderOf(channel.info['controller']),
         ),
       ) {
    _data = channel.data.listen(_onData, onError: (Object _) {});
    _control = channel.control.listen(_onControl, onError: (Object _) {});
    unawaited(
      channel.done.then(_onClosed, onError: (Object _) => _onClosed('')),
    );
  }

  /// Wraps an accepted `attach.desktop` channel. An ACCEPT outside the
  /// receiver bounds closes the channel and throws PROTOCOL_ERROR.
  factory RemoteMirroredDesktop.attach(
    RemoteChannel channel, {
    Duration answerTimeout = const Duration(seconds: 10),
    String Function(String reason)? describeClose,
    DesktopInflaterFactory? inflater,
  }) {
    final info = channel.info;
    final encoding = info['encoding'];
    final protocol = info['protocol'];
    try {
      if (encoding != 'deflate' && encoding != 'raw') {
        throw const DesktopCodecViolation('encoding');
      }
      final assembler = DesktopFrameAssembler(
        width: info['width'],
        height: info['height'],
        deflate: encoding == 'deflate',
        inflater: inflater,
      );
      return RemoteMirroredDesktop._(
        channel,
        assembler,
        protocolName: protocol is String && protocol.length <= 16
            ? protocol
            : null,
        answerTimeout: answerTimeout,
        describeClose: describeClose,
      );
    } on DesktopCodecViolation {
      if (!channel.isClosed) {
        unawaited(
          channel
              .close(RemoteErrorCode.protocolError)
              .catchError((Object _) {}),
        );
      }
      throw const RemoteAccessException(RemoteErrorCode.protocolError);
    }
  }

  final RemoteChannel channel;
  final DesktopFrameAssembler _assembler;

  /// `rdp`, `vnc` or `adb`, from ACCEPT.
  final String? protocolName;
  final Duration answerTimeout;

  /// Text shown when the channel closed with a reason (`ended`, an error
  /// code…); the owner provides it with the device name.
  final String Function(String reason)? describeClose;

  /// Who holds the controller lease, as this viewer last heard it.
  final ValueNotifier<RemoteAttachControl> control;

  late final StreamSubscription<Uint8List> _data;
  late final StreamSubscription<Map<String, Object?>> _control;
  final _frames = StreamController<DesktopFrame>.broadcast(sync: true);
  bool _dead = false;
  bool _painting = false;
  bool _retrying = false;
  bool _paused = false;
  bool _endedReceived = false;
  bool _disposedMirror = false;
  Completer<RemoteAttachControl>? _answer;
  String? _deniedCode;
  String? _closeReason;

  /// Why the channel closed (`ended`, `detached`, `replaced`, an error
  /// code…); null while open.
  String? get closeReason => _closeReason;

  /// The target said the session ended (CTRL `ended`).
  bool get endedReceived => _endedReceived;
  bool get isClosed => _dead;

  /// Frames are painted into [display]; detached windows of this tab mirror
  /// them from here.
  @override
  Stream<DesktopFrame> get frameUpdates => _frames.stream;

  /// The target's view owns the desktop size (design §8.4).
  @override
  bool get followsWindowSize => false;

  /// Text goes over only by an explicit paste of the lease holder.
  @override
  bool get clipboardSyncActive => false;

  /// The last completed frame number.
  int get lastFrame => _assembler.lastFrame;

  static String _holderOf(Object? value) =>
      const {'local', 'you', 'other', 'none'}.contains(value)
      ? value as String
      : 'none';

  // ---------------------------------------------------------------- frames

  void _updatePause() {
    final hold = _painting || _retrying;
    if (hold && !_paused) {
      _paused = true;
      _data.pause();
    } else if (!hold && _paused && !_dead) {
      _paused = false;
      _data.resume();
    }
  }

  void _onData(Uint8List record) {
    if (_dead) return;
    _process(record, retried: false);
  }

  void _process(Uint8List record, {required bool retried}) {
    final DesktopAssembledFrame? frame;
    try {
      frame = _assembler.add(record);
    } on DesktopSizeMismatch {
      if (retried) {
        _violation();
        return;
      }
      // CTRL and DATA are separate streams: a `size` sent before this
      // record may still be on its way to the control listener. Let every
      // pending control message through, then try once more.
      _retrying = true;
      _updatePause();
      Timer.run(() {
        if (_dead) return;
        _process(record, retried: true);
        _retrying = false;
        _updatePause();
      });
      return;
    } on DesktopCodecViolation {
      _violation();
      return;
    }
    if (frame != null) unawaited(_paint(frame));
  }

  Future<void> _paint(DesktopAssembledFrame frame) async {
    _painting = true;
    _updatePause();
    try {
      final base = display.layer(0);
      if (base.width != frame.width || base.height != frame.height) {
        // A new size (ACCEPT or CTRL `size`); its snapshot paints it all.
        base.resize(frame.width, frame.height);
      }
      for (final rect in frame.rects) {
        if (_dead) return;
        await display.frame(
          frame.width,
          frame.height,
          rect.bgra,
          x: rect.x,
          y: rect.y,
          regionWidth: rect.width,
          regionHeight: rect.height,
        );
        if (_dead) return;
        _frames.add(
          DesktopFrame(
            frame.width,
            frame.height,
            rect.bgra,
            x: rect.x,
            y: rect.y,
            regionWidth: rect.width,
            regionHeight: rect.height,
          ),
        );
      }
    } on Object {
      _violation();
      return;
    } finally {
      _painting = false;
      _updatePause();
    }
    if (_dead) return;
    if (state != 'connected') {
      state = 'connected';
      error = null;
      if (!_disposedMirror) notifyListeners();
    }
    try {
      await channel.sendControl({'t': 'ack', 'frame': frame.frame});
    } on Object {
      // Closed meanwhile.
    }
  }

  void _violation() {
    if (_dead) return;
    _closeReason ??= RemoteErrorCode.protocolError;
    unawaited(
      channel.close(RemoteErrorCode.protocolError).catchError((Object _) {}),
    );
    _onClosed(RemoteErrorCode.protocolError);
  }

  // --------------------------------------------------------------- control

  void _onControl(Map<String, Object?> message) {
    if (_dead) return;
    switch (message['t']) {
      case 'size':
        try {
          _assembler.resize(message['width'], message['height']);
        } on DesktopCodecViolation {
          _violation();
        }
      case 'clipboard':
        final text = message['text'];
        if (text is String && text.length <= desktopClipboardMaxBytes) {
          display.clipboard = text;
          if (!_disposedMirror) notifyListeners();
        }
      case 'ended':
        _endedReceived = true;
      case 'control':
        final state = message['state'];
        final holder = _holderOf(message['holder']);
        final RemoteAttachControl next;
        switch (state) {
          case 'granted':
            next = const RemoteAttachControl(holding: true, holder: 'you');
          case 'denied':
          case 'revoked':
          case 'none':
            next = RemoteAttachControl(
              holding: false,
              holder: holder == 'you' ? 'none' : holder,
            );
          default:
            return;
        }
        control.value = next;
        final answer = _answer;
        if (answer != null &&
            !answer.isCompleted &&
            (state == 'granted' || state == 'denied')) {
          _deniedCode = state == 'denied'
              ? (message['code'] as String? ?? RemoteErrorCode.controlBusy)
              : null;
          answer.complete(next);
        }
    }
  }

  /// Asks for the controller lease; with [takeover] it is taken from another
  /// viewer (after the user confirmed that). Throws [RemoteAccessException]
  /// with `CONTROL_BUSY` (or `FEATURE_OFF` for a view-only grant).
  Future<void> requestControl({bool takeover = false}) async {
    if (_dead) throw const RemoteAccessException(RemoteErrorCode.linkClosed);
    if (control.value.holding) return;
    final pending = _answer;
    final answer = pending != null && !pending.isCompleted
        ? pending
        : (_answer = Completer<RemoteAttachControl>());
    if (!identical(answer, pending)) {
      await channel.sendControl({
        't': 'control',
        'action': 'request',
        'takeover': takeover,
      });
    }
    final RemoteAttachControl result;
    try {
      result = await answer.future.timeout(answerTimeout);
    } on TimeoutException {
      throw const RemoteAccessException(RemoteErrorCode.targetTimeout);
    }
    if (!result.holding) {
      throw RemoteAccessException(_deniedCode ?? RemoteErrorCode.controlBusy);
    }
  }

  /// Gives the lease back; this viewer becomes view-only.
  Future<void> releaseControl() async {
    if (_dead || !control.value.holding) return;
    control.value = const RemoteAttachControl(holding: false, holder: 'none');
    await channel.sendControl({'t': 'control', 'action': 'release'});
  }

  void _sendControl(Map<String, Object?> message) {
    if (_dead || channel.isClosed) return;
    unawaited(channel.sendControl(message).catchError((Object _) {}));
  }

  // ----------------------------------------------------------------- input

  /// Key, mouse and wheel input goes to the target only while this viewer
  /// holds the lease; otherwise it is dropped (the pane shows "View only").
  /// Size requests are never sent: the target's view owns the size.
  @override
  void send(List<Object> values) {
    if (_dead || !control.value.holding || values.isEmpty) return;
    switch (values) {
      case ['key', final int sym, final int down]:
        _sendControl({'t': 'key', 'keysym': sym, 'down': down != 0});
      case ['mouse', final int x, final int y, final int buttons]:
        _sendControl({'t': 'mouse', 'x': x, 'y': y, 'buttons': buttons});
      case ['wheel', final int x, final int y, final int dx, final int dy]:
        _sendControl({'t': 'wheel', 'x': x, 'y': y, 'dx': dx, 'dy': dy});
    }
  }

  @override
  void paste(String text, {bool automatic = false}) {
    if (utf8.encode(text).length > desktopClipboardMaxBytes) {
      throw FormatException(currentL10n.clipboardIsLimitedTo64Kib);
    }
    if (!control.value.holding) {
      throw FormatException(currentL10n.remoteDesktopViewOnlyInput);
    }
    final message = {'t': 'paste', 'text': text};
    // One CTRL frame carries at most 32 KiB of JSON.
    if (utf8.encode(jsonEncode(message)).length >
        DesktopAttachCodec.maxRecordBytes) {
      throw FormatException(currentL10n.remoteDesktopPasteTooLarge);
    }
    if (_dead) return;
    _sendControl(message);
    if (!automatic) clipboardSync.sent(text);
  }

  @override
  void offerClipboardText(String text) {}

  // ----------------------------------------------------------------- close

  void _onClosed(String reason) {
    if (_dead) return;
    _dead = true;
    _closeReason ??= reason;
    _assembler.close();
    final answer = _answer;
    if (answer != null && !answer.isCompleted) {
      answer.completeError(
        const RemoteAccessException(RemoteErrorCode.linkClosed),
      );
    }
    if (control.value.holding) {
      control.value = RemoteAttachControl(
        holding: false,
        holder: control.value.holder == 'you' ? 'none' : control.value.holder,
      );
    }
    unawaited(_control.cancel());
    unawaited(_data.cancel());
    if (state != 'disconnected') {
      state = 'disconnected';
      final code = _closeReason ?? RemoteAttachCloseCode.closed;
      error =
          describeClose?.call(code) ?? currentL10n.theRemoteDesktopInTheMain;
      if (!_disposedMirror) notifyListeners();
    }
  }

  /// Detaches: the session keeps running on the target.
  @override
  Future<void> close() async {
    if (!_dead && !channel.isClosed) {
      _closeReason ??= RemoteAttachCloseCode.detached;
      try {
        await channel.close(RemoteAttachCloseCode.detached);
      } on Object {
        // Gone already.
      }
    }
    _onClosed(RemoteAttachCloseCode.detached);
  }

  @override
  void dispose() {
    if (!_dead) {
      // Detach; nothing is told to listeners any more.
      _closeReason ??= RemoteAttachCloseCode.detached;
      if (!channel.isClosed) {
        unawaited(
          channel
              .close(RemoteAttachCloseCode.detached)
              .catchError((Object _) {}),
        );
      }
      _disposedMirror = true;
      _onClosed(RemoteAttachCloseCode.detached);
    }
    _disposedMirror = true;
    unawaited(_frames.close());
    super.dispose();
  }
}
