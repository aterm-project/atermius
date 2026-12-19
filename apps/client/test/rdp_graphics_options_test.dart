import 'package:aterm_client/desktop/direct/rdp_graphics.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'Windows prefers AVC420 and DXVA, other platforms keep their defaults',
    () {
      expect(rdpGraphicsOptions({}, isWindows: true), (
        graphics: 'avc420',
        texture: 'dxva',
      ));
      expect(rdpGraphicsOptions({}, isWindows: false), (
        graphics: null,
        texture: null,
      ));
    },
  );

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
        (graphics: 'avc420', texture: mode == 'off' ? null : mode),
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
