part of '../../main.dart';

class _IosWorkspaceSettingsButton extends StatelessWidget {
  const _IosWorkspaceSettingsButton();

  @override
  Widget build(BuildContext context) => IosBarButton(
    key: const ValueKey('workspace_settings'),
    icon: IosIcons.settings,
    semanticLabel: context.l10n.workspaceModeSettings,
    onPressed: () {
      FocusScope.of(context).unfocus();
      showIosFormSheet<void>(
        context,
        builder: (context) => IosSheetScaffold(
          title: context.l10n.workspaceModeSettings,
          cancelLabel: context.l10n.close,
          children: const [
            SafeArea(
              top: false,
              bottom: false,
              minimum: EdgeInsets.symmetric(
                horizontal: IosMetrics.sectionMargin,
              ),
              child: SettingsCards(
                children: [
                  ScopedWorkspaceModeSettings(),
                  SettingsCard(child: AppLanguageSettings()),
                ],
              ),
            ),
          ],
        ),
      );
    },
  );
}

extension _IosProfileModeChooser on _ProfileModeChooser {
  Widget _buildIos(BuildContext context) {
    final c = IosColors.of(context);
    final l10n = context.l10n;
    final busy = localBusy || serverBusy || icloudBusy;

    Widget option({
      required Key key,
      required IconData icon,
      required Color color,
      required String title,
      required String description,
      required String hint,
      required bool opening,
      required VoidCallback onTap,
      bool available = true,
      String? error,
      Key? errorKey,
    }) {
      final enabled = available && !busy;
      final row = Semantics(
        button: true,
        enabled: enabled,
        hint: opening ? l10n.opening : (enabled ? hint : null),
        liveRegion: opening,
        child: IosListRow(
          key: key,
          enabled: enabled || opening,
          leading: IosIconTile(
            icon: icon,
            color: color,
            size: IosMetrics.hostIconTile,
          ),
          // Workspace descriptions must wrap in full even with Dynamic Type.
          title: DefaultTextStyle(
            style: IosType.headline.copyWith(color: c.label),
            child: Text(title),
          ),
          subtitle: DefaultTextStyle(
            style: IosType.subheadline.copyWith(color: c.secondaryLabel),
            child: Text(description),
          ),
          accessory: enabled ? IosRowAccessory.chevron : IosRowAccessory.none,
          trailing: opening ? const CupertinoActivityIndicator() : null,
          onTap: enabled
              ? () {
                  AppleHaptics.selection(context);
                  onTap();
                }
              : null,
        ),
      );
      if (error == null) return row;
      // A recovery message stays readable when opening the mode is disabled.
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          row,
          Padding(
            padding: const EdgeInsets.fromLTRB(
              IosMetrics.rowPaddingH,
              0,
              IosMetrics.rowPaddingH,
              12,
            ),
            child: Semantics(
              liveRegion: true,
              child: Text(
                error,
                key: errorKey,
                style: IosType.footnote.copyWith(color: c.destructive),
              ),
            ),
          ),
        ],
      );
    }

    return IosEntryLayout(
      action: const IosGlassSurface(
        shadow: false,
        child: AppLanguageMenuButton(),
      ),
      child: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: SingleChildScrollView(
              physics: const BouncingScrollPhysics(
                parent: AlwaysScrollableScrollPhysics(),
              ),
              padding: const EdgeInsets.only(top: 12),
              child: Column(
                children: [
                  IosEntryHeader(
                    icon: IosIcons.terminal,
                    title: l10n.chooseAWorkspace,
                    subtitle: 'Atermius',
                  ),
                  IosListSection(
                    separatorIndent: IosListSection.indentForIcon(
                      IosMetrics.hostIconTile,
                    ),
                    children: [
                      option(
                        key: const ValueKey('server_mode_start'),
                        icon: Icons.sync_rounded,
                        color: c.indigo,
                        title: l10n.serverAccountAndSync,
                        description: l10n.useYourSelfHostedServerAccount,
                        hint: l10n.continueLabel,
                        available: serverAvailable,
                        opening: serverBusy,
                        onTap: onServer,
                        error: serverError,
                      ),
                      if (icloudAvailable)
                        option(
                          key: const ValueKey('icloud_mode_start'),
                          icon: Icons.cloud_done_rounded,
                          color: c.teal,
                          title: l10n.icloudMode,
                          description: l10n.icloudWorkspaceDescription,
                          hint: l10n.openInICloud,
                          opening: icloudBusy,
                          onTap: onICloud,
                          error: icloudError,
                          errorKey: const ValueKey('icloud_catalog_open_error'),
                        ),
                      option(
                        key: const ValueKey('local_mode_start'),
                        icon: IosIcons.lock,
                        color: c.gray,
                        title: l10n.localOnlyProfile,
                        description: localAvailable
                            ? l10n.createOrUnlockAnEncryptedHost
                            : l10n.localProfileStorageIsUnavailableServer,
                        hint: l10n.openLocally,
                        available: localAvailable && !localReloadRequired,
                        opening: localBusy,
                        onTap: onLocal,
                        error: localError,
                        errorKey: const ValueKey('local_catalog_open_error'),
                      ),
                      if (localReloadRequired)
                        IosListActionRow(
                          key: const ValueKey('local_catalog_reload'),
                          label: l10n.reloadPage,
                          icon: Icons.refresh_rounded,
                          onTap: busy ? null : onReloadLocal,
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
