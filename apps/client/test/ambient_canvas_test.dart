// Check that the window stays flat and keeps the workspace mounted as
// wallpaper and accessibility settings change.
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/storage/wallpaper_store.dart';
import 'package:aterm_client/ui/app_shell.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/settings_scaffold.dart';
import 'package:aterm_client/ui/surfaces.dart';
import 'package:aterm_client/ui/terminal_palette_picker.dart';
import 'package:aterm_client/ui/wallpaper.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

import 'support/settings_navigation.dart';

Future<Uint8List> _solidPng(Color color) async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder)
      .drawRect(const Rect.fromLTWH(0, 0, 64, 64), Paint()..color = color);
  final picture = recorder.endRecording();
  final image = await picture.toImage(64, 64);
  picture.dispose();
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}

Future<WallpaperController> _wallpaper(WidgetTester tester) async {
  final controller = (await tester.runAsync(() async {
    final created = WallpaperController();
    await created.load(MemoryWallpaperStore());
    created.setBlur(0);
    return created;
  }))!;
  addTearDown(controller.dispose);
  return controller;
}

// Changes run in the real zone, like the controller's storage chain; a
// stalled step fails fast instead of hanging the driver.
Future<void> _step(WidgetTester tester, Future<void> Function() change) =>
    tester.runAsync(() => change().timeout(const Duration(seconds: 10)));

Future<void> _setImage(WidgetTester tester, WallpaperController wallpaper) =>
    _step(tester, () async {
      expect(
        await wallpaper.setImageBytes(await _solidPng(const Color(0xFF3366CC))),
        isNull,
      );
    });

Future<void> _setMode(
  WidgetTester tester,
  WallpaperController wallpaper,
  WallpaperLayoutMode mode,
) => _step(tester, () async => wallpaper.setMode(mode));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('navigation uses a single fill with and without wallpaper', (
    tester,
  ) async {
    final wallpaper = await _wallpaper(tester);
    var highContrast = false;
    late StateSetter rebuild;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        builder: (context, child) => StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return MediaQuery(
              data: MediaQuery.of(context).copyWith(highContrast: highContrast),
              child: WallpaperWindowHost(controller: wallpaper, child: child!),
            );
          },
        ),
        home: const Scaffold(body: GlassSurface(child: SizedBox.expand())),
      ),
    );
    Future<void> expectFlat() async {
      await tester.pumpAndSettle();
      final surface = find.byType(GlassSurface);
      final box = find
          .descendant(of: surface, matching: find.byType(DecoratedBox))
          .first;
      final decoration =
          tester.widget<DecoratedBox>(box).decoration as BoxDecoration;
      expect(decoration.gradient, isNull);
      expect(decoration.color!.a, highContrast ? 1 : lessThan(1));
    }

    await expectFlat();
    await _setImage(tester, wallpaper);
    await expectFlat();
    await _setMode(tester, wallpaper, WallpaperLayoutMode.panes);
    await expectFlat();
    await _setMode(tester, wallpaper, WallpaperLayoutMode.window);
    await expectFlat();
    await _step(tester, wallpaper.reset);
    await expectFlat();

    // High contrast makes the same fill opaque.
    rebuild(() => highContrast = true);
    await expectFlat();
    rebuild(() => highContrast = false);
    await expectFlat();
    await _step(tester, () => wallpaper.debugIdle);
  });

  testWidgets('Settings stays on its section while the wallpaper is set, '
      're-laid out and removed', (tester) async {
    final wallpaper = await _wallpaper(tester);
    final sodium = await SodiumSumoInit.init();
    final database = ClientDatabase.forTesting(NativeDatabase.memory());
    final controller =
        AppController(
            sodium: sodium,
            database: database,
            secureStore: ClientSecureStore(),
          )
          ..stage = ClientStage.workspace
          ..page = WorkspacePage.settings;
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    try {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          builder: (context, child) =>
              WallpaperWindowHost(controller: wallpaper, child: child!),
          home: AppShell(controller: controller),
        ),
      );
      await tester.pump();
      final appearance = find.byKey(
        const ValueKey('settings_page_$settingsThemeSectionId'),
      );
      expect(appearance, findsNothing);
      await openSettingsCategory(tester, settingsThemeSectionId);
      await tester.pumpAndSettle();
      expect(appearance, findsOneWidget);
      final state = tester.state(find.byType(SettingsScaffold));
      final page = tester.element(appearance);

      Future<void> expectKept() async {
        await tester.pumpAndSettle();
        expect(appearance, findsOneWidget);
        expect(
          find.byWidgetPredicate(
            (widget) =>
                widget is DecoratedBox &&
                widget.decoration is BoxDecoration &&
                (widget.decoration as BoxDecoration).gradient != null,
          ),
          findsNothing,
        );
        expect(tester.element(appearance), same(page));
        expect(tester.state(find.byType(SettingsScaffold)), same(state));
      }

      await _setImage(tester, wallpaper);
      await expectKept();
      expect(wallpaperWindowActive(page), isTrue);
      await _setMode(tester, wallpaper, WallpaperLayoutMode.panes);
      await expectKept();
      await _setMode(tester, wallpaper, WallpaperLayoutMode.window);
      await expectKept();
      await _step(tester, wallpaper.reset);
      await expectKept();
      expect(wallpaperWindowActive(page), isFalse);
      await _step(tester, () => wallpaper.debugIdle);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
      await database.close();
    }
  });
}
