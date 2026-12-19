import 'package:aterm_client/desktop/direct/rdp_graphics.dart';
import 'package:aterm_client/desktop/rdp_acceleration.dart';
import 'package:aterm_client/ui/rdp_acceleration_setting.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('changes are saved now but take effect only on restart', (
    tester,
  ) async {
    var disk = true;
    RdpAcceleration launch() => RdpAcceleration(() async => disk, (v) async {
      disk = v;
    });
    final setting = launch();
    await setting.initialized;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: RdpAccelerationSetting(controller: setting)),
      ),
    );
    final toggle = find.byType(SwitchListTile);
    expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(disk, isFalse);
    expect(setting.active, isTrue);
    expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
    expect(find.textContaining('Saved.'), findsOneWidget);
    await setting.initialized;
    expect(setting.active, isTrue);
    final next = launch();
    await next.initialized;
    expect(next.active, isFalse);
    expect(
      rdpGraphicsOptions(
        {'ATERMIUS_RDP_TEXTURE': 'dxva', 'ATERMIUS_RDP_GRAPHICS': 'avc420'},
        isWindows: true,
        enabled: next.active,
      ),
      (graphics: null, texture: null),
    );
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(disk, isTrue);
    expect(find.textContaining('Saved.'), findsNothing);
    expect(next.active, isFalse);
  });

  test('failed writes preserve the last saved choice', () async {
    final setting = RdpAcceleration(
      () async => false,
      (_) async => throw Exception(),
    );
    await setting.initialized;
    await setting.save(true);
    expect(setting.failed, isTrue);
    expect(setting.active, isFalse);
    expect(setting.selected, isFalse);
  });
}
