// Renders a page of the client into one picture for the website (site/src/
// assets/shots): 2x pixels, English, dark, the look of a desktop browser.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/visual_platform.dart';
import 'package:aterm_client/ui/wallpaper.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../ui_review/support.dart' show settleUi;

/// Where the pictures go. Without it the whole test is skipped.
final shotsDir = Platform.environment['ATERMIUS_SITE_SHOTS_DIR'];

const desktopSize = Size(1440, 900);
const phoneSize = Size(390, 844);

const _fallback = ['monospace', 'Noto Sans SC'];

/// The fonts the web build shows: Roboto for text, the client's own DejaVu
/// Sans Mono for terminals, CJK only as a fallback.
Future<void> loadShotFonts() async {
  // `flutter test` runs flutter_tester from the SDK's bin/cache.
  final flutter =
      Platform.environment['FLUTTER_ROOT'] ??
      Platform.resolvedExecutable.split('/bin/cache/').first;
  final material = '$flutter/bin/cache/artifacts/material_fonts';
  Future<void> load(String family, List<String> paths) async {
    final loader = FontLoader(family);
    for (final path in paths) {
      final file = File(path);
      if (!file.existsSync()) continue;
      loader.addFont(
        Future.value(ByteData.sublistView(file.readAsBytesSync())),
      );
    }
    await loader.load();
  }

  final roboto = [
    for (final weight in ['Regular', 'Medium', 'Bold'])
      '$material/Roboto-$weight.ttf',
  ];
  // FlutterTest and Ahem stand for text that names no family.
  for (final family in ['Roboto', 'Segoe UI', 'FlutterTest', 'Ahem']) {
    await load(family, roboto);
  }
  for (final family in [
    'monospace',
    'Consolas',
    'Cascadia Mono',
    'Menlo',
    'JetBrains Mono',
  ]) {
    await load(family, const [
      'web/fonts/dejavusansmono/DejaVuSansMono.ttf',
      'web/fonts/dejavusansmono/DejaVuSansMono-Bold.ttf',
    ]);
  }
  final cjk =
      Platform.environment['ATERMIUS_UI_FONTS_CJK'] ??
      '${Platform.environment['HOME']}/.local/share/fonts/'
          'NotoSansSC-Regular.otf';
  for (final family in ['Noto Sans SC', 'NotoSansSC', 'Noto Sans CJK SC']) {
    await load(family, [cjk]);
  }
  await load('MaterialIcons', ['$material/MaterialIcons-Regular.otf']);
  await load('AtermiusIcons', ['assets/fonts/atermius_icons.ttf']);
}

/// Pumps [home], lets [act] bring it into the state to show and writes
/// `<name>.png`. A layout exception fails the test.
Future<void> takeShot(
  WidgetTester tester, {
  required String name,
  required Widget Function() home,
  Future<void> Function()? act,
  Size size = desktopSize,
}) async {
  final platform = size == phoneSize
      ? TargetPlatform.android
      : TargetPlatform.windows;
  debugDefaultTargetPlatformOverride = platform;
  debugVisualPlatformWeb = true;
  debugTouchFirstBrowser = size == phoneSize;
  tester.view.physicalSize = size * 2;
  tester.view.devicePixelRatio = 2;
  tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
  const locale = Locale('en');
  final previousL10n = currentL10n;
  debugCurrentL10n = lookupAppLocalizations(locale);
  final key = GlobalKey();
  try {
    final theme = buildAppTheme(locale: locale, platform: platform);
    await tester.pumpWidget(
      RepaintBoundary(
        key: key,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          locale: locale,
          localizationsDelegates: AppLocalizationSetup.delegates,
          supportedLocales: AppLocalizationSetup.locales,
          // The browser finds arrows and the like in another font by itself.
          theme: theme.copyWith(
            textTheme: theme.textTheme.apply(
              fontFamily: 'Roboto',
              fontFamilyFallback: _fallback,
            ),
            primaryTextTheme: theme.primaryTextTheme.apply(
              fontFamily: 'Roboto',
              fontFamilyFallback: _fallback,
            ),
          ),
          builder: (context, child) =>
              WallpaperWindowHost(child: WallpaperTopSurface(child: child!)),
          home: home(),
        ),
      ),
    );
    await settleUi(tester);
    if (act != null) {
      await act();
      await settleUi(tester);
    }
    // Entrance motion and ripples end; notices are still up, so callers that
    // cause one dismiss it themselves.
    await tester.pump(const Duration(seconds: 1));
    await settleUi(tester);
    expect(tester.takeException(), isNull, reason: name);
    await tester.runAsync(() async {
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 2);
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      Directory(shotsDir!).createSync(recursive: true);
      File(
        '${shotsDir!}/$name.png',
      ).writeAsBytesSync(png!.buffer.asUint8List());
    });
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
    debugCurrentL10n = previousL10n;
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    tester.platformDispatcher.clearPlatformBrightnessTestValue();
    debugVisualPlatformWeb = null;
    debugTouchFirstBrowser = null;
    debugDefaultTargetPlatformOverride = null;
  }
}
