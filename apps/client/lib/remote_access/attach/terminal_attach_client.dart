// Requester side of `attach.terminal` / `spawn.console` (design §9,
// "Terminal adapter on C"): a LocalConsole over an accepted channel, so an
// ordinary terminal tab shows a session of another device. Input is sent
// only while this side holds the controller lease (otherwise it is dropped
// and the pane shows "View only"), in frames of at most 8 KiB and at most
// 64 KiB/s. close() only detaches; the session keeps running on the target.
import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';

import '../../console/local_console_contract.dart';
import '../../terminal/terminal_attach_feed.dart';
import '../contracts.dart';
import 'terminal_attach_handler.dart' show RemoteAttachCloseCode;

/// Who holds the controller lease, as this viewer last heard it.
@immutable
class RemoteAttachControl {
  const RemoteAttachControl({required this.holding, required this.holder});

  /// This viewer may type.
  final bool holding;

  /// `local`, `you`, `other` or `none` (protocol §14.2).
  final String holder;

  @override
  bool operator ==(Object other) =>
      other is RemoteAttachControl &&
      other.holding == holding &&
      other.holder == holder;

  @override
  int get hashCode => Object.hash(holding, holder);
}

class RemoteAttachedConsole implements LocalConsole, LocalConsoleRawBytes {
  RemoteAttachedConsole(
    this.channel, {
    required this.raw,
    this.answerTimeout = const Duration(seconds: 10),
    this.maxQueuedInputBytes = 256 * 1024,
    TerminalInputCaps caps = TerminalInputCaps.remote,
  }) : _meter = TerminalInputMeter(caps, now: clock.now),
       control = ValueNotifier(
         RemoteAttachControl(
           holding: channel.info['controller'] == 'you',
           holder: _holderOf(channel.info['controller']),
         ),
       ) {
    final columns = channel.info['columns'], rows = channel.info['rows'];
    if (columns is int && rows is int) {
      size.value = (columns: columns, rows: rows);
    }
    final protocol = channel.info['protocol'];
    this.protocol = RemoteSessionProtocol.values
        .where((value) => value.name == protocol)
        .firstOrNull;
    _decoder = const Utf8Decoder(allowMalformed: true)
        .startChunkedConversion(_StringSink(_text));
    _data = channel.data.listen(
      _onData,
      onError: (Object _) {},
      onDone: _finishOutput,
    );
    _control = channel.control.listen(_onControl, onError: (Object _) {});
    unawaited(
      channel.done.then(_onClosed, onError: (Object _) => _onClosed('')),
    );
  }

  final RemoteChannel channel;

  /// Serial session in `raw` encoding: [rawOutput] carries the port bytes.
  final bool raw;
  final Duration answerTimeout;
  final int maxQueuedInputBytes;

  /// The session's protocol from ACCEPT (`ssh`, `console`, `serial`, …).
  late final RemoteSessionProtocol? protocol;

  final ValueNotifier<RemoteAttachControl> control;

  /// The target's authoritative size (ACCEPT, then CTRL `size`).
  final ValueNotifier<({int columns, int rows})?> size = ValueNotifier(null);

  /// The session title (CTRL `title`).
  final ValueNotifier<String?> title = ValueNotifier(null);

  /// CTRL messages attach does not handle itself: the connect state and
  /// prompts of a `spawn.session` (protocol §14.8).
  Stream<Map<String, Object?>> get otherControl => _other.stream;
  // Synchronous, so a CTRL message is handled before a CLOSE that follows it.
  final _other = StreamController<Map<String, Object?>>.broadcast(sync: true);

  /// Set by the tab while it renders output: whatever the terminal answers
  /// on its own (device attribute queries and the like) is not typed into
  /// the remote session, which already answered on the target.
  bool renderingOutput = false;

  final TerminalInputMeter _meter;
  late final StreamSubscription<Uint8List> _data;
  late final StreamSubscription<Map<String, Object?>> _control;
  late final ByteConversionSink _decoder;
  final _text = StreamController<String>();
  final _raw = LocalConsoleRawRing();
  final _exit = Completer<int>();
  final Queue<Uint8List> _input = Queue();
  int _queuedBytes = 0;
  bool _pumping = false;
  bool _closed = false;
  int? _endedExitCode;
  int? _liveSequence;
  ({int columns, int rows})? _requestedSize;
  ({int columns, int rows})? _sentSize;
  Completer<RemoteAttachControl>? _answer;
  String? _deniedCode;

  /// Why the channel closed (`ended`, `detached`, `replaced`, an error
  /// code…); null while open.
  String? get closeReason => _closeReason;
  String? _closeReason;

  /// The exit code from CTRL `ended`, if the session reported one.
  int? get endedExitCode => _endedExitCode;

  /// The sequence from CTRL `live`: history ends here.
  int? get liveSequence => _liveSequence;

  bool get isClosed => _closed;

  static String _holderOf(Object? value) =>
      const {'local', 'you', 'other', 'none'}.contains(value)
      ? value as String
      : 'none';

  @override
  Stream<String> get output => _text.stream;

  @override
  Future<int> get exitCode => _exit.future;

  @override
  Stream<Uint8List> get rawOutput => _raw.stream;

  @override
  int get rawSequence => _raw.sequence;

  @override
  ({Uint8List bytes, int sequence}) rawHistory() => _raw.history();

  void _onData(Uint8List bytes) {
    if (bytes.isEmpty) return;
    if (raw) _raw.add(bytes);
    _decoder.add(bytes);
  }

  void _finishOutput() {
    try {
      _decoder.close();
    } catch (_) {}
    if (!_text.isClosed) unawaited(_text.close());
    unawaited(_raw.close());
  }

  void _onControl(Map<String, Object?> message) {
    switch (message['t']) {
      case 'live':
        final sequence = message['sequence'];
        if (sequence is int) _liveSequence = sequence;
      case 'size':
        final columns = message['columns'], rows = message['rows'];
        if (columns is int &&
            rows is int &&
            columns > 0 &&
            columns <= 500 &&
            rows > 0 &&
            rows <= 300) {
          size.value = (columns: columns, rows: rows);
        }
      case 'title':
        final text = message['text'];
        if (text is String) {
          title.value = text.length > 256 ? text.substring(0, 256) : text;
        }
      case 'ended':
        final code = message['exit_code'];
        if (code is int) _endedExitCode = code;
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
        final wasHolding = control.value.holding;
        control.value = next;
        if (!next.holding) {
          _input.clear();
          _queuedBytes = 0;
        } else if (!wasHolding) {
          _sendPendingResize();
        }
        final answer = _answer;
        if (answer != null &&
            !answer.isCompleted &&
            (state == 'granted' || state == 'denied')) {
          _deniedCode = state == 'denied'
              ? (message['code'] as String? ?? RemoteErrorCode.controlBusy)
              : null;
          answer.complete(next);
        }
      default:
        if (!_other.isClosed) _other.add(message);
    }
  }

  void _onClosed(String reason) {
    _closed = true;
    _closeReason = reason;
    _input.clear();
    _queuedBytes = 0;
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
    if (!_other.isClosed) unawaited(_other.close());
    if (!_exit.isCompleted) {
      _exit.complete(
        reason == RemoteAttachCloseCode.ended ? (_endedExitCode ?? 0) : -1,
      );
    }
  }

  /// Sends a CTRL message on the channel (a prompt answer or retry of a
  /// `spawn.session`). Does nothing once the channel is closed.
  Future<void> sendControl(Map<String, Object?> message) async {
    if (_closed || channel.isClosed) return;
    try {
      await channel.sendControl(message);
    } on Object {
      // Closed meanwhile.
    }
  }

  @override
  void input(String text) {
    if (text.isEmpty) return;
    inputBytes(Uint8List.fromList(utf8.encode(text)));
  }

  @override
  void inputBytes(Uint8List bytes) {
    if (_closed || renderingOutput || bytes.isEmpty) return;
    // View only: what is typed goes nowhere (protocol §14.2).
    if (!control.value.holding) return;
    if (_queuedBytes + bytes.length > maxQueuedInputBytes) return;
    final frame = _meter.caps.maxFrameBytes;
    for (var offset = 0; offset < bytes.length; offset += frame) {
      final end = offset + frame < bytes.length ? offset + frame : bytes.length;
      _input.addLast(Uint8List.sublistView(bytes, offset, end));
    }
    _queuedBytes += bytes.length;
    unawaited(_pump());
  }

  Future<void> _pump() async {
    if (_pumping) return;
    _pumping = true;
    try {
      while (_input.isNotEmpty && !_closed) {
        final chunk = _input.first;
        if (_meter.admit(chunk.length) == TerminalInputVerdict.overRate) {
          await Future<void>.delayed(_meter.untilNextWindow);
          continue;
        }
        _input.removeFirst();
        _queuedBytes -= chunk.length;
        await channel.send(Uint8List.fromList(chunk));
      }
    } on Object {
      _input.clear();
      _queuedBytes = 0;
    } finally {
      _pumping = false;
    }
  }

  @override
  void resize(int columns, int rows) {
    if (columns < 1 || rows < 1) return;
    _requestedSize = (
      columns: columns > 500 ? 500 : columns,
      rows: rows > 300 ? 300 : rows,
    );
    // Only the lease holder's size can apply (and only while the target's
    // tab is hidden, unless it took the size); a viewer keeps the target's
    // size.
    if (control.value.holding) _sendPendingResize();
  }

  /// "Fit to this window" (or typing here): the target applies this view's
  /// [columns]×[rows] also while its own tab is shown, and keeps applying
  /// this view's sizes until its user takes the size back (protocol §14.2
  /// `resize` with `take`). Only the lease holder can take it.
  void takeSize(int columns, int rows) {
    if (_closed || !control.value.holding || columns < 1 || rows < 1) return;
    final requested = (
      columns: columns > 500 ? 500 : columns,
      rows: rows > 300 ? 300 : rows,
    );
    _requestedSize = requested;
    _sentSize = requested;
    unawaited(
      channel
          .sendControl({
            't': 'resize',
            'columns': requested.columns,
            'rows': requested.rows,
            'take': true,
          })
          .catchError((Object _) {}),
    );
  }

  void _sendPendingResize() {
    final requested = _requestedSize;
    if (requested == null || _closed || requested == _sentSize) return;
    _sentSize = requested;
    unawaited(
      channel
          .sendControl({
            't': 'resize',
            'columns': requested.columns,
            'rows': requested.rows,
          })
          .catchError((Object _) {}),
    );
  }

  /// Asks for the controller lease. With [takeover] it is taken from another
  /// viewer (after the user confirmed that). Throws [RemoteAccessException]
  /// with `CONTROL_BUSY` (or `FEATURE_OFF` for a view-only grant) when
  /// denied.
  Future<void> requestControl({bool takeover = false}) async {
    if (_closed) {
      throw const RemoteAccessException(RemoteErrorCode.linkClosed);
    }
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
    if (_closed || !control.value.holding) return;
    control.value = const RemoteAttachControl(holding: false, holder: 'none');
    _input.clear();
    _queuedBytes = 0;
    _sentSize = null;
    await channel.sendControl({'t': 'control', 'action': 'release'});
  }

  /// Detaches: the session keeps running on the target.
  @override
  Future<void> close() async {
    if (!_closed && !channel.isClosed) {
      try {
        await channel.close(RemoteAttachCloseCode.detached);
      } on Object {
        // Gone already.
      }
    }
    await _data.cancel();
    _finishOutput();
    if (!_other.isClosed) unawaited(_other.close());
    if (!_exit.isCompleted) {
      _closed = true;
      _closeReason ??= RemoteAttachCloseCode.detached;
      _exit.complete(-1);
    }
  }
}

class _StringSink implements Sink<String> {
  _StringSink(this.target);
  final StreamController<String> target;

  @override
  void add(String data) {
    if (data.isNotEmpty && !target.isClosed) target.add(data);
  }

  @override
  void close() {}
}
