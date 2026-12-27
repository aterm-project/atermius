import 'dart:async';

import 'package:flutter/material.dart';

import '../../domain/ansible_inventory_metadata.dart';
import '../../domain/models.dart';
import '../../l10n/l10n.dart';
import '../../telnet/telnet_ui.dart';
import '../app_theme.dart';
import '../home_vault_switch.dart';
import '../host_card_layout.dart';
import '../host_system_icon.dart';
import '../ios_native/ios_host_favorite.dart';
import '../ios_native/ios_mode.dart';
import '../multi_protocol_dialogs.dart';
import '../workspace_controls.dart';

class CloudHostCard extends StatelessWidget {
  const CloudHostCard({
    super.key,
    required this.host,
    this.source,
    this.cloudRunning = false,
    this.cloudPreferred = false,
    this.protocolBadges = true,
    this.onOpenWith,
    this.onMerge,
    this.sourceDevice,
    this.liveDevice,
    this.compact = false,
    this.foldFavorite = false,
    required this.canWrite,
    required this.group,
    required this.groupReferenceIssue,
    required this.jumpHostName,
    required this.jumpHostRouteIssue,
    required this.onConnect,
    this.onConnectNew,
    this.onConnectViaCloud,
    this.onTap,
    required this.onSftp,
    required this.onScp,
    required this.onEdit,
    required this.onDelete,
    required this.onFavorite,
    required this.onAttachments,
    this.onHistory,
    this.onShare,
    this.onPutInVault,
    this.activity,
    this.activityRows,
    this.onMaintenance,
  });

  /// Who else is connected, and the maintenance mark (`host_activity_v1`).
  final Widget? activity;
  final Map<String, String> Function(BuildContext context)? activityRows;

  /// "Maintenance…" (editors and owners of a shared Vault).
  final VoidCallback? onMaintenance;
  final HostRecord host;
  final ({Color? color, String label})? source;
  final bool cloudRunning;
  final bool cloudPreferred;

  /// Shows the protocols of a multi-protocol Host beside its endpoint.
  final bool protocolBadges;

  /// Opens the Host with one of its protocols ("Open with", the protocol
  /// badges); null offers neither.
  final void Function(HostProtocol protocol)? onOpenWith;

  /// "Merge with hosts at this address"; null when no Host shares the
  /// address in a way that can merge.
  final VoidCallback? onMerge;

  /// The remote client the Host connects through (device badge).
  final String? sourceDevice;

  /// Another device with a tab of this Host it shares (tint, device badge).
  final String? liveDevice;
  final bool compact;

  /// A narrow touch card: the favorite is a menu entry and a mark by the name.
  final bool foldFavorite;
  final bool canWrite;
  final GroupRecord? group;
  final String? groupReferenceIssue;
  final String? jumpHostName;
  final String? jumpHostRouteIssue;
  final VoidCallback onConnect;

  /// A new connection although a window of the Host is running.
  final VoidCallback? onConnectNew;
  final VoidCallback? onConnectViaCloud;

  /// What a tap on the card does; [onConnect] when null. The menus keep
  /// their Connect entry either way.
  final VoidCallback? onTap;
  final VoidCallback onSftp;
  final VoidCallback onScp;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final VoidCallback onFavorite;
  final VoidCallback onAttachments;

  /// "Version history" (null when the workspace keeps no server history).
  final VoidCallback? onHistory;

  /// Cloud access "Share…" (null when the server offers no sharing).
  final VoidCallback? onShare;

  /// "Put in Vault…": copy or move the Host into another (team) Vault. Null
  /// when there is neither another Vault nor a way to create a team Vault.
  final VoidCallback? onPutInVault;

  List<WorkspaceAction> _actions(BuildContext context) => [
    WorkspaceAction(
      'host-connect-${host.id}',
      context.l10n.connect2,
      hostSessionIcon(host.protocol),
      onConnect,
    ),
    // "Open with" each other protocol of a multi-protocol Host.
    if (onOpenWith != null)
      for (final protocol in host.protocols)
        if (protocol != host.protocol)
          WorkspaceAction(
            'host-open-with-${protocol.name}-${host.id}',
            context.l10n.mpUiOpenWith(protocol.label),
            hostSessionIcon(protocol),
            () => onOpenWith!(protocol),
          ),
    if (onConnectNew != null)
      WorkspaceAction(
        'host-connect-new-${host.id}',
        context.l10n.hostNewConnection,
        Icons.add_box_outlined,
        onConnectNew!,
      ),
    if (onConnectViaCloud != null)
      WorkspaceAction(
        'host-connect-cloud-${host.id}',
        context.l10n.connectViaCloud,
        Icons.cloud_outlined,
        onConnectViaCloud!,
      ),
    WorkspaceAction(
      'host-sftp-${host.id}',
      context.l10n.sftpFileManager,
      Icons.folder_open_outlined,
      onSftp,
      enabled: host.supports(HostProtocol.ssh),
    ),
    WorkspaceAction(
      'host-scp-${host.id}',
      context.l10n.scpFileManager,
      Icons.folder_open_outlined,
      onScp,
      enabled: host.supports(HostProtocol.ssh),
    ),
    WorkspaceAction(
      'host-properties-${host.id}',
      context.l10n.properties,
      Icons.info_outline,
      () => showHostProperties(
        context,
        host,
        extraRows: activityRows?.call(context) ?? const {},
      ),
    ),
    if (onMaintenance != null)
      WorkspaceAction(
        'host-maintenance-${host.id}',
        context.l10n.hostUseMaintenanceMenu,
        Icons.build_outlined,
        onMaintenance!,
      ),
    WorkspaceAction(
      'host-edit-${host.id}',
      context.l10n.edit,
      Icons.edit_outlined,
      onEdit,
      enabled: canWrite,
    ),
    if (canWrite && isIosWorkspace(context))
      IosHostFavoriteAction(context, host, onFavorite)
    else if (foldFavorite && canWrite)
      WorkspaceAction(
        'host-favorite-${host.id}',
        host.isFavorite ? context.l10n.removeFavorite : context.l10n.favorite,
        host.isFavorite ? Icons.star_rounded : Icons.star_border_rounded,
        onFavorite,
      ),
    WorkspaceAction(
      'host-attachments-${host.id}',
      context.l10n.attachments,
      Icons.attach_file,
      onAttachments,
    ),
    if (onHistory != null)
      WorkspaceAction(
        'host-history-${host.id}',
        context.l10n.recordHistoryTitle,
        Icons.history_rounded,
        onHistory!,
      ),
    if (onShare != null)
      WorkspaceAction(
        'host-share-${host.id}',
        context.l10n.cloudAccessShareMenu,
        Icons.ios_share,
        onShare!,
      ),
    if (onPutInVault != null)
      WorkspaceAction(
        'host-put-in-vault-${host.id}',
        context.l10n.teamVaultPutMenu,
        Icons.drive_file_move_outlined,
        onPutInVault!,
      ),
    if (onMerge != null)
      WorkspaceAction(
        'host-merge-${host.id}',
        context.l10n.mpUiMergeWithSameAddress,
        Icons.call_merge_rounded,
        onMerge!,
        enabled: canWrite,
      ),
    WorkspaceAction(
      'host-delete-${host.id}',
      context.l10n.delete,
      Icons.delete_outline,
      onDelete,
      enabled: canWrite,
      destructive: true,
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final issue = groupReferenceIssue ?? jumpHostRouteIssue;
    final palette = context.palette;
    final groupName = group?.name;
    final tone = palette.hostTone(host);
    final base =
        CardTheme.of(context).color ?? HostCardMetrics.cardFill(context);
    final fill = cloudRunning || liveDevice != null
        ? palette.tinted(palette.hostBlue, base: base)
        : null;
    final metrics = HostCardMetrics.of(context);
    final staleInventoryEntry =
        host.ansibleInventoryImport?.state == AnsibleInventoryEntryState.stale;
    // Whether the second row has anything to show (see [HostCardContent]).
    final hasMeta =
        !compact &&
        (groupName != null ||
            host.tags.isNotEmpty ||
            issue != null ||
            jumpHostName != null ||
            staleInventoryEntry);
    final systemIcon = DecoratedBox(
      decoration: HostCardMetrics.iconBadgeDecoration(
        context,
        tone,
        radius: metrics.iconTileRadius(
          context,
          leading: compact ? 8 : HostCardMetrics.padding.left,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(HostCardMetrics.iconPadding),
        child: HostSystemIcon(
          host: host,
          fallbackColor: tone,
          cloud: cloudRunning || cloudPreferred,
          device: sourceDevice ?? liveDevice,
          size: metrics.glyphSize,
        ),
      ),
    );
    final card = Semantics(
      container: true,
      identifier: 'ssh-host-${host.id}',
      label:
          context.l10n.hostNameUsernameEndpointValuevalue(
            host.name,
            host.username,
            host.endpoint,
            groupName == null
                ? ''
                : '; ${context.l10n.groupGroupname(groupName)}',
          ) +
          (liveDevice == null
              ? ''
              : '; ${context.l10n.hostWindowOnDevice(liveDevice!)}'),
      child: GestureDetector(
        onSecondaryTapDown: (event) => unawaited(
          showWorkspaceContextMenu(
            context,
            event.globalPosition,
            _actions(context),
          ),
        ),
        onLongPressStart: (event) => unawaited(
          showWorkspaceContextMenu(
            context,
            event.globalPosition,
            _actions(context),
          ),
        ),
        child: Card(
          color: fill,
          clipBehavior: Clip.antiAlias,
          margin: EdgeInsets.zero,
          child: InkWell(
            key: ValueKey('host_connect_${host.id}'),
            onTap: onTap ?? onConnect,
            child: Padding(
              padding: compact
                  ? HostCardMetrics.padding.copyWith(left: 8, right: 4)
                  : HostCardMetrics.padding,
              child: HostCardContent(
                header: Row(
                  key: ValueKey('host_card_header_${host.id}'),
                  children: [
                    if (source case final origin?)
                      HomeVaultBadge(
                        key: ValueKey('home_origin_${host.id}'),
                        teamColor: origin.color,
                        label: origin.label,
                        child: systemIcon,
                      )
                    else
                      systemIcon,
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            children: [
                              // Without the button the card still says so.
                              if ((foldFavorite || !canWrite) &&
                                  host.isFavorite) ...[
                                Icon(
                                  Icons.star_rounded,
                                  color: palette.orange,
                                  size: metrics.titleTextSize,
                                  semanticLabel: context.l10n.favorite,
                                ),
                                const SizedBox(width: 3),
                              ],
                              Flexible(
                                child: HostCardText(
                                  host.name,
                                  strutStyle: metrics.titleTextStrut,
                                  style: TextStyle(
                                    fontSize: metrics.titleTextSize,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: HostCardMetrics.titleGap),
                          Row(
                            children: [
                              Flexible(
                                child: HostCardText(
                                  host.protocol != HostProtocol.ssh
                                      ? '${host.protocol.label} · ${host.endpoint}'
                                      : host.username.isEmpty
                                      ? host.endpoint
                                      : '${host.username}@${host.endpoint}',
                                  strutStyle: metrics.subtitleTextStrut,
                                  style: TextStyle(
                                    color: context.palette.muted,
                                    fontSize: metrics.subtitleTextSize,
                                  ),
                                ),
                              ),
                              if (protocolBadges && host.isMultiProtocol) ...[
                                const SizedBox(width: 6),
                                HostProtocolBadges(
                                  key: ValueKey('host-protocols-${host.id}'),
                                  host: host,
                                  dense: true,
                                  onOpen: onOpenWith,
                                ),
                              ],
                            ],
                          ),
                        ],
                      ),
                    ),
                    ?activity,
                    if (canWrite && !foldFavorite)
                      IconButton(
                        tooltip: host.isFavorite
                            ? context.l10n.removeFavorite
                            : context.l10n.favorite,
                        // Standard density: compact would shave 8 px off
                        // the explicit box below.
                        visualDensity: VisualDensity.standard,
                        padding: EdgeInsets.zero,
                        style: IconButton.styleFrom(
                          tapTargetSize: metrics.tapTargetSize,
                        ),
                        constraints: BoxConstraints.tightFor(
                          width: metrics.buttonExtent,
                          height: metrics.buttonExtent,
                        ),
                        onPressed: onFavorite,
                        icon: Icon(
                          host.isFavorite
                              ? Icons.star_rounded
                              : Icons.star_border_rounded,
                          color: host.isFavorite
                              ? palette.orange
                              : palette.muted,
                          size: 17,
                        ),
                      ),
                    WorkspaceOverflowMenu(
                      actions: _actions(context),
                      child: SizedBox.square(
                        dimension: metrics.buttonExtent,
                        child: const Icon(Icons.more_horiz, size: 18),
                      ),
                    ),
                  ],
                ),
                meta: !hasMeta
                    ? null
                    : Row(
                        children: [
                          if (groupName != null)
                            Flexible(
                              child: Semantics(
                                key: ValueKey('host-group-tag-${host.id}'),
                                identifier: 'ssh-host-group-${host.id}',
                                label: context.l10n.groupGroupname(groupName),
                                child: ExcludeSemantics(
                                  child: Text(
                                    groupName,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    strutStyle: metrics.metaTextStrut,
                                    style: TextStyle(
                                      color: palette.groupForeground(
                                        group!.color,
                                        fill ?? base,
                                      ),
                                      fontSize: metrics.metaTextSize,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          if (groupName != null && host.tags.isNotEmpty)
                            const SizedBox(width: 6),
                          if (host.tags.isNotEmpty)
                            Flexible(
                              child: Text(
                                host.tags.take(2).join(' · '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                strutStyle: metrics.metaTextStrut,
                                style: TextStyle(
                                  color: context.palette.muted,
                                  fontSize: metrics.metaTextSize,
                                ),
                              ),
                            ),
                          if (groupReferenceIssue != null)
                            Semantics(
                              key: ValueKey(
                                'host-group-unavailable-${host.id}',
                              ),
                              identifier:
                                  'ssh-host-group-unavailable-${host.id}',
                              label: context.l10n.unavailableGroup,
                              child: Text(
                                context.l10n.unavailableGroup,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                strutStyle: metrics.metaTextStrut,
                                style: TextStyle(
                                  color: context.palette.orange,
                                  fontSize: metrics.metaTextSize,
                                ),
                              ),
                            ),
                          if (issue != null || jumpHostName != null)
                            Padding(
                              padding: const EdgeInsets.only(left: 4),
                              child: Tooltip(
                                message:
                                    issue ??
                                    context.l10n.viaJumpHostJumphostname(
                                      '$jumpHostName',
                                    ),
                                child: Icon(
                                  issue != null
                                      ? Icons.warning_amber_rounded
                                      : Icons.alt_route,
                                  size: HostCardMetrics.metaIconSize,
                                  color: issue != null
                                      ? context.palette.orange
                                      : context.palette.muted,
                                ),
                              ),
                            ),
                          if (staleInventoryEntry)
                            Tooltip(
                              message: context.l10n.inventoryEntryStale,
                              child: Icon(
                                Icons.history,
                                size: HostCardMetrics.metaIconSize,
                                color: context.palette.orange,
                              ),
                            ),
                        ],
                      ),
              ),
            ),
          ),
        ),
      ),
    );
    if (!canWrite || !isIosWorkspace(context)) return card;
    return IosHostFavoriteAction(context, host, onFavorite).wrapCard(
      context,
      shape: CardTheme.of(context).shape ?? HostCardMetrics.cardShape(context),
      child: card,
    );
  }
}
