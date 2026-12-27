import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../app_controller.dart';
import '../../l10n/l10n.dart';
import '../../sync/local_vault_import.dart';
import '../app_theme.dart';
import '../browser_storage_status_card.dart';
import '../local_vault_import_card.dart';
import '../page_kit.dart';
import 'conflict_cards.dart';
import 'sync_status.dart';

class CloudSyncSettingsSection extends StatelessWidget {
  const CloudSyncSettingsSection({
    super.key,
    required this.app,
    this.localImport,
  });

  final AppController app;
  final LocalVaultImport? localImport;

  /// The whole LocalVault import UI; the import runs in the background.
  Widget _localVaultImport(LocalVaultImport import) => LocalVaultImportCard(
    import: import,
    insecureServerOrigin: app.insecureServerOrigin,
  );

  /// What the summary says under the status: the problem when there is one,
  /// otherwise what the healthy state means for the user's data.
  String _summary(BuildContext context) {
    final status = app.syncDisplayStatus;
    if (status == 'records_unavailable') {
      return context.l10n.unavailablerecordcountEncryptedRecordSCouldNot(
        app.unavailableRecordCount,
      );
    }
    if (!_syncIssueIsNone(status)) return _syncIssueHint(status);
    if (status == 'not_verified') return context.l10n.syncHealthNotVerifiedHint;
    if (status == 'syncing' || app.syncing) {
      return context.l10n.syncHealthSyncingNow;
    }
    if (status == 'read_only' || status == 'deletion_pending') {
      return context.l10n.syncHealthReadOnlyHint;
    }
    if (app.pendingCount > 0) {
      return context.l10n.syncHealthChangesWaiting(app.pendingCount);
    }
    if (app.unresolvedConflictCount > 0) {
      return context.l10n.syncConflictsCaption;
    }
    return context.l10n.syncHealthChangesApplied;
  }

  String _title(BuildContext context) {
    final status = app.syncDisplayStatus;
    if (status == 'idle' &&
        app.pendingCount == 0 &&
        app.unresolvedConflictCount == 0) {
      return context.l10n.syncIncrementalComplete;
    }
    if (status == 'idle' && app.pendingCount == 0) {
      return context.l10n.syncConflictsPending;
    }
    return syncStatusLabel(status);
  }

  List<Widget> _actions(BuildContext context) => [
    if (app.syncStatus != 'snapshot_too_large')
      Tooltip(
        message: context.l10n.syncRebuildLocalCacheHint,
        child: OutlinedButton.icon(
          key: const ValueKey('sync_rebuild_local_cache'),
          onPressed:
              app.syncing ||
                  app.snapshotRecoveryActive ||
                  app.databaseRecoveryRequired ||
                  app.vaultMembershipBusy ||
                  app.workspaceLocked
              ? null
              : app.recoverFromSnapshot,
          icon: app.snapshotRecoveryActive
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.restore_rounded),
          label: Text(
            app.snapshotRecoveryActive
                ? context.l10n.rebuildingSnapshot2
                : app.syncStatus == 'resnapshot_required'
                ? context.l10n.rebuildSnapshot
                : context.l10n.syncRebuildLocalCache,
          ),
        ),
      ),
    FilledButton.icon(
      onPressed:
          app.databaseRecoveryRequired ||
              app.syncStatus == 'snapshot_too_large' ||
              app.syncing ||
              app.snapshotRecoveryActive
          ? null
          : () => runSyncFromUi(app),
      icon: const Icon(Icons.sync_rounded),
      label: Text(
        app.syncStatus == 'snapshot_too_large'
            ? context.l10n.snapshotLimitReached
            : app.databaseRecoveryRequired
            ? app.syncing
                  ? context.l10n.recoveryRequiredSyncing
                  : context.l10n.recoveryRequired
            : app.syncing
            ? context.l10n.syncSettingsSyncingNow
            : context.l10n.syncNow,
      ),
    ),
  ];

  List<Widget> _notices(BuildContext context) {
    final palette = context.palette;
    return [
      if (kIsWeb && app.pendingCount > 0)
        BrowserStorageStatusCard(pendingCount: app.pendingCount),
      if (app.snapshotRecoveryActive ||
          app.syncStatus == 'resnapshot_required' ||
          app.syncStatus == 'snapshot_too_large')
        PageNotice(
          icon: app.snapshotRecoveryActive
              ? Icons.sync_rounded
              : Icons.warning_amber_rounded,
          tone: palette.orange,
          message: app.snapshotRecoveryActive
              ? context.l10n.snapshotVerificationIsInProgressLocal
              : app.syncStatus == 'snapshot_too_large'
              ? context.l10n.thisSnapshotExceedsThisClientsLimit
              : context.l10n.theSyncCursorExpiredOrThe,
        ),
      if (app.activeVault?.status == 'deleting' ||
          app.syncStatus == 'deletion_pending')
        PageNotice(
          icon: Icons.lock_clock_outlined,
          tone: palette.orange,
          message: context.l10n.vaultIsInItsDeletionGrace(app.pendingCount),
        ),
      if (app.unavailableRecordCount > 0 &&
          app.syncDisplayStatus != 'records_unavailable')
        PageNotice(
          icon: Icons.warning_amber_rounded,
          tone: palette.orange,
          message: context.l10n.unavailablerecordcountEncryptedRecordSCouldNot(
            app.unavailableRecordCount,
          ),
        ),
    ];
  }

  /// Concurrent edits merge on their own. The few that cannot (a host key
  /// trust decision, a draft the server cleaned up, a branch another device
  /// left) are listed here, and only while there are any.
  List<Widget> _conflicts(BuildContext context) {
    final count = app.openConflicts.length + app.openFeedConflictItems.length;
    if (count == 0) return const [];
    final theme = Theme.of(context);
    return [
      SectionHeader(
        title: context.l10n.openConflicts,
        trailing: CountTag(label: '$count', tone: context.palette.orange),
      ),
      Theme(
        data: theme.copyWith(
          cardTheme: theme.cardTheme.copyWith(
            margin: const EdgeInsets.only(bottom: 10),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final conflict in app.openConflicts)
              ConflictCard(app: app, conflict: conflict),
            for (final item in app.openFeedConflictItems)
              ConflictFeedCard(app: app, item: item),
          ],
        ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final import = localImport;
    if (app.activeVault == null) {
      return import == null
          ? const SizedBox.shrink()
          : _localVaultImport(import);
    }

    final lastSync = app.lastSuccessfulSyncAt?.toLocal();
    final displayStatus = app.syncDisplayStatus;
    final conflicts = _conflicts(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        RelativeTimeTicker(
          builder: (context, now) => StatusHero(
            icon: syncIcon(displayStatus),
            tone: syncColor(context, displayStatus),
            busy:
                displayStatus != 'offline' &&
                (app.syncing || app.snapshotRecoveryActive),
            title: _title(context),
            description: _summary(context),
            facts: [
              HeroFact(
                icon: Icons.folder_outlined,
                label: context.l10n.currentVault2,
                value: app.currentVaultName,
              ),
              if (!_syncIssueIsNone(displayStatus) &&
                  displayStatus != 'records_unavailable')
                HeroFact(
                  icon: Icons.report_gmailerrorred_outlined,
                  label: context.l10n.issueCategory,
                  value: _syncIssueCategoryLabel(displayStatus),
                  tone: syncColor(context, displayStatus),
                ),
              HeroFact(
                icon: Icons.history_rounded,
                label: context.l10n.lastSuccessfulSync,
                value: lastSync == null
                    ? context.l10n.syncSettingsNever
                    : _syncRelativeTime(context, lastSync, now),
                tooltip: lastSync == null
                    ? null
                    : DateFormat.yMMMd(currentL10n.localeName)
                          .add_jm()
                          .format(lastSync),
              ),
            ],
            actions: _actions(context),
          ),
        ),
        for (final notice in _notices(context)) ...[
          const SizedBox(height: 10),
          notice,
        ],
        if (conflicts.isNotEmpty) ...[const SizedBox(height: 24), ...conflicts],
        if (import != null)
          ListenableBuilder(
            listenable: import,
            builder: (context, _) => _importHasWork(import)
                ? Padding(
                    padding: const EdgeInsets.only(top: 14),
                    child: _localVaultImport(import),
                  )
                : const SizedBox.shrink(),
          ),
      ],
    );
  }

  /// With a Vault open the import card only appears when there is a local
  /// profile to import, an import running, or a problem to act on.
  static bool _importHasWork(LocalVaultImport import) =>
      import.storageRecoveryRequired ||
      import.progress != null ||
      import.profiles.isNotEmpty ||
      (import.loaded && import.listFailed);
}

/// What the user can expect or do in an issue [status] (see
/// [_syncIssueIsNone]); the category itself is shown beside it.
String _syncIssueHint(String status) => switch (status) {
  'auth_required' => currentL10n.syncHintSignIn,
  'revoked' => currentL10n.syncHintRevoked,
  'offline' => currentL10n.syncHintOffline,
  'retry_wait' => currentL10n.syncHintRetry,
  'resnapshot_required' ||
  'snapshot_recovering' => currentL10n.syncHintSnapshot,
  'snapshot_too_large' => currentL10n.syncHintSnapshotTooLarge,
  'epoch_update_required' => currentL10n.syncHintKeyUpdate,
  _ => currentL10n.syncHintError,
};

/// "Just now", "5 minutes ago", "3 hours ago"; older times as a date.
String _syncRelativeTime(BuildContext context, DateTime at, DateTime now) {
  final age = now.difference(at);
  if (age.isNegative || age.inSeconds < 60) return context.l10n.syncJustNow;
  if (age.inMinutes < 60) return context.l10n.syncMinutesAgo(age.inMinutes);
  if (age.inHours < 24) return context.l10n.syncHoursAgo(age.inHours);
  return DateFormat.yMMMd(currentL10n.localeName).add_jm().format(at);
}

/// Whether [status] is a healthy state with no issue to report.
bool _syncIssueIsNone(String status) => const {
  'idle',
  'not_verified',
  'pending',
  'syncing',
  'read_only',
  'deletion_pending',
}.contains(status);

String _syncIssueCategoryLabel(String status) => switch (status) {
  'idle' ||
  'pending' ||
  'syncing' ||
  'read_only' ||
  'deletion_pending' => currentL10n.none,
  'snapshot_recovering' => currentL10n.recoveryInProgress,
  'resnapshot_required' => currentL10n.recoveryRequired,
  'snapshot_too_large' => currentL10n.snapshotSizeLimit,
  'epoch_update_required' => currentL10n.vaultKeyState,
  'auth_required' => currentL10n.syncIssueSignInRequired,
  'revoked' => currentL10n.deviceAccessRevoked,
  'offline' => currentL10n.networkUnavailable,
  'retry_wait' => currentL10n.retryPending,
  'error' => currentL10n.syncServiceError,
  _ => currentL10n.otherSyncIssue,
};
