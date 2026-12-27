import 'dart:async';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../api/api_client.dart';
import '../app_controller.dart';
import '../app_update/app_update_controller.dart';
import '../cloud/host_activity.dart';
import '../console/local_console.dart';
import '../credential_visibility/credential_visibility_service.dart';
import '../desktop/window/desktop_window.dart';
import '../domain/connection_source.dart';
import '../domain/models.dart';
import '../domain/open_workspace_snapshot.dart';
import '../domain/quick_connect.dart';
import '../domain/window_combination.dart';
import '../domain/window_placement.dart';
import '../l10n/l10n.dart';
import '../mcp/app_mcp_workspace.dart';
import '../mcp/mcp_service.dart';
import '../mcp/mcp_ui.dart' show McpUiGuard;
import '../mcp/mcp_workspace.dart';
import '../platform/application_windows.dart';
import '../platform/file_window_tracking.dart';
import '../platform/files_window_launch.dart';
import '../platform/server_hosted.dart';
import '../platform/window_geometry.dart';
import '../platform/window_tab_transfer.dart';
import '../remote_access/attach/desktop_attach_client.dart'
    show RemoteMirroredDesktop;
import '../remote_access/attach/remote_tab_binding.dart' show RemoteTabBinding;
import '../remote_access/attach/terminal_attach_client.dart'
    show RemoteAttachedConsole;
import '../remote_access/contracts.dart'
    show RemoteAccessException, RemoteErrorCode;
import '../remote_access/core/remote_access_l10n.dart';
import '../ssh/host_operating_system_persistence.dart';
import '../ssh/host_operating_system_probe.dart';
import '../ssh/scp_transfer_activity.dart';
import '../ssh/scp_transfer_types.dart';
import '../ssh/ssh_service.dart';
import '../storage/secure_store.dart';
import '../sync/local_vault_import.dart';
import '../telnet/telnet_ui.dart';
import '../terminal/live_terminal_window.dart';
import '../terminal/moved_tab.dart';
import '../terminal/terminal_shortcuts.dart';
import '../web/page_address.dart';
import '../web_update/web_app_update_factory.dart';
import '../web_update/web_app_update_monitor.dart';
import 'admin_panel.dart';
import 'admin_sections.dart';
import 'app_motion.dart';
import 'app_notice.dart';
import 'app_theme.dart';
import 'app_update_widgets.dart';
import 'cloud_access/team_key_notices.dart' show TeamKeyNotices;
import 'cloud_access/team_vaults.dart';
import 'cloud_ssh.dart';
import 'cloud_workspace/desktop_windows.dart';
import 'cloud_workspace/group_editor.dart';
import 'cloud_workspace/home_menu.dart';
import 'cloud_workspace/host_actions.dart';
import 'cloud_workspace/navigation.dart';
import 'cloud_workspace/ssh_host_key_review.dart';
import 'cloud_workspace/sync_status.dart';
import 'cloud_workspace/terminal_page.dart';
import 'cloud_workspace/web_update_banner.dart';
import 'cloud_workspace/workspace_page.dart';
import 'credential_visibility/credential_visibility_widgets.dart';
import 'dialog_frames.dart';
import 'file_workspace_tabs.dart';
import 'group_session_layout.dart';
import 'home_sidebar.dart' show HomeSidebarFrame, HomeSidebarLayout;
import 'home_vault_switch.dart';
import 'host_activity_ui.dart';
import 'host_file_session.dart';
import 'host_login_copy.dart';
import 'host_search_field.dart';
import 'host_search_palette.dart';
import 'insecure_server_widgets.dart';
import 'mcp_password_export.dart';
import 'mcp_ui_protected.dart';
import 'mcp_ui_semantics.dart';
import 'multi_protocol_dialogs.dart';
import 'new_window.dart';
import 'open_workspace_restore.dart';
import 'remote_access_pin_dialogs.dart';
import 'remote_devices_page.dart';
import 'session_workspace.dart';
import 'settings_scaffold.dart';
import 'ssh_forwarding_cloud_source.dart';
import 'ssh_forwarding_page.dart';
import 'ssh_user_info_dialog.dart';
import 'tab_duplicate_setting.dart';
import 'tab_throw.dart';
import 'terminal_palette.dart';
import 'terminal_tools_sidebar.dart';
import 'vault_lifecycle.dart';
import 'vault_record_editors.dart';
import 'vault_succession_notice.dart';
import 'wallpaper.dart';
import 'window_combinations.dart';
import 'workspace_chrome_surface.dart';
import 'workspace_controls.dart';
import 'workspace_status_bar.dart';
import 'workspace_tab_bar.dart';
import 'workspace_tab_preview.dart';
import 'workspace_widgets.dart';

export 'cloud_workspace/host_actions.dart' show mergeCloudHosts;
export 'cloud_workspace/terminal_page.dart' show terminalStateLabel;
export 'vault_lifecycle.dart' show VaultLifecycleTile;
export 'vault_record_editors.dart'
    show editRecordOfOpenVault, hostEditorConnectionSources;

const _uuid = Uuid();

/// How long the notice of a Host opened here by another device stays up:
/// longer than an ordinary notice, since someone at this device may only now
/// look over (a pointer resting on it keeps it up).
const remoteHostOpenedNoticeDuration = Duration(seconds: 8);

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

  /// The controller and source survive leaving the page. A null builder
  /// hides the forwarding destination in both menus.
  Widget Function()? get _forwardingPageBuilder => _buildSshForwardingPage;

  final _terminalTools = TerminalToolsWorkspace();
  late String _searchVaultId = app.currentVaultId;
  final _terminalPageKey = GlobalKey<CloudTerminalPageState>();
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
        )) {
      return null;
    }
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
    if (kIsWeb && !app.usingCachedWorkspace &&
        app.instance?.capabilities.contains('business_portal_v1') == true) {
      final target = Uri.base.queryParameters['portal'];
      if (target != null && RegExp(r'^/(admin|user)(/[a-z-]+)?$').hasMatch(target)) {
        WidgetsBinding.instance.addPostFrameCallback((_) async {
          if (!mounted || app.workspaceLocked) return;
          try {
            await app.withActiveAccountRequest((api) => api.post('/api/v1/business/session'));
            if (mounted && !app.workspaceLocked) openBusinessPage(target);
          } catch (error) {
            if (mounted) AppNotices.of(context).show(app.friendlyError(error));
          }
        });
      }
    }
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
        currentHost: (id) =>
            app.hosts.where((host) => host.id == id).firstOrNull,
        credentialFor: (host) => app
            .resolveHostCredential(
              host: host,
              groupId: host.groupId,
              hostCredentialId: host.credentialId,
            )
            .credential,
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
    // Leave saved browser tabs untouched until Relay can restore them.
    if (serverHostedClient && !app.usingCachedWorkspace) {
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
      confirmSshHostKey(context, endpoint: endpoint, fingerprint: fingerprint);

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
    return confirmSshHostKey(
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

  Future<String?> _receiveTransferredFiles(
    FilesWindowLaunch launch,
    bool Function() current,
  ) async {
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
      sessionHostId: (session) =>
          session.host?.protocol == HostProtocol.ssh ? session.host?.id : null,
      isConnected: (session) =>
          !session.closed &&
          session.state == 'connected' &&
          session.connection != null,
      connect: () => app.openTerminalTab(host),
    );
    if (!mounted ||
        !current() ||
        scope != _currentFilesScope ||
        session == null) {
      return null;
    }
    await _openSessionFiles(
      session.id,
      protocol: launch.protocol == FilesWindowProtocol.scp
          ? SshTransferProtocol.scp
          : SshTransferProtocol.sftp,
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
      if (!mounted || scope != _currentFilesScope) {
        throw StateError('Workspace changed.');
      }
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
        !_matchesLaunch(launch)) {
      return;
    }
    _launchRunning = true;
    _launchHandled = true;
    try {
      final host = app.hosts
          .where((host) => host.id == launch.hostId)
          .firstOrNull;
      if (host == null) {
        throw StateError(context.l10n.theHostSpecifiedByTheFile);
      }
      await _openHostFiles(
        host,
        launch.protocol == FilesWindowProtocol.scp
            ? SshTransferProtocol.scp
            : SshTransferProtocol.sftp,
        initialPath: launch.initialPath,
      );
      if (mounted) confirmTrackedFileTabReady();
    } catch (error) {
      if (mounted) {
        showWorkspaceNotice(context, app.friendlyError(error), error: true);
      }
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
        tab.host?.id != host.id) {
      return;
    }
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
          !_observedConnections.add(connection)) {
        continue;
      }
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
    if (_currentFilesScope != null && app.api != null) {
      validateTrackedFileScope(
        FilesWindowWorkspace.cloud,
        app.currentVaultId,
        serverNamespace: secureStorageNamespace(app.api!.baseUrl),
        accountId: app.currentAccountId,
      );
    }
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
        generation != _scopeGeneration) {
      return;
    }
    try {
      final recipe = await captureWindowCombinationWithPlacements(
        id: const Uuid().v4(),
        name: name,
        sessionIds: [
          ...app.terminalTabs
              .where((t) => !t.closed && t.cloudVaultId == null)
              .map((t) => t.id),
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
          if (file != null) {
            return CombinationPane(
              kind: file.controller.protocol.name,
              hostId: file.host.id,
              remotePath: file.controller.path,
            );
          }
          final tab = app.terminalTabs.where((t) => t.id == id).firstOrNull;
          if (tab == null || tab.closed) return null;
          if (tab.isMoved) {
            // Saved as its Host: opening the layout connects from here.
            final host = app.movedTabHost(tab);
            return host == null
                ? null
                : CombinationPane(kind: host.protocol.name, hostId: host.id);
          }
          if (tab.console != null) {
            return CombinationPane(
              kind: 'console',
              serialPort: tab.consoleSerialPort,
              baudRate: tab.consoleBaudRate,
              shell: tab.consoleSerialPort == null ? tab.consoleShell : null,
            );
          }
          final host = tab.host;
          return host == null
              ? null
              : CombinationPane(kind: host.protocol.name, hostId: host.id);
        },
      );
      if (!mounted ||
          scope != _currentFilesScope ||
          generation != _scopeGeneration) {
        return;
      }
      await app.saveWindowCombinations([...app.windowCombinations, recipe]);
      if (mounted &&
          scope == _currentFilesScope &&
          generation == _scopeGeneration) {
        showWorkspaceNotice(
          context,
          recipe.windows.any((w) => w.placement == null)
              ? context.l10n.windowSetSavedSomeSeparateWindows
              : context.l10n.windowSetSavedEncrypted,
        );
      }
    } catch (error) {
      if (mounted &&
          scope == _currentFilesScope &&
          generation == _scopeGeneration) {
        showWorkspaceNotice(context, app.friendlyError(error), error: true);
      }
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
            .where((value) => value.id == recipe.id)
            .firstOrNull;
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
              (!ready || !await child.initialPlacementApplied)) {
            independentPlacementFailures++;
          }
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
              owner.host?.jumpHostId != host.jumpHostId) {
            return null;
          }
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
      if (!mounted) return;
      if (windowFailures > 0 && result.failures == 0) {
        showWorkspaceNotice(
          context,
          currentL10n.someSeparateWindowsOrWindowPositions,
          error: true,
        );
      }
      if (result.failures > 0) {
        showWorkspaceNotice(
          context,
          currentL10n.windowSetOpenedValuevalueCountSessions(
                result.sessions.length + result.independentOpened,
                recipe.panes.length,
                result.failures,
              ) +
              (windowFailures > 0
                  ? currentL10n.windowfailuresPlural11MoreWindow(windowFailures)
                  : ''),
          error: true,
        );
      }
    } catch (error) {
      if (mounted && current() && !automatic) {
        showWorkspaceNotice(context, app.friendlyError(error), error: true);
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
      if (saved == null && groupHostIds.length > 32) {
        throw FormatException(context.l10n.eachGroupLayoutCanConnectUp);
      }
      final layout =
          saved ?? GroupSessionLayout.forHosts(groupHostIds.toList());
      if (layout.panes.isEmpty) {
        throw StateError(context.l10n.thisGroupHasNoConnectableSsh);
      }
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
      if (mounted && current()) {
        showWorkspaceNotice(
          context,
          error is FormatException
              ? error.message
              : error is StateError
              ? error.message
              : app.friendlyError(error),
          error: true,
        );
      }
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
      if (latest == null || root == null) {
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
      if (mounted && scope == _currentFilesScope) {
        showWorkspaceNotice(
          context,
          context.l10n.theCurrentWindowLayoutForThis,
        );
      }
    } catch (error) {
      if (mounted && scope == _currentFilesScope) {
        showWorkspaceNotice(
          context,
          groupMutationError(app, error),
          error: true,
        );
      }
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
      if (mounted && scope == _currentFilesScope) {
        showWorkspaceNotice(context, context.l10n.groupLayoutReset);
      }
    } catch (error) {
      if (mounted && scope == _currentFilesScope) {
        showWorkspaceNotice(
          context,
          groupMutationError(app, error),
          error: true,
        );
      }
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
        tab.host!.protocol != HostProtocol.ssh) {
      return;
    }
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
      if (mounted) {
        showWorkspaceNotice(context, app.friendlyError(error), error: true);
      }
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
          () =>
              _runRemoteTabAction(binding, () => app.releaseRemoteControl(id)),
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
      showWorkspaceNotice(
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
      if (mounted) {
        showWorkspaceNotice(context, app.friendlyError(error), error: true);
      }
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
      final screenPoint = dropPosition == null
          ? null
          : await WindowGeometry.instance.screenPositionForTabDrop(
              dropPosition,
            );
      final receiver = screenPoint == null
          ? null
          : await WindowTabTransfer.instance.destination(app, screenPoint);
      final placement = dropPosition == null || receiver != null
          ? null
          : await WindowGeometry.instance.placementForTabDrop(dropPosition);
      if (!mounted) return;
      moved = file != null
          ? await _detachFile(
              id,
              initialPlacement: placement,
              receiver: receiver,
            )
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
      if (mounted) {
        showWorkspaceNotice(
          context,
          context.l10n.couldntOpenTheFileWindow,
          error: true,
        );
      }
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
      if (target == null ||
          !liveIds.contains(id) ||
          !liveIds.contains(target)) {
        return;
      }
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
      if (mounted) {
        showWorkspaceNotice(context, app.friendlyError(error), error: true);
      }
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
      final opened = await detachCloudDesktop(
        app,
        id,
        initialPlacement: initialPlacement,
        receiver: receiver,
      );
      if (!opened && mounted) {
        showWorkspaceNotice(
          context,
          context.l10n.theNewWindowWasntReadyThe2,
          error: true,
        );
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
      showWorkspaceNotice(
        context,
        context.l10n.theNewWindowWasntReadyThe,
        error: true,
      );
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
      host:
          saved(sessionHost.id)?.tryForProtocol(sessionHost.protocol) ??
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
    showWorkspaceNotice(context, result.message, error: result.failed);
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
          onEdit: sessionHostEditAction(context, app, host),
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
    if (vault == null || !current() || _hostSearchOpen || _quickConnectBusy) {
      return;
    }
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
      if (mounted) {
        showWorkspaceNotice(context, app.friendlyError(error), error: true);
      }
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
      connectHostView(context, app, host).catchError((Object error) {
        if (mounted) {
          showWorkspaceNotice(context, app.friendlyError(error), error: true);
        }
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
            matchingAccount == app.session?.accountId) {
          _startTerminalTab(host);
        }
        return;
      }
      if (!await chooseHomeWriteVault(context, app) || !mounted) return;
      if (app.activeVault?.canWrite != true) {
        throw StateError(context.l10n.hostsCantBeAddedInThe);
      }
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
          app.session?.accountId != accountId) {
        return;
      }
      if (saved case final host?) _startTerminalTab(host);
    } catch (error) {
      if (mounted) {
        showWorkspaceNotice(context, app.friendlyError(error), error: true);
      }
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
      '${syncStatusLabel(app.syncDisplayStatus)} · ${context.l10n.pendingCountShort(app.pendingCount)}',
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
                  onEdit: sessionHostEditAction(context, app, host),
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
      final selectedTabId =
          _selectedFileId ??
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
                      CloudSideNavigation(
                        app: app,
                        wide: layout == HomeSidebarLayout.labelled,
                        onToggle: onToggle,
                        onNavigate: onNavigate,
                        forwardingAvailable: _forwardingPageBuilder != null,
                        importExportActions: app.activeVault == null
                            ? const []
                            : cloudImportExportActions(context, app),
                      ),
                  child: Column(
                    children: [
                      // Home tab only: a session tab keeps its whole
                      // height for the terminal or remote screen.
                      if (_webUpdateMonitor != null && showSidebar)
                        WebAppUpdateBanner(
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
                          openSessions: () => openSessionCount(app),
                        ),
                      if (app.activeVault?.status == 'deleting')
                        VaultReadOnlyBanner(vault: app.activeVault!),
                      Expanded(
                        child: CloudWorkspacePage(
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
                          onSessionFiles: (id) =>
                              unawaited(_openSessionFiles(id)),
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
                        onHoverTab: (id) =>
                            _tabPreviews.currentState?.hoverTab(id),
                        backgroundColor: chromeSurface.backgroundColor,
                        terminalBackground: chromeSurface.terminalBackground,
                        onDisconnect: (id) =>
                            unawaited(app.disconnectTerminalTab(id)),
                        groups: _sessionWorkspace.groupedSessionIds,
                        groupSelections:
                            _sessionWorkspace.retainedGroupSelections,
                        onUnsplit: _unsplitWorkspaceTab,
                        onSftp: (id) => unawaited(_openSessionFiles(id)),
                        onScp: (id) => unawaited(
                          _openSessionFiles(
                            id,
                            protocol: SshTransferProtocol.scp,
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
                                _fileTabs.find(
                                      _sessionWorkspace.selectedId ?? '',
                                    ) ==
                                    null &&
                                app.activeTerminalTab != null &&
                                app.activeTerminalTab!.desktop == null
                            ? () => _terminalPageKey.currentState?.toggleTools()
                            : null,
                        homeMenuActions: cloudHomeMenuActions(
                          context,
                          app,
                          onNavigate: (page) {
                            setState(() => _selectedFileId = null);
                            app.showWorkspacePage(page);
                          },
                          onShowRemoteDevices: _showRemoteDevices,
                          onSaveWindowCombination: _saveWindowCombination,
                          openingCombination: _openingCombination,
                          forwarding: _forwardingPageBuilder != null,
                          onLaunchLocalShell: (launch) async {
                            setState(() => _selectedFileId = null);
                            try {
                              await app.openLocalShellTab(launch: launch);
                            } catch (error) {
                              if (mounted && context.mounted) {
                                showWorkspaceNotice(
                                  context,
                                  app.friendlyError(error),
                                  error: true,
                                );
                              }
                            }
                          },
                        ),
                        tabs: [
                          WorkspaceTab(
                            id: 'hosts',
                            title: context.l10n.home,
                            isHome: true,
                          ),
                          ..._tabOrder.arrange<WorkspaceTab>([
                            for (final tab in app.visibleTerminalTabs)
                              WorkspaceTab(
                                id: tab.id,
                                // A Host with several protocols names the one the
                                // tab uses.
                                title:
                                    tab.cloudSession?.windowName ??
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
                                    : (tab.console != null &&
                                              !tab.remoteSpawnedHost) ||
                                          tab.host == null
                                    ? null
                                    : app.hosts
                                              .where(
                                                (host) =>
                                                    host.id == tab.host!.id,
                                              )
                                              .firstOrNull
                                              ?.tryForProtocol(
                                                tab.host!.protocol,
                                              ) ??
                                          tab.host,
                                isConnected: tab.state == 'connected',
                                needsAttention:
                                    tab.connectProgress.question != null ||
                                    (tab
                                            .cloudRoster
                                            .value
                                            ?.requests
                                            .isNotEmpty ??
                                        false),
                                canDisconnect:
                                    tab.host?.protocol.isTerminal == true &&
                                    (tab.console == null ||
                                        tab.remoteSpawnedHost) &&
                                    (tab.state == 'connected' ||
                                        tab.state == 'connecting' ||
                                        tab.recovery?.automaticEnabled == true),
                                canEndCloudSsh: tab.canEndCloudSsh,
                                isCloud: tab.cloudVaultId != null,
                                remoteDevice: _remoteTabDevice(tab),
                                remoteActions: _remoteTabActions(tab),
                                audio: tab.desktop?.audio,
                                canOpenFiles: tab.moved != null
                                    ? tab.moved!.canOpenFiles
                                    : tab.cloudVaultId == null &&
                                          tab.host?.protocol ==
                                              HostProtocol.ssh &&
                                          (kIsWeb ||
                                              tab.connection != null ||
                                              tab.remoteSpawnedHost),
                                status: tab.connectProgress.question != null
                                    ? context
                                          .l10n
                                          .connectProgressStageAwaitingUser
                                    : terminalStateLabel(
                                        context.l10n,
                                        tab.state,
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
                        onDuplicate: (id) =>
                            unawaited(_duplicateWorkspaceTab(id)),
                        onClose: (id) => unawaited(_closeWorkspaceTab(id)),
                        onEndCloudSsh: (id) =>
                            unawaited(_endCloudWorkspaceTab(id)),
                        onReorder: (id, beforeId) => setState(() {
                          _tabOrder.move(id, beforeId);
                          _openWorkspace?.changed();
                        }),
                        onSplit: (id, axis) =>
                            unawaited(_splitSession(id, axis)),
                        onDetach: _detachWorkspaceTab,
                        onCopyLogin: (id) => unawaited(_copySessionLogin(id)),
                        onProperties: _showSessionProperties,
                        onCloseOthers: (id) async {
                          final sourceId = _fileTabs.find(id)?.sourceSessionId;
                          for (final file
                              in _fileTabs.entries
                                  .where((f) => f.id != id)
                                  .toList()) {
                            await _fileTabs.close(file.id);
                          }
                          for (final other
                              in app.visibleTerminalTabs
                                  .where(
                                    (tab) => tab.id != id && tab.id != sourceId,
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
                            if (context.mounted) {
                              showWorkspaceNotice(
                                context,
                                context.l10n.couldntOpenANewWindow,
                                error: true,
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
                          style: TextStyle(
                            color: context.palette.onErrorContainer,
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
      final target = active != null && active.desktop == null
          ? active
          : app.visibleTerminalTabs
                .where((tab) => !tab.closed && tab.desktop == null)
                .lastOrNull;
      return WorkspaceSearchShortcut(
        bindings: app.terminalShortcutBindings,
        onToggle: target == null || app.workspaceLocked
            ? null
            : () {
                if (app.page == WorkspacePage.terminal &&
                    _terminalPageKey.currentState != null) {
                  _terminalPageKey.currentState!.toggleSearchField(target);
                } else {
                  _selectWorkspaceTab(target.id);
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    _terminalPageKey.currentState?.openTerminalSearch(target);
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

/// The protocol a saved layout pane connects with: its kind, SSH for a
/// file pane; null for a kind this version does not know.
HostProtocol? combinationPaneProtocol(String kind) =>
    kind == 'sftp' || kind == 'scp'
    ? HostProtocol.ssh
    : HostProtocol.values.where((p) => p.name == kind).firstOrNull;
