import 'dart:async';
import 'dart:math' as math;

import 'app_menu.dart';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;

import 'app_density.dart';
import 'app_motion.dart';
import 'app_theme.dart';
import 'apple_hig.dart';
import 'mouse_drag_start.dart';
import 'workspace_tab_drag.dart';
import 'tab_throw.dart';
import 'workspace_tab_merge_region.dart';
import 'remote_file_workspace.dart' show FileTabDropTarget;
import '../ssh/file_workspace_controller.dart' show FileWorkspaceController;
import 'visual_platform.dart';
import 'window_caption.dart';
import 'workspace_controls.dart';
import 'workspace_tab_preview.dart';
import 'workspace_menu.dart';
import 'fullscreen_menu.dart';
import 'fullscreen_tabs_peek.dart';
import 'host_system_icon.dart';
import 'wallpaper.dart' show WallpaperTerminalBar, wallpaperTerminalBarTinted;
import 'mcp_activity_panel.dart';
import 'mcp_ui_scope.dart';
import '../desktop/desktop_audio.dart';
import '../domain/models.dart' show HostRecord;
import '../l10n/l10n.dart';
import '../mcp/mcp_ui.dart';
import '../platform/fullscreen.dart';
import '../platform/window_chrome.dart';
import '../platform/window_tab_transfer.dart';

@immutable
class WorkspaceTab {
  const WorkspaceTab({
    required this.id,
    required this.title,
    this.isHome = false,
    this.isConnected = false,
    this.needsAttention = false,
    this.status,
    this.isFile = false,
    this.fileController,
    this.canDetach = true,
    this.canMergeBack = false,
    this.canOpenFiles = true,
    this.canDisconnect = false,
    this.canEndCloudSsh = false,
    this.isCloud = false,
    this.icon,
    this.host,
    this.members = const [],
    this.remoteDevice,
    this.remoteActions = const [],
    this.audio,
  });
  final String id, title;
  final bool isHome, isConnected;

  /// The tab's connection waits on the user (an SSH host key review shown in
  /// its own pane). The tab is not selected for it; the dot where a connected
  /// tab shows in indigo turns yellow instead.
  final bool needsAttention;
  final String? status;
  final bool isFile, canDetach, canOpenFiles;
  final bool canMergeBack;
  final FileWorkspaceController? fileController;
  final bool canDisconnect;
  final bool canEndCloudSsh;
  final bool isCloud;
  final IconData? icon;

  /// The Host this tab is a session of. Its tab shows the same icon as the
  /// Host's card on the home page ([HostSystemIcon]); [icon] is then what is
  /// shown while the Host's operating system is not known.
  final HostRecord? host;
  final List<WorkspaceTab> members;

  /// The remote client this tab connects through or is attached to: shows
  /// the device badge next to the cloud badge (design §13.3, §9).
  final String? remoteDevice;

  /// Take/Release control, Detach and "End on `<device>`" of a tab showing a
  /// session of another device, at the top of the tab's menu.
  final List<WorkspaceAction> remoteActions;

  /// Sound of the tab's remote desktop session.
  final DesktopAudio? audio;

  /// The sound of this tab's sessions: one, or a split group's.
  List<DesktopAudio> get sounds => [
    ?audio,
    for (final member in members) ?member.audio,
  ];
}

/// The crossed speaker of a tab whose remote desktop is muted; a click
/// unmutes where [clickable].
class _TabMuted extends StatelessWidget {
  const _TabMuted({
    required this.tab,
    required this.size,
    required this.color,
    this.clickable = false,
    this.gap = 4,
  });
  final WorkspaceTab tab;
  final double size, gap;
  final Color color;
  final bool clickable;

  static bool _muted(DesktopAudio audio) =>
      audio.muted && audio.state == DesktopSoundState.playing;

  @override
  Widget build(BuildContext context) {
    final sounds = tab.sounds;
    if (sounds.isEmpty) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: Listenable.merge(sounds),
      builder: (context, _) {
        if (!sounds.any(_muted)) return const SizedBox.shrink();
        final icon = Icon(
          Icons.volume_off_outlined,
          key: ValueKey('workspace-tab-muted-${tab.id}'),
          size: size,
          color: color,
          semanticLabel: context.l10n.desktopSoundMuted,
        );
        return Padding(
          padding: EdgeInsetsDirectional.only(start: gap),
          child: !clickable
              ? icon
              : Tooltip(
                  message: context.l10n.desktopSoundUnmute,
                  child: InkResponse(
                    radius: 14,
                    onTap: () {
                      for (final audio in sounds.where(_muted)) {
                        audio.setMuted(false);
                      }
                    },
                    child: SizedBox(
                      width: 24,
                      height: 24,
                      child: Center(child: icon),
                    ),
                  ),
                ),
        );
      },
    );
  }
}

/// Marks [child] as the tab of its session(s) for the MCP `ui_*` tools: an
/// AI client sees and operates a tab only with the access it has to that
/// machine (every machine of a split group). The Home tab belongs to none.
Widget _mcpUiTab(WorkspaceTab tab, Widget child) => tab.isHome
    ? child
    : McpUiScope(
        tags: [
          if (tab.members.isEmpty)
            McpUiTag.frame(tab.id)
          else
            for (final member in tab.members) McpUiTag.frame(member.id),
        ],
        child: child,
      );

/// The dot of a connected tab.
const workspaceTabConnectedColor = AppColors.online;

/// The same dot while the tab's connection waits on the user.
const workspaceTabAttentionColor = Color(0xFFFFCC00);

/// Empty title-bar space kept next to the tabs of a merged title bar
/// (Windows, macOS), where it is the only place that moves the window: about
/// one caption button wide. Tabs scroll, and Home narrows, before it shrinks.
const _windowDragWidth = 48.0;

/// The least of that space a narrow window keeps before Home folds into the
/// tab switcher.
const _windowDragMinWidth = 32.0;

/// The icon in front of a tab's title. A session of a Host shows the Host's
/// home page icon: the operating system mark keeps its own colours and is
/// dimmed while the session is not connected.
class _TabIcon extends StatelessWidget {
  const _TabIcon({required this.tab, required this.size, required this.color});
  final WorkspaceTab tab;
  final double size;

  /// Colour of a plain glyph, which is how the tab shows its state.
  final Color color;

  @override
  Widget build(BuildContext context) {
    final glyph =
        tab.icon ??
        (tab.isHome
            ? Icons.home_outlined
            : tab.isFile
            ? Icons.folder_outlined
            : Icons.terminal);
    final host = tab.host;
    if (host == null) {
      final plain = Icon(glyph, size: size, color: color);
      if (tab.remoteDevice == null) return plain;
      return Stack(
        clipBehavior: Clip.none,
        children: [
          plain,
          Positioned(
            right: -3,
            bottom: -3,
            child: DecoratedBox(
              key: ValueKey('workspace-tab-remote-badge-${tab.id}'),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surface,
                borderRadius: BorderRadius.circular(size),
              ),
              child: Padding(
                padding: const EdgeInsets.all(1),
                child: Icon(
                  Icons.devices_outlined,
                  size: size * .55,
                  color: context.palette.hostBlue,
                ),
              ),
            ),
          ),
        ],
      );
    }
    final icon = HostSystemIcon(
      host: host,
      cloud: tab.isCloud,
      device: tab.remoteDevice,
      size: size,
      plain: true,
      fallbackIcon: glyph,
      fallbackColor: color,
    );
    return host.detectedOperatingSystem != null && !tab.isConnected
        ? Opacity(opacity: .55, child: icon)
        : icon;
  }
}

enum _TabCommand {
  disconnect,
  close,
  endCloudSsh,
  closeOthers,
  duplicate,
  splitHorizontal,
  splitVertical,
  sound,
  detach,
  mergeBack,
  copyLogin,
  properties,
  sftp,
  scp,
}

class WorkspaceTabBar extends StatelessWidget {
  const WorkspaceTabBar({
    super.key,
    required this.tabs,
    required this.selectedId,
    required this.onSelect,
    required this.onClose,
    this.onEndCloudSsh,
    this.previewBuilder,
    this.onHoverTab,
    this.onNewWindow,
    this.supportsNewWindow = false,
    this.onReorder,
    this.onSplit,
    this.onDetach,
    this.onMergeBack,
    this.onMergeHover,
    this.windowOwner,
    this.onCopyLogin,
    this.onProperties,
    this.onCloseOthers,
    this.onDuplicate,
    this.dragScope = 'workspace',
    this.leading,
    this.actions = const [],
    this.homeMenuActions = const [],
    this.onSearch,
    this.onToggleTools,
    this.onSftp,
    this.onScp,
    this.groups = const [],
    this.groupSelections = const {},
    this.onUnsplit,
    this.onDisconnect,
    this.onOpenMcpSettings,
    this.terminalBackground,
    this.backgroundColor,
  });
  final WorkspacePreviewBuilder? previewBuilder;
  final ValueChanged<String?>? onHoverTab;
  final List<WorkspaceTab> tabs;
  final List<List<String>> groups;
  final Map<String, String> groupSelections;
  final ValueChanged<String>? onUnsplit;
  final ValueChanged<String>? onDisconnect;
  final String selectedId;
  final ValueChanged<String> onSelect, onClose;
  final ValueChanged<String>? onEndCloudSsh;
  final VoidCallback? onNewWindow;
  final bool supportsNewWindow;

  /// A null destination appends after the last SSH tab. Home is never moved.
  final void Function(String tabId, String? beforeId)? onReorder;
  final void Function(String tabId, Axis axis)? onSplit;

  /// `dropPosition` is in physical pixels relative to the Flutter view.
  final void Function(String tabId, {Offset? dropPosition})? onDetach;
  final void Function(String tabId, {Offset? dropPosition})? onMergeBack;
  final void Function(String tabId, Offset? position)? onMergeHover;
  final Object? windowOwner;
  final ValueChanged<String>? onProperties, onCloseOthers;

  /// Copies the sign-in details of the tab's Host. Offered on tabs that are
  /// a session of a Host ([WorkspaceTab.host]), right above Properties.
  final ValueChanged<String>? onCopyLogin;
  final ValueChanged<String>? onDuplicate;
  final String dragScope;
  final Widget? leading;
  final List<Widget> actions;
  final List<WorkspaceAction> homeMenuActions;
  final VoidCallback? onSearch, onToggleTools;
  final ValueChanged<String>? onSftp, onScp;

  /// Opens Settings › AI / MCP (from the AI activity panel).
  final VoidCallback? onOpenMcpSettings;

  /// Background color of the terminal the selected tab shows right under
  /// the bar, or null while that page is not a terminal (Home, a file
  /// manager, a remote desktop, a tab that is still connecting).
  ///
  /// Over a whole-window wallpaper the bar then takes the terminal's color
  /// overlay instead of the window's ([WallpaperTerminalBar]) and draws its
  /// tabs and buttons in the dark palette, so they read on it in the light
  /// theme too. Menus and panels opened from the bar keep the app theme.
  final Color? terminalBackground;

  /// The opaque surface covering the selected session while it connects.
  /// Uses the page's palette rather than the terminal wallpaper palette.
  final Color? backgroundColor;

  List<WorkspaceTab> get _displayTabs {
    final byId = {for (final tab in tabs) tab.id: tab};
    final membership = <String, List<WorkspaceTab>>{};
    for (final ids in groups) {
      final members = [
        for (final id in ids)
          if (byId[id] != null && !byId[id]!.isHome) byId[id]!,
      ];
      if (members.length > 1) {
        for (final member in members) {
          membership[member.id] = members;
        }
      }
    }
    final emitted = <String>{};
    return [
      for (final tab in tabs)
        if (membership[tab.id] case final members?) ...[
          if (emitted.add(members.first.id))
            WorkspaceTab(
              id: members.first.id,
              title: '${members.first.title} +${members.length - 1}',
              icon: Icons.space_dashboard_outlined,
              isConnected: members.every((member) => member.isConnected),
              needsAttention: members.any((member) => member.needsAttention),
              status: currentL10n.countCount2Connected(
                members.where((member) => member.isConnected).length,
                members.length,
              ),
              canDetach: false,
              canOpenFiles: false,
              members: members,
            ),
        ] else
          tab,
    ];
  }

  String _selectionFor(WorkspaceTab tab) =>
      tab.members.any((member) => member.id == selectedId)
      ? selectedId
      : tab.members.any((member) => member.id == groupSelections[tab.id])
      ? groupSelections[tab.id]!
      : tab.id;

  bool _isSelected(WorkspaceTab tab) =>
      tab.id == selectedId ||
      tab.members.any((member) => member.id == selectedId);

  Widget _moreTabsButton(
    BuildContext context,
    WindowBarMetrics bar,
    List<WorkspaceTab> menuTabs,
  ) {
    final palette = context.palette;
    return SizedBox(
      width: bar.actionWidth,
      height: bar.height,
      child: PopupMenuButton<String>(
        key: const ValueKey('workspace-more-tabs-button'),
        tooltip: context.l10n.moreWorkspaceTabs,
        // Only the trigger follows the bar; the menu keeps the app theme.
        icon: Icon(
          Icons.filter_none,
          size: bar.dense ? 17 : 21,
          color: _BarChrome.of(context).theme.colorScheme.onSurfaceVariant,
        ),
        padding: EdgeInsets.zero,
        position: PopupMenuPosition.under,
        shape: workspaceMenuBorder(context),
        clipBehavior: Clip.antiAlias,
        popUpAnimationStyle: AppMotion.menuStyle(context),
        onCanceled: () => onHoverTab?.call(null),
        onSelected: (id) {
          onHoverTab?.call(null);
          if (tabs.any((tab) => tab.id == id)) onSelect(id);
        },
        itemBuilder: (context) => [
          for (final tab in menuTabs)
            PopupMenuItem<String>(
              value: _selectionFor(tab),
              padding: EdgeInsets.zero,
              height: appMenuItemHeight(context),
              child: _previewTarget(
                tab,
                inMenu: true,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minHeight: appMenuItemHeight(context),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    child: Row(
                      children: [
                        _TabIcon(
                          tab: tab,
                          size: appMenuIconSize(context),
                          color: tab.isConnected
                              ? palette.accentText
                              : palette.muted,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            tab.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        _TabMuted(tab: tab, size: 16, color: palette.muted),
                        if (_isSelected(tab)) const Icon(Icons.check, size: 16),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _previewTarget(
    WorkspaceTab tab, {
    required Widget child,
    bool inMenu = false,
  }) => _mcpUiTab(
    tab,
    WorkspaceTabPreviewTarget(
      key: ValueKey('workspace-tab-preview-target-${tab.id}'),
      title: tab.title,
      onHover: inMenu && onHoverTab != null
          ? (hover) => onHoverTab?.call(hover ? _selectionFor(tab) : null)
          : null,
      preview: (context) =>
          previewBuilder?.call(context, _selectionFor(tab)) ??
          Center(
            child: AppMenuLabel(
              tab.icon ??
                  (tab.isHome
                      ? Icons.home_outlined
                      : tab.isFile
                      ? Icons.folder_outlined
                      : Icons.terminal),
              tab.status ??
                  (tab.isHome
                      ? tab.title
                      : tab.isConnected
                      ? context.l10n.connected
                      : context.l10n.notConnected),
            ),
          ),
      child: child,
    ),
  );

  void _closeTab(WorkspaceTab tab) {
    if (tab.members.isEmpty) {
      onClose(tab.id);
      return;
    }
    for (final member in tab.members) {
      onClose(member.id);
    }
  }

  Future<void> _groupMenu(
    BuildContext context,
    WorkspaceTab tab,
    Offset position,
  ) async {
    final activeId = _selectionFor(tab);
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final point = overlay.globalToLocal(position);
    final action = await showMenu<String>(
      popUpAnimationStyle: AppMotion.menuStyle(context),
      context: context,
      shape: workspaceMenuBorder(context),
      clipBehavior: Clip.antiAlias,
      position: RelativeRect.fromRect(
        Rect.fromPoints(point, point),
        Offset.zero & overlay.size,
      ),
      items: [
        for (final member in tab.members)
          appMenuItem(
            context,
            value: 'select:${member.id}',
            child: AppMenuLabel(
              member.icon ??
                  (member.isFile ? Icons.folder_outlined : Icons.terminal),
              member.title,
              subtitle:
                  member.status ??
                  (member.isConnected
                      ? context.l10n.connected
                      : context.l10n.notConnected),
            ),
          ),
        const PopupMenuDivider(height: 8),
        if (onDisconnect != null &&
            tab.members.any(
              (m) => m.id == _selectionFor(tab) && m.canDisconnect,
            ))
          appMenuItem(
            context,
            value: 'disconnect',
            child: AppMenuLabel(Icons.link_off, context.l10n.disconnect),
          ),
        if (onUnsplit != null)
          appMenuItem(
            context,
            value: 'unsplit',
            child: AppMenuLabel(
              Icons.call_split,
              context.l10n.unsplitCurrentPane,
            ),
          ),
        appMenuItem(
          context,
          value: 'close',
          child: AppMenuLabel(
            Icons.close_fullscreen,
            context.l10n.closeThisSplitGroup,
          ),
        ),
        if (onEndCloudSsh != null &&
            tab.members.any((member) => member.id == activeId && member.canEndCloudSsh,
            ))
          _endCloudSshMenuItem(context, 'endCloudSsh'),
      ],
    );
    if (!context.mounted || action == null) return;
    if (action.startsWith('select:')) onSelect(action.substring(7));
    if (action == 'unsplit') onUnsplit?.call(_selectionFor(tab));
    if (action == 'disconnect') onDisconnect?.call(_selectionFor(tab));
    if (action == 'close') _closeTab(tab);
    if (action == 'endCloudSsh') onEndCloudSsh?.call(activeId);
  }

  PopupMenuItem<T> _endCloudSshMenuItem<T>(BuildContext context, T value) =>
      appMenuItem(
        context,
        value: value,
        child: AppMenuLabel(
          Icons.cloud_off_outlined,
          context.l10n.cloudSshCloseWindow,
          color: Theme.of(context).colorScheme.error,
        ),
      );

  Future<void> _menu(
    BuildContext context,
    WorkspaceTab tab,
    Offset position,
  ) async {
    onSelect(tab.id);
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final localPosition = overlay.globalToLocal(position);
    // Tab commands, or a remote action of the tab.
    final selected = await showMenu<Object>(
      popUpAnimationStyle: AppMotion.menuStyle(context),
      context: context,
      shape: workspaceMenuBorder(context),
      clipBehavior: Clip.antiAlias,
      position: RelativeRect.fromRect(
        Rect.fromPoints(localPosition, localPosition),
        Offset.zero & overlay.size,
      ),
      items: [
        for (final action in tab.remoteActions)
          appMenuItem<Object>(
            context,
            key: ValueKey('tab_remote_${action.id}'),
            value: action,
            enabled: action.enabled,
            child: AppMenuLabel(
              action.icon,
              action.label,
              color: action.destructive
                  ? Theme.of(context).colorScheme.error
                  : null,
            ),
          ),
        if (tab.remoteActions.isNotEmpty) const PopupMenuDivider(height: 8),
        if (tab.audio case final audio?
            when audio.state == DesktopSoundState.playing) ...[
          appMenuItem(
            context,
            key: const ValueKey('tab_sound'),
            value: _TabCommand.sound,
            child: AppMenuLabel(
              audio.muted
                  ? Icons.volume_off_outlined
                  : Icons.volume_up_outlined,
              audio.muted
                  ? context.l10n.desktopSoundUnmute
                  : context.l10n.desktopSoundMute,
            ),
          ),
          const PopupMenuDivider(height: 8),
        ],
        if (!tab.isFile && onDisconnect != null && tab.canDisconnect)
          appMenuItem(
            context,
            value: _TabCommand.disconnect,
            child: AppMenuLabel(Icons.link_off, context.l10n.disconnect),
          ),
        if (!tab.isFile && tab.canOpenFiles && onSftp != null)
          appMenuItem(
            context,
            value: _TabCommand.sftp,
            enabled: tab.isConnected,
            child: AppMenuLabel(
              Icons.folder_open_outlined,
              context.l10n.sftpFileManager,
            ),
          ),
        if (!tab.isFile && tab.canOpenFiles && onScp != null)
          appMenuItem(
            context,
            value: _TabCommand.scp,
            enabled: tab.isConnected,
            child: AppMenuLabel(Icons.sync_alt, context.l10n.scpFileManager),
          ),
        if (!tab.isFile && tab.canOpenFiles && (onSftp != null || onScp != null))
          const PopupMenuDivider(height: 8),
        if (onDuplicate != null)
          appMenuItem(
            context,
            value: _TabCommand.duplicate,
            child: AppMenuLabel(Icons.content_copy, context.l10n.duplicateTab),
          ),
        appMenuItem(
          context,
          value: _TabCommand.close,
          child: AppMenuLabel(
            Icons.close,
            tab.canEndCloudSsh
                ? context.l10n.cloudSshCloseLocalTab
                : context.l10n.closeTab,
          ),
        ),
        if (onEndCloudSsh != null && tab.canEndCloudSsh)
          _endCloudSshMenuItem(context, _TabCommand.endCloudSsh),
        appMenuItem(
          context,
          value: _TabCommand.closeOthers,
          enabled: tabs
              .where((value) => !value.isHome && value.id != tab.id)
              .isNotEmpty,
          child: AppMenuLabel(
            Icons.playlist_remove,
            context.l10n.closeOtherTabs,
          ),
        ),
        if (onSplit != null) ...[
          const PopupMenuDivider(height: 8),
          appMenuItem(
            context,
            value: _TabCommand.splitHorizontal,
            child: AppMenuLabel(
              Icons.view_week_outlined,
              context.l10n.splitLeftRight,
            ),
          ),
          appMenuItem(
            context,
            value: _TabCommand.splitVertical,
            child: AppMenuLabel(
              Icons.splitscreen_outlined,
              context.l10n.splitTopBottom,
            ),
          ),
        ],
        if (supportsNewWindow && tab.canDetach && onDetach != null)
          appMenuItem(
            context,
            value: _TabCommand.detach,
            child: AppMenuLabel(
              Icons.open_in_new,
              context.l10n.moveToNewWindow,
            ),
          ),
        if (tab.canMergeBack && onMergeBack != null)
          appMenuItem(
            context,
            value: _TabCommand.mergeBack,
            child: AppMenuLabel(Icons.tab, context.l10n.mergeTabBackToWindow),
          ),
        if (onProperties != null || (onCopyLogin != null && tab.host != null))
          const PopupMenuDivider(height: 8),
        if (onCopyLogin != null && tab.host != null)
          appMenuItem(
            context,
            key: const ValueKey('tab_copy_login'),
            value: _TabCommand.copyLogin,
            child: AppMenuLabel(Icons.key_outlined, context.l10n.copyLoginInfo),
          ),
        if (onProperties != null)
          appMenuItem(
            context,
            value: _TabCommand.properties,
            child: AppMenuLabel(Icons.info_outline, context.l10n.properties),
          ),
      ],
    );
    if (!context.mounted || selected == null) return;
    if (selected is WorkspaceAction) {
      unawaited(Future.sync(selected.run));
      return;
    }
    switch (selected as _TabCommand) {
      case _TabCommand.disconnect:
        onDisconnect?.call(tab.id);
      case _TabCommand.sftp:
        onSftp?.call(tab.id);
      case _TabCommand.scp:
        onScp?.call(tab.id);
      case _TabCommand.duplicate:
        onDuplicate?.call(tab.id);
      case _TabCommand.close:
        onClose(tab.id);
      case _TabCommand.endCloudSsh:
        onEndCloudSsh?.call(tab.id);
      case _TabCommand.closeOthers:
        if (onCloseOthers != null) {
          onCloseOthers!(tab.id);
        } else {
          for (final other in tabs.where(
            (value) => !value.isHome && value.id != tab.id,
          )) {
            onClose(other.id);
          }
        }
      case _TabCommand.splitHorizontal:
        onSplit?.call(tab.id, Axis.horizontal);
      case _TabCommand.splitVertical:
        onSplit?.call(tab.id, Axis.vertical);
      case _TabCommand.sound:
        tab.audio?.setMuted(!tab.audio!.muted);
      case _TabCommand.detach:
        onDetach?.call(tab.id);
      case _TabCommand.mergeBack:
        onMergeBack?.call(tab.id);
      case _TabCommand.copyLogin:
        onCopyLogin?.call(tab.id);
      case _TabCommand.properties:
        onProperties?.call(tab.id);
    }
  }

  /// Opens the same menu a secondary click shows: the split-group menu for a
  /// grouped tab, otherwise the per-tab menu. Home has no context menu.
  void _contextMenu(BuildContext context, WorkspaceTab tab, Offset position) {
    if (tab.isHome) return;
    tab.members.isEmpty
        ? _menu(context, tab, position)
        : _groupMenu(context, tab, position);
  }

  /// Touch long-press menu: haptic confirmation like any Android long-press,
  /// then exactly the secondary-click menu at the finger.
  void _longPressMenu(BuildContext context, WorkspaceTab tab, Offset position) {
    unawaited(Feedback.forLongPress(context));
    _contextMenu(context, tab, position);
  }

  bool _isLiveTab(String id) => tabs.any((tab) => tab.id == id && !tab.isHome);

  void _returnPane(String id, WorkspaceTab? before) {
    // A group occupies its earliest member's slot in the tab order. If that
    // member leaves, keep the rest of the group from jumping past other tabs.
    final group = groups.firstWhere((ids) => ids.contains(id));
    final source = tabs.indexWhere((tab) => tab.id == id);
    final sibling = tabs.indexWhere(
      (tab) => !tab.isHome && tab.id != id && group.contains(tab.id),
    );
    var destination = before?.id;
    if (before != null && before.members.isNotEmpty) {
      // The pane naming the group can itself land in front of the group.
      final ids = before.members.map((tab) => tab.id).toSet()..remove(id);
      destination = tabs.firstWhere((tab) => ids.contains(tab.id)).id;
    }
    onUnsplit!(id);
    if (sibling > source + 1) onReorder?.call(tabs[sibling].id, id);
    onReorder?.call(id, destination);
  }

  /// A tab drag only reorders. A handle drag first releases the live pane
  /// from its group, just like Unsplit. The compact switcher has no slots.
  Widget _stripDropTarget(
    Widget child,
    ColorScheme colors, {
    WorkspaceTab? before,
    bool panesOnly = false,
  }) {
    bool accepts(WorkspaceTabDragData data) {
      if (data.scope != dragScope || !_isLiveTab(data.tabId)) return false;
      if (!data.fromPaneHandle) {
        return !panesOnly && onReorder != null && data.tabId != before?.id;
      }
      return onUnsplit != null &&
          groups.any(
            (ids) =>
                ids.contains(data.tabId) &&
                ids.any((id) => id != data.tabId && _isLiveTab(id)),
          );
    }

    return DragTarget<WorkspaceTabDragData>(
      onWillAcceptWithDetails: (details) => accepts(details.data),
      onAcceptWithDetails: (details) {
        // The session may have closed or left the split during the drag.
        final data = details.data;
        if (!accepts(data)) return;
        if (data.fromPaneHandle) {
          _returnPane(data.tabId, before);
        } else {
          onReorder?.call(data.tabId, before?.id);
        }
      },
      builder: (context, candidates, _) => DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: before == null
            ? BoxDecoration(
                color: candidates.isEmpty
                    ? null
                    : colors.primary.withValues(alpha: .2),
              )
            : BoxDecoration(
                border: Border(
                  left: BorderSide(
                    color: candidates.isEmpty
                        ? Colors.transparent
                        : colors.primary,
                    width: 2,
                  ),
                ),
              ),
        child: child,
      ),
    );
  }

  /// Whether the SSH tab strip around [strip] currently overflows, i.e. a
  /// horizontal finger swipe has somewhere to scroll.
  static bool _stripScrolls(BuildContext strip) {
    if (!strip.mounted) return false;
    final position = Scrollable.maybeOf(strip)?.position;
    return position != null &&
        position.hasContentDimensions &&
        position.maxScrollExtent > position.minScrollExtent;
  }

  /// While a finger carries a tab along the strip, holding it near either end
  /// of the strip reveals the hidden tabs so any reorder slot is reachable.
  static void _autoScrollStrip(BuildContext strip, DragUpdateDetails details) {
    if (!strip.mounted) return;
    final scrollable = Scrollable.maybeOf(strip);
    final box = scrollable?.context.findRenderObject();
    if (scrollable == null || box is! RenderBox || !box.hasSize) return;
    final position = scrollable.position;
    if (!position.hasContentDimensions) return;
    final rect = box.localToGlobal(Offset.zero) & box.size;
    final point = details.globalPosition;
    if (point.dy < rect.top || point.dy > rect.bottom) return;
    const zone = 40.0, step = 12.0;
    final delta = point.dx < rect.left + zone
        ? -step
        : point.dx > rect.right - zone
        ? step
        : 0.0;
    final target = (position.pixels + delta).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (target != position.pixels) position.jumpTo(target);
  }

  Widget _tab(
    BuildContext context,
    WorkspaceTab tab,
    WindowBarMetrics bar, {
    double homeWidth = 136,
    double sessionWidth = 192,
  }) {
    final colors = Theme.of(context).colorScheme;
    final palette = context.palette;
    final chrome = _BarChrome.of(context);
    final selected = _isSelected(tab);
    // Touch platforms: a finger moves the tab at once (see
    // [_WorkspaceTabTouchDraggable]) and a stationary long-press opens the
    // secondary-click menu. Desktop mouse handling is unchanged.
    final mobile = switch (Theme.of(context).platform) {
      TargetPlatform.android || TargetPlatform.iOS => true,
      _ => false,
    };
    Widget tabBody(BuildContext tabContext) => Semantics(
      container: true,
      excludeSemantics: tab.isHome,
      explicitChildNodes: true,
      button: true,
      label: tab.isHome
          ? tab.title
          : context.l10n.tabSemanticsLabel(
              tab.title,
              tab.status ??
                  (tab.isConnected
                      ? context.l10n.tabSemanticsConnected
                      : context.l10n.tabSemanticsDisconnected),
              selected
                  ? context.l10n.tabSemanticsActive
                  : context.l10n.tabSemanticsInactive,
            ),
      onTap: () => onSelect(_selectionFor(tab)),
      // TalkBack/VoiceOver double-tap-and-hold reaches the same menu.
      onLongPress: tab.isHome || !mobile
          ? null
          : () {
              final box = tabContext.findRenderObject();
              if (box is! RenderBox || !box.hasSize) return;
              _contextMenu(
                context,
                tab,
                box.localToGlobal(box.size.center(Offset.zero)),
              );
            },
      selected: selected,
      child: GestureDetector(
        onSecondaryTapDown: tab.isHome
            ? null
            : (event) => _contextMenu(context, tab, event.globalPosition),
        onTertiaryTapUp: tab.isHome ? null : (_) => _closeTab(tab),
        // Wins the arena only if the finger stays within touch slop for the
        // long-press timeout; any earlier motion goes to the tab drag or the
        // strip scroll instead.
        onLongPressStart: tab.isHome || !mobile
            ? null
            : (details) => _longPressMenu(context, tab, details.globalPosition),
        // The chip is 32 high in the 48 high touch bar: a finger beside it
        // still picks the tab. Screen readers have the node around this.
        behavior: mobile ? HitTestBehavior.opaque : null,
        onTap: mobile ? () => onSelect(_selectionFor(tab)) : null,
        excludeFromSemantics: mobile,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            tab.isHome && homeMenuActions.isEmpty ? 8 : 2,
            bar.tabInset,
            2,
            bar.tabInset,
          ),
          // Only the chip: the tab's menu opens from [context], above this,
          // and keeps the app theme.
          child: Theme(
            data: chrome.theme,
            child: _TabSurfaceChip(
              tab: tab,
              bar: bar,
              palette: chrome.palette,
              colors: chrome.theme.colorScheme,
              selected: selected,
              mobile: mobile,
              width: tab.isHome ? homeWidth : sessionWidth,
              labelledByParent: true,
              onTap: () => onSelect(_selectionFor(tab)),
              onClose: () => _closeTab(tab),
            ),
          ),
        ),
      ),
    );
    Widget content = Builder(builder: tabBody);
    // A tab stands for its session(s) for the MCP ui_* tools, like the pane.
    content = _mcpUiTab(tab, content);
    if (tab.fileController case final controller?) {
      content = FileTabDropTarget(controller: controller, child: content);
    }
    if (tab.members.isNotEmpty) {
      content = Tooltip(
        message: tab.members
            .map(
              (member) =>
                  '${member.title} · ${member.status ?? (member.isConnected ? context.l10n.connected : context.l10n.notConnected)}',
            )
            .join('\n'),
        child: KeyedSubtree(
          key: ValueKey('workspace-group-${tab.members.first.id}'),
          child: content,
        ),
      );
    }
    if (tab.isHome) return content;
    // The chip, and so its close button, is lower than a finger's target:
    // the bar's whole height at the chip's end closes the tab.
    if (mobile) {
      content = Stack(
        children: [
          content,
          PositionedDirectional(
            end: 0,
            top: 0,
            bottom: 0,
            width: 48,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              excludeFromSemantics: true,
              onTap: () => _closeTab(tab),
              onLongPressStart: (details) =>
                  _longPressMenu(context, tab, details.globalPosition),
            ),
          ),
        ],
      );
    }
    // Where the tab is thrown from when it moves to a window of its own.
    content = WorkspaceTabMergeAnchor(
      id: tab.id,
      child: TabThrowAnchor(id: tab.id, child: content),
    );
    final data = WorkspaceTabDragData(
      tabId: _selectionFor(tab),
      scope: dragScope,
    );
    final feedback = Material(
      elevation: 10,
      color: palette.isDark ? palette.surfaceSoft : palette.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppDensity.of(context).radiusMd),
      ),
      child: SizedBox(
        width: sessionWidth,
        height: bar.tabHeight,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              _TabIcon(
                tab: tab,
                size: bar.iconSize,
                color: tab.isConnected
                    ? colors.primary
                    : colors.onSurfaceVariant,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  tab.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: bar.dense ? WindowBarMetrics.denseLabelSize : 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    final draggable = mobile
        // Builder: a context inside the strip's Scrollable, stable for the
        // lifetime of the draggable (the recognizer is created only once).
        ? Builder(
            builder: (strip) => _WorkspaceTabTouchDraggable(
              data: data,
              feedback: Transform.translate(
                offset: const Offset(16, -48),
                child: feedback,
              ),
              dragAnchorStrategy: pointerDragAnchorStrategy,
              stripScrolls: () => _stripScrolls(strip),
              onDragUpdate: (details) => _autoScrollStrip(strip, details),
              childWhenDragging: Opacity(opacity: .35, child: content),
              child: content,
            ),
          )
        : WorkspaceTabDraggable(
            data: data,
            feedback: feedback,
            onDropOutside: tab.canMergeBack && onMergeBack != null
                ? (position) => onMergeBack!(tab.id, dropPosition: position)
                : supportsNewWindow && tab.canDetach && onDetach != null
                ? (position) => onDetach!(tab.id, dropPosition: position)
                : null,
            onDragPosition: tab.canMergeBack && onMergeHover != null
                ? (position) => onMergeHover!(tab.id, position)
                : windowOwner != null && tab.canDetach
                ? (position) => unawaited(
                    WindowTabTransfer.instance.hover(windowOwner!, position),
                  )
                : null,
            childWhenDragging: Opacity(opacity: .35, child: content),
            child: content,
          );
    return _stripDropTarget(draggable, colors, before: tab);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final chrome = WindowChromeScope.of(context);
    final visibleTabs = _displayTabs;
    return ListenableBuilder(
      listenable: Listenable.merge([chrome, FullscreenController.instance]),
      builder: (context, _) {
        // Android fullscreen keeps the strip out of the layout (Home still
        // shows it as the way out). The pane handle can drop it down as a
        // temporary overlay without resizing any terminal or desktop.
        //
        // Windows (and Linux browsers) do the same with the mouse: the strip
        // slides down while the pointer rests on the top screen edge. macOS
        // keeps its strip, since that edge reveals the system menu bar.
        final platform = Theme.of(context).platform;
        final hover =
            platform == TargetPlatform.windows ||
            platform == TargetPlatform.linux;
        if ((hover ||
                platform == TargetPlatform.android ||
                platform == TargetPlatform.iOS) &&
            FullscreenController.instance.enabled &&
            !tabs.any((tab) => tab.isHome && tab.id == selectedId)) {
          return FullscreenTabsOverlay(
            hover: hover,
            builder: (overlayContext) =>
                _bar(
                  overlayContext,
                  chrome,
                  colors,
                  visibleTabs,
                  overPane: true,
                ),
          );
        }
        return _bar(context, chrome, colors, visibleTabs);
      },
    );
  }

  Widget _bar(
    BuildContext context,
    WindowChromeController chrome,
    ColorScheme colors,
    List<WorkspaceTab> visibleTabs, {
    bool overPane = false,
  }) {
    final palette = context.palette;
    final customCaption = chrome.supported && chrome.state.customFrame;
    final mergedTitlebar =
        customCaption ||
        (chrome.supported &&
            (chrome.state.leadingInset > 0 ||
                (chrome.state.enabled &&
                    Theme.of(context).platform == TargetPlatform.macOS)));
    final bar = WindowBarMetrics.of(context, chrome);
    // A desktop browser draws the Windows bar, only without the window
    // buttons and the drag area: a page has no window of its own.
    final windowsBar = customCaption || (isBrowserVisual && bar.dense);
    // Dense native-height bar: Windows custom-caption buttons stay flush with
    // caption controls; macOS unified titlebar uses rounded toolbar buttons.
    Widget sized(Widget row) => !bar.dense
        ? row
        : IconButtonTheme(
            data: IconButtonThemeData(
              style: windowsBar
                  ? IconButton.styleFrom(
                      padding: EdgeInsets.zero,
                      iconSize: 18,
                      minimumSize: Size(bar.actionWidth, bar.height),
                      maximumSize: Size(bar.actionWidth, bar.height),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      visualDensity: VisualDensity.standard,
                      shape: const RoundedRectangleBorder(),
                    )
                  : IconButton.styleFrom(
                      padding: EdgeInsets.zero,
                      iconSize: 17,
                      minimumSize: Size(bar.actionWidth - 4, bar.tabHeight),
                      maximumSize: Size(bar.actionWidth - 4, bar.tabHeight),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      visualDensity: VisualDensity.compact,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(
                          AppDensity.of(context).radiusMd,
                        ),
                      ),
                    ),
            ),
            child: row,
          );
    // The bar has no surface of its own: the window canvas, and a
    // whole-window wallpaper with it, runs on behind the tabs, which sit on
    // it as blocks (a unified title bar). No fill, no blur, no bottom rule.
    // Above a terminal the wallpaper behind it is under the terminal's color
    // overlay instead of the window's, like the page below; what the bar
    // draws then uses the dark palette. Dropped down over a fullscreen pane
    // the bar is opaque instead: live terminal or desktop content never
    // shows through it.
    final tinted =
        !overPane &&
        backgroundColor == null &&
        terminalBackground != null &&
        wallpaperTerminalBarTinted(context);
    Widget surface(Widget child) => overPane
        ? Material(color: backgroundColor ?? palette.background, child: child)
        : WallpaperTerminalBar(
            terminalBackground: terminalBackground,
            backgroundColor: backgroundColor,
            child: Material(type: MaterialType.transparency, child: child),
          );
    return surface(
      _BarChrome(
        theme: tinted ? darkAppThemeOf(context) : Theme.of(context),
        child: SizedBox(
        key: const ValueKey('workspace_navigation_bar'),
        height: bar.height,
        child: _TabBarLayout(
          builder: (context, barConstraints, widthLock) {
            final homeWidth = barConstraints.maxWidth < 380 ? 96.0 : 112.0;
            return sized(
              Row(
                children: [
                  if (chrome.state.leadingInset > 0)
                    SizedBox(width: chrome.state.leadingInset),
                  if (leading case final leading?) _InBarChrome(child: leading),
                  // The menu is its own control in front of the Home tab, on
                  // every platform and in the compact Android switcher too.
                  if (homeMenuActions.isNotEmpty)
                    _WorkspaceMenuButton(
                      actions: homeMenuActions,
                      metrics: bar,
                    ),
                  Expanded(
                    child: WorkspaceTabMergeRegion(
                        owner: windowOwner,
                        tabs: [
                          for (final tab in visibleTabs)
                            if (!tab.isHome) tab.id,
                        ],
                        onReorder: onReorder,
                        builder: (context, tabConstraints) {
                        // Use logical display width after toolbar actions and
                        // system insets, so Android density and split-screen
                        // changes follow the same four-tab threshold. The
                        // menu button sits outside [tabConstraints]; it is
                        // part of the Home slot the threshold counts.
                        final menuWidth = homeMenuActions.isEmpty
                            ? 0.0
                            : _WorkspaceMenuButton.slotWidth(bar);
                        final homeSlot = barConstraints.maxWidth < 380
                            ? 110.0
                            : 128.0;
                        // The look, not the device: a browser on an iPhone
                        // or iPad shows the Android switcher, a browser on a
                        // Mac or on Linux the Windows strip.
                        final platform = visualPlatformOf(context);
                        final compact =
                            tabConstraints.maxWidth + menuWidth <
                            homeSlot + 3 * 152;
                        Widget switcher(Widget child) =>
                            _stripDropTarget(child, colors, panesOnly: true);
                        if (platform == TargetPlatform.android && compact) {
                          return switcher(
                            _CompactWorkspaceTabs(bar: this, metrics: bar),
                          );
                        }
                        if (platform == TargetPlatform.iOS && compact) {
                          return switcher(_CompactWorkspaceTabs(
                            bar: this,
                            metrics: bar,
                            strip: _HorizontalTabStrip(
                              child: Row(
                                children: [
                                  for (final tab in visibleTabs)
                                    _tab(
                                      context,
                                      tab,
                                      bar,
                                      homeWidth: homeWidth,
                                    ),
                                ],
                              ),
                            ),
                          ));
                        }
                        final windows = platform == TargetPlatform.windows;
                        final homeTabs = visibleTabs.where((tab) => tab.isHome,
                          );
                        final sessionTabs = visibleTabs
                            .where((tab) => !tab.isHome)
                            .toList();
                        final homePadding = homeMenuActions.isEmpty
                            ? 10.0
                            : 4.0;
                        final minHomeWidth = windows && !bar.dense
                            ? 45.0
                            : 44.0;
                        // The tab switcher (and its previews) is there while
                        // a session tab is open; Home alone has nothing to
                        // switch to.
                        final switcherSpace = sessionTabs.isNotEmpty
                            ? bar.actionWidth
                            : 0.0;
                        final minHomeSlot = homeTabs.isEmpty
                            ? 0.0
                            : minHomeWidth + homePadding;
                        // A merged title bar has no system caption: its
                        // empty space is what moves the window, so some of
                        // it stays in view however many tabs are open (see
                        // [_windowDragWidth]).
                        final dragReserve = mergedTitlebar
                            ? _windowDragWidth
                            : 0.0;
                        if (tabConstraints.maxWidth <
                            minHomeSlot +
                                switcherSpace +
                                (mergedTitlebar ? _windowDragMinWidth : 0)) {
                          final more = _moreTabsButton(
                            context,
                            bar,
                            visibleTabs,
                          );
                          if (!mergedTitlebar) {
                            return switcher(Align(
                              alignment: Alignment.centerRight,
                              child: more,
                            ));
                          }
                          return switcher(Row(
                            children: [
                              Expanded(
                                child: WindowDragArea(
                                  controller: chrome,
                                  child: SizedBox(height: bar.height),
                                ),
                              ),
                              more,
                            ],
                          ));
                        }
                        return Row(
                          children: [
                            for (final tab in homeTabs)
                              _tab(
                                context,
                                tab,
                                bar,
                                homeWidth:
                                    (tabConstraints.maxWidth -
                                            homePadding -
                                            switcherSpace -
                                            dragReserve)
                                        .clamp(minHomeWidth, homeWidth),
                              ),
                            Expanded(
                              child: LayoutBuilder(
                                builder: (context, constraints) {
                                  final maxTabWidth = bar.dense ? 192.0 : 196.0;
                                  final minTabWidth = bar.dense ? 128.0 : 148.0;
                                  const tabPadding = 4.0;
                                  // The empty end of the strip drops a tab
                                  // last and, on a merged title bar, moves
                                  // the window. It sits outside the
                                  // scrolling tabs, so a full strip scrolls
                                  // under it instead of pushing it out of
                                  // view.
                                  final minGap = math.max(
                                    32.0,
                                    dragReserve,
                                  );
                                  final stripWidth = (constraints.maxWidth -
                                          switcherSpace)
                                      .clamp(0.0, double.infinity);
                                  final preferred = sessionTabs.isEmpty
                                      ? maxTabWidth
                                      : ((stripWidth - math.max(44.0, minGap)) /
                                                    sessionTabs.length -
                                                tabPadding)
                                            .clamp(minTabWidth, maxTabWidth);
                                  final sessionWidth = widthLock.resolve(
                                    preferred,
                                    sessionTabs.length,
                                  );
                                  final tabExtent = sessionWidth + tabPadding;
                                  final usedWidth =
                                      sessionTabs.length * tabExtent;
                                  // Slots freed while the mouse holds the
                                  // layout stay as trailing space in the
                                  // strip, so a scrolled strip keeps its
                                  // offset and the next close button stays
                                  // under the pointer.
                                  final contentWidth = math.max(
                                    usedWidth,
                                    widthLock.slotCount * tabExtent,
                                  );
                                  final room = math.max(
                                    0.0,
                                    stripWidth - minGap,
                                  );
                                  final overflow = contentWidth > room + .5;
                                  final viewportWidth = overflow
                                      ? room
                                      : contentWidth;
                                  Widget endGap(double? width) {
                                    final gap = SizedBox(
                                      width: width,
                                      height: bar.height,
                                    );
                                    return _stripDropTarget(
                                      mergedTitlebar
                                          ? WindowDragArea(
                                              controller: chrome,
                                              child: gap,
                                            )
                                          : gap,
                                      colors,
                                    );
                                  }
                                  final strip = _HorizontalTabStrip(
                                    showScrollbar: windows && overflow,
                                    selectedId: selectedId,
                                    selectedIndex: sessionTabs.indexWhere(
                                      _isSelected,
                                    ),
                                    tabExtent: tabExtent,
                                    holdScrollAfterClose: widthLock.holding,
                                    tabCount: sessionTabs.length,
                                    child: Row(
                                      children: [
                                        for (final tab in sessionTabs)
                                          _TabEntrance(
                                            key: ValueKey(
                                              'workspace-tab-motion-${tab.id}',
                                            ),
                                            child: _tab(
                                              context,
                                              tab,
                                              bar,
                                              sessionWidth: sessionWidth,
                                            ),
                                          ),
                                        if (contentWidth > usedWidth)
                                          endGap(contentWidth - usedWidth),
                                      ],
                                    ),
                                  );
                                  return Row(
                                    children: [
                                      SizedBox(
                                        width: viewportWidth,
                                        child: strip,
                                      ),
                                      Expanded(child: endGap(null)),
                                      if (sessionTabs.isNotEmpty)
                                        _moreTabsButton(
                                          context,
                                          bar,
                                          visibleTabs,
                                        ),
                                    ],
                                  );
                                },
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                  if (homeMenuActions.isEmpty &&
                      supportsNewWindow &&
                      onNewWindow != null)
                    _InBarChrome(
                      child: IconButton(
                        tooltip: context.l10n.newWindowCtrlShiftN,
                        onPressed: onNewWindow,
                        icon: const Icon(Icons.add_to_queue_outlined),
                      ),
                    ),
                  for (final action in actions) _InBarChrome(child: action),
                  // What AI clients do through MCP, while MCP is in use.
                  McpActivityButton(
                    chrome: _BarChrome.of(context).theme,
                    metrics: bar,
                    showLabel: barConstraints.maxWidth >= 960,
                    liveSessionIds: {
                      for (final tab in tabs)
                        if (!tab.isHome && !tab.isFile) tab.id,
                    },
                    onFocusSession: onSelect,
                    onOpenSettings: onOpenMcpSettings,
                  ),
                  FullscreenToolsMenu(
                    iconColor: _BarChrome.of(
                      context).theme.colorScheme.onSurfaceVariant,
                  ),
                  if (onSearch != null)
                    _InBarChrome(
                      child: IconButton(
                        key: const ValueKey('workspace_host_search_button'),
                        tooltip: context.l10n.searchHostsOrQuickConnect,
                        onPressed: onSearch,
                        icon: Icon(
                          Icons.search_rounded,
                          size: bar.dense ? 17 : 21,
                        ),
                      ),
                    ),
                  if (onToggleTools != null)
                    _InBarChrome(
                      child: IconButton(
                        key: const ValueKey(
                          'workspace_terminal_sidebar_button',
                        ),
                        tooltip: context.l10n.terminalSidebar,
                        onPressed: onToggleTools,
                        icon: Icon(
                          Icons.vertical_split_outlined,
                          size: bar.dense ? 17 : 21,
                        ),
                      ),
                    ),
                  _InBarChrome(
                    child: WindowCaptionControls(
                      controller: chrome,
                      height: bar.height,
                    ),
                  ),
                  if (!windowsBar) SizedBox(width: bar.dense ? 8 : 4),
                ],
              ),
            );
          },
        ),
      ),
      ),
    );
  }
}

/// Holds the session slot geometry across the whole title bar, including its
/// buttons and empty space. Freed slots become trailing space until mouse exit.
class _TabBarLayout extends StatefulWidget {
  const _TabBarLayout({required this.builder});

  final Widget Function(BuildContext, BoxConstraints, _TabBarLayoutState)
  builder;

  @override
  State<_TabBarLayout> createState() => _TabBarLayoutState();
}

class _TabBarLayoutState extends State<_TabBarLayout> {
  bool holding = false;
  double? _width;
  int slotCount = 0;

  double resolve(double preferred, int count) {
    if (!holding || _width == null || slotCount == 0) _width = preferred;
    if (!holding || count == 0 || count > slotCount) slotCount = count;
    return _width!;
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (event) {
      if (event.kind == PointerDeviceKind.mouse) holding = true;
    },
    onExit: (event) {
      if (event.kind == PointerDeviceKind.mouse && holding) {
        setState(() => holding = false);
      }
    },
    child: LayoutBuilder(
      builder: (context, constraints) =>
          widget.builder(context, constraints, this),
    ),
  );
}

/// The theme the bar's own tabs and buttons are drawn in: the app theme, or
/// its dark build while the bar is under a terminal's wallpaper overlay
/// ([WorkspaceTabBar.terminalBackground]).
///
/// It is not a [Theme] around the whole bar on purpose: menus, panels and
/// drag previews opened from the bar take the themes around the context
/// they open from, and those stay in the app theme. Each control wraps what
/// it draws instead ([_InBarChrome]).
class _BarChrome extends InheritedWidget {
  const _BarChrome({required this.theme, required super.child});

  final ThemeData theme;

  AppPalette get palette =>
      theme.extension<AppPalette>() ?? AppPalette.fallback(theme.brightness);

  static _BarChrome of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_BarChrome>()!;

  @override
  bool updateShouldNotify(_BarChrome oldWidget) =>
      !identical(theme, oldWidget.theme);
}

/// Draws [child] in the bar's chrome theme. For controls that open nothing
/// themselves.
class _InBarChrome extends StatelessWidget {
  const _InBarChrome({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) =>
      Theme(data: _BarChrome.of(context).theme, child: child);
}

/// A tab switcher on mobile viewports that cannot fit four tabs.
/// The touch list fills the workspace. With a mouse it leaves room below the
/// list for the hovered page. Both lists follow the latest parent tab state.
class _CompactWorkspaceTabs extends StatefulWidget {
  const _CompactWorkspaceTabs({
    required this.bar,
    required this.metrics,
    this.strip,
  });

  final WorkspaceTabBar bar;
  final WindowBarMetrics metrics;
  final Widget? strip;

  @override
  State<_CompactWorkspaceTabs> createState() => _CompactWorkspaceTabsState();
}

class _CompactWorkspaceTabsState extends State<_CompactWorkspaceTabs> {
  final _portal = OverlayPortalController();
  final _peekToken = Object();
  late final _peek = FullscreenTabsPeek.instance;
  bool _open = false;
  bool _mouseList = false;
  FocusNode? _previousFocus;
  bool _showStrip = false;

  @override
  void dispose() {
    _peek.unblock(_peekToken);
    super.dispose();
  }

  void _hide({bool showStrip = false}) {
    if (_mouseList) widget.bar.onHoverTab?.call(null);
    _portal.hide();
    final previous = _previousFocus;
    _previousFocus = null;
    if (previous != null && previous.context != null && previous.canRequestFocus) {
      previous.requestFocus();
    }
    _peek.unblock(_peekToken);
    setState(() {
      _open = false;
      _showStrip = showStrip;
    });
  }

  void _toggle() {
    if (_open) {
      _hide();
    } else {
      if (_mouseList) {
        _previousFocus = FocusManager.instance.primaryFocus;
      } else {
        FocusManager.instance.primaryFocus?.unfocus();
      }
      _peek.block(_peekToken);
      _portal.show();
      setState(() => _open = true);
    }
  }

  // Sized like the row's close button next to it.
  Widget _tabActions(WorkspaceTab tab) => Builder(
    builder: (context) => IconButton(
      tooltip: MaterialLocalizations.of(context).showMenuTooltip,
      visualDensity: _mouseList ? VisualDensity.compact : null,
      iconSize: 18,
      icon: const Icon(Icons.more_horiz),
      onPressed: () {
        final box = context.findRenderObject()! as RenderBox;
        widget.bar._contextMenu(
          context,
          tab,
          box.localToGlobal(box.size.bottomCenter(Offset.zero)),
        );
      },
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (widget.strip case final strip? when _showStrip && !_open) {
      return Row(
        children: [
          Expanded(child: strip),
          Listener(
            onPointerDown: (event) =>
                _mouseList = event.kind == PointerDeviceKind.mouse,
            child: _InBarChrome(
              child: IconButton(
                key: const ValueKey('workspace-return-to-tab-list'),
                tooltip: context.l10n.listView,
                icon: const Icon(Icons.filter_none),
                onPressed: _toggle,
              ),
            ),
          ),
        ],
      );
    }
    final bar = widget.bar;
    final tabs = bar._displayTabs;
    final home = tabs.where((tab) => tab.isHome).firstOrNull;
    final selected = tabs.where(bar._isSelected).firstOrNull;
    // The list below the bar is a page of its own in the app theme; the
    // row in the bar follows the bar's chrome theme.
    final colors = Theme.of(context).colorScheme;
    final palette = context.palette;
    final chromePalette = _BarChrome.of(context).palette;
    final countLabel = context.l10n.countTabs(tabs.length);
    return PopScope(
      canPop: !_open,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _open) _hide();
      },
      child: OverlayPortal.overlayChildLayoutBuilder(
        controller: _portal,
        overlayChildBuilder: (context, info) {
          final rect = MatrixUtils.transformRect(
            info.childPaintTransform,
            Offset.zero & info.childSize,
          );
          final panel = TapRegion(
            groupId: FullscreenTabsPeek.tapGroup,
            child: Material(
              key: const ValueKey('workspace-tab-list'),
              color: palette.rail,
              child: SafeArea(
                top: false,
                child: Semantics(
                  scopesRoute: true,
                  explicitChildNodes: true,
                  namesRoute: true,
                  label: countLabel,
                  child: Column(
                    mainAxisSize: _mouseList ? MainAxisSize.min : MainAxisSize.max,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(left: 16, right: 4),
                        child: Row(
                          children: [
                            Expanded(child: Text(countLabel)),
                            if (widget.strip != null)
                              IconButton(
                                key: const ValueKey(
                                  'workspace-show-tab-strip'),
                                tooltip: context.l10n.showWorkspaceTabStrip,
                                onPressed: () => _hide(showStrip: true),
                                icon: const Icon(Icons.view_week_outlined),
                              ),
                            IconButton(
                              tooltip: context.l10n.close,
                              onPressed: _hide,
                              icon: const Icon(Icons.close),
                            ),
                          ],
                        ),
                      ),
                      Flexible(
                        child: ListView.builder(
                          shrinkWrap: _mouseList,
                          padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                          itemCount: tabs.length,
                          itemBuilder: (context, index) {
                            final tab = tabs[index];
                            final active = selected?.id == tab.id;
                            return Padding(
                              padding: EdgeInsets.only(
                                bottom: _mouseList ? 8 : 4,
                              ),
                              // The row stands for its session(s) for the
                              // MCP ui_* tools, like the tab in the strip.
                              child: bar._previewTarget(
                                tab,
                                inMenu: _mouseList,
                                child: Semantics(
                                  selected: active,
                                  child: GestureDetector(
                                    onSecondaryTapDown: tab.isHome
                                        ? null
                                        : (details) => bar._contextMenu(
                                            context,
                                            tab,
                                            details.globalPosition,
                                          ),
                                    child: _TabSurfaceChip(
                                      tab: tab,
                                      bar: widget.metrics,
                                      palette: palette,
                                      colors: colors,
                                      selected: active,
                                      mobile: true,
                                      width: double.infinity,
                                      // A finger's list: 48 high rows. The
                                      // mouse list keeps the tab height.
                                      height: _mouseList
                                          ? null
                                          : math.max(
                                              48,
                                              widget.metrics.tabHeight,
                                            ),
                                      onTap: () {
                                        _hide();
                                        bar.onSelect(bar._selectionFor(tab));
                                      },
                                      onClose: () => bar._closeTab(tab),
                                      menuAction: tab.isHome
                                          ? null
                                          : _tabActions(tab),
                                    ),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
          return Positioned(
            top: rect.bottom,
            left: 0,
            right: 0,
            bottom: 0,
            child: _mouseList
                ? Stack(
                    children: [
                      ModalBarrier(onDismiss: _hide),
                      Align(
                        alignment: AlignmentDirectional.topEnd,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: 300,
                            maxHeight: info.overlaySize.height * .55,
                          ),
                          child: CallbackShortcuts(
                            bindings: {
                              const SingleActivator(LogicalKeyboardKey.escape): _hide,
                            },
                            child: Focus(autofocus: true, child: panel),
                          ),
                        ),
                      ),
                    ],
                  )
                : panel,
          );
        },
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (home != null)
              // The inset keeps the button level with the menu; the whole
              // height of the bar still takes the tap.
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                excludeFromSemantics: true,
                onTap: () {
                  if (_open) _hide();
                  bar.onSelect(home.id);
                },
                child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: SizedBox(
                  width: widget.metrics.actionWidth,
                  child: _InBarChrome(
                  child: IconButton(
                    key: const ValueKey('workspace_compact_home'),
                    tooltip: home.title,
                    isSelected: selected?.id == home.id,
                    padding: EdgeInsets.zero,
                    icon: Icon(
                      Icons.home_outlined,
                      size: widget.metrics.iconSize,
                    ),
                    selectedIcon: Icon(
                      Icons.home,
                      size: widget.metrics.iconSize,
                    ),
                    onPressed: () {
                      if (_open) _hide();
                      bar.onSelect(home.id);
                    },
                  ),
                  ),
                ),
                ),
              ),
            Expanded(
              child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              excludeFromSemantics: true,
              onTapDown: (details) {
                if (!_open) {
                  _mouseList = details.kind == PointerDeviceKind.mouse;
                }
              },
              onTap: _toggle,
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: 4,
                  vertical: widget.metrics.tabInset,
                ),
                child: _InBarChrome(
                child: Material(
                  color: chromePalette.isDark
                      ? chromePalette.surfaceSoft
                      : chromePalette.surface,
                  shape: appleSquircleBorder(
                    BorderRadius.circular(AppDensity.of(context).radiusMd),
                    platform: Theme.of(context).platform,
                  ),
                  child: InkWell(
                    key: const ValueKey('workspace-tab-list-button'),
                    borderRadius: BorderRadius.circular(
                      AppDensity.of(context).radiusMd,
                    ),
                    onTapDown: (details) {
                      if (!_open) _mouseList = details.kind == PointerDeviceKind.mouse;
                    },
                    onTap: _toggle,
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final showTitle = constraints.maxWidth >= 90;
                        final showIcon = constraints.maxWidth >= 160;
                        return Semantics(
                          button: true,
                          expanded: _open,
                          label: '${selected?.title ?? ''}, $countLabel',
                          child: Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: showTitle ? 10 : 4,
                            ),
                            child: Row(
                              mainAxisAlignment: showTitle
                                  ? MainAxisAlignment.start
                                  : MainAxisAlignment.center,
                              children: [
                                if (showIcon && selected != null) ...[
                                  _TabIcon(
                                    tab: selected,
                                    size: widget.metrics.iconSize,
                                    color: chromePalette.accentText,
                                  ),
                                  const SizedBox(width: 8),
                                ],
                                if (showTitle) ...[
                                  Expanded(
                                    // "Home" is shown whole (large text,
                                    // Russian); other titles may be cut.
                                    child: selected?.isHome ?? false
                                        ? FittedBox(
                                            fit: BoxFit.scaleDown,
                                            alignment: AlignmentDirectional
                                                .centerStart,
                                            child: Text(selected!.title),
                                          )
                                        : Text(
                                            selected?.title ?? countLabel,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                  ),
                                  const SizedBox(width: 8),
                                ],
                                if (constraints.maxWidth >= 64) ...[
                                  ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      maxWidth: 32,
                                    ),
                                    child: FittedBox(
                                      fit: BoxFit.scaleDown,
                                      child: Text(
                                        '${tabs.length}',
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                ],
                                if (constraints.maxWidth < 64)
                                  const Flexible(
                                    child: FittedBox(
                                      child: Icon(Icons.filter_none, size: 18,
                                        ),
                                    ),
                                  )
                                else
                                  const Icon(Icons.filter_none, size: 18),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
                ),
              ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HorizontalTabStrip extends StatefulWidget {
  const _HorizontalTabStrip({
    required this.child,
    this.showScrollbar = false,
    this.selectedId,
    this.selectedIndex = -1,
    this.tabExtent = 0,
    this.tabCount = 0,
    this.holdScrollAfterClose = false,
  });

  final Widget child;
  final bool showScrollbar;
  final String? selectedId;
  final int selectedIndex;
  final double tabExtent;
  final int tabCount;
  final bool holdScrollAfterClose;

  @override
  State<_HorizontalTabStrip> createState() => _HorizontalTabStripState();
}

class _HorizontalTabStripState extends State<_HorizontalTabStrip> {
  final _scrollController = ScrollController();
  bool _revealScheduled = false;

  @override
  void initState() {
    super.initState();
    _revealSelected();
  }

  @override
  void didUpdateWidget(_HorizontalTabStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.holdScrollAfterClose && widget.tabCount < oldWidget.tabCount) {
      return;
    }
    if (oldWidget.selectedId != widget.selectedId ||
        oldWidget.selectedIndex != widget.selectedIndex ||
        oldWidget.tabExtent != widget.tabExtent) {
      _revealSelected();
    }
  }

  // Reveal a menu selection or a tab clipped by resizing, while leaving a
  // manual scroll free to browse the other tabs until selection changes.
  void _revealSelected() {
    if (_revealScheduled || widget.selectedIndex < 0) return;
    _revealScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _revealScheduled = false;
      if (!mounted || !_scrollController.hasClients) return;
      final position = _scrollController.position;
      if (!position.hasContentDimensions) return;
      final start = widget.selectedIndex * widget.tabExtent;
      final end = start + widget.tabExtent;
      final target = start < position.pixels
          ? start
          : end > position.pixels + position.viewportDimension
          ? end - position.viewportDimension
          : position.pixels;
      final offset = target.clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      if (offset != position.pixels) _scrollController.jumpTo(offset);
    });
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || !_scrollController.hasClients) return;
    final position = _scrollController.position;
    if (!position.hasContentDimensions ||
        position.maxScrollExtent <= position.minScrollExtent) {
      return;
    }
    final delta = event.scrollDelta.dx != 0
        ? event.scrollDelta.dx
        : event.scrollDelta.dy;
    if (delta == 0) return;
    final target = (position.pixels + delta).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (target != position.pixels) {
      _scrollController.jumpTo(target);
    }
  }

  @override
  Widget build(BuildContext context) {
    final strip = ScrollConfiguration(
      // Windows has a dedicated slim scrollbar in the bottom tab inset.
      // Suppress the desktop scroll behavior's automatically added bar.
      behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
      child: NotificationListener<ScrollMetricsNotification>(
        onNotification: (_) {
          _revealSelected();
          return false;
        },
        child: Listener(
          onPointerSignal: _handlePointerSignal,
          child: SingleChildScrollView(
            controller: _scrollController,
            scrollDirection: Axis.horizontal,
            child: widget.child,
          ),
        ),
      ),
    );
    if (!widget.showScrollbar) return strip;
    final palette = _BarChrome.of(context).palette;
    return ScrollbarTheme(
      data: ScrollbarThemeData(
        thickness: WidgetStateProperty.resolveWith(
          (states) =>
              states.contains(WidgetState.hovered) ||
                  states.contains(WidgetState.dragged)
              ? 3.0
              : 2.0,
        ),
        thumbColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.dragged)
              ? palette.accentText.withValues(alpha: .9)
              : states.contains(WidgetState.hovered)
              ? palette.accentText.withValues(alpha: .7)
              : palette.muted.withValues(alpha: .45),
        ),
        trackColor: WidgetStatePropertyAll(palette.text.withValues(alpha: .06)),
        trackBorderColor: const WidgetStatePropertyAll(Colors.transparent),
        crossAxisMargin: .5,
        mainAxisMargin: 4,
        minThumbLength: 28,
      ),
      child: Scrollbar(
        key: const ValueKey('workspace-tab-scrollbar'),
        controller: _scrollController,
        thumbVisibility: true,
        trackVisibility: true,
        interactive: true,
        radius: const Radius.circular(999),
        scrollbarOrientation: ScrollbarOrientation.bottom,
        child: strip,
      ),
    );
  }
}

class _TabSurfaceChip extends StatefulWidget {
  const _TabSurfaceChip({
    required this.tab,
    required this.bar,
    required this.palette,
    required this.colors,
    required this.selected,
    required this.mobile,
    required this.width,
    required this.onTap,
    required this.onClose,
    this.menuAction,
    this.height,
    this.labelledByParent = false,
  });

  /// Null takes the bar's tab height.
  final double? height;

  /// The strip names the tab and its tap itself; the chip then adds no
  /// second, unnamed tappable node.
  final bool labelledByParent;

  final WorkspaceTab tab;
  final WindowBarMetrics bar;
  final AppPalette palette;
  final ColorScheme colors;
  final bool selected;
  final bool mobile;
  final double width;
  final VoidCallback onTap;
  final VoidCallback onClose;
  final Widget? menuAction;

  @override
  State<_TabSurfaceChip> createState() => _TabSurfaceChipState();
}

class _TabSurfaceChipState extends State<_TabSurfaceChip> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final tab = widget.tab;
    final bar = widget.bar;
    final palette = widget.palette;
    final colors = widget.colors;
    final selected = widget.selected;
    // Selected tab: a solid block on the glass bar. Others: a faint fill that
    // firms up under the pointer. No outlines.
    final targetFill = selected
        ? (palette.isDark ? palette.surfaceSoft : palette.surface)
        : (_hovered ? palette.fillHover : palette.fill.withValues(alpha: .02));
    final radius = BorderRadius.circular(AppDensity.of(context).radiusMd);
    final showCloseStrong = widget.mobile || selected || _hovered;
    final closeIconColor = colors.onSurfaceVariant.withValues(
      alpha: showCloseStrong ? .9 : .40,
    );

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: TweenAnimationBuilder<Color?>(
        tween: ColorTween(end: targetFill),
        duration: AppMotion.duration(context, MotionDurations.quick),
        curve: MotionCurves.move,
        builder: (context, color, child) => Material(
          key: ValueKey('workspace-tab-surface-${tab.id}'),
          color: color,
          animationDuration: AppMotion.duration(context, MotionDurations.quick),
          shape: RoundedRectangleBorder(borderRadius: radius),
          child: child,
        ),
        child: InkWell(
          borderRadius: radius,
          excludeFromSemantics: widget.labelledByParent,
          onTap: widget.onTap,
          child: SizedBox(
            key: ValueKey('workspace-tab-${tab.id}'),
            height: widget.height ?? bar.tabHeight,
            width: widget.width,
            child: Row(
              children: [
                const SizedBox(width: 10),
                _TabIcon(
                  tab: tab,
                  size: bar.iconSize,
                  color: tab.isConnected
                      ? palette.accentText
                      : (selected ? palette.text : palette.muted),
                ),
                if (!tab.isHome && (tab.isConnected || tab.needsAttention)) ...[
                  const SizedBox(width: 4),
                  Container(
                    key: ValueKey(
                      tab.needsAttention
                          ? 'workspace-tab-attention-${tab.id}'
                          : 'workspace-tab-connected-${tab.id}',
                    ),
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: tab.needsAttention
                          ? workspaceTabAttentionColor
                          : workspaceTabConnectedColor,
                      shape: BoxShape.circle,
                    ),
                  ),
                ],
                if (!tab.isHome)
                  _TabMuted(
                    tab: tab,
                    size: bar.dense ? 13.5 : 15,
                    color: selected ? palette.text : palette.muted,
                    // Too small a target for a finger.
                    clickable: !widget.mobile,
                    gap: widget.mobile ? 4 : 2,
                  ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    tab.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: bar.dense ? 13.0 : null,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                      color: selected ? palette.text : palette.muted,
                    ),
                    strutStyle: bar.dense
                        ? WindowBarMetrics.denseLabelStrut
                        : null,
                  ),
                ),
                ?widget.menuAction,
                if (!tab.isHome)
                  IconButton(
                    tooltip: tab.members.isEmpty
                        ? context.l10n.closeTitle(tab.title)
                        : context.l10n.closeThisSplitGroup,
                    visualDensity: widget.height == null
                        ? VisualDensity.compact
                        : VisualDensity.standard,
                    iconSize: bar.dense ? 13.5 : 15,
                    padding: bar.dense ? EdgeInsets.zero : null,
                    constraints: bar.dense
                        ? BoxConstraints.tightFor(
                            width: 24,
                            height: bar.tabHeight - 4,
                          )
                        : widget.height != null
                        ? const BoxConstraints.tightFor(width: 48, height: 48)
                        : null,
                    onPressed: widget.onClose,
                    icon: Icon(Icons.close, color: closeIconColor),
                  )
                else
                  const SizedBox(width: 10),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The workspace menu: an icon-only button of its own at the start of the
/// bar, in front of the Home tab. It only opens the menu ([WorkspaceMenu],
/// sections and submenus); selecting Home is the Home tab's job.
class _WorkspaceMenuButton extends StatelessWidget {
  const _WorkspaceMenuButton({required this.actions, required this.metrics});
  final List<WorkspaceAction> actions;
  final WindowBarMetrics metrics;

  static double _width(WindowBarMetrics metrics) =>
      metrics.dense ? metrics.tabHeight : 40;

  /// Bar width the button takes, padding included.
  static double slotWidth(WindowBarMetrics metrics) => _width(metrics) + 10;

  @override
  Widget build(BuildContext context) {
    // Only the trigger follows the bar; the menu keeps the app theme.
    final palette = _BarChrome.of(context).palette;
    final radius = BorderRadius.circular(AppDensity.of(context).radiusMd);
    // On touch the space above and below the trigger opens the menu too.
    final touch = switch (Theme.of(context).platform) {
      TargetPlatform.android || TargetPlatform.iOS => true,
      _ => false,
    };
    final inset = EdgeInsets.symmetric(vertical: metrics.tabInset);
    // A finger also has the space left of the button: 48 wide in all.
    final side = touch ? const EdgeInsets.only(left: 8) : EdgeInsets.zero;
    return Padding(
      padding:
          const EdgeInsets.fromLTRB(8, 0, 2, 0) - side +
          (touch ? EdgeInsets.zero : inset),
      // The bar is not a Material; the trigger's ink needs one of its own.
      child: Material(
        type: MaterialType.transparency,
        child: WorkspaceMenu(
          triggerKey: const ValueKey('workspace_host_menu'),
          tooltip: context.l10n.hostMenuClickToOpen,
          actions: actions,
          borderRadius: radius,
          hitPadding: touch ? inset + side : EdgeInsets.zero,
          builder: (context, open, hovered) => AnimatedContainer(
            duration: AppMotion.duration(context, MotionDurations.quick),
            curve: MotionCurves.move,
            width: _width(metrics),
            height: metrics.tabHeight,
            decoration: BoxDecoration(
              borderRadius: radius,
              color: open
                  ? palette.accent.withValues(alpha: palette.isDark ? .24 : .16)
                  : (hovered ? palette.fillHover : palette.fill),
            ),
            child: Icon(
              open ? Icons.menu_open_rounded : Icons.menu_rounded,
              size: metrics.iconSize,
              color: open
                  ? palette.accentText
                  : hovered
                  ? palette.text
                  : palette.muted,
            ),
          ),
        ),
      ),
    );
  }
}

/// Touch-platform tab drag. Unlike [LongPressDraggable] it starts as soon as
/// the finger leaves touch slop, so a stationary long-press stays free to open
/// the context menu. When the strip overflows, a touch drag only starts on
/// vertical motion and horizontal swipes keep scrolling the strip; the
/// lifted tab can then be carried back along the strip to reorder it. Mouse
/// and trackpad pointers drag in every direction, as on desktop.
class _WorkspaceTabTouchDraggable extends Draggable<WorkspaceTabDragData> {
  const _WorkspaceTabTouchDraggable({
    required super.data,
    required super.feedback,
    required super.child,
    required this.stripScrolls,
    super.childWhenDragging,
    super.dragAnchorStrategy,
    super.onDragUpdate,
  });

  final bool Function() stripScrolls;

  @override
  MultiDragGestureRecognizer createRecognizer(
    GestureMultiDragStartCallback onStart,
  ) =>
      _WorkspaceTabDragRecognizer(stripScrolls: stripScrolls)
        ..onStart = onStart;
}

class _WorkspaceTabDragRecognizer extends MultiDragGestureRecognizer {
  _WorkspaceTabDragRecognizer({required this.stripScrolls})
    : super(debugOwner: null);

  final bool Function() stripScrolls;

  @override
  MultiDragPointerState createNewPointerState(PointerDownEvent event) =>
      _WorkspaceTabDragPointerState(
        event.position,
        event.kind,
        gestureSettings,
        verticalOnly:
            event.kind != PointerDeviceKind.mouse &&
            event.kind != PointerDeviceKind.trackpad &&
            stripScrolls(),
      );

  @override
  String get debugDescription => 'workspace tab drag';
}

class _WorkspaceTabDragPointerState extends MultiDragPointerState {
  _WorkspaceTabDragPointerState(
    super.initialPosition,
    super.kind,
    super.gestureSettings, {
    required this.verticalOnly,
  });

  final bool verticalOnly;

  @override
  void checkForResolutionAfterMove() {
    final delta = pendingDelta!;
    final slop = dragStartSlop(kind, gestureSettings);
    // Resolve a deliberate downward/diagonal pull before horizontal scroll
    // wins the arena. Tiny vertical jitter on a swipe remains scrolling.
    final moved = verticalOnly
        ? delta.dy.abs() > slop * .75 && delta.dy.abs() >= delta.dx.abs() * .75
        : delta.distance > slop;
    if (moved) {
      resolve(GestureDisposition.accepted);
    }
  }

  @override
  void accepted(GestureMultiDragStartCallback starter) =>
      starter(initialPosition);
}

/// New tab: 160 ms fade + 6 px lift. Paint-only, so the tab's hit area,
/// close button and drag handle are live from the first frame. Closing is
/// immediate: a closed session leaves no ghost that could keep focus or
/// receive taps.
class _TabEntrance extends StatelessWidget {
  const _TabEntrance({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => MotionEntrance(
    trigger: null,
    // Tabs built before the strip's first layout (startup, window restore)
    // appear immediately; only tabs opened afterwards play the entrance.
    animateOnFirstBuild:
        context
            .findAncestorStateOfType<ScrollableState>()
            ?.position
            .hasViewportDimension ??
        false,
    duration: MotionDurations.standard,
    offset: Offset.zero,
    child: child,
  );
}
