import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_controller.dart';
import '../../domain/models.dart';
import '../../domain/quick_connect.dart';
import '../../domain/window_combination.dart';
import '../../l10n/l10n.dart';
import '../../ssh/scp_transfer_types.dart';
import '../../sync/local_vault_import.dart';
import '../../web_update/web_app_update_monitor.dart';
import '../app_density.dart';
import '../app_motion.dart';
import '../app_theme.dart';
import '../cloud_settings.dart';
import '../file_workspace_tabs.dart';
import '../ios_native/ios_native.dart';
import '../settings_scaffold.dart';
import '../workspace_controls.dart';
import '../session_logs_page.dart';
import '../session_workspace.dart';
import '../terminal_tools_sidebar.dart';
import '../vault_lifecycle.dart';
import '../vault_members.dart';
import 'audit_page.dart';
import 'credentials_page.dart';
import 'devices_page.dart';
import 'groups_page.dart';
import 'hosts_page.dart';
import 'navigation.dart';
import 'saved_workspaces_page.dart';
import 'snippets_page.dart';
import 'sync_section.dart';
import 'terminal_page.dart';

/// Sessions a restart would end: every open tab that is connected or
/// connecting, whatever its protocol (SSH, Telnet, RDP/VNC, shell, serial).
int openSessionCount(AppController app) => app.terminalTabs
    .where(
      (tab) =>
          !tab.closed &&
          tab.cloudVaultId == null &&
          (tab.connection != null ||
              tab.state == 'connected' ||
              tab.state == 'connecting'),
    )
    .length;

class CloudWorkspacePage extends StatelessWidget {
  const CloudWorkspacePage({
    super.key,
    required this.terminalPageKey,
    required this.page,
    this.previewId,
    required this.terminalTools,
    required this.onQuickConnect,
    required this.app,
    required this.onOpenFiles,
    required this.onSessionFiles,
    required this.onOpenGroup,
    required this.onSaveGroupLayout,
    required this.onResetGroupLayout,
    required this.sessionWorkspace,
    required this.dragScope,
    required this.fileTabs,
    required this.onOpenWindowCombination,
    required this.openingCombination,
    required this.onWorkspaceSelect,
    required this.onWorkspaceClose,
    required this.onEndCloudSsh,
    required this.onWorkspaceUnsplit,
    required this.onWorkspaceDuplicate,
    this.onWorkspaceSplit,
    this.workspaceSplitTargets,
    this.enableWebCommandSuggestionsForTesting = false,
    this.localImport,
    this.webAppUpdateMonitor,
    this.onArchiveExportStarting,
    this.onArchiveExport,
    this.forwardingBuilder,
    this.iosNavigator,
    this.homeActions = const [],
  });

  /// The shell supplies the Forwarding page builder when available.
  final Widget Function()? forwardingBuilder;
  final WorkspacePage page;
  final Widget? iosNavigator;
  final List<WorkspaceAction> homeActions;
  final GlobalKey<CloudTerminalPageState>? terminalPageKey;
  final String? previewId;
  final TerminalToolsWorkspace terminalTools;
  final ValueChanged<QuickConnectRequest> onQuickConnect;
  final AppController app;
  final Future<void> Function(GroupRecord) onOpenGroup,
      onSaveGroupLayout,
      onResetGroupLayout;
  final Future<void> Function(HostRecord, SshTransferProtocol) onOpenFiles;
  final ValueChanged<String> onSessionFiles;
  final SessionWorkspaceController sessionWorkspace;
  final FileWorkspaceTabs fileTabs;
  final Future<void> Function(WindowCombination) onOpenWindowCombination;
  final bool openingCombination;
  final ValueChanged<String> onWorkspaceSelect;
  final ValueChanged<String> onWorkspaceClose,
      onWorkspaceUnsplit,
      onWorkspaceDuplicate;
  final Future<void> Function(String) onEndCloudSsh;
  final void Function(String id, Axis axis)? onWorkspaceSplit;
  final Iterable<String> Function()? workspaceSplitTargets;
  final String dragScope;
  final bool enableWebCommandSuggestionsForTesting;
  final LocalVaultImport? localImport;
  final WebAppUpdateMonitor? webAppUpdateMonitor;
  final Future<void> Function()? onArchiveExportStarting;
  final VoidCallback? onArchiveExport;

  @override
  Widget build(BuildContext context) {
    final emptyVault =
        app.activeVault == null && !pageWorksWithoutVault(_shownPage);
    if (isIosPhone(context)) {
      if (emptyVault) return _EmptyVaultWorkspace(app: app);
      return switch (_shownPage) {
        WorkspacePage.logs ||
        WorkspacePage.forwarding ||
        WorkspacePage.savedWorkspaces ||
        WorkspacePage.audit ||
        WorkspacePage.devices ||
        WorkspacePage.sync ||
        WorkspacePage.settings => _settings(iosSections: _iosSections(context)),
        WorkspacePage.groups => _hostsPage(),
        _ => _page(),
      };
    }
    // One stable wrapper for every page: switching category replays a short
    // fade + lift on the incoming page only. The page widgets keep their
    // existing identity rules (no re-keying, no outgoing copy), so terminal
    // views and their GlobalKeys are never mounted twice.
    return MotionEntrance(
      key: const ValueKey('workspace_page_motion'),
      trigger: emptyVault ? null : _shownPage,
      child: emptyVault ? _EmptyVaultWorkspace(app: app) : _page(),
    );
  }

  /// The page actually rendered. The admin console is not one of them: for
  /// an administrator the shell shows it instead of the workspace, and for
  /// anyone else, however the page was selected, this falls back to Hosts.
  WorkspacePage get _shownPage =>
      page == WorkspacePage.admin ? WorkspacePage.hosts : page;

  CloudHostsPage _hostsPage({bool files = false}) => CloudHostsPage(
    key: files ? ValueKey('cloud_files_${app.currentVaultId}') : null,
    files: files,
    iosNavigator: iosNavigator,
    homeActions: homeActions,
    onQuickConnect: onQuickConnect,
    onOpenWindowCombination: onOpenWindowCombination,
    openingCombination: openingCombination,
    app: app,
    onOpenFiles: onOpenFiles,
    onOpenGroup: onOpenGroup,
    onSaveGroupLayout: onSaveGroupLayout,
    onResetGroupLayout: onResetGroupLayout,
  );

  CloudSettingsPage _settings({List<SettingsSection> iosSections = const []}) =>
      CloudSettingsPage(
        app: app,
        sectionToOpen: _shownPage == WorkspacePage.settings
            ? null
            : _shownPage.name,
        iosSections: iosSections,
        syncSection: app.activeVault != null || localImport != null
            ? CloudSyncSettingsSection(app: app, localImport: localImport)
            : null,
        openSessions: () => openSessionCount(app),
        webAppUpdateMonitor: webAppUpdateMonitor,
        onArchiveExportStarting: onArchiveExportStarting,
        onArchiveExport: onArchiveExport,
      );

  // These pages used to be reachable only from the desktop sidebar.
  // Keep their controller-driven entry points (device and audit refresh)
  // and present them in the same Settings stack as the local workspace.
  List<SettingsSection> _iosSections(BuildContext context) {
    final l10n = context.l10n;
    SettingsSection section(
      WorkspacePage page,
      String title,
      IconData icon,
      WidgetBuilder builder, {
      bool refresh = false,
    }) => SettingsSection(
      id: page.name,
      title: title,
      icon: icon,
      iosFullPage: true,
      iosOnTap: refresh
          ? () {
              app.showWorkspacePage(page);
              SettingsScaffold.requestSection(page.name);
            }
          : null,
      builder: builder,
    );
    return [
      if (app.activeVault != null) ...[
        if (forwardingBuilder case final forwarding?)
          section(
            WorkspacePage.forwarding,
            l10n.r7NavPortForwarding,
            IosIcons.forwarding,
            (_) => forwarding(),
          ),
        section(
          WorkspacePage.logs,
          l10n.r7NavLogs,
          Icons.receipt_long_rounded,
          (_) => SessionLogsPage(book: app.sessionLogs),
        ),
        section(
          WorkspacePage.savedWorkspaces,
          l10n.workspaceLayouts,
          Icons.view_quilt_rounded,
          (_) => CloudSavedWorkspacesPage(app: app),
        ),
        section(
          WorkspacePage.audit,
          l10n.auditLog2,
          Icons.history_rounded,
          (_) => CloudAuditPage(app: app),
          refresh: true,
        ),
      ],
      section(
        WorkspacePage.devices,
        l10n.devices,
        Icons.devices_rounded,
        (_) => CloudDevicesPage(app: app),
        refresh: true,
      ),
      if (app.canShowWorkspacePage(WorkspacePage.admin))
        SettingsSection(
          id: 'admin',
          title: l10n.adminSiteOpen,
          icon: Icons.admin_panel_settings_rounded,
          iosOnTap: () => app.showWorkspacePage(WorkspacePage.admin),
          builder: (_) => const SizedBox.shrink(),
        ),
      SettingsSection(
        id: 'lock',
        title: l10n.lockWorkspace,
        icon: IosIcons.lock,
        iosOnTap: app.lock,
        iosDestructive: true,
        builder: (_) => const SizedBox.shrink(),
      ),
    ];
  }

  Widget _page() {
    return switch (_shownPage) {
      WorkspacePage.hosts => _hostsPage(),
      WorkspacePage.groups => CloudGroupsPage(app: app),
      WorkspacePage.credentials => CloudCredentialsPage(app: app),
      WorkspacePage.logs => SessionLogsPage(book: app.sessionLogs),
      WorkspacePage.forwarding => forwardingBuilder?.call() ?? _hostsPage(),
      WorkspacePage.snippets => CloudSnippetsPage(app: app),
      WorkspacePage.savedWorkspaces => CloudSavedWorkspacesPage(app: app),
      WorkspacePage.terminal => CloudTerminalPage(
        key: terminalPageKey,
        previewId: previewId,
        tools: terminalTools,
        app: app,
        sessionWorkspace: sessionWorkspace,
        dragScope: dragScope,
        fileTabs: fileTabs,
        onSessionFiles: onSessionFiles,
        onWorkspaceSelect: onWorkspaceSelect,
        onWorkspaceClose: onWorkspaceClose,
        onEndCloudSsh: onEndCloudSsh,
        onWorkspaceUnsplit: onWorkspaceUnsplit,
        onWorkspaceDuplicate: onWorkspaceDuplicate,
        onWorkspaceSplit: onWorkspaceSplit,
        workspaceSplitTargets: workspaceSplitTargets,
        enableWebCommandSuggestionsForTesting:
            enableWebCommandSuggestionsForTesting,
      ),
      // Files is the Hosts page in its files mode: the same cards, search
      // and sort, for SSH Hosts only, and a card asks SFTP or SCP.
      WorkspacePage.sftp => _hostsPage(files: true),
      WorkspacePage.audit => CloudAuditPage(app: app),
      WorkspacePage.devices => CloudDevicesPage(app: app),
      WorkspacePage.settings || WorkspacePage.sync => _settings(),
      // Never reached: the shell shows the admin console instead of the
      // workspace, not as one of its pages.
      WorkspacePage.admin => const SizedBox.shrink(),
    };
  }
}

class _EmptyVaultWorkspace extends StatelessWidget {
  const _EmptyVaultWorkspace({required this.app});

  final AppController app;

  @override
  Widget build(BuildContext context) {
    if (isIosPhone(context)) {
      final l10n = context.l10n;
      return IosLargeTitlePage(
        title: l10n.vaults,
        slivers: [
          SliverToBoxAdapter(
            child: IosListSection(
              header: l10n.noAccessibleVaults,
              children: [
                for (final pending in app.pendingVaultAccess)
                  PendingVaultRow(pending),
                IosListActionRow(
                  label: l10n.createEncryptedVault,
                  onTap: app.vaultLifecycleBusy
                      ? null
                      : () => createVault(context, app),
                ),
                IosListActionRow(
                  label: l10n.acceptInvitation,
                  onTap: () => acceptVaultInvitation(context, app),
                ),
                IosListActionRow(
                  label: l10n.trustedDevices,
                  onTap: () => app.showWorkspacePage(WorkspacePage.devices),
                ),
              ],
            ),
          ),
        ],
      );
    }
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: appDialogWidth(context, 660)),
          child: Card(
            child: Padding(
              padding: AppDensity.of(context).pagePadding,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.lock_open_rounded,
                    size: AppDensity.of(context).isCompact ? 30 : 34,
                    color: context.palette.lime,
                  ),
                  SizedBox(height: AppDensity.of(context).space5),
                  Text(
                    context.l10n.noAccessibleVaults,
                    style: Theme.of(context).textTheme.titleLarge
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  for (final pending in app.pendingVaultAccess)
                    PendingVaultRow(pending),
                  const SizedBox(height: 20),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      FilledButton.icon(
                        onPressed: app.vaultLifecycleBusy
                            ? null
                            : () => createVault(context, app),
                        icon: const Icon(Icons.create_new_folder_outlined),
                        label: Text(context.l10n.createEncryptedVault),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => acceptVaultInvitation(context, app),
                        icon: const Icon(Icons.mark_email_read_outlined),
                        label: Text(context.l10n.acceptInvitation),
                      ),
                      TextButton.icon(
                        onPressed: () =>
                            app.showWorkspacePage(WorkspacePage.devices),
                        icon: const Icon(Icons.devices_outlined),
                        label: Text(context.l10n.trustedDevices),
                      ),
                    ],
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
