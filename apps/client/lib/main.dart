import 'domain/host_sort.dart';
import 'storage/host_sort_store.dart';
import 'platform/file_window_tracking.dart';
import 'platform/server_hosted.dart';
import 'desktop/desktop_keyboard_mode.dart';
import 'storage/desktop_keyboard_store.dart';
import 'desktop/keyboard_capture.dart';
import 'storage/keyboard_capture_store.dart';
import 'desktop/rdp_local_drives.dart';
import 'storage/rdp_local_drives_store.dart';
import 'storage/serialized_secure_storage.dart';

import 'dart:async';

import 'package:flutter/cupertino.dart'
    show CupertinoActivityIndicator, CupertinoButton;
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart' show BrowserContextMenu;
import 'package:sodium/sodium_sumo.dart';
import 'package:xterm/xterm.dart' show TerminalClipboard;

import 'app_controller.dart';
import 'app_update/app_update_controller.dart';
import 'ui/app_update_widgets.dart';
import 'app_update/app_update_platform.dart';
import 'mcp/mcp_listener_lifecycle.dart';
import 'mcp/mcp_service.dart';
import 'platform/login_item.dart' show backgroundStartArgument, launchedAtLogin;
import 'platform/resident_beacon.dart';
import 'platform/app_background.dart';
import 'platform/app_background_host.dart';
import 'platform/background_agent.dart';
import 'platform/mcp_foreground.dart';
import 'remote_access/contracts.dart' show BackgroundKeepAliveRegistry;
import 'desktop/window/desktop_window.dart';
import 'desktop/window/desktop_window_page.dart';
import 'platform/android_trackpad.dart';
import 'platform/application_windows.dart';
import 'platform/window_chrome.dart';
import 'platform/file_drop_region.dart' show initializeFileDrop;
import 'platform/files_window_launch.dart';
import 'platform/web_monospace_font.dart';
import 'terminal/live_terminal_window.dart';
import 'ui/app_motion.dart';
import 'ui/clipboard_paste.dart';
import 'terminal/moved_tab.dart';
import 'ui/window_caption.dart';
import 'ui/workspace_controls.dart';
import 'crypto/vault_crypto.dart';
import 'storage/application_reload.dart';
import 'storage/client_database.dart';
import 'storage/database_quarantine.dart';
import 'storage/local_profile_catalog.dart';
import 'storage/local_profile_service.dart';
import 'storage/secure_store.dart';
import 'storage/sync_preference_store.dart';
import 'storage/web_storage_policy.dart';
import 'storage/workspace_mode_store.dart';
import 'ui/workspace_mode_settings.dart';
import 'ui/new_window.dart';
import 'storage/insecure_web_storage_stub.dart'
    if (dart.library.js_interop) 'storage/insecure_web_storage_web.dart'
    as insecure_web_storage;
import 'ui/app_shell.dart';
import 'ui/app_density.dart';
import 'ui/app_theme.dart';
import 'ui/apple_hig.dart';
import 'ui/ios_native/ios_entry_header.dart';
import 'ui/ios_native/ios_native.dart';
import 'ui/auth_flow.dart';
import 'ui/browser_storage_status_card.dart';
import 'ui/device_code_login_panel.dart';
import 'ui/local_profile_flow.dart';
import 'ui/local_vault_import_card.dart';
import 'ui/locked_workspace_screen.dart';
import 'ui/offline_workspace_screen.dart';
import 'ui/settings_scaffold.dart' show SettingsCard, SettingsCards;
import 'l10n/l10n.dart';
import 'storage/app_language_store.dart';
import 'storage/app_theme_store.dart';
import 'ui/app_animations.dart';
import 'ui/app_theme_mode.dart';
import 'storage/wallpaper_store.dart';
import 'ui/wallpaper.dart';
import 'sync/wallpaper_sync.dart';
import 'sync/local_vault_import.dart';
import 'storage/keyword_highlight_store.dart';
import 'storage/terminal_palette_store.dart';
import 'terminal/keyword_highlighter.dart';
import 'ui/terminal_palette.dart';
import 'storage/paste_safety_store.dart';
import 'storage/tab_duplicate_store.dart';
import 'desktop/rdp_acceleration.dart';
import 'storage/app_animations_store.dart';
import 'storage/session_reconnect_store.dart';
import 'storage/ssh_keepalive_store.dart';
import 'ssh/ssh_keepalive_policy.dart';
import 'storage/terminal_scrollback_store.dart';
import 'terminal/paste_safety.dart';
import 'terminal/session_reconnect_policy.dart';
import 'terminal/terminal_scrollback.dart';
import 'terminal/scrollback_spill_store.dart';
import 'ui/app_language_settings.dart';
import 'ui/tab_duplicate_setting.dart';
import 'cloud/cloud_access_api.dart';
import 'cloud/cloud_access_crypto.dart';
import 'cloud/icloud_sync.dart';
import 'cloud/pending_cloud_link.dart';
import 'storage/local_host_repository.dart';
import 'storage/local_profile_resume_store.dart';
import 'storage/local_vault_database.dart';
import 'ui/cloud_access/guest_app.dart';
import 'web/page_address.dart';
import 'web/splash_bridge.dart';

part 'ui/ios_native/workspace_entry_ios.dart';

Future<void> main(List<String> arguments) async {
  // Desktop: a newer version that was installed in the background takes over
  // here, before anything of this one starts. See lib/app_update.
  arguments = await appUpdateStartup(arguments);
  WidgetsFlutterBinding.ensureInitialized();
  serializeSecureStorageCalls();
  // Bounded browser-drop policy + central drop cleanup before any root runs.
  initializeFileDrop();
  if (RdpAcceleration.supported) await RdpAcceleration.instance.initialized;
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    initializeAndroidTrackpad();
  }
  // Terminal pastes say why when there is nothing to paste (an empty clip,
  // an image, or a read the system refused) instead of doing nothing.
  TerminalClipboard.read = (context) =>
      readClipboardForPaste(context, maxBytes: terminalPasteMaxBytes);
  // Background Service and Auto Start belong to the app (design §11): MCP
  // and Remote Access keep the process running through its keep-alive
  // reasons, never through settings of their own.
  final background = AppBackgroundController.instance;
  BackgroundKeepAliveRegistry.instance = background;
  background.agentTexts = () => BackgroundAgentTexts(
    channelName: currentL10n.appBackgroundNotificationChannel,
    title: currentL10n.appBackgroundNotificationTitle,
    stop: currentL10n.appBackgroundNotificationStop,
    labels: {
      BackgroundAgentReason.remoteAccess:
          currentL10n.appBackgroundReasonRemoteAccess,
      BackgroundAgentReason.boot: currentL10n.appBackgroundReasonBoot,
    },
  );
  // The background notification's Stop (Android) ends MCP for this run:
  // it does not start again by itself until the next launch.
  McpService.instance.autoStartSuppressed = () => background.stoppedThisRun;
  _keepAliveForMcp(background);
  McpListenerLifecycle.install(
    McpService.instance,
    text: () => McpForegroundText(
      channelName: currentL10n.appBackgroundNotificationChannel,
      title: currentL10n.appBackgroundNotificationTitle,
      body: currentL10n.appBackgroundReasonMcp(
        McpService.instance.endpoint?.port ?? 8765,
      ),
      stopLabel: currentL10n.appBackgroundNotificationStop,
    ),
  );
  McpNativeBridge.install(McpService.instance);
  // Android: a window that attaches again to the engine that kept running
  // in the background brings MCP back (it stops while no window shows it).
  background.installAndroid(
    onEngineReattached: () {
      final mcp = McpService.instance;
      if (mcp.enabled && !mcp.running && !background.stoppedThisRun) {
        unawaited(mcp.resume().catchError((Object _) {}));
      }
    },
  );
  // Background Service: Atermius may already run hidden behind its
  // notification-area icon. An ordinary start then brings that window back
  // and ends here, before anything of this one is shown.
  if (arguments.isEmpty) await handOverToHiddenInstance();
  // Web only: gives terminals (also a visitor's) a real fixed-width font.
  unawaited(loadWebMonospaceFont());
  if (kIsWeb) {
    // The app draws its own right-click menus; the browser's would open on
    // top of them. Fields then get the in-app text menu instead.
    unawaited(BrowserContextMenu.disableContextMenu());
    // Page links (/settings, /hosts, …) are kept by the workspace itself.
    takeOverBrowserAddress();
    // Temporary-link visitors get a separate account-free app. The link
    // secret was already removed from the address bar by share-bootstrap.js.
    PendingCloudLink.capture();
    final slug = guestSlugFromPath(Uri.base.path);
    if (slug != null) {
      await AppLanguageController.instance.load(createAppLanguageStore());
      await AppThemeController.instance.load(createAppThemeStore());
      Future<SodiumSumo>? sodium;
      runApp(
        GuestApp(
          slug: slug,
          secret: ShareLinkSecret.fromFragment(
            PendingCloudLink.takeLinkFragment(),
          ),
          api: GuestApi(origin: Uri.base),
          sodium: () => sodium ??= Future.value(SodiumSumoInit.init()),
        ),
      );
      return;
    }
  }
  LiveTerminalWindowLaunch? terminalLaunch;
  FilesWindowLaunch? filesLaunch;
  DesktopWindowLaunch? desktopLaunch;
  try {
    terminalLaunch = detectLiveTerminalWindow(arguments);
    filesLaunch = detectFilesWindow(arguments);
    desktopLaunch = detectDesktopWindow(arguments);
    validateFileTrackingArguments(arguments, filesLaunch);
    if ([terminalLaunch, filesLaunch, desktopLaunch].nonNulls.length > 1) {
      throw FormatException(currentL10n.conflictingWindowRequests);
    }
  } catch (_) {
    await ApplicationWindows.instance.start(plainWindow: true);
    // A runner asked to start hidden shows nothing by itself; this page
    // must be seen.
    if (arguments.contains(backgroundStartArgument)) {
      unawaited(AppBackgroundHost.showMainWindow());
    }
    await AppLanguageController.instance.load(createAppLanguageStore());
    // Device-local, non-secret UI theme (dark default), shared by every window.
    await AppThemeController.instance.load(createAppThemeStore());
    runApp(
      AppThemeModeBuilder(
        builder: (context, themeMode) => AppLanguageHost(
          builder: (context, locale) => MaterialApp(
            scrollBehavior: const AppleScrollBehavior(),
            locale: locale,
            localizationsDelegates: AppLocalizationSetup.delegates,
            supportedLocales: AppLocalizationSetup.locales,
            theme: buildAppTheme(
              locale: locale,
              brightness: Brightness.light,
              accent: AppThemeController.instance.accent,
            ),
            darkTheme: buildAppTheme(
              locale: locale,
              accent: AppThemeController.instance.accent,
            ),
            themeMode: themeMode,
            builder: (context, child) => WindowsWindowChrome(child: child!),
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: Text(context.l10n.couldntVerifyTheSeparateWindowTry),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return;
  }
  // A monitor window only renders a desktop of another window. A tab that
  // was moved out of another window is shown by an ordinary workspace
  // window: this process starts like any new window and takes the tab in.
  final monitorLaunch = desktopLaunch != null && !desktopLaunch.tab
      ? desktopLaunch
      : null;
  await ApplicationWindows.instance.start(desktopChild: monitorLaunch != null);
  // Connecting now also moves this window to where the tab was dropped.
  final movedTab = MovedTab.start(
    terminal: terminalLaunch,
    desktop: desktopLaunch,
  );
  // The main window owns MCP on this device: MCP the user left enabled starts
  // again by itself once a workspace is unlocked. With Background Service
  // on (Windows, Linux, macOS) the app keeps running behind a tray icon or
  // status item after the window is closed. File and detached windows are
  // separate processes and never compete for the port.
  AppBackgroundHost? backgroundHost;
  final mainWindow =
      terminalLaunch == null && desktopLaunch == null && filesLaunch == null;
  if (mainWindow) {
    McpService.instance.autoStart = true;
    final chrome = WindowChromeController.instance;
    var focused = chrome.state.focused;
    var lastFocused = focused ? DateTime.now().microsecondsSinceEpoch : 0;
    if (McpService.instance.shareDesktopBackend(() => lastFocused)) {
      chrome.addListener(() {
        final next = chrome.state.focused;
        if (next && !focused) {
          lastFocused = DateTime.now().microsecondsSinceEpoch;
        }
        focused = next;
      });
    }
    backgroundHost = AppBackgroundHost.install(
      background,
      texts: () => AppBackgroundTexts(
        tooltip: currentL10n.appTrayTooltip,
        open: currentL10n.appTrayOpen,
        quit: currentL10n.appTrayQuit,
        noticeTitle: currentL10n.appTrayNoticeTitle,
        notice: currentL10n.appTrayNoticeBody,
      ),
    );
    // Auto Start names this executable; a new release is installed at a new
    // path, so the registration is renewed at each start.
    unawaited(background.refreshLoginItem());
  }
  // Started with the system (`--background`, or a macOS login item, which
  // gets no arguments): the runner left the main window hidden and shows
  // nothing by itself. Whatever becomes of the rest of this start, the
  // window appears if nothing has decided within half a minute.
  final startHidden =
      mainWindow &&
      (arguments.contains(backgroundStartArgument) ||
          (arguments.isEmpty && await launchedAtLogin()));
  var hiddenStartDecided = false;
  if (startHidden) {
    Timer(const Duration(seconds: 30), () {
      if (!hiddenStartDecided) unawaited(AppBackgroundHost.showMainWindow());
    });
  }
  // Geometry-only file tracking is ready before any authentication/UI startup.
  await startFileWindowTracking(arguments, filesLaunch);
  // Each preference lives in its own device-local store. Start independent
  // reads together and apply them before the first session can be opened.
  await Future.wait<void>([
    DesktopKeyboardController.instance.load(createDesktopKeyboardStore()),
    KeyboardCaptureController.instance.load(createKeyboardCaptureStore()),
    RdpLocalDrivesController.instance.load(createRdpLocalDrivesStore()),
    AppLanguageController.instance.load(createAppLanguageStore()),
    AppThemeController.instance.load(createAppThemeStore()),
    AppAnimationsController.instance.load(createAppAnimationsStore()),
    WallpaperController.instance.load(
      createWallpaperStore(),
      cleanupStale:
          desktopLaunch == null && terminalLaunch == null && filesLaunch == null,
    ),
    TerminalPaletteController.instance.load(createTerminalPaletteStore()),
    TerminalKeywordHighlighter.instance.load(createKeywordHighlightStore()),
    TerminalScrollbackController.instance.load(createTerminalScrollbackStore()),
    SessionReconnectController.instance.load(createSessionReconnectStore()),
    SshKeepaliveController.instance.load(createSshKeepaliveStore()),
    PasteSafetyController.instance.load(createPasteSafetyStore()),
    TabDuplicateController.instance.load(createTabDuplicateStore()),
    HostSortController.instance.load(createHostSortStore()),
  ]);
  // Scrollback that no longer fits in memory spills to encrypted temporary
  // files. Remove what earlier processes left behind (undecryptable, their
  // keys only ever lived in memory); files of running processes, including
  // other terminal windows, are recognised by their lock and left alone.
  unawaited(cleanStaleScrollbackSpill());
  if (monitorLaunch != null) {
    // A monitor window only renders the parent's RDP/VNC session: never
    // initialize secure storage, profiles, Sodium, Firebase or a protocol
    // connection; credentials and Host records stay in the parent.
    final launch = monitorLaunch;
    runApp(
      AppThemeModeBuilder(
        builder: (context, themeMode) => AppLanguageHost(
          builder: (context, locale) => MaterialApp(
            onGenerateTitle: (context) => context.l10n.atermiusRemoteDesktop,
            debugShowCheckedModeBanner: false,
            scrollBehavior: const AppleScrollBehavior(),
            locale: locale,
            localizationsDelegates: AppLocalizationSetup.delegates,
            supportedLocales: AppLocalizationSetup.locales,
            theme: buildAppTheme(
              locale: locale,
              brightness: Brightness.light,
              accent: AppThemeController.instance.accent,
            ),
            darkTheme: buildAppTheme(
              locale: locale,
              accent: AppThemeController.instance.accent,
            ),
            themeMode: themeMode,
            // The wallpaper host is outermost: the window caption and tab
            // bar have no fill of their own, so the image runs behind them.
            builder: (context, child) => WallpaperWindowHost(
              child: WindowsWindowChrome(
                navigationEmbedded: () => true,
                child: DesktopKeyboardViewport(child: child!),
              ),
            ),
            home: DesktopWindowPage(launch: launch),
          ),
        ),
      ),
    );
    return;
  }
  insecure_web_storage.useInsecureHttpStorageWhenNeeded();
  // Main windows only: release builds look for newer releases, install them
  // in the background and offer the restart on Home.
  appUpdateHoldInstance();
  final appUpdate = AppUpdateController.instance ??= createAppUpdateController(
    doneNotice: () => (
      title: currentL10n.appUpdateDoneNoticeTitle,
      body: currentL10n.appUpdateDoneNoticeBody,
    ),
  );
  if (appUpdate != null) unawaited(appUpdate.start());
  if (movedTab != null) {
    // Be where the tab was dropped before the first frame shows the window.
    await movedTab.placed.timeout(
      const Duration(seconds: 3),
      onTimeout: () {},
    );
  }
  runApp(
    AtermiusStartup(
      initialize: () =>
          _initializeAtermius(filesLaunch: filesLaunch, movedTab: movedTab),
    ),
  );
  // The hidden window stays behind the tray icon or status item while
  // Background Service is on, and is shown in every other case. (The texts
  // of the icon need the display language, loaded above.)
  if (startHidden) {
    hiddenStartDecided = true;
    unawaited(
      backgroundHost?.startInBackground() ?? AppBackgroundHost.showMainWindow(),
    );
  }
}

/// MCP is one reason to keep the app running in the background: held while
/// its listener starts or runs (desktops: what the tray waits for after a
/// start in the background; Android holds its own lease of the agent).
void _keepAliveForMcp(AppBackgroundController background) {
  final mcp = McpService.instance;
  void sync() {
    if (mcp.running || mcp.starting) {
      background.acquire(BackgroundAgentReason.mcp);
    } else {
      background.release(BackgroundAgentReason.mcp);
    }
  }

  mcp.addListener(sync);
  sync();
}

Future<Widget> _initializeAtermius({
  FilesWindowLaunch? filesLaunch,
  MovedTab? movedTab,
}) async {
  final sodium = await SodiumSumoInit.init();
  final crypto = VaultCrypto(sodium);
  return AtermiusApp(
    localProfileCatalogInitializer: LocalProfileCatalog.open,
    icloudProfileCatalogInitializer: () => LocalProfileCatalog.open(
      databaseName: icloudProfileCatalogDatabaseName,
    ),
    crypto: crypto,
    enableProfileModeSelection: true,
    modeStore: createWorkspaceModeStore(),
    filesLaunch: filesLaunch,
    movedTab: movedTab,
    serverInitializer: () async {
      // Defer opening the shared server schema and restoring a server session
      // until the user explicitly selects account/sync mode.
      final database = await ClientDatabase.open();
      return AppController(
        sodium: sodium,
        database: database,
        secureStore: ClientSecureStore(),
        syncPreferenceStore: createSyncPreferenceStore(),
      );
    },
  );
}

typedef AtermiusInitializer = Future<Widget> Function();

/// Shows a retryable, privacy-safe recovery screen until local secure storage
/// and the encrypted database are ready.
class AtermiusStartup extends StatefulWidget {
  const AtermiusStartup({required this.initialize, super.key});

  final AtermiusInitializer initialize;

  @override
  State<AtermiusStartup> createState() => _AtermiusStartupState();
}

class _AtermiusStartupState extends State<AtermiusStartup> {
  Widget? _app;
  bool _starting = true;
  bool _attemptInFlight = false;
  bool _unsupportedStorage = false;

  @override
  void initState() {
    super.initState();
    unawaited(_initialize());
  }

  Future<void> _initialize() async {
    if (_attemptInFlight) return;
    _attemptInFlight = true;
    setState(() {
      _starting = true;
      _unsupportedStorage = false;
    });
    try {
      final app = await widget.initialize();
      if (!mounted) return;
      setState(() {
        _app = app;
        _starting = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _unsupportedStorage = error is UnsupportedWebStorageException;
        _starting = false;
      });
    } finally {
      _attemptInFlight = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = _app;
    if (app != null) return app;

    return AppThemeModeBuilder(
      builder: (context, themeMode) => AppLanguageHost(
        builder: (context, locale) => MaterialApp(
          title: 'Atermius',
          debugShowCheckedModeBanner: false,
          scrollBehavior: const AppleScrollBehavior(),
          locale: locale,
          localizationsDelegates: AppLocalizationSetup.delegates,
          supportedLocales: AppLocalizationSetup.locales,
          theme: buildAppTheme(
            locale: locale,
            brightness: Brightness.light,
            accent: AppThemeController.instance.accent,
          ),
          darkTheme: buildAppTheme(
            locale: locale,
            accent: AppThemeController.instance.accent,
          ),
          themeMode: themeMode,
          color: browserThemeColor(context, themeMode),
          builder: (context, child) => WindowsWindowChrome(child: child!),
          home: _StartupRecovery(
            starting: _starting,
            unsupportedStorage: _unsupportedStorage,
            onRetry: _initialize,
          ),
        ),
      ),
    );
  }
}

class _StartupRecovery extends StatelessWidget {
  const _StartupRecovery({
    required this.starting,
    required this.unsupportedStorage,
    required this.onRetry,
  });

  final bool starting;
  final bool unsupportedStorage;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final title = starting
        ? context.l10n.preparingSecureWorkspace
        : unsupportedStorage
        ? context.l10n.supportedBrowserStorageRequired
        : context.l10n.couldntInitializeTheSecureWorkspace;
    final description = starting
        ? context.l10n.checkingLocalEncryptedStorage
        : unsupportedStorage
        ? context.l10n.atermiusNeedsReliablePersistentBrowserStorage
        : context.l10n.theSecurityComponentsOrLocalStorage;

    if (isIosPhone(context)) {
      final c = IosColors.of(context);
      return Scaffold(
        backgroundColor: c.groupedBackground,
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 16),
              child: Semantics(
                container: true,
                liveRegion: !starting,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IosIconTile(
                      icon: starting
                          ? Icons.lock_clock_rounded
                          : IosIcons.lock,
                      color: starting ? c.tint : c.warning,
                      size: 64,
                      radius: 18,
                    ),
                    const SizedBox(height: 20),
                    Text(
                      title,
                      textAlign: TextAlign.center,
                      style: IosType.title2.copyWith(color: c.label),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      description,
                      textAlign: TextAlign.center,
                      style: IosType.subheadline.copyWith(
                        color: c.secondaryLabel,
                      ),
                    ),
                    const SizedBox(height: 24),
                    if (starting)
                      const CupertinoActivityIndicator(radius: 13)
                    else
                      CupertinoButton(
                        key: const ValueKey('startup_retry'),
                        color: c.tint,
                        borderRadius: BorderRadius.circular(
                          AppDensity.of(context).radiusMd,
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 24,
                          vertical: 12,
                        ),
                        onPressed: onRetry,
                        child: Text(
                          context.l10n.retry,
                          style: IosType.headline.copyWith(color: c.onTint),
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

    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: Semantics(
                container: true,
                liveRegion: !starting,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      starting ? Icons.lock_clock_outlined : Icons.lock_outline,
                      color: context.palette.orange,
                      size: 34,
                    ),
                    const SizedBox(height: 18),
                    Text(title, style: Theme.of(context).textTheme.titleLarge),
                    const SizedBox(height: 8),
                    Text(
                      description,
                      style: Theme.of(context).textTheme.bodyMedium
                          ?.copyWith(color: context.palette.muted),
                    ),
                    if (starting) ...[
                      const SizedBox(height: 20),
                      const Center(child: CircularProgressIndicator()),
                    ] else ...[
                      const SizedBox(height: 20),
                      FilledButton.icon(
                        key: const ValueKey('startup_retry'),
                        onPressed: onRetry,
                        icon: const Icon(Icons.refresh),
                        label: Text(context.l10n.retry),
                      ),
                    ],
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

class AtermiusApp extends StatefulWidget {
  const AtermiusApp({
    this.controller,
    this.serverInitializer,
    this.localProfileCatalog,
    this.localProfileService,
    this.localProfileCatalogInitializer,
    this.icloudProfileCatalog,
    this.icloudProfileService,
    this.icloudProfileCatalogInitializer,
    this.icloudSyncController,
    this.crypto,
    this.enableProfileModeSelection = false,
    this.modeStore,
    this.filesLaunch,
    this.movedTab,
    super.key,
  }) : assert(controller != null || serverInitializer != null),
       assert(
         !enableProfileModeSelection ||
             (localProfileCatalog == null) == (localProfileService == null),
       ),
       assert(localProfileCatalogInitializer == null || crypto != null);

  final AppController? controller;
  final Future<AppController> Function()? serverInitializer;
  final LocalProfileCatalog? localProfileCatalog;
  final LocalProfileService? localProfileService;
  final Future<LocalProfileCatalog> Function()? localProfileCatalogInitializer;
  final LocalProfileCatalog? icloudProfileCatalog;
  final LocalProfileService? icloudProfileService;
  final Future<LocalProfileCatalog> Function()? icloudProfileCatalogInitializer;
  final ICloudSyncController? icloudSyncController;
  final VaultCrypto? crypto;
  final bool enableProfileModeSelection;
  final WorkspaceModeStore? modeStore;
  final FilesWindowLaunch? filesLaunch;

  /// The tab of another window this window was started to show.
  final MovedTab? movedTab;

  @override
  State<AtermiusApp> createState() => _AtermiusAppState();
}

class _AtermiusAppState extends State<AtermiusApp> with WidgetsBindingObserver {
  // Resizing across the phone threshold moves the form into or out of the
  // outer settings frame. Keep its draft and any active verification step.
  final _authFlowKey = GlobalKey();
  AppController? _controller;
  LocalProfileCatalog? _localCatalog;
  LocalProfileService? _localService;
  LocalProfileCatalog? _icloudCatalog;
  LocalProfileService? _icloudService;
  ICloudSyncController? _icloudSync;
  bool _ownsICloudSync = false;
  bool _usingServer = false;
  bool _usingLocal = false;
  bool _usingICloud = false;
  bool _serverBusy = false;
  bool _localBusy = false;
  bool _icloudBusy = false;
  bool _localReloadRequired = false;
  bool _serverRestoreStarted = false;
  String? _serverError;
  String? _localError;
  String? _icloudError;
  bool _restoringMode = false;
  bool _switchingMode = false;
  bool _modeReadFailed = false;
  bool _splashReadyScheduled = false;
  VoidCallback? _unregisterWindowCloser;
  LocalVaultImport? _localImport;
  AppController? _localImportController;

  Future<void> _closeForNativeExit() async {
    // Locks and closes the LocalVault of a running import first.
    await _retireLocalImport();
    final controller = _controller;
    if (controller != null) await controller.closeWorkspace();
    await _localCatalog?.close();
    await _icloudCatalog?.close();
  }

  @override
  void initState() {
    super.initState();
    _unregisterWindowCloser = ApplicationWindows.instance.registerOwnerCloser(
      this,
      _closeForNativeExit,
    );
    _controller = widget.controller;
    _localCatalog = widget.localProfileCatalog;
    _localService = widget.localProfileService;
    _icloudCatalog = widget.icloudProfileCatalog;
    _icloudService = widget.icloudProfileService;
    _icloudSync = widget.icloudSyncController;
    WidgetsBinding.instance.addObserver(this);
    if (widget.filesLaunch != null ||
        widget.movedTab?.workspace != null ||
        (widget.enableProfileModeSelection && widget.modeStore != null)) {
      _restoringMode = true;
      unawaited(_restoreMode());
    } else if (!widget.enableProfileModeSelection) {
      if (_controller == null) {
        unawaited(_enterServerMode());
      } else {
        _usingServer = true;
        _restoreServerSession();
      }
    }
  }

  @override
  void dispose() {
    _unregisterWindowCloser?.call();
    WidgetsBinding.instance.removeObserver(this);
    final localImport = _localImport;
    _localImport = null;
    _localImportController = null;
    localImport?.dispose();
    final controller = _controller;
    if (controller != null) {
      WallpaperSyncCoordinator.unbind(controller);
      unawaited(controller.closeWorkspace().catchError((Object _) {}));
    }
    final catalog = _localCatalog;
    if (catalog != null) unawaited(catalog.close());
    final icloudCatalog = _icloudCatalog;
    if (icloudCatalog != null) unawaited(icloudCatalog.close());
    if (_ownsICloudSync) _icloudSync?.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _usingServer) {
      final controller = _controller;
      if (controller != null) unawaited(controller.onForegroundResumed());
    }
  }

  /// A workspace without an account has the device's own wallpaper. The files
  /// window follows the main one.
  void _showDeviceWallpaper() {
    if (widget.filesLaunch != null) return;
    unawaited(WallpaperController.instance.setOwner(WallpaperOwner.device));
  }

  void _restoreServerSession() {
    final controller = _controller;
    if (controller == null || _serverRestoreStarted) return;
    _serverRestoreStarted = true;
    unawaited(controller.restoreLastServer());
  }

  Future<void> _restoreMode() async {
    setState(() {
      _restoringMode = true;
      _modeReadFailed = false;
    });
    try {
      final launch = widget.filesLaunch;
      if (launch != null) {
        // A child navigation request must not change the regular startup mode
        // or use its untrusted server metadata to redirect stored credentials.
        if (launch.workspace == FilesWindowWorkspace.local) {
          await _enterLocalMode(remember: false);
        } else {
          await _enterServerMode(remember: false);
        }
        return;
      }
      if (serverHostedClient) {
        // The browser build belongs to its server: no local mode, whatever
        // an earlier version stored as the chosen mode.
        await _enterServerMode(remember: false);
        return;
      }
      // A window started for a moved tab opens the workspace the tab came
      // from, without changing which one this device starts with.
      final movedFrom = widget.movedTab?.workspace;
      if (movedFrom == movedTabLocalWorkspace) {
        await _enterLocalMode(remember: false);
        return;
      }
      if (movedFrom == movedTabCloudWorkspace) {
        await _enterServerMode(remember: false);
        return;
      }
      final mode = await widget.modeStore?.read();
      if (!mounted) return;
      if (mode == WorkspaceMode.icloud) {
        if (icloudWorkspaceAvailable) {
          await _enterICloudMode(remember: false);
        } else {
          await _enterLocalMode(remember: false);
        }
        return;
      }
      if (mode == WorkspaceMode.local || (mode == null && !kIsWeb)) {
        await _enterLocalMode(remember: mode == null);
      }
      if (mode == WorkspaceMode.server) await _enterServerMode(remember: false);
    } on Object {
      if (mounted) setState(() => _modeReadFailed = true);
    } finally {
      if (mounted) setState(() => _restoringMode = false);
    }
  }

  Future<void> _enterServerMode({bool remember = true}) async {
    if (_serverBusy || _localBusy || _icloudBusy) return;
    setState(() {
      _serverBusy = true;
      _serverError = null;
    });
    AppController? created;
    try {
      final controller =
          _controller ?? (created = await widget.serverInitializer!());
      if (remember) await widget.modeStore?.write(WorkspaceMode.server);
      if (!mounted) {
        created?.dispose();
        return;
      }
      setState(() {
        _controller = controller;
        _usingServer = true;
        _usingLocal = false;
        _usingICloud = false;
      });
      // Account wallpaper sync runs only in the main window, for the
      // controller this app created (never for injected ones): a files
      // window is another process sharing the same device wallpaper store.
      if (created != null && widget.filesLaunch == null) {
        WallpaperSyncCoordinator.bind(controller);
      }
      _restoreServerSession();
    } on UnsupportedWebStorageException {
      created?.dispose();
      if (mounted) {
        setState(
          () => _serverError =
              context.l10n.supportedBrowserStorageIsRequiredCheck,
        );
      }
    } on Object {
      if (created != null) await created.closeWorkspace();
      if (mounted) {
        setState(
          () => _serverError = context.l10n.couldntOpenTheCloudWorkspaceOr,
        );
      }
    } finally {
      if (mounted) setState(() => _serverBusy = false);
    }
  }

  WorkspaceMode get _activeWorkspaceMode => _usingICloud
      ? WorkspaceMode.icloud
      : (_usingLocal ? WorkspaceMode.local : WorkspaceMode.server);

  Future<void> _switchToMode(WorkspaceMode target) async {
    if (_switchingMode || serverHostedClient) return;
    if (target == _activeWorkspaceMode) return;
    setState(() => _switchingMode = true);
    try {
      switch (target) {
        case WorkspaceMode.local:
          await _enterLocalMode();
          break;
        case WorkspaceMode.icloud:
          await _enterICloudMode();
          break;
        case WorkspaceMode.server:
          await _enterServerMode();
          break;
      }
    } finally {
      if (mounted) setState(() => _switchingMode = false);
    }
    if (mounted && _activeWorkspaceMode != target) {
      throw StateError(context.l10n.workspaceSwitchCouldNotBeCompleted);
    }
  }

  Future<void> _switchWorkspace() => _switchToMode(
    _activeWorkspaceMode == WorkspaceMode.server
        ? WorkspaceMode.local
        : WorkspaceMode.server,
  );

  Future<bool> _ensureLocalProfileStorage() async {
    if (_localCatalog != null && _localService != null) return true;
    if (_localBusy) return false;
    final initialize = widget.localProfileCatalogInitializer;
    final crypto = widget.crypto;
    if (initialize == null || crypto == null) return false;
    setState(() {
      _localBusy = true;
      _localError = null;
      _localReloadRequired = false;
    });
    LocalProfileCatalog? catalog;
    try {
      catalog = await initialize();
      final service = LocalProfileService(catalog: catalog, crypto: crypto);
      if (!mounted) {
        await catalog.close();
        return false;
      }
      setState(() {
        _localCatalog = catalog;
        _localService = service;
        _localBusy = false;
      });
      return true;
    } on DatabaseRecoveryRequiredException {
      if (!mounted) return false;
      setState(() {
        _localBusy = false;
        _localReloadRequired = true;
        _localError = context.l10n.aLocalStorageWriteWasInterrupted;
      });
      return false;
    } on Object {
      if (catalog != null) {
        try {
          await catalog.close();
        } on Object {
          // Keep the user-facing failure generic and allow another attempt.
        }
      }
      if (!mounted) return false;
      setState(() {
        _localBusy = false;
        _localError = context.l10n.couldntOpenLocalProfileStorageAllow;
      });
      return false;
    }
  }

  Future<void> _enterLocalMode({bool remember = true}) async {
    if (!await _ensureLocalProfileStorage() || !mounted) return;
    try {
      if (remember) await widget.modeStore?.write(WorkspaceMode.local);
      if (!mounted) return;
      // The local workspace opens the same LocalVaults: a running import
      // stops (it stays resumable) and closes them first.
      await _retireLocalImport();
      if (!mounted) return;
      final retiring = _usingServer && widget.serverInitializer != null
          ? _controller
          : null;
      setState(() {
        _usingLocal = true;
        _usingICloud = false;
        _usingServer = false;
        _serverError = null;
        _localError = null;
        _icloudError = null;
        if (retiring != null) {
          _controller = null;
          _serverRestoreStarted = false;
        }
      });
      if (retiring != null) WallpaperSyncCoordinator.unbind(retiring);
      _showDeviceWallpaper();
      if (retiring != null) await retiring.closeWorkspace();
    } on Object {
      if (mounted) {
        setState(
          () => _localError = context.l10n.couldntSaveOrSwitchTheWorkspace,
        );
      }
    }
  }

  Future<bool> _ensureICloudProfileStorage() async {
    final crypto = widget.crypto;
    if (crypto == null) return false;
    if (_icloudSync == null) {
      _icloudSync = ICloudSyncController(
        vaultCrypto: crypto,
        onLoadLocalSnapshot: _loadLocalSnapshotForICloudImport,
      );
      _ownsICloudSync = true;
    }
    if (_icloudCatalog != null && _icloudService != null) return true;
    if (_icloudBusy) return false;
    final initialize =
        widget.icloudProfileCatalogInitializer ??
        (widget.localProfileCatalogInitializer == null
            ? null
            : () => LocalProfileCatalog.open(
                databaseName: icloudProfileCatalogDatabaseName,
              ));
    if (initialize == null) return false;
    setState(() {
      _icloudBusy = true;
      _icloudError = null;
    });
    LocalProfileCatalog? catalog;
    try {
      catalog = await initialize();
      final service = LocalProfileService(
        catalog: catalog,
        crypto: crypto,
        resumeStore: NativeLocalProfileResumeStore(
          keyPrefix: 'atermius.icloud-resume',
        ),
        deviceKeyStore: NativeLocalProfileResumeStore(
          keyPrefix: 'atermius.icloud-device-key',
        ),
      );
      if (!mounted) {
        await catalog.close();
        return false;
      }
      setState(() {
        _icloudCatalog = catalog;
        _icloudService = service;
        _icloudBusy = false;
      });
      return true;
    } on Object {
      if (catalog != null) {
        try {
          await catalog.close();
        } on Object {
          // Allow retry.
        }
      }
      if (!mounted) return false;
      setState(() {
        _icloudBusy = false;
        _icloudError = context.l10n.couldntOpenLocalProfileStorageAllow;
      });
      return false;
    }
  }

  Future<void> _enterICloudMode({bool remember = true}) async {
    if (!await _ensureICloudProfileStorage() || !mounted) return;
    try {
      if (remember) await widget.modeStore?.write(WorkspaceMode.icloud);
      if (!mounted) return;
      await _retireLocalImport();
      if (!mounted) return;
      final retiring = _usingServer && widget.serverInitializer != null
          ? _controller
          : null;
      setState(() {
        _usingICloud = true;
        _usingLocal = false;
        _usingServer = false;
        _serverError = null;
        _localError = null;
        _icloudError = null;
        if (retiring != null) {
          _controller = null;
          _serverRestoreStarted = false;
        }
      });
      if (retiring != null) WallpaperSyncCoordinator.unbind(retiring);
      _showDeviceWallpaper();
      if (retiring != null) await retiring.closeWorkspace();
    } on Object {
      if (mounted) {
        setState(
          () => _icloudError = context.l10n.couldntSaveOrSwitchTheWorkspace,
        );
      }
    }
  }

  Future<LocalVaultArchiveSnapshot?> _loadLocalSnapshotForICloudImport() async {
    final crypto = widget.crypto;
    if (crypto == null || !await _ensureLocalProfileStorage() || !mounted) {
      return null;
    }
    final catalog = _localCatalog;
    final service = _localService;
    if (catalog == null || service == null) return null;
    final profiles = await catalog.list();
    if (profiles.isEmpty) return null;
    for (final profile in profiles) {
      UnlockedLocalProfile? unlocked;
      LocalVaultDatabase? database;
      try {
        unlocked = await service.tryUnlockForMigration(profile.profileId);
        if (unlocked == null) continue;
        database = await LocalVaultDatabase.open(
          unlocked,
          mode: LocalVaultOpenMode.openExisting,
        );
        final repository = LocalHostRepository(
          database: database,
          profile: unlocked,
          crypto: crypto,
        );
        return await repository.exportPortableArchiveSnapshot();
      } on Object {
        continue;
      } finally {
        if (unlocked != null) {
          try {
            await unlocked.lock();
          } on Object {
            // Best-effort lock cleanup.
          }
        }
        if (database != null) {
          try {
            await database.close();
          } on Object {
            // Best-effort database close.
          }
        }
      }
    }
    return null;
  }

  /// The background LocalVault import of [controller]'s account workspace
  /// (Settings › Sync and conflicts). Only the main window imports: a files
  /// window is another process of the same app.
  LocalVaultImport? _localImportFor(AppController controller) {
    final crypto = widget.crypto;
    if (crypto == null || widget.filesLaunch != null) return null;
    final existing = _localImport;
    if (existing != null && identical(_localImportController, controller)) {
      return existing;
    }
    existing?.dispose();
    _localImportController = controller;
    return _localImport = LocalVaultImport(
      destination: AppControllerImportDestination(controller),
      crypto: crypto,
      openStorage: _openLocalImportStorage,
    );
  }

  Future<void> _retireLocalImport() async {
    final localImport = _localImport;
    _localImport = null;
    _localImportController = null;
    if (localImport != null) await localImport.close();
  }

  Future<LocalImportStorage?> _openLocalImportStorage() async {
    if (!mounted || !await _ensureLocalProfileStorage()) return null;
    final catalog = _localCatalog;
    final service = _localService;
    if (catalog == null || service == null) return null;
    return (catalog: catalog, service: service);
  }

  @override
  Widget build(BuildContext context) => AppThemeModeBuilder(
    builder: (context, themeMode) => AppLanguageHost(
      builder: (context, locale) => _buildApp(locale, themeMode),
    ),
  );

  Widget _buildApp(Locale locale, ThemeMode themeMode) => MaterialApp(
    title: 'Atermius',
    debugShowCheckedModeBanner: false,
    scrollBehavior: const AppleScrollBehavior(),
    locale: locale,
    localizationsDelegates: AppLocalizationSetup.delegates,
    supportedLocales: AppLocalizationSetup.locales,
    theme: buildAppTheme(
      locale: locale,
      brightness: Brightness.light,
      accent: AppThemeController.instance.accent,
    ),
    darkTheme: buildAppTheme(
      locale: locale,
      accent: AppThemeController.instance.accent,
    ),
    themeMode: themeMode,
    color: browserThemeColor(context, themeMode),
    // The wallpaper host is outermost: the window caption (sign-in, lock)
    // and the tab bar have no fill of their own, so the image runs behind
    // them up to the top edge of the window.
    builder: (context, child) => WallpaperWindowHost(
      child: WindowsWindowChrome(
        navigationState: _controller,
        windowBackground: (context) {
          final controller = _controller;
          if (!_usingServer ||
              _restoringMode ||
              _modeReadFailed ||
              controller == null ||
              controller.restoringStoredSession ||
              controller.stage == ClientStage.workspace) {
            return null;
          }
          return AuthFlow.background(context);
        },
        navigationEmbedded: () =>
            !_restoringMode &&
            !_modeReadFailed &&
            (_usingLocal ||
                _usingICloud ||
                (_usingServer &&
                    _controller?.stage == ClientStage.workspace &&
                    _controller?.restoringStoredSession == false &&
                    _controller?.workspaceLocked == false)),
        child: WorkspaceModeScope(
          mode: _activeWorkspaceMode,
          onSwitch: _switchWorkspace,
          onSelectMode: _switchToMode,
          busy: _switchingMode,
          child: WorkspaceWindowShortcuts(
            // The window's own surface, for pages without a workspace bar
            // (lock, sign-in, the workspace chooser); the shells report
            // their bar's surface from further in.
            child: DesktopKeyboardViewport(
              child: WallpaperTopSurface(child: child!),
            ),
          ),
        ),
      ),
    ),
    home: AppUpdateResultPrompt(
      controller: AppUpdateController.instance,
      child: _home(),
    ),
  );

  Widget _home() => _restoringMode || _modeReadFailed
        ? _StartupRecovery(
            starting: _restoringMode,
            unsupportedStorage: false,
            onRetry: _restoreMode,
          )
        : _usingLocal
        ? LocalProfileFlow(
            key: const ValueKey('workspace_flow_local'),
            catalog: _localCatalog!,
            service: _localService!,
            crypto: widget.crypto!,
            workspaceMode: WorkspaceMode.local,
            persistentMode: widget.modeStore != null,
            autoCreateOnFirstLaunch: !kIsWeb && widget.modeStore != null,
            filesLaunch: widget.filesLaunch,
            movedTab: widget.movedTab,
            onExit: () async {
              if (!mounted) return;
              if (widget.modeStore != null) {
                await _switchWorkspace();
              } else {
                setState(() => _usingLocal = false);
              }
            },
          )
        : _usingICloud
        ? LocalProfileFlow(
            key: const ValueKey('workspace_flow_icloud'),
            catalog: _icloudCatalog!,
            service: _icloudService!,
            crypto: widget.crypto!,
            workspaceMode: WorkspaceMode.icloud,
            icloudSync: _icloudSync,
            databaseFactory: (profile, {required mode}) =>
                LocalVaultDatabase.open(
                  profile,
                  mode: mode,
                  databaseNamePrefix: icloudVaultDatabaseNamePrefix,
                ),
            persistentMode: widget.modeStore != null,
            autoCreateOnFirstLaunch: !kIsWeb && widget.modeStore != null,
            filesLaunch: widget.filesLaunch,
            movedTab: widget.movedTab,
            onExit: () async {
              if (!mounted) return;
              if (widget.modeStore != null) {
                await _switchWorkspace();
              } else {
                setState(() => _usingICloud = false);
              }
            },
          )
        : _usingServer
        ? _serverWorkspace()
        : _ProfileModeChooser(
            serverAvailable:
                _controller != null || widget.serverInitializer != null,
            localAvailable:
                !serverHostedClient &&
                widget.crypto != null &&
                ((_localCatalog != null && _localService != null) ||
                    widget.localProfileCatalogInitializer != null),
            icloudAvailable:
                !serverHostedClient &&
                icloudWorkspaceAvailable &&
                widget.crypto != null &&
                ((_icloudCatalog != null && _icloudService != null) ||
                    widget.icloudProfileCatalogInitializer != null ||
                    widget.localProfileCatalogInitializer != null),
            localBusy: _localBusy,
            icloudBusy: _icloudBusy,
            localReloadRequired: _localReloadRequired,
            localError: _localError,
            icloudError: _icloudError,
            serverBusy: _serverBusy,
            serverError: _serverError,
            onServer: _enterServerMode,
            onLocal: _enterLocalMode,
            onICloud: _enterICloudMode,
            onReloadLocal: reloadApplication,
          );

  Widget _withModeSettings(BuildContext context, Widget child) {
    if (widget.modeStore == null) return child;
    if (isIosPhone(context)) {
      return IosEntryLayout(
        action: const _IosWorkspaceSettingsButton(),
        child: child,
      );
    }
    return Scaffold(
      backgroundColor: WindowChromeScope.hasBackgroundOf(context)
          ? Colors.transparent
          : null,
      body: SafeArea(
        child: Column(
          children: [
            Align(
              alignment: Alignment.centerRight,
              child: Builder(
                builder: (context) => WorkspaceOverflowMenu(
                  tooltip: context.l10n.workspaceMenu,
                  actions: [
                    WorkspaceAction(
                      'workspace_settings',
                      context.l10n.workspaceModeSettings,
                      Icons.settings_outlined,
                      () => showAppDialog<void>(
                        context: context,
                        builder: (context) => const Dialog(
                          child: SizedBox(
                            width: 440,
                            child: SingleChildScrollView(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  ScopedWorkspaceModeSettings(),
                                  Padding(
                                    padding: EdgeInsets.fromLTRB(20, 0, 20, 20),
                                    child: AppLanguageSettings(),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            // This Scaffold already paints the window's overlay over a
            // whole-window wallpaper; the page's own must not add a second.
            Expanded(child: WallpaperFramedPage(child: child)),
          ],
        ),
      ),
    );
  }

  /// Startup loading surface for the server workspace while the controller
  /// is missing or the stored session (and remembered Vault key) is still
  /// restoring. Normally it stays hidden behind the browser splash, but the
  /// fallback release paths can reveal it, so it reuses the splash language:
  /// the same thin bar, in the theme's accent, as the top preload strip in web/index.html —
  /// never a second, differently styled full-screen spinner.
  static Widget _serverStartupSurface(BuildContext context) {
    if (isIosPhone(context)) {
      return const IosGroupedBackground(
        child: Center(child: CupertinoActivityIndicator(radius: 13)),
      );
    }
    return const Scaffold(
      body: Center(
        child: SizedBox(
          width: 140,
          child: LinearProgressIndicator(
            minHeight: 2,
            backgroundColor: Color(0x22FFFFFF),
          ),
        ),
      ),
    );
  }

  Widget _serverWorkspace() {
    final controller = _controller;
    if (controller == null) {
      return const Builder(builder: _serverStartupSurface);
    }
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        if (controller.waitingForSessionRestore) {
          if (kIsWeb) reportSplashAuthResolution('anon');
          final checking = controller.restoringStoredSession;
          final cached = controller.cachedWorkspace;
          if (cached != null) {
            return CachedWorkspaceView(
              key: ObjectKey(cached),
              onRetry: checking ? null : controller.restoreLastServer,
              onLock: cached.lock,
              child: AppShell(controller: cached),
            );
          }
          return _withModeSettings(
            context,
            OfflineWorkspaceScreen(
              directory: controller.offlineHosts,
              onRetry: checking ? null : controller.restoreLastServer,
              onCancel: checking ? null : controller.cancelSessionRestoreRetry,
            ),
          );
        }
        if (controller.restoringStoredSession) {
          return _serverStartupSurface(context);
        }
        final bar = kIsWeb ? browserPageAddressBar() : null;
        final deviceLogin = bar != null && isDeviceLoginPath(bar.path);
        if (controller.stage != ClientStage.workspace ||
            controller.workspaceLocked) {
          bar?.showAuthPage();
        }
        if (kIsWeb) {
          // One-shot bridge for the entry-layer splash: the first resolved
          // page (login vs workspace vs locked) decides how it releases.
          reportSplashAuthResolution(
            controller.stage == ClientStage.workspace && !deviceLogin
                ? (controller.workspaceLocked ? 'locked' : 'workspace')
                : 'anon',
          );
        }
        if (controller.stage == ClientStage.workspace) {
          // This route approves a CLI sign-in through the verified account
          // session. Vault access and its local unlock are independent.
          if (deviceLogin && controller.session != null) {
            void returnToWorkspace() {
              bar.replace(pagePath(WorkspacePage.hosts));
              controller.showWorkspacePage(WorkspacePage.hosts);
            }
            return Scaffold(
              appBar: AppBar(
                title: Text(context.l10n.deviceCodeSignInTitle),
                leading: IconButton(
                  tooltip: context.l10n.workspace,
                  icon: const Icon(Icons.arrow_back_rounded),
                  onPressed: returnToWorkspace,
                ),
              ),
              body: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(20),
                    child: DeviceCodeLoginPanel(
                      key: ValueKey(controller.authScopeToken),
                      app: controller,
                      showSessions: false,
                      onReturn: returnToWorkspace,
                    ),
                  ),
                ),
              ),
            );
          }
          if (controller.workspaceLocked) {
            return _withModeSettings(
              context,
              LockedWorkspaceScreen(controller: controller),
            );
          }
          if (kIsWeb && !_splashReadyScheduled) {
            // The console hand-over: once this first AppShell frame has
            // painted, tell the splash it may fade (one-shot on the bridge
            // side; splash-loader.js also releases on a short grace).
            _splashReadyScheduled = true;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) reportSplashReady();
            });
          }
          final localImport = _localImportFor(controller);
          return LocalVaultImportNotices(
            import: localImport,
            child: AppShell(
              controller: controller,
              filesLaunch: widget.filesLaunch,
              movedTab: widget.movedTab,
              localImport: localImport,
            ),
          );
        }
        // The iPhone form has its own toolbar. Keep all actions in one safe area.
        final phone = isIosPhone(context);
        final form = AuthFlow(
          key: _authFlowKey,
          controller: controller,
          iosSettingsButton: phone && widget.modeStore != null
              ? const _IosWorkspaceSettingsButton()
              : null,
        );
        return phone ? form : _withModeSettings(context, form);
      },
    );
  }
}

class _ProfileModeChooser extends StatelessWidget {
  const _ProfileModeChooser({
    required this.serverAvailable,
    required this.localAvailable,
    required this.icloudAvailable,
    required this.serverBusy,
    required this.localBusy,
    required this.icloudBusy,
    required this.localReloadRequired,
    required this.serverError,
    required this.localError,
    required this.icloudError,
    required this.onServer,
    required this.onLocal,
    required this.onICloud,
    required this.onReloadLocal,
  });

  final bool serverAvailable;
  final bool localAvailable;
  final bool icloudAvailable;
  final bool serverBusy;
  final bool localBusy;
  final bool icloudBusy;
  final bool localReloadRequired;
  final String? serverError;
  final String? localError;
  final String? icloudError;
  final VoidCallback onServer;
  final VoidCallback onLocal;
  final VoidCallback onICloud;
  final VoidCallback onReloadLocal;

  @override
  Widget build(BuildContext context) =>
      isIosPhone(context) ? _buildIos(context) : _buildStandard(context);

  Widget _buildStandard(BuildContext context) => Scaffold(
    body: SafeArea(
      child: SingleChildScrollView(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 44,
                        height: 44,
                        decoration: ShapeDecoration(
                          color: context.palette.lime,
                          shape: appleSquircleBorder(
                            BorderRadius.circular(
                              AppDensity.of(context).radiusLg,
                            ),
                            platform: Theme.of(context).platform,
                          ),
                        ),
                        child: Icon(
                          Icons.terminal_rounded,
                          color: context.palette.onAccentText,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          'Atermius',
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                      ),
                      const AppLanguageMenuButton(),
                    ],
                  ),
                  const SizedBox(height: 28),
                  Text(
                    context.l10n.chooseAWorkspace,
                    style: Theme.of(context).textTheme.headlineMedium,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    context.l10n.serverProfilesSyncEncryptedDataAcross,
                    style: TextStyle(color: context.palette.muted, height: 1.5),
                  ),
                  const SizedBox(height: 24),
                  _WorkspaceModeCard(
                    icon: Icons.sync_rounded,
                    iconColor: context.palette.teal,
                    title: context.l10n.serverAccountAndSync,
                    description: context.l10n.useYourSelfHostedServerAccount,
                    buttonLabel: serverBusy
                        ? context.l10n.opening
                        : context.l10n.continueLabel,
                    buttonKey: const ValueKey('server_mode_start'),
                    primary: true,
                    enabled: serverAvailable && !serverBusy,
                    onPressed: onServer,
                  ),
                  if (icloudAvailable)
                    _WorkspaceModeCard(
                      icon: Icons.cloud_done_outlined,
                      iconColor: context.palette.teal,
                      title: context.l10n.icloudMode,
                      description: context.l10n.icloudWorkspaceDescription,
                      buttonLabel: icloudBusy
                          ? context.l10n.opening
                          : context.l10n.openInICloud,
                      buttonKey: const ValueKey('icloud_mode_start'),
                      primary: false,
                      enabled: !icloudBusy && !localBusy && !serverBusy,
                      onPressed: onICloud,
                    ),
                  _WorkspaceModeCard(
                    icon: Icons.lock_outline,
                    iconColor: context.palette.lime,
                    title: context.l10n.localOnlyProfile,
                    description: context.l10n.createOrUnlockAnEncryptedHost,
                    buttonLabel: localBusy
                        ? context.l10n.opening
                        : context.l10n.openLocally,
                    buttonKey: const ValueKey('local_mode_start'),
                    primary: false,
                    enabled:
                        localAvailable && !localBusy && !localReloadRequired,
                    onPressed: onLocal,
                  ),
                  if (!localAvailable) ...[
                    const SizedBox(height: 12),
                    Text(
                      context.l10n.localProfileStorageIsUnavailableServer,
                      style: TextStyle(
                        color: context.palette.muted,
                        fontSize: 12,
                      ),
                    ),
                  ],
                  if (localError != null) ...[
                    const SizedBox(height: 12),
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        localError!,
                        key: const ValueKey('local_catalog_open_error'),
                        style: TextStyle(color: context.palette.orange),
                      ),
                    ),
                  ],
                  if (localReloadRequired) ...[
                    const SizedBox(height: 8),
                    OutlinedButton(
                      key: const ValueKey('local_catalog_reload'),
                      onPressed: onReloadLocal,
                      child: Text(context.l10n.reloadPage),
                    ),
                  ],
                  if (icloudError != null) ...[
                    const SizedBox(height: 12),
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        icloudError!,
                        key: const ValueKey('icloud_catalog_open_error'),
                        style: TextStyle(color: context.palette.orange),
                      ),
                    ),
                  ],
                  if (serverError != null) ...[
                    const SizedBox(height: 12),
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        serverError!,
                        style: TextStyle(color: context.palette.orange),
                      ),
                    ),
                  ],
                  if (serverBusy || localBusy || icloudBusy) ...[
                    const SizedBox(height: 16),
                    const LinearProgressIndicator(),
                  ],
                  const SizedBox(height: 16),
                  const BrowserStorageStatusCard(),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class _WorkspaceModeCard extends StatelessWidget {
  const _WorkspaceModeCard({
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.description,
    required this.buttonLabel,
    required this.buttonKey,
    required this.primary,
    required this.enabled,
    required this.onPressed,
  });

  final IconData icon;
  final Color iconColor;
  final String title;
  final String description;
  final String buttonLabel;
  final Key buttonKey;
  final bool primary;
  final bool enabled;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final compact = bounds.maxWidth < 520;
      final detail = Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: iconColor),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title),
                const SizedBox(height: 5),
                Text(
                  description,
                  style: TextStyle(
                    color: context.palette.muted,
                    fontSize: 12,
                    height: 1.4,
                  ),
                ),
              ],
            ),
          ),
        ],
      );
      final action = primary
          ? FilledButton(
              key: buttonKey,
              onPressed: enabled ? onPressed : null,
              child: Text(buttonLabel),
            )
          : OutlinedButton(
              key: buttonKey,
              onPressed: enabled ? onPressed : null,
              child: Text(buttonLabel),
            );
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: compact
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    detail,
                    const SizedBox(height: 14),
                    Align(alignment: Alignment.centerRight, child: action),
                  ],
                )
              : Row(
                  children: [
                    Expanded(child: detail),
                    const SizedBox(width: 16),
                    action,
                  ],
                ),
        ),
      );
    },
  );
}
