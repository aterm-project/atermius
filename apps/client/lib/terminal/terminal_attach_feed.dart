// One subscriber of a live terminal, shared by the live-window broker
// (live_terminal_window_native.dart) and remote terminal attach (design §9,
// "Terminal attach on A"): subscribe to the output FIRST, then snapshot the
// history and sequence, so nothing printed in between is lost or repeated;
// bound what a subscriber may type; and bound what it may fall behind.
import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import '../console/local_console_contract.dart';
import 'mirrored_terminal.dart';

/// What a mirrored terminal had printed when a subscriber joined.
class MirroredTerminalSnapshot {
  const MirroredTerminalSnapshot({
    required this.sequence,
    required this.history,
    required this.truncated,
    required this.columns,
    required this.rows,
  });

  /// Sequence of the last chunk in [history]; live chunks continue after it.
  final int sequence;
  final List<String> history;
  final bool truncated;
  final int columns;
  final int rows;
}

/// One chunk of raw serial output with its feed sequence.
class RawTerminalChunk {
  const RawTerminalChunk(this.sequence, this.bytes);
  final int sequence;
  final Uint8List bytes;
}

/// What a raw byte ring held when a subscriber joined.
class RawTerminalSnapshot {
  const RawTerminalSnapshot({required this.sequence, required this.bytes});
  final int sequence;
  final Uint8List bytes;
}

/// A live subscription plus the snapshot taken right after subscribing.
final class TerminalAttachFeed<C, S> {
  TerminalAttachFeed._(this._subscription, this.snapshot);

  final StreamSubscription<C> _subscription;

  /// Everything before the first live chunk this feed delivers.
  final S snapshot;

  bool _cancelled = false;
  bool get cancelled => _cancelled;

  Future<void> cancel() {
    _cancelled = true;
    return _subscription.cancel();
  }

  /// Text output of a [MirroredTerminal]. Its output stream is synchronous
  /// and both steps run in one synchronous block, so no chunk can fall
  /// between the subscription and the snapshot (no gap) or be in both (no
  /// duplicate): every delivered chunk has `sequence > snapshot.sequence`.
  static TerminalAttachFeed<MirroredTerminalChunk, MirroredTerminalSnapshot>
  mirrored(
    MirroredTerminal terminal, {
    required void Function(MirroredTerminalChunk chunk) onChunk,
    void Function()? onDone,
    void Function(Object error)? onError,
  }) {
    final subscription = terminal.mirroredOutput.listen(
      onChunk,
      onDone: onDone,
      onError: (Object error) => onError?.call(error),
    );
    final snapshot = MirroredTerminalSnapshot(
      sequence: terminal.sequence,
      history: terminal.history,
      truncated: terminal.historyTruncated,
      columns: terminal.viewWidth,
      rows: terminal.viewHeight,
    );
    return TerminalAttachFeed._(subscription, snapshot);
  }

  /// Raw bytes of a serial console ([LocalConsoleRawBytes]): subscribe to
  /// [LocalConsoleRawBytes.rawOutput] first, then take its ring. Chunks
  /// added before the subscription are in the ring and never delivered;
  /// chunks added after it are delivered and numbered from the ring's
  /// sequence on.
  static TerminalAttachFeed<Uint8List, RawTerminalSnapshot> raw(
    LocalConsoleRawBytes source, {
    required void Function(RawTerminalChunk chunk) onChunk,
    void Function()? onDone,
    void Function(Object error)? onError,
  }) {
    var next = 0;
    final subscription = source.rawOutput.listen(
      (bytes) => onChunk(RawTerminalChunk(++next, bytes)),
      onDone: onDone,
      onError: (Object error) => onError?.call(error),
    );
    final history = source.rawHistory();
    next = history.sequence;
    return TerminalAttachFeed._(
      subscription,
      RawTerminalSnapshot(sequence: history.sequence, bytes: history.bytes),
    );
  }
}

/// Input limits of one subscriber.
class TerminalInputCaps {
  const TerminalInputCaps({
    required this.maxFrameBytes,
    required this.maxBytesPerSecond,
    this.maxMessagesPerSecond,
  });

  /// The live-window broker: 64 KiB per message, 256 KiB and 512 messages
  /// per second.
  static const liveWindow = TerminalInputCaps(
    maxFrameBytes: 64 * 1024,
    maxBytesPerSecond: 256 * 1024,
    maxMessagesPerSecond: 512,
  );

  /// Remote attach (protocol §14.2): 8 KiB per DATA frame, 64 KiB/s.
  static const remote = TerminalInputCaps(
    maxFrameBytes: 8 * 1024,
    maxBytesPerSecond: 64 * 1024,
  );

  final int maxFrameBytes;
  final int maxBytesPerSecond;
  final int? maxMessagesPerSecond;
}

enum TerminalInputVerdict {
  accepted,

  /// One message is larger than [TerminalInputCaps.maxFrameBytes].
  frameTooLarge,

  /// The bytes of this one-second window are used up.
  overRate,
}

/// Counts input in fixed one-second windows.
class TerminalInputMeter {
  TerminalInputMeter(this.caps, {DateTime Function()? now})
    : _now = now ?? DateTime.now {
    _window = _now();
  }

  final TerminalInputCaps caps;
  final DateTime Function() _now;
  late DateTime _window;
  int _bytes = 0, _messages = 0;

  void _roll() {
    final now = _now();
    if (now.difference(_window) >= const Duration(seconds: 1)) {
      _window = now;
      _bytes = 0;
      _messages = 0;
    }
  }

  /// Counts one message of any type; false over the message rate.
  bool countMessage() {
    _roll();
    final limit = caps.maxMessagesPerSecond;
    return limit == null || ++_messages <= limit;
  }

  /// Counts [bytes] of input. [frameTooLarge] and [overRate] still count
  /// them when [commitOverRate] is true (the broker closes either way);
  /// otherwise an [overRate] message is not counted, so the caller can wait
  /// for the next window ([untilNextWindow]) and try again.
  TerminalInputVerdict admit(int bytes, {bool commitOverRate = false}) {
    _roll();
    if (bytes > caps.maxFrameBytes) {
      if (commitOverRate) _bytes += bytes;
      return TerminalInputVerdict.frameTooLarge;
    }
    if (_bytes + bytes > caps.maxBytesPerSecond) {
      if (commitOverRate) _bytes += bytes;
      return TerminalInputVerdict.overRate;
    }
    _bytes += bytes;
    return TerminalInputVerdict.accepted;
  }

  Duration get untilNextWindow {
    final left = const Duration(seconds: 1) - _now().difference(_window);
    return left.isNegative ? Duration.zero : left;
  }
}

/// Output handed to a subscriber and not yet taken by it: the live-window
/// broker counts what the window has not acknowledged, remote attach what is
/// still waiting for the viewer's credit. A subscriber over the bound is
/// dropped ("never block the session"): the window reconnects, a remote
/// viewer gets `SLOW_CONSUMER` and can attach again.
class TerminalOutputBacklog {
  TerminalOutputBacklog({this.maxBytes = 512 * 1024, this.maxEntries});

  final int maxBytes;
  final int? maxEntries;
  final Queue<({int sequence, int bytes})> _entries = Queue();
  int _bytes = 0;

  int get bytes => _bytes;
  int get length => _entries.length;
  bool get isEmpty => _entries.isEmpty;

  /// Adds one entry, or returns false (recording nothing) when it would go
  /// over [maxBytes] or [maxEntries].
  bool tryAdd(int sequence, int bytes) {
    final limit = maxEntries;
    if (_bytes + bytes > maxBytes || (limit != null && length >= limit)) {
      return false;
    }
    _entries.addLast((sequence: sequence, bytes: bytes));
    _bytes += bytes;
    return true;
  }

  /// Releases every entry up to and including [sequence].
  void acknowledge(int sequence) {
    while (_entries.isNotEmpty && _entries.first.sequence <= sequence) {
      _bytes -= _entries.removeFirst().bytes;
    }
  }

  void clear() {
    _entries.clear();
    _bytes = 0;
  }
}
