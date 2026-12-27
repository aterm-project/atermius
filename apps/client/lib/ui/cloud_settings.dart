import 'dart:async';

import 'package:flutter/material.dart';

import '../app_controller.dart';
import '../app_update/app_update_controller.dart';
import '../cloud/cloud_access_service.dart' show CloudAccessService;
import '../desktop/desktop_keyboard_mode.dart';
import '../desktop/rdp_acceleration.dart';
import '../import/termius_local_app_import.dart';
import '../l10n/l10n.dart';
import '../platform/server_hosted.dart';
import '../web/page_address.dart';
import '../web_update/web_app_update_monitor.dart';
import 'account_security.dart';
import 'account_settings.dart';
import 'app_animations.dart';
import 'app_density.dart';
import 'app_language_settings.dart';
import 'app_theme.dart';
import 'app_theme_mode.dart';
import 'app_update_widgets.dart';
import 'atermius_icons.dart';
import 'cloud_access/organizations_page.dart' show CloudAccessAccountCard;
import 'cloud_access/team_vaults.dart';
import 'cloud_ssh.dart';
import 'cloud_termius_transfer.dart';
import 'device_code_login_panel.dart';
import 'ios_native/ios_mode.dart';
import 'known_host_trust.dart';
import 'mcp_settings_panel.dart';
import 'mcp_ui_protected.dart';
import 'rdp_acceleration_setting.dart';
import 'remote_access_settings.dart';
import 'session_reconnect_setting.dart';
import 'settings_controls.dart';
import 'settings_scaffold.dart';
import 'ssh_keepalive_setting.dart';
import 'tab_duplicate_setting.dart';
import 'terminal_keyword_highlight_settings.dart';
import 'terminal_palette_picker.dart';
import 'terminal_preferences.dart';
import 'terminal_scrollback_setting.dart';
import 'termius_transfer_dialog.dart';
import 'vault_archive.dart';
import 'vault_lifecycle.dart';
import 'vault_members.dart';
import 'vault_preferences.dart';
import 'wallpaper_settings.dart';
import 'workspace_details.dart';
import 'workspace_mode_settings.dart';
import 'workspace_widgets.dart';

/// The way to the organizations page above the Vault list.
class _WithOrganizations extends StatelessWidget {
  const _WithOrganizations({required this.service, required this.child});

  final CloudAccessService<AppController> service;
  final Widget child;

  @override
  Widget build(BuildContext context) => !service.organizationsAvailable
      ? child
      : SettingsCards(
          children: [
            CloudAccessAccountCard(service: service),
            child,
          ],
        );
}

class _WebAppUpdateSettingsCard extends StatelessWidget {
  const _WebAppUpdateSettingsCard({required this.monitor});

  final WebAppUpdateMonitor monitor;

  String get _status => switch ((
    monitor.checking,
    monitor.hasUpdate,
    monitor.lastCheckSucceeded,
  )) {
    _ when monitor.downloadingUpdate => currentL10n.webUpdateDownloading,
    (true, _, _) => currentL10n.checkingThisSelfHostedInstanceFor,
    (false, true, _) => currentL10n.aNewerWebBuildIsAvailable,
    (false, false, true) => currentL10n.thisWebBuildIsCurrent,
    _ => currentL10n.theUpdateCheckCouldNotConfirm,
  };

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Card(
      child: Padding(
        padding: const EdgeInsets.all(17),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.l10n.webApplicationUpdates,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 7),
            Text(
              _status,
              key: const ValueKey('web_app_update_status'),
              style: TextStyle(
                color: context.palette.muted,
                height: 1.4,
                fontSize: 12,
              ),
            ),
            const SizedBox(height: 9),
            OutlinedButton.icon(
              key: const ValueKey('web_app_update_check'),
              onPressed: monitor.checking ? null : monitor.checkNow,
              icon: monitor.checking
                  ? const SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh_rounded),
              label: Text(context.l10n.checkForUpdates),
            ),
          ],
        ),
      ),
    ),
  );
}

class _MobilePushSettingsCard extends StatelessWidget {
  const _MobilePushSettingsCard({required this.app});

  final AppController app;

  @override
  Widget build(BuildContext context) {
    final configured = app.mobilePushConfigured;
    return Card(
      child: Padding(
        padding: EdgeInsets.all(AppDensity.of(context).space6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            appSwitchListTile(
              context,
              key: const ValueKey('mobile_push_enabled'),
              contentPadding: EdgeInsets.zero,
              value: app.mobilePushEnabled,
              onChanged:
                  app.mobilePushBusy ||
                      (app.mobilePushEnabled == false && !configured)
                  ? null
                  : (enabled) async {
                      try {
                        await app.setMobilePushEnabled(enabled);
                      } catch (error) {
                        if (context.mounted) {
                          showWorkspaceNotice(
                            context,
                            app.friendlyError(error),
                            error: true,
                          );
                        }
                      }
                    },
              title: Text(context.l10n.backgroundSyncNotifications),
              subtitle: app.mobilePushBusy
                  ? Text(context.l10n.updatingThisDevice)
                  : null,
            ),
            if (!configured)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  context.l10n.thisMobileAppBuildHasNo,
                  style: TextStyle(color: context.palette.orange, fontSize: 12),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class CloudSettingsPage extends StatelessWidget {
  const CloudSettingsPage({
    super.key,
    required this.app,
    this.sectionToOpen,
    this.iosSections = const [],
    this.syncSection,
    required this.openSessions,
    this.webAppUpdateMonitor,
    this.onArchiveExportStarting,
    this.onArchiveExport,
  });
  final AppController app;
  final String? sectionToOpen;
  final List<SettingsSection> iosSections;
  final Widget? syncSection;
  final int Function() openSessions;
  final WebAppUpdateMonitor? webAppUpdateMonitor;
  final Future<void> Function()? onArchiveExportStarting;
  final VoidCallback? onArchiveExport;

  @override
  Widget build(BuildContext context) {
    final cloudAccess = CloudAccessService(app);
    // Personal, device and Vault settings only. Instance administration lives
    // in its own page: see admin_sections.dart.
    return SettingsScaffold(
      key: const ValueKey('cloud_settings'),
      sectionToOpen: sectionToOpen,
      sections: [
        ...iosSections,
        SettingsSection(
          id: 'workspace',
          title: context.l10n.workspace,
          icon: Icons.dashboard_outlined,
          builder: (sectionContext) => SettingsCards(
            children: [
              const SettingsCard(child: AppLanguageSettings()),
              // Hidden where there is only one mode, gap and all.
              if (!serverHostedClient &&
                  WorkspaceModeScope.of(sectionContext) != null)
                const ScopedWorkspaceModeSettings(),
              // An iPhone has no tab strip to duplicate a tab in.
              if (!isIosPhone(sectionContext))
                const SettingsCard(child: TabDuplicateSetting()),
              if (RdpAcceleration.supported)
                const SettingsCard(child: RdpAccelerationSetting()),
              if (app.cloudSshAvailable && !serverHostedClient)
                SettingsCard(
                  child: CloudSshConnectionSetting(
                    key: ValueKey((app.api?.baseUrl, app.session?.accountId)),
                    app: app,
                  ),
                ),
              if (app.activeVault != null)
                VaultSyncedPreferencesPanel(app: app),
              Card(
                child: ListTile(
                  title: Text(context.l10n.legacySharedCredentials),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => app.showWorkspacePage(WorkspacePage.credentials),
                ),
              ),
            ],
          ),
        ),
        SettingsSection(
          id: accountSettingsSectionId,
          title: context.l10n.accountSettingsTitle,
          icon: Icons.account_circle_outlined,
          builder: (_) => AccountSettingsPanel(
            app: app,
            cloudAccessControls:
                cloudAccess.organizationsAvailable || cloudAccess.linksAvailable
                ? CloudAccessAccountCard(service: cloudAccess)
                : null,
          ),
        ),
        if (syncSection case final sync?)
          SettingsSection(
            id: 'sync',
            title: context.l10n.syncSettingsTitle,
            icon: Icons.sync_rounded,
            builder: (_) => sync,
          ),
        SettingsSection(
          id: 'mcp',
          title: 'AI / MCP',
          icon: Icons.hub_outlined,
          // Never reachable through MCP itself (ui_* tools): an AI client
          // must not be able to change its own authorization.
          builder: (_) => const McpUiProtected(child: McpSettingsPanel()),
        ),
        SettingsSection(
          id: remoteAccessSettingsSectionId,
          title: context.l10n.remoteAccessSettingsTitle,
          icon: Icons.settings_remote_outlined,
          iosValue: (context) =>
              remoteAccessSettingsSummary(context.l10n, app.remoteAccess),
          // Never reachable through MCP (I29): the PIN, the allow list and
          // Remote Access itself decide who may use this device.
          builder: (_) =>
              McpUiProtected(child: RemoteAccessSettingsPanel(app: app)),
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
          builder: (_) => SettingsCards(
            children: [
              if (app.activeVault != null) ...[
                SettingsCard(
                  child: TerminalFontSizePreferenceSection(app: app),
                ),
                SettingsCard(child: TerminalThemePreferenceSection(app: app)),
              ],
              SettingsCard(
                child: TerminalPaletteGallery(synced: app.terminalTheme),
              ),
              const SettingsCard(child: TerminalScrollbackSetting()),
              SettingsCard(
                semanticContainer: false,
                child: TerminalKeywordHighlightSettings(
                  synced: app.terminalTheme,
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
            builder: (_) =>
                const SettingsCard(child: DesktopKeyboardSettings()),
          ),
        // Not on an iPhone; an iPad keeps them for its hardware keyboard.
        if (app.activeVault != null && !isIosPhone(context))
          SettingsSection(
            id: settingsShortcutsSectionId,
            title: context.l10n.settingsThemeShortcutsTitle,
            icon: Icons.keyboard_outlined,
            builder: (_) => SettingsCards(
              children: [
                SettingsCard(
                  child: TerminalShortcutsPreferenceSection(app: app),
                ),
              ],
            ),
          ),
        SettingsSection(
          id: accountSecuritySectionId,
          title: context.l10n.accountSecurity,
          icon: Icons.shield_outlined,
          builder: (_) => AccountSecuritySection(app: app),
        ),
        SettingsSection(
          id: deviceLoginSettingsSectionId,
          title: context.l10n.deviceCodeSignInTitle,
          icon: Icons.phonelink_lock_outlined,
          builder: (_) => SettingsCards(
            children: [
              DeviceCodeLoginPanel(
                key: ValueKey((app.api?.baseUrl, app.session?.accountId)),
                app: app,
              ),
            ],
          ),
        ),
        SettingsSection(
          id: 'vaults',
          title: context.l10n.vaultsAndMembers,
          icon: Icons.folder_shared_outlined,
          builder: (_) => _WithOrganizations(
            service: cloudAccess,
            child: SettingsCards(
              children: [
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(17),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          context.l10n.vaults,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 12),
                        for (final pending in app.pendingVaultAccess)
                          PendingVaultRow(pending),
                        ...app.vaults.map(
                          (vault) => VaultLifecycleTile(
                            vault: vault,
                            displayName: teamVaultDisplayName(app, vault.id),
                            isCurrent: vault.id == app.currentVaultId,
                            busy: app.vaultLifecycleBusy,
                            onOpen: vault.id == app.currentVaultId
                                ? null
                                : () => app.selectHomeVault(vault.id),
                            onDelete:
                                vault.role == 'owner' &&
                                    vault.status == 'active'
                                ? () => deleteVault(context, app, vault)
                                : null,
                            onCancel:
                                vault.role == 'owner' &&
                                    vault.status == 'deleting' &&
                                    vault.canCancel
                                ? () => cancelVaultDeletion(context, app, vault)
                                : null,
                          ),
                        ),
                        const SizedBox(height: 8),
                        SettingsActions(
                          children: [
                            OutlinedButton.icon(
                              onPressed: app.vaultLifecycleBusy
                                  ? null
                                  : () => refreshVaultStates(context, app),
                              icon: const Icon(Icons.refresh_rounded),
                              label: Text(context.l10n.refreshVaultStates),
                            ),
                            OutlinedButton.icon(
                              onPressed: () => createVault(context, app),
                              icon: const Icon(
                                Icons.create_new_folder_outlined,
                              ),
                              label: Text(
                                app.activeVault == null
                                    ? context.l10n.createEncryptedVault
                                    : context.l10n.createAnotherVault,
                              ),
                            ),
                            if (app.activeVault?.role == 'owner' ||
                                app.isActingVaultManager(app.activeVault))
                              OutlinedButton.icon(
                                onPressed: app.activeVault?.canWrite == true
                                    ? () => inviteVaultMember(context, app)
                                    : null,
                                icon: const Icon(Icons.group_add_outlined),
                                label: Text(context.l10n.inviteMember),
                              ),
                            OutlinedButton.icon(
                              onPressed: () =>
                                  acceptVaultInvitation(context, app),
                              icon: const Icon(Icons.mark_email_read_outlined),
                              label: Text(context.l10n.acceptInvitation),
                            ),
                          ],
                        ),
                        if (app.activeVault != null)
                          SettingsLink(
                            onTap: app.vaultMembershipBusy
                                ? null
                                : () => manageVaultMembers(context, app),
                            icon: Icons.manage_accounts_outlined,
                            label: app.canManageVaultMembers(app.activeVault)
                                ? context.l10n.manageVaultMembers
                                : context.l10n.viewVaultMembers,
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (app.activeVault != null)
          SettingsSection(
            id: 'data',
            title: context.l10n.dataAndMigration,
            icon: Icons.import_export,
            builder: (sectionContext) => SettingsCards(
              children: [
                TermiusTransferSettingsCard(
                  showOneClickImport: hasLocalTermiusInstallation(),
                  onOneClickImport: app.activeVault?.canWrite == true
                      ? () => runCloudOneClickTermiusImport(sectionContext, app)
                      : null,
                  onFileTransfer: () => openCloudTermiusTransfer(
                    sectionContext,
                    app,
                    allowLocalAppImport: true,
                  ),
                ),
                VaultArchivePanel(
                  app: app,
                  onExportStarting: onArchiveExportStarting,
                  onExported: onArchiveExport,
                ),
              ],
            ),
          ),
        if (app.activeVault != null)
          SettingsSection(
            id: 'trust',
            title: context.l10n.sshHostTrust,
            icon: Icons.verified_user_outlined,
            builder: (_) =>
                SettingsCards(children: [KnownHostTrustPanel(app: app)]),
          ),
        if (webAppUpdateMonitor != null || AppUpdateController.instance != null)
          SettingsSection(
            id: 'updates',
            title: context.l10n.appUpdateSettingsTitle,
            icon: Icons.system_update_alt_rounded,
            builder: (_) => SettingsCards(
              children: [
                if (webAppUpdateMonitor != null)
                  _WebAppUpdateSettingsCard(monitor: webAppUpdateMonitor!),
                if (AppUpdateController.instance case final appUpdate?)
                  AppUpdateSettingsCard(
                    controller: appUpdate,
                    openSessions: openSessions,
                  ),
              ],
            ),
          ),
        if (app.mobilePushSupported)
          SettingsSection(
            id: 'notifications',
            title: context.l10n.notificationsSettingsTitle,
            icon: Icons.notifications_outlined,
            builder: (_) =>
                SettingsCards(children: [_MobilePushSettingsCard(app: app)]),
          ),
        SettingsSection(
          id: 'about',
          title: context.l10n.accountAndDeviceInformation,
          icon: Icons.info_outline,
          builder: (_) => SettingsCards(
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(17),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        context.l10n.accountDevice,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 9),
                      DetailLine(
                        label: context.l10n.accountId,
                        value: app.account?.accountId ?? '—',
                      ),
                      DetailLine(
                        label: context.l10n.deviceId,
                        value: app.identity?.deviceId ?? '—',
                      ),
                      DetailLine(
                        label: context.l10n.apiEndpoint,
                        value: app.serverUrl ?? '—',
                      ),
                      DetailLine(
                        label: context.l10n.instanceId,
                        value: app.instance?.instanceId ?? '—',
                      ),
                      const SizedBox(height: 7),
                      Text(
                        context.l10n.instanceSigningKeyFingerprintSha256,
                        style: TextStyle(
                          color: context.palette.muted,
                          fontSize: 11,
                        ),
                      ),
                      PublicFingerprint(
                        app: app,
                        encodedKey: app.instance?.signingPublicKey,
                        color: context.palette.lime,
                      ),
                      const SizedBox(height: 10),
                      DetailLine(
                        label: context.l10n.protocol,
                        value: 'v${app.instance?.protocolVersion ?? 1}',
                      ),
                      const SizedBox(height: 7),
                      OutlinedButton.icon(
                        onPressed: () => exportVaultShareRequest(context, app),
                        icon: const Icon(Icons.ios_share_outlined),
                        label: Text(context.l10n.copySignedShareRequest),
                      ),
                    ],
                  ),
                ),
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: () => app.logout(),
                  icon: const Icon(Icons.logout),
                  label: Text(context.l10n.signOut),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
