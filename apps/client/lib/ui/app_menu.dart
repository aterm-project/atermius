import 'package:flutter/material.dart';

import 'app_density.dart';

double appMenuItemHeight(BuildContext context) =>
    AppDensity.of(context).menuItemHeight;

double appMenuIconSize(BuildContext context) =>
    AppDensity.of(context).menuIconSize;

/// Shared menu geometry without scaling text or shrinking touch hit targets.
PopupMenuItem<T> appMenuItem<T>(
  BuildContext context, {
  Key? key,
  T? value,
  bool enabled = true,
  VoidCallback? onTap,
  required Widget child,
}) => PopupMenuItem<T>(
  key: key,
  value: value,
  enabled: enabled,
  onTap: onTap,
  height: appMenuItemHeight(context),
  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
  child: child,
);

/// Checked items already contain a ListTile with vertical padding.
CheckedPopupMenuItem<T> appCheckedMenuItem<T>(
  BuildContext context, {
  Key? key,
  required T value,
  required bool checked,
  required Widget child,
}) => CheckedPopupMenuItem<T>(
  key: key,
  value: value,
  checked: checked,
  height: appMenuItemHeight(context),
  padding: const EdgeInsets.symmetric(horizontal: 10),
  child: child,
);

class AppMenuLabel extends StatelessWidget {
  const AppMenuLabel(
    this.icon,
    this.label, {
    this.subtitle,
    this.color,
    this.shortcut,
    super.key,
  });

  final IconData icon;
  final String label;
  final String? subtitle;
  final Color? color;
  final String? shortcut;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Icon(icon, size: appMenuIconSize(context), color: color),
      const SizedBox(width: 8),
      Flexible(
        fit: shortcut == null ? FlexFit.loose : FlexFit.tight,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, maxLines: 2, overflow: TextOverflow.ellipsis),
            if (subtitle != null)
              Text(
                subtitle!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: AppDensity.of(context).textSize(11),
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
          ],
        ),
      ),
      if (shortcut != null) ...[
        const SizedBox(width: 24),
        Text(
          shortcut!,
          style: TextStyle(
            fontSize: AppDensity.of(context).textSize(12),
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    ],
  );
}
