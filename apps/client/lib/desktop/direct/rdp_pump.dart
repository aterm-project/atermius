// Pure helpers for the RDP worker isolate in rdp_io.dart: how often and how
// long it drives the native engine, and how framebuffer changes reach the
// main isolate. Kept free of FFI so the policies can be unit tested.

import 'dart:math' as math;
import 'dart:typed_data';

/// Delay between worker ticks while the engine is idle. Dart timers cannot
/// wake on the engine's socket, so this bounds the latency of input that
/// arrives while the worker sleeps; an idle tick costs a few cheap FFI calls.
const rdpTickPeriod = Duration(milliseconds: 8);

/// Longest a tick keeps handing queued input to the engine before it yields
/// to commands from the main isolate and presents what it has decoded.
const rdpDrainBudget = Duration(milliseconds: 10);

/// Polls per tick for an engine without `aterm_rdp_pending`.
const rdpLegacyPollBurst = 8;

/// Shortest gap between BGRA frames while an external texture shows the
/// desktop. The BGRA copy then only feeds tab previews, mirrors and the
/// image fallback, so about 10 frames per second spares the main isolate.
const rdpTextureBgraInterval = Duration(milliseconds: 100);

/// Hands queued input to the engine for one worker tick.
///
/// `aterm_rdp_poll` handles at most one PDU per call and returns 1 both when
/// it handled one and when nothing was waiting (anything else means the
/// connection ended). One call per tick capped a session at about 60 PDUs a
/// second, and graphics channel data comes in PDUs of at most 1600 bytes, so
/// a large screen change took seconds to arrive.
///
/// With [pending] (`aterm_rdp_pending`: 1 while an engine event is
/// signalled) the tick polls until nothing is pending or [budget] is used
/// up, which costs one extra call when idle. An older engine cannot say
/// whether anything is pending, and neither the return value, the call time
/// nor the frame revision (a large update changes nothing until its last
/// PDU) tells reliably; it gets a fixed burst of [legacyBurst] polls, since
/// an idle poll is one zero-timeout wait and costs microseconds.
///
/// Stops at the first result other than 1 so the caller handles a lost
/// connection once. `more` is true when the budget ran out with input still
/// pending, so the caller can continue without sleeping a whole period.
({int result, bool more}) rdpDrain({
  required int Function() poll,
  required int Function()? pending,
  required int Function() elapsedMicroseconds,
  Duration budget = rdpDrainBudget,
  int legacyBurst = rdpLegacyPollBurst,
}) {
  final limit = budget.inMicroseconds;
  var result = poll();
  if (pending == null) {
    for (
      var calls = 1;
      result == 1 && calls < legacyBurst && elapsedMicroseconds() < limit;
      calls++
    ) {
      result = poll();
    }
    return (result: result, more: false);
  }
  while (result == 1 && pending() == 1) {
    if (elapsedMicroseconds() >= limit) return (result: result, more: true);
    result = poll();
  }
  return (result: result, more: false);
}

/// Whether the worker may send the accumulated BGRA region now: always
/// without an external texture, otherwise at most once per
/// [rdpTextureBgraInterval]. [since] is the time since the last BGRA frame,
/// null before the first.
bool rdpBgraDue({required bool texture, required Duration? since}) =>
    !texture || since == null || since >= rdpTextureBgraInterval;

/// The union of the framebuffer changes the main isolate has not received.
///
/// `aterm_rdp_frame_ex` hands each dirty rectangle out once, while the worker
/// may skip a BGRA frame (the main isolate is still applying the previous
/// one, or the external texture already shows the change); the skipped
/// rectangles are kept here for the next frame. A framebuffer of another
/// size makes the whole new framebuffer dirty: the main isolate only applies
/// a partial frame onto a desktop of the same size.
class RdpDirtyRegion {
  int _width = -1, _height = -1;
  int _left = 0, _top = 0, _right = 0, _bottom = 0;

  bool get isEmpty => _right <= _left || _bottom <= _top;

  /// Adds the changed rectangle ([x], [y], [w], [h]) of a [width] x [height]
  /// framebuffer, clipped to it. An empty rectangle still records the size.
  void add(int width, int height, int x, int y, int w, int h) {
    if (width != _width || height != _height) {
      _width = width;
      _height = height;
      _left = _top = 0;
      _right = width;
      _bottom = height;
      return;
    }
    final left = math.max(x, 0), top = math.max(y, 0);
    final right = math.min(x + w, width), bottom = math.min(y + h, height);
    if (right <= left || bottom <= top) return;
    if (isEmpty) {
      _left = left;
      _top = top;
      _right = right;
      _bottom = bottom;
      return;
    }
    _left = math.min(_left, left);
    _top = math.min(_top, top);
    _right = math.max(_right, right);
    _bottom = math.max(_bottom, bottom);
  }

  /// The union, which is then cleared, or null when nothing changed. The
  /// size is kept, so later rectangles of the same framebuffer stay partial.
  ({int x, int y, int width, int height})? take() {
    if (isEmpty) return null;
    final region = (
      x: _left,
      y: _top,
      width: _right - _left,
      height: _bottom - _top,
    );
    _left = _top = _right = _bottom = 0;
    return region;
  }

  /// Forgets the size as well, so the next rectangle covers the whole
  /// framebuffer (a new connection).
  void reset() {
    _width = _height = -1;
    _left = _top = _right = _bottom = 0;
  }
}

// 0xFF in byte 3 of every 32-bit lane: the alpha of a BGRA pixel whatever
// the host byte order.
final _opaque =
    (Uint8List(16)
          ..[3] = 255
          ..[7] = 255
          ..[11] = 255
          ..[15] = 255)
        .buffer
        .asInt32x4List()[0];

/// Packs framebuffer regions into opaque BGRA for the main isolate.
///
/// GDI orders can leave the alpha byte undefined, and Flutter decodes BGRA as
/// premultiplied, so every pixel gets alpha 255. The copy goes into a buffer
/// reused across frames (a fresh multi-megabyte buffer per frame costs more
/// in page faults than the copy itself) and alpha is set four pixels at a
/// time.
class RdpBgraPacker {
  Uint8List _scratch = Uint8List(0);

  /// The region ([x], [y], [width], [height]) of [source], BGRA rows of
  /// [stride] bytes, as tightly packed rows with alpha 255. The result is a
  /// view of a buffer the next call overwrites: transfer or copy it first.
  Uint8List pack(
    Uint8List source,
    int stride,
    int x,
    int y,
    int width,
    int height,
  ) {
    final row = width * 4, length = row * height;
    if (_scratch.length < length) _scratch = Uint8List(length);
    final bytes = Uint8List.sublistView(_scratch, 0, length);
    final from = y * stride + x * 4;
    if (row == stride) {
      // Whole rows are contiguous in the framebuffer: one copy.
      bytes.setRange(0, length, source, from);
    } else {
      for (var i = 0; i < height; i++) {
        bytes.setRange(i * row, (i + 1) * row, source, from + i * stride);
      }
    }
    final vectors = length >> 4;
    final wide = _scratch.buffer.asInt32x4List(0, vectors);
    for (var i = 0; i < vectors; i++) {
      wide[i] = wide[i] | _opaque;
    }
    for (var i = (vectors << 4) + 3; i < length; i += 4) {
      bytes[i] = 255;
    }
    return bytes;
  }
}
