// Opt-in screenshot capture for UI review. Skipped unless
// ATERMIUS_UI_CAPTURE_DIR is set; fonts come from ATERMIUS_UI_FONTS_* paths.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/platform/window_chrome.dart';
import 'package:aterm_client/storage/wallpaper_store.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/surfaces.dart';
import 'package:aterm_client/ui/wallpaper.dart';
import 'package:aterm_client/ui/window_caption.dart';
import 'package:aterm_client/ui/workspace_controls.dart';
import 'package:aterm_client/ui/workspace_tab_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

final _out = Platform.environment['ATERMIUS_UI_CAPTURE_DIR'];
const _channel = MethodChannel('atermius/window_chrome');

Future<void> _fonts() async {
  Future<void> load(String family, List<String> paths) async {
    final loader = FontLoader(family);
    for (final p in paths) {
      if (File(p).existsSync()) {
        loader.addFont(
          Future.value(ByteData.sublistView(File(p).readAsBytesSync())),
        );
      }
    }
    await loader.load();
  }

  final sdk = Platform.environment['ATERMIUS_UI_FONTS_SDK']!;
  await load('Roboto', [
    '$sdk/Roboto-Regular.ttf',
    '$sdk/Roboto-Medium.ttf',
    '$sdk/Roboto-Bold.ttf',
  ]);
  await load('MaterialIcons', ['$sdk/MaterialIcons-Regular.otf']);
  await load('NotoSansSC', [Platform.environment['ATERMIUS_UI_FONTS_CJK']!]);
  // The app theme's own fallback name for zh: the bar over a terminal is
  // drawn in the app's dark theme, which this file's [_theme] does not see.
  await load('Noto Sans SC', [Platform.environment['ATERMIUS_UI_FONTS_CJK']!]);
}

ThemeData _theme(Brightness brightness) {
  final base = buildAppTheme(brightness: brightness);
  return base.copyWith(
    textTheme: base.textTheme.apply(
      fontFamily: 'Roboto',
      fontFamilyFallback: const ['NotoSansSC'],
    ),
    primaryTextTheme: base.primaryTextTheme.apply(
      fontFamily: 'Roboto',
      fontFamilyFallback: const ['NotoSansSC'],
    ),
  );
}

/// A photo-like test image: sky gradient, sun, hills.
Future<Uint8List> _photo(int w, int h) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  final rect = Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble());
  canvas.drawRect(
    rect,
    Paint()
      ..shader = ui.Gradient.linear(rect.topLeft, rect.bottomRight, const [
        Color(0xFF1B2A6B),
        Color(0xFF7B3FA0),
        Color(0xFFE8704A),
        Color(0xFFF7C860),
      ], const [0, .4, .75, 1]),
  );
  canvas.drawCircle(
    Offset(w * .72, h * .2),
    h * .16,
    Paint()..color = const Color(0xFFFFF3C4),
  );
  final hills = Path()
    ..moveTo(0, h * .78)
    ..quadraticBezierTo(w * .25, h * .5, w * .5, h * .74)
    ..quadraticBezierTo(w * .75, h * .95, w * 1.0, h * .62)
    ..lineTo(w * 1.0, h * 1.0)
    ..lineTo(0, h * 1.0)
    ..close();
  canvas.drawPath(hills, Paint()..color = const Color(0xFF14323A));
  for (var i = 0; i < 9; i++) {
    canvas.drawCircle(
      Offset(w * (.08 + i * .11), h * (.1 + (i % 3) * .07)),
      h * .012,
      Paint()..color = Colors.white,
    );
  }
  final picture = recorder.endRecording();
  final image = await picture.toImage(w, h);
  picture.dispose();
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}

final _boundary = GlobalKey();

/// The default terminal theme's background (Atermius Dark).
const _terminalBackground = Color(0xFF0F1425);

/// What a terminal tab shows under the bar: the wallpaper under the
/// terminal's overlay, the terminal's background at its opacity, text.
class _TerminalPage extends StatelessWidget {
  const _TerminalPage();

  @override
  Widget build(BuildContext context) => WallpaperTerminalBackdrop(
    child: ColoredBox(
      color: _terminalBackground.withValues(
        alpha: wallpaperTerminalBackgroundOpacity(context),
      ),
      child: const Padding(
        padding: EdgeInsets.all(12),
        child: Align(
          alignment: Alignment.topLeft,
          child: Text(
            'root@prod-web-01:~# uptime\n'
            ' 21:52:07 up 41 days,  3:12,  2 users,  load average: 0.08, 0.11, 0.09\n'
            'root@prod-web-01:~# ',
            style: TextStyle(
              color: Color(0xFF21B568),
              fontSize: 14,
              height: 1.35,
              fontFamily: 'Roboto',
            ),
          ),
        ),
      ),
    ),
  );
}

Widget _shell({
  required WallpaperController controller,
  required Brightness brightness,
  required WindowChromeController chrome,
  required String selected,
  bool locked = false,
  bool terminal = false,
}) => RepaintBoundary(
  key: _boundary,
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    locale: const Locale('zh'),
    localizationsDelegates: AppLocalizationSetup.delegates,
    supportedLocales: AppLocalizationSetup.locales,
    theme: _theme(brightness),
    // Same nesting as main.dart: wallpaper host outermost.
    builder: (context, child) => WallpaperWindowHost(
      controller: controller,
      child: WindowsWindowChrome(
        controller: chrome,
        title: 'Atermius',
        navigationEmbedded: () => !locked,
        child: child!,
      ),
    ),
    home: locked
        ? Scaffold(
            body: Center(
              child: AppBlock(
                width: 360,
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Builder(
                      builder: (context) => Text(
                        '工作区已锁定',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                    ),
                    const SizedBox(height: 16),
                    const TextField(
                      decoration: InputDecoration(labelText: '账户密码'),
                    ),
                    const SizedBox(height: 16),
                    FilledButton(onPressed: () {}, child: const Text('解锁工作区')),
                  ],
                ),
              ),
            ),
          )
        : Scaffold(
      body: SizedBox.expand(
        child: Column(
          children: [
            WorkspaceTabBar(
              terminalBackground: terminal ? _terminalBackground : null,
              tabs: const [
                WorkspaceTab(id: 'hosts', title: '主页', isHome: true),
                WorkspaceTab(
                  id: 'a',
                  title: 'prod-web-01',
                  isConnected: true,
                ),
                WorkspaceTab(id: 'b', title: 'db-replica', isConnected: true),
                WorkspaceTab(id: 'c', title: '路由器 · core'),
              ],
              selectedId: selected,
              onSelect: (_) {},
              onClose: (_) {},
              onSearch: () {},
              onToggleTools: () {},
              homeMenuActions: [
                WorkspaceAction('x', '新建', Icons.add_rounded, () {}),
              ],
            ),
            if (terminal)
              const Expanded(child: _TerminalPage())
            else
            Expanded(
              child: Builder(
                builder: (context) {
                  final palette = context.palette;
                  return Row(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(8, 2, 0, 8),
                        child: SizedBox(
                          width: 200,
                          child: GlassSurface(
                            tint: wallpaperWindowFill(
                              context,
                              palette.rail,
                              opacity: .72,
                            ),
                            borderRadius: BorderRadius.circular(16),
                            child: Padding(
                              padding: const EdgeInsets.all(16),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  for (final label in [
                                    '主机',
                                    '端口转发',
                                    '代码片段',
                                    '密钥',
                                    '设置',
                                  ])
                                    Padding(
                                      padding: const EdgeInsets.only(
                                        bottom: 16,
                                      ),
                                      child: Text(label),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(12, 2, 12, 8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 12,
                                ),
                                child: Text(
                                  '主机',
                                  style: Theme.of(
                                    context,
                                  ).textTheme.titleLarge,
                                ),
                              ),
                              Wrap(
                                spacing: 12,
                                runSpacing: 12,
                                children: [
                                  for (final name in [
                                    'prod-web-01',
                                    'db-replica',
                                    '路由器 · core',
                                    'backup',
                                  ])
                                    AppBlock(
                                      width: 220,
                                      height: 84,
                                      padding: const EdgeInsets.all(16),
                                      child: Text(name),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    ),
  ),
);

void main() {
  final skip = _out == null;
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    if (!skip) await _fonts();
  });

  for (final brightness in Brightness.values) {
    for (final wallpaper in [true, false]) {
      // The last one is phone width: the compact tab switcher on Android.
      for (final (caption, locked, terminal, phone) in [
        (true, false, false, false),
        (false, false, false, false),
        (true, true, false, false),
        (true, false, true, false),
        (false, false, true, false),
        (false, false, true, true),
      ]) {
        testWidgets(
          'tab bar ${brightness.name} wallpaper=$wallpaper caption=$caption '
          'locked=$locked terminal=$terminal phone=$phone',
          (tester) async {
            tester.view.devicePixelRatio = 1;
            tester.view.physicalSize = Size(phone ? 420 : 1180, 420);
            addTearDown(tester.view.reset);
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
                .setMockMethodCallHandler(_channel, (call) async {
                  if (call.method == 'enable' || call.method == 'getState') {
                    return {
                      'enabled': true,
                      'maximized': false,
                      'minimized': false,
                      'focused': true,
                      'captionHeight': 31.0,
                    };
                  }
                  return null;
                });
            addTearDown(
              () => TestDefaultBinaryMessengerBinding
                  .instance
                  .defaultBinaryMessenger
                  .setMockMethodCallHandler(_channel, null),
            );
            final controller = (await tester.runAsync(() async {
              final created = WallpaperController();
              await created.load(MemoryWallpaperStore());
              created.setBlur(0);
              if (wallpaper) {
                expect(
                  await created.setImageBytes(
                    await _photo(phone ? 420 : 1180, 420),
                  ),
                  isNull,
                );
              }
              return created;
            }))!;
            addTearDown(controller.dispose);
            final chrome = WindowChromeController(supported: caption);
            addTearDown(chrome.dispose);
            await tester.pumpWidget(
              _shell(
                controller: controller,
                brightness: brightness,
                chrome: chrome,
                selected: 'a',
                locked: locked,
                terminal: terminal,
              ),
            );
            await tester.pumpAndSettle();
            await tester.runAsync(() async {
              final render =
                  _boundary.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary;
              final image = await render.toImage();
              final png = await image.toByteData(
                format: ui.ImageByteFormat.png,
              );
              File(
                '$_out/tabbar_${brightness.name}_${wallpaper ? 'wall' : 'plain'}_${locked ? 'locked' : caption ? 'win' : phone ? 'phone' : 'touch'}${terminal ? '_term' : ''}.png',
              ).writeAsBytesSync(png!.buffer.asUint8List());
            });
            await tester.runAsync(
              () => controller.debugIdle.timeout(const Duration(seconds: 10)),
            );
          },
          skip: skip,
        );
      }
    }
  }
}
