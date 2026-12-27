// Apple styling is for the native iOS and macOS builds. A browser on a Mac is
// drawn as Windows and a browser on an iPhone or iPad as Android, while
// ThemeData.platform stays the real platform so that behavior keeps following
// it.
//
// kIsWeb is false in the VM, so a browser is pinned here through
// debugVisualPlatformWeb. test/web_apple_style_test.dart runs the same rules
// under the real kIsWeb (`flutter test --platform chrome`).
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/ui/app_density.dart';
import 'package:aterm_client/ui/app_motion.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/apple_hig.dart';
import 'package:aterm_client/ui/home_sidebar.dart';
import 'package:aterm_client/ui/host_card_layout.dart';
import 'package:aterm_client/ui/host_search_field.dart';
import 'package:aterm_client/ui/ios_native/ios_native.dart'
    show IosListSection, IosNativeScope, IosSheetScaffold;
import 'package:aterm_client/ui/settings_scaffold.dart';
import 'package:aterm_client/ui/surfaces.dart';
import 'package:aterm_client/ui/visual_platform.dart';
import 'package:aterm_client/ui/workspace_controls.dart';
import 'package:aterm_client/ui/workspace_menu.dart';
import 'package:flutter/cupertino.dart' show CupertinoPageTransition;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Apple platform -> the reference build a browser on it is drawn as.
const _reference = {
  TargetPlatform.macOS: TargetPlatform.windows,
  TargetPlatform.iOS: TargetPlatform.android,
};

/// The app theme for [platform] as a browser builds it.
ThemeData _browserTheme(
  TargetPlatform platform, {
  Brightness brightness = Brightness.dark,
}) {
  debugVisualPlatformWeb = true;
  return buildAppTheme(platform: platform, brightness: brightness);
}

/// The app theme for [platform] as its native build builds it.
ThemeData _nativeTheme(
  TargetPlatform platform, {
  Brightness brightness = Brightness.dark,
}) {
  debugVisualPlatformWeb = false;
  return buildAppTheme(platform: platform, brightness: brightness);
}

/// An app on [platform], in a browser or native. The flag stays set for the
/// test, since widgets ask for the visual platform while they build.
Widget _app(TargetPlatform platform, Widget home, {required bool browser}) {
  final theme = browser ? _browserTheme(platform) : _nativeTheme(platform);
  final app = MaterialApp(
    localizationsDelegates: AppLocalizationSetup.delegates,
    supportedLocales: AppLocalizationSetup.locales,
    theme: theme,
    scrollBehavior: const AppleScrollBehavior(),
    home: home,
  );
  // The VM keeps kIsWeb false. Match the browser's native-sheet gate too,
  // including dialogs pushed onto the root navigator.
  return browser ? IosNativeScope(enabled: false, child: app) : app;
}

/// A window wide enough that iOS is a tablet: the iPhone shell is a native
/// build's and no browser gets it.
Future<void> _desktopWindow(WidgetTester tester) async {
  await tester.binding.setSurfaceSize(const Size(1200, 800));
  addTearDown(() => tester.binding.setSurfaceSize(null));
}

final _sections = [
  SettingsSection(
    id: 'one',
    title: 'One',
    icon: Icons.dashboard,
    description: 'First',
    builder: (_) => const Text('first page'),
  ),
  SettingsSection(
    id: 'two',
    title: 'Two',
    icon: Icons.shield,
    description: 'Second',
    builder: (_) => const Text('second page'),
  ),
];

/// Matches the track a switch paints: [height] is 32 in the Material shape
/// and 31 in the Cupertino one.
PaintPattern _paintsTrack({required double height, required Color color}) =>
    paints..something((method, arguments) {
      if (method != #drawRRect) return false;
      final track = arguments[0] as RRect;
      final paint = arguments[1] as Paint;
      return track.height == height &&
          paint.color.toARGB32() == color.toARGB32();
    });

/// The track of a switch that is off.
Color _offTrack(AppPalette palette) => palette.controlOff;

void main() {
  tearDown(() => debugVisualPlatformWeb = null);

  group('theme in a browser on an Apple device', () {
    for (final MapEntry(key: platform, value: reference)
        in _reference.entries) {
      for (final brightness in Brightness.values) {
        test('$platform ($brightness) has the ink, shapes, switch and page '
            'motion of $reference', () {
          final theme = _browserTheme(platform, brightness: brightness);
          final expected = _nativeTheme(reference, brightness: brightness);

          // Behavior keeps reading the real platform.
          expect(theme.platform, platform);

          expect(theme.splashFactory, same(expected.splashFactory));
          expect(theme.splashFactory, isNot(same(NoSplash.splashFactory)));
          expect(theme.splashColor, expected.splashColor);
          expect(theme.highlightColor, expected.highlightColor);
          expect(theme.hoverColor, expected.hoverColor);

          expect(theme.cardTheme.shape, expected.cardTheme.shape);
          expect(theme.cardTheme.shape, isA<RoundedRectangleBorder>());
          expect(theme.dialogTheme.shape, expected.dialogTheme.shape);
          expect(theme.dialogTheme.shape, isA<RoundedRectangleBorder>());
          expect(theme.popupMenuTheme.shape, expected.popupMenuTheme.shape);
          expect(theme.popupMenuTheme.shape, isA<RoundedRectangleBorder>());
          expect(theme.menuTheme.style?.shape, expected.menuTheme.style?.shape);
          for (final shapeOf in <ButtonStyle? Function(ThemeData)>[
            (theme) => theme.textButtonTheme.style,
            (theme) => theme.outlinedButtonTheme.style,
            (theme) => theme.filledButtonTheme.style,
            (theme) => theme.segmentedButtonTheme.style,
            (theme) => theme.menuButtonTheme.style,
          ]) {
            final shape = shapeOf(theme)?.shape?.resolve(const {});
            expect(shape, shapeOf(expected)?.shape?.resolve(const {}));
            expect(shape, isA<RoundedRectangleBorder>());
          }
          // Windows and Android leave elevated buttons their Material shape.
          expect(theme.elevatedButtonTheme.style?.shape, isNull);
          expect(expected.elevatedButtonTheme.style?.shape, isNull);

          expect(theme.switchTheme, expected.switchTheme);
          expect(theme.switchTheme.splashRadius, isNull);
          expect(theme.switchTheme.overlayColor, isNull);

          expect(theme.appBarTheme, expected.appBarTheme);
          expect(theme.appBarTheme.centerTitle, isFalse);

          // A route looks its builder up by the real platform.
          expect(
            theme.pageTransitionsTheme.builders[platform],
            isA<AppPageTransitionsBuilder>(),
          );
          expect(
            theme.pageTransitionsTheme.builders[platform],
            expected.pageTransitionsTheme.builders[reference],
          );
        });
      }
    }

    test('only ThemeData.platform tells one browser from another of its '
        'input class', () {
      // Windows is left out: its density has a branch on kIsWeb itself,
      // which the VM cannot take (web_apple_style_test.dart covers it).
      for (final (platform, sibling) in const [
        (TargetPlatform.macOS, TargetPlatform.linux),
        (TargetPlatform.iOS, TargetPlatform.android),
      ]) {
        for (final brightness in Brightness.values) {
          expect(
            _browserTheme(
              platform,
              brightness: brightness,
            ).copyWith(platform: sibling),
            _browserTheme(sibling, brightness: brightness),
            reason: '$platform $brightness',
          );
        }
      }
    });

    test('Android and Linux themes are the same in a browser and native', () {
      for (final platform in const [
        TargetPlatform.android,
        TargetPlatform.linux,
      ]) {
        for (final brightness in Brightness.values) {
          final native = _nativeTheme(platform, brightness: brightness);
          final browser = _browserTheme(platform, brightness: brightness);
          // The page builders kept for the two Apple platforms are never
          // looked up on this one.
          expect(
            browser.copyWith(pageTransitionsTheme: native.pageTransitionsTheme),
            native,
            reason: '$platform $brightness',
          );
          expect(
            browser.pageTransitionsTheme.builders[platform],
            native.pageTransitionsTheme.builders[platform],
          );
        }
      }
    });

    test('a Windows browser keeps the compact proportions of every desktop '
        'browser', () {
      // Native Windows is one point larger (AppDensity.windows); a browser on
      // Windows has always used the shared desktop set, and browsers on macOS
      // and Linux are drawn like it.
      for (final brightness in Brightness.values) {
        final native = _nativeTheme(
          TargetPlatform.windows,
          brightness: brightness,
        );
        final browser = _browserTheme(
          TargetPlatform.windows,
          brightness: brightness,
        );
        expect(
          native.extension<AppDensity>()!.profile,
          AppDensityProfile.windows,
        );
        expect(
          browser.extension<AppDensity>()!.profile,
          AppDensityProfile.compact,
        );
        expect(
          browser.copyWith(platform: TargetPlatform.linux),
          _browserTheme(TargetPlatform.linux, brightness: brightness),
          reason: '$brightness',
        );
      }
    });

    testWidgets('the dark variant of a light theme is built by the same rule', (
      tester,
    ) async {
      for (final platform in _reference.keys) {
        late ThemeData dark;
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey(platform),
            theme: _browserTheme(platform, brightness: Brightness.light),
            home: Builder(
              builder: (context) {
                dark = darkAppThemeOf(context);
                return const SizedBox.shrink();
              },
            ),
          ),
        );
        expect(dark.brightness, Brightness.dark);
        expect(dark.platform, platform);
        expect(dark.cardTheme.shape, isA<RoundedRectangleBorder>());
        expect(dark.splashFactory, isNot(same(NoSplash.splashFactory)));
        expect(
          dark.pageTransitionsTheme.builders[platform],
          isA<AppPageTransitionsBuilder>(),
        );
      }
    });
  });

  group('Apple helpers', () {
    test('isAppleStyled is false for every platform in a browser', () {
      debugVisualPlatformWeb = true;
      for (final platform in TargetPlatform.values) {
        expect(isAppleStyled(platform), isFalse, reason: '$platform');
        expect(
          appleSquircleBorder(BorderRadius.zero, platform: platform),
          isA<RoundedRectangleBorder>(),
          reason: '$platform',
        );
      }
      expect(
        appleSquircleBorder(BorderRadius.zero),
        isA<RoundedRectangleBorder>(),
      );
    });

    test('isAppleStyled is the raw platform test in a native build', () {
      debugVisualPlatformWeb = false;
      for (final platform in TargetPlatform.values) {
        expect(isAppleStyled(platform), isApplePlatform(platform));
        expect(
          appleSquircleBorder(BorderRadius.zero, platform: platform),
          isApplePlatform(platform)
              ? isA<RoundedSuperellipseBorder>()
              : isA<RoundedRectangleBorder>(),
          reason: '$platform',
        );
      }
      expect(
        appleSquircleBorder(BorderRadius.zero),
        isA<RoundedSuperellipseBorder>(),
      );
    });

    test('isApplePlatform stays the raw test, for behavior', () {
      debugVisualPlatformWeb = true;
      expect(isApplePlatform(TargetPlatform.macOS), isTrue);
      expect(isApplePlatform(TargetPlatform.iOS), isTrue);
      expect(isApplePlatform(TargetPlatform.windows), isFalse);
      expect(isApplePlatform(TargetPlatform.android), isFalse);
    });
  });

  for (final platform in _reference.keys) {
    for (final browser in [true, false]) {
      final where = browser ? 'a browser on $platform' : 'native $platform';
      final variant = browser ? 'Windows / Android' : 'Apple';

      testWidgets('$where: context helpers and shapes are $variant', (
        tester,
      ) async {
        await _desktopWindow(tester);
        late bool apple;
        late OutlinedBorder block;
        late OutlinedBorder menu;
        late IconData more;
        late ScrollPhysics physics;
        await tester.pumpWidget(
          _app(
            platform,
            Builder(
              builder: (context) {
                apple = isAppleContext(context);
                block = appBlockShape(context, 16);
                menu = workspaceMenuBorder(context);
                more = appMoreIcon(context);
                physics = ScrollConfiguration.of(context)
                    .getScrollPhysics(context);
                return const SizedBox.shrink();
              },
            ),
            browser: browser,
          ),
        );
        expect(apple, !browser);
        final shape = browser
            ? isA<RoundedRectangleBorder>()
            : isA<RoundedSuperellipseBorder>();
        expect(block, shape);
        expect(menu, shape);
        expect(more, browser ? Icons.more_vert : Icons.more_horiz);
        // How a list scrolls is behavior: it bounces on an Apple system in a
        // browser too.
        expect(physics, isA<BouncingScrollPhysics>());
      });

      testWidgets('$where: Settings category list is the $variant one', (
        tester,
      ) async {
        await _desktopWindow(tester);
        await tester.pumpWidget(
          _app(
            platform,
            Scaffold(body: SettingsScaffold(sections: _sections)),
            browser: browser,
          ),
        );
        final density = AppDensity.of(tester.element(find.text('first page')));
        final row = tester.widget<ListTile>(
          find.byKey(const ValueKey('settings_category_one')),
        );
        final palette = tester.element(find.text('first page')).palette;
        expect(row.selected, isTrue);
        expect(row.selectedTileColor, palette.accent);
        expect(row.selectedColor, palette.onAccent);
        expect((row.title! as Text).style?.fontWeight, FontWeight.w600);
        if (browser) {
          expect(
            row.leading,
            isA<Icon>()
                .having((icon) => icon.icon, 'icon', Icons.dashboard)
                .having((icon) => icon.size, 'size', density.iconMd),
          );
          expect(row.minLeadingWidth, density.iconMd);
          expect(row.horizontalTitleGap, isNull);
          expect(
            row.contentPadding,
            EdgeInsets.symmetric(horizontal: density.space5),
          );
          expect(row.shape, isA<RoundedRectangleBorder>());
        } else {
          // The tinted icon tile of the Apple variant.
          expect(row.leading, isNot(isA<Icon>()));
          expect(row.minLeadingWidth, 28);
          expect(row.shape, isA<RoundedSuperellipseBorder>());
        }
      });

      testWidgets('$where: Settings category picker is the $variant one', (
        tester,
      ) async {
        await _desktopWindow(tester);
        await tester.pumpWidget(
          _app(
            platform,
            Scaffold(
              body: Center(
                child: SizedBox(
                  width: 400,
                  height: 600,
                  child: SettingsScaffold(sections: _sections),
                ),
              ),
            ),
            browser: browser,
          ),
        );
        final picker = find.byType(DropdownButtonFormField<String>);
        expect(picker, findsOneWidget);
        final decoration = tester
            .widget<InputDecorator>(
              find.descendant(
                of: picker,
                matching: find.byType(InputDecorator),
              ),
            )
            .decoration;
        if (browser) {
          // The theme's filled field, as on Windows and Android.
          expect(decoration.filled, isTrue);
          expect(decoration.prefixIcon, isNull);
          expect(
            tester
                .widget<DropdownButton<String>>(
                  find.descendant(
                    of: picker,
                    matching: find.byType(DropdownButton<String>),
                  ),
                )
                .dropdownColor,
            isNull,
          );
        } else {
          expect(decoration.filled, isFalse);
          expect(decoration.prefixIcon, isNotNull);
        }
      });

      testWidgets('$where: Home search field is the $variant one', (
        tester,
      ) async {
        await _desktopWindow(tester);
        final controller = TextEditingController(text: 'ssh root@example.com');
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          _app(
            platform,
            Scaffold(
              body: HostSearchField(
                fieldKey: const ValueKey('search'),
                controller: controller,
                onChanged: (_) {},
                onConnect: (_) {},
              ),
            ),
            browser: browser,
          ),
        );
        final field = tester.widget<TextField>(
          find.byKey(const ValueKey('search')),
        );
        final well = find.descendant(
          of: find.byType(HostSearchField),
          matching: find.byType(AnimatedContainer),
        );
        final connect = tester.widget<TextButton>(
          find.byKey(const ValueKey('quick_connect_action')),
        );
        if (browser) {
          // The plain themed field: no hand-built well around it.
          expect(well, findsNothing);
          expect(field.decoration?.filled, isNull);
          expect(
            field.decoration?.prefixIcon,
            isA<Icon>()
                .having((icon) => icon.size, 'size', 20)
                .having((icon) => icon.color, 'color', isNull),
          );
          expect(
            find.descendant(
              of: find.byType(HostSearchField),
              matching: find.byIcon(Icons.close),
            ),
            findsOneWidget,
          );
          expect(tester.widget<Icon>(find.byIcon(Icons.close)).size, 18);
          expect(connect.style, isNull);
        } else {
          expect(well, findsOneWidget);
          expect(field.decoration?.filled, isFalse);
          expect((field.decoration?.prefixIcon as Icon?)?.size, 19);
          expect(connect.style, isNotNull);
        }
      });

      testWidgets('$where: Home sidebar rows are the $variant ones', (
        tester,
      ) async {
        await _desktopWindow(tester);
        await tester.pumpWidget(
          _app(
            platform,
            Scaffold(
              body: Row(
                children: [
                  HomeSidebar(
                    layout: HomeSidebarLayout.labelled,
                    selected: HomeDestination.hosts,
                    onSelect: (_) {},
                    destinations: const [
                      HomeDestination.hosts,
                      HomeDestination.settings,
                    ],
                  ),
                ],
              ),
            ),
            browser: browser,
          ),
        );
        final palette = tester.element(find.byType(HomeSidebar)).palette;
        final pills = tester
            .widgetList<DecoratedBox>(
              find.descendant(
                of: find.byType(HomeSidebar),
                matching: find.byType(DecoratedBox),
              ),
            )
            .map((box) => box.decoration)
            .whereType<ShapeDecoration>()
            .where((pill) => pill.color != Colors.transparent)
            .toList();
        expect(pills, hasLength(1));
        expect(pills.single.color, palette.accent);
        expect(
          pills.single.shape,
          browser
              ? isA<RoundedRectangleBorder>()
              : isA<RoundedSuperellipseBorder>(),
        );
        final ink = tester.widget<InkWell>(
          find
              .descendant(
                of: find.byType(HomeSidebar),
                matching: find.byType(InkWell),
              )
              .first,
        );
        expect(
          ink.hoverColor,
          palette.text.withValues(alpha: browser ? 0.06 : 0.05),
        );
        expect(ink.highlightColor, browser ? isNull : isNotNull);
      });

      testWidgets(
        '$where: host cards ${browser ? 'keep' : 'drop'} the ripple',
        (tester) async {
          await _desktopWindow(tester);
          await tester.pumpWidget(
            _app(
              platform,
              Scaffold(
                body: HostCardSurface(
                  inkWellKey: const ValueKey('card'),
                  onConnect: () {},
                  child: const SizedBox(width: 200, height: 60),
                ),
              ),
              browser: browser,
            ),
          );
          expect(
            tester
                .widget<InkWell>(find.byKey(const ValueKey('card')))
                .splashFactory,
            browser ? isNull : same(NoSplash.splashFactory),
          );
          expect(
            Theme.of(tester.element(find.byType(HostCardSurface)))
                .splashFactory,
            browser
                ? isNot(same(NoSplash.splashFactory))
                : same(NoSplash.splashFactory),
          );
        },
      );

      final nativePad = !browser && platform == TargetPlatform.iOS;
      testWidgets('$where: host properties use the platform presentation', (
        tester,
      ) async {
        await _desktopWindow(tester);
        await tester.pumpWidget(
          _app(
            platform,
            Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => showHostProperties(
                    context,
                    const HostRecord(
                      id: 'host',
                      name: 'web-1',
                      address: 'web1.example.test',
                      username: 'root',
                    ),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
            browser: browser,
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        final label = find.text('Name');
        expect(label, findsOneWidget);
        expect(
          find.byType(IosSheetScaffold),
          nativePad ? findsOneWidget : findsNothing,
        );
        expect(
          find.ancestor(of: label, matching: find.byType(IosListSection)),
          nativePad ? findsOneWidget : findsNothing,
        );
        expect(
          find.byType(AlertDialog),
          nativePad ? findsNothing : findsOneWidget,
        );
        expect(
          find.ancestor(of: label, matching: find.byType(AppBlock)),
          !browser && !nativePad ? findsOneWidget : findsNothing,
        );
        expect(tester.widget<Text>(label).style, browser ? isNull : isNotNull);
      });

      testWidgets('$where: menu sections are parted by a '
          '${browser ? '1 px rule' : 'hairline'}', (tester) async {
        // A Retina display, where the hairline is half a point.
        tester.view.devicePixelRatio = 2;
        addTearDown(tester.view.resetDevicePixelRatio);
        await _desktopWindow(tester);
        await tester.pumpWidget(
          _app(
            platform,
            Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: WorkspaceMenu(
                  triggerKey: const ValueKey('menu'),
                  actions: [
                    WorkspaceAction('one', 'One', Icons.circle, () {}),
                    const WorkspaceAction.divider(),
                    WorkspaceAction('two', 'Two', Icons.square, () {}),
                  ],
                  builder: (context, open, hovered) =>
                      const SizedBox.square(dimension: 32),
                ),
              ),
            ),
            browser: browser,
          ),
        );
        await tester.tap(find.byKey(const ValueKey('menu')));
        await tester.pumpAndSettle();
        final divider = tester.widget<Divider>(find.byType(Divider));
        final context = tester.element(find.byType(Divider));
        expect(appleHairlineWidth(context), 0.5);
        expect(divider.thickness, browser ? 1 : 0.5);
      });

      testWidgets('$where: switch rows have the '
          '${browser ? 'Material' : 'Cupertino'} shape in the app accent', (
        tester,
      ) async {
        await _desktopWindow(tester);
        Widget rows(TargetPlatform platform, {required bool browser}) => _app(
          platform,
          Scaffold(
            body: Builder(
              builder: (context) => Column(
                children: [
                  appSwitchListTile(
                    context,
                    key: const ValueKey('on'),
                    value: true,
                    onChanged: (_) {},
                    title: const Text('On'),
                  ),
                  appSwitchListTile(
                    context,
                    key: const ValueKey('off'),
                    value: false,
                    onChanged: (_) {},
                    title: const Text('Off'),
                  ),
                ],
              ),
            ),
          ),
          browser: browser,
        );
        Finder switchOf(String key) => find.descendant(
          of: find.byKey(ValueKey(key)),
          matching: find.byType(Switch),
        );

        await tester.pumpWidget(rows(platform, browser: browser));
        final palette = tester.element(find.byType(Column)).palette;
        final height = browser ? 32.0 : 31.0;
        expect(
          switchOf('on'),
          _paintsTrack(height: height, color: palette.accent),
        );
        expect(
          switchOf('off'),
          _paintsTrack(height: height, color: _offTrack(palette)),
        );

        // The reference build paints the Material shape in the same colors.
        await tester.pumpWidget(
          KeyedSubtree(
            key: const ValueKey('reference'),
            child: rows(_reference[platform]!, browser: false),
          ),
        );
        expect(switchOf('on'), _paintsTrack(height: 32, color: palette.accent));
        expect(
          switchOf('off'),
          _paintsTrack(height: 32, color: _offTrack(palette)),
        );
      });

      testWidgets('$where: AppBar title is '
          '${browser ? 'at the start' : 'centered'}', (tester) async {
        await _desktopWindow(tester);
        Future<double> titleLeft(TargetPlatform platform, bool browser) async {
          await tester.pumpWidget(
            KeyedSubtree(
              key: ValueKey((platform, browser)),
              child: _app(
                platform,
                Scaffold(appBar: AppBar(title: const Text('Title'))),
                browser: browser,
              ),
            ),
          );
          return tester.getTopLeft(find.text('Title')).dx;
        }

        final left = await titleLeft(platform, browser);
        final center = tester.getCenter(find.text('Title')).dx;
        final referenceLeft = await titleLeft(_reference[platform]!, false);
        if (browser) {
          expect(left, referenceLeft);
        } else {
          expect(left, greaterThan(referenceLeft));
          expect(center, 600);
        }
      });

      testWidgets(
        '$where: pages ${browser ? 'fade and lift in' : 'slide in '
                  'Cupertino-style'}',
        (tester) async {
          await _desktopWindow(tester);
          final navigator = GlobalKey<NavigatorState>();
          final theme = browser
              ? _browserTheme(platform)
              : _nativeTheme(platform);
          await tester.pumpWidget(
            MaterialApp(
              navigatorKey: navigator,
              theme: theme,
              home: const Scaffold(body: Text('first')),
            ),
          );
          navigator.currentState!.push(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: Text('second')),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));
          expect(
            find.byType(CupertinoPageTransition),
            browser ? findsNothing : findsWidgets,
          );
          await tester.pumpAndSettle();
          expect(find.text('second'), findsOneWidget);
        },
      );
    }
  }
}
