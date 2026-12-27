import 'package:flutter/material.dart';

import '../../app_controller.dart';
import '../../l10n/l10n.dart';
import '../admin_reauth.dart';
import '../app_density.dart';
import '../app_motion.dart';
import '../app_theme.dart';
import '../cloud_access/team_vaults.dart';
import '../credential_visibility/credential_visibility_widgets.dart';
import '../home_sidebar.dart'
    show HomeSidebarAction, HomeSidebarToggle, homeNavigationColor;
import '../home_vault_switch.dart';
import '../surfaces.dart';
import '../wallpaper.dart';
import '../workspace_controls.dart';
import '../workspace_widgets.dart';
import 'sync_status.dart';

class CloudSideNavigation extends StatelessWidget {
  const CloudSideNavigation({
    super.key,
    required this.app,
    required this.wide,
    this.forwardingAvailable = false,
    this.importExportActions = const [],
    this.onToggle,
    this.onNavigate,
  });

  final AppController app;
  final bool wide;
  final List<HomeSidebarAction> importExportActions;
  final VoidCallback? onToggle;
  final VoidCallback? onNavigate;

  /// The Forwarding destination is listed only once a page builder is wired.
  final bool forwardingAvailable;

  // Page/icon descriptors are static; labels are resolved from the active
  // catalog at render/action time so a runtime language switch relabels them.
  static const _items = [
    _NavItem(WorkspacePage.hosts, Icons.dns_outlined, _NavLabel.hosts),
    _NavItem(
      WorkspacePage.groups,
      Icons.folder_copy_outlined,
      _NavLabel.groups,
    ),
    _NavItem(WorkspacePage.logs, Icons.receipt_long_outlined, _NavLabel.logs),
    _NavItem(
      WorkspacePage.forwarding,
      Icons.hub_outlined,
      _NavLabel.forwarding,
    ),
    _NavItem(WorkspacePage.snippets, Icons.code_rounded, _NavLabel.snippets),
    _NavItem(WorkspacePage.credentials, Icons.key_outlined, _NavLabel.keychain),
    _NavItem(
      WorkspacePage.savedWorkspaces,
      Icons.view_quilt_outlined,
      _NavLabel.workspaces,
    ),
    // No Terminal destination: the terminal page is where sessions land
    // after a connect and is reached through the tab row, not the sidebar.
    _NavItem(WorkspacePage.sftp, Icons.folder_open_outlined, _NavLabel.files),
    _NavItem(WorkspacePage.audit, Icons.history_rounded, _NavLabel.audit),
    _NavItem(WorkspacePage.devices, Icons.devices_outlined, _NavLabel.devices),
    _NavItem(
      WorkspacePage.settings,
      Icons.settings_outlined,
      _NavLabel.settings,
    ),
    // The admin console is not a page of the workspace: it is a site of its
    // own (`/admin`). Administrators reach it through the row the sidebar
    // shows right below Settings ([_AdminConsoleNavRow]).
  ];

  @override
  Widget build(BuildContext context) {
    final touch = switch (Theme.of(context).platform) {
      TargetPlatform.android || TargetPlatform.iOS => true,
      _ => false,
    };
    final phone = MediaQuery.sizeOf(context).width < 600;
    final itemHeight = touch ? 48.0 : 38.0;
    final density = AppDensity.of(context);
    // A floating glass block beside the pages; the phone rail stays flush
    // with the window edge. Rows sit itemInset in, with the concentric radius.
    final floating = !phone;
    final blockRadius = floating ? density.radiusLg : 0.0;
    final itemInset = touch && !wide ? 1.0 : density.blockInset;
    final itemRadius = floating
        ? concentricRadius(blockRadius, itemInset)
        : density.radiusMd;
    // The signed-in account's own name; the id prefix is only a fallback for
    // a session whose username is not known on this device.
    final username = app.authenticatedUsername?.trim();
    final accountId = app.currentAccountId;
    final identity = username != null && username.isNotEmpty
        ? username
        : accountId != null
        ? (accountId.length > 8 ? accountId.substring(0, 8) : accountId)
        : context.l10n.localDevice;
    final items = _items
        .where(
          (item) =>
              _cloudNavItemAvailable(
                app,
                item,
                forwarding: forwardingAvailable,
              ) &&
              (app.activeVault != null || pageWorksWithoutVault(item.page)),
        )
        .toList(growable: false);
    return SizedBox(
      key: const ValueKey('home_sidebar'),
      width: wide
          ? 200
          : phone
          ? 52
          : 72,
      child: Padding(
        padding: floating
            ? const EdgeInsets.fromLTRB(8, 2, 0, 8)
            : EdgeInsets.zero,
        child: GlassSurface(
          tint: wallpaperWindowFill(
            context,
            context.palette.rail,
            opacity: .72,
          ),
          borderRadius: BorderRadius.circular(blockRadius),
          child: Column(
            children: [
              HomeSidebarToggle(
                expanded: wide,
                onPressed: onToggle,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    wide ? 12 : 4,
                    17,
                    wide ? 12 : 4,
                    23,
                  ),
                  child: Row(
                    mainAxisAlignment: wide
                        ? MainAxisAlignment.start
                        : MainAxisAlignment.center,
                    children: [
                      Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          color: context.palette.actionFill,
                          borderRadius: BorderRadius.circular(density.radiusMd),
                        ),
                        child: Icon(
                          Icons.terminal_rounded,
                          color: context.palette.onActionFill,
                          size: 22,
                        ),
                      ),
                      if (wide) ...[
                        const SizedBox(width: 10),
                        // Beside the privacy badge the name has about 70 px, a
                        // few short of what it needs: it showed as "Atermi…".
                        // Scale it down that little instead of cutting it.
                        const Expanded(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: Text(
                              'Atermius',
                              maxLines: 1,
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        // credential-visibility: never claim "private" while the
                        // account is admin-visible.
                        CredentialVisibilityPrivacyBadge(
                          app: app,
                          fallback: WorkspacePill(label: context.l10n.private),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              if (wide)
                Padding(
                  padding: const EdgeInsets.fromLTRB(15, 0, 12, 9),
                  // A long translation puts the count on a line of its own
                  // instead of cutting the heading.
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 2,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          context.l10n.workspace2,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 10,
                            letterSpacing: 1.2,
                            color: context.palette.muted,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          context.l10n.countHosts(
                            app.page == WorkspacePage.hosts && app.allHomeVaults
                                ? app.homeVaults.fold<int>(
                                    0,
                                    (n, v) => n + v.hosts.length,
                                  )
                                : app.hosts.length,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 10,
                            color: context.palette.muted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              Expanded(
                child: _SideNavScrollArea(
                  itemCount:
                      items.length + (app.instanceAccess.opensConsole ? 1 : 0),
                  itemHeight: itemHeight,
                  // Touch rows keep their full tap target; they scroll instead.
                  minItemHeight: touch ? itemHeight : 30,
                  selectedIndex: items.indexWhere(
                    (item) =>
                        app.page == item.page ||
                        (app.page == WorkspacePage.sync &&
                            item.page == WorkspacePage.settings),
                  ),
                  builder: (context, controller, itemHeight, itemGap) => ListView(
                    controller: controller,
                    padding: const EdgeInsets.only(
                      bottom: _SideNavScrollArea.bottomPadding,
                    ),
                    children: [
                      ...items.map((item) {
                        final selected =
                            app.page == item.page ||
                            (app.page == WorkspacePage.sync &&
                                item.page == WorkspacePage.settings);
                        // Sync and conflicts lives in Settings: unresolved conflicts
                        // show on its item, which then opens that section.
                        final conflicts = item.page == WorkspacePage.settings
                            ? app.unresolvedConflictCount
                            : 0;
                        return Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: itemInset,
                            vertical: itemGap,
                          ),
                          child: Tooltip(
                            // The wide row already shows the label as text. A
                            // tooltip repeating it made every item read "Hosts
                            // Hosts" and, once shown, covered the item below so a
                            // click there went nowhere. An empty message shows none.
                            message: wide
                                ? ''
                                : conflicts > 0
                                ? '${item.label(context.l10n)} · ${context.l10n.syncAndConflicts} $conflicts'
                                : item.label(context.l10n),
                            excludeFromSemantics: wide,
                            child: InkWell(
                              key: ValueKey('home_nav_${item.page.name}'),
                              borderRadius: BorderRadius.circular(itemRadius),
                              onTap: () {
                                onNavigate?.call();
                                app.showWorkspacePage(
                                  conflicts > 0
                                      ? WorkspacePage.sync
                                      : item.page,
                                );
                              },
                              child: AnimatedContainer(
                                duration: AppMotion.duration(
                                  context,
                                  MotionDurations.quick,
                                ),
                                curve: MotionCurves.move,
                                height: itemHeight,
                                padding: EdgeInsets.symmetric(
                                  horizontal: wide ? 11 : 0,
                                ),
                                decoration: BoxDecoration(
                                  color: selected
                                      ? context.palette.accent
                                      : Colors.transparent,
                                  borderRadius: BorderRadius.circular(
                                    itemRadius,
                                  ),
                                ),
                                child: Row(
                                  mainAxisAlignment: wide
                                      ? MainAxisAlignment.start
                                      : MainAxisAlignment.center,
                                  children: [
                                    Badge(
                                      isLabelVisible: conflicts > 0 && !wide,
                                      smallSize: 7,
                                      backgroundColor: context.palette.orange,
                                      child: Icon(
                                        item.icon,
                                        size: 19,
                                        color: selected
                                            ? context.palette.onAccent
                                            : homeNavigationColor(
                                                context.palette,
                                                item.icon,
                                              ),
                                      ),
                                    ),
                                    if (wide) ...[
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Text(
                                          item.label(context.l10n),
                                          // Long translations take a second line
                                          // instead of being cut.
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 13,
                                            height: 1.15,
                                            color: selected
                                                ? context.palette.onAccent
                                                : context
                                                      .palette
                                                      .navigationLabel,
                                            fontWeight: selected
                                                ? FontWeight.w600
                                                : FontWeight.w400,
                                          ),
                                        ),
                                      ),
                                      if (conflicts > 0)
                                        _CountBadge(
                                          key: const ValueKey(
                                            'home_nav_conflicts',
                                          ),
                                          count: conflicts,
                                        ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          ),
                        );
                      }),
                      // Right below Settings, styled like the destinations so
                      // administrators find it at a glance.
                      if (app.instanceAccess.opensConsole)
                        Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: itemInset,
                            vertical: itemGap,
                          ),
                          child: _AdminConsoleNavRow(
                            app: app,
                            onNavigate: onNavigate,
                            wide: wide,
                            height: itemHeight,
                            radius: itemRadius,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              if (importExportActions.isNotEmpty)
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: itemInset),
                  child: MenuAnchor(
                    menuChildren: [
                      for (final action in importExportActions)
                        MenuItemButton(
                          key: ValueKey('home_nav_action_${action.id}'),
                          leadingIcon: Icon(action.icon, size: 18),
                          onPressed: action.enabled
                              ? () {
                                  onNavigate?.call();
                                  action.onSelected();
                                }
                              : null,
                          child: Text(action.label),
                        ),
                    ],
                    builder: (context, controller, _) => Tooltip(
                      message: wide ? '' : context.l10n.r7NavImportExport,
                      child: InkWell(
                        key: const ValueKey('home_nav_import_export'),
                        borderRadius: BorderRadius.circular(itemRadius),
                        onTap: () => controller.isOpen
                            ? controller.close()
                            : controller.open(),
                        child: SizedBox(
                          height: itemHeight,
                          child: Row(
                            mainAxisAlignment: wide
                                ? MainAxisAlignment.start
                                : MainAxisAlignment.center,
                            children: [
                              if (wide) const SizedBox(width: 11),
                              Icon(
                                Icons.import_export_rounded,
                                size: 19,
                                color: context.palette.muted,
                              ),
                              if (wide) ...[
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Text(
                                    context.l10n.r7NavImportExport,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13,
                                      height: 1.15,
                                      color: context.palette.muted,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              // credential-visibility: persistent admin-visible indicator.
              CredentialVisibilityIndicator(
                app: app,
                compact: !wide,
                padding: EdgeInsets.fromLTRB(
                  wide ? 14 : 0,
                  6,
                  wide ? 14 : 0,
                  0,
                ),
              ),
              if (wide)
                Container(
                  key: const ValueKey('home_nav_user_card'),
                  margin: EdgeInsets.all(itemInset),
                  padding: const EdgeInsets.fromLTRB(9, 9, 5, 9),
                  decoration: BoxDecoration(
                    color: context.palette.fill,
                    borderRadius: BorderRadius.circular(itemRadius),
                  ),
                  child: Row(
                    children: [
                      CircleAvatar(
                        radius: 14,
                        backgroundColor: context.palette.surfaceSoft,
                        child: Icon(
                          Icons.person_outline,
                          size: 16,
                          color: context.palette.teal,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            // Who is signed in, on one line; the full value is
                            // in the tooltip. No session/encryption remarks.
                            Tooltip(
                              message: identity,
                              child: Text(
                                identity,
                                key: const ValueKey('home_nav_user_identity'),
                                maxLines: 1,
                                softWrap: false,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            // The only secondary line is the account's role on
                            // this instance. The way into the admin console is
                            // its own sidebar row, below Settings.
                            if (app.instanceAccess.role != null) ...[
                              const SizedBox(height: 3),
                              Text(
                                instanceRoleLabel(
                                  context.l10n,
                                  app.instanceAccess.role,
                                ),
                                key: const ValueKey('home_nav_user_role'),
                                maxLines: 1,
                                softWrap: false,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 10,
                                  color: context.palette.muted,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      IconButton(
                        key: const ValueKey('home_nav_lock'),
                        tooltip: context.l10n.lockWorkspace,
                        // The name needs the room more than the button does.
                        style: AppDensity.of(context).isCompact
                            ? IconButton.styleFrom(
                                fixedSize: const Size.square(30),
                                minimumSize: const Size.square(30),
                                padding: EdgeInsets.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              )
                            : null,
                        onPressed: () {
                          onNavigate?.call();
                          app.lock();
                        },
                        icon: Icon(
                          Icons.lock_outline,
                          size: 17,
                          color: context.palette.muted,
                        ),
                      ),
                    ],
                  ),
                )
              else
                IconButton(
                  tooltip: context.l10n.lockWorkspace,
                  onPressed: () {
                    onNavigate?.call();
                    app.lock();
                  },
                  icon: Icon(Icons.lock_outline, color: context.palette.muted),
                ),
              SizedBox(height: wide ? 0 : 9),
            ],
          ),
        ),
      ),
    );
  }
}

/// Sidebar row into the admin console, shown to instance administrators right
/// below Settings. It looks like a destination; the trailing arrow marks that
/// the console is a site of its own that replaces the workspace.
class _AdminConsoleNavRow extends StatelessWidget {
  const _AdminConsoleNavRow({
    required this.app,
    required this.wide,
    required this.height,
    required this.radius,
    this.onNavigate,
  });

  final AppController app;
  final bool wide;
  final double height;
  final VoidCallback? onNavigate;

  /// Concentric radius of the sidebar rows.
  final double radius;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Semantics(
      button: true,
      label: context.l10n.adminSiteOpen,
      excludeSemantics: true,
      child: Tooltip(
        message: wide ? '' : context.l10n.adminSiteOpen,
        excludeFromSemantics: true,
        child: InkWell(
          key: const ValueKey('home_nav_admin_console'),
          borderRadius: BorderRadius.circular(radius),
          onTap: () {
            onNavigate?.call();
            app.showWorkspacePage(WorkspacePage.admin);
          },
          child: SizedBox(
            height: height,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: wide ? 11 : 0),
              child: Row(
                mainAxisAlignment: wide
                    ? MainAxisAlignment.start
                    : MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.admin_panel_settings_outlined,
                    size: 19,
                    color: palette.complement,
                  ),
                  if (wide) ...[
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        context.l10n.adminSiteTitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          height: 1.15,
                          color: palette.muted,
                        ),
                      ),
                    ),
                    Icon(
                      Icons.arrow_outward_rounded,
                      size: 14,
                      color: palette.muted,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Scroll area of the sidebar destinations. On a tall window it lays rows out
/// at [itemHeight] with the regular gap. When the rows do not fit, they are
/// compacted down to [minItemHeight]; if that is still not enough the list
/// scrolls with an always-visible scrollbar, so the pinned footer (import or
/// export, user card) never pushes destinations out of reach unnoticed.
class _SideNavScrollArea extends StatefulWidget {
  const _SideNavScrollArea({
    required this.itemCount,
    required this.itemHeight,
    required this.minItemHeight,
    required this.selectedIndex,
    required this.builder,
  });

  static const double bottomPadding = 8;
  static const double _gap = 2;
  static const double _denseGap = 1;

  final int itemCount;
  final double itemHeight;
  final double minItemHeight;

  /// The open page's row, or -1. A scrolling list keeps it in full view.
  final int selectedIndex;
  final Widget Function(
    BuildContext context,
    ScrollController controller,
    double itemHeight,
    double itemGap,
  )
  builder;

  @override
  State<_SideNavScrollArea> createState() => _SideNavScrollAreaState();
}

class _SideNavScrollAreaState extends State<_SideNavScrollArea> {
  final _controller = ScrollController();

  /// What was last brought into view: a later scroll by hand is left alone.
  (int, double, double)? _revealed;

  void _reveal(double row) {
    if (!mounted || !_controller.hasClients) return;
    final position = _controller.position;
    final top = widget.selectedIndex * row;
    final lowest = top + row - position.viewportDimension;
    if (position.pixels <= top && position.pixels >= lowest) return;
    _controller.jumpTo(
      (position.pixels > top ? top : lowest)
          .clamp(0.0, position.maxScrollExtent)
          .toDouble(),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final count = widget.itemCount;
      final available =
          constraints.maxHeight - _SideNavScrollArea.bottomPadding;
      var height = widget.itemHeight;
      var gap = _SideNavScrollArea._gap;
      if (count > 0 && count * (height + 2 * gap) > available) {
        gap = _SideNavScrollArea._denseGap;
        height = (available / count - 2 * gap)
            .floorToDouble()
            .clamp(widget.minItemHeight, widget.itemHeight)
            .toDouble();
      }
      final overflows = count * (height + 2 * gap) > available;
      final row = height + 2 * gap;
      final wanted = (widget.selectedIndex, row, constraints.maxHeight);
      if (widget.selectedIndex >= 0 && wanted != _revealed) {
        _revealed = wanted;
        WidgetsBinding.instance.addPostFrameCallback((_) => _reveal(row));
      }
      return Scrollbar(
        key: const ValueKey('home_nav_scrollbar'),
        controller: _controller,
        thumbVisibility: overflows,
        child: widget.builder(context, _controller, height, gap),
      );
    },
  );
}

enum _NavLabel {
  hosts,
  groups,
  logs,
  forwarding,
  keychain,
  snippets,
  workspaces,
  files,
  audit,
  devices,
  settings,
}

/// Number of unresolved sync conflicts beside the Settings item.
class _CountBadge extends StatelessWidget {
  const _CountBadge({required this.count, super.key});
  final int count;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
    decoration: BoxDecoration(
      color: context.palette.orange.withValues(alpha: .15),
      // A capsule.
      borderRadius: BorderRadius.circular(999),
    ),
    child: Text(
      '$count',
      style: TextStyle(fontSize: 10, color: context.palette.orange),
    ),
  );
}

class _NavItem {
  const _NavItem(this.page, this.icon, this.labelId);
  final WorkspacePage page;
  final IconData icon;
  final _NavLabel labelId;

  String label(AppLocalizations l10n) => switch (labelId) {
    _NavLabel.hosts => l10n.hosts,
    _NavLabel.groups => l10n.groups,
    _NavLabel.logs => l10n.r7NavLogs,
    _NavLabel.forwarding => l10n.r7NavPortForwarding,
    _NavLabel.keychain => l10n.r7NavKeychain,
    _NavLabel.snippets => l10n.r7NavSnippets,
    _NavLabel.workspaces => l10n.workspaceLayouts,
    _NavLabel.files => l10n.files,
    _NavLabel.audit => l10n.auditLog2,
    _NavLabel.devices => l10n.devices,
    _NavLabel.settings => l10n.settings,
  };
}

/// Whether a destination is offered to the signed-in account at all.
bool _cloudNavItemAvailable(
  AppController app,
  _NavItem item, {
  required bool forwarding,
}) =>
    (item.page != WorkspacePage.forwarding || forwarding) &&
    app.canShowWorkspacePage(item.page);

/// Pages that do not need an open Vault.
bool pageWorksWithoutVault(WorkspacePage page) =>
    page == WorkspacePage.settings ||
    page == WorkspacePage.sync ||
    page == WorkspacePage.devices ||
    page == WorkspacePage.admin;

/// The workspace menu's "Go to" submenu: every page the account may open
/// except Settings, which has a place of its own in the menu's last section.
WorkspaceAction cloudGoToMenu(
  AppController app,
  ValueChanged<WorkspacePage> onNavigate, {
  bool forwarding = false,
}) => WorkspaceAction.submenu(
  'workspace_menu_go_to',
  currentL10n.workspaceMenuGoTo,
  Icons.explore_outlined,
  [
    for (final item in CloudSideNavigation._items.where(
      (item) =>
          item.page != WorkspacePage.settings &&
          _cloudNavItemAvailable(app, item, forwarding: forwarding),
    ))
      _cloudPageAction(app, item, onNavigate),
  ],
);

WorkspaceAction _cloudPageAction(
  AppController app,
  _NavItem item,
  ValueChanged<WorkspacePage> onNavigate,
) => WorkspaceAction(
  'cloud-page-${item.page.name}',
  item.label(currentL10n),
  item.icon,
  () => onNavigate(item.page),
  enabled: app.activeVault != null || pageWorksWithoutVault(item.page),
);

/// The workspace menu's last section: which Vault is open (a submenu once
/// there is a choice), sync, Settings, the admin console and lock.
List<WorkspaceAction> cloudAccountActions(
  AppController app,
  ValueChanged<WorkspacePage> onNavigate, {
  bool forwarding = false,
}) {
  final all = app.page == WorkspacePage.hosts && app.allHomeVaults;
  WorkspaceAction vaultAction(String vaultId) => WorkspaceAction(
    'cloud-vault-$vaultId',
    // credential-visibility: mark admin-visible Vaults in the switcher.
    credentialVisibilityVaultMenuLabel(
      currentL10n,
      app.vaults.firstWhere((vault) => vault.id == vaultId),
      currentL10n.vaultVaultname(teamVaultDisplayName(app, vaultId)),
    ),
    teamVaultIcon(app, vaultId),
    () => app.selectHomeVault(vaultId),
    checked: !all && app.activeVault?.id == vaultId,
  );
  final active = app.activeVault;
  final settings = CloudSideNavigation._items
      .where(
        (item) =>
            item.page == WorkspacePage.settings &&
            _cloudNavItemAvailable(app, item, forwarding: forwarding),
      )
      .firstOrNull;
  return [
    WorkspaceAction.submenu(
      'workspace_menu_vaults',
      all
          ? vaultFilterLabel(currentL10n, app.homeFilter)
          : active == null
          ? currentL10n.vaults
          : currentL10n.vaultVaultname(teamVaultDisplayName(app, active.id)),
      all
          ? Icons.layers_outlined
          : active == null
          ? Icons.lock_outline
          : teamVaultIcon(app, active.id),
      [
        if (app.canMixHomeVaults)
          WorkspaceAction(
            'cloud-vault-all',
            currentL10n.all,
            Icons.layers_outlined,
            () => app.selectHomeVault(null),
            checked: all && app.homeFilter == VaultScopeFilter.all,
          ),
        for (final vault in app.vaults) vaultAction(vault.id),
        for (final pending in app.pendingVaultAccess)
          WorkspaceAction(
            'cloud-vault-pending-${pending.vaultId}',
            '${pending.label} · ${currentL10n.vaultAccessPending}',
            Icons.hourglass_empty_rounded,
            () {},
            enabled: false,
          ),
      ],
    ),
    if (active != null)
      WorkspaceAction(
        'cloud-sync-now',
        topBarSyncLabel(app.syncDisplayStatus, app.pendingCount),
        syncIcon(app.syncDisplayStatus),
        () => runSyncFromUi(app),
        enabled: !app.syncing,
      ),
    // Sync and conflicts lives in Settings; while conflicts wait, the menu
    // leads there directly, as the sidebar's Settings item does.
    if (app.unresolvedConflictCount > 0)
      WorkspaceAction(
        'cloud-sync-conflicts',
        '${currentL10n.syncAndConflicts} · ${app.unresolvedConflictCount}',
        Icons.warning_amber_rounded,
        () => onNavigate(WorkspacePage.sync),
      ),
    if (settings != null) _cloudPageAction(app, settings, onNavigate),
    if (app.instanceAccess.opensConsole)
      WorkspaceAction(
        'cloud_admin_console',
        currentL10n.adminSiteOpen,
        Icons.admin_panel_settings_outlined,
        () => onNavigate(WorkspacePage.admin),
      ),
    WorkspaceAction(
      'cloud-lock',
      currentL10n.lockWorkspace,
      Icons.lock_outline,
      app.lock,
    ),
  ];
}
