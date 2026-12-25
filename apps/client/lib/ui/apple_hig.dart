import 'dart:async' show unawaited;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;

import 'visual_platform.dart';

/// Returns `true` when [platform] is an Apple operating system (`iOS` / `macOS`).
///
/// The raw test, for BEHAVIOR: scroll physics, shortcut labels, key handling,
/// haptics. For how something looks, ask [isAppleStyled] or [isAppleContext].
bool isApplePlatform(TargetPlatform platform) =>
    platform == TargetPlatform.iOS || platform == TargetPlatform.macOS;

/// Whether the LOOK for [platform] is Apple's: only in a native iOS or macOS
/// build. A browser on a Mac or an iPhone is drawn as Windows or Android
/// ([visualPlatformFor]), so it is never Apple-styled.
bool isAppleStyled(TargetPlatform platform) =>
    isApplePlatform(visualPlatformFor(platform));

/// Whether the ambient [Theme] is drawn in the Apple style ([isAppleStyled]).
/// Appearance only: which variant of a control is built, its fills and shapes.
bool isAppleContext(BuildContext context) =>
    isAppleStyled(Theme.of(context).platform);

/// Builds a continuous-curvature squircle border ([RoundedSuperellipseBorder])
/// where the look is Apple's ([isAppleStyled]; without a [platform], in every
/// native build), and a standard [RoundedRectangleBorder] elsewhere: on the
/// other platforms and in every browser.
OutlinedBorder appleSquircleBorder(
  BorderRadiusGeometry borderRadius, {
  TargetPlatform? platform,
  BorderSide side = BorderSide.none,
}) {
  if (platform == null ? !isBrowserVisual : isAppleStyled(platform)) {
    return RoundedSuperellipseBorder(borderRadius: borderRadius, side: side);
  }
  return RoundedRectangleBorder(borderRadius: borderRadius, side: side);
}

/// Returns a crisp physical hairline stroke width (`0.5pt` on 2x/3x Retina
/// displays, `1.0pt` on standard-DPI displays).
double appleHairlineWidth(BuildContext context) {
  final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
  return 1.0 / dpr.clamp(1.0, 2.0);
}

/// Tactile feedback helpers aligned with Apple Human Interface Guidelines.
///
/// Haptics are strictly scoped to native `TargetPlatform.iOS` (never Web or
/// macOS) and swallow platform-channel errors so widget tests stay silent.
abstract final class AppleHaptics {
  /// Subtle selection tick for navigation switches, tabs, and segmented items.
  static void selection(BuildContext context) {
    if (kIsWeb || !context.mounted) return;
    if (Theme.of(context).platform != TargetPlatform.iOS) return;
    try {
      unawaited(HapticFeedback.selectionClick().catchError((Object _) {}));
    } on Object {
      // Ignore unavailable platform channels in headless/test environments.
    }
  }

  /// Light physical tap for primary actions such as quick-connect or import.
  static void light(BuildContext context) {
    if (kIsWeb || !context.mounted) return;
    if (Theme.of(context).platform != TargetPlatform.iOS) return;
    try {
      unawaited(HapticFeedback.lightImpact().catchError((Object _) {}));
    } on Object {
      // Ignore unavailable platform channels in headless/test environments.
    }
  }
}

/// Scroll behavior delivering native Apple elastic bounce without Android
/// edge-glow or stretch overscroll indicators, while preserving default desktop
/// pointer/trackpad drag semantics.
///
/// How a list scrolls is behavior, not look: it follows the real platform
/// ([isApplePlatform]), also in a browser on a Mac or an iPhone.
class AppleScrollBehavior extends MaterialScrollBehavior {
  const AppleScrollBehavior();

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) {
    if (isApplePlatform(getPlatform(context))) {
      return const BouncingScrollPhysics(
        parent: AlwaysScrollableScrollPhysics(),
      );
    }
    return super.getScrollPhysics(context);
  }

  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    if (isApplePlatform(getPlatform(context))) {
      return child;
    }
    return super.buildOverscrollIndicator(context, child, details);
  }
}
