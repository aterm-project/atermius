import 'package:flutter/material.dart';

import 'app_density.dart';
import 'app_motion.dart';
import 'app_theme.dart';
import 'surfaces.dart';
import 'whole_words.dart';

/// Group related actions into equally sized columns. Keep the entire group
/// together when there is room and stack on narrow screens with large type.
class SettingsActions extends StatelessWidget {
  const SettingsActions({required this.children, super.key});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    if (children.isEmpty) return const SizedBox.shrink();
    if (children.length == 1) {
      return Align(
        alignment: AlignmentDirectional.centerStart,
        child: children.single,
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
        const gap = 8.0;
        final columns =
            (constraints.maxWidth + gap >=
                children.length * (132 * scale + gap))
            ? children.length
            : 1;
        return Align(
          alignment: AlignmentDirectional.centerStart,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: columns == 1
                  ? double.infinity
                  : columns * 208.0 + (columns - 1) * gap,
            ),
            child: columns == 1
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final (index, child) in children.indexed) ...[
                        if (index > 0) const SizedBox(height: gap),
                        child,
                      ],
                    ],
                  )
                : IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final (index, child) in children.indexed) ...[
                          if (index > 0) const SizedBox(width: gap),
                          Expanded(child: child),
                        ],
                      ],
                    ),
                  ),
          ),
        );
      },
    );
  }
}

/// Opens another destination. A chevron stays on the trailing edge even
/// when a translated label wraps. External destinations use a link arrow.
class SettingsLink extends StatelessWidget {
  const SettingsLink({
    required this.label,
    required this.icon,
    required this.onTap,
    this.external = false,
    this.expanded,
    super.key,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onTap;
  final bool external;
  final bool? expanded;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Semantics(
      link: external,
      expanded: expanded,
      child: ListTile(
        enabled: onTap != null,
        onTap: onTap,
        minTileHeight: 48,
        minLeadingWidth: 20,
        horizontalTitleGap: 12,
        contentPadding: const EdgeInsets.symmetric(horizontal: 4),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        leading: Icon(icon, size: 20),
        title: Text(
          label,
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
        ),
        trailing: Icon(
          external
              ? Icons.arrow_outward_rounded
              : switch (expanded) {
                  null => Icons.chevron_right_rounded,
                  true => Icons.expand_less_rounded,
                  false => Icons.expand_more_rounded,
                },
          color: onTap == null ? null : palette.muted,
          size: 20,
        ),
      ),
    );
  }
}

/// A sliding segmented control on the app's surfaces: one filled track, the
/// chosen segment an accent block that slides to the next choice. No lines
/// between segments, corners concentric with the track, and labels may wrap
/// to a second line where a phone leaves a segment little room.
class SettingsSegments<T extends Object> extends StatelessWidget {
  const SettingsSegments({
    required this.value,
    required this.options,
    required this.onChanged,
    this.enabled = true,
    super.key,
  });

  /// The chosen option; null shows none.
  final T? value;
  final List<({T value, Key key, String label, IconData? icon})> options;
  final ValueChanged<T> onChanged;
  final bool enabled;

  /// Space between the track's edge and the block inside it.
  static const _inset = 3.0;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final density = AppDensity.of(context);
    final style = Theme.of(context).textTheme.labelLarge;
    final radius = density.radiusMd;
    final blockRadius = BorderRadius.circular(concentricRadius(radius, _inset));
    final chosen = options.indexWhere((option) => option.value == value);
    return LayoutBuilder(
      builder: (context, constraints) {
        // An icon only where the label still fits beside it.
        final icons = constraints.maxWidth / options.length >= 112;
        return DecoratedBox(
          decoration: BoxDecoration(
            color: palette.fill,
            borderRadius: BorderRadius.circular(radius),
          ),
          child: Padding(
            padding: const EdgeInsets.all(_inset),
            child: Stack(
              fit: StackFit.passthrough,
              children: [
                if (chosen >= 0)
                  Positioned.fill(
                    child: AnimatedAlign(
                      duration: AppMotion.duration(
                        context,
                        MotionDurations.standard,
                      ),
                      curve: MotionCurves.move,
                      alignment: AlignmentDirectional(
                        options.length < 2
                            ? 0
                            : 2 * chosen / (options.length - 1) - 1,
                        0,
                      ),
                      child: FractionallySizedBox(
                        widthFactor: 1 / options.length,
                        heightFactor: 1,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: enabled
                                ? palette.accentContainer
                                : palette.fill,
                            borderRadius: blockRadius,
                          ),
                        ),
                      ),
                    ),
                  ),
                IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final option in options)
                        Expanded(
                          child: _segment(
                            option,
                            style,
                            radius: blockRadius,
                            minHeight: density.isCompact
                                ? density.controlHeight - 2 * _inset
                                : 48,
                            icons: icons,
                            color: !enabled
                                ? palette.muted.withValues(alpha: .5)
                                : option.value == value
                                ? palette.onAccentContainer
                                : palette.text,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _segment(
    ({T value, Key key, String label, IconData? icon}) option,
    TextStyle? style, {
    required BorderRadius radius,
    required double minHeight,
    required bool icons,
    required Color color,
  }) {
    final selected = option.value == value;
    return Semantics(
      key: option.key,
      button: true,
      enabled: enabled,
      selected: selected,
      inMutuallyExclusiveGroup: true,
      child: InkWell(
        borderRadius: radius,
        onTap: enabled
            ? () {
                if (!selected) onChanged(option.value);
              }
            : null,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: minHeight),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (icons)
                  if (option.icon case final icon?) ...[
                    Icon(icon, size: 16, color: color),
                    const SizedBox(width: 6),
                  ],
                Flexible(
                  child: WholeWords(
                    child: Text(
                      option.label,
                      textAlign: TextAlign.center,
                      style: style?.copyWith(
                        color: color,
                        height: 1.2,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
