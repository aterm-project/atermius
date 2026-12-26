import 'workspace_chrome_surface.dart';
import '../domain/host_sort.dart';
import 'app_notice.dart';
import 'dialog_frames.dart';
import 'host_sort_menu.dart';
import 'terminal_context_menu.dart';
import 'terminal_font_zoom.dart';
import 'app_menu.dart';
import '../platform/file_window_tracking.dart';
import '../platform/window_geometry.dart';
import '../platform/window_tab_merge.dart';
import '../platform/window_tab_transfer.dart';
import '../platform/fullscreen.dart';
import '../desktop/window/desktop_window.dart';
import '../domain/window_combination.dart';
import '../domain/window_placement.dart';
import 'app_density.dart';
import 'app_motion.dart';
import 'window_combinations.dart';
import '../terminal/keyword_highlighter.dart';
import '../terminal/local_shell_history.dart';
import '../terminal/terminal_tools.dart';
import 'terminal_tools_sidebar.dart';
import '../mcp/mcp_prompts.dart';
import '../mcp/mcp_service.dart';
import '../mcp/mcp_workspace.dart';
import 'mcp_settings_panel.dart';
import 'mcp_ui_protected.dart';
import 'remote_access_settings.dart';
import 'mcp_ui_scope.dart';
import 'mcp_ui_semantics.dart';
import 'account_settings.dart';
import 'settings_scaffold.dart';
import '../app_update/app_update_controller.dart';
import 'app_update_widgets.dart';
import '../console/local_console.dart';
import '../console/local_shell_l10n.dart';
import 'local_shell_menu.dart';
import 'home_add_sharing_row.dart';
import '../telnet/telnet_errors.dart';
import '../telnet/telnet_session.dart';
import '../telnet/telnet_transport.dart';
import '../telnet/telnet_ui.dart';
import '../desktop/desktop_session.dart';
import '../desktop/rdp_certificate_persistence.dart';
import '../desktop/rdp_local_drives.dart';
import '../domain/quick_connect.dart';
import 'host_search_field.dart';
import 'host_search_palette.dart';
import '../desktop/desktop_view.dart';
import '../desktop/desktop_keyboard_mode.dart';
import '../desktop/window/desktop_tab_windows.dart';
import 'host_file_session.dart';
import 'file_workspace_tabs.dart';
import 'file_engine_choice.dart';
import '../ssh/file_workspace_controller.dart' show fileWorkspaceErrorText;
import 'group_session_layout.dart';
import 'remote_file_workspace.dart';
import '../platform/files_window_launch.dart';
import '../terminal/live_terminal_window.dart';
import '../terminal/moved_tab.dart';
import 'tab_throw.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';
import 'package:xterm/xterm.dart';

import '../archive/local_profile_archive.dart';
import '../attachments/attachment_file_saver.dart';
import '../crypto/vault_crypto.dart';
import '../domain/known_host.dart';
import 'host_login_copy.dart';
import 'mcp_password_export.dart';
import '../domain/host_merge.dart';
import '../domain/models.dart';
import '../domain/snippet_invocation.dart';
import '../domain/vault_preference.dart';
import '../storage/application_reload.dart';
import '../storage/database_quarantine.dart';
import '../storage/local_host_repository.dart';
import '../storage/local_profile_catalog.dart';
import '../storage/local_profile_host_merge.dart';
import '../storage/local_profile_service.dart';
import '../storage/local_vault_database.dart';
import '../ssh/local_profile_ssh_controller.dart';
import '../ssh/ssh_keepalive_policy.dart';
import '../ssh/ssh_service.dart';
import '../ssh/host_operating_system_probe.dart';
import '../ssh/host_operating_system_persistence.dart';
import '../terminal/terminal_search.dart';
import '../terminal/mirrored_terminal.dart';
import '../terminal/terminal_output_coalescer.dart';
import '../terminal/terminal_session_reset.dart';
import '../terminal/terminal_scrollback.dart';
import '../terminal/terminal_scrollback_tiers.dart';
import '../terminal/session_log.dart';
import '../terminal/session_recovery.dart';
import '../terminal/connect_progress.dart';
import 'session_recovery_overlay.dart';
import 'connect_progress_view.dart';
import 'temporary_jump_host_picker.dart';
import '../platform/application_windows.dart';
import 'paste_safety_dialog.dart';
import 'ssh_user_info_dialog.dart';
import 'terminal_link_dialog.dart';
import 'session_workspace.dart';
import 'ssh_forwarding_page.dart';
import 'ssh_keepalive_setting.dart';
import 'ssh_live_tools_sheet.dart';
import 'ssh_port_forwarding_dialog.dart';
import 'workspace_controls.dart';
import 'workspace_status_bar.dart';
import 'transfer_dialog.dart';
import '../terminal/terminal_shortcuts.dart';
import '../import/termius_local_app_import.dart';
import '../import/termius_seed_sync.dart';
import '../import/termius_transfer_target.dart';
import '../import/termius_keychain_bridge.dart';
import 'termius_transfer_dialog.dart';
import 'app_theme.dart';
import 'apple_hig.dart';
import 'surfaces.dart';
import 'home_sidebar.dart';
import 'host_editor_panel.dart';
import 'multi_protocol_dialogs.dart';
import 'keychain_page.dart';
import 'password_field.dart';
import 'session_logs_page.dart';
import 'host_system_icon.dart';
import 'atermius_icons.dart';
import 'group_color_name.dart';
import 'host_card_layout.dart';
import 'terminal_palette.dart';
import 'terminal_keyword_highlight_settings.dart';
import 'terminal_palette_picker.dart';
import 'session_reconnect_setting.dart';
import 'terminal_scrollback_setting.dart';
import 'tab_duplicate_setting.dart';
import '../desktop/rdp_acceleration.dart';
import 'rdp_acceleration_setting.dart';
import 'terminal_shortcut_editor.dart';
import 'terminal_keybar.dart';
import '../cloud/icloud_sync.dart';
import '../storage/workspace_mode.dart';
import 'icloud_sync_settings_card.dart';
import 'workspace_mode_settings.dart';
import 'workspace_tab_bar.dart';
import 'workspace_tab_preview.dart';
import 'new_window.dart';
import '../l10n/l10n.dart';
import 'app_language_settings.dart';
import 'app_animations.dart';
import 'app_theme_mode.dart';
import 'wallpaper.dart';
import 'wallpaper_settings.dart';
import 'ios_native/ios_host_key_review.dart';
import 'ios_native/ios_hosts_tab.dart';
import 'ios_native/ios_native.dart';
import 'ios_native/ios_snippets_tab.dart';
import 'ios_native/ios_unlock_view.dart';

part 'ios_native/local_profile_flow_ios.dart';

typedef LocalVaultDatabaseFactory = Future<LocalVaultDatabase> Function(
  UnlockedLocalProfile profile, {
  required LocalVaultOpenMode mode,
});
typedef LocalHostRepositoryFactory = LocalHostRepository Function({
  required LocalVaultDatabase database,
  required UnlockedLocalProfile profile,
  required VaultCrypto crypto,
});
typedef LocalProfileArchivePicker = Future<Uint8List?> Function();
typedef LocalProfileArchiveSaver = Future<bool> Function(Uint8List bytes);
typedef LocalProfileSshControllerFactory = LocalProfileSshController Function(
  LocalHostRepository repository,
);

enum _LocalWorkspace {
  hosts,
  files,
  credentials,
  groups,
  snippets,
  preferences,
  logs,
  forwarding,
}

/// Only display metadata is retained by the unlocked local Snippet list. The
/// script body and structured parameter values are fetched again when edited.

/// Test seam mirroring [AppController.localConsoleOpenerForTesting] for the
/// local Profile workspace (fake PTY / serial console).
@visibleForTesting
LocalConsole Function({
  LocalShellLaunch? shell,
  String? serialPort,
  int baudRate,
})?
localProfileConsoleOpenerForTesting;

class _LocalSnippetSummary {
  const _LocalSnippetSummary({
    required this.id,
    required this.title,
    required this.shell,
    required this.executionMode,
    required this.tags,
    required this.revisionId,
  });

  final String id;
  final String title;
  final String shell;
  final SnippetExecutionMode executionMode;
  final List<String> tags;
  final String revisionId;
}

/// Standalone entry flow for local-only profiles and encrypted records.
///
/// This widget deliberately has no dependency on the signed-in application
/// controller, API client, or server sync repository. Host records created
/// here remain local to this browser/device until an explicit migration path
/// exists.
class LocalProfileFlow extends StatefulWidget {
  const LocalProfileFlow({
    required this.catalog,
    required this.service,
    required this.crypto,
    required this.onExit,
    this.databaseFactory,
    this.repositoryFactory,
    this.quarantineRegistry,
    this.archivePicker,
    this.archiveSaver,
    this.sshControllerFactory,
    this.persistentMode = false,
    this.autoCreateOnFirstLaunch = false,
    this.workspaceMode = WorkspaceMode.local,
    this.icloudSync,
    this.filesLaunch,
    this.movedTab,
    super.key,
  });

  final LocalProfileCatalog catalog;
  final LocalProfileService service;
  final VaultCrypto crypto;
  final FutureOr<void> Function() onExit;
  final bool persistentMode;
  final bool autoCreateOnFirstLaunch;
  final WorkspaceMode workspaceMode;
  final ICloudSyncController? icloudSync;
  final FilesWindowLaunch? filesLaunch;

  /// The tab of another window this window was started to show.
  final MovedTab? movedTab;
  final LocalVaultDatabaseFactory? databaseFactory;
  final LocalHostRepositoryFactory? repositoryFactory;
  final DatabaseQuarantineRegistry? quarantineRegistry;
  final LocalProfileArchivePicker? archivePicker;
  final LocalProfileArchiveSaver? archiveSaver;
  final LocalProfileSshControllerFactory? sshControllerFactory;

  @override
  State<LocalProfileFlow> createState() => _LocalProfileFlowState();
}

class _LocalProfileFlowState extends State<LocalProfileFlow>
    with WidgetsBindingObserver, DialogFrameOwner<LocalProfileFlow> {
  /// Window-level dialogs: each pane and the Home area is a frame of its own.
  @override
  late final DialogFrameController dialogFrames = DialogFrameController(
    currentFrame: _currentDialogFrame,
  );

  /// The frame of the Home area, one per page.
  String get _homeDialogFrame => 'home:${_workspace.name}';

  /// Where a dialog opened from outside every frame (tab row, ☰ menu,
  /// prompts) goes: the selected pane, else the Home area.
  String? _currentDialogFrame() {
    if (!mounted) return null;
    if (_selectedTabId == 'hosts') return _homeDialogFrame;
    return _layout.selectedId ?? _selectedTabId;
  }

  /// Frames of tabs that are gone end with their dialogs; Home's stay.
  void _retainDialogFrames() {
    final live = {
      for (final session in _sessions) session.id,
      for (final entry in _files.entries) entry.id,
    };
    dialogFrames.retain((id) => id.startsWith('home:') || live.contains(id));
    dialogFrames.ensure(live);
  }

  final _toolsWorkspace = TerminalToolsWorkspace();
  final _homeSearch = TextEditingController();

  /// Home "Files" searches on its own: its text does not filter Hosts.
  final _filesSearch = TextEditingController();
  late final McpWorkspace _mcpWorkspace;
  McpWorkspace _createMcpWorkspace() => McpWorkspace(
    requestPasswordExport: mcpPasswordExport(
      () => context,
      currentHost: (id) => _hosts.where((host) => host.id == id).firstOrNull,
      credentialFor: (host) async => _repository?.resolveCredentialForHost(host),
    ),
    scope: () =>
        !_disposing && !_storageRecoveryRequired && _activeProfile != null
        ? '${widget.workspaceMode.name}:${_activeProfile!.record.profileId}'
        : null,
    describe: () => {
      'mode': widget.workspaceMode.name,
      'hosts': _hosts.length,
      'sessions': _sessions.length,
    },
    hosts: () => List.of(_hosts),
    groups: () => [
      for (final group in _groups)
        McpGroup(id: group.id, name: group.name, parentId: group.parentId),
    ],
    sessions: () => _sessions
        .map(
          (session) => McpSession(
            id: session.id,
            name: session.host.name,
            kind: session.console != null
                ? 'console'
                : session.host.protocol.name,
            hostId: session.console == null ? session.host.id : null,
            state:
                session.desktop?.state ??
                session.telnetState ??
                (session.connected.value
                    ? 'connected'
                    // An SSH tab that is still on its way, or gave up.
                    : session.progress.isLoading
                    ? 'connecting'
                    : session.progress.phase == ConnectPhase.failed
                    ? 'failed'
                    : 'disconnected'),
            isAlive: () => !session._closed && _sessions.contains(session),
            terminal: session.desktop == null ? session.terminal : null,
            connection: session.connection,
            notice: session.desktop?.showNotice,
            isFocused: () => _selectedTabId == session.id,
            prompt: () =>
                mcpConnectPrompt(session.progress, (question, answer) {
                  final request = question.request;
                  return request is LocalKnownHostApprovalRequest
                      ? mcpSshHostKeyPrompt(
                          question: question,
                          host: request.host,
                          port: request.port,
                          algorithm: request.algorithm,
                          fingerprint: request.fingerprint,
                          previouslyRevoked: request.previouslyRevoked,
                          legacyAlgorithms: request.legacyAlgorithms,
                          answer: answer,
                        )
                      : null;
                }) ??
                mcpRdpCertificatePrompt(session.desktop),
            dialogOpen: () => dialogFrames.hasDialogs(session.id),
            // What the pane shows for a failed attempt; never credentials.
            error: () => session.progress.phase == ConnectPhase.failed
                ? session.progress.error
                : session.desktop?.state == 'disconnected'
                ? session.desktop?.error
                : null,
            input: (text) => session.terminal.onOutput?.call(text),
            focus: () => _selectTerminalTab(session.id),
            close: () => _closeTerminalSession(session.id),
          ),
        )
        .toList(),
    connect: (host) async {
      if (_busy)
        throw const McpToolException(
          'workspace_busy',
          'The workspace is busy.',
        );
      await _connectLocalHost(host, userStarted: false);
    },
    openConsole: _openConsole,
    ui: McpSemanticsUi.instance,
    // A file manager pane belongs to the machine whose files it shows.
    uiFrame: (id) => _files.find(id)?.host.id ?? mcpDefaultUiFrame(id),
  );

  final _createPassword = TextEditingController();
  final _unlockPassword = TextEditingController();

  late final LocalVaultDatabaseFactory _databaseFactory =
      widget.databaseFactory ??
      ((profile, {required mode}) =>
          LocalVaultDatabase.open(profile, mode: mode));

  List<LocalProfileRecord> _profiles = const [];
  Set<String> _deviceManagedProfiles = const {};
  LocalProfileRecord? _selectedProfile;
  UnlockedLocalProfile? _activeProfile;
  LocalVaultDatabase? _database;
  LocalHostRepository? _repository;
  List<HostRecord> _hosts = const [];
  String? _hostListError;
  List<LocalCredentialSummary> _credentials = const [];
  String? _credentialListError;
  List<LocalGroupRecord> _groups = const [];
  String? _groupListError;
  List<_LocalSnippetSummary> _snippets = const [];
  String? _snippetListError;
  LocalPreferenceRecord? _defaultSectionPreference;
  _LocalWorkspace _defaultSectionChoice = _LocalWorkspace.hosts;
  LocalPreferenceRecord? _terminalFontSizePreference;
  int _terminalFontSizeChoice = VaultPreferenceRecord.defaultTerminalFontSize;
  LocalPreferenceRecord? _terminalThemePreference;
  VaultTerminalThemeChoice _terminalThemeChoice =
      VaultPreferenceRecord.defaultTerminalTheme;
  LocalPreferenceRecord? _terminalShortcutsPreference;
  TerminalShortcutBindings _terminalShortcutBindings =
      TerminalShortcutBindings.defaults;
  final Map<TerminalShortcutAction, TextEditingController>
  _terminalShortcutControllers = {};
  String? _preferenceLoadError;
  _LocalWorkspace _workspace = _LocalWorkspace.hosts;

  /// Device-local session logs, one book per unlocked Profile object.
  final _sessionLogBooks = Expando<SessionLogBook>('session-logs');
  SessionLogBook? get _sessionLogs {
    final profile = _activeProfile;
    return profile == null ? null : _sessionLogBooks[profile];
  }
  final List<_LocalTerminalSession> _sessions = [];
  final _portForwardChanges = SshPortForwardChangeRelay();

  /// Home "SSH Forwarding" page state that survives leaving the page (pending
  /// connect-and-start, chosen session per Host).
  late final SshForwardingSource _sshForwardingSource =
      _createSshForwardingSource();
  SshForwardingController? _sshForwardingControllerOrNull;
  SshForwardingController get _sshForwardingController =>
      _sshForwardingControllerOrNull ??= SshForwardingController(
        source: _sshForwardingSource,
      );
  String _selectedTabId = 'hosts';
  final _files = FileWorkspaceTabs();
  final _tabOrder = WorkspaceTabOrder();
  bool _filesLaunchScheduled = false;
  bool _filesLaunchConsumed = false;
  final _tabPreviews = GlobalKey<WorkspacePreviewViewportState>();

  Object? _tabPreviewState(String id) {
    final session = _visibleSessions.where((tab) => tab.id == id).firstOrNull;
    return workspaceTabPreviewState(
      terminal: session?.terminal,
      desktop: session?.desktop?.display,
    );
  }

  Widget? _tabPreview(BuildContext context, String id) =>
      _tabPreviews.currentState?.preview(id, () {
        final session = _visibleSessions
            .where((tab) => tab.id == id)
            .firstOrNull;
        return unpaintedTabPreview(
          files: _files.find(id)?.controller,
          desktop: session?.desktop?.display,
          terminal: session?.terminal,
          theme: terminalColorThemeOf(
            context,
            _savedTerminalThemeChoice,
            usesWallpaper: true,
          ),
        );
      });

  final _layout = SessionWorkspaceController();
  final _windowOwner = Object();
  VoidCallback? _unregisterTabTransfer;
  final _dragScope = const Uuid().v4();
  final _detached = <String>{};
  VoidCallback? _unregisterWindowOwner, _unregisterOwnerCloser;
  bool _disposing = false;
  List<_LocalTerminalSession> get _visibleSessions =>
      _sessions.where((s) => !_detached.contains(s.id)).toList();

  bool _hostGrid = true;
  bool _catalogLoading = true;
  String? _profileListError;
  bool _busy = false;
  bool _storageRecoveryRequired = false;
  String? _pendingVaultProfileId;
  String? _pageError;
  String? _lastIosToastedPageError;
  final GlobalKey<IosHomeShellState> _iosShellKey =
      GlobalKey<IosHomeShellState>();
  final GlobalKey _terminalSurfaceKey = GlobalKey(
    debugLabel: 'local_terminal_surface',
  );
  int _operationGeneration = 0;
  int _catalogGeneration = 0;

  void _iosSetState(VoidCallback fn) {
    if (mounted && !_disposing) setState(fn);
  }

  VoidCallback? _unregisterTrackedFileProvider;
  void _onTrackedFilesChanged() {
    if (mounted && !_disposing) setState(() {});
  }

  FilesWindowLaunch? _trackedFileDescriptor() {
    final expected = widget.filesLaunch, profile = _activeProfile;
    if (expected == null ||
        profile == null ||
        !expected.matchesScope(
          FilesWindowWorkspace.local,
          profile.record.profileId,
        ))
      return null;
    final file =
        _files.find(_selectedTabId) ??
        _files.entries
            .where(
              (e) =>
                  e.host.id == expected.hostId &&
                  e.controller.protocol.name == expected.protocol.name,
            )
            .firstOrNull;
    if (file == null || file.controller.isClosed) return null;
    return FilesWindowLaunch(
      workspace: FilesWindowWorkspace.local,
      scopeId: profile.record.profileId,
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
    WidgetsBinding.instance.addObserver(this);
    _unregisterTrackedFileProvider = registerTrackedFileProvider(
      _trackedFileDescriptor,
      scopeEpoch: () => (_activeProfile, _operationGeneration),
    );
    TrackedFilesWindows.instance.addListener(_onTrackedFilesChanged);
    _mcpWorkspace = _createMcpWorkspace();
    McpService.instance.attach(_mcpWorkspace);
    _files.addListener(_onSessionChanged);
    _unregisterTabTransfer = WindowTabTransfer.instance.register(
      owner: _windowOwner,
      scope: () => mounted && !_disposing && !_storageRecoveryRequired && _activeProfile != null
          ? 'local:${_activeProfile!.record.profileId}'
          : null,
      receive: _showMovedTab,
      receiveFiles: _receiveTransferredFiles,
    );
    _unregisterWindowOwner = ApplicationWindows.instance.registerVisibleOwner(
      _windowOwner,
      () async {
        await TrackedFilesWindows.instance.releaseOwner(_windowOwner);
        _operationGeneration++;
        for (final session in List<_LocalTerminalSession>.of(
          _visibleSessions,
        )) {
          await _closeTerminalSession(session.id);
        }
      },
    );
    _unregisterOwnerCloser = ApplicationWindows.instance.registerOwnerCloser(
      _windowOwner,
      () async {
        _operationGeneration++;
        final profile = _activeProfile;
        final database = _database;
        _cancelHostSearch();
        _activeProfile = null;
        _database = null;
        _repository = null;
        _notifyForwardingScopeChanged();
        if (profile != null) {
          await _disposeSession(profile, database);
        } else {
          await _closeLocalConnections();
          await database?.close();
        }
      },
    );
    for (final action in TerminalShortcutAction.values) {
      _terminalShortcutControllers[action] = TextEditingController(
        text: TerminalShortcutBindings.defaults.chordFor(action),
      );
    }
    _databaseQuarantineRegistry.addListener(_onDatabaseQuarantineChanged);
    _storageRecoveryRequired = _hasRelevantDatabaseQuarantine;
    if (!_storageRecoveryRequired) unawaited(_refreshProfiles(initial: true));
  }

  @override
  void didUpdateWidget(covariant LocalProfileFlow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.icloudSync, widget.icloudSync)) {
      unawaited(oldWidget.icloudSync?.attachRepository(null));
      final repo = _repository;
      if (repo != null && widget.icloudSync != null) {
        unawaited(
          widget.icloudSync!.attachRepository(
            repo,
            onRemoteApplied: _reloadAllFromRemoteSync,
          ),
        );
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (SshKeepaliveController.instance.policy.probeOnResume) {
        unawaited(_probeLocalSshSessions());
      }
      if (widget.icloudSync != null && _repository != null) {
        unawaited(widget.icloudSync!.synchronize());
      }
    }
  }

  /// 前台切回或休眠唤醒时对所有本地在线 SSH 会话并行探活，快速发现半开僵尸链路。
  Future<void> _probeLocalSshSessions() async {
    final probes = <Future<void>>[];
    for (final session in List<_LocalTerminalSession>.of(_sessions)) {
      final connection = session.connection;
      if (connection == null || !session.connected.value || session._closed) {
        continue;
      }
      probes.add(
        probeSshConnectionLiveness(connection)
            .then<void>((_) {})
            .catchError((Object _) {}),
      );
    }
    if (probes.isEmpty) return;
    await Future.wait<void>(probes);
  }

  @override
  void dispose() {
    _unregisterTabTransfer?.call();
    dialogFrames.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _unregisterTrackedFileProvider?.call();
    TrackedFilesWindows.instance.removeListener(_onTrackedFilesChanged);
    unawaited(TrackedFilesWindows.instance.releaseOwner(_windowOwner));
    _sshForwardingControllerOrNull?.dispose();
    _portForwardChanges.dispose();
    _homeSearch.dispose();
    _filesSearch.dispose();
    _toolsWorkspace.dispose();
    McpService.instance.detach(_mcpWorkspace);
    _disposing = true;
    _files.removeListener(_onSessionChanged);
    _files.dispose();
    _unregisterWindowOwner?.call();
    _unregisterOwnerCloser?.call();
    unawaited(ApplicationWindows.instance.closeOwner(_windowOwner));
    _layout.dispose();
    _databaseQuarantineRegistry.removeListener(_onDatabaseQuarantineChanged);
    // Invalidate every completion before scheduling awaited teardown. Closing
    // the profile waits for any repository lease before its database closes.
    _operationGeneration++;
    final profile = _activeProfile;
    final database = _database;
    _cancelHostSearch();
    _activeProfile = null;
    _database = null;
    _repository = null;
    unawaited(widget.icloudSync?.attachRepository(null));
    if (profile != null) {
      unawaited(_disposeSession(profile, database).catchError((Object _) {}));
    } else if (database != null) {
      unawaited(database.close().catchError((Object _) {}));
    }
    _createPassword.dispose();
    _unlockPassword.dispose();
    for (final controller in _terminalShortcutControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  DatabaseQuarantineRegistry get _databaseQuarantineRegistry =>
      widget.quarantineRegistry ?? databaseQuarantineRegistry;

  bool get _hasRelevantDatabaseQuarantine {
    final names = _databaseQuarantineRegistry.quarantinedDatabaseNames;
    final catalogName = widget.workspaceMode == WorkspaceMode.icloud
        ? icloudProfileCatalogDatabaseName
        : localProfileCatalogDatabaseName;
    if (names.contains(catalogName)) return true;
    final profileId =
        _pendingVaultProfileId ??
        _activeProfile?.record.profileId ??
        _database?.profileId;
    final vaultPrefix = widget.workspaceMode == WorkspaceMode.icloud
        ? icloudVaultDatabaseNamePrefix
        : localVaultDatabaseNamePrefix;
    return profileId != null &&
        names.contains(localVaultDatabaseName(profileId, prefix: vaultPrefix));
  }

  void _onDatabaseQuarantineChanged() {
    if (_hasRelevantDatabaseQuarantine) _requireDatabaseReload();
  }

  void _requireDatabaseReload() {
    unawaited(McpService.instance.stop());
    if (!mounted || _storageRecoveryRequired) return;
    final activeProfile = _activeProfile;
    setState(() {
      _storageRecoveryRequired = true;
      _catalogLoading = false;
    });
    _notifyForwardingScopeChanged();
    if (activeProfile != null) {
      unawaited(
        () async {
          await _closeLocalConnections();
          await activeProfile.lock();
        }().catchError((Object _) {}),
      );
    }
  }

  Future<void> _refreshProfiles({bool initial = false}) async {
    if (_storageRecoveryRequired) return;
    final generation = ++_catalogGeneration;
    if (initial && mounted) setState(() => _catalogLoading = true);
    try {
      var profiles = await widget.catalog.list();
      if (initial &&
          profiles.isEmpty &&
          widget.filesLaunch == null &&
          widget.autoCreateOnFirstLaunch &&
          !kIsWeb) {
        final operation = _beginOperation();
        if (operation >= 0) {
          UnlockedLocalProfile? created;
          try {
            created = await widget.service.createDeviceProtected(
              initializeVault: (profile) async {
                final database = await _databaseFactory(
                  profile,
                  mode: LocalVaultOpenMode.createNew,
                );
                await database.close();
              },
            );
            if (_isCurrentOperation(operation)) {
              await _activate(
                created,
                operation,
                vaultOpenMode: LocalVaultOpenMode.openExisting,
                remember: false,
              );
              created = null;
            }
          } on DatabaseRecoveryRequiredException {
            _requireDatabaseReload();
          } on Object {
            if (_isCurrentOperation(operation)) {
              _showError(currentL10n.couldntSafelySaveTheDeviceUnlock);
            }
          } finally {
            await created?.lock();
            _finishOperation(operation);
          }
          profiles = await widget.catalog.list();
        }
      }
      if (initial &&
          _activeProfile == null &&
          profiles.isNotEmpty &&
          mounted &&
          generation == _catalogGeneration) {
        final operation = _beginOperation();
        if (operation >= 0) {
          UnlockedLocalProfile? resumed;
          try {
            resumed = await widget.service.tryResume();
            if (resumed != null &&
                _isCurrentOperation(operation) &&
                (widget.filesLaunch == null ||
                    widget.filesLaunch!.matchesScope(
                      FilesWindowWorkspace.local,
                      resumed.record.profileId,
                    ))) {
              await _activate(
                resumed,
                operation,
                vaultOpenMode: LocalVaultOpenMode.openExisting,
              );
              resumed = null;
            }
          } on DatabaseRecoveryRequiredException {
            _requireDatabaseReload();
          } on Object {
            try {
              await widget.service.forgetResume();
            } on Object {
              /* Manual fallback. */
            }
          } finally {
            await resumed?.lock();
            _finishOperation(operation);
          }
        }
      }
      final deviceManaged = <String>{};
      for (final profile in profiles) {
        if (await widget.service.isDeviceManaged(profile.profileId)) {
          deviceManaged.add(profile.profileId);
        }
      }
      if (!mounted || generation != _catalogGeneration) return;
      setState(() {
        _deviceManagedProfiles = deviceManaged;
        _profiles = profiles;
        if (widget.filesLaunch case final request?) {
          _selectedProfile = profiles
              .where(
                (entry) => request.matchesScope(
                  FilesWindowWorkspace.local,
                  entry.profileId,
                ),
              )
              .firstOrNull;
          if (_activeProfile == null) {
            _pageError = _selectedProfile == null
                ? context.l10n.theLocalProfileRequestedByThe
                : context.l10n.unlockTheTargetLocalProfileTo;
          }
        }
        if (widget.filesLaunch == null &&
            _selectedProfile == null &&
            profiles.length == 1) {
          _selectedProfile = profiles.single;
        }
        _catalogLoading = false;
        _profileListError = null;
        if (_selectedProfile != null &&
            !profiles.any(
              (profile) => profile.profileId == _selectedProfile!.profileId,
            )) {
          _selectedProfile = null;
        }
      });
    } on DatabaseRecoveryRequiredException {
      if (mounted && generation == _catalogGeneration) {
        _requireDatabaseReload();
      }
    } on Object {
      if (!mounted || generation != _catalogGeneration) return;
      setState(() {
        _profiles = const [];
        _selectedProfile = null;
        _catalogLoading = false;
        _profileListError = context.l10n.couldntReadTheLocalProfileList2;
      });
    }
  }

  int _beginOperation() {
    if (_busy || _storageRecoveryRequired) return -1;
    final generation = ++_operationGeneration;
    setState(() {
      _busy = true;
      _pageError = null;
    });
    return generation;
  }

  bool _isCurrentOperation(int generation) =>
      mounted && generation == _operationGeneration;

  Future<void> _createProfile() async {
    final password = _createPassword.text;
    _createPassword.clear();
    if (password.length < LocalProfileService.minimumPasswordLength) {
      setState(() {
        _pageError =
            context.l10n.theMasterPasswordMustBeAt(LocalProfileService.minimumPasswordLength,
        );
      });
      return;
    }
    final generation = _beginOperation();
    if (generation < 0) return;
    UnlockedLocalProfile? profile;
    try {
      profile = await widget.service.create(password: password);
      if (!_isCurrentOperation(generation)) {
        await profile.lock();
        return;
      }
      await _activate(
        profile,
        generation,
        vaultOpenMode: LocalVaultOpenMode.createNew,
      );
      profile = null;
    } on DatabaseRecoveryRequiredException {
      if (profile != null) {
        await profile.lock();
        profile = null;
      }
      if (_isCurrentOperation(generation)) _requireDatabaseReload();
    } on Object {
      if (profile != null) await profile.lock();
      if (_isCurrentOperation(generation)) {
        _showError(currentL10n.couldntCreateTheLocalProfileTry);
      }
    } finally {
      if (profile != null) await profile.lock();
      _finishOperation(generation);
    }
  }

  Future<void> _unlockSelectedProfile() async {
    final selected = _selectedProfile;
    final password = _unlockPassword.text;
    _unlockPassword.clear();
    if (selected == null) {
      setState(() => _pageError = context.l10n.chooseALocalProfileFirst);
      return;
    }
    final deviceManaged = _deviceManagedProfiles.contains(selected.profileId);
    if (password.isEmpty && !deviceManaged) {
      setState(() => _pageError = context.l10n.enterTheLocalProfileMasterPassword,
      );
      return;
    }
    final generation = _beginOperation();
    if (generation < 0) return;
    UnlockedLocalProfile? profile;
    try {
      profile = deviceManaged
          ? await widget.service.unlockDeviceProfile(selected.profileId)
          : await widget.service.unlock(
              profileId: selected.profileId,
              password: password,
            );
      if (profile == null) {
        throw StateError(currentL10n.protectedDeviceKeyUnavailable);
      }
      if (!_isCurrentOperation(generation)) {
        await profile.lock();
        return;
      }
      await _activate(
        profile,
        generation,
        vaultOpenMode: LocalVaultOpenMode.openExisting,
      );
      profile = null;
    } on LocalVaultBindingMissingException {
      if (profile != null) await profile.lock();
      profile = null;
      if (_isCurrentOperation(generation)) {
        _showError(currentL10n.localProfileDataIsMissingOr);
      }
    } on DatabaseRecoveryRequiredException {
      if (profile != null) {
        await profile.lock();
        profile = null;
      }
      if (_isCurrentOperation(generation)) _requireDatabaseReload();
    } on Object {
      if (profile != null) await profile.lock();
      if (_isCurrentOperation(generation)) {
        _showError(currentL10n.wrongPasswordOrTheLocalProfile);
      }
    } finally {
      if (profile != null) await profile.lock();
      _finishOperation(generation);
    }
  }

  Future<void> _activate(
    UnlockedLocalProfile profile,
    int generation, {
    required LocalVaultOpenMode vaultOpenMode,
    bool remember = true,
  }) async {
    LocalVaultDatabase? database;
    _pendingVaultProfileId = profile.record.profileId;
    try {
      database = await _databaseFactory(profile, mode: vaultOpenMode);
      final repository =
          widget.repositoryFactory?.call(
            database: database,
            profile: profile,
            crypto: widget.crypto,
          ) ??
          LocalHostRepository(
            database: database,
            profile: profile,
            crypto: widget.crypto,
          );
      final hosts = await repository.listHosts();
      List<LocalCredentialSummary> credentials = const [];
      String? credentialListError;
      try {
        credentials = await repository.listCredentialSummaries();
      } on DatabaseRecoveryRequiredException {
        rethrow;
      } on Object {
        credentialListError = currentL10n.couldntReadTheLocalCredentialList;
      }
      List<LocalGroupRecord> groups = const [];
      String? groupListError;
      try {
        groups = await repository.listGroups();
      } on DatabaseRecoveryRequiredException {
        rethrow;
      } on Object {
        groupListError = currentL10n.couldntReadTheLocalGroupList;
      }
      List<LocalSnippetRecord> snippets = const [];
      String? snippetListError;
      try {
        snippets = await repository.listSnippets();
      } on DatabaseRecoveryRequiredException {
        rethrow;
      } on Object {
        snippetListError = currentL10n.couldntReadTheLocalSnippetList;
      }
      LocalPreferenceRecord? defaultSectionPreference;
      LocalPreferenceRecord? terminalFontSizePreference;
      LocalPreferenceRecord? terminalThemePreference;
      LocalPreferenceRecord? terminalShortcutsPreference;
      String? preferenceLoadError;
      var defaultSection = _LocalWorkspace.hosts;
      var terminalFontSize = VaultPreferenceRecord.defaultTerminalFontSize;
      var terminalTheme = VaultPreferenceRecord.defaultTerminalTheme;
      var terminalShortcuts = TerminalShortcutBindings.defaults;
      try {
        defaultSectionPreference = await repository.getPreference(
          scope: 'workspace',
          key: 'defaultSection',
          platformFamily: 'all',
        );
        if (defaultSectionPreference != null) {
          defaultSection = _workspaceFromPreferenceValue(
            _strictPreference(defaultSectionPreference).value,
          );
        }
        terminalFontSizePreference = await repository.getPreference(
          scope: 'workspace',
          key: VaultPreferenceRecord.terminalFontSizeKey,
          platformFamily: 'all',
        );
        if (terminalFontSizePreference != null) {
          terminalFontSize = _strictPreference(terminalFontSizePreference)
              .terminalFontSizeValue;
        }
        terminalThemePreference = await repository.getPreference(
          scope: 'workspace',
          key: VaultPreferenceRecord.terminalThemeKey,
          platformFamily: 'all',
        );
        if (terminalThemePreference != null) {
          terminalTheme = _strictPreference(terminalThemePreference)
              .terminalThemeValue;
        }
        terminalShortcutsPreference = await repository.getPreference(
          scope: 'workspace',
          key: VaultPreferenceRecord.terminalShortcutsKey,
          platformFamily: 'all',
        );
        if (terminalShortcutsPreference != null) {
          terminalShortcuts = _strictPreference(terminalShortcutsPreference)
              .terminalShortcutBindings;
        }
      } on DatabaseRecoveryRequiredException {
        rethrow;
      } on Object {
        defaultSectionPreference = null;
        terminalFontSizePreference = null;
        terminalThemePreference = null;
        terminalShortcutsPreference = null;
        defaultSection = _LocalWorkspace.hosts;
        terminalFontSize = VaultPreferenceRecord.defaultTerminalFontSize;
        terminalTheme = VaultPreferenceRecord.defaultTerminalTheme;
        terminalShortcuts = TerminalShortcutBindings.defaults;
        preferenceLoadError = currentL10n.couldntReadLocalPreferencesYouCan;
      }
      if (!_isCurrentOperation(generation)) {
        await _disposeSession(profile, database);
        return;
      }
      if (remember) await widget.service.remember(profile);
      if (!_isCurrentOperation(generation)) {
        await _disposeSession(profile, database);
        return;
      }
      final sessionLogs = SessionLogBook(
        storage: LocalPreferenceSessionLogStorage(repository),
      );
      _sessionLogBooks[profile] = sessionLogs;
      unawaited(sessionLogs.load());
      setState(() {
        _activeProfile = profile;
        _database = database;
        _repository = repository;
        _notifyForwardingScopeChanged();
        _hosts = hosts;
        _hostListError = null;
        _credentials = credentials;
        _credentialListError = credentialListError;
        _groups = groups;
        _groupListError = groupListError;
        _snippets = _snippetSummaries(snippets);
        _snippetListError = snippetListError;
        _defaultSectionPreference = defaultSectionPreference;
        _defaultSectionChoice = defaultSection;
        _terminalFontSizePreference = terminalFontSizePreference;
        _terminalFontSizeChoice = terminalFontSize;
        _terminalThemePreference = terminalThemePreference;
        _terminalThemeChoice = terminalTheme;
        _terminalShortcutsPreference = terminalShortcutsPreference;
        _terminalShortcutBindings = terminalShortcuts;
        for (final action in TerminalShortcutAction.values) {
          _terminalShortcutControllers[action]!.text = terminalShortcuts
              .chordFor(action);
        }
        _preferenceLoadError = preferenceLoadError;
        _workspace = defaultSection;
        _selectedProfile = null;
      });
      unawaited(
        _autoSyncSeededTermiusHosts(
          profile: profile,
          repository: repository),
      );
      if (widget.icloudSync != null) {
        unawaited(
          widget.icloudSync!.attachRepository(
            repository,
            onRemoteApplied: _reloadAllFromRemoteSync,
          ),
        );
      }
    } on Object {
      await _disposeSession(profile, database);
      rethrow;
    } finally {
      _pendingVaultProfileId = null;
    }
  }

  void _finishOperation(int generation) {
    if (_isCurrentOperation(generation)) setState(() => _busy = false);
  }

  Future<void> _autoSyncSeededTermiusHosts({
    required UnlockedLocalProfile profile,
    required LocalHostRepository repository,
  }) async {
    try {
      final report = await syncPendingTermiusSeedIfPresent(
        repository,
        profileId: profile.record.profileId,
      );
      if (!mounted ||
          !identical(_activeProfile, profile) ||
          !identical(_repository, repository) ||
          report == null ||
          report.totalTouched == 0) {
        return;
      }
      final hosts = await repository.listHosts();
      final groups = await repository.listGroups();
      final credentials = await repository.listCredentialSummaries();
      if (!mounted || !identical(_repository, repository)) return;
      setState(() {
        _hosts = hosts;
        _groups = groups;
        _credentials = credentials;
      });
      _showMessage(
        currentL10n.localTermiusHostsSynced(
          report.createdHosts,
          report.updatedHosts,
        ),
      );
    } on Object {
      // Seed sync is opportunistic and never blocks profile activation.
    }
  }

  Future<void> _lockProfile() async {
    unawaited(McpService.instance.stop());
    if (_busy) return;
    final profile = _activeProfile;
    final database = _database;
    if (profile == null) return;
    final generation = _beginOperation();
    if (generation < 0) return;
    setState(() {
      _cancelHostSearch();
      _toolsWorkspace.close();
      _toolsWorkspace.history.clear();
      _activeProfile = null;
      _database = null;
      _repository = null;
      unawaited(widget.icloudSync?.attachRepository(null));
      _notifyForwardingScopeChanged();
      _hosts = const [];
      _hostListError = null;
      _credentials = const [];
      _credentialListError = null;
      _groups = const [];
      _groupListError = null;
      _snippets = const [];
      _snippetListError = null;
      _defaultSectionPreference = null;
      _defaultSectionChoice = _LocalWorkspace.hosts;
      _terminalFontSizePreference = null;
      _terminalFontSizeChoice = VaultPreferenceRecord.defaultTerminalFontSize;
      _terminalThemePreference = null;
      _terminalThemeChoice = VaultPreferenceRecord.defaultTerminalTheme;
      _terminalShortcutsPreference = null;
      _terminalShortcutBindings = TerminalShortcutBindings.defaults;
      for (final action in TerminalShortcutAction.values) {
        _terminalShortcutControllers[action]!.text = TerminalShortcutBindings
            .defaults
            .chordFor(action);
      }
      _preferenceLoadError = null;
      _workspace = _LocalWorkspace.hosts;
    });
    try {
      try {
        await widget.service.forgetResume();
      } finally {
        await _disposeSession(profile, database);
      }
      if (!_isCurrentOperation(generation)) return;
      await _refreshProfiles();
    } on Object {
      if (_isCurrentOperation(generation)) {
        _showMessage(currentL10n.theProfileWasClosedButAutomatic);
      }
    } finally {
      _finishOperation(generation);
    }
  }

  Future<void> _openLocalPasswordDialog() async {
    final profile = _activeProfile;
    if (profile == null) return;
    final generation = _beginOperation();
    if (generation < 0) return;
    try {
      final deviceManaged = await widget.service.isDeviceManaged(
        profile.record.profileId,
      );
      if (!mounted ||
          !_isCurrentOperation(generation) ||
          _storageRecoveryRequired) {
        return;
      }
      final changed = await showAppDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _LocalProfilePasswordDialog(
          deviceManaged: deviceManaged,
          onSave: (current, replacement) async {
            if (!_isCurrentOperation(generation) || _storageRecoveryRequired) {
              return false;
            }
            try {
              await widget.service.changePassword(
                profile: profile,
                currentPassword: current,
                newPassword: replacement,
              );
              if (_isCurrentOperation(generation) && !profile.isLocked) {
                await widget.service.remember(profile);
              }
              return true;
            } on DatabaseRecoveryRequiredException {
              if (_isCurrentOperation(generation)) _requireDatabaseReload();
              return false;
            } on Object {
              return false;
            }
          },
        ),
      );
      if (changed == true && mounted && _isCurrentOperation(generation)) {
        setState(() {
          _deviceManagedProfiles = {..._deviceManagedProfiles}
            ..remove(profile.record.profileId);
        });
        _showMessage(context.l10n.masterPasswordChanged);
      }
    } finally {
      _finishOperation(generation);
    }
  }

  Future<void> _exit() async {
    unawaited(McpService.instance.stop());
    if (_busy) return;
    final generation = _beginOperation();
    if (generation < 0) return;
    final profile = _activeProfile;
    final database = _database;
    setState(() {
      _cancelHostSearch();
      _activeProfile = null;
      _database = null;
      _repository = null;
      unawaited(widget.icloudSync?.attachRepository(null));
      _notifyForwardingScopeChanged();
      _hosts = const [];
      _hostListError = null;
      _credentials = const [];
      _credentialListError = null;
      _groups = const [];
      _groupListError = null;
      _snippets = const [];
      _snippetListError = null;
      _defaultSectionPreference = null;
      _defaultSectionChoice = _LocalWorkspace.hosts;
      _terminalFontSizePreference = null;
      _terminalFontSizeChoice = VaultPreferenceRecord.defaultTerminalFontSize;
      _terminalThemePreference = null;
      _terminalThemeChoice = VaultPreferenceRecord.defaultTerminalTheme;
      _terminalShortcutsPreference = null;
      _terminalShortcutBindings = TerminalShortcutBindings.defaults;
      for (final action in TerminalShortcutAction.values) {
        _terminalShortcutControllers[action]!.text = TerminalShortcutBindings
            .defaults
            .chordFor(action);
      }
      _preferenceLoadError = null;
      _workspace = _LocalWorkspace.hosts;
    });
    try {
      if (profile != null) {
        await _disposeSession(profile, database);
      } else if (database != null) {
        await database.close();
      }
      if (!_isCurrentOperation(generation)) return;
      await widget.onExit();
    } on Object {
      if (_isCurrentOperation(generation)) {
        _showError(currentL10n.couldntExitTheLocalProfileSafely);
      }
    } finally {
      _finishOperation(generation);
    }
  }

  Future<Uint8List?> _pickLocalArchive() async {
    final injected = widget.archivePicker;
    if (injected != null) {
      final bytes = await injected();
      if (bytes != null &&
          bytes.length > LocalProfileArchiveCodec.maxContainerBytes) {
        bytes.fillRange(0, bytes.length, 0);
        _showError(currentL10n.theLocalArchiveFileExceedsThe);
        return null;
      }
      return bytes;
    }
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['atlocal'],
      allowMultiple: false,
      withData: true,
    );
    final file = result?.files.single;
    if (file == null) return null;
    if (file.size > LocalProfileArchiveCodec.maxContainerBytes) {
      final oversizedBytes = file.bytes;
      if (oversizedBytes != null) {
        oversizedBytes.fillRange(0, oversizedBytes.length, 0);
      }
      _showError(currentL10n.theLocalArchiveFileExceedsThe);
      return null;
    }
    final bytes = file.bytes;
    if (bytes == null ||
        bytes.length != file.size ||
        bytes.length > LocalProfileArchiveCodec.maxContainerBytes) {
      if (bytes != null) bytes.fillRange(0, bytes.length, 0);
      _showError(currentL10n.theLocalArchiveFileIsInvalid);
      return null;
    }
    return bytes;
  }

  Future<bool> _saveLocalArchive(Uint8List bytes) async {
    final injected = widget.archiveSaver;
    if (injected != null) return injected(bytes);
    return saveAttachmentFile(
      fileName: 'atermius-local-profile.atlocal',
      mediaType: 'application/octet-stream',
      bytes: bytes,
    );
  }

  Future<String?> _askLocalArchivePassword({
    required bool confirm,
    required bool creating,
  }) => isIosPhone(context)
      ? showIosFormSheet<String>(
          context,
          builder: (_) => _IosLocalArchivePasswordSheet(
            confirm: confirm,
            creating: creating,
          ),
        )
      : showAppDialog<String>(
          context: context,
          builder: (_) =>
              _LocalArchivePasswordDialog(confirm: confirm, creating: creating),
        );

  Future<void> _exportLocalArchive() async {
    final repository = _repository;
    if (repository == null || _busy) return;
    final password = await _askLocalArchivePassword(
      confirm: true,
      creating: true,
    );
    if (password == null || !mounted) return;
    final generation = _beginOperation();
    if (generation < 0) return;
    Uint8List? bytes;
    try {
      final archive = LocalProfileArchiveService(widget.crypto.sodium);
      bytes = await archive.export(repository: repository, password: password);
      final saved = await _saveLocalArchive(bytes);
      if (_isCurrentOperation(generation)) {
        _showMessage(saved ? currentL10n.localEncryptedArchiveSaved : currentL10n.savingTheLocalEncryptedArchiveWas,
        );
      }
    } on Object {
      if (_isCurrentOperation(generation)) {
        _showError(currentL10n.couldntExportTheLocalProfileTry);
      }
    } finally {
      bytes?.fillRange(0, bytes.length, 0);
      _finishOperation(generation);
    }
  }

  Future<void> _importLocalArchive() async {
    final repository = _repository;
    if (repository == null || _busy) return;
    try {
      if (!await repository.isEmptyForArchiveImport()) {
        _showMessage(currentL10n.createAnEmptyLocalProfileFirst);
        return;
      }
    } on Object {
      _showError(currentL10n.couldntConfirmThatTheTargetProfile);
      return;
    }
    Uint8List? container;
    try {
      container = await _pickLocalArchive();
    } on Object {
      _showError(currentL10n.couldntReadTheLocalArchiveFile);
      return;
    }
    if (container == null) return;
    if (!mounted) {
      container.fillRange(0, container.length, 0);
      return;
    }
    final password = await _askLocalArchivePassword(
      confirm: false,
      creating: false,
    );
    if (password == null || !mounted) {
      container.fillRange(0, container.length, 0);
      return;
    }
    final generation = _beginOperation();
    if (generation < 0) {
      container.fillRange(0, container.length, 0);
      return;
    }
    try {
      final archive = LocalProfileArchiveService(widget.crypto.sodium);
      final snapshot = await archive.stageImport(
        container: container,
        password: password,
      );
      await archive.importIntoEmptyProfile(
        repository: repository,
        snapshot: snapshot,
      );
      if (!_isCurrentOperation(generation)) return;
      final hostsLoaded = await _reloadHosts(generation);
      final credentialsLoaded = await _reloadCredentials(generation);
      final groupsLoaded = await _reloadGroups(generation);
      final snippetsLoaded = await _reloadSnippets(generation);
      final preferenceLoaded = await _reloadDefaultSectionPreference(
        generation,
      );
      if (!_isCurrentOperation(generation)) return;
      setState(() {
        if (preferenceLoaded) {
          _workspace = _defaultSectionChoice;
        }
      });
      _showMessage(
        hostsLoaded &&
                credentialsLoaded &&
                groupsLoaded &&
                snippetsLoaded &&
                preferenceLoaded
            ? currentL10n.theLocalEncryptedArchiveWasImported
            : currentL10n.theArchiveWasImportedButSome,
      );
    } on Object {
      if (_isCurrentOperation(generation)) {
        _showError(currentL10n.couldntImportTheLocalArchiveNothing);
      }
    } finally {
      container.fillRange(0, container.length, 0);
      _finishOperation(generation);
    }
  }

  Future<void> _disposeSession(
    UnlockedLocalProfile profile,
    LocalVaultDatabase? database,
  ) async {
    Object? failure;
    await _closeLocalConnections();
    // Closed tabs finished their log rows; persist them before the profile
    // lease ends, then drop every decrypted row from memory.
    final logs = _sessionLogBooks[profile];
    _sessionLogBooks[profile] = null;
    if (logs != null) {
      try {
        await logs.close().timeout(const Duration(seconds: 5));
      } on Object {
        // Logs are best effort; never block locking the profile.
      }
      logs.dispose();
    }
    try {
      // The repository holds an identity lease for each whole operation.
      // Lock first so the database is not closed under an in-flight write.
      await profile.lock();
    } on Object catch (error) {
      failure = error;
    }
    try {
      await database?.close();
    } on Object catch (error) {
      failure ??= error;
    }
    if (failure is DatabaseRecoveryRequiredException) throw failure;
    if (failure != null) throw StateError(currentL10n.localProfileCleanupFailed);
  }

  Future<void> _addHost([HostProtocol protocol = HostProtocol.ssh]) async {
    final openedRepository = _repository, openedProfile = _activeProfile;
    final draft = await _showHostEditor(
      groups: _groups,
      initialProtocol: protocol,
    );
    // Never save into a Profile other than the one the editor opened for.
    bool sameScope() =>
        mounted &&
        identical(openedRepository, _repository) &&
        identical(openedProfile, _activeProfile);
    if (draft == null || !sameScope()) return;
    // A machine that is already saved can get the new protocol instead.
    final placement = await _askSameAddressPlacement(draft);
    if (placement == null || !sameScope()) return;
    final generation = _beginOperation();
    if (generation < 0) return;
    try {
      final repository = _repository;
      if (repository == null) throw StateError(currentL10n.noLocalProfile);
      final saved = await _storeNewHost(repository, draft, placement.target);
      if (!_isCurrentOperation(generation)) return;
      if (!await _reloadHosts(generation)) {
        _showMessage(currentL10n.theHostWasSavedButThe);
      } else if (placement.target != null) {
        _showMessage(_addedProtocolsNotice(draft, placement.target!, saved));
      }
    } on LocalHostConflictException {
      if (_isCurrentOperation(generation)) {
        _showMessage(currentL10n.theHostWasChangedByAnother);
        await _reloadHosts(generation);
      }
    } on Object {
      if (_isCurrentOperation(generation)) {
        _showError(currentL10n.theHostSaveResultCouldntBe);
      }
    } finally {
      _finishOperation(generation);
    }
  }

  /// Asks whether [draft] joins a saved Host at its address (ports ignored)
  /// that does not offer all of its protocols yet. Null: cancelled. A null
  /// target: save [draft] as a Host of its own.
  Future<({HostRecord? target})?> _askSameAddressPlacement(
    HostRecord draft,
  ) async {
    final existing = [
      for (final host in hostsAtAddress(_hosts, draft.address))
        if (host.id != draft.id && !draft.protocols.every(host.supports)) host,
    ];
    if (existing.isEmpty) return (target: null);
    final answer = await showSameAddressHostPrompt(
      context,
      draft: draft,
      existing: existing,
    );
    return switch (answer.choice) {
      SameAddressChoice.cancel => null,
      SameAddressChoice.separate => (target: null),
      SameAddressChoice.addToExisting =>
        answer.target == null ? null : (target: answer.target),
    };
  }

  /// Saves [draft] as a new Host, or, with a [target], adds the protocols of
  /// [draft] that [target] does not offer yet to the saved [target] (its own
  /// endpoints, name, group and default stay). Returns the saved record.
  Future<HostRecord> _storeNewHost(
    LocalHostRepository repository,
    HostRecord draft,
    HostRecord? target,
  ) async {
    if (target == null) {
      final saved = await repository.createHost(draft);
      // The editor kept this device's disk-mapping choice under its draft id.
      unawaited(RdpLocalDrivesController.instance.moveHost(draft.id, saved.id));
      return saved;
    }
    // The Host as saved now: it may have changed while the prompt was open.
    final current =
        _hosts.where((host) => host.id == target.id).firstOrNull ?? target;
    final baseRevision = current.revisionId;
    final merged = localHostWithAddedProtocols(current, draft);
    if (baseRevision == null || merged == null) {
      throw StateError(currentL10n.theHostWasChangedByAnother);
    }
    final saved = await repository.updateHost(
      host: merged,
      baseRevisionId: baseRevision,
    );
    if (draft.supports(HostProtocol.rdp) &&
        !current.supports(HostProtocol.rdp)) {
      unawaited(RdpLocalDrivesController.instance.moveHost(draft.id, saved.id));
    }
    return saved;
  }

  String _addedProtocolsNotice(
    HostRecord draft,
    HostRecord target,
    HostRecord saved,
  ) {
    final language = currentL10n.localeName.split('_').first;
    return currentL10n.mpLocalAddedProtocolsNotice(
      [
        for (final protocol in draft.protocols)
          if (!target.supports(protocol)) protocol.label,
      ].join(language == 'zh' || language == 'ja' ? '、' : ', '),
      saved.name,
    );
  }

  /// Ids of the saved Hosts that share their address with another saved Host
  /// they could be merged with; cached per Host list.
  Set<String> get _mergeableHostIds {
    if (!identical(_mergeableHostsOf, _hosts)) {
      _mergeableHostsOf = _hosts;
      _mergeableHostIdsCache = {
        for (final group in sameAddressHostGroups(_hosts))
          if (group.hosts.any(
            (target) => planHostMerge(
              target,
              group.hosts.where((host) => host.id != target.id),
            ).canMerge,
          ))
            for (final host in group.hosts) host.id,
      };
    }
    return _mergeableHostIdsCache;
  }

  List<HostRecord>? _mergeableHostsOf;
  Set<String> _mergeableHostIdsCache = const {};

  /// Merges saved Hosts that are the same machine into one multi-protocol
  /// Host; the dialog picks the Hosts and the one they join ([focus]: the
  /// Host the action started from). The merged Host is saved first, Hosts
  /// that jumped through a merged one jump through the result, then the
  /// merged-away Hosts are deleted. Open tabs of those Hosts continue as tabs
  /// of the result.
  Future<void> _mergeHosts([HostRecord? focus]) async {
    final openedRepository = _repository, openedProfile = _activeProfile;
    if (openedRepository == null || openedProfile == null || _busy) return;
    final plan = await showMergeHostsDialog(
      context,
      hosts: _hosts,
      focusHostId: focus?.id,
    );
    if (plan == null ||
        !plan.canMerge ||
        !mounted ||
        !identical(openedRepository, _repository) ||
        !identical(openedProfile, _activeProfile)) {
      return;
    }
    final generation = _beginOperation();
    if (generation < 0) return;
    try {
      final merged = await storeLocalHostMerge(
        openedRepository,
        plan,
        hosts: _hosts,
      );
      for (final absorbed in plan.absorbed) {
        if (absorbed.supports(HostProtocol.rdp)) {
          unawaited(
            RdpLocalDrivesController.instance.moveHost(absorbed.id, merged.id),
          );
        }
      }
      if (!_isCurrentOperation(generation)) return;
      final reloaded = await _reloadHosts(generation);
      _adoptMergedTabs(merged, {for (final host in plan.absorbed) host.id});
      _showMessage(
        reloaded
            ? currentL10n.mpLocalMergedNotice(merged.name)
            : currentL10n.theHostWasUpdatedButThe,
      );
    } on LocalHostConflictException {
      if (_isCurrentOperation(generation)) {
        _showMessage(currentL10n.theHostWasChangedByAnother);
        await _reloadHosts(generation);
      }
    } on Object {
      if (_isCurrentOperation(generation)) {
        _showError(currentL10n.mpLocalMergeFailed);
        await _reloadHosts(generation);
      }
    } finally {
      _finishOperation(generation);
    }
  }

  /// Tabs of Hosts that were merged into [merged] keep connecting to the same
  /// endpoint, now as tabs of [merged].
  void _adoptMergedTabs(HostRecord merged, Set<String> absorbedIds) {
    final current =
        _hosts.where((host) => host.id == merged.id).firstOrNull ??
        merged.canonical;
    var changed = false;
    for (final session in _sessions) {
      if (session.isConsoleTab || !absorbedIds.contains(session.host.id)) {
        continue;
      }
      final view = current.tryForProtocol(session.host.protocol);
      if (view == null) continue;
      session.host = view;
      changed = true;
    }
    if (changed && mounted && !_disposing) setState(() {});
  }

  /// Returns whether the edited Host was saved. [host] may be a tab's
  /// protocol view: the editor opens on that protocol (with its sign-in) and
  /// edits the whole Host.
  Future<bool> _editHost(HostRecord host) async {
    final edited = await _showHostEditor(existing: host, groups: _groups);
    if (edited == null || !mounted) return false;
    final generation = _beginOperation();
    if (generation < 0) return false;
    var saved = false;
    try {
      final repository = _repository;
      final baseRevision = host.revisionId;
      if (repository == null || baseRevision == null) {
        throw StateError(context.l10n.localHostRevisionIsMissing);
      }
      await repository.updateHost(host: edited, baseRevisionId: baseRevision);
      saved = true;
      if (!_isCurrentOperation(generation)) return saved;
      if (!await _reloadHosts(generation)) {
        _showMessage(currentL10n.theHostWasUpdatedButThe);
      } else if (mounted && isIosPhone(context)) {
        final label =
            edited.name.trim().isNotEmpty ? edited.name.trim() : edited.address;
        IosToast.show(
          context,
          context.l10n.savedName(label),
          kind: IosToastKind.success,
        );
      }
    } on LocalHostConflictException {
      if (_isCurrentOperation(generation)) {
        _showMessage(currentL10n.theHostWasChangedByAnother);
        await _reloadHosts(generation);
      }
    } on Object {
      if (_isCurrentOperation(generation)) _showError(currentL10n.couldntUpdateTheHostTryAgain);
    } finally {
      _finishOperation(generation);
    }
    return saved;
  }

  /// Live SSH sessions of [host] in this window. Forwards run on exactly one
  /// connection, so Home can only start them when that choice is unambiguous.
  _LocalTerminalSession? _uniqueLiveSessionFor(HostRecord host) {
    final live = _sessions
        .where(
          (session) =>
              session.host.id == host.id &&
              session.connection != null &&
              !session._closed,
        )
        .toList(growable: false);
    return live.length == 1 ? live.single : null;
  }

  /// Opens the shared forwarding dialog bound to [host] in the local profile
  /// and repository that are active now. Profiles are stored in the existing
  /// encrypted local Host record; no other store holds forwarding data.
  Future<void> _openPortForwarding(
    HostRecord host, {
    _LocalTerminalSession? session,
  }) async {
    final repository = _repository;
    final profileId = _activeProfile?.record.profileId;
    if (repository == null ||
        profileId == null ||
        !host.supports(HostProtocol.ssh) ||
        _storageRecoveryRequired) {
      return;
    }
    // Forwarding rules belong to the Host's SSH endpoint, whatever its
    // default protocol is (see [_updateHostPortForwardProfiles]).
    final hostId = host.id;
    bool inScope() =>
        mounted &&
        !_storageRecoveryRequired &&
        identical(_repository, repository) &&
        _activeProfile?.record.profileId == profileId;
    await showSshPortForwardingDialog(
      context,
      hostName: host.name,
      changes: _portForwardChanges,
      storageDescription:
          context.l10n.profilesAreEncryptedInsideThisHost2,
      profiles: () => inScope()
          ? _hosts
                .where((candidate) => candidate.id == hostId)
                .firstOrNull
                ?.tryForProtocol(HostProtocol.ssh)
                ?.portForwardProfiles
          : null,
      saveProfiles: (profiles) =>
          _saveHostPortForwardProfiles(repository, hostId, profiles, inScope),
      manager: () {
        final live = session;
        if (live == null || live._closed || !inScope()) return null;
        return live.connection?.portForwards;
      },
      canEdit: inScope,
      disconnectedNote: session == null
          ? context.l10n.notStartedFromASingleConnected
          : null,
      describeSaveError: (error) => error is LocalHostConflictException
          ? context.l10n.thisHostChangedInAnotherOperation
          : context.l10n.couldNotSaveForwardingSettingsNothing,
    );
    // Menu labels show the running count; refresh them after the dialog.
    if (mounted) setState(() {});
  }

  Future<void> _saveHostPortForwardProfiles(
    LocalHostRepository repository,
    String hostId,
    List<SshPortForwardProfile> profiles,
    bool Function() inScope,
  ) => _updateHostPortForwardProfiles(
    repository,
    hostId,
    (_) => profiles,
    inScope,
  );

  /// Writes `change(current rules)` onto the Host read inside the operation,
  /// with the repository's revision CAS ([LocalHostConflictException]).
  Future<void> _updateHostPortForwardProfiles(
    LocalHostRepository repository,
    String hostId,
    List<SshPortForwardProfile> Function(List<SshPortForwardProfile> current)
    change,
    bool Function() inScope,
  ) async {
    if (!inScope()) throw StateError(context.l10n.theLocalProfileChanged);
    final generation = _beginOperation();
    if (generation < 0) {
      throw StateError(context.l10n.anotherOperationIsRunningRetryWhen);
    }
    try {
      // The rules are the SSH endpoint's; saving its view stores the whole
      // Host with its default protocol unchanged.
      final current = _hosts
          .where((candidate) => candidate.id == hostId)
          .firstOrNull
          ?.tryForProtocol(HostProtocol.ssh);
      final baseRevision = current?.revisionId;
      if (current == null || baseRevision == null) {
        throw StateError(context.l10n.localHostRevisionIsMissing);
      }
      try {
        await repository.updateHost(
          host: current.copyWith(
            portForwardProfiles: change(current.portForwardProfiles),
          ),
          baseRevisionId: baseRevision,
        );
      } on LocalHostConflictException {
        if (_isCurrentOperation(generation)) await _reloadHosts(generation);
        rethrow;
      }
      if (!_isCurrentOperation(generation) ||
          !await _reloadHosts(generation)) {
        throw StateError('Saved, but the Host list could not be refreshed.');
      }
    } finally {
      _finishOperation(generation);
      _portForwardChanges.fire();
    }
  }

  /// The forwarding scope (repository/profile lifetime) changed: pending
  /// connect-and-start requests are dropped even while the page is hidden.
  void _notifyForwardingScopeChanged() {
    // Never notify MCP listeners from inside this State's setState callback.
    scheduleMicrotask(McpService.instance.workspaceChanged);
    if (!_disposing && mounted) _portForwardChanges.fire();
  }

  Object? _sshForwardingScopeKey() =>
      (_repository, _activeProfile, _storageRecoveryRequired);

  /// Adapter for the shared Home "SSH Forwarding" page. Every closure reads
  /// the current profile, repository, Hosts and sessions when it runs, so a
  /// pending connect-and-start re-validates against live state. Rules stay in
  /// the encrypted local Host records; connections use [_connectLocalHost]
  /// (credential resolution and known-host approval included).
  SshForwardingSource _createSshForwardingSource() =>
      CallbackSshForwardingSource(
        // Object identities: a re-unlocked profile or rebuilt repository is a
        // new scope even with the same profile id (A -> B -> A).
        scopeKey: _sshForwardingScopeKey,
        // The page uses each Host's SSH view: rules and connections belong
        // to the SSH endpoint whatever the default protocol is.
        hosts: () =>
            _repository == null ||
                _activeProfile == null ||
                _storageRecoveryRequired
            ? const []
            : _hosts,
        sessions: () {
          final perHost = <String, int>{};
          return [
            for (final session in _sessions)
              if (!session._closed &&
                  session.connection != null &&
                  session.host.protocol == HostProtocol.ssh)
                SshForwardingSessionInfo(
                  id: session.id,
                  hostId: session.host.id,
                  label: currentL10n.r7ForwardSessionLabel(
                    session.host.name,
                    perHost[session.host.id] =
                        (perHost[session.host.id] ?? 0) + 1,
                  ),
                  phase: session.connected.value
                      ? SshForwardingSessionPhase.connected
                      : SshForwardingSessionPhase.disconnected,
                  manager: session.connection!.portForwards,
                ),
          ];
        },
        saveRule: (hostId, expected, replacement, scope) {
          final repository = _repository;
          if (repository == null ||
              _activeProfile == null ||
              _storageRecoveryRequired ||
              _sshForwardingScopeKey() != scope) {
            throw StateError(currentL10n.theLocalProfileChanged);
          }
          bool inScope() =>
              mounted &&
              !_disposing &&
              _sshForwardingScopeKey() == scope;
          return _updateHostPortForwardProfiles(
            repository,
            hostId,
            (current) => applySshPortForwardRuleChange(
              current,
              expected: expected,
              replacement: replacement,
            ),
            inScope,
          );
        },
        connect: (host) async {
          final ssh = host.tryForProtocol(HostProtocol.ssh);
          if (kIsWeb || _storageRecoveryRequired || ssh == null) return null;
          _LocalTerminalSession? opened;
          await _connectLocalHost(
            ssh,
            onSessionOpened: (session) => opened = session,
          );
          final session = opened;
          return session != null &&
                  !session._closed &&
                  session.connection != null &&
                  session.connected.value &&
                  _sessions.contains(session)
              ? session.id
              : null;
        },
        storageDescription: currentL10n.profilesAreEncryptedInsideThisHost2,
        storageDescriptionGetter: () =>
            currentL10n.profilesAreEncryptedInsideThisHost2,
        changes: _portForwardChanges,
        canEdit: () =>
            mounted &&
            _repository != null &&
            _activeProfile != null &&
            !_storageRecoveryRequired,
        describeSaveError: (error) => error is LocalHostConflictException
            ? currentL10n.thisHostChangedInAnotherOperation
            : currentL10n.couldNotSaveForwardingSettingsNothing,
        showSession: _selectTerminalTab,
      );

  /// Body of the Home sidebar "SSH Forwarding" destination (wired by the
  /// navigation branch).
  // ignore: unused_element (embedded by the navigation branch's Home sidebar)
  Widget _buildSshForwardingPage({String? initialHostId}) => SshForwardingPage(
    source: _sshForwardingSource,
    controller: _sshForwardingController,
    initialHostId: initialHostId,
  );

  Future<void> _deleteHost(HostRecord host) async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.deleteHost),
        content: Text(context.l10n.nameWillBeDeletedFromThis(host.name)),
        actions: [
          TextButton(
            key: const ValueKey('local_host_delete_cancel'),
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.l10n.cancel),
          ),
          FilledButton(
            key: const ValueKey('local_host_delete_confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.l10n.delete),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final generation = _beginOperation();
    if (generation < 0) return;
    try {
      final repository = _repository;
      final baseRevision = host.revisionId;
      if (repository == null || baseRevision == null) {
        throw StateError(context.l10n.localHostRevisionIsMissing);
      }
      await repository.deleteHost(
        recordId: host.id,
        baseRevisionId: baseRevision,
      );
      if (!_isCurrentOperation(generation)) return;
      if (!await _reloadHosts(generation)) {
        _showMessage(currentL10n.theHostWasDeletedButThe);
      }
    } on LocalHostConflictException {
      if (_isCurrentOperation(generation)) {
        _showMessage(currentL10n.theHostWasChangedByAnother);
        await _reloadHosts(generation);
      }
    } on Object {
      if (_isCurrentOperation(generation)) _showError(currentL10n.couldntDeleteTheHostTryAgain);
    } finally {
      _finishOperation(generation);
    }
  }

  /// [select] false only adds the tab to the tab bar (a background
  /// Duplicate tab); the selected tab or page stays in front.
  void _addDeviceSession(_LocalTerminalSession session, {bool select = true}) {
    _installLocalRecovery(session);
    session.connected.addListener(_onSessionChanged);
    // The tab bar and status bar name a tab that is still connecting.
    session.progress.addListener(_onConnectProgressChanged);
    setState(() {
      _sessions.add(session);
      if (select) {
        _selectedTabId = session.id;
        _layout.activate(session.id);
      }
    });
    session.recovery?.update(connected: session.connected.value,
      connecting: session.telnetState == 'connecting' || session.desktop?.state == 'connecting',
    );
  }

  void _onConnectProgressChanged() {
    if (mounted && !_disposing) setState(() {});
  }

  /// Completes once the attempt [session] is making has an outcome: true when
  /// the session is connected, false when the attempt failed or was stopped,
  /// or the tab was closed.
  Future<bool> _localSessionConnected(_LocalTerminalSession session) async {
    if (session._closed) return false;
    final outcome = Completer<bool>();
    void check() {
      if (outcome.isCompleted) return;
      if (!mounted ||
          _disposing ||
          session._closed ||
          !_sessions.contains(session)) {
        outcome.complete(false);
      } else if (session.connected.value ||
          session.telnetState == 'connected') {
        outcome.complete(true);
      } else if (!session.progress.isLoading &&
          session.telnetState != 'connecting') {
        outcome.complete(false);
      }
    }

    session.connected.addListener(check);
    session.progress.addListener(check);
    check();
    try {
      return await outcome.future;
    } finally {
      session.connected.removeListener(check);
      session.progress.removeListener(check);
    }
  }

  void _installLocalRecovery(_LocalTerminalSession session) {
    // A moved tab's session is another window's: nothing here reconnects it.
    if (session.recovery != null || session.console != null ||
        session.isConsoleTab || session.isMoved) {
      return;
    }
    final profile = _activeProfile, repository = _repository;
    final saved = _hosts.any((h) => h.id == session.host.id);
    // A saved Host that is gone, or no longer offers the protocol this tab
    // uses, is not reconnected.
    bool current() => mounted && !_disposing &&
        identical(_activeProfile, profile) && identical(_repository, repository) &&
        _sessions.contains(session) && !session._closed &&
        (!saved || _savedView(session.host) != null);
    session.recovery = SessionRecovery(
      automatic: session.host.protocol.isTerminal,
      keepSshAlive: session.host.protocol == HostProtocol.ssh,
      isCurrent: current,
      onUserRetry: () {
        if (session.host.protocol.isTerminal) {
          HostSortController.instance.requested(
              localHostSortScope(profile!.record.profileId), [session.host.id],
          );
        }
      },
      reconnect: () async {
        if (!current()) return;
        final generation = session.connectionGeneration;
        bool attemptCurrent() =>
            current() && session.connectionGeneration == generation;
        // No SSH attempt starts during a profile operation (saving,
        // importing, ...). Queue this retry behind it instead of losing the
        // automatic retry slot. Telnet reuses its own session and can
        // reconnect independently.
        while (!session.isTelnet && _busy && attemptCurrent()) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        if (!attemptCurrent()) return;
        // The Host as saved now, for the protocol this tab uses.
        final host = _savedLocalHost(session.host);
        await _connectLocalHost(host, reuseSession: session,
          shouldContinue: attemptCurrent,
        );
        if (current()) session.recovery?.update(connected: session.connected.value,
          connecting: session.telnetState == 'connecting',
          );
      },
    );
  }

  /// Starts a local shell ([shell], default system shell) or a serial console
  /// ([serialPort]) and returns the new session id, or null on failure.
  Future<String?> _openConsole({
    String? serialPort,
    int baudRate = 115200,
    LocalShellLaunch? shell,
    _LocalTerminalSession? reuseSession,
    bool select = true,
  }) async {
    final opener = localProfileConsoleOpenerForTesting;
    // Android has the serial Console (USB adapters) but never a shell.
    final supported = serialPort == null
        ? localConsoleSupported
        : serialConsoleSupported;
    if (_activeProfile == null ||
        (_busy && reuseSession == null) ||
        _disposing ||
        (!supported && opener == null)) {
      if (!supported && opener == null && mounted) {
        unawaited(
          serialPort == null
              ? showLocalShellUnavailable(context)
              : showHomeSerialConsoleUnavailable(context),
        );
      }
      return null;
    }
    final launch = serialPort == null
        ? shell ?? LocalShellLaunch.systemDefault
        : null;
    try {
      final console = opener != null
          ? opener(shell: launch, serialPort: serialPort, baudRate: baudRate)
          : serialPort == null
          ? openLocalConsole(launch: launch!)
          : openSerialConsole(serialPort, baudRate: baudRate);
      if (console case final LocalConsoleStartup startup) {
        // An Android USB adapter opens after Android's USB access prompt;
        // the tab is created (or reused) only once the port is open.
        try {
          await startup.ready;
        } on LocalConsoleStartException {
          unawaited(console.close().catchError((Object _) {}));
          rethrow;
        }
      }
      if (!mounted || _disposing) {
        unawaited(console.close().catchError((Object _) {}));
        return null;
      }
      if (reuseSession != null) {
        final attempt = reuseSession.progress.begin(
          ConnectStage.startingSession,
        );
        if (reuseSession._closed || !_sessions.contains(reuseSession)) {
          unawaited(console.close().catchError((Object _) {}));
          return null;
        }
        reuseSession.attachConsole(console);
        reuseSession.progress.succeed(attempt);
        setState(() {});
        return reuseSession.id;
      }
      final session = _LocalTerminalSession.console(
        console,
        title: serialPort == null
            ? localShellTabTitle(context.l10n, launch!)
            : '$serialPort · $baudRate',
        serialPort: serialPort,
        baudRate: serialPort == null ? null : baudRate,
        shell: launch,
      );
      _addDeviceSession(session, select: select);
      return session.id;
    } on LocalShellException catch (error) {
      final message = localShellIssueMessage(context.l10n, error.issue);
      _showMessage(message);
      _reportConsoleFailure(
        reuseSession,
        launch,
        serialPort,
        baudRate,
        message,
        select: select,
      );
    } on LocalConsoleStartException catch (error) {
      if (!mounted || _disposing) return null;
      _showMessage(error.message);
      _reportConsoleFailure(
        reuseSession,
        launch,
        serialPort,
        baudRate,
        error.message,
        select: select,
      );
    } catch (error) {
      final message = error is UnsupportedError
          ? error.message ?? context.l10n.thisConsoleIsntSupportedOnThis
          : context.l10n.couldntStartTheConsole;
      _showMessage(message);
      _reportConsoleFailure(
        reuseSession,
        launch,
        serialPort,
        baudRate,
        message,
        select: select,
      );
    }
    return null;
  }

  /// A console that could not start still gets (or keeps) its tab, showing
  /// the reason with retry and close.
  void _reportConsoleFailure(
    _LocalTerminalSession? reuseSession,
    LocalShellLaunch? launch,
    String? serialPort,
    int baudRate,
    String message, {
    bool select = true,
  }) {
    if (!mounted || _disposing) return;
    final session =
        reuseSession ??
        _LocalTerminalSession.failedConsole(
          title: serialPort == null
              ? localShellTabTitle(context.l10n, launch!)
              : '$serialPort · $baudRate',
          serialPort: serialPort,
          baudRate: serialPort == null ? null : baudRate,
          shell: launch,
        );
    if (session._closed) return;
    session.progress.fail(
      session.progress.begin(ConnectStage.startingSession),
      message,
    );
    if (reuseSession == null) {
      _addDeviceSession(session, select: select);
    } else {
      setState(() {});
    }
  }

  bool _localSessionScopeCurrent(_LocalTerminalSession session) =>
      mounted &&
      !_disposing &&
      !_storageRecoveryRequired &&
      _activeProfile != null &&
      _sessions.contains(session) &&
      !session._closed &&
      (session.isConsoleTab || session.recovery?.available == true);

  bool _canRetryLocalSession(_LocalTerminalSession session) =>
      session.progress.isVisible &&
      !session.progress.isLoading &&
      _localSessionScopeCurrent(session);

  /// "Stop loading": cancels the attempt's sockets/engine; a late result is
  /// closed by the attempt fences and never attached.
  Future<void> _stopLocalConnect(_LocalTerminalSession session) async {
    if (!_sessions.contains(session) || session._closed) return;
    if (!session.progress.cancel()) return;
    session.recovery?.blockAutomatic();
    session.connectionGeneration++;
    final ssh = session.sshCancellation;
    session.sshCancellation = null;
    session._telnetCancellation?.cancel();
    session._telnetCancellation = null;
    if (session.isTelnet) session.telnetState = 'disconnected';
    session.telnetError = null;
    session.connected.value = false;
    session.recovery?.update(connected: false);
    if (mounted) setState(() {});
    await ssh?.cancel();
    await session.desktop?.close();
  }

  /// "Retry": a new attempt in the same tab with the Host and credential that
  /// are current in this profile now.
  Future<void> _retryLocalSession(_LocalTerminalSession session) async {
    if (!_canRetryLocalSession(session) || session.isMoved) return;
    if (_activeProfile != null && !session.isConsoleTab) {
      HostSortController.instance.requested(
          localHostSortScope(_activeProfile!.record.profileId), [session.host.id],
      );
    }
    if (session.isConsoleTab) {
      await _openConsole(
        serialPort: session.consoleSerialPort,
        baudRate: session.consoleBaudRate ?? 115200,
        shell: session.consoleShell,
        reuseSession: session,
      );
      return;
    }
    final waiting = session.progress.begin();
    // No SSH attempt starts during a profile operation; queue behind it
    // like recovery does.
    final ssh = !session.isTelnet && session.desktop == null;
    while (ssh && _busy && session.progress.isCurrent(waiting) && mounted) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    if (!session.progress.isCurrent(waiting)) return;
    if (!_localSessionScopeCurrent(session)) {
      session.progress.fail(waiting, currentL10n.theWorkspaceChanged);
      return;
    }
    // The Host as saved now, for the protocol this tab uses.
    final host = _savedLocalHost(session.host);
    await _connectLocalHost(host, reuseSession: session);
    if (session.progress.isCurrent(waiting)) {
      session.progress.fail(waiting, currentL10n.couldntConnectToTheLocalSsh);
    }
  }

  /// Editor entry for the saved Host behind [session]; null for consoles and
  /// Hosts that are no longer saved. With [retry], a tab still on its
  /// initial-connection surface connects again with the edited Host.
  VoidCallback? _localSessionEditAction(
    _LocalTerminalSession session, {
    bool retry = false,
  }) {
    if (session.isConsoleTab ||
        _busy ||
        _hosts.every((host) => host.id != session.host.id)) {
      return null;
    }
    return () => unawaited(() async {
      // The Host as saved now, opened on the protocol this tab uses (or on
      // its default when it no longer offers that one).
      final latest =
          _savedView(session.host) ??
          _hosts.where((host) => host.id == session.host.id).firstOrNull;
      if (latest == null) return;
      final saved = await _editHost(latest);
      if (!saved || !retry || !mounted) return;
      // An attempt still loading was started with the Host as it was.
      if (session.progress.isLoading) await _stopLocalConnect(session);
      if (mounted && _canRetryLocalSession(session)) {
        await _retryLocalSession(session);
      }
    }());
  }

  /// Failed/stopped SSH tab: choose a jump host for this tab only and retry.
  Future<void> _pickLocalTemporaryJumpHost(
    _LocalTerminalSession session,
  ) async {
    final choice = await showTemporaryJumpHostPicker(
      context,
      target: session.host,
      // Any Host that offers SSH can be the Jump Host, through its SSH view.
      candidates: temporaryJumpHostCandidates(session.host, _hosts),
      groups: _groups.map((entry) => entry.group),
      currentJumpHostId: session.temporaryJumpHostId,
    );
    if (choice == null || !mounted || !_canRetryLocalSession(session)) return;
    setState(() => session.temporaryJumpHostId = choice.jumpHostId);
    await _retryLocalSession(session);
  }

  WorkspaceChromeSurface _workspaceChromeSurface(BuildContext context) {
    if (_selectedTabId == 'hosts') return WorkspaceChromeSurface.page;
    WorkspacePaneSurface surfaceOf(String id) {
      final session = _visibleSessions.where((s) => s.id == id).firstOrNull;
      if (session == null) return WorkspacePaneSurface.page;
      if (session.progress.isVisible) return WorkspacePaneSurface.connection;
      return session.desktop == null &&
              (session.isTelnet ||
                  session.console != null ||
                  session.connection != null)
          ? WorkspacePaneSurface.terminal
          : WorkspacePaneSurface.page;
    }

    final shown = _layout.sessionIds;
    final ids = shown.isEmpty ? [_selectedTabId] : shown;
    return WorkspaceChromeSurface.forPanes(
      context,
      selectedId: _selectedTabId,
      panes: {for (final id in ids) id: surfaceOf(id)},
      terminalBackground: terminalColorThemeOf(
        context,
        _savedTerminalThemeChoice,
        usesWallpaper: true,
      ).background,
    );
  }

  Widget _withLocalConnectProgress(
    _LocalTerminalSession session,
    Widget child,
  ) => ConnectProgressView(
    key: ValueKey('connect_progress_${session.id}'),
    progress: session.progress,
    title: session.host.name,
    detail: session.isConsoleTab
        ? context.l10n.console
        : connectProgressDetail(session.host),
    canRetry: () => _canRetryLocalSession(session),
    onEdit: () => _localSessionEditAction(session, retry: true),
    onTemporaryJump: () =>
        !session.isConsoleTab &&
            session.host.protocol == HostProtocol.ssh &&
            _canRetryLocalSession(session)
        ? () => unawaited(_pickLocalTemporaryJumpHost(session))
        : null,
    temporaryJumpName: () => session.temporaryJumpHostId == null
        ? null
        : _hosts
              .where((host) => host.id == session.temporaryJumpHostId)
              .firstOrNull
              ?.name,
    onStop: () => unawaited(_stopLocalConnect(session)),
    onRetry: () => unawaited(_retryLocalSession(session)),
    onClose: () => _closeTerminalTab(session.id),
    questionBuilder: (context, request, answer) =>
        request is LocalKnownHostApprovalRequest
        ? _localHostKeyReview(context, request, answer)
        : const SizedBox.shrink(),
    child: child,
  );

  /// Independent copy of a Console session: serial stays serial (same port and
  /// baud), a shell keeps its kind and current/launch working directory.
  Future<String?> _duplicateConsole(
    _LocalTerminalSession source, {
    bool select = true,
  }) async {
    final serialPort = source.consoleSerialPort;
    if (serialPort != null) {
      return _openConsole(
        serialPort: serialPort,
        baudRate: source.consoleBaudRate ?? 115200,
        select: select,
      );
    }
    var launch = source.consoleShell ?? LocalShellLaunch.systemDefault;
    if (source.console case final LocalConsoleWorkingDirectory probe) {
      final cwd = await probe
          .currentWorkingDirectory()
          .timeout(const Duration(seconds: 1), onTimeout: () => null)
          .catchError((Object _) => null);
      if (cwd != null && isPlausibleLocalShellWorkingDirectory(cwd)) {
        launch = launch.copyWith(workingDirectory: cwd);
      }
    }
    if (!mounted || _disposing || !_sessions.contains(source)) return null;
    return _openConsole(shell: launch, select: select);
  }

  VoidCallback? _dismissHostSearch;
  bool _hostSearchOpen = false;
  void _cancelHostSearch() {
    final dismiss = _dismissHostSearch;
    _dismissHostSearch = null;
    if (dismiss != null)
      WidgetsBinding.instance.addPostFrameCallback((_) => dismiss());
  }

  Future<void> _openHostSearch() async {
    final profile = _activeProfile;
    if (profile == null || _hostSearchOpen || _busy || _quickConnectBusy)
      return;
    _hostSearchOpen = true;
    try {
      final result = await showHostSearchPalette(
        context,
        hosts: () => _hosts,
        groups: hostSearchGroupLabels(_groups.map((entry) => entry.group)),
        fieldKey: const ValueKey('local_host_search'),
        isCurrent: () => mounted && identical(profile, _activeProfile),
        onDismissChanged: (dismiss) => _dismissHostSearch = dismiss,
      );
      if (!mounted || !identical(profile, _activeProfile) || result == null)
        return;
      if (result.command case final command?) {
        await _quickConnect(command);
      } else {
        final host = _hosts
            .where((host) => host.id == result.hostId)
            .firstOrNull;
        // The tab that opens shows the attempt; search is free again now.
        if (host != null) unawaited(_connectLocalHost(host));
      }
    } finally {
      _hostSearchOpen = false;
    }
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
    if (_busy || kIsWeb) return;
    if (command.isConsole) {
      await _openConsole(
        serialPort: command.kind == QuickConnectKind.serial
            ? command.address
            : null,
        baudRate: command.baudRate,
      );
      return;
    }
    final matchingProfile = _activeProfile;
    // Any saved Host that offers the command's protocol, as that protocol's
    // view: `rdp` on a Host that opens SSH by default opens its RDP.
    final matches = [for (final host in _hosts) ?command.matchingView(host)];
    if (matches.isNotEmpty) {
      final host = await chooseQuickConnectHost(context, matches);
      // Quick connect is busy only until the tab opens, not while it connects.
      if (host != null && mounted && identical(matchingProfile, _activeProfile))
        unawaited(_connectLocalHost(host));
      return;
    }
    final repository = _repository, profile = _activeProfile;
    if (repository == null || profile == null) return;
    final draft = await _showHostEditor(
      initialDraft: command.draft(const Uuid().v4()),
      submitLabel: context.l10n.saveAndConnect,
      groups: _groups,
    );
    bool sameScope() =>
        mounted &&
        identical(repository, _repository) &&
        identical(profile, _activeProfile);
    if (draft == null || !sameScope()) return;
    // The address may be a saved machine that lacks only this protocol.
    final placement = await _askSameAddressPlacement(draft);
    if (placement == null || !sameScope()) return;
    final generation = _beginOperation();
    if (generation < 0) return;
    HostRecord? saved;
    try {
      saved = await _storeNewHost(repository, draft, placement.target);
      if (_isCurrentOperation(generation)) await _reloadHosts(generation);
    } catch (_) {
      if (mounted) _showError(context.l10n.couldntSaveTheHostCheckThe);
    } finally {
      _finishOperation(generation);
    }
    if (saved != null && sameScope()) {
      // Connects with the protocol the command asked for, also when it was
      // added to a Host that opens another one by default.
      unawaited(
        _connectLocalHost(saved.tryForProtocol(draft.defaultProtocol) ?? saved),
      );
    }
  }

  /// [userStarted] is false for connects an external AI (MCP) starts: a
  /// desktop then never asks for Android permissions.
  Future<void> _connectLocalHost(
    HostRecord host, {
    bool Function()? shouldContinue,
    void Function(_LocalTerminalSession session)? onSessionOpened,
    void Function(_LocalTerminalSession session)? onTabCreated,
    _LocalTerminalSession? reuseSession,
    bool userStarted = true,
    bool select = true,
  }) async {
    if (reuseSession == null && userStarted && _activeProfile != null &&
        !_busy && shouldContinue?.call() != false) {
      HostSortController.instance.requested(
          localHostSortScope(_activeProfile!.record.profileId), [host.id],
      );
    }
    if (kIsWeb) {
      // A browser LocalVault has no authenticated Relay and cannot open raw
      // TCP; say so instead of silently doing nothing.
      if (host.protocol == HostProtocol.telnet && mounted) {
        _showMessage(context.l10n.telnetUnsupportedInBrowser);
      }
      return;
    }
    if (host.protocol == HostProtocol.telnet) {
      if (_activeProfile == null || (_busy && reuseSession == null) ||
          shouldContinue?.call() == false) return;
      final issue = host.validate();
      if (issue != null) {
        _showMessage(issue);
        return;
      }
      // Plaintext, interactive login: no credential is resolved or sent.
      if (reuseSession != null) {
        reuseSession.host = host;
        reuseSession.telnetState = 'connecting';
        reuseSession.telnetError = null;
        reuseSession._resetOutputCoalescer(flushPending: false);
        final cancellation = TelnetConnectCancellation();
        reuseSession._telnetCancellation = cancellation;
        if (reuseSession.progress.isVisible) {
          reuseSession.progress.begin(ConnectStage.connecting);
        }
        await reuseSession._connectTelnet(localTelnetConnector, cancellation);
        return;
      }
      final tab = _LocalTerminalSession.telnet(
        host,
        connector: localTelnetConnector,
        log: _sessionLogs?.begin(host: host, viaJump: false),
        onStateChanged: () {
          if (mounted && !_disposing) _onSessionChanged();
        },
      );
      _addDeviceSession(tab, select: select);
      onTabCreated?.call(tab);
      onSessionOpened?.call(tab);
      await tab.telnetReady;
      return;
    }
    if (host.protocol != HostProtocol.ssh) {
      // A once-connected desktop restores through its own session; a retry
      // from the progress surface starts a fresh session in the same tab.
      if (reuseSession != null && !reuseSession.progress.isVisible) {
        // With the Host saved now, so mappings saved since the first connect
        // apply; the session keeps its in-session display choice. Always the
        // protocol this tab uses.
        await reuseSession.desktop?.reconnect(host: _savedLocalHost(host));
        return;
      }
      if (_activeProfile == null || (_busy && reuseSession == null)) return;
      final repository = _repository;
      final profile = _activeProfile;
      if (repository == null) return;
      late final _LocalTerminalSession tab;
      bool current() =>
          mounted &&
          !_disposing &&
          identical(_activeProfile, profile) &&
          identical(_repository, repository) &&
          _sessions.contains(tab);
      // The tab keeps the protocol it connects with; the list keeps the
      // stored (canonical) Host.
      void adoptSavedHost(HostRecord saved) {
        if (!current()) throw StateError(context.l10n.theWorkspaceChanged);
        setState(() {
          tab.host = saved.tryForProtocol(tab.host.protocol) ?? saved;
          _hosts = _withSavedHost(saved);
        });
      }

      final desktop = DesktopSession(
        reconnectAllowed: current,
        onUserReconnect: () => HostSortController.instance.requested(
            localHostSortScope(profile!.record.profileId), [host.id],
        ),
        openSshTunnel: (target, cancellation) async {
          bool active() =>
              current() &&
              !cancellation.isCancelled &&
              !tab._closed &&
              !_storageRecoveryRequired;
          if (!active()) throw const SshConnectCancelledException();
          final ssh =
              widget.sshControllerFactory?.call(repository) ??
              LocalProfileSshController(repository: repository);
          Completer<void>? approvalStored;
          try {
            final tunnel = await ssh.openDesktopTunnel(
              host: target,
              cancellation: cancellation,
              askApproval: (request) async {
                if (!active()) return false;
                final stored = approvalStored = Completer<void>();
                return await _reviewLocalHostKey(
                      request,
                      isCurrent: active,
                      repository: repository,
                      session: tab,
                      stored: stored.future,
                    ) &&
                    active();
              },
              onApprovalStored: () => approvalStored?.complete(),
            );
            if (active()) return tunnel;
            await tunnel.close();
            throw const SshConnectCancelledException();
          } finally {
            final stored = approvalStored;
            if (stored != null && !stored.isCompleted) stored.complete();
          }
        },
        // "Restore connection" in the view resolves the Host saved now, for
        // the protocol this tab uses (null when it no longer offers it).
        latestHost: (id) => _hosts
            .where((h) => h.id == id)
            .firstOrNull
            ?.tryForProtocol(tab.host.protocol),
        saveRdpCertificate: (reviewed, pin) async {
          final saved = await RdpCertificatePersistence.saveLocal(
            repository: repository,
            reviewed: reviewed,
            pin: pin,
            isCurrent: current,
          );
          adoptSavedHost(saved);
          return saved;
        },
        saveOperatingSystem: (connected, system) async {
          final saved = await HostOperatingSystemPersistence.saveLocal(
            repository: repository,
            connectedHost: connected,
            observation: system,
            isCurrentConnection: current,
          );
          if (saved != null) adoptSavedHost(saved);
          return saved;
        },
        // In-session resolution/scaling changes persist on top of the current
        // Host revision; a changed scope or Host keeps them session-only.
        saveDisplaySettings: (updated) async {
          final saved = await DesktopDisplayPersistence.saveLocal(
            repository: repository,
            updated: updated,
            isCurrent: current,
          );
          adoptSavedHost(saved);
          return saved;
        },
      );
      desktop.saveDeviceSettings = (updated) async {
        final saved = await DesktopDisplayPersistence.saveLocal(
          repository: repository,
          updated: updated,
          isCurrent: current,
          devices: true,
        );
        adoptSavedHost(saved);
        return saved;
      };
      final previousDesktop = reuseSession?.desktop;
      if (reuseSession != null) {
        tab = reuseSession;
        tab.host = host;
        tab.attachDesktop(desktop);
      } else {
        tab = _LocalTerminalSession.desktop(host, desktop);
      }
      final attempt = tab.progress.begin(ConnectStage.connecting);
      desktop.addListener(() {
        if (tab._closed ||
            !identical(tab.desktop, desktop) ||
            !tab.progress.isCurrent(attempt)) {
          return;
        }
        switch (desktop.state) {
          case 'connected':
            if (current()) {
              tab.progress.succeed(attempt);
            } else {
              // First frame after the profile scope ended: never show it.
              unawaited(desktop.close());
              tab.progress.fail(attempt, currentL10n.theWorkspaceChanged);
            }
          case 'certificate':
            tab.progress.advance(attempt, ConnectStage.awaitingUser);
          case 'connecting':
            // Waiting for the user in an Android permission prompt.
            tab.progress.advance(
              attempt,
              desktop.awaitingPermission
                  ? ConnectStage.awaitingUser
                  : ConnectStage.connecting,
            );
          case 'disconnected':
            tab.progress.fail(
              attempt,
              desktop.error ?? currentL10n.theRemoteDesktopConnectionFailed,
            );
        }
      });
      if (previousDesktop != null) {
        // Closed now; released once the view has swapped sessions.
        unawaited(previousDesktop.close());
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => previousDesktop.dispose(),
        );
      }
      if (reuseSession == null) {
        _addDeviceSession(tab, select: select);
        onTabCreated?.call(tab);
      } else if (mounted) {
        setState(() {});
      }
      await desktop.connectLocal(host, userStarted: userStarted);
      return;
    }
    final repository = _repository;
    final profile = _activeProfile;
    // Like Telnet and remote desktops, an SSH attempt belongs to its tab and
    // not to the profile: it never holds the profile operation, so the home
    // page shows no loading state and stays usable while tabs connect. No new
    // attempt starts while a profile operation is running.
    if (repository == null ||
        profile == null ||
        _busy ||
        _storageRecoveryRequired) {
      return;
    }
    // The tab exists (and is selected) before credential lookup, host-key
    // review and authentication, so the user sees the real stage and can stop
    // or close it. A recovery reconnect of a once-connected tab keeps its own
    // overlay and is not tracked here.
    final session = reuseSession ?? _LocalTerminalSession.pending(host);
    final attempt = reuseSession == null || session.progress.isVisible
        ? session.progress.begin()
        : null;
    if (reuseSession == null) {
      _addDeviceSession(session, select: select);
      onTabCreated?.call(session);
    }
    final cancellation = SshConnectCancellation();
    final previousCancellation = session.sshCancellation;
    session.sshCancellation = cancellation;
    unawaited(previousCancellation?.cancel());
    bool attemptCurrent() =>
        mounted &&
        !_disposing &&
        !_storageRecoveryRequired &&
        identical(_activeProfile, profile) &&
        identical(_repository, repository) &&
        _sessions.contains(session) &&
        !session._closed &&
        !cancellation.isCancelled &&
        (attempt == null || session.progress.isCurrent(attempt)) &&
        shouldContinue?.call() != false;
    void advance(ConnectStage stage) {
      if (attempt != null) session.progress.advance(attempt, stage);
    }

    // A failure is shown in the tab it belongs to, never on the home page:
    // on the progress surface of a new tab or retry, or in the terminal of a
    // once-connected tab whose reconnect failed.
    void report(String message) {
      if (attempt != null) {
        session.progress.fail(attempt, message);
      } else {
        session.noteReconnectFailure(message);
      }
    }

    SshConnection? connection;
    // Completed when the host key this attempt had reviewed is stored; the
    // next review in the queue waits for it.
    Completer<void>? approvalStored;
    final interactiveFinished = Completer<void>();
    final interactiveCancelled = Future.any<void>([
      cancellation.whenCancelled,
      interactiveFinished.future,
    ]);
    // Sanitized lifecycle row: categories only, never credential material.
    SessionLogRecorder? log = _sessionLogs?.begin(
      host: host,
      viaJump: (session.temporaryJumpHostId ?? host.jumpHostId) != null,
    );
    try {
      final credential = await repository.resolveCredentialForHost(host);
      if (!attemptCurrent()) return;
      if (credential == null) {
        log?.markFailed(const SshCredentialException());
        report(currentL10n.connectProgressNoCredential);
        if (mounted) await _editHost(host);
        return;
      }
      advance(ConnectStage.connecting);
      final sshController =
          widget.sshControllerFactory?.call(repository) ??
          LocalProfileSshController(repository: repository);
      connection = await sshController.connect(
        host: host,
        credential: credential,
        cancellation: cancellation,
        temporaryJumpHostId: session.temporaryJumpHostId,
        onUserInfoRequest: (challengeHost, request) async {
          if (!attemptCurrent()) throw const SshKeyboardInteractiveCancelled();
          advance(ConnectStage.awaitingUser);
          final responses = await showSshUserInfo(
            context,
            challengeHost,
            request,
            interactiveCancelled,
          );
          if (!attemptCurrent() || responses == null) {
            throw const SshKeyboardInteractiveCancelled();
          }
          advance(ConnectStage.authenticating);
          return responses;
        },
        askApproval: (request) async {
          if (!attemptCurrent()) return false;
          advance(ConnectStage.awaitingUser);
          final stored = approvalStored = Completer<void>();
          final approved = await _reviewLocalHostKey(
            request,
            isCurrent: attemptCurrent,
            repository: repository,
            // Reviewed inside its own tab, also for a background reconnect.
            session: session,
            stored: stored.future,
          );
          if (approved) advance(ConnectStage.verifyingHost);
          final trusted = approved && attemptCurrent();
          if (!trusted && !stored.isCompleted) stored.complete();
          return trusted;
        },
        onApprovalStored: () {
          final stored = approvalStored;
          if (stored != null && !stored.isCompleted) stored.complete();
        },
      );
      if (!attemptCurrent()) return;
      log?.markConnected();
      final owned = connection;
      final recorder = log;
      connection = null; // attachSsh owns (and closes when stale) it now.
      log = null;
      await session.attachSsh(owned, recorder);
      if (!identical(session.connection, owned)) {
        recorder?.markClosed(SessionLogEndReason.user);
        return;
      }
      session.host = host;
      if (identical(session.sshCancellation, cancellation)) {
        session.sshCancellation = null;
      }
      if (attempt != null) session.progress.succeed(attempt);
      unawaited(
        _observeHostOperatingSystem(session, repository, _activeProfile),
      );
      onSessionOpened?.call(session);
    } on SshHostKeyVerificationException catch (error) {
      reuseSession?.recovery?.blockAutomatic();
      log?.markFailed(error);
      if (attemptCurrent()) {
        report(
          error.failure == SshHostKeyFailure.changed
              ? currentL10n.theSshHostKeyChangedOr
              : currentL10n.theSshHostKeyWasntApproved,
        );
      }
    } on SshAlgorithmMismatch catch (error) {
      log?.markFailed(error);
      if (attemptCurrent()) {
        report(currentL10n.sshAlgorithmNegotiationFailed(error.endpoint));
      }
    } on UnsupportedError catch (error) {
      log?.markFailed(error);
      if (attemptCurrent()) {
        report(
          error.message ?? currentL10n.thisLocalvaultSshRouteIsntSupported,
        );
      }
    } on Object catch (error) {
      log?.markFailed(error);
      if (attemptCurrent()) report(currentL10n.couldntConnectToTheLocalSsh);
    } finally {
      interactiveFinished.complete();
      if (approvalStored?.isCompleted == false) approvalStored!.complete();
      // Abandoned (scope changed / cancelled) before a tab took ownership.
      log?.markClosed(SessionLogEndReason.user);
      if (connection != null) await connection.close();
      if (identical(session.sshCancellation, cancellation)) {
        session.sshCancellation = null;
      }
      // An exit that neither connected nor reported keeps no loading state.
      if (attempt != null && session.progress.isCurrent(attempt)) {
        report(currentL10n.couldntConnectToTheLocalSsh);
      }
      if (mounted && !_disposing) setState(() {});
    }
  }

  Future<void> _observeHostOperatingSystem(
    _LocalTerminalSession session,
    LocalHostRepository repository,
    UnlockedLocalProfile? profile,
  ) async {
    bool current() =>
        mounted &&
        !_disposing &&
        identical(_activeProfile, profile) &&
        identical(_repository, repository) &&
        _sessions.contains(session) &&
        session.connected.value;
    final connection = session.connection;
    if (connection == null) return;
    try {
      final observation = await HostOperatingSystemProbe().detect(connection);
      final updated = await HostOperatingSystemPersistence.saveLocal(
        repository: repository,
        connectedHost: session.host,
        observation: observation.system,
        bannerFallback: observation.fromBanner,
        isCurrentConnection: current,
      );
      if (updated != null && current()) {
        setState(() => _hosts = _withSavedHost(updated));
      }
    } on Object {
      /* Optional metadata never interrupts the SSH workspace. */
    }
  }

  Future<void> _hostKeyReviews = Future<void>.value();
  int _hostKeyApprovalsStored = 0;

  /// SSH tabs connect independently, so several can reach an unknown host key
  /// at once. Their reviews are shown one at a time, each inside the pane of
  /// its own tab (never over the whole window, and the tab is not selected
  /// for it: it shows a yellow dot), and one whose attempt ended while it
  /// waited is never shown. The next
  /// review starts when a key trusted in this one is stored ([stored]):
  /// panes that connect to the same new Host ask about the same key, and the
  /// ones that waited then find it trusted instead of asking again. Storing
  /// takes a moment; when it is held up (it waits for handshakes in flight)
  /// the next review is shown anyway.
  Future<bool> _reviewLocalHostKey(
    LocalKnownHostApprovalRequest request, {
    required bool Function() isCurrent,
    required LocalHostRepository repository,
    _LocalTerminalSession? session,
    Future<void>? stored,
  }) async {
    final earlier = _hostKeyReviews;
    final done = Completer<void>();
    _hostKeyReviews = done.future;
    final storedBefore = _hostKeyApprovalsStored;
    var approved = false;
    try {
      await earlier;
      if (!isCurrent()) return false;
      if (_hostKeyApprovalsStored != storedBefore &&
          await _localHostKeyTrusted(repository, request)) {
        return approved = isCurrent();
      }
      if (!isCurrent()) return false;
      if (session != null && mounted && _visibleSessions.contains(session)) {
        final answer = session.progress.ask(request);
        setState(() {});
        try {
          return approved = await answer;
        } finally {
          if (mounted) setState(() {});
        }
      }
      // A tab shown in another window asks here instead.
      return approved = await _confirmLocalHostKey(request);
    } finally {
      if (approved && stored != null) {
        unawaited(
          stored
              .then((_) => _hostKeyApprovalsStored++)
              .timeout(const Duration(seconds: 2), onTimeout: () => 0)
              .whenComplete(done.complete),
        );
      } else {
        done.complete();
      }
    }
  }

  /// Whether exactly the key of [request] is trusted by now. The read waits
  /// behind an approval that is being stored; it does not wait for long.
  Future<bool> _localHostKeyTrusted(
    LocalHostRepository repository,
    LocalKnownHostApprovalRequest request,
  ) async {
    try {
      return await repository
              .knownHostTrustStatus(
                host: request.host,
                port: request.port,
                algorithm: request.algorithm,
                fingerprint: request.fingerprint,
              )
              .timeout(
                const Duration(seconds: 2),
                onTimeout: () => LocalKnownHostTrustStatus.unknown,
              ) ==
          LocalKnownHostTrustStatus.trusted;
    } on Object {
      return false;
    }
  }

  Future<bool> _confirmLocalHostKey(
    LocalKnownHostApprovalRequest request,
  ) async =>
      await showAppDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => _localHostKeyReview(
          context,
          request,
          (approved) => Navigator.pop(dialogContext, approved),
        ),
      ) ??
      false;

  /// The SSH host key review, shown in the pane of the tab that asks
  /// ([ConnectProgressView.questionBuilder]) or, for a tab in another window,
  /// as a dialog ([_confirmLocalHostKey]).
  Widget _localHostKeyReview(
    BuildContext context,
    LocalKnownHostApprovalRequest request,
    ValueChanged<bool> answer,
  ) {
    final l10n = context.l10n;
    final title = request.previouslyRevoked
        ? l10n.thisHostKeyWasRevokedBefore
        : l10n.firstConnectionUnknownSshHostKey;
    final message = [
      l10n.targetHostPortAlgorithmAlgorithmFingerprint(
        request.host,
        request.port,
        request.algorithm,
        request.fingerprint,
        request.previouslyRevoked
            ? l10n.thisKeyWasRevokedBeforeOnly
            : l10n.verifyThisFingerprintOverATrusted,
      ),
      if (request.legacyAlgorithms.isNotEmpty)
        l10n.sshLegacyAlgorithmsNegotiated(request.legacyAlgorithms.join(', ')),
    ].join('\n\n');
    if (isIosPhone(context)) {
      return IosHostKeyReview(
        title: title,
        message: message,
        rejectLabel: l10n.reject,
        approveLabel: l10n.verifyAndTrustThisKey,
        destructive: request.previouslyRevoked,
        rejectKey: const ValueKey('local_ssh_host_key_reject'),
        approveKey: const ValueKey('local_ssh_host_key_approve'),
        onAnswer: answer,
      );
    }
    return AlertDialog(
      title: Text(title),
      scrollable: true,
      content: SelectableText(message),
      actions: [
        TextButton(
          key: const ValueKey('local_ssh_host_key_reject'),
          onPressed: () => answer(false),
          child: Text(l10n.reject),
        ),
        FilledButton(
          key: const ValueKey('local_ssh_host_key_approve'),
          onPressed: () => answer(true),
          child: Text(l10n.verifyAndTrustThisKey),
        ),
      ],
    );
  }

  Future<void> _manageLocalKnownHosts() async {
    if (isIosPhone(context)) return _manageLocalKnownHostsIos();
    final repository = _repository;
    if (repository == null) return;
    final generation = _beginOperation();
    if (generation < 0) return;
    try {
      var records = await repository.listKnownHosts();
      var candidates = await repository.listImportedKnownHostCandidates();
      if (!_isCurrentOperation(generation)) return;
      if (!mounted) return;
      var dialogError = '';
      await showAppDialog<void>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            title: Text(context.l10n.localvaultHostKeyTrust),
            content: SizedBox(
              width: appDialogWidth(context, 560),
              height: 360,
              child: Column(
                children: [
                  if (dialogError.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(
                        dialogError,
                        style: TextStyle(color: context.palette.red),
                      ),
                    ),
                  Expanded(
                    child: records.isEmpty && candidates.isEmpty
                        ? Center(
                            child: Text(context.l10n.thisLocalvaultHasNoSshHost,
                            ),
                          )
                        : ListView.separated(
                            itemCount: candidates.length + records.length,
                            separatorBuilder: (_, _) =>
                                const Divider(height: 1),
                            itemBuilder: (context, index) {
                              if (index < candidates.length) {
                                final candidate = candidates[index];
                                final record = candidate.record;
                                return ListTile(
                                  key: ValueKey(
                                    'local-known-host-import-${record.id}',
                                  ),
                                  leading: const Icon(
                                    Icons.rate_review_outlined,
                                  ),
                                  title: Text(
                                    context.l10n.hostPortPendingReview(record.host, record.port,
                                    ),
                                  ),
                                  subtitle: SelectableText(
                                    context.l10n.algorithmFingerprintOriginallyApprovedInArchive(record.algorithm, record.fingerprint, record.approvedAt.toLocal(),
                                        ),
                                  ),
                                  trailing: TextButton(
                                    key: ValueKey(
                                      'local-known-host-review-${record.id}',
                                    ),
                                    onPressed: () async {
                                      final confirmed = await showAppDialog<bool>(
                                        context: context,
                                        builder: (confirmContext) => AlertDialog(
                                          title: Text(context.l10n.reviewSshHostKeysFromThe,
                                          ),
                                          content: SelectableText(
                                            context.l10n.onlyContinueAfterVerifyingTheFingerprint(record.host, record.port, record.algorithm, record.fingerprint,
                                                ),
                                          ),
                                          actions: [
                                            TextButton(
                                              onPressed: () => Navigator.pop(
                                                confirmContext,
                                                false,
                                              ),
                                              child: Text(context.l10n.cancel),
                                            ),
                                            FilledButton(
                                              key: ValueKey(
                                                'local-known-host-confirm-${record.id}',
                                              ),
                                              onPressed: () => Navigator.pop(
                                                confirmContext,
                                                true,
                                              ),
                                              child: Text(context.l10n.confirmTrustingThisKey,
                                              ),
                                            ),
                                          ],
                                        ),
                                      );
                                      if (confirmed != true) return;
                                      try {
                                        await repository
                                            .approveImportedKnownHost(
                                              candidateId: record.id,
                                              explicitlyConfirmed: true,
                                            );
                                        final updatedRecords = await repository
                                            .listKnownHosts();
                                        final updatedCandidates = await repository
                                            .listImportedKnownHostCandidates();
                                        if (dialogContext.mounted) {
                                          setDialogState(() {
                                            records = updatedRecords;
                                            candidates = updatedCandidates;
                                            dialogError = '';
                                          });
                                        }
                                      } on Object {
                                        if (dialogContext.mounted) {
                                          setDialogState(() {
                                            dialogError = context.l10n.trustReviewFailedTheExistingSsh;
                                          });
                                        }
                                      }
                                    },
                                    child: Text(context.l10n.reviewAndTrust),
                                  ),
                                );
                              }
                              final record = records[index - candidates.length];
                              final trusted =
                                  record.state == KnownHostState.trusted;
                              return ListTile(
                                title: Text(record.endpoint),
                                subtitle: SelectableText(
                                  '${record.algorithm}\n${record.fingerprint}\n${trusted ? context.l10n.trusted : context.l10n.revoked}',
                                ),
                                trailing: trusted
                                    ? IconButton(
                                        tooltip: context.l10n.revokeTrustForThisKey,
                                        icon: const Icon(
                                          Icons.remove_circle_outline,
                                        ),
                                        onPressed: () async {
                                          final confirmed =
                                              await showAppDialog<bool>(
                                                context: context,
                                                builder: (confirmContext) =>
                                                    AlertDialog(
                                                      title: Text(
                                                        context.l10n.revokeSshHostKeyTrust,
                                                      ),
                                                      content: Text(
                                                        context.l10n.afterRevokingThisKeyForHost(record.host, record.port,
                                                        ),
                                                      ),
                                                      actions: [
                                                        TextButton(
                                                          onPressed: () =>
                                                              Navigator.pop(
                                                                confirmContext,
                                                                false,
                                                              ),
                                                          child: Text(
                                                            context.l10n.cancel,
                                                          ),
                                                        ),
                                                        FilledButton(
                                                          onPressed: () =>
                                                              Navigator.pop(
                                                                confirmContext,
                                                                true,
                                                              ),
                                                          child: Text(
                                                            context.l10n.revokeTrust,
                                                          ),
                                                        ),
                                                      ],
                                                    ),
                                              );
                                          if (confirmed != true) return;
                                          try {
                                            await repository.revokeKnownHost(
                                              recordId: record.id,
                                            );
                                            widget.icloudSync
                                                ?.notifyLocalMutation();
                                            final updated = await repository
                                                .listKnownHosts();
                                            if (dialogContext.mounted) {
                                              setDialogState(() {
                                                records = updated;
                                                dialogError = '';
                                              });
                                            }
                                          } on Object {
                                            if (dialogContext.mounted) {
                                              setDialogState(() {
                                                dialogError =
                                                    context.l10n.revokingFailedTheTrustStateIs;
                                              });
                                            }
                                          }
                                        },
                                      )
                                    : const Icon(Icons.block_outlined),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: Text(context.l10n.done),
              ),
            ],
          ),
        ),
      );
    } on Object {
      if (_isCurrentOperation(generation)) {
        setState(() => _pageError = context.l10n.couldntReadLocalSshHostKey);
      }
    } finally {
      _finishOperation(generation);
    }
  }

  Future<HostRecord?> _showHostEditor({
    HostRecord? existing,
    HostRecord? initialDraft,
    String? submitLabel,
    HostProtocol initialProtocol = HostProtocol.ssh,
    required List<LocalGroupRecord> groups,
  }) async {
    CredentialRecord? credential;
    if (existing != null) {
      try {
        credential = await _repository?.resolveCredentialForHost(existing);
      } on Object {
        if (mounted) _showError(context.l10n.couldntReadThisHostsSignIn);
        return null;
      }
    }
    if (!mounted) return null;
    return showHostEditorPanel(
      context,
      keyPrefix: 'local_host',
      initialProtocol: initialProtocol,
      existing: existing,
      initialDraft: initialDraft,
      submitLabel: submitLabel,
      groups: groups.map((entry) => entry.group).toList(),
      hosts: _hosts,
      initialCredential: credential,
      keychain: [
        for (final item in _credentials)
          HostKeychainChoice(
            id: item.id,
            label: '${item.name} (${item.username})',
          ),
      ],
    );
  }

  void _onSessionChanged() {
    for (final session in _sessions) {
      session.recovery?.update(
        connected: session.connected.value,
        connecting:
            session.telnetState == 'connecting' ||
            session.desktop?.state == 'connecting' ||
            session.desktop?.state == 'certificate',
        disconnectReason: session.connected.value
            ? null
            : session.lastDisconnectReason,
      );
    }
    _files.retainConnections({
      for (final session in _sessions)
        if (session.connected.value && session.connection != null)
          session.id: session.connection!,
    });
    if (!_disposing) {
      final liveIds = {
        ..._visibleSessions.map((session) => session.id),
        ..._files.entries.map((entry) => entry.id),
      };
      for (final id in {
        ..._layout.sessionIds,
        ..._layout.groupedSessionIds.expand((ids) => ids),
      }.toList()) {
        if (!liveIds.contains(id)) _layout.remove(id);
      }
      if (_selectedTabId != 'hosts' && !liveIds.contains(_selectedTabId)) {
        _selectedTabId = _layout.selectedId ?? liveIds.lastOrNull ?? 'hosts';
        if (_selectedTabId != 'hosts') _layout.activate(_selectedTabId);
      }
      _retainDialogFrames();
    }
    if (mounted && !_disposing) setState(() {});
  }

  Future<void> _closeLocalConnections() async {
    await TrackedFilesWindows.instance.releaseOwner(_windowOwner);
    await _files.closeAll();
    await ApplicationWindows.instance.closeOwner(_windowOwner);
    final closing = List<_LocalTerminalSession>.of(_sessions);
    _sessions.clear();
    _detached.clear();
    _selectedTabId = 'hosts';
    // During dispose the layout is already disposed; touching it would throw
    // and skip closing the sessions below (leaking PTYs/SSH connections).
    if (!_disposing) _layout.restore(null);
    for (final session in closing) {
      session.connected.removeListener(_onSessionChanged);
      if (!_disposing) _layout.remove(session.id);
    }
    if (!_disposing) _retainDialogFrames();
    await Future.wait(closing.map((session) => session.close()));
  }

  Future<void> _closeTerminalSession(String id) async {
    if (_files.find(id) != null) {
      await _files.close(id);
      return;
    }
    await _files.closeSource(id);
    final session = _sessions.where((entry) => entry.id == id).firstOrNull;
    if (session == null) return;
    if (session.desktop != null) {
      // Main and per-monitor renderers end before the RDP/VNC session.
      await DesktopTabWindows.closeAll(
        windows: ApplicationWindows.instance,
        owner: _windowOwner,
        tabId: id,
      );
    } else {
      await ApplicationWindows.instance.closeSession(_windowOwner, id);
    }
    session.connected.removeListener(_onSessionChanged);
    if (mounted && !_disposing) {
      setState(() {
        _sessions.remove(session);
        _detached.remove(id);
        _layout.remove(id);
        if (_selectedTabId == id) {
          _selectedTabId =
              _layout.selectedId ?? _visibleSessions.lastOrNull?.id ?? 'hosts';
          if (_selectedTabId != 'hosts') _layout.activate(_selectedTabId);
        }
      });
      _retainDialogFrames();
    } else {
      _sessions.remove(session);
      _detached.remove(id);
    }
    await session.close();
  }

  Future<void> _disconnectTerminalSession(String id) async {
    final session = _sessions.where((s) => s.id == id).firstOrNull;
    if (session == null) return;
    if (session.console != null) return _closeTerminalTab(id);
    if (session.desktop != null) return;
    await session.disconnect();
    if (mounted && !_disposing) _onSessionChanged();
  }

  void _closeTerminalTab(String id) {
    unawaited(_closeTerminalSession(id).catchError((Object _) {}));
  }

  void _unsplitTerminalTab(String id) {
    if (!_layout.unsplit(id)) return;
    final survivor = _layout.selectedId;
    if (survivor != null) _selectTerminalTab(survivor);
    if (mounted) setState(() {});
  }

  void _selectTerminalTab(String id) {
    if (!mounted || _disposing) return;
    setState(() {
      _selectedTabId = id;
      if (id == 'hosts') {
        _workspace = _LocalWorkspace.hosts;
      } else if (_visibleSessions.any((s) => s.id == id) ||
          _files.find(id) != null) {
        _layout.activate(id);
      }
    });
  }

  void _reorderTerminalTabs(String id, String? beforeId) {
    setState(() => _tabOrder.move(id, beforeId));
  }

  /// A new connection started from an open tab (Duplicate tab, a split into
  /// a new session) uses the Host as it is saved now, like Retry and
  /// Reconnect do; the tab itself keeps the record it connected with.
  HostRecord _savedLocalHost(HostRecord host) => _savedView(host) ?? host;

  /// The saved Host behind [host] (a tab's record, often a protocol view) as
  /// it is saved now, for the protocol [host] connects with. Null when the
  /// Host is no longer saved or no longer offers that protocol: a tab then
  /// behaves as if its Host had been deleted.
  HostRecord? _savedView(HostRecord host) => _hosts
      .where((candidate) => candidate.id == host.id)
      .firstOrNull
      ?.tryForProtocol(host.protocol);

  /// The SSH views of the saved Hosts that offer SSH, whatever their default
  /// protocol: files, port forwards, Jump Hosts and Group splits use these.
  List<HostRecord> get _sshHosts => [
    for (final host in _hosts)
      if (host.supports(HostProtocol.ssh)) host.forProtocol(HostProtocol.ssh),
  ];

  /// Puts [saved] (a record or a protocol view the repository returned) into
  /// the Host list in its stored, canonical form.
  List<HostRecord> _withSavedHost(HostRecord saved) => [
    for (final host in _hosts)
      if (host.id == saved.id) saved.canonical else host,
  ];

  /// Duplicate tab. Unless the user chose to switch to the copy (Settings ›
  /// Workspace › Tabs), the copy is only added to the tab bar: the selected
  /// tab, or Home, stays in front.
  Future<void> _duplicateWorkspaceTab(String id) async {
    final switchToCopy = TabDuplicateController.instance.switchToCopy;
    final file = _files.find(id);
    if (file != null) {
      if (file.controller.isClosed) return;
      final copy = _files.open(
        sourceSessionId: file.sourceSessionId,
        host: file.host,
        connection: file.controller.connection,
        protocol: file.controller.protocol,
        initialPath: file.controller.path,
        reuseExisting: false,
      );
      if (switchToCopy) _selectTerminalTab(copy.id);
      return;
    }
    final source = _visibleSessions.where((s) => s.id == id).firstOrNull;
    if (source == null || _busy) return;
    if (source.isMoved) {
      // The session is another window's: a copy is a new connection to its
      // Host from here, where this profile has that Host.
      final host = _movedTabHost(source);
      if (host != null) await _connectLocalHost(host, select: switchToCopy);
    } else if (source.console != null) {
      await _duplicateConsole(source, select: switchToCopy);
    } else {
      await _connectLocalHost(_savedLocalHost(source.host), select: switchToCopy,
      );
    }
  }

  /// [newSession]: the pane handle's direction choices always open a fresh
  /// connection (or Console copy) beside [id] instead of pairing it with an
  /// already-open tab; those are offered separately as explicit partners.
  Future<void> _splitTerminalTab(
    String id,
    Axis axis, {
    bool newSession = false,
  }) async {
    final file = _files.find(id);
    final otherFile = _files.entries
        .where((entry) => entry.id != id)
        .firstOrNull;
    if (file != null || (!newSession && otherFile != null)) {
      final target =
          _layout.sessionIds.where((value) => value != id).firstOrNull ??
          otherFile?.id ??
          file?.sourceSessionId;
      final liveIds = {
        ..._visibleSessions.map((session) => session.id),
        ..._files.entries.map((entry) => entry.id),
      };
      if (target == null || !liveIds.contains(id) || !liveIds.contains(target))
        return;
      _layout.activate(target);
      _layout.split(
        id,
        target,
        axis == Axis.horizontal
            ? SessionSplitEdge.right
            : SessionSplitEdge.bottom,
      );
      _selectTerminalTab(id);
      return;
    }
    final source = _visibleSessions.where((s) => s.id == id).firstOrNull;
    if (source == null || _busy) return;
    final target = newSession
        ? null
        : _visibleSessions
                  .where((s) => s.id != id && s.id == _selectedTabId)
                  .firstOrNull ??
              _visibleSessions.where((s) => s.id != id).firstOrNull;
    var other = target;
    // A moved tab's session is another window's: its new pane is a new
    // connection to its Host from here, where this profile has that Host.
    final movedHost = source.isMoved ? _movedTabHost(source) : null;
    if (other == null && source.isMoved && movedHost == null) return;
    if (other == null && source.console != null && !source.isMoved) {
      // A lone Console splits into a new independent PTY/serial session.
      final copyId = await _duplicateConsole(source);
      other = _visibleSessions.where((s) => s.id == copyId).firstOrNull;
    } else if (other == null) {
      final before = _sessions.map((s) => s.id).toSet();
      _LocalTerminalSession? created;
      // The new tab exists before its connection settles: split now so the
      // pane shows the real progress (stop/retry/close stay in that pane).
      final opening = _connectLocalHost(
        movedHost ?? _savedLocalHost(source.host),
        onTabCreated: (session) => created = session,
      );
      if (created == null) {
        await opening;
      } else {
        unawaited(opening.catchError((Object _) {}));
      }
      other = _visibleSessions.where((s) => !before.contains(s.id)).firstOrNull;
    }
    if (!mounted ||
        _disposing ||
        other == null ||
        !_visibleSessions.contains(source)) {
      return;
    }
    setState(() {
      _layout.activate(other!.id);
      _layout.split(
        id,
        other.id,
        axis == Axis.horizontal
            ? SessionSplitEdge.right
            : SessionSplitEdge.bottom,
      );
      _selectedTabId = id;
    });
  }

  Future<void> _openSessionFilesById(
    String id, {
    SshTransferProtocol protocol = SshTransferProtocol.sftp,
  }) async {
    final session = _sessions.where((s) => s.id == id).firstOrNull;
    if (session?.moved case final moved?) {
      moved.openFiles(protocol);
      return;
    }
    if (session != null) await _openSessionFiles(session, protocol: protocol);
  }

  /// Files go over SSH: any Host that offers SSH, whatever its default
  /// protocol, opens them through its SSH view.
  Future<void> _openHostFiles(
    HostRecord host, {
    SshTransferProtocol protocol = SshTransferProtocol.sftp,
  }) async {
    final ssh = host.tryForProtocol(HostProtocol.ssh);
    if (_busy || kIsWeb || _disposing || ssh == null) return;
    host = ssh;
    final repository = _repository;
    final session = await resolveHostFileSession<_LocalTerminalSession>(
      hostId: host.id,
      sessions: () => _sessions,
      sessionId: (s) => s.id,
      sessionHostId: (s) => s.host.id,
      isConnected: (s) => s.connected.value && s.connection != null,
      connect: () => _connectLocalHost(host),
    );
    if (!mounted || _disposing || !identical(repository, _repository) || session == null) return;
    await _openSessionFiles(session, protocol: protocol);
  }

  /// Home "Files": asks SFTP or SCP for [host], then opens its files.
  Future<void> _chooseHostFiles(HostRecord host) async {
    final ssh = host.tryForProtocol(HostProtocol.ssh);
    if (_busy || kIsWeb || _disposing || ssh == null) return;
    host = ssh;
    final repository = _repository;
    final protocol = await chooseFileEngine(context, host);
    if (protocol == null ||
        !mounted ||
        _disposing ||
        !identical(repository, _repository)) {
      return;
    }
    await _openHostFilesReporting(host, protocol);
  }

  /// [_openHostFiles] for Home "Files", which reports what failed.
  Future<void> _openHostFilesReporting(
    HostRecord host,
    SshTransferProtocol protocol,
  ) async {
    try {
      await _openHostFiles(host, protocol: protocol);
    } catch (error) {
      _showMessage(fileWorkspaceErrorText(error));
    }
  }

  Future<void> _openSessionFiles(
    _LocalTerminalSession session, {
    SshTransferProtocol protocol = SshTransferProtocol.sftp,
    String initialPath = '/',
    bool reuseExisting = true,
  }) async {
    if (!mounted ||
        _disposing ||
        !_sessions.contains(session) ||
        !session.connected.value ||
        session.connection == null) {
      return;
    }
    final entry = _files.open(
      sourceSessionId: session.id,
      host: session.host,
      connection: session.connection!,
      protocol: protocol,
      initialPath: initialPath,
      reuseExisting: reuseExisting,
    );
    _selectTerminalTab(entry.id);
  }

  void _scheduleFilesLaunch() {
    final request = widget.filesLaunch;
    if (request == null ||
        _filesLaunchConsumed ||
        _filesLaunchScheduled ||
        _busy ||
        _catalogLoading ||
        _activeProfile == null) {
      return;
    }
    if (!request.matchesScope(
      FilesWindowWorkspace.local,
      _activeProfile!.record.profileId,
    )) {
      return;
    }
    _filesLaunchScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      _filesLaunchScheduled = false;
      if (!mounted || _disposing || _busy || _filesLaunchConsumed) return;
      final profile = _activeProfile;
      if (profile == null ||
          !request.matchesScope(
            FilesWindowWorkspace.local,
            profile.record.profileId,
          )) {
        return;
      }
      _filesLaunchConsumed = true;
      // Files are the SSH endpoint's, whatever the Host opens by default.
      final host = request.sshHostIn(_hosts);
      if (host == null) {
        setState(() => _pageError = context.l10n.theHostRequestedByTheFile);
        return;
      }
      final session = await resolveHostFileSession<_LocalTerminalSession>(
        hostId: host.id,
        sessions: () => _sessions,
        sessionId: (s) => s.id,
        sessionHostId: (s) => s.host.id,
        isConnected: (s) => s.connected.value && s.connection != null,
        connect: () => _connectLocalHost(host),
      );
      if (!mounted || _disposing || _activeProfile != profile) return;
      if (session == null) {
        setState(() {
          _selectedTabId = 'hosts';
          _pageError = context.l10n.couldntOpenTheRequestedFileWindow;
        });
        return;
      }
      await _openSessionFiles(
        session,
        protocol: request.protocol == FilesWindowProtocol.scp
            ? SshTransferProtocol.scp
            : SshTransferProtocol.sftp,
        initialPath: request.initialPath,
      );
      if (mounted && !_disposing) confirmTrackedFileTabReady();
    });
  }

  bool _movedTabScheduled = false;

  /// Takes in the tab this window was started for, once a profile is open
  /// to show it in.
  void _scheduleMovedTab() {
    final moved = widget.movedTab;
    if (moved == null ||
        moved.taken ||
        _movedTabScheduled ||
        _busy ||
        _catalogLoading ||
        _activeProfile == null) {
      return;
    }
    _movedTabScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _movedTabScheduled = false;
      if (!mounted ||
          _disposing ||
          _busy ||
          _activeProfile == null ||
          moved.taken) {
        return;
      }
      unawaited(_showMovedTab(moved));
    });
  }

  Future<String?> _showMovedTab(MovedTab moved) async {
    final profile = _activeProfile;
    bool current() => mounted && !_disposing && _activeProfile == profile;
    final _LocalTerminalSession session;
    final Future<void> ended;
    final VoidCallback shown;
    if (moved.isDesktop) {
      final desktop = await moved.takeDesktop();
      if (desktop == null) return null;
      if (!current()) {
        // Not shown here after all: the window it came from keeps it.
        unawaited(desktop.close());
        return null;
      }
      session = _LocalTerminalSession.desktop(
        _desktopViewOf(
              _hosts.where((host) => host.id == desktop.hostId).firstOrNull,
              desktop.hostProtocol,
            ) ??
            HostRecord(
              id: const Uuid().v4(),
              name: desktop.title,
              address: 'localhost',
              protocol: HostProtocol.rdp,
            ),
        desktop,
      )..movedHostId = desktop.hostId;
      ended = desktop.done;
      shown = desktop.confirmReady;
    } else {
      final client = await moved.takeTerminal();
      if (client == null) return null;
      if (!current()) {
        unawaited(client.close());
        return null;
      }
      session = _LocalTerminalSession.console(
        MovedTerminalConsole(client),
        title: client.title,
      )
        ..moved = client
        ..movedHostId = client.hostId;
      // What the session printed so far, then everything it prints.
      client.attach(session.terminal);
      ended = client.done;
      shown = client.confirmReady;
    }
    _addDeviceSession(session);
    // Once the tab is on screen the window it came from hides its own.
    WidgetsBinding.instance.addPostFrameCallback((_) => shown());
    WidgetsBinding.instance.scheduleFrame();
    unawaited(
      ended.then((_) async {
        // The session ended in its own window, or that window took the tab
        // back: it leaves this tab bar. (Closed here, it is already gone.)
        final merged = session.tabMerge?.merged == true;
        if (_sessions.contains(session))
          await _closeTerminalSession(session.id);
        if (merged &&
            current() &&
            _visibleSessions.isEmpty &&
            _files.entries.isEmpty) {
          await ApplicationWindows.instance.requestParentClose();
        }
      }),
    );
    return session.id;
  }

  Future<String?> _receiveTransferredFiles(FilesWindowLaunch launch, bool Function() current) async {
    final profile = _activeProfile;
    if (!current() || profile == null || _busy || !launch.matchesScope(
      FilesWindowWorkspace.local, profile.record.profileId,
    )) return null;
    final host = launch.sshHostIn(_hosts);
    if (host == null) return null;
    final session = await resolveHostFileSession<_LocalTerminalSession>(
      hostId: host.id,
      sessions: () => _sessions,
      sessionId: (session) => session.id,
      sessionHostId: (session) => session.host.id,
      isConnected: (session) => session.connected.value && session.connection != null,
      connect: () => _connectLocalHost(host),
    );
    if (!mounted || !current() || _activeProfile != profile || session == null) return null;
    await _openSessionFiles(session,
      protocol: launch.protocol == FilesWindowProtocol.scp ? SshTransferProtocol.scp : SshTransferProtocol.sftp,
      initialPath: launch.initialPath,
      reuseExisting: false,
    );
    return _files.find(_selectedTabId)?.id;
  }

  /// The saved Host a moved tab belongs to, when this profile has it, as the
  /// view of the kind of protocol the tab shows: a remote desktop for a
  /// desktop tab, SSH (else Telnet) for a terminal tab.
  HostRecord? _movedTabHost(_LocalTerminalSession session) {
    final id = session.movedHostId;
    final saved = id == null
        ? null
        : _hosts.where((host) => host.id == id).firstOrNull;
    if (saved == null) return null;
    final desktop = session.desktop;
    if (desktop != null) {
      return _desktopViewOf(
            saved,
            desktop is MirroredDesktopSession
                ? desktop.hostProtocol
                : desktop.protocol,
          ) ??
          saved;
    }
    return saved.tryForProtocol(HostProtocol.ssh) ??
        saved.tryForProtocol(HostProtocol.telnet) ??
        saved;
  }

  /// [host] as the remote desktop view for [protocol] when it offers it,
  /// else (the protocol is not known) as its first remote desktop protocol,
  /// default first.
  HostRecord? _desktopViewOf(HostRecord? host, HostProtocol? protocol) {
    if (host == null) return null;
    final known = host.tryForProtocol(protocol);
    if (known != null && !known.protocol.isTerminal) return known;
    for (final candidate in host.protocols) {
      if (!candidate.isTerminal) return host.forProtocol(candidate);
    }
    return host;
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

  Future<bool> _detachFilesTab(
    FileWorkspaceTab entry, {
    SavedWindowPlacement? initialPlacement,
    WindowTabReceiver? receiver,
  }) async {
    final profile = _activeProfile;
    if (profile == null || !supportsFilesWindows) return false;
    try {
      await _files.moveToWindow(
        receiver: receiver,
        entry,
        launch: FilesWindowLaunch(
          workspace: FilesWindowWorkspace.local,
          scopeId: profile.record.profileId,
          hostId: entry.host.id,
          protocol: entry.controller.protocol == SshTransferProtocol.scp
              ? FilesWindowProtocol.scp
              : FilesWindowProtocol.sftp,
          initialPath: entry.controller.path,
        ),
        owner: _windowOwner,
        placement: initialPlacement,
        isCurrent: () => mounted && !_disposing && _activeProfile == profile,
      );
      return true;
    } on Object {
      if (mounted) _showError(context.l10n.theFileWindowDidntOpenTry);
      return false;
    }
  }

  Future<void> _detachTerminalTab(String id, {Offset? dropPosition}) async {
    if (TabThrow.leaving.value.contains(id)) return;
    final file = _files.find(id);
    final session = file != null
        ? null
        : _visibleSessions.where((s) => s.id == id).firstOrNull;
    if (file == null) {
      // A tab that was itself moved here stays in this window.
      if (session == null || session.isMoved) return;
      if (session.desktop == null &&
          (!session.connected.value ||
              (session.connection == null &&
                  session.telnet == null &&
                  session.console == null))) {
        return;
      }
      if (session.desktop != null && session.desktop!.state != 'connected') {
        return;
      }
    }
    // The other window is a whole Atermius window and takes a moment to
    // start: meanwhile the tab is thrown out of this one.
    final thrown = _throwTab(
      id,
      file?.title ?? session!.host.name,
      dropPosition,
    );
    var moved = false;
    try {
      moved = await _moveTabToWindow(id, file, session, dropPosition);
    } finally {
      thrown.finish(moved: moved);
    }
  }

  /// Whether the tab is now shown by another window.
  Future<bool> _moveTabToWindow(
    String id,
    FileWorkspaceTab? file,
    _LocalTerminalSession? session,
    Offset? dropPosition,
  ) async {
    final screenPoint = dropPosition == null
        ? null
        : await WindowGeometry.instance.screenPositionForTabDrop(dropPosition);
    final receiver = screenPoint == null
        ? null
        : await WindowTabTransfer.instance.destination(
            _windowOwner,
            screenPoint,
          );
    final placement = dropPosition == null || receiver != null
        ? null
        : await WindowGeometry.instance.placementForTabDrop(dropPosition);
    if (!mounted || _disposing) return false;
    if (file != null) {
      final opened = await _detachFilesTab(file, initialPlacement: placement, receiver: receiver);
      _finishWindowMerge(opened && receiver != null);
      return opened;
    }
    if (session == null || !_visibleSessions.contains(session)) return false;
    if (session.desktop != null) {
      final opened = await _detachDesktopTab(
        session,
        initialPlacement: placement,
        receiver: receiver,
      );
      _finishWindowMerge(opened && receiver != null);
      return opened;
    }
    final opened = await ApplicationWindows.instance.detach(
      receiver: receiver,
      owner: _windowOwner,
      sessionId: id,
      terminal: session.terminal,
      title: session.host.name,
      initialPlacement: placement,
      workspace: movedTabLocalWorkspace,
      hostId: session.console == null ? session.host.id : null,
      onDetached: () {
        if (!mounted || _disposing || !_sessions.contains(session)) return;
        setState(() {
          _detached.add(id);
          _layout.remove(id);
          if (_selectedTabId == id) {
            _selectedTabId =
                _layout.selectedId ??
                _visibleSessions.lastOrNull?.id ??
                'hosts';
            if (_selectedTabId != 'hosts') _layout.activate(_selectedTabId);
          }
        });
      },
      onUserClosed: () => _closeTerminalSession(id),
      onRestored: () {
        if (!mounted || _disposing || !_sessions.contains(session)) return;
        _detached.remove(id);
        _selectTerminalTab(id);
      },
      onOpenFiles: session.connection == null
          ? null
          : (protocol) => unawaited(_openSessionFiles(session, protocol: protocol)),
    );
    if (!opened && mounted && !_disposing) {
      _showError(context.l10n.theNewWindowDidntOpenThe);
    }
    _finishWindowMerge(opened && receiver != null);
    return opened;
  }

  void _finishWindowMerge(bool moved) {
    if (moved &&
        mounted &&
        !_disposing &&
        _visibleSessions.isEmpty &&
        _files.entries.isEmpty) {
      unawaited(ApplicationWindows.instance.requestParentClose());
    }
  }

  Future<bool> _detachDesktopTab(
    _LocalTerminalSession session, {
    SavedWindowPlacement? initialPlacement,
    WindowTabReceiver? receiver,
  }) async {
    final id = session.id;
    if (session.isMoved) return false;
    final opened = await DesktopTabWindows.detach(
      receiver: receiver,
      windows: ApplicationWindows.instance,
      owner: _windowOwner,
      tabId: id,
      session: session.desktop!,
      title: session.host.name,
      initialPlacement: initialPlacement,
      workspace: movedTabLocalWorkspace,
      hostId: session.host.id,
      onDetached: () {
        if (!mounted || _disposing || !_sessions.contains(session)) return;
        setState(() {
          _detached.add(id);
          _layout.remove(id);
          if (_selectedTabId == id) {
            _selectedTabId =
                _layout.selectedId ??
                _visibleSessions.lastOrNull?.id ??
                'hosts';
            if (_selectedTabId != 'hosts') _layout.activate(_selectedTabId);
          }
        });
      },
      onUserClosed: () => _closeTerminalSession(id),
      onRestored: () {
        if (!mounted || _disposing || !_sessions.contains(session)) return;
        _detached.remove(id);
        _selectTerminalTab(id);
      },
    );
    if (!opened && mounted && !_disposing) {
      _showError(context.l10n.theNewWindowDidntOpenThe2);
    }
    return opened;
  }

  Future<void> _openDesktopMonitorWindows(_LocalTerminalSession session) async {
    final expected = session.desktop?.rdpConfig?.monitors.length ?? 0;
    final opened = await DesktopTabWindows.openMonitors(
      windows: ApplicationWindows.instance,
      owner: _windowOwner,
      tabId: session.id,
      session: session.desktop!,
      title: session.host.name,
    );
    if (opened < expected && mounted && !_disposing) {
      _showMessage(context.l10n.valuevaluePlural11MonitorWindow(expected - opened),
      );
    }
  }

  /// Copies the sign-in details of the Host behind tab [id] as JSON: what
  /// the session signs in with (the Host's own login, its credential or its
  /// Group's default) and the same for each SSH Jump Host on the way.
  Future<void> _copySessionLogin(String id) async {
    final session = _sessions.where((s) => s.id == id).firstOrNull;
    final repository = _repository;
    if (session == null || session.console != null || repository == null) {
      return;
    }
    final result = await copyHostLoginJson(
      l10n: context.l10n,
      // The current record for the protocol this tab uses: its login is the
      // one a reconnect would use.
      host: _savedLocalHost(session.host),
      credentialFor: repository.resolveCredentialForHost,
      hostById: repository.getHost,
      temporaryJumpHostId: session.temporaryJumpHostId,
    );
    if (mounted) _showMessage(result.message);
  }

  void _terminalProperties(String id) {
    final session = _sessions.where((s) => s.id == id).firstOrNull;
    if (session != null) {
      unawaited(
        showHostProperties(
          context,
          session.host,
          state: session.connected.value ? context.l10n.connected : context.l10n.connectionClosed,
          onEdit: _localSessionEditAction(session),
        ),
      );
    }
  }

  void _closeOtherTabs(String id) {
    for (final entry in _files.entries) {
      if (entry.id != id) _closeTerminalTab(entry.id);
    }
    for (final session in List<_LocalTerminalSession>.of(_visibleSessions)) {
      if (session.id != id && session.id != _files.find(id)?.sourceSessionId) {
        _closeTerminalTab(session.id);
      }
    }
  }

  Future<void> _newWindow() async {
    try {
      await openNewWindow();
    } on Object {
      if (mounted) _showError(context.l10n.couldntOpenANewWindowTry);
    }
  }

  Future<bool> _reloadHosts(int generation) async {
    final repository = _repository;
    if (repository == null) return false;
    try {
      final hosts = await repository.listHosts();
      if (!_isCurrentOperation(generation)) return false;
      setState(() {
        _hosts = hosts;
        _hostListError = null;
      });
      _portForwardChanges.fire();
      widget.icloudSync?.notifyLocalMutation();
      return true;
    } on Object {
      if (!_isCurrentOperation(generation)) return false;
      setState(() {
        _hostListError = context.l10n.couldntRefreshTheHostListThe;
      });
      return false;
    }
  }

  Future<void> _retryHostList() async {
    final generation = _beginOperation();
    if (generation < 0) return;
    try {
      await _reloadHosts(generation);
    } finally {
      _finishOperation(generation);
    }
  }

  Future<bool> _reloadCredentials(int generation) async {
    final repository = _repository;
    if (repository == null) return false;
    try {
      final credentials = await repository.listCredentialSummaries();
      if (!_isCurrentOperation(generation)) return false;
      setState(() {
        _credentials = credentials;
        _credentialListError = null;
      });
      widget.icloudSync?.notifyLocalMutation();
      return true;
    } on Object {
      if (!_isCurrentOperation(generation)) return false;
      setState(() {
        _credentials = const [];
        _credentialListError = context.l10n.couldntRefreshTheLocalCredentialList;
      });
      return false;
    }
  }

  Future<void> _retryCredentialList() async {
    final generation = _beginOperation();
    if (generation < 0) return;
    try {
      await _reloadCredentials(generation);
    } finally {
      _finishOperation(generation);
    }
  }

  Future<bool> _reloadGroups(int generation) async {
    final repository = _repository;
    if (repository == null) return false;
    try {
      final groups = await repository.listGroups();
      if (!_isCurrentOperation(generation)) return false;
      setState(() {
        _groups = groups;
        _groupListError = null;
      });
      widget.icloudSync?.notifyLocalMutation();
      return true;
    } on Object {
      if (!_isCurrentOperation(generation)) return false;
      setState(() {
        _groups = const [];
        _groupListError = context.l10n.couldntRefreshTheLocalGroupList;
      });
      return false;
    }
  }

  Future<void> _retryGroupList() async {
    final generation = _beginOperation();
    if (generation < 0) return;
    try {
      await _reloadGroups(generation);
    } finally {
      _finishOperation(generation);
    }
  }

  List<_LocalSnippetSummary> _snippetSummaries(
    List<LocalSnippetRecord> records,
  ) => records
      .map(
        (record) => _LocalSnippetSummary(
          id: record.id,
          title: record.title,
          shell: record.snippet.shell,
          executionMode: record.snippet.executionMode,
          tags: List.unmodifiable(record.snippet.tags),
          revisionId: record.revisionId,
        ),
      )
      .toList(growable: false);

  Future<bool> _reloadSnippets(int generation) async {
    final repository = _repository;
    if (repository == null) return false;
    try {
      final snippets = await repository.listSnippets();
      if (!_isCurrentOperation(generation)) return false;
      setState(() {
        _snippets = _snippetSummaries(snippets);
        _snippetListError = null;
      });
      widget.icloudSync?.notifyLocalMutation();
      return true;
    } on Object {
      if (!_isCurrentOperation(generation)) return false;
      setState(() {
        _snippets = const [];
        _snippetListError = context.l10n.couldntRefreshTheLocalSnippetList;
      });
      return false;
    }
  }

  Future<void> _reloadAllFromRemoteSync() async {
    final repository = _repository;
    if (repository == null || !mounted || _disposing) return;
    try {
      final hosts = await repository.listHosts();
      final credentials = await repository.listCredentialSummaries();
      final groups = await repository.listGroups();
      final snippets = await repository.listSnippets();
      if (!mounted || _disposing || !identical(_repository, repository)) return;
      setState(() {
        _hosts = hosts;
        _hostListError = null;
        _credentials = credentials;
        _credentialListError = null;
        _groups = groups;
        _groupListError = null;
        _snippets = _snippetSummaries(snippets);
        _snippetListError = null;
      });
      _portForwardChanges.fire();
    } on Object {
      // Next user operation or sync pass will refresh state.
    }
  }

  Future<void> _retrySnippetList() async {
    final generation = _beginOperation();
    if (generation < 0) return;
    try {
      await _reloadSnippets(generation);
    } finally {
      _finishOperation(generation);
    }
  }

  _LocalWorkspace _workspaceFromPreferenceValue(Object? value) =>
      switch (value) {
        'hosts' => _LocalWorkspace.hosts,
        'credentials' => _LocalWorkspace.credentials,
        'groups' => _LocalWorkspace.groups,
        'snippets' => _LocalWorkspace.snippets,
        _ => throw FormatException(
          context.l10n.localDefaultWorkspacePreferenceIsInvalid,
        ),
      };

  String _preferenceValueForWorkspace(_LocalWorkspace workspace) =>
      switch (workspace) {
        _LocalWorkspace.hosts => 'hosts',
        _LocalWorkspace.credentials => 'credentials',
        _LocalWorkspace.groups => 'groups',
        _LocalWorkspace.snippets => 'snippets',
        // Device-local destinations are never a synced default section.
        _LocalWorkspace.preferences ||
        _LocalWorkspace.logs ||
        _LocalWorkspace.files ||
        _LocalWorkspace.forwarding => throw StateError(
          context.l10n.preferencesCannotBeTheDefaultWorkspace,
        ),
      };

  Future<bool> _reloadDefaultSectionPreference(int generation) async {
    final repository = _repository;
    if (repository == null) return false;
    try {
      final defaultSectionPreference = await repository.getPreference(
        scope: 'workspace',
        key: 'defaultSection',
        platformFamily: 'all',
      );
      final fontSizePreference = await repository.getPreference(
        scope: 'workspace',
        key: VaultPreferenceRecord.terminalFontSizeKey,
        platformFamily: 'all',
      );
      final themePreference = await repository.getPreference(
        scope: 'workspace',
        key: VaultPreferenceRecord.terminalThemeKey,
        platformFamily: 'all',
      );
      final shortcutsPreference = await repository.getPreference(
        scope: 'workspace',
        key: VaultPreferenceRecord.terminalShortcutsKey,
        platformFamily: 'all',
      );
      final choice = defaultSectionPreference == null
          ? _LocalWorkspace.hosts
          : _workspaceFromPreferenceValue(
              _strictPreference(defaultSectionPreference).value,
            );
      final fontSize = fontSizePreference == null
          ? VaultPreferenceRecord.defaultTerminalFontSize
          : _strictPreference(fontSizePreference).terminalFontSizeValue;
      final theme = themePreference == null
          ? VaultPreferenceRecord.defaultTerminalTheme
          : _strictPreference(themePreference).terminalThemeValue;
      final shortcuts = shortcutsPreference == null
          ? TerminalShortcutBindings.defaults
          : _strictPreference(shortcutsPreference).terminalShortcutBindings;
      if (!_isCurrentOperation(generation)) return false;
      setState(() {
        _defaultSectionPreference = defaultSectionPreference;
        _defaultSectionChoice = choice;
        _terminalFontSizePreference = fontSizePreference;
        _terminalFontSizeChoice = fontSize;
        _terminalThemePreference = themePreference;
        _terminalThemeChoice = theme;
        _terminalShortcutsPreference = shortcutsPreference;
        _terminalShortcutBindings = shortcuts;
        for (final action in TerminalShortcutAction.values) {
          _terminalShortcutControllers[action]!.text = shortcuts.chordFor(
            action,
          );
        }
        _preferenceLoadError = null;
      });
      return true;
    } on Object {
      if (!_isCurrentOperation(generation)) return false;
      setState(() {
        _preferenceLoadError = context.l10n.couldntReadLocalPreferencesTheSave;
      });
      return false;
    }
  }

  Future<void> _retryDefaultSectionPreference() async {
    final generation = _beginOperation();
    if (generation < 0) return;
    try {
      await _reloadDefaultSectionPreference(generation);
    } finally {
      _finishOperation(generation);
    }
  }

  VaultPreferenceRecord _strictPreference(LocalPreferenceRecord preference) =>
      VaultPreferenceRecord.fromJson({
        'id': preference.id,
        'type': 'preference',
        'scope': preference.scope,
        'key': preference.key,
        'value': preference.value,
        'platform_family': preference.platformFamily,
      });

  TerminalShortcutBindings? get _terminalShortcutDraft {
    try {
      return TerminalShortcutBindings.fromBindings({
        for (final action in TerminalShortcutAction.values)
          action: _terminalShortcutControllers[action]!.text,
      });
    } on FormatException {
      return null;
    }
  }

  bool get _terminalFontSizeDirty =>
      _terminalFontSizeChoice !=
      (_terminalFontSizePreference == null
          ? VaultPreferenceRecord.defaultTerminalFontSize
          : _strictPreference(_terminalFontSizePreference!)
                .terminalFontSizeValue);

  /// Saved terminal theme of this profile. Live terminals use it, so an
  /// unsaved settings draft is never applied (or left applied) as if saved.
  VaultTerminalThemeChoice get _savedTerminalThemeChoice =>
      _terminalThemePreference == null
      ? VaultPreferenceRecord.defaultTerminalTheme
      : _strictPreference(_terminalThemePreference!).terminalThemeValue;

  bool get _terminalThemeDirty =>
      _terminalThemeChoice != _savedTerminalThemeChoice;

  bool get _terminalShortcutsDirty =>
      _terminalShortcutDraft !=
      (_terminalShortcutsPreference == null
          ? TerminalShortcutBindings.defaults
          : _strictPreference(_terminalShortcutsPreference!)
                .terminalShortcutBindings);

  Future<void> _saveLocalPreference({
    required String key,
    required Object value,
    required LocalPreferenceRecord? current,
    required void Function(LocalPreferenceRecord saved) onSaved,
  }) async {
    final generation = _beginOperation();
    if (generation < 0) return;
    try {
      final repository = _repository;
      if (repository == null) throw StateError(context.l10n.noLocalProfile);
      final saved = current == null
          ? await repository.createPreference(
              scope: 'workspace',
              key: key,
              value: value,
              platformFamily: 'all',
            )
          : await repository.updatePreference(
              preference: LocalPreferenceRecord(
                id: current.id,
                scope: current.scope,
                key: current.key,
                value: value,
                platformFamily: current.platformFamily,
                revisionId: current.revisionId,
              ),
              baseRevisionId: current.revisionId,
            );
      if (!_isCurrentOperation(generation)) return;
      setState(() {
        onSaved(saved);
        _preferenceLoadError = null;
      });
      _showMessage(currentL10n.preferencesAreSavedEncryptedInThis);
    } on LocalPreferenceConflictException {
      if (!_isCurrentOperation(generation)) return;
      await _reloadDefaultSectionPreference(generation);
      if (_isCurrentOperation(generation)) {
        _showMessage(currentL10n.preferencesWereChangedByAnotherOperation);
      }
    } on LocalPreferenceDuplicateException {
      if (!_isCurrentOperation(generation)) return;
      await _reloadDefaultSectionPreference(generation);
      if (_isCurrentOperation(generation)) {
        _showMessage(currentL10n.thisPreferenceAlreadyExistsAndThe);
      }
    } on DatabaseRecoveryRequiredException {
      if (_isCurrentOperation(generation)) _requireDatabaseReload();
    } on Object {
      if (!_isCurrentOperation(generation)) return;
      await _reloadDefaultSectionPreference(generation);
      if (_isCurrentOperation(generation)) {
        _showError(currentL10n.thePreferenceSaveResultCouldntBe);
      }
    } finally {
      _finishOperation(generation);
    }
  }

  Future<void> _saveTerminalFontSizePreference() => _saveLocalPreference(
    key: VaultPreferenceRecord.terminalFontSizeKey,
    value: _terminalFontSizeChoice.toString(),
    current: _terminalFontSizePreference,
    onSaved: (saved) {
      _terminalFontSizePreference = saved;
      _terminalFontSizeChoice = _strictPreference(saved).terminalFontSizeValue;
    },
  );

  Future<void> _saveTerminalThemePreference() {
    // Read before the awaited save: a device palette picked meanwhile (even
    // the same one again) must not be cleared by this save.
    final palettes = TerminalPaletteController.of(context);
    final paletteGeneration = palettes.selectionGeneration;
    return _saveLocalPreference(
      key: VaultPreferenceRecord.terminalThemeKey,
      value: _terminalThemeChoice.value,
      current: _terminalThemePreference,
      onSaved: (saved) {
        _terminalThemePreference = saved;
        _terminalThemeChoice = _strictPreference(saved).terminalThemeValue;
        // Only reached for the current operation: show the saved theme on
        // this device instead of a masking device palette overlay.
        palettes.followSyncedIf(paletteGeneration);
      },
    );
  }

  Future<void> _saveTerminalShortcutsPreference() {
    final bindings = _terminalShortcutDraft;
    if (bindings == null) {
      _showMessage(context.l10n.aShortcutIsInvalidOrDuplicated);
      return Future<void>.value();
    }
    return _saveLocalPreference(
      key: VaultPreferenceRecord.terminalShortcutsKey,
      value: bindings.toValue(),
      current: _terminalShortcutsPreference,
      onSaved: (saved) {
        _terminalShortcutsPreference = saved;
        _terminalShortcutBindings = _strictPreference(saved)
            .terminalShortcutBindings;
        for (final action in TerminalShortcutAction.values) {
          _terminalShortcutControllers[action]!.text = _terminalShortcutBindings
              .chordFor(action);
        }
      },
    );
  }

  Future<void> _saveDefaultSectionPreference() async {
    final generation = _beginOperation();
    if (generation < 0) return;
    final value = _preferenceValueForWorkspace(_defaultSectionChoice);
    try {
      final repository = _repository;
      if (repository == null) throw StateError(context.l10n.noLocalProfile);
      final current = _defaultSectionPreference;
      final saved = current == null
          ? await repository.createPreference(
              scope: 'workspace',
              key: 'defaultSection',
              value: value,
              platformFamily: 'all',
            )
          : await repository.updatePreference(
              preference: LocalPreferenceRecord(
                id: current.id,
                scope: current.scope,
                key: current.key,
                value: value,
                platformFamily: current.platformFamily,
                revisionId: current.revisionId,
              ),
              baseRevisionId: current.revisionId,
            );
      if (!_isCurrentOperation(generation)) return;
      setState(() {
        _defaultSectionPreference = saved;
        _defaultSectionChoice = _workspaceFromPreferenceValue(
          _strictPreference(saved).value,
        );
        _preferenceLoadError = null;
        _workspace = _workspaceFromPreferenceValue(saved.value);
      });
      _showMessage(currentL10n.preferencesSavedAndApplied);
    } on LocalPreferenceConflictException {
      if (!_isCurrentOperation(generation)) return;
      await _reloadDefaultSectionPreference(generation);
      if (_isCurrentOperation(generation)) {
        _showMessage(currentL10n.preferencesWereChangedByAnotherOperation);
      }
    } on LocalPreferenceDuplicateException {
      if (!_isCurrentOperation(generation)) return;
      await _reloadDefaultSectionPreference(generation);
      if (_isCurrentOperation(generation)) {
        _showMessage(currentL10n.thisPreferenceAlreadyExistsAndThe);
      }
    } on Object {
      if (!_isCurrentOperation(generation)) return;
      await _reloadDefaultSectionPreference(generation);
      if (_isCurrentOperation(generation)) {
        _showError(currentL10n.thePreferenceSaveResultCouldntBe);
      }
    } finally {
      _finishOperation(generation);
    }
  }

  void _openPreferences() {
    if (_busy) return;
    setState(() => _workspace = _LocalWorkspace.preferences);
  }

  Future<SnippetRecord?> _showSnippetEditor({SnippetRecord? existing}) =>
      isIosPhone(context)
      ? showIosFormSheet<SnippetRecord>(
          context,
          builder: (_) => _IosLocalSnippetEditorSheet(
            existing: existing,
            credentials: _credentials,
          ),
        )
      : showAppDialog(
          context: context,
          builder: (context) => _LocalSnippetEditorDialog(
            existing: existing,
            credentials: _credentials,
          ),
        );

  Future<void> _addSnippet() async {
    final draft = await _showSnippetEditor();
    if (draft == null || !mounted) return;
    final generation = _beginOperation();
    if (generation < 0) return;
    try {
      final repository = _repository;
      if (repository == null) throw StateError(context.l10n.noLocalProfile);
      await repository.createSnippet(draft);
      if (!_isCurrentOperation(generation)) return;
      if (!await _reloadSnippets(generation)) {
        _showMessage(currentL10n.theSnippetWasSavedButThe);
      }
    } on LocalSnippetConflictException {
      if (_isCurrentOperation(generation)) {
        _showMessage(currentL10n.thisSnippetIdAlreadyExistsCreate);
        await _reloadSnippets(generation);
      }
    } on Object {
      if (_isCurrentOperation(generation)) {
        _showError(currentL10n.theSnippetSaveResultCouldntBe);
      }
    } finally {
      _finishOperation(generation);
    }
  }

  Future<void> _editSnippet(_LocalSnippetSummary summary) async {
    final generation = _beginOperation();
    if (generation < 0) return;
    try {
      final repository = _repository;
      if (repository == null) throw StateError(context.l10n.noLocalProfile);
      final existing = await repository.getSnippet(summary.id);
      if (!_isCurrentOperation(generation)) return;
      if (existing == null) {
        _showMessage(currentL10n.theSnippetNoLongerExistsRefresh);
        await _reloadSnippets(generation);
        return;
      }
      final edited = await _showSnippetEditor(existing: existing.snippet);
      if (edited == null || !_isCurrentOperation(generation)) return;
      await repository.updateSnippet(
        edited,
        expectedRevisionId: summary.revisionId,
      );
      if (!_isCurrentOperation(generation)) return;
      if (!await _reloadSnippets(generation)) {
        _showMessage(currentL10n.theSnippetWasUpdatedButThe);
      }
    } on LocalSnippetConflictException {
      if (_isCurrentOperation(generation)) {
        _showMessage(currentL10n.theSnippetWasChangedByAnother);
        await _reloadSnippets(generation);
      }
    } on Object {
      if (_isCurrentOperation(generation)) {
        _showError(currentL10n.theSnippetUpdateResultCouldntBe);
      }
    } finally {
      _finishOperation(generation);
    }
  }

  Future<void> _deleteSnippet(_LocalSnippetSummary summary) async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.deleteSnippet2),
        content: Text(context.l10n.titleWillBeDeletedFromThis(summary.title)),
        actions: [
          TextButton(
            key: const ValueKey('local_snippet_delete_cancel'),
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.l10n.cancel),
          ),
          FilledButton(
            key: const ValueKey('local_snippet_delete_confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.l10n.delete),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final generation = _beginOperation();
    if (generation < 0) return;
    try {
      final repository = _repository;
      if (repository == null) throw StateError(context.l10n.noLocalProfile);
      await repository.deleteSnippet(
        summary.id,
        expectedRevisionId: summary.revisionId,
      );
      if (!_isCurrentOperation(generation)) return;
      if (!await _reloadSnippets(generation)) {
        _showMessage(currentL10n.theSnippetWasDeletedButThe);
      }
    } on LocalSnippetConflictException {
      if (_isCurrentOperation(generation)) {
        _showMessage(currentL10n.theSnippetWasChangedByAnother);
        await _reloadSnippets(generation);
      }
    } on Object {
      if (_isCurrentOperation(generation)) {
        _showError(currentL10n.theSnippetDeletionResultCouldntBe);
      }
    } finally {
      _finishOperation(generation);
    }
  }

  Widget _groupMenu(LocalGroupRecord group) => PopupMenuButton<String>(
    popUpAnimationStyle: AppMotion.menuStyle(context),
    enabled: !_busy,
    tooltip: context.l10n.groupActionsName(group.name),
    icon: Icon(appMoreIcon(context)),
    onSelected: (value) {
      switch (value) {
        case 'connect':
          _connectGroup(group);
        case 'save':
          unawaited(_saveGroupLayout(group));
        case 'reset':
          unawaited(_saveGroupLayout(group, reset: true));
        case 'edit':
          unawaited(_editGroup(group));
        case 'delete':
          unawaited(_deleteGroup(group));
      }
    },
    itemBuilder: (_) => [
      if (!kIsWeb) appMenuItem(context,value: 'connect', child: Text(context.l10n.connectGroup),
        ),
      appMenuItem(
        context,
        value: 'save',
        child: Text(context.l10n.saveCurrentWindowLayout),
      ),
      appMenuItem(
        context,
        value: 'reset',
        child: Text(context.l10n.resetLayout),
      ),
      appMenuItem(context,value: 'edit', child: Text(context.l10n.editGroup)),
      appMenuItem(context,value: 'delete', child: Text(context.l10n.deleteGroup),
      ),
    ],
  );

  bool _openingCombination = false;
  Future<LocalPreferenceRecord?> _combinationPreference() async =>
      _repository?.getPreference(
        scope: 'workspace',
        key: VaultPreferenceRecord.windowCombinationsKey,
        platformFamily: 'all',
      );
  Future<List<WindowCombination>> _loadWindowCombinations() async {
    final preference = await _combinationPreference();
    return preference == null
        ? []
        : WindowCombination.decode(preference.value as String);
  }

  Future<void> _changeWindowCombinations(
    List<WindowCombination> Function(List<WindowCombination>) change,
  ) async {
    final repository = _repository;
    if (repository == null) throw StateError(context.l10n.unlockTheLocalProfileFirst);
    final existing = await _combinationPreference();
    if (!identical(repository, _repository)) return;
    final values = existing == null
        ? <WindowCombination>[]
        : WindowCombination.decode(existing.value as String);
    final value = WindowCombination.encode(change(values));
    if (existing == null) {
      await repository.createPreference(
        scope: 'workspace',
        key: VaultPreferenceRecord.windowCombinationsKey,
        value: value,
        platformFamily: 'all',
      );
    } else {
      await repository.updatePreference(
        preference: LocalPreferenceRecord(
          id: existing.id,
          scope: existing.scope,
          key: existing.key,
          value: value,
          platformFamily: existing.platformFamily,
          revisionId: existing.revisionId,
        ),
        baseRevisionId: existing.revisionId,
      );
    }
    if (mounted && identical(repository, _repository)) setState(() {});
  }

  Future<void> _saveWindowCombination() async {
    final profile = _activeProfile;
    final repository = _repository;
    if (profile == null || repository == null) return;
    final name = await askWindowCombinationName(context);
    if (name == null ||
        !mounted ||
        !identical(profile, _activeProfile) ||
        !identical(repository, _repository))
      return;
    try {
      final recipe = await captureWindowCombinationWithPlacements(
        id: const Uuid().v4(),
        name: name,
        sessionIds: [
          ..._sessions.map((s) => s.id),
          ..._files.entries.map((e) => e.id),
        ],
        workspace: _layout,
        owner: _windowOwner,
        isCurrent: () =>
            mounted &&
            !_disposing &&
            identical(profile, _activeProfile) &&
            identical(repository, _repository),
        fileOwner: (id) => _files.find(id)?.sourceSessionId,
        describe: (id) {
          final file = _files.find(id);
          if (file != null)
            return CombinationPane(
              kind: file.controller.protocol.name,
              hostId: file.host.id,
              remotePath: file.controller.path,
            );
          final session = _sessions.where((s) => s.id == id).firstOrNull;
          if (session == null) return null;
          if (session.isMoved) {
            // Saved as its Host: opening the layout connects from here.
            final host = _movedTabHost(session);
            return host == null
                ? null
                : CombinationPane(kind: host.protocol.name, hostId: host.id);
          }
          return session.console != null
              ? CombinationPane(
                  kind: 'console',
                  serialPort: session.consoleSerialPort,
                  baudRate: session.consoleBaudRate,
                  shell: session.consoleSerialPort == null
                      ? session.consoleShell
                      : null,
                )
              : CombinationPane(
                  kind: session.host.protocol.name,
                  hostId: session.host.id,
                );
        },
      );

      if (!mounted ||
          !identical(profile, _activeProfile) ||
          !identical(repository, _repository))
        return;
      await _changeWindowCombinations((values) => [...values, recipe]);
      if (mounted && identical(profile, _activeProfile))
        {
_showMessage(
          recipe.windows.any((w) => w.placement == null)
              ? context.l10n.windowSetSavedSomeSeparateWindows
              : context.l10n.windowSetSavedEncrypted,
        );
}
    } catch (error) {
      if (mounted &&
          identical(profile, _activeProfile) &&
          identical(repository, _repository))
        {
_showMessage(error is FileWindowCaptureUnavailable?FileWindowCaptureUnavailable.message:context.l10n.couldntSaveTheWindowSetCheck,
        );
}
    }
  }

  Future<String?> _detachCombinationWindow(
    int index,
    CombinationWindow window,
    String id,
  ) async {
    final session = _sessions.where((s) => s.id == id).firstOrNull;
    if (session == null) return null;
    if (session.desktop == null) {
      // A separate window mirrors a live terminal: it opens once the pane
      // that is still connecting has connected.
      if (!await _localSessionConnected(session)) return null;
      await _detachTerminalTab(id);
      return ApplicationWindows.instance.isDetached(_windowOwner, id)
          ? id
          : null;
    }
    final profile = _activeProfile, repository = _repository;
    bool current() =>
        mounted &&
        !_disposing &&
        identical(profile, _activeProfile) &&
        identical(repository, _repository) &&
        _sessions.contains(session);
    final viewport = window.viewport;
    final windowId = viewport == null ? id : '$id#savedMonitor$index';
    final opened = await ApplicationWindows.instance.detachDesktop(
      owner: _windowOwner,
      windowId: windowId,
      session: session.desktop!,
      spec: DesktopWindowSpec(
        title: session.host.name,
        workspace: movedTabLocalWorkspace,
        hostId: session.host.id,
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
        if (current() && viewport == null)
          setState(() {
            _detached.add(id);
            _layout.remove(id);
            if (_selectedTabId == id)
              _selectedTabId =
                  _layout.selectedId ??
                  _visibleSessions.lastOrNull?.id ??
                  'hosts';
            if (_selectedTabId != 'hosts') _layout.activate(_selectedTabId);
          });
      },
      onUserClosed: () async {
        if (current() && viewport == null) await _closeTerminalSession(id);
      },
      onRestored: () {
        if (current() && viewport == null) {
          _detached.remove(id);
          _selectTerminalTab(id);
        }
      },
    );
    return opened ? windowId : null;
  }

  /// Opens a saved window set as its split right away: every pane gets its
  /// tab at once and connects on its own, showing its progress (and failure,
  /// with retry) in that pane. The home page is busy only until the panes
  /// exist. File panes follow once their SSH owner is connected, separate
  /// windows once the session they show is.
  Future<void> _openWindowCombination(WindowCombination recipe) async {
    final profile = _activeProfile;
    final repository = _repository;
    if (profile == null || repository == null || _busy || _openingCombination)
      return;
    bool current() =>
        mounted &&
        !_disposing &&
        identical(profile, _activeProfile) &&
        identical(repository, _repository);
    setState(() => _openingCombination = true);
    void panesOpened() {
      if (mounted && _openingCombination) {
        setState(() => _openingCombination = false);
      }
    }

    try {
      final latest = (await _loadWindowCombinations())
          .where((value) => value.id == recipe.id).firstOrNull;
      if (latest == null || !current()) return;
      recipe = latest;
      var independentPlacementFailures = 0;
      Map<int, String>? placed;
      Future<int>? mainWindowFailures;
      // What was selected before an attached file pane opened as a tab, and
      // the pane this restore selected itself.
      String? selectedBeforeFile, selectedHere;
      bool shown(String id) =>
          _visibleSessions.any((s) => s.id == id) || _files.find(id) != null;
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
              applyWindowCombination(recipe, _layout, sessions);
              final selected = selectedHere = _layout.selectedId;
              if (selected != null) _selectTerminalTab(selected);
              mainWindowFailures = restoreWindowCombinationPlacements(
                recipe: recipe,
                sessions: sessions,
                isCurrent: current,
                detach: _detachCombinationWindow,
                applyDetached: (id, value) => ApplicationWindows.instance
                    .applyWindowPlacement(_windowOwner, id, value),
                closeDetached: (id) => ApplicationWindows.instance
                    .closeSession(_windowOwner, id),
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
            _layout,
            placed: {
              for (final entry in before.entries)
                if (shown(entry.value)) entry.key: entry.value,
            },
            sessions: {
              for (final entry in sessions.entries)
                if (shown(entry.value)) entry.key: entry.value,
            },
          );
          var back = selectedBeforeFile;
          selectedBeforeFile = null;
          if (moved && back == selectedHere) {
            back = selectedHere = _layout.selectedId;
          }
          if (back != null && (back == 'hosts' || shown(back))) {
            _selectTerminalTab(back);
          }
        },
        independentPane: (index) =>
            recipe.windows.any((w) => w.pane == index && w.independentFile),
        openIndependent: (index, pane) async {
          final window = recipe.windows.firstWhere(
            (w) => w.pane == index && w.independentFile,
          );
          final child = await openTrackedFilesWindow(
            FilesWindowLaunch(
              workspace: FilesWindowWorkspace.local,
              scopeId: profile.record.profileId,
              hostId: pane.hostId!,
              protocol: FilesWindowProtocol.values.byName(pane.kind),
              initialPath: pane.remotePath ?? '/',
            ),
            owner: _windowOwner,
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
        canResolve: (pane) =>
            pane.kind == 'console' || pane.hostViewIn(_hosts) != null,
        openAttachedFile: (pane, ownerId) async {
          if (!current()) return null;
          final host = pane.hostViewIn(_hosts);
          if (host == null || host.protocol != HostProtocol.ssh) return null;
          // The owner connects in its own pane; its files follow it.
          final pending = _visibleSessions
              .where((t) => t.id == ownerId && t.host.id == host.id)
              .firstOrNull;
          if (pending == null ||
              !await _localSessionConnected(pending) ||
              !current()) {
            return null;
          }
          final owner = _visibleSessions
              .where(
                (t) =>
                    t.id == ownerId &&
                    t.host.id == host.id &&
                    t.connection != null &&
                    t.connected.value,
              )
              .firstOrNull;
          if (owner == null ||
              owner.host.protocol != host.protocol ||
              owner.host.address != host.address ||
              owner.host.port != host.port ||
              owner.host.username != host.username ||
              owner.host.jumpHostId != host.jumpHostId)
            return null;
          final beforeFiles = _files.entries.map((e) => e.id).toSet();
          selectedBeforeFile = _selectedTabId;
          await _openSessionFiles(
            owner,
            reuseExisting: false,
            initialPath: pane.remotePath ?? '/',
            protocol: pane.kind == 'scp'
                ? SshTransferProtocol.scp
                : SshTransferProtocol.sftp,
          );
          if (!current()) return null;
          return _files.entries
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
          if (pane.kind == 'console') {
            if (pane.serialPort == null
                ? !localConsoleSupported
                : !serialConsoleSupported) {
              return null;
            }
            final before = _sessions.toSet();
            await _openConsole(
              serialPort: pane.serialPort,
              baudRate: pane.baudRate ?? 115200,
              shell: pane.serialPort == null ? pane.shell : null,
            );
            // A console that could not start keeps its pane, with the reason
            // and retry.
            return _visibleSessions
                .where((s) => !before.contains(s) && s.isConsoleTab)
                .firstOrNull
                ?.id;
          }
          // The protocol the pane was saved with, not the Host's default.
          final host = pane.hostViewIn(_hosts);
          if (host == null) return null;
          _LocalTerminalSession? created;
          final connecting = _connectLocalHost(
            host,
            shouldContinue: current,
            onTabCreated: (session) => created = session,
          );
          if (created == null) {
            await connecting;
            return null;
          }
          unawaited(connecting.catchError((Object _) {}));
          return created!.id;
        },
      );
      panesOpened();
      if (result == null || result.stale || !current()) return;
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
                      .applyWindowPlacement(_windowOwner, id, value),
                  closeDetached: (id) => ApplicationWindows.instance
                      .closeSession(_windowOwner, id),
                  mainWindow: mainWindowFailures == null,
                ));
      if (!current()) return;
      if (windowFailures > 0 && result.failures == 0)
        {
_showMessage(currentL10n.someSeparateWindowsOrWindowPositions);
}
      if (result.failures > 0)
        {
_showMessage(
          currentL10n.windowSetOpenedValuevalueCountSessions(result.sessions.length + result.independentOpened, recipe.panes.length, result.failures,
              ) +
              (windowFailures > 0 ? currentL10n.windowfailuresPlural11MoreWindow(windowFailures) : ''),
        );
}
    } catch (error) {
      if (current())
        {
_showMessage(
          error is StateError ? error.message.toString() : currentL10n.couldntOpenTheWindowSet,
        );
}
    } finally {
      panesOpened();
    }
  }

  /// Opens the Group as one split tab right away. Members that are not open
  /// yet get their pane at once and connect at the same time, each showing
  /// its own progress (and failure, with retry) in that pane; nothing waits
  /// on the home page.
  void _connectGroup(LocalGroupRecord group) {
    if (_busy || kIsWeb || _disposing) return;
    final profile = _activeProfile;
    if (profile == null) return;
    // A Group split is SSH: every member that offers SSH joins with its SSH
    // view, whatever it opens by default.
    final members = GroupSessionLayout.groupHosts(
      group.group,
      _groups.map((entry) => entry.group).toList(),
      _hosts,
    );
    if (members.isEmpty) {
      _showMessage(context.l10n.thisGroupDoesntHaveAnyConnectable);
      return;
    }
    if (members.length > 32) {
      _showMessage(context.l10n.eachLayoutCanHaveUpTo);
      return;
    }
    GroupSessionLayout layout;
    try {
      layout =
          GroupSessionLayout.read(group.group) ??
          GroupSessionLayout.forHosts(members.map((host) => host.id).toList());
    } on FormatException {
      _showMessage(context.l10n.theSavedGroupLayoutIsInvalid2);
      return;
    }
    final panes = <String, String>{};
    final used = <String>{};
    for (final pane in layout.panes) {
      final host = members
          .where((host) => host.id == pane.hostId)
          .firstOrNull;
      if (host == null) continue;
      // A member that is connected, or still connecting, keeps its tab; one
      // that failed or was stopped is tried again in its tab.
      final open = _visibleSessions
          .where(
            (session) =>
                matchesGroupHostConnection(session.host, host) &&
                !used.contains(session.id),
          )
          .toList();
      var session = open
          .where((s) => s.connected.value || s.progress.isLoading)
          .firstOrNull;
      if (session == null) {
        session = open.where(_canRetryLocalSession).firstOrNull;
        if (session != null) unawaited(_retryLocalSession(session));
      }
      if (session == null) {
        _LocalTerminalSession? created;
        unawaited(
          _connectLocalHost(
            host,
            onTabCreated: (session) => created = session,
          ).catchError((Object _) {}),
        );
        session = created;
      }
      if (session == null) continue;
      used.add(session.id);
      panes[pane.paneId] = session.id;
    }
    if (panes.isEmpty) return;
    if (layout.apply(_layout, sessionIdsByPane: panes)) {
      setState(() => _selectedTabId = _layout.selectedId ?? panes.values.first);
    }
  }

  Future<void> _saveGroupLayout(
    LocalGroupRecord group, {
    bool reset = false,
  }) async {
    if (_busy) return;
    final root = _layout.root;
    GroupSessionLayout? captured;
    if (!reset) {
      final members = GroupSessionLayout.groupHosts(
        group.group,
        _groups.map((entry) => entry.group).toList(),
        _hosts,
      ).map((host) => host.id).toSet();
      final mapping = {
        for (final session in _visibleSessions)
          if (session.connected.value &&
              session.host.protocol == HostProtocol.ssh &&
              members.contains(session.host.id) &&
              _layout.sessionIds.contains(session.id))
            session.id: session.host.id,
      };
      if (root == null || mapping.isEmpty) {
        _showMessage(context.l10n.thisWindowHasNoSessionLayout);
        return;
      }
      try {
        captured = GroupSessionLayout.capture(
          root: root,
          hostIdsBySession: mapping,
          selectedSessionId: _layout.selectedId,
        );
      } on FormatException {
        _showMessage(context.l10n.thereAreTooManySplitsTo);
        return;
      }
    }
    final generation = _beginOperation();
    if (generation < 0) return;
    final repository = _repository;
    try {
      if (repository == null) return;
      final latest = await repository.getGroup(group.id);
      if (latest == null || !_isCurrentOperation(generation)) return;
      final updated = reset
          ? GroupSessionLayout.clear(latest.group)
          : captured!.writeTo(latest.group);
      await repository.updateGroup(
        group: updated,
        baseRevisionId: latest.revisionId,
      );
      if (_isCurrentOperation(generation)) {
        await _reloadGroups(generation);
        _showMessage(reset ? currentL10n.groupLayoutReset : currentL10n.groupWindowLayoutSaved,
        );
      }
    } on LocalGroupConflictException {
      if (_isCurrentOperation(generation)) _showMessage(currentL10n.theGroupChangedRefreshAndSave);
    } on Object {
      if (_isCurrentOperation(generation)) _showError(currentL10n.couldntSaveTheGroupLayoutTry);
    } finally {
      _finishOperation(generation);
    }
  }

  Future<void> _addGroup() async {
    final draft = await _showGroupEditor(
      groups: _groups,
      credentials: _credentials,
    );
    if (draft == null || !mounted) return;
    final generation = _beginOperation();
    if (generation < 0) return;
    try {
      final repository = _repository;
      if (repository == null) throw StateError(context.l10n.noLocalProfile);
      await repository.createGroup(draft);
      if (!_isCurrentOperation(generation)) return;
      if (!await _reloadGroups(generation)) {
        _showMessage(currentL10n.theGroupWasSavedButThe);
      }
    } on LocalGroupDuplicateException {
      if (_isCurrentOperation(generation)) {
        _showMessage(currentL10n.aGroupWithThisNameAlready);
      }
    } on LocalGroupConflictException {
      if (_isCurrentOperation(generation)) {
        _showMessage(currentL10n.theGroupRecordWasChangedBy);
        await _reloadGroups(generation);
      }
    } on FormatException {
      if (_isCurrentOperation(generation)) {
        _showMessage(currentL10n.theSelectedParentGroupNoLonger);
        await _reloadGroups(generation);
      }
    } on Object {
      if (_isCurrentOperation(generation)) {
        _showError(currentL10n.theGroupSaveResultCouldntBe);
      }
    } finally {
      _finishOperation(generation);
    }
  }

  Future<void> _editGroup(LocalGroupRecord group) async {
    final draft = await _showGroupEditor(
      existing: group.group,
      groups: _groups,
      credentials: _credentials,
    );
    if (draft == null || !mounted) return;
    final generation = _beginOperation();
    if (generation < 0) return;
    try {
      final repository = _repository;
      if (repository == null) throw StateError(context.l10n.noLocalProfile);
      await repository.updateGroup(
        group: draft,
        baseRevisionId: group.revisionId,
      );
      if (!_isCurrentOperation(generation)) return;
      if (!await _reloadGroups(generation)) {
        _showMessage(currentL10n.theGroupWasUpdatedButThe);
      }
    } on LocalGroupDuplicateException {
      if (_isCurrentOperation(generation)) {
        _showMessage(currentL10n.aGroupWithThisNameAlready);
      }
    } on LocalGroupConflictException {
      if (_isCurrentOperation(generation)) {
        _showMessage(currentL10n.theGroupWasChangedByAnother2);
        await _reloadGroups(generation);
      }
    } on FormatException {
      if (_isCurrentOperation(generation)) {
        _showMessage(currentL10n.theParentGroupNoLongerExists);
        await _reloadGroups(generation);
      }
    } on Object {
      if (_isCurrentOperation(generation)) {
        _showError(currentL10n.theGroupUpdateResultCouldntBe);
      }
    } finally {
      _finishOperation(generation);
    }
  }

  Future<void> _deleteGroup(LocalGroupRecord group) async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.deleteGroup2),
        content: Text(context.l10n.nameWillBeDeletedFromThis(group.name)),
        actions: [
          TextButton(
            key: const ValueKey('local_group_delete_cancel'),
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.l10n.cancel),
          ),
          FilledButton(
            key: const ValueKey('local_group_delete_confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.l10n.delete),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final generation = _beginOperation();
    if (generation < 0) return;
    try {
      final repository = _repository;
      if (repository == null) throw StateError(context.l10n.noLocalProfile);
      await repository.deleteGroup(
        recordId: group.id,
        baseRevisionId: group.revisionId,
      );
      if (!_isCurrentOperation(generation)) return;
      if (!await _reloadGroups(generation)) {
        _showMessage(currentL10n.theGroupWasDeletedButThe);
      }
    } on LocalGroupInUseException {
      if (_isCurrentOperation(generation)) {
        _showMessage(currentL10n.theGroupIsStillUsedBy);
        await _reloadGroups(generation);
      }
    } on LocalGroupConflictException {
      if (_isCurrentOperation(generation)) {
        _showMessage(currentL10n.theGroupWasChangedByAnother);
        await _reloadGroups(generation);
      }
    } on Object {
      if (_isCurrentOperation(generation)) {
        _showError(currentL10n.theGroupDeletionResultCouldntBe);
      }
    } finally {
      _finishOperation(generation);
    }
  }

  Future<GroupRecord?> _showGroupEditor({
    GroupRecord? existing,
    required List<LocalGroupRecord> groups,
    required List<LocalCredentialSummary> credentials,
  }) => isIosPhone(context)
      ? showIosFormSheet<GroupRecord>(
          context,
          builder: (_) => _IosLocalGroupEditorSheet(
            existing: existing,
            groups: groups,
            credentials: credentials,
          ),
        )
      : showAppDialog(
          context: context,
          builder: (context) => _LocalGroupEditorDialog(
            existing: existing,
            groups: groups,
            credentials: credentials,
          ),
        );

  Future<void> _addCredential() async {
    final draft = await _showCredentialEditor();
    if (draft == null || !mounted) return;
    final generation = _beginOperation();
    if (generation < 0) return;
    try {
      final repository = _repository;
      if (repository == null) throw StateError(context.l10n.noLocalProfile);
      await repository.createCredential(draft);
      if (!_isCurrentOperation(generation)) return;
      if (!await _reloadCredentials(generation)) {
        _showMessage(currentL10n.theCredentialWasSavedButThe);
      }
    } on Object {
      if (_isCurrentOperation(generation)) {
        _showError(currentL10n.theCredentialSaveResultCouldntBe);
      }
    } finally {
      _finishOperation(generation);
    }
  }

  Future<void> _editCredential(LocalCredentialSummary summary) async {
    final generation = _beginOperation();
    if (generation < 0) return;
    try {
      final repository = _repository;
      if (repository == null) throw StateError(context.l10n.noLocalProfile);
      final existing = await repository.getCredential(summary.id);
      if (!_isCurrentOperation(generation)) return;
      if (existing == null) {
        _showMessage(currentL10n.theCredentialNoLongerExistsRefresh);
        await _reloadCredentials(generation);
        return;
      }
      final edited = await _showCredentialEditor(existing: existing);
      if (edited == null || !_isCurrentOperation(generation)) return;
      final preservesSecret = edited.kind == existing.kind;
      final credential = CredentialRecord(
        id: existing.id,
        name: edited.name,
        username: edited.username,
        kind: edited.kind,
        secret: edited.secret ?? (preservesSecret ? existing.secret : null),
        privateKey:
            edited.privateKey ?? (preservesSecret ? existing.privateKey : null),
        passphrase:
            edited.passphrase ?? (preservesSecret ? existing.passphrase : null),
        fingerprint:
            edited.fingerprint ?? (preservesSecret ? existing.fingerprint : null),
        // The editor always returns the full (possibly cleared) certificate.
        certificate: edited.kind == AuthKind.privateKey
            ? edited.certificate
            : null,
        manifest: existing.manifest,
      );
      await repository.updateCredential(
        credential: credential,
        baseRevisionId: summary.revisionId,
      );
      if (!_isCurrentOperation(generation)) return;
      if (!await _reloadCredentials(generation)) {
        _showMessage(currentL10n.theCredentialWasUpdatedButThe);
      }
    } on LocalCredentialConflictException {
      if (_isCurrentOperation(generation)) {
        _showMessage(currentL10n.theCredentialWasChangedByAnother);
        await _reloadCredentials(generation);
      }
    } on Object {
      if (_isCurrentOperation(generation)) {
        _showError(currentL10n.theCredentialUpdateResultCouldntBe);
      }
    } finally {
      _finishOperation(generation);
    }
  }

  Future<void> _deleteCredential(LocalCredentialSummary summary) async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.deleteCredential2),
        content: Text(context.l10n.nameWillBeDeletedFromThis(summary.name)),
        actions: [
          TextButton(
            key: const ValueKey('local_credential_delete_cancel'),
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.l10n.cancel),
          ),
          FilledButton(
            key: const ValueKey('local_credential_delete_confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.l10n.delete),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final generation = _beginOperation();
    if (generation < 0) return;
    try {
      final repository = _repository;
      if (repository == null) throw StateError(context.l10n.noLocalProfile);
      await repository.deleteCredential(
        recordId: summary.id,
        baseRevisionId: summary.revisionId,
      );
      if (!_isCurrentOperation(generation)) return;
      if (!await _reloadCredentials(generation)) {
        _showMessage(currentL10n.theCredentialWasDeletedButThe);
      }
    } on LocalCredentialInUseException catch (error) {
      if (_isCurrentOperation(generation)) {
        _showMessage(
          currentL10n.thisCredentialIsStillReferencedBy(_credentialReferenceLabel(error),
          ),
        );
        await _reloadCredentials(generation);
      }
    } on LocalCredentialConflictException {
      if (_isCurrentOperation(generation)) {
        _showMessage(currentL10n.theCredentialWasChangedByAnother);
        await _reloadCredentials(generation);
      }
    } on Object {
      if (_isCurrentOperation(generation)) {
        _showError(currentL10n.theCredentialDeletionResultCouldntBe);
      }
    } finally {
      _finishOperation(generation);
    }
  }

  String _credentialReferenceLabel(LocalCredentialInUseException error) {
    final groupId = error.groupId;
    if (groupId != null) {
      final name = _groups
          .where((group) => group.id == groupId)
          .firstOrNull
          ?.name;
      return name == null ? context.l10n.groupGroupid(groupId) : context.l10n.groupName(name);
    }
    final hostId = error.hostId;
    if (hostId != null) {
      final name = _hosts.where((host) => host.id == hostId).firstOrNull?.name;
      return name == null ? context.l10n.hostHostid(hostId) : context.l10n.quotedHostName(name);
    }
    final snippetId = error.snippetId;
    if (snippetId != null) {
      final title = _snippets
          .where((snippet) => snippet.id == snippetId)
          .firstOrNull
          ?.title;
      return title == null ? context.l10n.snippetSnippetid(snippetId) : context.l10n.snippetTitle(title);
    }
    return context.l10n.otherLocalRecords;
  }

  Future<CredentialRecord?> _showCredentialEditor({
    CredentialRecord? existing,
  }) => isIosPhone(context)
      ? showIosFormSheet<CredentialRecord>(
          context,
          builder: (_) => _IosLocalCredentialEditorSheet(existing: existing),
        )
      : showAppDialog(
          context: context,
          builder: (context) =>
              _LocalCredentialEditorDialog(existing: existing),
        );

  void _showError(String message) => _showMessage(message, error: true);

  void _showMessage(String message, {bool error = false}) {
    if (!mounted || _storageRecoveryRequired) return;
    if (isIosPhone(context)) {
      IosToast.show(
        context,
        message,
        kind: error ? IosToastKind.error : IosToastKind.info,
      );
      return;
    }
    AppNotices.of(context)
      ..clear()
      ..show(
        message,
        tone: error ? AppNoticeTone.error : AppNoticeTone.plain,
      );
  }

  @override
  Widget build(BuildContext context) {
    final iosPhone = isIosPhone(context);
    if (iosPhone) _scheduleIosPageErrorToast(context);
    if (_activeProfile != null)
      validateTrackedFileScope(
        FilesWindowWorkspace.local,
        _activeProfile!.record.profileId,
      );
    final active = _activeProfile;
    _scheduleFilesLaunch();
    _scheduleMovedTab();
    final activeSession = _sessions
        .where((session) => session.id == _selectedTabId)
        .firstOrNull;
    // Sections: the selected session, create and open, go somewhere, the
    // profile itself. Related actions sit in submenus so the top level stays
    // short.
    final List<WorkspaceAction> homeActions = _storageRecoveryRequired
        ? const []
        : [
            if (activeSession != null && activeSession.connection != null) ...[
              WorkspaceAction.submenu(
                'workspace_menu_current_session',
                context.l10n.workspaceMenuCurrentSession,
                Icons.terminal_rounded,
                [
                  WorkspaceAction(
                    'local_ssh_open_sftp',
                    context.l10n.sftpFileManager,
                    Icons.folder_open_outlined,
                    () => _openSessionFiles(activeSession),
                  ),
                  WorkspaceAction(
                    'local_ssh_open_scp',
                    context.l10n.scpFileManager,
                    Icons.folder_copy_outlined,
                    () => _openSessionFiles(
                      activeSession,
                      protocol: SshTransferProtocol.scp,
                    ),
                  ),
                  WorkspaceAction(
                    'local_ssh_port_forwarding',
                    sshPortForwardingMenuLabel(
                      context.l10n.sshPortForwarding2,
                      activeSession.connection!.portForwards,
                    ),
                    Icons.hub_outlined,
                    () => _openPortForwarding(
                      activeSession.host,
                      session: activeSession,
                    ),
                    enabled: !_busy,
                  ),
                  WorkspaceAction(
                    'local_ssh_live_tools',
                    sshLiveToolsMenuLabel(context),
                    Icons.monitor_heart_outlined,
                    () => unawaited(
                      showSshLiveToolsSheet(
                        context,
                        host: activeSession.host,
                        connection: activeSession.connection!,
                      ),
                    ),
                    enabled: !_busy,
                  ),
                  WorkspaceAction(
                    'local_ssh_search',
                    context.l10n.searchTerminal,
                    Icons.search,
                    () => activeSession.viewKey.currentState?._openSearch(),
                  ),
                  const WorkspaceAction.divider(),
                  WorkspaceAction(
                    'local_ssh_properties',
                    context.l10n.connectionProperties,
                    Icons.info_outline,
                    () => _terminalProperties(activeSession.id),
                  ),
                  WorkspaceAction(
                    'local_ssh_disconnect',
                    context.l10n.disconnect,
                    Icons.link_off,
                    () => _disconnectTerminalSession(activeSession.id),
                    enabled:
                        activeSession.connected.value ||
                        activeSession.recovery?.automaticEnabled == true,
                  ),
                ],
              ),
              const WorkspaceAction.divider(),
            ],
            if (active != null) ...[
              WorkspaceAction.submenu(
                'workspace_menu_new',
                context.l10n.workspaceMenuNew,
                Icons.add_rounded,
                [
                  for (final protocol in HostProtocol.values)
                    WorkspaceAction(
                      protocol == HostProtocol.ssh
                          ? 'local_host_add'
                          : 'local_new_${protocol.name}',
                      context.l10n.workspaceMenuNewHost(protocol.label),
                      hostProtocolIcon(protocol),
                      () => _addHost(protocol),
                      enabled: !_busy,
                    ),
                  const WorkspaceAction.divider(),
                  WorkspaceAction(
                    'local_host_add_group',
                    context.l10n.workspaceMenuGroup,
                    Icons.create_new_folder_outlined,
                    _addGroup,
                    enabled: !_busy,
                  ),
                ],
              ),
              localShellWorkspaceMenu(
                context,
                idPrefix: 'local',
                onLaunch: (launch) => _openConsole(shell: launch),
                enabled: !_busy,
              ),
            ],
            if (supportsNewWindow)
              WorkspaceAction(
                'local_new_window',
                context.l10n.newWindow,
                Icons.open_in_new,
                _newWindow,
              ),
            if (active != null) ...[
              const WorkspaceAction.divider(),
              WorkspaceAction.submenu(
                'workspace_menu_go_to',
                context.l10n.workspaceMenuGoTo,
                Icons.explore_outlined,
                [
                  WorkspaceAction(
                    'local_profile_hosts_toggle',
                    context.l10n.hosts,
                    Icons.dns_outlined,
                    () => setState(() {
                      _selectedTabId = 'hosts';
                      _workspace = _LocalWorkspace.hosts;
                    }),
                    enabled: !_busy,
                  ),
                  WorkspaceAction(
                    'local_profile_groups_toggle',
                    context.l10n.groups,
                    Icons.folder_outlined,
                    () => setState(() {
                      _selectedTabId = 'hosts';
                      _workspace = _LocalWorkspace.groups;
                    }),
                    enabled: !_busy,
                  ),
                  WorkspaceAction(
                    'local_profile_snippets_toggle',
                    context.l10n.snippet,
                    Icons.code,
                    () => setState(() {
                      _selectedTabId = 'hosts';
                      _workspace = _LocalWorkspace.snippets;
                    }),
                    enabled: !_busy,
                  ),
                ],
              ),
              WorkspaceAction(
                'local_host_layout',
                _hostGrid ? context.l10n.listView : context.l10n.gridView,
                _hostGrid ? Icons.view_list_outlined : Icons.grid_view,
                () => setState(() => _hostGrid = !_hostGrid),
              ),
              WorkspaceAction(
                'local_save_window_combination',
                context.l10n.saveWindowSet,
                Icons.dashboard_customize_outlined,
                _saveWindowCombination,
                enabled:
                    !_busy &&
                    !_openingCombination &&
                    (_sessions.isNotEmpty ||
                        _files.entries.isNotEmpty ||
                        TrackedFilesWindows.instance.hasWindows(_windowOwner)),
              ),
              WorkspaceAction.submenu(
                'workspace_menu_import_export',
                context.l10n.workspaceMenuImportExport,
                Icons.import_export_rounded,
                [
                  WorkspaceAction(
                    'local_profile_archive_export',
                    context.l10n.exportLocalEncryptedArchive,
                    Icons.download_outlined,
                    _exportLocalArchive,
                    enabled: !_busy,
                  ),
                  WorkspaceAction(
                    'local_profile_archive_import',
                    context.l10n.importLocalEncryptedArchive,
                    Icons.upload_file_outlined,
                    _importLocalArchive,
                    enabled: !_busy,
                  ),
                ],
              ),
            ],
            const WorkspaceAction.divider(),
            if (active != null)
              WorkspaceAction(
                'local_known_hosts_manage',
                context.l10n.manageSshHostKeyTrust,
                Icons.verified_user_outlined,
                _manageLocalKnownHosts,
                enabled: !_busy,
              ),
            WorkspaceAction(
              'local_profile_preferences_toggle',
              context.l10n.settings,
              Icons.settings_outlined,
              () {
                setState(() {
                  _selectedTabId = 'hosts';
                  _workspace = _LocalWorkspace.preferences;
                });
                if (active != null) _openPreferences();
              },
              enabled: !_busy,
            ),
            if (active != null)
              WorkspaceAction(
                'local_profile_lock',
                context.l10n.lockProfile,
                Icons.lock_outline,
                _lockProfile,
                enabled: !_busy,
              ),
          ];
    final Widget homeSurface = DialogFrame(
      id: _homeDialogFrame,
      child: SafeArea(
      top: !iosPhone,
      bottom: !iosPhone,
      left: !iosPhone,
      right: !iosPhone,
      child: _storageRecoveryRequired
          ? (iosPhone
                ? _buildStorageRecoveryPageIos(context)
                : _buildStorageRecoveryPage())
          : iosPhone && active != null
          ? _iosHomeShell(context, active)
          : _withHomeSidebar(
              active,
              Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth:
                        active != null &&
                            (_workspace == _LocalWorkspace.hosts ||
                                _workspace == _LocalWorkspace.files ||
                                _workspace == _LocalWorkspace.preferences)
                        ? double.infinity
                        : 900,
                  ),
                  child: Column(
                    children: [
                      if (_pageError != null && !iosPhone)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                          child: Semantics(
                            liveRegion: true,
                            child: Text(
                              _pageError!,
                              key: const ValueKey('local_profile_error'),
                              style: TextStyle(color: context.palette.red),
                            ),
                          ),
                        ),
                      Expanded(
                        child: active == null
                            ? (_workspace == _LocalWorkspace.preferences
                                  ? ListView(
                                      padding: const EdgeInsets.all(20),
                                      children: [
                                        ScopedWorkspaceModeSettings(
                                          onSwitch: _exit,
                                        ),
                                        const SizedBox(height: 16),
                                        LocalAccountSettingsPanel(
                                          onSignIn: _exit,
                                        ),
                                      ],
                                    )
                                  : _buildProfiles())
                            : switch (_workspace) {
                                _LocalWorkspace.hosts => _buildHosts(active),
                                _LocalWorkspace.files => _buildHosts(
                                  active,
                                  files: true,
                                ),
                                _LocalWorkspace.credentials =>
                                  _buildCredentials(active),
                                _LocalWorkspace.groups => _buildGroups(active,
                                  ),
                                _LocalWorkspace.snippets => _buildSnippets(
                                  active,
                                ),
                                _LocalWorkspace.preferences =>
                                  _buildPreferences(),
                                _LocalWorkspace.logs => _buildSessionLogs(),
                                _LocalWorkspace.forwarding =>
                                  _forwardingPageBuilder?.call() ??
                                      _buildHosts(active),
                              },
                      ),
                    ],
                  ),
                ),
              ),
            ),
      ),
    );
    final toolsSession = activeSession?.viewKey.currentState != null ? activeSession :
        _sessions.where((session) => _layout.sessionIds.contains(session.id) &&
            session.viewKey.currentState != null,
              ).firstOrNull;
    Widget terminalSurface([String? previewId]) => KeyedSubtree(
      key: previewId == null ? _terminalSurfaceKey : null,
      child: TerminalToolsLayout(
                    // The sidebar works on one session: for the MCP ui_*
                    // tools it belongs to that session's machine.
                    sidebar: switch ((previewId == null ? toolsSession : null)
                        ?.viewKey
                        .currentState
                        ?.toolsSidebar) {
                      final sidebar? => McpUiScope.frame(
                        toolsSession!.id,
                        child: sidebar),
                      null => null,
                    },
                    child: SessionWorkspaceView(
                      controller: _layout,
                      previewId: previewId,
                      dragScope: _dragScope,
                      tabMergeFor: (id) => _visibleSessions
                          .where((session) => session.id == id)
                          .firstOrNull
                          ?.tabMerge,
                      acceptsSession: (id) =>
                          _files.find(id) != null ||
                          _visibleSessions.any((session) => session.id == id),
                      onSelect: _selectTerminalTab,
                      onClose: _closeTerminalTab,
                      onDuplicate: (id) => unawaited(_duplicateWorkspaceTab(id)),
                      onUnsplit: _unsplitTerminalTab,
                      onSplit: (id, axis) => unawaited(
                        _splitTerminalTab(id, axis, newSession: true)),
                      splitTargets: () => _tabOrder.arrange<String>([
                        for (final session in _visibleSessions) session.id,
                        for (final entry in _files.entries) entry.id,
                      ], (id) => id),
                      paneLabel: (id) =>
                          _files.find(id)?.title ??
                          _visibleSessions
                              .where((s) => s.id == id)
                              .firstOrNull
                              ?.host
                              .name ??
                          context.l10n.console,
                      paneStatus: (id) {
                        if (_files.find(id) != null) {
                          return context.l10n.fileManager;
                        }
                        final session = _visibleSessions
                            .where((s) => s.id == id)
                            .firstOrNull;
                        return session?.connected.value == true
                            ? context.l10n.connected
                            : session?.progress.isLoading == true
                            ? context.l10n.connecting
                            : context.l10n.notConnected;
                      },
                      terminalBuilder: (_, id) {
                        final file = _files.find(id);
                        if (file != null) {
                          return RemoteFileWorkspace(
                            key: ValueKey(file.id),
                            controller: file.controller,
                          );
                        }
                        final session = _visibleSessions
                            .where((s) => s.id == id)
                            .firstOrNull;
                        if (session == null) return const SizedBox.shrink();
                        if (session.desktop != null) {
                          return ExcludeFocus(
                            excluding: _selectedTabId != id,
                            child: _withLocalConnectProgress(
                              session,
                              DesktopView(
                                key: ValueKey(session.id),
                                session: session.desktop!,
                                onDetach:
                                    ApplicationWindows.instance.supported &&
                                        !session.isMoved
                                    ? () => unawaited(_detachTerminalTab(id))
                                    : null,
                                onOpenMonitorWindows:
                                    ApplicationWindows.instance.supported &&
                                        !session.isMoved
                                    ? () => unawaited(
                                        _openDesktopMonitorWindows(session))
                                    : null,
                              ),
                            ),
                          );
                        }
                        if (session.isTelnet) {
                          return _withLocalConnectProgress(session, SessionRecoveryOverlay(recovery: session.recovery, onClose: () => _closeTerminalTab(session.id), child: ExcludeFocus(
                            excluding: _selectedTabId != id,
                            child: TerminalContextMenu(
                              id: id,
                              canPaste: () => session.connected.value,
                              child: WallpaperTerminalBackdrop(
                              child: TerminalFontZoom(
                                terminal: session.terminal,
                                builder: (context, fontScale) => TerminalView(
                                  session.terminal,
                                  foregroundDecorator: TerminalKeywordHighlighter.instance,
                                  onLinkTap: showTerminalLink,
                                  onBeforePaste: (ctx, text) => confirmTerminalPaste(
                                    ctx,
                                    text,
                                    bracketedPasteActive:
                                        session.terminal.bracketedPasteMode,
                                  ),
                                  key: ValueKey('local_telnet_view_${session.id}'),
                                  autofocus: _selectedTabId == id,
                                  readOnly: !session.connected.value,
                                  hardwareKeyboardOnly: false,
                                  padding: TerminalToolsInset.padding(context),
                                  backgroundOpacity: wallpaperTerminalBackgroundOpacity(context,
                          ),
                                  textStyle: TerminalStyle(
                                    fontSize: _terminalFontSizeChoice.toDouble() * fontScale,
                                  ),
                                  theme: terminalColorThemeOf(
                                    context,
                                    _savedTerminalThemeChoice,
                                    usesWallpaper: true,
                                  ),
                                ),
                              ),
                            ),
                            ),
                          ),
                ),
              );
                        }
                        if (session.console != null) {
                          return ExcludeFocus(
                            excluding: _selectedTabId != id,
                            child: TerminalContextMenu(
                              id: id,
                              canPaste: () => session.connected.value,
                              child: WallpaperTerminalBackdrop(
                              child: TerminalFontZoom(
                                terminal: session.terminal,
                                builder: (context, fontScale) => TerminalView(
                                  session.terminal,
                                  foregroundDecorator: TerminalKeywordHighlighter.instance,
                                  onLinkTap: showTerminalLink,
                                  onBeforePaste: (ctx, text) => confirmTerminalPaste(
                                    ctx,
                                    text,
                                    bracketedPasteActive:
                                        session.terminal.bracketedPasteMode,
                                  ),
                                  autofocus: _selectedTabId == id,
                                  readOnly: !session.connected.value,
                                  padding: TerminalToolsInset.padding(context),
                                  backgroundOpacity: wallpaperTerminalBackgroundOpacity(context,
                      ),
                                  textStyle: TerminalStyle(
                                    fontSize: _terminalFontSizeChoice.toDouble() * fontScale,
                                  ),
                                  theme: terminalColorThemeOf(
                                    context,
                                    _savedTerminalThemeChoice,
                                    usesWallpaper: true,
                                  ),
                                ),
                              ),
                            ),
                            ),
                          );
                        }
                        if (session.connection == null) {
                          // SSH still loading (or a console that could not
                          // start): only the progress surface is shown.
                          return _withLocalConnectProgress(
                            session,
                            const SizedBox.expand(),
                          );
                        }
                        return _withLocalConnectProgress(session, SessionRecoveryOverlay(recovery: session.recovery, onClose: () => _closeTerminalTab(session.id), child: _LocalSshTerminalDialog(
                          key: session.viewKey,
                          session: session,
                          host: session.host,
                          connection: session.connection!,
                          repository: _repository!,
                          fontSize: _terminalFontSizeChoice,
                          theme: _savedTerminalThemeChoice,
                          shortcuts: _terminalShortcutBindings,
                          tools: _toolsWorkspace,
                          active: _selectedTabId == session.id,
                          visible: _selectedTabId != 'hosts' &&
                              (!FullscreenController.instance.enabled ||
                                  _selectedTabId == session.id),
                          onDisconnect: () => _disconnectTerminalSession(session.id),
                          onToolsChanged: () {
                            if (mounted) setState(() {});
                          },
                        ),
              ),
            );
                      },
                    ),
      ),
    );
    final currentTerminal = terminalSurface();
    final chromeSurface = _workspaceChromeSurface(context);
    final scaffold = Scaffold(
      resizeToAvoidBottomInset: !iosPhone,
      backgroundColor: iosPhone
          ? IosColors.of(context).groupedBackground
          : null,
      body: LayoutBuilder(
        builder: (context, body) => WallpaperStatusBar(
          // The iPhone shell's own bar runs under the status bar: no strip
          // above it, and the widget stays for a foldable's shell switch.
          backgroundColor: iosPhone ? null : chromeSurface.backgroundColor,
          terminalBackground: iosPhone
              ? null
              : chromeSurface.terminalBackground,
          child: SafeArea(
          top: !iosPhone,
          bottom: !iosPhone,
          left: !iosPhone,
          right: !iosPhone,
          child: DialogFrameLayer(
          controller: dialogFrames,
          child: Column(
            children: [
              if (!iosPhone)
                WorkspaceTabBar(
                  previewBuilder: _tabPreview,
                  onHoverTab: (id) => _tabPreviews.currentState?.hoverTab(id),
                  backgroundColor: chromeSurface.backgroundColor,
                  terminalBackground: chromeSurface.terminalBackground,
                  onDisconnect: (id) =>
                      unawaited(_disconnectTerminalSession(id)),
                  groups: _layout.groupedSessionIds,
                  groupSelections: _layout.retainedGroupSelections,
                  onUnsplit: _unsplitTerminalTab,
                  leading: _storageRecoveryRequired || widget.persistentMode
                      ? null
                      : IconButton(
                          key: const ValueKey('local_profile_exit'),
                          tooltip: context.l10n.exitLocalProfile,
                          onPressed: _busy ? null : _exit,
                          icon: const Icon(Icons.arrow_back),
                        ),
                  homeMenuActions: homeActions,
                  onToggleTools: activeSession?.connection != null
                      ? () => activeSession!.viewKey.currentState?.toggleTools()
                      : null,
                  onSearch: active == null || _storageRecoveryRequired
                      ? null
                      : () => unawaited(_openHostSearch()),
                  onOpenMcpSettings: active == null || _storageRecoveryRequired
                      ? null
                      : () {
                          if (_busy) return;
                          SettingsScaffold.requestSection('mcp');
                          setState(() {
                            _selectedTabId = 'hosts';
                            _workspace = _LocalWorkspace.preferences;
                          });
                        },
                  onSftp: (id) => unawaited(_openSessionFilesById(id)),
                  onScp: (id) => unawaited(
                    _openSessionFilesById(id, protocol: SshTransferProtocol.scp,
                        ),
                  ),
                  tabs: [
                    WorkspaceTab(
                      id: 'hosts',
                      title: context.l10n.home,
                      isHome: true,
                    ),
                    ..._tabOrder.arrange<WorkspaceTab>([
                      for (final session in _visibleSessions)
                        WorkspaceTab(
                          id: session.id,
                          title: session.host.name,
                          icon: hostSessionIcon(session.host.protocol),
                          host: session.console != null
                              ? _movedTabHost(session)
                              : _savedLocalHost(session.host),
                          isConnected: session.connected.value,
                          needsAttention: session.progress.question != null,
                          audio: session.desktop?.audio,
                          status: session.progress.question != null
                              ? context.l10n.connectProgressStageAwaitingUser
                              : session.progress.isLoading
                              ? context.l10n.terminalStateConnecting
                              : null,
                          canDisconnect:
                              session.console == null &&
                              session.desktop == null &&
                              (session.connected.value ||
                                  session.telnetState == 'connecting' ||
                                  session.progress.isLoading ||
                                  session.recovery?.automaticEnabled == true),
                          canOpenFiles:
                              session.connection != null ||
                              session.moved?.canOpenFiles == true,
                          canDetach:
                              !session.isMoved &&
                              ApplicationWindows.instance.supported &&
                              (session.desktop?.state == 'connected' ||
                                  (session.connected.value &&
                                      (session.connection != null ||
                                          session.telnet != null ||
                                          session.console != null))),
                              canMergeBack: session.tabMerge != null,
                        ),
                      for (final entry in _files.entries)
                        WorkspaceTab(
                          id: entry.id,
                          title: entry.title,
                          isConnected: true,
                          isFile: true,
                          fileController: entry.controller,
                          canDetach: supportsFilesWindows,
                        ),
                    ], (tab) => tab.id),
                  ],
                  selectedId: _selectedTabId,
                      windowOwner: _windowOwner,
                      onMergeBack: (id, {dropPosition}) {
                        final session = _visibleSessions
                            .where((s) => s.id == id)
                            .firstOrNull;
                        unawaited(
                          session?.tabMerge?.mergeBack(
                            viewPosition: dropPosition,
                          ),
                        );
                      },
                      onMergeHover: (id, position) {
                        final session = _visibleSessions
                            .where((s) => s.id == id)
                            .firstOrNull;
                        unawaited(session?.tabMerge?.hover(position));
                      },
                  onSelect: _selectTerminalTab,
                  onClose: _closeTerminalTab,
                  onReorder: _reorderTerminalTabs,
                  onSplit: (id, axis) => unawaited(_splitTerminalTab(id, axis)),
                  onDetach:
                      ApplicationWindows.instance.supported ||
                          supportsFilesWindows
                      ? _detachTerminalTab
                      : null,
                  onCopyLogin: (id) => unawaited(_copySessionLogin(id)),
                  onProperties: _terminalProperties,
                  onCloseOthers: _closeOtherTabs,
                  onDuplicate: (id) => unawaited(_duplicateWorkspaceTab(id)),
                  dragScope: _dragScope,
                  supportsNewWindow: supportsNewWindow,
                  onNewWindow: _newWindow,
                ),
              Expanded(
                child: WorkspacePreviewViewport(
                  key: _tabPreviews,
                  contentState: _tabPreviewState,
                  scope: active?.record.profileId,
                  selectedId: _selectedTabId,
                  tabIds: {
                    'hosts',
                    for (final tab in _visibleSessions) tab.id,
                    for (final file in _files.entries) file.id,
                  },
                  groups: _layout.groupedSessionIds,
                  pageBuilder: (previewId) {
                    if (iosPhone) {
                      return _iosPushStack(
                        context,
                        homeActions: homeActions,
                        activeSession: activeSession,
                        workspaceHeight: body.maxHeight,
                        home: homeSurface,
                        terminalChild: currentTerminal,
                        loadingBackground: chromeSurface.backgroundColor,
                        terminalBackground: chromeSurface.terminalBackground,
                      );
                    }
                    final shown = previewId ?? _selectedTabId;
                    final extraPane = previewId != null &&
                        shown != 'hosts' && !_layout.sessionIds.contains(shown);
                    return IndexedStack(
                      index: shown == 'hosts' ? 0 : extraPane ? 2 : 1,
                      children: [
                        homeSurface,
                        currentTerminal,
                        if (extraPane)
                          ExcludeFocus(child: terminalSurface(shown)),
                      ],
                    );
                  },
                ),
              ),
              if (!iosPhone && !terminalTouchKeyboardOnDemand)
                _sharedTerminalKeybar(activeSession, body.maxHeight),
              if (!iosPhone)
                AnimatedBuilder(
                  animation: sshTransferActivity,
                  builder: (_, _) {
                    final session = _sessions
                        .where((s) => s.id == _selectedTabId)
                        .firstOrNull;
                    return WorkspaceStatusBar(
                      status: active == null
                          ? context.l10n.localLocked
                          : widget.workspaceMode == WorkspaceMode.icloud
                          ? context.l10n.icloudMode
                          : context.l10n.localUnlocked,
                      detail: session == null
                          ? context.l10n.hostsAndSignInDetailsAre
                          : '${session.host.username.isEmpty ? '' : '${session.host.username}@'}${session.host.endpoint} · ${session.isTelnet ? '${context.l10n.telnetProtocolUnencrypted} · ' : ''}${session.connected.value ? context.l10n.connected : session.progress.isLoading ? context.l10n.connecting : context.l10n.disconnected}',
                      health: session != null && session.connected.value
                          ? sshConnectionHealthOf(session.connection)
                          : null,
                      onProbeHealth:
                          session != null &&
                              session.connected.value &&
                              session.connection != null
                          ? () => unawaited(
                              probeSshConnectionLiveness(session.connection,
                                  ),
                            )
                          : null,
                      sessionCount: _sessions
                          .where((s) => s.connected.value)
                          .length,
                      onProperties: session == null
                          ? null
                          : () => _terminalProperties(session.id),
                      transfer: sshTransferActivity.activeCount == 0
                          ? null
                          : Text(
                              sshTransferActivity.summary,
                              style: const TextStyle(fontSize: 11),
                            ),
                    );
                  },
                ),
              // Android: the one shared bar docks directly above the keyboard.
              if (!iosPhone && terminalTouchKeyboardOnDemand)
                _sharedTerminalKeybar(activeSession, body.maxHeight),
            ],
          ),
          ),
        ),
        ),
      ),
    );
    final searchTarget = toolsSession ?? _sessions.where((s) => s.connection != null && !s._closed).lastOrNull;
    return WorkspaceSearchShortcut(
      bindings: _terminalShortcutBindings,
      onToggle: searchTarget == null || active == null ? null : () {
        if (_selectedTabId == 'hosts' || searchTarget.viewKey.currentState == null) {
          _selectTerminalTab(searchTarget.id);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) searchTarget.viewKey.currentState?._openSearch();
          });
        } else {
          searchTarget.viewKey.currentState!.toggleSearchField();
        }
      },
      child: WallpaperTopSurface(
        backgroundColor: chromeSurface.backgroundColor,
        terminalBackground: chromeSurface.terminalBackground,
        child: iosPhone ? TooltipVisibility(visible: false, child: scaffold) : scaffold,
      ),
    );
  }

  /// The single keybar of the terminal workspace. Split panes share it; it
  /// always drives the selected SSH pane, so keys never reach another tab.
  Widget _sharedTerminalKeybar(
    _LocalTerminalSession? session,
    double workspaceHeight,
  ) {
    final view = session?.viewKey.currentState;
    if (_selectedTabId == 'hosts' ||
        session == null ||
        session._closed ||
        session.connection == null ||
        session.isTelnet ||
        session.console != null ||
        session.desktop != null) {
      return const SizedBox.shrink();
    }
    // The key bar types into this session: for the MCP ui_* tools it
    // belongs to that session's machine, like the pane.
    return McpUiScope.frame(
      session.id,
      child: TerminalKeybar(
      key: const ValueKey('local_shared_terminal_keybar'),
      terminal: session.terminal,
      terminalBackground: terminalColorThemeOf(
        context,
        _savedTerminalThemeChoice,
        usesWallpaper: true,
      ).background,
      // Reserve the same layout on the first frame of a tab switch, before
      // the new terminal view can supply its focus node.
      focusNode: view?.terminalFocus,
      readOnly: !session.connected.value,
      availablePaneHeight: workspaceHeight,
      ),
    );
  }

  // ---- R7 Home LEFT sidebar -------------------------------------------------

  /// R7-INTEGRATION(forwarding): after the forwarding branch merges, root
  /// changes this to `=> _buildSshForwardingPage;` (the State-owned
  /// `_sshForwardingController`/`_sshForwardingSource`). While null the
  /// destination is hidden (no fake page).
  Widget Function()? get _forwardingPageBuilder => _buildSshForwardingPage;

  Future<void> _oneClickImportTermius() async {
    final repository = _repository;
    if (repository == null) return;
    final generation = _beginOperation();
    if (generation < 0) return;
    try {
      final outcome = await runOneClickTermiusImport(
        context,
        certificates: const KeychainTermiusCertificateBridge(),
        target: LocalTermiusTransferTarget(
          repository,
          onChanged: () async {
            if (!_isCurrentOperation(generation) ||
                !identical(_repository, repository)) {
              return;
            }
            await _reloadHosts(generation);
            await _reloadCredentials(generation);
            await _reloadGroups(generation);
          },
        ),
      );
      if (!mounted || outcome == null || outcome.importedHosts == 0) return;
      _showMessage(
        currentL10n.r7ImportDone(outcome.importedHosts, outcome.createdGroups),
      );
    } finally {
      _finishOperation(generation);
    }
  }

  HomeSidebarAction? _termiusTransferAction() => HomeSidebarAction(
    id: 'local_termius_transfer',
    label: context.l10n.r7ImportMenuAction,
    icon: Icons.swap_horiz_outlined,
    enabled: !_busy && _repository != null,
    onSelected: _openTermiusTransfer,
  );

  Future<void> _openTermiusTransfer({bool allowLocalAppImport = false}) async {
    final repository = _repository;
    if (repository == null) return;
    final generation = _beginOperation();
    if (generation < 0) return;
    try {
      await showTermiusTransferDialog(
        context,
        allowLocalAppImport: allowLocalAppImport,
        certificates: const KeychainTermiusCertificateBridge(),
        target: LocalTermiusTransferTarget(
          repository,
          onChanged: () async {
            if (!_isCurrentOperation(generation) ||
                !identical(_repository, repository)) {
              return;
            }
            await _reloadHosts(generation);
            await _reloadCredentials(generation);
            await _reloadGroups(generation);
          },
        ),
      );
    } finally {
      _finishOperation(generation);
    }
  }

  Widget _termiusTransferSettingsCard() {
    final canTransfer = !_busy && _repository != null;
    return TermiusTransferSettingsCard(
      showOneClickImport: hasLocalTermiusInstallation(),
      onOneClickImport: canTransfer ? _oneClickImportTermius : null,
      onFileTransfer: canTransfer
          ? () => _openTermiusTransfer(allowLocalAppImport: true)
          : null,
    );
  }

  Widget _buildSessionLogs() {
    final book = _sessionLogs;
    if (book == null) return const Center(child: CircularProgressIndicator());
    return SessionLogsPage(book: book);
  }

  HomeDestination _homeDestinationFor(_LocalWorkspace workspace) =>
      switch (workspace) {
        _LocalWorkspace.hosts => HomeDestination.hosts,
        _LocalWorkspace.files => HomeDestination.files,
        _LocalWorkspace.groups => HomeDestination.groups,
        _LocalWorkspace.logs => HomeDestination.logs,
        _LocalWorkspace.forwarding => HomeDestination.forwarding,
        _LocalWorkspace.snippets => HomeDestination.snippets,
        _LocalWorkspace.credentials => HomeDestination.keychain,
        _LocalWorkspace.preferences => HomeDestination.settings,
      };

  void _selectHomeDestination(HomeDestination destination) {
    if (_busy) return;
    final next = switch (destination) {
      HomeDestination.hosts => _LocalWorkspace.hosts,
      HomeDestination.files => _LocalWorkspace.files,
      HomeDestination.groups => _LocalWorkspace.groups,
      HomeDestination.logs => _LocalWorkspace.logs,
      HomeDestination.forwarding => _LocalWorkspace.forwarding,
      HomeDestination.snippets => _LocalWorkspace.snippets,
      HomeDestination.keychain => _LocalWorkspace.credentials,
      HomeDestination.settings => _LocalWorkspace.preferences,
    };
    setState(() {
      _selectedTabId = 'hosts';
      _workspace = next;
    });
  }

  /// Wraps the Home body (only the Home surface, never terminal panes) with
  /// the LEFT navigation column once a Profile is unlocked.
  Widget _withHomeSidebar(UnlockedLocalProfile? active, Widget body) {
    if (active == null) return body;
    if (isIosPhone(context)) return _iosHomeShell(context, active);
    final termius = _termiusTransferAction();
    return AmbientCanvas(
      child: LayoutBuilder(
        builder: (context, constraints) => HomeSidebarFrame(
          layout: homeSidebarLayoutFor(constraints.maxWidth),
          selected: _workspace,
          sidebarBuilder: (context, layout, onToggle, onNavigate) => HomeSidebar(
            layout: layout,
            onToggle: onToggle,
            onNavigate: onNavigate,
            selected: _homeDestinationFor(_workspace),
            onSelect: _selectHomeDestination,
            destinations: [
              HomeDestination.hosts,
              HomeDestination.groups,
              if (!kIsWeb) HomeDestination.files,
              HomeDestination.logs,
              if (_forwardingPageBuilder != null) HomeDestination.forwarding,
              HomeDestination.snippets,
              HomeDestination.keychain,
              HomeDestination.settings,
            ],
            footerActions: [
              HomeSidebarAction(
                id: 'local_archive_import',
                label: context.l10n.importLocalEncryptedArchive,
                icon: Icons.upload_file_outlined,
                onSelected: _importLocalArchive,
                enabled: !_busy,
              ),
              HomeSidebarAction(
                id: 'local_archive_export',
                label: context.l10n.exportLocalEncryptedArchive,
                icon: Icons.download_outlined,
                onSelected: _exportLocalArchive,
                enabled: !_busy,
              ),
              ?termius,
            ],
          ),
          child: Column(
            children: [
              // Installed copies: a new version waits for a restart.
              if (AppUpdateController.instance case final appUpdate?
                  when _workspace == _LocalWorkspace.hosts)
                AppUpdateBanner(
                  controller: appUpdate,
                  openSessions: _openSessionCount,
                ),
              Expanded(child: body),
            ],
          ),
        ),
      ),
    );
  }

  /// Sessions that restarting the app would cut off.
  int _openSessionCount() => _sessions.where((session) {
    final state =
        session.desktop?.state ??
        session.telnetState ??
        (session.connected.value ? 'connected' : 'disconnected');
    return !session._closed && (state == 'connected' || state == 'connecting');
  }).length;

  Widget _buildStorageRecoveryPage() => Center(
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: appDialogWidth(context, 560)),
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Icon(Icons.storage_rounded, size: 40),
            const SizedBox(height: 16),
            Text(
              context.l10n.aLocalStorageWriteWasInterrupted,
              key: const ValueKey('local_storage_recovery_message'),
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyLarge,
            ),
            const SizedBox(height: 20),
            OutlinedButton.icon(
              key: const ValueKey('local_profile_reload'),
              onPressed: reloadApplication,
              icon: const Icon(Icons.refresh),
              label: Text(context.l10n.reloadPage),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _buildProfiles() {
    if (isIosPhone(context)) return _buildProfilesIos(context);
    return ListView(
    padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
    children: [
      Text(context.l10n.localProfile2, style: Theme.of(context).textTheme.headlineSmall,
        ),
      const SizedBox(height: 18),
      if (_catalogLoading)
        const Center(child: CircularProgressIndicator())
      else if (_profileListError != null)
        _ProfileListError(
          message: _profileListError!,
          onRetry: _catalogLoading
              ? null
              : () => _refreshProfiles(initial: true),
        )
      else ...[
        if (_profiles.isEmpty)
          _EmptyState(
            icon: Icons.lock_person_outlined,
            title: context.l10n.noLocalProfilesYet,
          )
        else ...[
          Text(context.l10n.chooseAProfileToUnlock, style: Theme.of(context).textTheme.titleMedium,
            ),
          const SizedBox(height: 8),
          ..._profiles.map(_profileTile),
          if (_selectedProfile != null) ...[
            const SizedBox(height: 8),
            if (_deviceManagedProfiles.contains(_selectedProfile!.profileId))
              Text(context.l10n.thisWorkspaceIsProtectedByThe)
            else
              PasswordField(
                fieldKey: const ValueKey('local_profile_unlock_password'),
                controller: _unlockPassword,
                autofillHints: const [AutofillHints.password],
                decoration: InputDecoration(
                  labelText: context.l10n.localProfileMasterPassword,
                  prefixIcon: const Icon(Icons.key_outlined),
                ),
                onSubmitted: (_) => _busy ? null : _unlockSelectedProfile(),
              ),
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.icon(
                key: const ValueKey('local_profile_unlock_button'),
                onPressed: _busy ? null : _unlockSelectedProfile,
                icon: const Icon(Icons.lock_open),
                label: Text(
                  _deviceManagedProfiles.contains(_selectedProfile!.profileId)
                      ? context.l10n.openLocalWorkspace
                      : context.l10n.unlockLocalProfile,
                ),
              ),
            ),
          ],
        ],
        const SizedBox(height: 26),
        Text(context.l10n.createNewProfile, style: Theme.of(context).textTheme.titleMedium,
          ),
        const SizedBox(height: 10),
        PasswordField(
          fieldKey: const ValueKey('local_profile_create_password'),
          controller: _createPassword,
          autofillHints: const [AutofillHints.newPassword],
          decoration: InputDecoration(
            labelText: context.l10n.masterPasswordAtLeast12Characters,
            prefixIcon: const Icon(Icons.password_outlined),
          ),
          onSubmitted: (_) => _busy ? null : _createProfile(),
        ),
        const SizedBox(height: 10),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton.icon(
            key: const ValueKey('local_profile_create_button'),
            onPressed: _busy ? null : _createProfile,
            icon: const Icon(Icons.add),
            label: Text(context.l10n.createAndUnlock),
          ),
        ),
        if (_busy) const LinearProgressIndicator(),
      ],
    ],
  );
  }

  Widget _profileTile(LocalProfileRecord profile) {
    final selected = _selectedProfile?.profileId == profile.profileId;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        key: ValueKey('local_profile_${profile.profileId}'),
        selected: selected,
        leading: Icon(
          selected ? Icons.radio_button_checked : Icons.lock_outline,
          color: selected ? context.palette.lime : context.palette.muted,
        ),
        title: Text(context.l10n.localProfileSubstring2(profile.profileId.substring(0, 8),
          ),
        ),
        subtitle: Text(
          context.l10n.createdFormatdate(
            MaterialLocalizations.of(context).formatShortDate(profile.createdAt),
          ),
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: _busy
            ? null
            : () => setState(() {
                _selectedProfile = profile;
                _unlockPassword.clear();
                _pageError = null;
              }),
      ),
    );
  }

  /// The Hosts page, or with [files] Home "Files": the same page for SSH
  /// Hosts only, without what only terminals use (adding Hosts, local
  /// shells, window sets, group connects, typed connect commands); a card
  /// asks SFTP or SCP and opens the Host's files.
  Widget _buildHosts(UnlockedLocalProfile profile, {bool files = false}) =>
      ListenableBuilder(
        listenable: HostSortController.instance,
        builder: (context, _) => _buildSortedHosts(profile, files: files),
      );

  Widget _buildSortedHosts(
    UnlockedLocalProfile profile, {
    required bool files,
  }) {
    final search = files ? _filesSearch : _homeSearch;
    final query = search.text.trim().toLowerCase();
    final groupLabels = hostSearchGroupLabels(
      _groups.map((entry) => entry.group),
    );
    QuickConnectRequest? command;
    if (!files) {
      try {
        command = QuickConnectRequest.parse(search.text);
      } on FormatException {
        // HostSearchField displays syntax guidance while typing.
      }
    }
    // Files need SSH: the files mode lists the Hosts that offer it, as their
    // SSH views.
    final candidates = files ? _sshHosts : _hosts;
    final hosts = HostSortController.instance.sorted(
      candidates
          .where(
            // A typed command matches a Host by any of its protocols.
            (host) => command != null
                ? command.matches(host)
                : '${host.name} ${host.address} ${host.endpoints.map((endpoint) => endpoint.username).join(' ')} ${host.tags.join(' ')} ${groupLabels[host.groupId] ?? ''}'
                      .toLowerCase()
                      .contains(query),
          )
          .toList(),
      scope: localHostSortScope(profile.record.profileId),
    );
    return Column(
      // Hosts and Files do not share a search field or a scroll position.
      key: ValueKey(files ? 'local_files_page' : 'local_hosts_page'),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
          child: LayoutBuilder(
            builder: (context, constraints) => Row(
              children: [
                Expanded(
                  child: HostSearchField(
                    fieldKey: ValueKey(
                      files ? 'local_files_search' : 'local_home_search',
                    ),
                    controller: search,
                    captureTyping: true,
                    active: _selectedTabId == 'hosts',
                    quickConnect: !files,
                    hintText: files ? context.l10n.filesSearchHint : null,
                    onChanged: (_) => setState(() {}),
                    onConnect: (request) => unawaited(_quickConnect(request)),
                    onSearchSubmitted: hosts.isEmpty
                        ? null
                        : files
                        ? () => unawaited(_chooseHostFiles(hosts.first))
                        : () => unawaited(_connectLocalHost(hosts.first)),
                  ),
                ),
                const SizedBox(width: 8),
                HostSortMenu(compact: constraints.maxWidth < 600),
              ],
            ),
          ),
        ),
        if (!files)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
            child: HomeAddSharingRow(
              idPrefix: 'local',
              enabled: !_busy,
              onAddHost: _addHost,
              onLaunchShell: (launch) => _openConsole(shell: launch),
              onSerialConsole: _quickConnect,
              // A local Profile has no Vault members or presence: show the
              // truthful local-only indicator, never other users.
              sharing: HomeSharingCluster(
                idPrefix: 'local',
                snapshot: const HomeSharingSnapshot.local(),
                onOpenDetails: () =>
                    unawaited(showHomeLocalSharingDetails(context)),
              ),
            ),
          ),
        if (!files)
          WindowCombinationsStrip(
            key: ValueKey('local-combinations-${profile.record.profileId}'),
            load: _loadWindowCombinations,
            open: _openWindowCombination,
            busy: _openingCombination,
            remove: (recipe) async {
              try {
                await _changeWindowCombinations(
                  (values) => values.where((r) => r.id != recipe.id).toList(),
                );
              } catch (_) {
                _showError(currentL10n.couldntDeleteTheWindowSet);
              }
            },
          ),
        if (_groups.isNotEmpty && !files)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
              child: Row(
                children: [
                  for (final group in _groups)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: 6),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          ActionChip(
                            key: ValueKey('local_host_group_${group.id}'),
                            backgroundColor: context.palette.groupFill(
                              group.color,
                            ),
                            avatar: Icon(
                              Icons.folder_outlined,
                              size: 16,
                              color: _busy || kIsWeb
                                  ? null
                                  : context.palette.groupForeground(
                                      group.color,
                                      context.palette.groupFill(group.color),
                                    ),
                            ),
                            label: Text(group.name),
                            onPressed: _busy || kIsWeb
                                ? null
                                : () => _connectGroup(group),
                          ),
                          _groupMenu(group),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        if (kIsWeb) _WebLocalVaultSshNotice(onReturnToWorkspace: _exit),
        if (_busy) const LinearProgressIndicator(),
        if (_hostListError != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
            child: Semantics(
              liveRegion: true,
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _hostListError!,
                      key: const ValueKey('local_host_list_error'),
                      style: TextStyle(color: context.palette.orange),
                    ),
                  ),
                  TextButton.icon(
                    key: const ValueKey('local_host_list_retry'),
                    onPressed: _busy ? null : _retryHostList,
                    icon: const Icon(Icons.refresh),
                    label: Text(context.l10n.retryRefresh),
                  ),
                ],
              ),
            ),
          ),
        Expanded(
          child: files && candidates.isEmpty
              ? _EmptyState(
                  key: const ValueKey('local_files_no_ssh_hosts'),
                  icon: Icons.folder_open_outlined,
                  title: context.l10n.filesNoSshHosts,
                  description: context.l10n.filesNoSshHostsBody,
                  action: FilledButton.icon(
                    key: const ValueKey('local_files_show_hosts'),
                    onPressed: () =>
                        _selectHomeDestination(HomeDestination.hosts),
                    icon: const Icon(Icons.dns_outlined),
                    label: Text(context.l10n.hosts),
                  ),
                )
              : _hosts.isEmpty
              ? _EmptyState(
                  icon: Icons.dns_outlined,
                  title: context.l10n.noHostsYet,
                  description: context.l10n.addHostDetailsToStoreThem,
                )
              : hosts.isEmpty
              ? Center(child: Text(context.l10n.noMatchingHosts))
              : LayoutBuilder(
                  builder: (context, constraints) {
                    final metrics = HostCardMetrics.of(context);
                    const padding = EdgeInsets.fromLTRB(20, 8, 20, 24);
                    final grid =
                        _hostGrid &&
                        constraints.maxWidth - padding.horizontal >= 360;
                    return GridView.builder(
                      key: ValueKey(
                        files ? 'local_files_list' : 'local_host_list',
                      ),
                      padding: padding,
                      gridDelegate: grid
                          ? metrics.gridDelegate(
                              constraints.maxWidth - padding.horizontal,
                            )
                          : SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: 1,
                              mainAxisExtent: metrics.extent(withMeta: false),
                              crossAxisSpacing: HostCardMetrics.spacing,
                              mainAxisSpacing: HostCardMetrics.spacing,
                            ),
                      itemCount: hosts.length,
                      itemBuilder: (_, index) =>
                          // The card stands for this Host for the MCP
                          // ui_* tools (AI access follows its policy).
                          McpUiScope.host(
                            hosts[index].id,
                            child: _hostTile(
                              hosts[index],
                              metrics,
                              showMeta: grid,
                              onTap: files
                                  ? () => unawaited(
                                      _chooseHostFiles(hosts[index]),
                                    )
                                  : null,
                            ),
                          ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  /// The menu of a Host card. A card of the Files page shows the Host's SSH
  /// view; its menu is still the whole Host's. [openWith] false leaves out
  /// "Open with" (the iPhone host row adds those itself).
  List<WorkspaceAction> _hostActions(HostRecord shown, {bool openWith = true}) {
    final host = shown.canonical;
    final ssh = host.tryForProtocol(HostProtocol.ssh);
    return [
      if (!kIsWeb) ...[
        WorkspaceAction(
          'local_host_connect',
          context.l10n.connectDirectFromThisDevice,
          hostSessionIcon(host.protocol),
          () => _connectLocalHost(host),
          enabled: !_busy,
        ),
        // The Host's other protocols; a plain click opens the default.
        if (openWith)
          for (final protocol in host.protocols.skip(1))
            WorkspaceAction(
              'local_host_open_${protocol.name}',
              context.l10n.mpLocalOpenWith(protocol.label),
              hostSessionIcon(protocol),
              () => _connectLocalHost(host.forProtocol(protocol)),
              enabled: !_busy,
            ),
      ],
      if (!kIsWeb && ssh != null) ...[
        WorkspaceAction(
          'local_host_sftp',
          context.l10n.sftpFileManager,
          Icons.folder_open_outlined,
          () => _openHostFiles(ssh),
          enabled: !_busy,
        ),
        WorkspaceAction(
          'local_host_scp_upload',
          context.l10n.scpFileManager,
          Icons.upload_file_outlined,
          () => _openHostFiles(ssh, protocol: SshTransferProtocol.scp),
          enabled: !_busy,
        ),
      ],
      if (ssh != null)
        WorkspaceAction(
          'local_host_port_forwarding',
          context.l10n.portForwarding,
          Icons.hub_outlined,
          () => _openPortForwarding(ssh, session: _uniqueLiveSessionFor(ssh)),
          enabled: !_busy,
        ),
      if (_mergeableHostIds.contains(host.id))
        WorkspaceAction(
          'local_host_merge',
          context.l10n.mpLocalMergeHosts,
          Icons.merge_type,
          () => _mergeHosts(host),
          enabled: !_busy,
        ),
      WorkspaceAction(
        'local_host_edit',
        context.l10n.edit,
        Icons.edit_outlined,
        () => _editHost(host),
        enabled: !_busy,
      ),
      WorkspaceAction(
        'local_host_properties',
        context.l10n.properties,
        Icons.info_outline,
        () => showHostProperties(context, host),
      ),
      WorkspaceAction(
        'local_host_delete',
        context.l10n.delete,
        Icons.delete_outline,
        () => _deleteHost(host),
        enabled: !_busy,
        destructive: true,
      ),
    ];
  }

  /// [onTap] replaces connecting (Home "Files" asks SFTP or SCP instead);
  /// the menus keep their actions.
  Widget _hostTile(
    HostRecord host,
    HostCardMetrics metrics, {
    required bool showMeta,
    VoidCallback? onTap,
  }) {
    final palette = context.palette;
    // An outline-free block on the canvas; hover/press lift its fill. The
    // icon tile's corner is concentric with the card's.
    final cardShape = HostCardMetrics.cardShape(context);
    final tone = palette.hostTone(host);
    final cardPadding = HostCardMetrics.padding.copyWith(right: 4);
    final subtitle = HostCardText(
      '${host.username}@${host.endpoint}',
      strutStyle: metrics.subtitleTextStrut,
      style: TextStyle(
        color: palette.muted,
        fontSize: metrics.subtitleTextSize,
      ),
    );
    // A Host with several protocols lists them, the default first; each
    // opens the Host with that protocol. Files cards open files instead.
    final Widget? protocols = host.isMultiProtocol && onTap == null
        ? FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: HostProtocolBadges(
              key: ValueKey('local_host_protocols_${host.id}'),
              host: host,
              dense: true,
              onOpen: _busy || kIsWeb
                  ? null
                  : (protocol) => unawaited(
                      _connectLocalHost(host.forProtocol(protocol)),
                    ),
            ),
          )
        : null;
    final tags = host.tags.isEmpty
        ? null
        : Text(
            host.tags.join(' · '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            strutStyle: metrics.metaTextStrut,
            style: TextStyle(
              color: palette.muted,
              fontSize: metrics.metaTextSize,
            ),
          );
    final tileContent = InkWell(
      key: ValueKey('local_host_${host.id}'),
      customBorder: cardShape,
      overlayColor: HostCardMetrics.overlayColor(context),
      onTap: _busy || kIsWeb
          ? null
          : () {
              AppleHaptics.light(context);
              if (onTap != null) {
                onTap();
              } else {
                _connectLocalHost(host);
              }
            },
      onSecondaryTapDown: (event) => showWorkspaceContextMenu(
        context,
        event.globalPosition,
        _hostActions(host),
      ),
      child: Padding(
        padding: cardPadding,
        child: HostCardContent(
            header: Row(
              key: ValueKey('local_host_header_${host.id}'),
              children: [
                DecoratedBox(
                  decoration: HostCardMetrics.iconBadgeDecoration(
                    context,
                    tone,
                    radius: metrics.iconTileRadius(
                      context,
                      leading: cardPadding.left,
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(HostCardMetrics.iconPadding),
                    child: HostSystemIcon(
                      host: host,
                      fallbackColor: tone,
                      size: metrics.glyphSize,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      HostCardText(
                        host.name,
                        strutStyle: metrics.titleTextStrut,
                        style: TextStyle(
                          fontSize: metrics.titleTextSize,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: HostCardMetrics.titleGap),
                      // The default protocol's endpoint. A list row has no
                      // second line: the protocols follow the endpoint.
                      if (protocols != null && !showMeta)
                        Row(
                          children: [
                            Flexible(child: subtitle),
                            const SizedBox(width: 6),
                            Flexible(child: protocols),
                          ],
                        )
                      else
                        subtitle,
                    ],
                  ),
                ),
                WorkspaceOverflowMenu(
                  tooltip: context.l10n.hostActions,
                  actions: _hostActions(host),
                  borderRadius: BorderRadius.circular(
                    AppDensity.of(context).radiusMd,
                  ),
                  child: SizedBox.square(
                    dimension: metrics.buttonExtent,
                    child: const Icon(Icons.more_horiz, size: 18),
                  ),
                ),
              ],
            ),
            // The second row exists only for a Host that has tags or
            // several protocols (shown first).
            meta: !showMeta
                ? null
                : protocols == null
                ? tags
                : Row(
                    children: [
                      Flexible(child: protocols),
                      if (tags != null) ...[
                        const SizedBox(width: 8),
                        Expanded(child: tags),
                      ],
                    ],
                  ),
        ),
      ),
    );
    return Card(
      clipBehavior: Clip.antiAlias,
      margin: EdgeInsets.zero,
      color: HostCardMetrics.cardFill(context),
      shape: cardShape,
      child: tileContent,
    );
  }

  /// Home "Keychain": central keys/certificates/passwords of this Profile.
  /// Hosts keep their direct per-host sign-in; this page manages the shared
  /// Credential records hosts and groups reference.
  Widget _buildCredentials(UnlockedLocalProfile profile) {
    List<String> usedBy(String id) => [
      for (final host in _hosts)
        if (host.credentialId == id) host.name,
      for (final group in _groups)
        if (group.defaultCredentialId == id) context.l10n.groupName(group.name),
    ];
    return _scrollWhenShort(
      KeychainPage(
      entries: [
        for (final credential in _credentials)
          KeychainEntry(
            id: credential.id,
            name: credential.name,
            username: credential.username,
            kind: credential.kind,
            keyFingerprint: credential.fingerprint,
            certificate: credential.certificate,
            usedBy: usedBy(credential.id),
          ),
      ],
      canWrite: true,
      busy: _busy,
      error: _credentialListError,
      onRetry: _busy ? null : _retryCredentialList,
      addButtonKey: const ValueKey('local_credential_add'),
      rowKeyPrefix: 'local_credential_',
      emptyText: context.l10n.noCredentialsYet,
      onAdd: _addCredential,
      onEdit: (entry) {
        final summary = _credentials
            .where((item) => item.id == entry.id)
            .firstOrNull;
        if (summary != null) unawaited(_editCredential(summary));
      },
      onDelete: (entry) {
        final summary = _credentials
            .where((item) => item.id == entry.id)
            .firstOrNull;
        if (summary != null) unawaited(_deleteCredential(summary));
      },
      footer: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        child: OutlinedButton.icon(
          key: const ValueKey('local_profile_lock_button'),
          onPressed: _busy ? null : _lockProfile,
          icon: const Icon(Icons.lock_outline),
          label: Text(context.l10n.lockAndReturnToProfiles),
        ),
      ),
      ),
    );
  }

  List<(LocalGroupRecord, int)> _flattenGroups() {
    final children = <String?, List<LocalGroupRecord>>{};
    for (final group in _groups) {
      children.putIfAbsent(group.parentId, () => []).add(group);
    }
    for (final siblings in children.values) {
      siblings.sort(
        (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
      );
    }
    final result = <(LocalGroupRecord, int)>[];
    final visited = <String>{};
    void visit(String? parentId, int depth) {
      for (final group in children[parentId] ?? const <LocalGroupRecord>[]) {
        if (!visited.add(group.id)) continue;
        result.add((group, depth));
        visit(group.id, depth + 1);
      }
    }

    visit(null, 0);
    // Authenticated repository validation should make this unreachable. Keep
    // malformed legacy data visible rather than silently hiding records.
    for (final group in _groups) {
      if (visited.add(group.id)) result.add((group, 0));
    }
    return result;
  }

  String _groupParentLabel(LocalGroupRecord group) {
    final parentId = group.parentId;
    if (parentId == null) return context.l10n.topLevelGroup;
    final parent = _groups.where((item) => item.id == parentId).firstOrNull;
    return parent == null ? context.l10n.parentMissing : context.l10n.parentName(parent.name);
  }

  Widget _buildSnippets(UnlockedLocalProfile profile) => _scrollWhenShort(
    Column(
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
        child: SizedBox(
          width: double.infinity,
          // The button drops below the title when both do not fit on a line.
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            runSpacing: 8,
            children: [
              Text(
                context.l10n.snippets,
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              FilledButton.icon(
                key: const ValueKey('local_snippet_add'),
                onPressed: _busy ? null : _addSnippet,
                icon: const Icon(Icons.add),
                label: Text(context.l10n.addSnippet),
              ),
            ],
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Text(
            context.l10n.localModeOnlyManagesEncryptedSnippets,
            key: const ValueKey('local_snippet_execution_notice'),
          ),
        ),
      ),
      if (_busy) const LinearProgressIndicator(),
      if (_snippetListError != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
          child: Semantics(
            liveRegion: true,
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    _snippetListError!,
                    key: const ValueKey('local_snippet_list_error'),
                    style: TextStyle(color: context.palette.orange),
                  ),
                ),
                TextButton.icon(
                  key: const ValueKey('local_snippet_list_retry'),
                  onPressed: _busy ? null : _retrySnippetList,
                  icon: const Icon(Icons.refresh),
                  label: Text(context.l10n.retryRefresh),
                ),
              ],
            ),
          ),
        ),
      Expanded(
        child: _snippetListError != null
            ? const SizedBox.shrink()
            : _snippets.isEmpty
            ? _EmptyState(
                icon: Icons.code_rounded,
                title: context.l10n.noSnippetsYet,
                description: context.l10n.addAScriptOrAStructured,
              )
            : ListView.separated(
                key: const ValueKey('local_snippet_list'),
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                itemCount: _snippets.length,
                separatorBuilder: (_, _) => const SizedBox(height: 8),
                itemBuilder: (context, index) {
                  final snippet = _snippets[index];
                  final modeLabel =
                      snippet.executionMode == SnippetExecutionMode.script
                      ? context.l10n.scriptShell(snippet.shell)
                      : context.l10n.structuredBashCommand;
                  final tags = snippet.tags.isEmpty
                      ? ''
                      : ' · ${snippet.tags.join(', ')}';
                  return Card(
                    child: ListTile(
                      key: ValueKey('local_snippet_${snippet.id}'),
                      leading: const CircleAvatar(
                        child: Icon(Icons.code_rounded),
                      ),
                      title: Text(snippet.title),
                      subtitle: Text('$modeLabel$tags'),
                      onTap: _busy ? null : () => _editSnippet(snippet),
                      trailing: PopupMenuButton<String>(
                        popUpAnimationStyle: AppMotion.menuStyle(context),
                        enabled: !_busy,
                        tooltip: context.l10n.snippetActionsTitle(snippet.title,
                        ),
                        icon: Icon(appMoreIcon(context)),
                        onSelected: (value) {
                          if (value == 'edit') {
                            unawaited(_editSnippet(snippet));
                          }
                          if (value == 'delete') {
                            unawaited(_deleteSnippet(snippet));
                          }
                        },
                        itemBuilder: (_) => [
                          appMenuItem(context,value: 'edit', child: Text(context.l10n.editSnippet),
                          ),
                          appMenuItem(
                            context,
                            value: 'delete',
                            child: Text(context.l10n.deleteSnippet),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: OutlinedButton.icon(
          key: const ValueKey('local_profile_lock_button'),
          onPressed: _busy ? null : _lockProfile,
          icon: const Icon(Icons.lock_outline),
          label: Text(context.l10n.lockAndReturnToProfiles),
        ),
      ),
    ],
    ),
  );

  Widget _buildPreferences() => SettingsScaffold(
    key: const ValueKey('local_profile_preferences'),
    sections: [
      SettingsSection(
        id: 'workspace',
        title: context.l10n.workspace,
        icon: Icons.dashboard_outlined,
        builder: (sectionContext) => isIosPhone(sectionContext)
            ? _iosWorkspaceSectionBody(sectionContext)
            : SettingsCards(
          children: [
            const SettingsCard(child: AppLanguageSettings()),
            ScopedWorkspaceModeSettings(onSwitch: _exit),
            if (widget.workspaceMode == WorkspaceMode.icloud &&
                widget.icloudSync != null)
              ICloudSyncSettingsCard(controller: widget.icloudSync!),
            const SettingsCard(child: TabDuplicateSetting()),
            if (RdpAcceleration.supported)
              const SettingsCard(child: RdpAccelerationSetting()),
            SettingsCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  DropdownButtonFormField<_LocalWorkspace>(
                    borderRadius: dropdownRadius(context),
                    key: const ValueKey('local_default_section_dropdown'),
                    isExpanded: true,
                    initialValue: _defaultSectionChoice,
                    decoration: InputDecoration(labelText: context.l10n.defaultWorkspace,
                          ),
                    items: [
                      DropdownMenuItem(
                        value: _LocalWorkspace.hosts,
                        child: Text(context.l10n.hosts),
                      ),
                      DropdownMenuItem(
                        value: _LocalWorkspace.credentials,
                        child: Text(context.l10n.credentials),
                      ),
                      DropdownMenuItem(
                        value: _LocalWorkspace.groups,
                        child: Text(context.l10n.groups),
                      ),
                      DropdownMenuItem(
                        value: _LocalWorkspace.snippets,
                        child: Text(context.l10n.snippet),
                      ),
                    ],
                    onChanged: _busy || _preferenceLoadError != null
                        ? null
                        : (value) {
                            if (value == null) return;
                            setState(() => _defaultSectionChoice = value);
                          },
                  ),
                  if (_preferenceLoadError != null) ...[
                    const SizedBox(height: 12),
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        _preferenceLoadError!,
                        key: const ValueKey('local_preference_load_error',
                              ),
                        style: TextStyle(color: context.palette.orange),
                      ),
                    ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        key: const ValueKey('local_preference_retry'),
                        onPressed: _busy
                            ? null
                            : _retryDefaultSectionPreference,
                        icon: const Icon(Icons.refresh),
                        label: Text(context.l10n.retryReading),
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: FilledButton.icon(
                      key: const ValueKey('local_preference_save'),
                      onPressed: _busy || _preferenceLoadError != null
                          ? null
                          : _saveDefaultSectionPreference,
                      icon: const Icon(Icons.save_outlined),
                      label: Text(context.l10n.saveDefaultWorkspace),
                    ),
                  ),
                  if (_busy) ...[
                    const SizedBox(height: 12),
                    const LinearProgressIndicator(),
                  ],
                ],
              ),
            ),
            Card(
              child: ListTile(
                key: const ValueKey('local_profile_credentials_toggle'),
                title: Text(context.l10n.legacySharedCredentials),
                subtitle: Text(context.l10n.passwordsAndKeysForNewHosts),
                trailing: const Icon(Icons.chevron_right),
                onTap: () =>
                    setState(() => _workspace = _LocalWorkspace.credentials,
                      ),
              ),
            ),
          ],
        ),
      ),
      SettingsSection(
        id: accountSettingsSectionId,
        title: context.l10n.accountSettingsTitle,
        icon: Icons.account_circle_outlined,
        builder: (_) => LocalAccountSettingsPanel(onSignIn: _exit),
      ),
      SettingsSection(
        id: 'security',
        title: context.l10n.localProfilePassword,
        icon: Icons.shield_outlined,
        builder: (sectionContext) => isIosPhone(sectionContext)
            ? _iosPasswordSectionBody(sectionContext)
            : Align(
          alignment: AlignmentDirectional.centerStart,
          child: OutlinedButton.icon(
            key: const ValueKey('local_profile_change_password'),
            onPressed: _busy ? null : _openLocalPasswordDialog,
            icon: const Icon(Icons.password_rounded),
            label: Text(
              _deviceManagedProfiles.contains(_activeProfile?.record.profileId)
                  ? sectionContext.l10n.setLocalProfilePassword
                  : sectionContext.l10n.changeLocalProfilePassword,
            ),
          ),
        ),
      ),
      SettingsSection(
        id: 'mcp',
        title: 'AI / MCP',
        icon: Icons.hub_outlined,
        // Never reachable through MCP itself (ui_* tools): an AI client
        // must not be able to change its own authorization.
        builder: (_) => const McpUiProtected(child: McpSettingsPanel()),
      ),
      // Device-level items only: a local profile has no remote access. An
      // iPhone or iPad app has no background service or start at login.
      if (kIsWeb || Theme.of(context).platform != TargetPlatform.iOS)
      SettingsSection(
        id: remoteAccessSettingsSectionId,
        title: context.l10n.remoteAccessSettingsLocalTitle,
        icon: Icons.settings_remote_outlined,
        builder: (_) =>
            const McpUiProtected(child: RemoteAccessSettingsView()),
      ),
      if (AppUpdateController.instance case final appUpdate?)
        SettingsSection(
          id: 'updates',
          title: context.l10n.appUpdateSettingsTitle,
          icon: Icons.system_update_alt_rounded,
          builder: (_) => SettingsCards(
            children: [
              AppUpdateSettingsCard(
                controller: appUpdate,
                openSessions: _openSessionCount,
              ),
            ],
          ),
        ),
      SettingsSection(
        id: settingsThemeSectionId,
        title: context.l10n.settingsThemeTitle,
        icon: Icons.palette_outlined,
        builder: (_) => SettingsCards(
          children: [
            const SettingsCard(child: AppThemeSettings()),
            if (appAnimationsOffered)
              const SettingsCard(child: AppAnimationsSetting()),
            const SettingsCard(child: WallpaperSettings()),
          ],
        ),
      ),
      SettingsSection(
        id: 'terminal',
        title: context.l10n.terminal,
        icon: Icons.terminal_rounded,
        builder: (sectionContext) => isIosPhone(sectionContext)
            ? _iosTerminalSectionBody(sectionContext)
            : SettingsCards(
          children: [
            if (_preferenceLoadError != null) _preferenceLoadErrorCard(),
            SettingsCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(context.l10n.terminalFontSize, style: Theme.of(context).textTheme.titleMedium,
                        ),
                  const SizedBox(height: 8),
                  DropdownButtonFormField<int>(
                    borderRadius: dropdownRadius(context),
                    key: const ValueKey('local_terminal_font_size_dropdown',
                          ),
                          initialValue: _terminalFontSizeChoice,
                          decoration: InputDecoration(
                            labelText: context.l10n.terminalFontSize2,
                          ),
                    items:
                        (VaultPreferenceRecord.supportedTerminalFontSizes
                                .toList()
                              ..sort())
                            .map(
                              (size) => DropdownMenuItem<int>(
                                value: size,
                                child: Text('$size px'),
                              ),
                            )
                            .toList(growable: false),
                    onChanged: _busy || _preferenceLoadError != null
                        ? null
                        : (value) {
                            if (value == null) return;
                            setState(() => _terminalFontSizeChoice = value,
                                  );
                          },
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: FilledButton.icon(
                      key: const ValueKey('local_terminal_font_size_save',
                            ),
                      onPressed:
                          _busy ||
                              _preferenceLoadError != null ||
                              !_terminalFontSizeDirty
                          ? null
                          : _saveTerminalFontSizePreference,
                      icon: const Icon(Icons.save_outlined),
                      label: Text(context.l10n.saveTerminalFontSize),
                    ),
                  ),
                  const SizedBox(height: 18),
                ],
              ),
            ),
            SettingsCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(context.l10n.terminalTheme, style: Theme.of(context).textTheme.titleMedium,
                        ),
                  const SizedBox(height: 8),
                  TerminalSyncedThemeSelector(
                    key: const ValueKey('local_terminal_theme_dropdown'),
                    selected: _terminalThemeChoice,
                    persisted: _savedTerminalThemeChoice,
                    onSelected: _busy || _preferenceLoadError != null
                        ? null
                        : (value) =>
                              setState(() => _terminalThemeChoice = value,
                                ),
                  ),
                  const SizedBox(height: 10),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: FilledButton.icon(
                      key: const ValueKey('local_terminal_theme_save'),
                      onPressed:
                          _busy ||
                              _preferenceLoadError != null ||
                              !_terminalThemeDirty
                          ? null
                          : _saveTerminalThemePreference,
                      icon: const Icon(Icons.save_outlined),
                      label: Text(context.l10n.saveTerminalTheme),
                    ),
                  ),
                  const SizedBox(height: 18),
                ],
              ),
            ),
            SettingsCard(
              child: TerminalPaletteGallery(synced: _savedTerminalThemeChoice,
                    ),
            ),
            const SettingsCard(child: TerminalScrollbackSetting()),
            SettingsCard(
              semanticContainer: false,
              child: TerminalKeywordHighlightSettings(
                synced: _savedTerminalThemeChoice,
              ),
            ),
          ],
        ),
      ),
      SettingsSection(
        id: 'connections',
        title: context.l10n.settingsConnectionsTitle,
        icon: Icons.cable_outlined,
        builder: (_) => const SettingsCards(
          children: [
            SettingsCard(child: SessionReconnectSetting()),
            SettingsCard(child: SshKeepaliveSetting()),
          ],
        ),
      ),
      if (remoteDesktopSettingsAvailable(Theme.of(context).platform))
        SettingsSection(
          id: 'remote-desktop',
          title: context.l10n.remoteDesktop,
          icon: AtermiusIcons.remoteDesktop,
          builder: (_) => const SettingsCard(child: DesktopKeyboardSettings()),
        ),
      // An iPad keeps them for its hardware keyboard.
      if (!isIosPhone(context))
      SettingsSection(
        id: settingsShortcutsSectionId,
        title: context.l10n.settingsThemeShortcutsTitle,
        icon: Icons.keyboard_outlined,
        builder: (_) => SettingsCards(
          children: [
            if (_preferenceLoadError != null) _preferenceLoadErrorCard(),
            SettingsCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(context.l10n.terminalShortcuts, style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 6),
                  Text(context.l10n.useTheModAltAndShift),
                  const SizedBox(height: 8),
                  TerminalShortcutEditor(
                    controllers: _terminalShortcutControllers,
                    fieldKey: (action) =>
                        ValueKey('local_terminal_shortcut_${action.name}'),
                    enabled: !_busy && _preferenceLoadError == null,
                    onChanged: () => setState(() {}),
                  ),
                  const SizedBox(height: 8),
                  if (_terminalShortcutDraft == null)
                    Text(
                      context.l10n.invalidShortcutUseSupportedLetterDigit,
                      key: const ValueKey(
                        'local_terminal_shortcuts_validation_error',
                      ),
                      style: TextStyle(color: context.palette.red),
                    ),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(
                        key: const ValueKey('local_terminal_shortcuts_save'),
                        onPressed:
                            _busy ||
                                _preferenceLoadError != null ||
                                _terminalShortcutDraft == null ||
                                !_terminalShortcutsDirty
                            ? null
                            : _saveTerminalShortcutsPreference,
                        icon: const Icon(Icons.save_outlined),
                        label: Text(context.l10n.saveShortcuts),
                      ),
                      TextButton.icon(
                        key: const ValueKey(
                          'local_terminal_shortcuts_restore_defaults',
                        ),
                        onPressed: _busy || _preferenceLoadError != null
                            ? null
                            : () {
                                setState(() {
                                  _terminalShortcutBindings =
                                      TerminalShortcutBindings.defaults;
                                  for (final action
                                      in TerminalShortcutAction.values) {
                                    _terminalShortcutControllers[action]!.text =
                                        TerminalShortcutBindings.defaults
                                            .chordFor(action);
                                  }
                                });
                              },
                        icon: const Icon(Icons.restart_alt),
                        label: Text(context.l10n.restoreDefaultShortcuts),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      SettingsSection(
        id: 'data',
        title: context.l10n.dataAndMigration,
        icon: Icons.import_export_rounded,
        builder: (sectionContext) => isIosPhone(sectionContext)
            ? _iosDataTransferSectionBody(sectionContext)
            : SettingsCards(
                children: [
                  _termiusTransferSettingsCard(),
                  Card(
                    margin: EdgeInsets.zero,
                    child: Column(
                      children: [
                        ListTile(
                          leading: const Icon(Icons.upload_file_outlined),
                          title: Text(context.l10n.importLocalEncryptedArchive),
                          enabled: !_busy,
                          onTap: _busy ? null : _importLocalArchive,
                        ),
                        ListTile(
                          leading: const Icon(Icons.download_outlined),
                          title: Text(context.l10n.exportLocalEncryptedArchive),
                          enabled: !_busy,
                          onTap: _busy ? null : _exportLocalArchive,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
      ),
      ..._iosExtraSettingsSections(context),
    ],
  );

  /// Preference read error with retry, shown on each preference category.
  Widget _preferenceLoadErrorCard() => SettingsCard(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_preferenceLoadError != null) ...[
          const SizedBox(height: 12),
          Semantics(
            liveRegion: true,
            child: Text(
              _preferenceLoadError!,
              key: const ValueKey('local_preference_load_error'),
              style: TextStyle(color: context.palette.orange),
            ),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const ValueKey('local_preference_retry'),
              onPressed: _busy ? null : _retryDefaultSectionPreference,
              icon: const Icon(Icons.refresh),
              label: Text(context.l10n.retryReading),
            ),
          ),
        ],
      ],
    ),
  );

  Widget _buildGroups(UnlockedLocalProfile profile) => _scrollWhenShort(
    Column(
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
        child: SizedBox(
          width: double.infinity,
          // The button drops below the title when both do not fit on a line.
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            runSpacing: 8,
            children: [
              Text(
                context.l10n.groups,
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              FilledButton.icon(
                key: const ValueKey('local_group_add'),
                onPressed: _busy ? null : _addGroup,
                icon: const Icon(Icons.add),
                label: Text(context.l10n.addGroup),
              ),
            ],
          ),
        ),
      ),
      if (_busy) const LinearProgressIndicator(),
      if (_groupListError != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
          child: Semantics(
            liveRegion: true,
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    _groupListError!,
                    key: const ValueKey('local_group_list_error'),
                    style: TextStyle(color: context.palette.orange),
                  ),
                ),
                TextButton.icon(
                  key: const ValueKey('local_group_list_retry'),
                  onPressed: _busy ? null : _retryGroupList,
                  icon: const Icon(Icons.refresh),
                  label: Text(context.l10n.retryRefresh),
                ),
              ],
            ),
          ),
        ),
      Expanded(
        child: _groupListError != null
            ? const SizedBox.shrink()
            : _groups.isEmpty
            ? _EmptyState(
                icon: Icons.folder_outlined,
                title: context.l10n.noGroupsYet,
              )
            : ListView.separated(
                key: const ValueKey('local_group_list'),
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                itemCount: _flattenGroups().length,
                separatorBuilder: (_, _) => const SizedBox(height: 8),
                itemBuilder: (context, index) {
                  final (group, depth) = _flattenGroups()[index];
                  final narrow = MediaQuery.sizeOf(context).width < 360;
                  final childrenCount = _groups
                      .where((item) => item.parentId == group.id)
                      .length;
                  final hostsCount = _hosts
                      .where((item) => item.groupId == group.id)
                      .length;
                  return Card(
                    child: ListTile(
                      key: ValueKey('local_group_${group.id}'),
                      contentPadding: EdgeInsetsDirectional.only(
                        start: narrow ? 8 + depth * 12 : 16 + depth * 22,
                        end: narrow ? 4 : 12,
                      ),
                      horizontalTitleGap: narrow ? 8 : null,
                      leading: CircleAvatar(
                        radius: AppDensity.of(context).isCompact ? 16 : 18,
                        backgroundColor: group.color == 0
                            ? context.palette.surfaceRaised
                            : context.palette.groupSwatch(group.color),
                        child: Icon(
                          Icons.folder_outlined,
                          size: AppDensity.of(context).iconMd,
                        ),
                      ),
                      title: Text(group.name),
                      subtitle: Text(
                        context.l10n.groupparentlabelHostscountHostsChildrencountSubgroups(_groupParentLabel(group), hostsCount, childrenCount,
                            ),
                      ),
                      onTap: _busy || kIsWeb
                          ? null
                          : () => _connectGroup(group),
                      trailing: _groupMenu(group),
                    ),
                  );
                },
              ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: OutlinedButton.icon(
          key: const ValueKey('local_profile_lock_button'),
          onPressed: _busy ? null : _lockProfile,
          icon: const Icon(Icons.lock_outline),
          label: Text(context.l10n.lockAndReturnToProfiles),
        ),
      ),
    ],
    ),
  );
}

/// [page] fills the height it is given, or scrolls when a phone keyboard or a
/// very short window leaves less than its header and buttons need.
Widget _scrollWhenShort(Widget page) => LayoutBuilder(
  builder: (context, constraints) {
    final needed = MediaQuery.textScalerOf(context).scale(420);
    return SingleChildScrollView(
      physics: constraints.maxHeight < needed
          ? null
          : const NeverScrollableScrollPhysics(),
      child: SizedBox(
        height: math.max(constraints.maxHeight, needed),
        child: page,
      ),
    );
  },
);

class _WebLocalVaultSshNotice extends StatelessWidget {
  const _WebLocalVaultSshNotice({required this.onReturnToWorkspace});

  final VoidCallback onReturnToWorkspace;

  @override
  Widget build(BuildContext context) => Card(
    key: const ValueKey('local_web_ssh_unavailable_notice'),
    margin: const EdgeInsets.fromLTRB(16, 4, 16, 8),
    color: context.palette.surfaceRaised,
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.info_outline, color: context.palette.teal),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  context.l10n.webLocalvaultDoesntSupportSshSftp,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            context.l10n.localvaultInTheBrowserCanManage),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerRight,
            child: OutlinedButton.icon(
              key: const ValueKey('local_web_ssh_workspace_button'),
              onPressed: onReturnToWorkspace,
              icon: const Icon(Icons.arrow_back),
              label: Text(context.l10n.backToWorkspaceSelection),
            ),
          ),
        ],
      ),
    ),
  );
}

class _ProfileListError extends StatelessWidget {
  const _ProfileListError({required this.message, required this.onRetry});

  final String message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) => Card(
    key: const ValueKey('local_profile_catalog_error'),
    child: Padding(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.error_outline, color: context.palette.orange),
          const SizedBox(height: 10),
          Text(message),
          const SizedBox(height: 12),
          FilledButton.icon(
            key: const ValueKey('local_profile_retry_catalog'),
            onPressed: onRetry,
            icon: const Icon(Icons.refresh),
            label: Text(context.l10n.retryReadingProfiles),
          ),
        ],
      ),
    ),
  );
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.description,
    this.action,
  });

  final IconData icon;
  final String title;
  final String? description;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      child: Padding(
        padding: AppDensity.of(context).pagePadding,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: AppDensity.of(context).isCompact ? 32 : 36,
              color: context.palette.muted,
            ),
            const SizedBox(height: 12),
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            if (description case final description?) ...[
              const SizedBox(height: 6),
              Text(
                description,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium
                    ?.copyWith(color: context.palette.muted),
              ),
            ],
            if (action case final action?) ...[
              const SizedBox(height: 16),
              action,
            ],
          ],
        ),
      ),
    ),
  );
}

class _LocalArchivePasswordDialog extends StatefulWidget {
  const _LocalArchivePasswordDialog({
    required this.confirm,
    required this.creating,
  });

  final bool confirm;
  final bool creating;

  @override
  State<_LocalArchivePasswordDialog> createState() =>
      _LocalArchivePasswordDialogState();
}

class _LocalArchivePasswordDialogState
    extends State<_LocalArchivePasswordDialog> {
  final _password = TextEditingController();
  final _confirmation = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _password.clear();
    _confirmation.clear();
    _password.dispose();
    _confirmation.dispose();
    super.dispose();
  }

  void _continue() {
    final value = _password.text;
    if (value.length > LocalProfileArchiveCodec.maxPasswordUtf8Bytes) {
      setState(() => _error = context.l10n.theLocalArchivePassphraseCanBe);
      return;
    }
    final passwordBytes = utf8.encode(value);
    final passwordLength = passwordBytes.length;
    passwordBytes.fillRange(0, passwordBytes.length, 0);
    if (passwordLength > LocalProfileArchiveCodec.maxPasswordUtf8Bytes) {
      setState(() => _error = context.l10n.theLocalArchivePassphraseCanBe);
      return;
    }
    if (passwordLength < LocalProfileArchiveCodec.minPasswordUtf8Bytes) {
      setState(() => _error = context.l10n.theLocalArchivePassphraseMustBe);
      return;
    }
    if (widget.confirm && value != _confirmation.text) {
      setState(() => _error = context.l10n.theLocalArchivePassphrasesDontMatch);
      return;
    }
    Navigator.pop(context, value);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.creating ? context.l10n.setLocalArchivePassphrase : context.l10n.enterLocalArchivePassphrase,
    ),
    scrollable: true,
    content: SizedBox(
      width: appDialogWidth(context, 420),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          PasswordField(
            fieldKey: const ValueKey('local_archive_password'),
            controller: _password,
            autofocus: true,
            decoration: InputDecoration(labelText: context.l10n.localArchivePassphrase,
            ),
          ),
          if (widget.confirm) ...[
            const SizedBox(height: 10),
            PasswordField(
              fieldKey: const ValueKey('local_archive_password_confirm'),
              controller: _confirmation,
              decoration: InputDecoration(labelText: context.l10n.confirmLocalArchivePassphrase,
              ),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                _error!,
                style: TextStyle(color: context.palette.red),
              ),
            ),
          ],
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerLeft,
            child: Text(
              context.l10n.thisPassphraseIsSeparateFromThe,
              style: const TextStyle(fontSize: 12, height: 1.4),
            ),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(context.l10n.cancel),
      ),
      FilledButton(
        key: const ValueKey('local_archive_password_continue'),
        onPressed: _continue,
        child: Text(context.l10n.continueLabel2),
      ),
    ],
  );
}

class _LocalProfilePasswordDialog extends StatefulWidget {
  const _LocalProfilePasswordDialog({
    required this.deviceManaged,
    required this.onSave,
  });

  final bool deviceManaged;
  final Future<bool> Function(String? current, String replacement) onSave;

  @override
  State<_LocalProfilePasswordDialog> createState() =>
      _LocalProfilePasswordDialogState();
}

class _LocalProfilePasswordDialogState
    extends State<_LocalProfilePasswordDialog> {
  final _current = TextEditingController();
  final _replacement = TextEditingController();
  final _confirmation = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _current.dispose();
    _replacement.dispose();
    _confirmation.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    final l10n = context.l10n;
    final current = widget.deviceManaged ? null : _current.text;
    final replacement = _replacement.text;
    const minimum = LocalProfileService.minimumPasswordLength;
    final error = switch ((current, replacement)) {
      (final String current, _) when current.length < minimum =>
        l10n.theCurrentMasterPasswordMustBe,
      (_, final replacement) when replacement.length < minimum =>
        l10n.theNewMasterPasswordMustContain,
      _ when replacement != _confirmation.text =>
        l10n.theNewMasterPasswordsDoNot,
      _ when current == replacement => l10n.chooseANewMasterPasswordDifferent,
      _ => null,
    };
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    _current.clear();
    _replacement.clear();
    _confirmation.clear();
    final saved = await widget.onSave(current, replacement);
    if (!mounted) return;
    if (saved) {
      Navigator.of(context).pop(true);
    } else {
      setState(() {
        _saving = false;
        _error = context.l10n.couldntChangeTheMasterPassword;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        scrollable: true,
        title: Text(
          widget.deviceManaged
              ? l10n.setLocalProfilePassword
              : l10n.changeLocalProfilePassword,
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!widget.deviceManaged) ...[
              PasswordField(
                fieldKey: const ValueKey('local_profile_current_password'),
                controller: _current,
                autofocus: true,
                enabled: !_saving,
                decoration: InputDecoration(
                  labelText: l10n.currentMasterPassword,
                ),
              ),
              const SizedBox(height: 12),
            ],
            PasswordField(
              fieldKey: const ValueKey('local_profile_new_password'),
              controller: _replacement,
              autofocus: widget.deviceManaged,
              enabled: !_saving,
              decoration: InputDecoration(
                labelText: l10n.newMasterPassword12Characters,
              ),
            ),
            const SizedBox(height: 12),
            PasswordField(
              fieldKey: const ValueKey('local_profile_confirm_password'),
              controller: _confirmation,
              enabled: !_saving,
              decoration: InputDecoration(
                labelText: l10n.confirmNewMasterPassword,
              ),
              onSubmitted: (_) => _save(),
            ),
            if (_error case final error?) ...[
              const SizedBox(height: 12),
              Semantics(
                liveRegion: true,
                child: Text(
                  error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            ],
            if (_saving) const LinearProgressIndicator(),
          ],
        ),
        actions: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.of(context).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            key: const ValueKey('local_profile_save_password'),
            onPressed: _saving ? null : _save,
            child: Text(l10n.save),
          ),
        ],
      ),
    );
  }
}

class _LocalGroupEditorDialog extends StatefulWidget {
  const _LocalGroupEditorDialog({
    required this.groups,
    required this.credentials,
    this.existing,
  });

  final List<LocalGroupRecord> groups;
  final List<LocalCredentialSummary> credentials;
  final GroupRecord? existing;

  @override
  State<_LocalGroupEditorDialog> createState() =>
      _LocalGroupEditorDialogState();
}

class _LocalGroupEditorDialogState extends State<_LocalGroupEditorDialog> {
  final _uuid = const Uuid();
  late final TextEditingController _name = TextEditingController(
    text: widget.existing?.name ?? '',
  );
  late String _parentId = widget.existing?.parentId ?? '';
  late String _defaultCredentialId = widget.existing?.defaultCredentialId ?? '';
  late int _color = widget.existing?.color ?? 0;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  bool _wouldCreateCycle(String candidateParentId) {
    final existingId = widget.existing?.id;
    if (existingId == null) return false;
    if (candidateParentId == existingId) return true;
    final byId = {for (final group in widget.groups) group.id: group};
    var cursor = byId[candidateParentId]?.parentId;
    final visited = <String>{candidateParentId};
    while (cursor != null && visited.add(cursor)) {
      if (cursor == existingId) return true;
      cursor = byId[cursor]?.parentId;
    }
    return false;
  }

  void _save() {
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _error = context.l10n.enterAGroupName);
      return;
    }
    if (_parentId.isNotEmpty && _wouldCreateCycle(_parentId)) {
      setState(() => _error = context.l10n.aGroupCantBeMovedInto);
      return;
    }
    Navigator.pop(
      context,
      GroupRecord(
        id: widget.existing?.id ?? _uuid.v4(),
        name: name,
        color: _color,
        parentId: _parentId.isEmpty ? null : _parentId,
        defaultCredentialId: _defaultCredentialId.isEmpty
            ? null
            : _defaultCredentialId,
        manifest: widget.existing?.manifest,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final displayColor = groupDisplayColor(_color);
    final colors = {...groupColorOptions, displayColor};
    final parents =
        widget.groups.where((group) => !_wouldCreateCycle(group.id)).toList()
          ..sort(
            (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
          );
    return AlertDialog(
      title: Text(widget.existing == null ? context.l10n.addLocalGroup : context.l10n.editLocalGroup,
      ),
      scrollable: true,
      content: SizedBox(
        width: appDialogWidth(context, 480),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              key: const ValueKey('local_group_name'),
              controller: _name,
              autofocus: true,
              maxLength: 128,
              decoration: InputDecoration(labelText: context.l10n.groupName2),
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<String>(
              borderRadius: dropdownRadius(context),
              key: const ValueKey('local_group_parent'),
              isExpanded: true,
              initialValue: _parentId,
              decoration: InputDecoration(labelText: context.l10n.parentGroup,
              ),
              items: [
                DropdownMenuItem(value: '', child: Text(context.l10n.topLevelGroup),
                ),
                ...parents.map(
                  (group) => DropdownMenuItem(
                    value: group.id,
                    child: Text(group.name, overflow: TextOverflow.ellipsis),
                  ),
                ),
                if (_parentId.isNotEmpty &&
                    !parents.any((group) => group.id == _parentId))
                  DropdownMenuItem(
                    value: _parentId,
                    child: Text(context.l10n.previousParentUnavailable),
                  ),
              ],
              onChanged: (value) => setState(() => _parentId = value ?? ''),
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<String>(
              borderRadius: dropdownRadius(context),
              key: const ValueKey('local_group_default_credential'),
              initialValue: _defaultCredentialId,
              isExpanded: true,
              decoration: InputDecoration(
                labelText: context.l10n.defaultCredential,
              ),
              items: [
                DropdownMenuItem(value: '', child: Text(context.l10n.noDefaultCredential),
                ),
                ...widget.credentials.map(
                  (credential) => DropdownMenuItem(
                    value: credential.id,
                    child: Text(
                      '${credential.name} · ${credential.username} · ${credential.kind == AuthKind.password ? context.l10n.password2 : context.l10n.sshPrivateKey}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                if (_defaultCredentialId.isNotEmpty &&
                    !widget.credentials.any(
                      (credential) => credential.id == _defaultCredentialId,
                    ))
                  DropdownMenuItem(
                    value: _defaultCredentialId,
                    child: Text(context.l10n.previousDefaultCredentialUnavailable,
                    ),
                  ),
              ],
              onChanged: (value) => setState(() {
                _defaultCredentialId = value ?? '';
              }),
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<int>(
              borderRadius: dropdownRadius(context),
              key: const ValueKey('local_group_color'),
              initialValue: displayColor,
              decoration: InputDecoration(labelText: context.l10n.color),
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
                              ? context.l10n.defaultLabel
                              : groupColorName(context.l10n, color),
                        ),
                      ],
                    ),
                  ),
              ],
              onChanged: (value) => setState(() => _color = value ?? 0),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    _error!,
                    key: const ValueKey('local_group_editor_error'),
                    style: TextStyle(color: context.palette.red),
                  ),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('local_group_cancel'),
          onPressed: () => Navigator.pop(context),
          child: Text(context.l10n.cancel),
        ),
        FilledButton(
          key: const ValueKey('local_group_save'),
          onPressed: _save,
          child: Text(context.l10n.saveGroup),
        ),
      ],
    );
  }
}

class _LocalSnippetEditorDialog extends StatefulWidget {
  const _LocalSnippetEditorDialog({required this.credentials, this.existing});

  final SnippetRecord? existing;
  final List<LocalCredentialSummary> credentials;

  @override
  State<_LocalSnippetEditorDialog> createState() =>
      _LocalSnippetEditorDialogState();
}

class _LocalSnippetEditorDialogState extends State<_LocalSnippetEditorDialog> {
  final _uuid = const Uuid();
  late final TextEditingController _title = TextEditingController(
    text: widget.existing?.title ?? '',
  );
  late final TextEditingController _body = TextEditingController(
    text: widget.existing?.body ?? '',
  );
  late final TextEditingController _tags = TextEditingController(
    text: widget.existing?.tags.join(', ') ?? '',
  );
  late final TextEditingController _program = TextEditingController(
    text: widget.existing?.program ?? '',
  );
  late final TextEditingController _parameters = TextEditingController(
    text: jsonEncode(
      widget.existing?.parameters.map((item) => item.toJson()).toList() ??
          const [],
    ),
  );
  late final TextEditingController _arguments = TextEditingController(
    text: jsonEncode(
      widget.existing?.arguments.map((item) => item.toJson()).toList() ??
          const [],
    ),
  );
  late SnippetExecutionMode _mode =
      widget.existing?.executionMode ?? SnippetExecutionMode.script;
  late String _shell = widget.existing?.shell ?? 'bash';
  String? _error;

  @override
  void dispose() {
    // Snippets can contain sensitive command literals while the profile is
    // unlocked. Clear editable text when the dialog closes.
    _body.clear();
    _parameters.clear();
    _arguments.clear();
    _title.dispose();
    _body.dispose();
    _tags.dispose();
    _program.dispose();
    _parameters.dispose();
    _arguments.dispose();
    super.dispose();
  }

  List<Object?> _jsonArray(TextEditingController controller, String label) {
    final decoded = jsonDecode(controller.text);
    if (decoded is! List) {
      throw FormatException('$label must be a JSON array.');
    }
    return decoded.cast<Object?>();
  }

  void _save() {
    try {
      final title = _title.text.trim();
      if (title.isEmpty) throw FormatException(context.l10n.enterASnippetTitle);
      final parameters = _mode == SnippetExecutionMode.script
          ? const <SnippetParameter>[]
          : _jsonArray(
              _parameters,
              context.l10n.parameterDefinitions,
            ).map(SnippetParameter.fromJson).toList(growable: false);
      final arguments = _mode == SnippetExecutionMode.script
          ? const <SnippetArgument>[]
          : _jsonArray(
              _arguments,
              context.l10n.argumentList,
            ).map(SnippetArgument.fromJson).toList(growable: false);
      for (final parameter in parameters) {
        if (parameter.type != SnippetParameterType.credentialSecret) continue;
        final credential = widget.credentials
            .where((item) => item.id == parameter.credentialId)
            .firstOrNull;
        if (credential == null || credential.kind != AuthKind.password) {
          throw FormatException(context.l10n.credentialParameterNameMustReferenceA(parameter.name),
          );
        }
      }
      final candidate = SnippetRecord(
        id: widget.existing?.id ?? _uuid.v4(),
        title: title,
        body: _mode == SnippetExecutionMode.script ? _body.text : '',
        shell: _shell,
        executionMode: _mode,
        program: _mode == SnippetExecutionMode.script ? '' : _program.text,
        parameters: parameters,
        arguments: arguments,
        tags: _tags.text
            .split(',')
            .map((tag) => tag.trim())
            .where((tag) => tag.isNotEmpty)
            .toList(growable: false),
        manifest: widget.existing?.manifest,
      );
      validateSnippetDefinition(candidate);
      if (_mode == SnippetExecutionMode.script &&
          candidate.body.trim().isEmpty) {
        throw FormatException(context.l10n.enterTheScriptBody);
      }
      Navigator.pop(context, candidate);
    } on Object catch (error) {
      setState(
        () => _error = error is FormatException
            ? error.message
            : error.toString(),
      );
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.existing == null ? context.l10n.addLocalSnippet : context.l10n.editLocalSnippet,
    ),
    scrollable: true,
    content: SizedBox(
      width: appDialogWidth(context, 600),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            key: const ValueKey('local_snippet_title'),
            controller: _title,
            autofocus: true,
            maxLength: 128,
            decoration: InputDecoration(labelText: context.l10n.snippetTitle2,
            ),
          ),
          const SizedBox(height: 10),
          DropdownButtonFormField<SnippetExecutionMode>(
            borderRadius: dropdownRadius(context),
            key: const ValueKey('local_snippet_mode'),
            isExpanded: true,
            initialValue: _mode,
            decoration: InputDecoration(labelText: context.l10n.executionType,
            ),
            items: [
              DropdownMenuItem(
                value: SnippetExecutionMode.script,
                child: Text(context.l10n.script),
              ),
              DropdownMenuItem(
                value: SnippetExecutionMode.bashCommand,
                child: Text(context.l10n.structuredBashCommand),
              ),
            ],
            onChanged: (value) {
              if (value == null) return;
              setState(() {
                _mode = value;
                if (value == SnippetExecutionMode.bashCommand) {
                  _shell = 'bash';
                }
                _error = null;
              });
            },
          ),
          const SizedBox(height: 10),
          if (_mode == SnippetExecutionMode.script) ...[
            DropdownButtonFormField<String>(
              borderRadius: dropdownRadius(context),
              key: const ValueKey('local_snippet_shell'),
              isExpanded: true,
              initialValue: _shell,
              decoration: InputDecoration(labelText: context.l10n.shellLabel),
              items: [
                const DropdownMenuItem(value: 'bash', child: Text('Bash')),
                const DropdownMenuItem(
                  value: 'powershell',
                  child: Text('PowerShell'),
                ),
                if (_shell != 'bash' && _shell != 'powershell')
                  DropdownMenuItem(
                    value: _shell,
                    child: Text(context.l10n.existingShellLabelShell(_shell)),
                  ),
              ],
              onChanged: (value) {
                if (value != null) setState(() => _shell = value);
              },
            ),
            const SizedBox(height: 10),
            TextField(
              key: const ValueKey('local_snippet_body'),
              controller: _body,
              minLines: 5,
              maxLines: 12,
              autocorrect: false,
              enableSuggestions: false,
              style: const TextStyle(fontFamily: 'monospace'),
              decoration: InputDecoration(
                labelText: context.l10n.scriptBody,
                alignLabelWithHint: true,
              ),
            ),
          ] else ...[
            Align(
              alignment: Alignment.centerLeft,
              child: Text(context.l10n.structuredCommandsSupportBashOnlyHere),
            ),
            const SizedBox(height: 10),
            TextField(
              key: const ValueKey('local_snippet_program'),
              controller: _program,
              decoration: InputDecoration(labelText: context.l10n.program),
            ),
            const SizedBox(height: 10),
            TextField(
              key: const ValueKey('local_snippet_parameters'),
              controller: _parameters,
              minLines: 3,
              maxLines: 6,
              style: const TextStyle(fontFamily: 'monospace'),
              decoration: InputDecoration(
                labelText: context.l10n.parameterDefinitionsJsonArray,
                alignLabelWithHint: true,
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              key: const ValueKey('local_snippet_arguments'),
              controller: _arguments,
              minLines: 3,
              maxLines: 7,
              style: const TextStyle(fontFamily: 'monospace'),
              decoration: InputDecoration(
                labelText: context.l10n.argumentsJsonArray,
                alignLabelWithHint: true,
              ),
            ),
          ],
          const SizedBox(height: 10),
          TextField(
            key: const ValueKey('local_snippet_tags'),
            controller: _tags,
            decoration: InputDecoration(labelText: context.l10n.tagsCommaSeparated,
            ),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  _error!,
                  key: const ValueKey('local_snippet_editor_error'),
                  style: TextStyle(color: context.palette.red),
                ),
              ),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        key: const ValueKey('local_snippet_cancel'),
        onPressed: () => Navigator.pop(context),
        child: Text(context.l10n.cancel),
      ),
      FilledButton(
        key: const ValueKey('local_snippet_save'),
        onPressed: _save,
        child: Text(context.l10n.saveEncryptedSnippet),
      ),
    ],
  );
}

class _LocalCredentialEditorDialog extends StatefulWidget {
  const _LocalCredentialEditorDialog({this.existing});

  final CredentialRecord? existing;

  @override
  State<_LocalCredentialEditorDialog> createState() =>
      _LocalCredentialEditorDialogState();
}

class _LocalCredentialEditorDialogState
    extends State<_LocalCredentialEditorDialog> {
  final _uuid = const Uuid();
  late final TextEditingController _name = TextEditingController(
    text: widget.existing?.name ?? '',
  );
  late final TextEditingController _username = TextEditingController(
    text: widget.existing?.username ?? '',
  );
  late AuthKind _kind = widget.existing?.kind ?? AuthKind.password;

  // The saved secret is shown (obscured) so it can be read again with the eye
  // button. It comes from the record the unlocked Profile already decrypted
  // for this editor and lives only in these controllers.
  late final TextEditingController _secret = TextEditingController(
    text: _savedSecret(_kind) ?? '',
  );
  late final TextEditingController _passphrase = TextEditingController(
    text: widget.existing?.kind == AuthKind.privateKey
        ? widget.existing?.passphrase ?? ''
        : '',
  );
  late final TextEditingController _certificate = TextEditingController(
    text: widget.existing?.certificate ?? '',
  );
  String? _error;

  /// The saved password or private key, when the credential is of [kind].
  String? _savedSecret(AuthKind kind) {
    final existing = widget.existing;
    if (existing == null || existing.kind != kind) return null;
    return kind == AuthKind.password ? existing.secret : existing.privateKey;
  }

  void _selectKind(AuthKind kind) {
    if (kind == _kind) return;
    setState(() {
      // An untouched field follows the type: it never offers the saved
      // password as a private key or the other way round. Typed text stays.
      if (_secret.text == (_savedSecret(_kind) ?? '')) {
        _secret.text = _savedSecret(kind) ?? '';
      }
      _kind = kind;
    });
  }

  @override
  void dispose() {
    _secret.clear();
    _passphrase.clear();
    _certificate.dispose();
    _name.dispose();
    _username.dispose();
    _secret.dispose();
    _passphrase.dispose();
    super.dispose();
  }

  void _save() {
    final name = _name.text.trim();
    final username = _username.text.trim();
    final secret = _secret.text.isEmpty ? null : _secret.text;
    final passphrase = _passphrase.text.isEmpty ? null : _passphrase.text;
    if (name.isEmpty || username.isEmpty) {
      setState(() => _error = context.l10n.enterACredentialNameAndUser);
      return;
    }
    if ((_kind == AuthKind.password || _kind == AuthKind.privateKey) &&
        secret == null &&
        (widget.existing == null || widget.existing!.kind != _kind)) {
      setState(
        () => _error = _kind == AuthKind.password ? context.l10n.enterAPassword : context.l10n.enterTheSshPrivateKey,
      );
      return;
    }
    KeychainKeyCheck? keyCheck;
    if (_kind == AuthKind.privateKey) {
      final sameKind = widget.existing?.kind == AuthKind.privateKey;
      final effectiveKey = secret ?? (sameKind ? widget.existing?.privateKey : null);
      final effectivePassphrase =
          passphrase ?? (sameKind ? widget.existing?.passphrase : null);
      if (effectiveKey != null) {
        keyCheck = checkKeychainKey(
          privateKey: effectiveKey,
          passphrase: effectivePassphrase,
          certificateText: _certificate.text,
        );
        if (keyCheck.error != null) {
          setState(() => _error = keyCheck!.error);
          return;
        }
      }
    }
    Navigator.pop(
      context,
      CredentialRecord(
        id: widget.existing?.id ?? _uuid.v4(),
        name: name,
        username: username,
        kind: _kind,
        secret: _kind == AuthKind.password ? secret : null,
        privateKey: _kind == AuthKind.privateKey ? secret : null,
        passphrase: _kind == AuthKind.privateKey ? passphrase : null,
        fingerprint: keyCheck?.fingerprint ??
            (_kind == AuthKind.password ? null : widget.existing?.fingerprint),
        certificate: _kind == AuthKind.privateKey ? keyCheck?.certificate : null,
        manifest: widget.existing?.manifest,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.existing == null ? context.l10n.addLocalCredential : context.l10n.editLocalCredential,
    ),
    scrollable: true,
    content: SizedBox(
      width: appDialogWidth(context, 520),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            key: const ValueKey('local_credential_name'),
            controller: _name,
            autofocus: true,
            decoration: InputDecoration(labelText: context.l10n.credentialName,
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            key: const ValueKey('local_credential_username'),
            controller: _username,
            decoration: InputDecoration(labelText: context.l10n.userName),
          ),
          const SizedBox(height: 10),
          DropdownButtonFormField<AuthKind>(
            borderRadius: dropdownRadius(context),
            key: const ValueKey('local_credential_kind'),
            isExpanded: true,
            initialValue: _kind,
            decoration: InputDecoration(labelText: context.l10n.authenticationType,
            ),
            items: [
              DropdownMenuItem(value: AuthKind.password, child: Text(context.l10n.password2),
              ),
              DropdownMenuItem(
                value: AuthKind.privateKey,
                child: Text(context.l10n.sshPrivateKey),
              ),
            ],
            onChanged: (value) {
              if (value != null) _selectKind(value);
            },
          ),
          const SizedBox(height: 10),
          PasswordField(
            // A new type starts obscured again.
            key: ValueKey('local_credential_secret_field_${_kind.name}'),
            fieldKey: ValueKey(
              _kind == AuthKind.password
                  ? 'local_credential_secret'
                  : 'local_credential_private_key',
            ),
            controller: _secret,
            revealedMaxLines: _kind == AuthKind.privateKey ? 5 : 1,
            showTooltip: _kind == AuthKind.privateKey
                ? context.l10n.showKey
                : null,
            hideTooltip: _kind == AuthKind.privateKey
                ? context.l10n.hideKey
                : null,
            decoration: InputDecoration(
              labelText: _kind == AuthKind.password ? context.l10n.password2 : context.l10n.sshPrivateKey,
              helperText: widget.existing == null
                  ? null
                  : context.l10n.leaveBlankToKeepTheCurrent,
            ),
          ),
          if (_kind == AuthKind.privateKey) ...[
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: KeychainKeyFileButton(
                onLoaded: (text) => setState(() {
                  _secret.text = text;
                  _error = null;
                }),
                onError: (message) => setState(() => _error = message),
              ),
            ),
            PasswordField(
              fieldKey: const ValueKey('local_credential_passphrase'),
              controller: _passphrase,
              decoration: InputDecoration(labelText: context.l10n.privateKeyPassphraseOptional,
              ),
            ),
            const SizedBox(height: 10),
            KeychainCertificateField(controller: _certificate),
          ],
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  _error!,
                  key: const ValueKey('local_credential_editor_error'),
                  style: TextStyle(color: context.palette.red),
                ),
              ),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        key: const ValueKey('local_credential_cancel'),
        onPressed: () => Navigator.pop(context),
        child: Text(context.l10n.cancel),
      ),
      FilledButton.icon(
        key: const ValueKey('local_credential_save'),
        onPressed: _save,
        icon: const Icon(Icons.save_outlined),
        label: Text(context.l10n.saveEncryptedCredential),
      ),
    ],
  );
}

String _formatDate(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

class _LocalTerminalSession {
  /// SSH tab shown as soon as the user connects: no transport yet. The
  /// connection is attached by [attachSsh] once credential lookup, host-key
  /// review and authentication finished for the current attempt.
  _LocalTerminalSession.pending(this.host) : connection = null, log = null {
    connected.value = false;
  }

  /// Initial-connection surface (loading / failed / stopped) of this tab.
  final ConnectProgress progress = ConnectProgress();

  /// SSH Host this tab connects through instead of the target's saved Jump
  /// Host; chosen on the failed-connection surface, never saved to the Host.
  String? temporaryJumpHostId;

  /// Cancels the sockets of the SSH attempt in flight (stop loading/close).
  SshConnectCancellation? sshCancellation;

  Future<void> attachSsh(SshConnection value, SessionLogRecorder? recorder,
  ) async {
    final generation = connectionGeneration;
    final old = connection;
    _resetOutputCoalescer(flushPending: false);
    await _stdout?.cancel();
    await _stderr?.cancel();
    await old?.close();
    if (_closed || connectionGeneration != generation) { await value.close(); return; }
    connection = value;
    log = recorder;
    _reconnectFailure = null;
    lastDisconnectReason = null;
    _bindSsh(value);
    connected.value = true;
  }

  String? _reconnectFailure;
  String? lastDisconnectReason;
  TerminalOutputCoalescer? _outputCoalescer;

  void _resetOutputCoalescer({bool flushPending = false}) {
    final active = _outputCoalescer;
    _outputCoalescer = null;
    active?.close(flushPending: flushPending);
  }

  /// Why reconnecting this once-connected tab failed, written to its terminal
  /// (the "Connection lost" overlay stays above it). Automatic retries repeat
  /// every few seconds, so the same reason is written once per interruption.
  void noteReconnectFailure(String message) {
    if (_closed || _reconnectFailure == message) return;
    _reconnectFailure = message;
    terminal.write('\r\n\x1b[31m$message\x1b[0m\r\n');
  }

  void _bindSsh(SshConnection connection) {
    // A reconnect reuses this terminal; the new shell starts from defaults.
    resetTerminalForNewSession(terminal);
    terminal.onOutput = connection.input;
    terminal.onResize = (width, height, _, _) =>
        connection.resize(width, height);
    // A reconnect keeps this view's dimensions, so layout has no resize
    // event to send to the newly-created remote PTY.
    connection.resize(terminal.viewWidth, terminal.viewHeight);
    _resetOutputCoalescer(flushPending: false);
    final coalescer = TerminalOutputCoalescer(
      onFlush: (batch) {
        if (_closed || !identical(this.connection, connection)) return;
        terminal.write(batch);
        log?.output(batch);
      },
    );
    _outputCoalescer = coalescer;
    _stdout = connection.output.listen(
      (text) {
        if (_closed || !identical(this.connection, connection)) return;
        coalescer.add(text);
      },
      onError: (Object error) {
        if (_closed || !identical(this.connection, connection)) return;
        _resetOutputCoalescer(flushPending: true);
        lastDisconnectReason =
            sshConnectionHealthOf(connection)?.keepaliveTimedOut == true
            ? 'keepalive_timeout'
            : 'transport_error';
        connected.value = false;
        resetTerminalForNewSession(terminal);
        terminal.write(currentL10n.sshOutputStreamError);
        log?.markClosed(SessionLogEndReason.error, error: error);
      },
      onDone: () {
        if (_closed || !identical(this.connection, connection)) return;
        _resetOutputCoalescer(flushPending: true);
        lastDisconnectReason =
            sshConnectionHealthOf(connection)?.keepaliveTimedOut == true
            ? 'keepalive_timeout'
            : 'remote_closed';
        connected.value = false;
        // Whatever was running can no longer restore the modes it set.
        resetTerminalForNewSession(terminal);
        terminal.write(currentL10n.sshConnectionClosed);
        log?.markClosed(SessionLogEndReason.remote);
      },
    );
    _stderr = utf8.decoder
        .bind(connection.session.stderr)
        .listen(
          (text) {
            if (_closed || !identical(this.connection, connection)) return;
            coalescer.add(text);
          },
          onError: (_) => terminal.write(currentL10n.sshErrorStreamUnavailable));
  }

  /// Session-log lifecycle handle (SSH tabs only; null when logging is
  /// unavailable). Output reaches it only if transcript capture was enabled
  /// before this session started.
  SessionLogRecorder? log;
  _LocalTerminalSession.console(
    LocalConsole value, {
    String? title,
    String? serialPort,
    int? baudRate,
    LocalShellLaunch? shell,
  }) : host = HostRecord(
         id: const Uuid().v4(),
         name: title ?? currentL10n.localConsole,
         address: 'localhost',
       ),
       connection = null,
       log = null {
    consoleSerialPort = serialPort;
    consoleBaudRate = baudRate;
    consoleShell = serialPort == null ? shell : null;
    attachConsole(value);
  }

  /// Console/shell tab whose process could not start. It keeps the launch
  /// metadata so the progress surface can retry in the same tab.
  _LocalTerminalSession.failedConsole({
    required String title,
    String? serialPort,
    int? baudRate,
    LocalShellLaunch? shell,
  }) : host = HostRecord(
         id: const Uuid().v4(),
         name: title,
         address: 'localhost',
       ),
       connection = null,
       log = null {
    consoleSerialPort = serialPort;
    consoleBaudRate = baudRate;
    consoleShell = serialPort == null ? shell : null;
    connected.value = false;
  }

  bool get isConsoleTab =>
      console != null || consoleSerialPort != null || consoleShell != null;

  void attachConsole(LocalConsole value) {
    _resetOutputCoalescer(flushPending: false);
    console = value;
    terminal.onOutput = value.input;
    terminal.onResize = (w, h, _, _) => value.resize(w, h);
    final coalescer = TerminalOutputCoalescer(
      onFlush: (batch) {
        if (_closed || !identical(console, value)) return;
        terminal.write(batch);
      },
    );
    _outputCoalescer = coalescer;
    var outputDone = false;
    _stdout = value.output.listen(
      (text) {
        if (_closed || !identical(console, value)) return;
        coalescer.add(text);
      },
      onError: (_) {
        outputDone = true;
        if (!_closed && identical(console, value)) {
          _resetOutputCoalescer(flushPending: true);
          connected.value = false;
        }
      },
      onDone: () {
        outputDone = true;
        if (!_closed && identical(console, value)) {
          _resetOutputCoalescer(flushPending: true);
        }
      },
    );
    unawaited(
      value.exitCode.then((code) {
        if (!_closed && identical(console, value)) {
          if (outputDone) {
            _resetOutputCoalescer(flushPending: true);
          } else {
            // PTY 场景下 exitCode 可能先于 stdout 尾包与 onDone 到达：先冲刷已缓冲数据并取消定时器，
            // 保留合批器直至 onDone/onError/close，防止晚到的尾包被静默吞掉。
            coalescer.flush();
          }
          connected.value = false;
          // A serial device keeps running whatever it was running.
          if (consoleSerialPort == null) resetTerminalForNewSession(terminal);
          terminal.write(currentL10n.consoleExitedCode(code));
        }
      }, onError: (Object _) {}),
    );
    connected.value = true;
  }
  /// Plaintext Telnet tab. The tab appears immediately in `connecting`
  /// state; [telnetReady] completes when the connection attempt settles.
  /// A late completion after [close] is closed and never attached.
  _LocalTerminalSession.telnet(
    this.host, {
    required TelnetChannelConnector connector,
    this.log,
    VoidCallback? onStateChanged,
  }) : connection = null {
    _onTelnetStateChanged = onStateChanged;
    telnetState = 'connecting';
    connected.value = false;
    terminal.write(telnetPlaintextTerminalNotice(host.endpoint));
    final cancellation = TelnetConnectCancellation();
    _telnetCancellation = cancellation;
    progress.begin(ConnectStage.connecting);
    telnetReady = _connectTelnet(connector, cancellation);
  }

  Future<void> _connectTelnet(
    TelnetChannelConnector connector,
    TelnetConnectCancellation cancellation,
  ) async {
    // Tracked only for a new tab or a retry from the progress surface.
    final attempt = progress.isLoading ? progress.attempt : null;
    try {
      final session = await TelnetSession.connect(
        host: host.address,
        port: host.port,
        connector: connector,
        cancellation: cancellation,
        columns: terminal.viewWidth,
        rows: terminal.viewHeight,
      );
      if (_closed || cancellation.isCancelled || !identical(_telnetCancellation, cancellation)) {
        await session.close();
        return;
      }
      telnet = session;
      _telnetCancellation = null;
      resetTerminalForNewSession(terminal);
      terminal.onOutput = (text) {
        if (session.input(text) == TelnetInputResult.tooLarge) {
          // Rejected whole; nothing partial was sent.
          terminal.write(
            '\r\n\x1b[33m${currentL10n.telnetInputTooLarge}\x1b[0m\r\n',
          );
        }
      };
      terminal.onResize = (width, height, _, _) =>
          session.resize(width, height);
      _resetOutputCoalescer(flushPending: false);
      final coalescer = TerminalOutputCoalescer(
        onFlush: (batch) {
          if (_closed || !identical(telnet, session)) return;
          terminal.write(batch);
          log?.output(batch);
        },
      );
      _outputCoalescer = coalescer;
      _stdout = session.output.listen(
        (text) {
          if (_closed || !identical(telnet, session)) return;
          coalescer.add(text);
        },
        onError: (Object error) {
          if (_closed || !identical(telnet, session)) return;
          _resetOutputCoalescer(flushPending: true);
          telnetError = error is TelnetException
              ? error.toString()
              : telnetFailureMessage(TelnetFailure.connectionLost);
          log?.markClosed(SessionLogEndReason.error, error: error);
        },
        onDone: () {
          if (_closed || !identical(telnet, session)) return;
          _resetOutputCoalescer(flushPending: true);
          telnetState = 'disconnected';
          connected.value = false;
          resetTerminalForNewSession(terminal);
          terminal.write(currentL10n.telnetConnectionClosedTerminal);
          log?.markClosed(SessionLogEndReason.remote);
          _onTelnetStateChanged?.call();
        },
      );
      session.resize(terminal.viewWidth, terminal.viewHeight);
      log?.markConnected();
      telnetState = 'connected';
      _reconnectFailure = null;
      if (attempt != null) progress.succeed(attempt);
      connected.value = true;
    } catch (error) {
      if (_closed || cancellation.isCancelled || !identical(_telnetCancellation, cancellation)) return;
      _telnetCancellation = null;
      telnetState = 'failed';
      telnetError = error is TelnetException
          ? error.toString()
          : telnetFailureMessage(TelnetFailure.unreachable);
      log?.markFailed(error);
      if (attempt != null) {
        terminal.write('\r\n\x1b[31m$telnetError\x1b[0m\r\n');
        progress.fail(attempt, telnetError!);
      } else {
        // An automatic reconnect repeats: one line per interruption, as SSH.
        noteReconnectFailure(telnetError!);
      }
      _onTelnetStateChanged?.call();
    }
  }

  _LocalTerminalSession.desktop(this.host, DesktopSession value)
    : connection = null,
      log = null {
    connected.value = false;
    attachDesktop(value);
  }

  /// Binds [value] as this tab's desktop. A retry replaces a never-connected
  /// session; the replaced one is closed and can no longer change this tab.
  void attachDesktop(DesktopSession value) {
    desktop = value;
    value.addListener(() {
      if (!_closed && identical(desktop, value)) {
        connected.value = value.state == 'connected';
      }
    });
  }
  final String id = const Uuid().v4();
  HostRecord host;
  SshConnection? connection;
  SessionRecovery? recovery;
  int connectionGeneration = 0;
  LocalConsole? console;
  String? consoleSerialPort;
  int? consoleBaudRate;
  LocalShellLaunch? consoleShell;
  DesktopSession? desktop;

  /// A terminal tab that was moved here from another Atermius window: the
  /// session is that window's, and [console] passes on what is typed.
  LiveTerminalWindowClient? moved;

  /// The saved Host a moved tab belongs to in the window it came from.
  String? movedHostId;

  /// Shown here for another window, which keeps the session (a terminal
  /// through [moved], a desktop through its mirror).
  bool get isMoved => moved != null || desktop is MirroredDesktopSession;

  WindowTabMergeClient? get tabMerge {
    final remoteDesktop = desktop;
    return moved?.tabMerge ??
        (remoteDesktop is MirroredDesktopSession
            ? remoteDesktop.tabMerge
            : null);
  }

  /// Set only for Telnet tabs (never SSH/Console); SSH-only tools check
  /// [connection], which stays null here.
  TelnetSession? telnet;
  TelnetConnectCancellation? _telnetCancellation;
  VoidCallback? _onTelnetStateChanged;
  String? telnetState;
  String? telnetError;
  Future<void> telnetReady = Future<void>.value();
  bool get isTelnet =>
      host.protocol == HostProtocol.telnet && desktop == null && console == null;
  final terminal = MirroredTerminal(
    maxLines: terminalScrollbackLines,
    scrollback: newTerminalScrollback(),
  );
  final connected = ValueNotifier<bool>(true);
  final viewKey = GlobalKey<_LocalSshTerminalDialogState>();
  bool _sshViewShown = false;
  StreamSubscription<String>? _stdout, _stderr;
  bool _closed = false;
  Future<void>? _closing;
  Future<void> disconnect() async {
    if (_closed) return;
    recovery?.blockAutomatic();
    // A disconnect during the initial attempt is the same as stop loading.
    progress.cancel();
    final ssh = sshCancellation;
    sshCancellation = null;
    unawaited(ssh?.cancel());
    connectionGeneration++;
    _resetOutputCoalescer(flushPending: false);
    _telnetCancellation?.cancel();
    _telnetCancellation = null;
    final output = _stdout, errors = _stderr, oldTelnet = telnet;
    _stdout = null; _stderr = null; telnet = null;
    if (isTelnet) telnetState = 'disconnected';
    telnetError = null;
    log?.markClosed(SessionLogEndReason.user);
    connected.value = false;
    recovery?.update(connected: false);
    await output?.cancel();
    await errors?.cancel();
    await oldTelnet?.close();
    await connection?.close();
  }
  Future<void> close() => _closing ??= _close();
  Future<void> _close() async {
    if (_closed) return;
    _closed = true;
    _resetOutputCoalescer(flushPending: false);
    progress.retire();
    final cancellation = sshCancellation;
    sshCancellation = null;
    unawaited(cancellation?.cancel());
    recovery?.dispose();
    recovery = null;
    log?.markClosed(SessionLogEndReason.user);
    connected.value = false;
    terminal.onOutput = null;
    terminal.onResize = null;
    await Future.wait([
      if (_stdout != null) _stdout!.cancel(),
      if (_stderr != null) _stderr!.cancel(),
    ]);
    await terminal.closeMirror();
    _telnetCancellation?.cancel();
    _telnetCancellation = null;
    _onTelnetStateChanged = null;
    await telnet?.close();
    await connection?.close();
    await console?.close();
    await desktop?.close();
    desktop?.dispose();
    connected.dispose();
  }
}

class _LocalSshTerminalDialog extends StatefulWidget {
  const _LocalSshTerminalDialog({
    required this.session,
    required this.repository,
    required this.host,
    required this.connection,
    required this.fontSize,
    required this.theme,
    required this.shortcuts,
    required this.tools,
    required this.active,
    required this.visible,
    required this.onDisconnect,
    required this.onToolsChanged,
    super.key,
  });

  final _LocalTerminalSession session;
  final LocalHostRepository repository;
  final bool active;
  final bool visible;
  final VoidCallback onDisconnect;
  final VoidCallback onToolsChanged;
  final HostRecord host;
  final SshConnection connection;
  final int fontSize;
  final VaultTerminalThemeChoice theme;
  final TerminalShortcutBindings shortcuts;
  final TerminalToolsWorkspace tools;

  @override
  State<_LocalSshTerminalDialog> createState() =>
      _LocalSshTerminalDialogState();
}

class _LocalSshTerminalDialogState extends State<_LocalSshTerminalDialog> {
  Widget? get toolsSidebar => _searchOpen ? _toolsSidebar() : null;

  /// Input focus of this pane, driven by the workspace's shared keybar.
  FocusNode get terminalFocus => _terminalFocus;

  void _updateTools(VoidCallback change) {
    setState(change);
    widget.onToolsChanged();
  }

  void toggleTools() {
    if (_searchOpen) {
      _closeSearch();
      _terminalFocus.requestFocus();
    } else {
      _openTools(TerminalToolsSection.search);
    }
  }

  Terminal get _terminal => widget.session.terminal;
  final TerminalController _terminalController = TerminalController();
  final FocusNode _terminalFocus = FocusNode(debugLabel: 'Local SSH input');
  final ScrollController _terminalScrollController = ScrollController();
  TextEditingController get _searchQuery => widget.tools.query;
  FocusNode get _searchFocusNode => widget.tools.focus;
  final List<TerminalHighlight> _searchHighlights = [];
  TerminalHighlight? _selectedSearchHighlight;
  List<TerminalSearchMatch> _searchMatches = const [];
  Timer? _searchTimer;
  int _selectedSearchMatch = -1;
  bool get _searchOpen => widget.tools.open;
  TerminalToolsSection get _toolsSection => widget.tools.section;
  TerminalSearchHistory get _searchHistory => widget.tools.history;
  late final LocalShellHistory _history;
  late final bool _restoreFocusWithoutKeyboard;
  bool _searching = false;
  bool _searchTruncated = false;
  bool _searchQueryTooLong = false;

  /// True while a refresh is owed to something the user did (a new query,
  /// stepping with no results yet, returning to this tab). Only that refresh
  /// scrolls to the selected hit: refreshes caused by new terminal output keep
  /// the hits current but leave the scroll position alone, otherwise a
  /// terminal that keeps printing would pull the view back to the selected
  /// hit every time the user scrolls away from it.
  bool _revealSearchAfterRefresh = false;

  @override
  void initState() {
    super.initState();
    _terminal.addListener(_onTerminalChanged);
    _restoreFocusWithoutKeyboard = !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.android &&
        widget.session._sshViewShown;
    if (widget.active) widget.session._sshViewShown = true;
    _history = LocalShellHistory(
      repository: widget.repository,
      hostId: widget.host.id,
      terminalId: widget.session.id,
    );
    _terminal.onPrivateOSC = _history.accept;
    unawaited(_history.load());
    // The workspace builds its shared keybar from this mounted state.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      widget.onToolsChanged();
      if (widget.active && _searchOpen && _searchQuery.text.isNotEmpty) {
        _searchAndReveal();
      }
      if (widget.active && !_searchOpen && _restoreFocusWithoutKeyboard) {
        _focusActiveTerminal();
      }
    });
  }

  @override
  void didUpdateWidget(covariant _LocalSshTerminalDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.active) {
      _terminalFocus.unfocus();
      if (oldWidget.active) {
        _searchTimer?.cancel();
        _searchTimer = null;
        _clearSearchHighlights();
        _searchMatches = const [];
        _selectedSearchMatch = -1;
        _revealSearchAfterRefresh = false;
      }
    }
    if (widget.active && !oldWidget.active) {
      widget.session._sshViewShown = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !widget.active) return;
        if (_searchOpen) _searchAndReveal();

        _focusActiveTerminal();
      });
    }
  }

  void _focusActiveTerminal() {
    final view = terminalTouchKeyboardOnDemand
        ? _terminalFocus.context?.findAncestorStateOfType<TerminalViewState>()
        : null;
    if (view != null) {
      view.requestFocusWithoutKeyboard();
    } else {
      _terminalFocus.requestFocus();
    }
  }

  @override
  void dispose() {
    _history.dispose();
    _terminal.onPrivateOSC = null;
    _searchTimer?.cancel();
    _terminal.removeListener(_onTerminalChanged);
    _clearSearchHighlights();
    _terminalController.dispose();
    _terminalFocus.dispose();
    _terminalScrollController.dispose();
    super.dispose();
  }

  void _onTerminalChanged() {
    if (!widget.active || !_searchOpen || _searchQuery.text.isEmpty) return;
    _searchTimer ??= Timer(const Duration(milliseconds: 120), _refreshMatches);
  }

  void _onSearchChanged(String query) {
    _searchTimer?.cancel();
    _clearSearchHighlights();
    _updateTools(() {
      _searchMatches = const [];
      _selectedSearchMatch = -1;
      _searching = query.isNotEmpty;
      _searchTruncated = false;
      _searchQueryTooLong = false;
    });
    _revealSearchAfterRefresh = query.isNotEmpty;
    if (query.isEmpty) return;
    _searchTimer = Timer(const Duration(milliseconds: 160), _refreshMatches);
  }

  /// Searches now on the user's behalf and scrolls to the selected hit.
  void _searchAndReveal() {
    _revealSearchAfterRefresh = true;
    _refreshMatches();
  }

  void _refreshMatches() {
    _searchTimer = null;
    final reveal = _revealSearchAfterRefresh;
    _revealSearchAfterRefresh = false;
    final result = searchTerminalBuffer(_terminal, _searchQuery.text);
    if (!mounted) return;
    _updateTools(() {
      _searchMatches = result.matches;
      _selectedSearchMatch = refreshedSearchIndex(result.matches, _selectedSearchHighlight?.p1,
      );
      _searching = false;
      _searchTruncated = result.truncated;
      _searchQueryTooLong = result.queryTooLong;
    });
    _paintSearchMatches();
    if (reveal && _searchMatches.isNotEmpty) _revealSelectedMatch();
  }

  void _openSearch() {
    if (!mounted) return;
    _updateTools(() {
      widget.tools.show(TerminalToolsSection.search);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.active && _searchOpen && widget.tools.showQuery)
        _searchFocusNode.requestFocus();
    });
  }

  void toggleSearchField() =>
      _updateTools(() => widget.tools.toggleQuery(_terminalFocus));

  void _closeSearch() {
    _searchTimer?.cancel();
    _searchTimer = null;
    widget.tools.close();
    _clearSearchHighlights();
    _revealSearchAfterRefresh = false;
    _updateTools(() {
      _searchMatches = const [];
      _selectedSearchMatch = -1;
      _searching = false;
      _searchTruncated = false;
      _searchQueryTooLong = false;
    });
  }

  void _moveSearch(bool forward) {
    if (!_searchOpen) {
      _openSearch();
      return;
    }
    if (_searchQuery.text.isEmpty) return;
    if (_searchMatches.isEmpty) {
      if (!_searching) _searchAndReveal();
      return;
    }
    _updateTools(() {
      _selectedSearchMatch = forward
          ? (_selectedSearchMatch + 1) % _searchMatches.length
          : (_selectedSearchMatch - 1 + _searchMatches.length) %
                _searchMatches.length;
    });
    _paintSelectedSearchMatch();
    _revealSelectedMatch();
  }

  void _dispatchTerminalShortcut(TerminalShortcutAction action) {
    switch (action) {
      case TerminalShortcutAction.search:
        toggleSearchField();
      case TerminalShortcutAction.searchNext:
        _moveSearch(true);
      case TerminalShortcutAction.searchPrevious:
        _moveSearch(false);
      case TerminalShortcutAction.disconnect:
        widget.onDisconnect();
    }
  }

  KeyEventResult _handleTerminalKeyEvent(FocusNode _, KeyEvent event) {
    final windowResult = handleNewWindowKeyEvent(context, event);
    if (windowResult == KeyEventResult.handled) return windowResult;
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    return dispatchTerminalShortcut(
      bindings: widget.shortcuts,
      logicalKey: event.logicalKey,
      controlPressed: HardwareKeyboard.instance.isControlPressed,
      metaPressed: HardwareKeyboard.instance.isMetaPressed,
      altPressed: HardwareKeyboard.instance.isAltPressed,
      shiftPressed: HardwareKeyboard.instance.isShiftPressed,
      platform: defaultTargetPlatform,
      onAction: _dispatchTerminalShortcut,
    );
  }

  String get _searchStatus => terminalSearchCountLabel(
    matchCount: _searchMatches.length,
    selectedIndex: _selectedSearchMatch,
    truncated: _searchTruncated,
    searching: _searching,
    queryTooLong: _searchQueryTooLong,
  );

  void _clearSearchHighlights() {
    _selectedSearchHighlight?.dispose();
    _selectedSearchHighlight = null;
    for (final highlight in _searchHighlights) {
      highlight.dispose();
    }
    _searchHighlights.clear();
  }

  void _paintSearchMatches() {
    _clearSearchHighlights();
    final buffer = _terminal.buffer;
    final theme = readTerminalColorTheme(context, widget.theme);
    for (final match in _searchMatches) {
      if (match.start.y >= buffer.lines.length ||
          match.end.y >= buffer.lines.length) {
        continue;
      }
      _searchHighlights.add(
        _terminalController.highlight(
          p1: buffer.createAnchorFromOffset(match.start),
          p2: buffer.createAnchorFromOffset(match.end),
          color: theme.searchHitBackground,
        ),
      );
    }
    _paintSelectedSearchMatch();
  }

  void _paintSelectedSearchMatch() {
    _selectedSearchHighlight?.dispose();
    _selectedSearchHighlight = null;
    if (_searchMatches.isEmpty ||
        _selectedSearchMatch < 0 ||
        _selectedSearchMatch >= _searchMatches.length) {
      return;
    }
    final match = _searchMatches[_selectedSearchMatch];
    final buffer = _terminal.buffer;
    if (match.start.y >= buffer.lines.length ||
        match.end.y >= buffer.lines.length) {
      return;
    }
    _selectedSearchHighlight = _terminalController.highlight(
      p1: buffer.createAnchorFromOffset(match.start),
      p2: buffer.createAnchorFromOffset(match.end),
      color: readTerminalColorTheme(
        context,
        widget.theme,
      ).searchHitBackgroundCurrent,
    );
  }

  void _revealSelectedMatch() {
    if (_selectedSearchMatch < 0 ||
        _selectedSearchMatch >= _searchMatches.length) {
      return;
    }
    final row = _searchMatches[_selectedSearchMatch].start.y;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_terminalScrollController.hasClients) return;
      final position = _terminalScrollController.position;
      final totalHeight = position.maxScrollExtent + position.viewportDimension;
      final rowCount = _terminal.buffer.lines.length;
      if (rowCount == 0) return;
      final rowHeight = totalHeight / rowCount;
      final target = (row * rowHeight - position.viewportDimension / 2).clamp(
        0.0,
        position.maxScrollExtent,
      );
      _terminalScrollController.jumpTo(target);
    });
  }

  void _openTools(TerminalToolsSection section) {
    _terminalFocus.unfocus();
    _openSearch();
    _updateTools(() => widget.tools.show(section));
  }

  Future<void> _configureHistory() async {
    await showAppDialog<void>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: Text(context.l10n.bashInputHistory),
          content: SizedBox(
            width: appDialogWidth(context, 460),
            child: Text(
              context.l10n.afterEnablingCopyTheSetupCommand),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(context.l10n.close2),
            ),
            if (_history.enabled)
              TextButton(
                onPressed: () {
                  _history.disable();
                  update(() {});
                },
                child: Text(context.l10n.stopCapture),
              ),
            FilledButton(
              onPressed: () async {
                try {
                  final setup = _history.enable();
                  await Clipboard.setData(ClipboardData(text: setup));
                  if (context.mounted) Navigator.pop(context);
                } catch (_) {
                  _history.disable();
                }
              },
              child: Text(context.l10n.enableAndCopySetupCommand),
            ),
          ],
        ),
      ),
    );
  }

  Widget _toolsSidebar() => TerminalToolsSidebar(
    section: _toolsSection,
    showQuery: widget.tools.showQuery,
    onSection: (section) => _updateTools(() => widget.tools.show(section)),
    onClose: _closeSearch,
    query: _searchQuery,
    queryFocus: _searchFocusNode,
    onQuery: _onSearchChanged,
    searchStatus: _searchStatus,
    previous: _searchMatches.isEmpty ? null : () => _moveSearch(false),
    next: _searchMatches.isEmpty ? null : () => _moveSearch(true),
    searchHistory: _searchHistory,
    onSearchKey: _handleTerminalKeyEvent,
    loadCommands: () async => terminalQuickCommands(
      (await widget.repository.listSnippets()).map((r) => r.snippet),
    ),
    editCommand: (item) async {
      final old = item == null
          ? null
          : await widget.repository.getSnippet(item.id);
      if (!mounted) return;
      if (item != null &&
          (old == null ||
              old.snippet.body != item.command ||
              terminalQuickCommands([old.snippet]).isEmpty))
        {
throw StateError(context.l10n.snippetChanged);
}
      final draft = await editTerminalQuickCommand(context, existing: item);
      if (draft == null || !mounted || widget.session._closed) return;
      if (old == null) {
        await widget.repository.createSnippet(draft);
      } else {
        await widget.repository.updateSnippet(
          updateTerminalQuickCommand(old.snippet, draft),
          expectedRevisionId: old.revisionId,
        );
      }
    },
    deleteCommand: (item) async {
      final old = await widget.repository.getSnippet(item.id);
      if (old != null)
        await widget.repository.deleteSnippet(
          old.id,
          expectedRevisionId: old.revisionId,
        );
    },
    history: () => _history.items,
    historyChanges: _history,
    historyNotice: () => _history.storageFailed
        ? context.l10n.couldntSaveHistoryCommandsInMemory
        : _history.enabled
        ? null
        : context.l10n.completedCommandsAreRecordedAfterEnabling,
    onConfigureHistory: _configureHistory,
    onClearHistory: _history.clear,
    onInsert: (command) {
      if (!widget.active ||
          widget.session._closed ||
          !widget.session.connected.value ||
          !isSafeTerminalCommand(command))
        return false;
      _terminal.onOutput?.call(command);
      _terminalFocus.requestFocus();
      return true;
    },
  );

  @override
  Widget build(BuildContext context) => ExcludeFocus(
    excluding: !widget.active,
    child: Scaffold(
      body: Column(
        children: [
          Expanded(
            child: TerminalContextMenu(
              id: widget.session.id,
              canPaste: () => widget.session.connected.value,
              child: WallpaperTerminalBackdrop(
              child: TerminalFontZoom(
                terminal: _terminal,
                builder: (context, fontScale) => TerminalView(
                  _terminal,
                  foregroundDecorator: TerminalKeywordHighlighter.instance,
                  onLinkTap: showTerminalLink,
                  onBeforePaste: (ctx, text) => confirmTerminalPaste(
                    ctx,
                    text,
                    bracketedPasteActive: _terminal.bracketedPasteMode,
                  ),
                  key: const ValueKey('local_ssh_terminal_view'),
                  readOnly: !widget.session.connected.value,
                  // The Home IndexedStack still lays out its hidden terminal.
                  // Its transient space must not change the remote PTY grid.
                  autoResize: widget.visible,
                  controller: _terminalController,
                  scrollController: _terminalScrollController,
                  focusNode: _terminalFocus,
                  autofocus:
                      widget.active &&
                      !_searchOpen &&
                      !_restoreFocusWithoutKeyboard,
                  showKeyboardOnTap: !terminalTouchKeyboardOnDemand,
                  keyboardAppearance: Theme.of(context).brightness,
                  onKeyEvent: _handleTerminalKeyEvent,
                  padding: TerminalToolsInset.padding(context, 12),
                  backgroundOpacity: wallpaperTerminalBackgroundOpacity(
                    context,
                  ),
                  textStyle: TerminalStyle(
                    fontSize: widget.fontSize.toDouble() * fontScale,
                    fontFamily: 'monospace',
                  ),
                  theme: terminalColorThemeOf(
                    context,
                    widget.theme,
                    usesWallpaper: true,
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
