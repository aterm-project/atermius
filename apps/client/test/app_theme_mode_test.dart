import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/storage/app_theme_store.dart';
import 'package:aterm_client/ui/app_density.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:aterm_client/ui/app_theme_mode.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

double _contrast(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  final hi = la > lb ? la : lb, lo = la > lb ? lb : la;
  return (hi + .05) / (lo + .05);
}

void main() {
  group('buildAppTheme', () {
    test('default callers get the dark ocean theme', () {
      expect(defaultAppAccent, AppAccent.ocean);
      final theme = buildAppTheme();
      final ocean = AppPalette.resolve(AppAccent.ocean, Brightness.dark);
      expect(theme.brightness, Brightness.dark);
      expect(theme.scaffoldBackgroundColor, const Color(0xFF1C2027));
      expect(theme.scaffoldBackgroundColor, ocean.background);
      expect(theme.colorScheme.primary, ocean.accent);
      expect(theme.colorScheme.surface, ocean.surface);
      expect(theme.extension<AppPalette>(), same(ocean));
      expect(AppPalette.fallback(), same(ocean));
      // R7 density stays installed.
      expect(theme.extension<AppDensity>(), isNotNull);
    });

    test('light theme: grey canvas, off-white blocks, readable text roles', () {
      final theme = buildAppTheme(brightness: Brightness.light);
      final p = theme.extension<AppPalette>()!;
      expect(theme.brightness, Brightness.light);
      expect(p, same(AppPalette.resolve(defaultAppAccent, Brightness.light)));
      expect(theme.scaffoldBackgroundColor, p.background);
      expect(theme.scaffoldBackgroundColor, isNot(const Color(0xFFFFFFFF)));
      // Blocks are told apart from the canvas by fill, not by an outline.
      expect(theme.cardTheme.color, p.surface);
      expect((theme.cardTheme.shape! as OutlinedBorder).side, BorderSide.none);
      expect(
        theme.colorScheme.primary,
        AppPalette.resolve(defaultAppAccent, Brightness.dark).accent,
      );
      for (final role in [p.text, p.muted, p.accentText, p.orange, p.red]) {
        expect(_contrast(role, p.surface), greaterThanOrEqualTo(4.5));
        expect(_contrast(role, p.surfaceRaised), greaterThanOrEqualTo(4.5));
      }
      expect(_contrast(p.onAccent, p.accent), greaterThanOrEqualTo(4.5));
      expect(_contrast(p.onErrorContainer, p.errorContainer), greaterThan(7));
    });

    // AnimatedTheme animates whenever a rebuilt theme is not == the last one,
    // so state-dependent colors must be value types, not closures.
    for (final brightness in Brightness.values) {
      test('$brightness theme builds compare equal', () {
        expect(
          buildAppTheme(brightness: brightness),
          buildAppTheme(brightness: brightness),
        );
      });
    }

    for (final brightness in Brightness.values) {
      test('$brightness tooltips are dark with explicit white text', () {
        final tooltip = buildAppTheme(brightness: brightness).tooltipTheme;
        final background = (tooltip.decoration! as BoxDecoration).color!;
        final text = tooltip.textStyle!.color!;
        expect(text, const Color(0xFFFFFFFF));
        expect(background.computeLuminance(), lessThan(.05));
        expect(_contrast(text, background), greaterThanOrEqualTo(7));
      });
    }
  });

  group('color schemes', () {
    test('ocean supplies the base palette', () {
      expect(
        AppPalette.resolve(AppAccent.ocean, Brightness.dark),
        same(AppPalette.dark),
      );
      expect(
        AppPalette.resolve(AppAccent.ocean, Brightness.light),
        same(AppPalette.light),
      );
      expect(AppAccent.ocean.neutral(AppColors.line), AppColors.line);
    });

    for (final accent in AppAccent.values) {
      for (final brightness in Brightness.values) {
        test('${accent.code} ${brightness.name} keeps readable text roles', () {
          final theme = buildAppTheme(brightness: brightness, accent: accent);
          final p = theme.extension<AppPalette>()!;
          expect(p, same(AppPalette.resolve(accent, brightness)));
          expect(theme.colorScheme.primary, p.accent);
          expect(theme.colorScheme.secondary, p.accentText);
          expect(theme.colorScheme.tertiary, p.complement);
          expect(
            _contrast(p.actionFill, p.onActionFill),
            greaterThanOrEqualTo(4.5),
          );
          for (final ink in [
            p.accentText,
            p.accentSoft,
            p.info,
            p.hostBlue,
            p.actionFill,
          ]) {
            expect(
              HSLColor.fromColor(ink).hue,
              isNot(inInclusiveRange(185, 230)),
            );
          }
          expect({
            p.accentText,
            p.complement,
            p.tools,
            p.activity,
          }, hasLength(4));
          for (final ink in [p.accentText, p.complement, p.tools, p.activity]) {
            for (final bg in [p.surface, p.rail, p.background]) {
              expect(_contrast(ink, bg), greaterThanOrEqualTo(4.5));
            }
            expect(
              HSLColor.fromColor(ink).hue,
              isNot(inInclusiveRange(70, 185)),
            );
          }
          expect(
            _contrast(p.complement, p.onAccentText),
            greaterThanOrEqualTo(4.5),
          );
          expect(theme.scaffoldBackgroundColor, p.background);
          final canvas = p.background.computeLuminance();
          final card = p.blockFill(1).computeLuminance();
          // Limit glare on a full grid, and keep the card visible on the canvas.
          expect(canvas, p.isDark ? greaterThan(.01) : lessThan(.8));
          expect(card, p.isDark ? lessThan(.05) : lessThan(.91));
          expect(_contrast(p.surface, p.background), greaterThan(1.12));
          expect(card, greaterThan(canvas));
          final thumb = theme.switchTheme.thumbColor!.resolve({})!;
          expect(_contrast(thumb, p.controlOff), greaterThanOrEqualTo(3));
          // A live session tints its host card, including behind the address.
          for (final fill in [p.surface, p.tinted(p.hostBlue)]) {
            expect(_contrast(p.text, fill), greaterThanOrEqualTo(7));
            expect(_contrast(p.muted, fill), greaterThanOrEqualTo(5));
          }
          expect(theme.colorScheme.onSurface, p.text);
          expect(theme.colorScheme.onSurfaceVariant, p.muted);
          for (final surface in [
            p.background,
            p.rail,
            p.surface,
            p.surfaceRaised,
            p.surfaceSoft,
          ]) {
            expect(_contrast(p.controlOff, surface), greaterThanOrEqualTo(3));
            for (final role in [
              p.text,
              p.muted,
              p.hint,
              p.accentText,
              p.accentSoft,
              p.info,
              p.hostBlue,
              p.red,
              p.orange,
            ]) {
              expect(
                _contrast(role, surface),
                greaterThanOrEqualTo(4.5),
                reason: '$role on $surface',
              );
            }
          }
          expect(_contrast(p.onAccent, p.accent), greaterThanOrEqualTo(4.5));
          expect(
            _contrast(p.onAccentContainer, p.accentContainer),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            _contrast(p.onAccentText, p.accentText),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            _contrast(p.codeText, p.codeBackground),
            greaterThanOrEqualTo(7),
          );
          // Status colors are the same in every scheme.
          final base = brightness == Brightness.dark
              ? AppPalette.dark
              : AppPalette.light;
          expect([p.red, p.orange, p.info], [base.red, base.orange, base.info]);
          expect(p.brightness, brightness);
        });
      }
    }

    test('schemes differ visibly from each other', () {
      final accents = {
        for (final accent in AppAccent.values)
          AppPalette.resolve(accent, Brightness.dark).accent,
      };
      expect(accents, hasLength(AppAccent.values.length));
      // Hue moves, lightness stays: every fill is about as bright as ocean.
      final reference = AppColors.accent.computeLuminance();
      for (final color in accents) {
        expect(color.computeLuminance(), closeTo(reference, .06));
      }
    });
  });

  group('AppThemeController', () {
    test('missing, invalid and failing reads keep the dark default', () async {
      for (final stored in [null, '', 'neon', 'x' * 40]) {
        final controller = AppThemeController();
        await controller.load(MemoryAppThemeStore(stored));
        expect(controller.preference, AppThemePreference.dark);
        expect(controller.themeMode, ThemeMode.dark);
        expect(controller.accent, AppAccent.ocean);
      }
    });

    test('restores and persists explicit choices', () async {
      final store = MemoryAppThemeStore('light');
      final controller = AppThemeController();
      await controller.load(store);
      expect(controller.themeMode, ThemeMode.light);
      await controller.setPreference(AppThemePreference.system);
      expect(controller.themeMode, ThemeMode.system);
      expect(store.value, 'system:ocean');
      expect(controller.writeFailed, isFalse);
    });

    test(
      'the color scheme is stored after the theme, ocean by default',
      () async {
        // A bare theme code (what versions with the emerald default wrote)
        // now means the default scheme.
        final store = MemoryAppThemeStore('light');
        final controller = AppThemeController();
        await controller.load(store);
        expect(controller.accent, AppAccent.ocean);
        await controller.setAccent(AppAccent.violet);
        expect(controller.accent, AppAccent.violet);
        expect(controller.themeMode, ThemeMode.light);
        expect(store.value, 'light:violet');
        await controller.setPreference(AppThemePreference.system);
        expect(store.value, 'system:violet');
        for (final accent in AppAccent.values) {
          expect(
            encodeAppTheme(AppThemePreference.system, accent).length,
            lessThanOrEqualTo(appThemeStoreMaxLength),
          );
        }

        final restored = AppThemeController();
        await restored.load(store);
        expect(restored.accent, AppAccent.violet);
        expect(restored.preference, AppThemePreference.system);

        // Retired schemes keep the user's brightness preference.
        await restored.load(MemoryAppThemeStore('light:emerald'));
        expect(restored.preference, AppThemePreference.light);
        expect(restored.accent, AppAccent.ocean);
        expect(AppAccent.values.map((a) => a.code), isNot(contains('emerald')));
      },
    );

    test('an unknown color scheme keeps the stored theme', () async {
      for (final stored in ['light:neon', 'light:', 'light:ocean:x']) {
        final controller = AppThemeController();
        await controller.load(MemoryAppThemeStore(stored));
        expect(controller.preference, AppThemePreference.light, reason: stored);
        expect(controller.accent, AppAccent.ocean, reason: stored);
      }
      final controller = AppThemeController();
      await controller.load(MemoryAppThemeStore('neon:violet'));
      expect(controller.preference, AppThemePreference.dark);
      expect(controller.accent, AppAccent.violet);
    });

    test('a failed write still applies and is reported', () async {
      final store = MemoryAppThemeStore()..failWith = StateError('disk');
      final controller = AppThemeController();
      await controller.load(store);
      await controller.setPreference(AppThemePreference.light);
      expect(controller.themeMode, ThemeMode.light);
      expect(controller.writeFailed, isTrue);
    });
  });

  testWidgets('switching theme applies in place and keeps State and drafts', (
    tester,
  ) async {
    final controller = AppThemeController();
    await controller.load(MemoryAppThemeStore());
    final draft = TextEditingController(text: 'unsaved draft');
    addTearDown(draft.dispose);
    var created = 0;
    await tester.pumpWidget(
      AppThemeModeBuilder(
        controller: controller,
        builder: (context, mode) => MaterialApp(
          localizationsDelegates: AppLocalizationSetup.delegates,
          supportedLocales: AppLocalizationSetup.locales,
          theme: buildAppTheme(
            brightness: Brightness.light,
            accent: controller.accent,
          ),
          darkTheme: buildAppTheme(accent: controller.accent),
          themeMode: mode,
          home: Scaffold(
            body: ListView(
              children: [
                _Counter(onCreate: () => created++),
                TextField(key: const ValueKey('draft'), controller: draft),
                AppThemeSettings(controller: controller),
                const Tooltip(message: 'Hint', child: Text('target')),
              ],
            ),
          ),
        ),
      ),
    );
    BuildContext ctx() => tester.element(find.text('target'));
    expect(Theme.of(ctx()).brightness, Brightness.dark);

    await tester.tap(find.byKey(const ValueKey('app_theme_light')));
    await tester.pumpAndSettle();
    expect(controller.preference, AppThemePreference.light);
    expect(Theme.of(ctx()).brightness, Brightness.light);
    expect(ctx().palette.isDark, isFalse);
    expect(created, 1, reason: 'subtree must not be recreated');
    expect(draft.text, 'unsaved draft');
    expect(find.text('unsaved draft'), findsOneWidget);

    // Color scheme: applies to the shown theme in place, like the theme.
    for (final accent in AppAccent.values) {
      expect(find.byKey(ValueKey('app_accent_${accent.code}')), findsOneWidget);
    }
    await tester.ensureVisible(find.byKey(const ValueKey('app_accent_violet')));
    await tester.tap(find.byKey(const ValueKey('app_accent_violet')));
    await tester.pumpAndSettle();
    expect(controller.accent, AppAccent.violet);
    expect(
      ctx().palette,
      same(AppPalette.resolve(AppAccent.violet, Brightness.light)),
    );
    expect(
      Theme.of(ctx()).colorScheme.primary,
      AppPalette.resolve(AppAccent.violet, Brightness.light).accent,
    );
    expect(created, 1, reason: 'subtree must not be recreated');
    expect(draft.text, 'unsaved draft');
    expect(tester.takeException(), isNull);

    // The rendered tooltip label is white on the light theme too.
    tester.state<TooltipState>(find.byType(Tooltip)).ensureTooltipVisible();
    await tester.pumpAndSettle();
    final label = tester.widget<RichText>(
      find.byWidgetPredicate(
        (widget) => widget is RichText && widget.text.toPlainText() == 'Hint',
      ),
    );
    expect(label.text.style?.color, const Color(0xFFFFFFFF));
  });
}

class _Counter extends StatefulWidget {
  const _Counter({required this.onCreate});
  final VoidCallback onCreate;
  @override
  State<_Counter> createState() => _CounterState();
}

class _CounterState extends State<_Counter> {
  @override
  void initState() {
    super.initState();
    widget.onCreate();
  }

  @override
  Widget build(BuildContext context) => const SizedBox(height: 1);
}
