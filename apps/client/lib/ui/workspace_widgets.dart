import 'package:flutter/material.dart';

import 'app_density.dart';
import 'app_notice.dart';
import 'app_theme.dart';
import 'surfaces.dart';

/// Radius of a block on a workspace page: the block radius on the canvas, or
/// the concentric radius inside an enclosing block (see surfaces.dart).
double workspaceBlockRadius(BuildContext context) => SurfaceScope.concentric(
  context,
  fallback: AppDensity.of(context).radiusLg,
  floor: AppDensity.of(context).radiusMd,
);

/// Fill of a block at this depth: one level above whatever encloses it.
Color workspaceBlockFill(BuildContext context) =>
    context.palette.blockFill(SurfaceScope.depthOf(context) + 1);

class WorkspacePill extends StatelessWidget {
  const WorkspacePill({super.key, required this.label});
  final String label;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
    decoration: BoxDecoration(
      color: context.palette.lime.withValues(alpha: .1),
      borderRadius: BorderRadius.circular(999),
    ),
    child: Text(
      label,
      style: TextStyle(
        fontSize: 8,
        color: context.palette.lime,
        fontWeight: FontWeight.w700,
        letterSpacing: .6,
      ),
    ),
  );
}

void showWorkspaceNotice(
  BuildContext context,
  String text, {
  bool error = false,
}) {
  AppNotices.of(context)
      .show(text, tone: error ? AppNoticeTone.error : AppNoticeTone.plain);
}
