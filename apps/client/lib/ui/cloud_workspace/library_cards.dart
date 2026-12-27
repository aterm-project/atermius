import 'package:flutter/material.dart';

import '../app_theme.dart';
import '../workspace_widgets.dart';

/// Lays the cards of a library page (snippets, saved workspaces) out in
/// equal columns: as many as fit [minCardWidth] (scaled with the text size),
/// at most [maxColumns]. The cards of a row are as tall as the tallest one,
/// so their actions line up.
class LibraryCardGrid extends StatelessWidget {
  const LibraryCardGrid({
    super.key,
    required this.itemCount,
    required this.minCardWidth,
    required this.maxColumns,
    required this.compactBelow,
    required this.itemBuilder,
  });

  final int itemCount;
  final double minCardWidth;
  final int maxColumns;

  /// Cards narrower than this (scaled with the text size) use their compact
  /// layout.
  final double compactBelow;
  final Widget Function(BuildContext context, int index, bool compact)
  itemBuilder;

  @override
  Widget build(BuildContext context) {
    final textScale = (MediaQuery.textScalerOf(context).scale(14) / 14).clamp(
      1.0,
      2.0,
    );
    return LayoutBuilder(
      builder: (context, box) {
        const gap = 12.0;
        final columns =
            ((box.maxWidth + gap) / (minCardWidth * textScale + gap))
                .floor()
                .clamp(1, maxColumns);
        final cardWidth = (box.maxWidth - gap * (columns - 1)) / columns;
        final compact = cardWidth < compactBelow * textScale;
        final rows = <Widget>[];
        for (var start = 0; start < itemCount; start += columns) {
          if (start > 0) rows.add(const SizedBox(height: gap));
          if (columns == 1) {
            rows.add(itemBuilder(context, start, compact));
            continue;
          }
          rows.add(
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < columns; i++) ...[
                    if (i > 0) const SizedBox(width: gap),
                    Expanded(
                      child: start + i < itemCount
                          ? itemBuilder(context, start + i, compact)
                          : const SizedBox.shrink(),
                    ),
                  ],
                ],
              ),
            ),
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: rows,
        );
      },
    );
  }
}

/// A small label on a library card: a property (shell, layout, a count), a
/// tag, or, with [tone], a state such as the active pane or missing Hosts.
class LibraryChip extends StatelessWidget {
  const LibraryChip({
    required this.label,
    this.icon,
    this.tone,
    this.monospace = false,
    super.key,
  });

  final String label;
  final IconData? icon;
  final Color? tone;
  final bool monospace;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final tone = this.tone;
    final color = tone ?? palette.muted;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: tone == null ? palette.fill : tone.withValues(alpha: .14),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: color),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                height: 1.3,
                fontWeight: tone == null ? FontWeight.w500 : FontWeight.w600,
                fontFamily: monospace ? 'monospace' : null,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The "nothing here yet" panel of the library pages (snippets, saved
/// workspaces): what is missing and how to add it.
class LibraryEmptyState extends StatelessWidget {
  const LibraryEmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.body,
    this.action,
  });

  final IconData icon;
  final String title;
  final String? body;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 36),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              color: palette.teal.withValues(alpha: .14),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, size: 24, color: palette.teal),
          ),
          const SizedBox(height: 14),
          Text(
            title,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: palette.text,
            ),
          ),
          if (body != null) ...[
            const SizedBox(height: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Text(
                body!,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.55,
                  color: palette.muted,
                ),
              ),
            ),
          ],
          if (action != null) ...[const SizedBox(height: 18), action!],
        ],
      ),
    );
    return Material(
      color: workspaceBlockFill(context),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(workspaceBlockRadius(context)),
      ),
      child: Center(child: content),
    );
  }
}
