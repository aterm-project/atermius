import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:aterm_client/desktop/desktop_display.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List solid(int w, int h, int r, int g, int b) => Uint8List.fromList([
  for (var i = 0; i < w * h; i++) ...[b, g, r, 255],
]);

Future<int> pixel(ui.Image image, int x, int y) async {
  final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  return bytes.getUint32((y * image.width + x) * 4);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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
        expect(await pixel(layer.image!, x, 23), 0x00ff00ff);
        expect(await pixel(layer.image!, x, 0), 0xff0000ff);
        if (x < 31) {
          expect(await pixel(layer.image!, x + 1, 23), 0xff0000ff);
        }
      }
      await display.frame(32, 24, solid(32, 24, 0, 0, 255));
      expect(await pixel(display.layer(0).image!, 0, 23), 0x0000ffff);
      expect(await pixel(display.layer(0).image!, 31, 0), 0x0000ffff);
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
      expect(await pixel(display.layer(0).image!, 0, 0), 0x0000ffff);
      expect(await pixel(display.layer(0).image!, 7, 1), 0x00ff00ff);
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
}
