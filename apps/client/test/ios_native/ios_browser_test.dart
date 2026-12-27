// Native iOS has an iPhone shell, and its session bar, keybar and wallpaper
// card follow the Android reference on their own paths. None of them reaches
// a browser: a browser on an iPhone is drawn as Android (visualPlatformFor)
// and takes the shared shell. These tests run in the VM, as native iOS, and
// under `flutter test --platform chrome`, as a browser on an iPhone.
import 'dart:ui' as ui;

import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/storage/wallpaper_store.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/ios_native/ios_mode.dart';
import 'package:aterm_client/ui/visual_platform.dart';
import 'package:aterm_client/ui/wallpaper.dart';
import 'package:aterm_client/ui/wallpaper_settings.dart';
import 'package:flutter/cupertino.dart' show CupertinoSlider;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  void iPhone(WidgetTester tester) {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
    addTearDown(tester.view.reset);
  }

  testWidgets('an iPhone gets the iPhone shell natively, not in a browser', (
    tester,
  ) async {
    iPhone(tester);
    bool? shell;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(platform: TargetPlatform.iOS),
        home: Builder(
          builder: (context) {
            shell = isIosPhone(context);
            return const SizedBox.expand();
          },
        ),
      ),
    );
    expect(shell, !kIsWeb);
    expect(
      visualPlatformFor(TargetPlatform.iOS),
      kIsWeb ? TargetPlatform.android : TargetPlatform.iOS,
    );
  });

  // Every device can set the color overlay: the iPhone card natively, the
  // shared card (as on Android) in a browser on an iPhone.
  testWidgets('the wallpaper card on an iPhone sets the color overlay', (
    tester,
  ) async {
    iPhone(tester);
    final controller = (await tester.runAsync(() async {
      final created = WallpaperController();
      await created.load(MemoryWallpaperStore());
      return created;
    }))!;
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizationSetup.delegates,
        supportedLocales: AppLocalizationSetup.locales,
        theme: buildAppTheme(platform: TargetPlatform.iOS),
        builder: (context, navigator) =>
            WallpaperWindowHost(controller: controller, child: navigator!),
        home: Scaffold(
          body: SingleChildScrollView(
            child: WallpaperSettings(controller: controller),
          ),
        ),
      ),
    );
    await tester.pump();
    final overlay = find.byKey(const ValueKey('wallpaper_overlay'));
    final blur = find.byKey(const ValueKey('wallpaper_blur'));
    final mode = find.byKey(const ValueKey('wallpaper_mode_panes'));
    void expectAdjustments(Matcher matcher) {
      expect(overlay, matcher);
      expect(blur, matcher);
      expect(mode, matcher);
    }

    expectAdjustments(findsNothing);
    expect(find.byKey(const ValueKey('wallpaper_choose')), findsOneWidget);
    await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawColor(Colors.blue, BlendMode.src);
      final picture = recorder.endRecording();
      final image = await picture.toImage(64, 64);
      picture.dispose();
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      expect(
        await controller.setImageBytes(data!.buffer.asUint8List()),
        isNull,
      );
    });
    await tester.pump();
    expectAdjustments(findsOneWidget);
    final ValueChanged<double>? onChanged;
    if (kIsWeb) {
      expect(find.byType(CupertinoSlider), findsNothing);
      onChanged = tester.widget<Slider>(overlay).onChanged;
    } else {
      onChanged = tester.widget<CupertinoSlider>(overlay).onChanged;
    }
    expect(controller.overlay, isNull);
    onChanged!(40);
    await tester.pump();
    expect(controller.overlay, .4);
    expect(tester.takeException(), isNull);
    await tester.runAsync(() => controller.debugIdle);
    await tester.runAsync(controller.reset);
    await tester.pump();
    expectAdjustments(findsNothing);
  });
}
