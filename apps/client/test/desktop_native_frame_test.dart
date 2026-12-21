import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:aterm_client/desktop/desktop_display.dart';
import 'package:aterm_client/desktop/desktop_frame_feed.dart';
import 'package:aterm_client/desktop/desktop_session.dart';
import 'package:aterm_client/desktop/direct/connection.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/l10n_fixture.dart';

Uint8List solid(int w, int h, int r, int g, int b) => Uint8List.fromList([
  for (var i = 0; i < w * h; i++) ...[b, g, r, 255],
]);

Future<int> pixel(ui.Image image, int x, int y) async {
  final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  return bytes.getUint32((y * image.width + x) * 4);
}

/// The desktop as [DesktopDisplay.paint] shows it: the image and the patches
/// over it.
Future<ByteData> painted(DesktopDisplay display) async {
  final recorder = ui.PictureRecorder();
  display.paint(ui.Canvas(recorder), includeCursor: false);
  final picture = recorder.endRecording();
  final size = display.size;
  final image = await picture.toImage(size.width.toInt(), size.height.toInt());
  picture.dispose();
  try {
    return (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  } finally {
    image.dispose();
  }
}

int at(ByteData pixels, DesktopDisplay display, int x, int y) =>
    pixels.getUint32((y * display.size.width.toInt() + x) * 4);

Future<void> merged(DesktopLayer layer) async {
  while (layer.merging != null) {
    await layer.merging;
  }
}

const red = 0xff0000ff, green = 0x00ff00ff, blue = 0x0000ffff;

class _Connection implements DirectDesktopConnection {
  final controller = StreamController<DesktopEvent>();
  @override
  Stream<DesktopEvent> get events => controller.stream;
  @override
  void send(List<Object> command) {}
  @override
  void paste(String text) {}
  @override
  Future<void> close() async {
    if (!controller.isClosed) await controller.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useAppLocaleFixture('en');

  test(
    'successive patches preserve untouched pixels and release recordings',
    () async {
      final display = DesktopDisplay();
      addTearDown(display.dispose);
      await display.frame(32, 24, solid(32, 24, 255, 0, 0));
      for (var x = 0; x < 32; x++) {
        await display.frame(
          32,
          24,
          solid(1, 12, 0, 255, 0),
          x: x,
          y: 12,
          regionWidth: 1,
          regionHeight: 12,
        );
        final layer = display.layer(0);
        expect(layer.settled, isTrue);
        final pixels = await painted(display);
        expect(at(pixels, display, x, 23), green);
        expect(at(pixels, display, x, 0), red);
        if (x < 31) expect(at(pixels, display, x + 1, 23), red);
      }
      await display.frame(32, 24, solid(32, 24, 0, 0, 255));
      expect(display.layer(0).patches, isEmpty);
      expect(await pixel(display.layer(0).image!, 0, 23), blue);
      expect(await pixel(display.layer(0).image!, 31, 0), blue);
    },
  );

  test(
    'full frame resize replaces the old desktop before another patch',
    () async {
      final display = DesktopDisplay();
      addTearDown(display.dispose);
      await display.frame(4, 4, solid(4, 4, 255, 0, 0));
      await display.frame(8, 2, solid(8, 2, 0, 0, 255));
      await display.frame(
        8,
        2,
        solid(1, 1, 0, 255, 0),
        x: 7,
        y: 1,
        regionWidth: 1,
        regionHeight: 1,
      );
      expect(display.size, const ui.Size(8, 2));
      expect(display.layer(0).settled, isTrue);
      final pixels = await painted(display);
      expect(at(pixels, display, 0, 0), blue);
      expect(at(pixels, display, 7, 1), green);
      final snapshot = display.layer(0).snapshot()!;
      expect((snapshot.width, snapshot.height), (8, 2));
      expect(await pixel(snapshot, 0, 0), blue);
      expect(await pixel(snapshot, 7, 1), green);
    },
  );

  test('closing while a frame decodes cannot publish a late image', () async {
    final display = DesktopDisplay();
    var notifications = 0;
    display.addListener(() => notifications++);
    await display.frame(4, 4, solid(4, 4, 255, 0, 0));
    final pending = display.frame(
      4,
      4,
      solid(2, 2, 0, 255, 0),
      regionWidth: 2,
      regionHeight: 2,
    );
    display.dispose();
    await pending;
    expect(notifications, 1);
    expect(display.layers, isEmpty);
  });

  // A patch used to be drawn with the whole previous screen into a new
  // full-size image: a full-screen rasterization per update, however small.
  // Patches now stay over the desktop image until a merge draws them in.
  group('patches', () {
    test('a patch after a full frame is in the snapshot', () async {
      final display = DesktopDisplay();
      addTearDown(display.dispose);
      await display.frame(8, 8, solid(8, 8, 255, 0, 0));
      final base = display.layer(0).image!;
      await display.frame(
        8,
        8,
        solid(2, 2, 0, 255, 0),
        x: 3,
        y: 3,
        regionWidth: 2,
        regionHeight: 2,
      );
      final layer = display.layer(0);
      // Nothing full-screen was drawn for the patch.
      expect(layer.image, same(base));
      expect(layer.patches, hasLength(1));
      expect(layer.merging, isNull);
      final snapshot = layer.snapshot()!;
      expect(layer.patches, isEmpty);
      // Mirrors clone the snapshot (takeDesktopSnapshot).
      final copy = snapshot.clone();
      addTearDown(copy.dispose);
      for (final (x, y, color) in [
        (3, 3, green),
        (4, 4, green),
        (2, 3, red),
        (5, 4, red),
        (0, 0, red),
        (7, 7, red),
      ]) {
        expect(await pixel(copy, x, y), color, reason: '($x, $y)');
      }
      expect(layer.snapshot(), same(snapshot));
    });

    test('many small patches stay bounded and merge in order', () async {
      final display = DesktopDisplay();
      addTearDown(display.dispose);
      await display.frame(16, 16, solid(16, 16, 255, 0, 0));
      final layer = display.layer(0);
      final added = <ui.Image>[];
      var merges = 0;
      Future<void>? last;
      // Every pixel twice: green, then blue over it.
      for (var i = 0; i < 512; i++) {
        final x = i % 16, y = i ~/ 16 % 16;
        await display.frame(
          16,
          16,
          i < 256 ? solid(1, 1, 0, 255, 0) : solid(1, 1, 0, 0, 255),
          x: x,
          y: y,
          regionWidth: 1,
          regionHeight: 1,
        );
        added.add(layer.patches.last);
        final merging = layer.merging;
        if (merging != null && !identical(merging, last)) merges++;
        last = merging;
        expect(layer.patches.length, lessThan(32));
        expect(layer.settled, isTrue);
        if (i == 300) {
          final pixels = await painted(display);
          for (var p = 0; p < 256; p++) {
            final color = p <= 300 - 256 ? blue : green;
            expect(at(pixels, display, p % 16, p ~/ 16), color, reason: '$p');
          }
        }
      }
      expect(merges, greaterThanOrEqualTo(512 ~/ 32));
      await merged(layer);
      expect(layer.patches.length, lessThan(16));
      final kept = layer.patches.toSet();
      for (final image in added) {
        expect(image.debugDisposed, !kept.contains(image));
      }
      final pixels = await painted(display);
      for (var p = 0; p < 256; p++) {
        expect(at(pixels, display, p % 16, p ~/ 16), blue, reason: '$p');
      }
      // The merged image holds every merged patch.
      expect(await pixel(layer.image!, 0, 0), blue);
      expect(await pixel(layer.image!, 15, 0), blue);
    });

    test('large patches merge by area', () async {
      final display = DesktopDisplay();
      addTearDown(display.dispose);
      await display.frame(8, 8, solid(8, 8, 255, 0, 0));
      final layer = display.layer(0);
      for (var i = 0; i < 20; i++) {
        await display.frame(
          8,
          8,
          i.isEven ? solid(6, 6, 0, 255, 0) : solid(6, 6, 0, 0, 255),
          x: i % 3,
          y: i % 3,
          regionWidth: 6,
          regionHeight: 6,
        );
        // 36 pixels each on a 64-pixel desktop: waits at 128.
        expect(layer.patches.length, lessThanOrEqualTo(3));
      }
      await merged(layer);
      final pixels = await painted(display);
      // Last at offset 0, 1 and 2: patches 18 (green), 19 and 17 (blue).
      expect(at(pixels, display, 0, 0), green);
      expect(at(pixels, display, 1, 1), blue);
      expect(at(pixels, display, 6, 6), blue);
      expect(at(pixels, display, 7, 7), blue);
      expect(at(pixels, display, 7, 0), red);
    });

    // The merge may finish before or after the full frame decodes: either
    // way the full frame is what stays.
    test('a full frame drops patches and any merge before it', () async {
      final display = DesktopDisplay();
      addTearDown(display.dispose);
      await display.frame(8, 8, solid(8, 8, 255, 0, 0));
      final layer = display.layer(0);
      for (var i = 0; i < 16; i++) {
        await display.frame(
          8,
          8,
          solid(1, 1, 0, 255, 0),
          x: i % 8,
          y: i ~/ 8,
          regionWidth: 1,
          regionHeight: 1,
        );
      }
      final patches = layer.patches;
      final merging = layer.merging;
      expect(merging, isNotNull);
      await display.frame(8, 8, solid(8, 8, 0, 0, 255));
      expect(layer.patches, isEmpty);
      for (final patch in patches) {
        expect(patch.debugDisposed, isTrue);
      }
      final full = layer.image!;
      await merging;
      expect(layer.image, same(full));
      expect(layer.merging, isNull);
      final pixels = await painted(display);
      expect(at(pixels, display, 0, 0), blue);
      expect(at(pixels, display, 7, 1), blue);
    });

    test('closing disposes the image, the patches and a merge', () async {
      final display = DesktopDisplay();
      await display.frame(8, 8, solid(8, 8, 255, 0, 0));
      final layer = display.layer(0);
      for (var i = 0; i < 16; i++) {
        await display.frame(
          8,
          8,
          solid(1, 1, 0, 255, 0),
          x: i % 8,
          y: i ~/ 8,
          regionWidth: 1,
          regionHeight: 1,
        );
      }
      // The 16th patch started a merge; it cannot have finished yet.
      final image = layer.image!, patches = layer.patches;
      final merging = layer.merging;
      expect(merging, isNotNull);
      expect(patches, hasLength(16));
      display.dispose();
      expect(image.debugDisposed, isTrue);
      for (final patch in patches) {
        expect(patch.debugDisposed, isTrue);
      }
      await merging;
      expect(layer.image, isNull);
      expect(layer.patches, isEmpty);
      expect(display.layers, isEmpty);
    });

    test('a patch over a snapshot waits for its merge', () async {
      final display = DesktopDisplay();
      addTearDown(display.dispose);
      await display.frame(4, 4, solid(4, 4, 255, 0, 0));
      Future<void> patch(int x, Uint8List bgra) =>
          display.frame(4, 4, bgra, x: x, regionWidth: 1, regionHeight: 1);
      await patch(0, solid(1, 1, 0, 255, 0));
      final layer = display.layer(0);
      expect(layer.settled, isTrue);
      // A snapshot draws the patches into a recording (toImageSync), which
      // keeps the image under it.
      final snapshot = layer.snapshot()!;
      expect(layer.settled, isFalse);
      expect(layer.patches, isEmpty);
      expect(await pixel(snapshot, 0, 0), green);
      await patch(1, solid(1, 1, 0, 0, 255));
      // Merged before the update returned: nothing keeps the recording.
      expect(layer.settled, isTrue);
      expect(layer.patches, isEmpty);
      expect(layer.merging, isNull);
      expect(snapshot.debugDisposed, isTrue);
      expect(await pixel(layer.image!, 0, 0), green);
      expect(await pixel(layer.image!, 1, 0), blue);
      expect(await pixel(layer.image!, 2, 0), red);
    });

    test('scaled patches paint like the merged desktop', () async {
      final display = DesktopDisplay();
      addTearDown(display.dispose);
      await display.frame(16, 16, solid(16, 16, 255, 0, 0));
      for (final (x, y, w, h, color) in [
        (1, 1, 5, 3, solid(5, 3, 0, 255, 0)),
        (6, 2, 3, 7, solid(3, 7, 0, 0, 255)),
        (9, 9, 7, 7, solid(7, 7, 255, 255, 0)),
        (3, 11, 2, 2, solid(2, 2, 0, 255, 255)),
      ]) {
        await display.frame(
          16,
          16,
          color,
          x: x,
          y: y,
          regionWidth: w,
          regionHeight: h,
        );
      }
      // Device pixels wholly inside the desktop: the desktop's own border
      // pixels are anti-aliased, patches are not.
      Future<Uint8List> scaled(double scale) async {
        final recorder = ui.PictureRecorder();
        final canvas = ui.Canvas(recorder)..scale(scale);
        display.paint(canvas, includeCursor: false);
        final picture = recorder.endRecording();
        final size = (16 * scale).floor();
        final image = await picture.toImage(size, size);
        picture.dispose();
        final bytes = await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
        image.dispose();
        return bytes!.buffer.asUint8List();
      }

      const scales = [0.73, 1.37, 2.5];
      final patched = [for (final s in scales) await scaled(s)];
      display.layer(0).snapshot();
      expect(display.layer(0).patches, isEmpty);
      for (var i = 0; i < scales.length; i++) {
        expect(await scaled(scales[i]), patched[i], reason: '${scales[i]}');
      }
    });

    test('a resized layer takes patches over its recording', () async {
      final display = DesktopDisplay();
      addTearDown(display.dispose);
      // As the attach client does before a new size's regions.
      display.layer(0).resize(4, 4);
      await display.frame(
        4,
        4,
        solid(2, 2, 0, 255, 0),
        x: 2,
        y: 2,
        regionWidth: 2,
        regionHeight: 2,
      );
      final layer = display.layer(0);
      expect(layer.settled, isTrue);
      expect(layer.patches, isEmpty);
      expect(await pixel(layer.image!, 3, 3), green);
      expect(await pixel(layer.image!, 0, 0), 0);
    });
  });

  test(
    'a session acks each frame once and mirrors snapshot the patch',
    () async {
      final connection = _Connection();
      final session = DesktopSession(
        directConnectionForTesting: (_) => connection,
      );
      addTearDown(() async {
        await session.close();
        session.dispose();
      });
      await session.connectLocal(
        const HostRecord(
          id: 'v',
          name: 'V',
          address: 'v',
          protocol: HostProtocol.vnc,
        ),
      );
      final consumed = <int>[];
      final snapshots = <Future<DesktopFrameSnapshot?>>[];
      // Like a mirror: snapshot right when an update is announced.
      final sub = session.frameUpdates.listen(
        (_) => snapshots.add(takeDesktopSnapshot(session)),
      );
      addTearDown(sub.cancel);
      connection.controller.add(
        DesktopFrame(
          8,
          8,
          solid(8, 8, 255, 0, 0),
          onConsumed: () => consumed.add(0),
        ),
      );
      for (var i = 1; i <= 40; i++) {
        connection.controller.add(
          DesktopFrame(
            8,
            8,
            solid(1, 1, 0, 255, 0),
            x: i % 8,
            y: i ~/ 8,
            regionWidth: 1,
            regionHeight: 1,
            onConsumed: () => consumed.add(i),
          ),
        );
      }
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (consumed.length < 41 && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(consumed, [for (var i = 0; i <= 40; i++) i]);
      expect(session.state, 'connected');
      expect(snapshots, hasLength(41));
      for (var i = 1; i <= 40; i++) {
        final snapshot = (await snapshots[i])!;
        int rgba(int x, int y) =>
            ByteData.sublistView(snapshot.rgba).getUint32((y * 8 + x) * 4);
        expect(rgba(i % 8, i ~/ 8), green, reason: 'frame $i');
        if (i < 40) {
          expect(rgba((i + 1) % 8, (i + 1) ~/ 8), red, reason: 'frame $i');
        }
      }
      final layer = session.display.layer(0);
      await merged(layer);
      expect(layer.settled, isTrue);
    },
  );
}
