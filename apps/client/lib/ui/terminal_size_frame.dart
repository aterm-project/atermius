import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:xterm/xterm.dart';

import '../l10n/l10n.dart';
import '../terminal/terminal_size_follow.dart';
import 'surfaces.dart';

/// Lays out a terminal view for a session that may be shared.
///
/// Without [follow] the view sizes the session to itself, as always
/// (`autoResize`). With [follow] it keeps the session's grid exactly
/// ([TerminalSizeFollow.columns] × [TerminalSizeFollow.rows]) and scales the
/// whole grid down to fit, top-left aligned: every device shows the same lines
/// instead of reflowing them to its own width. Either way it reports the grid
/// this view can show ([onPreferredSize]), so that grid applies whenever this
/// tab decides the size, and it offers [onTakeSize] while the two differ.
class TerminalSizeFrame extends StatefulWidget {
  const TerminalSizeFrame({
    super.key,
    required this.follow,
    required this.textStyle,
    required this.padding,
    required this.builder,
    this.onPreferredSize,
    this.onTakeSize,
  });

  final TerminalSizeFollow? follow;

  /// The style [builder] gives its TerminalView (for the cell size).
  final TerminalStyle textStyle;

  /// The padding [builder] gives its TerminalView.
  final EdgeInsets padding;

  /// Builds the TerminalView with `autoResize: autoResize`.
  final Widget Function(BuildContext context, bool autoResize) builder;

  final void Function(int columns, int rows)? onPreferredSize;
  final VoidCallback? onTakeSize;

  @override
  State<TerminalSizeFrame> createState() => _TerminalSizeFrameState();
}

class _TerminalSizeFrameState extends State<TerminalSizeFrame> {
  (int, int)? _reported;
  (int, int)? _pending;

  void _report(int columns, int rows) {
    final size = (columns, rows);
    if (size == _reported) {
      // Back at the reported grid before a newer one went out.
      _pending = null;
      return;
    }
    if (size == _pending) return;
    _pending = size;
    // Reported after layout: the owner's callback may notify listeners.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _pending != size) return;
      _pending = null;
      _reported = size;
      widget.onPreferredSize?.call(columns, rows);
    });
  }

  @override
  Widget build(BuildContext context) {
    final follow = widget.follow;
    return LayoutBuilder(
      builder: (context, constraints) {
        final cell = measureTerminalCell(
          widget.textStyle,
          MediaQuery.textScalerOf(context),
        );
        final padding = widget.padding;
        int? fitColumns, fitRows;
        if (constraints.hasBoundedWidth &&
            constraints.hasBoundedHeight &&
            cell.width > 0 &&
            cell.height > 0) {
          // The grid this view would size the session to (xterm's
          // RenderTerminal: width over cell width, height less the safe-area
          // padding over cell height).
          fitColumns =
              ((constraints.maxWidth - padding.horizontal) / cell.width)
                  .floor();
          fitRows =
              ((constraints.maxHeight -
                          padding.vertical -
                          MediaQuery.paddingOf(context).vertical) /
                      cell.height)
                  .floor();
          if (fitColumns >= 1 && fitRows >= 1) _report(fitColumns, fitRows);
        }
        if (follow == null) return widget.builder(context, true);
        final natural = Size(
          follow.columns * cell.width + padding.horizontal,
          follow.rows * cell.height + padding.vertical,
        );
        // The view at the session's size; its safe-area padding (which
        // TerminalView would add inside) is kept outside the scaled grid.
        final view = SizedBox.fromSize(
          size: natural,
          child: MediaQuery.removePadding(
            context: context,
            removeLeft: true,
            removeTop: true,
            removeRight: true,
            removeBottom: true,
            child: widget.builder(context, false),
          ),
        );
        if (fitColumns == null || fitRows == null) return view;
        final insets = MediaQuery.paddingOf(context);
        final safe = constraints.maxHeight > insets.vertical
            ? insets
            : EdgeInsets.zero;
        final scale = math.min(
          1.0,
          math.min(
            constraints.maxWidth / natural.width,
            (constraints.maxHeight - safe.vertical) / natural.height,
          ),
        );
        final differs = fitColumns != follow.columns || fitRows != follow.rows;
        return Stack(
          children: [
            Positioned(
              left: 0,
              right: 0,
              top: safe.top,
              bottom: safe.bottom,
              child: ClipRect(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.topLeft,
                  child: view,
                ),
              ),
            ),
            if (differs)
              Positioned(
                left: 8,
                right: 8,
                bottom: 8 + safe.bottom,
                child: Align(
                  alignment: Alignment.bottomRight,
                  heightFactor: 1,
                  child: _SizeBadge(
                    follow: follow,
                    scaled: scale < 1,
                    onTake: follow.canTake ? widget.onTakeSize : null,
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _SizeBadge extends StatelessWidget {
  const _SizeBadge({
    required this.follow,
    required this.scaled,
    required this.onTake,
  });

  final TerminalSizeFollow follow;
  final bool scaled;
  final VoidCallback? onTake;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final size = '${follow.columns}×${follow.rows}';
    final label = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            scaled ? Icons.zoom_out_map : Icons.aspect_ratio,
            size: 14,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: 6),
          Text(size, style: theme.textTheme.labelSmall),
          if (onTake != null) ...[
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                l10n.terminalFitToThisWindow,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ],
      ),
    );
    return Tooltip(
      message: onTake != null
          ? l10n.terminalSizeSharedTakeHint(size)
          : l10n.terminalSizeSetByOtherDevice(size),
      child: GlassSurface(
        elevated: true,
        borderRadius: BorderRadius.circular(8),
        child: onTake == null
            ? Semantics(
                label: l10n.terminalSizeSetByOtherDevice(size),
                child: ExcludeSemantics(child: label),
              )
            : InkWell(
                key: const ValueKey('terminal-size-take'),
                borderRadius: BorderRadius.circular(8),
                onTap: onTake,
                child: Semantics(
                  button: true,
                  label: l10n.terminalFitToThisWindow,
                  // A finger needs a taller target than the text.
                  child: ExcludeSemantics(
                    child: switch (theme.platform) {
                      TargetPlatform.android || TargetPlatform.iOS => SizedBox(
                        height: 48,
                        child: label,
                      ),
                      _ => label,
                    },
                  ),
                ),
              ),
      ),
    );
  }
}
