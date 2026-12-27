import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_controller.dart';
import '../../domain/workspace_layout.dart';
import '../../l10n/l10n.dart';
import '../app_density.dart';
import '../app_menu.dart';
import '../app_motion.dart';
import '../app_theme.dart';
import '../ios_native/ios_native.dart';
import '../page_kit.dart';
import '../surfaces.dart';
import '../workspace_controls.dart';
import '../workspace_widgets.dart';
import 'library_cards.dart';
import 'page_widgets.dart';
import 'split_workspace_editor.dart';
import 'workspace_name_dialog.dart';

class CloudSavedWorkspacesPage extends StatelessWidget {
  const CloudSavedWorkspacesPage({super.key, required this.app});
  final AppController app;

  Widget _iosLayout(
    BuildContext context,
    WorkspaceRecord workspace,
    bool canWrite,
  ) {
    final l10n = context.l10n;
    final generation = app.vaultSelectionGeneration;
    WorkspaceAction action(String id, String label, IconData icon) =>
        WorkspaceAction(id, label, icon, () {
          if (context.mounted &&
              !app.workspaceLocked &&
              app.vaultSelectionGeneration == generation &&
              app.activeVault?.canWrite == true) {
            unawaited(_runWorkspaceAction(context, app, workspace, id));
          }
        }, destructive: id == 'delete');
    return IosListSection(
      key: ValueKey('saved-workspace-${workspace.id}'),
      children: [
        IosListRow(
          leading: _WorkspaceLayoutThumbnail(
            workspace: workspace,
            knownHostIds: app.hosts.map((host) => host.id).toSet(),
            compact: true,
          ),
          title: Text(workspace.name),
          subtitle: Text(
            workspace.layoutTree == null
                ? l10n.countTabs(workspace.panes.length)
                : _workspaceSplitDescriptions(workspace.layoutTree!)
                      .join(' · '),
          ),
          trailing: canWrite
              ? Builder(
                  builder: (button) => IosBarButton(
                    icon: IosIcons.more,
                    semanticLabel: l10n.workspaceActions,
                    onPressed: () => showIosPullDownMenu(
                      context,
                      anchor: iosWidgetRect(button),
                      sections: [
                        [
                          action('rename', l10n.rename, IosIcons.edit),
                          action('duplicate', l10n.duplicate, IosIcons.copy),
                        ],
                        [action('delete', l10n.delete2, IosIcons.delete)],
                      ],
                    ),
                  ),
                )
              : null,
        ),
        for (final (index, pane) in workspace.panes.indexed)
          Padding(
            padding: const EdgeInsets.all(12),
            child: _WorkspacePaneSummary(
              app: app,
              workspace: workspace,
              pane: pane,
              index: index,
              canWrite: canWrite,
              compact: true,
            ),
          ),
        IosListActionRow(
          key: ValueKey('workspace-preview-${workspace.id}'),
          icon: Icons.preview_rounded,
          label: l10n.previewDisconnectedLayout,
          onTap: () => app.stageWorkspace(workspace.id),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final canWrite = app.activeVault?.canWrite == true;
    final canSaveCurrent = app.terminalTabs.isNotEmpty;
    final canCreateSplit = canWrite && app.hosts.length >= 2;
    if (isIosPhone(context)) {
      final l10n = context.l10n;
      return IosLargeTitlePage(
        title: l10n.savedWorkspaces,
        largeTitle: false,
        backLabel: l10n.settings,
        slivers: [
          SliverToBoxAdapter(
            child: IosListSection(
              footer: canWrite ? null : l10n.workspacesReadOnlyNotice,
              children: [
                IosListActionRow(
                  key: const ValueKey('workspace-save-current'),
                  icon: Icons.bookmark_add_rounded,
                  label: l10n.saveCurrentTabs,
                  onTap: canWrite && canSaveCurrent
                      ? () => _saveCurrentWorkspace(context, app)
                      : null,
                ),
                IosListActionRow(
                  key: const ValueKey('workspace-create-split'),
                  icon: Icons.splitscreen_rounded,
                  label: l10n.createSplitWorkspace,
                  onTap: canCreateSplit
                      ? () => createSplitWorkspace(context, app)
                      : null,
                ),
              ],
            ),
          ),
          if (app.savedWorkspaces.isEmpty)
            SliverIosEmptyState(
              child: IosEmptyState(
                icon: Icons.view_quilt_rounded,
                title: l10n.noSavedWorkspaces,
                message: canSaveCurrent
                    ? l10n.saveTheCurrentTerminalTabsTo
                    : l10n.openOneOrMoreTabsOn,
                actionLabel: canSaveCurrent ? null : l10n.hosts,
                onAction: () => app.showWorkspacePage(WorkspacePage.hosts),
              ),
            ),
          for (final workspace in app.savedWorkspaces)
            SliverToBoxAdapter(child: _iosLayout(context, workspace, canWrite)),
        ],
      );
    }
    return SingleChildScrollView(
      padding: AppDensity.of(context).pagePadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PageHeader(
            title: context.l10n.savedWorkspaces,
            actions: [
              OutlinedButton.icon(
                key: const ValueKey('workspace-save-current'),
                onPressed: canWrite && canSaveCurrent
                    ? () => _saveCurrentWorkspace(context, app)
                    : null,
                icon: const Icon(Icons.bookmark_add_outlined),
                label: Text(context.l10n.saveCurrentTabs),
              ),
              FilledButton.icon(
                key: const ValueKey('workspace-create-split'),
                onPressed: canCreateSplit
                    ? () => createSplitWorkspace(context, app)
                    : null,
                icon: const Icon(Icons.splitscreen_rounded),
                label: Text(context.l10n.createSplitWorkspace),
              ),
            ],
          ),
          const SizedBox(height: 18),
          if (app.activeVault != null && !canWrite) ...[
            PageNotice(
              icon: Icons.edit_off_outlined,
              tone: context.palette.orange,
              message: context.l10n.workspacesReadOnlyNotice,
            ),
            const SizedBox(height: 14),
          ],
          if (app.savedWorkspaces.isEmpty)
            LibraryEmptyState(
              icon: Icons.view_quilt_outlined,
              title: context.l10n.noSavedWorkspaces,
              body: canSaveCurrent
                  ? context.l10n.saveTheCurrentTerminalTabsTo
                  : context.l10n.openOneOrMoreTabsOn,
              action: canSaveCurrent
                  ? FilledButton.icon(
                      onPressed: canWrite
                          ? () => _saveCurrentWorkspace(context, app)
                          : null,
                      icon: const Icon(Icons.bookmark_add_outlined),
                      label: Text(context.l10n.saveCurrentTabs),
                    )
                  : OutlinedButton.icon(
                      // Sessions start from a host; the empty terminal page
                      // is no destination of its own.
                      onPressed: () =>
                          app.showWorkspacePage(WorkspacePage.hosts),
                      icon: const Icon(Icons.dns_outlined),
                      label: Text(context.l10n.hosts),
                    ),
            )
          else
            LibraryCardGrid(
              itemCount: app.savedWorkspaces.length,
              minCardWidth: 460,
              maxColumns: 2,
              compactBelow: 440,
              itemBuilder: (context, index, compact) => _SavedWorkspaceCard(
                app: app,
                workspace: app.savedWorkspaces[index],
                canWrite: canWrite,
                compact: compact,
              ),
            ),
        ],
      ),
    );
  }
}

class _SavedWorkspaceCard extends StatelessWidget {
  const _SavedWorkspaceCard({
    required this.app,
    required this.workspace,
    required this.canWrite,
    this.compact = false,
  });

  final AppController app;
  final WorkspaceRecord workspace;
  final bool canWrite;

  /// A narrow (phone) card: the preview button takes the full width and a
  /// missing Host's repair button moves under its row.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final l10n = context.l10n;
    final isSplit = workspace.isSplit;
    final ratio = workspace.splitRatioBasisPoints ?? 5000;
    final firstPercent = ratio ~/ 100;
    final secondPercent = 100 - firstPercent;
    final knownHostIds = {for (final host in app.hosts) host.id};
    final missingCount = workspace.hostIds
        .where((id) => !knownHostIds.contains(id))
        .length;

    final name = Text(
      workspace.name,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 15,
        height: 1.3,
        fontWeight: FontWeight.w600,
        color: palette.text,
      ),
    );
    final chips = Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        LibraryChip(
          icon: isSplit ? Icons.space_dashboard_outlined : Icons.tab_outlined,
          label: isSplit
              ? l10n.splitFirstpercentSecondpercent(firstPercent, secondPercent)
              : l10n.countTabs(workspace.panes.length),
        ),
        if (isSplit)
          LibraryChip(
            label: workspace.splitAxis == WorkspaceSplitAxis.horizontal
                ? l10n.sideBySide
                : l10n.stacked,
          ),
        if (isSplit)
          LibraryChip(
            label: l10n.activePaneValuevalue(workspace.activeIndex + 1),
            tone: palette.teal,
          ),
        if (missingCount > 0)
          LibraryChip(
            icon: Icons.link_off_rounded,
            label: l10n.missingcountMissing(missingCount),
            tone: palette.orange,
          ),
      ],
    );
    // On a narrow card the chips take the card's full width under the name
    // instead of a column beside the layout miniature.
    final header = Row(
      crossAxisAlignment: compact
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.start,
      children: [
        _WorkspaceLayoutThumbnail(
          workspace: workspace,
          knownHostIds: knownHostIds,
          compact: compact,
        ),
        const SizedBox(width: 14),
        Expanded(
          child: compact
              ? name
              : Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [name, const SizedBox(height: 7), chips],
                  ),
                ),
        ),
        const SizedBox(width: 4),
        PopupMenuButton<String>(
          popUpAnimationStyle: AppMotion.menuStyle(context),
          tooltip: l10n.workspaceActions,
          icon: Icon(appMoreIcon(context)),
          iconColor: palette.muted,
          onSelected: (action) =>
              _runWorkspaceAction(context, app, workspace, action),
          itemBuilder: (menuContext) => [
            appMenuItem(
              menuContext,
              value: 'rename',
              child: AppMenuLabel(
                Icons.drive_file_rename_outline_rounded,
                l10n.rename,
              ),
            ),
            appMenuItem(
              menuContext,
              value: 'duplicate',
              child: AppMenuLabel(Icons.copy_all_outlined, l10n.duplicate),
            ),
            appMenuItem(
              menuContext,
              value: 'delete',
              child: AppMenuLabel(
                Icons.delete_outline,
                l10n.delete2,
                color: palette.red,
              ),
            ),
          ],
        ),
      ],
    );

    final topology = switch (workspace.layoutTree) {
      final tree? => Wrap(
        key: ValueKey('workspace-topology-${workspace.id}'),
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final (index, label) in _workspaceSplitDescriptions(
            tree,
          ).indexed)
            LibraryChip(
              key: ValueKey('workspace-topology-${workspace.id}-split-$index'),
              label: label,
            ),
        ],
      ),
      null => null,
    };
    final preview = FilledButton.tonalIcon(
      key: ValueKey('workspace-preview-${workspace.id}'),
      onPressed: () => app.stageWorkspace(workspace.id),
      icon: const Icon(Icons.preview_outlined, size: 17),
      label: Text(l10n.previewDisconnectedLayout),
    );
    final footer = compact
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (topology != null) ...[topology, const SizedBox(height: 12)],
              preview,
            ],
          )
        : Row(
            children: [
              Expanded(child: topology ?? const SizedBox.shrink()),
              const SizedBox(width: 12),
              preview,
            ],
          );

    final cardFill = workspaceBlockFill(context);
    return Material(
      key: ValueKey('saved-workspace-${workspace.id}'),
      color: missingCount > 0
          ? palette.tinted(palette.orange, base: cardFill)
          : cardFill,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(workspaceBlockRadius(context)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 10, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          // In a grid row the card is as tall as its tallest neighbour; the
          // preview button stays at the bottom so the rows line up.
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                header,
                if (compact) ...[
                  const SizedBox(height: 10),
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: chips,
                  ),
                ],
                const SizedBox(height: 14),
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final (index, pane) in workspace.panes.indexed) ...[
                        if (index > 0) const SizedBox(height: 6),
                        _WorkspacePaneSummary(
                          app: app,
                          workspace: workspace,
                          pane: pane,
                          index: index,
                          canWrite: canWrite,
                          compact: compact,
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(top: 14, right: 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [const SizedBox(height: 13), footer],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A miniature of a saved workspace's layout: its tab strip, or its split
/// panes at their saved proportions, numbered like the pane list. The
/// active pane is highlighted; a pane whose Host is gone is orange.
class _WorkspaceLayoutThumbnail extends StatelessWidget {
  const _WorkspaceLayoutThumbnail({
    required this.workspace,
    required this.knownHostIds,
    required this.compact,
  });

  final WorkspaceRecord workspace;
  final Set<String> knownHostIds;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final density = AppDensity.of(context);
    // The miniature sits 14px in from the card's corner; its cells 4px in
    // from its own.
    final thumbRadius = concentricRadius(
      workspaceBlockRadius(context),
      14,
      floor: density.radiusSm,
    );
    final cellRadius = concentricRadius(thumbRadius, 4, floor: 2);
    final numbers = {
      for (final (index, pane) in workspace.panes.indexed) pane.paneId: index,
    };
    Color toneOf(String paneId, String hostId) => !knownHostIds.contains(hostId)
        ? palette.orange
        : paneId == workspace.activePaneId
        ? palette.teal
        : palette.muted;
    bool strong(String paneId, String hostId) =>
        !knownHostIds.contains(hostId) || paneId == workspace.activePaneId;

    Widget cell(String paneId, String hostId) {
      final tone = toneOf(paneId, hostId);
      final emphasis = strong(paneId, hostId);
      return DecoratedBox(
        decoration: BoxDecoration(
          color: tone.withValues(alpha: emphasis ? .34 : .14),
          borderRadius: BorderRadius.circular(cellRadius),
        ),
        child: Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Padding(
              padding: const EdgeInsets.all(1),
              child: Text(
                '${(numbers[paneId] ?? 0) + 1}',
                style: TextStyle(
                  fontSize: 9,
                  height: 1,
                  fontWeight: FontWeight.w700,
                  color: tone,
                ),
              ),
            ),
          ),
        ),
      );
    }

    Widget node(WorkspaceLayoutNode layout) {
      if (layout is WorkspaceTerminalNode) {
        return cell(layout.paneId, layout.hostId);
      }
      final split = layout as WorkspaceSplitNode;
      final horizontal = split.axis == WorkspaceSplitAxis.horizontal;
      return LayoutBuilder(
        builder: (context, constraints) {
          final extent = horizontal
              ? constraints.maxWidth
              : constraints.maxHeight;
          // Many nested panes leave a split a pixel or two.
          final gap = extent.isFinite ? math.min(2.0, extent / 8) : 2.0;
          return Flex(
            direction: horizontal ? Axis.horizontal : Axis.vertical,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                flex: split.splitRatioBasisPoints,
                child: node(split.first),
              ),
              SizedBox(
                width: horizontal ? gap : 0,
                height: horizontal ? 0 : gap,
              ),
              Expanded(
                flex: 10000 - split.splitRatioBasisPoints,
                child: node(split.second),
              ),
            ],
          );
        },
      );
    }

    final Widget body;
    if (workspace.layoutTree case final tree?) {
      body = node(tree);
    } else {
      final activeIndex = workspace.activeIndex;
      final active = workspace.panes[activeIndex < 0 ? 0 : activeIndex];
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 6,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (index, pane)
                    in workspace.panes.take(6).indexed) ...[
                  if (index > 0) const SizedBox(width: 2),
                  Expanded(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: toneOf(pane.paneId, pane.hostId).withValues(
                          alpha: strong(pane.paneId, pane.hostId) ? .75 : .3,
                        ),
                        borderRadius: BorderRadius.circular(cellRadius),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 3),
          Expanded(child: cell(active.paneId, active.hostId)),
        ],
      );
    }
    return ExcludeSemantics(
      child: Container(
        width: compact ? 54 : 66,
        height: compact ? 42 : 48,
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(
          color: palette.fill,
          borderRadius: BorderRadius.circular(thumbRadius),
        ),
        child: body,
      ),
    );
  }
}

List<String> _workspaceSplitDescriptions(WorkspaceLayoutNode tree) {
  final descriptions = <String>[];
  void visit(WorkspaceLayoutNode node) {
    if (node is WorkspaceTerminalNode) return;
    final split = node as WorkspaceSplitNode;
    final axis = split.axis == WorkspaceSplitAxis.horizontal
        ? currentL10n.splitAxisSideBySide
        : currentL10n.splitAxisStacked;
    final firstPercent = split.splitRatioBasisPoints ~/ 100;
    descriptions.add(
      currentL10n.splitValuevalueAxisFirstpercentValuevalue2(
        descriptions.length + 1,
        axis,
        firstPercent,
        100 - firstPercent,
      ),
    );
    visit(split.first);
    visit(split.second);
  }

  visit(tree);
  return descriptions;
}

class _WorkspacePaneSummary extends StatelessWidget {
  const _WorkspacePaneSummary({
    required this.app,
    required this.workspace,
    required this.pane,
    required this.index,
    required this.canWrite,
    this.compact = false,
  });

  final AppController app;
  final WorkspaceRecord workspace;
  final WorkspacePane pane;
  final int index;
  final bool canWrite;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final l10n = context.l10n;
    final host = app.hosts.where((item) => item.id == pane.hostId).firstOrNull;
    final missing = host == null;
    final active = index == workspace.activeIndex;
    final paneLabel = workspace.isSplit
        ? l10n.paneValuevalue(index + 1)
        : l10n.tabValuevalue(index + 1);
    final tone = missing
        ? palette.orange
        : active
        ? palette.teal
        : palette.muted;
    final separator = TextSpan(
      text: ' · ',
      style: TextStyle(color: palette.hint),
    );
    final text = Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: paneLabel,
            style: TextStyle(
              color: missing ? palette.orange : palette.muted,
              fontWeight: FontWeight.w500,
            ),
          ),
          separator,
          if (missing) ...[
            TextSpan(
              text: l10n.missingHost,
              style: TextStyle(
                color: palette.orange,
                fontWeight: FontWeight.w600,
              ),
            ),
          ] else ...[
            TextSpan(
              text: host.name,
              style: TextStyle(
                color: palette.text,
                fontWeight: FontWeight.w600,
              ),
            ),
            separator,
            TextSpan(
              text: host.endpoint,
              style: TextStyle(color: palette.muted),
            ),
          ],
        ],
      ),
      maxLines: compact ? 2 : 1,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(fontSize: 12.5, height: 1.4),
    );
    final Widget? trailing = missing
        ? TextButton(
            key: ValueKey('workspace-repair-${workspace.id}-${pane.paneId}'),
            onPressed: canWrite && app.hosts.isNotEmpty
                ? () => _repairWorkspacePane(context, app, workspace, pane)
                : null,
            child: Text(l10n.replaceHost),
          )
        // A split card names its active pane in the header already.
        : active && !workspace.isSplit
        ? LibraryChip(label: l10n.activePane2, tone: palette.teal)
        : null;
    final icon = Icon(
      missing ? Icons.link_off_rounded : Icons.dns_outlined,
      size: 16,
      color: tone,
    );
    // On a narrow card the repair button or the active tag goes under the
    // text, so neither squeezes the Host name away.
    final stacked = compact && trailing != null;
    return Container(
      constraints: const BoxConstraints(minHeight: 36),
      padding: EdgeInsets.fromLTRB(10, 4, trailing is TextButton ? 2 : 8, 4),
      decoration: BoxDecoration(
        color: missing
            ? palette.orange.withValues(alpha: .14)
            : active
            ? palette.teal.withValues(alpha: .14)
            : palette.fill,
        borderRadius: BorderRadius.circular(AppDensity.of(context).radiusMd),
      ),
      child: stacked
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 4, right: 6),
                  child: Row(
                    children: [
                      icon,
                      const SizedBox(width: 10),
                      Expanded(child: text),
                    ],
                  ),
                ),
                if (missing)
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: trailing,
                  )
                else
                  Padding(
                    padding: const EdgeInsetsDirectional.only(
                      start: 26,
                      top: 4,
                      bottom: 4,
                    ),
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: trailing,
                    ),
                  ),
              ],
            )
          : Row(
              children: [
                icon,
                const SizedBox(width: 10),
                Expanded(child: text),
                if (trailing != null) ...[const SizedBox(width: 8), trailing],
              ],
            ),
    );
  }
}

Future<void> _saveCurrentWorkspace(
  BuildContext context,
  AppController app,
) async {
  final name = await workspaceNamePrompt(
    context,
    title: context.l10n.saveWorkspace,
  );
  if (name == null || !context.mounted) return;
  try {
    await app.saveCurrentWorkspace(name);
    if (context.mounted) {
      showWorkspaceNotice(
        context,
        context.l10n.workspaceSavedEncryptedToThisVault,
      );
    }
  } catch (error) {
    if (context.mounted) {
      showWorkspaceNotice(context, app.friendlyError(error), error: true);
    }
  }
}

Future<void> _runWorkspaceAction(
  BuildContext context,
  AppController app,
  WorkspaceRecord workspace,
  String action,
) async {
  if (action == 'delete') {
    if (await confirmRecordDeletion(context, workspace.name) != true ||
        !context.mounted) {
      return;
    }
    try {
      await app.deleteWorkspace(workspace.id);
    } catch (error) {
      if (context.mounted) {
        showWorkspaceNotice(context, app.friendlyError(error), error: true);
      }
    }
    return;
  }
  final name = await workspaceNamePrompt(
    context,
    title: action == 'rename'
        ? context.l10n.renameWorkspace
        : context.l10n.duplicateWorkspace,
    initialValue: action == 'rename'
        ? workspace.name
        : '${workspace.name} copy',
  );
  if (name == null || !context.mounted) return;
  try {
    if (action == 'rename') {
      await app.renameWorkspace(workspace.id, name);
    } else {
      await app.duplicateWorkspace(workspace.id, name);
    }
  } catch (error) {
    if (context.mounted) {
      showWorkspaceNotice(context, app.friendlyError(error), error: true);
    }
  }
}

Future<void> _repairWorkspacePane(
  BuildContext context,
  AppController app,
  WorkspaceRecord workspace,
  WorkspacePane pane,
) async {
  final replacement = await showAppDialog<String>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(context.l10n.replaceMissingHost),
      content: SizedBox(
        width: appDialogWidth(context, 480),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: Text(context.l10n.chooseAHostFromTheActive),
            ),
            const SizedBox(height: 12),
            for (final host in app.hosts)
              ListTile(
                key: ValueKey('workspace-host-choice-${host.id}'),
                leading: const Icon(Icons.dns_outlined),
                title: Text(host.name),
                subtitle: Text(host.endpoint),
                onTap: () => Navigator.pop(dialogContext, host.id),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: Text(context.l10n.cancel2),
        ),
      ],
    ),
  );
  if (replacement == null || !context.mounted) return;
  try {
    await app.replaceWorkspaceHost(workspace.id, pane.paneId, replacement);
  } catch (error) {
    if (context.mounted) {
      showWorkspaceNotice(context, app.friendlyError(error), error: true);
    }
  }
}
