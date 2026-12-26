import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';

import 'app_density.dart';
import 'app_motion.dart';
import 'app_theme.dart';

/// What a window shows while one of its tabs moves into a window of its own.
///
/// The other window is a whole Atermius window and takes a moment to start.
/// Meanwhile the tab is thrown out of this one: a copy of it leaves its place
/// in the tab bar and flies off the edge of the window, towards where it was
/// dropped, again and again until the other window shows the tab. The tab
/// itself stays in the bar, dimmed, and is only removed once it arrived; if
/// the other window does not open, the copy flies back.
///
/// Paint only: nothing here takes part in layout or hit testing.
abstract final class TabThrow {
  /// The tabs on their way out; the tab bar dims them.
  static final ValueNotifier<Set<String>> leaving = ValueNotifier(const {});

  static final Map<String, _TabThrowAnchorState> _anchors = {};

  /// Starts throwing [tabId] out of the window of [context].
  /// [dropPosition] is where the tab was dropped, in physical pixels
  /// relative to the Flutter view (outside it); without one (the tab was
  /// sent from its menu) the tab leaves to the right.
  ///
  /// Call [TabThrowHandle.finish] once the other window shows the tab or
  /// failed to.
  static TabThrowHandle start(
    BuildContext context, {
    required String tabId,
    required String title,
    Widget? icon,
    Offset? dropPosition,
  }) {
    final handle = TabThrowHandle._(tabId);
    leaving.value = {...leaving.value, tabId};
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    final overlayBox = overlay?.context.findRenderObject();
    if (overlay == null || overlayBox is! RenderBox || !overlayBox.hasSize) {
      return handle;
    }
    final anchor = _anchors[tabId]?.context.findRenderObject();
    final Rect? from = anchor is RenderBox && anchor.attached && anchor.hasSize
        ? anchor.localToGlobal(Offset.zero, ancestor: overlayBox) & anchor.size
        : null;
    final view = View.maybeOf(context);
    final Offset? toward = dropPosition == null || view == null
        ? null
        : overlayBox.globalToLocal(dropPosition / view.devicePixelRatio);
    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (context) => Positioned.fill(
        child: IgnorePointer(
          child: ExcludeSemantics(
            child: _TabThrowView(
              handle: handle,
              from: from,
              toward: toward,
              title: title,
              icon: icon,
              onDone: () {
                if (entry.mounted) entry.remove();
                entry.dispose();
              },
            ),
          ),
        ),
      ),
    );
    handle._attached = true;
    overlay.insert(entry);
    return handle;
  }
}

/// One tab on its way out. [finish] ends the animation.
class TabThrowHandle {
  TabThrowHandle._(this.tabId);
  final String tabId;
  final _outcome = ValueNotifier<bool?>(null);
  bool _attached = false;

  /// Null while the other window is still starting.
  bool? get moved => _outcome.value;

  /// [moved]: the other window shows the tab (the copy fades out where it
  /// left). Otherwise the copy returns to the tab's place.
  void finish({required bool moved}) {
    if (_outcome.value != null) return;
    _outcome.value = moved;
    if (!_attached || moved) _release();
  }

  void _release() {
    final leaving = TabThrow.leaving;
    if (leaving.value.contains(tabId)) {
      leaving.value = {...leaving.value}..remove(tabId);
    }
  }
}

/// Marks where tab [id] sits in the tab bar, so [TabThrow] can start from
/// there, and dims the tab while it is on its way out.
class TabThrowAnchor extends StatefulWidget {
  const TabThrowAnchor({super.key, required this.id, required this.child});
  final String id;
  final Widget child;

  @override
  State<TabThrowAnchor> createState() => _TabThrowAnchorState();
}

class _TabThrowAnchorState extends State<TabThrowAnchor> {
  @override
  void initState() {
    super.initState();
    TabThrow._anchors[widget.id] = this;
  }

  @override
  void didUpdateWidget(TabThrowAnchor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id != widget.id) {
      if (identical(TabThrow._anchors[oldWidget.id], this)) {
        TabThrow._anchors.remove(oldWidget.id);
      }
      TabThrow._anchors[widget.id] = this;
    }
  }

  @override
  void dispose() {
    if (identical(TabThrow._anchors[widget.id], this)) {
      TabThrow._anchors.remove(widget.id);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<Set<String>>(
    valueListenable: TabThrow.leaving,
    builder: (context, leaving, child) => AnimatedOpacity(
      opacity: leaving.contains(widget.id) ? .35 : 1,
      duration: AppMotion.duration(context, MotionDurations.standard),
      child: child,
    ),
    child: widget.child,
  );
}

class _TabThrowView extends StatefulWidget {
  const _TabThrowView({
    required this.handle,
    required this.from,
    required this.toward,
    required this.title,
    required this.icon,
    required this.onDone,
  });
  final TabThrowHandle handle;
  final Rect? from;
  final Offset? toward;
  final String title;
  final Widget? icon;
  final VoidCallback onDone;

  @override
  State<_TabThrowView> createState() => _TabThrowViewState();
}

class _TabThrowViewState extends State<_TabThrowView>
    with TickerProviderStateMixin {
  /// One throw: the copy leaves the tab's place and crosses the edge.
  static const throwDuration = Duration(milliseconds: 620);

  /// Between two throws while the other window is still starting.
  static const pause = Duration(milliseconds: 380);

  /// The ripple where the tab left the window.
  static const rippleDuration = Duration(milliseconds: 1300);
  static const returnDuration = Duration(milliseconds: 320);
  static const fadeDuration = Duration(milliseconds: 220);

  late final _flight = AnimationController(vsync: this, duration: throwDuration);
  late final _ripple = AnimationController(
    vsync: this,
    duration: rippleDuration,
  );
  late final _end = AnimationController(vsync: this);
  Timer? _next;
  int _throws = 0;
  bool _returning = false, _finished = false;

  @override
  void initState() {
    super.initState();
    widget.handle._outcome.addListener(_outcomeChanged);
    _flight.addStatusListener(_flightStatus);
    _end.addStatusListener((status) {
      if (status == AnimationStatus.completed) _done();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.handle.moved != null) {
        _outcomeChanged();
        return;
      }
      switch (AppMotion.levelOf(context)) {
        case MotionLevel.off:
          // No movement: the copy waits at the edge until the tab arrived.
          _flight.value = 1;
        case MotionLevel.fadeOnly:
        case MotionLevel.full:
          _flight.forward();
          _ripple.repeat();
      }
    });
  }

  void _flightStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed ||
        widget.handle.moved != null ||
        !mounted ||
        AppMotion.levelOf(context) == MotionLevel.off) {
      return;
    }
    _next?.cancel();
    _next = Timer(pause, () {
      if (!mounted || widget.handle.moved != null) return;
      setState(() => _throws++);
      _flight.forward(from: 0);
    });
  }

  void _outcomeChanged() {
    final moved = widget.handle.moved;
    if (moved == null || _finished || !mounted) return;
    _finished = true;
    _next?.cancel();
    final level = AppMotion.levelOf(context);
    if (level == MotionLevel.off) {
      widget.handle._release();
      _done();
      return;
    }
    if (moved || level == MotionLevel.fadeOnly) {
      // Arrived: what is left of the throw fades where it is.
      _flight.stop();
      _end.duration = fadeDuration;
    } else {
      // The other window did not open: the copy comes back to its place.
      _flight.stop();
      setState(() => _returning = true);
      _end.duration = returnDuration;
    }
    _end.forward(from: 0);
  }

  void _done() {
    widget.handle._release();
    widget.onDone();
  }

  @override
  void dispose() {
    _next?.cancel();
    widget.handle._outcome.removeListener(_outcomeChanged);
    // Taken down with its window: the tab must not stay dimmed.
    widget.handle._release();
    _flight.dispose();
    _ripple.dispose();
    _end.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final size = constraints.biggest;
      final density = AppDensity.of(context);
      final from =
          widget.from ??
          // The tab bar could not say where the tab is (a narrow window that
          // lists its tabs in a menu): leave from the middle of the bar.
          Rect.fromCenter(
            center: Offset(size.width / 2, 22),
            width: 180,
            height: 32,
          );
      final chip = Size(
        from.width.clamp(120.0, 196.0),
        from.height.clamp(26.0, 40.0),
      );
      final path = _ThrowPath.of(size, from.center, widget.toward, chip);
      final level = AppMotion.levelOf(context);
      final colors = Theme.of(context).colorScheme;
      final palette = context.palette;
      return AnimatedBuilder(
        animation: Listenable.merge([_flight, _ripple, _end]),
        builder: (context, _) {
          final end = _end.value;
          // The first throw is the tab itself leaving; the following ones
          // only say that it is still on its way.
          final strength = _throws == 0 ? 1.0 : .55;
          final _ChipPose pose;
          if (_returning) {
            pose = path.returning(MotionCurves.enter.transform(end));
          } else if (level == MotionLevel.full) {
            pose = path.at(_flight.value).faded(strength * (1 - end));
          } else {
            // Fade only, or nothing: the copy stays at the edge.
            final visible = level == MotionLevel.off
                ? 1.0
                : math.sin(_flight.value * math.pi);
            pose = path.resting().faded(.8 * visible * (1 - end));
          }
          return Stack(
            clipBehavior: Clip.hardEdge,
            children: [
              Positioned.fill(
                child: CustomPaint(
                  painter: _ThrowPainter(
                    path: path,
                    progress: level == MotionLevel.full && !_returning
                        ? _flight.value
                        : null,
                    ripple: level == MotionLevel.off || _returning
                        ? null
                        : _ripple.value,
                    // The ripple starts as the first copy reaches the edge.
                    rippleStrength:
                        (1 - end) *
                        (_throws > 0
                            ? 1
                            : ((_flight.value - .6) / .4).clamp(0.0, 1.0)),
                    strength: strength * (1 - end),
                    color: colors.primary,
                  ),
                ),
              ),
              if (pose.opacity > 0.01)
                Positioned(
                  left: pose.center.dx - chip.width / 2,
                  top: pose.center.dy - chip.height / 2,
                  width: chip.width,
                  height: chip.height,
                  child: Opacity(
                    opacity: pose.opacity.clamp(0.0, 1.0),
                    child: Transform.rotate(
                      angle: pose.angle,
                      child: Transform.scale(
                        scale: pose.scale,
                        child: Material(
                          key: const ValueKey('tab_throw_copy'),
                          elevation: 10,
                          color: palette.isDark
                              ? palette.surfaceSoft
                              : palette.surface,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(
                              density.radiusMd,
                            ),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            child: Row(
                              children: [
                                if (widget.icon case final icon?) ...[
                                  IconTheme.merge(
                                    data: IconThemeData(
                                      size: 16,
                                      color: colors.primary,
                                    ),
                                    child: icon,
                                  ),
                                  const SizedBox(width: 8),
                                ],
                                Expanded(
                                  child: Text(
                                    widget.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      );
    },
  );
}

@immutable
class _ChipPose {
  const _ChipPose(this.center, this.scale, this.angle, this.opacity);
  final Offset center;
  final double scale, angle, opacity;

  _ChipPose faded(double factor) =>
      _ChipPose(center, scale, angle, opacity * factor);
}

/// The way out: from the tab's place, in a shallow arc, over the edge of the
/// window nearest to where the tab was dropped.
@immutable
class _ThrowPath {
  const _ThrowPath._(this.start, this.control, this.exit, this.end, this.turn);

  /// [exit] is on the edge of the window; [end] far enough beyond it for
  /// the whole copy to be out of sight.
  final Offset start, control, exit, end;

  /// Which way the copy leans as it flies.
  final double turn;

  static _ThrowPath of(Size size, Offset start, Offset? toward, Size chip) {
    // From its menu the tab has no drop point: it leaves to the right.
    var direction = toward == null ? const Offset(1, .38) : toward - start;
    if (direction.distance < 1) direction = const Offset(1, .38);
    direction = direction / direction.distance;
    var reach = double.infinity;
    if (direction.dx > 0) {
      reach = math.min(reach, (size.width - start.dx) / direction.dx);
    } else if (direction.dx < 0) {
      reach = math.min(reach, -start.dx / direction.dx);
    }
    if (direction.dy > 0) {
      reach = math.min(reach, (size.height - start.dy) / direction.dy);
    } else if (direction.dy < 0) {
      reach = math.min(reach, -start.dy / direction.dy);
    }
    if (!reach.isFinite || reach < 0) reach = 0;
    final exit = start + direction * reach;
    final end = exit + direction * (chip.longestSide * .75);
    // A shallow arc, bulging upwards where there is room for one.
    final normal = Offset(direction.dy, -direction.dx);
    final up = normal.dy <= 0 ? normal : -normal;
    final control =
        Offset.lerp(start, end, .5)! + up * math.min(56, reach * .16);
    return _ThrowPath._(
      start,
      control,
      exit,
      end,
      direction.dx >= 0 ? 1 : -1,
    );
  }

  Offset point(double t) {
    final a = Offset.lerp(start, control, t)!;
    final b = Offset.lerp(control, end, t)!;
    return Offset.lerp(a, b, t)!;
  }

  /// How far along the way the copy is at [progress] of one throw: it is
  /// lifted out of the bar first and then leaves faster and faster.
  static double travel(double progress) => progress <= lift
      ? 0
      : Curves.easeInCubic.transform((progress - lift) / (1 - lift));

  static const lift = .16;

  _ChipPose at(double progress) {
    final lifted = Curves.easeOut.transform(
      (progress / lift).clamp(0.0, 1.0),
    );
    final t = travel(progress);
    return _ChipPose(
      point(t),
      lerpDouble(1 + .05 * lifted, .86, t)!,
      turn * .09 * t,
      // Gone as it crosses the edge.
      (1 - ((t - .72) / .28).clamp(0.0, 1.0)) * lifted.clamp(.6, 1.0),
    );
  }

  /// Without movement: waiting just inside the edge.
  _ChipPose resting() =>
      _ChipPose(Offset.lerp(start, exit, .82)!, .92, 0, 1);

  /// Back from the edge to the tab's place.
  _ChipPose returning(double t) => _ChipPose(
    point(1 - t),
    lerpDouble(.86, 1, t)!,
    turn * .09 * (1 - t),
    // In from beyond the edge, and gone as it lands on the tab itself.
    .9 * (t < .2 ? t / .2 : (t > .8 ? (1 - t) / .2 : 1.0)),
  );
}

class _ThrowPainter extends CustomPainter {
  const _ThrowPainter({
    required this.path,
    required this.progress,
    required this.ripple,
    required this.rippleStrength,
    required this.strength,
    required this.color,
  });
  final _ThrowPath path;
  final double? progress, ripple;
  final double rippleStrength, strength;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRect(Offset.zero & size);
    final progress = this.progress;
    if (progress != null && strength > 0) {
      // What the copy leaves behind: a streak that thins out towards where
      // it came from.
      final head = _ThrowPath.travel(progress);
      final tail = math.max(0.0, head - .34);
      const steps = 14;
      for (var i = 0; i < steps; i++) {
        final a = lerpDouble(tail, head, i / steps)!;
        final b = lerpDouble(tail, head, (i + 1) / steps)!;
        if (b <= a) continue;
        final weight = (i + 1) / steps;
        canvas.drawLine(
          path.point(a),
          path.point(b),
          Paint()
            ..color = color.withValues(alpha: .34 * weight * strength)
            ..strokeWidth = 1 + 5 * weight
            ..strokeCap = StrokeCap.round,
        );
      }
    }
    final ripple = this.ripple;
    if (ripple != null && rippleStrength > 0) {
      // Where the tab left: rings that widen and fade for as long as the
      // other window is starting.
      for (final shift in const [0.0, .5]) {
        final phase = (ripple + shift) % 1;
        canvas.drawCircle(
          path.exit,
          12 + 52 * Curves.easeOut.transform(phase),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2
            ..color = color.withValues(
              alpha: .42 * (1 - phase) * rippleStrength,
            ),
        );
      }
    }
  }

  @override
  bool shouldRepaint(_ThrowPainter old) =>
      old.progress != progress ||
      old.ripple != ripple ||
      old.rippleStrength != rippleStrength ||
      old.strength != strength ||
      old.color != color ||
      old.path != path;
}
