import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_controller.dart';
import '../../l10n/l10n.dart';
import '../../web_update/web_app_update_monitor.dart';
import '../app_density.dart';
import '../app_motion.dart';
import '../app_theme.dart';
import 'sync_status.dart';

class WebAppUpdateBanner extends StatelessWidget {
  const WebAppUpdateBanner({
    super.key,
    required this.app,
    required this.monitor,
    required this.pendingOutboxArchiveCoversCurrentState,
    required this.pendingOutboxArchiveStillCoversCurrentState,
  });

  final AppController app;
  final WebAppUpdateMonitor monitor;
  final bool pendingOutboxArchiveCoversCurrentState;
  final Future<bool> Function() pendingOutboxArchiveStillCoversCurrentState;

  bool get _hasActiveTerminal => app.terminalTabs.any(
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
        !context.mounted ||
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
                Text(context.l10n.atermiusWillReloadThisPageTo),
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
                    context.l10n.anEncryptedVaultArchiveCoveringPendingcount(
                      app.pendingCount,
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
                    onPressed: app.syncing ? null : () => runSyncFromUi(app),
                    icon: const Icon(Icons.sync_rounded, size: 17),
                    label: Text(context.l10n.syncPendingChanges),
                  ),
                if (app.pendingCount > 0)
                  OutlinedButton.icon(
                    key: const ValueKey('web_app_update_archive'),
                    onPressed: () =>
                        app.showWorkspacePage(WorkspacePage.settings),
                    icon: const Icon(Icons.lock_outline_rounded, size: 17),
                    label: Text(context.l10n.openSettingsDataAndMigrationTo),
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
                      monitor.checking
                          ? 'Checking…'
                          : context.l10n.checkForUpdates,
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
