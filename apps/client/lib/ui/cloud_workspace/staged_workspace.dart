import 'package:flutter/material.dart';

import '../../app_controller.dart';
import '../../domain/workspace_layout.dart';
import '../../l10n/l10n.dart';
import '../app_density.dart';
import '../app_theme.dart';
import '../surfaces.dart';
import '../workspace_widgets.dart';
import 'split_workspace_layout.dart';

/// A staged saved layout with nothing connected yet is what the session
/// area shows: its preview, with one connect button per pane.
class StagedWorkspacePreview extends StatelessWidget {
  const StagedWorkspacePreview({
    super.key,
    required this.app,
    required this.workspace,
    this.errorMessage,
  });

  final AppController app;
  final WorkspaceRecord workspace;
  final String? errorMessage;

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (errorMessage != null) ...[
              Text(
                errorMessage!,
                textAlign: TextAlign.center,
                style: TextStyle(color: context.palette.red, height: 1.45),
              ),
              const SizedBox(height: 12),
            ],
            AppBlock(
              clip: true,
              child: _StagedWorkspaceLayout(app: app, workspace: workspace),
            ),
          ],
        ),
      ),
    ),
  );
}

/// A staged saved layout while a session fills the area: its name, one
/// connect button per pane ([showPanes]) and the way out of the preview, in
/// one row above the sessions. With nothing connected yet the area shows
/// [StagedWorkspacePreview] instead, so the two never appear together.
class StagedWorkspaceBar extends StatelessWidget {
  const StagedWorkspaceBar({
    super.key,
    required this.app,
    required this.workspace,
    required this.showPanes,
  });

  static const double height = 40;

  final AppController app;
  final WorkspaceRecord workspace;
  final bool showPanes;

  @override
  Widget build(BuildContext context) => Container(
    key: const ValueKey('workspace-staged-bar'),
    height: height,
    padding: const EdgeInsets.only(left: 12, right: 6),
    // Set apart from the sessions below by its fill.
    decoration: BoxDecoration(color: context.palette.surface),
    child: Row(
      children: [
        Icon(Icons.lock_outline_rounded, size: 15, color: context.palette.teal),
        const SizedBox(width: 6),
        if (showPanes) ...[
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 160),
            child: _name(),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: workspace.panes.length,
              separatorBuilder: (_, _) => const SizedBox(width: 6),
              itemBuilder: (context, index) =>
                  Center(child: _paneButton(context, index)),
            ),
          ),
        ] else
          Expanded(child: _name()),
        IconButton(
          key: const ValueKey('workspace-clear-staged'),
          tooltip: context.l10n.closeSavedLayoutPreview,
          visualDensity: AppDensity.of(context).isCompact
              ? VisualDensity.compact
              : null,
          constraints: BoxConstraints.tightFor(
            width: AppDensity.of(context).isCompact ? 30 : 48,
            height: AppDensity.of(context).isCompact ? 30 : 48,
          ),
          padding: EdgeInsets.zero,
          onPressed: app.clearStagedWorkspace,
          icon: const Icon(Icons.close_rounded, size: 16),
        ),
      ],
    ),
  );

  Widget _name() => Text(
    workspace.name,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12),
  );

  Widget _paneButton(BuildContext context, int index) {
    final pane = workspace.panes[index];
    final host = app.hosts.where((item) => item.id == pane.hostId).firstOrNull;
    final tab = app.workspacePaneTerminalTab(workspace.id, pane.paneId);
    final live = tab?.connection != null || tab?.telnet != null;
    final label = workspace.isSplit
        ? context.l10n.paneValuevalueValuevalue2(
            index + 1,
            host?.name ?? context.l10n.missingHost,
          )
        : host == null
        ? context.l10n.tabValuevalueMissingHost(index + 1)
        : context.l10n.tabValuevalueName(index + 1, host.name);
    return Tooltip(
      message: live ? context.l10n.focus : context.l10n.connect,
      child: OutlinedButton.icon(
        key: ValueKey('workspace-connect-${workspace.id}-${pane.paneId}'),
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(0, 28),
          padding: const EdgeInsets.symmetric(horizontal: 8),
          visualDensity: VisualDensity.compact,
          textStyle: const TextStyle(fontSize: 11),
        ),
        onPressed: host == null
            ? null
            : () async {
                try {
                  await app.connectWorkspacePane(workspace.id, pane.paneId);
                } catch (error) {
                  if (context.mounted) {
                    showWorkspaceNotice(
                      context,
                      app.friendlyError(error),
                      error: true,
                    );
                  }
                }
              },
        icon: host == null
            ? const Icon(Icons.link_off_rounded, size: 14)
            : live
            ? Icon(Icons.circle, size: 9, color: context.palette.teal)
            : const Icon(Icons.play_arrow_rounded, size: 14),
        label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
    );
  }
}

/// The preview of a staged saved layout: name, state, and its panes with
/// their connect buttons (a split layout keeps its arrangement).
class _StagedWorkspaceLayout extends StatelessWidget {
  const _StagedWorkspaceLayout({required this.app, required this.workspace});

  final AppController app;
  final WorkspaceRecord workspace;

  @override
  Widget build(BuildContext context) {
    final splitRatio = workspace.splitRatioBasisPoints ?? 5000;
    final firstPercent = splitRatio ~/ 100;
    final secondPercent = 100 - firstPercent;
    final livePanes = workspace.isSplit
        ? workspace.panes
              .map(
                (pane) =>
                    app.workspacePaneTerminalTab(workspace.id, pane.paneId),
              )
              .where((tab) => tab?.connection != null)
              .length
        : 0;
    final directionLabel = switch (workspace.splitAxis) {
      WorkspaceSplitAxis.horizontal => context.l10n.sideBySide,
      WorkspaceSplitAxis.vertical => context.l10n.stacked,
      null => '',
    };
    final paneCount = workspace.panes.length;
    final statusLine = workspace.isSplit
        ? livePanes == 0
              ? context.l10n
                    .disconnectedDirectionlabelFirstpercentSecondpercentPanecountPanes(
                      directionLabel,
                      firstPercent,
                      secondPercent,
                      paneCount,
                    )
              : '$livePanes/$paneCount live · $directionLabel · $firstPercent/$secondPercent · Connect each pane explicitly'
        : context.l10n.disconnectedConnectTabsExplicitly;
    final platform = Theme.of(context).platform;
    final touch =
        platform == TargetPlatform.android || platform == TargetPlatform.iOS;
    return SizedBox(
      // An arrangement needs a fixed height; a list of tabs is as tall as
      // its rows.
      height: workspace.isSplit ? 220 : null,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.lock_outline_rounded,
                  size: 15,
                  color: context.palette.teal,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    workspace.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 12,
                    ),
                  ),
                ),
                IconButton(
                  key: const ValueKey('workspace-clear-staged'),
                  tooltip: context.l10n.closeSavedLayoutPreview,
                  visualDensity: touch
                      ? VisualDensity.standard
                      : VisualDensity.compact,
                  constraints: BoxConstraints.tightFor(
                    width: touch ? 48 : 27,
                    height: touch ? 48 : 27,
                  ),
                  padding: EdgeInsets.zero,
                  onPressed: app.clearStagedWorkspace,
                  icon: const Icon(Icons.close_rounded, size: 16),
                ),
              ],
            ),
            Text(
              statusLine,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: context.palette.muted),
            ),
            const SizedBox(height: 6),
            Flexible(
              fit: workspace.isSplit ? FlexFit.tight : FlexFit.loose,
              child: workspace.isSplit
                  ? _savedWorkspaceSplitPreview(app, workspace)
                  : ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 240),
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: workspace.panes.length,
                        itemBuilder: (context, index) {
                          final pane = workspace.panes[index];
                          final host = app.hosts
                              .where((item) => item.id == pane.hostId)
                              .firstOrNull;
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 2),
                            child: OutlinedButton.icon(
                              key: ValueKey(
                                'workspace-connect-${workspace.id}-${pane.paneId}',
                              ),
                              style: OutlinedButton.styleFrom(
                                minimumSize: Size(0, touch ? 44 : 31),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                ),
                                visualDensity: touch
                                    ? VisualDensity.standard
                                    : VisualDensity.compact,
                              ),
                              onPressed: host == null
                                  ? null
                                  : () async {
                                      try {
                                        await app.connectWorkspacePane(
                                          workspace.id,
                                          pane.paneId,
                                        );
                                      } catch (error) {
                                        if (context.mounted) {
                                          showWorkspaceNotice(
                                            context,
                                            app.friendlyError(error),
                                            error: true,
                                          );
                                        }
                                      }
                                    },
                              icon: Icon(
                                host == null
                                    ? Icons.link_off_rounded
                                    : Icons.play_arrow_rounded,
                                size: 14,
                              ),
                              label: Align(
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  host == null
                                      ? context.l10n.tabValuevalueMissingHost(
                                          index + 1,
                                        )
                                      : context.l10n.tabValuevalueName(
                                          index + 1,
                                          host.name,
                                        ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

Widget _savedWorkspaceSplitPreview(
  AppController app,
  WorkspaceRecord workspace,
) {
  final tree = workspace.layoutTree;
  if (tree == null) return const SizedBox.shrink();
  var splitIndex = 0;
  Widget buildNode(WorkspaceLayoutNode node) {
    if (node is WorkspaceTerminalNode) {
      final paneIndex = workspace.panes.indexWhere(
        (pane) => pane.paneId == node.paneId,
      );
      if (paneIndex < 0) return const SizedBox.shrink();
      return _StagedSplitWorkspacePane(
        app: app,
        workspace: workspace,
        index: paneIndex,
      );
    }
    final split = node as WorkspaceSplitNode;
    final index = splitIndex++;
    return SplitWorkspaceLayoutPreview(
      key: ValueKey(
        index == 0
            ? 'workspace-split-preview-${split.axis.name}'
            : 'workspace-split-preview-nested-$index-${split.axis.name}',
      ),
      keyPrefix: index == 0
          ? 'workspace-split'
          : 'workspace-split-nested-$index',
      axis: split.axis,
      ratioBasisPoints: split.splitRatioBasisPoints,
      firstPane: buildNode(split.first),
      secondPane: buildNode(split.second),
    );
  }

  return buildNode(tree);
}

class _StagedSplitWorkspacePane extends StatelessWidget {
  const _StagedSplitWorkspacePane({
    required this.app,
    required this.workspace,
    required this.index,
  });

  final AppController app;
  final WorkspaceRecord workspace;
  final int index;

  @override
  Widget build(BuildContext context) {
    final pane = workspace.panes[index];
    final host = app.hosts.where((item) => item.id == pane.hostId).firstOrNull;
    final connected =
        app.workspacePaneTerminalTab(workspace.id, pane.paneId)?.connection !=
        null;
    final connectButton = OutlinedButton(
      key: ValueKey('workspace-connect-${workspace.id}-${pane.paneId}'),
      style: OutlinedButton.styleFrom(
        minimumSize: Size.zero,
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.compact,
      ),
      onPressed: host == null
          ? null
          : () async {
              try {
                await app.connectWorkspacePane(workspace.id, pane.paneId);
              } catch (error) {
                if (context.mounted) {
                  showWorkspaceNotice(
                    context,
                    app.friendlyError(error),
                    error: true,
                  );
                }
              }
            },
      child: Text(
        connected ? context.l10n.focus : context.l10n.connect,
        style: const TextStyle(fontSize: 8),
      ),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final narrow = constraints.maxWidth < 100;
        final short = constraints.maxHeight < 48;
        return Container(
          key: ValueKey('workspace-split-pane-$index'),
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
          decoration: BoxDecoration(
            color: workspaceBlockFill(context),
            // 10px in from the preview block's corner.
            borderRadius: BorderRadius.circular(
              SurfaceScope.concentric(
                context,
                inset: 10,
                fallback: AppDensity.of(context).radiusSm,
                floor: AppDensity.of(context).radiusSm,
              ),
            ),
          ),
          child: narrow && !short
              ? Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.l10n.paneValuevalue(index + 1),
                      style: TextStyle(
                        color: context.palette.teal,
                        fontSize: 9,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      host?.name ?? context.l10n.missingHost,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 9),
                    ),
                    connectButton,
                  ],
                )
              : Row(
                  children: [
                    Expanded(
                      child: short
                          ? Text(
                              context.l10n.paneValuevalueValuevalue2(
                                index + 1,
                                host?.name ?? context.l10n.missingHost,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 9),
                            )
                          : Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  context.l10n.paneValuevalue(index + 1),
                                  style: TextStyle(
                                    color: context.palette.teal,
                                    fontSize: 9,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                Text(
                                  host?.name ?? context.l10n.missingHost,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 10),
                                ),
                              ],
                            ),
                    ),
                    const SizedBox(width: 5),
                    connectButton,
                  ],
                ),
        );
      },
    );
  }
}
