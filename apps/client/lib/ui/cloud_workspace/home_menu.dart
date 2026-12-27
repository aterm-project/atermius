import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_controller.dart';
import '../../console/local_console.dart';
import '../../domain/models.dart';
import '../../import/termius_keychain_bridge.dart';
import '../../import/termius_local_app_import.dart';
import '../../import/termius_transfer_target.dart';
import '../../l10n/l10n.dart';
import '../../platform/file_window_tracking.dart';
import '../../telnet/telnet_ui.dart';
import '../ansible_inventory_import_dialog.dart';
import '../app_motion.dart';
import '../cloud_termius_transfer.dart';
import '../home_sidebar.dart' show HomeSidebarAction;
import '../local_shell_menu.dart';
import '../new_window.dart';
import '../openssh_config_import_dialog.dart';
import '../termius_transfer_dialog.dart';
import '../vault_record_editors.dart';
import '../workspace_controls.dart';
import '../workspace_widgets.dart';
import 'group_editor.dart';
import 'navigation.dart';
import 'recycle_bin_dialog.dart';

/// Build actions with the tab bar's context so dialogs follow the active
/// frame. Sidebar commands use their own Home context below.
List<WorkspaceAction> cloudHomeMenuActions(
  BuildContext context,
  AppController app, {
  required ValueChanged<WorkspacePage> onNavigate,
  required void Function({bool consoleOnly}) onShowRemoteDevices,
  required Future<void> Function(LocalShellLaunch) onLaunchLocalShell,
  required Future<void> Function() onSaveWindowCombination,
  required bool openingCombination,
  required bool forwarding,
}) => [
  WorkspaceAction.submenu(
    'workspace_menu_new',
    context.l10n.workspaceMenuNew,
    Icons.add_rounded,
    [
      for (final protocol in HostProtocol.values)
        WorkspaceAction(
          'cloud_new_${protocol.name}',
          context.l10n.workspaceMenuNewHost(protocol.label),
          hostProtocolIcon(protocol),
          () => showCloudHostEditor(context, app, initialProtocol: protocol),
          enabled: app.activeVault?.canWrite == true,
        ),
      if (app.remoteAccess.requesterAvailable)
        WorkspaceAction(
          'remote_console_on_device',
          context.l10n.connectionSourceConsoleOnDevice,
          Icons.devices_outlined,
          () => onShowRemoteDevices(consoleOnly: true),
        ),
      const WorkspaceAction.divider(),
      WorkspaceAction(
        'cloud_add_group',
        context.l10n.workspaceMenuGroup,
        Icons.create_new_folder_outlined,
        () => showAppDialog<void>(
          context: context,
          builder: (_) => ServerGroupEditorDialog(app: app),
        ),
        enabled: app.activeVault?.canWrite == true,
      ),
    ],
  ),
  localShellWorkspaceMenu(
    context,
    idPrefix: 'cloud',
    onLaunch: onLaunchLocalShell,
  ),
  if (supportsNewWindow)
    WorkspaceAction(
      'cloud_new_window',
      context.l10n.newWindow,
      Icons.open_in_new,
      openNewWindow,
    ),
  const WorkspaceAction.divider(),
  cloudGoToMenu(app, onNavigate, forwarding: forwarding),
  if (app.remoteAccess.requesterAvailable)
    WorkspaceAction(
      'remote_devices_open',
      context.l10n.remoteDevicesTitle,
      Icons.devices_outlined,
      onShowRemoteDevices,
    ),
  WorkspaceAction(
    'cloud_save_window_combination',
    context.l10n.saveWindowSet,
    Icons.dashboard_customize_outlined,
    onSaveWindowCombination,
    enabled:
        app.activeVault?.canWrite == true &&
        (app.terminalTabs.any((t) => !t.closed) ||
            TrackedFilesWindows.instance.hasWindows(app)) &&
        !openingCombination,
  ),
  WorkspaceAction(
    'recycle_bin_open',
    context.l10n.recycleBin,
    Icons.delete_outline,
    () => showAppDialog<void>(
      context: context,
      builder: (_) => RecycleBinDialog(app: app),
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
          () => runCloudOneClickTermiusImport(context, app),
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
            certificates: const KeychainTermiusCertificateBridge(),
          );
          if (!context.mounted || outcome == null) {
            return;
          }
          showWorkspaceNotice(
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
  ...cloudAccountActions(app, onNavigate, forwarding: forwarding),
];

Future<void> _importOpenSshConfig(
  BuildContext context,
  AppController app,
) async {
  final imported = await showOpenSshConfigImportDialog(context, app: app);
  if (imported != null && context.mounted) {
    showWorkspaceNotice(
      context,
      currentL10n.importedImportedHostSRecordsAre(imported),
    );
  }
}

Future<void> _importAnsibleInventory(
  BuildContext context,
  AppController app,
) async {
  final applied = await showAnsibleInventoryImportDialog(context, app: app);
  if (applied != null && context.mounted) {
    showWorkspaceNotice(
      context,
      currentL10n.appliedAppliedInventoryChangeSHost(applied),
    );
  }
}

/// Import and export commands in the Home sidebar.
List<HomeSidebarAction> cloudImportExportActions(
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
    HomeSidebarAction(
      id: 'cloud_termius_transfer',
      label: context.l10n.r7ImportMenuAction,
      icon: Icons.swap_horiz_outlined,
      enabled: app.activeVault != null,
      onSelected: () => openCloudTermiusTransfer(context, app),
    ),
  ];
}
