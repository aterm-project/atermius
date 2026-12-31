import 'package:flutter/gestures.dart';

/// How far a pressed mouse travels before a tab or the window follows it.
///
/// Flutter starts mouse drags after 1 to 2 px. A hand that moves a little
/// during a click then pulls the tab out of the strip or starts a native window
/// move, and the click itself is lost. Desktop systems wait for about 4 px.
const double mouseDragStart = 6;

/// [computeHitSlop] with [mouseDragStart] for a mouse. Fingers, pens and
/// trackpads keep their own distance.
double dragStartSlop(PointerDeviceKind kind, DeviceGestureSettings? settings) =>
    kind == PointerDeviceKind.mouse
    ? mouseDragStart
    : computeHitSlop(kind, settings);

/// An [ImmediateMultiDragGestureRecognizer] that waits for [dragStartSlop].
class SteadyMultiDragGestureRecognizer
    extends ImmediateMultiDragGestureRecognizer {
  SteadyMultiDragGestureRecognizer({super.allowedButtonsFilter});

  @override
  MultiDragPointerState createNewPointerState(PointerDownEvent event) =>
      _SteadyPointerState(event.position, event.kind, gestureSettings);
}

class _SteadyPointerState extends MultiDragPointerState {
  _SteadyPointerState(super.initialPosition, super.kind, super.gestureSettings);

  @override
  void checkForResolutionAfterMove() {
    if (pendingDelta!.distance > dragStartSlop(kind, gestureSettings)) {
      resolve(GestureDisposition.accepted);
    }
  }

  @override
  void accepted(GestureMultiDragStartCallback starter) =>
      starter(initialPosition);
}

/// A [PanGestureRecognizer] that waits for [mouseDragStart].
class SteadyPanGestureRecognizer extends PanGestureRecognizer {
  SteadyPanGestureRecognizer({super.debugOwner});

  @override
  bool hasSufficientGlobalDistanceToAccept(
    PointerDeviceKind pointerDeviceKind,
    double? deviceTouchSlop,
  ) => pointerDeviceKind == PointerDeviceKind.mouse
      ? globalDistanceMoved.abs() > mouseDragStart
      : super.hasSufficientGlobalDistanceToAccept(
          pointerDeviceKind,
          deviceTouchSlop,
        );
}
