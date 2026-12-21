import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:aterm_client/desktop/direct/rdp_pump.dart';
import 'package:flutter_test/flutter_test.dart';

/// A fake engine whose clock advances by [pollMicros] per poll.
class _Engine {
  _Engine({this.queued = 0, this.pollMicros = 10, this.failAt});
  int queued, pollMicros;
  final int? failAt;
  int polls = 0, pendingCalls = 0, now = 0;

  int poll() {
    polls++;
    now += pollMicros;
    if (failAt == polls) return 0;
    if (queued > 0) queued--;
    return 1;
  }

  int pending() {
    pendingCalls++;
    return queued > 0 ? 1 : 0;
  }
}

/// The worker's packing before rdp_pump: row copies, then alpha per byte.
Uint8List _reference(Uint8List source, int stride, int x, int y, int w, int h) {
  final bytes = Uint8List(w * h * 4);
  for (var row = 0; row < h; row++) {
    final from = (y + row) * stride + x * 4;
    bytes.setRange(row * w * 4, (row + 1) * w * 4, source, from);
  }
  for (var i = 3; i < bytes.length; i += 4) {
    bytes[i] = 255;
  }
  return bytes;
}

Uint8List _random(Random random, int length) =>
    Uint8List.fromList(List.generate(length, (_) => random.nextInt(256)));

void main() {
  group('rdpDrain', () {
    test('drains everything an engine reports pending', () {
      final engine = _Engine(queued: 40);
      final drained = rdpDrain(
        poll: engine.poll,
        pending: engine.pending,
        elapsedMicroseconds: () => engine.now,
      );
      expect(drained, (result: 1, more: false));
      expect(engine.queued, 0);
      expect(engine.polls, 40);
    });

    test('an idle engine costs one poll and one pending check', () {
      final engine = _Engine();
      final drained = rdpDrain(
        poll: engine.poll,
        pending: engine.pending,
        elapsedMicroseconds: () => engine.now,
      );
      expect(drained, (result: 1, more: false));
      expect(engine.polls, 1);
      expect(engine.pendingCalls, 1);
    });

    test('yields when the budget is used up with input still pending', () {
      final engine = _Engine(queued: 100000, pollMicros: 1000);
      final drained = rdpDrain(
        poll: engine.poll,
        pending: engine.pending,
        elapsedMicroseconds: () => engine.now,
      );
      expect(drained, (result: 1, more: true));
      expect(engine.polls, rdpDrainBudget.inMicroseconds ~/ 1000);
    });

    test('a lost connection stops the drain at once', () {
      final engine = _Engine(queued: 50, failAt: 3);
      final drained = rdpDrain(
        poll: engine.poll,
        pending: engine.pending,
        elapsedMicroseconds: () => engine.now,
      );
      expect(drained, (result: 0, more: false));
      expect(engine.polls, 3);
      expect(engine.pendingCalls, 2);
    });

    test('an engine without pending gets a bounded burst', () {
      final idle = _Engine();
      expect(
        rdpDrain(
          poll: idle.poll,
          pending: null,
          elapsedMicroseconds: () => idle.now,
        ),
        (result: 1, more: false),
      );
      expect(idle.polls, rdpLegacyPollBurst);

      final busy = _Engine(queued: 100000, pollMicros: 4000);
      rdpDrain(
        poll: busy.poll,
        pending: null,
        elapsedMicroseconds: () => busy.now,
      );
      expect(busy.polls, 3, reason: 'the time budget also bounds the burst');

      final lost = _Engine(failAt: 2);
      expect(
        rdpDrain(
          poll: lost.poll,
          pending: null,
          elapsedMicroseconds: () => lost.now,
        ),
        (result: 0, more: false),
      );
      expect(lost.polls, 2);
    });
  });

  test('BGRA is rate-limited only while a texture shows the desktop', () {
    const short = Duration(milliseconds: 20);
    expect(rdpBgraDue(texture: false, since: short), isTrue);
    expect(rdpBgraDue(texture: false, since: null), isTrue);
    expect(rdpBgraDue(texture: true, since: null), isTrue);
    expect(rdpBgraDue(texture: true, since: short), isFalse);
    expect(rdpBgraDue(texture: true, since: rdpTextureBgraInterval), isTrue);
  });

  group('RdpDirtyRegion', () {
    test('the first rectangle and a size change cover the framebuffer', () {
      final dirty = RdpDirtyRegion();
      expect(dirty.take(), isNull);
      dirty.add(800, 600, 10, 10, 5, 5);
      expect(dirty.take(), (x: 0, y: 0, width: 800, height: 600));
      dirty.add(800, 600, 10, 10, 5, 5);
      expect(dirty.take(), (x: 10, y: 10, width: 5, height: 5));
      dirty.add(1024, 768, 0, 0, 0, 0);
      expect(dirty.take(), (x: 0, y: 0, width: 1024, height: 768));
      dirty.add(1024, 768, 0, 0, 0, 0);
      expect(dirty.isEmpty, isTrue);
      dirty.reset();
      dirty.add(1024, 768, 3, 4, 1, 1);
      expect(dirty.take(), (x: 0, y: 0, width: 1024, height: 768));
    });

    test('keeps the union of skipped rectangles, clipped', () {
      final dirty = RdpDirtyRegion()..add(100, 80, 0, 0, 0, 0);
      dirty.take();
      dirty.add(100, 80, 10, 20, 5, 5);
      dirty.add(100, 80, 0, 0, 0, 0);
      dirty.add(100, 80, 40, 2, 10, 3);
      dirty.add(100, 80, 95, 70, 20, 20);
      expect(dirty.take(), (x: 10, y: 2, width: 90, height: 78));
      expect(dirty.take(), isNull);
      dirty.add(100, 80, 120, 0, 5, 5);
      expect(dirty.isEmpty, isTrue);
    });

    test('a resize while frames are skipped sends the new size whole', () {
      final dirty = RdpDirtyRegion()..add(100, 80, 0, 0, 100, 80);
      dirty.take();
      dirty.add(100, 80, 1, 1, 2, 2);
      dirty.add(60, 40, 0, 0, 60, 40);
      dirty.add(60, 40, 5, 5, 1, 1);
      expect(dirty.take(), (x: 0, y: 0, width: 60, height: 40));
    });
  });

  group('RdpBgraPacker', () {
    test('matches the per-byte packing for any region and stride', () {
      final random = Random(7);
      const w = 37, h = 23, stride = w * 4 + 12;
      final source = _random(random, stride * h);
      final packer = RdpBgraPacker();
      for (final (x, y, rw, rh) in [
        (0, 0, w, h),
        (0, 0, 1, 1),
        (3, 5, 1, 7),
        (5, 2, 3, 3),
        (0, 4, w, 9),
        (36, 22, 1, 1),
        (11, 0, 26, 23),
      ]) {
        expect(
          packer.pack(source, stride, x, y, rw, rh),
          _reference(source, stride, x, y, rw, rh),
          reason: '($x, $y, $rw, $rh)',
        );
      }
    });

    test('copies contiguous rows at once and transfers only the region', () {
      final random = Random(11);
      const w = 64, h = 16, stride = w * 4;
      final source = _random(random, stride * h);
      final original = Uint8List.fromList(source);
      final packer = RdpBgraPacker();
      // Grow the reused buffer first, so the next region is a smaller view.
      packer.pack(source, stride, 0, 0, w, h);
      final packed = packer.pack(source, stride, 0, 3, w, 5);
      final expected = _reference(source, stride, 0, 3, w, 5);
      expect(packed, expected);
      final received = TransferableTypedData.fromList([packed])
          .materialize()
          .asUint8List();
      expect(received, expected);
      expect(source, original, reason: 'the framebuffer is not modified');
    });
  });

  test('presenting every tick and sending the union later loses nothing', () {
    final random = Random(3);
    var w = 48, h = 32;
    var screen = _random(random, w * h * 4);
    // What the main isolate shows: only ever built from frame messages.
    Uint8List? shown;
    int shownWidth = 0, shownHeight = 0;
    final dirty = RdpDirtyRegion();
    final packer = RdpBgraPacker();
    var pending = false;

    void send() {
      final region = dirty.take();
      if (region == null) return;
      final full =
          region.x == 0 &&
          region.y == 0 &&
          region.width == w &&
          region.height == h;
      // The main isolate rejects a partial frame for another desktop size.
      expect(full || (shownWidth == w && shownHeight == h), isTrue);
      final bytes = packer.pack(
        screen,
        w * 4,
        region.x,
        region.y,
        region.width,
        region.height,
      );
      if (full) {
        shown = Uint8List.fromList(bytes);
        shownWidth = w;
        shownHeight = h;
      } else {
        for (var row = 0; row < region.height; row++) {
          shown!.setRange(
            ((region.y + row) * w + region.x) * 4,
            ((region.y + row) * w + region.x + region.width) * 4,
            bytes,
            row * region.width * 4,
          );
        }
      }
      pending = true;
    }

    for (var tick = 0; tick < 400; tick++) {
      if (tick == 150) {
        w = 40;
        h = 30;
        screen = _random(random, w * h * 4);
        dirty.add(w, h, 0, 0, w, h);
      } else if (random.nextInt(3) > 0) {
        final x = random.nextInt(w), y = random.nextInt(h);
        final rw = 1 + random.nextInt(w - x), rh = 1 + random.nextInt(h - y);
        for (var row = y; row < y + rh; row++) {
          for (var i = (row * w + x) * 4; i < (row * w + x + rw) * 4; i++) {
            screen[i] = random.nextInt(256);
          }
        }
        dirty.add(w, h, x, y, rw, rh);
      } else {
        dirty.add(w, h, 0, 0, 0, 0);
      }
      if (pending && random.nextInt(4) == 0) pending = false;
      if (!pending) send();
    }
    pending = false;
    send();
    expect(shownWidth, w);
    expect(shown, _reference(screen, w * 4, 0, 0, w, h));
  });
}
