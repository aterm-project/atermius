import 'package:flutter/material.dart';

import '../app_density.dart';
import '../app_theme.dart';
import '../surfaces.dart';

/// Keep the workspace visible outside the dialog and the wallpaper out of
/// the reading area. Only the body scrolls, so Close is always within reach.
class OrganizationDialog extends StatelessWidget {
  const OrganizationDialog({
    required this.title,
    required this.icon,
    required this.body,
    this.actions = const [],
    super.key,
  });

  final String title;
  final IconData icon;
  final Widget body;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final density = AppDensity.of(context);
    final theme = Theme.of(context);
    final base = palette.isDark ? palette.surface : palette.background;
    final panel = palette.isDark ? palette.surfaceRaised : palette.surface;
    final size = MediaQuery.sizeOf(context);
    final inset = size.shortestSide < 600 ? 12.0 : 28.0;
    return Theme(
      data: theme.copyWith(
        cardTheme: theme.cardTheme.copyWith(color: panel),
        listTileTheme: theme.listTileTheme.copyWith(
          subtitleTextStyle: theme.textTheme.bodySmall?.copyWith(
            color: palette.muted,
          ),
          iconColor: palette.muted,
        ),
      ),
      child: Dialog(
        key: const ValueKey('organization-dialog'),
        insetPadding: EdgeInsets.all(inset),
        backgroundColor: base,
        surfaceTintColor: Colors.transparent,
        clipBehavior: Clip.antiAlias,
        shape: appBlockShape(context, density.radiusDialog),
        constraints: const BoxConstraints(maxWidth: 840, maxHeight: 760),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Material(
              color: panel,
              child: Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 8, 8),
                child: Row(
                  children: [
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: palette.accent,
                        borderRadius: BorderRadius.circular(density.radiusMd),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(8),
                        child: Icon(icon, size: 20, color: palette.onAccent),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Semantics(
                        namesRoute: true,
                        header: true,
                        child: Tooltip(
                          message: title,
                          excludeFromSemantics: true,
                          child: Text(
                            title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleMedium?.copyWith(
                              color: palette.text,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                    ...actions,
                    const CloseButton(key: ValueKey('organization-close')),
                  ],
                ),
              ),
            ),
            Flexible(child: body),
          ],
        ),
      ),
    );
  }
}

/// A solid block that keeps its heading and actions together at narrow widths.
class OrganizationSection extends StatelessWidget {
  const OrganizationSection({
    required this.title,
    required this.icon,
    required this.children,
    this.tone,
    this.trailing,
    super.key,
  });

  final String title;
  final IconData icon;
  final List<Widget> children;
  final Color? tone;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final density = AppDensity.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: palette.isDark ? palette.surfaceRaised : palette.surface,
        shape: appBlockShape(context, density.radiusLg),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 10,
                runSpacing: 6,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(icon, size: 19, color: tone ?? palette.accentText),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          title,
                          style: Theme.of(context).textTheme.titleSmall
                              ?.copyWith(
                                color: palette.text,
                                fontWeight: FontWeight.w600,
                              ),
                        ),
                      ),
                    ],
                  ),
                  ?trailing,
                ],
              ),
              const SizedBox(height: 6),
              ...children,
            ],
          ),
        ),
      ),
    );
  }
}
