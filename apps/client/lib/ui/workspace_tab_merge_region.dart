import 'package:flutter/material.dart';

import '../platform/window_geometry.dart';
import '../platform/window_tab_merge.dart';

/// The tab strip is the only destination for a tab returning from a native
/// window. Its insertion marker follows the same order as the visible tabs.
class WorkspaceTabMergeRegion extends StatefulWidget {
  const WorkspaceTabMergeRegion({
    super.key,
    required this.owner,
    required this.tabs,
    required this.onReorder,
    required this.builder,
  });
  final Object? owner;
  final List<String> tabs;
  final void Function(String, String?)? onReorder;
  final LayoutWidgetBuilder builder;

  @override
  State<WorkspaceTabMergeRegion> createState() =>
      _WorkspaceTabMergeRegionState();
}

class _WorkspaceTabMergeRegionState extends State<WorkspaceTabMergeRegion> {
  final _anchors = <String, BuildContext>{};
  VoidCallback? _unregister;
  double? _marker;
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    _register();
  }

  @override
  void didUpdateWidget(WorkspaceTabMergeRegion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.owner, widget.owner)) {
      _unregister?.call();
      _register();
    }
  }

  void _register() {
    final owner = widget.owner;
    _unregister = owner == null
        ? null
        : WindowTabMergeTarget.register(
            owner,
            WindowTabMergeTarget(
              hitTest: _hitTest,
              clear: _clear,
              prepareInsertion: _prepareInsertion,
            ),
          );
  }

  void _clear() {
    if (!_disposed && mounted && _marker != null) {
      setState(() => _marker = null);
    }
  }

  Future<VoidCallback?> _hitTest(String tabId, Offset screenPoint) async {
    final insert = await _prepareInsertion(screenPoint);
    return insert == null ? null : () => insert(tabId);
  }

  Future<WindowTabInsertion?> _prepareInsertion(Offset screenPoint) async {
    final physical = await WindowGeometry.instance.viewPositionForTabDrop(
      screenPoint,
    );
    if (!mounted || _disposed || physical == null || widget.onReorder == null) {
      _clear();
      return null;
    }
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) {
      return null;
    }
    final position = box.globalToLocal(
      physical / View.of(context).devicePixelRatio,
    );
    if (!(Offset.zero & box.size).contains(position)) {
      _clear();
      return null;
    }
    String? before;
    var marker = 4.0;
    for (final id in widget.tabs) {
      final anchor = _anchors[id]?.findRenderObject();
      if (anchor is! RenderBox || !anchor.attached || !anchor.hasSize) continue;
      final left = box.globalToLocal(anchor.localToGlobal(Offset.zero)).dx;
      if (position.dx < left + anchor.size.width / 2) {
        before = id;
        marker = left;
        break;
      }
      marker = left + anchor.size.width;
    }
    setState(
      () => _marker = marker.clamp(
        0.0,
        (box.size.width - 2).clamp(0.0, double.infinity),
      ),
    );
    return (tabId) {
      if (!mounted || _disposed) return;
      _clear();
      // Restoration first rebuilds the tab list and registers the returning
      // id in WorkspaceTabOrder. Moving it before that rebuild is ignored.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _disposed) return;
        widget.onReorder?.call(
          tabId,
          widget.tabs.contains(before) ? before : null,
        );
      });
      WidgetsBinding.instance.scheduleFrame();
    };
  }

  @override
  void dispose() {
    _disposed = true;
    _unregister?.call();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _MergeScope(
    state: this,
    child: Stack(
      children: [
        LayoutBuilder(builder: widget.builder),
        if (_marker case final marker?)
          Positioned(
            left: marker,
            top: 5,
            bottom: 5,
            width: 2,
            child: IgnorePointer(
              child: ColoredBox(
                key: const ValueKey('workspace-tab-merge-marker'),
                color: Theme.of(context).colorScheme.primary,
              ),
            ),
          ),
      ],
    ),
  );
}

class _MergeScope extends InheritedWidget {
  const _MergeScope({required this.state, required super.child});
  final _WorkspaceTabMergeRegionState state;
  @override
  bool updateShouldNotify(_MergeScope oldWidget) => oldWidget.state != state;
}

class WorkspaceTabMergeAnchor extends StatefulWidget {
  const WorkspaceTabMergeAnchor({
    super.key,
    required this.id,
    required this.child,
  });
  final String id;
  final Widget child;
  @override
  State<WorkspaceTabMergeAnchor> createState() =>
      _WorkspaceTabMergeAnchorState();
}

class _WorkspaceTabMergeAnchorState extends State<WorkspaceTabMergeAnchor> {
  _WorkspaceTabMergeRegionState? _region;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _unregister(widget.id);
    _region = context.dependOnInheritedWidgetOfExactType<_MergeScope>()?.state;
    _region?._anchors[widget.id] = context;
  }

  @override
  void didUpdateWidget(WorkspaceTabMergeAnchor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id != widget.id) {
      _unregister(oldWidget.id);
      _region?._anchors[widget.id] = context;
    }
  }

  void _unregister(String id) {
    if (identical(_region?._anchors[id], context)) _region?._anchors.remove(id);
  }

  @override
  void dispose() {
    _unregister(widget.id);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
