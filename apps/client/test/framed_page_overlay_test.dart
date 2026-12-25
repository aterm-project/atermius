// The lock and sign-in pages sit under a row with the workspace-mode menu,
// inside that row's own Scaffold. Over a whole-window wallpaper the window's
// translucent color overlay must be applied once across the window: the row
// and the page below it are one surface, not a lighter band above a page.
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/main.dart';
import 'package:aterm_client/storage/app_theme_store.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/storage/wallpaper_store.dart';
import 'package:aterm_client/storage/workspace_mode.dart';
import 'package:aterm_client/storage/workspace_mode_store.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/app_theme_mode.dart';
import 'package:aterm_client/ui/auth_flow.dart';
import 'package:aterm_client/ui/locked_workspace_screen.dart';
import 'package:aterm_client/ui/wallpaper.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

const _imageColor = Color(0xFF3366CC);

class _App extends AppController {
  _App({required super.sodium, required super.database})
    : super(secureStore: ClientSecureStore());
  @override
  Future<void> restoreLastServer() async {}
}

class _ModeStore implements WorkspaceModeStore {
  @override
  Future<WorkspaceMode?> read() async => WorkspaceMode.server;
  @override
  Future<void> write(WorkspaceMode mode) async {}
}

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

final _boundary = GlobalKey();

Future<Color Function(Offset)> _raster(WidgetTester tester) async {
  final (data, width) = (await tester.runAsync(() async {
    final shot =
        await (_boundary.currentContext!.findRenderObject()!
                as RenderRepaintBoundary)
            .toImage();
    final bytes = await shot.toByteData(format: ui.ImageByteFormat.rawRgba);
    final width = shot.width;
    shot.dispose();
    return (bytes!, width);
  }))!;
  return (p) {
    final i = (p.dy.round() * width + p.dx.round()) * 4;
    return Color.fromARGB(
      255,
      data.getUint8(i),
      data.getUint8(i + 1),
      data.getUint8(i + 2),
    );
  };
}

/// Within the rounding of one blend.
Matcher _near(Color expected) => predicate<Color>((actual) {
  int channel(double v) => (v * 255).round();
  return (channel(actual.r) - channel(expected.r)).abs() <= 2 &&
      (channel(actual.g) - channel(expected.g)).abs() <= 2 &&
      (channel(actual.b) - channel(expected.b)).abs() <= 2;
}, 'within 2/255 of $expected');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    WallpaperController.debugInstance = null;
    AppThemeController.debugInstance = null;
  });

  for (final locked in [true, false]) {
    for (final brightness in Brightness.values) {
      testWidgets(
        'the ${locked ? 'lock' : 'sign-in'} page shows a whole-window '
        'wallpaper under one overlay from the top edge down '
        '(${brightness.name})',
        (tester) async {
          tester.view.physicalSize = const Size(1280, 1000);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final themes = AppThemeController();
          await themes.load(
            MemoryAppThemeStore(
              brightness == Brightness.dark ? 'dark' : 'light',
            ),
          );
          AppThemeController.debugInstance = themes;
          addTearDown(themes.dispose);
          final wallpaper = (await tester.runAsync(() async {
            final created = WallpaperController();
            await created.load(MemoryWallpaperStore());
            created.setBlur(0);
            return created;
          }))!;
          WallpaperController.debugInstance = wallpaper;
          addTearDown(wallpaper.dispose);

          final database = ClientDatabase.forTesting(NativeDatabase.memory());
          final app =
              _App(sodium: await SodiumSumoInit.init(), database: database)
                ..stage = locked ? ClientStage.workspace : ClientStage.login
                ..workspaceLocked = locked;
          try {
            await tester.pumpWidget(
              RepaintBoundary(
                key: _boundary,
                child: AtermiusApp(
                  controller: app,
                  enableProfileModeSelection: true,
                  modeStore: _ModeStore(),
                ),
              ),
            );
            await tester.pumpAndSettle();
            final page = find.byType(locked ? LockedWorkspaceScreen : AuthFlow);
            expect(page, findsOneWidget);
            final state = tester.state(page);
            // The row with the workspace-mode menu is above the page.
            final top = tester.getRect(page).top;
            expect(top, greaterThan(24));
            final row = Offset(12, top / 2);
            final below = Offset(12, top + 80);
            const lower = Offset(12, 940);
            final palette = AppPalette.of(tester.element(page));
            expect(palette.brightness, brightness);

            final plain = await _raster(tester);
            if (locked) {
              expect(plain(row), palette.background);
            } else {
              // The menu and sign-in form share a single radial glow.
              // Sample away from the controls and on both sides of the seam.
              expect(plain(row), isNot(_near(palette.background)));
              expect(
                plain(Offset(12, top - 2)),
                _near(plain(Offset(12, top + 2))),
              );
              expect(plain(const Offset(1260, 900)), _near(palette.background));
            }

            await tester.runAsync(() async {
              expect(
                await wallpaper
                    .setImageBytes(await _solidPng(_imageColor))
                    .timeout(const Duration(seconds: 10)),
                isNull,
              );
            });
            await tester.pumpAndSettle();
            expect(tester.state(page), same(state));
            for (final overlay in [null, .3, 0.0]) {
              await tester.runAsync(
                () async => wallpaper.setOverlay(overlay, persist: false),
              );
              await tester.pumpAndSettle();
              final expected = Color.alphaBlend(
                palette.background.withValues(
                  alpha: wallpaperOverlayAlpha(
                    palette,
                    wallpaper.luminance,
                    pane: false,
                    overlay: overlay,
                  ),
                ),
                _imageColor,
              );
              final at = await _raster(tester);
              expect(at(row), _near(expected), reason: 'row, $overlay');
              expect(at(below), at(row), reason: 'below the row, $overlay');
              expect(at(lower), at(row), reason: 'lower, $overlay');
            }
            expect(tester.state(page), same(state));
            expect(tester.takeException(), isNull);
            await tester.runAsync(
              () => wallpaper.debugIdle.timeout(const Duration(seconds: 10)),
            );
          } finally {
            await tester.pumpWidget(const SizedBox.shrink());
            await database.close();
          }
        },
        variant: const TargetPlatformVariant({
          TargetPlatform.windows,
          TargetPlatform.android,
          TargetPlatform.macOS,
        }),
      );
    }
  }
}
