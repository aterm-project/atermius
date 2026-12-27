import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../api/api_client.dart';
import '../../app_controller.dart';
import '../../l10n/l10n.dart';
import '../../sync/sync_repository.dart';
import '../app_density.dart';
import '../app_motion.dart';
import '../app_theme.dart';
import 'redaction_readiness.dart';

class RecycleBinDialog extends StatefulWidget {
  const RecycleBinDialog({super.key, required this.app});

  final AppController app;

  @override
  State<RecycleBinDialog> createState() => _RecycleBinDialogState();
}

class _RecycleBinDialogState extends State<RecycleBinDialog> {
  AppController get app => widget.app;
  late Future<List<RecycleBinRecord>> _records;
  bool _restoring = false;
  bool _purging = false;
  bool _automaticPurgeUpdating = false;
  String? _restoreError;
  String? _purgeError;
  String? _purgeNotice;
  String? _automaticPurgeError;
  String? _automaticPurgeNotice;

  @override
  void initState() {
    super.initState();
    _records = app.loadRecycleBin();
    if (app.activeVault?.role == 'owner' && app.activeVault != null) {
      app.addListener(_onAppChanged);
      // It announces "loading" at once, which must not happen mid-build.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          unawaited(app.refreshVaultDeviceRows(background: true));
        }
      });
    }
  }

  @override
  void dispose() {
    app.removeListener(_onAppChanged);
    super.dispose();
  }

  void _onAppChanged() {
    if (mounted) setState(() {});
  }

  void _reload() {
    setState(() {
      _restoreError = null;
      _purgeError = null;
      _purgeNotice = null;
      _automaticPurgeError = null;
      _automaticPurgeNotice = null;
      _records = app.loadRecycleBin();
    });
    if (app.activeVault?.role == 'owner') {
      unawaited(app.refreshVaultDeviceRows(background: true));
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(context.l10n.recycleBin),
    content: SizedBox(
      width: appDialogWidth(context, 640),
      child: FutureBuilder<List<RecycleBinRecord>>(
        future: _records,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const SizedBox(
              height: 150,
              child: Center(child: CircularProgressIndicator()),
            );
          }
          if (snapshot.hasError) {
            return SizedBox(
              height: 150,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    app.friendlyError(snapshot.error!),
                    textAlign: TextAlign.center,
                    style: TextStyle(color: context.palette.red),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    key: const ValueKey('recycle_bin_retry'),
                    onPressed: _reload,
                    icon: const Icon(Icons.refresh_rounded),
                    label: Text(context.l10n.retry2),
                  ),
                ],
              ),
            );
          }
          final entries = snapshot.data ?? const <RecycleBinRecord>[];
          if (entries.isEmpty) {
            return SizedBox(
              height: 150,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (_purgeNotice != null) ...[
                    Text(
                      _purgeNotice!,
                      key: const ValueKey('recycle_bin_purge_notice'),
                      textAlign: TextAlign.center,
                      style: TextStyle(color: context.palette.lime),
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (_purgeError != null) ...[
                    Text(
                      _purgeError!,
                      key: const ValueKey('recycle_bin_purge_error'),
                      textAlign: TextAlign.center,
                      style: TextStyle(color: context.palette.red),
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (_automaticPurgeNotice != null) ...[
                    Text(
                      _automaticPurgeNotice!,
                      key: const ValueKey('recycle_bin_auto_purge_notice'),
                      textAlign: TextAlign.center,
                      style: TextStyle(color: context.palette.lime),
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (_automaticPurgeError != null) ...[
                    Text(
                      _automaticPurgeError!,
                      key: const ValueKey('recycle_bin_auto_purge_error'),
                      textAlign: TextAlign.center,
                      style: TextStyle(color: context.palette.red),
                    ),
                    const SizedBox(height: 12),
                  ],
                  Text(context.l10n.noDeletedRecordsInThisVault),
                ],
              ),
            );
          }
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_restoreError != null) ...[
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    _restoreError!,
                    key: const ValueKey('recycle_bin_restore_error'),
                    style: TextStyle(color: context.palette.red),
                  ),
                ),
              ],
              if (_purgeNotice != null) ...[
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    _purgeNotice!,
                    key: const ValueKey('recycle_bin_purge_notice'),
                    style: TextStyle(color: context.palette.lime),
                  ),
                ),
              ],
              if (_purgeError != null) ...[
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    _purgeError!,
                    key: const ValueKey('recycle_bin_purge_error'),
                    style: TextStyle(color: context.palette.red),
                  ),
                ),
              ],
              if (_automaticPurgeNotice != null) ...[
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    _automaticPurgeNotice!,
                    key: const ValueKey('recycle_bin_auto_purge_notice'),
                    style: TextStyle(color: context.palette.lime),
                  ),
                ),
              ],
              if (_automaticPurgeError != null) ...[
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    _automaticPurgeError!,
                    key: const ValueKey('recycle_bin_auto_purge_error'),
                    style: TextStyle(color: context.palette.red),
                  ),
                ),
              ],
              const SizedBox(height: 12),
              // Takes what the dialog has left; a fixed height overflowed it
              // in a short window. The owner's readiness panel scrolls with
              // the records: fixed above them it left a phone no list at all.
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: entries.length + 1,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (context, at) {
                    if (at == 0) {
                      return app.activeVault?.role == 'owner'
                          ? VaultRedactionReadinessPanel(
                              app: app,
                              compact: true,
                              showReviewDevices: true,
                            )
                          : const SizedBox.shrink();
                    }
                    final index = at - 1;
                    return _RecycleBinRow(
                      entry: entries[index],
                      busy: _restoring || _purging || _automaticPurgeUpdating,
                      isOwner: app.activeVault?.role == 'owner',
                      canManageAutomaticPurge: _canManageAutomaticPurge,
                      canPurge: _canOfferPurge(entries[index]),
                      onRestore: entries[index].canRestore
                          ? () => _confirmRestore(entries[index])
                          : null,
                      onPurge: _canOfferPurge(entries[index])
                          ? () => _confirmPurge(entries[index])
                          : null,
                      onAutomaticPurge: _canManageAutomaticPurge
                          ? () => _confirmAutomaticPurge(entries[index])
                          : null,
                    );
                  },
                ),
              ),
            ],
          );
        },
      ),
    ),
    actions: [
      TextButton(
        onPressed: _restoring || _purging || _automaticPurgeUpdating
            ? null
            : () => Navigator.pop(context),
        child: Text(context.l10n.close),
      ),
    ],
  );

  Future<void> _confirmRestore(RecycleBinRecord entry) async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(context.l10n.restoreThisRecord),
        content: Text(
          context.l10n.displaynameWillBeRestoredFromIts(entry.displayName),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(context.l10n.cancel2),
          ),
          FilledButton(
            key: const ValueKey('recycle_bin_restore_confirm'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(context.l10n.restore),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _restoring = true;
      _restoreError = null;
    });
    try {
      await app.restoreRecycleBinRecord(entry);
      if (mounted) {
        setState(() {
          _restoring = false;
          _records = app.loadRecycleBin();
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _restoring = false;
          _restoreError = app.friendlyError(error);
          _records = app.loadRecycleBin();
        });
      }
    }
  }

  bool _canOfferPurge(RecycleBinRecord entry) {
    final restoreUntil = entry.restoreUntil;
    return app.activeVault?.role == 'owner' &&
        restoreUntil != null &&
        !DateTime.now().toUtc().isBefore(restoreUntil);
  }

  bool get _canManageAutomaticPurge {
    final vault = app.activeVault;
    return vault?.role == 'owner' &&
        vault?.status == 'active' &&
        vault?.canWrite == true;
  }

  Future<void> _confirmAutomaticPurge(RecycleBinRecord entry) async {
    if (!_canManageAutomaticPurge) return;
    if (entry.autoPurgeEnabled) {
      await _saveAutomaticPurgeConsent(entry, enabled: false);
      return;
    }

    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (_) =>
          _AutomaticPurgeConsentDialog(recordDisplayName: entry.displayName),
    );
    if (confirmed != true || !mounted) return;
    await _saveAutomaticPurgeConsent(entry, enabled: true);
  }

  Future<void> _saveAutomaticPurgeConsent(
    RecycleBinRecord entry, {
    required bool enabled,
  }) async {
    if (!_canManageAutomaticPurge) return;
    setState(() {
      _automaticPurgeUpdating = true;
      _automaticPurgeError = null;
      _automaticPurgeNotice = null;
    });
    try {
      await app.setRecycleBinRecordAutomaticPurge(entry, enabled: enabled);
      if (mounted) {
        setState(() {
          _automaticPurgeUpdating = false;
          _automaticPurgeNotice = enabled
              ? context.l10n.automaticPurgeConsentRecordedForThis
              : context.l10n.futureAutomaticPurgeConsentWithdrawn;
          _records = app.loadRecycleBin();
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _automaticPurgeUpdating = false;
          _automaticPurgeError = app.friendlyError(error);
          _records = app.loadRecycleBin();
        });
      }
    }
  }

  Future<void> _confirmPurge(RecycleBinRecord entry) async {
    if (!_canOfferPurge(entry)) return;
    final restoreUntil = entry.restoreUntil!;
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) {
        var acknowledged = false;
        return StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            title: Text(context.l10n.permanentlyPurgeThisRecord),
            content: SizedBox(
              width: appDialogWidth(context, 460),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.l10n.displaynameAndItsEncryptedPayloadsWill(
                        entry.displayName,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      context.l10n.restoreDeadlineFormatTheServerChecks(
                        DateFormat.yMMMd(context.l10n.localeName)
                            .add_jm()
                            .format(restoreUntil.toLocal()),
                      ),
                      style: TextStyle(color: context.palette.muted),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      context.l10n.offlineDeviceCopiesAndRetainedBackups,
                      style: TextStyle(color: context.palette.orange),
                    ),
                    const SizedBox(height: 8),
                    CheckboxListTile(
                      key: const ValueKey('recycle_bin_purge_acknowledgement'),
                      contentPadding: EdgeInsets.zero,
                      value: acknowledged,
                      onChanged: (value) =>
                          setDialogState(() => acknowledged = value ?? false),
                      title: Text(
                        context.l10n.iUnderstandThisPermanentlyRemovesThe,
                      ),
                      controlAffinity: ListTileControlAffinity.leading,
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: Text(context.l10n.cancel2),
              ),
              FilledButton(
                key: const ValueKey('recycle_bin_purge_confirm'),
                onPressed: acknowledged
                    ? () => Navigator.pop(dialogContext, true)
                    : null,
                child: Text(context.l10n.permanentlyPurge),
              ),
            ],
          ),
        );
      },
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _purging = true;
      _purgeError = null;
      _purgeNotice = null;
    });
    try {
      await app.purgeRecycleBinRecord(entry);
      if (mounted) {
        setState(() {
          _purging = false;
          _purgeNotice = context.l10n.recordPermanentlyRemovedFromActiveServer;
          _records = app.loadRecycleBin();
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _purging = false;
          _purgeError = _purgeErrorMessage(error);
          _records = app.loadRecycleBin();
        });
      }
    }
  }

  String _purgeErrorMessage(Object error) {
    if (error is ApiException) {
      if (error.statusCode == 501 ||
          error.code == 'RECORD_PURGE_BACKEND_PENDING') {
        return context.l10n.thisServerBackendDoesNotSupport;
      }
      if (error.code == 'RECORD_PURGE_NOT_DUE') {
        final rawDeadline = error.details['restore_until'];
        final deadline = rawDeadline is String
            ? DateTime.tryParse(rawDeadline)
            : null;
        final deadlineText = deadline == null
            ? ''
            : context.l10n.restoreDeadlineFormat2(
                DateFormat.yMMMd(context.l10n.localeName)
                    .add_jm()
                    .format(deadline.toLocal()),
              );
        return context.l10n.theServerRestorePeriodHasNot2(deadlineText);
      }
      if (error.code == 'RECORD_DELETE_CHANGED') {
        return context.l10n.thisRecordsDeletedVersionChangedThe;
      }
      if (error.code == 'RECORD_HAS_UNRESOLVED_CONFLICTS') {
        return context.l10n.resolveOrDiscardThisRecordsOutstanding;
      }
      if (error.code == 'VAULT_REDACTION_CAPABILITY_REQUIRED') {
        return context.l10n.everyActiveVaultDeviceMustSupport;
      }
    }
    return app.friendlyError(error);
  }
}

class _AutomaticPurgeConsentDialog extends StatefulWidget {
  const _AutomaticPurgeConsentDialog({required this.recordDisplayName});

  final String recordDisplayName;

  @override
  State<_AutomaticPurgeConsentDialog> createState() =>
      _AutomaticPurgeConsentDialogState();
}

class _AutomaticPurgeConsentDialogState
    extends State<_AutomaticPurgeConsentDialog> {
  static const _requiredPhrase = 'ENABLE AUTOMATIC PURGE';
  final _phraseController = TextEditingController();
  bool _acknowledged = false;

  @override
  void dispose() {
    _phraseController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(context.l10n.allowFutureAutomaticPurge),
    content: SizedBox(
      width: appDialogWidth(context, 460),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.l10n.thisRecordsConsentForThisExact(
                widget.recordDisplayName,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              context.l10n.offlineDeviceCopiesAndExportsAre,
              style: TextStyle(color: context.palette.orange),
            ),
            const SizedBox(height: 8),
            CheckboxListTile(
              key: const ValueKey('recycle_bin_auto_purge_acknowledgement'),
              contentPadding: EdgeInsets.zero,
              value: _acknowledged,
              onChanged: (value) =>
                  setState(() => _acknowledged = value ?? false),
              title: Text(context.l10n.iUnderstandBoundedMaintenanceMayPurge),
              controlAffinity: ListTileControlAffinity.leading,
            ),
            const SizedBox(height: 8),
            TextField(
              key: const ValueKey('recycle_bin_auto_purge_phrase'),
              controller: _phraseController,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: context.l10n.typeEnableAutomaticPurge,
              ),
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context, false),
        child: Text(context.l10n.cancel2),
      ),
      FilledButton(
        key: const ValueKey('recycle_bin_auto_purge_confirm'),
        onPressed: _acknowledged && _phraseController.text == _requiredPhrase
            ? () => Navigator.pop(context, true)
            : null,
        child: Text(context.l10n.recordConsent),
      ),
    ],
  );
}

class _RecycleBinRow extends StatelessWidget {
  const _RecycleBinRow({
    required this.entry,
    required this.busy,
    required this.isOwner,
    required this.canManageAutomaticPurge,
    required this.canPurge,
    required this.onRestore,
    required this.onPurge,
    required this.onAutomaticPurge,
  });

  final RecycleBinRecord entry;
  final bool busy;
  final bool isOwner;
  final bool canManageAutomaticPurge;
  final bool canPurge;
  final VoidCallback? onRestore;
  final VoidCallback? onPurge;
  final VoidCallback? onAutomaticPurge;

  @override
  Widget build(BuildContext context) {
    final expiredByClientClock =
        entry.restoreUntil != null &&
        !DateTime.now().toUtc().isBefore(entry.restoreUntil!);
    final automaticPurgeConsentText = context.l10n
        .automaticPurgeConsentValuevalue(
          entry.autoPurgeEnabled
              ? context.l10n.purgeConsentEnabled
              : context.l10n.purgeConsentOff,
        );
    final restoreDeadlineSemantics = entry.restoreUntil == null
        ? context.l10n.restoreDeadlineStatusUnavailable
        : expiredByClientClock
        ? context.l10n.restoreDeadlineStatusPassed
        : context.l10n.restoreDeadlineStatusFuture(
            entry.restoreUntil!.toLocal(),
          );
    final automaticPurgeConsentLine = context.l10n.recycleBinPurgeConsentLine(
      automaticPurgeConsentText,
    );
    return Semantics(
      key: ValueKey('recycle_bin_semantics-${entry.recordId}'),
      container: true,
      explicitChildNodes: true,
      label: context.l10n.recycleBinRecordDisplaynameIdSubstring(
        entry.displayName,
        entry.recordId.substring(0, 8),
        automaticPurgeConsentText,
        restoreDeadlineSemantics,
      ),
      child: Card(
        key: ValueKey('recycle_bin_record-${entry.recordId}'),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
          child: LayoutBuilder(
            builder: (context, constraints) {
              // On a phone the buttons go under the text instead of
              // squeezing it into a few words a line.
              final narrow = constraints.maxWidth < 420;
              final details = Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    entry.displayName,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    context.l10n.hostsRecycleDeletedLine(
                      _labelFor(entry.recordType),
                      DateFormat.yMMMd(context.l10n.localeName)
                          .add_jm()
                          .format(entry.deletedAt.toLocal()),
                    ),
                    style: TextStyle(
                      color: context.palette.muted,
                      fontSize: 11,
                    ),
                  ),
                  // Off is how every record starts: only the exception
                  // is worth a line.
                  if (entry.autoPurgeEnabled) ...[
                    const SizedBox(height: 3),
                    Text(
                      automaticPurgeConsentLine,
                      style: TextStyle(
                        color: context.palette.muted,
                        fontSize: 11,
                      ),
                    ),
                  ],
                  if (entry.restoreUntil != null) ...[
                    const SizedBox(height: 3),
                    Text(
                      expiredByClientClock
                          ? context.l10n.restoreDeadlinePassedAccordingToThis
                          : context.l10n.restoreDeadlineFormat3(
                              DateFormat.yMMMd(context.l10n.localeName)
                                  .add_jm()
                                  .format(entry.restoreUntil!.toLocal()),
                            ),
                      style: TextStyle(
                        color: expiredByClientClock
                            ? context.palette.orange
                            : context.palette.muted,
                        fontSize: 11,
                      ),
                    ),
                  ],
                  if (isOwner && entry.restoreUntil == null) ...[
                    const SizedBox(height: 3),
                    Text(
                      context.l10n.permanentPurgeIsUnavailableBecauseThis,
                      style: TextStyle(
                        color: context.palette.muted,
                        fontSize: 11,
                      ),
                    ),
                  ],
                  if (!entry.canRestore && entry.unavailableReason != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      entry.unavailableReason!,
                      style: TextStyle(
                        color: context.palette.muted,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ],
              );
              final actions = <Widget>[
                if (canManageAutomaticPurge)
                  TextButton.icon(
                    key: ValueKey('recycle_bin_auto_purge-${entry.recordId}'),
                    onPressed: busy ? null : onAutomaticPurge,
                    icon: Icon(
                      entry.autoPurgeEnabled
                          ? Icons.notifications_off_outlined
                          : Icons.schedule_rounded,
                      size: 17,
                    ),
                    label: Text(
                      entry.autoPurgeEnabled
                          ? context.l10n.withdrawConsent
                          : context.l10n.allowFuturePurge,
                    ),
                  ),
                TextButton.icon(
                  key: ValueKey('recycle_bin_restore-${entry.recordId}'),
                  onPressed: busy ? null : onRestore,
                  icon: entry.restorePending
                      ? const Icon(Icons.cloud_upload_outlined, size: 17)
                      : const Icon(Icons.restore_rounded, size: 17),
                  label: Text(
                    entry.restorePending
                        ? context.l10n.waitingToSync
                        : context.l10n.restore,
                  ),
                ),
                if (canPurge)
                  TextButton.icon(
                    key: ValueKey('recycle_bin_purge-${entry.recordId}'),
                    onPressed: busy ? null : onPurge,
                    style: TextButton.styleFrom(
                      foregroundColor: context.palette.red,
                    ),
                    icon: const Icon(Icons.delete_forever_outlined, size: 17),
                    label: Text(context.l10n.permanentlyPurge),
                  ),
              ];
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    _iconFor(entry.recordType),
                    color: context.palette.orange,
                  ),
                  const SizedBox(width: 11),
                  Expanded(
                    child: narrow
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              details,
                              const SizedBox(height: 4),
                              Wrap(spacing: 4, children: actions),
                            ],
                          )
                        : details,
                  ),
                  if (!narrow) ...[
                    const SizedBox(width: 8),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: actions,
                    ),
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  static IconData _iconFor(String type) => switch (type) {
    'host' => Icons.dns_outlined,
    'credential' => Icons.key_outlined,
    'group' => Icons.folder_outlined,
    'snippet' => Icons.code_rounded,
    'workspace' => Icons.dashboard_outlined,
    'knownHost' => Icons.verified_user_outlined,
    'shellHistory' => Icons.history_rounded,
    'wallpaper' => Icons.wallpaper_outlined,
    _ => Icons.inventory_2_outlined,
  };

  static String _labelFor(String type) => switch (type) {
    'host' => currentL10n.host,
    'credential' => currentL10n.credential,
    'group' => currentL10n.group,
    'snippet' => currentL10n.snippet2,
    'workspace' => currentL10n.workspace3,
    'preference' => currentL10n.preference,
    'knownHost' => currentL10n.knownHost,
    'shellHistory' => currentL10n.terminalHistory,
    'wallpaper' => currentL10n.wallpaperSettingTitle,
    _ => currentL10n.record,
  };
}
