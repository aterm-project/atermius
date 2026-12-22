import 'dart:io';
import 'dart:ui' as ui;

import 'package:aterm_client/desktop/desktop_devices.dart';
import 'package:aterm_client/desktop/rdp_features.dart';
import 'package:aterm_client/desktop/rdp_settings.dart';
import 'package:aterm_client/desktop/rdp_settings_editor.dart';
import 'package:aterm_client/desktop/rdp_usb.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/l10n_fixture.dart';
import 'ui_review/support.dart' show loadUiFonts;

class _Usb implements RdpUsbSource {
  _Usb(this.present);
  List<DesktopUsbDevice> present;
  @override
  Future<List<DesktopUsbDevice>> list() async => present;
  @override
  Future<int> open(String id, {required bool ask}) async => -1;
  @override
  Future<void> close(String id) async {}
}

const _present = [
  DesktopUsbDevice(id: '0001:0002', manufacturer: 'Maker', name: 'Dongle'),
  DesktopUsbDevice(
    id: '0001:0003',
    name: 'Webcam',
    block: DesktopUsbBlock.systemDriver,
  ),
  DesktopUsbDevice(id: '0001:0004', block: DesktopUsbBlock.storage),
  DesktopUsbDevice(id: '0001:0005', block: DesktopUsbBlock.hub),
];

void main() {
  useAppLocaleFixture('zh');
  final shots = Platform.environment['ATERMIUS_UI_CAPTURE_DIR'];
  final boundary = GlobalKey();

  Finder row(String id) => find.byKey(ValueKey('host_rdp_usb_$id'));

  Future<List<RdpSettings>> open(
    WidgetTester tester, {
    RdpUsbSource? source,
    int features = RdpFeatures.configV1 | RdpFeatures.usb,
  }) async {
    if (shots != null) await tester.runAsync(loadUiFonts);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 1400);
    addTearDown(tester.view.reset);
    final changes = <RdpSettings>[];
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          theme: buildAppTheme().copyWith(
            textTheme: buildAppTheme().textTheme.apply(
              fontFamily: 'Roboto',
              fontFamilyFallback: const ['NotoSansSC'],
            ),
          ),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('zh'),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: RdpSettingsEditor(
                initial: const RdpSettings(usbDevices: ['0009:0009']),
                features: RdpFeatures(features),
                usbSource: source,
                onChanged: changes.add,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('host_rdp_options')));
    await tester.pumpAndSettle();
    return changes;
  }

  Future<void> shot(WidgetTester tester, String name) async {
    if (shots == null) return;
    await tester.ensureVisible(find.byKey(const ValueKey('host_rdp_usb')));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      final render =
          boundary.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      final image = await render.toImage();
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      File('$shots/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
    });
  }

  testWidgets('lists devices, keeps absent saved ones, stores the ids', (
    tester,
  ) async {
    final changes = await open(tester, source: _Usb(_present));
    expect(row('0001:0002'), findsOneWidget);
    expect(row('0009:0009'), findsOneWidget);
    expect(row('0001:0004'), findsNothing, reason: 'disks are not offered');
    expect(row('0001:0005'), findsNothing);
    expect(
      tester.widget<CheckboxListTile>(row('0001:0003')).onChanged,
      isNull,
    );
    expect(find.textContaining(currentL10n.desktopUsbAbsent), findsOneWidget);
    await shot(tester, 'editor-usb');

    await tester.ensureVisible(row('0001:0002'));
    await tester.tap(row('0001:0002'));
    await tester.pumpAndSettle();
    expect(changes.last.usbDevices, ['0009:0009', '0001:0002']);
    await tester.ensureVisible(row('0009:0009'));
    await tester.tap(row('0009:0009'));
    await tester.pumpAndSettle();
    expect(changes.last.usbDevices, ['0001:0002']);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('where USB is not offered saved ids can still be removed', (
    tester,
  ) async {
    final changes = await open(tester, features: RdpFeatures.configV1);
    await shot(tester, 'editor-usb-unavailable');
    await tester.ensureVisible(row('0009:0009'));
    await tester.tap(row('0009:0009'));
    await tester.pumpAndSettle();
    expect(changes.last.usbDevices, isEmpty);
  });
}
