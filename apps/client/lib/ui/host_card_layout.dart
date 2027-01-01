import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../domain/models.dart';
import 'app_density.dart';
import 'app_theme.dart';
import 'apple_hig.dart';
import 'group_color_name.dart';
import 'surfaces.dart';

extension HostCardColors on AppPalette {
  /// Preserve saved host colors. Otherwise distinguish protocols even before
  /// a connection has identified the operating system.
  Color hostTone(HostRecord host) => host.color != 0
      ? _indexedTone(host.color)
      : switch (host.protocol) {
          HostProtocol.ssh => accentText,
          HostProtocol.rdp => tools,
          HostProtocol.vnc => activity,
          HostProtocol.telnet => complement,
          HostProtocol.adb => teal,
        };

  Color _indexedTone(int index) => switch (index % 4) {
    0 => accentText,
    1 => accentSoft,
    2 => hostBlue,
    _ => orange,
  };

  Color groupSwatch(int color) {
    if (color <= 0) return complement;
    if (color < 0x10) return _indexedTone(color);
    return Color(0xFF000000 | (groupDisplayColor(color) & 0x00FFFFFF));
  }

  Color groupFill(int color) =>
      tinted(groupSwatch(color), strength: isDark ? .13 : .18);

  /// Imported swatches can be any RGB color. Only adjust the foreground,
  /// leaving the saved swatch intact for the group badge and tinted fill.
  Color groupForeground(int color, Color background) {
    final swatch = groupSwatch(color);
    final base = background.computeLuminance() + .05;
    for (var i = 0; i < 10; i++) {
      final ink = i == 0 ? swatch : Color.lerp(swatch, text, i / 10)!;
      final luminance = ink.computeLuminance() + .05;
      if ((isDark ? luminance / base : base / luminance) >= 4.5) return ink;
    }
    return text;
  }
}

/// Shared density rules for Home host cards (cloud and local profile).
///
/// Line boxes are pinned with forced struts, so a CJK/Cyrillic fallback font
/// cannot grow a line past the height the grid reserved for it. The grid
/// extent is then derived from those struts and the user's text scale rather
/// than a fixed pixel height, and nothing is clipped at large text sizes.
@immutable
class HostCardMetrics {
  const HostCardMetrics._({
    required this.textScale,
    required this.touch,
    required this.textNudge,
  });

  factory HostCardMetrics.of(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    final platform = Theme.of(context).platform;
    return HostCardMetrics.resolve(
      textScale: scaler.scale(titleSize) / titleSize,
      textNudge: AppDensity.of(context).textSize(0),
      touch:
          platform == TargetPlatform.android || platform == TargetPlatform.iOS,
    );
  }

  factory HostCardMetrics.resolve({
    required double textScale,
    required bool touch,
    double textNudge = 0,
  }) => HostCardMetrics._(
    textScale: textScale.isFinite && textScale > 0 ? textScale : 1,
    touch: touch,
    textNudge: textNudge,
  );

  static const titleSize = 13.0;
  static const subtitleSize = 11.0;
  static const metaSize = 10.5;
  static const lineHeight = 1.3;
  static const iconSize = 20.0;
  static const iconPadding = 4.0;
  static const metaIconSize = 14.0;
  static const metaGap = 3.0;
  static const titleGap = 1.0;
  static const padding = EdgeInsets.symmetric(horizontal: 10, vertical: 6);

  /// Smallest comfortable tile width at text scale 1.
  static const minTileWidth = 220.0;
  static const maxTileWidth = 300.0;

  /// The same where a finger hits the card: two 48 px buttons take so much of
  /// a 220 px tile that no address can be read.
  static const minTouchTileWidth = 264.0;
  static const spacing = 8.0;

  static const titleStrut = StrutStyle(
    fontSize: titleSize,
    height: lineHeight,
    forceStrutHeight: true,
  );
  static const subtitleStrut = StrutStyle(
    fontSize: subtitleSize,
    height: lineHeight,
    forceStrutHeight: true,
  );
  static const metaStrut = StrutStyle(
    fontSize: metaSize,
    height: lineHeight,
    forceStrutHeight: true,
  );

  static AppPalette _paletteOf(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<AppPalette>() ?? AppPalette.fallback(theme.brightness);
  }

  /// Corner radius of a host card: a block on the window canvas.
  static double cardRadius(BuildContext context) =>
      AppDensity.of(context).radiusLg;

  /// Host card shape: an outline-free block (continuous squircle on Apple
  /// platforms). Hover and press change the fill through [overlayColor],
  /// never a stroke.
  static OutlinedBorder cardShape(BuildContext context) =>
      appBlockShape(context, cardRadius(context));

  /// Fill of a host card on the surface it sits on (the canvas on Home).
  static Color cardFill(BuildContext context) =>
      _paletteOf(context).blockFill(SurfaceScope.depthOf(context) + 1);

  /// Distance from the card's top-left corner to the icon tile: the leading
  /// padding ([leading], [padding] by default), or the top padding plus the
  /// tile's centering slack in the header row, whichever is closer.
  double iconTileInset({double? leading}) => math.min(
    leading ?? padding.left,
    padding.top + (headerHeight - iconBox) / 2,
  );

  /// Concentric radius of the icon tile in a card: the card radius minus
  /// [iconTileInset], never below the small-shape radius.
  double iconTileRadius(BuildContext context, {double? leading}) =>
      concentricRadius(
        cardRadius(context),
        iconTileInset(leading: leading),
        floor: AppDensity.of(context).radiusSm,
      );

  /// Tinted protocol/system icon tile: a fill with the card's concentric
  /// radius, no outline.
  static Decoration iconBadgeDecoration(
    BuildContext context,
    Color tint, {
    double? radius,
  }) {
    final palette = _paletteOf(context);
    return ShapeDecoration(
      color: tint.withValues(alpha: palette.isDark ? 0.16 : 0.12),
      shape: appleSquircleBorder(
        BorderRadius.circular(
          radius ?? HostCardMetrics.of(context).iconTileRadius(context),
        ),
        platform: Theme.of(context).platform,
      ),
    );
  }

  /// Hover/press/focus feedback of a host card: the fill lifts a step (focus
  /// tints it toward the accent) instead of an outline appearing.
  static WidgetStateProperty<Color?> overlayColor(BuildContext context) {
    final palette = _paletteOf(context);
    return WidgetStateProperty.resolveWith((states) {
      if (states.contains(WidgetState.pressed)) return palette.fillPressed;
      if (states.contains(WidgetState.hovered)) return palette.fill;
      if (states.contains(WidgetState.focused)) {
        return palette.accent.withValues(alpha: palette.isDark ? 0.16 : 0.12);
      }
      return Colors.transparent;
    });
  }

  /// Wraps a primary host quick-connect callback with light iOS haptic impact.
  static VoidCallback? wrapConnectAction(
    BuildContext context,
    VoidCallback? onConnect,
  ) {
    if (onConnect == null) return null;
    return () {
      AppleHaptics.light(context);
      onConnect();
    };
  }

  StrutStyle _strut(double size) => StrutStyle(
    fontSize: size,
    height: lineHeight,
    forceStrutHeight: true,
  );

  final double textScale;
  final double textNudge;
  double get titleTextSize => titleSize + textNudge;
  double get subtitleTextSize => subtitleSize + textNudge;
  double get metaTextSize => metaSize + textNudge;
  double get glyphSize => iconSize + textNudge;
  StrutStyle get titleTextStrut => _strut(titleTextSize);
  StrutStyle get subtitleTextStrut =>
      _strut(subtitleTextSize);
  StrutStyle get metaTextStrut => _strut(metaTextSize);

  /// Touch platforms (Android/iOS) use a real 48x48 trailing hit box; pointer
  /// platforms use 28. Visible glyphs stay 17-18 px either way.
  final bool touch;

  /// Actual laid-out size of the favorite/overflow buttons (= hit area).
  double get buttonExtent => touch ? 48 : 28 + textNudge * 2;

  /// The button box itself is the hit area, so Material must not add or cap
  /// padding around it.
  MaterialTapTargetSize get tapTargetSize => MaterialTapTargetSize.shrinkWrap;
  double get iconBox => glyphSize + iconPadding * 2;

  double _line(double size) => size * textScale * lineHeight;

  double get headerHeight => [
    iconBox,
    buttonExtent,
    _line(titleTextSize) + titleGap + _line(subtitleTextSize),
  ].reduce(math.max);

  double get metaHeight => math.max(metaIconSize, _line(metaTextSize));

  /// Card height; [withMeta] adds the group/tags/route row.
  double extent({required bool withMeta}) =>
      (padding.vertical +
              headerHeight +
              (withMeta ? metaGap + metaHeight : 0) +
              // Rounding slack.
              2)
          .ceilToDouble();

  /// Responsive column count: tiles widen with text scale so long German,
  /// Russian or Japanese labels keep their ellipsis budget.
  int columnsFor(double width) {
    final scale = textScale.clamp(1.0, 1.6);
    final minWidth = (touch ? minTouchTileWidth : minTileWidth) * scale;
    final count = ((width + spacing) / (minWidth + spacing)).floor();
    return math.max(1, count);
  }

  /// Width of one card of [gridDelegate] in [width].
  double tileWidth(double width) {
    final columns = columnsFor(width);
    return (width - spacing * (columns - 1)) / columns;
  }

  /// Whether a card [tileWidth] wide has too little room for name and address
  /// beside two 48 px buttons; the favorite then moves into the card's menu.
  bool foldsFavorite(double tileWidth) =>
      touch &&
      tileWidth - padding.horizontal - iconBox - 8 - buttonExtent * 2 <
          120 * textScale.clamp(1.0, 1.6);

  SliverGridDelegate gridDelegate(double width, {bool withMeta = true}) =>
      SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columnsFor(width),
        mainAxisExtent: extent(withMeta: withMeta),
        crossAxisSpacing: spacing,
        mainAxisSpacing: spacing,
      );
}

/// Content of a host card: the [header] row (icon, name, address and
/// actions) and, when the Host has something for it, the [meta] row (group,
/// tags, route marks).
///
/// The grid gives every card the two-row height. A card without a [meta]
/// row centers its header in that height: an empty second row would leave
/// the icon and the text in the card's top-left corner.
class HostCardContent extends StatelessWidget {
  const HostCardContent({required this.header, this.meta, super.key});

  final Widget header;

  /// The second row; null when the Host has nothing to show there.
  final Widget? meta;

  @override
  Widget build(BuildContext context) {
    final meta = this.meta;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: meta == null
          ? MainAxisAlignment.center
          : MainAxisAlignment.start,
      children: [
        header,
        if (meta != null) ...[
          const SizedBox(height: HostCardMetrics.metaGap),
          SizedBox(
            height: HostCardMetrics.of(context).metaHeight,
            child: meta,
          ),
        ],
      ],
    );
  }
}

/// Soft squircle badge container for a host card's protocol or OS glyph.
class HostCardIconBadge extends StatelessWidget {
  const HostCardIconBadge({
    required this.tint,
    required this.child,
    this.padding = const EdgeInsets.all(HostCardMetrics.iconPadding),
    super.key,
  });

  final Color tint;
  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: HostCardMetrics.iconBadgeDecoration(context, tint),
    child: Padding(padding: padding, child: child),
  );
}

/// Interactive host card surface: an outline-free block whose fill lifts on
/// hover and press (Apple platforms drop the ripple and add the iOS
/// quick-connect haptic).
class HostCardSurface extends StatelessWidget {
  const HostCardSurface({
    required this.child,
    this.onConnect,
    this.onSecondaryTapDown,
    this.inkWellKey,
    this.margin = EdgeInsets.zero,
    super.key,
  });

  final Widget child;
  final VoidCallback? onConnect;
  final GestureTapDownCallback? onSecondaryTapDown;
  final Key? inkWellKey;
  final EdgeInsetsGeometry margin;

  @override
  Widget build(BuildContext context) {
    final apple = isAppleContext(context);
    final shape = HostCardMetrics.cardShape(context);
    return Card(
      clipBehavior: Clip.antiAlias,
      margin: margin,
      elevation: 0,
      color: HostCardMetrics.cardFill(context),
      surfaceTintColor: Colors.transparent,
      shape: shape,
      child: InkWell(
        key: inkWellKey,
        customBorder: shape,
        splashFactory: apple ? NoSplash.splashFactory : null,
        overlayColor: HostCardMetrics.overlayColor(context),
        onTap: HostCardMetrics.wrapConnectAction(context, onConnect),
        onSecondaryTapDown: onSecondaryTapDown,
        child: child,
      ),
    );
  }
}

/// A one-line name or address of a card. When the card cuts it, a resting
/// pointer shows it whole. (A [LayoutBuilder] cannot tell: the grid asks its
/// rows for their intrinsic height.)
class HostCardText extends StatefulWidget {
  const HostCardText(this.text, {this.style, this.strutStyle, super.key});

  final String text;
  final TextStyle? style;
  final StrutStyle? strutStyle;

  @override
  State<HostCardText> createState() => _HostCardTextState();
}

class _HostCardTextState extends State<HostCardText> {
  final _textKey = GlobalKey();
  bool _cut = false;

  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (_) {
      var box = _textKey.currentContext?.findRenderObject();
      // Text may wrap its paragraph (selection, cursor).
      while (box != null && box is! RenderParagraph) {
        RenderObject? child;
        box.visitChildren((value) => child ??= value);
        box = child;
      }
      final cut = box is RenderParagraph && box.didExceedMaxLines;
      if (cut != _cut) setState(() => _cut = cut);
    },
    child: TooltipVisibility(
      visible: _cut,
      child: Tooltip(
        message: widget.text,
        waitDuration: const Duration(milliseconds: 400),
        excludeFromSemantics: true,
        child: Text(
          widget.text,
          key: _textKey,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: widget.style,
          strutStyle: widget.strutStyle,
        ),
      ),
    ),
  );
}
