import 'package:aterm_client/terminal/connect_progress.dart';
import 'package:aterm_client/ui/connect_progress_view.dart';
import 'package:aterm_client/ui/workspace_chrome_surface.dart';

// The workspace tab bar and the window caption have no surface of their own:
// the window canvas, and a whole-window wallpaper with it, runs on behind
// them up to the top edge of the window. Above a terminal page the tab bar
// takes that page's color overlay instead of the window's.
import 'dart:ui' as ui;

import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/platform/fullscreen.dart';
import 'package:aterm_client/platform/window_chrome.dart';
import 'package:aterm_client/storage/wallpaper_store.dart';
import 'package:aterm_client/storage/terminal_keybar_store.dart';
import 'package:aterm_client/terminal/terminal_size_follow.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/fullscreen_tabs_peek.dart';
import 'package:aterm_client/ui/terminal_keybar.dart';
import 'package:aterm_client/ui/wallpaper.dart';
import 'package:aterm_client/ui/window_caption.dart';
import 'package:aterm_client/ui/workspace_controls.dart';
import 'package:aterm_client/ui/workspace_tab_bar.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/gestures.dart' show PointerDeviceKind, kSecondaryButton;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/xterm.dart';

import 'ui_review/terminal_fixture.dart';

const _channel = MethodChannel('atermius/window_chrome');
const _imageColor = Color(0xFF3366CC);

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

Future<WallpaperController> _wallpaper(
  WidgetTester tester, {
  WallpaperLayoutMode? mode,
  Color imageColor = _imageColor,
}) async {
  final controller = (await tester.runAsync(() async {
    final created = WallpaperController();
    await created.load(MemoryWallpaperStore());
    created.setBlur(0);
    if (mode != null) {
      created.setMode(mode);
      expect(await created.setImageBytes(await _solidPng(imageColor)), isNull);
    }
    return created;
  }))!;
  addTearDown(controller.dispose);
  return controller;
}

final _boundary = GlobalKey();

/// The app root as main.dart builds it: wallpaper host outermost, then the
/// window chrome, then the page.
Widget _window({
  required WallpaperController wallpaper,
  required WindowChromeController chrome,
  required Brightness brightness,
  required bool tabs,
  TargetPlatform? platform,
  Color? terminal,
  Terminal? keybarTerminal,
  ConnectProgress? progress,
  bool extras = false,
}) => RepaintBoundary(
  key: _boundary,
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: buildAppTheme(brightness: brightness).copyWith(platform: platform),
    builder: (context, child) => WallpaperWindowHost(
      controller: wallpaper,
      child: WindowsWindowChrome(
        controller: chrome,
        title: 'Atermius',
        navigationEmbedded: () => tabs,
        child: child!,
      ),
    ),
    home: Builder(
      builder: (context) {
        final surface = WorkspaceChromeSurface.forPanes(
          context,
          selectedId: 'ssh',
          panes: {
            'ssh': progress?.isVisible == true
                ? WorkspacePaneSurface.connection
                : terminal == null
                ? WorkspacePaneSurface.page
                : WorkspacePaneSurface.terminal,
          },
          terminalBackground: terminal,
        );
        final page = terminal == null
            ? const SizedBox.expand()
            : _TerminalPage(background: terminal);
        return Scaffold(
          body: WallpaperStatusBar(
            terminalBackground: surface.terminalBackground,
            backgroundColor: surface.backgroundColor,
            child: SafeArea(
              child: Column(
                children: [
                  if (tabs)
                    WorkspaceTabBar(
                      terminalBackground: surface.terminalBackground,
                      backgroundColor: surface.backgroundColor,
                      tabs: [
                        const WorkspaceTab(
                          id: 'hosts',
                          title: 'Home',
                          isHome: true,
                        ),
                        const WorkspaceTab(
                          id: 'ssh',
                          title: 'prod',
                          isConnected: true,
                        ),
                        if (extras)
                          const WorkspaceTab(id: 'idle', title: 'idle'),
                      ],
                      selectedId: 'ssh',
                      onSelect: (_) {},
                      onClose: (_) {},
                      onSearch: () {},
                      homeMenuActions: [
                        if (extras)
                          WorkspaceAction(
                            'new',
                            'New',
                            Icons.add_rounded,
                            () {},
                          ),
                      ],
                    ),
                  Expanded(
                    child: progress == null
                        ? page
                        : ConnectProgressView(
                            progress: progress,
                            title: 'prod',
                            onStop: () => progress.cancel(),
                            onRetry: () => progress.begin(),
                            onClose: () {},
                            child: page,
                          ),
                  ),
                  if (keybarTerminal != null)
                    TerminalKeybar(
                      terminal: keybarTerminal,
                      terminalBackground: terminal,
                    ),
                ],
              ),
            ),
          ),
        );
      },
    ),
  ),
);

/// What a terminal tab shows under the bar: the wallpaper under the
/// terminal's overlay, then the terminal's background at its opacity.
class _TerminalPage extends StatelessWidget {
  const _TerminalPage({required this.background});
  final Color background;

  @override
  Widget build(BuildContext context) => WallpaperTerminalBackdrop(
    child: ColoredBox(
      color: background.withValues(
        alpha: wallpaperTerminalBackgroundOpacity(context),
      ),
      child: const SizedBox.expand(),
    ),
  );
}

const _terminalBackground = Color(0xFF0F1425);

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

double _contrast(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  return ((la > lb ? la : lb) + .05) / ((la > lb ? lb : la) + .05);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  void mockChrome() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          if (call.method == 'enable' || call.method == 'getState') {
            return {
              'enabled': true,
              'maximized': false,
              'minimized': false,
              'focused': false,
              'captionHeight': 31.0,
            };
          }
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, null),
    );
  }

  void view(WidgetTester tester) {
    tester.view.physicalSize = const Size(1000, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  final navBar = find.byKey(const ValueKey('workspace_navigation_bar'));
  final caption = find.byKey(const ValueKey('windows_window_caption'));

  testWidgets(
    'following a remote grid keeps the terminal tint up to both pane edges',
    (tester) async {
      tester.view.physicalSize = const Size(1007, 400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final wallpaper = await _wallpaper(
        tester,
        mode: WallpaperLayoutMode.window,
      );
      final fixture = await TerminalFixture.create();
      try {
        await fixture.connect(tester, dbHost, '');
        final tab = fixture.app.activeTerminalTab!;
        await tester.pumpWidget(
          RepaintBoundary(
            key: _boundary,
            child: MaterialApp(
              theme: buildAppTheme(),
              localizationsDelegates: AppLocalizationSetup.delegates,
              supportedLocales: AppLocalizationSetup.locales,
              builder: (_, child) => WallpaperWindowHost(
                controller: wallpaper,
                child: child!,
              ),
              home: fixture.shell(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final terminal = find.byType(TerminalView);
        final pane = tester.getRect(terminal);
        final expected = (await _raster(tester))(pane.center);
        final grid = tab.terminal;
        tab.sizeFollow.value = TerminalSizeFollow(
          grid.viewWidth,
          grid.viewHeight,
        );
        await tester.pumpAndSettle();
        final drawn = tester.getRect(terminal);
        expect(drawn.bottom, lessThan(pane.bottom - 1));
        expect(drawn.right, lessThan(pane.right - 1));
        final at = await _raster(tester);
        expect(at(pane.center), expected);
        expect(at(pane.bottomCenter - const Offset(0, 1)), expected);
        expect(at(pane.centerRight - const Offset(1, 0)), expected);

        // A wider remote grid scales down and leaves a larger gap below.
        grid.resize(grid.viewWidth * 2, grid.viewHeight);
        tab.sizeFollow.value = TerminalSizeFollow(
          grid.viewWidth,
          grid.viewHeight,
        );
        await tester.pumpAndSettle();
        final scaled = tester.getRect(terminal);
        expect(scaled.height, lessThan(drawn.height));
        final afterScale = await _raster(tester);
        expect(afterScale(scaled.center), expected);
        expect(afterScale(pane.bottomCenter - const Offset(0, 1)), expected);
      } finally {
        await fixture.dispose(tester);
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  for (final platform in [
    TargetPlatform.windows,
    TargetPlatform.macOS,
    TargetPlatform.linux,
    TargetPlatform.iOS,
    TargetPlatform.android,
  ]) {
    for (final brightness in Brightness.values) {
      testWidgets(
        'connection panel and top bars share a solid surface on ${platform.name} ${brightness.name}',
        (tester) async {
          view(tester);
          if (platform == TargetPlatform.android) {
            tester.view.padding = const FakeViewPadding(top: 24, bottom: 12);
          }
          mockChrome();
          for (final mode in [
            null,
            WallpaperLayoutMode.window,
            WallpaperLayoutMode.panes,
          ]) {
            final wallpaper = await _wallpaper(tester, mode: mode);
            final chrome = WindowChromeController(
              supported: platform == TargetPlatform.windows,
            );
            addTearDown(chrome.dispose);
            final progress = ConnectProgress();
            addTearDown(progress.dispose);
            Widget window({
              Color? terminal = _terminalBackground,
              bool covered = true,
            }) => _window(
              wallpaper: wallpaper,
              chrome: chrome,
              brightness: brightness,
              platform: platform,
              tabs: true,
              terminal: terminal,
              progress: covered ? progress : null,
            );
            for (final phase in [
              ConnectPhase.loading,
              ConnectPhase.failed,
              ConnectPhase.cancelled,
            ]) {
              final attempt = progress.begin();
              if (phase == ConnectPhase.failed) {
                progress.fail(attempt, 'Connection failed');
              }
              if (phase == ConnectPhase.cancelled) progress.cancel();
              await tester.pumpWidget(window());
              await tester.pump(const Duration(milliseconds: 40));
              final panel = tester.widget<Material>(
                find.byKey(const ValueKey('connect_progress_pane')),
              );
              final bar = tester.getRect(navBar);
              final at = await _raster(tester);
              expect(
                at(Offset(800, bar.center.dy)),
                panel.color,
                reason: '$mode $phase',
              );
              expect(
                at(Offset(800, bar.bottom + 20)),
                panel.color,
                reason: '$mode $phase',
              );
              expect(
                Theme.of(tester.element(find.text('prod').first)).brightness,
                brightness,
              );
              if (platform == TargetPlatform.android) {
                expect(
                  at(const Offset(800, 12)),
                  panel.color,
                  reason: '$mode $phase',
                );
                final style = SystemChrome.latestStyle!;
                final ink = style.statusBarIconBrightness == Brightness.light
                    ? Colors.white
                    : Colors.black;
                expect(_contrast(ink, panel.color!), greaterThanOrEqualTo(4.5));
                expect(style.statusBarColor, Colors.transparent);
              }
              if (platform == TargetPlatform.android &&
                  phase == ConnectPhase.loading) {
                for (final top in [0.0, 36.0, 24.0]) {
                  tester.view.padding = FakeViewPadding(top: top, bottom: 12);
                  await tester.pump(const Duration(milliseconds: 30));
                  expect(tester.getRect(navBar).top, top);
                  if (top > 0) {
                    expect(
                      (await _raster(tester))(Offset(800, top / 2)),
                      panel.color,
                    );
                  }
                }
              }
              // The Home tab remains available while this session is covered.
              expect(
                find.byKey(const ValueKey('workspace-tab-hosts')).hitTestable(),
                findsOneWidget,
              );
            }
            final pageElement = tester.element(find.byType(_TerminalPage));
            final attempt = progress.begin();
            progress.succeed(attempt);
            await tester.pumpWidget(window());
            await tester.pumpAndSettle();
            expect(
              tester
                  .widget<WorkspaceTabBar>(find.byType(WorkspaceTabBar))
                  .backgroundColor,
              isNull,
            );
            expect(
              tester.element(find.byType(_TerminalPage)),
              same(pageElement),
            );
            await tester.pumpWidget(window(terminal: null, covered: false));
            await tester.pumpAndSettle();
            expect(
              tester
                  .widget<WorkspaceTabBar>(find.byType(WorkspaceTabBar))
                  .backgroundColor,
              isNull,
            );
            expect(
              tester
                  .widget<WallpaperStatusBar>(find.byType(WallpaperStatusBar))
                  .backgroundColor,
              isNull,
            );
            await tester.runAsync(() => wallpaper.debugIdle);
          }
        },
      );
    }
  }

  for (final brightness in Brightness.values) {
    AppPalette paletteOf(WidgetTester tester) =>
        AppPalette.of(tester.element(find.byType(Scaffold)));

    for (final customCaption in [false, true]) {
      testWidgets(
        'the tab bar is clear over the whole-window wallpaper '
        '(${brightness.name}, ${customCaption ? 'merged title bar' : 'touch bar'})',
        (tester) async {
          view(tester);
          mockChrome();
          final wallpaper = await _wallpaper(
            tester,
            mode: WallpaperLayoutMode.window,
          );
          final chrome = WindowChromeController(supported: customCaption);
          addTearDown(chrome.dispose);
          await tester.pumpWidget(
            _window(
              wallpaper: wallpaper,
              chrome: chrome,
              brightness: brightness,
              tabs: true,
            ),
          );
          await tester.pumpAndSettle();
          final palette = paletteOf(tester);

          // No fill and no blur: nothing of the bar's own is between the
          // wallpaper (with its color overlay) and the tabs.
          expect(
            find.descendant(
              of: find.byType(WorkspaceTabBar),
              matching: find.byType(BackdropFilter),
            ),
            findsNothing,
          );
          final bar = tester.getRect(navBar);
          final tab = tester.getRect(
            find.byKey(const ValueKey('workspace-tab-ssh')),
          );
          final at = await _raster(tester);
          // The empty stretch of the bar right of the last tab, its padding
          // rows above and below the tabs, and the page under the bar.
          final gap = Offset(tab.right + 120, bar.center.dy);
          final page = at(Offset(gap.dx, bar.bottom + 60));
          expect(page, isNot(palette.background));
          expect(at(gap), page);
          expect(at(Offset(tab.center.dx, bar.bottom - 1)), page);
          expect(at(Offset(gap.dx, bar.top + 1)), page);
          // The selected tab is still a solid block on it.
          expect(
            at(Offset(tab.right - 30, tab.top + 3)),
            palette.isDark ? palette.surfaceSoft : palette.surface,
          );
          // Unselected tab titles and bar icons stay readable on the overlay.
          for (final ink in [palette.text, palette.muted]) {
            expect(_contrast(ink, page), greaterThanOrEqualTo(4.5));
          }
          expect(tester.takeException(), isNull);
          await tester.runAsync(
            () => wallpaper.debugIdle.timeout(const Duration(seconds: 10)),
          );
        },
      );
    }

    testWidgets('the tab bar is the plain canvas without a window wallpaper '
        '(${brightness.name})', (tester) async {
      view(tester);
      for (final mode in [null, WallpaperLayoutMode.panes]) {
        final wallpaper = await _wallpaper(tester, mode: mode);
        final chrome = WindowChromeController(supported: false);
        addTearDown(chrome.dispose);
        await tester.pumpWidget(
          _window(
            wallpaper: wallpaper,
            chrome: chrome,
            brightness: brightness,
            tabs: true,
          ),
        );
        await tester.pumpAndSettle();
        final palette = paletteOf(tester);
        final bar = tester.getRect(navBar);
        final tab = tester.getRect(
          find.byKey(const ValueKey('workspace-tab-ssh')),
        );
        final at = await _raster(tester);
        final gap = Offset(tab.right + 120, bar.center.dy);
        expect(at(gap), palette.background, reason: '$mode');
        expect(
          at(Offset(gap.dx, bar.bottom + 60)),
          palette.background,
          reason: '$mode',
        );
        await tester.runAsync(
          () => wallpaper.debugIdle.timeout(const Duration(seconds: 10)),
        );
      }
    });

    testWidgets('the window caption above a page without tabs lets the '
        'wallpaper through and is the canvas otherwise (${brightness.name})', (
      tester,
    ) async {
      view(tester);
      mockChrome();
      for (final mode in [WallpaperLayoutMode.window, null]) {
        final wallpaper = await _wallpaper(tester, mode: mode);
        final chrome = WindowChromeController(supported: true);
        addTearDown(chrome.dispose);
        await tester.pumpWidget(
          _window(
            wallpaper: wallpaper,
            chrome: chrome,
            brightness: brightness,
            tabs: false,
          ),
        );
        await tester.pumpAndSettle();
        expect(caption, findsOneWidget);
        final palette = paletteOf(tester);
        final bar = tester.getRect(caption);
        expect(bar.top, 0);
        final at = await _raster(tester);
        // Right of the title, left of the caption buttons.
        final strip = at(Offset(400, bar.center.dy));
        final page = at(Offset(400, bar.bottom + 80));
        expect(strip, page, reason: '$mode');
        if (mode == null) {
          expect(strip, palette.background);
        } else {
          expect(strip, isNot(palette.background));
        }
        await tester.runAsync(
          () => wallpaper.debugIdle.timeout(const Duration(seconds: 10)),
        );
        await tester.pumpWidget(const SizedBox.shrink());
      }
    });
  }

  Color titleColor(WidgetTester tester, String title) =>
      tester.widget<Text>(find.text(title)).style!.color!;

  for (final brightness in Brightness.values) {
    testWidgets('Android input keybar matches the terminal overlay and keeps '
        'its expanded keys (${brightness.name})', (tester) async {
      view(tester);
      tester.view.padding = const FakeViewPadding(top: 24, bottom: 12);
      final preferences = TerminalKeybarPreferences(
        storeFactory: () => MemoryTerminalKeybarStore(),
      );
      TerminalKeybarPreferences.debugInstance = preferences;
      addTearDown(() {
        TerminalKeybarPreferences.debugInstance = null;
        preferences.dispose();
      });
      final wallpaper = await _wallpaper(
        tester,
        mode: WallpaperLayoutMode.window,
      );
      final chrome = WindowChromeController(supported: false);
      addTearDown(chrome.dispose);
      final terminal = Terminal();
      Widget window(Color background) => _window(
        wallpaper: wallpaper,
        chrome: chrome,
        brightness: brightness,
        tabs: true,
        platform: TargetPlatform.android,
        terminal: background,
        keybarTerminal: terminal,
      );
      final keybar = find.byType(TerminalKeybar);
      final escape = find.descendant(of: keybar, matching: find.text('Esc'));
      Future<void> expectSameSurface() async {
        final at = await _raster(tester);
        final keys = tester.getRect(keybar);
        final page = tester.getRect(find.byType(_TerminalPage));
        final color = at(page.center);
        for (final y in [keys.top + 1, keys.center.dy, keys.bottom - 1]) {
          expect(at(Offset(keys.right - 1, y)), color);
        }
        expect(at(const Offset(800, 12)), color);
        expect(at(Offset(800, tester.getRect(navBar).top + 1)), color);
      }

      await tester.pumpWidget(window(_terminalBackground));
      await tester.pumpAndSettle();
      await expectSameSurface();
      expect(Theme.of(tester.element(escape)).brightness, Brightness.dark);
      await tester.tap(find.text('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ctrl'));
      await tester.pump();
      await tester.tap(find.text('Ctrl'));
      await tester.pumpAndSettle();
      final state = tester.state(keybar);
      final height = tester.getSize(keybar).height;

      for (final overlay in [null, .3, 0.0, 1.0]) {
        wallpaper.setOverlay(overlay, persist: false);
        await tester.pumpAndSettle();
        await expectSameSurface();
        expect(tester.state(keybar), same(state));
        expect(tester.getSize(keybar).height, height);
        expect(find.text('F12'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('terminal-keybar-lock-ctrl')),
          findsOneWidget,
        );
      }

      // Changing the terminal palette must update the shared bar too.
      await tester.pumpWidget(window(const Color(0xFF253343)));
      await tester.pumpAndSettle();
      await expectSameSurface();
      expect(tester.state(keybar), same(state));

      // The shared bar stays docked above the IME as its height changes.
      for (final bottom in [120.0, 180.0, 0.0]) {
        tester.view.padding = FakeViewPadding(
          top: 24,
          bottom: bottom == 0 ? 12 : 0,
        );
        tester.view.viewInsets = FakeViewPadding(bottom: bottom);
        await tester.pumpAndSettle();
        await expectSameSurface();
        expect(
          tester.getRect(keybar).bottom,
          400 - (bottom == 0 ? 12 : bottom),
        );
        expect(tester.state(keybar), same(state));
      }

      // Leaving the window wallpaper restores the app's chrome theme.
      await tester.runAsync(() async {
        wallpaper.setMode(WallpaperLayoutMode.panes);
        await wallpaper.debugIdle.timeout(const Duration(seconds: 10));
      });
      await tester.pumpAndSettle();
      expect(Theme.of(tester.element(escape)).brightness, brightness);
      expect(tester.state(keybar), same(state));
      await tester.runAsync(
        () => wallpaper.reset().timeout(const Duration(seconds: 10)),
      );
      await tester.pumpAndSettle();
      expect(Theme.of(tester.element(escape)).brightness, brightness);
      expect(find.text('F12'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('terminal-keybar-lock-ctrl')),
        findsOneWidget,
      );
      expect(tester.state(keybar), same(state));
      await tester.runAsync(() => wallpaper.debugIdle);
    }, variant: const TargetPlatformVariant({TargetPlatform.android}));
  }

  for (final brightness in Brightness.values) {
    testWidgets('Android status bar follows the terminal overlay and restores '
        'Home (${brightness.name})', (tester) async {
      view(tester);
      tester.view.padding = const FakeViewPadding(top: 24, bottom: 12);
      final wallpaper = await _wallpaper(
        tester,
        mode: WallpaperLayoutMode.window,
      );
      final chrome = WindowChromeController(supported: false);
      addTearDown(chrome.dispose);
      Widget window(Color? terminal) => _window(
        wallpaper: wallpaper,
        chrome: chrome,
        brightness: brightness,
        tabs: true,
        platform: TargetPlatform.android,
        terminal: terminal,
      );

      await tester.pumpWidget(window(null));
      await tester.pumpAndSettle();
      final home = (await _raster(tester))(const Offset(800, 12));
      final homeIcons = SystemChrome.latestStyle!.statusBarIconBrightness;
      await tester.pumpWidget(window(_terminalBackground));
      await tester.pumpAndSettle();
      final pageElement = tester.element(find.byType(_TerminalPage));

      for (final overlay in [null, .3, 0.0, 1.0]) {
        wallpaper.setOverlay(overlay, persist: false);
        await tester.pumpAndSettle();
        final bar = tester.getRect(navBar);
        expect(bar.top, 24);
        final at = await _raster(tester);
        final status = at(const Offset(800, 12));
        expect(status, at(Offset(800, bar.center.dy)), reason: '$overlay');
        expect(status, at(Offset(800, bar.bottom + 60)), reason: '$overlay');
        final style = SystemChrome.latestStyle!;
        expect(style.statusBarColor, Colors.transparent);
        expect(style.systemStatusBarContrastEnforced, isFalse);
        final ink = style.statusBarIconBrightness == Brightness.light
            ? Colors.white
            : Colors.black;
        expect(_contrast(ink, status), greaterThanOrEqualTo(4.5));
        expect(tester.element(find.byType(_TerminalPage)), same(pageElement));
      }

      // Status-bar insets change on fullscreen entry/exit and rotation.
      for (final top in [0.0, 36.0, 24.0]) {
        tester.view.padding = FakeViewPadding(top: top, bottom: 12);
        await tester.pumpAndSettle();
        expect(tester.getRect(navBar).top, top);
        expect(tester.element(find.byType(_TerminalPage)), same(pageElement));
      }

      wallpaper.setOverlay(null, persist: false);
      await tester.pumpWidget(window(null));
      await tester.pumpAndSettle();
      expect((await _raster(tester))(const Offset(800, 12)), home);
      expect(SystemChrome.latestStyle!.statusBarIconBrightness, homeIcons);
      await tester.runAsync(() => wallpaper.debugIdle);
    });
  }

  testWidgets(
    'Android status icons follow a bright wallpaper at zero overlay',
    (tester) async {
      view(tester);
      tester.view.padding = const FakeViewPadding(top: 24);
      final wallpaper = await _wallpaper(
        tester,
        mode: WallpaperLayoutMode.window,
        imageColor: Colors.white,
      );
      final chrome = WindowChromeController(supported: false);
      addTearDown(chrome.dispose);
      await tester.pumpWidget(
        _window(
          wallpaper: wallpaper,
          chrome: chrome,
          brightness: Brightness.light,
          tabs: true,
          platform: TargetPlatform.android,
          terminal: _terminalBackground,
        ),
      );
      await tester.pumpAndSettle();
      expect(
        SystemChrome.latestStyle!.statusBarIconBrightness,
        Brightness.light,
      );
      wallpaper.setOverlay(0, persist: false);
      await tester.pumpAndSettle();
      expect((await _raster(tester))(const Offset(800, 12)), Colors.white);
      expect(
        SystemChrome.latestStyle!.statusBarIconBrightness,
        Brightness.dark,
      );
      wallpaper.setOverlay(1, persist: false);
      await tester.pumpAndSettle();
      expect(
        (await _raster(tester))(const Offset(800, 12)),
        _terminalBackground,
      );
      expect(
        SystemChrome.latestStyle!.statusBarIconBrightness,
        Brightness.light,
      );
      await tester.runAsync(() => wallpaper.debugIdle);
    },
  );

  testWidgets('Android status bar uses the canvas without a window wallpaper', (
    tester,
  ) async {
    view(tester);
    tester.view.padding = const FakeViewPadding(top: 24);
    for (final brightness in Brightness.values) {
      for (final mode in [null, WallpaperLayoutMode.panes]) {
        final wallpaper = await _wallpaper(tester, mode: mode);
        final chrome = WindowChromeController(supported: false);
        addTearDown(chrome.dispose);
        await tester.pumpWidget(
          _window(
            wallpaper: wallpaper,
            chrome: chrome,
            brightness: brightness,
            tabs: true,
            platform: TargetPlatform.android,
            terminal: _terminalBackground,
          ),
        );
        await tester.pumpAndSettle();
        final palette = AppPalette.of(tester.element(navBar));
        final at = await _raster(tester);
        expect(at(const Offset(800, 12)), palette.background);
        expect(
          at(Offset(800, tester.getRect(navBar).center.dy)),
          palette.background,
        );
        expect(
          SystemChrome.latestStyle!.statusBarIconBrightness,
          brightness == Brightness.dark ? Brightness.light : Brightness.dark,
        );
        await tester.runAsync(() => wallpaper.debugIdle);
      }
    }
  });

  // Native iOS lays the app out under its status bar as Android does. In the
  // shared shell (iPad, an unfolded iPhone Duo, an iPhone signed in to a
  // server) the inset continues the tab bar's surface, and the status text is
  // set through statusBarBrightness, the only field iOS reads. These are the
  // native paths: a browser on an iPhone takes neither (skipped on the web).
  const iosDevices = <(String, Size, double)>[
    ('iPad', Size(1024, 768), 24),
    ('iPhone', Size(420, 912), 59),
  ];

  void iosView(WidgetTester tester, Size size, double top) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = FakeViewPadding(top: top, bottom: 20);
    addTearDown(tester.view.reset);
  }

  /// The style [WallpaperStatusBar] publishes, read from the tree: the last
  /// style sent to the platform outlives a test.
  SystemUiOverlayStyle statusRegion(WidgetTester tester) => tester
      .widget<AnnotatedRegion<SystemUiOverlayStyle>>(
        find
            .descendant(
              of: find.byType(WallpaperStatusBar),
              matching: find.byWidgetPredicate(
                (widget) => widget is AnnotatedRegion<SystemUiOverlayStyle>,
              ),
            )
            .first,
      )
      .value;

  /// The ink iOS draws its status text in for [style].
  Color iosStatusInk(SystemUiOverlayStyle style) {
    expect(
      style.statusBarBrightness,
      style.statusBarIconBrightness == Brightness.light
          ? Brightness.dark
          : Brightness.light,
    );
    return style.statusBarBrightness == Brightness.dark
        ? Colors.white
        : Colors.black;
  }

  for (final (device, size, top) in iosDevices) {
    for (final brightness in Brightness.values) {
      testWidgets(
        'iOS status bar follows the terminal overlay and restores Home '
        '($device, ${brightness.name})',
        (tester) async {
          iosView(tester, size, top);
          final wallpaper = await _wallpaper(
            tester,
            mode: WallpaperLayoutMode.window,
          );
          final chrome = WindowChromeController(supported: false);
          addTearDown(chrome.dispose);
          Widget window(Color? terminal) => _window(
            wallpaper: wallpaper,
            chrome: chrome,
            brightness: brightness,
            tabs: true,
            platform: TargetPlatform.iOS,
            terminal: terminal,
          );
          final x = size.width * .8;
          final inset = Offset(x, top / 2);

          await tester.pumpWidget(window(null));
          await tester.pumpAndSettle();
          final home = (await _raster(tester))(inset);
          final homeStyle = statusRegion(tester);
          expect(SystemChrome.latestStyle!.statusBarBrightness,
              homeStyle.statusBarBrightness);
          expect(
            _contrast(iosStatusInk(homeStyle), home),
            greaterThanOrEqualTo(4.5),
          );
          await tester.pumpWidget(window(_terminalBackground));
          await tester.pumpAndSettle();
          final pageElement = tester.element(find.byType(_TerminalPage));

          for (final overlay in [null, .3, 0.0, 1.0]) {
            wallpaper.setOverlay(overlay, persist: false);
            await tester.pumpAndSettle();
            final bar = tester.getRect(navBar);
            expect(bar.top, top);
            final at = await _raster(tester);
            final status = at(inset);
            expect(status, isNot(home), reason: '$overlay');
            expect(status, at(Offset(x, top - 1)), reason: '$overlay');
            expect(status, at(Offset(x, bar.top + 1)), reason: '$overlay');
            expect(status, at(Offset(x, bar.bottom + 60)), reason: '$overlay');
            final style = statusRegion(tester);
            expect(_contrast(iosStatusInk(style), status),
                greaterThanOrEqualTo(4.5));
            final sent = SystemChrome.latestStyle!;
            expect(sent.statusBarBrightness, style.statusBarBrightness);
            expect(sent.statusBarIconBrightness, style.statusBarIconBrightness);
            expect(
              tester.element(find.byType(_TerminalPage)),
              same(pageElement),
            );
          }

          // The inset changes on rotation and in Split View.
          for (final inset in [0.0, 36.0, top]) {
            tester.view.padding = FakeViewPadding(top: inset, bottom: 20);
            await tester.pumpAndSettle();
            expect(tester.getRect(navBar).top, inset);
            expect(
              tester.element(find.byType(_TerminalPage)),
              same(pageElement),
            );
          }

          wallpaper.setOverlay(null, persist: false);
          await tester.pumpWidget(window(null));
          await tester.pumpAndSettle();
          expect((await _raster(tester))(inset), home);
          expect(
            SystemChrome.latestStyle!.statusBarBrightness,
            homeStyle.statusBarBrightness,
          );
          await tester.runAsync(() => wallpaper.debugIdle);
        },
        variant: TargetPlatformVariant.only(TargetPlatform.iOS),
        skip: kIsWeb,
      );
    }
  }

  testWidgets(
    'iOS status text follows a bright wallpaper at zero overlay',
    (tester) async {
      iosView(tester, const Size(1024, 768), 24);
      final wallpaper = await _wallpaper(
        tester,
        mode: WallpaperLayoutMode.window,
        imageColor: Colors.white,
      );
      final chrome = WindowChromeController(supported: false);
      addTearDown(chrome.dispose);
      await tester.pumpWidget(
        _window(
          wallpaper: wallpaper,
          chrome: chrome,
          brightness: Brightness.light,
          tabs: true,
          platform: TargetPlatform.iOS,
          terminal: _terminalBackground,
        ),
      );
      await tester.pumpAndSettle();
      // Light text: the bar itself is dark.
      expect(SystemChrome.latestStyle!.statusBarBrightness, Brightness.dark);
      wallpaper.setOverlay(0, persist: false);
      await tester.pumpAndSettle();
      expect((await _raster(tester))(const Offset(800, 12)), Colors.white);
      expect(SystemChrome.latestStyle!.statusBarBrightness, Brightness.light);
      wallpaper.setOverlay(1, persist: false);
      await tester.pumpAndSettle();
      expect(
        (await _raster(tester))(const Offset(800, 12)),
        _terminalBackground,
      );
      expect(SystemChrome.latestStyle!.statusBarBrightness, Brightness.dark);
      await tester.runAsync(() => wallpaper.debugIdle);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    skip: kIsWeb,
  );

  testWidgets(
    'iOS status bar uses the canvas without a window wallpaper',
    (tester) async {
      iosView(tester, const Size(1024, 768), 24);
      for (final brightness in Brightness.values) {
        for (final mode in [null, WallpaperLayoutMode.panes]) {
          final wallpaper = await _wallpaper(tester, mode: mode);
          final chrome = WindowChromeController(supported: false);
          addTearDown(chrome.dispose);
          await tester.pumpWidget(
            _window(
              wallpaper: wallpaper,
              chrome: chrome,
              brightness: brightness,
              tabs: true,
              platform: TargetPlatform.iOS,
              terminal: _terminalBackground,
            ),
          );
          await tester.pumpAndSettle();
          final palette = AppPalette.of(tester.element(navBar));
          final at = await _raster(tester);
          expect(at(const Offset(800, 12)), palette.background);
          expect(
            at(Offset(800, tester.getRect(navBar).center.dy)),
            palette.background,
          );
          // Dark text on the light canvas, light text on the dark one.
          expect(statusRegion(tester).statusBarBrightness, brightness);
          expect(SystemChrome.latestStyle!.statusBarBrightness, brightness);
          await tester.runAsync(() => wallpaper.debugIdle);
        }
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    skip: kIsWeb,
  );

  for (final brightness in Brightness.values) {
    testWidgets(
      'iOS status bar takes the connection panel\'s surface '
      '(${brightness.name})',
      (tester) async {
        iosView(tester, const Size(1024, 768), 24);
        for (final mode in [
          null,
          WallpaperLayoutMode.window,
          WallpaperLayoutMode.panes,
        ]) {
          final wallpaper = await _wallpaper(tester, mode: mode);
          final chrome = WindowChromeController(supported: false);
          addTearDown(chrome.dispose);
          final progress = ConnectProgress();
          addTearDown(progress.dispose);
          progress.begin();
          await tester.pumpWidget(
            _window(
              wallpaper: wallpaper,
              chrome: chrome,
              brightness: brightness,
              platform: TargetPlatform.iOS,
              tabs: true,
              terminal: _terminalBackground,
              progress: progress,
            ),
          );
          await tester.pump(const Duration(milliseconds: 40));
          final panel = tester
              .widget<Material>(
                find.byKey(const ValueKey('connect_progress_pane')),
              )
              .color!;
          final bar = tester.getRect(navBar);
          expect(bar.top, 24);
          final at = await _raster(tester);
          for (final y in [1.0, 12.0, 23.0, bar.center.dy, bar.bottom + 20]) {
            expect(at(Offset(800, y)), panel, reason: '$mode y=$y');
          }
          final style = statusRegion(tester);
          expect(
            _contrast(iosStatusInk(style), panel),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            SystemChrome.latestStyle!.statusBarBrightness,
            style.statusBarBrightness,
          );
          progress.cancel();
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.runAsync(() => wallpaper.debugIdle);
        }
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
      skip: kIsWeb,
    );
  }

  for (final brightness in Brightness.values) {
    testWidgets(
      'iPhone input keybar matches the terminal overlay and keeps its '
      'expanded keys (${brightness.name})',
      (tester) async {
        iosView(tester, const Size(420, 912), 59);
        final preferences = TerminalKeybarPreferences(
          storeFactory: () => MemoryTerminalKeybarStore(),
        );
        TerminalKeybarPreferences.debugInstance = preferences;
        addTearDown(() {
          TerminalKeybarPreferences.debugInstance = null;
          preferences.dispose();
        });
        final wallpaper = await _wallpaper(
          tester,
          mode: WallpaperLayoutMode.window,
        );
        final chrome = WindowChromeController(supported: false);
        addTearDown(chrome.dispose);
        final terminal = Terminal();
        Widget window(Color background) => _window(
          wallpaper: wallpaper,
          chrome: chrome,
          brightness: brightness,
          tabs: true,
          platform: TargetPlatform.iOS,
          terminal: background,
          keybarTerminal: terminal,
        );
        final keybar = find.byType(TerminalKeybar);
        final escape = find.descendant(of: keybar, matching: find.text('Esc'));
        // The bar's own backdrop filter: the glass blur also raises
        // saturation and would recolor the overlay.
        BackdropFilter glass() => tester.widget<BackdropFilter>(
          find
              .descendant(of: keybar, matching: find.byType(BackdropFilter))
              .first,
        );
        Future<void> expectSameSurface() async {
          final at = await _raster(tester);
          final keys = tester.getRect(keybar);
          final color = at(tester.getRect(find.byType(_TerminalPage)).center);
          // Above and below the keycaps, and between two of them.
          expect(at(Offset(keys.right - 1, keys.top + 1)), color);
          expect(at(Offset(keys.right - 1, keys.bottom - 1)), color);
          expect(at(Offset(keys.left + 1, keys.top + 1)), color);
          expect(at(const Offset(336, 30)), color);
          expect(at(Offset(336, tester.getRect(navBar).top + 1)), color);
        }

        await tester.pumpWidget(window(_terminalBackground));
        await tester.pumpAndSettle();
        await expectSameSurface();
        expect(glass().enabled, isFalse);
        expect(Theme.of(tester.element(escape)).brightness, Brightness.dark);
        final page = (await _raster(tester))(
          tester.getRect(find.byType(_TerminalPage)).center,
        );
        expect(
          _contrast(
            DefaultTextStyle.of(tester.element(escape)).style.color!,
            page,
          ),
          greaterThanOrEqualTo(4.5),
        );
        await tester.tap(find.text('More'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Ctrl'));
        await tester.pump();
        await tester.tap(find.text('Ctrl'));
        await tester.pumpAndSettle();
        final state = tester.state(keybar);
        final height = tester.getSize(keybar).height;
        final escapeElement = tester.element(escape);

        for (final overlay in [null, .3, 0.0, 1.0]) {
          wallpaper.setOverlay(overlay, persist: false);
          await tester.pumpAndSettle();
          await expectSameSurface();
          expect(tester.state(keybar), same(state));
          expect(tester.getSize(keybar).height, height);
          expect(find.text('F12'), findsOneWidget);
          expect(
            find.byKey(const ValueKey('terminal-keybar-lock-ctrl')),
            findsOneWidget,
          );
        }

        // Leaving the window wallpaper restores the keyboard-accessory glass
        // of the app theme in the same slot.
        await tester.runAsync(() async {
          wallpaper.setMode(WallpaperLayoutMode.panes);
          await wallpaper.debugIdle.timeout(const Duration(seconds: 10));
        });
        await tester.pumpAndSettle();
        expect(glass().enabled, isTrue);
        expect(Theme.of(tester.element(escape)).brightness, brightness);
        expect(tester.state(keybar), same(state));
        expect(tester.element(escape), same(escapeElement));
        expect(find.text('F12'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('terminal-keybar-lock-ctrl')),
          findsOneWidget,
        );
        await tester.runAsync(() => wallpaper.debugIdle);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
      skip: kIsWeb,
    );
  }

  // A shell whose pages are opaque (the iPhone shell: its routes slide over
  // each other) continues the whole-window wallpaper with a copy per page.
  for (final brightness in Brightness.values) {
    testWidgets('an opaque page shows the wallpaper exactly as the translucent '
        'scaffold around it (${brightness.name})', (tester) async {
      view(tester);
      // Left half red, right half blue: the boundary is at the window's
      // center, wherever the page is.
      final wallpaper = (await tester.runAsync(() async {
        final recorder = ui.PictureRecorder();
        Canvas(recorder)
          ..drawRect(
            const Rect.fromLTWH(0, 0, 50, 40),
            Paint()..color = const Color(0xFFCC3322),
          )
          ..drawRect(
            const Rect.fromLTWH(50, 0, 50, 40),
            Paint()..color = const Color(0xFF2233CC),
          );
        final picture = recorder.endRecording();
        final image = await picture.toImage(100, 40);
        picture.dispose();
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        image.dispose();
        final created = WallpaperController();
        await created.load(MemoryWallpaperStore());
        created.setBlur(0);
        created.setMode(WallpaperLayoutMode.window);
        expect(
          await created.setImageBytes(data!.buffer.asUint8List()),
          isNull,
        );
        return created;
      }))!;
      addTearDown(wallpaper.dispose);
      const behind = Color(0xFF00FF00);
      const fill = Color(0xFF808080);
      Widget app({Color? color = fill, double dx = 0}) => RepaintBoundary(
        key: _boundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildAppTheme(brightness: brightness),
          builder: (context, child) =>
              WallpaperWindowHost(controller: wallpaper, child: child!),
          home: Scaffold(
            body: Stack(
              children: [
                Positioned(
                  left: 300 + dx,
                  top: 100,
                  width: 400,
                  height: 200,
                  child: ColoredBox(
                    color: behind,
                    child: WallpaperPageBackdrop(
                      color: color,
                      child: const SizedBox.expand(key: ValueKey('page')),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      const inPage = [Offset(450, 200), Offset(550, 200), Offset(699, 299)];
      Future<void> expectContinues({bool imageVisible = true}) async {
        final at = await _raster(tester);
        // The same pixel as the scaffold above the page, on both halves of
        // the image and at the page's corner.
        expect(at(inPage[0]), at(const Offset(450, 50)));
        expect(at(inPage[1]), at(const Offset(550, 50)));
        expect(at(inPage[2]), at(const Offset(699, 50)));
        if (imageVisible) expect(at(inPage[0]), isNot(at(inPage[1])));
        for (final point in inPage) {
          expect(at(point), isNot(behind));
        }
      }

      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      await expectContinues();
      final child = tester.element(find.byKey(const ValueKey('page')));
      for (final overlay in [.3, 0.0, 1.0, null]) {
        wallpaper.setOverlay(overlay, persist: false);
        await tester.pumpAndSettle();
        await expectContinues(imageVisible: overlay != 1.0);
      }
      // A page that slides keeps the image where the window has it.
      await tester.pumpWidget(app(dx: 37));
      await tester.pumpAndSettle();
      await expectContinues();
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();

      // No color: the page is covered by another surface, nothing is painted.
      await tester.pumpWidget(app(color: null));
      await tester.pumpAndSettle();
      expect((await _raster(tester))(inPage[0]), behind);
      expect(tester.element(find.byKey(const ValueKey('page'))), same(child));

      // Only the whole-window wallpaper runs behind pages.
      await tester.pumpWidget(app());
      await tester.runAsync(() async {
        wallpaper.setMode(WallpaperLayoutMode.panes);
        await wallpaper.debugIdle.timeout(const Duration(seconds: 10));
      });
      await tester.pumpAndSettle();
      expect((await _raster(tester))(inPage[0]), fill);
      expect((await _raster(tester))(inPage[1]), fill);
      await tester.runAsync(
        () => wallpaper.reset().timeout(const Duration(seconds: 10)),
      );
      await tester.pumpAndSettle();
      expect((await _raster(tester))(inPage[0]), fill);
      expect(tester.element(find.byKey(const ValueKey('page'))), same(child));
      await tester.runAsync(() => wallpaper.debugIdle);
    });
  }

  testWidgets(
    'the status-bar strip stays off on desktop platforms',
    (tester) async {
      view(tester);
      tester.view.padding = const FakeViewPadding(top: 24);
      final wallpaper = await _wallpaper(
        tester,
        mode: WallpaperLayoutMode.window,
      );
      for (final platform in [
        TargetPlatform.windows,
        TargetPlatform.macOS,
        TargetPlatform.linux,
      ]) {
        final chrome = WindowChromeController(supported: false);
        addTearDown(chrome.dispose);
        await tester.pumpWidget(
          _window(
            wallpaper: wallpaper,
            chrome: chrome,
            brightness: Brightness.light,
            tabs: true,
            platform: platform,
            terminal: _terminalBackground,
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byType(WallpaperStatusBar),
            matching: find.byWidgetPredicate(
              (widget) => widget is AnnotatedRegion<SystemUiOverlayStyle>,
            ),
          ),
          findsNothing,
          reason: '$platform',
        );
        await tester.pumpWidget(const SizedBox.shrink());
      }
      await tester.runAsync(() => wallpaper.debugIdle);
    },
  );

  for (final brightness in Brightness.values) {
    testWidgets('above a terminal the tab bar takes the terminal\'s color '
        'overlay and the dark palette (${brightness.name})', (tester) async {
      view(tester);
      mockChrome();
      final wallpaper = await _wallpaper(
        tester,
        mode: WallpaperLayoutMode.window,
      );
      final chrome = WindowChromeController(supported: true);
      addTearDown(chrome.dispose);
      Widget window(Color? terminal) => _window(
        wallpaper: wallpaper,
        chrome: chrome,
        brightness: brightness,
        tabs: true,
        terminal: terminal,
        extras: true,
      );

      // The window's overlay, as on Home.
      await tester.pumpWidget(window(null));
      await tester.pumpAndSettle();
      final app = AppPalette.of(tester.element(find.byType(Scaffold)));
      final dark = AppPalette.resolve(app.scheme, Brightness.dark);
      final bar = tester.getRect(navBar);
      final tab = tester.getRect(
        find.byKey(const ValueKey('workspace-tab-idle')),
      );
      final gap = Offset(tab.right + 120, bar.center.dy);
      final windowOverlay = (await _raster(tester))(gap);
      expect(titleColor(tester, 'idle'), app.muted);
      final tabElement = tester.element(
        find.byKey(const ValueKey('workspace-tab-ssh')),
      );

      await tester.pumpWidget(window(_terminalBackground));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(WorkspaceTabBar),
          matching: find.byKey(const ValueKey('wallpaper_terminal_bar')),
        ),
        findsOneWidget,
      );
      final at = await _raster(tester);
      // One surface with the terminal below it, edge to edge.
      final page = at(Offset(gap.dx, bar.bottom + 60));
      expect(page, isNot(windowOverlay));
      expect(at(gap), page);
      expect(at(Offset(gap.dx, bar.top + 1)), page);
      expect(at(Offset(gap.dx, bar.bottom - 1)), page);
      expect(at(Offset(tab.center.dx, bar.bottom - 1)), page);
      // The surface is dark in both themes; labels use the dark palette.
      expect(page.computeLuminance(), lessThan(.05));
      expect(titleColor(tester, 'idle'), dark.muted);
      expect(titleColor(tester, 'prod'), dark.text);
      for (final ink in [dark.text, dark.muted]) {
        expect(_contrast(ink, page), greaterThanOrEqualTo(4.5));
      }
      final selected = tester.getRect(
        find.byKey(const ValueKey('workspace-tab-ssh')),
      );
      expect(
        at(Offset(selected.right - 30, selected.top + 3)),
        dark.surfaceSoft,
      );
      // Buttons too: the search button takes its color from the theme it
      // is drawn in, the menu and tab switcher buttons from the bar's
      // palette.
      for (final icon in [
        Icons.search_rounded,
        Icons.menu_rounded,
        Icons.filter_none,
      ]) {
        final found = find.byIcon(icon);
        final color =
            tester.widget<Icon>(found).color ??
            IconTheme.of(tester.element(found)).color!;
        expect(
          _contrast(color, page),
          greaterThanOrEqualTo(4.5),
          reason: '$icon',
        );
      }
      // The tabs were not rebuilt from scratch for it.
      expect(
        tester.element(find.byKey(const ValueKey('workspace-tab-ssh'))),
        same(tabElement),
      );

      // A menu opened from the bar keeps the app theme.
      await tester.tap(
        find.byKey(const ValueKey('workspace-tab-idle')),
        buttons: kSecondaryButton,
      );
      await tester.pumpAndSettle();
      final item = find.byWidgetPredicate((w) => w is PopupMenuEntry);
      expect(item, findsWidgets);
      expect(Theme.of(tester.element(item.first)).brightness, brightness);
      await tester.tapAt(const Offset(5, 395));
      await tester.pumpAndSettle();

      // So do the tab switcher and the preview of a row in it, and the bar
      // keeps the surface of the page that stays under it meanwhile.
      await tester.tap(
        find.byKey(const ValueKey('workspace-more-tabs-button')),
      );
      await tester.pumpAndSettle();
      final row = find.byKey(
        const ValueKey('workspace-tab-preview-target-idle'),
      );
      expect(Theme.of(tester.element(row)).brightness, brightness);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: tester.getCenter(row));
      await tester.pump(const Duration(milliseconds: 300));
      final card = find.byKey(const ValueKey('workspace-tab-window-preview'));
      expect(card, findsOneWidget);
      expect(Theme.of(tester.element(card)).brightness, brightness);
      expect((await _raster(tester))(gap), page);
      await mouse.removePointer();
      await tester.tapAt(const Offset(5, 395));
      await tester.pumpAndSettle();
      expect(card, findsNothing);

      // Back on a page that is not a terminal: the window's overlay again.
      await tester.pumpWidget(window(null));
      await tester.pumpAndSettle();
      expect((await _raster(tester))(gap), windowOverlay);
      expect(titleColor(tester, 'idle'), app.muted);
      expect(tester.takeException(), isNull);
      await tester.runAsync(
        () => wallpaper.debugIdle.timeout(const Duration(seconds: 10)),
      );
    });

    testWidgets('above a terminal the tab bar stays the plain canvas without '
        'a window wallpaper (${brightness.name})', (tester) async {
      view(tester);
      for (final mode in [null, WallpaperLayoutMode.panes]) {
        final wallpaper = await _wallpaper(tester, mode: mode);
        final chrome = WindowChromeController(supported: false);
        addTearDown(chrome.dispose);
        await tester.pumpWidget(
          _window(
            wallpaper: wallpaper,
            chrome: chrome,
            brightness: brightness,
            tabs: true,
            terminal: _terminalBackground,
            extras: true,
          ),
        );
        await tester.pumpAndSettle();
        final palette = AppPalette.of(tester.element(find.byType(Scaffold)));
        expect(
          find.byKey(const ValueKey('wallpaper_terminal_bar')),
          findsNothing,
          reason: '$mode',
        );
        final bar = tester.getRect(navBar);
        final tab = tester.getRect(
          find.byKey(const ValueKey('workspace-tab-idle')),
        );
        final at = await _raster(tester);
        expect(
          at(Offset(tab.right + 120, bar.center.dy)),
          palette.background,
          reason: '$mode',
        );
        expect(titleColor(tester, 'idle'), palette.muted, reason: '$mode');
        await tester.runAsync(
          () => wallpaper.debugIdle.timeout(const Duration(seconds: 10)),
        );
      }
    });
  }

  testWidgets('darkAppThemeOf builds the dark theme of the same scheme once', (
    tester,
  ) async {
    late ThemeData first, second, fromDark;
    Widget app(Brightness brightness, void Function(BuildContext) read) =>
        MaterialApp(
          theme: buildAppTheme(
            brightness: brightness,
            accent: AppAccent.values.last,
          ),
          home: Builder(
            builder: (context) {
              read(context);
              return const SizedBox();
            },
          ),
        );
    await tester.pumpWidget(
      app(Brightness.light, (context) {
        first = darkAppThemeOf(context);
        second = darkAppThemeOf(context);
      }),
    );
    expect(first.brightness, Brightness.dark);
    expect(second, same(first));
    expect(
      first.extension<AppPalette>(),
      AppPalette.resolve(AppAccent.values.last, Brightness.dark),
    );
    await tester.pumpWidget(
      app(Brightness.dark, (context) => fromDark = darkAppThemeOf(context)),
    );
    await tester.pumpAndSettle();
    expect(fromDark.brightness, Brightness.dark);
  });

  testWidgets('dropped down over a fullscreen pane the tab bar stays opaque', (
    tester,
  ) async {
    view(tester);
    var native = false;
    final fullscreen = FullscreenController(
      supported: true,
      read: () async => native,
      changes: const Stream.empty(),
      apply: (value) async => native = value,
    );
    FullscreenController.debugInstance = fullscreen;
    final peek = FullscreenTabsPeek();
    FullscreenTabsPeek.debugInstance = peek;
    addTearDown(() {
      peek.hide();
      FullscreenController.debugInstance = null;
      FullscreenTabsPeek.debugInstance = null;
      fullscreen.dispose();
    });
    final wallpaper = await _wallpaper(
      tester,
      mode: WallpaperLayoutMode.window,
    );
    final chrome = WindowChromeController(supported: false);
    addTearDown(chrome.dispose);
    await tester.pumpWidget(
      _window(
        wallpaper: wallpaper,
        chrome: chrome,
        brightness: Brightness.dark,
        tabs: true,
        platform: TargetPlatform.android,
      ),
    );
    await tester.pumpAndSettle();
    await fullscreen.toggle();
    await tester.pumpAndSettle();
    expect(navBar, findsNothing);
    peek.show();
    await tester.pumpAndSettle();
    expect(navBar, findsOneWidget);
    final bar = tester.getRect(navBar);
    final at = await _raster(tester);
    expect(
      at(Offset(bar.right - 200, bar.center.dy)),
      AppPalette.of(tester.element(navBar)).background,
    );
    await tester.runAsync(
      () => wallpaper.debugIdle.timeout(const Duration(seconds: 10)),
    );
    peek.hide();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
  testWidgets('fullscreen tab peek keeps the connection surface opaque', (
    tester,
  ) async {
    view(tester);
    var native = false;
    final fullscreen = FullscreenController(
      supported: true,
      read: () async => native,
      changes: const Stream.empty(),
      apply: (value) async => native = value,
    );
    FullscreenController.debugInstance = fullscreen;
    final peek = FullscreenTabsPeek();
    FullscreenTabsPeek.debugInstance = peek;
    addTearDown(() {
      peek.hide();
      FullscreenController.debugInstance = null;
      FullscreenTabsPeek.debugInstance = null;
      fullscreen.dispose();
    });
    final wallpaper = await _wallpaper(
      tester,
      mode: WallpaperLayoutMode.window,
    );
    final chrome = WindowChromeController(supported: false);
    addTearDown(chrome.dispose);
    final progress = ConnectProgress()..begin();
    addTearDown(progress.dispose);
    await tester.pumpWidget(
      _window(
        wallpaper: wallpaper,
        chrome: chrome,
        brightness: Brightness.light,
        platform: TargetPlatform.android,
        tabs: true,
        terminal: _terminalBackground,
        progress: progress,
      ),
    );
    await tester.pump(const Duration(milliseconds: 40));
    await fullscreen.toggle();
    await tester.pump(const Duration(milliseconds: 40));
    peek.show();
    await tester.pump(const Duration(milliseconds: 40));
    final bar = tester.getRect(navBar);
    final panel = tester.widget<Material>(
      find.byKey(const ValueKey('connect_progress_pane')),
    );
    expect((await _raster(tester))(Offset(800, bar.center.dy)), panel.color);
    await tester.runAsync(() => wallpaper.debugIdle);
    peek.hide();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
