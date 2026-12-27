import 'dart:async';

import '../../app_controller.dart';
import '../../desktop/window/desktop_tab_windows.dart';
import '../../domain/window_placement.dart';
import '../../l10n/l10n.dart';
import '../../platform/application_windows.dart';
import '../../platform/window_tab_transfer.dart';
import '../../terminal/live_terminal_window.dart';

/// Account workspace: move a desktop tab into its own window (terminal-style
/// lifecycle: closing the window closes the tab, losing it restores the tab).
Future<bool> detachCloudDesktop(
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
Future<int> openCloudDesktopMonitors(AppController app, String id) async {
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
