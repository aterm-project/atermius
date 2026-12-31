import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'app_motion.dart';

/// Cell geometry of a Home host list: where the card with an index lies.
@immutable
class HostCellLayout {
  /// Cards of [cell] size (the spacing after a card included) in [columns].
  const HostCellLayout.grid({
    required this.columns,
    required Size this.cell,
    required double viewportHeight,
  }) : far = viewportHeight,
       nudge = MotionDistances.sheet,
       fades = true;

  /// A plain column of equally high rows. All of them are built, on screen or
  /// not: they only move, an opacity layer for each would be too much.
  const HostCellLayout.rows()
    : columns = 1,
      cell = null,
      far = 12,
      nudge = 1,
      fades = false;

  final int columns;

  /// Null measures in rows: the height comes from the row itself.
  final Size? cell;

  /// A card whose old place is further away than this comes in over [nudge]
  /// instead of crossing the whole list.
  final double far, nudge;
  final bool fades;

  Offset _between(int from, int to) {
    final size = cell ?? const Size(1, 1);
    return Offset(
      ((from % columns) - (to % columns)) * size.width,
      ((from ~/ columns) - (to ~/ columns)) * size.height,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is HostCellLayout &&
      other.columns == columns &&
      other.cell == cell &&
      other.far == far;

  @override
  int get hashCode => Object.hash(columns, cell, far);
}

/// Follows the order of one Home host list, so that its cards
/// ([HostCardMotion]) glide to a new place instead of jumping there.
class HostListMotion {
  Object? _scope;
  HostCellLayout? _layout;
  Map<String, int> _index = const {};
  Map<String, int> _previous = const {};
  int _change = 0;

  /// The list changed in this frame. A card built in a later frame (scrolled
  /// into view) is already where it belongs.
  bool _fresh = false;

  /// Call while the list is built, before its cards are, with the place of
  /// every card. Only a new order of the same list moves: another [scope]
  /// (search text, Vault filter), a resized grid and the first cards to
  /// arrive are shown in place at once.
  void arrange(Object scope, Map<String, int> index, HostCellLayout layout) {
    final same = scope == _scope && layout == _layout && _index.isNotEmpty;
    if (same && mapEquals(index, _index)) return;
    // Laid out twice in one frame: the places on screen are still the first.
    _previous = !same
        ? const {}
        : _fresh
        ? _previous
        : _index;
    _scope = scope;
    _layout = layout;
    _index = index;
    _change++;
    if (_fresh) return;
    _fresh = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _fresh = false;
      _previous = const {};
    });
  }
}

/// One card of a list that [HostListMotion] follows. Layout and the element of
/// [child] stay those of the final place. A click goes to the card that is
/// seen under the pointer, also on its way: nothing around this widget may
/// check the bounds of the final place, so a lazy list turns its own
/// `addRepaintBoundaries` and `addSemanticIndexes` off and gives [index].
class HostCardMotion extends StatefulWidget {
  const HostCardMotion({
    super.key,
    required this.list,
    required this.id,
    this.index,
    required this.child,
  });

  final HostListMotion list;

  /// The card's key in the index given to [HostListMotion.arrange].
  final String id;

  /// Place of the card in a lazy list, null in a plain column.
  final int? index;
  final Widget child;

  @override
  State<HostCardMotion> createState() => _HostCardMotionState();
}

class _HostCardMotionState extends State<HostCardMotion>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  int _seen = -1;
  Offset _from = Offset.zero;
  bool _fading = false;

  /// What is left of the way, 1 → 0.
  double get _left {
    final controller = _controller;
    return controller == null
        ? 0
        : 1 - MotionCurves.enter.transform(controller.value);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _follow();
  }

  @override
  void didUpdateWidget(HostCardMotion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.list, widget.list)) _seen = -1;
    _follow();
  }

  void _follow() {
    final list = widget.list;
    if (_seen == list._change) return;
    _seen = list._change;
    final level = AppMotion.levelOf(context);
    final layout = list._layout;
    final now = list._index[widget.id];
    if (!list._fresh ||
        list._previous.isEmpty ||
        layout == null ||
        now == null ||
        level == MotionLevel.off ||
        !TickerMode.valuesOf(context).enabled) {
      return _rest();
    }
    final before = list._previous[widget.id];
    // From where the card is painted now, also in the middle of a glide.
    var from = before == null
        ? Offset.zero
        : layout._between(before, now) + _from * _left;
    var fade = before == null;
    if (from.dy.abs() > layout.far) {
      from = Offset(0, from.dy.sign * layout.nudge);
      fade = true;
    }
    if (!layout.fades) fade = false;
    if (level == MotionLevel.fadeOnly) from = Offset.zero;
    if (from == Offset.zero && !fade) return _rest();
    _from = from;
    _fading = fade;
    (_controller ??= AnimationController(
      vsync: this,
      duration: MotionDurations.sheet,
    )).forward(from: 0);
  }

  void _rest() {
    _from = Offset.zero;
    _fading = false;
    _controller?.value = 1;
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final rows = widget.list._layout?.cell == null;
    final index = widget.index;
    return AnimatedBuilder(
      animation: _controller ?? kAlwaysCompleteAnimation,
      child: index == null
          ? widget.child
          : IndexedSemantics(
              index: index,
              child: RepaintBoundary(child: widget.child),
            ),
      builder: (context, child) {
        final left = _left;
        final offset = _from * left;
        // The translation is outside: unlike other boxes it leaves the hit
        // test to where the card is painted.
        final card = Opacity(
          opacity: _fading ? 1 - left : 1,
          alwaysIncludeSemantics: true,
          child: child,
        );
        return rows
            ? FractionalTranslation(translation: offset, child: card)
            : Transform.translate(offset: offset, child: card);
      },
    );
  }
}
