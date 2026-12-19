import 'package:aterm_client/desktop/direct/rdp_graphics.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Windows defaults to automatic graphics and DXVA', () {
    expect(rdpGraphicsOptions({}, isWindows: true), (
      graphics: 'auto',
      texture: 'dxva',
    ));
    expect(rdpGraphicsOptions({}, isWindows: false), (
      graphics: null,
      texture: null,
    ));
  });

  test('explicit auto and AVC420 allow the DXVA texture path', () {
    for (final mode in ['auto', 'avc420']) {
      expect(
        rdpGraphicsOptions({'ATERMIUS_RDP_GRAPHICS': mode}, isWindows: true),
        (graphics: mode, texture: 'dxva'),
      );
    }
  });

  test(
    'legacy, software and AVC444 do not implicitly enable DXVA textures',
    () {
      for (final mode in ['legacy', 'software', 'avc444', 'invalid']) {
        final options = rdpGraphicsOptions({
          'ATERMIUS_RDP_GRAPHICS': mode,
        }, isWindows: true);
        expect(options.texture, isNull);
        expect(
          options.graphics,
          ['software', 'avc444'].contains(mode) ? mode : null,
        );
      }
    },
  );

  test('external texture override does not change decoder selection', () {
    for (final mode in ['off', 'upload', 'dxva']) {
      expect(
        rdpGraphicsOptions({'ATERMIUS_RDP_TEXTURE': mode}, isWindows: true),
        (graphics: 'auto', texture: mode == 'off' ? null : mode),
      );
    }
    expect(
      rdpGraphicsOptions({
        'ATERMIUS_RDP_TEXTURE': 'dxva',
      }, isWindows: false).texture,
      isNull,
    );
  });
}
