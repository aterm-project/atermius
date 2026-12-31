import '../../domain/host_sort.dart';
import '../host_card_motion.dart';
import '../host_sort_menu.dart';

import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../domain/models.dart';
import '../../domain/quick_connect.dart';
import '../../l10n/l10n.dart';
import '../file_engine_choice.dart';
import '../group_color_name.dart';
import '../host_search_palette.dart' show hostSearchGroupLabels;
import '../host_system_icon.dart';
import '../multi_protocol_dialogs.dart';
import '../../telnet/telnet_ui.dart' show hostSessionIcon;
import '../workspace_controls.dart' show WorkspaceAction;
import 'ios_empty_state.dart';
import 'ios_group_detail_page.dart';
import 'ios_host_favorite.dart';
import 'ios_icons.dart';
import 'ios_large_title_page.dart';
import 'ios_list.dart';
import 'ios_pull_down_menu.dart';
import 'ios_swipe_actions.dart';
import 'ios_toast.dart';
import 'ios_tokens.dart';
import 'ios_workspace_scope.dart';

/// 解析分组整数颜色到 iOS 语义色。
Color resolveIosGroupColor(IosColors c, int rawColor) {
  if (rawColor <= 0) return c.blue;
  // 兼容小索引号（如 demo 数据 1..7）与 24 位 RGB 颜色值。
  return switch (groupDisplayColor(rawColor)) {
    1 => c.blue,
    2 => c.orange,
    3 => c.purple,
    4 => c.pink,
    5 => c.indigo,
    6 => c.teal,
    7 => c.yellow,
    final rgb => Color(0xFF000000 | (rgb & 0x00FFFFFF)),
  };
}

/// 递归统计某分组及其全部子分组下的主机总数。
int countIosGroupHosts(IosWorkspaceData scope, String groupId) {
  final visited = <String>{};
  var total = 0;
  void walk(String id) {
    if (!visited.add(id)) return;
    total += scope.hosts.where((host) => host.groupId == id).length;
    for (final child in scope.groups) {
      if (child.parentId == id) walk(child.id);
    }
  }

  walk(groupId);
  return total;
}

/// 生成主机副标题等宽地址文案（`user@host:port` 或 `host:port`）。
String formatIosHostEndpoint(HostRecord host) => host.username.trim().isEmpty
    ? host.endpoint
    : '${host.username}@${host.endpoint}';

/// 将任意 WorkspaceAction 图标规范化为圆润 Material rounded 字形。
IconData normalizeIosRoundedIcon(IconData icon) {
  if (icon == Icons.terminal || icon == Icons.terminal_outlined) {
    return IosIcons.terminal;
  }
  if (icon == Icons.folder_open_outlined || icon == Icons.folder_outlined) {
    return IosIcons.sftp;
  }
  if (icon == Icons.upload_file_outlined ||
      icon == Icons.file_upload_outlined) {
    return Icons.upload_file_rounded;
  }
  if (icon == Icons.hub_outlined || icon == Icons.swap_horiz) {
    return IosIcons.forwarding;
  }
  if (icon == Icons.edit_outlined || icon == Icons.edit) {
    return IosIcons.edit;
  }
  if (icon == Icons.info_outline || icon == Icons.info) {
    return IosIcons.info;
  }
  if (icon == Icons.delete_outline || icon == Icons.delete) {
    return IosIcons.delete;
  }
  if (icon == Icons.content_copy || icon == Icons.copy) {
    return IosIcons.copy;
  }
  if (icon == Icons.create_new_folder_outlined) {
    return Icons.create_new_folder_rounded;
  }
  if (icon == Icons.verified_user_outlined) {
    return IosIcons.verified;
  }
  if (icon == Icons.lock_outline) {
    return IosIcons.lock;
  }
  return icon;
}

/// iPhone 纯血「主机」一级 Tab 页面。
///
/// 严格只通过 [IosWorkspaceScope.of] 读取数据快照与交互回调。
///
/// [files] 为 true 时是「文件」Tab：同一页面只列 SSH 主机，去掉仅终端用的
/// 新建 / 快速连接 / 分组文件夹，点按主机先选 SFTP 或 SCP 再打开文件。
class IosHostsTab extends StatefulWidget {
  const IosHostsTab({super.key, this.files = false});

  final bool files;

  @override
  State<IosHostsTab> createState() => _IosHostsTabState();
}

class _IosHostsTabState extends State<IosHostsTab> {
  bool _groupsCollapsed = false;
  bool _sectionByGroup = false;
  final _rowMotion = HostListMotion();
  HostSortOrder get _sortOrder => HostSortController.instance.order;

  String get _quickConnectTitle => context.l10n.iosQuickConnect;
  String get _allHostsTitle => context.l10n.iosAllHosts;
  String get _ungroupedTitle => context.l10n.iosUngrouped;
  String get _groupBySectionLabel => context.l10n.iosGroupBySection;

  List<GroupRecord> _topLevelGroups(IosWorkspaceData scope) {
    final knownIds = {for (final g in scope.groups) g.id};
    final result = <GroupRecord>[
      for (final g in scope.groups)
        if (g.parentId == null || !knownIds.contains(g.parentId)) g,
    ];
    result.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return result;
  }

  List<WorkspaceAction> _sortActions(String prefix) => [
    for (final order in HostSortOrder.values)
      WorkspaceAction(
        '$prefix${order.name}',
        hostSortLabel(context.l10n, order),
        _sortOrder == order ? IosIcons.check : kIosMenuNoIcon,
        () {
          HostSortController.instance.select(order);
        },
      ),
  ];

  List<List<WorkspaceAction>> _buildMoreSections(IosWorkspaceData scope) => [
    if (scope.hostGroupLabel == null)
      [
        WorkspaceAction(
          'ios_hosts_toggle_group_sections',
          _groupBySectionLabel,
          _sectionByGroup ? IosIcons.check : kIosMenuNoIcon,
          () => setState(() => _sectionByGroup = !_sectionByGroup),
        ),
      ],
    _sortActions('ios_hosts_sort_'),
    ...scope.moreMenu,
  ];

  List<List<WorkspaceAction>> _buildSortMenu() => [_sortActions('ios_sort_')];

  TextEditingController _searchOf(IosWorkspaceData scope) =>
      widget.files ? scope.filesSearch ?? scope.search : scope.search;

  /// 「文件」：先选 SFTP / SCP，再交给 flow 打开。
  Future<void> _chooseFiles(IosWorkspaceData scope, HostRecord host) async {
    final open = scope.openHostFiles;
    if (open == null || scope.busy || kIsWeb) return;
    // Files are the SSH endpoint's, whatever the Host's default protocol.
    final ssh = host.tryForProtocol(HostProtocol.ssh);
    if (ssh == null) return;
    host = ssh;
    final protocol = await chooseFileEngine(context, host);
    if (protocol == null || !mounted) return;
    open(host, protocol);
  }

  @override
  Widget build(BuildContext context) {
    final scope = IosWorkspaceScope.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([
        _searchOf(scope),
        HostSortController.instance,
      ]),
      builder: (context, _) => _buildPage(context, scope),
    );
  }

  Widget _buildPage(BuildContext context, IosWorkspaceData scope) {
    final c = IosColors.of(context);
    final l10n = context.l10n;
    final files = widget.files;
    final search = _searchOf(scope);
    final rawSearch = search.text;
    final query = rawSearch.trim().toLowerCase();
    final groupLabels = hostSearchGroupLabels(scope.groups);
    // 文件只能走 SSH：「文件」只列提供 SSH 的主机（取其 SSH 视图）。
    final hosts = files ? sshHostViews(scope.hosts) : scope.hosts;

    QuickConnectRequest? quickCommand;
    String? quickSyntaxError;
    if (rawSearch.trim().isNotEmpty && !files) {
      try {
        quickCommand = QuickConnectRequest.parse(rawSearch);
      } on FormatException catch (error) {
        quickSyntaxError = error.message;
      }
    }

    var filteredHosts = HostSortController.instance.sorted(
      hosts.where((host) {
        if (quickCommand != null) {
          return quickConnectHostViews(quickCommand, [host]).isNotEmpty;
        }
        if (query.isEmpty) return true;
        final haystack =
            '${host.name} ${host.address} ${host.endpoints.map((e) => e.username).join(' ')} ${host.tags.join(' ')} ${scope.hostGroupLabel?.call(host) ?? groupLabels[host.groupId] ?? ''}'
                .toLowerCase();
        return haystack.contains(query);
      }).toList(),
      scope: scope.hostSortScope,
      scopeFor: scope.hostSortScopeFor,
    );
    if (scope.prioritizeHost case final running?) {
      filteredHosts = [
        ...filteredHosts.where(running),
        ...filteredHosts.where((h) => !running(h)),
      ];
    }

    // 分组文件夹进入的是会连接终端的详情页，「文件」不显示。
    final visibleGroups = files
        ? const <GroupRecord>[]
        : query.isEmpty
        ? _topLevelGroups(scope)
        : (scope.groups
              .where((g) => g.name.toLowerCase().contains(query))
              .toList()
            ..sort(
              (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
            ));

    final hasAddMenu = !files && scope.addMenu.any((s) => s.isNotEmpty);
    final trailingItems = <IosBarButtonItem>[
      if (hasAddMenu)
        IosBarButtonItem(
          key: const ValueKey('ios_hosts_add_button'),
          icon: IosIcons.add,
          semanticLabel: l10n.r7NavAdd,
          onPressed: scope.busy
              ? null
              : (anchor) => showIosPullDownMenu(
                  context,
                  anchor: anchor,
                  sections: scope.addMenu,
                ),
        ),
      IosBarButtonItem(
        key: const ValueKey('ios_hosts_more_button'),
        icon: IosIcons.more,
        semanticLabel: l10n.more,
        badge: scope.busy
            ? const Positioned.fill(
                child: IgnorePointer(
                  child: Center(child: CupertinoActivityIndicator(radius: 8)),
                ),
              )
            : null,
        onPressed: (anchor) => showIosPullDownMenu(
          context,
          anchor: anchor,
          sections: _buildMoreSections(scope),
        ),
      ),
    ];

    final searchField = buildIosSearchTextField(
      context,
      key: ValueKey(
        files
            ? '${scope.hostKeyPrefix}_files_search'
            : '${scope.hostKeyPrefix}_home_search',
      ),
      controller: search,
      placeholder: files ? l10n.filesSearchHint : l10n.searchHostsOrTypeAnSsh,
      onChanged: (_) => setState(() {}),
      onSuffixTap: () => setState(() {}),
      onSubmitted: (_) {
        if (scope.busy || quickSyntaxError != null) return;
        if (files) {
          if (filteredHosts.isNotEmpty) {
            unawaited(_chooseFiles(scope, filteredHosts.first));
          }
          return;
        }
        if (quickCommand != null && scope.quickConnect != null) {
          HapticFeedback.lightImpact().catchError((Object _) {});
          scope.quickConnect!(quickCommand);
          return;
        }
        if (filteredHosts.isNotEmpty && !kIsWeb) {
          HapticFeedback.lightImpact().catchError((Object _) {});
          scope.connect(filteredHosts.first);
        }
      },
    );

    final slivers = <Widget>[
      if (scope.hostHeader case final header?)
        SliverToBoxAdapter(child: header),
    ];

    // 语法提示（如 ssh 命令未输完）
    if (quickSyntaxError != null) {
      slivers.add(
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(
              IosMetrics.sectionHeaderInset,
              0,
              IosMetrics.sectionHeaderInset,
              14,
            ),
            child: Text(
              quickSyntaxError,
              style: IosType.footnote.copyWith(color: c.secondaryLabel),
            ),
          ),
        ),
      );
    }

    // 快速连接智能分组（无右箭头，点按立即连接）
    if (quickCommand != null) {
      final cmd = quickCommand;
      slivers.add(
        SliverToBoxAdapter(
          child: IosListSection(
            header: _quickConnectTitle,
            separatorIndent: IosListSection.indentForIcon(),
            children: [
              IosListRow(
                key: const ValueKey('quick_connect_action'),
                leading: IosIconTile(icon: IosIcons.bolt, color: c.tint),
                title: Text(cmd.label),
                subtitle: Text(l10n.connectDirectFromThisDevice),
                accessory: IosRowAccessory.none,
                enabled: !scope.busy && scope.quickConnect != null,
                onTap: scope.busy || scope.quickConnect == null
                    ? null
                    : () {
                        HapticFeedback.lightImpact().catchError((Object _) {});
                        scope.quickConnect!(cmd);
                      },
              ),
            ],
          ),
        ),
      );
    }

    // 主机列表读取错误卡片
    if (scope.hostListError != null) {
      slivers.add(
        SliverToBoxAdapter(
          child: IosListSection(
            separatorIndent: IosListSection.indentForIcon(),
            children: [
              IosListRow(
                leading: IosIconTile(icon: IosIcons.warning, color: c.warning),
                title: Text(
                  scope.hostListError!,
                  key: const ValueKey('local_host_list_error'),
                ),
              ),
              if (scope.retryHosts != null)
                IosListActionRow(
                  key: const ValueKey('local_host_list_retry'),
                  icon: Icons.refresh_rounded,
                  label: l10n.retryRefresh,
                  onTap: scope.busy ? null : scope.retryHosts,
                ),
            ],
          ),
        ),
      );
    }

    // 空状态判断
    if (files && hosts.isEmpty) {
      slivers.add(
        SliverIosEmptyState(
          child: IosEmptyState(
            key: const ValueKey('ios_files_no_ssh_hosts'),
            icon: IosIcons.folder,
            title: l10n.filesNoSshHosts,
            message: l10n.filesNoSshHostsBody,
            actionLabel: l10n.hosts,
            actionKey: const ValueKey('ios_files_show_hosts'),
            onAction: scope.showHosts,
          ),
        ),
      );
    } else if (scope.hosts.isEmpty &&
        scope.groups.isEmpty &&
        quickCommand == null) {
      final primaryAdd = scope.addMenu
          .expand((s) => s)
          .where((a) => a.enabled && !a.isSubmenu && !a.isDivider)
          .firstOrNull;
      slivers.add(
        SliverIosEmptyState(
          child: IosEmptyState(
            icon: IosIcons.hosts,
            title: l10n.noHostsYet,
            message: l10n.addHostDetailsToStoreThem,
            actionLabel: primaryAdd?.label,
            onAction: primaryAdd == null ? null : () => primaryAdd.run(),
          ),
        ),
      );
    } else if (filteredHosts.isEmpty &&
        visibleGroups.isEmpty &&
        quickCommand == null) {
      slivers.add(
        SliverIosEmptyState(
          child: IosEmptyState(
            icon: IosIcons.search,
            title: l10n.noMatchingHosts,
          ),
        ),
      );
    } else {
      // 1. Files 侧栏式可折叠「分组」区域
      if (visibleGroups.isNotEmpty && !_sectionByGroup) {
        slivers.add(
          SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                IosProminentHeader(
                  key: const ValueKey('ios_hosts_groups_header'),
                  title: l10n.groups,
                  collapsed: _groupsCollapsed && query.isEmpty,
                  onToggle: query.isEmpty
                      ? () =>
                            setState(() => _groupsCollapsed = !_groupsCollapsed)
                      : null,
                ),
                if (!_groupsCollapsed || query.isNotEmpty)
                  IosListSection(
                    separatorIndent: IosListSection.indentForIcon(),
                    children: [
                      for (final group in visibleGroups)
                        IosGroupFolderRow(group: group, backLabel: l10n.hosts),
                    ],
                  )
                else
                  const SizedBox(height: 16),
              ],
            ),
          ),
        );
      }

      // 2. 主机列表区（支持合并全部主机 或 按分组切分 Section）
      if (filteredHosts.isNotEmpty) {
        if (_sectionByGroup && query.isEmpty && scope.hostGroupLabel == null) {
          slivers.addAll(
            _buildGroupedHostSections(context, scope, filteredHosts),
          );
        } else {
          final currentSortLabel = hostSortLabel(context.l10n, _sortOrder);
          slivers.add(
            SliverToBoxAdapter(
              child: IosListSection(
                key: ValueKey('${scope.hostKeyPrefix}_host_list'),
                headerWidget: IosSectionHeader(
                  _allHostsTitle,
                  trailing: IosPullDownButton(
                    key: const ValueKey('ios_hosts_sort_button'),
                    sections: _buildSortMenu,
                    semanticLabel: currentSortLabel,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          currentSortLabel,
                          style: IosType.footnote.copyWith(color: c.tint),
                        ),
                        const SizedBox(width: 4),
                        IosChevron(
                          direction: IosChevronDirection.down,
                          size: 10,
                          strokeWidth: 1.8,
                          color: c.tint,
                        ),
                      ],
                    ),
                  ),
                ),
                separatorIndent: IosListSection.indentForIcon(
                  IosMetrics.hostIconTile,
                ),
                children: _movingHostRows(scope, filteredHosts),
              ),
            ),
          );
        }
      }
    }

    return IosLargeTitlePage(
      key: ValueKey(files ? 'ios_files_tab' : 'ios_hosts_tab'),
      title: files ? l10n.files : l10n.hosts,
      trailing: IosBarButtonGroup(items: trailingItems),
      searchField: searchField,
      onRefresh: scope.refresh,
      slivers: slivers,
    );
  }

  Widget _hostRow(IosWorkspaceData scope, HostRecord host) {
    final onTap = widget.files ? () => _chooseFiles(scope, host) : null;
    return scope.hostRowBuilder?.call(host, onTap) ??
        IosHostRow(key: ValueKey(host.id), host: host, onTap: onTap);
  }

  /// The rows of the one list of all Hosts: sorted again, they move to their
  /// new place.
  List<Widget> _movingHostRows(IosWorkspaceData scope, List<HostRecord> hosts) {
    final rows = [for (final host in hosts) _hostRow(scope, host)];
    final places = <String, int>{
      for (final (index, row) in rows.indexed)
        if (row.key case ValueKey<String>(:final value)) value: index,
    };
    if (places.length != rows.length) return rows;
    _rowMotion.arrange(
      (_searchOf(scope).text, widget.files),
      places,
      const HostCellLayout.rows(),
    );
    return [
      for (final id in places.keys)
        HostCardMotion(
          key: ValueKey(('host_motion', id)),
          list: _rowMotion,
          id: id,
          child: rows[places[id]!],
        ),
    ];
  }

  List<Widget> _buildGroupedHostSections(
    BuildContext context,
    IosWorkspaceData scope,
    List<HostRecord> hosts,
  ) {
    final groupLabels = hostSearchGroupLabels(scope.groups);
    final byGroup = <String?, List<HostRecord>>{};
    for (final host in hosts) {
      byGroup.putIfAbsent(host.groupId, () => []).add(host);
    }
    final groupIds = byGroup.keys.toList()
      ..sort((a, b) {
        if (a == null) return 1;
        if (b == null) return -1;
        final labelA = groupLabels[a] ?? '';
        final labelB = groupLabels[b] ?? '';
        return labelA.toLowerCase().compareTo(labelB.toLowerCase());
      });

    return [
      SliverToBoxAdapter(
        key: ValueKey('${scope.hostKeyPrefix}_host_list'),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final groupId in groupIds)
              IosListSection(
                header: groupId == null
                    ? _ungroupedTitle
                    : (groupLabels[groupId] ?? _ungroupedTitle),
                separatorIndent: IosListSection.indentForIcon(
                  IosMetrics.hostIconTile,
                ),
                children: [
                  for (final host in byGroup[groupId]!) _hostRow(scope, host),
                ],
              ),
          ],
        ),
      ),
    ];
  }
}

/// Files 式分组文件夹行：点按 push `IosGroupDetailPage`，支持左右滑动与长按菜单。
class IosGroupFolderRow extends StatelessWidget {
  const IosGroupFolderRow({
    super.key,
    required this.group,
    required this.backLabel,
  });

  final GroupRecord group;
  final String backLabel;

  @override
  Widget build(BuildContext context) {
    final scope = IosWorkspaceScope.of(context);
    final c = IosColors.of(context);
    final l10n = context.l10n;
    final count = countIosGroupHosts(scope, group.id);
    final folderColor = resolveIosGroupColor(c, group.color);

    void openDetail() {
      final groupId = group.id;
      final parentTitle = backLabel;
      Navigator.of(context).push(
        CupertinoPageRoute<void>(
          builder: (_) =>
              IosGroupDetailPage(groupId: groupId, backLabel: parentTitle),
        ),
      );
    }

    Widget buildRow({required bool inPreview}) => IosListRow(
      key: inPreview
          ? null
          : ValueKey('${scope.hostKeyPrefix}_host_group_${group.id}'),
      leading: IosIconTile(icon: IosIcons.folder, color: folderColor),
      title: Text(group.name),
      value: '$count',
      accessory: IosRowAccessory.chevron,
      onTap: inPreview ? null : openDetail,
    );

    final contextActions = <Widget>[
      if (scope.connectGroup != null && count > 0 && !kIsWeb)
        Builder(
          builder: (menuCtx) => CupertinoContextMenuAction(
            trailingIcon: IosIcons.connect,
            onPressed: () {
              Navigator.of(menuCtx).pop();
              scope.connectGroup!(group);
            },
            child: Text(l10n.connectGroup),
          ),
        ),
      if (scope.editGroup != null)
        Builder(
          builder: (menuCtx) => CupertinoContextMenuAction(
            trailingIcon: IosIcons.edit,
            onPressed: () {
              Navigator.of(menuCtx).pop();
              scope.editGroup!(group);
            },
            child: Text(l10n.edit),
          ),
        ),
      if (scope.deleteGroup != null)
        Builder(
          builder: (menuCtx) => CupertinoContextMenuAction(
            isDestructiveAction: true,
            trailingIcon: IosIcons.delete,
            onPressed: () {
              Navigator.of(menuCtx).pop();
              scope.deleteGroup!(group);
            },
            child: Text(l10n.delete),
          ),
        ),
    ];

    final Widget interactiveRow = contextActions.isEmpty
        ? buildRow(inPreview: false)
        : CupertinoContextMenu.builder(
            actions: contextActions,
            builder: (ctx, animation) {
              if (animation.value < CupertinoContextMenu.animationOpensAt) {
                return buildRow(inPreview: false);
              }
              return _IosContextPreviewShell(child: buildRow(inPreview: true));
            },
          );

    return IosSwipeActionCell(
      enabled: !scope.busy,
      leading: [
        if (scope.connectGroup != null && count > 0 && !kIsWeb)
          IosSwipeAction(
            label: l10n.connectGroup,
            icon: IosIcons.connect,
            color: c.tint,
            onTap: () => scope.connectGroup!(group),
          ),
      ],
      trailing: [
        if (scope.deleteGroup != null)
          IosSwipeAction(
            key: ValueKey('ios_group_swipe_delete_${group.id}'),
            label: l10n.delete,
            icon: IosIcons.delete,
            color: c.destructive,
            destructive: true,
            onTap: () => scope.deleteGroup!(group),
          ),
        if (scope.editGroup != null)
          IosSwipeAction(
            key: ValueKey('ios_group_swipe_edit_${group.id}'),
            label: l10n.edit,
            icon: IosIcons.edit,
            color: c.gray,
            onTap: () => scope.editGroup!(group),
          ),
      ],
      child: interactiveRow,
    );
  }
}

/// Wi-Fi 设置范式主机行：
/// - 60pt 行高，36pt 连续曲率 OS 图标块，17pt 主机名 + 13pt mono `user@host:port`
/// - 活跃会话显示 8pt 在线状态点
/// - 点按行 = 直接连接；右侧 `ⓘ` = 打开编辑 Sheet；不显示 `›`
/// - 左滑删除/编辑，右滑 SFTP/收藏，长按 `CupertinoContextMenu`
/// - 保留 `ValueKey('local_host_${host.id}')`
class IosHostRow extends StatelessWidget {
  const IosHostRow({
    super.key,
    required this.host,
    this.onTap,
    this.canWrite = true,
    this.online = false,
    this.leading,
    this.details,
    this.titleTrailing,
    this.onOpenFiles,
  });

  final HostRecord host;
  final bool canWrite;
  final bool online;
  final Widget? leading;
  final Widget? details;
  final Widget? titleTrailing;
  final VoidCallback? onOpenFiles;

  /// 点按行的动作；为空时直接连接（「文件」Tab 改为先选 SFTP / SCP）。
  final VoidCallback? onTap;

  void _copyEndpoint(BuildContext context, IosWorkspaceData scope) {
    if (scope.copyAddress != null) {
      scope.copyAddress!(host);
      return;
    }
    final endpoint = formatIosHostEndpoint(host);
    unawaited(Clipboard.setData(ClipboardData(text: endpoint)));
    IosToast.show(
      context,
      context.l10n.iosCopiedValue(endpoint),
      kind: IosToastKind.success,
    );
  }

  List<Widget> _buildContextActions(
    BuildContext outerContext,
    IosWorkspaceData scope,
    List<WorkspaceAction> hostActions,
  ) {
    final actions = [
      // A custom row provides its own protocol actions bound to the source
      // Vault. A protocol view alone no longer identifies that source.
      if (scope.hostRowBuilder == null && !scope.busy && !kIsWeb)
        for (final protocol in host.protocols)
          if (protocol != host.protocol)
            WorkspaceAction(
              'ios_host_open_with_${protocol.name}_${host.id}',
              outerContext.l10n.mpUiOpenWith(protocol.label),
              hostSessionIcon(protocol),
              () => scope.connect(host.forProtocol(protocol)),
            ),
      ...hostActions,
    ];
    final widgets = <Widget>[];
    var insertedCopy = false;

    void appendCopyAction() {
      if (insertedCopy) return;
      insertedCopy = true;
      widgets.add(
        Builder(
          builder: (menuCtx) => CupertinoContextMenuAction(
            trailingIcon: IosIcons.copy,
            onPressed: () {
              Navigator.of(menuCtx).pop();
              if (outerContext.mounted) {
                _copyEndpoint(outerContext, scope);
              }
            },
            child: Text(outerContext.l10n.iosCopyAddress),
          ),
        ),
      );
    }

    for (final action in actions) {
      if (!action.enabled) continue;
      if (action.destructive) {
        appendCopyAction();
      }
      widgets.add(
        Builder(
          builder: (menuCtx) => CupertinoContextMenuAction(
            isDestructiveAction: action.destructive,
            trailingIcon: normalizeIosRoundedIcon(action.icon),
            onPressed: () {
              Navigator.of(menuCtx).pop();
              unawaited(Future<void>.sync(action.run));
            },
            child: Text(action.label),
          ),
        ),
      );
    }
    appendCopyAction();
    return widgets;
  }

  @override
  Widget build(BuildContext context) {
    final scope = IosWorkspaceScope.of(context);
    final c = IosColors.of(context);
    final l10n = context.l10n;
    final isOnline =
        online || scope.liveHostIds.contains(host.id) || host.online;
    final endpoint = formatIosHostEndpoint(host);
    final canConnect = !scope.busy && !kIsWeb;
    // Files go through the SSH endpoint, whatever the default protocol.
    final canSftp =
        !scope.busy &&
        !kIsWeb &&
        host.supports(HostProtocol.ssh) &&
        (onOpenFiles != null || scope.openFiles != null);

    final rowWidget = IosListRow(
      key: ValueKey('${scope.hostKeyPrefix}_host_${host.id}'),
      minHeight: IosMetrics.hostRowHeight,
      leading: IosIconTile(
        size: IosMetrics.hostIconTile,
        radius: IosMetrics.hostIconTileRadius,
        color: c.fill,
        child:
            leading ??
            ExcludeSemantics(child: HostSystemIcon(host: host, size: 22)),
      ),
      title: Text(host.name),
      titleTrailing: host.isFavorite || isOnline || titleTrailing != null
          ? Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 5,
              children: [
                // A custom trailing slot supplies the Vault's own badges.
                if (titleTrailing != null)
                  titleTrailing!
                else if (host.isFavorite)
                  iosHostFavoriteMark(context, host),
                if (isOnline)
                  IosStatusDot(
                    key: ValueKey('ios_host_online_${host.id}'),
                    color: c.online,
                    size: 8,
                  ),
              ],
            )
          : null,
      subtitle: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          host.isMultiProtocol
              ? Row(
                  children: [
                    Flexible(
                      child: Text(
                        endpoint,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 6),
                    HostProtocolBadges(
                      key: ValueKey('ios_host_protocols_${host.id}'),
                      host: host,
                      dense: true,
                    ),
                  ],
                )
              : Text(endpoint),
          ?details,
        ],
      ),
      monoSubtitle: true,
      accessory: canWrite ? IosRowAccessory.info : IosRowAccessory.none,
      infoKey: ValueKey('ios_host_info_${host.id}'),
      infoSemanticLabel: l10n.edit,
      onInfo: scope.busy || !canWrite ? null : () => scope.edit(host),
      enabled: !scope.busy,
      onTap: canConnect
          ? () {
              HapticFeedback.lightImpact().catchError((Object _) {});
              if (onTap case final onTap?) {
                onTap();
              } else {
                scope.connect(host);
              }
            }
          : null,
    );

    final hostActions = scope.hostActions(host);
    final favorite = hostActions.whereType<IosHostFavoriteAction>().firstOrNull;
    final contextActions = _buildContextActions(context, scope, hostActions);
    final Widget withContextMenu = contextActions.isEmpty
        ? rowWidget
        : CupertinoContextMenu.builder(
            actions: contextActions,
            builder: (ctx, animation) {
              if (animation.value < CupertinoContextMenu.animationOpensAt) {
                return rowWidget;
              }
              return _IosHostPreviewCard(
                host: host,
                endpoint: endpoint,
                isOnline: isOnline,
              );
            },
          );

    return IosSwipeActionCell(
      key: ValueKey('ios_host_swipe_${host.id}'),
      enabled: !scope.busy,
      leading: [
        if (canSftp)
          IosSwipeAction(
            key: ValueKey('ios_host_swipe_sftp_${host.id}'),
            label: 'SFTP',
            icon: IosIcons.sftp,
            color: c.tint,
            onTap:
                onOpenFiles ??
                () => scope.openFiles!(host.forProtocol(HostProtocol.ssh)),
          ),
        if (favorite != null && favorite.enabled) favorite.swipe(context),
      ],
      trailing: !canWrite
          ? const []
          : [
              IosSwipeAction(
                key: ValueKey('ios_host_swipe_delete_${host.id}'),
                label: l10n.delete,
                icon: IosIcons.delete,
                color: c.destructive,
                destructive: true,
                onTap: () => scope.delete(host),
              ),
              IosSwipeAction(
                key: ValueKey('ios_host_swipe_edit_${host.id}'),
                label: l10n.edit,
                icon: IosIcons.edit,
                color: c.gray,
                onTap: () => scope.edit(host),
              ),
            ],
      child: withContextMenu,
    );
  }
}

/// 长按上下文菜单展开时的放大主机预览卡片。
class _IosHostPreviewCard extends StatelessWidget {
  const _IosHostPreviewCard({
    required this.host,
    required this.endpoint,
    required this.isOnline,
  });

  final HostRecord host;
  final String endpoint;
  final bool isOnline;

  @override
  Widget build(BuildContext context) {
    final c = IosColors.of(context);
    return _IosContextPreviewShell(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IosIconTile(
              size: 44,
              radius: 11,
              color: c.fill,
              child: ExcludeSemantics(
                child: HostSystemIcon(host: host, size: 26),
              ),
            ),
            const SizedBox(width: 14),
            Flexible(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          host.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: IosType.headline.copyWith(color: c.label),
                        ),
                      ),
                      if (host.isFavorite) ...[
                        const SizedBox(width: 5),
                        iosHostFavoriteMark(context, host),
                      ],
                      if (isOnline) ...[
                        const SizedBox(width: 6),
                        IosStatusDot(color: c.online, size: 8),
                      ],
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    endpoint,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: IosType.mono.copyWith(color: c.secondaryLabel),
                  ),
                  if (host.tags.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      host.tags.join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: IosType.caption1.copyWith(color: c.tertiaryLabel),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 为 `CupertinoContextMenu` 展开态提供有界尺寸与 26pt 连续曲率圆角背景。
class _IosContextPreviewShell extends StatelessWidget {
  const _IosContextPreviewShell({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = IosColors.of(context);
    final maxWidth = (MediaQuery.sizeOf(context).width - 40).clamp(
      240.0,
      360.0,
    );
    // A Center that fills the height would leave the context menu none.
    return Center(
      heightFactor: 1,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: ClipRSuperellipse(
          borderRadius: BorderRadius.circular(IosMetrics.groupRadius),
          child: Material(
            color: c.cell,
            child: SingleChildScrollView(
              physics: const NeverScrollableScrollPhysics(),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}
