import 'dart:ui' show ImageFilter;

import 'package:flutter/cupertino.dart'
    show
        CupertinoAlertDialog,
        CupertinoDialogAction,
        CupertinoPageTransitionsBuilder,
        CupertinoSheetRoute;
import 'package:flutter/material.dart';

import 'app_density.dart';
import 'app_theme.dart';
import 'apple_hig.dart' show isAppleStyled;
import 'surfaces.dart';
import 'dialog_frames.dart';
import 'ios_native/ios_mode.dart' show IosNativeScope, isIosPhone, isIosWorkspace;
import 'ios_native/ios_tokens.dart' show IosColors;

/// Shared motion language for Atermius.
///
/// Rules:
/// * Short and calm: 120–220 ms, decelerate in / accelerate out, never
///   overshoot or bounce.
/// * Paint-only: opacity, translation and scale. Motion never changes the
///   layout size of a hit target, so pointer, drag-to-split and caption
///   buttons land exactly where the final frame shows them.
/// * Identity-preserving: motion wrappers never re-key, duplicate or delay
///   the child they animate. Live terminal / desktop views keep their
///   element, focus node, IME connection and parent-owned transport.
/// * Accessibility: `MediaQuery.disableAnimations` → instant final state;
///   `MediaQuery.accessibleNavigation` (screen reader) → fade only, no
///   movement, and semantics stay present during the fade.
enum MotionLevel { full, fadeOnly, off }

abstract final class MotionDurations {
  /// Selection colour / border changes and menu dismissal.
  static const quick = Duration(milliseconds: 120);

  /// Dialogs, popovers, menus, tab entrance, small status swaps.
  static const standard = Duration(milliseconds: 160);

  /// Page / category switches and theme page routes.
  static const page = Duration(milliseconds: 200);

  /// Side sheet (Host editor drawer).
  static const sheet = Duration(milliseconds: 220);
}

abstract final class MotionCurves {
  static const Curve enter = Curves.easeOutCubic;
  static const Curve exit = Curves.easeInCubic;
  static const Curve move = Curves.easeInOutCubic;
}

abstract final class MotionDistances {
  /// Vertical lift for pages, lists and route entrances.
  static const double lift = 8;

  /// Horizontal travel of the right-hand side sheet.
  static const double sheet = 28;

  /// Drop distance of the top search palette.
  static const double palette = 8;

  /// Starting scale of centred dialogs.
  static const double dialogScale = .97;
}

abstract final class AppMotion {
  static MotionLevel levelOf(BuildContext context) {
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      return MotionLevel.off;
    }
    if (MediaQuery.maybeAccessibleNavigationOf(context) ?? false) {
      return MotionLevel.fadeOnly;
    }
    return MotionLevel.full;
  }

  static bool reduced(BuildContext context) =>
      levelOf(context) == MotionLevel.off;

  static Duration duration(BuildContext context, Duration value) =>
      reduced(context) ? Duration.zero : value;

  /// Popup menus: the Material reveal shortened from 300 ms to 160 ms
  /// (the default reverse interval closes in ~2/3 of that).
  static AnimationStyle menuStyle(BuildContext context) => reduced(context)
      ? AnimationStyle.noAnimation
      : const AnimationStyle(
          duration: MotionDurations.standard,
          curve: MotionCurves.enter,
        );

  static AnimationStyle dialogStyle(
    BuildContext context, {
    AppDialogMotion motion = AppDialogMotion.center,
  }) => reduced(context)
      ? AnimationStyle.noAnimation
      : AnimationStyle(
          duration: motion == AppDialogMotion.sideSheet
              ? MotionDurations.sheet
              : MotionDurations.standard,
          curve: MotionCurves.enter,
          reverseCurve: MotionCurves.exit,
        );
}

/// Replays a short fade + lift on [trigger] changes while keeping the very
/// same [child] element mounted. Nothing is re-keyed: the caller's widget
/// identity rules (types / keys) decide whether state survives, exactly as
/// without this wrapper. Use for page/category switches, list filter changes
/// and one-shot phase changes; there is no outgoing copy that could keep
/// focus or receive taps.
class MotionEntrance extends StatefulWidget {
  const MotionEntrance({
    super.key,
    required this.trigger,
    required this.child,
    this.duration = MotionDurations.page,
    this.offset = const Offset(0, MotionDistances.lift),
    this.animateOnFirstBuild = false,
  });

  final Object? trigger;
  final Widget child;
  final Duration duration;
  final Offset offset;

  /// Startup surfaces should stay `false` so first use is never delayed.
  final bool animateOnFirstBuild;

  @override
  State<MotionEntrance> createState() => _MotionEntranceState();
}

class _MotionEntranceState extends State<MotionEntrance>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: widget.duration,
    value: 1,
  );
  bool _started = false;
  MotionLevel _level = MotionLevel.full;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _level = AppMotion.levelOf(context);
    if (!_started) {
      _started = true;
      if (widget.animateOnFirstBuild) _replay();
    } else if (_level == MotionLevel.off && _controller.isAnimating) {
      _controller.value = 1;
    }
  }

  @override
  void didUpdateWidget(MotionEntrance oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.duration != oldWidget.duration) {
      _controller.duration = widget.duration;
    }
    if (widget.trigger != oldWidget.trigger) _replay();
  }

  void _replay() {
    if (_level == MotionLevel.off) {
      _controller.value = 1;
      return;
    }
    _controller.forward(from: 0);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _FadeLift(
    animation: _controller,
    curve: MotionCurves.enter,
    offset: _level == MotionLevel.full ? widget.offset : Offset.zero,
    child: widget.child,
  );
}

/// Opacity + translation driven by [animation]. Only this thin wrapper
/// rebuilds per frame; the identical child widget is reused untouched. At
/// rest (t == 1) `RenderOpacity` paints the child directly without a layer.
///
/// The widget structure (Opacity → Transform → child) is identical in every
/// motion level, so toggling reduced motion or a screen reader at runtime only
/// changes values and never remounts the child (no lost input or focus).
class _FadeLift extends AnimatedWidget {
  const _FadeLift({
    required Animation<double> animation,
    required this.curve,
    required this.offset,
    required this.child,
    this.reverseCurve,
    this.hideWhileReversing = false,
  }) : super(listenable: animation);

  final Curve curve;
  final Curve? reverseCurve;
  final Offset offset;
  final Widget child;

  /// Reduced-motion routes: show the final state at once and hide a popped
  /// page immediately instead of fading it.
  final bool hideWhileReversing;

  @override
  Widget build(BuildContext context) {
    final animation = listenable as Animation<double>;
    final hidden =
        hideWhileReversing && animation.status == AnimationStatus.reverse;
    final t = hidden
        ? 0.0
        : hideWhileReversing
        ? 1.0
        : _curved(animation, curve, reverseCurve ?? curve);
    return Opacity(
      opacity: t,
      alwaysIncludeSemantics: !hidden,
      child: Transform.translate(offset: offset * (1 - t), child: child),
    );
  }
}

double _curved(Animation<double> animation, Curve enter, Curve exit) {
  final value = animation.value.clamp(0.0, 1.0);
  if (value >= 1) return 1;
  if (value <= 0) return 0;
  return (animation.status == AnimationStatus.reverse ? exit : enter).transform(
    value,
  );
}

/// Fade (no movement) between small *stateless* status widgets: loading /
/// success / error indicators, counters, labels. Outgoing children are
/// non-interactive and invisible to focus and semantics. Never wrap live
/// session views, text fields or anything holding a `GlobalKey`.
class MotionSwitcher extends StatelessWidget {
  const MotionSwitcher({
    super.key,
    required this.child,
    this.alignment = Alignment.center,
  });

  final Widget child;
  final AlignmentGeometry alignment;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: AppMotion.duration(context, MotionDurations.standard),
    reverseDuration: AppMotion.duration(context, MotionDurations.quick),
    switchInCurve: MotionCurves.enter,
    switchOutCurve: MotionCurves.exit,
    layoutBuilder: (current, previous) =>
        Stack(alignment: alignment, children: [...previous, ?current]),
    transitionBuilder: _fadeTransition,
    child: child,
  );

  static Widget _fadeTransition(Widget child, Animation<double> animation) =>
      _OutgoingGuard(
        animation: animation,
        child: FadeTransition(opacity: animation, child: child),
      );
}

/// A floating control picked up to be moved (a long press on the remote
/// desktop's slide handle, a drag of its edge dock): it shrinks a little and
/// fades slightly while it follows the finger, then settles back when let go.
/// Paint-only, so the control keeps its hit target. Without animations the
/// change is instant; with a screen reader it only fades.
class MotionPickUp extends StatelessWidget {
  const MotionPickUp({super.key, required this.active, required this.child});

  static const double scale = .8;
  static const double opacity = .9;

  final bool active;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final level = AppMotion.levelOf(context);
    final duration = level == MotionLevel.off
        ? Duration.zero
        : MotionDurations.quick;
    final curve = active ? MotionCurves.enter : MotionCurves.exit;
    return AnimatedOpacity(
      opacity: active ? opacity : 1,
      duration: duration,
      curve: curve,
      child: AnimatedScale(
        scale: active && level != MotionLevel.fadeOnly ? scale : 1,
        duration: duration,
        curve: curve,
        child: child,
      ),
    );
  }
}

class _OutgoingGuard extends AnimatedWidget {
  const _OutgoingGuard({
    required Animation<double> animation,
    required this.child,
  }) : super(listenable: animation);

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final outgoing =
        (listenable as Animation<double>).status == AnimationStatus.reverse;
    return IgnorePointer(
      ignoring: outgoing,
      child: ExcludeFocus(
        excluding: outgoing,
        child: ExcludeSemantics(excluding: outgoing, child: child),
      ),
    );
  }
}

enum AppDialogMotion {
  /// Centred dialogs: fade + 0.97 → 1 scale.
  center,

  /// Right-aligned drawer (Host editor): fade + slide from the right edge.
  sideSheet,

  /// Top command / search palette: fade + small drop.
  palette,
}

/// Paint-only entrance for dialog content, driven by the enclosing route's
/// animation (the route itself supplies the barrier and the fade).
class AppDialogMotionFrame extends StatelessWidget {
  const AppDialogMotionFrame({
    super.key,
    required this.motion,
    required this.child,
  });

  final AppDialogMotion motion;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    // Always AnimatedBuilder → Transform → child, whatever the motion level:
    // a runtime accessibility change (reduced motion, screen reader) must not
    // remount dialog content and lose unsaved input or focus. When motion is
    // not full the transform is simply the identity.
    final animation =
        ModalRoute.of(context)?.animation ?? kAlwaysCompleteAnimation;
    final moving = AppMotion.levelOf(context) == MotionLevel.full;
    return AnimatedBuilder(
      animation: animation,
      child: child,
      builder: (context, child) {
        final rest = moving
            ? 1 - _curved(animation, MotionCurves.enter, MotionCurves.exit)
            : 0.0;
        final direction = Directionality.of(context) == TextDirection.rtl
            ? -1.0
            : 1.0;
        final scale = 1 - (1 - MotionDistances.dialogScale) * rest;
        final transform = switch (motion) {
          AppDialogMotion.center => Matrix4.diagonal3Values(scale, scale, 1),
          AppDialogMotion.sideSheet => Matrix4.translationValues(
            MotionDistances.sheet * rest * direction,
            0,
            0,
          ),
          AppDialogMotion.palette => Matrix4.translationValues(
            0,
            -MotionDistances.palette * rest,
            0,
          ),
        };
        return Transform(
          alignment: Alignment.center,
          transform: transform,
          child: child,
        );
      },
    );
  }
}

/// Drop-in replacement for [showDialog] with the shared dialog motion.
/// Keeps every framework behaviour of `showDialog` (theme capture, pop
/// scope, focus traversal, barrier semantics); only the timing and a
/// paint-only scale / slide are added. Duration is zero when animations are
/// disabled so the dialog appears and disappears in its final state.
///
/// Inside a workspace the dialog is window-level (see [DialogFrames]): it
/// covers only the frame it belongs to — the pane or Home area [context] is
/// in, the frame [frameId] names, or else the current frame — and stays with
/// that tab when another tab is selected. `useRootNavigator: true` covers
/// the whole application window as before; outside a workspace (sign-in,
/// lock screen, tests without a shell) the root navigator is used anyway.
Future<T?> showAppDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  Color? barrierColor,
  String? barrierLabel,
  bool useSafeArea = true,
  bool? useRootNavigator,
  String? frameId,
  RouteSettings? routeSettings,
  Offset? anchorPoint,
  TraversalEdgeBehavior? traversalEdgeBehavior,
  bool fullscreenDialog = false,
  bool? requestFocus,
  AppDialogMotion motion = AppDialogMotion.center,
  // Forms with an iOS layout at every width opt in even in a split workspace.
  bool iosSheet = false,
}) {
  final iosPhone = isIosPhone(context);
  final useSheet = (iosSheet && isIosWorkspace(context)) ||
      (iosPhone && motion == AppDialogMotion.sideSheet);
  Future<T?> push(NavigatorState navigator) => _pushAppDialog<T>(
    context: context,
    navigator: navigator,
    useSheet: useSheet,
    builder: builder,
    barrierDismissible: barrierDismissible,
    barrierColor: barrierColor,
    barrierLabel: barrierLabel,
    useSafeArea: useSafeArea,
    routeSettings: routeSettings,
    anchorPoint: anchorPoint,
    traversalEdgeBehavior: traversalEdgeBehavior,
    fullscreenDialog: fullscreenDialog,
    requestFocus: requestFocus,
    motion: motion,
  );
  // Native sheets and iPhone alerts belong to the whole window.
  if (useRootNavigator == null && !iosPhone && !useSheet) {
    final placement = DialogFrames.placementOf(context, frameId: frameId);
    if (placement.now case final navigator?) return push(navigator);
    // A frame seen for the first time gets its host on the next frame.
    if (placement.later case final later?) {
      return later.then(
        (navigator) =>
            navigator == null || !context.mounted ? null : push(navigator),
      );
    }
  }
  return push(Navigator.of(context, rootNavigator: useRootNavigator ?? true));
}

/// What lies between a dialog and the page. On every platform the page is
/// frosted, so the dialog's slightly translucent surface reads as glass.
({ImageFilter? filter, Color barrier}) appDialogBackdrop(BuildContext context) {
  if (!shouldUseGlass(context)) return (filter: null, barrier: Colors.black54);
  final dark = Theme.of(context).brightness == Brightness.dark;
  return (
    filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
    barrier: Colors.black.withValues(alpha: dark ? 0.38 : 0.22),
  );
}

Future<T?> _pushAppDialog<T>({
  required BuildContext context,
  required NavigatorState navigator,
  required bool useSheet,
  required WidgetBuilder builder,
  required bool barrierDismissible,
  required Color? barrierColor,
  required String? barrierLabel,
  required bool useSafeArea,
  required RouteSettings? routeSettings,
  required Offset? anchorPoint,
  required TraversalEdgeBehavior? traversalEdgeBehavior,
  required bool fullscreenDialog,
  required bool? requestFocus,
  required AppDialogMotion motion,
}) {
  final themes = DialogFrames.captureThemes(context, navigator);
  final iosPhone = isIosPhone(context);
  final forcedIosScope = IosNativeScope.maybeOf(context);
  Widget wrapCaptured(Widget child) {
    final wrapped = themes.wrap(child);
    if (forcedIosScope == null) return wrapped;
    return IosNativeScope(enabled: forcedIosScope, child: wrapped);
  }

  if (useSheet) {
    return navigator.push<T>(
      CupertinoSheetRoute<T>(
        settings: routeSettings,
        enableDrag: barrierDismissible,
        scrollableBuilder: (sheetContext, scrollController) => wrapCaptured(
          PrimaryScrollController(
            controller: scrollController,
            child: Material(
              type: MaterialType.transparency,
              child: Builder(builder: builder),
            ),
          ),
        ),
      ),
    );
  }

  final effectiveBuilder = iosPhone
      ? (BuildContext dialogContext) {
          final raw = builder(dialogContext);
          final adapted = _adaptIosAlertDialog(dialogContext, raw);
          return forcedIosScope == null
              ? adapted
              : IosNativeScope(enabled: forcedIosScope, child: adapted);
        }
      : builder;
  final backdrop = appDialogBackdrop(context);
  return navigator.push<T>(
    AppDialogRoute<T>(
      context: context,
      builder: effectiveBuilder,
      motion: motion,
      backdropFilter: backdrop.filter,
      barrierColor: barrierColor ?? backdrop.barrier,
      barrierDismissible: barrierDismissible,
      barrierLabel:
          barrierLabel ?? MaterialLocalizations.of(context).modalBarrierDismissLabel,
      useSafeArea: useSafeArea,
      settings: routeSettings,
      themes: themes,
      anchorPoint: anchorPoint,
      traversalEdgeBehavior: traversalEdgeBehavior,
      fullscreenDialog: fullscreenDialog,
      requestFocus: requestFocus,
    ),
  );
}

/// 在 iOS Phone 模式下将纯文本 [AlertDialog] 无感转换为 [CupertinoAlertDialog]，
/// 保留原标题、正文、弹窗与按钮的 [ValueKey] 及 [onPressed] 回调。
Widget _adaptIosAlertDialog(BuildContext context, Widget built) {
  if (built is PopScope) {
    final convertedChild = _tryBuildCupertinoAlert(context, built.child);
    if (convertedChild != null) {
      return PopScope(
        key: built.key,
        canPop: built.canPop,
        onPopInvokedWithResult: built.onPopInvokedWithResult,
        child: convertedChild,
      );
    }
    return built;
  }
  return _tryBuildCupertinoAlert(context, built) ?? built;
}

Widget? _tryBuildCupertinoAlert(BuildContext context, Widget widget) {
  if (widget is! AlertDialog) return null;
  if (widget.title != null && widget.title is! Text) return null;
  if (widget.content != null && widget.content is! Text) return null;
  final rawActions = widget.actions;
  if (rawActions == null || rawActions.isEmpty) return null;

  final cupertinoActions = <Widget>[];
  for (final action in rawActions) {
    if (action is CupertinoDialogAction) {
      cupertinoActions.add(action);
      continue;
    }
    if (action is ButtonStyleButton) {
      cupertinoActions.add(
        CupertinoDialogAction(
          key: action.key,
          onPressed: action.onPressed,
          isDefaultAction: action is FilledButton,
          isDestructiveAction: _isIosDestructiveButton(context, action),
          child: action.child ?? const SizedBox.shrink(),
        ),
      );
      continue;
    }
    return null;
  }

  return CupertinoAlertDialog(
    key: widget.key,
    title: widget.title,
    content: widget.content,
    actions: cupertinoActions,
  );
}

bool _isIosDestructiveButton(BuildContext context, ButtonStyleButton button) {
  // 1. 优先检查按钮 style 前景色（及实心按钮背景色）是否为红 / colorScheme.error / palette.red。
  final fg = button.style?.foregroundColor?.resolve(const {});
  if (_isIosErrorRedColor(context, fg)) return true;
  if (button is FilledButton) {
    final bg = button.style?.backgroundColor?.resolve(const {});
    if (_isIosErrorRedColor(context, bg)) return true;
  }

  // 2. 其次兜底检查 key 字符串含 delete / remove / disconnect / close。
  final keyText = _extractKeyString(button.key).toLowerCase();
  if (keyText.isNotEmpty) {
    const destructiveTokens = ['delete', 'remove', 'disconnect', 'close'];
    for (final token in destructiveTokens) {
      if (keyText.contains(token)) return true;
    }
  }
  return false;
}

bool _isIosErrorRedColor(BuildContext context, Color? color) {
  if (color == null || color.a < 0.25) return false;
  final theme = Theme.of(context);
  final argb = color.toARGB32();
  if (argb == theme.colorScheme.error.toARGB32()) return true;
  final palette = theme.extension<AppPalette>();
  if (palette != null && argb == palette.red.toARGB32()) return true;
  if (argb == IosColors.of(context).destructive.toARGB32()) return true;
  return color.r >= 0.72 &&
      (color.r - color.g) >= 0.30 &&
      (color.r - color.b) >= 0.25;
}

String _extractKeyString(Key? key) {
  if (key == null) return '';
  if (key is ValueKey<Object?>) {
    return '${key.value ?? ''}';
  }
  return key.toString();
}

/// [DialogRoute] with the shared motion (and optional Apple frosted backdrop),
/// for call sites that need the route object itself.
class AppDialogRoute<T> extends DialogRoute<T> {
  AppDialogRoute({
    required super.context,
    required WidgetBuilder builder,
    AppDialogMotion motion = AppDialogMotion.center,
    ImageFilter? backdropFilter,
    super.barrierColor,
    super.barrierDismissible,
    super.barrierLabel,
    super.useSafeArea,
    super.settings,
    super.themes,
    super.anchorPoint,
    super.traversalEdgeBehavior,
    super.fullscreenDialog,
    super.requestFocus,
  }) : _backdropFilter = backdropFilter,
       super(
         builder: (dialogContext) => AppDialogMotionFrame(
           motion: motion,
           child: _DialogSurfaceScope(child: builder(dialogContext)),
         ),
         animationStyle: AppMotion.dialogStyle(context, motion: motion),
       );

  final ImageFilter? _backdropFilter;

  @override
  ImageFilter? get filter => _backdropFilter;
}

/// A dialog is the first block level: blocks and cards in it take the next
/// fill, so they stay visible without an outline.
class _DialogSurfaceScope extends StatelessWidget {
  const _DialogSurfaceScope({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final palette = context.palette;
    final density = AppDensity.of(context);
    return SurfaceScope(
      depth: 1,
      innerRadius: density.radiusMd,
      child: Theme(
        data: theme.copyWith(
          cardTheme: theme.cardTheme.copyWith(color: palette.blockFill(2)),
        ),
        child: child,
      ),
    );
  }
}

/// Theme-level page route motion: fade + 8 px lift over 200 ms. Replaces the
/// platform zoom / fade-forwards transitions so routes and in-app page
/// switches share one timing and never stack into a longer sequence.
class AppPageTransitionsBuilder extends PageTransitionsBuilder {
  const AppPageTransitionsBuilder();

  @override
  Duration get transitionDuration => MotionDurations.page;

  @override
  Duration get reverseTransitionDuration => MotionDurations.standard;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final level = AppMotion.levelOf(context);
    // One structure for every level. Reduced motion: the route controller
    // still runs, but the page is shown in its final state at once and hidden
    // as soon as it is popped (the route already ignores pointers then).
    return _FadeLift(
      animation: animation,
      curve: MotionCurves.enter,
      reverseCurve: MotionCurves.exit,
      hideWhileReversing: level == MotionLevel.off,
      offset: level == MotionLevel.full
          ? const Offset(0, MotionDistances.lift)
          : Offset.zero,
      child: child,
    );
  }
}

/// Page transitions for [buildAppTheme]. The native iOS and macOS builds keep
/// Cupertino so the edge back-swipe gesture and platform convention stay
/// intact. A browser on those systems is drawn as Android or Windows and
/// moves its pages like them. The route looks its builder up by the real
/// platform, so the map has an entry for every platform.
PageTransitionsTheme get appPageTransitionsTheme => PageTransitionsTheme(
  builders: {
    for (final platform in TargetPlatform.values)
      platform: isAppleStyled(platform)
          ? const CupertinoPageTransitionsBuilder()
          : const AppPageTransitionsBuilder(),
  },
);
