import 'dart:async';

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../app_density.dart';
import '../app_motion.dart';
import '../app_theme.dart';
import '../page_kit.dart';
import '../workspace_widgets.dart';

/// Frames a page's empty state so it reads as the page's content area.
class WorkspacePageEmptyPanel extends StatelessWidget {
  const WorkspacePageEmptyPanel({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: workspaceBlockFill(context),
      borderRadius: BorderRadius.circular(workspaceBlockRadius(context)),
    ),
    child: child,
  );
}

/// [StatusChip] whose label wraps inside the chip instead of overflowing
/// when a phone row is narrower than the label (long Russian labels at
/// large text sizes); otherwise it looks the same.
class WrapStatusChip extends StatelessWidget {
  const WrapStatusChip({super.key, required this.label, required this.tone});

  final String label;
  final Color tone;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    decoration: BoxDecoration(
      color: tone.withValues(alpha: .12),
      borderRadius: BorderRadius.circular(999),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 6,
          height: 6,
          decoration: BoxDecoration(color: tone, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: tone,
            ),
          ),
        ),
      ],
    ),
  );
}

class WorkspacePageHeading extends StatelessWidget {
  const WorkspacePageHeading({super.key, required this.title, this.trailing});
  final String title;
  final Widget? trailing;
  @override
  Widget build(BuildContext context) =>
      PageHeader(title: title, actions: [?trailing]);
}

class WorkspaceEmptyState extends StatelessWidget {
  const WorkspaceEmptyState({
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
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: EdgeInsets.symmetric(
        horizontal: AppDensity.of(context).space7,
        vertical: AppDensity.of(context).isCompact ? 32 : 40,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: AppDensity.of(context).isCompact ? 44 : 48,
            height: AppDensity.of(context).isCompact ? 44 : 48,
            decoration: BoxDecoration(
              color: context.palette.fill,
              borderRadius: BorderRadius.circular(
                AppDensity.of(context).radiusLg,
              ),
            ),
            child: Icon(icon, color: context.palette.muted),
          ),
          const SizedBox(height: 14),
          Text(
            title,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleMedium
                ?.copyWith(fontWeight: FontWeight.w600),
          ),
          if (body != null) ...[
            const SizedBox(height: 7),
            ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: appDialogWidth(context, 470),
              ),
              child: Text(
                body!,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: context.palette.muted,
                  fontSize: 12,
                  height: 1.55,
                ),
              ),
            ),
          ],
          if (action != null) ...[const SizedBox(height: 16), action!],
        ],
      ),
    ),
  );
}

Future<bool?> confirmRecordDeletion(
  BuildContext context,
  String name, {
  String? description,
}) => showAppDialog<bool>(
  context: context,
  builder: (context) => AlertDialog(
    title: Text(context.l10n.deleteThisItem),
    content: Text(description ?? context.l10n.hostsDeleteConfirmBody(name)),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context, false),
        child: Text(context.l10n.cancel2),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, true),
        style: FilledButton.styleFrom(backgroundColor: context.palette.red),
        child: Text(context.l10n.delete2),
      ),
    ],
  ),
);
