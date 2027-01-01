import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_controller.dart';
import '../../domain/models.dart';
import '../../l10n/l10n.dart';
import '../app_density.dart';
import '../app_menu.dart';
import '../app_motion.dart';
import '../app_theme.dart';
import '../atermius_icons.dart';
import '../host_card_layout.dart';
import '../record_history_dialog.dart';
import '../surfaces.dart';
import '../workspace_widgets.dart';
import 'group_editor.dart';
import 'page_widgets.dart';

class CloudGroupsPage extends StatefulWidget {
  const CloudGroupsPage({super.key, required this.app});

  final AppController app;

  @override
  State<CloudGroupsPage> createState() => _GroupsPageState();
}

class _GroupsPageState extends State<CloudGroupsPage> {
  AppController get app => widget.app;

  Future<void> _editGroup([GroupRecord? existing]) async {
    await showAppDialog<void>(
      context: context,
      builder: (context) =>
          ServerGroupEditorDialog(app: app, existing: existing),
    );
  }

  Future<void> _deleteGroup(GroupRecord group) async {
    final hostCount = app.hosts
        .where((host) => host.groupId == group.id)
        .length;
    final childCount = app.groups
        .where((candidate) => candidate.parentId == group.id)
        .length;
    final hasReferences = hostCount > 0 || childCount > 0;
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.deleteGroup4),
        content: Text(
          hasReferences
              ? context.l10n.moveOrUnassignHostcountHostS(
                  hostCount,
                  childCount,
                  group.name,
                )
              : context.l10n.groupsDeleteConfirmBody(group.name),
        ),
        actions: [
          TextButton(
            key: const ValueKey('server_group_delete_cancel'),
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.l10n.cancel2),
          ),
          FilledButton(
            key: const ValueKey('server_group_delete_confirm'),
            onPressed: hasReferences
                ? null
                : () => Navigator.pop(context, true),
            child: Text(context.l10n.deleteGroup3),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await app.deleteGroup(group);
    } catch (error) {
      if (mounted) {
        showWorkspaceNotice(
          context,
          groupMutationError(app, error),
          error: true,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final groups = [...app.groups]
      ..sort(
        (left, right) =>
            left.name.toLowerCase().compareTo(right.name.toLowerCase()),
      );
    final groupsNeedingParentRepair = app.groupsNeedingParentRepair;
    final groupsNeedingParentRepairIds = {
      for (final group in groupsNeedingParentRepair) group.id,
    };
    final canWrite =
        app.activeVault?.canWrite == true &&
        app.activeVault?.status == 'active';
    final groupIds = {for (final group in groups) group.id};
    final groupedHostCount = app.hosts
        .where((host) => groupIds.contains(host.groupId))
        .length;
    return SingleChildScrollView(
      padding: AppDensity.of(context).pagePadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          WorkspacePageHeading(
            title: context.l10n.hostGroups,
            trailing: FilledButton.icon(
              key: const ValueKey('server_group_create'),
              onPressed: canWrite ? () => _editGroup() : null,
              icon: const Icon(Icons.create_new_folder_outlined, size: 17),
              label: Text(context.l10n.newGroup2),
            ),
          ),
          const SizedBox(height: 18),
          if (groups.isNotEmpty) ...[
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _PageSummaryPill(
                  icon: Icons.folder_outlined,
                  tone: palette.teal,
                  label: context.l10n.groupsSummaryGroups(groups.length),
                ),
                _PageSummaryPill(
                  icon: Icons.dns_outlined,
                  tone: palette.hostBlue,
                  label: context.l10n.groupsSummaryGroupedHosts(
                    groupedHostCount,
                  ),
                ),
                _PageSummaryPill(
                  icon: Icons.inbox_outlined,
                  tone: palette.muted,
                  label: context.l10n.groupsSummaryUngroupedHosts(
                    app.hosts.length - groupedHostCount,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
          ],
          if (groupsNeedingParentRepair.isNotEmpty) ...[
            _GroupsRepairNotice(
              key: const ValueKey('server_group_graph_repair_warning'),
              message: context.l10n.countGroupParentRelationshipSAre(
                groupsNeedingParentRepair.length,
              ),
              action: TextButton.icon(
                key: const ValueKey('server_group_graph_repair_action'),
                onPressed: canWrite
                    ? () => _editGroup(groupsNeedingParentRepair.first)
                    : null,
                icon: const Icon(Icons.build_outlined, size: 16),
                label: Text(context.l10n.repairAGroup),
              ),
            ),
            const SizedBox(height: 14),
          ],
          if (groups.isEmpty)
            WorkspacePageEmptyPanel(
              child: WorkspaceEmptyState(
                icon: Icons.folder_copy_outlined,
                title: context.l10n.noHostGroupsYet,
                action: canWrite
                    ? FilledButton.icon(
                        key: const ValueKey('server_group_create_empty'),
                        onPressed: () => _editGroup(),
                        icon: const Icon(Icons.create_new_folder_outlined),
                        label: Text(context.l10n.createYourFirstGroup),
                      )
                    : null,
              ),
            )
          else
            _GroupCardGrid(
              count: groups.length,
              itemBuilder: (index, {required compact, required fill}) =>
                  _groupCard(
                    context,
                    group: groups[index],
                    groups: groups,
                    canWrite: canWrite,
                    parentNeedsRepair: groupsNeedingParentRepairIds.contains(
                      groups[index].id,
                    ),
                    compact: compact,
                    fill: fill,
                  ),
            ),
        ],
      ),
    );
  }

  Widget _groupCard(
    BuildContext context, {
    required GroupRecord group,
    required List<GroupRecord> groups,
    required bool canWrite,
    required bool parentNeedsRepair,
    required bool compact,
    required bool fill,
  }) {
    final parent = groups
        .where((candidate) => candidate.id == group.parentId)
        .firstOrNull;
    final hosts = app.hosts.where((host) => host.groupId == group.id).toList();
    final childCount = groups
        .where((candidate) => candidate.parentId == group.id)
        .length;
    final defaultCredential = app.credentials
        .where((credential) => credential.id == group.defaultCredentialId)
        .firstOrNull;
    return _GroupCard(
      key: ValueKey('server_group_${group.id}'),
      name: group.name,
      color: context.palette.groupSwatch(group.color),
      parentLabel: parentNeedsRepair || parent == null
          ? null
          : context.l10n.groupInsideParent(parent.name),
      parentNeedsRepair: parentNeedsRepair,
      hostCount: hosts.length,
      childCount: childCount,
      // A Host counts under every protocol it offers.
      protocols: {
        for (final protocol in HostProtocol.values)
          if (hosts.any((host) => host.supports(protocol)))
            protocol: hosts.where((host) => host.supports(protocol)).length,
      },
      defaultCredentialSet: group.defaultCredentialId != null,
      defaultCredentialName: defaultCredential?.name,
      onTap: canWrite ? () => _editGroup(group) : null,
      compact: compact,
      fill: fill,
      menu: PopupMenuButton<String>(
        popUpAnimationStyle: AppMotion.menuStyle(context),
        key: ValueKey('server_group_actions_${group.id}'),
        enabled: canWrite || app.recordHistorySupported,
        tooltip: context.l10n.groupActionsName2(group.name),
        icon: Icon(Icons.more_vert, size: 18, color: context.palette.muted),
        onSelected: (value) {
          if (value == 'edit') unawaited(_editGroup(group));
          if (value == 'delete') unawaited(_deleteGroup(group));
          if (value == 'history') {
            unawaited(
              showRecordHistoryDialog(
                context,
                app: app,
                recordId: group.id,
                recordName: group.name,
              ),
            );
          }
        },
        itemBuilder: (context) => [
          appMenuItem(
            context,
            value: 'edit',
            enabled: canWrite,
            child: AppMenuLabel(Icons.edit_outlined, context.l10n.editGroup2),
          ),
          if (app.recordHistorySupported)
            appMenuItem(
              context,
              key: ValueKey('server_group_history_${group.id}'),
              value: 'history',
              child: AppMenuLabel(
                Icons.history_rounded,
                context.l10n.recordHistoryTitle,
              ),
            ),
          appMenuItem(
            context,
            value: 'delete',
            enabled: canWrite,
            child: AppMenuLabel(
              Icons.delete_outline,
              context.l10n.deleteGroup3,
              color: context.palette.red,
            ),
          ),
        ],
      ),
    );
  }
}

/// Lays the Group cards out in as many columns as fit; every card of a row
/// is as tall as the tallest one.
class _GroupCardGrid extends StatelessWidget {
  const _GroupCardGrid({required this.count, required this.itemBuilder});

  final int count;

  /// Builds card [index]; [compact] when a column is too narrow for the
  /// text beside the badge, [fill] when the card must fill its row height.
  final Widget Function(int index, {required bool compact, required bool fill})
  itemBuilder;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final columns = box.maxWidth >= 1040
          ? 3
          : box.maxWidth >= 600
          ? 2
          : 1;
      const gap = 12.0;
      final columnWidth = (box.maxWidth - gap * (columns - 1)) / columns;
      final textScale = MediaQuery.textScalerOf(context).scale(10) / 10;
      final compact = columnWidth < 280 * textScale;
      final rows = <Widget>[];
      for (var start = 0; start < count; start += columns) {
        if (rows.isNotEmpty) rows.add(const SizedBox(height: gap));
        if (columns == 1) {
          rows.add(itemBuilder(start, compact: compact, fill: false));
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
                    child: start + i < count
                        ? itemBuilder(start + i, compact: compact, fill: true)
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

/// One Group: its colour and name, where it sits, what it holds and which
/// credential its hosts fall back to.
class _GroupCard extends StatelessWidget {
  const _GroupCard({
    required this.name,
    required this.color,
    required this.parentLabel,
    required this.parentNeedsRepair,
    required this.hostCount,
    required this.childCount,
    required this.protocols,
    required this.defaultCredentialSet,
    required this.defaultCredentialName,
    required this.onTap,
    required this.menu,
    required this.compact,
    required this.fill,
    super.key,
  });

  final String name;
  final Color color;
  final String? parentLabel;
  final bool parentNeedsRepair;
  final int hostCount;
  final int childCount;
  final Map<HostProtocol, int> protocols;
  final bool defaultCredentialSet;
  final String? defaultCredentialName;
  final VoidCallback? onTap;
  final Widget menu;

  /// The parent line moves under the badge instead of beside it.
  final bool compact;

  /// The footer is pushed to the bottom of a card stretched to its row.
  final bool fill;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final density = AppDensity.of(context);
    final blockRadius = workspaceBlockRadius(context);
    final radius = BorderRadius.circular(blockRadius);
    final fillColor = workspaceBlockFill(context);
    final credentialMissing =
        defaultCredentialSet && defaultCredentialName == null;
    final credentialLabel = !defaultCredentialSet
        ? context.l10n.groupsNoDefaultCredential
        : credentialMissing
        ? context.l10n.groupDefaultCredentialUnavailable
        : context.l10n.groupDefaultCredentialName(defaultCredentialName!);
    final credentialTone = !defaultCredentialSet
        ? palette.hint
        : credentialMissing
        ? palette.orange
        : palette.muted;
    final Widget? placement = parentNeedsRepair
        ? _ToneChip(
            icon: Icons.warning_amber_rounded,
            label: context.l10n.groupParentNeedsRepair,
            tone: palette.orange,
          )
        : parentLabel == null
        ? null
        : Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.subdirectory_arrow_right_rounded,
                size: 14,
                color: palette.hint,
              ),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  parentLabel!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: palette.muted),
                ),
              ),
            ],
          );
    final title = Text(
      name,
      maxLines: compact ? 3 : 2,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 14.5,
        height: 1.3,
        fontWeight: FontWeight.w600,
        color: palette.text,
      ),
    );
    final header = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: color.withValues(alpha: .18),
            // 14px in from the card's corner.
            borderRadius: BorderRadius.circular(
              concentricRadius(blockRadius, 14, floor: density.radiusSm),
            ),
          ),
          child: Icon(Icons.folder_copy_outlined, size: 20, color: color),
        ),
        SizedBox(width: compact ? 10 : 12),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                title,
                if (placement != null && !compact) ...[
                  SizedBox(height: parentNeedsRepair ? 5 : 3),
                  placement,
                ],
              ],
            ),
          ),
        ),
        const SizedBox(width: 2),
        SizedBox(width: 36, height: 36, child: Center(child: menu)),
      ],
    );
    // One node for screen readers: name, place, contents and credential;
    // the actions button keeps a node of its own.
    return Semantics(
      container: true,
      button: onTap != null,
      child: Material(
        color: fillColor,
        shape: RoundedRectangleBorder(borderRadius: radius),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Ink(
            color: color.withValues(alpha: .06),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 14, 6, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  header,
                  if (placement != null && compact) ...[
                    const SizedBox(height: 8),
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: placement,
                      ),
                    ),
                  ],
                  const SizedBox(height: 14),
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Wrap(
                      spacing: 14,
                      runSpacing: 6,
                      children: [
                        _GroupStat(
                          icon: Icons.dns_outlined,
                          label: hostCount == 0
                              ? context.l10n.groupsNoHostsYet
                              : context.l10n.groupHostCount(hostCount),
                          strong: hostCount > 0,
                        ),
                        if (childCount > 0)
                          _GroupStat(
                            icon: Icons.account_tree_outlined,
                            label: context.l10n.groupSubgroupCount(childCount),
                            strong: true,
                          ),
                      ],
                    ),
                  ),
                  if (protocols.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final entry in protocols.entries)
                            _ProtocolCountChip(
                              protocol: entry.key,
                              count: entry.value,
                            ),
                        ],
                      ),
                    ),
                  ],
                  if (fill) const Spacer(),
                  // The credential footer is set apart by space, not a rule.
                  const SizedBox(height: 23),
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 1),
                          child: Icon(
                            credentialMissing
                                ? Icons.key_off_outlined
                                : Icons.key_outlined,
                            size: 14,
                            color: credentialTone,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            credentialLabel,
                            maxLines: compact ? 3 : 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: credentialTone,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _GroupStat extends StatelessWidget {
  const _GroupStat({
    required this.icon,
    required this.label,
    required this.strong,
  });

  final IconData icon;
  final String label;
  final bool strong;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 15, color: strong ? palette.muted : palette.hint),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: strong ? FontWeight.w600 : FontWeight.w400,
              color: strong ? palette.text : palette.hint,
            ),
          ),
        ),
      ],
    );
  }
}

/// "SSH 3": how many hosts of a Group offer one protocol.
class _ProtocolCountChip extends StatelessWidget {
  const _ProtocolCountChip({required this.protocol, required this.count});

  final HostProtocol protocol;
  final int count;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final (icon, tone) = switch (protocol) {
      HostProtocol.ssh => (Icons.terminal_rounded, palette.teal),
      HostProtocol.telnet => (Icons.settings_ethernet_rounded, palette.orange),
      HostProtocol.rdp => (AtermiusIcons.remoteDesktop, palette.hostBlue),
      HostProtocol.vnc => (Icons.desktop_mac_outlined, palette.info),
      HostProtocol.adb => (Icons.android_rounded, palette.teal),
    };
    return Container(
      padding: const EdgeInsets.fromLTRB(7, 3, 8, 3),
      decoration: BoxDecoration(
        color: palette.fill,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: tone),
          const SizedBox(width: 5),
          Text(
            protocol.label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: palette.text,
            ),
          ),
          const SizedBox(width: 5),
          Text(
            '$count',
            style: TextStyle(
              fontSize: 11.5,
              color: palette.muted,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

/// Orange notice that some Group parents are missing or cyclic, with the
/// action that opens the first affected Group.
class _GroupsRepairNotice extends StatelessWidget {
  const _GroupsRepairNotice({
    required this.message,
    required this.action,
    super.key,
  });

  final String message;
  final Widget action;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final tone = palette.orange;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: palette.tinted(tone, base: workspaceBlockFill(context)),
        borderRadius: BorderRadius.circular(workspaceBlockRadius(context)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 16, 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.warning_amber_rounded, color: tone, size: 20),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    message,
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.5,
                      color: palette.text,
                    ),
                  ),
                  const SizedBox(height: 2),
                  action,
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A small coloured label that wraps instead of overflowing a narrow card.
class _ToneChip extends StatelessWidget {
  const _ToneChip({
    required this.icon,
    required this.label,
    required this.tone,
  });

  final IconData icon;
  final String label;
  final Color tone;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.fromLTRB(7, 3, 9, 3),
    decoration: BoxDecoration(
      color: tone.withValues(alpha: .12),
      borderRadius: BorderRadius.circular(AppDensity.of(context).radiusSm),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 1),
          child: Icon(icon, size: 13, color: tone),
        ),
        const SizedBox(width: 5),
        Flexible(
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              height: 1.3,
              fontWeight: FontWeight.w600,
              color: tone,
            ),
          ),
        ),
      ],
    ),
  );
}

/// One counted fact of a page summary ("3 groups", "2 passwords").
class _PageSummaryPill extends StatelessWidget {
  const _PageSummaryPill({
    required this.icon,
    required this.tone,
    required this.label,
  });

  final IconData icon;
  final Color tone;
  final String label;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: palette.fill,
        borderRadius: BorderRadius.circular(AppDensity.of(context).radiusMd),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: tone),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: palette.text,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
