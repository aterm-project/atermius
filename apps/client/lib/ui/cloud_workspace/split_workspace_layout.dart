import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../domain/workspace_layout.dart';
import '../terminal_tools_sidebar.dart';

class SplitWorkspaceLayoutPreview extends StatelessWidget {
  const SplitWorkspaceLayoutPreview({
    this.keyPrefix = 'workspace-split',
    required this.axis,
    required this.ratioBasisPoints,
    required this.firstPane,
    required this.secondPane,
    super.key,
  });

  final String keyPrefix;
  final WorkspaceSplitAxis axis;
  final int ratioBasisPoints;
  final Widget firstPane;
  final Widget secondPane;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final horizontal = axis == WorkspaceSplitAxis.horizontal;
      final extent = horizontal ? constraints.maxWidth : constraints.maxHeight;
      // Deeply nested layouts (up to maxWorkspacePanes panes) leave a split
      // only a few pixels: the gap shrinks with it instead of overflowing.
      var gap = horizontal ? 7.0 : 6.0;
      if (extent.isFinite) gap = math.min(gap, extent / 8);
      final dock = TerminalToolsInset.of(context);
      final firstExtent = (extent - gap) * ratioBasisPoints / 10000;
      final toolsLeft = constraints.maxWidth - dock;
      return Flex(
        key: ValueKey('$keyPrefix-flex-${axis.name}'),
        direction: horizontal ? Axis.horizontal : Axis.vertical,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            flex: ratioBasisPoints,
            child: TerminalToolsInset(
              right: horizontal
                  ? TerminalToolsInset.overlap(0, firstExtent, toolsLeft)
                  : dock,
              child: firstPane,
            ),
          ),
          SizedBox(width: horizontal ? gap : 0, height: horizontal ? 0 : gap),
          Expanded(
            flex: 10000 - ratioBasisPoints,
            child: TerminalToolsInset(
              right: horizontal
                  ? TerminalToolsInset.overlap(
                      firstExtent + gap,
                      extent,
                      toolsLeft,
                    )
                  : dock,
              child: secondPane,
            ),
          ),
        ],
      );
    },
  );
}
