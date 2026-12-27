import 'workspace_chrome_surface.dart';
import '../cloud/host_activity.dart';
import '../ssh/cloud_ssh.dart';
import 'cloud_ssh.dart';
import 'cloud_ssh_collaboration.dart';
import 'host_activity_ui.dart';
import 'device_host_windows.dart';
import '../domain/host_sort.dart';
import 'app_notice.dart';
import 'dialog_frames.dart';
import 'home_vault_switch.dart';
import 'terminal_context_menu.dart';
import 'terminal_font_zoom.dart';
import 'terminal_size_frame.dart';
import '../terminal/terminal_size_follow.dart';
import 'cloud_access/share_host_dialog.dart' show showCloudShareDialog;
import 'cloud_access/team_vaults.dart';
import '../cloud/cloud_access_service.dart' show CloudAccessService;
import '../cloud/team_key_monitor.dart' show TeamKeyNotices;
import 'vault_succession_notice.dart';
import 'app_menu.dart';
import '../platform/file_window_tracking.dart';
import '../platform/window_geometry.dart';
import '../desktop/window/desktop_window.dart';
import '../terminal/live_terminal_window.dart';
import '../terminal/moved_tab.dart';
import 'tab_throw.dart';
import '../domain/window_combination.dart';
import '../domain/window_placement.dart';
import '../platform/server_hosted.dart';
import '../domain/open_workspace_snapshot.dart';
import 'open_workspace_restore.dart';
import 'app_density.dart';
import 'surfaces.dart';
import '../telnet/telnet_ui.dart';
import 'app_motion.dart';
import 'window_combinations.dart';
import '../terminal/keyword_highlighter.dart';
import '../terminal/terminal_tools.dart';
import 'terminal_tools_sidebar.dart';
import '../web/page_address.dart';
import '../mcp/app_mcp_workspace.dart';
import '../mcp/mcp_service.dart';
import '../mcp/mcp_workspace.dart';
import '../mcp/mcp_ui.dart' show McpUiGuard;
import 'mcp_ui_protected.dart';
import 'remote_access_pin_dialogs.dart';
import 'mcp_ui_scope.dart';
import 'mcp_ui_semantics.dart';
import 'settings_controls.dart';
import 'settings_scaffold.dart';
import 'page_kit.dart';
import '../console/local_console.dart';
import 'local_shell_menu.dart';
import 'home_add_sharing_row.dart';
import '../desktop/desktop_view.dart';
import '../desktop/window/desktop_tab_windows.dart';
import 'host_file_session.dart';
import 'file_engine_choice.dart';
import 'host_system_icon.dart';
import 'atermius_icons.dart';
import 'file_workspace_tabs.dart';
import 'group_session_layout.dart';
import 'remote_file_workspace.dart';
import '../platform/files_window_launch.dart';
import '../storage/secure_store.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';
import 'package:xterm/xterm.dart';

import '../app_controller.dart';
import '../api/api_client.dart';
import '../crypto/vault_crypto.dart';
import '../domain/conflict_feed.dart';
import '../domain/device_redaction_capability.dart';
import '../domain/ansible_inventory_metadata.dart';
import '../domain/credential_conflict_merge.dart';
import '../domain/host_security_conflict_merge.dart';
import 'host_login_copy.dart';
import 'mcp_password_export.dart';
import '../domain/host_merge.dart';
import '../domain/models.dart';
import '../domain/connection_source.dart';
import '../remote_access/attach/desktop_attach_client.dart'
    show RemoteMirroredDesktop;
import '../remote_access/attach/remote_tab_binding.dart' show RemoteTabBinding;
import '../remote_access/attach/terminal_attach_client.dart'
    show RemoteAttachedConsole;
import '../remote_access/contracts.dart'
    show RemoteAccessException, RemoteDirectory, RemoteErrorCode;
import '../remote_access/core/remote_access_l10n.dart';
import 'connection_source_field.dart';
import 'remote_devices_page.dart';
import '../domain/quick_connect.dart';
import 'host_search_field.dart';
import 'host_search_palette.dart';
import 'multi_protocol_dialogs.dart';
import 'host_card_layout.dart';
import 'terminal_palette.dart';
import 'paste_safety_dialog.dart';
import 'ssh_user_info_dialog.dart';
import 'terminal_link_dialog.dart';
import 'tab_duplicate_setting.dart';
import '../domain/snippet_invocation.dart';
import '../domain/vault_preference.dart';
import '../domain/workspace_layout.dart';
import 'openssh_config_import_dialog.dart';
import 'termius_transfer_dialog.dart';
import '../import/termius_local_app_import.dart';
import '../import/termius_transfer_target.dart';
import '../import/termius_keychain_bridge.dart';
import 'ansible_inventory_import_dialog.dart';
import '../terminal/terminal_search.dart';
import '../terminal/terminal_shortcuts.dart';
import '../ssh/ssh_service.dart';
import '../ssh/host_operating_system_probe.dart';
import '../ssh/host_operating_system_persistence.dart';
import '../sync/sync_repository.dart';
import '../sync/local_vault_import.dart';
import 'local_vault_import_card.dart';
import 'app_theme.dart';
import 'ssh_forwarding_cloud_source.dart';
import 'ssh_forwarding_page.dart';
import 'ssh_port_forwarding_dialog.dart';
import 'record_history_dialog.dart';
import 'browser_storage_status_card.dart';
import 'host_attachments_dialog.dart';
import 'home_sidebar.dart'
    show
        HomeSidebarAction,
        HomeSidebarFrame,
        HomeSidebarLayout,
        HomeSidebarToggle,
        homeNavigationColor;
import 'group_color_name.dart';
import 'keychain_page.dart';
import 'session_logs_page.dart';
import 'terminal_keybar.dart';
import 'workspace_tab_bar.dart';
import 'workspace_tab_preview.dart';
import 'session_workspace.dart';
import 'workspace_controls.dart';
import 'workspace_status_bar.dart';
import 'session_recovery_overlay.dart';
import 'connect_progress_view.dart';
import 'temporary_jump_host_picker.dart';
import '../ssh/scp_transfer_types.dart';
import '../ssh/scp_transfer_activity.dart';
import '../platform/application_windows.dart';
import '../platform/window_tab_transfer.dart';
import 'new_window.dart';
import 'insecure_server_widgets.dart';
import '../app_update/app_update_controller.dart';
import 'app_update_widgets.dart';
import '../web_update/web_app_update_factory.dart';
import '../web_update/web_app_update_monitor.dart';
import '../l10n/l10n.dart';
import 'admin_panel.dart';
import 'admin_reauth.dart';
import 'admin_table.dart';
// credential-visibility
import 'credential_visibility/credential_visibility_widgets.dart';
import '../credential_visibility/credential_visibility_service.dart';
import 'wallpaper.dart';
import 'admin_sections.dart';
import 'vault_members.dart';
import 'vault_lifecycle.dart';
import 'vault_record_editors.dart';
import 'cloud_settings.dart';
import 'cloud_termius_transfer.dart';
import 'workspace_details.dart';
import 'workspace_widgets.dart';

export 'vault_lifecycle.dart' show VaultLifecycleTile;
export 'vault_record_editors.dart'
    show editRecordOfOpenVault, hostEditorConnectionSources;

const _uuid = Uuid();
const _snack = showWorkspaceNotice;
const _blockFill = workspaceBlockFill;
const _blockRadius = workspaceBlockRadius;

/// How long the notice of a Host opened here by another device stays up:
/// longer than an ordinary notice, since someone at this device may only now
/// look over (a pointer resting on it keeps it up).
const remoteHostOpenedNoticeDuration = Duration(seconds: 8);

// AppController records the sync status and a user-facing error before it
// rethrows foreground failures. Button callbacks cannot propagate that Future
// to a caller, so contain it here after the controller has updated the UI.
Future<void> _runSyncFromUi(AppController app) async {
  try {
    await app.synchronize();
  } catch (_) {
    // The sync status and the notice already surface the failure.
  }
}

Future<void> _refreshDevicesFromUi(AppController app) async {
  try {
    await app.refreshDevices();
  } catch (_) {
    // AppController has already reported the refresh error to the UI.
  }
}

Future<void> _refreshVaultReadinessFromUi(AppController app) async {
  try {
    await app.refreshVaultDeviceRows(recoverCurrentDevice: true);
  } catch (_) {
    // AppController retains a safe, user-facing refresh error for the panel.
  }
}

/// Sessions that restarting the app would cut off.
/// Sessions a restart would end: every open tab that is connected or
/// connecting, whatever its protocol (SSH, Telnet, RDP/VNC, shell, serial).
int _openSessionCount(AppController app) => app.terminalTabs
    .where(
      (tab) =>
          !tab.closed && tab.cloudVaultId == null &&
          (tab.connection != null ||
              tab.state == 'connected' ||
              tab.state == 'connecting'),
    )
    .length;

class AppShell extends StatefulWidget {
  const AppShell({
    required this.controller,
    this.filesLaunch,
    this.movedTab,
    this.localImport,
    this.webAppUpdateMonitor,
    this.enableWebCommandSuggestionsForTesting = false,
    super.key,
  });

  final AppController controller;
  final FilesWindowLaunch? filesLaunch;

  /// The tab of another window this window was started to show.
  final MovedTab? movedTab;

  /// Imports local-only profiles in the background (Settings › Sync and
  /// conflicts); null where there is no local profile storage.
  final LocalVaultImport? localImport;
  final WebAppUpdateMonitor? webAppUpdateMonitor;
  @visibleForTesting
  final bool enableWebCommandSuggestionsForTesting;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> with DialogFrameOwner<AppShell> {
  PageAddressBinding? _pageAddress;

  /// Window-level dialogs: each pane and the Home area is a frame of its own.
  @override
  late final DialogFrameController dialogFrames = DialogFrameController(
    currentFrame: _currentDialogFrame,
  );

  /// Whether the session area (panes, file tabs) is shown rather than Home.
  bool get _sessionAreaShown =>
      app.page == WorkspacePage.terminal || _selectedFileId != null;

  /// The frame of the Home area: one per page, so a dialog stays with the
  /// page it was opened on.
  String? get _homeDialogFrame {
    if (_adminSiteShown) return 'admin';
    if (_sessionAreaShown) return null;
    final page = app.page == WorkspacePage.admin
        ? WorkspacePage.hosts
        : app.page;
    return 'home:${page.name}';
  }

  /// Where a dialog opened from outside every frame (tab row, ☰ menu,
  /// controller prompts) goes: the selected pane, else the Home area.
  String? _currentDialogFrame() {
    if (!mounted) return null;
    if (_homeDialogFrame case final home?) return home;
    return _selectedFileId ?? _sessionWorkspace.selectedId;
  }

  /// Frames of tabs that are gone end with their dialogs; Home's stay. Open
  /// tabs get their host right away.
  void _retainDialogFrames(Set<String> liveTabs) {
    dialogFrames.retain(
      (id) => id == 'admin' || id.startsWith('home:') || liveTabs.contains(id),
    );
    dialogFrames.ensure(liveTabs);
  }

  /// Browser client: remembers the open tabs and brings them back.
  OpenWorkspaceKeeper? _openWorkspace;

  /// The page the address named when the browser client was opened, if any.
  WorkspacePage? _linkedPage;

  /// R7-INTEGRATION(forwarding): after the forwarding branch merges, root
  /// changes this to `=> _buildSshForwardingPage;` (state-owned controller and
  /// source survive leaving the page). Null hides the destination.
  Widget Function()? get _forwardingPageBuilder => _buildSshForwardingPage;

  Future<void> _importOpenSshConfig(
    BuildContext context,
    AppController app,
  ) async {
    final imported = await showOpenSshConfigImportDialog(context, app: app);
    if (mounted && imported != null && context.mounted) {
      _snack(context, currentL10n.importedImportedHostSRecordsAre(imported));
    }
  }

  Future<void> _importAnsibleInventory(
    BuildContext context,
    AppController app,
  ) async {
    final applied = await showAnsibleInventoryImportDialog(context, app: app);
    if (mounted && applied != null && context.mounted) {
      _snack(context, currentL10n.appliedAppliedInventoryChangeSHost(applied));
    }
  }

  /// Home sidebar Import / Export menu (real existing actions + Termius hook).
  List<HomeSidebarAction> _cloudImportExportActions(
    BuildContext context,
    AppController app,
  ) {
    final writable = app.activeVault?.canWrite == true;
    return [
      HomeSidebarAction(
        id: 'cloud_import_openssh_config',
        label: context.l10n.importSshConfig,
        icon: Icons.file_open_outlined,
        onSelected: () => _importOpenSshConfig(context, app),
        enabled: writable,
      ),
      HomeSidebarAction(
        id: 'cloud_import_ansible_inventory',
        label: context.l10n.importAnsibleInventory,
        icon: Icons.inventory_2_outlined,
        onSelected: () => _importAnsibleInventory(context, app),
        enabled: writable,
      ),
      ?_cloudTermiusTransferAction(context, app),
    ];
  }

  final _terminalTools = TerminalToolsWorkspace();
  late String _searchVaultId = app.currentVaultId;
  final _terminalPageKey = GlobalKey<_TerminalPageState>();
  late final McpWorkspace _mcpWorkspace;
  AppController get app => widget.controller;
  final _tabPreviews = GlobalKey<WorkspacePreviewViewportState>();

  Object? _tabPreviewState(String id) {
    final session = app.visibleTerminalTabs
        .where((tab) => tab.id == id)
        .firstOrNull;
    return workspaceTabPreviewState(
      terminal: session?.terminal,
      desktop: session?.desktop?.display,
    );
  }

  Widget? _tabPreview(BuildContext context, String id) =>
      _tabPreviews.currentState?.preview(id, () {
        final session = app.visibleTerminalTabs
            .where((tab) => tab.id == id)
            .firstOrNull;
        return unpaintedTabPreview(
          files: _fileTabs.find(id)?.controller,
          desktop: session?.desktop?.display,
          terminal: session?.terminal,
          theme: terminalColorThemeOf(
            context,
            app.terminalTheme,
            usesWallpaper: true,
          ),
        );
      });

  final _sessionWorkspace = SessionWorkspaceController();
  final _fileTabs = FileWorkspaceTabs();
  final _tabOrder = WorkspaceTabOrder();
  final _observedConnections = <SshConnection>{};

  /// Home "SSH Forwarding" page state (pending connect-and-start, chosen
  /// session per Host) that survives leaving the page.
  late final _sshForwardingSource = CloudSshForwardingSource(
    app,
    onShowSession: _selectWorkspaceTab,
  );
  SshForwardingController? _sshForwardingControllerOrNull;
  SshForwardingController get _sshForwardingController =>
      _sshForwardingControllerOrNull ??= SshForwardingController(
        source: _sshForwardingSource,
      );
  String? _selectedFileId;
  String? _filesScope;
  bool _launchHandled = false;
  bool _launchRunning = false;
  bool _openingGroup = false;
  int _groupGeneration = 0;
  int _scopeGeneration = 0;
  VoidCallback? _unregisterVisibleOwner;
  final _cloudDragScope = 'cloud-terminal-${_uuid.v4()}';
  WebAppUpdateMonitor? _webUpdateMonitor;
  bool _ownsWebUpdateMonitor = false;
  int? _archivedPendingCount;
  String? _archivedVaultId;
  String? _archivedOutboxFingerprint;
  DateTime? _archiveConfirmedAt;
  ({int pendingCount, String vaultId, String fingerprint})? _archiveExportStart;
  int _controllerNotificationGeneration = 0;
  int _archiveValidationGeneration = 0;

  /// A manager took over a Vault: said once, on every device.
  late final _successions = VaultSuccessionNotices(
    app,
    context: () => mounted ? context : null,
  );

  /// Team Vault keys arrive on their own; owners are told who waits.
  late final _teamKeys = TeamKeyNotices(
    app,
    context: () => mounted ? context : null,
  );

  VoidCallback? _unregisterTrackedFileProvider;
  void _onTrackedFilesChanged() {
    if (mounted) setState(() {});
  }

  FilesWindowLaunch? _trackedFileDescriptor() {
    final expected = widget.filesLaunch;
    if (expected == null ||
        _currentFilesScope == null ||
        app.api == null ||
        !expected.matchesScope(
          FilesWindowWorkspace.cloud,
          app.currentVaultId,
          serverNamespace: secureStorageNamespace(app.api!.baseUrl),
          accountId: app.currentAccountId,
        ))
      return null;
    final file =
        _fileTabs.find(_selectedFileId ?? _sessionWorkspace.selectedId ?? '') ??
        _fileTabs.entries
            .where(
              (e) =>
                  e.host.id == expected.hostId &&
                  e.controller.protocol.name == expected.protocol.name,
            )
            .firstOrNull;
    if (file == null || file.controller.isClosed) return null;
    return FilesWindowLaunch(
      workspace: FilesWindowWorkspace.cloud,
      scopeId: app.currentVaultId,
      serverNamespace: secureStorageNamespace(app.api!.baseUrl),
      accountId: app.currentAccountId,
      hostId: file.host.id,
      protocol: FilesWindowProtocol.values.byName(
        file.controller.protocol.name,
      ),
      initialPath: file.controller.path,
    );
  }

  @override
  void initState() {
    super.initState();
    _teamKeys.start();
    _successions.start();
    _unregisterTrackedFileProvider = registerTrackedFileProvider(
      _trackedFileDescriptor,
      scopeEpoch: () => _scopeGeneration,
    );
    TrackedFilesWindows.instance.addListener(_onTrackedFilesChanged);
    _mcpWorkspace = appMcpWorkspace(
      app,
      ui: McpSemanticsUi.instance,
      requestPasswordExport: mcpPasswordExport(
        () => context,
        currentHost: (id) => app.hosts.where((host) => host.id == id).firstOrNull,
        credentialFor: (host) => app.resolveHostCredential(
          host: host,
          groupId: host.groupId,
          hostCredentialId: host.credentialId,
        ).credential,
      ),
      dialogOpen: dialogFrames.hasDialogs,
      // A file manager pane belongs to the machine whose files it shows.
      uiFrame: (id) => _fileTabs.find(id)?.host.id,
    );
    McpService.instance.attach(_mcpWorkspace);
    _ownsWebUpdateMonitor = widget.webAppUpdateMonitor == null;
    _webUpdateMonitor =
        widget.webAppUpdateMonitor ??
        (kIsWeb ? createWebAppUpdateMonitor() : null);
    _webUpdateMonitor?.addListener(_onWebUpdateChanged);
    if (_webUpdateMonitor != null) unawaited(_webUpdateMonitor!.start());
    app.addListener(_onControllerChanged);
    _unregisterTabTransfer = WindowTabTransfer.instance.register(
      owner: app,
      scope: () {
        final scope = _currentFilesScope;
        return mounted && scope != null ? 'cloud:$scope' : null;
      },
      receive: (moved) => _showMovedTab(moved),
      receiveFiles: _receiveTransferredFiles,
    );
    _syncSessionWorkspace();
    if (browserPageAddressBar() case final bar?) {
      if (bar.linkPending) _linkedPage = pageForPath(bar.linkPath);
      final binding = _pageAddress = PageAddressBinding(
        app,
        bar,
        adminSection: AdminPanel.shownSection,
        adminHome: adminHomeSection,
        openAdminSection: _requestAdminSection,
        openSettingsSection: SettingsScaffold.requestSection,
        hasFileTabs: () => _fileTabs.entries.isNotEmpty,
      );
      // After the frame: following a link notifies listeners.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) binding.attach();
      });
    }
    if (serverHostedClient) {
      // A fresh shell without tabs (after an unlock or a new sign-in on this
      // page) gets the stored tabs back, like a reload does.
      if (!app.terminalTabs.any((tab) => !tab.closed)) {
        app.openWorkspaceRestoreHandled.clear();
      }
      final keeper = _openWorkspace = OpenWorkspaceKeeper(
        app: app,
        scope: () => mounted ? _currentFilesScope : null,
        capture: _captureOpenWorkspace,
        restore: (layout) => _openWindowCombination(layout, automatic: true),
      );
      // After the frame, and after the address was followed: bringing tabs
      // back changes what is on screen.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) keeper.attach([app, _sessionWorkspace]);
      });
    }
    _fileTabs.addListener(_onFilesChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) => _consumeFilesLaunch());
    WidgetsBinding.instance.addPostFrameCallback((_) => _showMovedTab());
    _unregisterVisibleOwner = ApplicationWindows.instance.registerVisibleOwner(
      app,
      () async {
        await TrackedFilesWindows.instance.releaseOwner(app);
        await _fileTabs.closeAll();
        for (final tab in app.visibleTerminalTabs.toList()) {
          await app.closeTerminalTab(tab.id);
        }
      },
    );
    app.askTrustHost = _askTrustHost;
    app.askTrustHostApproval = _askTrustHostApproval;
    app.askSshUserInfo = _askSshUserInfo;
    app.askSshUserInfoInTab = _askSshUserInfoInTab;
    app.onRemoteHostOpened = _remoteHostOpened;
    app.askRemotePin = _remotePrompts.askPin;
    app.askRemoteAllow = _remotePrompts.askAllow;
    app.askServerSourceConfirm = _askServerSourceConfirm;
    app.askHostMaintenanceConfirm = _askHostMaintenance;
  }

  @override
  void dispose() {
    _teamKeys.dispose();
    _successions.dispose();
    _unregisterTabTransfer?.call();
    dialogFrames.dispose();
    _unregisterTrackedFileProvider?.call();
    TrackedFilesWindows.instance.removeListener(_onTrackedFilesChanged);
    unawaited(TrackedFilesWindows.instance.releaseOwner(app));
    McpService.instance.detach(_mcpWorkspace);
    _groupGeneration++;
    _pageAddress?.detach();
    _openWorkspace?.dispose();
    app.removeListener(_onControllerChanged);
    _unregisterVisibleOwner?.call();
    _fileTabs.removeListener(_onFilesChanged);
    _fileTabs.dispose();
    _sessionWorkspace.dispose();
    _terminalTools.dispose();
    _sshForwardingControllerOrNull?.dispose();
    _webUpdateMonitor?.removeListener(_onWebUpdateChanged);
    if (_ownsWebUpdateMonitor) _webUpdateMonitor?.dispose();
    if (app.askTrustHost == _askTrustHost) app.askTrustHost = null;
    if (app.askTrustHostApproval == _askTrustHostApproval) {
      app.askTrustHostApproval = null;
    }
    if (app.askSshUserInfo == _askSshUserInfo) app.askSshUserInfo = null;
    if (app.askSshUserInfoInTab == _askSshUserInfoInTab) {
      app.askSshUserInfoInTab = null;
    }
    if (app.onRemoteHostOpened == _remoteHostOpened) {
      app.onRemoteHostOpened = null;
    }
    if (app.askRemotePin == _remotePrompts.askPin) app.askRemotePin = null;
    if (app.askRemoteAllow == _remotePrompts.askAllow) {
      app.askRemoteAllow = null;
    }
    if (app.askServerSourceConfirm == _askServerSourceConfirm) {
      app.askServerSourceConfirm = null;
    }
    if (app.askHostMaintenanceConfirm == _askHostMaintenance) {
      app.askHostMaintenanceConfirm = null;
    }
    _remotePrompts.dispose();
    super.dispose();
  }

  void _onWebUpdateChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _onArchiveExportStarting() async {
    _archiveExportStart = null;
    final vaultId = app.currentVaultId;
    if (vaultId.isEmpty) return;
    final pendingCount = app.pendingCount;
    final notificationGeneration = _controllerNotificationGeneration;
    final fingerprint = await app.database.pendingOutboxFingerprint(
      vaultId,
      instanceId: app.currentSyncInstanceId,
      serverSpaceId: app.currentSyncServerSpaceId,
    );
    if (!mounted ||
        notificationGeneration != _controllerNotificationGeneration ||
        app.currentVaultId != vaultId ||
        app.pendingCount != pendingCount) {
      return;
    }
    _archiveExportStart = (
      pendingCount: pendingCount,
      vaultId: vaultId,
      fingerprint: fingerprint,
    );
  }

  void _onArchiveExported() {
    unawaited(_recordArchiveExported());
  }

  Future<void> _recordArchiveExported() async {
    final start = _archiveExportStart;
    _archiveExportStart = null;
    if (!mounted || start == null) return;
    final currentFingerprint = await app.database.pendingOutboxFingerprint(
      start.vaultId,
      instanceId: app.currentSyncInstanceId,
      serverSpaceId: app.currentSyncServerSpaceId,
    );
    if (!mounted) return;
    final coversCurrentOutbox =
        app.currentVaultId == start.vaultId &&
        app.pendingCount == start.pendingCount &&
        currentFingerprint == start.fingerprint;
    setState(() {
      if (!coversCurrentOutbox) {
        _clearPendingOutboxArchive();
        return;
      }
      _archivedPendingCount = start.pendingCount;
      _archivedVaultId = start.vaultId;
      _archivedOutboxFingerprint = currentFingerprint;
      _archiveConfirmedAt = DateTime.now();
      _archiveValidationGeneration++;
    });
  }

  void _clearPendingOutboxArchive() {
    _archivedPendingCount = null;
    _archivedVaultId = null;
    _archivedOutboxFingerprint = null;
    _archiveConfirmedAt = null;
  }

  bool get _pendingOutboxArchiveCoversCurrentState {
    if (app.pendingCount == 0) return true;
    final confirmedAt = _archiveConfirmedAt;
    return _archivedPendingCount == app.pendingCount &&
        _archivedVaultId == app.currentVaultId &&
        _archivedOutboxFingerprint != null &&
        confirmedAt != null &&
        DateTime.now().difference(confirmedAt) <= const Duration(minutes: 20);
  }

  Future<bool> _pendingOutboxArchiveStillCoversCurrentState() async {
    final vaultId = app.currentVaultId;
    if (vaultId.isEmpty) return app.pendingCount == 0;
    final projectedPendingCount = app.pendingCount;
    final actualPendingCount = await app.refreshPendingCountForVault(vaultId);
    if (app.currentVaultId != vaultId ||
        actualPendingCount != projectedPendingCount ||
        app.pendingCount != actualPendingCount) {
      return false;
    }
    if (actualPendingCount == 0) return true;
    if (!_pendingOutboxArchiveCoversCurrentState) return false;
    final archivedFingerprint = _archivedOutboxFingerprint;
    if (archivedFingerprint == null) return false;
    final fingerprint = await app.database.pendingOutboxFingerprint(
      vaultId,
      instanceId: app.currentSyncInstanceId,
      serverSpaceId: app.currentSyncServerSpaceId,
    );
    final covered =
        _pendingOutboxArchiveCoversCurrentState &&
        app.currentVaultId == vaultId &&
        fingerprint == archivedFingerprint;
    if (!covered && mounted) {
      setState(_clearPendingOutboxArchive);
    }
    return covered;
  }

  Future<void> _refreshPendingOutboxArchiveCoverage() async {
    final archivedFingerprint = _archivedOutboxFingerprint;
    final archivedVaultId = _archivedVaultId;
    if (archivedFingerprint == null || archivedVaultId == null) return;
    final validationGeneration = ++_archiveValidationGeneration;
    if (app.currentVaultId != archivedVaultId ||
        app.pendingCount != _archivedPendingCount) {
      if (mounted && validationGeneration == _archiveValidationGeneration) {
        setState(_clearPendingOutboxArchive);
      }
      return;
    }
    final fingerprint = await app.database.pendingOutboxFingerprint(
      archivedVaultId,
      instanceId: app.currentSyncInstanceId,
      serverSpaceId: app.currentSyncServerSpaceId,
    );
    if (!mounted || validationGeneration != _archiveValidationGeneration) {
      return;
    }
    if (app.currentVaultId != archivedVaultId ||
        app.pendingCount != _archivedPendingCount ||
        fingerprint != archivedFingerprint) {
      setState(_clearPendingOutboxArchive);
    }
  }

  Future<bool> _askTrustHost(String endpoint, String fingerprint) =>
      _confirmSshHostKey(context, endpoint: endpoint, fingerprint: fingerprint);

  Future<bool> _askTrustHostApproval(KnownHostApprovalRequest request) {
    // Reviews arrive one at a time. Each is shown inside the pane of the tab
    // that asks for it, never over the whole window, and the tab is not
    // selected for it: its tab shows a yellow dot until it is answered.
    final tabId = request.tabId;
    final tab = tabId == null || !mounted
        ? null
        : app.visibleTerminalTabs.where((tab) => tab.id == tabId).firstOrNull;
    if (tab != null) {
      final answer = tab.connectProgress.ask(request);
      setState(() {});
      return answer.whenComplete(() {
        if (mounted) setState(() {});
      });
    }
    // A tab shown in another window (or no tab at all) asks here instead.
    return _confirmSshHostKey(
      context,
      endpoint: request.endpoint,
      fingerprint: request.fingerprint,
      algorithm: request.algorithm,
      previouslyRevoked: request.previouslyRevoked,
      legacyAlgorithms: request.legacyAlgorithms,
      offlineTransportUnavailable: request.offlineTransportUnavailable,
    );
  }

  Future<List<String>?> _askSshUserInfo(
    HostRecord host,
    SSHUserInfoRequest request,
    Future<void> cancelled,
  ) async {
    if (!mounted) return null;
    return showSshUserInfo(context, host, request, cancelled);
  }

  /// A keyboard-interactive request inside tab [tabId]'s pane only: a tab
  /// that another device opened here, or one attached to a Host session on
  /// another device (design §7.7a). It waits there until the tab is shown.
  Future<List<String>?> _askSshUserInfoInTab(
    String tabId,
    HostRecord host,
    SSHUserInfoRequest request,
    Future<void> cancelled,
  ) async {
    if (!mounted) return null;
    return showSshUserInfo(context, host, request, cancelled, frameId: tabId);
  }

  /// Another device opened [hostName] here as tab [tabId], which is not
  /// selected (I17): a notice says so and offers to show it.
  void _remoteHostOpened(String tabId, String deviceName, String hostName) {
    if (!mounted) return;
    final l10n = context.l10n;
    AppNotices.maybeOf(context)?.show(
      l10n.remoteHostOpenedNotice(deviceName, hostName),
      icon: Icons.devices_outlined,
      key: ValueKey('remote-host-opened-$tabId'),
      duration: remoteHostOpenedNoticeDuration,
      // Its Show button selects that tab: the MCP ui_* tools may use it only
      // as far as they may use the tab.
      frame: tabId,
      action: AppNoticeAction(
        key: const ValueKey('remote-host-opened-show'),
        label: l10n.remoteHostOpenedShow,
        onPressed: () {
          if (mounted && app.terminalTabFor(tabId) != null) {
            _selectWorkspaceTab(tabId);
          }
        },
      ),
    );
  }

  /// `AppController.askHostMaintenanceConfirm`: asked in the active pane.
  Future<bool> _askHostMaintenance(
    HostRecord host,
    HostMaintenance mark,
  ) async => mounted && await confirmHostMaintenance(context, host, mark);

  /// `AppController.askServerSourceConfirm` (design I35): before a Host
  /// whose source is Server sends its credentials to the server for the
  /// first time on this device, a dialog in the active pane shows what the
  /// server gets. The controller asks once per Host and remembers a yes.
  Future<bool> _askServerSourceConfirm(HostRecord host) async {
    if (!mounted) return false;
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialog) => McpUiProtected(
        child: AlertDialog(
          key: const ValueKey('server_source_confirm'),
          title: Text(dialog.l10n.connectionSourceConfirmTitle(host.name)),
          content: Text(dialog.l10n.cloudSshTrustNotice),
          actions: [
            TextButton(
              key: const ValueKey('server_source_confirm_cancel'),
              onPressed: () => Navigator.pop(dialog, false),
              child: Text(dialog.l10n.cancel),
            ),
            FilledButton(
              key: const ValueKey('server_source_confirm_accept'),
              onPressed: () {
                // Sending credentials to the server is the user's decision.
                if (!McpUiGuard.active) Navigator.pop(dialog, true);
              },
              child: Text(dialog.l10n.connectionSourceConfirmAction),
            ),
          ],
        ),
      ),
    );
    return confirmed == true;
  }

  /// Remote access prompts (design §7.5, §7.13): requester prompts open in
  /// the connecting tab's pane, A's Allow/Deny prompt in this window.
  late final _remotePrompts = RemoteAccessPromptHost(
    context: () => mounted ? context : null,
    paneOf: (tabId) {
      final tab = app.visibleTerminalTabs
          .where((tab) => tab.id == tabId)
          .firstOrNull;
      return tab == null
          ? null
          : RemotePromptPane(frameId: tab.id, progress: tab.connectProgress);
    },
    selfFingerprint: () => app.remoteAccess.keyFingerprint,
  );

  String? get _currentFilesScope =>
      app.api == null ||
          app.currentAccountId == null ||
          app.workspaceLocked ||
          app.currentVaultId.isEmpty
      ? null
      : '${secureStorageNamespace(app.api!.baseUrl)}|${app.currentAccountId}|${app.currentVaultId}';

  bool _matchesLaunch(FilesWindowLaunch launch) =>
      !app.workspaceLocked &&
      app.api != null &&
      launch.matchesScope(
        FilesWindowWorkspace.cloud,
        app.currentVaultId,
        serverNamespace: secureStorageNamespace(app.api!.baseUrl),
        accountId: app.currentAccountId,
      );

  void _onFilesChanged() {
    if (!mounted) return;
    final hadSelectedFile = _selectedFileId != null;
    final liveIds = {
      ...app.visibleTerminalTabs.map((tab) => tab.id),
      ..._fileTabs.entries.map((entry) => entry.id),
    };
    for (final id in {
      ..._sessionWorkspace.sessionIds,
      ..._sessionWorkspace.groupedSessionIds.expand((ids) => ids),
    }.toList()) {
      if (!liveIds.contains(id)) _sessionWorkspace.remove(id);
    }
    _retainDialogFrames(liveIds);
    if (_fileTabs.find(_selectedFileId ?? '') == null) {
      _selectedFileId = _fileTabs.find(_sessionWorkspace.selectedId ?? '')?.id;
      if (hadSelectedFile &&
          _selectedFileId == null &&
          _sessionWorkspace.selectedId != null) {
        app.activateTerminalTab(_sessionWorkspace.selectedId!);
      }
    }
    setState(() {});
    _leaveEmptySessionArea();
  }

  /// The session area is never shown empty: once no session tab, no file tab
  /// and no staged layout is left in it, Home takes its place. Sessions are
  /// opened from Home and switched in the tab row, so there is nothing an
  /// empty area could offer. True when Home was put back, which notifies the
  /// controller's listeners (this shell included).
  bool _leaveEmptySessionArea() {
    if (app.page != WorkspacePage.terminal ||
        app.activeSavedWorkspaceId != null ||
        _fileTabs.entries.isNotEmpty ||
        app.visibleTerminalTabs.any((tab) => !tab.closed)) {
      return false;
    }
    app.leaveEmptySessionArea();
    return true;
  }

  /// Takes in the tab this window was started for.
  VoidCallback? _unregisterTabTransfer;

  Future<String?> _receiveTransferredFiles(FilesWindowLaunch launch, bool Function() current) async {
    if (!current() || !_matchesLaunch(launch)) return null;
    final scope = _currentFilesScope;
    // Files are the SSH endpoint's, whatever the Host's default protocol.
    final host = app.hosts
        .where((host) => host.id == launch.hostId)
        .firstOrNull
        ?.tryForProtocol(HostProtocol.ssh);
    if (host == null) return null;
    final session = await resolveHostFileSession<TerminalTabSession>(
      hostId: host.id,
      sessions: () => app.terminalTabs,
      sessionId: (session) => session.id,
      sessionHostId: (session) => session.host?.protocol == HostProtocol.ssh
          ? session.host?.id
          : null,
      isConnected: (session) => !session.closed && session.state == 'connected' && session.connection != null,
      connect: () => app.openTerminalTab(host),
    );
    if (!mounted || !current() || scope != _currentFilesScope || session == null) return null;
    await _openSessionFiles(session.id,
      protocol: launch.protocol == FilesWindowProtocol.scp ? SshTransferProtocol.scp : SshTransferProtocol.sftp,
      initialPath: launch.initialPath,
      reuseExisting: false,
    );
    return _fileTabs.find(_selectedFileId ?? '')?.id;
  }

  Future<String?> _showMovedTab([MovedTab? incoming]) async {
    final moved = incoming ?? widget.movedTab;
    final scope = _currentFilesScope;
    if (!mounted || moved == null || moved.taken) return null;
    final client = moved.isDesktop ? null : await moved.takeTerminal();
    final desktop = moved.isDesktop ? await moved.takeDesktop() : null;
    if (client == null && desktop == null) return null;
    final String id;
    try {
      if (!mounted || scope != _currentFilesScope)
        throw StateError('Workspace changed.');
      if (client != null) {
        id = app.showMovedTerminalTab(client);
      } else {
        id = app.showMovedDesktopTab(desktop!);
      }
    } on Object {
      // Not shown here after all (the workspace was locked or left
      // meanwhile): the window it came from keeps it.
      unawaited(client?.close());
      unawaited(desktop?.close());
      return null;
    }
    setState(() => _selectedFileId = null);
    app.showWorkspacePage(WorkspacePage.terminal);
    // Once the tab is on screen the window it came from hides its own.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      client?.confirmReady();
      desktop?.confirmReady();
    });
    WidgetsBinding.instance.scheduleFrame();
    unawaited(
      (client?.done ?? desktop!.done).then((_) async {
        final mergeClient = client?.tabMerge ?? desktop?.tabMerge;
        final merged = mergeClient?.merged == true;
        if (!merged) return;
        // The controller also observes done and removes the old mirror tab.
        await Future<void>.delayed(Duration.zero);
        if (mounted &&
            app.visibleTerminalTabs.isEmpty &&
            _fileTabs.entries.isEmpty) {
          await ApplicationWindows.instance.requestParentClose();
        }
      }),
    );
    return id;
  }

  /// The copy of a tab that flies out of this window while the window that
  /// takes the tab is starting.
  TabThrowHandle _throwTab(String id, String title, Offset? dropPosition) =>
      TabThrow.start(
        context,
        tabId: id,
        title: title,
        icon: const Icon(Icons.open_in_new),
        dropPosition: dropPosition,
      );

  Future<void> _consumeFilesLaunch() async {
    final launch = widget.filesLaunch;
    if (!mounted ||
        launch == null ||
        _launchHandled ||
        _launchRunning ||
        !_matchesLaunch(launch))
      return;
    _launchRunning = true;
    _launchHandled = true;
    try {
      final host = app.hosts
          .where((host) => host.id == launch.hostId)
          .firstOrNull;
      if (host == null) throw StateError(context.l10n.theHostSpecifiedByTheFile);
      await _openHostFiles(
        host,
        launch.protocol == FilesWindowProtocol.scp
            ? SshTransferProtocol.scp
            : SshTransferProtocol.sftp,
        initialPath: launch.initialPath,
      );
      if (mounted) confirmTrackedFileTabReady();
    } catch (error) {
      if (mounted) _snack(context, app.friendlyError(error), error: true);
    } finally {
      _launchRunning = false;
    }
  }

  Future<void> _openHostFiles(
    HostRecord host,
    SshTransferProtocol protocol, {
    String? initialPath,
    HostConnectionSource? sourceOverride,
  }) async {
    final scope = _currentFilesScope;
    if (scope == null) return;
    // Files are the SSH endpoint's, whatever the Host's default protocol.
    final ssh = host.tryForProtocol(HostProtocol.ssh);
    if (ssh == null) return;
    host = ssh;
    final viaDevice = sourceOverride?.deviceId;
    final tab = await resolveHostFileSession<TerminalTabSession>(
      hostId: host.id,
      sessions: () => app.terminalTabs,
      sessionId: (s) => s.id,
      // Only an SSH tab of the Host has the connection files need. Files
      // through another device (I33) reuse only a connection that already
      // goes through it.
      sessionHostId: (s) =>
          s.host?.protocol == HostProtocol.ssh &&
              (viaDevice == null || s.remoteDeviceId == viaDevice)
          ? s.host?.id
          : null,
      isConnected: (s) =>
          !s.closed && s.state == 'connected' && s.connection != null,
      connect: () =>
          app.openTerminalTabForFiles(host, sourceOverride: sourceOverride),
    );
    if (!mounted ||
        scope != _currentFilesScope ||
        tab == null ||
        tab.host?.id != host.id)
      return;
    await _openSessionFiles(
      tab.id,
      protocol: protocol,
      initialPath: initialPath,
    );
  }

  void _probeHostOperatingSystems() {
    final scope = _currentFilesScope;
    if (scope == null) return;
    _observedConnections.removeWhere(
      (connection) =>
          !app.terminalTabs.any((tab) => identical(tab.connection, connection)),
    );
    for (final tab in app.terminalTabs) {
      final connection = tab.connection;
      final host = tab.host;
      if (tab.closed ||
          tab.state != 'connected' ||
          connection == null ||
          host == null ||
          host.protocol != HostProtocol.ssh ||
          !_observedConnections.add(connection))
        continue;
      final vaultId = app.currentVaultId;
      final generation = _scopeGeneration;
      bool current() =>
          generation == _scopeGeneration &&
          mounted &&
          _currentFilesScope == scope &&
          !tab.closed &&
          tab.state == 'connected' &&
          identical(app.terminalTabFor(tab.id), tab) &&
          identical(tab.connection, connection);
      unawaited(
        () async {
          final observation = await HostOperatingSystemProbe().detect(
            connection,
          );
          if (!current()) return;
          await HostOperatingSystemPersistence.saveCloud(
            controller: app,
            connectedHost: host,
            observation: observation.system,
            bannerFallback: observation.fromBanner,
            vaultId: vaultId,
            isCurrentConnection: current,
          );
        }().catchError((Object _) {}),
      );
    }
  }

  void _syncSessionWorkspace() {
    if (_currentFilesScope != null && app.api != null)
      validateTrackedFileScope(
        FilesWindowWorkspace.cloud,
        app.currentVaultId,
        serverNamespace: secureStorageNamespace(app.api!.baseUrl),
        accountId: app.currentAccountId,
      );
    final scope = _currentFilesScope;
    if (_filesScope != scope) {
      _groupGeneration++;
      _scopeGeneration++;
      _filesScope = scope;
      unawaited(TrackedFilesWindows.instance.releaseOwner(app));
      // Terminal tabs outlive a Vault change, and so do their splits: only
      // the user takes a pane out of a split (or closes its tab). Panes of
      // tabs that are gone, the file tabs closed here included, leave the
      // layout below.
      _selectedFileId = null;
      unawaited(_fileTabs.closeAll());
    }
    _probeHostOperatingSystems();
    _fileTabs.retainConnections({
      for (final tab in app.terminalTabs)
        if (!tab.closed && tab.state == 'connected' && tab.connection != null)
          tab.id: tab.connection!,
    });
    if (app.page != WorkspacePage.terminal) _selectedFileId = null;
    final visible = {
      ...app.visibleTerminalTabs.map((tab) => tab.id),
      ..._fileTabs.entries.map((entry) => entry.id),
    };
    for (final id in {
      ..._sessionWorkspace.sessionIds,
      ..._sessionWorkspace.groupedSessionIds.expand((ids) => ids),
    }.toList()) {
      if (!visible.contains(id)) _sessionWorkspace.remove(id);
    }
    _retainDialogFrames(visible);
    final active = _selectedFileId ?? app.activeTerminalTabId;
    if (active != null &&
        visible.contains(active) &&
        _sessionWorkspace.selectedId != active) {
      _sessionWorkspace.activate(active);
    }
  }

  /// The open tabs as the layout the browser client remembers by itself: the
  /// tabs of saved Hosts in tab-bar order, with their splits. Null when no
  /// tab is open.
  WindowCombination? _captureOpenWorkspace() {
    final tabs = _tabOrder.ordered([
      for (final tab in app.terminalTabs)
        if (!tab.closed) tab.id,
    ]);
    if (tabs.isEmpty) return null;
    return captureWindowCombination(
      id: OpenWorkspaceSnapshot.layoutId,
      name: OpenWorkspaceSnapshot.layoutId,
      sessionIds: tabs,
      workspace: _sessionWorkspace,
      describe: (id) {
        final tab = app.terminalTabFor(id);
        final host = tab?.host;
        return tab == null ||
                tab.closed ||
                tab.console != null ||
                tab.isMoved ||
                // A colleague's window is not this account's to bring back.
                tab.cloudGuest ||
                host == null ||
                (tab.cloudVaultId != null && tab.cloudSession == null)
            ? null
            : CombinationPane(
                kind: host.protocol.name,
                hostId: host.id,
                cloudSessionId: tab.cloudSession?.id,
              );
      },
    );
  }

  /// Puts the active tab of the tabs that were brought back in front. They
  /// show on the terminal page, unless the address the browser client was
  /// opened with names another page: that page stays in front.
  void _showRestoredTab(String id) {
    final linked = _linkedPage;
    if (linked == null || linked == WorkspacePage.terminal) {
      return _selectWorkspaceTab(id);
    }
    _sessionWorkspace.activate(id);
    app.activateTerminalTab(id);
  }

  bool _openingCombination = false;
  Future<void> _saveWindowCombination() async {
    final scope = _currentFilesScope;
    final generation = _scopeGeneration;
    if (scope == null) return;
    final name = await askWindowCombinationName(context);
    if (name == null ||
        !mounted ||
        scope != _currentFilesScope ||
        generation != _scopeGeneration)
      return;
    try {
      final recipe = await captureWindowCombinationWithPlacements(
        id: const Uuid().v4(),
        name: name,
        sessionIds: [
          ...app.terminalTabs.where((t) => !t.closed && t.cloudVaultId == null).map((t) => t.id),
          ..._fileTabs.entries.map((e) => e.id),
        ],
        workspace: _sessionWorkspace,
        owner: app,
        isCurrent: () =>
            mounted &&
            scope == _currentFilesScope &&
            generation == _scopeGeneration,
        fileOwner: (id) => _fileTabs.find(id)?.sourceSessionId,
        describe: (id) {
          final file = _fileTabs.find(id);
          if (file != null)
            return CombinationPane(
              kind: file.controller.protocol.name,
              hostId: file.host.id,
              remotePath: file.controller.path,
            );
          final tab = app.terminalTabs.where((t) => t.id == id).firstOrNull;
          if (tab == null || tab.closed) return null;
          if (tab.isMoved) {
            // Saved as its Host: opening the layout connects from here.
            final host = app.movedTabHost(tab);
            return host == null
                ? null
                : CombinationPane(kind: host.protocol.name, hostId: host.id);
          }
          if (tab.console != null)
            return CombinationPane(
              kind: 'console',
              serialPort: tab.consoleSerialPort,
              baudRate: tab.consoleBaudRate,
              shell: tab.consoleSerialPort == null ? tab.consoleShell : null,
            );
          final host = tab.host;
          return host == null
              ? null
              : CombinationPane(kind: host.protocol.name, hostId: host.id);
        },
      );
      if (!mounted ||
          scope != _currentFilesScope ||
          generation != _scopeGeneration)
        return;
      await app.saveWindowCombinations([...app.windowCombinations, recipe]);
      if (mounted &&
          scope == _currentFilesScope &&
          generation == _scopeGeneration)
        {
_snack(
          context,
          recipe.windows.any((w) => w.placement == null)
              ? context.l10n.windowSetSavedSomeSeparateWindows
              : context.l10n.windowSetSavedEncrypted,
        );
}
    } catch (error) {
      if (mounted &&
          scope == _currentFilesScope &&
          generation == _scopeGeneration)
        _snack(context, app.friendlyError(error), error: true);
    }
  }

  Future<String?> _detachCombinationWindow(
    int index,
    CombinationWindow window,
    String id,
  ) async {
    final tab = app.terminalTabFor(id);
    if (tab == null || tab.closed) return null;
    if (tab.desktop == null) {
      // A separate window mirrors a live terminal: it opens once the pane
      // that is still connecting has connected.
      if (!await _terminalTabConnected(id)) return null;
      await _detachSession(id);
      return ApplicationWindows.instance.isDetached(app, id) ? id : null;
    }
    final scope = _currentFilesScope, generation = _scopeGeneration;
    bool current() =>
        mounted &&
        scope != null &&
        scope == _currentFilesScope &&
        generation == _scopeGeneration &&
        app.terminalTabFor(id) == tab;
    final viewport = window.viewport;
    final windowId = viewport == null ? id : '$id#savedMonitor$index';
    final opened = await ApplicationWindows.instance.detachDesktop(
      owner: app,
      windowId: windowId,
      session: tab.desktop!,
      spec: DesktopWindowSpec(
        title: tab.host?.name ?? context.l10n.remoteDesktop,
        workspace: movedTabCloudWorkspace,
        hostId: tab.host?.id,
        viewport: viewport == null
            ? null
            : Rect.fromLTWH(
                viewport['x']!.toDouble(),
                viewport['y']!.toDouble(),
                viewport['width']!.toDouble(),
                viewport['height']!.toDouble(),
              ),
      ),
      onDetached: () {
        if (current() && viewport == null) app.markTerminalDetached(id, true);
      },
      onUserClosed: () async {
        if (current() && viewport == null) await app.closeTerminalTab(id);
      },
      onRestored: () {
        if (current() && viewport == null) {
          app.markTerminalDetached(id, false);
          app.showWorkspacePage(WorkspacePage.terminal);
        }
      },
    );
    return opened ? windowId : null;
  }

  /// Completes once the attempt the tab is making has an outcome: true when
  /// its session is connected, false when the attempt failed or was stopped,
  /// or the tab was closed.
  Future<bool> _terminalTabConnected(String id) async {
    final tab = app.terminalTabFor(id);
    if (tab == null) return false;
    final outcome = Completer<bool>();
    void check() {
      if (outcome.isCompleted) return;
      if (!mounted || tab.closed || !identical(app.terminalTabFor(id), tab)) {
        outcome.complete(false);
      } else if (tab.state == 'connected') {
        outcome.complete(true);
      } else if (!tab.connectProgress.isLoading) {
        outcome.complete(false);
      }
    }

    app.addListener(check);
    tab.connectProgress.addListener(check);
    check();
    try {
      return await outcome.future;
    } finally {
      app.removeListener(check);
      tab.connectProgress.removeListener(check);
    }
  }

  /// Tabs announce the result of their connection in the message bar, each
  /// announcement replacing the one before. What could not be opened at all
  /// is said after the tabs in [ids] have announced theirs, so that it is
  /// not replaced right away.
  Future<void> _connectResultsAnnounced(Iterable<String> ids) async {
    await Future.wait(ids.map(_terminalTabConnected));
    if (!mounted) return;
    await WidgetsBinding.instance.endOfFrame;
    if (mounted) AppNotices.maybeOf(context)?.clear();
  }

  /// Opens a saved window set as its split right away: every pane gets its
  /// tab at once and connects on its own, showing its progress (and failure,
  /// with retry) in that pane. The home page is busy only until the panes
  /// exist. File panes follow once their SSH owner is connected, separate
  /// windows once the session they show is.
  ///
  /// [automatic] opens the tabs the browser client remembered by itself
  /// ([OpenWorkspaceKeeper]) the same way, but quietly: a Host that is gone
  /// or cannot be opened is left out and nothing is reported.
  Future<void> _openWindowCombination(
    WindowCombination recipe, {
    bool automatic = false,
  }) async {
    final scope = _currentFilesScope;
    final generation = _scopeGeneration;
    if (scope == null || _openingCombination) return;
    bool current() =>
        mounted &&
        scope == _currentFilesScope &&
        generation == _scopeGeneration;
    setState(() => _openingCombination = true);
    void panesOpened() {
      if (mounted && _openingCombination) {
        setState(() => _openingCombination = false);
      }
    }

    try {
      if (!automatic) {
        final latest = app.windowCombinations
            .where((value) => value.id == recipe.id).firstOrNull;
        if (latest == null || !current()) return;
        recipe = latest;
      }
      // The pane's Host as a view of the protocol the pane used (a Host
      // with several protocols reopens the one that was open).
      HostRecord? paneHost(CombinationPane pane) => app.hosts
          .where((h) => h.id == pane.hostId)
          .firstOrNull
          ?.tryForProtocol(combinationPaneProtocol(pane.kind));

      bool resolvable(CombinationPane pane) {
        if (pane.kind == 'console') return true;
        return paneHost(pane) != null;
      }

      var independentPlacementFailures = 0;
      Map<int, String>? placed;
      Future<int>? mainWindowFailures;
      // What was in front before an attached file pane opened as a tab, and
      // the pane this restore selected itself.
      ({WorkspacePage page, String? id})? frontBeforeFile;
      String? selectedHere;
      bool shown(String id) =>
          _fileTabs.find(id) != null ||
          app.visibleTerminalTabs.any((t) => t.id == id && !t.closed);
      final result = await CombinationRestoreCoordinator().restore(
        recipe: recipe,
        isCurrent: current,
        onSessions: (sessions) {
          final before = placed;
          placed = sessions;
          if (before == null) {
            // Every terminal pane has its tab: show the split now. Each pane
            // reports its own connection from here on.
            if (sessions.isNotEmpty) {
              applyWindowCombination(recipe, _sessionWorkspace, sessions);
              final selected = selectedHere = _sessionWorkspace.selectedId;
              if (selected != null) {
                automatic
                    ? _showRestoredTab(selected)
                    : _selectWorkspaceTab(selected);
              }
              mainWindowFailures = restoreWindowCombinationPlacements(
                recipe: recipe,
                sessions: sessions,
                isCurrent: current,
                detach: _detachCombinationWindow,
                applyDetached: (id, value) => ApplicationWindows.instance
                    .applyWindowPlacement(app, id, value),
                closeDetached: (id) =>
                    ApplicationWindows.instance.closeSession(app, id),
                separateWindows: false,
              ).catchError((Object _) => 1);
            }
            panesOpened();
            return;
          }
          // A file pane joined its connected owner: it takes its saved place
          // unless the panes were rearranged meanwhile. Whatever the user
          // brought to the front stays there; otherwise the saved active
          // pane is selected.
          final moved = extendWindowCombination(
            recipe,
            _sessionWorkspace,
            placed: {
              for (final entry in before.entries)
                if (shown(entry.value)) entry.key: entry.value,
            },
            sessions: {
              for (final entry in sessions.entries)
                if (shown(entry.value)) entry.key: entry.value,
            },
          );
          final front = frontBeforeFile;
          frontBeforeFile = null;
          if (front == null) return;
          if (front.page != WorkspacePage.terminal) {
            setState(() => _selectedFileId = null);
            app.showWorkspacePage(front.page);
            return;
          }
          var back = front.id;
          if (moved && back == selectedHere) {
            back = selectedHere = _sessionWorkspace.selectedId;
          }
          if (back != null && shown(back)) _selectWorkspaceTab(back);
        },
        independentPane: (index) =>
            recipe.windows.any((w) => w.pane == index && w.independentFile),
        openIndependent: (index, pane) async {
          final window = recipe.windows.firstWhere(
            (w) => w.pane == index && w.independentFile,
          );
          final child = await openTrackedFilesWindow(
            FilesWindowLaunch(
              workspace: FilesWindowWorkspace.cloud,
              scopeId: app.currentVaultId,
              serverNamespace: secureStorageNamespace(app.api!.baseUrl),
              accountId: app.currentAccountId,
              hostId: pane.hostId!,
              protocol: FilesWindowProtocol.values.byName(pane.kind),
              initialPath: pane.remotePath ?? '/',
            ),
            owner: app,
            placement: window.placement,
            isCurrent: current,
          );
          final ready = await child.ready.timeout(
            const Duration(seconds: 5),
            onTimeout: () => false,
          );
          if (!current()) {
            await child.stopTracking();
            return false;
          }
          if (window.placement != null &&
              (!ready || !await child.initialPlacementApplied))
            independentPlacementFailures++;
          return true;
        },
        // A window set opens whole or not at all; remembered tabs open as
        // far as their Hosts still exist.
        canResolve: automatic ? (_) => true : resolvable,
        openAttachedFile: (pane, ownerId) async {
          if (!current()) return null;
          final host = paneHost(pane);
          if (host == null || host.protocol != HostProtocol.ssh) return null;
          // The owner connects in its own pane; its files follow it.
          if (!await _terminalTabConnected(ownerId) || !current()) return null;
          final owner = app.visibleTerminalTabs
              .where(
                (t) =>
                    t.id == ownerId &&
                    t.host?.id == host.id &&
                    t.connection != null &&
                    t.state == 'connected',
              )
              .firstOrNull;
          if (owner == null ||
              owner.host?.protocol != host.protocol ||
              owner.host?.address != host.address ||
              owner.host?.port != host.port ||
              owner.host?.username != host.username ||
              owner.host?.jumpHostId != host.jumpHostId)
            return null;
          if (kIsWeb) return null;
          final beforeFiles = _fileTabs.entries.map((e) => e.id).toSet();
          frontBeforeFile = (
            page: app.page,
            id: _selectedFileId ?? app.activeTerminalTabId,
          );
          await _openSessionFiles(
            owner.id,
            protocol: pane.kind == 'scp'
                ? SshTransferProtocol.scp
                : SshTransferProtocol.sftp,
            reuseExisting: false,
            initialPath: pane.remotePath ?? '/',
          );
          if (!current()) return null;
          return _fileTabs.entries
              .where(
                (e) =>
                    !beforeFiles.contains(e.id) &&
                    e.host.id == host.id &&
                    e.sourceSessionId == owner.id &&
                    e.controller.protocol.name == pane.kind,
              )
              .lastOrNull
              ?.id;
        },
        // Returns as soon as the pane's tab exists; it keeps connecting (and
        // reports a failure) there.
        open: (pane) async {
          if (automatic && !resolvable(pane)) return null;
          if (pane.kind == 'console') {
            if (pane.serialPort == null
                ? !localConsoleSupported
                : !serialConsoleSupported) {
              return null;
            }
            final before = app.terminalTabs.map((t) => t.id).toSet();
            if (pane.serialPort == null) {
              await app.openLocalShellTab(
                launch: pane.shell ?? LocalShellLaunch.systemDefault,
              );
            } else {
              await app.openConsoleTab(
                serialPort: pane.serialPort,
                baudRate: pane.baudRate ?? 115200,
              );
            }
            // A console that could not start (a serial port that cannot open
            // now: adapter not attached, another adapter, access declined)
            // keeps its pane, with the reason and retry.
            return app.visibleTerminalTabs
                .where((t) => !before.contains(t.id) && !t.closed)
                .firstOrNull
                ?.id;
          }
          final host = paneHost(pane);
          if (host == null) return null;
          String? opened;
          final connecting = pane.cloudSessionId != null
              ? app.openServerSyncTab(
                  host,
                  resumeSessionId: pane.cloudSessionId,
                  onTabOpened: (id) => opened = id,
                )
              : app.openTerminalTab(
                  host,
                  userStarted: !automatic,
                  onTabOpened: (id) => opened = id,
                );
          // Refused before a tab existed (tab limit, no credential, ...).
          if (opened == null) await connecting;
          unawaited(connecting.catchError((Object _) {}));
          return opened;
        },
      );
      panesOpened();
      if (result == null || result.stale || !current() || automatic) return;
      final windowFailures =
          independentPlacementFailures +
          (await mainWindowFailures ?? 0) +
          (result.sessions.isEmpty && result.independentOpened == 0
              ? 0
              : await restoreWindowCombinationPlacements(
                  recipe: recipe,
                  sessions: result.sessions,
                  isCurrent: current,
                  detach: _detachCombinationWindow,
                  applyDetached: (id, value) => ApplicationWindows.instance
                      .applyWindowPlacement(app, id, value),
                  closeDetached: (id) =>
                      ApplicationWindows.instance.closeSession(app, id),
                  mainWindow: mainWindowFailures == null,
                ));
      if (!current()) return;
      if (windowFailures > 0 || result.failures > 0) {
        await _connectResultsAnnounced(result.sessions.values);
        if (!current()) return;
      }
      if (windowFailures > 0 && result.failures == 0)
        {
_snack(context, currentL10n.someSeparateWindowsOrWindowPositions, error: true,
        );
}
      if (result.failures > 0)
        {
_snack(
          context,
          currentL10n.windowSetOpenedValuevalueCountSessions(result.sessions.length + result.independentOpened, recipe.panes.length, result.failures,
              ) +
              (windowFailures > 0 ? currentL10n.windowfailuresPlural11MoreWindow(windowFailures) : ''),
          error: true,
        );
}
    } catch (error) {
      if (current() && !automatic) {
        _snack(context, app.friendlyError(error), error: true);
      }
    } finally {
      panesOpened();
    }
  }

  /// Opens the Group as one split tab right away. Members that are not open
  /// yet get their pane at once and connect at the same time, each showing
  /// its own progress (and failure, with retry) in that pane; nothing waits
  /// on the home page. A member that could not get a tab at all (the tab
  /// limit, a missing credential) is reported here.
  Future<void> _openGroup(GroupRecord group) async {
    final scope = _currentFilesScope;
    if (scope == null || _openingGroup) return;
    final generation = ++_groupGeneration;
    setState(() => _openingGroup = true);
    GroupRecord? connectedGroup;
    bool current() =>
        mounted &&
        generation == _groupGeneration &&
        scope == _currentFilesScope &&
        identical(
          app.groups.where((candidate) => candidate.id == group.id).firstOrNull,
          connectedGroup,
        );
    final sessionsByPane = <String, String>{};
    final usedSessions = <String>{};
    try {
      final latest = app.groups
          .where((candidate) => candidate.id == group.id)
          .firstOrNull;
      if (latest == null) return;
      connectedGroup = latest;
      // A Group connects its Hosts' SSH endpoints.
      final groupHostIds = GroupSessionLayout.groupHosts(
        latest,
        app.groups,
        sshHostViews(app.hosts),
      ).map((host) => host.id).toSet();
      final saved = GroupSessionLayout.read(latest);
      if (saved == null && groupHostIds.length > 32)
        {
throw FormatException(context.l10n.eachGroupLayoutCanConnectUp);
}
      final layout =
          saved ?? GroupSessionLayout.forHosts(groupHostIds.toList());
      if (layout.panes.isEmpty) throw StateError(context.l10n.thisGroupHasNoConnectableSsh);
      Object? refused;
      final openedHere = <String>[];
      for (final pane in layout.panes) {
        if (!current()) break;
        final host = app.hosts
            .where(
              (host) =>
                  host.id == pane.hostId && groupHostIds.contains(host.id),
            )
            .firstOrNull
            ?.tryForProtocol(HostProtocol.ssh);
        if (host == null) continue;
        // A member that is connected, or still connecting, keeps its tab; one
        // that failed or was stopped is tried again in its tab.
        final open = app.visibleTerminalTabs
            .where(
              (tab) =>
                  !usedSessions.contains(tab.id) &&
                  !tab.closed &&
                  tab.host != null &&
                  matchesGroupHostConnection(tab.host!, host),
            )
            .toList();
        var id = open
            .where(
              (tab) =>
                  (tab.state == 'connected' &&
                      (tab.connection != null || tab.remoteSpawnedHost)) ||
                  tab.connectProgress.isLoading,
            )
            .firstOrNull
            ?.id;
        if (id == null) {
          id = open
              .where((tab) => app.canRetryTerminalConnect(tab.id))
              .firstOrNull
              ?.id;
          if (id != null) {
            unawaited(app.retryTerminalConnect(id));
            openedHere.add(id);
          }
        }
        if (id == null) {
          String? opened;
          final connecting = app.openTerminalTab(
            host,
            onTabOpened: (id) => opened = id,
          );
          if (opened == null) {
            // Refused before a tab existed: only this page can say so.
            try {
              await connecting;
            } catch (error) {
              refused ??= error;
            }
            if (!current()) break;
          } else {
            // Its pane shows this attempt and its failure.
            unawaited(connecting.catchError((Object _) {}));
          }
          id = opened;
          if (opened != null) openedHere.add(opened!);
        }
        if (id == null) continue;
        usedSessions.add(id);
        sessionsByPane[pane.paneId] = id;
      }
      if (current() && sessionsByPane.isNotEmpty) {
        layout.apply(_sessionWorkspace, sessionIdsByPane: sessionsByPane);
        final selected = _sessionWorkspace.selectedId;
        if (selected != null) app.activateTerminalTab(selected);
        _selectedFileId = null;
        app.showWorkspacePage(WorkspacePage.terminal);
      }
      if (refused != null) {
        // The Group can be opened again while the reason waits its turn.
        if (mounted) setState(() => _openingGroup = false);
        await _connectResultsAnnounced(openedHere);
        throw refused;
      }
    } catch (error) {
      if (current())
        _snack(
          context,
          error is FormatException
              ? error.message
              : error is StateError
              ? error.message
              : app.friendlyError(error),
          error: true,
        );
    } finally {
      if (mounted) setState(() => _openingGroup = false);
    }
  }

  Future<void> _saveGroupLayout(GroupRecord group) async {
    final scope = _currentFilesScope;
    if (scope == null) return;
    try {
      final latest = app.groups
          .where((candidate) => candidate.id == group.id)
          .firstOrNull;
      final root = _sessionWorkspace.root;
      if (latest == null || root == null)
        {
throw StateError(context.l10n.thisWindowHasNoSshLayout);
}
      final hostIds = GroupSessionLayout.groupHosts(
        latest,
        app.groups,
        sshHostViews(app.hosts),
      ).map((host) => host.id).toSet();
      final layout = GroupSessionLayout.capture(
        root: root,
        // A Group layout holds SSH sessions; another protocol's tab of a
        // member Host is not one of them.
        hostIdsBySession: {
          for (final tab in app.visibleTerminalTabs)
            if (tab.host != null &&
                tab.host!.protocol == HostProtocol.ssh &&
                hostIds.contains(tab.host!.id))
              tab.id: tab.host!.id,
        },
        selectedSessionId: _sessionWorkspace.selectedId,
      );
      if (scope != _currentFilesScope || !mounted) return;
      await app.saveGroup(
        layout.writeTo(latest),
        isCurrentContext: () =>
            mounted &&
            scope == _currentFilesScope &&
            identical(
              app.groups
                  .where((candidate) => candidate.id == latest.id)
                  .firstOrNull,
              latest,
            ),
      );
      if (mounted && scope == _currentFilesScope)
        {
_snack(context, context.l10n.theCurrentWindowLayoutForThis);
}
    } catch (error) {
      if (mounted && scope == _currentFilesScope)
        _snack(context, _groupMutationError(app, error), error: true);
    }
  }

  Future<void> _resetGroupLayout(GroupRecord group) async {
    final scope = _currentFilesScope;
    if (scope == null) return;
    final latest = app.groups
        .where((candidate) => candidate.id == group.id)
        .firstOrNull;
    if (latest == null) return;
    try {
      await app.saveGroup(
        GroupSessionLayout.clear(latest),
        isCurrentContext: () =>
            mounted &&
            scope == _currentFilesScope &&
            identical(
              app.groups
                  .where((candidate) => candidate.id == latest.id)
                  .firstOrNull,
              latest,
            ),
      );
      if (mounted && scope == _currentFilesScope) _snack(context, context.l10n.groupLayoutReset);
    } catch (error) {
      if (mounted && scope == _currentFilesScope)
        _snack(context, _groupMutationError(app, error), error: true);
    }
  }

  Future<void> _openSessionFiles(
    String id, {
    SshTransferProtocol protocol = SshTransferProtocol.sftp,
    String? initialPath,
    bool reuseExisting = true,
  }) async {
    if (app.workspaceLocked) return;
    final tab = app.terminalTabFor(id);
    if (tab?.moved case final moved? when !tab!.closed) {
      // The connection is the other window's: its files open there.
      moved.openFiles(protocol);
      return;
    }
    final spawnedOn = tab?.remoteDeviceId;
    if (tab != null &&
        !tab.closed &&
        tab.remoteSpawnedHost &&
        spawnedOn != null &&
        tab.host?.protocol == HostProtocol.ssh) {
      // The session runs on another device: its files open through that
      // device with this device's own SSH connection (I33).
      return _openHostFiles(
        tab.host!,
        protocol,
        initialPath: initialPath,
        sourceOverride: HostConnectionSource.device(spawnedOn),
      );
    }
    if (tab == null ||
        tab.closed ||
        tab.state != 'connected' ||
        tab.connection == null ||
        tab.host == null ||
        tab.host!.protocol != HostProtocol.ssh)
      return;
    app.activateTerminalTab(id);
    final entry = _fileTabs.open(
      sourceSessionId: id,
      host: tab.host!,
      connection: tab.connection!,
      protocol: protocol,
      initialPath: initialPath ?? tab.sftpPath,
      reuseExisting: reuseExisting,
    );
    if (mounted) _selectWorkspaceTab(entry.id);
  }

  /// Body of the Home sidebar "SSH Forwarding" destination (wired by the
  /// navigation branch). Starts go through [AppController.openTerminalTab].
  // ignore: unused_element (embedded by the navigation branch's Home sidebar)
  Widget _buildSshForwardingPage({String? initialHostId}) => SshForwardingPage(
    source: _sshForwardingSource,
    controller: _sshForwardingController,
    initialHostId: initialHostId,
  );

  void _selectWorkspaceTab(String id) {
    if (!mounted) return;
    final file = _fileTabs.find(id);
    setState(() => _selectedFileId = file?.id);
    if (id == 'hosts') {
      app.showWorkspacePage(WorkspacePage.hosts);
      return;
    }
    _sessionWorkspace.activate(id);
    if (file == null) app.activateTerminalTab(id);
    app.showWorkspacePage(WorkspacePage.terminal);
  }

  /// Duplicate tab. Unless the user chose to switch to the copy (Settings ›
  /// Workspace › Tabs), the copy is only added to the tab bar: the selected
  /// tab, or Home, stays in front.
  Future<void> _duplicateWorkspaceTab(String id) async {
    final switchToCopy = TabDuplicateController.instance.switchToCopy;
    final file = _fileTabs.find(id);
    if (file != null) {
      if (file.controller.isClosed || _currentFilesScope == null) return;
      final copy = _fileTabs.open(
        sourceSessionId: file.sourceSessionId,
        host: file.host,
        connection: file.controller.connection,
        protocol: file.controller.protocol,
        initialPath: file.controller.path,
        reuseExisting: false,
      );
      if (switchToCopy) _selectWorkspaceTab(copy.id);
      return;
    }
    final tab = app.terminalTabFor(id);
    if (tab == null || tab.closed) return;
    // A view of another device's session (terminal, console or desktop)
    // has nothing here to copy: its console is the remote one and its Host
    // a placeholder, so a copy would be a local shell or a local dial.
    // A Host session on another device is copied like any Host tab.
    if (tab.remote != null && !tab.remoteSpawnedHost) return;
    if (switchToCopy) setState(() => _selectedFileId = null);
    try {
      if (tab.isMoved) {
        // The session is another window's: a copy is a new connection to
        // its Host from here, where this Vault has that Host.
        final host = app.movedTabHost(tab);
        if (host == null) return;
        await app.openTerminalTab(host, activate: switchToCopy);
      } else if (tab.console != null && !tab.remoteSpawnedHost) {
        // Serial stays serial; a shell keeps its kind and working directory.
        await app.duplicateConsoleTab(id, activate: switchToCopy);
      } else if (tab.cloudVaultId != null && tab.host != null) {
        await app.openCloudSshTab(tab.host!, activate: switchToCopy);
      } else if (tab.host != null) {
        await app.openTerminalTab(tab.host!, activate: switchToCopy);
      }
      if (mounted && switchToCopy) {
        app.showWorkspacePage(WorkspacePage.terminal);
      }
    } catch (error) {
      if (mounted) _snack(context, app.friendlyError(error), error: true);
    }
  }

  void _unsplitWorkspaceTab(String id) {
    if (!_sessionWorkspace.unsplit(id)) return;
    final survivor = _sessionWorkspace.selectedId;
    if (survivor != null) _selectWorkspaceTab(survivor);
    if (mounted) setState(() {});
  }

  Future<void> _closeWorkspaceTab(String id) async {
    if (_fileTabs.find(id) != null) {
      await _fileTabs.close(id);
    } else {
      await _fileTabs.closeSource(id);
      await app.closeTerminalTab(id);
    }
  }

  final Set<String> _endingCloudTabs = {};

  /// The Remote devices page (design §7.7, §7.8) in the current frame;
  /// [consoleOnly] for "Console on another device".
  void _showRemoteDevices({bool consoleOnly = false}) => unawaited(
    showRemoteDevicesPage(
      context,
      AppRemoteDevicesHost(
        app,
        onOpenFiles: (host, deviceId) => _openHostFiles(
          host,
          SshTransferProtocol.sftp,
          sourceOverride: HostConnectionSource.device(deviceId),
        ),
      ),
      consoleOnly: consoleOnly,
    ),
  );

  String _remoteDeviceLabel(String deviceId) =>
      app.remoteDeviceDisplayName(deviceId) ??
      context.l10n.connectionSourceUnknownDevice;

  /// The device a tab goes through, shows a session of, or (on the target)
  /// was started from: the tab's device badge (design §13.3, §9).
  String? _remoteTabDevice(TerminalTabSession tab) {
    final id =
        tab.remote?.deviceId ??
        tab.remoteDeviceId ??
        app.remoteSpawnedBy(tab.id) ??
        app.remoteOpenedForAttached(tab.id);
    return id == null ? null : _remoteDeviceLabel(id);
  }

  /// Take/Release control, Detach and "End on `<device>`" of a tab attached
  /// to a session of another device (C4's requester API).
  List<WorkspaceAction> _remoteTabActions(TerminalTabSession tab) {
    final binding = tab.remote;
    if (binding == null || tab.closed) return const [];
    final console = tab.console, desktop = tab.desktop;
    final control = console is RemoteAttachedConsole && !console.isClosed
        ? console.control
        : desktop is RemoteMirroredDesktop && !desktop.isClosed
        ? desktop.control
        : null;
    final live = control != null;
    final holding = control?.value.holding ?? false;
    final l10n = context.l10n;
    final id = tab.id;
    return [
      if (live && holding)
        WorkspaceAction(
          'release_control',
          l10n.remoteDevicesReleaseControl,
          Icons.pan_tool_outlined,
          () => _runRemoteTabAction(
            binding,
            () => app.releaseRemoteControl(id),
          ),
        )
      else if (live)
        WorkspaceAction(
          'take_control',
          l10n.remoteSessionTakeControl,
          Icons.keyboard_outlined,
          () => _takeRemoteTabControl(id, binding),
        ),
      WorkspaceAction(
        'detach',
        l10n.remoteDevicesDetach,
        Icons.link_off_rounded,
        () => _runRemoteTabAction(binding, () => app.detachRemote(id)),
      ),
      if (binding.spawned)
        WorkspaceAction(
          'end_on_device',
          l10n.remoteDevicesEndOn(_remoteDeviceLabel(binding.deviceId)),
          Icons.stop_circle_outlined,
          () => _runRemoteTabAction(binding, () => app.endRemoteSpawned(id)),
          destructive: true,
        ),
    ];
  }

  Future<void> _runRemoteTabAction(
    RemoteTabBinding binding,
    Future<void> Function() action,
  ) async {
    try {
      await action();
    } on Object catch (error) {
      if (!mounted) return;
      _snack(
        context,
        remoteAccessErrorText(
          error,
          deviceName: _remoteDeviceLabel(binding.deviceId),
        ),
        error: true,
      );
    }
  }

  /// Takes the controller lease; while another device holds it, asks in the
  /// tab's pane first. Not available to the MCP ui_* tools (I29).
  Future<void> _takeRemoteTabControl(
    String tabId,
    RemoteTabBinding binding,
  ) async {
    if (McpUiGuard.active) return;
    await _runRemoteTabAction(binding, () async {
      try {
        await app.takeRemoteControl(tabId);
      } on RemoteAccessException catch (error) {
        if (error.code != RemoteErrorCode.controlBusy || !mounted) rethrow;
        final confirmed = await showAppDialog<bool>(
          context: context,
          frameId: tabId,
          builder: (dialog) => McpUiProtected(
            child: AlertDialog(
              title: Text(dialog.l10n.remoteSessionTakeOverTitle),
              content: Text(dialog.l10n.remoteSessionTakeOverMessage),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialog, false),
                  child: Text(dialog.l10n.cancel),
                ),
                FilledButton(
                  key: const ValueKey('remote_tab_takeover_confirm'),
                  onPressed: () {
                    if (!McpUiGuard.active) Navigator.pop(dialog, true);
                  },
                  child: Text(dialog.l10n.remoteSessionTakeOver),
                ),
              ],
            ),
          ),
        );
        if (confirmed == true && !McpUiGuard.active) {
          await app.takeRemoteControl(tabId, takeover: true);
        }
      }
    });
  }

  Future<void> _endCloudWorkspaceTab(String id) async {
    if (!_endingCloudTabs.add(id)) return;
    try {
      await confirmEndCloudSshTab(context, app, id);
    } catch (error) {
      if (mounted) _snack(context, app.friendlyError(error), error: true);
    } finally {
      _endingCloudTabs.remove(id);
    }
  }

  Future<void> _detachWorkspaceTab(String id, {Offset? dropPosition}) async {
    if (TabThrow.leaving.value.contains(id)) return;
    final file = _fileTabs.find(id);
    final tab = file == null ? app.terminalTabFor(id) : null;
    if (file == null) {
      // A tab that was itself moved here stays in this window.
      if (tab == null || tab.closed || tab.detached || tab.isMoved) return;
      if (tab.desktop == null
          ? tab.connection == null && tab.telnet == null && tab.console == null
          : tab.desktop!.state != 'connected') {
        return;
      }
    }
    // The other window is a whole Atermius window and takes a moment to
    // start: meanwhile the tab is thrown out of this one.
    final thrown = _throwTab(
      id,
      file?.title ?? tab?.host?.name ?? context.l10n.terminal,
      dropPosition,
    );
    var moved = false;
    try {
      final screenPoint = dropPosition == null ? null
          : await WindowGeometry.instance.screenPositionForTabDrop(dropPosition);
      final receiver = screenPoint == null ? null
          : await WindowTabTransfer.instance.destination(app, screenPoint);
      final placement = dropPosition == null || receiver != null
          ? null
          : await WindowGeometry.instance.placementForTabDrop(dropPosition);
      if (!mounted) return;
      moved = file != null
          ? await _detachFile(id, initialPlacement: placement, receiver: receiver)
          : await _detachSession(
              id,
              initialPlacement: placement,
              receiver: receiver,
            );
      if (moved &&
          receiver != null &&
          mounted &&
          app.visibleTerminalTabs.isEmpty &&
          _fileTabs.entries.isEmpty) {
        unawaited(ApplicationWindows.instance.requestParentClose());
      }
    } finally {
      thrown.finish(moved: moved);
    }
  }

  Future<bool> _detachFile(
    String id, {
    SavedWindowPlacement? initialPlacement,
    WindowTabReceiver? receiver,
  }) async {
    final entry = _fileTabs.find(id);
    final scope = _currentFilesScope;
    if (entry == null || scope == null || !supportsFilesWindows) return false;
    try {
      await _fileTabs.moveToWindow(
        receiver: receiver,
        entry,
        launch: FilesWindowLaunch(
          workspace: FilesWindowWorkspace.cloud,
          scopeId: app.currentVaultId,
          hostId: entry.host.id,
          serverNamespace: secureStorageNamespace(app.api!.baseUrl),
          accountId: app.currentAccountId,
          protocol: entry.controller.protocol == SshTransferProtocol.scp
              ? FilesWindowProtocol.scp
              : FilesWindowProtocol.sftp,
          initialPath: entry.controller.path,
        ),
        owner: app,
        placement: initialPlacement,
        isCurrent: () => mounted && scope == _currentFilesScope,
      );
      return true;
    } catch (_) {
      if (mounted) _snack(context, context.l10n.couldntOpenTheFileWindow, error: true);
      return false;
    }
  }

  /// [newSession]: the pane handle's direction choices always open a fresh
  /// connection (or Console copy) beside [id] instead of pairing it with an
  /// already-open tab; those are offered separately as explicit partners.
  Future<void> _splitSession(
    String id,
    Axis axis, {
    bool newSession = false,
  }) async {
    final file = _fileTabs.find(id);
    final otherFile = _fileTabs.entries
        .where((entry) => entry.id != id)
        .firstOrNull;
    if (file != null || (!newSession && otherFile != null)) {
      final target =
          _sessionWorkspace.sessionIds
              .where((value) => value != id)
              .firstOrNull ??
          otherFile?.id ??
          file?.sourceSessionId;
      final liveIds = {
        ...app.visibleTerminalTabs.map((tab) => tab.id),
        ..._fileTabs.entries.map((entry) => entry.id),
      };
      if (target == null || !liveIds.contains(id) || !liveIds.contains(target))
        return;
      _sessionWorkspace.activate(target);
      _sessionWorkspace.split(
        id,
        target,
        axis == Axis.horizontal
            ? SessionSplitEdge.right
            : SessionSplitEdge.bottom,
      );
      _selectWorkspaceTab(id);
      return;
    }
    final tab = app.terminalTabFor(id);
    if (tab == null || tab.detached) return;
    Future<void>? opening;
    try {
      var source = newSession
          ? null
          : app.visibleTerminalTabs
                .where(
                  (candidate) =>
                      candidate.id != id &&
                      (candidate.connection != null ||
                          candidate.telnet != null ||
                          candidate.desktop != null ||
                          candidate.console != null),
                )
                .firstOrNull;
      // A view of another device's session cannot start a second session
      // of its own: it only splits beside an existing tab.
      if (source == null && tab.remote != null && !tab.remoteSpawnedHost) {
        return;
      }
      // A moved tab's session is another window's: its new pane is a new
      // connection to its Host from here, where this Vault has that Host.
      final newHost = tab.isMoved ? app.movedTabHost(tab) : tab.host;
      if (source == null &&
          tab.console != null &&
          !tab.isMoved &&
          !tab.remoteSpawnedHost) {
        // A lone Console splits into a new independent PTY/serial session.
        final copyId = await app.duplicateConsoleTab(id);
        source = app.visibleTerminalTabs
            .where((candidate) => candidate.id == copyId)
            .firstOrNull;
      } else if (source == null && newHost != null) {
        final previous = app.terminalTabs.map((tab) => tab.id).toSet();
        // The new tab exists before its connection settles: split now so the
        // pane shows the real progress, then report a failure afterwards.
        opening = tab.cloudSession != null && !tab.cloudGuest
            ? app.openCloudSshTab(newHost)
            : app.openTerminalTab(newHost);
        TerminalTabSession? created() => app.visibleTerminalTabs
            .where((tab) => !previous.contains(tab.id))
            .firstOrNull;
        source = created();
        if (source == null) {
          final pending = opening;
          opening = null;
          await pending;
          source = created();
        }
      }
      if (!mounted || source == null || app.terminalTabFor(id) == null) {
        if (opening != null) await opening;
        return;
      }
      _sessionWorkspace.activate(id);
      _sessionWorkspace.split(
        source.id,
        id,
        axis == Axis.horizontal
            ? SessionSplitEdge.right
            : SessionSplitEdge.bottom,
      );
      app.activateTerminalTab(source.id);
      app.showWorkspacePage(WorkspacePage.terminal);
      if (opening != null) await opening;
    } catch (error) {
      if (mounted) _snack(context, app.friendlyError(error), error: true);
    }
  }

  /// Whether the tab is now shown by another window.
  Future<bool> _detachSession(
    String id, {
    SavedWindowPlacement? initialPlacement,
    WindowTabReceiver? receiver,
  }) async {
    final tab = app.terminalTabFor(id);
    if (tab != null && tab.isMoved) return false;
    if (tab != null && !tab.closed && tab.desktop != null) {
      final opened = await _detachCloudDesktop(
        app,
        id,
        initialPlacement: initialPlacement,
        receiver: receiver,
      );
      if (!opened && mounted) {
        _snack(context, context.l10n.theNewWindowWasntReadyThe2, error: true);
      }
      return opened;
    }
    if (tab == null ||
        tab.closed ||
        (tab.connection == null && tab.telnet == null && tab.console == null)) {
      return false;
    }
    final opened = await ApplicationWindows.instance.detach(
      receiver: receiver,
      owner: app,
      sessionId: id,
      terminal: tab.terminal,
      title: tab.host?.name ?? context.l10n.sshTerminal,
      initialPlacement: initialPlacement,
      workspace: movedTabCloudWorkspace,
      hostId: tab.console == null ? tab.host?.id : null,
      onDetached: () => app.markTerminalDetached(id, true),
      onUserClosed: () => app.closeTerminalTab(id),
      onRestored: () {
        app.markTerminalDetached(id, false);
        if (mounted) app.showWorkspacePage(WorkspacePage.terminal);
      },
      onOpenFiles: tab.connection == null
          ? null
          : (protocol) => unawaited(_openSessionFiles(id, protocol: protocol)),
    );
    if (!opened && mounted) {
      _snack(context, context.l10n.theNewWindowWasntReadyThe, error: true);
    }
    return opened;
  }

  /// Copies the sign-in details of the Host behind tab [id] as JSON: what
  /// the session signs in with (the Host's own login, its credential or its
  /// Group's default) and the same for each SSH Jump Host on the way.
  Future<void> _copySessionLogin(String id) async {
    final tab = app.terminalTabFor(id);
    final sessionHost = tab?.host;
    if (tab == null || sessionHost == null || tab.console != null) return;
    final l10n = context.l10n;
    HostRecord? saved(String hostId) =>
        app.hosts.where((host) => host.id == hostId).firstOrNull;
    final result = await copyHostLoginJson(
      l10n: l10n,
      // The current record: its login is the one a reconnect would use (the
      // endpoint of the protocol the session uses).
      host: saved(sessionHost.id)?.tryForProtocol(sessionHost.protocol) ??
          sessionHost,
      credentialFor: (host) => app
          .resolveHostCredential(
            host: host,
            groupId: host.groupId,
            hostCredentialId: host.credentialId,
          )
          .credential,
      hostById: saved,
      temporaryJumpHostId: tab.temporaryJumpHostId,
    );
    if (!mounted) return;
    // Shown at once, ahead of any notice (a "connected" line, say) still up.
    AppNotices.of(context).clear();
    _snack(context, result.message, error: result.failed);
  }

  void _showSessionProperties(String id) {
    final file = _fileTabs.find(id);
    final tab = app.terminalTabFor(file?.sourceSessionId ?? id);
    final host = file?.host ?? tab?.host;
    if (host != null) {
      unawaited(
        showHostProperties(
          context,
          host,
          state: tab == null
              ? null
              : terminalStateLabel(context.l10n, tab.state),
          onEdit: _sessionHostEditAction(context, app, host),
        ),
      );
    }
  }

  bool _hostSearchOpen = false;
  Future<void> _openHostSearch() async {
    final mixed = app.page == WorkspacePage.hosts && app.allHomeVaults;
    final origins = Map<HostRecord, VaultDescriptor>.identity();
    final groups = hostSearchGroupLabels(app.groups);
    List<HostRecord> searchHosts() {
      if (!mixed) return app.hosts;
      origins.clear();
      groups.clear();
      for (final entry in app.homeVaults) {
        final id = entry.vault.id;
        for (final host in entry.hosts) {
          origins[host] = entry.vault;
        }
        for (final group in hostSearchGroupLabels(entry.groups).entries) {
          groups['$id/${group.key}'] =
              '${app.vaultNameFor(id)} · ${group.value}';
        }
      }
      return origins.keys.toList();
    }

    final vault = app.activeVault?.id;
    final account = app.session?.accountId;
    final api = app.api;
    bool current() =>
        mounted &&
        !app.workspaceLocked &&
        app.activeVault?.id == vault &&
        app.session?.accountId == account &&
        identical(app.api, api);
    if (vault == null || !current() || _hostSearchOpen || _quickConnectBusy)
      return;
    _hostSearchOpen = true;
    try {
      final result = await showHostSearchPalette(
        context,
        hosts: searchHosts,
        groups: groups,
        origin: !mixed
            ? null
            : (host) {
                final id = origins[host]!.id;
                return (
                  id: id,
                  label: teamVaultDisplayName(app, id),
                  current: id == vault,
                );
              },
        fieldKey: const ValueKey('cloud_host_search'),
        isCurrent: current,
        changes: app,
      );
      if (!current() || result == null) return;
      if (result.command case final command?) {
        await _quickConnect(command);
      } else if (mixed) {
        final displayed = result.displayed;
        final source = origins[displayed];
        if (displayed == null || source == null) return;
        final saved = await app.resolveHomeHost(source, displayed);
        if (mounted && saved != null && app.currentVaultId == source.id) {
          _startTerminalTab(saved.tryForProtocol(result.protocol) ?? saved);
        }
      } else {
        final host = app.hosts
            .where((host) => host.id == result.hostId)
            .firstOrNull;
        if (host != null) {
          _startTerminalTab(host.tryForProtocol(result.protocol) ?? host);
        }
      }
    } catch (error) {
      if (mounted) _snack(context, app.friendlyError(error), error: true);
    } finally {
      _hostSearchOpen = false;
    }
  }

  /// Starts connecting [host] without making search or quick connect wait:
  /// the tab that opens right away shows the attempt, its failure and its
  /// stop/retry/close controls. A request that could not open is reported
  /// here.
  void _startTerminalTab(HostRecord host) {
    unawaited(
      _connectHostView(context, app, host).catchError((Object error) {
        if (mounted) _snack(context, app.friendlyError(error), error: true);
      }),
    );
  }

  bool _quickConnectBusy = false;
  Future<void> _quickConnect(QuickConnectRequest command) async {
    if (_quickConnectBusy) return;
    setState(() => _quickConnectBusy = true);
    try {
      await _runQuickConnect(command);
    } finally {
      if (mounted) setState(() => _quickConnectBusy = false);
    }
  }

  Future<void> _runQuickConnect(QuickConnectRequest command) async {
    try {
      if (command.isConsole) {
        await app.openConsoleTab(
          serialPort: command.kind == QuickConnectKind.serial
              ? command.address
              : null,
          baudRate: command.baudRate,
        );
        return;
      }
      final matchingVault = app.activeVault?.id,
          matchingAccount = app.session?.accountId;
      // A Host with several protocols matches by the protocol asked for.
      if (app.page == WorkspacePage.hosts && app.allHomeVaults) {
        final originals =
            Map<HostRecord, (VaultDescriptor, HostRecord)>.identity();
        for (final entry in app.homeVaults) {
          for (final h in entry.hosts) {
            final view = h.tryForProtocol(command.protocol);
            if (view != null && command.matches(view)) {
              originals[view] = (entry.vault, h);
            }
          }
        }
        if (originals.isNotEmpty) {
          final choice = await chooseQuickConnectHost(
            context,
            originals.keys.toList(),
            sourceLabel: (view) =>
                teamVaultDisplayName(app, originals[view]!.$1.id),
          );
          if (choice == null || !mounted) return;
          final (source, displayed) = originals[choice]!;
          final saved = await app.resolveHomeHost(source, displayed);
          if (mounted && saved != null && app.currentVaultId == source.id) {
            _startTerminalTab(saved.forProtocol(command.protocol));
          }
          return;
        }
      }
      final matches = app.page == WorkspacePage.hosts && app.allHomeVaults
          ? const <HostRecord>[]
          : quickConnectHostViews(command, app.hosts);
      if (matches.isNotEmpty) {
        final host = await chooseQuickConnectHost(context, matches);
        if (host != null &&
            mounted &&
            matchingVault == app.activeVault?.id &&
            matchingAccount == app.session?.accountId)
          _startTerminalTab(host);
        return;
      }
      if (!await chooseHomeWriteVault(context, app) || !mounted) return;
      if (app.activeVault?.canWrite != true) throw StateError(context.l10n.hostsCantBeAddedInThe);
      final vaultId = app.activeVault?.id, accountId = app.session?.accountId;
      HostRecord? saved;
      await showCloudHostEditor(
        context,
        app,
        initialDraft: command.draft(const Uuid().v4()),
        submitLabel: context.l10n.saveAndConnect,
        initialProtocol: command.protocol,
        chooseVault: false,
        onSaved: (host) => saved = host,
      );
      if (!mounted ||
          app.activeVault?.id != vaultId ||
          app.session?.accountId != accountId)
        return;
      if (saved case final host?) _startTerminalTab(host);
    } catch (error) {
      if (mounted) _snack(context, app.friendlyError(error), error: true);
    }
  }

  Widget _statusBar() {
    final file = _fileTabs.find(_selectedFileId ?? '');
    final tab = file == null
        ? app.activeTerminalTab
        : app.terminalTabFor(file.sourceSessionId);
    final host = file?.host ?? tab?.host;
    final phase = tab?.state;
    final telnet = host?.protocol == HostProtocol.telnet;
    final status = phase == 'connected'
        ? (telnet
              ? context.l10n.telnetConnectedUnencrypted
              : context.l10n.sshConnected)
        : phase == 'connecting'
        ? (telnet ? context.l10n.telnetConnecting : context.l10n.sshConnecting)
        : (telnet
              ? context.l10n.telnetDisconnected
              : context.l10n.sshDisconnected);
    final detail = [
      if (host != null)
        host.username.isEmpty
            ? host.endpoint
            : '${host.username}@${host.endpoint}',
      app.page == WorkspacePage.hosts && app.allHomeVaults
          ? vaultFilterLabel(context.l10n, app.homeFilter)
          : app.currentVaultName,
      '${_statusLabel(app.syncDisplayStatus)} · ${context.l10n.pendingCountShort(app.pendingCount)}',
    ].join(' · ');
    return ListenableBuilder(
      // credential-visibility: also rebuild when the account mode changes.
      listenable: Listenable.merge([
        sshTransferActivity,
        credentialVisibilityFor(app),
      ]),
      builder: (_, _) => WorkspaceStatusBar(
        status: status,
        detail: detail,
        health: tab?.state == 'connected'
            ? sshConnectionHealthOf(tab?.connection)
            : null,
        onProbeHealth: tab?.state == 'connected' && tab?.connection != null
            ? () => unawaited(probeSshConnectionLiveness(tab!.connection))
            : null,
        badge: credentialVisibilityShowsAdminVisible(app)
            ? CredentialVisibilityIndicator(app: app)
            : null,
        sessionCount: app.terminalTabs
            .where((tab) => tab.connection != null && tab.state == 'connected')
            .length,
        onProperties: host == null
            ? null
            : () => unawaited(
                showHostProperties(
                  context,
                  host,
                  state: phase == null
                      ? null
                      : terminalStateLabel(context.l10n, phase),
                  onEdit: _sessionHostEditAction(context, app, host),
                ),
              ),
        transfer: sshTransferActivity.activeCount == 0
            ? null
            : Text(
                sshTransferActivity.summary,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11),
              ),
      ),
    );
  }

  /// The admin console's sections, as offered to the signed-in account.
  List<AdminPanelSection> get _adminSections =>
      adminPanelSections((request) => unawaited(_quickConnect(request)));

  /// Asks the console (showing now, or the next one built) for a section the
  /// address named. False when it is not one this account is offered.
  bool _requestAdminSection(String id) {
    if (!AdminPanel.sectionsFor(
      app,
      _adminSections,
    ).any((section) => section.id == id)) {
      return false;
    }
    AdminPanel.requestSection(id);
    return true;
  }

  WorkspaceChromeSurface _workspaceChromeSurface(BuildContext context) {
    if (_selectedFileId != null || app.page != WorkspacePage.terminal) {
      return WorkspaceChromeSurface.page;
    }
    WorkspacePaneSurface surfaceOf(String id) {
      final tab = app.terminalTabFor(id);
      if (tab == null || tab.closed || tab.detached) {
        return WorkspacePaneSurface.page;
      }
      if (tab.connectProgress.isVisible) return WorkspacePaneSurface.connection;
      return tab.desktop == null &&
              (tab.liveTerminalTransport != null ||
                  tab.recovery?.everConnected == true)
          ? WorkspacePaneSurface.terminal
          : WorkspacePaneSurface.page;
    }

    final selectedId = _sessionWorkspace.selectedId ?? app.activeTerminalTabId;
    final shown = _sessionWorkspace.sessionIds;
    final ids = shown.isEmpty ? [?app.activeTerminalTabId] : shown;
    return WorkspaceChromeSurface.forPanes(
      context,
      selectedId: selectedId,
      panes: {for (final id in ids) id: surfaceOf(id)},
      // Saved layouts have their own toolbar between the tab strip and panes.
      terminalBackground: app.activeSavedWorkspace != null
          ? null
          : terminalColorThemeOf(
              context,
              app.terminalTheme,
              usesWallpaper: true,
            ).background,
    );
  }

  /// Whether the admin console is on screen instead of the workspace.
  bool get _adminSiteShown =>
      app.page == WorkspacePage.admin &&
      app.canShowWorkspacePage(WorkspacePage.admin);

  void _onControllerChanged() {
    McpService.instance.workspaceChanged();
    if (!mounted) return;
    // The console replaces the workspace, a selected file tab included.
    if (_adminSiteShown) _selectedFileId = null;
    // Putting Home back notifies again; that pass did the work below.
    if (_leaveEmptySessionArea()) return;
    if (_searchVaultId != app.currentVaultId || app.workspaceLocked) {
      _terminalTools.close();
      _terminalTools.history.clear();
      _searchVaultId = app.currentVaultId;
    }
    _syncSessionWorkspace();
    WidgetsBinding.instance.addPostFrameCallback((_) => _consumeFilesLaunch());
    _controllerNotificationGeneration++;
    unawaited(_refreshPendingOutboxArchiveCoverage());
    setState(() {});
    final message = app.errorMessage ?? app.noticeMessage;
    if (message != null && message.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (!_saidByVisiblePane(message)) {
          AppNotices.maybeOf(context)
            ?..clear()
            ..show(message);
        }
        if (app.errorMessage != null) app.errorMessage = null;
        if (app.noticeMessage != null) app.noticeMessage = null;
      });
    }
  }

  /// Whether a pane on screen already says [message]: its own failure, or
  /// (the one in front) that it is connected. A notice would only repeat it
  /// over the terminal.
  bool _saidByVisiblePane(String message) {
    if (app.page != WorkspacePage.terminal || _selectedFileId != null) {
      return false;
    }
    final active = app.activeTerminalTab;
    if (active?.state == 'connected' &&
        active!.host != null &&
        message == currentL10n.sshConnectedToEndpoint(active.host!.endpoint)) {
      return true;
    }
    return [?active?.id, ..._sessionWorkspace.sessionIds].any((id) {
      final tab = app.terminalTabFor(id);
      return tab != null &&
          tab.state == 'failed' &&
          message == tab.errorMessage &&
          tab.connectProgress.isVisible &&
          !tab.connectProgress.isLoading;
    });
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final wide = constraints.maxWidth >= 1120;
      // The admin console is a site of its own. It takes the place of the
      // workspace (navigation, pages, status bar) while it is open. In the
      // browser it owns the whole page; an installed app keeps its tab row,
      // which is also the window's title bar and leads back to the sessions.
      final adminSite = _adminSiteShown;
      final chromeSurface = adminSite
          ? WorkspaceChromeSurface.page
          : _workspaceChromeSurface(context);
      final selectedTabId = _selectedFileId ??
          (app.page == WorkspacePage.terminal
              ? app.activeTerminalTabId ?? 'hosts'
              : 'hosts');
      Widget workspacePage(String? previewId) {
        final shownPage = previewId == null
            ? app.page
            : previewId == 'hosts'
            ? WorkspacePage.hosts
            : WorkspacePage.terminal;
        final showSidebar =
            shownPage != WorkspacePage.terminal &&
            (previewId != null || _selectedFileId == null);
        return DialogFrame(
          id: previewId == null ? _homeDialogFrame : null,
          child: previewId == null && adminSite
              ? AdminPanel(
                  app: app,
                  sections: _adminSections,
                  onExit: () => _selectWorkspaceTab('hosts'),
                )
              : HomeSidebarFrame(
                  layout: wide
                      ? HomeSidebarLayout.labelled
                      : constraints.maxWidth >= 600
                      ? HomeSidebarLayout.rail
                      : HomeSidebarLayout.phoneRail,
                  selected: shownPage,
                  // Session and file tabs keep the whole page.
                  visible: showSidebar,
                  sidebarBuilder: (context, layout, onToggle, onNavigate) =>
                      _SideNavigation(
                        app: app,
                        wide: layout == HomeSidebarLayout.labelled,
                        onToggle: onToggle,
                        onNavigate: onNavigate,
                        forwardingAvailable: _forwardingPageBuilder != null,
                        importExportActions: app.activeVault == null
                            ? const []
                            : _cloudImportExportActions(context, app),
                      ),
                  child: Column(
                    children: [
                      // Home tab only: a session tab keeps its whole
                      // height for the terminal or remote screen.
                      if (_webUpdateMonitor != null && showSidebar)
                        _WebAppUpdateBanner(
                          app: app,
                          monitor: _webUpdateMonitor!,
                          pendingOutboxArchiveCoversCurrentState:
                              _pendingOutboxArchiveCoversCurrentState,
                          pendingOutboxArchiveStillCoversCurrentState:
                              _pendingOutboxArchiveStillCoversCurrentState,
                        ),
                      // Installed copies: a new version waits for a
                      // restart. Home only, like the banner above.
                      if (AppUpdateController.instance case final appUpdate?
                          when shownPage == WorkspacePage.hosts && showSidebar)
                        AppUpdateBanner(
                          controller: appUpdate,
                          openSessions: () => _openSessionCount(app),
                        ),
                      if (app.activeVault?.status == 'deleting')
                        VaultReadOnlyBanner(vault: app.activeVault!),
                      Expanded(
                        child: _WorkspacePage(
                          page: shownPage,
                          previewId: previewId,
                          terminalPageKey: previewId == null
                              ? _terminalPageKey
                              : null,
                          terminalTools: _terminalTools,
                          onQuickConnect: (request) =>
                              unawaited(_quickConnect(request)),
                          fileTabs: _fileTabs,
                          onOpenWindowCombination: _openWindowCombination,
                          openingCombination: _openingCombination,
                          onWorkspaceSelect: _selectWorkspaceTab,
                          onWorkspaceClose: (id) =>
                              unawaited(_closeWorkspaceTab(id)),
                          onEndCloudSsh: _endCloudWorkspaceTab,
                          onWorkspaceUnsplit: _unsplitWorkspaceTab,
                          onWorkspaceDuplicate: (id) =>
                              unawaited(_duplicateWorkspaceTab(id)),
                          onWorkspaceSplit: (id, axis) => unawaited(
                            _splitSession(id, axis, newSession: true),
                          ),
                          workspaceSplitTargets: () =>
                              _tabOrder.arrange<String>([
                                for (final tab in app.visibleTerminalTabs)
                                  if (!tab.closed) tab.id,
                                for (final file in _fileTabs.entries) file.id,
                              ], (id) => id),
                          app: app,
                          onOpenFiles: _openHostFiles,
                          onSessionFiles: (id) => unawaited(_openSessionFiles(id)),
                          onOpenGroup: _openGroup,
                          onSaveGroupLayout: _saveGroupLayout,
                          onResetGroupLayout: _resetGroupLayout,
                          sessionWorkspace: _sessionWorkspace,
                          dragScope: _cloudDragScope,
                          enableWebCommandSuggestionsForTesting:
                              widget.enableWebCommandSuggestionsForTesting,
                          localImport: widget.localImport,
                          webAppUpdateMonitor: _webUpdateMonitor,
                          onArchiveExportStarting: _onArchiveExportStarting,
                          onArchiveExport: _onArchiveExported,
                          forwardingBuilder: _forwardingPageBuilder,
                        ),
                      ),
                    ],
                  ),
                ),
        );
      }

      final currentPage = workspacePage(null);
      final scaffold = Scaffold(
        body: SizedBox.expand(
          child: WallpaperStatusBar(
          backgroundColor: chromeSurface.backgroundColor,
          terminalBackground: chromeSurface.terminalBackground,
          child: SafeArea(
          child: DialogFrameLayer(
          controller: dialogFrames,
          child: Column(
            children: [
              if (!(adminSite && serverHostedClient))
              WorkspaceTabBar(
                previewBuilder: _tabPreview,
                onHoverTab: (id) => _tabPreviews.currentState?.hoverTab(id),
                backgroundColor: chromeSurface.backgroundColor,
                terminalBackground: chromeSurface.terminalBackground,
                onDisconnect: (id) => unawaited(app.disconnectTerminalTab(id)),
                groups: _sessionWorkspace.groupedSessionIds,
                groupSelections: _sessionWorkspace.retainedGroupSelections,
                onUnsplit: _unsplitWorkspaceTab,
                onSftp: (id) => unawaited(_openSessionFiles(id)),
                onScp: (id) => unawaited(
                  _openSessionFiles(id, protocol: SshTransferProtocol.scp,
                          ),
                ),
                onSearch: app.activeVault == null
                    ? null
                    : () => unawaited(_openHostSearch()),
                onOpenMcpSettings: () {
                  SettingsScaffold.requestSection('mcp');
                  setState(() => _selectedFileId = null);
                  app.showWorkspacePage(WorkspacePage.settings);
                },
                onToggleTools:
                    app.page == WorkspacePage.terminal &&
                        _fileTabs.find(_sessionWorkspace.selectedId ?? '',
                                    ) ==
                            null &&
                        app.activeTerminalTab != null &&
                        app.activeTerminalTab!.desktop == null
                    ? () => _terminalPageKey.currentState?.toggleTools()
                    : null,
                // Sections: create and open, go somewhere, account. Related
                // actions sit in submenus so the top level stays short.
                homeMenuActions: [
                  WorkspaceAction.submenu(
                    'workspace_menu_new',
                    context.l10n.workspaceMenuNew,
                    Icons.add_rounded,
                    [
                      for (final protocol in HostProtocol.values)
                        WorkspaceAction(
                          'cloud_new_${protocol.name}',
                          context.l10n.workspaceMenuNewHost(protocol.label,
                                  ),
                          hostProtocolIcon(protocol),
                          () => showCloudHostEditor(
                            context,
                            app,
                            initialProtocol: protocol,
                          ),
                          enabled: app.activeVault?.canWrite == true,
                        ),
                      if (app.remoteAccess.requesterAvailable)
                        WorkspaceAction(
                          'remote_console_on_device',
                          context.l10n.connectionSourceConsoleOnDevice,
                          Icons.devices_outlined,
                          () => _showRemoteDevices(consoleOnly: true),
                        ),
                      const WorkspaceAction.divider(),
                      WorkspaceAction(
                        'cloud_add_group',
                        context.l10n.workspaceMenuGroup,
                        Icons.create_new_folder_outlined,
                        () => showAppDialog<void>(
                          context: context,
                          builder: (_) => _ServerGroupEditorDialog(app: app),
                        ),
                        enabled: app.activeVault?.canWrite == true,
                      ),
                    ],
                  ),
                  localShellWorkspaceMenu(
                    context,
                    idPrefix: 'cloud',
                    onLaunch: (launch) async {
                      setState(() => _selectedFileId = null);
                      try {
                        await app.openLocalShellTab(launch: launch);
                      } catch (error) {
                        if (mounted) {
                          _snack(
                            context,
                            app.friendlyError(error),
                            error: true,
                          );
                        }
                      }
                    },
                  ),
                  if (supportsNewWindow)
                    WorkspaceAction(
                      'cloud_new_window',
                      context.l10n.newWindow,
                      Icons.open_in_new,
                      openNewWindow,
                    ),
                  const WorkspaceAction.divider(),
                  _cloudGoToMenu(app, (page) {
                    setState(() => _selectedFileId = null);
                    app.showWorkspacePage(page);
                  }, forwarding: _forwardingPageBuilder != null),
                  if (app.remoteAccess.requesterAvailable)
                    WorkspaceAction(
                      'remote_devices_open',
                      context.l10n.remoteDevicesTitle,
                      Icons.devices_outlined,
                      _showRemoteDevices,
                    ),
                  WorkspaceAction(
                    'cloud_save_window_combination',
                    context.l10n.saveWindowSet,
                    Icons.dashboard_customize_outlined,
                    _saveWindowCombination,
                    enabled:
                        app.activeVault?.canWrite == true &&
                        (app.terminalTabs.any((t) => !t.closed) ||
                            TrackedFilesWindows.instance.hasWindows(app,
                                    )) &&
                        !_openingCombination,
                  ),
                  WorkspaceAction(
                    'recycle_bin_open',
                    context.l10n.recycleBin,
                    Icons.delete_outline,
                    () => showAppDialog<void>(
                      context: context,
                      builder: (_) => _RecycleBinDialog(app: app),
                    ),
                    enabled: app.activeVault != null,
                  ),
                  WorkspaceAction.submenu(
                    'workspace_menu_import_export',
                    context.l10n.workspaceMenuImportExport,
                    Icons.import_export_rounded,
                    [
                      WorkspaceAction(
                        'host_import_openssh_config',
                        context.l10n.importSshConfig,
                        Icons.file_open_outlined,
                        () => _importOpenSshConfig(context, app),
                        enabled: app.activeVault?.canWrite == true,
                      ),
                      if (hasLocalTermiusInstallation())
                        WorkspaceAction(
                          'host_termius_one_click',
                          context.l10n.termiusLocalOneClickAction,
                          Icons.bolt_rounded,
                          () => runCloudOneClickTermiusImport(context, app,
                                  ),
                          enabled: app.activeVault?.canWrite == true,
                        ),
                      WorkspaceAction(
                        'host_termius_transfer',
                        context.l10n.r7ImportMenuAction,
                        Icons.swap_horiz_outlined,
                        () async {
                          final outcome = await showTermiusTransferDialog(
                            context,
                            target: CloudTermiusTransferTarget(app),
                            certificates:
                                const KeychainTermiusCertificateBridge(),
                          );
                          if (!context.mounted || outcome == null) return;
                          _snack(
                            context,
                            outcome.exported
                                ? currentL10n.r7ImportExported
                                : currentL10n.r7ImportDone(
                                    outcome.importedHosts,
                                    outcome.createdGroups,
                                  ),
                          );
                        },
                        enabled: app.activeVault != null,
                      ),
                      WorkspaceAction(
                        'host_import_ansible_inventory',
                        context.l10n.importAnsibleInventory,
                        Icons.inventory_2_outlined,
                        () => _importAnsibleInventory(context, app),
                        enabled: app.activeVault?.canWrite == true,
                      ),
                    ],
                  ),
                  const WorkspaceAction.divider(),
                  ..._cloudAccountActions(app, (page) {
                    setState(() => _selectedFileId = null);
                    app.showWorkspacePage(page);
                  }, forwarding: _forwardingPageBuilder != null),
                ],
                tabs: [
                  WorkspaceTab(id: 'hosts', title: context.l10n.home, isHome: true,
                          ),
                  ..._tabOrder.arrange<WorkspaceTab>([
                    for (final tab in app.visibleTerminalTabs)
                      WorkspaceTab(
                        id: tab.id,
                        // A Host with several protocols names the one the
                        // tab uses.
                        title: tab.cloudSession?.windowName ??
                            switch (tab.host) {
                              final host? when host.isMultiProtocol =>
                                '${host.name} · ${host.protocol.label}',
                              final host? => host.name,
                              null => context.l10n.terminal,
                            },
                        icon: switch (tab.host?.protocol) {
                          final protocol? => hostSessionIcon(protocol),
                          null => null,
                        },
                        // The current record, so the tab follows the home
                        // page card when the operating system is identified
                        // during this very session.
                        host: tab.moved != null
                            ? app.movedTabHost(tab)
                            : (tab.console != null && !tab.remoteSpawnedHost) ||
                                  tab.host == null
                            ? null
                            : app.hosts
                                      .where((host) => host.id == tab.host!.id,
                                              )
                                      .firstOrNull
                                      ?.tryForProtocol(tab.host!.protocol) ??
                                  tab.host,
                        isConnected: tab.state == 'connected',
                        needsAttention:
                            tab.connectProgress.question != null ||
                            (tab.cloudRoster.value?.requests.isNotEmpty ??
                                false),
                        canDisconnect: tab.host?.protocol.isTerminal == true &&
                            (tab.console == null || tab.remoteSpawnedHost) &&
                            (tab.state == 'connected' || tab.state == 'connecting' || tab.recovery?.automaticEnabled == true),
                        canEndCloudSsh: tab.canEndCloudSsh,
                        isCloud: tab.cloudVaultId != null,
                        remoteDevice: _remoteTabDevice(tab),
                        remoteActions: _remoteTabActions(tab),
                        audio: tab.desktop?.audio,
                        canOpenFiles: tab.moved != null
                            ? tab.moved!.canOpenFiles
                            : tab.cloudVaultId == null && tab.host?.protocol == HostProtocol.ssh &&
                                  (kIsWeb ||
                                      tab.connection != null ||
                                      tab.remoteSpawnedHost),
                        status: tab.connectProgress.question != null
                            ? context.l10n.connectProgressStageAwaitingUser
                            : terminalStateLabel(context.l10n, tab.state,
                                      ),
                        canDetach:
                            !tab.isMoved &&
                            ApplicationWindows.instance.supported &&
                            (tab.connection != null ||
                                tab.telnet != null ||
                                tab.console != null ||
                                tab.desktop?.state == 'connected'),
                                canMergeBack: tab.tabMerge != null,
                      ),
                    for (final file in _fileTabs.entries)
                      WorkspaceTab(
                        id: file.id,
                        title: file.title,
                        isFile: true,
                        fileController: file.controller,
                        isConnected: true,
                        canDetach: supportsFilesWindows,
                      ),
                  ], (tab) => tab.id),
                ],
                selectedId: selectedTabId,
                        windowOwner: app,
                        onMergeBack: (id, {dropPosition}) => unawaited(
                          app
                              .terminalTabFor(id)
                              ?.tabMerge
                              ?.mergeBack(viewPosition: dropPosition),
                        ),
                        onMergeHover: (id, position) => unawaited(
                          app.terminalTabFor(id)?.tabMerge?.hover(position),
                        ),
                onSelect: _selectWorkspaceTab,
                onDuplicate: (id) => unawaited(_duplicateWorkspaceTab(id)),
                onClose: (id) => unawaited(_closeWorkspaceTab(id)),
                onEndCloudSsh: (id) => unawaited(_endCloudWorkspaceTab(id)),
                onReorder: (id, beforeId) =>
                    setState(() {
                      _tabOrder.move(id, beforeId);
                      _openWorkspace?.changed();
                    }),
                onSplit: (id, axis) => unawaited(_splitSession(id, axis)),
                onDetach: _detachWorkspaceTab,
                onCopyLogin: (id) => unawaited(_copySessionLogin(id)),
                onProperties: _showSessionProperties,
                onCloseOthers: (id) async {
                  final sourceId = _fileTabs.find(id)?.sourceSessionId;
                  for (final file
                      in _fileTabs.entries.where((f) => f.id != id).toList()) {
                    await _fileTabs.close(file.id);
                  }
                  for (final other
                      in app.visibleTerminalTabs
                          .where((tab) => tab.id != id && tab.id != sourceId,
                                  )
                          .toList()) {
                    await _closeWorkspaceTab(other.id);
                  }
                },
                dragScope: _cloudDragScope,
                supportsNewWindow: supportsNewWindow,
                onNewWindow: () async {
                  try {
                    await openNewWindow();
                  } on Object {
                    if (context.mounted)
                      {
_snack(context, context.l10n.couldntOpenANewWindow, error: true,
                              );
}
                  }
                },
              ),
              // credential-visibility: one-time mode notice (zero size).
              CredentialVisibilityNoticeHost(app: app),
              // Development-only insecure server: always visible, on every
              // page, and never dismissible while the session uses it.
              if (app.insecureServerOrigin case final insecureOrigin?)
                InsecureServerIndicator(
                  key: const ValueKey('insecure_server_banner'),
                  origin: insecureOrigin,
                  strip: true,
                ),
              if (app.databaseRecoveryRequired)
                Container(
                  key: const ValueKey('database_recovery_required'),
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 12,
                  ),
                  color: context.palette.errorContainer,
                  child: Text(
                    context.l10n.localStorageNeedsRecoveryReadingEditing,
                    style: TextStyle(color: context.palette.onErrorContainer,
                          ),
                  ),
                ),
              Expanded(
                // Home (each page) and the admin site are frames; on the
                // session area every pane is one (SessionWorkspaceView).
                child: WorkspacePreviewViewport(
                  key: _tabPreviews,
                  contentState: _tabPreviewState,
                  scope: _currentFilesScope,
                  selectedId: selectedTabId,
                  tabIds: {
                    'hosts',
                    for (final tab in app.visibleTerminalTabs) tab.id,
                    for (final file in _fileTabs.entries) file.id,
                  },
                  groups: _sessionWorkspace.groupedSessionIds,
                  pageBuilder: (previewId) => IndexedStack(
                    sizing: StackFit.expand,
                    index: previewId == null ? 0 : 1,
                    children: [
                      currentPage,
                      if (previewId != null)
                        ExcludeFocus(child: workspacePage(previewId)),
                    ],
                  ),
                ),
              ),
              if (!adminSite) _statusBar(),
            ],
          ),
          ),
        ),
        ),
        ),
      );
      final active = app.activeTerminalTab;
      final target = active != null && active.desktop == null ? active :
          app.visibleTerminalTabs.where((tab) => !tab.closed && tab.desktop == null).lastOrNull;
      return WorkspaceSearchShortcut(
        bindings: app.terminalShortcutBindings,
        onToggle: target == null || app.workspaceLocked ? null : () {
          if (app.page == WorkspacePage.terminal && _terminalPageKey.currentState != null) {
            _terminalPageKey.currentState!.toggleSearchField(target);
          } else {
            _selectWorkspaceTab(target.id);
            WidgetsBinding.instance.addPostFrameCallback((_) {
              _terminalPageKey.currentState?._openTerminalSearch(target);
            });
          }
        },
        child: WallpaperTopSurface(
          backgroundColor: chromeSurface.backgroundColor,
          terminalBackground: chromeSurface.terminalBackground,
          child: scaffold,
        ),
      );
    },
  );
}

class _WebAppUpdateBanner extends StatelessWidget {
  const _WebAppUpdateBanner({
    required this.app,
    required this.monitor,
    required this.pendingOutboxArchiveCoversCurrentState,
    required this.pendingOutboxArchiveStillCoversCurrentState,
  });

  final AppController app;
  final WebAppUpdateMonitor monitor;
  final bool pendingOutboxArchiveCoversCurrentState;
  final Future<bool> Function() pendingOutboxArchiveStillCoversCurrentState;

  bool get _hasActiveTerminal =>
      app.terminalTabs.any(
        (tab) => tab.connection != null || tab.state == 'connecting',
      );

  bool get _vaultBusy => app.syncing || app.snapshotRecoveryActive;

  bool get _canApply =>
      monitor.hasUpdate &&
      !_hasActiveTerminal &&
      !_vaultBusy &&
      (app.pendingCount == 0 || pendingOutboxArchiveCoversCurrentState);

  Future<void> _reviewUpdate(BuildContext context) async {
    if (!_canApply ||
        !await pendingOutboxArchiveStillCoversCurrentState() ||
        !_canApply) {
      return;
    }
    final accepted = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => AnimatedBuilder(
        animation: Listenable.merge([app, monitor]),
        builder: (context, _) => AlertDialog(
          key: const ValueKey('web_app_update_confirmation'),
          icon: const Icon(Icons.system_update_alt_rounded),
          title: Text(context.l10n.applyWebUpdate),
          content: SizedBox(
            width: appDialogWidth(context, 440),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.l10n.atermiusWillReloadThisPageTo),
                if (app.syncStatus == 'upgrade_required') ...[
                  const SizedBox(height: 12),
                  Text(
                    context.l10n.theServerRequiresANewerClient,
                    style: TextStyle(color: context.palette.orange),
                  ),
                ],
                if (app.pendingCount > 0 &&
                    pendingOutboxArchiveCoversCurrentState) ...[
                  const SizedBox(height: 12),
                  Text(
                    context.l10n.anEncryptedVaultArchiveCoveringPendingcount(app.pendingCount,
                    ),
                  ),
                ],
                if (!_canApply) ...[
                  const SizedBox(height: 12),
                  Text(
                    context.l10n.updateReadinessChangedFinishTheVisible,
                    style: TextStyle(color: context.palette.orange),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              key: const ValueKey('web_app_update_cancel'),
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(context.l10n.cancel2),
            ),
            FilledButton(
              key: const ValueKey('web_app_update_confirm'),
              onPressed: _canApply
                  ? () => Navigator.pop(dialogContext, true)
                  : null,
              child: Text(context.l10n.updateAndReload),
            ),
          ],
        ),
      ),
    );
    if (accepted == true &&
        await pendingOutboxArchiveStillCoversCurrentState() &&
        _canApply) {
      await monitor.applyUpdate();
    }
  }

  @override
  Widget build(BuildContext context) {
    final protocolMismatch = app.syncStatus == 'upgrade_required';
    if (!monitor.hasUpdate && !protocolMismatch) return const SizedBox.shrink();

    final blockers = <String>[];
    if (_hasActiveTerminal) {
      blockers.add(context.l10n.closeActiveSshTerminalsBeforeApplying);
    }
    if (_vaultBusy) {
      blockers.add(context.l10n.waitForVaultSynchronizationOrRecovery);
    }
    if (app.pendingCount > 0 && !pendingOutboxArchiveCoversCurrentState) {
      blockers.add(
        '${app.pendingCount} encrypted outbox operation(s) need to sync or be included in a new encrypted Vault archive.',
      );
    }

    return Semantics(
      key: const ValueKey('web_app_update_banner'),
      container: true,
      liveRegion: true,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
        color: protocolMismatch
            ? context.palette.errorContainer
            : context.palette.lime.withValues(alpha: .13),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              protocolMismatch
                  ? context.l10n.theServerRequiresANewerWeb
                  : context.l10n.aNewerAtermiusWebBuildIs,
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 4),
            Text(
              monitor.downloadingUpdate
                  ? context.l10n.webUpdateDownloading
                  : protocolMismatch && !monitor.hasUpdate
                  ? context.l10n.noNewerBundleIsAvailableAt
                  : context.l10n.atermiusWillKeepThisPageAnd,
              style: const TextStyle(fontSize: 12, height: 1.35),
            ),
            if (blockers.isNotEmpty) ...[
              const SizedBox(height: 5),
              ...blockers.map(
                (blocker) => Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    '• $blocker',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                if (app.pendingCount > 0)
                  OutlinedButton.icon(
                    key: const ValueKey('web_app_update_sync'),
                    onPressed: app.syncing ? null : () => _runSyncFromUi(app),
                    icon: const Icon(Icons.sync_rounded, size: 17),
                    label: Text(context.l10n.syncPendingChanges),
                  ),
                if (app.pendingCount > 0)
                  OutlinedButton.icon(
                    key: const ValueKey('web_app_update_archive'),
                    onPressed: () =>
                        app.showWorkspacePage(WorkspacePage.settings),
                    icon: const Icon(Icons.lock_outline_rounded, size: 17),
                    label: Text(
                      context.l10n.openSettingsDataAndMigrationTo),
                  ),
                if (_hasActiveTerminal)
                  OutlinedButton.icon(
                    key: const ValueKey('web_app_update_close_terminal'),
                    onPressed: () =>
                        app.showWorkspacePage(WorkspacePage.terminal),
                    icon: const Icon(Icons.terminal_rounded, size: 17),
                    label: Text(context.l10n.openActiveTerminals),
                  ),
                if (monitor.hasUpdate)
                  FilledButton.icon(
                    key: const ValueKey('web_app_update_review'),
                    onPressed: _canApply ? () => _reviewUpdate(context) : null,
                    icon: const Icon(Icons.system_update_alt_rounded, size: 17),
                    label: Text(context.l10n.reviewUpdate),
                  ),
                if (!monitor.hasUpdate)
                  OutlinedButton.icon(
                    onPressed: monitor.checking ? null : monitor.checkNow,
                    icon: const Icon(Icons.refresh_rounded, size: 17),
                    label: Text(
                      monitor.checking ? 'Checking…' : context.l10n.checkForUpdates,
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

Future<bool> _confirmSshHostKey(
  BuildContext context, {
  required String endpoint,
  required String fingerprint,
  String? algorithm,
  List<String> legacyAlgorithms = const [],
  bool previouslyRevoked = false,
  bool offlineTransportUnavailable = false,
}) async {
  // Window-level like every dialog: the current pane or Home if one is on
  // screen, else the whole window.
  final result = await showAppDialog<bool>(
    context: context,
    builder: (dialogContext) => _sshHostKeyReview(
      context,
      endpoint: endpoint,
      fingerprint: fingerprint,
      algorithm: algorithm,
      legacyAlgorithms: legacyAlgorithms,
      previouslyRevoked: previouslyRevoked,
      offlineTransportUnavailable: offlineTransportUnavailable,
      answer: (approved) => Navigator.pop(dialogContext, approved),
    ),
  );
  return result == true;
}

/// The SSH host key review, shown in the pane of the tab that asks
/// ([ConnectProgressView.questionBuilder]) or, for a tab in another window,
/// as a dialog ([_confirmSshHostKey]).
Widget _sshHostKeyReview(
  BuildContext context, {
  required String endpoint,
  required String fingerprint,
  required ValueChanged<bool> answer,
  String? algorithm,
  List<String> legacyAlgorithms = const [],
  bool previouslyRevoked = false,
  bool offlineTransportUnavailable = false,
}) => AlertDialog(
      scrollable: true,
      // On a narrow phone the icon would push the end of the fingerprint
      // below the fold, under buttons that stay on screen.
      icon: MediaQuery.sizeOf(context).width < 360
          ? null
          : Icon(Icons.gpp_maybe_outlined, color: context.palette.orange),
      title: Text(context.l10n.verifySshHostKey),
      content: SizedBox(
        width: appDialogWidth(context, 440),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.l10n.thisSshKeyIsNotTrusted(endpoint)),
            if (algorithm != null) ...[
              const SizedBox(height: 8),
              Text(
                context.l10n.algorithmAlgorithm(algorithm),
                style: TextStyle(fontSize: 12, color: context.palette.muted),
              ),
            ],
            const SizedBox(height: 14),
            Semantics(
              key: const ValueKey('ssh-host-key-fingerprint'),
              container: true,
              label: context.l10n.sshHostKeyFingerprintFingerprint(fingerprint),
              child: SelectableText(
                fingerprint,
                style: TextStyle(
                  fontFamily: 'monospace',
                  color: context.palette.lime,
                ),
              ),
            ),
            if (legacyAlgorithms.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(context.l10n.sshLegacyAlgorithmsNegotiated(
                legacyAlgorithms.join(', '),
              ),
          ),
            ],
            if (previouslyRevoked) ...[
              const SizedBox(height: 12),
              Text(
                context.l10n.thisExactFingerprintWasRevokedBefore,
                style: TextStyle(fontSize: 12, color: context.palette.red),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('ssh-host-key-reject'),
          onPressed: () => answer(false),
          child: Text(context.l10n.reject2),
        ),
        FilledButton(
          key: const ValueKey('ssh-host-key-trust'),
          onPressed: () => answer(true),
          child: Text(
            context.l10n.trustAfterVerification),
        ),
      ],
    );

class _SideNavigation extends StatelessWidget {
  const _SideNavigation({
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
    _NavItem(WorkspacePage.groups, Icons.folder_copy_outlined, _NavLabel.groups,
    ),
    _NavItem(WorkspacePage.logs, Icons.receipt_long_outlined, _NavLabel.logs),
    _NavItem(WorkspacePage.forwarding, Icons.hub_outlined, _NavLabel.forwarding,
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
    _NavItem(WorkspacePage.settings, Icons.settings_outlined, _NavLabel.settings,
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
              (app.activeVault != null || _pageWorksWithoutVault(item.page)),
        )
        .toList(growable: false);
    return SizedBox(
      key: const ValueKey('home_sidebar'),
      width: wide ? 200 : phone ? 52 : 72,
      child: Padding(
        padding: floating
            ? const EdgeInsets.fromLTRB(8, 2, 0, 8)
            : EdgeInsets.zero,
        child: GlassSurface(
          tint: wallpaperWindowFill(context, context.palette.rail, opacity: .72,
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
                            ? app.homeVaults.fold<int>(0, (n, v) => n + v.hosts.length)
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
                          conflicts > 0 ? WorkspacePage.sync : item.page,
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
                          borderRadius: BorderRadius.circular(itemRadius),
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
                                        : context.palette.navigationLabel,
                                    fontWeight: selected
                                        ? FontWeight.w600
                                        : FontWeight.w400,
                                  ),
                                ),
                              ),
                              if (conflicts > 0)
                                _CountBadge(
                                  key: const ValueKey('home_nav_conflicts',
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
            padding: EdgeInsets.fromLTRB(wide ? 14 : 0, 6, wide ? 14 : 0, 0,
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

/// Display label for a terminal tab's stable state id. Unknown ids are shown
/// verbatim; the ids themselves are never localized or persisted translated.
String terminalStateLabel(AppLocalizations l10n, String state) =>
    switch (state) {
      'connected' => l10n.terminalStateConnected,
      'connecting' => l10n.terminalStateConnecting,
      'reconnecting' => l10n.terminalStateReconnecting,
      'disconnected' => l10n.terminalStateDisconnected,
      'closed' => l10n.terminalStateClosed,
      'ended' => l10n.terminalStateEnded,
      'failed' => l10n.terminalStateFailed,
      _ => state,
    };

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

HomeSidebarAction? _cloudTermiusTransferAction(
  BuildContext context,
  AppController app,
) => HomeSidebarAction(
  id: 'cloud_termius_transfer',
  label: context.l10n.r7ImportMenuAction,
  icon: Icons.swap_horiz_outlined,
  enabled: app.activeVault != null,
  onSelected: () => openCloudTermiusTransfer(context, app),
);

/// Whether a destination is offered to the signed-in account at all.
bool _cloudNavItemAvailable(
  AppController app,
  _NavItem item, {
  required bool forwarding,
}) =>
    (item.page != WorkspacePage.forwarding || forwarding) &&
    app.canShowWorkspacePage(item.page);

/// Pages that do not need an open Vault.
bool _pageWorksWithoutVault(WorkspacePage page) =>
    page == WorkspacePage.settings ||
    page == WorkspacePage.sync ||
    page == WorkspacePage.devices ||
    page == WorkspacePage.admin;

/// The workspace menu's "Go to" submenu: every page the account may open
/// except Settings, which has a place of its own in the menu's last section.
WorkspaceAction _cloudGoToMenu(
  AppController app,
  ValueChanged<WorkspacePage> onNavigate, {
  bool forwarding = false,
}) => WorkspaceAction.submenu(
  'workspace_menu_go_to',
  currentL10n.workspaceMenuGoTo,
  Icons.explore_outlined,
  [
    for (final item in _SideNavigation._items.where(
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
  enabled: app.activeVault != null || _pageWorksWithoutVault(item.page),
);

/// The workspace menu's last section: which Vault is open (a submenu once
/// there is a choice), sync, Settings, the admin console and lock.
List<WorkspaceAction> _cloudAccountActions(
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
  final settings = _SideNavigation._items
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
        _topBarSyncLabel(app.syncDisplayStatus, app.pendingCount),
        _syncIcon(app.syncDisplayStatus),
        () => _runSyncFromUi(app),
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

IconData _syncIcon(String status) => switch (status) {
  'idle' => Icons.cloud_done_outlined,
  'pending' => Icons.cloud_upload_outlined,
  'syncing' => Icons.sync_rounded,
  'not_verified' => Icons.cloud_outlined,
  'deletion_pending' || 'read_only' => Icons.lock_clock_outlined,
  'revoked' || 'auth_required' => Icons.lock_clock_outlined,
  'resnapshot_required' ||
  'records_unavailable' ||
  'snapshot_too_large' ||
  'epoch_update_required' ||
  'snapshot_recovering' => Icons.warning_amber_rounded,
  _ => Icons.cloud_off_outlined,
};

Color _syncColor(BuildContext context, String status) => switch (status) {
  'idle' => context.palette.teal,
  'pending' || 'syncing' || 'snapshot_recovering' => context.palette.lime,
  'deletion_pending' => context.palette.orange,
  'snapshot_too_large' => context.palette.red,
  'not_verified' || 'read_only' => context.palette.muted,
  'revoked' || 'auth_required' || 'error' => context.palette.red,
  _ => context.palette.orange,
};

class _WorkspacePage extends StatelessWidget {
  const _WorkspacePage({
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
  });

  /// State-owned Forwarding page builder (`_AppShellState
  /// ._buildSshForwardingPage`); null hides the destination.
  final Widget Function()? forwardingBuilder;
  final WorkspacePage page;
  final GlobalKey<_TerminalPageState>? terminalPageKey;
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
  final ValueChanged<String> onWorkspaceClose, onWorkspaceUnsplit, onWorkspaceDuplicate;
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
        app.activeVault == null && !_pageWorksWithoutVault(_shownPage);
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

  Widget _page() {
    return switch (_shownPage) {
      WorkspacePage.hosts => _HostsPage(
        onQuickConnect: onQuickConnect,
        onOpenWindowCombination: onOpenWindowCombination,
        openingCombination: openingCombination,
        app: app,
        onOpenFiles: onOpenFiles,
        onOpenGroup: onOpenGroup,
        onSaveGroupLayout: onSaveGroupLayout,
        onResetGroupLayout: onResetGroupLayout,
      ),
      WorkspacePage.groups => _GroupsPage(app: app),
      WorkspacePage.credentials => _CredentialsPage(app: app),
      WorkspacePage.logs => SessionLogsPage(book: app.sessionLogs),
      WorkspacePage.forwarding =>
        forwardingBuilder?.call() ??
            _HostsPage(
              onQuickConnect: onQuickConnect,
              onOpenWindowCombination: onOpenWindowCombination,
              openingCombination: openingCombination,
              app: app,
              onOpenFiles: onOpenFiles,
              onOpenGroup: onOpenGroup,
              onSaveGroupLayout: onSaveGroupLayout,
              onResetGroupLayout: onResetGroupLayout,
            ),
      WorkspacePage.snippets => _SnippetsPage(app: app),
      WorkspacePage.savedWorkspaces => _SavedWorkspacesPage(app: app),
      WorkspacePage.terminal => _TerminalPage(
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
      WorkspacePage.sftp => _HostsPage(
        key: ValueKey('cloud_files_${app.currentVaultId}'),
        files: true,
        onQuickConnect: onQuickConnect,
        onOpenWindowCombination: onOpenWindowCombination,
        openingCombination: openingCombination,
        app: app,
        onOpenFiles: onOpenFiles,
        onOpenGroup: onOpenGroup,
        onSaveGroupLayout: onSaveGroupLayout,
        onResetGroupLayout: onResetGroupLayout,
      ),
      WorkspacePage.audit => _AuditPage(app: app),
      WorkspacePage.devices => _DevicesPage(app: app),
      WorkspacePage.settings || WorkspacePage.sync => CloudSettingsPage(
        app: app,
        sectionToOpen: _shownPage == WorkspacePage.sync ? 'sync' : null,
        syncSection: app.activeVault != null || localImport != null
            ? _SyncSettingsSection(app: app, localImport: localImport)
            : null,
        openSessions: () => _openSessionCount(app),
        webAppUpdateMonitor: webAppUpdateMonitor,
        onArchiveExportStarting: onArchiveExportStarting,
        onArchiveExport: onArchiveExport,
      ),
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
  Widget build(BuildContext context) => Center(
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
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700),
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

class _HostsPage extends StatefulWidget {
  const _HostsPage({
    super.key,
    this.files = false,
    required this.onQuickConnect,
    required this.app,
    required this.onOpenWindowCombination,
    required this.openingCombination,
    required this.onOpenFiles,
    required this.onOpenGroup,
    required this.onSaveGroupLayout,
    required this.onResetGroupLayout,
  });
  final ValueChanged<QuickConnectRequest> onQuickConnect;
  final AppController app;
  final Future<void> Function(WindowCombination) onOpenWindowCombination;
  final bool openingCombination;
  final Future<void> Function(GroupRecord) onOpenGroup,
      onSaveGroupLayout,
      onResetGroupLayout;
  final Future<void> Function(HostRecord, SshTransferProtocol) onOpenFiles;

  /// Home "Files": SSH Hosts only, without what only terminals use (adding
  /// Hosts, local shells, window sets, cloud windows, group connects, typed
  /// connect commands); a card opens [onOpenFiles] after asking SFTP or SCP.
  final bool files;
  @override
  State<_HostsPage> createState() => _HostsPageState();
}

class _HostsPageState extends State<_HostsPage>
    with RemoteDirectoryListening<_HostsPage> {
  final Set<String> _connectingHosts = {};

  /// The account's devices and the tabs they share, kept current while Home
  /// is shown (design I24): their Hosts are listed first and tinted.
  @override
  RemoteDirectory? get listenedDirectory =>
      widget.files ? null : widget.app.remoteDirectory;
  final _homeSearch = TextEditingController();

  /// Other members' running windows of the Vault they were listed for.
  List<CloudSshJoinable> _joinable = const [];
  Object? _joinableScope;
  Object get _cloudScope => (
    app,
    app.api,
    app.session?.accountId,
    app.currentVaultId,
    app.vaultSelectionGeneration,
  );
  @override
  void dispose() {
    _homeSearch.dispose();
    super.dispose();
  }

  AppController get app => widget.app;

  Object? _catalogScope;

  void _refreshCatalogIfNeeded(bool mixed) {
    final scope = mixed
        ? (
            app.authScopeToken,
            app.vaults,
            app.currentVaultId,
            app.automaticSyncActive,
            app.automaticSyncActive ? app.lastSuccessfulSyncAt : null,
          )
        : null;
    if (_catalogScope == scope) return;
    _catalogScope = scope;
    if (!mixed) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _catalogScope == scope && app.allHomeVaults) {
        unawaited(app.refreshHomeVaults());
      }
    });
  }

  Future<void> _refreshCatalog() async {
    try {
      final auth = app.authScopeToken;
      await _runSyncFromUi(app);
      if (!mounted || !app.allHomeVaults || app.authScopeToken != auth) return;
      await app.refreshHomeVaults(manual: true);
    } catch (error) {
      if (mounted) _snack(context, app.friendlyError(error), error: true);
    }
  }

  Future<void> _selectSource(String? vaultId) async {
    try {
      await app.selectHomeVault(vaultId);
    } catch (error) {
      if (mounted) _snack(context, app.friendlyError(error), error: true);
    }
  }

  /// Resolve a card again against its own Vault before doing anything with
  /// credentials, editing records or opening a connection. A stale menu can
  /// never act on a different Vault's record with the same ID.
  Future<void> _inVault(
    VaultDescriptor vault,
    HostRecord displayed,
    Object auth,
    FutureOr<void> Function(HostRecord) action,
  ) async {
    bool live() =>
        mounted &&
        !app.workspaceLocked &&
        app.authScopeToken == auth &&
        app.stage == ClientStage.workspace &&
        app.allHomeVaults;
    if (!live()) return;
    try {
      final current = await app.resolveHomeHost(vault, displayed);
      if (current != null && live() && app.currentVaultId == vault.id) {
        await action(current);
      }
    } catch (error) {
      if (mounted && live())
        _snack(context, app.friendlyError(error), error: true);
    }
  }

  /// Space around the page's content (the header and the cards together).
  static const _pagePadding = EdgeInsets.fromLTRB(16, 12, 16, 24);

  @override
  Widget build(BuildContext context) => HostActivityWatch(
    service: app.hostActivity,
    child: ListenableBuilder(
      listenable: Listenable.merge([
        HostSortController.instance,
        app.hostActivity,
      ]),
      builder: (context, _) =>
          widget.files ||
              (!app.cloudSshAvailable && !app.sessionJoinAvailable)
          ? _buildHosts(context, const [])
          : CloudSshHostList(
              key: ValueKey(_cloudScope),
              app: app,
              builder: _buildHosts,
              onJoinable: (joinable) {
                if (!mounted) return;
                setState(() {
                  _joinable = joinable;
                  _joinableScope = _cloudScope;
                });
              },
            ),
    ),
  );

  Widget _buildHosts(
    BuildContext context,
    List<CloudSshSession> cloudSessions,
  ) {
    final mixed = !widget.files && app.allHomeVaults;
    _refreshCatalogIfNeeded(mixed);
    final auth = app.authScopeToken;
    final active = app.activeVault;
    if (active == null) return const SizedBox.shrink();
    final catalogs = mixed
        ? app.homeVaults.toList()
        : [
            (
              vault: active,
              hosts: app.hosts,
              groups: app.groups,
              sessions: const <CloudSshSession>[],
              joinable: const <CloudSshJoinable>[],
            ),
          ];
    final colors = mixed ? homeVaultColors(app) : const <String, Color>{};
    final source = Map<HostRecord, VaultDescriptor>.identity();
    final labels = <String, Map<String, String>>{};
    final groupsByVault = <String, Map<String, GroupRecord>>{};
    final hostNames = <String, Map<String, String>>{};
    final scope = <String, String?>{};
    for (final catalog in catalogs) {
      final id = catalog.vault.id;
      scope[id] = app.hostSortScopeFor(id);
      labels[id] = hostSearchGroupLabels(catalog.groups);
      groupsByVault[id] = {for (final g in catalog.groups) g.id: g};
      hostNames[id] = {for (final h in catalog.hosts) h.id: h.name};
      if (mixed) {
        for (final host in catalog.hosts) {
          source[host] = catalog.vault;
        }
      }
    }
    VaultDescriptor origin(HostRecord h) => source[h] ?? active;
    String cardId(HostRecord h) => mixed ? '${origin(h).id}/${h.id}' : h.id;
    void run(HostRecord h, FutureOr<void> Function(HostRecord) action) {
      if (mixed) {
        unawaited(_inVault(origin(h), h, auth, action));
      } else {
        action(h);
      }
    }

    final files = widget.files;
    // Every running-window lookup includes the Vault. A copied Host may
    // have exactly the same record ID in more than one Vault.
    (String, String) keyFor(HostRecord h) => (origin(h).id, h.id);
    final cloudWindows = <(String, String), List<CloudSshSession>>{};
    final joinable = <(String, String), List<CloudSshJoinable>>{};
    final deviceWindows = <(String, String), List<DeviceHostWindow>>{};
    final runningCloudHosts = <(String, String)>{};
    final selfDevice = (app.session?.deviceId ?? app.identity?.deviceId)
        ?.toLowerCase();
    if (!files) {
      for (final entry in catalogs) {
        final id = entry.vault.id;
        final current = id == active.id;
        for (final session in current ? cloudSessions : entry.sessions) {
          (cloudWindows[(id, session.hostId)] ??= []).add(session);
        }
        if (app.sessionJoinAvailable &&
            (!current || _joinableScope == _cloudScope)) {
          for (final window in current ? _joinable : entry.joinable) {
            (joinable[(id, window.hostId)] ??= []).add(window);
          }
        }
        final devices = deviceHostWindows(
          app.remoteDirectory.devices,
          vaultId: id,
          selfDeviceId: selfDevice,
          desktopAttach: app.remoteDesktopAttachOpener != null,
        );
        for (final windows in devices.entries) {
          final scoped = current
              ? windows.value
              : windows.value.where((w) => w.session.vaultId == id).toList();
          if (scoped.isNotEmpty) deviceWindows[(id, windows.key)] = scoped;
        }
      }
      runningCloudHosts.addAll(cloudWindows.keys);
      for (final tab in app.visibleTerminalTabs) {
        if (tab.cloudSession != null && !tab.cloudEnded && !tab.closed) {
          runningCloudHosts.add((
            tab.cloudVaultId ?? active.id,
            tab.cloudSession!.hostId,
          ));
        }
      }
    }
    final runningHosts = {
      ...runningCloudHosts,
      ...deviceWindows.keys,
      ...joinable.keys,
    };
    final canWrite = active.canWrite;
    final canAdd = mixed && app.homeFilter != VaultScopeFilter.all
        ? app.vaults.any((v) => v.canWrite && v.status == 'active' && app.homeIncludesVault(v.id))
        : canWrite;
    final jumpHostRouteIssues = app.jumpHostRouteIssues;
    final hostGroupReferenceIssues = app.hostGroupReferenceIssues;
    final hostsNeedingGroupRepair = files || (mixed && !app.homeIncludesVault(active.id))
        ? const <HostRecord>[]
        : app.hostsNeedingGroupRepair;
    final query = _homeSearch.text.trim().toLowerCase();

    QuickConnectRequest? command;
    if (!files) {
      try {
        command = QuickConnectRequest.parse(_homeSearch.text);
      } on FormatException {
        // HostSearchField displays syntax guidance while typing.
      }
    }
    // Files need SSH: the files mode lists the Hosts that offer it, each as
    // its SSH view.
    final hosts = files
        ? sshHostViews(app.hosts)
        : mixed
        ? [for (final v in catalogs) ...v.hosts]
        : app.hosts;
    var visible = HostSortController.instance.sorted(
      hosts
          .where(
            (host) => command != null
                ? quickConnectHostViews(command, [host]).isNotEmpty
                : '${host.name} ${host.address} ${host.endpoints.map((e) => e.username).join(' ')} ${host.tags.join(' ')} ${labels[origin(host).id]?[host.groupId] ?? ''}'
                      .toLowerCase()
                      .contains(query),
          )
          .toList(),
      scope: app.hostSortScope,
      scopeFor: mixed ? (h) => scope[origin(h).id] : null,
    );
    // Hosts that share their address with a Host they could merge with.
    final mergeGroups = files || mixed || !canWrite
        ? const <SameAddressHostGroup>[]
        : mergeableHostGroups(app.hosts);
    final mergeableIds = {
      for (final group in mergeGroups)
        for (final host in group.hosts) host.id,
    };
    if (runningHosts.isNotEmpty) {
      bool running(HostRecord h) => runningHosts.contains(keyFor(h));
      visible = [
        ...visible.where(running),
        ...visible.where((h) => !running(h)),
      ];
    }
    void connect(HostRecord host) {
      final key = keyFor(host);
      run(
        host,
        (saved) => _connect(
          saved,
          windows: cloudWindows[key] ?? const [],
          deviceWindows: deviceWindows[key] ?? const [],
          joinable: joinable[key] ?? const [],
        ),
      );
    }

    String? sourceDevice(HostRecord host) {
      final source = host.connectionSource;
      final id = source?.deviceId;
      if (source?.kind != HostConnectionSourceKind.device ||
          id == null ||
          id == selfDevice) {
        return null;
      }
      return app.remoteDirectory.device(id)?.name ??
          context.l10n.connectionSourceUnknownDevice;
    }

    final shareAvailable = _cloudShareAvailable(app);
    final putInVaultAvailable = _putInVaultAvailable(app);
    // Where each card is now, so a card keeps its element (hover, ink, an
    // open menu) when the list is filtered or sorted again.
    final cardIndex = <String, int>{
      for (var index = 0; index < visible.length; index++)
        cardId(visible[index]): index,
    };
    // Host IDs are unique. Should a snapshot ever repeat one, the cards go
    // without keys rather than with duplicate ones.
    final keyedCards = cardIndex.length == visible.length;
    int? findCard(Key key) =>
        key is ValueKey<String> ? cardIndex[key.value] : null;
    final search = HostSearchField(
      fieldKey: ValueKey(files ? 'cloud_files_search' : 'cloud_home_search'),
      controller: _homeSearch,
      captureTyping: true,
      quickConnect: !files,
      hintText: files ? context.l10n.filesSearchHint : null,
      onChanged: (_) => setState(() {}),
      onConnect: widget.onQuickConnect,
      onSearchSubmitted: visible.isEmpty
          ? null
          : files
          ? () => _chooseFiles(visible.first)
          : () => connect(visible.first),
    );
    final merge = mergeGroups.isEmpty
        ? null
        : () => unawaited(_mergeHosts(context));
    // A single sliver keeps search mounted when the header scrolls away.
    final header = SliverToBoxAdapter(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (files)
            HomeSearchRow(search: search, onMergeSameAddress: merge)
          else ...[
            HomeAddSharingRow(
              search: search,
              onMergeSameAddress: merge,
              hasVaultPicker: app.canMixHomeVaults,
              idPrefix: 'cloud',
              canAddHosts: canAdd,
              onAddHost: (protocol) =>
                  showCloudHostEditor(context, app, initialProtocol: protocol),
              onLaunchShell: (launch) async {
                try {
                  await app.openLocalShellTab(launch: launch);
                } catch (error) {
                  if (context.mounted) {
                    _snack(context, app.friendlyError(error), error: true);
                  }
                }
              },
              onSerialConsole: widget.onQuickConnect,
              sharing: HomeVaultControls(
                app: app,
                onSelect: _selectSource,
                sharing: mixed
                    ? HomeCatalogActions(
                        count: hosts.length,
                        onMembers: () => manageVaultMembers(context, app),
                        onRefresh: app.homeVaultsLoading ? null : _refreshCatalog,
                      )
                    : CloudHomeSharingStatus(
                        key: ValueKey('cloud-home-sharing-${app.currentVaultId}'),
                        app: app,
                        onOpenDetails: () =>
                            unawaited(manageVaultMembers(context, app)),
                      ),
              ),
            ),
            const SizedBox(height: 12),
            if (app.syncDisplayStatus == 'offline')
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  children: [
                    Icon(
                      Icons.cloud_off_outlined,
                      color: context.palette.orange,
                      size: 18,
                    ),
                    const SizedBox(width: 8),
                    Flexible(child: Text(context.l10n.offline)),
                  ],
                ),
              )
            else if (mixed && app.visibleHomeVaultsLoading)
              const LinearProgressIndicator(minHeight: 2),
            if (mixed && app.homeVaultFailures.any(app.homeIncludesVault))
              Text(
                '${context.l10n.requestFailed} · ${app.homeVaultFailures.where(app.homeIncludesVault).map(app.vaultNameFor).join(', ')}',
                style: TextStyle(color: context.palette.orange),
              ),
            if (!mixed)
              WindowCombinationsStrip(
                key: ValueKey('cloud-combinations-${app.currentVaultId}'),
                canRemove: app.activeVault?.canWrite == true,
                load: () async => app.windowCombinations,
                open: widget.onOpenWindowCombination,
                busy: widget.openingCombination,
                remove: (recipe) async {
                  await app.saveWindowCombinations(
                    app.windowCombinations
                        .where((r) => r.id != recipe.id)
                        .toList(),
                  );
                },
              ),
          ],
          if (hostsNeedingGroupRepair.isNotEmpty) ...[
            Card(
              key: const ValueKey('host_group_reference_repair_warning'),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Icons.warning_amber_rounded),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            context.l10n.hostsReferenceUnavailableGroups(
                              hostsNeedingGroupRepair.length,
                            ),
                          ),
                        ),
                      ],
                    ),
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton(
                        key: const ValueKey(
                          'host_group_reference_repair_action',
                        ),
                        onPressed: canWrite
                            ? () => _editHost(
                                context,
                                hostsNeedingGroupRepair.first,
                              )
                            : null,
                        child: Text(context.l10n.repairAHost),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
          ],
          if (app.groups.isNotEmpty && !files && !mixed) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final group in app.groups)
                  DecoratedBox(
                    key: ValueKey('cloud_group_tile_${group.id}'),
                    decoration: BoxDecoration(
                      color: context.palette.groupFill(group.color),
                      borderRadius: BorderRadius.circular(
                        AppDensity.of(context).radiusMd,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // Long group names ellipsize instead of overflowing
                        // narrow Home layouts.
                        Flexible(
                          child: Tooltip(
                            message: context.l10n.connectEverySshHostInThe,
                            child: TextButton.icon(
                              key: ValueKey('cloud_group_connect_${group.id}'),
                              onPressed: () =>
                                  unawaited(widget.onOpenGroup(group)),
                              style: TextButton.styleFrom(
                                foregroundColor: context.palette.text,
                              ),
                              icon: Icon(
                                Icons.folder_open_outlined,
                                color: context.palette.groupForeground(
                                  group.color,
                                  context.palette.groupFill(group.color),
                                ),
                                size: 17,
                              ),
                              label: Text(
                                '${group.name} · ${GroupSessionLayout.groupHosts(group, app.groups, sshHostViews(app.hosts)).length}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                        ),
                        WorkspaceOverflowMenu(
                          actions: [
                            WorkspaceAction(
                              'cloud-group-save-layout-${group.id}',
                              context.l10n.saveCurrentWindowLayout,
                              Icons.dashboard_customize_outlined,
                              () => widget.onSaveGroupLayout(group),
                              enabled: canWrite,
                            ),
                            WorkspaceAction(
                              'cloud-group-reset-layout-${group.id}',
                              context.l10n.resetLayout,
                              Icons.restart_alt,
                              () => widget.onResetGroupLayout(group),
                              enabled: canWrite,
                            ),
                            WorkspaceAction(
                              'cloud-group-edit-${group.id}',
                              context.l10n.editGroup,
                              Icons.edit_outlined,
                              () => _editGroup(context, group),
                              enabled: canWrite,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 15),
          if (visible.isEmpty && files && hosts.isEmpty)
            _EmptyState(
              key: const ValueKey('cloud_files_no_ssh_hosts'),
              icon: Icons.folder_open_outlined,
              title: context.l10n.filesNoSshHosts,
              body: context.l10n.filesNoSshHostsBody,
              action: FilledButton.icon(
                key: const ValueKey('cloud_files_show_hosts'),
                onPressed: () => app.showWorkspacePage(WorkspacePage.hosts),
                icon: const Icon(Icons.dns_outlined),
                label: Text(context.l10n.hosts),
              ),
            )
          else if (visible.isEmpty && !(mixed && app.visibleHomeVaultsLoading))
            _EmptyState(
              icon: Icons.dns_outlined,
              title: hosts.isEmpty
                  ? context.l10n.noHostsSavedYet
                  : context.l10n.noMatchingHosts2,
              action: hosts.isEmpty
                  ? FilledButton.icon(
                      onPressed: canAdd ? () => _editHost(context) : null,
                      icon: const Icon(Icons.add),
                      label: Text(context.l10n.addYourFirstHost),
                    )
                  : null,
            ),
        ],
      ),
    );
    return LayoutBuilder(
      builder: (context, viewport) {
        // The width the cards get: the page inside its padding.
        final width = math.max(
          0.0,
          viewport.maxWidth - _pagePadding.horizontal,
        );
        final compact = width < 360;
        final metrics = HostCardMetrics.of(context);
        final foldFavorite = metrics.foldsFavorite(
          compact ? width : metrics.tileWidth(width),
        );
        // A GridView pads itself with the safe-area insets along its scroll
        // axis; the grid keeps them now that it is a sliver of the page.
        final safeArea = MediaQuery.paddingOf(context);
        Key? cardKey(HostRecord host) =>
            keyedCards ? ValueKey<String>(cardId(host)) : null;
        // Runs for the cards near the viewport only (the delegates below
        // build on demand): keep it free of scans over the Vault.
        Widget card(HostRecord host, {Key? key}) {
          final vault = origin(host);
          final current = vault.id == active.id;
          final hostKey = keyFor(host);
          final canEdit = vault.canWrite && vault.status == 'active';
          final content = _HostCard(
            host: host,
            source: mixed
                ? (
                    color: colors[vault.id],
                    label: credentialVisibilityVaultMenuLabel(
                      context.l10n,
                      vault,
                      teamVaultDisplayName(app, vault.id),
                    ),
                  )
                : null,
            cloudRunning: runningCloudHosts.contains(hostKey),
            liveDevice: deviceWindows[hostKey]?.first.device.name,
            cloudPreferred:
                !files &&
                host.connectionSource == HostConnectionSource.server &&
                (host.protocol == HostProtocol.ssh
                    ? current
                          ? app.canStartCloudSsh(host)
                          : app.cloudSshAvailable
                    : app.serverSourceAvailable(host.protocol)),
            protocolBadges: !files,
            sourceDevice: sourceDevice(host),
            compact: compact,
            foldFavorite: foldFavorite,
            canWrite: canEdit,
            group: groupsByVault[vault.id]?[host.groupId],
            groupReferenceIssue: current
                ? hostGroupReferenceIssues[host.id]
                : null,
            jumpHostName: host.jumpHostId == null
                ? null
                : hostNames[vault.id]?[host.jumpHostId] ??
                      context.l10n.unavailableJumpHost,
            jumpHostRouteIssue: current ? jumpHostRouteIssues[host.id] : null,
            onConnect: () => connect(host),
            onConnectNew:
                !files &&
                    (deviceWindows.containsKey(hostKey) ||
                        joinable.containsKey(hostKey) ||
                        (cloudWindows.containsKey(hostKey) &&
                            host.prefersCloudSsh != false))
                ? () => run(host, (h) => _connect(h, fresh: true))
                : null,
            onConnectViaCloud:
                current &&
                    host.supports(HostProtocol.ssh) &&
                    app.canStartCloudSsh(host.forProtocol(HostProtocol.ssh))
                ? () => run(
                    host,
                    (h) => _connect(
                      h.forProtocol(HostProtocol.ssh),
                      viaCloud: true,
                    ),
                  )
                : null,
            onOpenWith: files
                ? null
                : (protocol) => protocol == host.protocol
                      ? connect(host)
                      : run(host, (h) => _openHostWith(h, protocol)),
            onTap: files ? () => _chooseFiles(host) : null,
            onSftp: () => run(
              host,
              (h) => _openHostFiles(h.forProtocol(HostProtocol.ssh)),
            ),
            onScp: () => run(
              host,
              (h) => _openHostFiles(
                h.forProtocol(HostProtocol.ssh),
                SshTransferProtocol.scp,
              ),
            ),
            onEdit: () => run(host, (h) => _editHost(context, h)),
            onDelete: () => run(host, (h) => _deleteHost(context, h)),
            onMerge: mergeableIds.contains(host.id)
                ? () => unawaited(_mergeHosts(context, focusHostId: host.id))
                : null,
            onFavorite: () => run(
              host,
              (h) => app.saveHostFromEditor(
                original: h.canonical,
                edited: h.canonical.copyWith(isFavorite: !h.isFavorite),
              ),
            ),
            onAttachments: () => run(
              host,
              (h) => showHostAttachmentsDialog(context, app: app, host: h),
            ),
            activity: current
                ? HostActivitySign(
                    hostId: host.id,
                    people: app.hostActivity.othersOn(host.id),
                    maintenance: app.hostActivity.maintenanceOn(host.id),
                  )
                : null,
            activityRows: current
                ? (context) =>
                      hostActivityRows(context, app.hostActivity, host.id)
                : null,
            onMaintenance: current && canEdit && app.hostActivity.available
                ? () => run(
                    host,
                    (h) => showHostMaintenanceDialog(context, app, h),
                  )
                : null,
            onHistory: app.recordHistorySupported
                ? () => run(
                    host,
                    (h) => showRecordHistoryDialog(
                      context,
                      app: app,
                      recordId: h.id,
                      recordName: h.name,
                    ),
                  )
                : null,
            onShare: shareAvailable
                ? () => run(
                    host,
                    (h) => showCloudShareDialog(context, app: app, host: h),
                  )
                : null,
            onPutInVault: putInVaultAvailable
                ? () => run(
                    host,
                    (h) => showPutHostsInVaultDialog(
                      context,
                      app: app,
                      hosts: [h],
                    ),
                  )
                : null,
          );
          // MCP policies are resolved in the selected Vault only.
          return current
              ? McpUiScope.host(host.id, key: key, child: content)
              : McpUiProtected(key: key, child: content);
        }

        // One lazy scroll view for the whole page: only the cards near the
        // viewport are built, laid out and rebuilt, however many Hosts the
        // Vault has.
        return CustomScrollView(
          slivers: [
            SliverPadding(
              padding: visible.isEmpty
                  ? _pagePadding
                  : _pagePadding.copyWith(bottom: 0),
              sliver: header,
            ),
            if (visible.isNotEmpty)
              SliverPadding(
                padding: compact
                    ? _pagePadding.copyWith(top: 0)
                    : _pagePadding.copyWith(
                        top: safeArea.top,
                        bottom: _pagePadding.bottom + safeArea.bottom,
                      ),
                sliver: compact
                    // One card per row, each followed by the card spacing.
                    ? SliverFixedExtentList(
                        key: ValueKey(
                          files ? 'cloud_files_list' : 'cloud_host_list',
                        ),
                        itemExtent:
                            metrics.extent(withMeta: false) +
                            HostCardMetrics.spacing,
                        delegate: SliverChildBuilderDelegate(
                          (_, index) => Padding(
                            key: cardKey(visible[index]),
                            padding: const EdgeInsets.only(
                              bottom: HostCardMetrics.spacing,
                            ),
                            child: card(visible[index]),
                          ),
                          childCount: visible.length,
                          findChildIndexCallback: keyedCards ? findCard : null,
                        ),
                      )
                    : SliverGrid(
                        key: ValueKey(
                          files ? 'cloud_files_grid' : 'cloud_host_grid',
                        ),
                        gridDelegate: metrics.gridDelegate(width),
                        delegate: SliverChildBuilderDelegate(
                          (_, index) => card(
                            visible[index],
                            key: cardKey(visible[index]),
                          ),
                          childCount: visible.length,
                          findChildIndexCallback: keyedCards ? findCard : null,
                        ),
                      ),
              ),
          ],
        );
      },
    );
  }

  /// Connects [host]. A running window of it is re-entered instead: a
  /// Server Sync window ([windows], unless the Host connects locally) or a
  /// tab another device shares ([deviceWindows]); several offer a chooser.
  /// [fresh] always opens a new connection.
  Future<void> _connect(
    HostRecord host, {
    bool viaCloud = false,
    bool fresh = false,
    List<CloudSshSession> windows = const [],
    List<DeviceHostWindow> deviceWindows = const [],
    List<CloudSshJoinable> joinable = const [],
  }) async {
    if (!_connectingHosts.add(host.id)) return;
    final vault = app.currentVaultId, account = app.session?.accountId;
    final api = app.api, generation = app.vaultSelectionGeneration;
    try {
      if (viaCloud) {
        // The explicit action keeps today's meaning: this Host connects
        // through the server from now on, and the click acknowledges it.
        await app.setHostConnectionSource(host, HostConnectionSource.server);
        if (!mounted ||
            app.workspaceLocked ||
            app.currentVaultId != vault ||
            app.session?.accountId != account ||
            !identical(app.api, api) ||
            app.vaultSelectionGeneration != generation) {
          return;
        }
        await app.openServerSyncTab(host);
      } else if (!fresh &&
          (deviceWindows.isNotEmpty ||
              joinable.isNotEmpty ||
              (windows.isNotEmpty && host.prefersCloudSsh != false))) {
        await openRunningCloudSshHost(
          context,
          app,
          host,
          host.prefersCloudSsh != false ? windows : const [],
          deviceWindows: deviceWindows,
          joinable: joinable,
        );
      } else {
        await connectHostWithSource(context, app, host);
      }
    } catch (error) {
      if (mounted) _snack(context, app.friendlyError(error), error: true);
    } finally {
      _connectingHosts.remove(host.id);
    }
  }

  /// Opens [host] with [protocol] ("Open with", a protocol badge): a new
  /// connection to that protocol of the Host.
  Future<void> _openHostWith(HostRecord host, HostProtocol protocol) async {
    final view = host.canonical.tryForProtocol(protocol);
    if (view == null || !_connectingHosts.add(host.id)) return;
    try {
      await app.openTerminalTab(view);
    } catch (error) {
      if (mounted) _snack(context, app.friendlyError(error), error: true);
    } finally {
      _connectingHosts.remove(host.id);
    }
  }

  /// "Merge hosts with the same address" (all of them, or the address of
  /// [focusHostId]).
  Future<void> _mergeHosts(BuildContext context, {String? focusHostId}) =>
      mergeCloudHosts(context, app, focusHostId: focusHostId);

  /// Files mode: asks SFTP or SCP for [host], then opens its files.
  Future<void> _chooseFiles(HostRecord host) async {
    if (_connectingHosts.contains(host.id)) return;
    final ssh = host.tryForProtocol(HostProtocol.ssh);
    if (ssh == null) return;
    host = ssh;
    final vaultId = app.currentVaultId;
    final protocol = await chooseFileEngine(context, host);
    if (protocol == null ||
        !mounted ||
        app.workspaceLocked ||
        app.currentVaultId != vaultId) {
      return;
    }
    await _openHostFiles(host, protocol);
  }

  Future<void> _openHostFiles(
    HostRecord host, [
    SshTransferProtocol protocol = SshTransferProtocol.sftp,
  ]) async {
    if (!_connectingHosts.add(host.id)) return;
    final routeContext = DialogFrames.stableContextOf(context);
    try {
      await widget.onOpenFiles(host, protocol);
    } catch (error) {
      if (routeContext.mounted)
        _snack(routeContext, app.friendlyError(error), error: true);
    } finally {
      _connectingHosts.remove(host.id);
    }
  }

  bool _putInVaultAvailable(AppController app) {
    final service = CloudAccessService(app);
    return service.transferTargets.isNotEmpty ||
        service.organizationsAvailable;
  }

  bool _cloudShareAvailable(AppController app) {
    final service = CloudAccessService(app);
    return service.linksAvailable || service.organizationsAvailable;
  }

  Future<void> _editHost(BuildContext context, [HostRecord? existing]) =>
      showCloudHostEditor(context, app, existing: existing);

  Future<void> _editGroup(BuildContext context, [GroupRecord? existing]) async {
    await showAppDialog<void>(
      context: context,
      builder: (context) =>
          _ServerGroupEditorDialog(app: app, existing: existing),
    );
  }

  Future<void> _deleteHost(BuildContext context, HostRecord host) async {
    final selection = app.vaultSelectionToken;
    final auth = app.authScopeToken;
    final ok = await _confirmDelete(context, host.name);
    if (ok != true || !mounted || app.workspaceLocked ||
        app.vaultSelectionToken != selection || app.authScopeToken != auth) return;
    await app.deleteHost(host);
  }
}

class _RecycleBinDialog extends StatefulWidget {
  const _RecycleBinDialog({required this.app});

  final AppController app;

  @override
  State<_RecycleBinDialog> createState() => _RecycleBinDialogState();
}

class _RecycleBinDialogState extends State<_RecycleBinDialog> {
  AppController get app => widget.app;
  late Future<List<RecycleBinRecord>> _records;
  bool _restoring = false;
  bool _purging = false;
  bool _automaticPurgeUpdating = false;
  String? _restoreError;
  String? _purgeError;
  String? _purgeNotice;
  String? _automaticPurgeError;
  String? _automaticPurgeNotice;

  @override
  void initState() {
    super.initState();
    _records = app.loadRecycleBin();
    if (app.activeVault?.role == 'owner' && app.activeVault != null) {
      app.addListener(_onAppChanged);
      // It announces "loading" at once, which must not happen mid-build.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          unawaited(app.refreshVaultDeviceRows(background: true));
        }
      });
    }
  }

  @override
  void dispose() {
    app.removeListener(_onAppChanged);
    super.dispose();
  }

  void _onAppChanged() {
    if (mounted) setState(() {});
  }

  void _reload() {
    setState(() {
      _restoreError = null;
      _purgeError = null;
      _purgeNotice = null;
      _automaticPurgeError = null;
      _automaticPurgeNotice = null;
      _records = app.loadRecycleBin();
    });
    if (app.activeVault?.role == 'owner') {
      unawaited(app.refreshVaultDeviceRows(background: true));
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(context.l10n.recycleBin),
    content: SizedBox(
      width: appDialogWidth(context, 640),
      child: FutureBuilder<List<RecycleBinRecord>>(
        future: _records,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const SizedBox(
              height: 150,
              child: Center(child: CircularProgressIndicator()),
            );
          }
          if (snapshot.hasError) {
            return SizedBox(
              height: 150,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    app.friendlyError(snapshot.error!),
                    textAlign: TextAlign.center,
                    style: TextStyle(color: context.palette.red),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    key: const ValueKey('recycle_bin_retry'),
                    onPressed: _reload,
                    icon: const Icon(Icons.refresh_rounded),
                    label: Text(context.l10n.retry2),
                  ),
                ],
              ),
            );
          }
          final entries = snapshot.data ?? const <RecycleBinRecord>[];
          if (entries.isEmpty) {
            return SizedBox(
              height: 150,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (_purgeNotice != null) ...[
                    Text(
                      _purgeNotice!,
                      key: const ValueKey('recycle_bin_purge_notice'),
                      textAlign: TextAlign.center,
                      style: TextStyle(color: context.palette.lime),
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (_purgeError != null) ...[
                    Text(
                      _purgeError!,
                      key: const ValueKey('recycle_bin_purge_error'),
                      textAlign: TextAlign.center,
                      style: TextStyle(color: context.palette.red),
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (_automaticPurgeNotice != null) ...[
                    Text(
                      _automaticPurgeNotice!,
                      key: const ValueKey('recycle_bin_auto_purge_notice'),
                      textAlign: TextAlign.center,
                      style: TextStyle(color: context.palette.lime),
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (_automaticPurgeError != null) ...[
                    Text(
                      _automaticPurgeError!,
                      key: const ValueKey('recycle_bin_auto_purge_error'),
                      textAlign: TextAlign.center,
                      style: TextStyle(color: context.palette.red),
                    ),
                    const SizedBox(height: 12),
                  ],
                  Text(context.l10n.noDeletedRecordsInThisVault),
                ],
              ),
            );
          }
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_restoreError != null) ...[
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    _restoreError!,
                    key: const ValueKey('recycle_bin_restore_error'),
                    style: TextStyle(color: context.palette.red),
                  ),
                ),
              ],
              if (_purgeNotice != null) ...[
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    _purgeNotice!,
                    key: const ValueKey('recycle_bin_purge_notice'),
                    style: TextStyle(color: context.palette.lime),
                  ),
                ),
              ],
              if (_purgeError != null) ...[
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    _purgeError!,
                    key: const ValueKey('recycle_bin_purge_error'),
                    style: TextStyle(color: context.palette.red),
                  ),
                ),
              ],
              if (_automaticPurgeNotice != null) ...[
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    _automaticPurgeNotice!,
                    key: const ValueKey('recycle_bin_auto_purge_notice'),
                    style: TextStyle(color: context.palette.lime),
                  ),
                ),
              ],
              if (_automaticPurgeError != null) ...[
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    _automaticPurgeError!,
                    key: const ValueKey('recycle_bin_auto_purge_error'),
                    style: TextStyle(color: context.palette.red),
                  ),
                ),
              ],
              const SizedBox(height: 12),
              // Takes what the dialog has left; a fixed height overflowed it
              // in a short window. The owner's readiness panel scrolls with
              // the records: fixed above them it left a phone no list at all.
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: entries.length + 1,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (context, at) {
                    if (at == 0) {
                      return app.activeVault?.role == 'owner'
                          ? _VaultRedactionReadinessPanel(
                              app: app,
                              compact: true,
                              showReviewDevices: true,
                            )
                          : const SizedBox.shrink();
                    }
                    final index = at - 1;
                    return _RecycleBinRow(
                    entry: entries[index],
                    busy: _restoring || _purging || _automaticPurgeUpdating,
                    isOwner: app.activeVault?.role == 'owner',
                    canManageAutomaticPurge: _canManageAutomaticPurge,
                    canPurge: _canOfferPurge(entries[index]),
                    onRestore: entries[index].canRestore
                        ? () => _confirmRestore(entries[index])
                        : null,
                    onPurge: _canOfferPurge(entries[index])
                        ? () => _confirmPurge(entries[index])
                        : null,
                    onAutomaticPurge: _canManageAutomaticPurge
                        ? () => _confirmAutomaticPurge(entries[index])
                        : null,
                    );
                  },
                ),
              ),
            ],
          );
        },
      ),
    ),
    actions: [
      TextButton(
        onPressed: _restoring || _purging || _automaticPurgeUpdating
            ? null
            : () => Navigator.pop(context),
        child: Text(context.l10n.close),
      ),
    ],
  );

  Future<void> _confirmRestore(RecycleBinRecord entry) async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(context.l10n.restoreThisRecord),
        content: Text(
          context.l10n.displaynameWillBeRestoredFromIts(entry.displayName),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(context.l10n.cancel2),
          ),
          FilledButton(
            key: const ValueKey('recycle_bin_restore_confirm'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(context.l10n.restore),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _restoring = true;
      _restoreError = null;
    });
    try {
      await app.restoreRecycleBinRecord(entry);
      if (mounted) {
        setState(() {
          _restoring = false;
          _records = app.loadRecycleBin();
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _restoring = false;
          _restoreError = app.friendlyError(error);
          _records = app.loadRecycleBin();
        });
      }
    }
  }

  bool _canOfferPurge(RecycleBinRecord entry) {
    final restoreUntil = entry.restoreUntil;
    return app.activeVault?.role == 'owner' &&
        restoreUntil != null &&
        !DateTime.now().toUtc().isBefore(restoreUntil);
  }

  bool get _canManageAutomaticPurge {
    final vault = app.activeVault;
    return vault?.role == 'owner' &&
        vault?.status == 'active' &&
        vault?.canWrite == true;
  }

  Future<void> _confirmAutomaticPurge(RecycleBinRecord entry) async {
    if (!_canManageAutomaticPurge) return;
    if (entry.autoPurgeEnabled) {
      await _saveAutomaticPurgeConsent(entry, enabled: false);
      return;
    }

    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (_) =>
          _AutomaticPurgeConsentDialog(recordDisplayName: entry.displayName),
    );
    if (confirmed != true || !mounted) return;
    await _saveAutomaticPurgeConsent(entry, enabled: true);
  }

  Future<void> _saveAutomaticPurgeConsent(
    RecycleBinRecord entry, {
    required bool enabled,
  }) async {
    if (!_canManageAutomaticPurge) return;
    setState(() {
      _automaticPurgeUpdating = true;
      _automaticPurgeError = null;
      _automaticPurgeNotice = null;
    });
    try {
      await app.setRecycleBinRecordAutomaticPurge(entry, enabled: enabled);
      if (mounted) {
        setState(() {
          _automaticPurgeUpdating = false;
          _automaticPurgeNotice = enabled
              ? context.l10n.automaticPurgeConsentRecordedForThis
              : context.l10n.futureAutomaticPurgeConsentWithdrawn;
          _records = app.loadRecycleBin();
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _automaticPurgeUpdating = false;
          _automaticPurgeError = app.friendlyError(error);
          _records = app.loadRecycleBin();
        });
      }
    }
  }

  Future<void> _confirmPurge(RecycleBinRecord entry) async {
    if (!_canOfferPurge(entry)) return;
    final restoreUntil = entry.restoreUntil!;
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) {
        var acknowledged = false;
        return StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            title: Text(context.l10n.permanentlyPurgeThisRecord),
            content: SizedBox(
              width: appDialogWidth(context, 460),
              child: SingleChildScrollView(child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    context.l10n.displaynameAndItsEncryptedPayloadsWill(entry.displayName,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    context.l10n.restoreDeadlineFormatTheServerChecks(DateFormat.yMMMd(context.l10n.localeName).add_jm().format(restoreUntil.toLocal(),
                      ),
                    ),
                    style: TextStyle(color: context.palette.muted),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    context.l10n.offlineDeviceCopiesAndRetainedBackups,
                    style: TextStyle(color: context.palette.orange),
                  ),
                  const SizedBox(height: 8),
                  CheckboxListTile(
                    key: const ValueKey('recycle_bin_purge_acknowledgement'),
                    contentPadding: EdgeInsets.zero,
                    value: acknowledged,
                    onChanged: (value) =>
                        setDialogState(() => acknowledged = value ?? false),
                    title: Text(
                      context.l10n.iUnderstandThisPermanentlyRemovesThe,
                    ),
                    controlAffinity: ListTileControlAffinity.leading,
                  ),
                ],
              ),
            )),
    actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: Text(context.l10n.cancel2),
              ),
              FilledButton(
                key: const ValueKey('recycle_bin_purge_confirm'),
                onPressed: acknowledged
                    ? () => Navigator.pop(dialogContext, true)
                    : null,
                child: Text(context.l10n.permanentlyPurge),
              ),
            ],
          ),
        );
      },
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _purging = true;
      _purgeError = null;
      _purgeNotice = null;
    });
    try {
      await app.purgeRecycleBinRecord(entry);
      if (mounted) {
        setState(() {
          _purging = false;
          _purgeNotice = context.l10n.recordPermanentlyRemovedFromActiveServer;
          _records = app.loadRecycleBin();
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _purging = false;
          _purgeError = _purgeErrorMessage(error);
          _records = app.loadRecycleBin();
        });
      }
    }
  }

  String _purgeErrorMessage(Object error) {
    if (error is ApiException) {
      if (error.statusCode == 501 ||
          error.code == 'RECORD_PURGE_BACKEND_PENDING') {
        return context.l10n.thisServerBackendDoesNotSupport;
      }
      if (error.code == 'RECORD_PURGE_NOT_DUE') {
        final rawDeadline = error.details['restore_until'];
        final deadline = rawDeadline is String
            ? DateTime.tryParse(rawDeadline)
            : null;
        final deadlineText = deadline == null
            ? ''
            : context.l10n.restoreDeadlineFormat2(DateFormat.yMMMd(context.l10n.localeName).add_jm().format(deadline.toLocal()),
              );
        return context.l10n.theServerRestorePeriodHasNot2(deadlineText);
      }
      if (error.code == 'RECORD_DELETE_CHANGED') {
        return context.l10n.thisRecordsDeletedVersionChangedThe;
      }
      if (error.code == 'RECORD_HAS_UNRESOLVED_CONFLICTS') {
        return context.l10n.resolveOrDiscardThisRecordsOutstanding;
      }
      if (error.code == 'VAULT_REDACTION_CAPABILITY_REQUIRED') {
        return context.l10n.everyActiveVaultDeviceMustSupport;
      }
    }
    return app.friendlyError(error);
  }
}

class _AutomaticPurgeConsentDialog extends StatefulWidget {
  const _AutomaticPurgeConsentDialog({required this.recordDisplayName});

  final String recordDisplayName;

  @override
  State<_AutomaticPurgeConsentDialog> createState() =>
      _AutomaticPurgeConsentDialogState();
}

class _AutomaticPurgeConsentDialogState
    extends State<_AutomaticPurgeConsentDialog> {
  static const _requiredPhrase = 'ENABLE AUTOMATIC PURGE';
  final _phraseController = TextEditingController();
  bool _acknowledged = false;

  @override
  void dispose() {
    _phraseController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(context.l10n.allowFutureAutomaticPurge),
    content: SizedBox(
      width: appDialogWidth(context, 460),
      child: SingleChildScrollView(child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.l10n.thisRecordsConsentForThisExact(widget.recordDisplayName,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            context.l10n.offlineDeviceCopiesAndExportsAre,
            style: TextStyle(color: context.palette.orange),
          ),
          const SizedBox(height: 8),
          CheckboxListTile(
            key: const ValueKey('recycle_bin_auto_purge_acknowledgement'),
            contentPadding: EdgeInsets.zero,
            value: _acknowledged,
            onChanged: (value) =>
                setState(() => _acknowledged = value ?? false),
            title: Text(
              context.l10n.iUnderstandBoundedMaintenanceMayPurge),
            controlAffinity: ListTileControlAffinity.leading,
          ),
          const SizedBox(height: 8),
          TextField(
            key: const ValueKey('recycle_bin_auto_purge_phrase'),
            controller: _phraseController,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: context.l10n.typeEnableAutomaticPurge,
            ),
          ),
        ],
      ),
    )),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context, false),
        child: Text(context.l10n.cancel2),
      ),
      FilledButton(
        key: const ValueKey('recycle_bin_auto_purge_confirm'),
        onPressed: _acknowledged && _phraseController.text == _requiredPhrase
            ? () => Navigator.pop(context, true)
            : null,
        child: Text(context.l10n.recordConsent),
      ),
    ],
  );
}

class _RecycleBinRow extends StatelessWidget {
  const _RecycleBinRow({
    required this.entry,
    required this.busy,
    required this.isOwner,
    required this.canManageAutomaticPurge,
    required this.canPurge,
    required this.onRestore,
    required this.onPurge,
    required this.onAutomaticPurge,
  });

  final RecycleBinRecord entry;
  final bool busy;
  final bool isOwner;
  final bool canManageAutomaticPurge;
  final bool canPurge;
  final VoidCallback? onRestore;
  final VoidCallback? onPurge;
  final VoidCallback? onAutomaticPurge;

  @override
  Widget build(BuildContext context) {
    final expiredByClientClock =
        entry.restoreUntil != null &&
        !DateTime.now().toUtc().isBefore(entry.restoreUntil!);
    final automaticPurgeConsentText =
        context.l10n.automaticPurgeConsentValuevalue(entry.autoPurgeEnabled ? context.l10n.purgeConsentEnabled : context.l10n.purgeConsentOff,
        );
    final restoreDeadlineSemantics = entry.restoreUntil == null
        ? context.l10n.restoreDeadlineStatusUnavailable
        : expiredByClientClock
        ? context.l10n.restoreDeadlineStatusPassed
        : context.l10n.restoreDeadlineStatusFuture(
            entry.restoreUntil!.toLocal(),
          );
    final automaticPurgeConsentLine = context.l10n.recycleBinPurgeConsentLine(
      automaticPurgeConsentText,
    );
    return Semantics(
      key: ValueKey('recycle_bin_semantics-${entry.recordId}'),
      container: true,
      explicitChildNodes: true,
      label:
          context.l10n.recycleBinRecordDisplaynameIdSubstring(entry.displayName, entry.recordId.substring(0, 8), automaticPurgeConsentText, restoreDeadlineSemantics,
      ),
      child: Card(
        key: ValueKey('recycle_bin_record-${entry.recordId}'),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
          child: LayoutBuilder(
            builder: (context, constraints) {
              // On a phone the buttons go under the text instead of
              // squeezing it into a few words a line.
              final narrow = constraints.maxWidth < 420;
              final details = Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entry.displayName,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      context.l10n.hostsRecycleDeletedLine(
                        _labelFor(entry.recordType),
                        DateFormat.yMMMd(context.l10n.localeName).add_jm().format(
                          entry.deletedAt.toLocal(),
                        ),
                      ),
                      style: TextStyle(
                        color: context.palette.muted,
                        fontSize: 11,
                      ),
                    ),
                    // Off is how every record starts: only the exception
                    // is worth a line.
                    if (entry.autoPurgeEnabled) ...[
                      const SizedBox(height: 3),
                      Text(
                        automaticPurgeConsentLine,
                        style: TextStyle(
                          color: context.palette.muted,
                          fontSize: 11,
                        ),
                      ),
                    ],
                    if (entry.restoreUntil != null) ...[
                      const SizedBox(height: 3),
                      Text(
                        expiredByClientClock
                            ? context.l10n.restoreDeadlinePassedAccordingToThis
                            : context.l10n.restoreDeadlineFormat3(DateFormat.yMMMd(context.l10n.localeName).add_jm().format(entry.restoreUntil!.toLocal(),
                                ),
                              ),
                        style: TextStyle(
                          color: expiredByClientClock
                              ? context.palette.orange
                              : context.palette.muted,
                          fontSize: 11,
                        ),
                      ),
                    ],
                    if (isOwner && entry.restoreUntil == null) ...[
                      const SizedBox(height: 3),
                      Text(
                        context.l10n.permanentPurgeIsUnavailableBecauseThis,
                        style: TextStyle(color: context.palette.muted, fontSize: 11,
                        ),
                      ),
                    ],
                    if (!entry.canRestore &&
                        entry.unavailableReason != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        entry.unavailableReason!,
                        style: TextStyle(
                          color: context.palette.muted,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ],
                );
              final actions = <Widget>[
                  if (canManageAutomaticPurge)
                    TextButton.icon(
                      key: ValueKey('recycle_bin_auto_purge-${entry.recordId}'),
                      onPressed: busy ? null : onAutomaticPurge,
                      icon: Icon(
                        entry.autoPurgeEnabled
                            ? Icons.notifications_off_outlined
                            : Icons.schedule_rounded,
                        size: 17,
                      ),
                      label: Text(
                        entry.autoPurgeEnabled
                            ? context.l10n.withdrawConsent
                            : context.l10n.allowFuturePurge,
                      ),
                    ),
                  TextButton.icon(
                    key: ValueKey('recycle_bin_restore-${entry.recordId}'),
                    onPressed: busy ? null : onRestore,
                    icon: entry.restorePending
                        ? const Icon(Icons.cloud_upload_outlined, size: 17)
                        : const Icon(Icons.restore_rounded, size: 17),
                    label: Text(
                      entry.restorePending ? context.l10n.waitingToSync : context.l10n.restore,
                    ),
                  ),
                  if (canPurge)
                    TextButton.icon(
                      key: ValueKey('recycle_bin_purge-${entry.recordId}'),
                      onPressed: busy ? null : onPurge,
                      style: TextButton.styleFrom(
                        foregroundColor: context.palette.red,
                      ),
                      icon: const Icon(Icons.delete_forever_outlined, size: 17),
                      label: Text(context.l10n.permanentlyPurge),
                    ),
              ];
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    _iconFor(entry.recordType),
                    color: context.palette.orange,
                  ),
                  const SizedBox(width: 11),
                  Expanded(
                    child: narrow
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              details,
                              const SizedBox(height: 4),
                              Wrap(spacing: 4, children: actions),
                            ],
                          )
                        : details,
                  ),
                  if (!narrow) ...[
                    const SizedBox(width: 8),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: actions,
                    ),
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  static IconData _iconFor(String type) => switch (type) {
    'host' => Icons.dns_outlined,
    'credential' => Icons.key_outlined,
    'group' => Icons.folder_outlined,
    'snippet' => Icons.code_rounded,
    'workspace' => Icons.dashboard_outlined,
    'knownHost' => Icons.verified_user_outlined,
    'shellHistory' => Icons.history_rounded,
    'wallpaper' => Icons.wallpaper_outlined,
    _ => Icons.inventory_2_outlined,
  };

  static String _labelFor(String type) => switch (type) {
    'host' => currentL10n.host,
    'credential' => currentL10n.credential,
    'group' => currentL10n.group,
    'snippet' => currentL10n.snippet2,
    'workspace' => currentL10n.workspace3,
    'preference' => currentL10n.preference,
    'knownHost' => currentL10n.knownHost,
    'shellHistory' => currentL10n.terminalHistory,
    'wallpaper' => currentL10n.wallpaperSettingTitle,
    _ => currentL10n.record,
  };
}

class _GroupsPage extends StatefulWidget {
  const _GroupsPage({required this.app});

  final AppController app;

  @override
  State<_GroupsPage> createState() => _GroupsPageState();
}

class _GroupsPageState extends State<_GroupsPage> {
  AppController get app => widget.app;

  Future<void> _editGroup([GroupRecord? existing]) async {
    await showAppDialog<void>(
      context: context,
      builder: (context) =>
          _ServerGroupEditorDialog(app: app, existing: existing),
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
        _snack(context, _groupMutationError(app, error), error: true);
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
          _PageHeading(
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
            _PageEmptyPanel(
              child: _EmptyState(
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
    final blockRadius = _blockRadius(context);
    final radius = BorderRadius.circular(blockRadius);
    final fillColor = _blockFill(context);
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
        color: palette.tinted(tone, base: _blockFill(context)),
        borderRadius: BorderRadius.circular(_blockRadius(context)),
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

/// Frames a page's empty state so it reads as the page's content area.
class _PageEmptyPanel extends StatelessWidget {
  const _PageEmptyPanel({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: _blockFill(context),
      borderRadius: BorderRadius.circular(_blockRadius(context)),
    ),
    child: child,
  );
}

class _ServerGroupEditorDialog extends StatefulWidget {
  const _ServerGroupEditorDialog({required this.app, this.existing});

  final AppController app;
  final GroupRecord? existing;

  @override
  State<_ServerGroupEditorDialog> createState() =>
      _ServerGroupEditorDialogState();
}

class _ServerGroupEditorDialogState extends State<_ServerGroupEditorDialog> {
  late final String _groupId = widget.existing?.id ?? _uuid.v4();
  late final TextEditingController _name = TextEditingController(
    text: widget.existing?.name ?? '',
  );
  late String? _parentId = widget.existing?.parentId;
  late String? _defaultCredentialId = widget.existing?.defaultCredentialId;
  late int _color = widget.existing?.color ?? 0;
  bool _saving = false;
  String? _error;

  AppController get app => widget.app;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    final group = GroupRecord(
      id: _groupId,
      name: _name.text.trim(),
      color: _color,
      parentId: _parentId,
      defaultCredentialId: _defaultCredentialId,
      manifest: widget.existing?.manifest,
    );
    final validation = app.validateGroup(group);
    if (validation != null) {
      setState(() => _error = validation);
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await app.saveGroup(group);
      if (mounted) Navigator.pop(context);
    } catch (error) {
      if (mounted) {
        setState(() => _error = _groupMutationError(app, error));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final displayColor = groupDisplayColor(_color);
    final colors = {...groupColorOptions, displayColor};
    final groups = [...app.groups]
      ..sort(
        (left, right) =>
            left.name.toLowerCase().compareTo(right.name.toLowerCase()),
      );
    final validParents = groups
        .where(
          (group) =>
              app.canUseGroupAsParent(groupId: _groupId, parentId: group.id),
        )
        .toList(growable: false);
    final currentParentMissing =
        _parentId != null &&
        !validParents.any((group) => group.id == _parentId);
    final currentCredentialMissing =
        _defaultCredentialId != null &&
        !app.credentials.any(
          (credential) => credential.id == _defaultCredentialId,
        );
    final canEdit = app.activeVault?.canWrite == true;

    return AlertDialog(
      title: Text(
        widget.existing == null ? context.l10n.newHostGroup : context.l10n.editHostGroup,
      ),
      content: SizedBox(
        width: appDialogWidth(context, 480),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                key: const ValueKey('server_group_name'),
                controller: _name,
                enabled: !_saving,
                autofocus: true,
                maxLength: 128,
                decoration: InputDecoration(labelText: context.l10n.groupName3),
                onChanged: (_) => setState(() => _error = null),
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String?>(
                borderRadius: dropdownRadius(context),
                key: const ValueKey('server_group_parent'),
                isExpanded: true,
                initialValue: _parentId,
                decoration: InputDecoration(labelText: context.l10n.parentGroup2,
                ),
                items: [
                  DropdownMenuItem<String?>(
                    value: null,
                    child: Text(context.l10n.topLevelGroup2),
                  ),
                  ...validParents.map(
                    (group) => DropdownMenuItem<String?>(
                      value: group.id,
                      child: Text(group.name),
                    ),
                  ),
                  if (currentParentMissing)
                    DropdownMenuItem<String?>(
                      value: _parentId,
                      child: Text(
                        context.l10n.unavailableParentChooseAgain,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: _saving
                    ? null
                    : (value) => setState(() {
                        _parentId = value;
                        _error = null;
                      }),
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<int>(
                borderRadius: dropdownRadius(context),
                key: const ValueKey('server_group_color'),
                isExpanded: true,
                initialValue: displayColor,
                decoration: InputDecoration(labelText: context.l10n.color2),
                items: [
                  for (final color in colors)
                    DropdownMenuItem(
                      value: color,
                      child: Row(
                        children: [
                          CircleAvatar(
                            radius: 10,
                            backgroundColor: color == 0
                                ? context.palette.surfaceRaised
                                : Color(0xFF000000 | color),
                          ),
                          const SizedBox(width: 10),
                          Text(
                            color == 0
                                ? context.l10n.defaultLabel2
                                : groupColorName(context.l10n, color),
                          ),
                        ],
                      ),
                    ),
                ],
                onChanged: _saving
                    ? null
                    : (value) => setState(() {
                        _color = value ?? 0;
                        _error = null;
                      }),
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String?>(
                borderRadius: dropdownRadius(context),
                key: const ValueKey('server_group_default_credential'),
                isExpanded: true,
                initialValue: _defaultCredentialId,
                decoration: InputDecoration(
                  labelText: context.l10n.defaultSshCredential,
                  helperText: currentCredentialMissing
                      ? context.l10n.thisGroupDefaultIsUnavailableChoose
                      : null,
                ),
                items: [
                  DropdownMenuItem<String?>(
                    value: null,
                    child: Text(context.l10n.noDefaultCredential2),
                  ),
                  if (currentCredentialMissing)
                    DropdownMenuItem<String?>(
                      value: _defaultCredentialId,
                      enabled: false,
                      child: Text(
                        context.l10n.unavailableCredential,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ...app.credentials.map(
                    (credential) => DropdownMenuItem<String?>(
                      value: credential.id,
                      child: Text(credential.name),
                    ),
                  ),
                ],
                onChanged: _saving || !canEdit
                    ? null
                    : (value) => setState(() {
                        _defaultCredentialId = value;
                        _error = null;
                      }),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      _error!,
                      key: const ValueKey('server_group_editor_error'),
                      style: TextStyle(color: context.palette.red),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('server_group_cancel'),
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: Text(context.l10n.cancel2),
        ),
        FilledButton(
          key: const ValueKey('server_group_save'),
          onPressed: _saving || !canEdit ? null : _save,
          child: Text(_saving ? context.l10n.saving : context.l10n.saveEncryptedGroup,
          ),
        ),
      ],
    );
  }
}

String _groupMutationError(AppController app, Object error) {
  if (error is FormatException) return error.message.toString();
  if (error is ApiException && error.code == 'REVISION_CONFLICT') {
    return currentL10n.thisGroupChangedOnAnotherDevice;
  }
  return currentL10n.couldNotSaveThisGroupYour;
}

class _HostCard extends StatelessWidget {
  const _HostCard({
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
    if (foldFavorite && canWrite)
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
    return Semantics(
      container: true,
      identifier: 'ssh-host-${host.id}',
      label:
          context.l10n.hostNameUsernameEndpointValuevalue(host.name, host.username, host.endpoint, groupName == null ? '' : '; ${context.l10n.groupGroupname(groupName)}') +
          (liveDevice == null ? '' : '; ${context.l10n.hostWindowOnDevice(liveDevice!)}'),
      child: GestureDetector(
        onSecondaryTapDown: (event) => unawaited(
          showWorkspaceContextMenu(context, event.globalPosition, _actions(context),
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
                                    key: ValueKey(
                                      'host-protocols-${host.id}',
                                    ),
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
                                label: context.l10n.groupGroupname(groupName,
                                ),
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
                                    issue ?? context.l10n.viaJumpHostJumphostname('$jumpHostName',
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
  }
}

/// Whether any protocol of [host] signs in with Keychain item [id].
bool _hostUsesCredential(HostRecord host, String id) =>
    host.endpoints.any((endpoint) => endpoint.credentialId == id);

/// Cloud Home "Keychain": shared keys, certificates and passwords of the
/// active Vault. Hosts keep their direct per-host sign-in as before.
class _CredentialsPage extends StatefulWidget {
  const _CredentialsPage({required this.app});
  final AppController app;

  @override
  State<_CredentialsPage> createState() => _CredentialsPageState();
}

class _CredentialsPageState extends State<_CredentialsPage> {
  final _search = TextEditingController();
  KeychainFilter _filter = KeychainFilter.all;

  AppController get app => widget.app;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  List<String> _usedBy(BuildContext context, String id) => [
    for (final host in app.hosts)
      if (_hostUsesCredential(host, id)) host.name,
    for (final group in app.groups)
      if (group.defaultCredentialId == id) context.l10n.groupName(group.name),
  ];

  /// "2 hosts · 1 group": how many records sign in with [id].
  String? _usageCount(BuildContext context, String id) {
    final hosts = app.hosts
        .where((host) => _hostUsesCredential(host, id))
        .length;
    final groups = app.groups
        .where((group) => group.defaultCredentialId == id)
        .length;
    if (hosts == 0 && groups == 0) return null;
    return [
      if (hosts > 0) context.l10n.groupHostCount(hosts),
      if (groups > 0) context.l10n.groupsSummaryGroups(groups),
    ].join(' · ');
  }

  Future<void> _onAction(
    BuildContext context,
    CredentialRecord credential,
    String value,
  ) async {
    if (value == 'view') {
      await viewVaultCredential(context, credential);
    } else if (value == 'history') {
      await showRecordHistoryDialog(
        context,
        app: app,
        recordId: credential.id,
        recordName: credential.name,
      );
    } else if (value == 'delete') {
      if (await _confirmDelete(context, credential.name) != true) return;
      try {
        await app.deleteCredential(credential);
      } catch (error) {
        if (context.mounted) {
          _snack(context, app.friendlyError(error), error: true);
        }
      }
    } else {
      await editVaultCredential(context, app, credential);
    }
  }

  @override
  Widget build(BuildContext context) {
    final canWrite = app.activeVault?.canWrite == true;
    final query = _search.text.trim().toLowerCase();
    final kinds = {
      for (final credential in app.credentials)
        credential.id: _keychainKindOf(credential),
    };
    bool inFilter(KeychainFilter filter, CredentialRecord credential) =>
        switch (filter) {
          KeychainFilter.all => true,
          KeychainFilter.passwords => credential.kind == AuthKind.password,
          KeychainFilter.keys => credential.kind == AuthKind.privateKey,
          KeychainFilter.certificates =>
            kinds[credential.id] == _KeychainKind.certificate,
        };
    final visible = app.credentials.where((credential) {
      if (!inFilter(_filter, credential)) return false;
      if (query.isEmpty) return true;
      return credential.name.toLowerCase().contains(query) ||
          credential.username.toLowerCase().contains(query) ||
          (credential.fingerprint?.toLowerCase().contains(query) ?? false) ||
          // The hint promises the names of the hosts (and groups) using it.
          app.hosts.any(
            (host) =>
                _hostUsesCredential(host, credential.id) &&
                host.name.toLowerCase().contains(query),
          ) ||
          app.groups.any(
            (group) =>
                group.defaultCredentialId == credential.id &&
                group.name.toLowerCase().contains(query),
          );
    }).toList();
    return SingleChildScrollView(
      padding: AppDensity.of(context).pagePadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _PageHeading(
            title: context.l10n.r7NavKeychain,
            trailing: FilledButton.icon(
              onPressed: canWrite ? () => editVaultCredential(context, app) : null,
              icon: const Icon(Icons.add),
              label: Text(context.l10n.addCredential2),
            ),
          ),
          const SizedBox(height: 18),
          if (app.credentials.isEmpty)
            _PageEmptyPanel(
              child: _EmptyState(
                icon: Icons.key_outlined,
                title: context.l10n.noCredentialsSaved,
                action: FilledButton.icon(
                  onPressed: canWrite
                      ? () => editVaultCredential(context, app)
                      : null,
                  icon: const Icon(Icons.add),
                  label: Text(context.l10n.createCredential),
                ),
              ),
            )
          else ...[
            _KeychainToolbar(
              search: TextField(
                textAlignVertical: TextAlignVertical.center,
                key: const ValueKey('keychain_search'),
                controller: _search,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search, size: 18),
                  hintText: context.l10n.r7NavKeychainSearchHint,
                  suffixIcon: _search.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: context.l10n.clearSearch,
                          icon: const Icon(Icons.close_rounded, size: 16),
                          onPressed: () => setState(_search.clear),
                        ),
                ),
              ),
              filters: [
                for (final filter in KeychainFilter.values)
                  _KeychainFilterChip(
                    key: ValueKey('cloud_keychain_filter_${filter.name}'),
                    icon: switch (filter) {
                      KeychainFilter.all => Icons.apps_rounded,
                      KeychainFilter.passwords => Icons.password_rounded,
                      KeychainFilter.keys => Icons.key_rounded,
                      KeychainFilter.certificates =>
                        Icons.workspace_premium_outlined,
                    },
                    label: switch (filter) {
                      KeychainFilter.all => context.l10n.r7NavLogFilterAll,
                      KeychainFilter.passwords =>
                        context.l10n.r7NavFilterPasswords,
                      KeychainFilter.keys => context.l10n.r7NavFilterKeys,
                      KeychainFilter.certificates =>
                        context.l10n.r7NavFilterCertificates,
                    },
                    count: app.credentials
                        .where((credential) => inFilter(filter, credential))
                        .length,
                    selected: _filter == filter,
                    onTap: () => setState(() => _filter = filter),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            if (visible.isEmpty)
              EmptyRow(
                icon: Icons.search_off_rounded,
                title: context.l10n.r7NavLogNoMatches,
                body: context.l10n.keychainNoMatchesHint,
              )
            else
              _KeychainList(
                rows: [
                  for (final credential in visible)
                    Semantics(
                      container: true,
                      explicitChildNodes: true,
                      identifier: 'ssh-credential-${credential.id}',
                      label: context.l10n.credentialNameUsernameValuevalue(
                        credential.name,
                        credential.username,
                        credential.kind == AuthKind.password
                            ? context.l10n.password
                            : context.l10n.privateKey,
                      ),
                      child: _CloudKeychainRow(
                        credential: credential,
                        kind: kinds[credential.id]!,
                        usedBy: _usedBy(context, credential.id),
                        usageCount: _usageCount(context, credential.id),
                        onTap: canWrite
                            ? () => editVaultCredential(context, app, credential)
                            : () => viewVaultCredential(context, credential),
                        menu: PopupMenuButton<String>(
                          popUpAnimationStyle: AppMotion.menuStyle(context),
                          tooltip: context.l10n.credentialActionsName(
                            credential.name,
                          ),
                          icon: Icon(
                            Icons.more_vert,
                            size: 18,
                            color: context.palette.muted,
                          ),
                          onSelected: (value) =>
                              _onAction(context, credential, value),
                          itemBuilder: (_) => [
                            // A read-only Vault can still read what it saved.
                            if (!canWrite)
                              appMenuItem(
                                context,
                                value: 'view',
                                child: AppMenuLabel(
                                  Icons.visibility_outlined,
                                  context.l10n.keychainViewCredential,
                                ),
                              ),
                            if (canWrite)
                              appMenuItem(
                                context,
                                value: 'edit',
                                child: AppMenuLabel(
                                  Icons.edit_outlined,
                                  context.l10n.edit2,
                                ),
                              ),
                            if (app.recordHistorySupported)
                              appMenuItem(
                                context,
                                key: ValueKey(
                                  'credential_history_${credential.id}',
                                ),
                                value: 'history',
                                child: AppMenuLabel(
                                  Icons.history_rounded,
                                  context.l10n.recordHistoryTitle,
                                ),
                              ),
                            if (canWrite) ...[
                              // Referenced credentials cannot be deleted (no
                              // silent relink); AppController enforces the
                              // same rule.
                              appMenuItem(
                                context,
                                value: 'delete',
                                enabled: _usedBy(
                                  context,
                                  credential.id,
                                ).isEmpty,
                                child: AppMenuLabel(
                                  Icons.delete_outline,
                                  context.l10n.delete2,
                                  color: _usedBy(context, credential.id).isEmpty
                                      ? context.palette.red
                                      : null,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                ],
              ),
          ],
        ],
      ),
    );
  }
}

enum _KeychainKind { password, key, certificate }

_KeychainKind _keychainKindOf(CredentialRecord credential) =>
    credential.kind == AuthKind.password
    ? _KeychainKind.password
    : tryParseCertificate(credential.certificate) != null
    ? _KeychainKind.certificate
    : _KeychainKind.key;

/// Icon, colour and short name of a Keychain item's type.
(IconData, Color, String) _keychainKindLook(
  BuildContext context,
  _KeychainKind kind,
) => switch (kind) {
  _KeychainKind.password => (
    Icons.password_rounded,
    context.palette.hostBlue,
    context.l10n.password,
  ),
  _KeychainKind.key => (
    Icons.key_rounded,
    context.palette.teal,
    context.l10n.sshKey,
  ),
  _KeychainKind.certificate => (
    Icons.workspace_premium_outlined,
    context.palette.orange,
    context.l10n.keychainTypeCertificate,
  ),
};

/// Search beside the type filters; the filters move under the search on a
/// narrow page.
class _KeychainToolbar extends StatelessWidget {
  const _KeychainToolbar({required this.search, required this.filters});

  final Widget search;
  final List<Widget> filters;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final chips = Wrap(spacing: 6, runSpacing: 6, children: filters);
      if (box.maxWidth < 820) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [search, const SizedBox(height: 10), chips],
        );
      }
      return Row(
        children: [
          Expanded(child: search),
          const SizedBox(width: 12),
          chips,
        ],
      );
    },
  );
}

/// A type filter of the Keychain that also counts its items.
class _KeychainFilterChip extends StatelessWidget {
  const _KeychainFilterChip({
    required this.icon,
    required this.label,
    required this.count,
    required this.selected,
    required this.onTap,
    super.key,
  });

  final IconData icon;
  final String label;
  final int count;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final tone = selected ? palette.teal : palette.muted;
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: selected ? palette.teal.withValues(alpha: .18) : palette.fill,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 6, 8, 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 14, color: tone),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                      color: selected ? palette.text : palette.muted,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: selected
                        ? palette.teal.withValues(alpha: .2)
                        : palette.fill,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '$count',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: selected ? palette.teal : palette.muted,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The Keychain items as one filled block with soft separators.
class _KeychainList extends StatelessWidget {
  const _KeychainList({required this.rows});

  final List<Widget> rows;

  @override
  Widget build(BuildContext context) => Material(
    color: _blockFill(context),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(_blockRadius(context)),
    ),
    clipBehavior: Clip.antiAlias,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < rows.length; i++) ...[
          if (i > 0) const Divider(height: 1, thickness: 1),
          rows[i],
        ],
      ],
    ),
  );
}

/// One Keychain item: type badge, name, sign-in details and where it is
/// used. On a wide page the usage gets a column of its own.
class _CloudKeychainRow extends StatelessWidget {
  const _CloudKeychainRow({
    required this.credential,
    required this.kind,
    required this.usedBy,
    required this.usageCount,
    required this.onTap,
    required this.menu,
  });

  final CredentialRecord credential;
  final _KeychainKind kind;
  final List<String> usedBy;
  final String? usageCount;
  final VoidCallback onTap;
  final Widget menu;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final (icon, tone, typeLabel) = _keychainKindLook(context, kind);
    final storedHint = switch (kind) {
      _KeychainKind.password => context.l10n.credentialPasswordStoredEncrypted,
      _KeychainKind.key => context.l10n.credentialPrivateKeyStoredEncrypted,
      _KeychainKind.certificate => context.l10n.r7NavKindKeyWithCertificate,
    };
    return InkWell(
      onTap: onTap,
      child: LayoutBuilder(
        builder: (context, box) {
          final wide = box.maxWidth >= 720;
          final badge = Tooltip(
            message: storedHint,
            child: Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: tone.withValues(alpha: .14),
                // 12px in from the list's corner.
                borderRadius: BorderRadius.circular(
                  concentricRadius(
                    _blockRadius(context),
                    12,
                    floor: AppDensity.of(context).radiusSm,
                  ),
                ),
              ),
              child: Icon(icon, size: 19, color: tone),
            ),
          );
          // A phone with large text: the details take the row's full width
          // under the badge instead of a narrow column beside it.
          final textScale = MediaQuery.textScalerOf(context).scale(10) / 10;
          final compact = box.maxWidth < 280 * textScale;
          final title = Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                credential.name,
                maxLines: compact ? 2 : 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: palette.text,
                ),
              ),
              _KeychainTypePill(label: typeLabel, tone: tone),
            ],
          );
          final details = _CloudKeychainDetails(
            credential: credential,
            usedBy: usedBy,
            showUsage: !wide,
          );
          if (compact) {
            return Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 4, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      badge,
                      const SizedBox(width: 10),
                      Expanded(child: title),
                      SizedBox(
                        width: 40,
                        height: 38,
                        child: Center(child: menu),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: details,
                  ),
                ],
              ),
            );
          }
          final info = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [title, const SizedBox(height: 5), details],
          );
          return Padding(
            padding: EdgeInsets.fromLTRB(wide ? 16 : 12, 12, 4, 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                badge,
                SizedBox(width: wide ? 14 : 12),
                Expanded(flex: 5, child: info),
                if (wide) ...[
                  const SizedBox(width: 16),
                  Expanded(
                    flex: 3,
                    child: _KeychainUsage(
                      usedBy: usedBy,
                      usageCount: usageCount,
                    ),
                  ),
                ],
                const SizedBox(width: 4),
                SizedBox(width: 40, height: 38, child: Center(child: menu)),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _KeychainTypePill extends StatelessWidget {
  const _KeychainTypePill({required this.label, required this.tone});

  final String label;
  final Color tone;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
    decoration: BoxDecoration(
      color: tone.withValues(alpha: .12),
      borderRadius: BorderRadius.circular(AppDensity.of(context).radiusSm),
    ),
    child: Text(
      label,
      style: TextStyle(
        fontSize: 11,
        height: 1.3,
        fontWeight: FontWeight.w600,
        color: tone,
      ),
    ),
  );
}

/// Wide-page usage column: how many hosts and groups sign in with the
/// item, then their names.
class _KeychainUsage extends StatelessWidget {
  const _KeychainUsage({required this.usedBy, required this.usageCount});

  final List<String> usedBy;
  final String? usageCount;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final used = usageCount != null;
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(
                  used ? Icons.link_rounded : Icons.link_off_rounded,
                  size: 15,
                  color: used ? palette.teal : palette.hint,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  usageCount ?? context.l10n.r7NavNotUsed,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: used ? FontWeight.w600 : FontWeight.w400,
                    color: used ? palette.text : palette.hint,
                  ),
                ),
              ),
            ],
          ),
          if (usedBy.isNotEmpty) ...[
            const SizedBox(height: 3),
            Padding(
              padding: const EdgeInsets.only(left: 21),
              child: Text(
                usedBy.join(', '),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.4,
                  color: palette.muted,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// User, key fingerprint, certificate facts and (unless the page shows it
/// in a column of its own) where a Keychain item is used.
class _CloudKeychainDetails extends StatelessWidget {
  const _CloudKeychainDetails({
    required this.credential,
    required this.usedBy,
    this.showUsage = true,
  });

  final CredentialRecord credential;
  final List<String> usedBy;
  final bool showUsage;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = context.palette;
    final cert = tryParseCertificate(credential.certificate);
    final muted = TextStyle(color: palette.muted, fontSize: 12, height: 1.4);
    final certValid = cert?.isValidAt(DateTime.now()) ?? true;
    Widget line(IconData icon, Widget text, {Color? iconColor}) => Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(icon, size: 13, color: iconColor ?? palette.hint),
        ),
        const SizedBox(width: 5),
        Flexible(child: text),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 12,
          runSpacing: 3,
          children: [
            if (credential.username.isNotEmpty)
              line(
                Icons.person_outline_rounded,
                Text(
                  credential.username,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: muted,
                ),
              ),
            if (credential.fingerprint != null)
              line(
                Icons.fingerprint_rounded,
                Text(
                  credential.fingerprint!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: muted.copyWith(
                    fontFamily: 'monospace',
                    fontSize: 11,
                    color: palette.hint,
                  ),
                ),
              ),
          ],
        ),
        if (cert != null) ...[
          const SizedBox(height: 4),
          line(
            certValid ? Icons.verified_outlined : Icons.error_outline_rounded,
            iconColor: certValid ? palette.hint : palette.orange,
            Text(
              [
                if (cert.keyId.isNotEmpty) 'ID ${cert.keyId}',
                cert.principals.isEmpty
                    ? l10n.r7NavCertAnyPrincipal
                    : l10n.r7NavCertPrincipals(cert.principals.join(', ')),
                certificateValidityLabel(l10n, cert),
              ].join(' · '),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: muted.copyWith(
                color: certValid ? palette.muted : palette.orange,
              ),
            ),
          ),
        ],
        if (showUsage) ...[
          const SizedBox(height: 4),
          line(
            usedBy.isEmpty ? Icons.link_off_rounded : Icons.link_rounded,
            iconColor: usedBy.isEmpty ? palette.hint : palette.teal,
            Text(
              usedBy.isEmpty
                  ? l10n.r7NavNotUsed
                  : l10n.r7NavUsedBy(usedBy.length, usedBy.take(3).join(', ')),
              style: muted.copyWith(
                color: usedBy.isEmpty ? palette.hint : palette.muted,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ],
    );
  }
}

class _SnippetsPage extends StatelessWidget {
  const _SnippetsPage({required this.app});
  final AppController app;

  @override
  Widget build(BuildContext context) {
    final canWrite = app.activeVault?.canWrite == true;
    final batchTargetCount = _availableSnippetTargets(app).length;
    return SingleChildScrollView(
      padding: AppDensity.of(context).pagePadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PageHeader(
            title: context.l10n.r7NavSnippets,
            actions: [
              FilledButton.icon(
                onPressed: canWrite ? () => _editSnippet(context, app) : null,
                icon: const Icon(Icons.add),
                label: Text(context.l10n.newSnippet),
              ),
            ],
          ),
          const SizedBox(height: 18),
          if (app.activeVault != null && !canWrite) ...[
            PageNotice(
              icon: Icons.lock_outline_rounded,
              tone: context.palette.orange,
              message: context.l10n.snippetsReadOnlyNotice,
            ),
            const SizedBox(height: 14),
          ],
          if (app.snippets.isEmpty)
            _LibraryEmptyState(
              icon: Icons.code_rounded,
              title: context.l10n.noSnippetsYet2,
              action: FilledButton.icon(
                onPressed: canWrite ? () => _editSnippet(context, app) : null,
                icon: const Icon(Icons.add),
                label: Text(context.l10n.createSnippet),
              ),
            )
          else
            _LibraryCardGrid(
              itemCount: app.snippets.length,
              minCardWidth: 400,
              maxColumns: 3,
              compactBelow: 420,
              itemBuilder: (context, index, compact) => _SnippetCard(
                app: app,
                snippet: app.snippets[index],
                canWrite: canWrite,
                batchTargetCount: batchTargetCount,
                compact: compact,
              ),
            ),
        ],
      ),
    );
  }
}

enum _SnippetMenuAction { copy, history, edit, delete }

/// One snippet of the library: what it runs and in which shell, its tags,
/// and the actions that review, run, copy, edit or delete it.
class _SnippetCard extends StatelessWidget {
  const _SnippetCard({
    required this.app,
    required this.snippet,
    required this.canWrite,
    required this.batchTargetCount,
    required this.compact,
  });

  final AppController app;
  final SnippetRecord snippet;
  final bool canWrite;

  /// Connected terminal tabs a structured command can be reviewed on at once.
  final int batchTargetCount;

  /// A narrow (phone) card: copy, edit and delete move into one menu and the
  /// run buttons take the full width.
  final bool compact;

  /// Script lines the preview shows; the rest is counted below it.
  static const _previewLines = 4;

  bool get _isScript => snippet.executionMode == SnippetExecutionMode.script;

  Future<void> _copy() => Clipboard.setData(ClipboardData(text: snippet.body));

  Future<void> _edit(BuildContext context) =>
      _editSnippet(context, app, snippet);

  Future<void> _history(BuildContext context) => showRecordHistoryDialog(
    context,
    app: app,
    recordId: snippet.id,
    recordName: snippet.title,
  );

  Future<void> _delete(BuildContext context) async {
    if (await _confirmDelete(context, snippet.title) == true) {
      await app.deleteSnippet(snippet);
    }
  }

  /// The command as the card shows it, and how many script lines it leaves
  /// out: the first lines of a script, or the structured program with its
  /// arguments, parameters as `{name}`.
  (InlineSpan, int) _preview(BuildContext context) {
    final palette = context.palette;
    if (_isScript) {
      final lines = snippet.body.trimRight().split('\n');
      final hidden = lines.length > _previewLines
          ? lines.length - _previewLines
          : 0;
      return (TextSpan(text: lines.take(_previewLines).join('\n')), hidden);
    }
    final spans = <InlineSpan>[
      TextSpan(
        text: snippet.program,
        style: const TextStyle(fontWeight: FontWeight.w700),
      ),
    ];
    for (final argument in snippet.arguments) {
      spans.add(const TextSpan(text: ' '));
      final name = argument.parameter;
      if (name == null) {
        spans.add(TextSpan(text: _snippetDisplayWord(argument.value ?? '')));
        continue;
      }
      final secret = snippet.parameters.any(
        (parameter) =>
            parameter.name == name &&
            parameter.type == SnippetParameterType.credentialSecret,
      );
      spans.add(
        TextSpan(
          text: '{$name}',
          style: TextStyle(
            color: secret ? palette.orange : palette.hostBlue,
            fontWeight: FontWeight.w600,
          ),
        ),
      );
    }
    return (TextSpan(children: spans), 0);
  }

  Widget _iconAction(
    BuildContext context, {
    Key? key,
    required IconData icon,
    required String tooltip,
    required VoidCallback? onPressed,
  }) => IconButton(
    key: key,
    tooltip: tooltip,
    onPressed: onPressed,
    visualDensity: VisualDensity.compact,
    color: context.palette.muted,
    icon: Icon(icon, size: 18),
  );

  Widget _menu(BuildContext context) {
    final l10n = context.l10n;
    return PopupMenuButton<_SnippetMenuAction>(
      popUpAnimationStyle: AppMotion.menuStyle(context),
      tooltip: l10n.snippetsMoreActions,
      icon: Icon(appMoreIcon(context)),
      iconColor: context.palette.muted,
      onSelected: (action) => switch (action) {
        _SnippetMenuAction.copy => _copy(),
        _SnippetMenuAction.history => _history(context),
        _SnippetMenuAction.edit => _edit(context),
        _SnippetMenuAction.delete => _delete(context),
      },
      itemBuilder: (menuContext) => [
        if (_isScript)
          appMenuItem(
            menuContext,
            value: _SnippetMenuAction.copy,
            child: AppMenuLabel(Icons.copy_rounded, l10n.copy),
          ),
        if (app.recordHistorySupported)
          appMenuItem(
            menuContext,
            key: ValueKey('snippet_history_${snippet.id}'),
            value: _SnippetMenuAction.history,
            child: AppMenuLabel(Icons.history_rounded, l10n.recordHistoryTitle),
          ),
        appMenuItem(
          menuContext,
          value: _SnippetMenuAction.edit,
          enabled: canWrite,
          child: AppMenuLabel(Icons.edit_outlined, l10n.edit2),
        ),
        appMenuItem(
          menuContext,
          value: _SnippetMenuAction.delete,
          enabled: canWrite,
          child: AppMenuLabel(
            Icons.delete_outline,
            l10n.delete2,
            color: canWrite ? context.palette.red : null,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final l10n = context.l10n;
    final density = AppDensity.of(context);
    final structured = !_isScript;
    final tone = structured ? palette.hostBlue : palette.teal;
    final (preview, hiddenLines) = _preview(context);

    final title = Text(
      snippet.title,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 14,
        height: 1.3,
        fontWeight: FontWeight.w600,
        color: palette.text,
      ),
    );
    final chips = Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        _LibraryChip(label: snippet.shell, tone: tone, monospace: true),
        _LibraryChip(
          label: structured
              ? l10n.snippetsKindStructured
              : l10n.snippetsKindScript,
        ),
        if (structured && snippet.parameters.isNotEmpty)
          _LibraryChip(
            icon: Icons.tune_rounded,
            label: l10n.snippetsParameterCount(snippet.parameters.length),
          ),
        for (final tag in snippet.tags) _LibraryChip(label: '#$tag'),
      ],
    );
    // On a narrow card the chips take the card's full width under the title
    // instead of a column beside the icon.
    final header = Row(
      crossAxisAlignment: compact
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.start,
      children: [
        Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: tone.withValues(alpha: .13),
            // 14px in from the card's corner.
            borderRadius: BorderRadius.circular(
              concentricRadius(
                _blockRadius(context),
                14,
                floor: density.radiusSm,
              ),
            ),
          ),
          child: Icon(
            structured ? Icons.data_object_rounded : Icons.code_rounded,
            size: 19,
            color: tone,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: compact
              ? title
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [title, const SizedBox(height: 6), chips],
                ),
        ),
        const SizedBox(width: 4),
        if (compact)
          _menu(context)
        else ...[
          if (_isScript)
            _iconAction(
              context,
              icon: Icons.copy_rounded,
              tooltip: l10n.copy,
              onPressed: _copy,
            ),
          if (app.recordHistorySupported)
            _iconAction(
              context,
              key: ValueKey('snippet_history_${snippet.id}'),
              icon: Icons.history_rounded,
              tooltip: l10n.recordHistoryTitle,
              onPressed: () => _history(context),
            ),
          _iconAction(
            context,
            icon: Icons.edit_outlined,
            tooltip: l10n.edit2,
            onPressed: canWrite ? () => _edit(context) : null,
          ),
          _iconAction(
            context,
            icon: Icons.delete_outline,
            tooltip: l10n.delete2,
            onPressed: canWrite ? () => _delete(context) : null,
          ),
        ],
      ],
    );

    final code = Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: palette.codeBackground,
        borderRadius: BorderRadius.circular(density.radiusMd),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SelectionArea(
            child: Text.rich(
              preview,
              maxLines: _previewLines,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: 12,
                height: 1.55,
                color: palette.codeText,
              ),
            ),
          ),
          if (hiddenLines > 0) ...[
            const SizedBox(height: 4),
            Text(
              l10n.snippetsMoreLines(hiddenLines),
              style: TextStyle(fontSize: 11, color: palette.hint),
            ),
          ],
        ],
      ),
    );

    final runButtons = <Widget>[
      if (snippet.executionMode == SnippetExecutionMode.bashCommand &&
          batchTargetCount > 1)
        OutlinedButton.icon(
          key: ValueKey('snippet-batch-run-${snippet.id}'),
          onPressed: () => _runSnippetBatch(context, app, snippet),
          icon: const Icon(Icons.dns_outlined, size: 16),
          label: Text(l10n.reviewOnCountConnectedHosts(batchTargetCount)),
        ),
      FilledButton.tonalIcon(
        onPressed: () => _runSnippet(context, app, snippet),
        icon: const Icon(Icons.play_arrow_rounded, size: 18),
        label: Text(l10n.reviewAndRun),
      ),
    ];
    final footer = compact
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < runButtons.length; i++) ...[
                if (i > 0) const SizedBox(height: 8),
                runButtons[i],
              ],
            ],
          )
        : Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 8,
            children: runButtons,
          );

    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: l10n.snippetTitle3(snippet.title),
      child: Material(
        color: _blockFill(context),
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(_blockRadius(context)),
        ),
        child: Padding(
          padding: EdgeInsets.fromLTRB(16, 14, compact ? 8 : 10, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            // In a grid row the card is as tall as its tallest neighbour;
            // the run buttons stay at the bottom so the rows line up.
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
                      padding: const EdgeInsets.only(right: 8),
                      child: chips,
                    ),
                  ],
                  const SizedBox(height: 12),
                  Padding(
                    padding: EdgeInsets.only(right: compact ? 8 : 6),
                    child: code,
                  ),
                ],
              ),
              Padding(
                padding: EdgeInsets.only(top: 14, right: compact ? 8 : 6),
                child: footer,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Shows a literal argument the way it would be typed in a shell, quoted
/// when it has spaces or shell characters. Display only: the command that
/// runs is built and reviewed in the run dialog.
String _snippetDisplayWord(String value) {
  if (value.isNotEmpty &&
      !RegExp(r'''[\s'"\\$`!*?&|;<>(){}\[\]#~]''').hasMatch(value)) {
    return value;
  }
  return "'${value.replaceAll("'", r"'\''")}'";
}

/// Lays the cards of a library page (snippets, saved workspaces) out in
/// equal columns: as many as fit [minCardWidth] (scaled with the text size),
/// at most [maxColumns]. The cards of a row are as tall as the tallest one,
/// so their actions line up.
class _LibraryCardGrid extends StatelessWidget {
  const _LibraryCardGrid({
    required this.itemCount,
    required this.minCardWidth,
    required this.maxColumns,
    required this.compactBelow,
    required this.itemBuilder,
  });

  final int itemCount;
  final double minCardWidth;
  final int maxColumns;

  /// Cards narrower than this (scaled with the text size) use their compact
  /// layout.
  final double compactBelow;
  final Widget Function(BuildContext context, int index, bool compact)
  itemBuilder;

  @override
  Widget build(BuildContext context) {
    final textScale = (MediaQuery.textScalerOf(context).scale(14) / 14).clamp(
      1.0,
      2.0,
    );
    return LayoutBuilder(
      builder: (context, box) {
        const gap = 12.0;
        final columns =
            ((box.maxWidth + gap) / (minCardWidth * textScale + gap))
                .floor()
                .clamp(1, maxColumns);
        final cardWidth = (box.maxWidth - gap * (columns - 1)) / columns;
        final compact = cardWidth < compactBelow * textScale;
        final rows = <Widget>[];
        for (var start = 0; start < itemCount; start += columns) {
          if (start > 0) rows.add(const SizedBox(height: gap));
          if (columns == 1) {
            rows.add(itemBuilder(context, start, compact));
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
                      child: start + i < itemCount
                          ? itemBuilder(context, start + i, compact)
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
}

/// A small label on a library card: a property (shell, layout, a count), a
/// tag, or, with [tone], a state such as the active pane or missing Hosts.
class _LibraryChip extends StatelessWidget {
  const _LibraryChip({
    required this.label,
    this.icon,
    this.tone,
    this.monospace = false,
    super.key,
  });

  final String label;
  final IconData? icon;
  final Color? tone;
  final bool monospace;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final tone = this.tone;
    final color = tone ?? palette.muted;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: tone == null ? palette.fill : tone.withValues(alpha: .14),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: color),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                height: 1.3,
                fontWeight: tone == null ? FontWeight.w500 : FontWeight.w600,
                fontFamily: monospace ? 'monospace' : null,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The "nothing here yet" panel of the library pages (snippets, saved
/// workspaces): what is missing and how to add it.
class _LibraryEmptyState extends StatelessWidget {
  const _LibraryEmptyState({
    required this.icon,
    required this.title,
    this.body,
    this.action,
  });

  final IconData icon;
  final String title;
  final String? body;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 36),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              color: palette.teal.withValues(alpha: .14),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, size: 24, color: palette.teal),
          ),
          const SizedBox(height: 14),
          Text(
            title,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: palette.text,
            ),
          ),
          if (body != null) ...[
            const SizedBox(height: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Text(
                body!,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.55,
                  color: palette.muted,
                ),
              ),
            ),
          ],
          if (action != null) ...[const SizedBox(height: 18), action!],
        ],
      ),
    );
    return Material(
      color: _blockFill(context),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(_blockRadius(context)),
      ),
      child: Center(child: content),
    );
  }
}

class _SavedWorkspacesPage extends StatelessWidget {
  const _SavedWorkspacesPage({required this.app});
  final AppController app;

  @override
  Widget build(BuildContext context) {
    final canWrite = app.activeVault?.canWrite == true;
    final canSaveCurrent = app.terminalTabs.isNotEmpty;
    final canCreateSplit = canWrite && app.hosts.length >= 2;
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
                    ? () => _createSplitWorkspace(context, app)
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
            _LibraryEmptyState(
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
            _LibraryCardGrid(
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
        _LibraryChip(
          icon: isSplit ? Icons.space_dashboard_outlined : Icons.tab_outlined,
          label: isSplit
              ? l10n.splitFirstpercentSecondpercent(firstPercent, secondPercent)
              : l10n.countTabs(workspace.panes.length),
        ),
        if (isSplit)
          _LibraryChip(
            label: workspace.splitAxis == WorkspaceSplitAxis.horizontal
                ? l10n.sideBySide
                : l10n.stacked,
          ),
        if (isSplit)
          _LibraryChip(
            label: l10n.activePaneValuevalue(workspace.activeIndex + 1),
            tone: palette.teal,
          ),
        if (missingCount > 0)
          _LibraryChip(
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
            _LibraryChip(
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

    final cardFill = _blockFill(context);
    return Material(
      key: ValueKey('saved-workspace-${workspace.id}'),
      color: missingCount > 0
          ? palette.tinted(palette.orange, base: cardFill)
          : cardFill,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(_blockRadius(context)),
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
      _blockRadius(context),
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
              SizedBox(width: horizontal ? gap : 0, height: horizontal ? 0 : gap,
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
      currentL10n.splitValuevalueAxisFirstpercentValuevalue2(descriptions.length + 1, axis, firstPercent, 100 - firstPercent,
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
        ? _LibraryChip(label: l10n.activePane2, tone: palette.teal)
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

Future<void> _createSplitWorkspace(
  BuildContext context,
  AppController app,
) async {
  final vaultId = app.activeVault?.id;
  if (vaultId == null ||
      app.activeVault?.canWrite != true ||
      app.hosts.length < 2) {
    return;
  }
  final draft = await showAppDialog<_SplitWorkspaceDraft>(
    context: context,
    builder: (_) => _CreateSplitWorkspaceDialog(
      hosts: List<HostRecord>.unmodifiable(app.hosts),
    ),
  );
  if (draft == null || !context.mounted) return;
  if (app.activeVault?.id != vaultId ||
      app.activeVault?.canWrite != true ||
      _workspaceDraftHostIds(draft.layoutTree)
          .any((id) => !app.hosts.any((host) => host.id == id))) {
    _snack(
      context,
      context.l10n.theVaultOrOneOfThe,
      error: true);
    return;
  }
  try {
    await app.saveWorkspaceLayout(
      name: draft.name,
      layoutTree: _workspaceDraftToLayoutNode(draft.layoutTree),
      activePaneId: draft.activePaneId,
    );
    if (context.mounted) {
      _snack(context, context.l10n.splitWorkspaceSavedEncryptedToThis);
    }
  } catch (error) {
    if (context.mounted) _snack(context, app.friendlyError(error), error: true);
  }
}

class _SplitWorkspaceDraft {
  const _SplitWorkspaceDraft({
    required this.name,
    required this.layoutTree,
    required this.activePaneId,
  });

  final String name;
  final _WorkspaceDraftNode layoutTree;
  final String activePaneId;
}

sealed class _WorkspaceDraftNode {
  const _WorkspaceDraftNode();
}

class _WorkspaceDraftTerminal extends _WorkspaceDraftNode {
  const _WorkspaceDraftTerminal({required this.paneId, required this.hostId});

  final String paneId;
  final String hostId;
}

class _WorkspaceDraftSplit extends _WorkspaceDraftNode {
  const _WorkspaceDraftSplit({
    required this.id,
    required this.axis,
    required this.ratioBasisPoints,
    required this.first,
    required this.second,
  });

  final String id;
  final WorkspaceSplitAxis axis;
  final int ratioBasisPoints;
  final _WorkspaceDraftNode first;
  final _WorkspaceDraftNode second;

  _WorkspaceDraftSplit copyWith({
    WorkspaceSplitAxis? axis,
    int? ratioBasisPoints,
    _WorkspaceDraftNode? first,
    _WorkspaceDraftNode? second,
  }) => _WorkspaceDraftSplit(
    id: id,
    axis: axis ?? this.axis,
    ratioBasisPoints: ratioBasisPoints ?? this.ratioBasisPoints,
    first: first ?? this.first,
    second: second ?? this.second,
  );
}

List<_WorkspaceDraftTerminal> _workspaceDraftTerminals(
  _WorkspaceDraftNode node,
) => switch (node) {
  _WorkspaceDraftTerminal() => [node],
  _WorkspaceDraftSplit() => [
    ..._workspaceDraftTerminals(node.first),
    ..._workspaceDraftTerminals(node.second),
  ],
};

List<_WorkspaceDraftSplit> _workspaceDraftSplits(_WorkspaceDraftNode node) =>
    switch (node) {
      _WorkspaceDraftTerminal() => const [],
      _WorkspaceDraftSplit() => [
        node,
        ..._workspaceDraftSplits(node.first),
        ..._workspaceDraftSplits(node.second),
      ],
    };

List<String> _workspaceDraftHostIds(_WorkspaceDraftNode node) =>
    _workspaceDraftTerminals(node).map((pane) => pane.hostId).toList();

WorkspaceLayoutNode _workspaceDraftToLayoutNode(_WorkspaceDraftNode node) =>
    switch (node) {
      _WorkspaceDraftTerminal() => WorkspaceTerminalNode(
        paneId: node.paneId,
        hostId: node.hostId,
      ),
      _WorkspaceDraftSplit() => WorkspaceSplitNode(
        axis: node.axis,
        splitRatioBasisPoints: node.ratioBasisPoints,
        first: _workspaceDraftToLayoutNode(node.first),
        second: _workspaceDraftToLayoutNode(node.second),
      ),
    };

_WorkspaceDraftNode _replaceWorkspaceDraftLeaf(
  _WorkspaceDraftNode node,
  String paneId,
  _WorkspaceDraftNode Function(_WorkspaceDraftTerminal leaf) replace,
) {
  if (node is _WorkspaceDraftTerminal) {
    return node.paneId == paneId ? replace(node) : node;
  }
  final split = node as _WorkspaceDraftSplit;
  final first = _replaceWorkspaceDraftLeaf(split.first, paneId, replace);
  if (!identical(first, split.first)) return split.copyWith(first: first);
  final second = _replaceWorkspaceDraftLeaf(split.second, paneId, replace);
  if (!identical(second, split.second)) return split.copyWith(second: second);
  return split;
}

_WorkspaceDraftNode? _removeWorkspaceDraftLeaf(
  _WorkspaceDraftNode node,
  String paneId,
) {
  if (node is _WorkspaceDraftTerminal) {
    return node.paneId == paneId ? null : node;
  }
  final split = node as _WorkspaceDraftSplit;
  if (split.first case final _WorkspaceDraftTerminal first
      when first.paneId == paneId) {
    return split.second;
  }
  if (split.second case final _WorkspaceDraftTerminal second
      when second.paneId == paneId) {
    return split.first;
  }
  final first = _removeWorkspaceDraftLeaf(split.first, paneId);
  final second = _removeWorkspaceDraftLeaf(split.second, paneId);
  if (first == null) return second;
  if (second == null) return first;
  return split.copyWith(first: first, second: second);
}

_WorkspaceDraftNode _updateWorkspaceDraftSplit(
  _WorkspaceDraftNode node,
  String splitId,
  _WorkspaceDraftSplit Function(_WorkspaceDraftSplit split) update,
) {
  if (node is _WorkspaceDraftTerminal) return node;
  final split = node as _WorkspaceDraftSplit;
  if (split.id == splitId) return update(split);
  return split.copyWith(
    first: _updateWorkspaceDraftSplit(split.first, splitId, update),
    second: _updateWorkspaceDraftSplit(split.second, splitId, update),
  );
}

class _CreateSplitWorkspaceDialog extends StatefulWidget {
  const _CreateSplitWorkspaceDialog({required this.hosts});

  final List<HostRecord> hosts;

  @override
  State<_CreateSplitWorkspaceDialog> createState() =>
      _CreateSplitWorkspaceDialogState();
}

class _CreateSplitWorkspaceDialogState
    extends State<_CreateSplitWorkspaceDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameController;
  late _WorkspaceDraftNode _layoutTree;
  late String _selectedPaneId;
  late String _activePaneId;
  WorkspaceSplitAxis _newSplitAxis = WorkspaceSplitAxis.horizontal;
  int _newSplitPercent = 50;

  HostRecord? _selectedHost(String? id) =>
      widget.hosts.where((host) => host.id == id).firstOrNull;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController();
    final first = _WorkspaceDraftTerminal(
      paneId: _uuid.v4(),
      hostId: widget.hosts.first.id,
    );
    final second = _WorkspaceDraftTerminal(
      paneId: _uuid.v4(),
      hostId: widget.hosts[1].id,
    );
    final root = _WorkspaceDraftSplit(
      id: _uuid.v4(),
      axis: WorkspaceSplitAxis.horizontal,
      ratioBasisPoints: 5000,
      first: first,
      second: second,
    );
    _layoutTree = root;
    _selectedPaneId = first.paneId;
    _activePaneId = first.paneId;
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  void _addPane() {
    final leaves = _workspaceDraftTerminals(_layoutTree);
    if (leaves.length >= maxWorkspacePanes) return;
    final selected = leaves
        .where((leaf) => leaf.paneId == _selectedPaneId)
        .firstOrNull;
    if (selected == null) return;
    final availableHosts = widget.hosts;
    if (availableHosts.isEmpty) return;
    final selectedHostIndex = availableHosts.indexWhere(
      (host) => host.id == selected.hostId,
    );
    final nextHost =
        availableHosts[(selectedHostIndex + 1) % availableHosts.length];
    final added = _WorkspaceDraftTerminal(
      paneId: _uuid.v4(),
      hostId: nextHost.id,
    );
    final split = _WorkspaceDraftSplit(
      id: _uuid.v4(),
      axis: _newSplitAxis,
      ratioBasisPoints: _newSplitPercent * 100,
      first: selected,
      second: added,
    );
    final replaced = _replaceWorkspaceDraftLeaf(
      _layoutTree,
      selected.paneId,
      (_) => split,
    );
    setState(() {
      _layoutTree = replaced;
      _selectedPaneId = added.paneId;
    });
  }

  void _removePane(String paneId) {
    final leaves = _workspaceDraftTerminals(_layoutTree);
    if (leaves.length <= 2) return;
    final updated = _removeWorkspaceDraftLeaf(_layoutTree, paneId);
    if (updated == null) return;
    final remaining = _workspaceDraftTerminals(updated);
    setState(() {
      _layoutTree = updated;
      if (paneId == _selectedPaneId) _selectedPaneId = remaining.first.paneId;
      if (paneId == _activePaneId) _activePaneId = remaining.first.paneId;
    });
  }

  void _changePaneHost(String paneId, String? hostId) {
    if (hostId == null) return;
    final updated = _replaceWorkspaceDraftLeaf(
      _layoutTree,
      paneId,
      (leaf) => _WorkspaceDraftTerminal(paneId: leaf.paneId, hostId: hostId),
    );
    setState(() => _layoutTree = updated);
  }

  void _changeSplitAxis(String splitId, WorkspaceSplitAxis? axis) {
    if (axis == null) return;
    setState(() {
      _layoutTree = _updateWorkspaceDraftSplit(
        _layoutTree,
        splitId,
        (split) => split.copyWith(axis: axis),
      );
    });
  }

  void _changeSplitRatio(String splitId, String? value) {
    final percent = int.tryParse(value?.trim() ?? '');
    if (percent == null || percent < 25 || percent > 75) return;
    setState(() {
      _layoutTree = _updateWorkspaceDraftSplit(
        _layoutTree,
        splitId,
        (split) => split.copyWith(ratioBasisPoints: percent * 100),
      );
    });
  }

  void _submit() {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final leaves = _workspaceDraftTerminals(_layoutTree);
    if (leaves.length < 2 ||
        leaves.length > maxWorkspacePanes ||
        !leaves.any((leaf) => leaf.paneId == _activePaneId)) {
      return;
    }
    Navigator.of(context).pop(
      _SplitWorkspaceDraft(
        name: _nameController.text.trim(),
        layoutTree: _layoutTree,
        activePaneId: _activePaneId,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final leaves = _workspaceDraftTerminals(_layoutTree);
    final splits = _workspaceDraftSplits(_layoutTree);
    final canAddPane = leaves.length < maxWorkspacePanes;
    final previewNode = _layoutTree;
    // A phone stacks each pane's and divider's controls.
    final narrow = MediaQuery.sizeOf(context).width < 520;
    return AlertDialog(
      title: Text(context.l10n.createSplitWorkspace),
      content: SizedBox(
        width: appDialogWidth(context, 690),
        child: Form(
          key: _formKey,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.72,
            ),
            child: SingleChildScrollView(
              // Room for the first field's floating label.
              padding: const EdgeInsets.only(top: 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextFormField(
                    key: const ValueKey('workspace-split-name'),
                    controller: _nameController,
                    autofocus: true,
                    maxLength: 256,
                    textCapitalization: TextCapitalization.none,
                    decoration: InputDecoration(
                      labelText: context.l10n.workspaceName,
                    ),
                    validator: (value) => value == null || value.trim().isEmpty
                        ? context.l10n.enterAWorkspaceName
                        : null,
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      context.l10n.terminalPanesCountMaxworkspacepanes(leaves.length, maxWorkspacePanes,
                      ),
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(height: 5),
                  for (final (index, pane) in leaves.indexed) ...[
                    Container(
                      key: ValueKey('workspace-split-pane-${pane.paneId}'),
                      margin: const EdgeInsets.only(bottom: 5),
                      padding: const EdgeInsets.fromLTRB(8, 3, 5, 3),
                      decoration: BoxDecoration(
                        color: _selectedPaneId == pane.paneId
                            ? context.palette.tinted(
                                context.palette.teal,
                                base: _blockFill(context),
                                strength: .18,
                              )
                            : _blockFill(context),
                        borderRadius: BorderRadius.circular(
                          AppDensity.of(context).radiusMd,
                        ),
                      ),
                      child: Builder(
                        builder: (context) {
                          final target = Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                TextButton.icon(
                                  key: ValueKey(
                                    'workspace-split-target-pane-$index',
                                  ),
                                  onPressed: () => setState(
                                    () => _selectedPaneId = pane.paneId,
                                  ),
                                  style: TextButton.styleFrom(
                                    padding: EdgeInsets.zero,
                                    minimumSize: const Size(0, 30),
                                    alignment: Alignment.centerLeft,
                                  ),
                                  icon: Icon(
                                    _selectedPaneId == pane.paneId
                                        ? Icons.radio_button_checked
                                        : Icons.radio_button_unchecked,
                                    size: 15,
                                  ),
                                  label: Text(context.l10n.paneValuevalue(index + 1),
                                  ),
                                ),
                                if (_activePaneId == pane.paneId)
                                  Text(
                                    context.l10n.activePane,
                                    style: TextStyle(
                                      fontSize: 9,
                                      color: context.palette.teal,
                                    ),
                                  ),
                              ],
                            );
                          final picker = KeyedSubtree(
                              key: ValueKey(
                                'workspace-split-host-${pane.paneId}',
                              ),
                              child: DropdownButtonFormField<String>(
                                borderRadius: dropdownRadius(context),
                                key: ValueKey(
                                  index == 0
                                      ? 'workspace-split-first-host'
                                      : index == 1
                                      ? 'workspace-split-second-host'
                                      : 'workspace-tree-host-field-$index',
                                ),
                                initialValue: pane.hostId,
                                isExpanded: true,
                                decoration: InputDecoration(
                                  labelText: context.l10n.hostPaneValuevalue(index + 1,
                                  ),
                                ),
                                items: widget.hosts
                                    .map(
                                      (host) => DropdownMenuItem(
                                        value: host.id,
                                        child: Text(
                                          '${host.name} · ${host.endpoint}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    )
                                    .toList(growable: false),
                                onChanged: (value) =>
                                    _changePaneHost(pane.paneId, value),
                                validator: (value) => value == null
                                    ? context.l10n.chooseAHostForPaneValuevalue(index + 1,
                                      )
                                    : null,
                              ),
                            );
                          final remove = IconButton(
                            key: ValueKey('workspace-tree-remove-pane-$index'),
                            tooltip: leaves.length <= 2
                                ? context.l10n.aSplitWorkspaceNeedsAtLeast
                                : context.l10n.removePaneValuevalue(index + 1),
                            onPressed: leaves.length <= 2
                                ? null
                                : () => _removePane(pane.paneId),
                            icon: const Icon(Icons.close_rounded, size: 18),
                          );
                          if (narrow) {
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Row(
                                  children: [
                                    Expanded(child: target),
                                    remove,
                                  ],
                                ),
                                const SizedBox(height: 6),
                                picker,
                                const SizedBox(height: 5),
                              ],
                            );
                          }
                          return Row(
                            children: [
                              SizedBox(width: 94, child: target),
                              const SizedBox(width: 7),
                              Expanded(child: picker),
                              const SizedBox(width: 5),
                              remove,
                            ],
                          );
                        },
                      ),
                    ),
                  ],
                  const SizedBox(height: 5),
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          borderRadius: dropdownRadius(context),
                          key: const ValueKey('workspace-split-active-pane'),
                          initialValue: _activePaneId,
                          isExpanded: true,
                          decoration: InputDecoration(
                            labelText: context.l10n.activePane,
                          ),
                          items: [
                            for (final (index, pane) in leaves.indexed)
                              DropdownMenuItem(
                                value: pane.paneId,
                                child: Text(
                                  context.l10n.paneValuevalueValuevalue2(index + 1, _selectedHost(pane.hostId)?.name ?? context.l10n.missingHost,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                          ],
                          onChanged: (value) {
                            if (value != null) {
                              setState(() => _activePaneId = value);
                            }
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 11),
                  for (final (index, split) in splits.indexed)
                    Container(
                      key: ValueKey('workspace-split-editor-${split.id}'),
                      padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
                      margin: const EdgeInsets.only(top: 5),
                      decoration: BoxDecoration(
                        color: _blockFill(context),
                        borderRadius: BorderRadius.circular(
                          AppDensity.of(context).radiusMd,
                        ),
                      ),
                      child: Builder(
                        builder: (context) {
                          final title = Text(
                              context.l10n.splitValuevalue(index + 1),
                              style: const TextStyle(fontSize: 11),
                            );
                          final axis = KeyedSubtree(
                              key: ValueKey(
                                'workspace-split-axis-editor-${split.id}',
                              ),
                              child:
                                  DropdownButtonFormField<WorkspaceSplitAxis>(
                                    borderRadius: dropdownRadius(context),
                                    key: ValueKey(
                                      index == 0
                                          ? 'workspace-split-axis'
                                          : 'workspace-split-axis-${split.id}',
                                    ),
                                    initialValue: split.axis,
                                    isExpanded: true,
                                    decoration: InputDecoration(
                                      labelText: context.l10n.direction,
                                    ),
                                    items: [
                                      DropdownMenuItem(
                                        value: WorkspaceSplitAxis.horizontal,
                                        child: Text(
                                          context.l10n.sideBySideLeftRight,
                                        ),
                                      ),
                                      DropdownMenuItem(
                                        value: WorkspaceSplitAxis.vertical,
                                        child: Text(context.l10n.stackedTopBottom,
                                        ),
                                      ),
                                    ],
                                    onChanged: (axis) =>
                                        _changeSplitAxis(split.id, axis),
                                  ),
                            );
                          final ratio = KeyedSubtree(
                              key: ValueKey(
                                'workspace-split-ratio-editor-${split.id}',
                              ),
                              child: TextFormField(
                                key: ValueKey(
                                  index == 0
                                      ? 'workspace-split-ratio'
                                      : 'workspace-split-ratio-${split.id}',
                                ),
                                initialValue:
                                    '${split.ratioBasisPoints ~/ 100}',
                                keyboardType: TextInputType.number,
                                inputFormatters: [
                                  FilteringTextInputFormatter.digitsOnly,
                                ],
                                decoration: InputDecoration(
                                  labelText: context.l10n.firstChild,
                                  helperText: '25–75%',
                                  suffixText: '%',
                                ),
                                onChanged: (value) =>
                                    _changeSplitRatio(split.id, value),
                                validator: (value) {
                                  final percent = int.tryParse(
                                    value?.trim() ?? '',
                                  );
                                  if (percent == null) {
                                    return context.l10n.enterAWholeNumberPercent;
                                  }
                                  if (percent < 25 || percent > 75) {
                                    return context.l10n.choose2575;
                                  }
                                  return null;
                                },
                              ),
                            );
                          if (narrow) {
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                title,
                                const SizedBox(height: 10),
                                axis,
                                const SizedBox(height: 10),
                                ratio,
                              ],
                            );
                          }
                          return Row(
                            children: [
                              SizedBox(width: 72, child: title),
                              Expanded(child: axis),
                              const SizedBox(width: 8),
                              SizedBox(width: 145, child: ratio),
                            ],
                          );
                        },
                      ),
                    ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 5,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      DropdownWell(
                        child: DropdownButton<WorkspaceSplitAxis>(
                          borderRadius: dropdownRadius(context),
                          key: const ValueKey('workspace-split-new-axis'),
                          isDense: true,
                          isExpanded: narrow,
                          value: _newSplitAxis,
                          onChanged: (axis) {
                            if (axis != null)
                              setState(() => _newSplitAxis = axis);
                          },
                          items: [
                            DropdownMenuItem(
                              value: WorkspaceSplitAxis.horizontal,
                              child: Text(context.l10n.newSplitSideBySide),
                            ),
                            DropdownMenuItem(
                              value: WorkspaceSplitAxis.vertical,
                              child: Text(context.l10n.newSplitStacked),
                            ),
                          ],
                        ),
                      ),
                      SizedBox(
                        width: 112,
                        child: TextFormField(
                          key: const ValueKey('workspace-split-new-ratio'),
                          initialValue: '50',
                          keyboardType: TextInputType.number,
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly,
                          ],
                          decoration: InputDecoration(
                            labelText: context.l10n.newFirstChild,
                            suffixText: '%',
                          ),
                          onChanged: (value) {
                            final percent = int.tryParse(value);
                            if (percent != null &&
                                percent >= 25 &&
                                percent <= 75) {
                              _newSplitPercent = percent;
                            }
                          },
                          validator: (value) {
                            final percent = int.tryParse(value?.trim() ?? '');
                            if (percent == null ||
                                percent < 25 ||
                                percent > 75) {
                              return context.l10n.choose2575;
                            }
                            return null;
                          },
                        ),
                      ),
                      OutlinedButton.icon(
                        key: const ValueKey('workspace-split-add-pane'),
                        onPressed: canAddPane ? _addPane : null,
                        icon: const Icon(Icons.call_split_rounded, size: 16),
                        label: Text(context.l10n.splitSelectedPane),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Icon(
                        Icons.visibility_outlined,
                        size: 16,
                        color: context.palette.muted,
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Text(
                          context.l10n.disconnectedRecursivePreview,
                          style: TextStyle(
                            fontSize: 11,
                            color: context.palette.muted,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 7),
                  SizedBox(
                    height: 230,
                    child: _WorkspaceDraftTreePreview(
                      key: const ValueKey('workspace-split-draft-preview'),
                      node: previewNode,
                      hosts: widget.hosts,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.l10n.cancel2),
        ),
        FilledButton.icon(
          key: const ValueKey('workspace-split-save'),
          onPressed: _submit,
          icon: const Icon(Icons.save_outlined),
          label: Text(context.l10n.saveSplitWorkspace),
        ),
      ],
    );
  }
}

class _SplitPreviewHostCard extends StatelessWidget {
  const _SplitPreviewHostCard({required this.title, required this.host});

  final String title;
  final HostRecord? host;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final decoration = BoxDecoration(
        color: _blockFill(context),
        borderRadius: BorderRadius.circular(
          math.min(
            _blockRadius(context),
            math.min(constraints.maxWidth, constraints.maxHeight) / 2,
          ),
        ),
      );
      // Too small for the labels (many panes): only the pane title, scaled
      // down to fit.
      if (constraints.maxWidth < 56 || constraints.maxHeight < 58) {
        return Container(
          decoration: decoration,
          alignment: Alignment.center,
          padding: EdgeInsets.all(
            math.min(4, math.min(constraints.maxWidth, constraints.maxHeight) / 6,
            ),
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              title,
              maxLines: 1,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: context.palette.teal,
              ),
            ),
          ),
        );
      }
      return _roomy(context, decoration);
    },
  );

  Widget _roomy(BuildContext context, BoxDecoration decoration) => Container(
    padding: const EdgeInsets.all(6),
    decoration: decoration,
    child: Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: context.palette.teal,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          host?.name ?? context.l10n.chooseAHost,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
        ),
        if (host != null)
          Text(
            host!.endpoint,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 10, color: context.palette.muted),
          ),
      ],
    ),
  );
}

class _WorkspaceDraftTreePreview extends StatelessWidget {
  const _WorkspaceDraftTreePreview({
    required this.node,
    required this.hosts,
    super.key,
  });

  final _WorkspaceDraftNode node;
  final List<HostRecord> hosts;

  @override
  Widget build(BuildContext context) {
    final leaves = _workspaceDraftTerminals(node);
    final rootSplit = node is _WorkspaceDraftSplit
        ? node as _WorkspaceDraftSplit
        : null;
    final singleSplit =
        rootSplit != null &&
        leaves.length == 2 &&
        rootSplit.first is _WorkspaceDraftTerminal &&
        rootSplit.second is _WorkspaceDraftTerminal;
    final rootRatio = rootSplit?.ratioBasisPoints ?? 5000;
    var splitIndex = 0;
    Widget buildNode(_WorkspaceDraftNode current) {
      if (current is _WorkspaceDraftTerminal) {
        final index = leaves.indexWhere(
          (leaf) => leaf.paneId == current.paneId,
        );
        final host = hosts
            .where((item) => item.id == current.hostId)
            .firstOrNull;
        final title = singleSplit
            ? context.l10n.paneValuevalueValuevalue22(index + 1, index == 0 ? rootRatio ~/ 100 : 100 - rootRatio ~/ 100,
              )
            : context.l10n.paneValuevalue(index + 1);
        return _SplitPreviewHostCard(title: title, host: host);
      }
      final split = current as _WorkspaceDraftSplit;
      final index = splitIndex++;
      return _SplitWorkspaceLayoutPreview(
        keyPrefix: index == 0
            ? 'workspace-split'
            : 'workspace-split-nested-$index',
        axis: split.axis,
        ratioBasisPoints: split.ratioBasisPoints,
        firstPane: buildNode(split.first),
        secondPane: buildNode(split.second),
      );
    }

    return buildNode(node);
  }
}

class _SplitWorkspaceLayoutPreview extends StatelessWidget {
  const _SplitWorkspaceLayoutPreview({
    this.keyPrefix = 'workspace-split',
    required this.axis,
    required this.ratioBasisPoints,
    required this.firstPane,
    required this.secondPane,
    super.key,
  });

  final String keyPrefix;
  final WorkspaceSplitAxis axis;
  final int ratioBasisPoints;
  final Widget firstPane;
  final Widget secondPane;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final horizontal = axis == WorkspaceSplitAxis.horizontal;
      final extent = horizontal ? constraints.maxWidth : constraints.maxHeight;
      // Deeply nested layouts (up to maxWorkspacePanes panes) leave a split
      // only a few pixels: the gap shrinks with it instead of overflowing.
      var gap = horizontal ? 7.0 : 6.0;
      if (extent.isFinite) gap = math.min(gap, extent / 8);
      final dock = TerminalToolsInset.of(context);
      final firstExtent = (extent - gap) * ratioBasisPoints / 10000;
      final toolsLeft = constraints.maxWidth - dock;
      return Flex(
        key: ValueKey('$keyPrefix-flex-${axis.name}'),
        direction: horizontal ? Axis.horizontal : Axis.vertical,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            flex: ratioBasisPoints,
            child: TerminalToolsInset(
              right: horizontal ? TerminalToolsInset.overlap(0, firstExtent, toolsLeft) : dock,
              child: firstPane,
            ),
          ),
          SizedBox(width: horizontal ? gap : 0, height: horizontal ? 0 : gap),
          Expanded(
            flex: 10000 - ratioBasisPoints,
            child: TerminalToolsInset(
              right: horizontal
                  ? TerminalToolsInset.overlap(firstExtent + gap, extent, toolsLeft,
                    )
                  : dock,
              child: secondPane,
            ),
          ),
        ],
      );
    },
  );
}

Future<void> _saveCurrentWorkspace(
  BuildContext context,
  AppController app,
) async {
  final name = await _workspaceNamePrompt(context, title: context.l10n.saveWorkspace,
  );
  if (name == null || !context.mounted) return;
  try {
    await app.saveCurrentWorkspace(name);
    if (context.mounted) {
      _snack(context, context.l10n.workspaceSavedEncryptedToThisVault);
    }
  } catch (error) {
    if (context.mounted) _snack(context, app.friendlyError(error), error: true);
  }
}

Future<void> _runWorkspaceAction(
  BuildContext context,
  AppController app,
  WorkspaceRecord workspace,
  String action,
) async {
  if (action == 'delete') {
    if (await _confirmDelete(context, workspace.name) != true ||
        !context.mounted) {
      return;
    }
    try {
      await app.deleteWorkspace(workspace.id);
    } catch (error) {
      if (context.mounted) {
        _snack(context, app.friendlyError(error), error: true);
      }
    }
    return;
  }
  final name = await _workspaceNamePrompt(
    context,
    title: action == 'rename' ? context.l10n.renameWorkspace : context.l10n.duplicateWorkspace,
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
    if (context.mounted) _snack(context, app.friendlyError(error), error: true);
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
              child: Text(
                context.l10n.chooseAHostFromTheActive),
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
    if (context.mounted) _snack(context, app.friendlyError(error), error: true);
  }
}

Future<String?> _workspaceNamePrompt(
  BuildContext context, {
  required String title,
  String initialValue = '',
}) => showAppDialog<String>(
  context: context,
  builder: (_) =>
      _WorkspaceNameDialog(title: title, initialValue: initialValue),
);

class _WorkspaceNameDialog extends StatefulWidget {
  const _WorkspaceNameDialog({required this.title, required this.initialValue});

  final String title;
  final String initialValue;

  @override
  State<_WorkspaceNameDialog> createState() => _WorkspaceNameDialogState();
}

class _WorkspaceNameDialogState extends State<_WorkspaceNameDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialValue);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit([String? value]) {
    final trimmed = (value ?? _controller.text).trim();
    if (trimmed.isNotEmpty) Navigator.pop(context, trimmed);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: TextField(
      key: const ValueKey('workspace-name-input'),
      controller: _controller,
      autofocus: true,
      maxLength: 256,
      textCapitalization: TextCapitalization.none,
      decoration: InputDecoration(labelText: context.l10n.workspaceName),
      onSubmitted: _submit,
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(context.l10n.cancel2),
      ),
      FilledButton(
        key: const ValueKey('workspace-name-save'),
        onPressed: _submit,
        child: Text(context.l10n.save),
      ),
    ],
  );
}

class _SnippetRunConfirmation {
  const _SnippetRunConfirmation({required this.values, required this.preview});

  final Map<String, String> values;
  final SnippetInvocationPreview preview;
}

class _SnippetBatchConfirmation {
  const _SnippetBatchConfirmation({
    required this.targets,
    required this.values,
    required this.preview,
  });

  final List<PreparedSnippetExecution> targets;
  final Map<String, String> values;
  final SnippetInvocationPreview preview;
}

List<TerminalTabSession> _availableSnippetTargets(AppController app) {
  final activeId = app.activeTerminalTabId;
  final tabs = app.terminalTabs
      .where(
        (tab) =>
            !tab.closed &&
            tab.state == 'connected' &&
            tab.connection != null &&
            tab.host != null &&
            app.hosts.any((host) => host.id == tab.host!.id),
      )
      .toList();
  tabs.sort((left, right) {
    if (left.id == activeId) return -1;
    if (right.id == activeId) return 1;
    return 0;
  });
  final seenHostIds = <String>{};
  return tabs
      .where((tab) => seenHostIds.add(tab.host!.id))
      .toList(growable: false);
}

Future<void> _runSnippetBatch(
  BuildContext context,
  AppController app,
  SnippetRecord snippet,
) async {
  if (snippet.executionMode != SnippetExecutionMode.bashCommand) return;
  final targets = _availableSnippetTargets(app);
  if (targets.length < 2) return;
  final initiallySelected = <String>{
    if (targets.any((tab) => tab.id == app.activeTerminalTabId))
      app.activeTerminalTabId!,
  };
  final selectedIds = await showAppDialog<Set<String>>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setDialogState) => AlertDialog(
        title: Text(context.l10n.chooseConnectedHosts),
        content: SizedBox(
          width: appDialogWidth(context, 520),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    context.l10n.onlyAlreadyConnectedSshSessionsAre),
                ),
                const SizedBox(height: 10),
                for (final tab in targets)
                  CheckboxListTile(
                    key: ValueKey('snippet-batch-target-${tab.host!.id}'),
                    value: initiallySelected.contains(tab.id),
                    controlAffinity: ListTileControlAffinity.leading,
                    title: Text(tab.host!.name),
                    subtitle: Text(tab.host!.endpoint),
                    onChanged: (selected) => setDialogState(() {
                      if (selected == true) {
                        initiallySelected.add(tab.id);
                      } else {
                        initiallySelected.remove(tab.id);
                      }
                    }),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(context.l10n.cancel2),
          ),
          FilledButton(
            key: const ValueKey('snippet-batch-choose-targets'),
            onPressed: initiallySelected.length < 2
                ? null
                : () => Navigator.pop(
                    dialogContext,
                    Set<String>.unmodifiable(initiallySelected),
                  ),
            child: Text(context.l10n.reviewCountHosts(initiallySelected.length),
            ),
          ),
        ],
      ),
    ),
  );
  if (selectedIds == null || !context.mounted) return;
  final selectedTabs = targets
      .where((tab) => selectedIds.contains(tab.id))
      .toList(growable: false);
  if (selectedTabs.length < 2) return;

  final preparedTargets = <PreparedSnippetExecution>[];
  try {
    for (final tab in selectedTabs) {
      preparedTargets.add(
        app.prepareSnippetExecution(snippet, terminalTabId: tab.id),
      );
    }
  } catch (error) {
    for (final prepared in preparedTargets) {
      prepared.discard();
    }
    if (context.mounted) {
      _snack(context, app.friendlyError(error), error: true);
    }
    return;
  }

  final controllers = <String, TextEditingController>{
    for (final parameter in snippet.parameters)
      if (parameter.type == SnippetParameterType.text)
        parameter.name: TextEditingController(
          text: parameter.defaultValue ?? '',
        ),
  };
  _SnippetBatchConfirmation? confirmation;
  Future<void>? dialogTransitionFinished;
  try {
    confirmation = await showAppDialog<_SnippetBatchConfirmation>(
      context: context,
      builder: (dialogContext) {
        dialogTransitionFinished ??= ModalRoute.of(dialogContext)?.completed
            .then<void>((_) {});
        return StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            final values = {
              for (final entry in controllers.entries)
                entry.key: entry.value.text,
            };
            SnippetInvocationPreview? preview;
            String? previewError;
            try {
              preview = app.previewSnippetExecution(snippet, values: values);
            } on FormatException catch (error) {
              previewError = error.message.toString();
            }
            final previewText = formatSnippetPreviewText(
              preview?.command ??
                  previewError ??
                  context.l10n.enterRequiredValuesToPreview,
            );
            final hasCredentials = snippet.parameters.any(
              (item) => item.type == SnippetParameterType.credentialSecret,
            );
            final executionBlockedMessage = preview?.blockedReason;
            return AlertDialog(
              title: Text(context.l10n.reviewBatchCommand),
              content: SizedBox(
                width: appDialogWidth(context, 680),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        context.l10n.targetsRunSequentiallyNoTargetStarts),
                      for (final parameter in snippet.parameters)
                        if (parameter.type == SnippetParameterType.text) ...[
                          const SizedBox(height: 12),
                          TextField(
                            key: ValueKey(
                              'snippet-batch-param-${parameter.name}',
                            ),
                            controller: controllers[parameter.name],
                            maxLines: 1,
                            onChanged: (_) => setDialogState(() {}),
                            decoration: InputDecoration(
                              labelText: parameter.name,
                              hintText: parameter.defaultValue == null
                                  ? context.l10n.requiredTextValue
                                  : context.l10n.defaultDefaultvalue('${parameter.defaultValue}',
                                    ),
                            ),
                          ),
                        ],
                      for (final parameter in snippet.parameters)
                        if (parameter.type ==
                            SnippetParameterType.credentialSecret) ...[
                          const SizedBox(height: 12),
                          Text(
                            context.l10n.nameValuevaluePasswordHiddenFromPreview(parameter.name, app.credentials.where((item) => item.id == parameter.credentialId,
                                          )
                                          .firstOrNull
                                          ?.name ??
                                      context.l10n.unavailableCredential2,
                                ),
                          ),
                        ],
                      if (hasCredentials) ...[
                        const SizedBox(height: 8),
                        Text(
                          context.l10n.eachSelectedHostReceivesReferencedCredential,
                          style: TextStyle(color: context.palette.orange),
                        ),
                      ],
                      if (executionBlockedMessage != null) ...[
                        const SizedBox(height: 14),
                        Text(
                          executionBlockedMessage,
                          style: TextStyle(color: context.palette.orange),
                        ),
                      ],
                      for (
                        var index = 0;
                        index < preparedTargets.length;
                        index++
                      ) ...[
                        const SizedBox(height: 16),
                        Text(
                          context.l10n.targetValuevalueHostnameEndpoint(index + 1, preparedTargets[index].hostName, preparedTargets[index].endpoint,
                          ),
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 7),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: context.palette.codeBackground,
                            borderRadius: BorderRadius.circular(
                              AppDensity.of(context).radiusMd,
                            ),
                          ),
                          child: Semantics(
                            key: ValueKey('snippet-batch-preview-$index'),
                            container: true,
                            label: previewText,
                            child: ExcludeSemantics(
                              child: SelectableText(
                                previewText,
                                style: TextStyle(
                                  fontFamily: 'monospace',
                                  fontSize: 12,
                                  color: context.palette.codeText,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: Text(context.l10n.cancel2),
                ),
                FilledButton(
                  key: const ValueKey('snippet-batch-confirm'),
                  onPressed: preview == null || !preview.canExecute
                      ? null
                      : () => Navigator.pop(
                          dialogContext,
                          _SnippetBatchConfirmation(
                            targets: List.unmodifiable(preparedTargets),
                            values: Map.unmodifiable(values),
                            preview: preview!,
                          ),
                        ),
                  child: Text(
                    executionBlockedMessage == null
                        ? context.l10n.confirmAndRunOnCountHosts(preparedTargets.length,
                          )
                        : context.l10n.previewOnly,
                  ),
                ),
              ],
            );
          },
        );
      },
    );
    if (dialogTransitionFinished != null) {
      await dialogTransitionFinished;
    }
  } finally {
    for (final controller in controllers.values) {
      controller.dispose();
    }
  }
  final confirmed = confirmation;
  if (confirmed == null || !context.mounted) {
    for (final prepared in preparedTargets) {
      prepared.discard();
    }
    return;
  }

  final cancellation = SshExecCancellation();
  Future<List<SnippetBatchTargetOutcome>>? execution;
  try {
    await showAppDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        var cancelRequested = false;
        var currentIndex = -1;
        String? currentHostName;
        return StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            if (execution == null) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (!dialogContext.mounted || execution != null) return;
                execution = app.executeSnippetBatch(
                  snippet: snippet,
                  targets: confirmed.targets,
                  confirmedPreview: confirmed.preview,
                  values: confirmed.values,
                  cancellation: cancellation,
                  onTargetStarted: (index, target) {
                    if (!dialogContext.mounted) return;
                    setDialogState(() {
                      currentIndex = index;
                      currentHostName = target.hostName;
                    });
                  },
                );
                setDialogState(() {});
              });
            }
            return FutureBuilder<List<SnippetBatchTargetOutcome>>(
              future: execution,
              builder: (dialogContext, snapshot) {
                final complete = snapshot.hasData || snapshot.hasError;
                final outcomes = snapshot.data ?? const [];
                return PopScope(
                  canPop: complete,
                  child: AlertDialog(
                    title: Text(context.l10n.batchCommandExecution),
                    content: SizedBox(
                      width: appDialogWidth(context, 680),
                      child: SingleChildScrollView(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (!complete) ...[
                              const LinearProgressIndicator(),
                              const SizedBox(height: 12),
                              Text(
                                cancelRequested
                                    ? context.l10n.cancellationRequestedTheActiveCommandMay
                                    : currentIndex < 0
                                    ? context.l10n.validatingAllSelectedHostsBeforeSending
                                    : context.l10n.targetValuevalueOfCountValuevalue2(currentIndex + 1, confirmed.targets.length, currentHostName ?? 'connected Host',
                                          ),
                              ),
                              const SizedBox(height: 8),
                              Text(context.l10n.commandsRunOneAtATime),
                            ] else if (snapshot.hasError) ...[
                              Text(
                                app.friendlyError(snapshot.error!),
                                style: TextStyle(color: context.palette.red),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                context.l10n.preflightFailedBeforeAnyTargetReceived,
                              ),
                            ] else ...[
                              Text(
                                context.l10n.countTargetSReportedAKnown(outcomes.where((item) => item.result != null && !_snippetBatchResultCompletionUnknown(item.result!,
                                            ),
                                      ).length, outcomes.where((item) => item.completionUnknown || (item.result != null && _snippetBatchResultCompletionUnknown(item.result!,
                                                )),
                                      ).length, outcomes.where((item) => item.error != null && !item.skipped && !item.completionUnknown,
                                      )
                                      .length,
                                  outcomes.where((item) => item.skipped).length,
                                ),
                              ),
                              const SizedBox(height: 8),
                              for (final outcome in outcomes)
                                _snippetBatchOutcomeTile(context, outcome),
                            ],
                          ],
                        ),
                      ),
                    ),
                    actions: [
                      if (complete)
                        TextButton(
                          onPressed: () => Navigator.pop(dialogContext),
                          child: Text(context.l10n.close),
                        )
                      else
                        TextButton(
                          onPressed: cancelRequested
                              ? null
                              : () {
                                  setDialogState(() => cancelRequested = true);
                                  cancellation.cancel();
                                },
                          child: Text(
                            cancelRequested ? 'Canceling…' : context.l10n.cancelBatch,
                          ),
                        ),
                    ],
                  ),
                );
              },
            );
          },
        );
      },
    );
  } catch (error) {
    if (context.mounted) {
      _snack(context, app.friendlyError(error), error: true);
    }
  } finally {
    cancellation.cancel();
    for (final prepared in preparedTargets) {
      prepared.discard();
    }
  }
}

Widget _snippetBatchOutcomeTile(
  BuildContext context,
  SnippetBatchTargetOutcome outcome,
) {
  final result = outcome.result;
  final icon = outcome.skipped
      ? Icons.skip_next_outlined
      : outcome.error != null ||
            (result != null && !_snippetBatchResultSucceeded(result))
      ? Icons.error_outline
      : Icons.check_circle_outline;
  final title = '${outcome.hostName} · ${outcome.endpoint}';
  final status = outcome.skipped
      ? currentL10n.notStarted
      : outcome.completionUnknown ||
            (result != null && _snippetBatchResultCompletionUnknown(result))
      ? currentL10n.remoteCompletionUnknownNotRetried
      : outcome.error ??
            (result == null
                ? currentL10n.noResult
                : result.exitCode == null
                ? currentL10n.completionStatusUnknown
                : currentL10n.exitCodeExitcode('${result.exitCode}'));
  return Card(
    key: ValueKey('snippet-batch-outcome-${outcome.hostId}'),
    child: ExpansionTile(
      leading: Icon(icon, color: outcome.skipped ? context.palette.orange : null,
      ),
      title: Text(title),
      subtitle: Text(status),
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      children: [
        if (result != null) ...[
          Align(
            alignment: Alignment.centerLeft,
            child: _snippetExecutionStatus(context, result),
          ),
          const SizedBox(height: 8),
          _snippetExecutionOutput(context, result),
        ] else if (outcome.error != null)
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (outcome.completionUnknown)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(
                    currentL10n.sshExecFailedAfterDispatchThe,
                    style: TextStyle(color: context.palette.orange),
                  ),
                ),
              Text(
                outcome.error!,
                style: TextStyle(color: context.palette.orange),
              ),
            ],
          ),
      ],
    ),
  );
}

bool _snippetBatchResultSucceeded(SshExecResult result) =>
    result.exitCode == 0 &&
    result.exitSignal == null &&
    !result.cancelled &&
    !result.timedOut &&
    !result.outputTruncated &&
    !result.bashUnavailable &&
    !result.execOpenPending;

bool _snippetBatchResultCompletionUnknown(SshExecResult result) =>
    !result.bashUnavailable &&
    (result.cancelled ||
        result.timedOut ||
        result.outputTruncated ||
        result.execOpenPending ||
        result.exitSignal != null ||
        result.exitCode == null);

Future<void> _runSnippet(
  BuildContext context,
  AppController app,
  SnippetRecord snippet,
) async {
  PreparedSnippetExecution prepared;
  try {
    prepared = app.prepareSnippetExecution(snippet);
  } catch (error) {
    _snack(context, app.friendlyError(error), error: true);
    return;
  }

  final controllers = <String, TextEditingController>{
    for (final parameter in snippet.parameters)
      if (parameter.type == SnippetParameterType.text)
        parameter.name: TextEditingController(
          text: parameter.defaultValue ?? '',
        ),
  };
  _SnippetRunConfirmation? confirmation;
  Future<void>? dialogTransitionFinished;
  try {
    confirmation = await showAppDialog<_SnippetRunConfirmation>(
      context: context,
      builder: (dialogContext) {
        dialogTransitionFinished ??= ModalRoute.of(dialogContext)?.completed
            .then<void>((_) {});
        return StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            final values = {
              for (final entry in controllers.entries)
                entry.key: entry.value.text,
            };
            SnippetInvocationPreview? preview;
            String? previewError;
            try {
              preview = app.previewSnippetExecution(snippet, values: values);
            } on FormatException catch (error) {
              previewError = error.message.toString();
            }
            final hasCredentials = snippet.parameters.any(
              (item) => item.type == SnippetParameterType.credentialSecret,
            );
            final executionBlockedMessage = preview?.blockedReason;
            final previewText = formatSnippetPreviewText(
              preview?.command ??
                  previewError ??
                  context.l10n.enterRequiredValuesToPreview,
            );
            return AlertDialog(
              title: Text(context.l10n.reviewCommandExecution),
              content: SizedBox(
                width: appDialogWidth(context, 600),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        context.l10n.targetHostnameEndpoint(prepared.hostName, prepared.endpoint,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        snippet.executionMode ==
                                SnippetExecutionMode.bashCommand
                            ? context.l10n.bashNonInteractiveExecutionRequiresA
                            : context.l10n.shellLabelShellSentToThe(prepared.shell,
                              ),
                      ),
                      for (final parameter in snippet.parameters)
                        if (parameter.type == SnippetParameterType.text) ...[
                          const SizedBox(height: 12),
                          TextField(
                            key: ValueKey('snippet-param-${parameter.name}'),
                            controller: controllers[parameter.name],
                            maxLines: 1,
                            onChanged: (_) => setDialogState(() {}),
                            decoration: InputDecoration(
                              labelText: parameter.name,
                              hintText: parameter.defaultValue == null
                                  ? context.l10n.requiredTextValue
                                  : context.l10n.defaultDefaultvalue('${parameter.defaultValue}',
                                    ),
                            ),
                          ),
                        ],
                      for (final parameter in snippet.parameters)
                        if (parameter.type ==
                            SnippetParameterType.credentialSecret) ...[
                          const SizedBox(height: 12),
                          Text(
                            context.l10n.nameValuevaluePasswordHiddenFromPreview(parameter.name, app.credentials.where((item) => item.id == parameter.credentialId,
                                          )
                                          .firstOrNull
                                          ?.name ??
                                      context.l10n.unavailableCredential2,
                                ),
                          ),
                        ],
                      if (hasCredentials) ...[
                        const SizedBox(height: 8),
                        Text(
                          context.l10n.credentialValuesAreSentOnlyThrough,
                          style: TextStyle(color: context.palette.orange),
                        ),
                      ],
                      if (executionBlockedMessage != null) ...[
                        const SizedBox(height: 14),
                        Text(
                          executionBlockedMessage,
                          style: TextStyle(color: context.palette.orange),
                        ),
                      ],
                      const SizedBox(height: 16),
                      Text(
                        context.l10n.executionPreview,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 7),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: context.palette.codeBackground,
                          borderRadius: BorderRadius.circular(
                            AppDensity.of(context).radiusMd,
                          ),
                        ),
                        child: Semantics(
                          key: const ValueKey('snippet_execution_preview'),
                          container: true,
                          label: previewText,
                          child: ExcludeSemantics(
                            child: SelectableText(
                              previewText,
                              style: TextStyle(
                                fontFamily: 'monospace',
                                fontSize: 12,
                                color: context.palette.codeText,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: Text(context.l10n.cancel2),
                ),
                FilledButton(
                  onPressed: preview == null || !preview.canExecute
                      ? null
                      : () => Navigator.pop(
                          dialogContext,
                          _SnippetRunConfirmation(
                            values: Map.unmodifiable(values),
                            preview: preview!,
                          ),
                        ),
                  child: Text(
                    executionBlockedMessage == null
                        ? context.l10n.confirmAndRun
                        : context.l10n.previewOnly,
                  ),
                ),
              ],
            );
          },
        );
      },
    );
    if (dialogTransitionFinished != null) {
      await dialogTransitionFinished;
    }
  } finally {
    for (final controller in controllers.values) {
      controller.dispose();
    }
  }
  final confirmed = confirmation;
  if (confirmed == null || !context.mounted) {
    prepared.discard();
    return;
  }
  if (snippet.executionMode == SnippetExecutionMode.bashCommand) {
    final cancellation = SshExecCancellation();
    Future<SshExecResult?>? execution;
    try {
      await showAppDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) {
          var cancelRequested = false;
          return StatefulBuilder(
            builder: (dialogContext, setDialogState) {
              // Start after this result route mounts. executeSnippet notifies
              // the host page synchronously before awaiting SSH; starting it
              // before showDialog could unmount this caller's BuildContext.
              if (execution == null) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (!dialogContext.mounted || execution != null) return;
                  execution = app.executeSnippet(
                    snippet,
                    prepared: prepared,
                    confirmedPreview: confirmed.preview,
                    values: confirmed.values,
                    cancellation: cancellation,
                  );
                  setDialogState(() {});
                });
              }
              return FutureBuilder<SshExecResult?>(
                future: execution,
                builder: (dialogContext, snapshot) {
                  final complete = snapshot.hasData || snapshot.hasError;
                  return PopScope(
                    canPop: complete,
                    child: AlertDialog(
                      title: Text(context.l10n.bashNonInteractiveExecution),
                      content: SizedBox(
                        width: appDialogWidth(context, 620),
                        child: SingleChildScrollView(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                context.l10n.targetHostnameEndpoint(prepared.hostName, prepared.endpoint,
                                ),
                              ),
                              const SizedBox(height: 12),
                              if (!complete) ...[
                                const LinearProgressIndicator(),
                                const SizedBox(height: 12),
                                Text(
                                  cancelRequested
                                      ? context.l10n.cancellationRequestedTheCommandMayAlready
                                      : context.l10n.runningOnceThroughANonPty,
                                ),
                              ] else if (snapshot.hasError) ...[
                                Text(
                                  app.friendlyError(snapshot.error!),
                                  style: TextStyle(color: context.palette.red),
                                ),
                              ] else ...[
                                _snippetExecutionStatus(context, snapshot.data!,
                                ),
                                const SizedBox(height: 10),
                                _snippetExecutionOutput(
                                  context,
                                  snapshot.data!,
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                      actions: [
                        if (complete)
                          TextButton(
                            onPressed: () => Navigator.pop(dialogContext),
                            child: Text(context.l10n.close),
                          )
                        else
                          TextButton(
                            onPressed: cancelRequested
                                ? null
                                : () {
                                    setDialogState(
                                      () => cancelRequested = true,
                                    );
                                    cancellation.cancel();
                                  },
                            child: Text(
                              cancelRequested
                                  ? 'Canceling…'
                                  : context.l10n.cancelExecution,
                            ),
                          ),
                      ],
                    ),
                  );
                },
              );
            },
          );
        },
      );
    } catch (error) {
      if (context.mounted) {
        _snack(context, app.friendlyError(error), error: true);
      }
    } finally {
      // If navigation removed the dialog while the operation was pending,
      // close its exec channel. A finished token has already been unbound.
      cancellation.cancel();
      prepared.discard();
    }
    return;
  }
  try {
    await app.executeSnippet(
      snippet,
      prepared: prepared,
      confirmedPreview: confirmed.preview,
      values: confirmed.values,
    );
  } catch (error) {
    if (context.mounted) {
      _snack(context, app.friendlyError(error), error: true);
    }
  } finally {
    prepared.discard();
  }
}

Widget _snippetExecutionStatus(BuildContext context, SshExecResult result) {
  final (text, color) = switch (result) {
    SshExecResult(cancelled: true, execOpenPending: true) => (
      'Canceled. The SSH exec request has not replied; disconnect and reconnect before retrying. Remote completion is unknown.',
      context.palette.orange,
    ),
    SshExecResult(cancelled: true) => (
      currentL10n.execCancelledUnknown,
      context.palette.orange,
    ),
    SshExecResult(timedOut: true, execOpenPending: true) => (
      currentL10n.execOpenTimedOut,
      context.palette.orange,
    ),
    SshExecResult(timedOut: true) => (
      currentL10n.execTimedOutUnknown,
      context.palette.orange,
    ),
    SshExecResult(outputTruncated: true) => (
      currentL10n.execOutputTruncated,
      context.palette.orange,
    ),
    SshExecResult(bashUnavailable: true) => (
      currentL10n.execBashUnavailable,
      context.palette.red,
    ),
    SshExecResult(exitCode: final int code) => (
      'Exit code: $code',
      code == 0 ? context.palette.teal : context.palette.red,
    ),
    _ => (
      result.exitSignal == null
          ? 'SSH ended without reporting an exit status.'
          : 'SSH process ended by signal ${result.exitSignal}.',
      context.palette.orange,
    ),
  };
  return Text(text, style: TextStyle(color: color));
}

Widget _snippetExecutionOutput(BuildContext context, SshExecResult result) {
  final sections = <String>[
    if (result.stdout.isNotEmpty) 'stdout:\n${result.stdout}',
    if (result.stderr.isNotEmpty) 'stderr:\n${result.stderr}',
  ];
  final output = sections.isEmpty ? '(no output)' : sections.join('\n\n');
  final outputText = formatSnippetPreviewText(output);
  return Container(
    width: double.infinity,
    constraints: const BoxConstraints(maxHeight: 300),
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: context.palette.codeBackground,
      borderRadius: BorderRadius.circular(AppDensity.of(context).radiusMd),
    ),
    child: SingleChildScrollView(
      child: Semantics(
        key: const ValueKey('snippet_execution_output'),
        container: true,
        label: outputText,
        child: ExcludeSemantics(
          child: SelectableText(
            outputText,
            key: const ValueKey('snippet_execution_output_text'),
            style: TextStyle(
              fontFamily: 'monospace',
              fontSize: 12,
              color: context.palette.codeText,
            ),
          ),
        ),
      ),
    ),
  );
}

Future<void> _editSnippet(
  BuildContext context,
  AppController app, [
  SnippetRecord? existing,
]) async {
  final title = TextEditingController(text: existing?.title ?? '');
  final body = TextEditingController(text: existing?.body ?? '');
  final tags = TextEditingController(text: existing?.tags.join(', ') ?? '');
  final program = TextEditingController(text: existing?.program ?? '');
  final parameters = TextEditingController(
    text: jsonEncode(
      existing?.parameters.map((item) => item.toJson()).toList() ?? const [],
    ),
  );
  final arguments = TextEditingController(
    text: jsonEncode(
      existing?.arguments.map((item) => item.toJson()).toList() ?? const [],
    ),
  );
  var mode = existing?.executionMode ?? SnippetExecutionMode.script;
  var shell = existing?.shell ?? 'bash';
  String? validationError;
  Future<void>? dialogTransitionFinished;
  final result = await showAppDialog<SnippetRecord>(
    context: context,
    builder: (dialogContext) {
      dialogTransitionFinished ??= ModalRoute.of(dialogContext)?.completed
          .then<void>((_) {});
      return StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: Text(
            existing == null ? context.l10n.newCommandSnippet : context.l10n.editCommandSnippet,
          ),
          content: SizedBox(
            width: appDialogWidth(context, 600),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: title,
                    decoration: InputDecoration(labelText: context.l10n.title),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<SnippetExecutionMode>(
                    borderRadius: dropdownRadius(context),
                    isExpanded: true,
                    initialValue: mode,
                    decoration: InputDecoration(
                      labelText: context.l10n.executionMode,
                    ),
                    items: [
                      DropdownMenuItem(
                        value: SnippetExecutionMode.script,
                        child: Text(context.l10n.freeFormScriptLegacy),
                      ),
                      DropdownMenuItem(
                        value: SnippetExecutionMode.bashCommand,
                        child: Text(context.l10n.structuredBashCommand2),
                      ),
                    ],
                    onChanged: (value) {
                      if (value == null) return;
                      setDialogState(() {
                        mode = value;
                        if (mode == SnippetExecutionMode.bashCommand) {
                          shell = 'bash';
                        }
                        validationError = null;
                      });
                    },
                  ),
                  const SizedBox(height: 10),
                  if (mode == SnippetExecutionMode.script) ...[
                    DropdownButtonFormField<String>(
                      borderRadius: dropdownRadius(context),
                      isExpanded: true,
                      initialValue: shell,
                      decoration: InputDecoration(
                        labelText: context.l10n.shellLabel2,
                      ),
                      items: [
                        const DropdownMenuItem(
                          value: 'bash',
                          child: Text('Bash'),
                        ),
                        const DropdownMenuItem(
                          value: 'powershell',
                          child: Text('PowerShell'),
                        ),
                        if (shell != 'bash' && shell != 'powershell')
                          DropdownMenuItem(
                            value: shell,
                            child: Text(context.l10n.existingShellLabelShell2(shell),
                            ),
                          ),
                      ],
                      onChanged: (value) {
                        if (value != null) setDialogState(() => shell = value);
                      },
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: body,
                      minLines: 5,
                      maxLines: 12,
                      style: const TextStyle(fontFamily: 'monospace'),
                      decoration: InputDecoration(
                        labelText: context.l10n.scriptBody2,
                        alignLabelWithHint: true,
                      ),
                    ),
                  ] else ...[
                    TextField(
                      key: const ValueKey('snippet-program'),
                      controller: program,
                      decoration: InputDecoration(
                        labelText: context.l10n.program2,
                        hintText: context.l10n.eGGrep,
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      key: const ValueKey('snippet-parameter-definitions'),
                      controller: parameters,
                      minLines: 3,
                      maxLines: 6,
                      style: const TextStyle(fontFamily: 'monospace'),
                      decoration: InputDecoration(
                        labelText: context.l10n.parameterDefinitionsJsonArray2,
                        helperText: '[{"name":"pattern","type":"text"}]',
                        alignLabelWithHint: true,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: OutlinedButton.icon(
                        key: const ValueKey('add_credential_secret_parameter'),
                        onPressed:
                            app.credentials.any(
                              (item) =>
                                  item.kind == AuthKind.password &&
                                  (item.secret ?? '').isNotEmpty,
                            )
                            ? () async {
                                final parameter =
                                    await _promptCredentialSnippetParameter(
                                      dialogContext,
                                      app,
                                    );
                                if (parameter == null) return;
                                try {
                                  final existing = _parseSnippetJsonArray(
                                    parameters.text,
                                  );
                                  existing.add(parameter.toJson());
                                  parameters.text = jsonEncode(existing);
                                  setDialogState(() => validationError = null);
                                } catch (error) {
                                  setDialogState(
                                    () => validationError = _snippetEditError(
                                      app,
                                      error,
                                    ),
                                  );
                                }
                              }
                            : null,
                        icon: const Icon(Icons.key_outlined, size: 16),
                        label: Text(context.l10n.addCredentialSecretParameter),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: arguments,
                      minLines: 3,
                      maxLines: 7,
                      style: const TextStyle(fontFamily: 'monospace'),
                      decoration: InputDecoration(
                        labelText: context.l10n.argumentsJsonArray2,
                        helperText: '[{"kind":"literal","value":"-e"},{"kind":"parameter","name":"pattern"}]',
                        alignLabelWithHint: true,
                      ),
                    ),
                  ],
                  const SizedBox(height: 10),
                  TextField(
                    controller: tags,
                    decoration: InputDecoration(
                      labelText: context.l10n.tagsSeparatedByCommas,
                    ),
                  ),
                  if (validationError != null) ...[
                    const SizedBox(height: 10),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        validationError!,
                        style: TextStyle(color: context.palette.red),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(context.l10n.cancel2),
            ),
            FilledButton(
              onPressed: () {
                try {
                  final parsedParameters = mode == SnippetExecutionMode.script
                      ? const <SnippetParameter>[]
                      : _parseSnippetJsonArray(parameters.text)
                            .map(SnippetParameter.fromJson)
                            .toList(growable: false);
                  final parsedArguments = mode == SnippetExecutionMode.script
                      ? const <SnippetArgument>[]
                      : _parseSnippetJsonArray(arguments.text)
                            .map(SnippetArgument.fromJson)
                            .toList(growable: false);
                  final candidate = SnippetRecord(
                    id: existing?.id ?? _uuid.v4(),
                    title: title.text.trim(),
                    body: mode == SnippetExecutionMode.script ? body.text : '',
                    shell: shell,
                    executionMode: mode,
                    program: mode == SnippetExecutionMode.script
                        ? ''
                        : program.text,
                    arguments: parsedArguments,
                    parameters: parsedParameters,
                    tags: tags.text
                        .split(',')
                        .map((tag) => tag.trim())
                        .where((tag) => tag.isNotEmpty)
                        .toList(),
                    manifest: existing?.manifest,
                  );
                  if (candidate.title.isEmpty) {
                    throw FormatException(context.l10n.snippetTitleIsRequired);
                  }
                  validateSnippetDefinition(candidate);
                  for (final parameter in parsedParameters) {
                    if (parameter.type !=
                        SnippetParameterType.credentialSecret) {
                      continue;
                    }
                    final credential = app.credentials
                        .where((item) => item.id == parameter.credentialId)
                        .firstOrNull;
                    if (credential == null) {
                      throw FormatException(
                        context.l10n.credentialReferenceNameWasNotFound(parameter.name,
                        ),
                      );
                    }
                    if (credential.kind != AuthKind.password ||
                        (credential.secret ?? '').isEmpty) {
                      throw FormatException(
                        context.l10n.credentialReferenceNameMustPointTo(parameter.name,
                        ),
                      );
                    }
                  }
                  if (mode == SnippetExecutionMode.script &&
                      candidate.body.trim().isEmpty) {
                    throw FormatException(context.l10n.snippetScriptIsRequired);
                  }
                  Navigator.pop(dialogContext, candidate);
                } catch (error) {
                  setDialogState(
                    () => validationError = _snippetEditError(app, error),
                  );
                }
              },
              child: Text(context.l10n.saveSnippet),
            ),
          ],
        ),
      );
    },
  );
  if (dialogTransitionFinished != null) await dialogTransitionFinished;
  title.dispose();
  body.dispose();
  tags.dispose();
  program.dispose();
  parameters.dispose();
  arguments.dispose();
  if (result == null) return;
  try {
    await app.saveSnippet(result);
  } catch (error) {
    if (context.mounted) _snack(context, app.friendlyError(error), error: true);
  }
}

/// The reason a snippet was not accepted, without the exception's class name.
String _snippetEditError(AppController app, Object error) =>
    error is FormatException ? error.message : app.friendlyError(error);

Future<SnippetParameter?> _promptCredentialSnippetParameter(
  BuildContext context,
  AppController app,
) async {
  final candidates = app.credentials
      .where(
        (item) =>
            item.kind == AuthKind.password && (item.secret ?? '').isNotEmpty,
      )
      .toList(growable: false);
  if (candidates.isEmpty) return Future<SnippetParameter?>.value(null);
  final name = TextEditingController(text: 'token');
  var selectedCredentialId = candidates.first.id;
  Future<void>? dialogTransitionFinished;
  final result = await showAppDialog<SnippetParameter>(
    context: context,
    builder: (dialogContext) {
      dialogTransitionFinished ??= ModalRoute.of(dialogContext)?.completed
          .then<void>((_) {});
      return StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          scrollable: true,
          title: Text(context.l10n.addCredentialSecretParameter),
          content: SizedBox(
            width: appDialogWidth(context, 440),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  key: const ValueKey('snippet-secret-parameter-name'),
                  controller: name,
                  decoration: InputDecoration(
                    labelText: context.l10n.parameterName,
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  borderRadius: dropdownRadius(context),
                  key: const ValueKey('snippet-secret-credential-choice'),
                  isExpanded: true,
                  initialValue: selectedCredentialId,
                  decoration: InputDecoration(
                    labelText: context.l10n.passwordCredential,
                  ),
                  items: [
                    for (final credential in candidates)
                      DropdownMenuItem(
                        value: credential.id,
                        child: Text(
                          credential.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: (value) {
                    if (value != null) {
                      setDialogState(() => selectedCredentialId = value);
                    }
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(context.l10n.cancel2),
            ),
            FilledButton(
              onPressed: () {
                final parameterName = name.text.trim();
                if (!RegExp(r'^[A-Za-z][A-Za-z0-9_]{0,63}$')
                    .hasMatch(parameterName)) {
                  return;
                }
                Navigator.pop(
                  dialogContext,
                  SnippetParameter.credential(
                    name: parameterName,
                    credentialId: selectedCredentialId,
                  ),
                );
              },
              child: Text(context.l10n.addParameter),
            ),
          ],
        ),
      );
    },
  );
  if (dialogTransitionFinished != null) await dialogTransitionFinished;
  name.dispose();
  return result;
}

List<Object?> _parseSnippetJsonArray(String input) {
  final decoded = jsonDecode(input);
  if (decoded is! List) {
    throw FormatException(currentL10n.expectedAJsonArray);
  }
  return decoded.cast<Object?>();
}

class _TerminalPage extends StatefulWidget {
  const _TerminalPage({
    super.key,
    required this.app,
    required this.tools,
    this.previewId,
    required this.sessionWorkspace,
    required this.dragScope,
    required this.fileTabs,
    required this.onSessionFiles,
    required this.onWorkspaceSelect,
    required this.onWorkspaceClose,
    required this.onEndCloudSsh,
    required this.onWorkspaceUnsplit,
    required this.onWorkspaceDuplicate,
    this.onWorkspaceSplit,
    this.workspaceSplitTargets,
    this.enableWebCommandSuggestionsForTesting = false,
  });
  final AppController app;
  final TerminalToolsWorkspace tools;
  final String? previewId;
  final SessionWorkspaceController sessionWorkspace;
  final FileWorkspaceTabs fileTabs;
  final ValueChanged<String> onSessionFiles;
  final ValueChanged<String> onWorkspaceSelect;
  final ValueChanged<String> onWorkspaceClose, onWorkspaceUnsplit, onWorkspaceDuplicate;
  final Future<void> Function(String) onEndCloudSsh;
  final void Function(String id, Axis axis)? onWorkspaceSplit;
  final Iterable<String> Function()? workspaceSplitTargets;
  final String dragScope;
  final bool enableWebCommandSuggestionsForTesting;
  @override
  State<_TerminalPage> createState() => _TerminalPageState();
}

class _TerminalPageState extends State<_TerminalPage> {
  TerminalToolsWorkspace get _tools => widget.tools;
  String? _searchTarget;

  _TerminalSearchSession _searchFor(TerminalTabSession tab) =>
      _terminalSearches.putIfAbsent(tab.id, () => _TerminalSearchSession(
        tab.terminal,
        onChanged: () {
          if (mounted) setState(() {});
        },
      ),
      );

  void toggleSearchField(TerminalTabSession tab) {
    setState(() => _tools.toggleQuery(_focusNodeFor(tab.id)));
  }

  void toggleTools() {
    final id = widget.sessionWorkspace.selectedId;
    if (id == null) return;
    final tab = app.terminalTabFor(id);
    if (tab == null || tab.desktop != null) return;
    if (_tools.open) {
      _closeTerminalSearch();
      _focusNodeFor(id).requestFocus();
    } else {
      _openTerminalTools(tab, TerminalToolsSection.search);
    }
  }

  final Map<String, FocusNode> _terminalFocusNodes = {};
  final Map<String, GlobalKey<TerminalViewState>> _terminalViewKeys = {};
  final Map<String, _TerminalSearchSession> _terminalSearches = {};
  String? _focusRequestedForTab;
  final _focusedAndroidTerminalTabs = <String>{};

  bool get _androidTerminalInput =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  AppController get app => widget.app;

  FocusNode _focusNodeFor(String id) => _terminalFocusNodes.putIfAbsent(
    id,
    () => FocusNode(debugLabel: 'SSH terminal input $id'),
  );

  GlobalKey<TerminalViewState> _viewKeyFor(String id) =>
      _terminalViewKeys.putIfAbsent(id, () => GlobalKey<TerminalViewState>());

  @override
  void initState() {
    super.initState();
  }

  @override
  void dispose() {
    for (final node in _terminalFocusNodes.values) {
      node.dispose();
    }
    for (final search in _terminalSearches.values) {
      search.dispose();
    }
    super.dispose();
  }

  Future<void> _confirmWorkspaceTmuxAction({
    required WorkspaceRecord workspace,
    required WorkspacePane pane,
    required bool resume,
  }) async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        title: Text(
          resume ? context.l10n.resumeTmuxSession : context.l10n.startResumableTmuxSession,
        ),
        content: Text(
          resume
              ? context.l10n.thisAttachesTheCurrentSshPane
              : context.l10n.thisCreatesATmuxSessionOn,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(context.l10n.cancel2),
          ),
          FilledButton(
            key: ValueKey(
              resume ? 'tmux-resume-confirm' : 'tmux-start-confirm',
            ),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(resume ? context.l10n.resumeSession : context.l10n.startSession,
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      if (resume) {
        await app.resumeWorkspacePaneTmux(workspace.id, pane.paneId);
      } else {
        await app.startWorkspacePaneTmux(workspace.id, pane.paneId);
      }
    } catch (error) {
      if (!mounted) return;
      final message = error is StateError
          ? error.message.toString()
          : context.l10n.couldntCompleteTheTmuxSessionAction;
      AppNotices.of(context).show(message);
    }
  }

  Future<void> _confirmClearWorkspaceTmuxReference({
    required WorkspaceRecord workspace,
    required WorkspacePane pane,
  }) async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        title: Text(context.l10n.removeTmuxSessionReference),
        content: Text(
          context.l10n.thisRemovesTheEncryptedWorkspaceReference),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(context.l10n.cancel2),
          ),
          FilledButton(
            key: const ValueKey('tmux-clear-reference-confirm'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(context.l10n.removeReference),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await app.clearWorkspacePaneTmuxReference(workspace.id, pane.paneId);
    } catch (error) {
      if (!mounted) return;
      final message = error is StateError
          ? error.message.toString()
          : context.l10n.couldntSaveChangesToTheTmux;
      AppNotices.of(context).show(message);
    }
  }

  @override
  Widget build(BuildContext context) {
    _pruneClosedTerminalState();
    final preview = widget.previewId;
    final shownIds = preview == null
        ? widget.sessionWorkspace.sessionIds
        : widget.sessionWorkspace.layoutFor(preview).sessionIds;
    if (shownIds.any((id) => widget.fileTabs.find(id) != null)) {
      final selected = app.terminalTabFor(
        widget.sessionWorkspace.selectedId ?? '',
      );
      if (preview == null && selected?.liveTerminalTransport != null) {
        _focusConnectedTerminalAfterMount(
          selected!.id,
          selected.liveTerminalTransport!,
        );
      } else {
        _focusRequestedForTab = null;
      }
      return _workspaceView();
    }
    final activeTab = preview == null
        ? app.activeTerminalTab
        : app.terminalTabFor(preview);
    final connected = activeTab?.connection != null;
    // Telnet renders like a device terminal; SSH-only actions keep using
    // [connected] (SSH connection only).
    final deviceSession =
        activeTab?.desktop != null ||
        activeTab?.console != null ||
        activeTab?.telnet != null || activeTab?.cloudSession != null;
    final stagedWorkspace = app.activeSavedWorkspace;
    final stagedSplitTabs = stagedWorkspace?.isSplit == true
        ? [
            for (final pane in stagedWorkspace!.panes)
              app
                          .workspacePaneTerminalTab(
                            stagedWorkspace.id,
                            pane.paneId,
                          )
                          ?.detached ==
                      true
                  ? null
                  : app.workspacePaneTerminalTab(
                      stagedWorkspace.id,
                      pane.paneId,
                    ),
          ]
        : const <TerminalTabSession?>[];
    final liveSplitReady =
        stagedWorkspace?.isSplit == true &&
        stagedSplitTabs.length == stagedWorkspace!.panes.length &&
        stagedSplitTabs.any(
          (tab) => tab?.connection != null || tab?.telnet != null,
        ) &&
        stagedSplitTabs.any((tab) => tab?.id == activeTab?.id);
    if (preview == null &&
        activeTab != null &&
        activeTab.liveTerminalTransport != null) {
      _focusConnectedTerminalAfterMount(
        activeTab.id,
        activeTab.liveTerminalTransport!,
      );
    } else {
      _focusRequestedForTab = null;
    }
    // A session takes the whole area on every platform. The tab bar already
    // switches and opens sessions, so no host list sits beside the terminal
    // and no frame is drawn around it.
    final showsSession =
        shownIds.length > 1 ||
        (!liveSplitReady &&
            (connected ||
                deviceSession ||
                activeTab?.connectProgress.isVisible == true ||
                // A dropped SSH/Telnet tab keeps its terminal (scrollback)
                // under the "Connection lost" overlay.
                activeTab?.recovery?.everConnected == true) &&
            activeTab != null);
    // A staged saved layout keeps its pane buttons and its way out in one
    // row above the sessions; with nothing connected it is the content.
    final stagedBar =
        stagedWorkspace != null && (showsSession || liveSplitReady);
    return LayoutBuilder(
      builder: (context, constraints) => Column(
        children: [
          if (stagedWorkspace != null && stagedBar)
            _StagedWorkspaceBar(
              app: app,
              workspace: stagedWorkspace,
              // The live split shows every pane itself, each with its own
              // connect button.
              showPanes: !liveSplitReady,
            ),
          Expanded(
            child: showsSession
                ? _workspaceView()
                : liveSplitReady
                ? _liveSplitTerminalViews(stagedWorkspace, stagedSplitTabs)
                : stagedWorkspace != null
                ? _StagedWorkspacePreview(
                    app: app,
                    workspace: stagedWorkspace,
                    errorMessage: activeTab?.errorMessage,
                  )
                : _TerminalWelcome(errorMessage: activeTab?.errorMessage),
          ),
          // A terminal of another device (Remote Access) is typed into like
          // an SSH tab; on a phone the bar's keyboard button is also the
          // only way to the soft keyboard.
          if (activeTab != null && activeTab.takesTerminalKeybar)
            // The key bar types into this tab's session: for the MCP ui_*
            // tools it belongs to that session's machine, like the pane.
            McpUiScope.frame(
              activeTab.id,
              child: TerminalKeybar(
              terminal: activeTab.terminal,
              terminalBackground: terminalColorThemeOf(
                context,
                app.terminalTheme,
                usesWallpaper: true,
              ).background,
              focusNode: _focusNodeFor(activeTab.id),
              readOnly: activeTab.state != 'connected',
              // Exclude the rows above the sessions.
              availablePaneHeight:
                  constraints.maxHeight -
                  (stagedBar ? _StagedWorkspaceBar.height : 0),
            ),
            ),
        ],
      ),
    );
  }

  /// The function menu of one terminal session (SSH, Telnet or local
  /// console). It lives in the white handle of the session's pane (or in the
  /// header of a saved-layout pane) instead of a header row above the
  /// terminal, which only repeated the tab's `user@host`.
  List<WorkspaceAction> _terminalMenuActions(TerminalTabSession tab) {
    final connected = tab.connection != null;
    final stagedWorkspace = app.activeSavedWorkspace;
    final tmuxWorkspacePane = stagedWorkspace?.panes
        .where(
          (pane) =>
              app
                  .workspacePaneTerminalTab(stagedWorkspace.id, pane.paneId)
                  ?.id ==
              tab.id,
        )
        .firstOrNull;
    final tmuxDescriptor = tmuxWorkspacePane == null
        ? null
        : app.workspacePaneSessionDescriptor(
            stagedWorkspace!.id,
            tmuxWorkspacePane.paneId,
          );
    final tmuxBusy =
        tmuxWorkspacePane != null &&
        app.workspacePaneTmuxBusy(
          stagedWorkspace!.id,
          tmuxWorkspacePane.paneId,
        );
    final tmuxAttached =
        tmuxWorkspacePane != null &&
        app.workspacePaneTmuxAttached(
          stagedWorkspace!.id,
          tmuxWorkspacePane.paneId,
        );
    return [
      if (connected && tmuxWorkspacePane != null)
        WorkspaceAction(
          'terminal-workspace-tmux-session',
          tmuxDescriptor == null
              ? context.l10n.startResumableSession
              : context.l10n.resumeTmuxSession2,
          Icons.terminal,
          () => _confirmWorkspaceTmuxAction(
            workspace: stagedWorkspace!,
            pane: tmuxWorkspacePane,
            resume: tmuxDescriptor != null,
          ),
          enabled: !tmuxBusy && !tmuxAttached,
        ),
      if (tmuxWorkspacePane != null && tmuxDescriptor != null)
        WorkspaceAction(
          'terminal-workspace-tmux-clear-reference',
          context.l10n.removeTmuxSessionReference2,
          Icons.link_off,
          () => _confirmClearWorkspaceTmuxReference(
            workspace: stagedWorkspace!,
            pane: tmuxWorkspacePane,
          ),
          enabled: !tmuxBusy && !tmuxAttached,
        ),
      if (connected)
        WorkspaceAction(
          'terminal-port-forwarding',
          context.l10n.sshPortForwarding,
          Icons.hub_outlined,
          () => _openPortForwarding(tab),
        ),
      if (connected || app.shellIntegrationHistoryFor(tab.id).isNotEmpty)
        WorkspaceAction(
          'terminal-shell-integration',
          app.shellIntegrationActiveFor(tab.id) || !connected
              ? context.l10n.viewCommandHistory
              : context.l10n.enableBashCommandHistory,
          Icons.history,
          () => _showShellIntegration(tab),
        ),
      if (connected && (kIsWeb || widget.enableWebCommandSuggestionsForTesting))
        WorkspaceAction(
          'terminal-command-suggestions',
          context.l10n.commandSuggestions,
          Icons.auto_awesome_outlined,
          () => _showTerminalCommandSuggestions(tab),
        ),
      if (connected)
        WorkspaceAction(
          'terminal-search',
          context.l10n.searchTerminalScrollback,
          Icons.search,
          () => _openTerminalSearch(tab),
        ),
      if (connected)
        WorkspaceAction(
          'terminal-open-files',
          context.l10n.browseFiles2,
          Icons.folder_open_outlined,
          () => widget.onSessionFiles(tab.id),
        ),
      if (tab.host != null)
        WorkspaceAction(
          'terminal-properties',
          context.l10n.properties,
          Icons.info_outline,
          () => showHostProperties(
            context,
            tab.host!,
            state: tab.state,
            onEdit: _sessionHostEditAction(context, app, tab.host),
          ),
        ),
      WorkspaceAction(
        'terminal-disconnect',
        context.l10n.disconnect,
        Icons.link_off,
        () => app.disconnectTerminalTab(tab.id),
        enabled:
            tab.console != null ||
            tab.state == 'connected' ||
            tab.state == 'connecting' ||
            tab.recovery?.automaticEnabled == true,
        destructive: true,
      ),
      ..._cloudSshCloseActions(tab),
    ];
  }

  Iterable<WorkspaceAction> _cloudSshCloseActions(TerminalTabSession tab,
  ) sync* {
    if (tab.cloudVaultId == null) return;
    yield WorkspaceAction(
      'terminal-close-local-${tab.id}',
      context.l10n.cloudSshCloseLocalTab,
      Icons.close,
      () => widget.onWorkspaceClose(tab.id),
    );
    if (tab.canEndCloudSsh) {
      yield WorkspaceAction(
        'terminal-close-cloud-${tab.id}',
        context.l10n.cloudSshCloseWindow,
        Icons.cloud_off_outlined,
        () => widget.onEndCloudSsh(tab.id),
        destructive: true,
      );
    }
  }

  /// [tab]'s function menu as a button. In a pane's handle actions
  /// ([slot]) it keeps the actions on screen while it is open, so the choice
  /// still has a receiver after the pointer leaves the pane. [compact] sizes
  /// it for a saved-layout pane header.
  Widget _terminalMenuButton(
    String id, {
    SessionPaneActionSlot? slot,
    bool compact = false,
  }) => AnimatedBuilder(
    animation: app,
    builder: (context, _) {
      final tab = app.terminalTabFor(id);
      if (tab == null || tab.closed) return const SizedBox.shrink();
      return WorkspaceOverflowMenu(
        key: const ValueKey('terminal_function_menu'),
        actions: _terminalMenuActions(tab),
        // The pane's own overflow (narrow panes) uses the
        // horizontal dots.
        icon: slot != null
            ? Icon(Icons.more_vert, size: appMenuIconSize(context))
            : compact
            ? const Icon(Icons.more_horiz, size: 16)
            : null,
        padding: slot != null || compact
            ? EdgeInsets.zero
            : const EdgeInsets.all(8),
        onOpened: slot?.hold,
        onClosed: slot?.release,
      );
    },
  );

  Widget _workspaceView() {
    if (widget.previewId != null) {
      return TerminalToolsLayout(child: _workspaceViewContent());
    }
    final selected = widget.sessionWorkspace.selectedId;
    final selectedTab = app.terminalTabFor(selected);
    final tab = selectedTab != null && selectedTab.desktop == null ? selectedTab :
        widget.sessionWorkspace.sessionIds.map(app.terminalTabFor).nonNulls
            .where((tab) => tab.desktop == null).firstOrNull;
    final child = _workspaceViewContent();
    return tab == null
        ? TerminalToolsLayout(child: child)
        : _terminalToolsLayout(tab, child);
  }

  Widget _workspaceViewContent() => SessionWorkspaceView(
    previewId: widget.previewId,
    controller: widget.sessionWorkspace,
    dragScope: widget.dragScope,
    tabMergeFor: (id) => app.terminalTabFor(id)?.tabMerge,
    acceptsSession: (id) =>
        widget.fileTabs.find(id) != null ||
        app.visibleTerminalTabs.any((tab) => tab.id == id && !tab.closed),
    onSelect: widget.onWorkspaceSelect,
    onClose: widget.onWorkspaceClose,
    onUnsplit: widget.onWorkspaceUnsplit,
    onDuplicate: widget.onWorkspaceDuplicate,
    onSplit: widget.onWorkspaceSplit,
    splitTargets: widget.workspaceSplitTargets,
    paneLabel: (id) =>
        widget.fileTabs.find(id)?.title ??
        app.terminalTabFor(id)?.host?.name ??
        context.l10n.console,
    paneStatus: (id) => widget.fileTabs.find(id) != null
        ? context.l10n.fileManager
        : app.terminalTabFor(id)?.state ?? '',
    terminalBuilder: (context, id) {
      final file = widget.fileTabs.find(id);
      if (file != null) {
        return RemoteFileWorkspace(
          key: ValueKey(file.id),
          controller: file.controller,
          onDirectoryChanged: (path) {
            final owner = app.terminalTabFor(file.sourceSessionId);
            if (owner != null &&
                file.controller.protocol == SshTransferProtocol.sftp &&
                identical(owner.connection, file.controller.connection)) {
              owner.sftpPath = path;
            }
          },
        );
      }
      final pane = ExcludeFocus(
        excluding: widget.sessionWorkspace.selectedId != id,
        child: _withConnectProgress(
          id,
          SessionRecoveryOverlay(
            recovery: app.terminalTabFor(id)?.desktop == null
                ? app.terminalTabFor(id)?.recovery : null,
            onClose: () => widget.onWorkspaceClose(id),
            child: CloudSshSessionOverlay(
              app: app,
              tabId: id,
              child: _temporarySessionPane(id),
            ),
          ),
        ),
      );
      // A remote desktop puts its own session menu into the handle.
      if (app.terminalTabFor(id)?.desktop != null) return pane;
      return SessionPaneAction(
        key: ValueKey('terminal-pane-menu-$id'),
        action: (context, slot) => _terminalMenuButton(id, slot: slot),
        details: app.terminalTabFor(id)?.cloudSession == null
            ? null
            : (context, slot) => _cloudSshHandleDetails(id, slot),
        child: pane,
      );
    },
  );

  Widget _cloudSshHandleDetails(String id, SessionPaneActionSlot slot) =>
      AnimatedBuilder(
        animation: app,
        builder: (context, _) {
          final tab = app.terminalTabFor(id);
          // A guest cannot end a colleague's session, and it may be one that
          // runs on their device and not on the server.
          if (tab == null ||
              tab.cloudSession == null ||
              tab.cloudGuest ||
              tab.closed) {
            return const SizedBox.shrink();
          }
          Future<void> end() async {
            slot.hold();
            try {
              await widget.onEndCloudSsh(id);
            } finally {
              slot.release();
            }
          }

          return Padding(
            key: ValueKey('server-sync-details-$id'),
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final compact =
                    constraints.maxWidth < 360 ||
                    MediaQuery.textScalerOf(context).scale(12) > 16;
                final label = context.l10n.cloudSshCloseWindow;
                final onEnd = tab.canEndCloudSsh ? end : null;
                return Row(
                  children: [
                    Expanded(
                      child: Tooltip(
                        message: context.l10n.cloudSshSyncHint,
                        child: Text(
                          context.l10n.cloudSshSyncHint,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: context.palette.muted,
                            fontSize: 11,
                          ),
                        ),
                      ),
                    ),
                    if (compact)
                      IconButton(
                        key: ValueKey('server-sync-end-$id'),
                        tooltip: label,
                        onPressed: onEnd,
                        color: context.palette.red,
                        icon: const Icon(Icons.stop_circle_outlined, size: 18),
                      )
                    else
                      TextButton.icon(
                        key: ValueKey('server-sync-end-$id'),
                        onPressed: onEnd,
                        icon: const Icon(Icons.stop_circle_outlined, size: 18),
                        label: Text(label),
                        style: TextButton.styleFrom(
                          foregroundColor: context.palette.red,
                        ),
                      ),
                  ],
                );
              },
            ),
      );
    },
  );

  /// Loading / failed / stopped surface of a tab's initial connection, with
  /// stop loading, retry and close. Covers the pane until the first connect.
  Widget _withConnectProgress(String id, Widget child) {
    final tab = app.terminalTabFor(id);
    if (tab == null) return child;
    final host = tab.host;
    final console = tab.consoleShell != null || tab.consoleSerialPort != null;
    return ConnectProgressView(
      key: ValueKey('connect_progress_$id'),
      progress: tab.connectProgress,
      title: host?.name ?? context.l10n.console,
      detail: console || host == null
          ? context.l10n.console
          : connectProgressDetail(host),
      canRetry: () => app.canRetryTerminalConnect(id),
      onEdit: () => console
          ? null
          : _sessionHostEditAction(
              context,
              app,
              app.terminalTabFor(id)?.host,
              retryTabId: id,
            ),
      onTemporaryJump: () => app.canUseTemporaryJumpHost(id)
          ? () => unawaited(_pickTemporaryJumpHost(id))
          : null,
      temporaryJumpName: () => app.temporaryJumpHostFor(id)?.name,
      onStop: () => unawaited(app.cancelTerminalConnect(id)),
      onRetry: () => unawaited(app.retryTerminalConnect(id)),
      onClose: () => widget.onWorkspaceClose(id),
      questionBuilder: (context, request, answer) =>
          request is KnownHostApprovalRequest
          ? _sshHostKeyReview(
              context,
              endpoint: request.endpoint,
              fingerprint: request.fingerprint,
              algorithm: request.algorithm,
              legacyAlgorithms: request.legacyAlgorithms,
              previouslyRevoked: request.previouslyRevoked,
              offlineTransportUnavailable: request.offlineTransportUnavailable,
              answer: answer,
            )
          : request is RemoteSpawnOtherQuestion
          ? AlertDialog(
              key: const ValueKey('remote-spawn-other-question'),
              icon: Icon(Icons.help_outline, color: context.palette.orange),
              content: Text(
                context.l10n.remoteSpawnOtherQuestion(request.deviceName),
              ),
              actions: [
                TextButton(
                  key: const ValueKey('remote-spawn-other-reject'),
                  onPressed: () => answer(false),
                  child: Text(context.l10n.reject2),
                ),
              ],
            )
          : const SizedBox.shrink(),
      child: child,
    );
  }

  /// Failed/stopped SSH tab: choose a jump host for this tab only and retry.
  Future<void> _pickTemporaryJumpHost(String id) async {
    final target = app.terminalTabFor(id)?.host;
    if (target == null) return;
    final choice = await showTemporaryJumpHostPicker(
      context,
      target: target,
      candidates: temporaryJumpHostCandidates(target, app.hosts),
      groups: app.groups,
      currentJumpHostId: app.terminalTabFor(id)?.temporaryJumpHostId,
    );
    if (choice == null) return;
    await app.retryTerminalConnectVia(id, choice.jumpHostId);
  }

  /// The desktop's own "move to a window" control: as from the tab bar, the
  /// tab is thrown out of this window while the other one is starting.
  Future<void> _moveDesktopToWindow(String id) async {
    if (TabThrow.leaving.value.contains(id)) return;
    final thrown = TabThrow.start(
      context,
      tabId: id,
      title: app.terminalTabFor(id)?.host?.name ?? context.l10n.remoteDesktop,
      icon: const Icon(Icons.open_in_new),
    );
    var moved = false;
    try {
      moved = await _detachCloudDesktop(app, id);
      if (!moved && mounted) {
        _snack(context, context.l10n.theNewWindowWasntReadyThe2, error: true);
      }
    } finally {
      thrown.finish(moved: moved);
    }
  }

  Widget _temporarySessionPane(String id) {
    final tab = app.terminalTabFor(id);
    if (tab == null || tab.detached) return const SizedBox.shrink();
    if (tab.desktop != null)
      {
return DesktopView(
        key: ValueKey(tab.id),
        session: tab.desktop!,
        // A desktop that was itself moved here stays in this window.
        onDetach: ApplicationWindows.instance.supported && !tab.isMoved
            ? () => unawaited(_moveDesktopToWindow(id))
            : null,
        onOpenMonitorWindows:
            ApplicationWindows.instance.supported && !tab.isMoved
            ? () => unawaited(
                _openCloudDesktopMonitors(app, id).then((missing) {
                  if (missing > 0 && mounted) {
                    _snack(
                      context,
                      context.l10n.missingPlural11MonitorWindow(missing),
                      error: true,
                    );
                  }
                }),
              )
            : null,
      );
}
    final search = _searchFor(tab);
    final surface = kIsWeb
        ? _webTerminalInputSurface(
            tab,
            autofocus: id == app.activeTerminalTabId,
          )
        : TerminalFontZoom(
            terminal: tab.terminal,
            builder: (context, fontScale) {
              final textStyle = TerminalStyle(
                fontSize: app.terminalFontSize.toDouble() * fontScale,
                fontFamily: 'monospace',
              );
              final padding = TerminalToolsInset.padding(context, 12);
              return _sizedTerminal(
                tab,
                textStyle: textStyle,
                padding: padding,
                view: (autoResize) => TerminalView(
                  tab.terminal,
                  foregroundDecorator: TerminalKeywordHighlighter.instance,
                  onLinkTap: showTerminalLink,
                  onBeforePaste: (ctx, text) => confirmTerminalPaste(
                    ctx,
                    text,
                    bracketedPasteActive: tab.terminal.bracketedPasteMode,
                  ),
                  key: _viewKeyFor(id),
                  controller: search.controller,
                  scrollController: search.scrollController,
                  focusNode: _focusNodeFor(id),
                  autofocus:
                      id == app.activeTerminalTabId && !_androidTerminalInput,
                  hardwareKeyboardOnly: false,
                  showKeyboardOnTap: !terminalTouchKeyboardOnDemand,
                  keyboardAppearance: Theme.of(context).brightness,
                  readOnly: tab.state != 'connected',
                  autoResize: autoResize,
                  onKeyEvent: (_, event) => _handleTerminalKeyEvent(id, event),
                  padding: padding,
                  backgroundOpacity: wallpaperTerminalBackgroundOpacity(context),
                  textStyle: textStyle,
                  theme: terminalColorThemeOf(
                    context,
                    app.terminalTheme,
                    usesWallpaper: true,
                  ),
                ),
              );
            },
          );
    return GestureDetector(
      // On release: a program that takes the mouse wins the click from this
      // detector however long the button is held.
      onSecondaryTapUp: (event) => unawaited(
        _showTerminalContextMenu(context, tab, event.globalPosition),
      ),
      child: Column(
        children: [
          Expanded(
            child: Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: (_) {
                app.activateTerminalTab(id);
                if (terminalTouchKeyboardOnDemand) {
                  // Touch only focuses; the keybar button opens the keyboard.
                  _focusTerminalWithoutKeyboard(id);
                } else {
                  _requestTerminalKeyboard(id, fromUserGesture: true);
                }
              },
              child: WallpaperTerminalBackdrop(
                child: kIsWeb
                    ? surface
                    : MergeSemantics(
                        child: Semantics(
                          label: context.l10n.sshTerminalInput,
                          textField: true,
                          enabled: tab.liveTerminalTransport != null,
                          onTap: () => _requestTerminalKeyboard(
                            id,
                            fromUserGesture: true,
                          ),
                          child: surface,
                        ),
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// The right-click menu of a terminal pane: the clipboard entries, then
  /// what concerns the session.
  Future<void> _showTerminalContextMenu(
    BuildContext context,
    TerminalTabSession tab,
    Offset position,
  ) {
    final id = tab.id;
    return showWorkspaceContextMenu(context, position, [
      ...terminalClipboardActions(
        context,
        id: id,
        view: _viewKeyFor(id).currentState,
        canPaste: tab.state == 'connected',
      ),
      if (tab.host?.protocol.isTerminal == true && tab.console == null)
        WorkspaceAction(
          'terminal-disconnect-$id',
          context.l10n.disconnect,
          Icons.link_off,
          () => app.disconnectTerminalTab(id),
          enabled:
              tab.state == 'connected' ||
              tab.state == 'connecting' ||
              tab.recovery?.automaticEnabled == true,
        ),
      WorkspaceAction(
        'terminal-properties-$id',
        context.l10n.properties,
        Icons.info_outline,
        () => showHostProperties(
          context,
          tab.host!,
          state: terminalStateLabel(context.l10n, tab.state),
          onEdit: _sessionHostEditAction(context, app, tab.host),
        ),
        enabled: tab.host != null,
      ),
      WorkspaceAction(
        'terminal-files-$id',
        context.l10n.browseFiles,
        Icons.folder_open_outlined,
        () => widget.onSessionFiles(id),
        enabled: tab.connection != null,
      ),
      if (tab.sizeFollow.value?.canTake == true)
        WorkspaceAction(
          'terminal-fit-size-$id',
          context.l10n.terminalFitToThisWindow,
          Icons.fit_screen_outlined,
          () => app.takeTerminalSize(id),
        ),
      ..._cloudSshCloseActions(tab),
    ]);
  }

  void _focusConnectedTerminalAfterMount(String id, Object connection) {
    if (_focusRequestedForTab == id) return;
    _focusRequestedForTab = id;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          app.activeTerminalTabId != id ||
          !identical(app.terminalTabFor(id)?.liveTerminalTransport, connection,
          )) {
        return;
      }
      if (_androidTerminalInput && !_focusedAndroidTerminalTabs.add(id)) {
        _focusTerminalWithoutKeyboard(id);
      } else {
        _requestTerminalKeyboard(id);
      }
    });
  }

  /// A tab's TerminalView inside a TerminalSizeFrame: a shared session
  /// (Server Sync window, Remote Access view) keeps one grid on every device,
  /// scaled to fit here, instead of reflowing to this view's width.
  Widget _sizedTerminal(
    TerminalTabSession tab, {
    required TerminalStyle textStyle,
    required EdgeInsets padding,
    required Widget Function(bool autoResize) view,
  }) => ValueListenableBuilder<TerminalSizeFollow?>(
    valueListenable: tab.sizeFollow,
    builder: (context, follow, _) => TerminalSizeFrame(
      follow: follow,
      textStyle: textStyle,
      padding: padding,
      onPreferredSize: (columns, rows) =>
          app.terminalViewGridChanged(tab.id, columns, rows),
      onTakeSize: () => app.takeTerminalSize(tab.id),
      builder: (context, autoResize) => view(autoResize),
    ),
  );

  /// [padding] is the text inset of the pane: the native views' 12 px, or
  /// their 10 px in a live split pane.
  Widget _webTerminalInputSurface(
    TerminalTabSession tab, {
    bool autofocus = true,
    double padding = 12,
  }) {
    final focusNode = _focusNodeFor(tab.id);
    final viewKey = _viewKeyFor(tab.id);
    final terminalView = TerminalFontZoom(
      terminal: tab.terminal,
      builder: (context, fontScale) {
        final textStyle = TerminalStyle(
          fontSize: app.terminalFontSize.toDouble() * fontScale,
          fontFamily: 'monospace',
        );
        final insets = TerminalToolsInset.padding(context, padding);
        return _sizedTerminal(
          tab,
          textStyle: textStyle,
          padding: insets,
          view: (autoResize) => TerminalView(
            tab.terminal,
            foregroundDecorator: TerminalKeywordHighlighter.instance,
            onLinkTap: showTerminalLink,
            onBeforePaste: (ctx, text) => confirmTerminalPaste(
              ctx,
              text,
              bracketedPasteActive: tab.terminal.bracketedPasteMode,
            ),
            key: viewKey,
            controller: _searchFor(tab).controller,
            scrollController: _searchFor(tab).scrollController,
            focusNode: focusNode,
            autofocus: autofocus,
            hardwareKeyboardOnly: false,
            autoResize: autoResize,
            onKeyEvent: (_, event) => _handleTerminalKeyEvent(tab.id, event),
            padding: insets,
            backgroundOpacity: wallpaperTerminalBackgroundOpacity(context),
            textStyle: textStyle,
            theme: terminalColorThemeOf(
              context,
              app.terminalTheme,
              usesWallpaper: true,
            ),
          ),
        );
      },
    );

    // Keep Web's editable semantics node beside the repainting terminal
    // surface. Merging it with the terminal's changing scroll semantics lets
    // Flutter detach the active DOM input during remote echo updates.
    return Stack(
      children: [
        Positioned.fill(child: ExcludeSemantics(child: terminalView)),
        // The editable node covers the pane so a pointer can focus it anywhere.
        Positioned.fill(
          child: ListenableBuilder(
            listenable: focusNode,
            builder: (context, _) => Semantics(
              label: context.l10n.sshTerminalInput,
              textField: true,
              container: true,
              enabled: tab.liveTerminalTransport != null,
              focusable: true,
              focused: focusNode.hasFocus,
              onFocus: () =>
                  _requestTerminalKeyboard(tab.id, fromUserGesture: true),
              onTap: () =>
                  _requestTerminalKeyboard(tab.id, fromUserGesture: true),
              child: const SizedBox.expand(),
            ),
          ),
        ),
      ],
    );
  }

  Widget _liveSplitTerminalViews(
    WorkspaceRecord workspace,
    List<TerminalTabSession?> tabs,
  ) {
    final tree = workspace.layoutTree;
    if (tree == null) return const SizedBox.shrink();
    var splitIndex = 0;
    Widget buildNode(WorkspaceLayoutNode node) {
      if (node is WorkspaceTerminalNode) {
        final paneIndex = workspace.panes.indexWhere(
          (pane) => pane.paneId == node.paneId,
        );
        if (paneIndex < 0 || paneIndex >= tabs.length) {
          return const SizedBox.shrink();
        }
        final tab = tabs[paneIndex];
        return tab?.connection != null || tab?.telnet != null
            ? _liveSplitTerminalPane(workspace, tab!, paneIndex)
            : _disconnectedLiveSplitPane(workspace, paneIndex);
      }
      final split = node as WorkspaceSplitNode;
      final index = splitIndex++;
      return _SplitWorkspaceLayoutPreview(
        keyPrefix: index == 0
            ? 'workspace-live-split'
            : 'workspace-live-split-nested-$index',
        axis: split.axis,
        ratioBasisPoints: split.splitRatioBasisPoints,
        firstPane: buildNode(split.first),
        secondPane: buildNode(split.second),
      );
    }

    final child = buildNode(tree);
    final tab = app.activeTerminalTab;
    return tab == null ? child : _terminalToolsLayout(tab, child);
  }

  Widget _liveSplitTerminalPane(
    WorkspaceRecord workspace,
    TerminalTabSession tab,
    int index,
  ) {
    final search = _searchFor(tab);
    final host = tab.host;
    final sftpActionLabel = context.l10n.browseFilesOnValuevalue(host?.name ?? 'terminal',
    );
    final Widget inputSurface;
    if (kIsWeb) {
      inputSurface = _webTerminalInputSurface(
        tab,
        autofocus: tab.id == app.activeTerminalTabId,
        padding: 10,
      );
    } else {
      inputSurface = MergeSemantics(
        child: Semantics(
          label: context.l10n.sshTerminalInput,
          textField: true,
          enabled: true,
          onFocus: () => _requestTerminalKeyboard(tab.id),
          onTap: () => _requestTerminalKeyboard(tab.id, fromUserGesture: true),
          child: TerminalFontZoom(
            terminal: tab.terminal,
            builder: (context, fontScale) => TerminalView(
              tab.terminal,
              foregroundDecorator: TerminalKeywordHighlighter.instance,
              onLinkTap: showTerminalLink,
              onBeforePaste: (ctx, text) => confirmTerminalPaste(
                ctx,
                text,
                bracketedPasteActive: tab.terminal.bracketedPasteMode,
              ),
              key: _viewKeyFor(tab.id),
              controller: search.controller,
              scrollController: search.scrollController,
              focusNode: _focusNodeFor(tab.id),
              autofocus: tab.id == app.activeTerminalTabId &&
                  !_androidTerminalInput,
              hardwareKeyboardOnly: false,
              showKeyboardOnTap: !terminalTouchKeyboardOnDemand,
              keyboardAppearance: Theme.of(context).brightness,
              onKeyEvent: (_, event) => _handleTerminalKeyEvent(tab.id, event),
              padding: TerminalToolsInset.padding(context, 10),
              backgroundOpacity: wallpaperTerminalBackgroundOpacity(context),
              textStyle: TerminalStyle(
                fontSize: app.terminalFontSize.toDouble() * fontScale,
                fontFamily: 'monospace',
              ),
              theme: terminalColorThemeOf(
                context,
                app.terminalTheme,
                usesWallpaper: true,
              ),
            ),
          ),
        ),
      );
    }

    // Each live split pane is a frame of its own, like a session pane.
    return DialogFrame(
      id: tab.id,
      child: Container(
      key: ValueKey(
        'workspace-live-split-pane-${workspace.panes[index].paneId}',
      ),
      decoration: BoxDecoration(
        color: wallpaperWindowFill(context, const Color(0xFF080C11)),
        borderRadius: BorderRadius.circular(AppDensity.of(context).radiusMd),
      ),
      clipBehavior: Clip.antiAlias,
      // Stable slot: follow-splits wallpaper for this pane (incl. its chrome).
      child: WallpaperPaneBackdrop(
        child: Column(
        children: [
          SizedBox(
            height: 34,
            child: Row(
              children: [
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    context.l10n.paneValuevalueValuevalue2Valuevalue3(index + 1, host?.name ?? 'Terminal', host?.endpoint ?? '',
                        ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: context.palette.muted,
                      fontSize: 10,
                      fontFamily: 'monospace',
                    ),
                  ),
                ),
                IconButton(
                  tooltip: context.l10n.searchValuevalueScrollback(host?.name ?? 'terminal',
                      ),
                  visualDensity: VisualDensity.compact,
                  constraints: const BoxConstraints.tightFor(
                    width: 30,
                    height: 30,
                  ),
                  padding: EdgeInsets.zero,
                  onPressed: () {
                    app.activateTerminalTab(tab.id);
                    _openTerminalSearch(tab);
                  },
                  icon: const Icon(Icons.search, size: 16),
                ),
                IconButton(
                  key: ValueKey(
                    'workspace-live-split-sftp-${workspace.id}-${workspace.panes[index].paneId}',
                  ),
                  tooltip: sftpActionLabel,
                  visualDensity: VisualDensity.compact,
                  constraints: const BoxConstraints.tightFor(
                    width: 30,
                    height: 30,
                  ),
                  padding: EdgeInsets.zero,
                  onPressed: () => widget.onSessionFiles(tab.id),
                  icon: const Icon(Icons.folder_open_outlined, size: 16),
                ),
                SizedBox(
                  width: 30,
                  height: 30,
                  child: Listener(
                    onPointerDown: (_) => app.activateTerminalTab(tab.id),
                    child: _terminalMenuButton(tab.id, compact: true),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: CloudSshSessionOverlay(
              app: app,
              tabId: tab.id,
              child: GestureDetector(
                onSecondaryTapUp: (event) => unawaited(
                  _showTerminalContextMenu(context, tab, event.globalPosition),
                ),
                child: Listener(
                  behavior: HitTestBehavior.translucent,
                  onPointerDown: (_) {
                    app.activateTerminalTab(tab.id);
                    if (terminalTouchKeyboardOnDemand) {
                      // Touch only focuses; the keybar button opens the
                      // keyboard.
                      _focusTerminalWithoutKeyboard(tab.id);
                    } else {
                      _requestTerminalKeyboard(tab.id, fromUserGesture: true);
                    }
                  },
                  child: WallpaperTerminalBackdrop(child: inputSurface),
                ),
              ),
            ),
          ),
        ],
        ),
      ),
      ),
    );
  }

  Widget _disconnectedLiveSplitPane(WorkspaceRecord workspace, int index) {
    final pane = workspace.panes[index];
    final host = app.hosts.where((item) => item.id == pane.hostId).firstOrNull;
    // A dropped session keeps its menu here (history, properties, and a
    // stale tmux reference stays removable while offline).
    final tab = app.workspacePaneTerminalTab(workspace.id, pane.paneId);
    final menu = tab == null || _terminalMenuActions(tab).isEmpty
        ? null
        : Positioned(
            top: -4,
            right: -4,
            child: SizedBox(
              width: 30,
              height: 30,
              child: Listener(
                onPointerDown: (_) => app.activateTerminalTab(tab.id),
                child: _terminalMenuButton(tab.id, compact: true),
              ),
            ),
          );
    return DialogFrame(
      id: tab?.id,
      child: Container(
      key: ValueKey('workspace-live-split-pane-${pane.paneId}'),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: _blockFill(context),
        borderRadius: BorderRadius.circular(AppDensity.of(context).radiusMd),
      ),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: _disconnectedLiveSplitPaneBody(workspace, pane, host),
          ),
          ?menu,
        ],
      ),
      ),
    );
  }

  Widget _disconnectedLiveSplitPaneBody(
    WorkspaceRecord workspace,
    WorkspacePane pane,
    HostRecord? host,
  ) {
    final index = workspace.panes.indexOf(pane);
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            context.l10n.paneValuevalueValuevalue2(index + 1, host?.name ?? context.l10n.missingHost,
            ),
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: context.palette.muted, fontSize: 10),
          ),
          const SizedBox(height: 4),
          Text(
            host == null ? context.l10n.hostUnavailable : context.l10n.disconnected2,
            style: TextStyle(color: context.palette.muted, fontSize: 10),
          ),
          const SizedBox(height: 4),
          TextButton.icon(
            key: ValueKey(
              'workspace-live-split-connect-${workspace.id}-${pane.paneId}',
            ),
            onPressed: host == null
                ? null
                : () async {
                    try {
                      await app.connectWorkspacePane(workspace.id, pane.paneId);
                    } catch (error) {
                      if (mounted) {
                        _snack(context, app.friendlyError(error), error: true);
                      }
                    }
                  },
            icon: const Icon(Icons.play_arrow_rounded, size: 15),
            label: Text(context.l10n.connect, style: const TextStyle(fontSize: 10),
            ),
            style: TextButton.styleFrom(
              minimumSize: Size.zero,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          ),
        ],
      ),
    );
  }

  void _focusTerminalWithoutKeyboard(String id) {
    if (app.activeTerminalTabId != id ||
        app.terminalTabFor(id)?.liveTerminalTransport == null) {
      return;
    }
    final view = _viewKeyFor(id).currentState;
    if (view != null) {
      view.requestFocusWithoutKeyboard();
    } else {
      _focusNodeFor(id).requestFocus();
    }
  }

  void _requestTerminalKeyboard(String id, {bool fromUserGesture = false}) {
    final focusNode = _focusNodeFor(id);
    final viewKey = _viewKeyFor(id);
    if (app.activeTerminalTabId != id ||
        app.terminalTabFor(id)?.liveTerminalTransport == null) {
      return;
    }
    if (fromUserGesture && focusNode.hasFocus) {
      // If connection autofocus has already placed focus, show the existing
      // Web TextInput connection on the pointer/semantic event stack itself.
      viewKey.currentState?.requestKeyboard();
    }
    focusNode.requestFocus();
    void openWhenFocused() {
      if (!mounted ||
          app.activeTerminalTabId != id ||
          app.terminalTabFor(id)?.liveTerminalTransport == null ||
          !focusNode.hasFocus) {
        return;
      }
      viewKey.currentState?.requestKeyboard();
    }

    if (fromUserGesture) {
      // FocusManager applies the request in a microtask. Open TextInput in the
      // same browser activation task so WebKit/Chromium allow the editable host
      // to attach and receive subsequent hardware keyboard events.
      scheduleMicrotask(() {
        if (focusNode.hasFocus && app.activeTerminalTabId == id) {
          openWhenFocused();
        } else {
          WidgetsBinding.instance.addPostFrameCallback(
            (_) => openWhenFocused(),
          );
        }
      });
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => openWhenFocused());
  }

  Future<void> _showTerminalCommandSuggestions(TerminalTabSession tab) async {
    if (tab.connection == null ||
        tab.closed ||
        app.activeTerminalTabId != tab.id) {
      return;
    }
    var queryText = '';
    String? selectedCommand;
    selectedCommand = await showAppDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          final suggestions = app.terminalCommandSuggestionsFor(
            tab.id,
            queryText,
          );
          return AlertDialog(
            scrollable: true,
            key: const ValueKey('terminal-command-suggestions-dialog'),
            title: Text(context.l10n.commandSuggestions),
            content: SizedBox(
              width: appDialogWidth(context, 620),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    context.l10n.searchThisHostsCompletedCommandsPlain),
                  const SizedBox(height: 12),
                  TextField(
                    textAlignVertical: TextAlignVertical.center,
                    key: const ValueKey('terminal-command-suggestion-query'),
                    autofocus: true,
                    onChanged: (value) =>
                        setDialogState(() => queryText = value),
                    decoration: InputDecoration(
                      labelText: context.l10n.filterCommands,
                      prefixIcon: const Icon(Icons.search),
                    ),
                  ),
                  const SizedBox(height: 10),
                  if (queryText.trim().isEmpty)
                    Text(context.l10n.typeACommandFragmentToSee)
                  else if (suggestions.isEmpty)
                    Text(context.l10n.noMatchingSingleLineCommands)
                  else ...[
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(context.l10n.countSuggestions(suggestions.length),
                      ),
                    ),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 180),
                      // The dialog scrolls and asks for intrinsic sizes, which
                      // a lazy list has not.
                      child: SingleChildScrollView(
                        child: Column(children: [
                          for (
                            var index = 0;
                            index < suggestions.length;
                            index++
                          )
                            ListTile(
                              key: ValueKey(
                                'terminal-command-suggestion-$index',
                              ),
                              dense: true,
                              title: Text(
                                suggestions[index],
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontFamily: 'monospace'),
                              ),
                              onTap: () => Navigator.pop(
                                dialogContext,
                                suggestions[index],
                              ),
                            ),
                        ]),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: Text(context.l10n.close),
              ),
            ],
          );
        },
      ),
    );
    if (!mounted || selectedCommand == null) return;
    if (!app.insertTerminalCommandSuggestionFor(tab.id, selectedCommand)) {
      _snack(
        context,
        context.l10n.theTerminalChangedBeforeTheSuggestion,
        error: true,
      );
      return;
    }
    _requestTerminalKeyboard(tab.id, fromUserGesture: true);
  }

  KeyEventResult _handleTerminalKeyEvent(String tabId, KeyEvent event) {
    final windowResult = handleNewWindowKeyEvent(context, event);
    if (windowResult == KeyEventResult.handled) return windowResult;
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    return dispatchTerminalShortcut(
      bindings: app.terminalShortcutBindings,
      logicalKey: event.logicalKey,
      controlPressed: HardwareKeyboard.instance.isControlPressed,
      metaPressed: HardwareKeyboard.instance.isMetaPressed,
      altPressed: HardwareKeyboard.instance.isAltPressed,
      shiftPressed: HardwareKeyboard.instance.isShiftPressed,
      platform: defaultTargetPlatform,
      onAction: (action) {
        final tab = app.terminalTabFor(tabId);
        if (tab == null || tab.connection == null) return;
        switch (action) {
          case TerminalShortcutAction.search:
            toggleSearchField(tab);
          case TerminalShortcutAction.searchNext:
            final search = _terminalSearches[tabId];
            if (!_tools.open || search == null) {
              _openTerminalSearch(tab);
            } else {
              search.nextMatch();
            }
          case TerminalShortcutAction.searchPrevious:
            final search = _terminalSearches[tabId];
            if (!_tools.open || search == null) {
              _openTerminalSearch(tab);
            } else {
              search.previousMatch();
            }
          case TerminalShortcutAction.disconnect:
            unawaited(app.disconnectTerminalTab(tabId));
        }
      },
    );
  }

  Future<void> _showShellIntegration(TerminalTabSession tab) async {
    unawaited(app.loadShellHistorySyncPreference().catchError((Object _) {}));
    var enabled = app.shellIntegrationActiveFor(tab.id);
    var syncBusy = false;
    String? bootstrapCommand;
    String? copyError;
    String? syncError;
    await showAppDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Semantics(
            header: true,
            child: Text(
              enabled ? context.l10n.commandHistory : context.l10n.enableBashIntegration,
              semanticsLabel: enabled
                  ? context.l10n.commandHistory
                  : context.l10n.enableBashIntegration,
            ),
          ),
          content: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: appDialogWidth(context, 560), maxHeight: 560,
            ),
            child: SizedBox(
              width: appDialogWidth(context, 560),
              child: AnimatedBuilder(
                animation: app,
                builder: (context, _) {
                  final history = app
                      .shellIntegrationHistoryFor(tab.id)
                      .reversed
                      .toList(growable: false);
                  final emptyHistoryLabel = enabled
                      ? context.l10n.noCommandEventsReceivedYetPaste
                      : context.l10n.commandsAppearHereAfterTheHook;
                  final hasActiveVault = app.activeVault != null;
                  final syncEnabled = app.shellHistorySyncEnabled;
                  return SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          enabled
                              ? context.l10n.theOptInRemoteBashHook
                              : context.l10n.thisIsOptInAndBash,
                        ),
                        const SizedBox(height: 12),
                        appSwitchListTile(
                          context,
                          key: const ValueKey('shell-history-vault-sync'),
                          contentPadding: EdgeInsets.zero,
                          value: syncEnabled,
                          onChanged: syncBusy || !hasActiveVault
                              ? null
                              : (value) async {
                                  if (value) {
                                    final confirmed = await showAppDialog<bool>(
                                      context: dialogContext,
                                      builder: (confirmationContext) =>
                                          AlertDialog(
                                            title: Text(
                                              context.l10n.syncCommandHistoryToThisVault,
                                            ),
                                            content: Text(
                                              context.l10n.enablingSyncUploadsUpTo500,
                                            ),
                                            actions: [
                                              TextButton(
                                                onPressed: () => Navigator.pop(
                                                  confirmationContext,
                                                  false,
                                                ),
                                                child: Text(context.l10n.cancel2,
                                                ),
                                              ),
                                              FilledButton(
                                                onPressed: () => Navigator.pop(
                                                  confirmationContext,
                                                  true,
                                                ),
                                                child: Text(
                                                  context.l10n.enableVaultSync,
                                                ),
                                              ),
                                            ],
                                          ),
                                    );
                                    if (confirmed != true ||
                                        !dialogContext.mounted) {
                                      return;
                                    }
                                  }

                                  setDialogState(() {
                                    syncBusy = true;
                                    syncError = null;
                                  });
                                  try {
                                    await app.setShellHistorySyncEnabled(value);
                                    if (dialogContext.mounted) {
                                      setDialogState(() {
                                        syncBusy = false;
                                      });
                                    }
                                  } on Object {
                                    if (dialogContext.mounted) {
                                      setDialogState(() {
                                        syncBusy = false;
                                        syncError = value
                                            ? context.l10n.couldNotEnableVaultHistorySync
                                            : context.l10n.couldNotTurnOffVaultHistory;
                                      });
                                    }
                                  }
                                },
                          title: Text(context.l10n.syncCommandHistoryToVault),
                          subtitle: Text(
                            !hasActiveVault
                                ? context.l10n.selectAnActiveVaultBeforeEnabling
                                : syncEnabled
                                ? context.l10n.encryptedWithTheActiveVaultKey
                                : context.l10n.offByDefaultEnablingUploadsUp,
                          ),
                        ),
                        if (syncBusy)
                          const Padding(
                            padding: EdgeInsets.only(left: 12, bottom: 8),
                            child: LinearProgressIndicator(),
                          ),
                        if (syncError != null)
                          Padding(
                            padding: const EdgeInsets.only(left: 12, bottom: 8),
                            child: Text(
                              syncError!,
                              style: TextStyle(color: context.palette.red),
                            ),
                          ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: Text(
                            context.l10n.clearLocalHistoryOnlyRemovesThis,
                            style: TextStyle(
                              color: context.palette.muted,
                              fontSize: 12,
                            ),
                          ),
                        ),
                        if (bootstrapCommand != null) ...[
                          const SizedBox(height: 10),
                          Text(
                            context.l10n.copiedPasteThisCommandIntoThe,
                            style: TextStyle(
                              color: context.palette.muted,
                              fontSize: 12,
                            ),
                          ),
                          const SizedBox(height: 4),
                          SelectableText(
                            bootstrapCommand!,
                            maxLines: 3,
                            style: const TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 11,
                            ),
                          ),
                        ],
                        if (copyError != null) ...[
                          const SizedBox(height: 8),
                          Text(
                            copyError!,
                            style: TextStyle(color: context.palette.red),
                          ),
                        ],
                        const SizedBox(height: 12),
                        if (history.isEmpty)
                          Semantics(
                            container: true,
                            label: emptyHistoryLabel,
                            child: Text(
                              emptyHistoryLabel,
                              semanticsLabel: emptyHistoryLabel,
                              style: TextStyle(color: context.palette.muted),
                            ),
                          )
                        else ...[
                          Text(
                            '${history.length} recent command${history.length == 1 ? '' : 's'}',
                            style: TextStyle(
                              color: context.palette.muted,
                              fontSize: 12,
                            ),
                          ),
                          const SizedBox(height: 6),
                          SizedBox(
                            height: 300,
                            child: ListView.separated(
                              itemCount: history.length,
                              separatorBuilder: (_, _) =>
                                  const Divider(height: 1),
                              itemBuilder: (context, index) {
                                final command = history[index];
                                final completedAt = DateFormat('HH:mm:ss')
                                    .format(command.completedAt.toLocal());
                                final exitLabel =
                                    context.l10n.exitExitstatusCompletedat(command.exitStatus, completedAt,
                                    );
                                return Padding(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 7,
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Semantics(
                                        container: true,
                                        explicitChildNodes: true,
                                        label: command.command,
                                        child: SelectableText(
                                          command.command,
                                          semanticsLabel: command.command,
                                          style: const TextStyle(
                                            fontFamily: 'monospace',
                                            fontSize: 12,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 3),
                                      Semantics(
                                        container: true,
                                        explicitChildNodes: true,
                                        label: exitLabel,
                                        child: Text(
                                          exitLabel,
                                          semanticsLabel: exitLabel,
                                          style: TextStyle(
                                            color: command.exitStatus == 0
                                                ? context.palette.muted
                                                : context.palette.red,
                                            fontSize: 10,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                              },
                            ),
                          ),
                        ],
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(context.l10n.close),
            ),
            if (app.shellIntegrationHistoryFor(tab.id).isNotEmpty)
              TextButton(
                onPressed: () async {
                  try {
                    await app.clearTerminalShellHistoryFor(tab.id);
                    if (dialogContext.mounted) setDialogState(() {});
                  } on Object {
                    if (dialogContext.mounted) {
                      setDialogState(() {
                        copyError =
                            context.l10n.couldNotClearThisHostsLocal;
                      });
                    }
                  }
                },
                child: Text(context.l10n.clearThisHostsLocalHistory),
              ),
            if (enabled)
              TextButton(
                onPressed: () {
                  app.disableShellIntegrationFor(tab.id);
                  setDialogState(() {
                    enabled = false;
                    bootstrapCommand = null;
                  });
                },
                child: Text(context.l10n.stopLocalCapture),
              )
            else if (tab.connection != null)
              FilledButton.icon(
                onPressed: () async {
                  try {
                    final command = app.enableShellIntegrationFor(tab.id);
                    await Clipboard.setData(ClipboardData(text: command));
                    setDialogState(() {
                      enabled = true;
                      bootstrapCommand = command;
                      copyError = null;
                    });
                  } catch (_) {
                    app.disableShellIntegrationFor(tab.id);
                    setDialogState(() {
                      copyError = context.l10n.couldNotCopyTheSetupCommand;
                    });
                  }
                },
                icon: const Icon(Icons.copy, size: 16),
                label: Text(context.l10n.enableAndCopy),
              ),
          ],
        ),
      ),
    );
  }

  void _openTerminalTools(
    TerminalTabSession tab,
    TerminalToolsSection section,
  ) {
    app.activateTerminalTab(tab.id);
    _focusNodeFor(tab.id).unfocus();
    _openTerminalSearch(tab);
    setState(() => _tools.show(section));
  }

  Widget _terminalToolsLayout(TerminalTabSession tab, Widget child) {
    final search = _searchFor(tab);
    if (_tools.open && _searchTarget != tab.id) {
      final previous = _terminalSearches[_searchTarget];
      _searchTarget = tab.id;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (previous != _terminalSearches[_searchTarget]) previous?.clearQuery();
        if (!_tools.open || _searchTarget != tab.id) return;
        search.updateQuery(_tools.query.text);
      });
    }
    return TerminalToolsLayout(
      child: child,
      sidebar: _tools.open
          // The sidebar works on this tab's session: for the MCP ui_*
          // tools it belongs to that session's machine, like the pane.
          ? McpUiScope.frame(
              tab.id,
              child: TerminalToolsSidebar(
              key: const ValueKey('workspace-terminal-tools'),
              section: _tools.section,
              showQuery: _tools.showQuery,
              onSection: (section) => setState(() => _tools.show(section)),
              onClose: _closeTerminalSearch,
              query: _tools.query,
              queryFocus: _tools.focus,
              onQuery: search.updateQuery,
              searchStatus: search.matchCountLabel,
              previous: search.matches.isEmpty ? null : search.previousMatch,
              next: search.matches.isEmpty ? null : search.nextMatch,
              searchHistory: _tools.history,
              onSearchKey: (_, event) => _handleTerminalKeyEvent(tab.id, event),
              loadCommands: () async => terminalQuickCommands(app.snippets),
              editCommand: (existing) async {
                final draft = await editTerminalQuickCommand(
                  context,
                  existing: existing,
                );
                if (draft == null ||
                    !mounted ||
                    tab.closed ||
                    app.workspaceLocked)
                  return;
                final original = app.snippets
                    .where((s) => s.id == draft.id)
                    .firstOrNull;
                if (existing != null &&
                    (original == null ||
                        original.body != existing.command ||
                        terminalQuickCommands([original]).isEmpty))
                  {
throw StateError(context.l10n.snippetChanged);
}
                await app.saveSnippet(
                  updateTerminalQuickCommand(original, draft),
                );
              },
              deleteCommand: (item) async {
                final original = app.snippets
                    .where((s) => s.id == item.id)
                    .firstOrNull;
                if (original != null) await app.deleteSnippet(original);
              },
              history: () => [
                for (final command
                    in app.shellIntegrationHistoryFor(tab.id).reversed)
                  TerminalCommandItem(
                    id: '${command.commandId}-${command.completedAt.microsecondsSinceEpoch}',
                    title:
                        context.l10n.tolocalExitExitstatus(command.completedAt.toLocal(), command.exitStatus,
                      ),
                    command: command.command,
                  ),
              ],
              historyChanges: app,
              onInsert: (command) {
                if (!isSafeTerminalCommand(command) ||
                    app.activeTerminalTabId != tab.id ||
                    tab.closed ||
                    tab.state != 'connected' ||
                    app.workspaceLocked)
                  return false;
                app.sendTerminalInputFor(tab.id, command);
                _requestTerminalKeyboard(tab.id, fromUserGesture: true);
                return true;
              },
              onConfigureHistory: () => _showShellIntegration(tab),
              onClearHistory: () => app.clearTerminalShellHistoryFor(tab.id),
              historyNotice: () => app.shellIntegrationActiveFor(tab.id)
                  ? null
                  : context.l10n.completedCommandsAreRecordedAfterEnabling2,
            ),
            )
          : null,
    );
  }

  void _openTerminalSearch(TerminalTabSession tab) {
    _searchFor(tab);
    setState(() => _tools.show(TerminalToolsSection.search));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _tools.open && _tools.showQuery &&
          _tools.section == TerminalToolsSection.search) _tools.focus.requestFocus();
    });
  }

  /// Binds the shared forwarding dialog to this tab's Host inside the Vault
  /// that was active when it opened. Profiles persist through the normal
  /// encrypted Host save path; the runtime follows the tab's live connection.
  Future<void> _openPortForwarding(TerminalTabSession tab) async {
    final hostId = tab.host?.id;
    final vaultId = app.activeVault?.id;
    bool inScope() =>
        hostId != null && vaultId != null && app.activeVault?.id == vaultId;
    await showSshPortForwardingDialog(
      context,
      hostName: tab.host?.name ?? 'SSH',
      changes: app,
      storageDescription:
          context.l10n.profilesAreEncryptedInsideThisHost,
      // Forwards belong to the Host's SSH endpoint.
      profiles: () => inScope()
          ? app.hosts
                .where((host) => host.id == hostId)
                .firstOrNull
                ?.tryForProtocol(HostProtocol.ssh)
                ?.portForwardProfiles
          : null,
      saveProfiles: (profiles) {
        if (!inScope()) {
          throw StateError(context.l10n.theVaultChangedReopenPortForwarding);
        }
        return app.saveHostPortForwardProfiles(
          hostId: hostId!,
          profiles: profiles,
        );
      },
      manager: () => tab.closed || tab.state != 'connected'
          ? null
          : tab.connection?.portForwards,
      canEdit: () => inScope() && app.activeVault?.canWrite == true,
      readOnlyReason: context.l10n.youHaveReadOnlyAccessTo,
      describeSaveError: (_) =>
          context.l10n.couldNotSaveForwardingSettingsSync,
    );
    // Menu labels show the running count; refresh them after the dialog.
    if (mounted) setState(() {});
  }

  void _closeTerminalSearch() {
    _terminalSearches[_searchTarget]?.clearQuery();
    _searchTarget = null;
    setState(_tools.close);
  }

  void _pruneClosedTerminalState() {
    final openIds = app.terminalTabs.map((tab) => tab.id).toSet();
    for (final id in _terminalFocusNodes.keys.toList()) {
      if (!openIds.contains(id)) _terminalFocusNodes.remove(id)?.dispose();
    }
    _terminalViewKeys.removeWhere((id, _) => !openIds.contains(id));
    _focusedAndroidTerminalTabs.removeWhere((id) => !openIds.contains(id));
    for (final id in _terminalSearches.keys.toList()) {
      if (!openIds.contains(id)) _terminalSearches.remove(id)?.dispose();
    }
  }
}

/// A staged saved layout with nothing connected yet is what the session
/// area shows: its preview, with one connect button per pane.
class _StagedWorkspacePreview extends StatelessWidget {
  const _StagedWorkspacePreview({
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
/// [_StagedWorkspacePreview] instead, so the two never appear together.
class _StagedWorkspaceBar extends StatelessWidget {
  const _StagedWorkspaceBar({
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
        Icon(
          Icons.lock_outline_rounded,
          size: 15,
          color: context.palette.teal),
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
                    _snack(context, app.friendlyError(error), error: true);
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
              ? context.l10n.disconnectedDirectionlabelFirstpercentSecondpercentPanecountPanes(directionLabel, firstPercent, secondPercent, paneCount,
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
                                        _snack(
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
                                    ? context.l10n.tabValuevalueMissingHost(index + 1,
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
                    )),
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
    return _SplitWorkspaceLayoutPreview(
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
                  _snack(context, app.friendlyError(error), error: true);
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
            color: _blockFill(context),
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
                              context.l10n.paneValuevalueValuevalue2(index + 1, host?.name ?? context.l10n.missingHost,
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

class _TerminalSearchSession {
  _TerminalSearchSession(this.terminal, {required this.onChanged}) {
    terminal.addListener(_onTerminalChanged);
  }

  static const _currentHighlightColor = Color(0xFF8A6620);
  static const _matchHighlightColor = Color(0xFF514A2F);

  final Terminal terminal;
  final VoidCallback onChanged;
  final controller = TerminalController();
  final scrollController = ScrollController();
  String _query = '';
  List<TerminalSearchMatch> matches = const [];
  final List<TerminalHighlight> _matchHighlights = [];
  int selectedIndex = -1;
  bool _resultsTruncated = false;
  bool _isSearching = false;
  bool _queryTooLong = false;
  TerminalHighlight? _selectedHighlight;
  Timer? _refreshTimer;

  /// True while a refresh is owed to the user's own query. Only that refresh
  /// scrolls to the selected hit: refreshes caused by new terminal output keep
  /// the hits current but leave the scroll position alone, otherwise a
  /// terminal that keeps printing would pull the view back to the selected
  /// hit every time the user scrolls away from it.
  bool _revealAfterRefresh = false;

  String get matchCountLabel => terminalSearchCountLabel(
    matchCount: matches.length,
    selectedIndex: selectedIndex,
    truncated: _resultsTruncated,
    searching: _isSearching,
    queryTooLong: _queryTooLong,
  );

  void updateQuery(String value) {
    _query = value;
    _refreshTimer?.cancel();
    _queryTooLong = false;
    _revealAfterRefresh = value.isNotEmpty;
    if (value.isEmpty) {
      _isSearching = false;
      _resultsTruncated = false;
      matches = const [];
      selectedIndex = -1;
      _clearHighlights();
      onChanged();
      return;
    }

    _isSearching = true;
    matches = const [];
    selectedIndex = -1;
    _clearHighlights();
    onChanged();
    _refreshTimer = Timer(const Duration(milliseconds: 160), _refreshMatches);
  }

  void _onTerminalChanged() {
    if (_query.isEmpty) return;
    _refreshTimer ??= Timer(const Duration(milliseconds: 120), _refreshMatches);
  }

  void _refreshMatches() {
    _refreshTimer = null;
    final reveal = _revealAfterRefresh;
    _revealAfterRefresh = false;
    final result = searchTerminalBuffer(terminal, _query);
    matches = result.matches;
    _resultsTruncated = result.truncated;
    _queryTooLong = result.queryTooLong;
    _isSearching = false;
    selectedIndex = refreshedSearchIndex(matches, _selectedHighlight?.p1);
    _paintMatches();
    onChanged();
    if (reveal && matches.isNotEmpty) _revealSelectedMatch();
  }

  void nextMatch() {
    if (matches.isEmpty) return;
    selectedIndex = (selectedIndex + 1) % matches.length;
    _paintSelectedMatch();
    _revealSelectedMatch();
    onChanged();
  }

  void previousMatch() {
    if (matches.isEmpty) return;
    selectedIndex = (selectedIndex - 1 + matches.length) % matches.length;
    _paintSelectedMatch();
    _revealSelectedMatch();
    onChanged();
  }

  void _paintSelectedMatch() {
    _selectedHighlight?.dispose();
    _selectedHighlight = null;
    if (selectedIndex < 0 || selectedIndex >= matches.length) return;
    final match = matches[selectedIndex];
    final buffer = terminal.buffer;
    if (match.start.y >= buffer.lines.length ||
        match.end.y >= buffer.lines.length) {
      return;
    }
    _selectedHighlight = controller.highlight(
      p1: buffer.createAnchorFromOffset(match.start),
      p2: buffer.createAnchorFromOffset(match.end),
      color: _currentHighlightColor,
    );
  }

  void _paintMatches() {
    _clearHighlights();
    final buffer = terminal.buffer;
    for (final match in matches) {
      if (match.start.y >= buffer.lines.length ||
          match.end.y >= buffer.lines.length) {
        continue;
      }
      _matchHighlights.add(
        controller.highlight(
          p1: buffer.createAnchorFromOffset(match.start),
          p2: buffer.createAnchorFromOffset(match.end),
          color: _matchHighlightColor,
        ),
      );
    }
    // The selected range is painted after all normal hit ranges, so its
    // stronger color remains visible while the other hits stay highlighted.
    _paintSelectedMatch();
  }

  void _clearHighlights() {
    _selectedHighlight?.dispose();
    _selectedHighlight = null;
    for (final highlight in _matchHighlights) {
      highlight.dispose();
    }
    _matchHighlights.clear();
  }

  void _revealSelectedMatch() {
    if (selectedIndex < 0 || selectedIndex >= matches.length) return;
    final row = matches[selectedIndex].start.y;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!scrollController.hasClients) return;
      final position = scrollController.position;
      final totalHeight = position.maxScrollExtent + position.viewportDimension;
      final rowCount = terminal.buffer.lines.length;
      if (rowCount == 0) return;
      final rowHeight = totalHeight / rowCount;
      final target = (row * rowHeight - position.viewportDimension / 2).clamp(
        0.0,
        position.maxScrollExtent,
      );
      scrollController.jumpTo(target);
    });
  }

  void clearQuery() {
    _refreshTimer?.cancel();
    _refreshTimer = null;
    _query = '';
    matches = const [];
    selectedIndex = -1;
    _resultsTruncated = false;
    _isSearching = false;
    _queryTooLong = false;
    _revealAfterRefresh = false;
    _clearHighlights();
  }

  void dispose() {
    _refreshTimer?.cancel();
    terminal.removeListener(_onTerminalChanged);
    clearQuery();
    controller.dispose();
    scrollController.dispose();
  }
}

class _TerminalWelcome extends StatelessWidget {
  const _TerminalWelcome({this.errorMessage});
  final String? errorMessage;

  // Welcome ⇄ connection-failed swap replays a short fade + 4 px lift so the
  // error reads as a new state; the panel holds no session or input.
  @override
  Widget build(BuildContext context) => MotionEntrance(
    trigger: errorMessage == null,
    duration: MotionDurations.standard,
    offset: const Offset(0, 4),
    child: _content(context),
  );

  Widget _content(BuildContext context) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 58,
          height: 58,
          decoration: BoxDecoration(
            color: context.palette.lime.withValues(alpha: .1),
            borderRadius: BorderRadius.circular(
              AppDensity.of(context).radiusLg,
            ),
          ),
          child: Icon(
            Icons.terminal_rounded,
            size: 29,
            color: context.palette.lime,
          ),
        ),
        const SizedBox(height: 16),
        Text(
          errorMessage == null
              ? currentL10n.secureTerminalWorkspace
              : currentL10n.sshConnectionFailed,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
        if (errorMessage != null) ...[
          const SizedBox(height: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Text(
                errorMessage!,
                textAlign: TextAlign.center,
                style: TextStyle(color: context.palette.red, height: 1.45),
              ),
            ),
          ),
        ],
      ],
    ),
  );
}

class _SyncSettingsSection extends StatelessWidget {
  const _SyncSettingsSection({required this.app, this.localImport});

  final AppController app;
  final LocalVaultImport? localImport;

  /// The whole LocalVault import UI; the import runs in the background.
  Widget _localVaultImport(LocalVaultImport import) => LocalVaultImportCard(
    import: import,
    insecureServerOrigin: app.insecureServerOrigin,
  );

  /// What the summary says under the status: the problem when there is one,
  /// otherwise what the healthy state means for the user's data.
  String _summary(BuildContext context) {
    final status = app.syncDisplayStatus;
    if (status == 'records_unavailable') {
      return context.l10n.unavailablerecordcountEncryptedRecordSCouldNot(
        app.unavailableRecordCount,
      );
    }
    if (!_syncIssueIsNone(status)) return _syncIssueHint(status);
    if (status == 'not_verified') return context.l10n.syncHealthNotVerifiedHint;
    if (status == 'syncing' || app.syncing) {
      return context.l10n.syncHealthSyncingNow;
    }
    if (status == 'read_only' || status == 'deletion_pending') {
      return context.l10n.syncHealthReadOnlyHint;
    }
    if (app.pendingCount > 0) {
      return context.l10n.syncHealthChangesWaiting(app.pendingCount);
    }
    if (app.unresolvedConflictCount > 0) {
      return context.l10n.syncConflictsCaption;
    }
    return context.l10n.syncHealthChangesApplied;
  }

  String _title(BuildContext context) {
    final status = app.syncDisplayStatus;
    if (status == 'idle' &&
        app.pendingCount == 0 &&
        app.unresolvedConflictCount == 0) {
      return context.l10n.syncIncrementalComplete;
    }
    if (status == 'idle' && app.pendingCount == 0) {
      return context.l10n.syncConflictsPending;
    }
    return _statusLabel(status);
  }

  List<Widget> _actions(BuildContext context) => [
    if (app.syncStatus != 'snapshot_too_large')
      Tooltip(
        message: context.l10n.syncRebuildLocalCacheHint,
        child: OutlinedButton.icon(
          key: const ValueKey('sync_rebuild_local_cache'),
          onPressed:
              app.syncing ||
                  app.snapshotRecoveryActive ||
                  app.databaseRecoveryRequired ||
                  app.vaultMembershipBusy ||
                  app.workspaceLocked
              ? null
              : app.recoverFromSnapshot,
          icon: app.snapshotRecoveryActive
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.restore_rounded),
          label: Text(
            app.snapshotRecoveryActive
                ? context.l10n.rebuildingSnapshot2
                : app.syncStatus == 'resnapshot_required'
                ? context.l10n.rebuildSnapshot
                : context.l10n.syncRebuildLocalCache,
          ),
        ),
      ),
    FilledButton.icon(
      onPressed:
          app.databaseRecoveryRequired ||
              app.syncStatus == 'snapshot_too_large' ||
              app.syncing ||
              app.snapshotRecoveryActive
          ? null
          : () => _runSyncFromUi(app),
      icon: const Icon(Icons.sync_rounded),
      label: Text(
        app.syncStatus == 'snapshot_too_large'
            ? context.l10n.snapshotLimitReached
            : app.databaseRecoveryRequired
            ? app.syncing
                  ? context.l10n.recoveryRequiredSyncing
                  : context.l10n.recoveryRequired
            : app.syncing
            ? context.l10n.syncSettingsSyncingNow
            : context.l10n.syncNow,
      ),
    ),
  ];

  List<Widget> _notices(BuildContext context) {
    final palette = context.palette;
    return [
      if (kIsWeb && app.pendingCount > 0)
        BrowserStorageStatusCard(pendingCount: app.pendingCount),
      if (app.snapshotRecoveryActive ||
          app.syncStatus == 'resnapshot_required' ||
          app.syncStatus == 'snapshot_too_large')
        PageNotice(
          icon: app.snapshotRecoveryActive
              ? Icons.sync_rounded
              : Icons.warning_amber_rounded,
          tone: palette.orange,
          message: app.snapshotRecoveryActive
              ? context.l10n.snapshotVerificationIsInProgressLocal
              : app.syncStatus == 'snapshot_too_large'
              ? context.l10n.thisSnapshotExceedsThisClientsLimit
              : context.l10n.theSyncCursorExpiredOrThe,
        ),
      if (app.activeVault?.status == 'deleting' ||
          app.syncStatus == 'deletion_pending')
        PageNotice(
          icon: Icons.lock_clock_outlined,
          tone: palette.orange,
          message: context.l10n.vaultIsInItsDeletionGrace(app.pendingCount),
        ),
      if (app.unavailableRecordCount > 0 &&
          app.syncDisplayStatus != 'records_unavailable')
        PageNotice(
          icon: Icons.warning_amber_rounded,
          tone: palette.orange,
          message: context.l10n.unavailablerecordcountEncryptedRecordSCouldNot(
            app.unavailableRecordCount,
          ),
        ),
    ];
  }

  /// Concurrent edits merge on their own. The few that cannot (a host key
  /// trust decision, a draft the server cleaned up, a branch another device
  /// left) are listed here, and only while there are any.
  List<Widget> _conflicts(BuildContext context) {
    final count = app.openConflicts.length + app.openFeedConflictItems.length;
    if (count == 0) return const [];
    final theme = Theme.of(context);
    return [
      SectionHeader(
        title: context.l10n.openConflicts,
        trailing: CountTag(label: '$count', tone: context.palette.orange),
      ),
      Theme(
        data: theme.copyWith(
          cardTheme: theme.cardTheme.copyWith(
            margin: const EdgeInsets.only(bottom: 10),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final conflict in app.openConflicts)
              _ConflictCard(app: app, conflict: conflict),
            for (final item in app.openFeedConflictItems)
              _ConflictFeedCard(app: app, item: item),
          ],
        ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final import = localImport;
    if (app.activeVault == null) {
      return import == null
          ? const SizedBox.shrink()
          : _localVaultImport(import);
    }

    final lastSync = app.lastSuccessfulSyncAt?.toLocal();
    final displayStatus = app.syncDisplayStatus;
    final conflicts = _conflicts(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        RelativeTimeTicker(
          builder: (context, now) => StatusHero(
            icon: _syncIcon(displayStatus),
            tone: _syncColor(context, displayStatus),
            busy:
                displayStatus != 'offline' &&
                (app.syncing || app.snapshotRecoveryActive),
            title: _title(context),
            description: _summary(context),
            facts: [
              HeroFact(
                icon: Icons.folder_outlined,
                label: context.l10n.currentVault2,
                value: app.currentVaultName,
              ),
              if (!_syncIssueIsNone(displayStatus) &&
                  displayStatus != 'records_unavailable')
                HeroFact(
                  icon: Icons.report_gmailerrorred_outlined,
                  label: context.l10n.issueCategory,
                  value: _syncIssueCategoryLabel(displayStatus),
                  tone: _syncColor(context, displayStatus),
                ),
              HeroFact(
                icon: Icons.history_rounded,
                label: context.l10n.lastSuccessfulSync,
                value: lastSync == null
                    ? context.l10n.syncSettingsNever
                    : _syncRelativeTime(context, lastSync, now),
                tooltip: lastSync == null
                    ? null
                    : DateFormat.yMMMd(currentL10n.localeName).add_jm().format(lastSync),
              ),
            ],
            actions: _actions(context),
          ),
        ),
        for (final notice in _notices(context)) ...[
          const SizedBox(height: 10),
          notice,
        ],
        if (conflicts.isNotEmpty) ...[const SizedBox(height: 24), ...conflicts],
        if (import != null)
          ListenableBuilder(
            listenable: import,
            builder: (context, _) => _importHasWork(import)
                ? Padding(
                    padding: const EdgeInsets.only(top: 14),
                    child: _localVaultImport(import),
                  )
                : const SizedBox.shrink(),
          ),
      ],
    );
  }

  /// With a Vault open the import card only appears when there is a local
  /// profile to import, an import running, or a problem to act on.
  static bool _importHasWork(LocalVaultImport import) =>
      import.storageRecoveryRequired ||
      import.progress != null ||
      import.profiles.isNotEmpty ||
      (import.loaded && import.listFailed);
}

/// What the user can expect or do in an issue [status] (see
/// [_syncIssueIsNone]); the category itself is shown beside it.
String _syncIssueHint(String status) => switch (status) {
  'auth_required' => currentL10n.syncHintSignIn,
  'revoked' => currentL10n.syncHintRevoked,
  'offline' => currentL10n.syncHintOffline,
  'retry_wait' => currentL10n.syncHintRetry,
  'resnapshot_required' ||
  'snapshot_recovering' => currentL10n.syncHintSnapshot,
  'snapshot_too_large' => currentL10n.syncHintSnapshotTooLarge,
  'epoch_update_required' => currentL10n.syncHintKeyUpdate,
  _ => currentL10n.syncHintError,
};

/// "Just now", "5 minutes ago", "3 hours ago"; older times as a date.
String _syncRelativeTime(BuildContext context, DateTime at, DateTime now) {
  final age = now.difference(at);
  if (age.isNegative || age.inSeconds < 60) return context.l10n.syncJustNow;
  if (age.inMinutes < 60) return context.l10n.syncMinutesAgo(age.inMinutes);
  if (age.inHours < 24) return context.l10n.syncHoursAgo(age.inHours);
  return DateFormat.yMMMd(currentL10n.localeName).add_jm().format(at);
}

class _ConflictFeedCard extends StatefulWidget {
  const _ConflictFeedCard({required this.app, required this.item});

  final AppController app;
  final ConflictFeedReviewItem item;

  @override
  State<_ConflictFeedCard> createState() => _ConflictFeedCardState();
}

class _HostSecurityConflictMergeAction extends StatefulWidget {
  const _HostSecurityConflictMergeAction({
    required this.app,
    required this.conflictId,
    required this.enabled,
  });

  final AppController app;
  final String conflictId;
  final bool enabled;

  @override
  State<_HostSecurityConflictMergeAction> createState() =>
      _HostSecurityConflictMergeActionState();
}

class _HostSecurityConflictMergeActionState
    extends State<_HostSecurityConflictMergeAction> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
    key: const ValueKey('host-security-merge-open'),
    onPressed: widget.enabled && !_busy ? _open : null,
    icon: _busy
        ? const SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : const Icon(Icons.security_rounded, size: 16),
    label: Text(context.l10n.reviewHostConnectionSettings),
  );

  Future<void> _open() async {
    if (_busy || !widget.enabled) return;
    setState(() => _busy = true);
    try {
      final preview = await widget.app.loadHostSecurityConflictMergePreview(
        conflictId: widget.conflictId,
      );
      if (!mounted) return;
      if (preview == null) {
        _snack(
          context,
          context.l10n.thisHostConflictHasNoSafely,
          error: true);
        return;
      }
      final merged = await showAppDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) =>
            _HostSecurityConflictMergeDialog(app: widget.app, preview: preview),
      );
      if (merged == true && mounted) {
        _snack(
          context,
          context.l10n.hostConnectionSettingsReviewedAndQueued);
      }
    } catch (error) {
      if (mounted) {
        _snack(
          context,
          context.l10n.unableToReviewHostConnectionSettings(
            widget.app.friendlyError(error),
          ),
          error: true,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }
}

class _ConflictFeedCardState extends State<_ConflictFeedCard> {
  bool _actionBusy = false;
  bool _mergeEligibilityLoading = false;
  bool _credentialMergeEligible = false;
  int _mergeEligibilityGeneration = 0;

  @override
  void initState() {
    super.initState();
    _refreshCredentialMergeEligibility();
  }

  @override
  void didUpdateWidget(covariant _ConflictFeedCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.conflictId != widget.item.conflictId ||
        oldWidget.item.isVerified != widget.item.isVerified ||
        oldWidget.item.isResolved != widget.item.isResolved ||
        oldWidget.item.resolutionState != widget.item.resolutionState) {
      _refreshCredentialMergeEligibility();
    }
  }

  Future<void> _refreshCredentialMergeEligibility() async {
    final generation = ++_mergeEligibilityGeneration;
    final item = widget.item;
    if (!item.isVerified ||
        item.isResolved ||
        item.resolutionState == 'pending' ||
        item.resolutionState == 'committed') {
      if (mounted) {
        setState(() {
          _mergeEligibilityLoading = false;
          _credentialMergeEligible = false;
        });
      }
      return;
    }
    if (mounted) {
      setState(() {
        _mergeEligibilityLoading = true;
        _credentialMergeEligible = false;
      });
    }
    var eligible = false;
    try {
      eligible = await widget.app.isPasswordCredentialMergeEligible(
        conflictId: item.conflictId,
      );
    } catch (_) {
      // The existing branch actions remain available if preview eligibility
      // cannot be checked. The repository/controller owns the error detail.
    }
    if (!mounted || generation != _mergeEligibilityGeneration) return;
    setState(() {
      _mergeEligibilityLoading = false;
      _credentialMergeEligible = eligible;
    });
  }

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    final item = widget.item;
    final canWrite = app.activeVault?.canWrite == true;
    final waitingForPush = item.resolutionState == 'pending';
    final waitingForResolution = item.resolutionState == 'committed';
    final needsReselect = item.resolutionState == 'reselect_required';
    final terminal = item.isResolved || item.resolutionState == 'resolved';
    final canResolve =
        canWrite &&
        item.isVerified &&
        !terminal &&
        !waitingForPush &&
        !waitingForResolution &&
        !_actionBusy;
    final isHostUpdate =
        item.branchOperation == 'update' &&
        app.hosts.any((host) => host.id == item.recordId);
    final timestamp = DateTime.tryParse(item.createdAt)?.toLocal();
    final operation = switch (item.branchOperation) {
      'create' => context.l10n.newLabel,
      'update' => context.l10n.change,
      'delete' => context.l10n.delete,
      'restore' => context.l10n.restore3,
      _ => context.l10n.unknownAction,
    };
    final keyEpoch = _safeConflictCounter(item.keyEpoch);
    final membershipVersion = _safeConflictCounter(item.membershipVersion);
    final statusText = terminal
        ? context.l10n.resolved
        : waitingForPush
        ? context.l10n.waitingForThisDeviceToSync
        : waitingForResolution
        ? context.l10n.versionCommittedWaitingForTheServer
        : needsReselect
        ? context.l10n.theCurrentVersionChangedChooseAgain
        : !item.isVerified
        ? context.l10n.branchNotVerifiedYetKeptRead
        : null;

    return Card(
      key: ValueKey('conflict-feed-${item.conflictId}'),
      margin: const EdgeInsets.only(bottom: 9),
      child: Padding(
        padding: const EdgeInsets.all(15),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  terminal ? Icons.task_alt_outlined : Icons.merge_type_rounded,
                  color: terminal ? context.palette.teal : context.palette.orange,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        app.labelForRecord(item.recordId),
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        context.l10n.branchSequenceSeqValuevalue(item.seq, timestamp == null ? item.createdAt : DateFormat.yMMMd(currentL10n.localeName).add_Hm().format(timestamp),
                        ),
                        style: TextStyle(
                          fontSize: 11,
                          color: context.palette.muted,
                        ),
                      ),
                    ],
                  ),
                ),
                _Tag(label: terminal ? context.l10n.resolved : context.l10n.serverBranch,
                ),
              ],
            ),
            const SizedBox(height: 10),
            DetailLine(
              label: context.l10n.branchVersion,
              value: item.branchRevisionId == null
                  ? context.l10n.unreadable
                  : _shortAuditId(item.branchRevisionId),
            ),
            DetailLine(
              label: context.l10n.sourceDevice,
              value: item.branchDeviceId == null
                  ? (item.isVerified ? context.l10n.unknownDevice : context.l10n.notVerifiedYet)
                  : _shortAuditId(item.branchDeviceId),
            ),
            DetailLine(label: context.l10n.branchActions, value: operation),
            if (keyEpoch != null)
              DetailLine(label: context.l10n.vaultKeyGeneration, value: keyEpoch,
              ),
            if (membershipVersion != null)
              DetailLine(label: context.l10n.membershipVersion, value: membershipVersion,
              ),
            DetailLine(
              label: context.l10n.currentServerVersion,
              value: !item.currentHeadExists
                  ? context.l10n.doesntExist
                  : item.currentHeadDeleted
                  ? context.l10n.deletedValuevalue(item.currentHeadRevisionId == null ? '' : ' · ${_shortAuditId(item.currentHeadRevisionId)}',
                    )
                  : '${item.currentHeadCommitted ? context.l10n.committed : context.l10n.notCommittedLocally}${item.currentHeadRevisionId == null ? '' : ' · ${_shortAuditId(item.currentHeadRevisionId)}'}',
            ),
            if (item.baseRevisionId != null)
              DetailLine(
                label: context.l10n.branchsOriginalBase,
                value: _shortAuditId(item.baseRevisionId),
              ),
            if (statusText != null) ...[
              const SizedBox(height: 9),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: context.palette.tinted(
                    item.isVerified
                        ? context.palette.teal
                        : context.palette.orange,
                    base: _blockFill(context),
                  ),
                  borderRadius: BorderRadius.circular(_blockRadius(context)),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      item.isVerified
                          ? Icons.info_outline_rounded
                          : Icons.gpp_bad_outlined,
                      size: 17,
                      color: item.isVerified
                          ? context.palette.teal
                          : context.palette.orange,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        statusText,
                        style: const TextStyle(fontSize: 12, height: 1.4),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: canResolve
                      ? () => _resolve(context, adoptBranch: true)
                      : null,
                  icon: _actionBusy
                      ? const Icon(Icons.pending_actions_rounded, size: 16)
                      : const Icon(Icons.download_done_rounded, size: 16),
                  label: Text(_actionBusy ? context.l10n.working : context.l10n.adoptThisBranch,
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: canResolve && item.currentHeadCommitted
                      ? () => _resolve(context, adoptBranch: false)
                      : null,
                  icon: const Icon(
                    Icons.check_circle_outline_rounded,
                    size: 16,
                  ),
                  label: Text(context.l10n.keepCurrentVersion),
                ),
                if (canResolve && _credentialMergeEligible)
                  OutlinedButton.icon(
                    key: const ValueKey('credential-merge-open'),
                    onPressed: () => _openCredentialMerge(context),
                    icon: const Icon(Icons.merge_rounded, size: 16),
                    label: Text(context.l10n.mergePasswordFields),
                  ),
                if (canResolve && isHostUpdate)
                  _HostSecurityConflictMergeAction(
                    app: app,
                    conflictId: item.conflictId,
                    enabled: canResolve,
                  ),
                if (canResolve && _mergeEligibilityLoading)
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    child: SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                if (needsReselect)
                  Chip(
                    avatar: const Icon(Icons.refresh_rounded, size: 15),
                    label: Text(context.l10n.needsANewChoice),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _resolve(
    BuildContext context, {
    required bool adoptBranch,
  }) async {
    if (_actionBusy) return;
    setState(() => _actionBusy = true);
    try {
      final confirmed = await showAppDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(adoptBranch ? context.l10n.adoptTheVerifiedDeviceBranch : context.l10n.keepTheCurrentCommittedVersion,
          ),
          content: Text(
            adoptBranch
                ? context.l10n.thisDeviceDecryptsTheVerifiedBranch
                : context.l10n.theCurrentServerVersionIsCommitted,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(context.l10n.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(adoptBranch ? context.l10n.reSignAndSync : context.l10n.confirmKeptVersion,
              ),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
      if (adoptBranch) {
        await widget.app.adoptRemoteConflict(widget.item.conflictId);
      } else {
        await widget.app.retainCurrentConflictHead(widget.item.conflictId);
      }
      if (context.mounted) {
        final current = widget.app.feedConflictItems
            .where((item) => item.conflictId == widget.item.conflictId)
            .firstOrNull;
        final message = switch (current?.resolutionState) {
          'pending' => context.l10n.choiceSavedEncryptedOnThisDevice2,
          'committed' => context.l10n.theSelectedVersionIsCommittedWaiting,
          'reselect_required' => context.l10n.theRecordChangedAgainDuringCommit,
          'resolved' => context.l10n.conflictResolved,
          _ => context.l10n.choiceSavedTheInboxUpdatesAfter,
        };
        _snack(context, message);
      }
    } catch (error) {
      if (context.mounted) {
        final action = adoptBranch ? context.l10n.couldntAdoptTheBranch : context.l10n.couldntKeepTheCurrentVersion;
        _snack(
          context,
          context.l10n.actionFriendlyerror(action, widget.app.friendlyError(error),
          ),
          error: true,
        );
      }
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
  }

  Future<void> _openCredentialMerge(BuildContext context) async {
    if (_actionBusy) return;
    setState(() => _actionBusy = true);
    try {
      final preview = await widget.app.loadCredentialConflictMergePreview(
        conflictId: widget.item.conflictId,
      );
      if (!context.mounted) return;
      if (preview == null) {
        setState(() => _credentialMergeEligible = false);
        _snack(
          context,
          context.l10n.thisConflictNoLongerSupportsPassword,
          error: true,
        );
        return;
      }
      final merged = await showAppDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) =>
            _CredentialConflictMergeDialog(app: widget.app, preview: preview),
      );
      if (merged == true && context.mounted) {
        _snack(context, context.l10n.credentialMergeSavedAndSyncing);
      }
    } catch (error) {
      if (context.mounted) {
        _snack(
          context,
          context.l10n.unableToReviewPasswordFieldsFriendlyerror(widget.app.friendlyError(error),
          ),
          error: true,
        );
      }
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
  }
}

class _HostSecurityConflictMergeDialog extends StatefulWidget {
  const _HostSecurityConflictMergeDialog({
    required this.app,
    required this.preview,
  });

  final AppController app;
  final HostSecurityConflictMergePreview preview;

  @override
  State<_HostSecurityConflictMergeDialog> createState() =>
      _HostSecurityConflictMergeDialogState();
}

class _HostSecurityConflictMergeDialogState
    extends State<_HostSecurityConflictMergeDialog> {
  late HostSecurityConflictMergePreview _preview = widget.preview;
  HostSecurityMergeBranch? _choice;
  bool _saving = false;
  bool _stale = false;
  bool _loadingCurrent = false;
  String? _error;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      key: const ValueKey('host-security-merge-dialog'),
      semanticLabel: context.l10n.reviewHostConnectionSettings,
      title: Text(context.l10n.reviewHostConnectionSettings),
      content: SizedBox(
        width: appDialogWidth(context, 720),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 650),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.l10n.baseRevisionShortauditidCurrentHeadShortauditid2(_shortAuditId(_preview.baseRevisionId), _shortAuditId(_preview.currentHeadRevisionId),
                  ),
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 14),
                _buildReviewTable(theme),
                const SizedBox(height: 14),
                RadioListTile<HostSecurityMergeBranch>(
                  key: const ValueKey('host-security-merge-choice-conflict'),
                  value: HostSecurityMergeBranch.conflict,
                  groupValue: _choice,
                  onChanged: _saving || _stale
                      ? null
                      : (value) => setState(() => _choice = value),
                  title: Text(context.l10n.useTheConflictBranchTuple),
                  subtitle: Text(
                    context.l10n.branchShortauditid(_shortAuditId(_preview.branchRevisionId),
                    ),
                  ),
                ),
                RadioListTile<HostSecurityMergeBranch>(
                  key: const ValueKey('host-security-merge-choice-current'),
                  value: HostSecurityMergeBranch.current,
                  groupValue: _choice,
                  onChanged: _saving || _stale
                      ? null
                      : (value) => setState(() => _choice = value),
                  title: Text(context.l10n.useTheCurrentVaultTuple),
                  subtitle: Text(
                    context.l10n.headShortauditid(_shortAuditId(_preview.currentHeadRevisionId),
                    ),
                  ),
                ),
                if (_stale) ...[
                  const SizedBox(height: 8),
                  Semantics(
                    key: const ValueKey('host-security-merge-stale'),
                    container: true,
                    identifier: 'host-security-merge-stale',
                    label: context.l10n.theCommittedHostChangedReviewIts,
                    child: Text(
                      context.l10n.theCommittedHostChangedAfterThis,
                      style: TextStyle(color: context.palette.orange),
                    ),
                  ),
                ],
                if (_error != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    _error!,
                    key: const ValueKey('host-security-merge-error'),
                    style: TextStyle(color: context.palette.orange),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving || _loadingCurrent
              ? null
              : () => Navigator.pop(context, false),
          child: Text(context.l10n.cancel2),
        ),
        if (_stale)
          OutlinedButton(
            key: const ValueKey('host-security-merge-review-current'),
            onPressed: _loadingCurrent ? null : _reviewCurrent,
            child: Text(
              _loadingCurrent
                  ? context.l10n.mergeLoading
                  : context.l10n.reviewCurrentVersion,
            ),
          ),
        FilledButton(
          key: const ValueKey('host-security-merge-save'),
          onPressed: _saving || _stale || _choice == null ? null : _save,
          child: Text(_saving ? context.l10n.saving : context.l10n.saveReviewedTuple,
          ),
        ),
      ],
    );
  }

  Widget _buildReviewTable(ThemeData theme) {
    // Three values beside a label need room; a phone puts the label on top.
    final narrow = MediaQuery.sizeOf(context).width < 600;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final field in _preview.fields)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: Flex(
              direction: narrow ? Axis.vertical : Axis.horizontal,
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: narrow ? null : 115,
                  child: Text(field.label, style: theme.textTheme.labelLarge),
                ),
                if (narrow) _reviewValues(field) else
                  Expanded(child: _reviewValues(field)),
              ],
            ),
          ),
      ],
    );
  }

  Widget _reviewValues(HostSecurityFieldPreview field) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Expanded(
        child: _reviewValue(context.l10n.mergeColumnBase, field.base),
      ),
      const SizedBox(width: 8),
      Expanded(
        child: _reviewValue(context.l10n.mergeColumnConflict, field.conflict),
      ),
      const SizedBox(width: 8),
      Expanded(
        child: _reviewValue(context.l10n.mergeColumnCurrent, field.current),
      ),
    ],
  );

  Widget _reviewValue(String label, String value) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(label, style: TextStyle(fontSize: 10, color: context.palette.muted)),
      Text(value, style: const TextStyle(fontSize: 12), maxLines: 2),
    ],
  );

  Future<void> _save() async {
    final choice = _choice;
    if (choice == null || _saving || _stale) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final outcome = await widget.app.mergeHostSecurityConflict(
        conflictId: _preview.conflictId,
        expectedHeadRevisionId: _preview.currentHeadRevisionId,
        choice: choice,
      );
      if (!mounted) return;
      if (outcome.status == HostSecurityMergeStatus.reviewRequired) {
        setState(() {
          _saving = false;
          _stale = true;
          _choice = null;
        });
        return;
      }
      Navigator.pop(context, true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error =
            context.l10n.couldNotSaveTheReviewedTuple(widget.app.friendlyError(error),
        );
      });
    }
  }

  Future<void> _reviewCurrent() async {
    if (_loadingCurrent) return;
    setState(() {
      _loadingCurrent = true;
      _error = null;
    });
    try {
      final preview = await widget.app.loadHostSecurityConflictMergePreview(
        conflictId: _preview.conflictId,
      );
      if (!mounted) return;
      if (preview == null) {
        setState(() {
          _loadingCurrent = false;
          _error = context.l10n.theHostConflictCanNoLonger;
        });
        return;
      }
      setState(() {
        _preview = preview;
        _choice = null;
        _stale = false;
        _loadingCurrent = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loadingCurrent = false;
        _error =
            context.l10n.couldNotLoadTheCurrentHost(widget.app.friendlyError(error),
        );
      });
    }
  }
}

class _CredentialConflictMergeDialog extends StatefulWidget {
  const _CredentialConflictMergeDialog({
    required this.app,
    required this.preview,
  });

  final AppController app;
  final CredentialConflictMergePreview preview;

  @override
  State<_CredentialConflictMergeDialog> createState() =>
      _CredentialConflictMergeDialogState();
}

class _CredentialConflictMergeDialogState
    extends State<_CredentialConflictMergeDialog> {
  late CredentialConflictMergePreview _preview = widget.preview;
  final Map<CredentialConflictMergeField, CredentialConflictMergeBranch>
  _choices = {};
  bool _saving = false;
  bool _stale = false;
  bool _loadingCurrent = false;
  bool _revealSecret = false;
  String? _error;

  bool get _canSave =>
      !_saving &&
      !_stale &&
      _choices.containsKey(CredentialConflictMergeField.secret) &&
      (_preview.name.sameOnBothBranches ||
          _choices.containsKey(CredentialConflictMergeField.name)) &&
      (_preview.username.sameOnBothBranches ||
          _choices.containsKey(CredentialConflictMergeField.username));

  Map<CredentialConflictMergeField, CredentialConflictMergeBranch>
  get _submittedChoices => {
    for (final field in CredentialConflictMergeField.values)
      if (_choices.containsKey(field)) field: _choices[field]!,
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      semanticLabel: context.l10n.mergePasswordFields,
      title: Text(context.l10n.mergePasswordFields),
      content: SizedBox(
        width: appDialogWidth(context, 620),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 620),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.l10n.currentHeadShortauditid(_shortAuditId(_preview.currentHeadRevisionId),
                  ),
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 16),
                _buildTextField(
                  field: CredentialConflictMergeField.name,
                  label: context.l10n.name2,
                  value: _preview.name,
                ),
                const SizedBox(height: 10),
                _buildTextField(
                  field: CredentialConflictMergeField.username,
                  label: context.l10n.username,
                  value: _preview.username,
                ),
                const SizedBox(height: 10),
                _buildSecretField(),
                if (_stale) ...[
                  const SizedBox(height: 12),
                  Semantics(
                    key: const ValueKey('credential-merge-stale'),
                    container: true,
                    identifier: 'credential-merge-stale',
                    label: context.l10n.theCommittedVaultVersionChangedReview,
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: context.palette.tinted(
                          context.palette.orange,
                          base: _blockFill(context),
                        ),
                        borderRadius: BorderRadius.circular(
                          _blockRadius(context),
                        ),
                      ),
                      child: Text(
                        context.l10n.theCurrentVaultVersionChangedWhile,
                      ),
                    ),
                  ),
                ],
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _error!,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving || _loadingCurrent
              ? null
              : () => Navigator.pop(context, false),
          child: Text(context.l10n.cancel2),
        ),
        if (_stale)
          OutlinedButton(
            key: const ValueKey('credential-merge-review-current'),
            onPressed: _loadingCurrent ? null : _reloadCurrentVersion,
            child: Text(
              _loadingCurrent
                  ? context.l10n.mergeReviewing
                  : context.l10n.reviewCurrentVersion,
            ),
          ),
        FilledButton(
          key: const ValueKey('credential-merge-save'),
          onPressed: _canSave ? _save : null,
          child: Text(_saving ? context.l10n.saving : context.l10n.saveMergedCredential,
          ),
        ),
      ],
    );
  }

  Widget _buildTextField({
    required CredentialConflictMergeField field,
    required String label,
    required CredentialConflictMergeFieldPreview value,
  }) {
    if (value.sameOnBothBranches) {
      return _SameCredentialField(label: label, value: value.localValue);
    }
    return _CredentialMergeChoiceGroup(
      key: ValueKey('credential-merge-field-${field.name}'),
      field: field,
      label: label,
      conflictValue: value.localValue,
      currentValue: value.remoteValue,
      selected: _choices[field],
      enabled: !_saving && !_stale,
      onChanged: (choice) => setState(() {
        _choices[field] = choice;
        _error = null;
      }),
    );
  }

  Widget _buildSecretField() {
    final value = _preview.secret;
    final obscuredValue = '••••••••';
    return _CredentialMergeChoiceGroup(
      key: const ValueKey('credential-merge-field-secret'),
      field: CredentialConflictMergeField.secret,
      label: context.l10n.passwordSecret,
      conflictValue: _revealSecret ? value.localValue : obscuredValue,
      currentValue: _revealSecret ? value.remoteValue : obscuredValue,
      selected: _choices[CredentialConflictMergeField.secret],
      enabled: !_saving && !_stale,
      trailing: IconButton(
        tooltip: _revealSecret
            ? context.l10n.hidePasswordSecret
            : context.l10n.revealPasswordSecret,
        onPressed: _saving || _stale
            ? null
            : () => setState(() => _revealSecret = !_revealSecret),
        icon: Icon(
          _revealSecret
              ? Icons.visibility_off_outlined
              : Icons.visibility_outlined,
        ),
      ),
      onChanged: (choice) => setState(() {
        _choices[CredentialConflictMergeField.secret] = choice;
        _error = null;
      }),
    );
  }

  Future<void> _reloadCurrentVersion() async {
    setState(() {
      _loadingCurrent = true;
      _error = null;
    });
    try {
      final latest = await widget.app.loadCredentialConflictMergePreview(
        conflictId: _preview.conflictId,
      );
      if (!mounted) return;
      if (latest == null) {
        setState(() {
          _error = context.l10n.passwordFieldMergeIsNoLonger;
        });
        return;
      }
      setState(() {
        _preview = latest;
        _choices.clear();
        _stale = false;
        _revealSecret = false;
      });
    } catch (error) {
      if (mounted) setState(() => _error = widget.app.friendlyError(error));
    } finally {
      if (mounted) setState(() => _loadingCurrent = false);
    }
  }

  Future<void> _save() async {
    if (!_canSave) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final outcome = await widget.app.mergePasswordCredentialConflict(
        conflictId: _preview.conflictId,
        expectedHeadRevisionId: _preview.currentHeadRevisionId,
        choices: _submittedChoices,
      );
      if (!mounted) return;
      if (outcome.status == CredentialConflictMergeStatus.reviewRequired) {
        setState(() {
          _choices.clear();
          _stale = true;
          _revealSecret = false;
          _error = null;
        });
        return;
      }
      Navigator.pop(context, true);
    } catch (error) {
      if (mounted) setState(() => _error = widget.app.friendlyError(error));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }
}

class _SameCredentialField extends StatelessWidget {
  const _SameCredentialField({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    explicitChildNodes: true,
    label: label,
    child: InputDecorator(
      decoration: InputDecoration(
        labelText: label),
      child: Row(
        children: [
          const Icon(Icons.check_circle_outline_rounded, size: 18),
          const SizedBox(width: 8),
          Expanded(child: Text(context.l10n.sameOnBothBranchesValuevalue(value)),
          ),
        ],
      ),
    ),
  );
}

class _CredentialMergeChoiceGroup extends StatelessWidget {
  const _CredentialMergeChoiceGroup({
    super.key,
    required this.field,
    required this.label,
    required this.conflictValue,
    required this.currentValue,
    required this.selected,
    required this.enabled,
    required this.onChanged,
    this.trailing,
  });

  final CredentialConflictMergeField field;
  final String label;
  final String conflictValue;
  final String currentValue;
  final CredentialConflictMergeBranch? selected;
  final bool enabled;
  final ValueChanged<CredentialConflictMergeBranch> onChanged;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    explicitChildNodes: true,
    identifier: 'credential-merge-field-${field.name}',
    label: label,
    child: Card(
      semanticContainer: false,
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              height: 48,
              child: Padding(
                padding: const EdgeInsetsDirectional.only(start: 16, end: 24),
                child: Row(
                  children: [
                    Expanded(
                      child: ExcludeSemantics(
                        child: Text(
                          label,
                          style:
                              ListTileTheme.of(context).titleTextStyle ??
                              Theme.of(context).textTheme.bodyLarge?.copyWith(
                                color: Theme.of(context).colorScheme.onSurface,
                              ),
                        ),
                      ),
                    ),
                    if (trailing case final trailing?) trailing,
                  ],
                ),
              ),
            ),
            RadioListTile<CredentialConflictMergeBranch>(
              key: ValueKey('credential-merge-field-${field.name}-local'),
              value: CredentialConflictMergeBranch.local,
              groupValue: selected,
              onChanged: enabled
                  ? (branch) {
                      if (branch != null) onChanged(branch);
                    }
                  : null,
              title: Text(context.l10n.useConflictBranch),
              subtitle: Text(
                conflictValue,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              dense: true,
            ),
            RadioListTile<CredentialConflictMergeBranch>(
              key: ValueKey('credential-merge-field-${field.name}-remote'),
              value: CredentialConflictMergeBranch.remote,
              groupValue: selected,
              onChanged: enabled
                  ? (branch) {
                      if (branch != null) onChanged(branch);
                    }
                  : null,
              title: Text(context.l10n.useCurrentVaultVersion),
              subtitle: Text(
                currentValue,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              dense: true,
            ),
          ],
        ),
      ),
    ),
  );
}

String? _safeConflictCounter(String? value) =>
    value != null && RegExp(r'^(0|[1-9][0-9]{0,19})$').hasMatch(value)
    ? value
    : null;

String _conflictKindLabel(BuildContext context, String kind) => switch (kind) {
  'concurrent_edit' => context.l10n.conflictKindConcurrentEdit,
  'delete_edit' => context.l10n.conflictKindDeleteEdit,
  'id_reuse' => context.l10n.conflictKindIdReuse,
  'archive_from_other_device' => context.l10n.conflictKindOtherDevice,
  _ => context.l10n.conflictKindOther,
};

class _ConflictCard extends StatelessWidget {
  const _ConflictCard({required this.app, required this.conflict});
  final AppController app;
  final Map<String, dynamic> conflict;

  @override
  Widget build(BuildContext context) {
    final id = conflict['record_id'] as String? ?? 'unknown';
    final conflictId = conflict['conflict_id'] as String? ?? '';
    final kind = conflict['kind'] as String? ?? 'concurrent_edit';
    if (kind == 'record_redacted') {
      final proof = conflict['redaction_proof'] is Map
          ? Map<String, dynamic>.from(conflict['redaction_proof'] as Map)
          : const <String, dynamic>{};
      return Card(
        key: ValueKey('redacted-draft-$conflictId'),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.delete_forever_outlined,
                    color: context.palette.orange,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        Text(
                          app.labelForRecord(id),
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        _Tag(label: context.l10n.redactedDraft),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                context.l10n.theServerProvidedASignedCleanup,
                style: TextStyle(
                  color: context.palette.muted,
                  fontSize: 12,
                  height: 1.45,
                ),
              ),
              if (proof['redaction_id'] is String) ...[
                const SizedBox(height: 8),
                Text(
                  context.l10n.redactionProofItem('${proof['redaction_id']}'),
                  style: TextStyle(
                    fontSize: 11,
                    color: context.palette.muted,
                    fontFamily: 'monospace',
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    }
    final local = Map<String, dynamic>.from(conflict['branch_envelope'] as Map);
    final remote = Map<String, dynamic>.from(
      conflict['remote_envelope'] as Map,
    );
    final localHeader = Map<String, dynamic>.from(local['header'] as Map);
    final remoteHeader = remote['header'] is Map
        ? Map<String, dynamic>.from(remote['header'] as Map)
        : null;
    final canWrite = app.activeVault?.canWrite == true;
    final feedConflict = app.feedConflictItemForLocalConflict(conflictId, id);
    final verifiedFeedConflict = feedConflict != null && feedConflict.isVerified
        ? feedConflict
        : null;
    final canReviewHostSecurityConflict =
        canWrite &&
        verifiedFeedConflict?.branchOperation == 'update' &&
        verifiedFeedConflict != null &&
        !verifiedFeedConflict.isTerminal &&
        !const {
          'pending',
          'committed',
        }.contains(verifiedFeedConflict.resolutionState) &&
        app.hosts.any((host) => host.id == id);
    final canResolveLocalConflict =
        canWrite &&
        !const {'pending', 'committed'}.contains(feedConflict?.resolutionState);
    final canAdoptFeedBranch =
        canResolveLocalConflict &&
        feedConflict != null &&
        feedConflict.isVerified &&
        !feedConflict.isTerminal &&
        (!feedConflict.currentHeadExists || feedConflict.currentHeadCommitted);
    final canRetainFeedHead =
        canResolveLocalConflict &&
        feedConflict != null &&
        feedConflict.isVerified &&
        !feedConflict.isTerminal &&
        feedConflict.currentHeadCommitted &&
        !const {'pending', 'committed'}.contains(feedConflict.resolutionState);
    final importedFromOtherDevice = kind == 'archive_from_other_device';
    final isWorkspaceConflict = app.savedWorkspaces.any(
      (workspace) => workspace.id == id,
    );
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.warning_amber_rounded,
                  color: context.palette.orange,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      Text(
                        app.labelForRecord(id),
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      _Tag(label: _conflictKindLabel(context, kind)),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              context.l10n.localRevisionItem('${localHeader['revision_id']}'),
              style: TextStyle(
                fontSize: 11,
                color: context.palette.muted,
                fontFamily: 'monospace',
              ),
            ),
            const SizedBox(height: 3),
            Text(
              remoteHeader == null
                  ? context.l10n.remoteHeadIsAbsent
                  : context.l10n.remoteRevisionItem('${remoteHeader['revision_id']}',
                    ),
              style: TextStyle(
                fontSize: 11,
                color: context.palette.muted,
                fontFamily: 'monospace',
              ),
            ),
            if (verifiedFeedConflict != null) ...[
              const SizedBox(height: 9),
              DetailLine(
                label: context.l10n.branchActions,
                value: switch (verifiedFeedConflict.branchOperation) {
                  'create' => context.l10n.newLabel,
                  'update' => context.l10n.change,
                  'delete' => context.l10n.delete,
                  'restore' => context.l10n.restore3,
                  _ => context.l10n.unknownAction,
                },
              ),
              DetailLine(
                label: context.l10n.currentServerVersion,
                value: !verifiedFeedConflict.currentHeadExists
                    ? context.l10n.doesntExist
                    : verifiedFeedConflict.currentHeadDeleted
                    ? context.l10n.deleted
                    : verifiedFeedConflict.currentHeadCommitted
                    ? context.l10n.committed
                    : context.l10n.notCommittedLocally,
              ),
            ] else if (feedConflict != null) ...[
              const SizedBox(height: 9),
              Text(
                context.l10n.theCrossDeviceBranchIsntVerified,
                style: TextStyle(
                  color: context.palette.muted,
                  fontSize: 12,
                  height: 1.4,
                ),
              ),
            ],
            if (isWorkspaceConflict ||
                importedFromOtherDevice ||
                remoteHeader == null) ...[
              const SizedBox(height: 12),
              Text(
                isWorkspaceConflict
                    ? context.l10n.concurrentLayoutEditsAreKeptAs
                    : importedFromOtherDevice
                    ? context.l10n.thisSignedOutboxBranchCameFrom
                    : context.l10n.theLocalBranchAndItsOriginal,
                style: TextStyle(
                  color: context.palette.muted,
                  fontSize: 12,
                  height: 1.45,
                ),
              ),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (isWorkspaceConflict)
                  OutlinedButton.icon(
                    key: ValueKey('workspace-conflict-copy-$conflictId'),
                    // Copying this branch creates a different record, so it
                    // remains available while a feed resolution is pending.
                    // The repository still rechecks that the source branch
                    // is open before staging the copy.
                    onPressed: canWrite
                        ? () => _copyWorkspaceBranch(context, conflictId)
                        : null,
                    icon: const Icon(Icons.copy_all_outlined, size: 16),
                    label: Text(context.l10n.saveLocalLayoutAsNamedCopy),
                  ),
                OutlinedButton.icon(
                  onPressed: canResolveLocalConflict
                      ? () => _resolve(context, conflictId, true)
                      : null,
                  icon: const Icon(Icons.computer_rounded, size: 16),
                  label: Text(context.l10n.keepThisDeviceVersion),
                ),
                if (remoteHeader != null)
                  FilledButton.icon(
                    onPressed: canResolveLocalConflict
                        ? () => _resolve(context, conflictId, false)
                        : null,
                    icon: const Icon(Icons.cloud_download_outlined, size: 16),
                    label: Text(context.l10n.useSyncedVersion),
                  ),
                if (canReviewHostSecurityConflict)
                  _HostSecurityConflictMergeAction(
                    app: app,
                    conflictId: conflictId,
                    enabled: canReviewHostSecurityConflict,
                  ),
                if (feedConflict != null &&
                    feedConflict.isVerified &&
                    !feedConflict.isTerminal)
                  OutlinedButton.icon(
                    key: ValueKey('adopt-feed-conflict-$conflictId'),
                    onPressed: canAdoptFeedBranch
                        ? () => _adoptFeedConflictBranch(context, conflictId)
                        : null,
                    icon: const Icon(Icons.call_received_rounded, size: 16),
                    label: Text(context.l10n.adoptThisBranch),
                  ),
                if (feedConflict != null)
                  OutlinedButton.icon(
                    key: ValueKey('retain-current-feed-conflict-$conflictId'),
                    onPressed: canRetainFeedHead
                        ? () => _retainCurrentFeedHead(context, conflictId)
                        : null,
                    icon: const Icon(Icons.check_circle_outline_rounded),
                    label: Text(context.l10n.keepCurrentVersion),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _resolve(BuildContext context, String id, bool keepLocal) async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          keepLocal ? context.l10n.keepThisDeviceVersion2 : context.l10n.useTheSyncedVersion,
        ),
        content: Text(
          context.l10n.aNewEncryptedRevisionWillBe),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.l10n.cancel2),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.l10n.createResolution),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await app.resolveConflict(id, keepLocal: keepLocal);
      if (context.mounted) {
        final stillOpen = app.openConflicts.any(
          (item) =>
              item['conflict_id'] == id &&
              item['record_id'] == conflict['record_id'],
        );
        _snack(
          context,
          stillOpen
              ? context.l10n.resolutionSavedOnThisDeviceWaiting
              : context.l10n.conflictResolutionSynced,
        );
      }
    } catch (error) {
      if (context.mounted)
        _snack(context, app.friendlyError(error), error: true);
    }
  }

  Future<void> _retainCurrentFeedHead(
    BuildContext context,
    String conflictId,
  ) async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(context.l10n.keepTheCurrentCommittedVersion),
        content: Text(context.l10n.theServerMarksTheCurrentCommitted),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(context.l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(context.l10n.confirmKeptVersion),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await app.retainCurrentConflictHead(conflictId);
      if (context.mounted) {
        final current = app.feedConflictItemForLocalConflict(
          conflictId,
          conflict['record_id'] as String,
        );
        final message = switch (current?.resolutionState) {
          'resolved' => context.l10n.conflictResolved,
          'committed' => context.l10n.theCurrentVersionIsCommittedWaiting,
          'pending' => context.l10n.choiceSavedEncryptedOnThisDevice,
          'reselect_required' => context.l10n.theRecordChangedCheckTheCurrent,
          _ => context.l10n.choiceSavedOnThisDeviceWaiting,
        };
        _snack(context, message);
      }
    } catch (error) {
      if (context.mounted) {
        _snack(context, app.friendlyError(error), error: true);
      }
    }
  }

  Future<void> _adoptFeedConflictBranch(
    BuildContext context,
    String conflictId,
  ) async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(context.l10n.adoptTheVerifiedDeviceBranch),
        content: Text(context.l10n.theBranchAndTheCurrentRecord),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(context.l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(context.l10n.reSignAndSync),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await app.adoptRemoteConflict(conflictId);
      if (context.mounted) {
        final current = app.feedConflictItemForLocalConflict(
          conflictId,
          conflict['record_id'] as String,
        );
        final message = switch (current?.resolutionState) {
          'resolved' => context.l10n.conflictResolved,
          'committed' => context.l10n.theSelectedBranchIsCommittedWaiting,
          'pending' => context.l10n.branchSavedEncryptedOnThisDevice,
          'reselect_required' => context.l10n.theRecordChangedCheckTheCurrent,
          _ => context.l10n.branchSavedOnThisDeviceWaiting,
        };
        _snack(context, message);
      }
    } catch (error) {
      if (context.mounted) {
        _snack(context, app.friendlyError(error), error: true);
      }
    }
  }

  Future<void> _copyWorkspaceBranch(
    BuildContext context,
    String conflictId,
  ) async {
    final name = await _workspaceNamePrompt(
      context,
      title: context.l10n.saveConflictBranchAsWorkspaceCopy,
      initialValue:
          '${app.labelForRecord(conflict['record_id'] as String)} copy',
    );
    if (name == null || !context.mounted) return;
    try {
      await app.saveWorkspaceConflictBranchAsNamedCopy(
        conflictId: conflictId,
        copyName: name,
      );
      if (context.mounted) {
        _snack(
          context,
          context.l10n.theLocalLayoutBranchWasSaved);
      }
    } catch (error) {
      if (context.mounted) {
        _snack(context, app.friendlyError(error), error: true);
      }
    }
  }
}

class _AuditPage extends StatelessWidget {
  const _AuditPage({required this.app});

  final AppController app;

  Widget _scopeSwitcher(BuildContext context) => SizedBox(
    width: 292,
    child: SettingsSegments<AuditScope>(
      value: app.auditScope,
      enabled: !app.auditLoading,
      onChanged: app.selectAuditScope,
      options: [
        (
          value: AuditScope.account,
          key: const ValueKey('audit_scope_account'),
          label: context.l10n.account2,
          icon: Icons.person_outline,
        ),
        (
          value: AuditScope.activeVault,
          key: const ValueKey('audit_scope_vault'),
          label: context.l10n.currentVault3,
          icon: Icons.lock_outline,
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final events = app.visibleAuditEvents;
    final vaultSelected = app.auditScope == AuditScope.activeVault;
    final cannotReadVault = vaultSelected && !app.canReadActiveVaultAudit;
    final hasUnfilteredEvents = app.auditPageEvents.isNotEmpty;
    final showEvents =
        app.auditError == null &&
        !(app.auditLoading && !hasUnfilteredEvents) &&
        events.isNotEmpty;
    // With nothing to page through both buttons would only be disabled, so
    // the bar is left out instead of floating under an empty state.
    final showPager = app.auditHasPrevious || app.auditHasMore || showEvents;
    final Widget content;
    if (app.auditError != null) {
      content = _AuditErrorPanel(app: app);
    } else if (app.auditLoading && !hasUnfilteredEvents) {
      content = _AuditFrame(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
            child: Row(
              children: [
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    context.l10n.readingAuditRecords,
                    style: TextStyle(fontSize: 13, color: palette.muted),
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    } else if (events.isEmpty) {
      content = EmptyRow(
        icon: cannotReadVault
            ? Icons.admin_panel_settings_outlined
            : Icons.history_toggle_off_rounded,
        title: cannotReadVault
            ? context.l10n.yourCurrentRoleCantViewThe
            : app.auditHasMore
            ? context.l10n.noEventsInThisScopeOn
            : context.l10n.noAuditRecordsInTheCurrent,
        body: cannotReadVault
            ? context.l10n.accountEventsAreStillVisibleOnly
            : app.auditHasMore
            ? context.l10n.theServerPageContainsSeveralVisible
            : null,
      );
    } else {
      content = _AuditTimeline(
        app: app,
        events: events,
        footer: _AuditPager(app: app, count: events.length),
      );
    }
    return SingleChildScrollView(
      padding: AppDensity.of(context).pagePadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PageHeader(
            title: context.l10n.auditRecords,
            actions: [
              _scopeSwitcher(context),
              OutlinedButton.icon(
                onPressed: app.auditLoading ? null : app.refreshAudit,
                icon: app.auditLoading
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded),
                label: Text(context.l10n.refresh),
              ),
            ],
          ),
          const SizedBox(height: 18),
          if (vaultSelected) ...[
            _AuditInlineNotice(
              icon: cannotReadVault
                  ? Icons.info_outline_rounded
                  : Icons.lock_outline_rounded,
              color: cannotReadVault ? palette.orange : palette.teal,
              text: cannotReadVault
                  ? context.l10n.vaultScopedAuditIsAvailableOnly
                  : context.l10n.showingEventsForCurrentvaultnameSwitchingThe(
                      app.currentVaultName,
                    ),
            ),
            const SizedBox(height: 12),
          ],
          content,
          if (showPager && !showEvents) ...[
            const SizedBox(height: 10),
            _AuditFrame(
              children: [_AuditPager(app: app, count: events.length)],
            ),
          ],
        ],
      ),
    );
  }
}

/// The filled block the audit timeline, its loading row and a pager
/// without events sit on.
class _AuditFrame extends StatelessWidget {
  const _AuditFrame({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(_blockRadius(context));
    return DecoratedBox(
      decoration: BoxDecoration(
        color: _blockFill(context),
        borderRadius: radius,
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      ),
    );
  }
}

/// Events of the page grouped under one header per local day, newest
/// group first as the server orders them.
class _AuditTimeline extends StatelessWidget {
  const _AuditTimeline({
    required this.app,
    required this.events,
    required this.footer,
  });

  final AppController app;
  final List<AuditEvent> events;
  final Widget footer;

  @override
  Widget build(BuildContext context) {
    final groups = <({DateTime day, List<AuditEvent> events})>[];
    for (final event in events) {
      final day = DateUtils.dateOnly(event.occurredAt.toLocal());
      if (groups.isEmpty || groups.last.day != day) {
        groups.add((day: day, events: [event]));
      } else {
        groups.last.events.add(event);
      }
    }
    // Day headers are tinted bands, so only events of one day keep a soft
    // separator between them.
    const divider = Divider(height: 1, thickness: 1);
    return _AuditFrame(
      children: [
        for (var g = 0; g < groups.length; g++) ...[
          _AuditDayHeader(day: groups[g].day, events: groups[g].events),
          for (final (i, event) in groups[g].events.indexed) ...[
            if (i > 0) divider,
            _AuditEventCard(app: app, event: event),
          ],
        ],
        divider,
        footer,
      ],
    );
  }
}

class _AuditDayHeader extends StatelessWidget {
  const _AuditDayHeader({required this.day, required this.events});

  final DateTime day;
  final List<AuditEvent> events;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final today = DateUtils.dateOnly(DateTime.now());
    final label = day == today
        ? context.l10n.auditToday
        : day == DateTime(today.year, today.month, today.day - 1)
        ? context.l10n.auditYesterday
        : DateFormat.yMMMEd(context.l10n.localeName).format(day);
    final failed = events.where((event) => event.result == 'failure').length;
    return ColoredBox(
      color: palette.surfaceRaised.withValues(alpha: .55),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: Wrap(
          spacing: 10,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: palette.text,
              ),
            ),
            Text(
              context.l10n.auditEventCount(events.length),
              style: TextStyle(fontSize: 11.5, color: palette.muted),
            ),
            if (failed > 0)
              CountTag(
                label: context.l10n.auditFailedCount(failed),
                tone: palette.red,
              ),
          ],
        ),
      ),
    );
  }
}

/// Icon of an audit action's family, chosen from the action code (never
/// from its label).
IconData _auditActionIcon(AuditEvent event) {
  final action = event.action;
  if (event.source == 'maintenance') return Icons.settings_suggest_outlined;
  if (action == 'auth.refresh_reuse_detected') return Icons.gpp_maybe_outlined;
  if (action.startsWith('auth.login') || action.startsWith('auth.mfa_login')) {
    return Icons.login_rounded;
  }
  if (action.startsWith('auth.logout')) return Icons.logout_rounded;
  if (action.startsWith('auth.mfa')) return Icons.phonelink_lock_outlined;
  if (action.startsWith('auth.password')) return Icons.password_rounded;
  if (action.startsWith('auth.account_recover')) {
    return Icons.health_and_safety_outlined;
  }
  if (action.startsWith('device.')) return Icons.devices_outlined;
  if (action.startsWith('relay.')) return Icons.swap_horiz_rounded;
  if (action.startsWith('remote_access.')) return Icons.devices_outlined;
  if (action.startsWith('vault.key')) return Icons.vpn_key_outlined;
  if (action.startsWith('vault.member') ||
      action.startsWith('vault.invitation') ||
      action.startsWith('vault.ownership')) {
    return Icons.group_outlined;
  }
  if (action.startsWith('vault.')) return Icons.lock_outline_rounded;
  if (action.startsWith('account.')) return Icons.person_outline_rounded;
  return Icons.history_rounded;
}

class _AuditEventCard extends StatelessWidget {
  const _AuditEventCard({required this.app, required this.event});

  final AppController app;
  final AuditEvent event;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final l10n = context.l10n;
    final (resultLabel, resultTone) = switch (event.result) {
      'success' => (l10n.succeeded, palette.teal),
      'failure' => (l10n.failed, palette.red),
      _ => (l10n.unknownResult, palette.muted),
    };
    final tone = event.result == 'failure'
        ? palette.red
        : event.source == 'maintenance'
        ? palette.orange
        : palette.teal;
    final at = event.occurredAt.toLocal();
    final time = Tooltip(
      message: DateFormat.yMMMd(l10n.localeName).add_jms().format(at),
      child: Text(
        DateFormat.jm(l10n.localeName).format(at),
        style: TextStyle(
          fontSize: 12,
          color: palette.muted,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
    final badge = Container(
      width: 32,
      height: 32,
      decoration: BoxDecoration(
        color: tone.withValues(alpha: .12),
        // Concentric with the timeline block, 16px in.
        borderRadius: BorderRadius.circular(
          concentricRadius(
            _blockRadius(context),
            16,
            floor: AppDensity.of(context).radiusSm,
          ),
        ),
      ),
      child: Icon(_auditActionIcon(event), size: 17, color: tone),
    );
    String? deviceName(String? id) => switch (app.auditDeviceRows[id]) {
      final row? => _deviceDisplayName(l10n, row),
      null => null,
    };
    // Whom or what it happened to, when that is someone else.
    final subject = switch (event.resourceType) {
      'membership' || 'account' when event.resourceId != event.actorUserId =>
        app.auditUserNames[event.resourceId],
      'device' when event.resourceId != event.actorDeviceId => deviceName(
        event.resourceId,
      ),
      _ => null,
    };
    final who = [
      if (event.source == 'maintenance') l10n.maintenanceJobs,
      if (event.actorUserId case final id?)
        app.auditUserNames[id] ??
            (id == app.currentAccountId ? null : l10n.auditOtherAccount),
      deviceName(event.actorDeviceId),
    ].nonNulls.join(' · ');
    final title = Text(
      [_auditActionLabel(event.action), ?subject].join(' · '),
      style: TextStyle(
        fontSize: 13.5,
        height: 1.35,
        fontWeight: FontWeight.w600,
        color: palette.text,
      ),
    );
    final chip = _WrapStatusChip(label: resultLabel, tone: resultTone);
    final meta = who.isEmpty
        ? null
        : Text(
            who,
            style: TextStyle(
              color: palette.muted,
              fontSize: 11.5,
              height: 1.45,
            ),
          );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 11, 16, 12),
      child: LayoutBuilder(
        builder: (context, box) {
          if (box.maxWidth >= 560) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 60,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 7),
                    child: time,
                  ),
                ),
                badge,
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(child: title),
                          const SizedBox(width: 10),
                          chip,
                        ],
                      ),
                      if (meta != null) ...[
                        const SizedBox(height: 3),
                        meta,
                      ],
                    ],
                  ),
                ),
              ],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              badge,
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    title,
                    const SizedBox(height: 5),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [chip, time],
                    ),
                    if (meta != null) ...[
                      const SizedBox(height: 5),
                      meta,
                    ],
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// The slim page bar at the foot of the timeline.
class _AuditPager extends StatelessWidget {
  const _AuditPager({required this.app, required this.count});

  final AppController app;
  final int count;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final l10n = context.l10n;
    final onPrevious = app.auditLoading || !app.auditHasPrevious
        ? null
        : app.previousAuditPage;
    final onNext = app.auditLoading || !app.auditHasMore
        ? null
        : app.nextAuditPage;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
      child: LayoutBuilder(
        builder: (context, box) {
          // Narrow windows keep both buttons as icons; their names stay in
          // the tooltips and the semantics.
          final iconsOnly = box.maxWidth < 430;
          const compact = ButtonStyle(visualDensity: VisualDensity.compact);
          return Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: 10,
                  runSpacing: 2,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      l10n.pageValuevalue2(app.auditPageIndex + 1),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: palette.text,
                      ),
                    ),
                    if (count > 0)
                      Text(
                        l10n.auditEventCount(count),
                        style: TextStyle(fontSize: 12, color: palette.muted),
                      ),
                  ],
                ),
              ),
              if (iconsOnly) ...[
                IconButton(
                  tooltip: l10n.previousPage,
                  onPressed: onPrevious,
                  icon: const Icon(Icons.chevron_left_rounded),
                ),
                IconButton(
                  tooltip: l10n.nextPage,
                  onPressed: onNext,
                  icon: const Icon(Icons.chevron_right_rounded),
                ),
              ] else ...[
                TextButton.icon(
                  style: compact,
                  onPressed: onPrevious,
                  icon: const Icon(Icons.chevron_left_rounded, size: 18),
                  label: Text(l10n.previousPage),
                ),
                const SizedBox(width: 4),
                FilledButton.tonalIcon(
                  style: compact,
                  iconAlignment: IconAlignment.end,
                  onPressed: onNext,
                  icon: const Icon(Icons.chevron_right_rounded, size: 18),
                  label: Text(l10n.nextPage),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

class _AuditErrorPanel extends StatelessWidget {
  const _AuditErrorPanel({required this.app});

  final AppController app;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: palette.tinted(palette.red, base: _blockFill(context)),
        borderRadius: BorderRadius.circular(_blockRadius(context)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 14, 16, 14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.error_outline, color: palette.red, size: 20),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(
                    header: true,
                    liveRegion: true,
                    container: true,
                    label: context.l10n.couldntLoadAuditRecords,
                    excludeSemantics: true,
                    child: Text(
                      context.l10n.couldntLoadAuditRecords,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: palette.text,
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    app.auditError!,
                    style: TextStyle(
                      color: palette.muted,
                      fontSize: 12,
                      height: 1.45,
                    ),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed: app.auditLoading ? null : app.refreshAudit,
                    icon: const Icon(Icons.restart_alt_rounded),
                    label: Text(context.l10n.retryFromTheFirstPage),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AuditInlineNotice extends StatelessWidget {
  const _AuditInlineNotice({
    required this.icon,
    required this.color,
    required this.text,
  });

  final IconData icon;
  final Color color;
  final String text;

  @override
  Widget build(BuildContext context) =>
      PageNotice(icon: icon, tone: color, message: text);
}

/// [StatusChip] whose label wraps inside the chip instead of overflowing
/// when a phone row is narrower than the label (long Russian labels at
/// large text sizes); otherwise it looks the same.
class _WrapStatusChip extends StatelessWidget {
  const _WrapStatusChip({required this.label, required this.tone});

  final String label;
  final Color tone;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    decoration: BoxDecoration(
      color: tone.withValues(alpha: .12),
      borderRadius: BorderRadius.circular(999),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 6,
          height: 6,
          decoration: BoxDecoration(color: tone, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: tone,
            ),
          ),
        ),
      ],
    ),
  );
}

String _auditActionLabel(String action) => switch (action) {
  'account.created' => currentL10n.accountCreated,
  'account.deletion_requested' => currentL10n.accountDeletionScheduled,
  'account.deletion_scheduled' => currentL10n.accountDeletionScheduled,
  'account.deletion_cancelled' => currentL10n.accountDeletionCancelled,
  'account.deletion_canceled' => currentL10n.accountDeletionCancelled,
  'account.purged' => currentL10n.accountDataCleared,
  'auth.account_recovered' => currentL10n.accountRecoveryCompleted,
  'auth.account_recovery_disabled' => currentL10n.accountRecoveryDisabled,
  'auth.account_recovery_enabled' => currentL10n.accountRecoveryEnabled,
  'auth.account_recovery_key_envelopes_updated' => currentL10n.recoveryKeyDeviceEnvelopesUpdated,
  'auth.account_recovery_rotated' => currentL10n.accountRecoveryKeyRotated,
  'auth.mfa_login_challenge_created' => currentL10n.multiFactorSignInStarted,
  'auth.mfa_recovery_codes_rotated' => currentL10n.multiFactorRecoveryCodesRotated,
  'auth.mfa_reset_by_recovery' => currentL10n.multiFactorAuthenticationWasResetAfter2,
  'auth.mfa_state_reset_by_restore' => currentL10n.multiFactorAuthenticationWasResetAfter,
  'auth.mfa_totp_disabled' => currentL10n.multiFactorAuthenticationTurnedOff,
  'auth.mfa_totp_enabled' => currentL10n.multiFactorAuthenticationEnabled,
  'auth.login_succeeded' => currentL10n.signedIn,
  'auth.login_failed' => currentL10n.signInFailed,
  'auth.logout_succeeded' => currentL10n.signedOut,
  'auth.password_changed' => currentL10n.masterPasswordChanged,
  'auth.password_change_failed' => currentL10n.couldntChangeTheMasterPassword,
  'auth.refresh_reuse_detected' => currentL10n.refreshCredentialReplayDetectedTheRelated,
  'device.registered' => currentL10n.deviceApproved2,
  'device.revoked' => currentL10n.deviceRevoked,
  'device.sessions_signed_out' => currentL10n.deviceSignedOut,
  'relay.ticket_issued' => currentL10n.sshRelayConnectionTicketIssued,
  'relay.connected' => currentL10n.sshRelayConnected,
  'remote_access.advert_updated' => currentL10n.remoteDevicesAuditAdvertUpdated,
  'remote_access.link_opened' => currentL10n.remoteDevicesAuditLinkOpened,
  'remote_access.link_closed' => currentL10n.remoteDevicesAuditLinkClosed,
  'remote_access.link_declined' => currentL10n.remoteDevicesAuditLinkDeclined,
  'remote_access.server_desktop_opened' => currentL10n.remoteDevicesAuditServerDesktopOpened,
  'vault.created' => currentL10n.vaultCreated,
  'vault.invitation_created' => currentL10n.memberInvitationCreated,
  'vault.invitation.created' => currentL10n.memberInvitationCreated,
  'vault.invitation_accepted' => currentL10n.memberInvitationAccepted,
  'vault.invitation.accepted' => currentL10n.memberInvitationAccepted,
  'vault.key_rotated' => currentL10n.vaultKeyRotated,
  'vault.key.rotated' => currentL10n.vaultKeyRotated,
  'vault.sync_batch_committed' => currentL10n.vaultEncryptedDataSynced,
  'vault.member_role_changed' => currentL10n.memberPermissionsChanged,
  'vault.member_revoked' => currentL10n.memberAccessRevoked,
  'vault.conflict_resolved' => currentL10n.vaultConflictResolved,
  'vault.ownership_transferred' => currentL10n.vaultOwnershipTransferred,
  'vault.deletion_requested' => currentL10n.vaultDeletionScheduled,
  'vault.deletion_scheduled' => currentL10n.vaultDeletionScheduled,
  'vault.deletion_cancelled' => currentL10n.vaultDeletionCancelled,
  'vault.deletion_canceled' => currentL10n.vaultDeletionCancelled,
  'vault.purged' => currentL10n.vaultPurged,
  _ => action.replaceAll('.', ' · '),
};

String _shortAuditId(String? value) {
  if (value == null || value.isEmpty) return '—';
  if (value.length <= 16) return value;
  return '${value.substring(0, 8)}…${value.substring(value.length - 5)}';
}

class _VaultRedactionReadinessPanel extends StatelessWidget {
  const _VaultRedactionReadinessPanel({
    required this.app,
    this.compact = false,
    this.showReviewDevices = false,
  });

  final AppController app;
  final bool compact;
  final bool showReviewDevices;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final devices = app.activeVaultDeviceRows
        .where(
          (device) =>
              device['status'] == 'active' &&
              device['membership_status'] == 'active',
        )
        .toList(growable: false);
    final readiness = devices
        .map(
          (device) => (
            device: device,
            status: DeviceRedactionReadiness.fromVaultDeviceRow(
              device,
              crypto: app.crypto,
            ),
          ),
        )
        .toList(growable: false);
    final readyCount = readiness
        .where(
          (item) => item.status.status == DeviceRedactionReadinessStatus.ready,
        )
        .length;
    final blockers = readiness
        .where((item) => item.status.blocksPurge)
        .toList(growable: false);
    final shownDevices = compact ? blockers.take(3).toList() : readiness;
    final cardKey = showReviewDevices
        ? const ValueKey('recycle_bin_redaction_readiness')
        : const ValueKey('vault_redaction_readiness_section');
    final tone = blockers.isEmpty ? palette.teal : palette.orange;

    return PagePanel(
      key: cardKey,
      icon: Icons.verified_user_outlined,
      title: context.l10n.redactionReadiness,
      trailing: app.vaultDeviceRowsLoading
          ? const Padding(
              padding: EdgeInsets.only(top: 1),
              child: SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          : readiness.isEmpty
          ? null
          : CountTag(
              label: context.l10n.devicesReadyFraction(
                readyCount,
                readiness.length,
              ),
              tone: tone,
            ),
      children: [
        Text(
          readiness.isEmpty
              ? context.l10n.noActiveVaultDeviceReportsAre
              : context.l10n.devicesReadinessSummary(
                  readyCount,
                  readiness.length,
                  blockers.length,
                ),
          key: const ValueKey('vault_redaction_readiness_summary'),
          style: TextStyle(color: palette.muted, fontSize: 12, height: 1.5),
        ),
        if (readiness.isNotEmpty) ...[
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              value: readyCount / readiness.length,
              minHeight: 6,
              color: tone,
              backgroundColor: palette.fill,
            ),
          ),
        ],
        if (app.vaultDeviceRowsError case final error?) ...[
          const SizedBox(height: 8),
          Text(
            error,
            key: const ValueKey('vault_redaction_readiness_error'),
            style: TextStyle(color: palette.red, fontSize: 12, height: 1.45),
          ),
        ],
        if (shownDevices.isNotEmpty) ...[
          const SizedBox(height: 10),
          for (final item in shownDevices)
            _VaultRedactionDeviceReadinessRow(
              app: app,
              device: item.device,
              readiness: item.status,
            ),
          if (compact && blockers.length > shownDevices.length)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                context.l10n.valuevalueMoreDeviceSNeedReview(
                  blockers.length - shownDevices.length,
                ),
                style: TextStyle(color: palette.muted, fontSize: 11.5),
              ),
            ),
        ] else if (!app.vaultDeviceRowsLoading &&
            app.vaultDeviceRowsError == null &&
            readiness.isNotEmpty) ...[
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.check_circle_outline, size: 16, color: palette.lime),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  context.l10n.allActiveVaultDevicesReportSupport,
                  style: TextStyle(
                    color: palette.lime,
                    fontSize: 12,
                    height: 1.4,
                  ),
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            OutlinedButton.icon(
              key: const ValueKey('vault_redaction_readiness_refresh'),
              onPressed: app.vaultDeviceRowsLoading
                  ? null
                  : () => unawaited(_refreshVaultReadinessFromUi(app)),
              icon: const Icon(Icons.refresh_rounded, size: 17),
              label: Text(context.l10n.refreshReadiness),
            ),
            if (showReviewDevices)
              TextButton.icon(
                key: const ValueKey('recycle_bin_review_trusted_devices'),
                onPressed: () {
                  Navigator.of(context).pop();
                  app.showWorkspacePage(WorkspacePage.devices);
                },
                icon: const Icon(Icons.devices_outlined, size: 17),
                label: Text(context.l10n.reviewTrustedDevices),
              ),
          ],
        ),
      ],
    );
  }
}

String _redactionReadinessLabel(
  BuildContext context,
  DeviceRedactionReadinessStatus status,
) => switch (status) {
  DeviceRedactionReadinessStatus.ready => context.l10n.devicesReadinessReady,
  DeviceRedactionReadinessStatus.missing =>
    context.l10n.devicesReadinessMissing,
  DeviceRedactionReadinessStatus.invalidated =>
    context.l10n.devicesReadinessInvalidated,
  DeviceRedactionReadinessStatus.unverifiable =>
    context.l10n.devicesReadinessUnverifiable,
  DeviceRedactionReadinessStatus.unsupported =>
    context.l10n.devicesReadinessUnsupported,
};

class _VaultRedactionDeviceReadinessRow extends StatelessWidget {
  const _VaultRedactionDeviceReadinessRow({
    required this.app,
    required this.device,
    required this.readiness,
  });

  final AppController app;
  final Map<String, dynamic> device;
  final DeviceRedactionReadiness readiness;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final deviceId = device['device_id'] as String? ?? '';
    final resolved = deviceId.isEmpty ? null : app.deviceDisplayName(deviceId);
    final rawName = (device['name'] as String?)?.trim();
    final name = resolved ??
        (rawName != null && rawName.isNotEmpty
            ? rawName
            : context.l10n.unnamedDevice);
    final shortId = deviceId.length >= 8 ? deviceId.substring(0, 8) : 'unknown';
    final statusColor = switch (readiness.status) {
      DeviceRedactionReadinessStatus.ready => palette.teal,
      DeviceRedactionReadinessStatus.missing ||
      DeviceRedactionReadinessStatus.invalidated ||
      DeviceRedactionReadinessStatus.unsupported => palette.orange,
      DeviceRedactionReadinessStatus.unverifiable => palette.red,
    };
    final statusLabel = _redactionReadinessLabel(context, readiness.status);
    return Semantics(
      key: ValueKey('vault_redaction_device-$deviceId'),
      container: true,
      label: context.l10n.vaultDeviceNameStatuslabel(name, statusLabel),
      // Rows of the panel are told apart by rhythm, not by rules.
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 7),
        child: Wrap(
          spacing: 10,
          runSpacing: 4,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: name,
                    style: TextStyle(
                      fontWeight: FontWeight.w500,
                      color: palette.text,
                    ),
                  ),
                  TextSpan(
                    text: ' · $shortId',
                    style: TextStyle(
                      color: palette.hint,
                      fontFamily: 'monospace',
                      fontSize: 11.5,
                    ),
                  ),
                ],
              ),
              style: const TextStyle(fontSize: 12.5, height: 1.4),
            ),
            _WrapStatusChip(label: statusLabel, tone: statusColor),
          ],
        ),
      ),
    );
  }
}

class _DevicesPage extends StatelessWidget {
  const _DevicesPage({required this.app});
  final AppController app;

  Widget _deviceList(BuildContext context) {
    final palette = context.palette;
    bool revoked(Map<String, dynamic> device) =>
        _trustedDeviceStatus(device['status']) == _TrustedDeviceStatus.revoked;
    final activeCount = app.devices
        .where(
          (device) =>
              _trustedDeviceStatus(device['status']) ==
              _TrustedDeviceStatus.active,
        )
        .length;
    // This device first, then the others, the most recently used first.
    DateTime used(Map<String, dynamic> device) =>
        _deviceTimestamp(device['last_active_at']) ??
        _deviceTimestamp(device['created_at']) ??
        DateTime(0);
    int order(Map<String, dynamic> a, Map<String, dynamic> b) {
      final self = app.identity?.deviceId;
      if (a['device_id'] == self) return -1;
      if (b['device_id'] == self) return 1;
      return used(b).compareTo(used(a));
    }

    final listed = app.devices.where((d) => !revoked(d)).toList()..sort(order);
    final removed = app.devices.where(revoked).toList()..sort(order);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      context.l10n.accountDevices,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: palette.text,
                      ),
                    ),
                    if (activeCount > 0)
                      CountTag(
                        label: context.l10n.devicesActiveCount(activeCount),
                        tone: palette.teal,
                      ),
                  ],
                ),
              ),
              if (app.devices.isNotEmpty)
                IconButton(
                  tooltip: context.l10n.refreshDevices,
                  onPressed: () => _refreshDevicesFromUi(app),
                  icon: const Icon(Icons.refresh_rounded),
                ),
            ],
          ),
        ),
        if (app.devices.isEmpty)
          _DevicesEmptyRow(
            title: context.l10n.noDeviceListLoaded,
            action: OutlinedButton.icon(
              onPressed: () => _refreshDevicesFromUi(app),
              icon: const Icon(Icons.refresh_rounded),
              label: Text(context.l10n.refreshDevices),
            ),
          )
        else ...[
          for (var i = 0; i < listed.length; i++) ...[
            if (i > 0) const SizedBox(height: 8),
            _TrustedDeviceTile(app: app, device: listed[i]),
          ],
          if (removed.isNotEmpty) ...[
            const SizedBox(height: 8),
            _RevokedDevices(app: app, devices: removed),
          ],
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final approve = app.activeVault == null
        ? FilledButton.icon(
            onPressed: () => _approveDevice(context, app),
            icon: const Icon(Icons.person_add_alt_1_outlined),
            label: Text(context.l10n.approveEnrollment),
          )
        : FilledButton.icon(
            onPressed: app.activeVault?.canWrite == true
                ? () => _approveDevice(context, app)
                : null,
            icon: const Icon(Icons.person_add_alt_1_outlined),
            label: Text(context.l10n.approveEnrollment),
          );
    return SingleChildScrollView(
      padding: AppDensity.of(context).pagePadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PageHeader(
            title: context.l10n.trustedDevices,
            actions: [approve],
          ),
          const SizedBox(height: 22),
          LayoutBuilder(
            builder: (context, box) {
              final list = _deviceList(context);
              if (app.activeVault == null) return list;
              final readiness = _VaultRedactionReadinessPanel(app: app);
              if (box.maxWidth < 1000) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [list, const SizedBox(height: 24), readiness],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(flex: 7, child: list),
                  const SizedBox(width: 20),
                  Expanded(flex: 5, child: readiness),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

/// "No devices loaded" row with the action that loads them.
class _DevicesEmptyRow extends StatelessWidget {
  const _DevicesEmptyRow({required this.title, required this.action});

  final String title;
  final Widget action;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: _blockFill(context),
        borderRadius: BorderRadius.circular(_blockRadius(context)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: palette.teal.withValues(alpha: .12),
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.devices_other_outlined,
                size: 18,
                color: palette.teal,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: palette.text,
                    ),
                  ),
                  const SizedBox(height: 10),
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

/// One account device: name, platform and last activity, with what can be done
/// with it. Ids and key fingerprints are in [_DeviceDetailsDialog].
class _TrustedDeviceTile extends StatelessWidget {
  const _TrustedDeviceTile({required this.app, required this.device});

  final AppController app;
  final Map<String, dynamic> device;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final l10n = context.l10n;
    final id = device['device_id'] as String? ?? 'unknown';
    final current = id == app.identity?.deviceId;
    final status = _trustedDeviceStatus(device['status']);
    final signedIn = device['signed_in'];
    final platform = _devicePlatform(device);
    final name = _deviceDisplayName(l10n, device);
    final revokedAt = _deviceTimestamp(device['revoked_at']);
    final lastActive = _deviceTimestamp(device['last_active_at']);
    final createdAt = _deviceTimestamp(device['created_at']);
    final dateFormat = DateFormat.yMMMd(l10n.localeName).add_jm();
    final active = status == _TrustedDeviceStatus.active;
    final tone = current
        ? palette.lime
        : active
        ? palette.teal
        : palette.muted;
    final blockRadius = _blockRadius(context);
    final cardFill = _blockFill(context);

    final about = [
      ?_devicePlatformName(platform),
      if (active && signedIn == false) l10n.signedOut,
      if (revokedAt != null)
        l10n.revokedFormat2(dateFormat.format(revokedAt))
      else if (lastActive != null)
        l10n.devicesLastActive(dateFormat.format(lastActive))
      else if (createdAt != null)
        l10n.createdFormat(dateFormat.format(createdAt)),
    ].join(' · ');

    // A finger keeps the full tap target.
    final buttonDensity = AppDensity.of(context).isCompact
        ? VisualDensity.compact
        : null;
    final actions = <Widget>[
      if (!current && active && signedIn == true)
        Tooltip(
          message: l10n.signOutDevice,
          child: OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              visualDensity: buttonDensity,
            ),
            onPressed: () => _signOutDevice(context, app, id, name),
            icon: const Icon(Icons.logout_rounded, size: 16),
            label: Text(l10n.devicesSignOutAction),
          ),
        ),
      if (!current && active)
        Tooltip(
          message: l10n.revokeDevice,
          child: OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              visualDensity: buttonDensity,
              foregroundColor: palette.red,
            ),
            onPressed: () async {
              if (await _confirmRevokeDevice(context, name) != true) {
                return;
              }
              try {
                await app.revokeDevice(id);
              } catch (error) {
                if (context.mounted) {
                  _snack(context, app.friendlyError(error), error: true);
                }
              }
            },
            icon: const Icon(Icons.block_rounded, size: 16),
            label: Text(l10n.devicesRevokeAction),
          ),
        ),
    ];
    final details = IconButton(
      key: ValueKey('device_details_$id'),
      tooltip: l10n.devicesDetails,
      onPressed: () => showAppDialog<void>(
        context: context,
        builder: (_) => _DeviceDetailsDialog(app: app, device: device),
      ),
      icon: const Icon(Icons.info_outline_rounded),
    );

    return DecoratedBox(
      decoration: BoxDecoration(
        color: current
            ? palette.tinted(palette.lime, base: cardFill)
            : cardFill,
        borderRadius: BorderRadius.circular(blockRadius),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(13, 11, 9, 11),
        child: LayoutBuilder(
          builder: (context, box) {
            final wide = box.maxWidth >= 540;
            final header = Row(
              children: [
                // A narrow phone needs the width for the name.
                if (box.maxWidth >= 260) ...[
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: tone.withValues(alpha: .13),
                      // 13px in from the card's corner.
                      borderRadius: BorderRadius.circular(
                        concentricRadius(
                          blockRadius,
                          13,
                          floor: AppDensity.of(context).radiusSm,
                        ),
                      ),
                    ),
                    child: Icon(_devicePlatformIcon(platform), color: tone, size: 19),
                  ),
                  const SizedBox(width: 12),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            name,
                            style: TextStyle(
                              fontSize: 14,
                              height: 1.3,
                              fontWeight: FontWeight.w600,
                              color: active ? palette.text : palette.muted,
                            ),
                          ),
                          if (current)
                            Semantics(
                              container: true,
                              label: l10n.currentDevice,
                              child: ExcludeSemantics(
                                child: CountTag(
                                  label: l10n.devicesThisDevice,
                                  tone: palette.lime,
                                ),
                              ),
                            ),
                          if (status == _TrustedDeviceStatus.unknown)
                            _WrapStatusChip(
                              label: l10n.devicesStatusUnknown,
                              tone: palette.muted,
                            ),
                        ],
                      ),
                      if (about.isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Text(
                          about,
                          style: TextStyle(color: palette.muted, fontSize: 12),
                        ),
                      ],
                    ],
                  ),
                ),
                if (wide)
                  for (final action in actions) ...[
                    const SizedBox(width: 8),
                    action,
                  ],
                const SizedBox(width: 4),
                details,
              ],
            );
            if (wide || actions.isEmpty) return header;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                header,
                const SizedBox(height: 8),
                Wrap(spacing: 8, runSpacing: 8, children: actions),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Revoked devices: one closed row with their number, opened on demand.
class _RevokedDevices extends StatefulWidget {
  const _RevokedDevices({required this.app, required this.devices});

  final AppController app;
  final List<Map<String, dynamic>> devices;

  @override
  State<_RevokedDevices> createState() => _RevokedDevicesState();
}

class _RevokedDevicesState extends State<_RevokedDevices> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          color: _blockFill(context),
          borderRadius: BorderRadius.circular(_blockRadius(context)),
          clipBehavior: Clip.antiAlias,
          child: Semantics(
            button: true,
            expanded: _open,
            child: InkWell(
              key: const ValueKey('devices_revoked_toggle'),
              onTap: () => setState(() => _open = !_open),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(13, 14, 13, 14),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        context.l10n.devicesRevokedCount(widget.devices.length),
                        style: TextStyle(color: palette.muted, fontSize: 13),
                      ),
                    ),
                    Icon(
                      _open
                          ? Icons.expand_less_rounded
                          : Icons.expand_more_rounded,
                      color: palette.muted,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (_open)
          for (final device in widget.devices) ...[
            const SizedBox(height: 8),
            _TrustedDeviceTile(app: widget.app, device: device),
          ],
      ],
    );
  }
}

/// What identifies a device, each value with a copy button.
class _DeviceDetailsDialog extends StatelessWidget {
  const _DeviceDetailsDialog({required this.app, required this.device});

  final AppController app;
  final Map<String, dynamic> device;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final l10n = context.l10n;
    final dateFormat = DateFormat.yMMMd(l10n.localeName).add_jm();
    final createdAt = _deviceTimestamp(device['created_at']);
    final lastActive = _deviceTimestamp(device['last_active_at']);
    final revokedAt = _deviceTimestamp(device['revoked_at']);
    final activity = device['activity'] as Map<String, dynamic>?;
    final muted = TextStyle(color: palette.muted, fontSize: 12, height: 1.6);
    return AlertDialog(
      scrollable: true,
      title: Text(_deviceDisplayName(l10n, device)),
      content: SizedBox(
        width: appDialogWidth(context, 520),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (createdAt != null)
              Text(
                l10n.createdFormat(dateFormat.format(createdAt)),
                style: muted,
              ),
            if (lastActive != null)
              Text(
                l10n.devicesLastActive(dateFormat.format(lastActive)),
                style: muted,
              ),
            if (revokedAt != null)
              Text(
                l10n.revokedFormat2(dateFormat.format(revokedAt)),
                style: muted,
              ),
            const SizedBox(height: 8),
            _CopyableValue(
              label: l10n.deviceId,
              value: Future.value('${device['device_id']}'),
            ),
            for (final (label, key) in [
              (l10n.signingKeyFingerprint, 'signing_public_key'),
              (l10n.encryptionKeyFingerprint, 'encryption_public_key'),
            ])
              if (device[key] case final String encoded)
                _CopyableValue(
                  label: label,
                  value: app.publicKeyFingerprint(encoded),
                ),
            if (_devicePlatform(device) == 'web') ...[
              const SizedBox(height: 8),
              _browserDeviceActivity(context, activity!),
            ],
            const SizedBox(height: 8),
            _deviceCapabilitySummary(context, app, device),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.close),
        ),
      ],
    );
  }
}

class _CopyableValue extends StatefulWidget {
  const _CopyableValue({required this.label, required this.value});

  final String label;
  final Future<String> value;

  @override
  State<_CopyableValue> createState() => _CopyableValueState();
}

class _CopyableValueState extends State<_CopyableValue> {
  // Kept: a rebuild of the dialog must not compute the fingerprint again.
  late final Future<String> _value = widget.value;

  @override
  Widget build(BuildContext context) => FutureBuilder<String>(
    future: _value,
    builder: (context, snapshot) {
      final value = snapshot.data;
      return Row(
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.label,
                    style: TextStyle(
                      color: context.palette.muted,
                      fontSize: 11,
                    ),
                  ),
                  SelectableText(
                    value ?? '—',
                    style: const TextStyle(
                      fontSize: 12,
                      fontFamily: 'monospace',
                    ),
                  ),
                ],
              ),
            ),
          ),
          IconButton(
            tooltip: '${context.l10n.copy} · ${widget.label}',
            onPressed: value == null
                ? null
                : () async {
                    await Clipboard.setData(ClipboardData(text: value));
                    if (context.mounted) {
                      _snack(context, context.l10n.copied);
                    }
                  },
            icon: const Icon(Icons.copy_rounded, size: 18),
          ),
        ],
      );
    },
  );
}

String? _devicePlatform(Map<String, dynamic> device) =>
    (device['activity'] as Map<String, dynamic>?)?['platform'] as String?;

String _deviceDisplayName(
  AppLocalizations l10n,
  Map<String, dynamic> device,
) {
  if (_devicePlatform(device) == 'web') return l10n.browserDevice;
  return (device['activity'] as Map<String, dynamic>?)?['device_name']
          as String? ??
      device['name'] as String? ??
      l10n.unnamedDevice;
}

/// A browser is named as such, so it needs no platform beside its name.
String? _devicePlatformName(String? platform) => switch (platform) {
  'windows' => 'Windows',
  'macos' => 'macOS',
  'linux' => 'Linux',
  'android' => 'Android',
  'ios' => 'iOS',
  _ => null,
};

IconData _devicePlatformIcon(String? platform) => switch (platform) {
  'web' => Icons.language_rounded,
  'ios' || 'android' => Icons.smartphone_rounded,
  'windows' || 'macos' || 'linux' => Icons.computer_rounded,
  _ => Icons.devices_rounded,
};

Widget _browserDeviceActivity(
  BuildContext context,
  Map<String, dynamic> activity,
) {
  final agent = activity['user_agent'] as String?;
  final lastIp = activity['last_ip'] as String?;
  final history =
      (activity['ip_history'] as List?)?.whereType<String>() ?? const <String>[];
  final style = TextStyle(
    color: context.palette.muted,
    fontSize: 11.5,
    height: 1.5,
  );
  return Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (agent != null) Text(agent, style: style),
        if (lastIp != null)
          Text(context.l10n.browserLastIp(lastIp), style: style),
        if (history.isNotEmpty)
          Text(
            context.l10n.browserPreviousIps(history.join(', ')),
            style: style,
          ),
      ],
    ),
  );
}

Widget _deviceCapabilitySummary(
  BuildContext context,
  AppController app,
  Map<String, dynamic> device,
) {
  final textStyle = TextStyle(
    color: context.palette.muted,
    fontSize: 11,
    height: 1.45,
  );
  final rawReport = device['capability_report'];
  if (rawReport == null) {
    return Text(currentL10n.compatibilityReportNotReported, style: textStyle);
  }

  try {
    final accountId = app.session?.accountId;
    final deviceId = device['device_id'];
    final signingKeyText = device['signing_public_key'];
    if (accountId == null ||
        deviceId is! String ||
        signingKeyText is! String ||
        rawReport is! Map) {
      throw FormatException(currentL10n.deviceCompatibilityReportIsInvalid);
    }
    final signingKey = decodeBase64Url(signingKeyText);
    if (signingKey.length != 32 ||
        encodeBase64Url(signingKey) != signingKeyText) {
      throw FormatException(currentL10n.deviceCapabilitySignerIsInvalid);
    }
    final verified = app.crypto.verifyDeviceCapabilityReport(
      report: Map<String, dynamic>.from(rawReport),
      expectedAccountId: accountId,
      expectedDeviceId: deviceId,
      signingPublicKey: signingKey,
    );
    final attachmentVersions = verified.hostAttachmentManifestVersions.join(
      ', ',
    );
    return Text(
      currentL10n.verifiedCapabilitiesReportRevisionRevisionRecord(verified.revision, verified.maxRecordSchema, attachmentVersions, adminBytes(verified.maxAttachmentBytes),
      ),
      style: textStyle,
    );
  } on Object {
    return Text(
      currentL10n.compatibilityReportUnverifiedDetailsHidden,
      style: TextStyle(color: context.palette.red, fontSize: 11, height: 1.45),
    );
  }
}

enum _TrustedDeviceStatus { active, revoked, unknown }

_TrustedDeviceStatus _trustedDeviceStatus(Object? value) =>
    switch (value?.toString().toLowerCase()) {
      'active' => _TrustedDeviceStatus.active,
      'revoked' => _TrustedDeviceStatus.revoked,
      _ => _TrustedDeviceStatus.unknown,
    };

DateTime? _deviceTimestamp(Object? value) {
  if (value is! String) return null;
  return DateTime.tryParse(value)?.toLocal();
}

Future<void> _signOutDevice(
  BuildContext context,
  AppController app,
  String id,
  String name,
) async {
  final confirmed = await showAppDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      scrollable: true,
      title: Text(context.l10n.signOutDeviceTitle),
      content: Text(context.l10n.signOutDeviceDescription(name)),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(context.l10n.cancel2),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(context.l10n.signOutDevice),
        ),
      ],
    ),
  );
  if (confirmed != true || !context.mounted) return;
  try {
    await app.signOutDevice(id);
  } catch (error) {
    if (context.mounted) _snack(context, app.friendlyError(error), error: true);
  }
}

Future<bool?> _confirmRevokeDevice(
  BuildContext context,
  String name) => showAppDialog<bool>(
  context: context,
  builder: (context) => AlertDialog(
    scrollable: true,
    title: Text(context.l10n.revokeDevice2),
    content: Text(
      context.l10n.nameWillLoseAccountAccessAnd(name)),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context, false),
        child: Text(context.l10n.cancel2),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, true),
        style: FilledButton.styleFrom(backgroundColor: context.palette.red),
        child: Text(context.l10n.revokeDevice),
      ),
    ],
  ),
);

Future<void> _approveDevice(BuildContext context, AppController app) async {
  final enrollment = TextEditingController();
  Map<String, dynamic>? target;
  final response = await showAppDialog<String>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setDialogState) => AlertDialog(
        scrollable: true,
        title: Text(
          target == null
              ? context.l10n.reviewDeviceEnrollment
              : context.l10n.approveValuevalue('${target!['name'] ?? context.l10n.unnamedDevice}',
                ),
        ),
        content: SizedBox(
          width: appDialogWidth(context, 540),
          child: target == null
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextField(
                      controller: enrollment,
                      minLines: 6,
                      maxLines: 11,
                      decoration: InputDecoration(
                        labelText: context.l10n.enrollmentJson,
                      ),
                    ),
                  ],
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    DetailLine(
                      label: context.l10n.newDevice,
                      value:
                          target!['name'] as String? ??
                          context.l10n.unnamedDevice,
                    ),
                    DetailLine(
                      label: context.l10n.deviceId,
                      value: target!['device_id'] as String? ?? '—',
                    ),
                    const SizedBox(height: 7),
                    Text(
                      context.l10n.signingKeyFingerprint,
                      style: TextStyle(color: context.palette.muted, fontSize: 11,
                      ),
                    ),
                    PublicFingerprint(
                      app: app,
                      encodedKey: target!['signing_public_key'] as String?,
                      color: context.palette.lime,
                    ),
                    const SizedBox(height: 9),
                    Text(
                      context.l10n.encryptionKeyFingerprint,
                      style: TextStyle(color: context.palette.muted, fontSize: 11,
                      ),
                    ),
                    PublicFingerprint(
                      app: app,
                      encodedKey: target!['encryption_public_key'] as String?,
                      color: context.palette.teal,
                    ),
                    const SizedBox(height: 13),
                    WorkspaceWarning(
                      text: context.l10n.byApprovingThisActiveMemberDevice,
                    ),
                  ],
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(context.l10n.cancel2),
          ),
          if (target != null)
            TextButton(
              onPressed: () => setDialogState(() => target = null),
              child: Text(context.l10n.back),
            ),
          if (target == null)
            FilledButton(
              onPressed: () {
                try {
                  final decoded = jsonDecode(enrollment.text);
                  if (decoded is! Map<String, dynamic> ||
                      decoded['format'] != 'atermius-device-enrollment-v1' ||
                      decoded['device'] is! Map)
                    {
throw FormatException(
                      context.l10n.enrollmentJsonIsNotValid,
                    );
}
                  if (decoded['account_id'] != app.account?.accountId)
                    {
throw FormatException(
                      context.l10n.thisRequestBelongsToAnotherAccount,
                    );
}
                  setDialogState(
                    () => target = Map<String, dynamic>.from(
                      decoded['device'] as Map,
                    ),
                  );
                } catch (error) {
                  _snack(context, app.friendlyError(error), error: true);
                }
              },
              child: Text(context.l10n.reviewKeys),
            )
          else
            FilledButton.icon(
              onPressed: () async {
                try {
                  final approved = await app.approveDeviceEnrollment(
                    enrollment.text,
                  );
                  if (context.mounted) Navigator.pop(context, approved);
                } catch (error) {
                  if (context.mounted)
                    _snack(context, app.friendlyError(error), error: true);
                }
              },
              icon: const Icon(Icons.verified_user_outlined, size: 17),
              label: Text(context.l10n.approveSealKeys),
            ),
        ],
      ),
    ),
  );
  enrollment.dispose();
  if (response == null || !context.mounted) return;
  final export = TextEditingController(text: response);
  await showAppDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(context.l10n.deviceApproved),
      content: SizedBox(
        width: appDialogWidth(context, 520),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              context.l10n.copyThisResponseToTheNew),
            const SizedBox(height: 12),
            TextField(
              controller: export,
              readOnly: true,
              minLines: 5,
              maxLines: 9,
            ),
          ],
        ),
      ),
      actions: [
        TextButton.icon(
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: response));
            if (context.mounted) _snack(context, context.l10n.approvalJsonCopied);
          },
          icon: const Icon(Icons.copy),
          label: Text(context.l10n.copy),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: Text(context.l10n.done2),
        ),
      ],
    ),
  );
  export.dispose();
}

class _PageHeading extends StatelessWidget {
  const _PageHeading({required this.title, this.trailing});
  final String title;
  final Widget? trailing;
  @override
  Widget build(BuildContext context) =>
      PageHeader(title: title, actions: [?trailing]);
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.body,
    this.action,
  });
  final IconData icon;
  final String title;
  final String? body;
  final Widget? action;
  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: EdgeInsets.symmetric(
        horizontal: AppDensity.of(context).space7,
        vertical: AppDensity.of(context).isCompact ? 32 : 40,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: AppDensity.of(context).isCompact ? 44 : 48,
            height: AppDensity.of(context).isCompact ? 44 : 48,
            decoration: BoxDecoration(
              color: context.palette.fill,
              borderRadius: BorderRadius.circular(
                AppDensity.of(context).radiusLg,
              ),
            ),
            child: Icon(icon, color: context.palette.muted),
          ),
          const SizedBox(height: 14),
          Text(
            title,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600),
          ),
          if (body != null) ...[
            const SizedBox(height: 7),
            ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: appDialogWidth(context, 470),
              ),
              child: Text(
                body!,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: context.palette.muted,
                  fontSize: 12,
                  height: 1.55,
                ),
              ),
            ),
          ],
          if (action != null) ...[const SizedBox(height: 16), action!],
        ],
      ),
    ),
  );
}

class _Tag extends StatelessWidget {
  const _Tag({required this.label});
  final String label;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
    decoration: BoxDecoration(
      color: context.palette.fill,
      borderRadius: BorderRadius.circular(AppDensity.of(context).radiusSm),
    ),
    child: Text(
      label,
      style: TextStyle(fontSize: 9, color: context.palette.muted),
    ),
  );
}

Future<bool?> _confirmDelete(
  BuildContext context,
  String name, {
  String? description,
}) => showAppDialog<bool>(
  context: context,
  builder: (context) => AlertDialog(
    title: Text(context.l10n.deleteThisItem),
    content: Text(
      description ?? context.l10n.hostsDeleteConfirmBody(name),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context, false),
        child: Text(context.l10n.cancel2),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, true),
        style: FilledButton.styleFrom(backgroundColor: context.palette.red),
        child: Text(context.l10n.delete2),
      ),
    ],
  ),
);

String _statusLabel(String status) => switch (status) {
  'idle' => currentL10n.idle,
  'not_verified' => currentL10n.syncHealthNotVerified,
  'records_unavailable' => currentL10n.syncHealthRecordsUnavailable,
  'pending' => currentL10n.pending,
  'syncing' => currentL10n.syncing,
  'deletion_pending' => currentL10n.vaultDeletionPendingReadOnly,
  'read_only' => currentL10n.readOnly,
  'snapshot_recovering' => currentL10n.rebuildingSnapshot,
  'retry_wait' => currentL10n.retryQueued,
  'resnapshot_required' => currentL10n.snapshotNeeded,
  'snapshot_too_large' => currentL10n.snapshotExceedsClientLimit,
  'epoch_update_required' => currentL10n.keyUpdateNeeded,
  'revoked' => currentL10n.deviceRevoked3,
  'auth_required' => currentL10n.signInNeeded,
  'offline' => currentL10n.offline,
  'error' => currentL10n.syncError,
  _ => currentL10n.syncError,
};

/// Whether [status] is a healthy state with no issue to report.
bool _syncIssueIsNone(String status) => const {
  'idle',
  'not_verified',
  'pending',
  'syncing',
  'read_only',
  'deletion_pending',
}.contains(status);

String _syncIssueCategoryLabel(String status) => switch (status) {
  'idle' ||
  'pending' ||
  'syncing' ||
  'read_only' ||
  'deletion_pending' => currentL10n.none,
  'snapshot_recovering' => currentL10n.recoveryInProgress,
  'resnapshot_required' => currentL10n.recoveryRequired,
  'snapshot_too_large' => currentL10n.snapshotSizeLimit,
  'epoch_update_required' => currentL10n.vaultKeyState,
  'auth_required' => currentL10n.syncIssueSignInRequired,
  'revoked' => currentL10n.deviceAccessRevoked,
  'offline' => currentL10n.networkUnavailable,
  'retry_wait' => currentL10n.retryPending,
  'error' => currentL10n.syncServiceError,
  _ => currentL10n.otherSyncIssue,
};

String _topBarSyncLabel(String status, int pendingCount) {
  if ((status == 'idle' || status == 'pending') && pendingCount > 0) {
    return '$pendingCount pending';
  }
  return _statusLabel(status);
}

/// Connects [host] like [connectHostWithSource]. A view of a protocol other
/// than the Host's default ("Open with RDP", a quick connect for one
/// protocol) opens that protocol directly.
Future<void> _connectHostView(
  BuildContext context,
  AppController app,
  HostRecord host,
) => host.isProtocolView
    ? app.openTerminalTab(host)
    : connectHostWithSource(context, app, host);

/// The protocol a saved layout pane connects with: its kind, SSH for a
/// file pane; null for a kind this version does not know.
HostProtocol? combinationPaneProtocol(String kind) =>
    kind == 'sftp' || kind == 'scp'
    ? HostProtocol.ssh
    : HostProtocol.values.where((p) => p.name == kind).firstOrNull;

/// Editor entry for the saved Host behind a session, offered wherever the
/// session shows its connection (failed-connection surface, connection
/// properties). Null when [host] is not a saved Host of a writable Vault.
/// After a save, [retryTabId] (still on its initial-connection surface)
/// connects again with the edited Host.
VoidCallback? _sessionHostEditAction(
  BuildContext context,
  AppController app,
  HostRecord? host, {
  String? retryTabId,
}) {
  if (host == null ||
      app.activeVault?.canWrite != true ||
      app.hosts.every((item) => item.id != host.id)) {
    return null;
  }
  return () => unawaited(() async {
    // The editor opens on the protocol the session uses.
    final stored = app.hosts.where((item) => item.id == host.id).firstOrNull;
    final latest = stored?.tryForProtocol(host.protocol) ?? stored;
    if (latest == null || !context.mounted) return;
    final saved = await showCloudHostEditor(context, app, existing: latest);
    if (!saved || retryTabId == null) return;
    // An attempt still loading was prepared with the Host as it was: stop it
    // and connect with what was just saved.
    if (app.terminalTabFor(retryTabId)?.connectProgress.isLoading == true) {
      await app.cancelTerminalConnect(retryTabId);
    }
    if (app.canRetryTerminalConnect(retryTabId)) {
      await app.retryTerminalConnect(retryTabId);
    }
  }());
}

/// Merges saved Hosts that share an address into one multi-protocol Host
/// ([showMergeHostsDialog]): saves the merged Host, points the Hosts that
/// jumped through a merged one at it, then moves the merged ones to the
/// recycle bin. [focusHostId] offers only that Host's address.
Future<void> mergeCloudHosts(
  BuildContext context,
  AppController app, {
  String? focusHostId,
}) async {
  final vaultId = app.activeVault?.id, accountId = app.session?.accountId;
  final api = app.api, generation = app.vaultSelectionGeneration;
  bool current() =>
      context.mounted &&
      app.activeVault?.id == vaultId &&
      app.session?.accountId == accountId &&
      identical(app.api, api) &&
      app.vaultSelectionGeneration == generation;
  if (app.activeVault?.canWrite != true) return;
  final snapshot = List<HostRecord>.of(app.hosts);
  final plan = await showMergeHostsDialog(
    context,
    hosts: snapshot,
    focusHostId: focusHostId,
  );
  if (plan == null || !plan.canMerge || !current()) return;
  try {
    final original = snapshot.firstWhere((host) => host.id == plan.merged.id);
    await app.saveHostFromEditor(
      original: original.canonical,
      edited: plan.merged,
    );
    final absorbedIds = {for (final host in plan.absorbed) host.id};
    for (final edited in repointJumpHosts(
      app.hosts,
      absorbedIds,
      plan.merged.id,
    )) {
      if (!current()) return;
      final latest = app.hosts.where((host) => host.id == edited.id).firstOrNull;
      if (latest == null) continue;
      await app.saveHostFromEditor(original: latest.canonical, edited: edited);
    }
    for (final absorbed in plan.absorbed) {
      if (!current()) return;
      final latest = app.hosts
          .where((host) => host.id == absorbed.id)
          .firstOrNull;
      if (latest != null) await app.deleteHost(latest);
    }
    if (context.mounted) {
      _snack(context, context.l10n.mpUiMergedNotice(plan.merged.name));
    }
  } catch (error) {
    if (context.mounted) {
      _snack(context, app.friendlyError(error), error: true);
    }
  }
}

/// Account workspace: move a desktop tab into its own window (terminal-style
/// lifecycle: closing the window closes the tab, losing it restores the tab).
Future<bool> _detachCloudDesktop(
  AppController app,
  String id, {
  SavedWindowPlacement? initialPlacement,
  WindowTabReceiver? receiver,
}) async {
  final tab = app.terminalTabFor(id);
  final desktop = tab?.desktop;
  if (tab == null || tab.closed || desktop == null || tab.isMoved) return false;
  return DesktopTabWindows.detach(
    receiver: receiver,
    windows: ApplicationWindows.instance,
    owner: app,
    tabId: id,
    session: desktop,
    title: tab.host?.name ?? currentL10n.remoteDesktop2,
    initialPlacement: initialPlacement,
    workspace: movedTabCloudWorkspace,
    hostId: tab.host?.id,
    onDetached: () => app.markTerminalDetached(id, true),
    onUserClosed: () => app.closeTerminalTab(id),
    onRestored: () {
      app.markTerminalDetached(id, false);
      app.showWorkspacePage(WorkspacePage.terminal);
    },
  );
}

/// Account workspace: one window per remote monitor; returns how many failed.
Future<int> _openCloudDesktopMonitors(AppController app, String id) async {
  final tab = app.terminalTabFor(id);
  final desktop = tab?.desktop;
  if (tab == null || tab.closed || desktop == null) return 0;
  final expected = desktop.rdpConfig?.monitors.length ?? 0;
  final opened = await DesktopTabWindows.openMonitors(
    windows: ApplicationWindows.instance,
    owner: app,
    tabId: id,
    session: desktop,
    title: tab.host?.name ?? currentL10n.remoteDesktop2,
  );
  return expected - opened;
}
