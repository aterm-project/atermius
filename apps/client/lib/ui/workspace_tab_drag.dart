import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import 'mouse_drag_start.dart';

@immutable
class WorkspaceTabDragData {
  const WorkspaceTabDragData({
    required this.tabId,
    required this.scope,
    this.fromPaneHandle = false,
  });
  final String tabId;
  final String scope;

  /// A group tab also carries one member's ID. Only its pane handle can
  /// pull that member out of the split by dropping it on the strip.
  final bool fromPaneHandle;
}

/// Shared by desktop tabs and white pane handles. Only a mouse release
/// outside this view can transfer a session to another native window.
/// Both window callbacks take physical pixels relative to this view.
class WorkspaceTabDraggable extends StatefulWidget {
  const WorkspaceTabDraggable({
    super.key,
    required this.data,
    required this.feedback,
    this.childWhenDragging,
    this.onDragStarted,
    this.onDragFinished,
    required this.child,
    this.onDropOutside,
    this.onDragPosition,
  });

  final WorkspaceTabDragData data;
  final Widget feedback, child;
  final Widget? childWhenDragging;
  final VoidCallback? onDragStarted, onDragFinished;
  final ValueChanged<Offset>? onDropOutside;
  final ValueChanged<Offset?>? onDragPosition;

  @override
  State<WorkspaceTabDraggable> createState() => _WorkspaceTabDraggableState();
}

class _WorkspaceTabDraggableState extends State<WorkspaceTabDraggable> {
  PointerUpEvent? _release;

  @override
  Widget build(BuildContext context) => Listener(
    // Hit-test listeners see the up event before Flutter ends the drag. An OS
    // pointer cancellation also ends a Draggable, but has no release.
    onPointerDown: (_) => _release = null,
    onPointerUp: (event) => _release = event,
    onPointerCancel: (_) => _release = null,
    child: _TabDraggable(
      data: widget.data,
      feedback: widget.feedback,
      maxSimultaneousDrags: 1,
      allowedButtonsFilter: (buttons) => buttons == kPrimaryMouseButton,
      dragAnchorStrategy: pointerDragAnchorStrategy,
      onDragStarted: widget.onDragStarted,
      // Unlike onDragEnd these run even when the source was removed mid-drag.
      onDragCompleted: widget.onDragFinished,
      onDraggableCanceled: (_, _) => widget.onDragFinished?.call(),
      onDragUpdate: (details) {
        if (widget.onDragPosition == null) return;
        final view = View.of(context);
        final position = details.globalPosition * view.devicePixelRatio;
        widget.onDragPosition?.call(
          (Offset.zero & view.physicalSize).contains(position)
              ? null
              : position,
        );
      },
      onDragEnd: (details) {
        final release = _release;
        _release = null;
        if (details.wasAccepted ||
            release == null ||
            release.kind != PointerDeviceKind.mouse) {
          widget.onDragPosition?.call(null);
          return;
        }
        final view = View.of(context);
        final position = release.position * view.devicePixelRatio;
        if (!(Offset.zero & view.physicalSize).contains(position)) {
          widget.onDropOutside?.call(position);
        } else {
          widget.onDragPosition?.call(null);
        }
      },
      childWhenDragging: widget.childWhenDragging,
      child: widget.child,
    ),
  );
}

class _TabDraggable extends Draggable<WorkspaceTabDragData> {
  const _TabDraggable({
    required super.data,
    required super.feedback,
    required super.child,
    super.childWhenDragging,
    super.maxSimultaneousDrags,
    super.allowedButtonsFilter,
    super.dragAnchorStrategy,
    super.onDragStarted,
    super.onDragCompleted,
    super.onDraggableCanceled,
    super.onDragUpdate,
    super.onDragEnd,
  });

  @override
  MultiDragGestureRecognizer createRecognizer(
    GestureMultiDragStartCallback onStart,
  ) =>
      SteadyMultiDragGestureRecognizer(
          allowedButtonsFilter: allowedButtonsFilter,
        )
        ..onStart = onStart;
}
