import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../cloud/icloud_sync.dart';
import '../l10n/l10n.dart';
import 'app_motion.dart';
import 'app_notice.dart';
import 'app_theme.dart';
import 'ios_native/ios_native.dart';
import 'settings_scaffold.dart';

class ICloudSyncSettingsCard extends StatefulWidget {
  const ICloudSyncSettingsCard({required this.controller, super.key});

  final ICloudSyncController controller;

  @override
  State<ICloudSyncSettingsCard> createState() => _ICloudSyncSettingsCardState();
}

class _ICloudSyncSettingsCardState extends State<ICloudSyncSettingsCard> {
  bool _actionBusy = false;

  void _notifyUser(String message, {bool isError = false}) {
    if (!mounted) return;
    if (isIosPhone(context)) {
      IosToast.show(
        context,
        message,
        kind: isError ? IosToastKind.error : IosToastKind.success,
      );
    } else {
      AppNotices.maybeOf(context)?.show(message);
    }
  }

  String _statusLabel(BuildContext context, ICloudAccountState state) {
    final l10n = context.l10n;
    return switch (state) {
      ICloudAccountState.available => l10n.icloudSyncStatusConnected,
      ICloudAccountState.syncing => l10n.icloudSyncStatusSyncing,
      ICloudAccountState.noAccount => l10n.icloudSyncStatusNoAccount,
      ICloudAccountState.entitlementMissing =>
        l10n.icloudSyncStatusEntitlementMissing(widget.controller.containerId),
      ICloudAccountState.restricted => l10n.icloudSyncStatusRestricted,
      ICloudAccountState.temporarilyUnavailable ||
      ICloudAccountState.unknown => l10n.icloudSyncStatusTemporarilyUnavailable,
    };
  }

  Color _statusColor(
    BuildContext context,
    ICloudAccountState state, {
    required bool ios,
  }) {
    if (ios) {
      final c = IosColors.of(context);
      return switch (state) {
        ICloudAccountState.available => c.online,
        ICloudAccountState.syncing => c.tint,
        ICloudAccountState.entitlementMissing ||
        ICloudAccountState.noAccount => c.warning,
        ICloudAccountState.restricted ||
        ICloudAccountState.temporarilyUnavailable ||
        ICloudAccountState.unknown => c.destructive,
      };
    }
    return switch (state) {
      ICloudAccountState.available => context.palette.teal,
      ICloudAccountState.syncing => context.palette.lime,
      ICloudAccountState.entitlementMissing ||
      ICloudAccountState.noAccount => context.palette.orange,
      ICloudAccountState.restricted ||
      ICloudAccountState.temporarilyUnavailable ||
      ICloudAccountState.unknown => context.palette.red,
    };
  }

  String _formatLastSynced(BuildContext context, DateTime? timestamp) {
    final l10n = context.l10n;
    if (timestamp == null) return l10n.icloudSyncNeverSynced;
    final local = timestamp.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    final formatted =
        '${local.year}-${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}:${two(local.second)}';
    return l10n.icloudSyncLastSynced(formatted);
  }

  Future<void> _syncNow() async {
    if (_actionBusy || widget.controller.isSyncing) return;
    setState(() => _actionBusy = true);
    try {
      await widget.controller.synchronize();
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
  }

  Future<void> _copySyncKey() async {
    if (_actionBusy) return;
    setState(() => _actionBusy = true);
    try {
      final key = await widget.controller.exportSyncKey();
      await Clipboard.setData(ClipboardData(text: key));
      if (mounted) _notifyUser(context.l10n.icloudSyncKeyCopied);
    } on Object {
      if (mounted) {
        _notifyUser(context.l10n.icloudSyncKeyInvalid, isError: true);
      }
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
  }

  Future<void> _promptImportSyncKey() async {
    if (_actionBusy) return;
    final textController = TextEditingController();
    String? entered;
    try {
      if (isIosPhone(context)) {
        entered = await showIosFormSheet<String>(
          context,
          builder: (sheetContext) {
            final l10n = sheetContext.l10n;
            return IosSheetScaffold(
              title: l10n.icloudSyncImportKey,
              actionLabel: l10n.save,
              onAction: () =>
                  Navigator.of(sheetContext).pop(textController.text.trim()),
              children: [
                IosListSection(
                  footer: l10n.icloudSyncImportKeyDescription,
                  children: [
                    IosTextFieldRow(
                      fieldKey: const ValueKey('icloud_sync_import_key_input'),
                      controller: textController,
                      placeholder: l10n.icloudSyncImportKeyHint,
                      autofocus: true,
                    ),
                  ],
                ),
              ],
            );
          },
        );
      } else {
        entered = await showAppDialog<String>(
          context: context,
          builder: (dialogContext) {
            final l10n = dialogContext.l10n;
            return AlertDialog(
              title: Text(l10n.icloudSyncImportKey),
              content: SizedBox(
                width: 440,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(l10n.icloudSyncImportKeyDescription),
                    const SizedBox(height: 12),
                    TextField(
                      key: const ValueKey('icloud_sync_import_key_input'),
                      controller: textController,
                      autofocus: true,
                      decoration: InputDecoration(
                        hintText: l10n.icloudSyncImportKeyHint,
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: Text(l10n.cancel),
                ),
                FilledButton(
                  key: const ValueKey('icloud_sync_import_key_confirm'),
                  onPressed: () => Navigator.of(
                    dialogContext,
                  ).pop(textController.text.trim()),
                  child: Text(l10n.save),
                ),
              ],
            );
          },
        );
      }
    } finally {
      textController.dispose();
    }

    if (entered == null || entered.isEmpty || !mounted) return;
    setState(() => _actionBusy = true);
    try {
      await widget.controller.importSyncKey(entered);
      if (mounted) _notifyUser(context.l10n.icloudSyncKeyImported);
    } on FormatException {
      if (mounted) {
        _notifyUser(context.l10n.icloudSyncKeyInvalid, isError: true);
      }
    } on Object {
      if (mounted) {
        _notifyUser(context.l10n.icloudSyncKeyInvalid, isError: true);
      }
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
  }

  Future<void> _importFromLocal() async {
    if (_actionBusy || !widget.controller.canImportFromLocal) return;
    setState(() => _actionBusy = true);
    try {
      final count = await widget.controller.importFromLocalWorkspace();
      if (!mounted) return;
      if (count > 0) {
        _notifyUser(context.l10n.icloudImportFromLocalDone(count));
      } else {
        _notifyUser(context.l10n.icloudImportFromLocalEmpty);
      }
    } on Object {
      if (mounted) {
        _notifyUser(context.l10n.icloudImportFromLocalEmpty, isError: true);
      }
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.controller,
    builder: (context, _) {
      final ctrl = widget.controller;
      final l10n = context.l10n;
      final state = ctrl.accountState;
      final busy = _actionBusy || ctrl.isSyncing;
      final ios = isIosPhone(context);
      final statusColor = _statusColor(context, state, ios: ios);

      if (ios) {
        final c = IosColors.of(context);
        final hairline = IosMetrics.hairline(context);
        return SettingsCard(
          key: const ValueKey('icloud_sync_settings_card'),
          iosPadding: EdgeInsets.zero,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              IosListRow(
                leading: IosIconTile(
                  icon: Icons.cloud_done_rounded,
                  color: statusColor,
                  size: 28,
                ),
                title: Text(l10n.icloudSyncTitle),
                trailing: ctrl.isSyncing
                    ? const CupertinoActivityIndicator(radius: 9)
                    : null,
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  IosMetrics.rowPaddingH,
                  0,
                  IosMetrics.rowPaddingH,
                  12,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _statusLabel(context, state),
                      style: IosType.footnote.copyWith(color: statusColor),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      l10n.icloudSyncSummaryCounts(
                        ctrl.activeRecordCount,
                        ctrl.knownHostCount,
                      ),
                      style: IosType.footnote.copyWith(
                        color: c.secondaryLabel,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _formatLastSynced(context, ctrl.lastSyncedAt),
                      style: IosType.footnote.copyWith(
                        color: c.secondaryLabel,
                      ),
                    ),
                    if (ctrl.keyFingerprint != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        '${l10n.icloudSyncKeyFingerprint(ctrl.keyFingerprint!)} · '
                        '${ctrl.syncedKeychain ? l10n.icloudSyncKeychainSynced : l10n.icloudSyncKeychainLocalOnly}',
                        style: IosType.footnote.copyWith(
                          color: c.secondaryLabel,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              SizedBox(
                height: hairline,
                child: ColoredBox(color: c.separator),
              ),
              IosListRow(
                key: const ValueKey('icloud_sync_now'),
                tinted: true,
                enabled: !busy,
                leading: Icon(Icons.sync_rounded, size: 22, color: c.tint),
                title: Text(l10n.icloudSyncNow),
                onTap: busy ? null : _syncNow,
              ),
              SizedBox(
                height: hairline,
                child: ColoredBox(color: c.separator),
              ),
              IosListRow(
                key: const ValueKey('icloud_sync_copy_key'),
                tinted: true,
                enabled: !_actionBusy,
                leading: Icon(Icons.key_rounded, size: 22, color: c.tint),
                title: Text(l10n.icloudSyncCopyKey),
                onTap: _actionBusy ? null : _copySyncKey,
              ),
              SizedBox(
                height: hairline,
                child: ColoredBox(color: c.separator),
              ),
              IosListRow(
                key: const ValueKey('icloud_sync_import_key'),
                tinted: true,
                enabled: !_actionBusy,
                leading: Icon(
                  Icons.download_for_offline_outlined,
                  size: 22,
                  color: c.tint,
                ),
                title: Text(l10n.icloudSyncImportKey),
                onTap: _actionBusy ? null : _promptImportSyncKey,
              ),
              if (ctrl.canImportFromLocal) ...[
                SizedBox(
                  height: hairline,
                  child: ColoredBox(color: c.separator),
                ),
                IosListRow(
                  key: const ValueKey('icloud_import_from_local'),
                  tinted: true,
                  enabled: !busy,
                  leading: Icon(
                    Icons.drive_file_move_outline,
                    size: 22,
                    color: c.tint,
                  ),
                  title: Text(l10n.icloudImportFromLocal),
                  onTap: busy ? null : _importFromLocal,
                ),
              ],
            ],
          ),
        );
      }

      return SettingsCard(
        key: const ValueKey('icloud_sync_settings_card'),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.cloud_done_outlined, color: statusColor, size: 22),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    l10n.icloudSyncTitle,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                if (ctrl.isSyncing)
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              _statusLabel(context, state),
              style: TextStyle(color: statusColor, fontWeight: FontWeight.w500),
            ),
            const SizedBox(height: 6),
            Text(
              l10n.icloudSyncSummaryCounts(
                ctrl.activeRecordCount,
                ctrl.knownHostCount,
              ),
              style: TextStyle(color: context.palette.muted),
            ),
            const SizedBox(height: 4),
            Text(
              _formatLastSynced(context, ctrl.lastSyncedAt),
              style: TextStyle(color: context.palette.muted, fontSize: 12.5),
            ),
            if (ctrl.keyFingerprint != null) ...[
              const SizedBox(height: 4),
              Text(
                '${l10n.icloudSyncKeyFingerprint(ctrl.keyFingerprint!)} · '
                '${ctrl.syncedKeychain ? l10n.icloudSyncKeychainSynced : l10n.icloudSyncKeychainLocalOnly}',
                style: TextStyle(color: context.palette.muted, fontSize: 12.5),
              ),
            ],
            const SizedBox(height: 14),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                FilledButton.tonalIcon(
                  key: const ValueKey('icloud_sync_now'),
                  onPressed: busy ? null : _syncNow,
                  icon: const Icon(Icons.sync_rounded, size: 18),
                  label: Text(l10n.icloudSyncNow),
                ),
                OutlinedButton.icon(
                  key: const ValueKey('icloud_sync_copy_key'),
                  onPressed: _actionBusy ? null : _copySyncKey,
                  icon: const Icon(Icons.key_rounded, size: 18),
                  label: Text(l10n.icloudSyncCopyKey),
                ),
                OutlinedButton.icon(
                  key: const ValueKey('icloud_sync_import_key'),
                  onPressed: _actionBusy ? null : _promptImportSyncKey,
                  icon: const Icon(
                    Icons.download_for_offline_outlined,
                    size: 18,
                  ),
                  label: Text(l10n.icloudSyncImportKey),
                ),
                if (ctrl.canImportFromLocal)
                  OutlinedButton.icon(
                    key: const ValueKey('icloud_import_from_local'),
                    onPressed: busy ? null : _importFromLocal,
                    icon: const Icon(Icons.drive_file_move_outline, size: 18),
                    label: Text(l10n.icloudImportFromLocal),
                  ),
              ],
            ),
          ],
        ),
      );
    },
  );
}
