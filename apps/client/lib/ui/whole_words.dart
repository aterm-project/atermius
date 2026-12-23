import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// Keeps words whole. Text in [child] wraps between words as usual; only when
/// one word alone is wider than the room is the whole child scaled down until
/// that word fits, instead of being broken in the middle. Text that is meant
/// to be cut (one line, a line limit, an ellipsis) is left to be cut.
///
/// The child is laid out first and its paragraphs measured then: asking it for
/// intrinsic widths during layout leaves the semantics tree of an open menu
/// behind (a Flutter assertion).
class WholeWords extends SingleChildRenderObjectWidget {
  const WholeWords({super.key, required Widget super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderWholeWords();
}

class _RenderWholeWords extends RenderProxyBox {
  double _scale = 1;

  /// How much wider the widest broken word under [object] is than its line.
  static double _missing(RenderObject object) {
    var missing = 0.0;
    if (object is RenderParagraph) {
      if (object.softWrap &&
          object.maxLines == null &&
          object.overflow != TextOverflow.ellipsis &&
          !object.text.toPlainText().contains('\uFFFC')) {
        final painter = TextPainter(
          text: object.text,
          textDirection: object.textDirection,
          textScaler: object.textScaler,
          locale: object.locale,
          strutStyle: object.strutStyle,
        )..layout();
        missing = math.max(
          0,
          painter.minIntrinsicWidth - object.constraints.maxWidth,
        );
        painter.dispose();
      }
    } else {
      object.visitChildren(
        (child) => missing = math.max(missing, _missing(child)),
      );
    }
    return missing;
  }

  @override
  void performLayout() {
    final box = child!;
    _scale = 1;
    box.layout(constraints, parentUsesSize: true);
    final room = constraints.maxWidth;
    final missing = room.isFinite && room > 0 ? _missing(box) : 0.0;
    if (missing > .5) {
      final wide = room + missing;
      _scale = room / wide;
      box.layout(
        BoxConstraints(
          minWidth: wide,
          maxWidth: wide,
          minHeight: constraints.minHeight / _scale,
          maxHeight: constraints.maxHeight / _scale,
        ),
        parentUsesSize: true,
      );
    }
    size = constraints.constrain(box.size * _scale);
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    if (_scale != 1) transform.scaleByDouble(_scale, _scale, 1, 1);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_scale == 1) {
      layer = null;
      super.paint(context, offset);
      return;
    }
    layer = context.pushTransform(
      needsCompositing,
      offset,
      Matrix4.diagonal3Values(_scale, _scale, 1),
      super.paint,
      oldLayer: layer as TransformLayer?,
    );
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      result.addWithPaintTransform(
        transform: Matrix4.diagonal3Values(_scale, _scale, 1),
        position: position,
        hitTest: (result, position) =>
            child!.hitTest(result, position: position),
      );
}
