part of '../app_shell.dart';

/// The extra cloud destinations live under Settings. Groups are folders on
/// the Hosts tab. The controller still owns navigation, including requests
/// from outside the tab bar and the default page saved in the Vault.
HomeDestination _iosDestination(WorkspacePage page) => switch (page) {
  WorkspacePage.hosts ||
  WorkspacePage.groups ||
  WorkspacePage.terminal ||
  WorkspacePage.admin => HomeDestination.hosts,
  WorkspacePage.sftp => HomeDestination.files,
  WorkspacePage.snippets => HomeDestination.snippets,
  WorkspacePage.forwarding ||
  WorkspacePage.settings => HomeDestination.settings,
  WorkspacePage.credentials => HomeDestination.keychain,
  WorkspacePage.sync ||
  WorkspacePage.audit ||
  WorkspacePage.logs ||
  WorkspacePage.devices ||
  WorkspacePage.savedWorkspaces => HomeDestination.settings,
};

WorkspacePage _iosRootPage(HomeDestination tab) => switch (tab) {
  HomeDestination.hosts || HomeDestination.groups => WorkspacePage.hosts,
  HomeDestination.files => WorkspacePage.sftp,
  HomeDestination.snippets => WorkspacePage.snippets,
  HomeDestination.forwarding => WorkspacePage.forwarding,
  HomeDestination.keychain => WorkspacePage.credentials,
  HomeDestination.settings => WorkspacePage.settings,
  HomeDestination.logs => WorkspacePage.logs,
};

extension _CloudPhoneWorkspace on _AppShellState {
  /// With no banners, the navigation bar paints behind the status icons.
  /// Otherwise the banners consume the top inset once for both layers.
  Widget _iosWorkspace(BuildContext context, WorkspaceChromeSurface surface) =>
      ListenableBuilder(
        listenable: credentialVisibilityFor(app),
        child: _iosSessionLayers(context, surface),
        builder: (context, child) {
          final visible = credentialVisibilityShowsAdminVisible(app);
          final deleting = app.activeVault?.status == 'deleting';
          return SafeArea(
            top:
                visible ||
                deleting ||
                app.insecureServerOrigin != null ||
                app.databaseRecoveryRequired,
            bottom: false,
            left: false,
            right: false,
            child: Column(
              children: [
                if (visible) CredentialVisibilityIndicator(app: app),
                if (app.insecureServerOrigin case final origin?)
                  InsecureServerIndicator(
                    key: const ValueKey('insecure_server_banner'),
                    origin: origin,
                    strip: true,
                  ),
                if (app.databaseRecoveryRequired)
                  _databaseRecoveryWarning(context),
                if (deleting) VaultReadOnlyBanner(vault: app.activeVault!),
                Expanded(child: child!),
              ],
            ),
          );
        },
      );

  Widget _iosSessionLayers(
    BuildContext context,
    WorkspaceChromeSurface surface,
  ) {
    final page = _sessionAreaShown ? _lastHomePage : app.page;
    final hasVault = app.activeVault != null;
    final destination = _iosDestination(page);
    final live = _liveTabs(context);
    final current =
        live
            .where((tab) => tab.id == _sessionWorkspace.selectedId)
            .firstOrNull ??
        live.firstOrNull;
    final currentId = current?.id;
    final active = app.terminalTabFor(currentId ?? '');
    final file = current?.isFile == true;
    final subtitles = {
      for (final tab in live)
        tab.id: tab.isFile
            ? context.l10n.fileManager
            : tab.host != null
            ? formatIosHostEndpoint(tab.host!)
            : tab.status ?? context.l10n.console,
    };
    void home() {
      if (!mounted) return;
      FocusManager.instance.primaryFocus?.unfocus();
      _iosHomeFileId = _selectedFileId;
      app.showWorkspacePage(page);
    }

    void newConnection() {
      if (mounted) _selectWorkspaceTab('hosts');
    }

    void select(String id) {
      if (!mounted || app.workspaceLocked) return;
      if (_fileTabs.find(id) != null ||
          app.visibleTerminalTabs.any((t) => !t.closed && t.id == id)) {
        _selectWorkspaceTab(id);
      }
    }

    void close(String id) {
      if (mounted && !app.workspaceLocked) unawaited(_closeWorkspaceTab(id));
    }

    final homeShell = IosHomeShell(
      // Adding/removing the Vault-only tabs changes the navigator indices.
      key: ValueKey(hasVault),
      destinations: hasVault
          ? IosHomeShell.defaultDestinations
          : const [HomeDestination.hosts, HomeDestination.settings],
      badges: {HomeDestination.settings: app.unresolvedConflictCount},
      selected: destination,
      onSelect: (tab) => app.showWorkspacePage(_iosRootPage(tab)),
      accessory: live.isEmpty
          ? null
          : IosLiveSessionPill(
              sessions: live,
              currentId: currentId,
              subtitles: subtitles,
              connectingIds: {
                for (final tab in app.visibleTerminalTabs)
                  if (tab.connectProgress.isLoading ||
                      tab.state == 'connecting' ||
                      tab.state == 'reconnecting')
                    tab.id,
              },
              onResume: select,
              onShowSwitcher: () => showIosSessionSwitcher(
                context,
                sessions: live,
                selectedId: currentId,
                previewBuilder: _tabPreview,
                subtitles: subtitles,
                onSelect: select,
                onClose: close,
                onNewConnection: newConnection,
              ),
            ),
      tabWrapper: (tabContext, tab, navigator) {
        final hosts =
            tab == HomeDestination.hosts || tab == HomeDestination.files;
        final shown = tab == destination ? page : _iosRootPage(tab);
        return DialogFrame(
          id: 'home:${shown.name}',
          child: hosts && hasVault
              ? _cloudPage(
                  _iosRootPage(tab),
                  iosNavigator: navigator,
                  homeActions: _homeActions(tabContext),
                )
              : navigator,
        );
      },
      tabBuilder: (_, tab) {
        if (hasVault &&
            (tab == HomeDestination.hosts || tab == HomeDestination.files)) {
          return IosHostsTab(files: tab == HomeDestination.files);
        }
        return _cloudPage(
          tab == HomeDestination.settings && tab == destination
              ? page
              : _iosRootPage(tab),
        );
      },
    );

    final connection = active?.state == 'connected' ? active?.connection : null;
    return IosSessionStack(
      home: homeShell,
      detail: live.isEmpty && !_sessionAreaShown
          ? const SizedBox.shrink()
          : _cloudPage(WorkspacePage.terminal),
      showDetail: _sessionAreaShown,
      onBack: home,
      terminalColor: terminalColorThemeOf(
        context,
        app.terminalTheme,
        usesWallpaper: true,
      ).background,
      loadingBackground: surface.backgroundColor,
      terminalBackground: surface.terminalBackground,
      isFileTab: file,
      hasKeybar:
          active?.takesTerminalKeybar == true &&
          !_sessionWorkspace.sessionIds.any((id) => _fileTabs.find(id) != null),
      barBuilder: (background, onOverlay, onWallpaper) => ListenableBuilder(
        listenable: sshTransferActivity,
        builder: (context, _) => IosSessionBar(
          sessions: live,
          selectedId: currentId ?? '',
          sessionSubtitles: subtitles,
          previewBuilder: _tabPreview,
          backLabel: homeDestinationLabel(context.l10n, destination),
          onBack: home,
          onSelect: select,
          onClose: close,
          onDisconnect: (id) => unawaited(app.disconnectTerminalTab(id)),
          onSftp: (id) => unawaited(_openSessionFiles(id)),
          onNewConnection: newConnection,
          onToggleTools: active != null && active.desktop == null
              ? () => _terminalPageKey.currentState?.toggleTools()
              : null,
          paneActions: active == null
              ? null
              : () =>
                    _terminalPageKey.currentState?.phonePaneActions(
                      active.id,
                    ) ??
                    const [],
          actions: current == null
              ? const []
              : _iosSessionActions(context, current),
          activeHealth: sshConnectionHealthOf(connection),
          onProbeHealth: connection == null
              ? null
              : () => unawaited(probeSshConnectionLiveness(connection)),
          transferActive: sshTransferActivity.activeCount > 0,
          backgroundColor: background,
          onTerminalOverlay: onOverlay,
          onWallpaperPage: onWallpaper,
        ),
      ),
    );
  }

  List<WorkspaceAction> _iosSessionActions(
    BuildContext context,
    WorkspaceTab tab,
  ) {
    final l10n = context.l10n;
    final id = tab.id;
    return [
      ...tab.remoteActions,
      if (tab.canOpenFiles && !tab.isFile)
        WorkspaceAction(
          'cloud_scp',
          l10n.scpFileManager,
          Icons.sync_alt_rounded,
          () => _openSessionFiles(id, protocol: SshTransferProtocol.scp),
          enabled: tab.isConnected,
        ),
      if (tab.host != null)
        WorkspaceAction(
          'tab_copy_login',
          l10n.copyLoginInfo,
          IosIcons.keychain,
          () => _copySessionLogin(id),
        ),
      WorkspaceAction(
        'cloud_tab_properties',
        l10n.properties,
        IosIcons.info,
        () => _showSessionProperties(id),
      ),
      WorkspaceAction(
        'cloud_tab_duplicate',
        l10n.duplicateTab,
        IosIcons.copy,
        () => _duplicateWorkspaceTab(id),
      ),
      if (tab.audio case final audio?)
        WorkspaceAction(
          'cloud_sound',
          audio.muted ? l10n.desktopSoundUnmute : l10n.desktopSoundMute,
          audio.muted ? Icons.volume_up_rounded : Icons.volume_off_rounded,
          () => audio.setMuted(!audio.muted),
        ),
      if (tab.canEndCloudSsh)
        WorkspaceAction(
          'cloud_end_session',
          l10n.cloudSshCloseWindow,
          Icons.cloud_off_rounded,
          () => _endCloudWorkspaceTab(id),
          destructive: true,
        ),
    ];
  }
}
