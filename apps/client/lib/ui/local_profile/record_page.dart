import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../app_density.dart';
import '../app_theme.dart';

enum LocalRecordKind { group, snippet }

class LocalRecordPage extends StatelessWidget {
  const LocalRecordPage({
    super.key,
    required this.kind,
    required this.busy,
    required this.error,
    required this.onAdd,
    required this.onRetry,
    required this.onLock,
    required this.child,
  });

  final LocalRecordKind kind;
  final bool busy;
  final String? error;
  final VoidCallback onAdd;
  final VoidCallback onRetry;
  final VoidCallback onLock;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final isSnippet = kind == LocalRecordKind.snippet;
    final prefix = 'local_${kind.name}';
    return localPageScrollWhenShort(
      Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
            child: SizedBox(
              width: double.infinity,
              // The button drops below the title when both do not fit on a line.
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 12,
                runSpacing: 8,
                children: [
                  Text(
                    isSnippet ? context.l10n.snippets : context.l10n.groups,
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                  FilledButton.icon(
                    key: ValueKey('${prefix}_add'),
                    onPressed: busy ? null : onAdd,
                    icon: const Icon(Icons.add),
                    label: Text(
                      isSnippet
                          ? context.l10n.addSnippet
                          : context.l10n.addGroup,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (isSnippet)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  context.l10n.localModeOnlyManagesEncryptedSnippets,
                  key: const ValueKey('local_snippet_execution_notice'),
                ),
              ),
            ),
          if (busy) const LinearProgressIndicator(),
          if (error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
              child: Semantics(
                liveRegion: true,
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        error!,
                        key: ValueKey('${prefix}_list_error'),
                        style: TextStyle(color: context.palette.orange),
                      ),
                    ),
                    TextButton.icon(
                      key: ValueKey('${prefix}_list_retry'),
                      onPressed: busy ? null : onRetry,
                      icon: const Icon(Icons.refresh),
                      label: Text(context.l10n.retryRefresh),
                    ),
                  ],
                ),
              ),
            ),
          Expanded(child: error == null ? child : const SizedBox.shrink()),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
            child: OutlinedButton.icon(
              key: const ValueKey('local_profile_lock_button'),
              onPressed: busy ? null : onLock,
              icon: const Icon(Icons.lock_outline),
              label: Text(context.l10n.lockAndReturnToProfiles),
            ),
          ),
        ],
      ),
    );
  }
}

/// [page] fills the height it is given, or scrolls when a phone keyboard or a
/// very short window leaves less than its header and buttons need.
Widget localPageScrollWhenShort(Widget page) => LayoutBuilder(
  builder: (context, constraints) {
    final needed = MediaQuery.textScalerOf(context).scale(420);
    return SingleChildScrollView(
      physics: constraints.maxHeight < needed
          ? null
          : const NeverScrollableScrollPhysics(),
      child: SizedBox(
        height: math.max(constraints.maxHeight, needed),
        child: page,
      ),
    );
  },
);

class LocalEmptyState extends StatelessWidget {
  const LocalEmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.description,
    this.action,
  });

  final IconData icon;
  final String title;
  final String? description;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      child: Padding(
        padding: AppDensity.of(context).pagePadding,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: AppDensity.of(context).isCompact ? 32 : 36,
              color: context.palette.muted,
            ),
            const SizedBox(height: 12),
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            if (description case final description?) ...[
              const SizedBox(height: 6),
              Text(
                description,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium
                    ?.copyWith(color: context.palette.muted),
              ),
            ],
            if (action case final action?) ...[
              const SizedBox(height: 16),
              action,
            ],
          ],
        ),
      ),
    ),
  );
}
