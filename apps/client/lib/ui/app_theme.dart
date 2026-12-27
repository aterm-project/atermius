import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';

import 'app_density.dart';
import 'app_motion.dart';
import 'apple_hig.dart';
import 'visual_platform.dart';
import 'whole_words.dart';

abstract final class AppColors {
  static const background = Color(0xFF1C2027);
  static const surface = Color(0xFF292E37);
  static const surfaceRaised = Color(0xFF333944);
  static const surfaceSoft = Color(0xFF3B414C);
  static const line = Color(0xFF515967);
  static const text = Color(0xFFE3E8F0);
  static const muted = Color(0xFFB0BBC9);

  /// Indigo app emphasis. `accent` fills large controls (filled
  /// buttons, switches, selection borders) and always pairs with [onAccent];
  /// indigo text and small glyphs on dark surfaces use [accentText] for
  /// legible WCAG AA+ contrast. Terminal text colors are owned by
  /// `terminal_color_theme.dart` and are deliberately not derived from these
  /// values.
  static const accent = Color(0xFF5341B5);
  static const onAccent = Color(0xFFFFFFFF);
  static const accentContainer = Color(0xFF352C62);
  static const onAccentContainer = Color(0xFFF1EDFF);
  static const accentText = Color(0xFFB9A6FF);
  static const onAccentText = Color(0xFF1B1238);
  static const accentSoft = Color(0xFFD3C7FF);
  // Compatibility names for existing surfaces share the indigo emphasis.
  static const lime = accentText;
  static const teal = accentSoft;
  static const online = Color(0xFF8862E4);
  static const orange = Color(0xFFFFB55E);
  static const red = Color(0xFFFF8F94);
}

/// App color scheme: the accent and the tint of the neutral surfaces that go
/// with it. [code] is the stable persisted value; never rename it.
///
/// [ocean] keeps its stored code and now uses indigo. The remaining schemes
/// rotate its accents in OKLCH and tint surfaces with the same hue. Status
/// colors stay independent of the accent.
enum AppAccent {
  ocean('ocean', 0, 1, 1),
  violet('violet', 28, 1.12, 1),
  rose('rose', 70, 1.2, 1),
  amber('amber', 154, 1.5, 1),
  graphite('graphite', 0, .15, .5);

  const AppAccent(
    this.code,
    this.hueShift,
    this.accentChroma,
    this.neutralChroma,
  );

  final String code;
  final double hueShift;
  final double accentChroma;
  final double neutralChroma;

  static AppAccent parse(String? value) {
    final normalized = value?.trim().toLowerCase();
    for (final accent in values) {
      if (accent.code == normalized) return accent;
    }
    return defaultAppAccent;
  }

  /// A neutral chrome color of the indigo palette in this scheme.
  Color neutral(Color color) =>
      this == ocean ? color : _retint(color, this, accent: false);
}

/// Color scheme used on every platform until the user picks another one.
const defaultAppAccent = AppAccent.ocean;

/// OKLCH hue of the indigo accent; tinted neutrals of the other schemes sit
/// on the rotated accent hue.
const _indigoHue = 286.0;

double _srgbToLinear(double c) =>
    c <= .04045 ? c / 12.92 : math.pow((c + .055) / 1.055, 2.4).toDouble();

double _linearToSrgb(double c) =>
    c <= .0031308 ? 12.92 * c : 1.055 * math.pow(c, 1 / 2.4) - .055;

double _cbrt(double x) =>
    x < 0 ? -math.pow(-x, 1 / 3).toDouble() : math.pow(x, 1 / 3).toDouble();

/// Linear sRGB of an OKLCH color (may lie outside 0..1).
(double, double, double) _oklchToLinear(double l, double c, double hue) {
  final a = c * math.cos(hue * math.pi / 180);
  final b = c * math.sin(hue * math.pi / 180);
  final l_ = math.pow(l + .3963377774 * a + .2158037573 * b, 3).toDouble();
  final m_ = math.pow(l - .1055613458 * a - .0638541728 * b, 3).toDouble();
  final s_ = math.pow(l - .0894841775 * a - 1.2914855480 * b, 3).toDouble();
  return (
    4.0767416621 * l_ - 3.3077115913 * m_ + .2309699292 * s_,
    -1.2684380046 * l_ + 2.6097574011 * m_ - .3413193965 * s_,
    -.0041960863 * l_ - .7034186147 * m_ + 1.7076147010 * s_,
  );
}

bool _inGamut((double, double, double) rgb) {
  bool ok(double v) => v >= -1e-4 && v <= 1 + 1e-4;
  return ok(rgb.$1) && ok(rgb.$2) && ok(rgb.$3);
}

/// [color] in [scheme]: same lightness, rotated hue and scaled chroma. Colors
/// the display cannot show lose chroma only, never lightness.
Color _retint(Color color, AppAccent scheme, {required bool accent}) {
  final r = _srgbToLinear(color.r);
  final g = _srgbToLinear(color.g);
  final b = _srgbToLinear(color.b);
  final l_ = _cbrt(.4122214708 * r + .5363325363 * g + .0514459929 * b);
  final m_ = _cbrt(.2119034982 * r + .6806995451 * g + .1073969566 * b);
  final s_ = _cbrt(.0883024619 * r + .2817188376 * g + .6299787005 * b);
  final lightness = .2104542553 * l_ + .7936177850 * m_ - .0040720468 * s_;
  final ka = 1.9779984951 * l_ - 2.4285922050 * m_ + .4505937099 * s_;
  final kb = .0259040371 * l_ + .7827717662 * m_ - .8086757660 * s_;
  var chroma =
      math.sqrt(ka * ka + kb * kb) *
      (accent ? scheme.accentChroma : scheme.neutralChroma);
  final hue = accent
      ? math.atan2(kb, ka) * 180 / math.pi + scheme.hueShift
      : _indigoHue + scheme.hueShift;
  var rgb = _oklchToLinear(lightness, chroma, hue);
  if (!_inGamut(rgb)) {
    var low = 0.0, high = chroma;
    for (var i = 0; i < 24; i++) {
      final middle = (low + high) / 2;
      if (_inGamut(_oklchToLinear(lightness, middle, hue))) {
        low = middle;
      } else {
        high = middle;
      }
    }
    chroma = low;
    rgb = _oklchToLinear(lightness, chroma, hue);
  }
  int channel(double v) =>
      (_linearToSrgb(v.clamp(0.0, 1.0)).clamp(0.0, 1.0) * 255).round();
  return Color.fromARGB(
    (color.a * 255).round(),
    channel(rgb.$1),
    channel(rgb.$2),
    channel(rgb.$3),
  );
}

/// Context-scoped UI chrome palette.
///
/// Installed by [buildAppTheme] as a [ThemeExtension]; read it with
/// `context.palette`. [AppPalette.dark] carries the
/// [AppColors] indigo values. [AppPalette.resolve] derives the other schemes.
/// Terminal text, ANSI and custom terminal palettes, and remote desktop
/// framebuffers are independent of this palette.
@immutable
class AppPalette extends ThemeExtension<AppPalette> {
  const AppPalette({
    this.scheme = AppAccent.ocean,
    required this.brightness,
    required this.background,
    required this.surface,
    required this.surfaceRaised,
    required this.surfaceSoft,
    required this.rail,
    required this.line,
    required this.text,
    required this.muted,
    required this.hint,
    required this.accent,
    required this.onAccent,
    required this.accentContainer,
    required this.onAccentContainer,
    required this.accentText,
    required this.onAccentText,
    required this.accentSoft,
    required this.info,
    required this.hostBlue,
    required this.orange,
    required this.red,
    required this.errorContainer,
    required this.onErrorContainer,
    required this.warningContainer,
    required this.codeBackground,
    required this.codeText,
    required this.tooltipBackground,
    required this.tooltipText,
  });

  final AppAccent scheme;
  final Brightness brightness;
  final Color background;
  final Color surface;
  final Color surfaceRaised;
  final Color surfaceSoft;

  /// Navigation rail / secondary chrome behind the main canvas.
  final Color rail;
  final Color line;
  final Color text;
  final Color muted;
  final Color hint;
  final Color accent;
  final Color onAccent;
  final Color accentContainer;
  final Color onAccentContainer;
  final Color accentText;
  final Color onAccentText;
  final Color accentSoft;

  /// Informational blue for links/directories, readable on [surface].
  final Color info;

  /// Third host-avatar color.
  final Color hostBlue;
  final Color orange;
  final Color red;
  final Color errorContainer;
  final Color onErrorContainer;
  final Color warningContainer;

  /// Read-only command/script previews (not live terminal content).
  final Color codeBackground;
  final Color codeText;

  /// Tooltips are always dark with white text, in both themes.
  final Color tooltipBackground;
  final Color tooltipText;

  bool get isDark => brightness == Brightness.dark;

  // Compatibility names for existing surfaces share the indigo emphasis.
  Color get lime => accentText;
  Color get teal => accentSoft;

  /// Pair cool schemes with gold, warm ones with indigo. Keep the other
  /// category colors distinct from both the primary and its counterpart.
  Color get complement => switch (scheme) {
    AppAccent.rose || AppAccent.amber => _detail(AppAccent.ocean),
    AppAccent.ocean ||
    AppAccent.violet ||
    AppAccent.graphite => _detail(AppAccent.amber),
  };

  Color get tools =>
      _detail(scheme == AppAccent.violet ? AppAccent.ocean : AppAccent.violet);

  Color get activity =>
      _detail(scheme == AppAccent.rose ? AppAccent.amber : AppAccent.rose);

  Color _detail(AppAccent hue) {
    final color = resolve(hue, brightness).accentText;
    return scheme == AppAccent.graphite
        ? Color.lerp(color, accentText, .55)!
        : color;
  }

  /// Slightly stronger than metadata over translucent navigation glass.
  Color get navigationLabel => Color.lerp(muted, text, .28)!;

  /// Navigation uses a solid primary with white ink. Prominent actions
  /// use the opposite hue, with a consistent fill in both brightness modes.
  Color get actionFill => switch (scheme) {
    AppAccent.rose || AppAccent.amber => AppColors.accent,
    AppAccent.graphite => const Color(0xFFE2B876),
    AppAccent.violet => const Color(0xFFFFCF56),
    AppAccent.ocean => const Color(0xFFFFBB43),
  };

  Color get onActionFill => switch (scheme) {
    AppAccent.rose || AppAccent.amber => onAccent,
    _ => const Color(0xFF291A08),
  };

  /// Solid fill of a control that is off (switch track, unfilled slider):
  /// 3:1 against every block depth and against the white thumb on it.
  /// Round once so the animated switch and its track paint the same RGB.
  Color get controlOff =>
      Color(Color.lerp(muted, surface, isDark ? .3 : .08)!.toARGB32());

  // Surface-system fills (see surfaces.dart): areas are told apart by these,
  // never by an outline.

  /// Opaque fill of a block at [depth] (1 = a block on the canvas).
  Color blockFill(int depth) => switch (depth) {
    <= 1 => surface,
    2 => surfaceRaised,
    _ => surfaceSoft,
  };

  /// Translucent fill of controls (fields, tonal buttons, chips, tracks). It
  /// reads on the canvas, on blocks and on glass alike.
  Color get fill => text.withValues(alpha: isDark ? .075 : .055);

  /// [fill] under a hovering pointer.
  Color get fillHover => text.withValues(alpha: isDark ? .11 : .085);

  /// [fill] while pressed or open.
  Color get fillPressed => text.withValues(alpha: isDark ? .14 : .11);

  /// Soft rule kept only inside one block (menu sections); never an outline.
  Color get separator => line.withValues(alpha: isDark ? .55 : .7);

  /// [tone] laid over [base] as a tinted block (notices, selected rows).
  Color tinted(Color tone, {Color? base, double? strength}) => Color.alphaBlend(
    tone.withValues(alpha: strength ?? (isDark ? .14 : .10)),
    base ?? surface,
  );

  /// Keep the canvas above near-black, with a separate step for each block
  /// so dense grids remain legible without outlines.
  static const dark = AppPalette(
    brightness: Brightness.dark,
    background: AppColors.background,
    surface: AppColors.surface,
    surfaceRaised: AppColors.surfaceRaised,
    surfaceSoft: AppColors.surfaceSoft,
    rail: Color(0xFF303540),
    line: AppColors.line,
    text: AppColors.text,
    muted: AppColors.muted,
    hint: Color(0xFFABB5C2),
    accent: AppColors.accent,
    onAccent: AppColors.onAccent,
    accentContainer: AppColors.accentContainer,
    onAccentContainer: AppColors.onAccentContainer,
    accentText: AppColors.accentText,
    onAccentText: AppColors.onAccentText,
    accentSoft: AppColors.accentSoft,
    info: Color(0xFFC3AEFF),
    hostBlue: Color(0xFFB9A3FF),
    orange: AppColors.orange,
    red: AppColors.red,
    errorContainer: Color(0xFF4F2224),
    onErrorContainer: Color(0xFFFFFFFF),
    warningContainer: Color(0xFF332919),
    codeBackground: Color(0xFF20242C),
    codeText: Color(0xFFCED9E5),
    tooltipBackground: Color(0xFF24232E),
    tooltipText: Color(0xFFFFFFFF),
  );

  /// Cool grey canvas with off-white blocks, dark readable text and the
  /// indigo app accent. Text-role colors meet WCAG AA (>= 4.5:1) on the
  /// canvas and on every block level.
  static const light = AppPalette(
    brightness: Brightness.light,
    background: Color(0xFFDCE1E8),
    surface: Color(0xFFEFF2F6),
    surfaceRaised: Color(0xFFE5E9EF),
    surfaceSoft: Color(0xFFD8DEE7),
    rail: Color(0xFFE8ECF2),
    line: Color(0xFFC7CDD7),
    text: Color(0xFF252D39),
    muted: Color(0xFF4D5866),
    hint: Color(0xFF505B6A),
    accent: AppColors.accent,
    onAccent: AppColors.onAccent,
    accentContainer: Color(0xFFEAE5FF),
    onAccentContainer: Color(0xFF312369),
    accentText: Color(0xFF49339F),
    onAccentText: Color(0xFFFFFFFF),
    accentSoft: Color(0xFF5A44B4),
    info: Color(0xFF5742A5),
    hostBlue: Color(0xFF6043BB),
    orange: Color(0xFF934300),
    red: Color(0xFFB4202F),
    errorContainer: Color(0xFFFDE8EA),
    onErrorContainer: Color(0xFF75151E),
    warningContainer: Color(0xFFFFF4E0),
    codeBackground: Color(0xFFE8ECF2),
    codeText: Color(0xFF232D38),
    tooltipBackground: Color(0xFF1D232A),
    tooltipText: Color(0xFFFFFFFF),
  );

  static final _schemes = <(AppAccent, Brightness), AppPalette>{};

  /// The palette of [accent] for [brightness]; the constants for indigo.
  static AppPalette resolve(AppAccent accent, Brightness brightness) {
    final base = brightness == Brightness.dark ? dark : light;
    if (accent == AppAccent.ocean) return base;
    return _schemes[(accent, brightness)] ??= base._in(accent);
  }

  AppPalette _in(AppAccent scheme) {
    Color neutral(Color color) => _retint(color, scheme, accent: false);
    Color emphasis(Color color) => _retint(color, scheme, accent: true);
    return AppPalette(
      scheme: scheme,
      brightness: brightness,
      background: neutral(background),
      surface: neutral(surface),
      surfaceRaised: neutral(surfaceRaised),
      surfaceSoft: neutral(surfaceSoft),
      rail: neutral(rail),
      line: neutral(line),
      text: neutral(text),
      muted: neutral(muted),
      hint: neutral(hint),
      accent: emphasis(accent),
      onAccent: onAccent,
      accentContainer: emphasis(accentContainer),
      onAccentContainer: emphasis(onAccentContainer),
      accentText: emphasis(accentText),
      onAccentText: emphasis(onAccentText),
      accentSoft: emphasis(accentSoft),
      info: info,
      hostBlue: hostBlue,
      orange: orange,
      red: red,
      errorContainer: errorContainer,
      onErrorContainer: onErrorContainer,
      warningContainer: warningContainer,
      codeBackground: neutral(codeBackground),
      codeText: neutral(codeText),
      tooltipBackground: neutral(tooltipBackground),
      tooltipText: tooltipText,
    );
  }

  /// The palette of the default color scheme for [brightness]; for widgets
  /// built without an app theme.
  static AppPalette fallback([Brightness brightness = Brightness.dark]) =>
      resolve(defaultAppAccent, brightness);

  static AppPalette of(BuildContext context) =>
      Theme.of(context).extension<AppPalette>() ?? fallback();

  @override
  AppPalette copyWith() => this;

  @override
  AppPalette lerp(covariant AppPalette? other, double t) {
    if (other == null) return this;
    Color c(Color a, Color b) => Color.lerp(a, b, t)!;
    return AppPalette(
      scheme: t < .5 ? scheme : other.scheme,
      brightness: t < .5 ? brightness : other.brightness,
      background: c(background, other.background),
      surface: c(surface, other.surface),
      surfaceRaised: c(surfaceRaised, other.surfaceRaised),
      surfaceSoft: c(surfaceSoft, other.surfaceSoft),
      rail: c(rail, other.rail),
      line: c(line, other.line),
      text: c(text, other.text),
      muted: c(muted, other.muted),
      hint: c(hint, other.hint),
      accent: c(accent, other.accent),
      onAccent: c(onAccent, other.onAccent),
      accentContainer: c(accentContainer, other.accentContainer),
      onAccentContainer: c(onAccentContainer, other.onAccentContainer),
      accentText: c(accentText, other.accentText),
      onAccentText: c(onAccentText, other.onAccentText),
      accentSoft: c(accentSoft, other.accentSoft),
      info: c(info, other.info),
      hostBlue: c(hostBlue, other.hostBlue),
      orange: c(orange, other.orange),
      red: c(red, other.red),
      errorContainer: c(errorContainer, other.errorContainer),
      onErrorContainer: c(onErrorContainer, other.onErrorContainer),
      warningContainer: c(warningContainer, other.warningContainer),
      codeBackground: c(codeBackground, other.codeBackground),
      codeText: c(codeText, other.codeText),
      tooltipBackground: c(tooltipBackground, other.tooltipBackground),
      tooltipText: c(tooltipText, other.tooltipText),
    );
  }
}

extension AppPaletteContext on BuildContext {
  /// UI chrome palette of the nearest [Theme] (dark when none is installed).
  ///
  /// Unmounted contexts (late async callbacks) get the dark palette instead of
  /// an ancestor-lookup assertion; callers should still check `mounted`.
  AppPalette get palette =>
      mounted ? AppPalette.of(this) : AppPalette.fallback();
}

/// UI font fallbacks per display language. They only apply to glyphs the
/// platform UI font lacks, so Han characters use the regional glyph forms of
/// the selected language (Japanese vs Simplified Chinese) and Cyrillic uses a
/// full-coverage face. Explicit monospace styles (terminal, fingerprints,
/// framebuffer overlays) keep their own families.
List<String> appFontFallback(Locale? locale) => switch (locale?.languageCode) {
  'ja' => const [
    'Hiragino Sans',
    'Yu Gothic UI',
    'Meiryo UI',
    'Noto Sans CJK JP',
    'Noto Sans JP',
    'Microsoft YaHei UI',
  ],
  'zh' => const [
    'PingFang SC',
    'Hiragino Sans GB',
    'Microsoft YaHei UI',
    'Noto Sans CJK SC',
    'Noto Sans SC',
    'Yu Gothic UI',
  ],
  _ => const [
    '.AppleSystemUIFont',
    'SF Pro Text',
    'Segoe UI',
    'Roboto',
    'Noto Sans',
    'PingFang SC',
    'Microsoft YaHei UI',
  ],
};

final _darkVariants = Expando<ThemeData>();

/// The dark build of the app theme around [context] (that theme itself when
/// it is dark already), in the same color scheme. For what is drawn on a
/// surface that is dark in both themes, such as the tab bar over a terminal's
/// wallpaper overlay. Built once per app theme.
ThemeData darkAppThemeOf(BuildContext context) {
  final theme = Theme.of(context);
  if (theme.brightness == Brightness.dark) return theme;
  return _darkVariants[theme] ??= buildAppTheme(
    locale: Localizations.maybeLocaleOf(context),
    platform: theme.platform,
    accent: AppPalette.of(context).scheme,
  );
}

/// Builds the app theme. The default (no [brightness]) is the historic dark
/// theme; [Brightness.light] builds the white/light UI chrome theme. Both
/// share the R7 density, motion and font fallbacks. [accent] picks the color
/// scheme ([defaultAppAccent] by default).
ThemeData buildAppTheme({
  Locale? locale,
  TargetPlatform? platform,
  Brightness brightness = Brightness.dark,
  AppAccent accent = defaultAppAccent,
}) {
  final dark = brightness == Brightness.dark;
  final p = AppPalette.resolve(accent, brightness);
  final effectivePlatform = platform ?? defaultTargetPlatform;
  // Apple styling (no ripple, squircles, quiet switch) is for the native iOS
  // and macOS builds. A browser on an Apple device is drawn as Windows or
  // Android, while ThemeData.platform stays the real platform: shortcuts,
  // text editing and scrolling follow that.
  final apple = isAppleStyled(effectivePlatform);
  final base = dark
      ? ThemeData.dark(useMaterial3: true)
      : ThemeData.light(useMaterial3: true);
  final fallback = appFontFallback(locale);
  // R7 density: shared compact (desktop) / touch proportions. Sizes only;
  // never a transform or a text-scale override. A touch-first browser that
  // reports a desktop system (a tablet asking for the desktop site) takes
  // the touch proportions with the rest of the Android look.
  final density = AppDensity.forPlatform(
    visualPlatformFor(effectivePlatform),
  );
  final textTheme = density.applyTextSizes(base.textTheme);
  final radiusMd = BorderRadius.circular(density.radiusMd);
  final radiusLg = BorderRadius.circular(density.radiusLg);
  final menuShadowColor = Colors.black.withValues(alpha: dark ? 0.45 : 0.14);
  // Menus are blocks: rows sit blockInset in, with the concentric radius.
  final menuInset = density.blockInset;
  final menuItemShape = appleSquircleBorder(
    BorderRadius.circular(density.radiusLg - menuInset),
    platform: effectivePlatform,
  );
  // Not an outline border: Flutter then puts a floating label inside the
  // filled field, above the value, instead of across its top edge.
  final noOutline = UnderlineInputBorder(
    borderRadius: radiusMd,
    borderSide: BorderSide.none,
  );
  return base.copyWith(
    platform: effectivePlatform,
    // Material's own density follows the device the app runs on, which for
    // that tablet is a desktop.
    visualDensity: isTouchFirstBrowser && isDesktopOs(effectivePlatform)
        ? VisualDensity.standard
        : null,
    // A touch browser on a desktop system would otherwise keep the desktop's
    // shrink-wrapped controls.
    materialTapTargetSize: density.isCompact
        ? null
        : MaterialTapTargetSize.padded,
    splashFactory: apple ? NoSplash.splashFactory : null,
    splashColor: apple ? Colors.transparent : null,
    highlightColor: apple ? p.text.withValues(alpha: dark ? 0.07 : 0.05) : null,
    hoverColor: apple ? p.text.withValues(alpha: dark ? 0.04 : 0.03) : null,
    extensions: <ThemeExtension<dynamic>>[density, p],
    pageTransitionsTheme: appPageTransitionsTheme,
    scaffoldBackgroundColor: p.background,
    // Drop-down lists: the colour of every other menu.
    canvasColor: dark ? p.surfaceRaised : p.surface,
    colorScheme: dark
        ? ColorScheme.dark(
            primary: p.accent,
            onPrimary: p.onAccent,
            primaryContainer: p.accentContainer,
            onPrimaryContainer: p.onAccentContainer,
            secondary: p.accentText,
            onSecondary: p.onAccentText,
            secondaryContainer: p.accentContainer,
            onSecondaryContainer: p.onAccentContainer,
            tertiary: p.complement,
            onTertiary: p.onAccentText,
            inversePrimary: p.accentText,
            surfaceTint: Colors.transparent,
            surface: p.surface,
            onSurface: p.text,
            onSurfaceVariant: p.muted,
            surfaceContainerLowest: p.background,
            surfaceContainerLow: p.surface,
            surfaceContainer: p.surface,
            surfaceContainerHigh: p.surfaceRaised,
            surfaceContainerHighest: p.surfaceSoft,
            outlineVariant: p.line,
            error: p.red,
          )
        : ColorScheme.light(
            primary: p.accent,
            onPrimary: p.onAccent,
            primaryContainer: p.accentContainer,
            onPrimaryContainer: p.onAccentContainer,
            secondary: p.accentText,
            onSecondary: p.onAccentText,
            secondaryContainer: p.accentContainer,
            onSecondaryContainer: p.onAccentContainer,
            tertiary: p.complement,
            onTertiary: p.onAccentText,
            inversePrimary: AppPalette.resolve(
              accent,
              Brightness.dark,
            ).accentText,
            surfaceTint: Colors.transparent,
            surface: p.surface,
            onSurface: p.text,
            onSurfaceVariant: p.muted,
            surfaceContainerLowest: p.surface,
            surfaceContainerLow: p.surface,
            surfaceContainer: p.surface,
            surfaceContainerHigh: p.surfaceRaised,
            surfaceContainerHighest: p.surfaceSoft,
            outline: accent.neutral(const Color(0xFF8492A3)),
            outlineVariant: p.line,
            inverseSurface: p.tooltipBackground,
            onInverseSurface: p.tooltipText,
            error: p.red,
            errorContainer: p.errorContainer,
            onErrorContainer: p.onErrorContainer,
          ),
    textTheme: textTheme.apply(
      bodyColor: p.text,
      displayColor: p.text,
      fontFamilyFallback: fallback,
    ),
    primaryTextTheme: density
        .applyTextSizes(base.primaryTextTheme)
        .apply(fontFamilyFallback: fallback),
    iconTheme: base.iconTheme.copyWith(size: density.iconDefault),
    primaryIconTheme: base.primaryIconTheme.copyWith(size: density.iconDefault),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(iconSize: density.iconDefault),
    ),
    listTileTheme: ListTileThemeData(
      contentPadding: density.listTilePadding,
      // Menus with a checkmark contain a ListTile. Give those and the rows
      // in panels and dialogs the same minimum, allowing subtitles to grow.
      minTileHeight: density.menuItemHeight,
      minVerticalPadding: density.isCompact ? 6 : 8,
      horizontalTitleGap: density.navigationGap,
      minLeadingWidth: density.iconDefault,
      titleTextStyle: density.isCompact
          ? textTheme.bodyMedium?.copyWith(fontFamilyFallback: fallback)
          : null,
      subtitleTextStyle: density.isCompact
          ? textTheme.bodySmall?.copyWith(fontFamilyFallback: fallback)
          : null,
      shape: RoundedRectangleBorder(borderRadius: radiusMd),
      // The plain accent is too dark for text on the tinted row.
      selectedColor: p.accentText,
    ),
    dividerColor: p.separator,
    dividerTheme: DividerThemeData(color: p.separator, thickness: 1),
    // Expanded tiles keep no top/bottom rules; the block around them groups.
    expansionTileTheme: ExpansionTileThemeData(
      shape: RoundedRectangleBorder(borderRadius: radiusMd),
      collapsedShape: RoundedRectangleBorder(borderRadius: radiusMd),
    ),
    chipTheme: base.chipTheme.copyWith(
      backgroundColor: p.fill,
      selectedColor: p.accentContainer,
      // A chip label style replaces the text theme's, so it carries the
      // language's font fallbacks itself (Han glyph forms, Cyrillic).
      labelStyle: TextStyle(
        color: p.text,
        fontFamily: textTheme.bodyMedium?.fontFamily,
        fontFamilyFallback: fallback,
      ),
      secondaryLabelStyle: TextStyle(
        color: p.onAccentContainer,
        fontFamily: textTheme.bodyMedium?.fontFamily,
        fontFamilyFallback: fallback,
      ),
      checkmarkColor: p.onAccentContainer,
      side: BorderSide.none,
      shape: const StadiumBorder(),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: p.accentText,
        padding: EdgeInsets.symmetric(horizontal: density.space5),
        shape: appleSquircleBorder(radiusMd, platform: effectivePlatform),
      ).copyWith(foregroundBuilder: _wholeWords),
    ),
    // Secondary buttons are tonal: a translucent fill, no outline.
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: p.accentText,
        backgroundColor: p.fill,
        disabledBackgroundColor: p.fill.withValues(alpha: p.fill.a * .6),
        side: BorderSide.none,
        padding: EdgeInsets.symmetric(horizontal: density.space6),
        shape: appleSquircleBorder(radiusMd, platform: effectivePlatform),
      ).copyWith(foregroundBuilder: _wholeWords),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        padding: EdgeInsets.symmetric(horizontal: density.space6),
        shape: appleSquircleBorder(radiusMd, platform: effectivePlatform),
      ).copyWith(foregroundBuilder: _wholeWords),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        visualDensity: density.isCompact
            ? VisualDensity.compact
            : VisualDensity.standard,
        // One filled track; the chosen segment is an accent block on it.
        side: const WidgetStatePropertyAll(BorderSide.none),
        backgroundColor: _SelectedColor(
          selected: p.accentContainer,
          normal: p.fill,
        ),
        foregroundColor: _SelectedColor(
          selected: p.onAccentContainer,
          normal: p.text,
          disabled: p.muted.withValues(alpha: .5),
        ),
        shape: WidgetStatePropertyAll(
          appleSquircleBorder(radiusMd, platform: effectivePlatform),
        ),
      ),
    ),
    scrollbarTheme: ScrollbarThemeData(
      radius: const Radius.circular(999),
      thickness: const _HoverScrollbarThickness(),
      thumbColor: _HoverScrollbarThumbColor(p.muted),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        foregroundColor: p.accentText,
        shape: apple
            ? appleSquircleBorder(radiusMd, platform: effectivePlatform)
            : null,
      ),
    ),
    // Switch tracks are filled on every platform; no track outline.
    switchTheme: SwitchThemeData(
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
      trackOutlineWidth: const WidgetStatePropertyAll(0),
      trackColor: _AppleSwitchTrackColor(
        accent: p.accent,
        off: p.controlOff,
      ),
      thumbColor: _AppleSwitchThumbColor(dark: dark),
      overlayColor: apple
          ? const WidgetStatePropertyAll(Colors.transparent)
          : null,
      splashRadius: apple ? 0 : null,
    ),
    // Material's inactive track is the faint accent container. It stays
    // lighter than 3:1 so that it cannot be mistaken for the filled part.
    sliderTheme: SliderThemeData(
      inactiveTrackColor: p.controlOff.withValues(alpha: .6),
    ),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: p.accentText,
      selectionColor: p.accent.withValues(alpha: .45),
      selectionHandleColor: p.accentText,
    ),
    tabBarTheme: TabBarThemeData(
      labelColor: p.accentText,
      indicatorColor: p.accentText,
      unselectedLabelColor: p.muted,
      dividerColor: Colors.transparent,
      dividerHeight: 0,
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: dark ? p.surfaceRaised : p.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 12,
      shadowColor: menuShadowColor,
      shape: appleSquircleBorder(radiusLg, platform: effectivePlatform),
      menuPadding: EdgeInsets.symmetric(vertical: menuInset),
      labelTextStyle: _PopupMenuLabelTextStyle(
        fontFamily: textTheme.bodyMedium?.fontFamily,
        fontFamilyFallback: fallback,
        fontSize: density.textSize(density.isCompact ? 12 : 13),
        enabledColor: p.text,
        disabledColor: p.muted.withValues(alpha: .5),
      ),
    ),
    // Menus are floating blocks: no outline, a soft shadow, and rows inset
    // by blockInset with the concentric radius (radiusLg - blockInset).
    menuTheme: MenuThemeData(
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(
          dark ? p.surfaceRaised : p.surface,
        ),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        elevation: const WidgetStatePropertyAll(12),
        shadowColor: WidgetStatePropertyAll(menuShadowColor),
        padding: WidgetStatePropertyAll(EdgeInsets.all(menuInset)),
        shape: WidgetStatePropertyAll(
          appleSquircleBorder(radiusLg, platform: effectivePlatform),
        ),
      ),
    ),
    menuButtonTheme: MenuButtonThemeData(
      style: ButtonStyle(
        minimumSize: WidgetStatePropertyAll(Size(0, density.menuItemHeight)),
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        ),
        textStyle: WidgetStatePropertyAll(
          // A button style replaces the text theme's style, so it carries the
          // font and the language's fallbacks itself (Han glyph forms).
          TextStyle(
            fontFamily: textTheme.bodyMedium?.fontFamily,
            fontFamilyFallback: fallback,
            fontSize: density.textSize(density.isCompact ? 12 : 13),
            height: 1.3,
          ),
        ),
        iconSize: WidgetStatePropertyAll(density.menuIconSize),
        visualDensity: VisualDensity.standard,
        shape: WidgetStatePropertyAll(menuItemShape),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      contentPadding: density.inputPadding,
      // Every field is at least 48 high and centres its text. A field with an
      // icon needs TextAlignVertical.center for that, and an icon as high as the
      // field; a drop-down with an icon needs dropdownIconConstraints.
      isDense: false,
      // Helper/error copy wraps instead of ellipsizing at large text scales
      // or in narrower compact panels.
      helperMaxLines: 3,
      errorMaxLines: 3,
      prefixIconConstraints: density.isCompact
          ? const BoxConstraints(minWidth: 40, minHeight: 48)
          : null,
      suffixIconConstraints: density.isCompact
          ? const BoxConstraints(minWidth: 40, minHeight: 48)
          : null,
      // Fields are filled wells without an outline. Focus tints the well
      // toward the accent, an error toward red; hover lifts it a step.
      fillColor: _FieldFillColor(
        fill: p.fill,
        error: p.tinted(p.red, base: p.fill, strength: dark ? .16 : .10),
        focused: p.tinted(p.accent, base: p.fill, strength: dark ? .16 : .09),
      ),
      hoverColor: p.text.withValues(alpha: dark ? .035 : .03),
      border: noOutline,
      enabledBorder: noOutline,
      disabledBorder: noOutline,
      focusedBorder: noOutline,
      errorBorder: noOutline,
      focusedErrorBorder: noOutline,
      labelStyle: TextStyle(color: p.muted),
      hintStyle: TextStyle(color: p.hint),
    ),
    // Dialogs float on a blurred barrier (showAppDialog), so a slightly
    // translucent surface reads as glass; no outline.
    dialogTheme: DialogThemeData(
      backgroundColor: p.surface.withValues(alpha: dark ? 0.9 : 0.92),
      surfaceTintColor: Colors.transparent,
      elevation: 18,
      shape: appleSquircleBorder(
        BorderRadius.circular(density.radiusDialog),
        platform: effectivePlatform,
      ),
      insetPadding: EdgeInsets.symmetric(
        horizontal: density.dialogInset,
        vertical: 24,
      ),
      titleTextStyle: textTheme.titleLarge?.copyWith(
        color: p.text,
        fontWeight: FontWeight.w600,
        fontFamilyFallback: fallback,
      ),
      actionsPadding: EdgeInsets.fromLTRB(
        density.dialogPadding.left,
        0,
        density.dialogPadding.right,
        density.dialogPadding.bottom,
      ),
    ),
    cardTheme: CardThemeData(
      color: p.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: appleSquircleBorder(radiusLg, platform: effectivePlatform),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: p.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(density.radiusDialog),
        ),
      ),
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: p.background,
      surfaceTintColor: Colors.transparent,
      foregroundColor: p.text,
      elevation: 0,
      // Titles are centered in the Apple style only. Said outright, because
      // an AppBar decides by ThemeData.platform and would center them in a
      // browser on a Mac or an iPhone.
      centerTitle: apple ? null : false,
    ),
    // Tooltips stay dark in both themes, so their text is explicitly white
    // (Material's dark-theme default text would be black on this surface).
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: p.tooltipBackground,
        borderRadius: BorderRadius.circular(density.radiusSm),
      ),
      textStyle: TextStyle(
        color: p.tooltipText,
        fontSize: density.isCompact ? 12 : 13,
        height: 1.3,
        fontFamily: textTheme.bodyMedium?.fontFamily,
        fontFamilyFallback: fallback,
      ),
    ),
  );
}

Widget _wholeWords(
  BuildContext context,
  Set<WidgetState> states,
  Widget? child,
) => child == null ? const SizedBox.shrink() : WholeWords(child: child);

/// Field well: [fill], tinted toward the accent when focused and toward red
/// on error. A value type, so equal themes stay equal (AnimatedTheme).
@immutable
class _FieldFillColor extends WidgetStateColor {
  _FieldFillColor({
    required this.fill,
    required this.error,
    required this.focused,
  }) : super(fill.toARGB32());

  final Color fill;
  final Color error;
  final Color focused;

  @override
  Color resolve(Set<WidgetState> states) {
    if (states.contains(WidgetState.disabled)) {
      return fill.withValues(alpha: fill.a * .6);
    }
    if (states.contains(WidgetState.error)) return error;
    if (states.contains(WidgetState.focused)) return focused;
    return fill;
  }

  @override
  bool operator ==(Object other) =>
      other is _FieldFillColor &&
      other.fill == fill &&
      other.error == error &&
      other.focused == focused;

  @override
  int get hashCode => Object.hash(runtimeType, fill, error, focused);
}

/// [selected] for selected states, [disabled] (when given) for disabled ones,
/// [normal] otherwise. A value type, so equal themes stay equal.
@immutable
class _SelectedColor implements WidgetStateProperty<Color?> {
  const _SelectedColor({
    required this.selected,
    required this.normal,
    this.disabled,
  });

  final Color selected;
  final Color normal;
  final Color? disabled;

  @override
  Color resolve(Set<WidgetState> states) {
    if (disabled != null && states.contains(WidgetState.disabled)) {
      return disabled!;
    }
    return states.contains(WidgetState.selected) ? selected : normal;
  }

  @override
  bool operator ==(Object other) =>
      other is _SelectedColor &&
      other.selected == selected &&
      other.normal == normal &&
      other.disabled == disabled;

  @override
  int get hashCode => Object.hash(runtimeType, selected, normal, disabled);
}

@immutable
class _HoverScrollbarThickness implements WidgetStateProperty<double?> {
  const _HoverScrollbarThickness();

  @override
  double resolve(Set<WidgetState> states) =>
      states.contains(WidgetState.hovered) ? 7.0 : 5.0;

  @override
  bool operator ==(Object other) => other is _HoverScrollbarThickness;

  @override
  int get hashCode => (runtimeType).hashCode;
}

@immutable
class _HoverScrollbarThumbColor implements WidgetStateProperty<Color?> {
  const _HoverScrollbarThumbColor(this.muted);

  final Color muted;

  @override
  Color resolve(Set<WidgetState> states) =>
      muted.withValues(alpha: states.contains(WidgetState.hovered) ? .55 : .30);

  @override
  bool operator ==(Object other) =>
      other is _HoverScrollbarThumbColor && other.muted == muted;

  @override
  int get hashCode => Object.hash(runtimeType, muted);
}

@immutable
class _AppleSwitchTrackColor implements WidgetStateProperty<Color?> {
  const _AppleSwitchTrackColor({
    required this.accent,
    required this.off,
  });

  final Color accent;
  final Color off;

  @override
  Color resolve(Set<WidgetState> states) {
    if (states.contains(WidgetState.disabled)) {
      return off.withValues(alpha: off.a * .5);
    }
    return states.contains(WidgetState.selected) ? accent : off;
  }

  @override
  bool operator ==(Object other) =>
      other is _AppleSwitchTrackColor &&
      other.accent == accent &&
      other.off == off;

  @override
  int get hashCode => Object.hash(runtimeType, accent, off);
}

@immutable
class _AppleSwitchThumbColor implements WidgetStateProperty<Color?> {
  const _AppleSwitchThumbColor({required this.dark});

  final bool dark;

  @override
  Color resolve(Set<WidgetState> states) {
    final thumb = states.contains(WidgetState.selected)
        ? Colors.white
        : (dark ? const Color(0xFFF9FAFC) : Colors.white);
    return states.contains(WidgetState.disabled)
        ? thumb.withValues(alpha: 0.6)
        : thumb;
  }

  @override
  bool operator ==(Object other) =>
      other is _AppleSwitchThumbColor && other.dark == dark;

  @override
  int get hashCode => Object.hash(runtimeType, dark);
}

/// The "more" glyph of a menu button: horizontal dots in the Apple style
/// (the native iOS and macOS builds), vertical dots everywhere else.
///
/// Give it to a [PopupMenuButton] that has no icon of its own. Flutter's
/// default there, `Icons.adaptive.more`, follows the operating system, so a
/// browser on a Mac or an iPhone would draw the Apple glyph.
IconData appMoreIcon(BuildContext context) =>
    isAppleContext(context) ? Icons.more_horiz : Icons.more_vert;

/// A switch row whose switch has the shape of its surroundings: Cupertino in
/// the Apple style (the native iOS and macOS builds), Material everywhere
/// else, browsers on Apple devices included. Its track has the app's switch
/// colors in both shapes.
///
/// Use it instead of `SwitchListTile.adaptive`: that one picks the Cupertino
/// shape by `ThemeData.platform`, so also in a browser on a Mac or an iPhone,
/// and drops the switch theme with it, which leaves the track system green.
SwitchListTile appSwitchListTile(
  BuildContext context, {
  Key? key,
  required bool value,
  required ValueChanged<bool>? onChanged,
  Widget? title,
  Widget? subtitle,
  Widget? secondary,
  EdgeInsetsGeometry? contentPadding,
}) {
  if (!isAppleContext(context)) {
    return SwitchListTile(
      key: key,
      value: value,
      onChanged: onChanged,
      title: title,
      subtitle: subtitle,
      secondary: secondary,
      contentPadding: contentPadding,
    );
  }
  // The Cupertino shape dims a disabled switch as a whole, so it takes the
  // enabled track colors in every state.
  final track = SwitchTheme.of(context).trackColor;
  return SwitchListTile.adaptive(
    key: key,
    value: value,
    onChanged: onChanged,
    activeTrackColor: track?.resolve(const {WidgetState.selected}),
    inactiveTrackColor: track?.resolve(const {}),
    title: title,
    subtitle: subtitle,
    secondary: secondary,
    contentPadding: contentPadding,
  );
}

@immutable
class _PopupMenuLabelTextStyle implements WidgetStateProperty<TextStyle?> {
  const _PopupMenuLabelTextStyle({
    required this.fontFamily,
    required this.fontFamilyFallback,
    required this.fontSize,
    required this.enabledColor,
    required this.disabledColor,
  });

  final String? fontFamily;
  final List<String> fontFamilyFallback;
  final double fontSize;
  final Color enabledColor;
  final Color disabledColor;

  @override
  TextStyle resolve(Set<WidgetState> states) => TextStyle(
    fontFamily: fontFamily,
    fontFamilyFallback: fontFamilyFallback,
    fontSize: fontSize,
    height: 1.3,
    color: states.contains(WidgetState.disabled) ? disabledColor : enabledColor,
  );

  @override
  bool operator ==(Object other) =>
      other is _PopupMenuLabelTextStyle &&
      other.fontFamily == fontFamily &&
      other.fontFamilyFallback == fontFamilyFallback &&
      other.fontSize == fontSize &&
      other.enabledColor == enabledColor &&
      other.disabledColor == disabledColor;

  @override
  int get hashCode => Object.hash(
    runtimeType,
    fontFamily,
    fontSize,
    enabledColor,
    disabledColor,
  );
}
