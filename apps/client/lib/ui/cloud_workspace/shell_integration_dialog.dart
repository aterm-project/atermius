import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../app_controller.dart';
import '../../l10n/l10n.dart';
import '../app_density.dart';
import '../app_motion.dart';
import '../app_theme.dart';

Future<void> showShellIntegrationDialog(
  BuildContext context,
  AppController app,
  TerminalTabSession tab,
) async {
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
            enabled
                ? context.l10n.commandHistory
                : context.l10n.enableBashIntegration,
            semanticsLabel: enabled
                ? context.l10n.commandHistory
                : context.l10n.enableBashIntegration,
          ),
        ),
        content: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: appDialogWidth(context, 560),
            maxHeight: 560,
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
                                            context
                                                .l10n
                                                .syncCommandHistoryToThisVault,
                                          ),
                                          content: Text(
                                            context
                                                .l10n
                                                .enablingSyncUploadsUpTo500,
                                          ),
                                          actions: [
                                            TextButton(
                                              onPressed: () => Navigator.pop(
                                                confirmationContext,
                                                false,
                                              ),
                                              child: Text(context.l10n.cancel2),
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
                                          ? context
                                                .l10n
                                                .couldNotEnableVaultHistorySync
                                          : context
                                                .l10n
                                                .couldNotTurnOffVaultHistory;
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
                              final exitLabel = context.l10n
                                  .exitExitstatusCompletedat(
                                    command.exitStatus,
                                    completedAt,
                                  );
                              return Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 7,
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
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
                      copyError = context.l10n.couldNotClearThisHostsLocal;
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
