import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api/api_client.dart';
import '../app_controller.dart';
import '../l10n/l10n.dart';
import 'admin_facts.dart';
import 'admin_panel.dart';
import 'admin_table.dart';
import 'app_motion.dart';
import 'app_theme.dart';
import 'page_kit.dart';
import 'settings_controls.dart';
import 'settings_scaffold.dart';

AdminPanelSection adminBackupSection() => AdminPanelSection(
  id: 'backup',
  icon: Icons.backup_outlined,
  title: (l10n) => l10n.backupRestoreAndMaintenance,
  available: (app) => app.isInstanceAdmin,
  onFirstShown: (app) => unawaited(_loadInstanceBackupSection(app)),
  builder: (_, app) {
    final supportedActions =
        app.adminMaintenanceJobsPage?.supportedActions ?? const <String>[];
    return SettingsCards(
      children: [
        if (supportedActions.contains('backup_status'))
          _InstanceAdminBackupStatusCard(app: app),
        if (supportedActions.contains('backup_replication'))
          _InstanceAdminBackupReplicationCard(app: app),
        if (supportedActions.contains('backup_schedule'))
          _InstanceAdminBackupScheduleCard(app: app),
        _AdminMaintenanceJobsCard(app: app),
        _InstanceAdminRestoreStageCard(app: app),
      ],
    );
  },
);

/// The jobs list says which backup functions the server has; their statuses
/// are read once that is known.
Future<void> _loadInstanceBackupSection(AppController app) async {
  if (app.adminMaintenanceJobsPage == null &&
      !app.adminMaintenanceJobsLoading) {
    await app.loadAdminMaintenanceJobs(offset: 0);
  }
  if (!app.isInstanceAdmin) return;
  final actions =
      app.adminMaintenanceJobsPage?.supportedActions ?? const <String>[];
  if (actions.contains('backup_status') &&
      app.instanceAdminBackupStatus == null &&
      !app.instanceAdminBackupStatusLoading) {
    unawaited(app.loadInstanceAdminBackupStatus());
  }
  if (actions.contains('backup_replication') &&
      app.instanceAdminBackupReplicationStatus == null &&
      !app.instanceAdminBackupReplicationLoading) {
    unawaited(app.loadInstanceAdminBackupReplicationStatus());
  }
  if (actions.contains('backup_schedule') &&
      app.instanceAdminBackupSchedule == null &&
      !app.instanceAdminBackupScheduleLoading) {
    unawaited(app.loadInstanceAdminBackupSchedule());
  }
}

class _InstanceAdminBackupStatusCard extends StatelessWidget {
  const _InstanceAdminBackupStatusCard({required this.app});

  final AppController app;

  @override
  Widget build(BuildContext context) {
    final status = app.instanceAdminBackupStatus;
    final attempt = status?.lastAttempt;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(17),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.l10n.instanceBackupStatus,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            if (app.instanceAdminBackupStatusLoading) ...[
              const SizedBox(height: 12),
              const LinearProgressIndicator(),
              const SizedBox(height: 7),
              Text(context.l10n.readingTheLatestBackupCommandStatus),
            ],
            if (app.instanceAdminBackupStatusError case final error?) ...[
              const SizedBox(height: 12),
              Semantics(
                label: context.l10n.couldntLoadBackupCommandStatus,
                child: Text(
                  context.l10n.couldntLoadBackupCommandStatusError(error),
                  style: TextStyle(color: context.palette.red),
                ),
              ),
            ],
            if (status != null && attempt == null) ...[
              const SizedBox(height: 12),
              Text(context.l10n.noCliOrServerTriggeredBackup),
            ],
            if (attempt case final value?) ...[
              const SizedBox(height: 12),
              AdminLine(
                label: context.l10n.result,
                value: value.result == 'succeeded'
                    ? context.l10n.succeeded2
                    : context.l10n.failed2,
              ),
              AdminLine(
                label: context.l10n.attemptedAt,
                value: adminDate(context, value.attemptedAt, time: true),
              ),
              if (value.result == 'succeeded') ...[
                AdminLine(
                  label: context.l10n.migrationVersion,
                  value: value.migrationVersion.toString(),
                ),
                AdminLine(
                  label: context.l10n.archiveBytes,
                  value: value.archiveBytes == null
                      ? context.l10n.unavailableOnThisNode
                      : adminBytes(value.archiveBytes!),
                ),
              ] else
                AdminLine(
                  label: context.l10n.failureCategory,
                  value: context.l10n.backupCommandFailed,
                ),
            ],
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: app.instanceAdminBackupStatusLoading
                  ? null
                  : () => unawaited(app.loadInstanceAdminBackupStatus()),
              icon: const Icon(Icons.refresh_rounded),
              label: Text(
                status == null
                    ? context.l10n.loadBackupStatus
                    : context.l10n.refreshBackupStatus,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _InstanceAdminBackupReplicationCard extends StatelessWidget {
  const _InstanceAdminBackupReplicationCard({required this.app});

  final AppController app;

  @override
  Widget build(BuildContext context) {
    final status = app.instanceAdminBackupReplicationStatus;
    final attempt = status?.latestAttempt;
    final statusLoading = app.instanceAdminBackupReplicationLoading;
    final bucketCheckLoading = app.instanceAdminBackupBucketAccessCheckLoading;
    final controlsBusy = statusLoading || bucketCheckLoading;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(17),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.l10n.offSiteEncryptedBackupCopies,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            if (statusLoading) ...[
              const SizedBox(height: 12),
              const LinearProgressIndicator(),
              const SizedBox(height: 7),
              Text(context.l10n.readingOffSiteBackupStatus),
            ],
            if (app.instanceAdminBackupReplicationError case final error?) ...[
              const SizedBox(height: 10),
              Semantics(
                label: context.l10n.unableToLoadOffSiteBackup(error),
                liveRegion: true,
                child: Text(
                  error,
                  style: TextStyle(color: context.palette.red),
                ),
              ),
            ],
            if (bucketCheckLoading) ...[
              const SizedBox(height: 12),
              const LinearProgressIndicator(),
              const SizedBox(height: 7),
              Text(context.l10n.checkingConfiguredBucketAccessWithHeadbucket),
            ],
            if (app.instanceAdminBackupBucketAccessCheckError
                case final error?) ...[
              const SizedBox(height: 10),
              Semantics(
                label: context.l10n.unableToCheckBackupBucketAccess(error),
                liveRegion: true,
                child: Text(
                  error,
                  style: TextStyle(color: context.palette.red),
                ),
              ),
            ],
            if (app.instanceAdminBackupBucketAccessCheckNotice
                case final notice?) ...[
              const SizedBox(height: 10),
              Semantics(
                label: context.l10n.backupBucketAccessCheckResultNotice(notice),
                liveRegion: true,
                child: Text(
                  notice,
                  style: TextStyle(color: context.palette.lime),
                ),
              ),
            ],
            if (status != null) ...[
              const SizedBox(height: 10),
              AdminLine(
                label: context.l10n.remoteReplication,
                value: status.configured
                    ? context.l10n.adminConfigured
                    : context.l10n.notConfigured,
              ),
              if (status.configured)
                AdminLine(
                  label: context.l10n.copiesWaiting,
                  value: status.pendingCount.toString(),
                ),
              if (status.configured && attempt == null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(context.l10n.noRemoteCopyAttemptRecordedYet),
                ),
              if (attempt case final value?) ...[
                AdminLine(
                  label: context.l10n.latestCopy,
                  value: _backupReplicationStateLabel(value.state),
                ),
                AdminLine(
                  label: context.l10n.attemptedAt,
                  value: adminDate(context, value.attemptedAt, time: true),
                ),
                if (value.archiveBytes case final bytes?)
                  AdminLine(
                    label: context.l10n.encryptedArchiveBytes,
                    value: adminBytes(bytes),
                  ),
                if (value.failureCategory case final category?)
                  AdminLine(
                    label: context.l10n.failureCategory,
                    value: _backupReplicationFailureLabel(category),
                  ),
              ],
            ],
            const SizedBox(height: 10),
            SettingsActions(
              children: [
                OutlinedButton.icon(
                  key: const ValueKey('admin-backup-replication-refresh'),
                  onPressed: controlsBusy
                      ? null
                      : () => unawaited(
                          app.loadInstanceAdminBackupReplicationStatus(),
                        ),
                  icon: const Icon(Icons.refresh_rounded),
                  label: Text(
                    status == null
                        ? context.l10n.loadReplicationStatus
                        : context.l10n.refreshReplicationStatus,
                  ),
                ),
                OutlinedButton.icon(
                  key: const ValueKey('admin-backup-replication-preflight'),
                  onPressed: controlsBusy
                      ? null
                      : () => unawaited(
                          app.checkInstanceAdminBackupBucketAccess(),
                        ),
                  icon: bucketCheckLoading
                      ? const SizedBox(
                          width: 17,
                          height: 17,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.fact_check_outlined),
                  label: Text(context.l10n.checkBucketAccess),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

String _backupReplicationStateLabel(String state) => switch (state) {
  'pending_archive' => currentL10n.preparingLocalEncryptedArchive,
  'pending' => currentL10n.waitingForRemoteCopy,
  'running' => currentL10n.copyingEncryptedArchive,
  'retry_wait' => currentL10n.retryScheduled,
  'succeeded' => currentL10n.remoteCopyVerified,
  'interrupted' => currentL10n.interruptedRetryPending,
  'failed' => currentL10n.needsOperatorAttention,
  _ => currentL10n.unknown,
};

String _backupReplicationFailureLabel(String category) => switch (category) {
  'archive_unavailable' => currentL10n.localEncryptedArchiveUnavailable,
  'credentials_invalid' => currentL10n.remoteCredentialsUnavailable,
  'remote_unavailable' => currentL10n.remoteStorageUnavailable,
  'remote_integrity_mismatch' => currentL10n.remoteArchiveIntegrityMismatch,
  'replication_failed' => currentL10n.remoteCopyFailed,
  _ => currentL10n.remoteCopyFailed,
};

class _InstanceAdminBackupScheduleCard extends StatefulWidget {
  const _InstanceAdminBackupScheduleCard({required this.app});

  final AppController app;

  @override
  State<_InstanceAdminBackupScheduleCard> createState() =>
      _InstanceAdminBackupScheduleCardState();
}

class _InstanceAdminBackupScheduleCardState
    extends State<_InstanceAdminBackupScheduleCard> {
  late final TextEditingController _intervalController;
  InstanceAdminBackupSchedule? _observedSchedule;
  bool _enabled = false;
  String? _intervalError;

  @override
  void initState() {
    super.initState();
    _intervalController = TextEditingController(text: '24');
    _observedSchedule = widget.app.instanceAdminBackupSchedule;
    _applySchedule(_observedSchedule);
    widget.app.addListener(_syncScheduleDraft);
  }

  @override
  void didUpdateWidget(covariant _InstanceAdminBackupScheduleCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.app != widget.app) {
      oldWidget.app.removeListener(_syncScheduleDraft);
      _observedSchedule = widget.app.instanceAdminBackupSchedule;
      _applySchedule(_observedSchedule);
      widget.app.addListener(_syncScheduleDraft);
    }
  }

  @override
  void dispose() {
    widget.app.removeListener(_syncScheduleDraft);
    _intervalController.dispose();
    super.dispose();
  }

  void _syncScheduleDraft() {
    final schedule = widget.app.instanceAdminBackupSchedule;
    if (identical(schedule, _observedSchedule)) return;
    _observedSchedule = schedule;
    _applySchedule(schedule);
  }

  void _applySchedule(InstanceAdminBackupSchedule? schedule) {
    final interval = schedule?.intervalHours;
    _enabled = interval != null;
    _intervalController.text = interval?.toString() ?? '24';
    _intervalError = null;
  }

  Future<void> _save() async {
    final schedule = widget.app.instanceAdminBackupSchedule;
    if (schedule == null) return;
    int? intervalHours;
    if (_enabled) {
      intervalHours = int.tryParse(_intervalController.text.trim());
      if (intervalHours == null || intervalHours < 1 || intervalHours > 720) {
        setState(() {
          _intervalError = context.l10n.enterAWholeNumberFrom1;
        });
        return;
      }
    }
    setState(() => _intervalError = null);
    await widget.app.saveInstanceAdminBackupSchedule(intervalHours);
  }

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    final schedule = app.instanceAdminBackupSchedule;
    final busy =
        app.instanceAdminBackupScheduleLoading ||
        app.instanceAdminBackupScheduleSaving;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(17),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.l10n.scheduledEncryptedBackups,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            if (app.instanceAdminBackupScheduleLoading) ...[
              const SizedBox(height: 12),
              const LinearProgressIndicator(),
              const SizedBox(height: 7),
              Text(context.l10n.loadingBackupSchedule),
            ],
            if (app.instanceAdminBackupScheduleError case final error?) ...[
              const SizedBox(height: 12),
              Semantics(
                label: context.l10n.unableToLoadScheduledBackupsError(error),
                liveRegion: true,
                child: Text(
                  error,
                  style: TextStyle(color: context.palette.red),
                ),
              ),
            ],
            if (schedule case final value?) ...[
              const SizedBox(height: 10),
              Semantics(
                label: value.backupConfigured
                    ? context.l10n.serverBackupConfigurationReady
                    : context.l10n.serverBackupConfigurationNotReady,
                child: Row(
                  children: [
                    Icon(
                      value.backupConfigured
                          ? Icons.check_circle_outline_rounded
                          : Icons.info_outline_rounded,
                      size: 18,
                      color: value.backupConfigured
                          ? context.palette.lime
                          : context.palette.orange,
                    ),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        value.backupConfigured
                            ? context.l10n.serverBackupConfigurationReady
                            : context.l10n.serverBackupConfigurationNotReady,
                      ),
                    ),
                  ],
                ),
              ),
              if (!value.backupConfigured) ...[
                const SizedBox(height: 5),
                Text(
                  context.l10n.askTheServerOperatorToConfigure,
                  style: TextStyle(color: context.palette.muted, fontSize: 12),
                ),
              ],
              appSwitchListTile(
                context,
                key: const ValueKey('admin-backup-schedule-enabled'),
                contentPadding: EdgeInsets.zero,
                title: Text(context.l10n.enableScheduledBackups),
                value: _enabled,
                onChanged: busy || (!value.backupConfigured && !_enabled)
                    ? null
                    : (enabled) => setState(() {
                        _enabled = enabled;
                        _intervalError = null;
                      }),
              ),
              if (_enabled)
                Padding(
                  padding: const EdgeInsets.only(top: 10, bottom: 8),
                  child: TextField(
                    key: const ValueKey('admin-backup-schedule-interval'),
                    controller: _intervalController,
                    enabled: value.backupConfigured && !busy,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    decoration: InputDecoration(
                      labelText: context.l10n.intervalInHours,
                      hintText: context.l10n.wholeHoursFrom1To720,
                      errorText: _intervalError,
                    ),
                  ),
                ),
              AdminLine(
                label: context.l10n.nextRun,
                value: !value.enabled
                    ? context.l10n.disabled
                    : value.nextRunAt == null
                    ? context.l10n.notScheduledYet
                    : adminDate(context, value.nextRunAt!, time: true),
              ),
              if (value.lastRun case final run?) ...[
                AdminLine(
                  label: context.l10n.lastRunStatus,
                  value: _scheduledBackupStatusLabel(run.status),
                ),
                AdminLine(
                  label: context.l10n.scheduledFor,
                  value: adminDate(context, run.scheduledFor, time: true),
                ),
                AdminLine(
                  label: context.l10n.startedAt,
                  value: adminDate(context, run.startedAt, time: true),
                ),
                if (run.finishedAt case final finishedAt?)
                  AdminLine(
                    label: context.l10n.finishedAt,
                    value: adminDate(context, finishedAt, time: true),
                  ),
                if (run.archiveBytes case final bytes?)
                  AdminLine(
                    label: context.l10n.archiveBytes,
                    value: adminBytes(bytes),
                  ),
                if (run.migrationVersion case final version?)
                  AdminLine(
                    label: context.l10n.migrationVersion,
                    value: version.toString(),
                  ),
              ] else
                AdminLine(
                  label: context.l10n.lastRun,
                  value: context.l10n.noScheduledBackupRunsRecorded,
                ),
              if (app.instanceAdminBackupScheduleSaveError
                  case final error?) ...[
                const SizedBox(height: 8),
                Semantics(
                  label: context.l10n.unableToSaveScheduledBackupsError(error),
                  liveRegion: true,
                  child: Text(
                    error,
                    style: TextStyle(color: context.palette.red),
                  ),
                ),
              ],
              if (app.instanceAdminBackupScheduleNotice case final notice?) ...[
                const SizedBox(height: 8),
                Semantics(
                  label: notice,
                  liveRegion: true,
                  child: Text(
                    notice,
                    style: TextStyle(color: context.palette.lime),
                  ),
                ),
              ],
              const SizedBox(height: 8),
              FilledButton.icon(
                key: const ValueKey('admin-backup-schedule-save'),
                onPressed: busy ? null : _save,
                icon: app.instanceAdminBackupScheduleSaving
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.save_outlined),
                label: Text(
                  app.instanceAdminBackupScheduleSaving
                      ? context.l10n.saving
                      : context.l10n.saveSchedule,
                ),
              ),
            ],
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: busy
                  ? null
                  : () => unawaited(app.loadInstanceAdminBackupSchedule()),
              icon: const Icon(Icons.refresh_rounded),
              label: Text(
                schedule == null
                    ? context.l10n.loadBackupSchedule
                    : context.l10n.refreshSchedule,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _InstanceAdminRestoreStageCard extends StatefulWidget {
  const _InstanceAdminRestoreStageCard({required this.app});

  final AppController app;

  @override
  State<_InstanceAdminRestoreStageCard> createState() =>
      _InstanceAdminRestoreStageCardState();
}

class _InstanceAdminRestoreStageCardState
    extends State<_InstanceAdminRestoreStageCard> {
  String? _selectedArchiveId;
  String? _selectedArchiveSource;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final app = widget.app;
      if (mounted &&
          app.isInstanceAdmin &&
          app.adminMaintenanceJobsPage == null &&
          !app.adminMaintenanceJobsLoading) {
        unawaited(app.loadAdminMaintenanceJobs(offset: 0));
      }
    });
  }

  Future<void> _confirmAndStart() async {
    final archiveId = _selectedArchiveId;
    final archiveSource = _selectedArchiveSource;
    if (archiveId == null || archiveSource == null) return;
    final restoreReplicaSupported =
        widget.app.adminMaintenanceJobsPage?.supportedActions.contains(
          'restore_replica',
        ) ==
        true;
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.prepareIsolatedRestoreCopy2),
        content: Text(
          restoreReplicaSupported
              ? context.l10n.theServiceStaysOnlineWhileIt2
              : context.l10n.theServiceStaysOnlineWhileIt,
        ),
        actions: [
          TextButton(
            key: const ValueKey('admin-restore-cancel'),
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(context.l10n.cancel2),
          ),
          FilledButton(
            key: const ValueKey('admin-restore-confirm'),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(context.l10n.prepareIsolatedCopy),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    await widget.app.startAdminRestoreStage(
      archiveId: archiveId,
      archiveSource: archiveSource,
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    final jobsPage = app.adminMaintenanceJobsPage;
    final restoreSupported =
        jobsPage?.supportedActions.contains('restore') == true;
    final restoreJob =
        app.adminRestoreJob ??
        jobsPage?.jobs.where((item) => item.isRestore).firstOrNull;
    if (!restoreSupported && restoreJob == null) {
      return const SizedBox.shrink();
    }
    final restoreReplicaSupported =
        restoreSupported &&
        jobsPage?.supportedActions.contains('restore_replica') == true;
    final page = app.adminRestoreSourcesPage;
    final sources =
        page?.sources
            .where(
              (source) => source.source != 'replica' || restoreReplicaSupported,
            )
            .toList(growable: false) ??
        const <InstanceAdminRestoreSource>[];
    final busy = app.adminRestoreSourcesLoading || app.adminRestoreSubmitting;
    final selectedArchiveId = _selectedArchiveId;
    final selectedArchiveSource = _selectedArchiveSource;
    final selectedExists = sources.any(
      (source) =>
          source.archiveId == selectedArchiveId &&
          source.source == selectedArchiveSource,
    );
    final canRetry =
        selectedArchiveId != null &&
        selectedArchiveSource != null &&
        app.canRetryAdminRestoreFor(selectedArchiveId, selectedArchiveSource);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(17),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.l10n.prepareIsolatedRestoreCopy,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            if (!restoreSupported && restoreJob != null) ...[
              const SizedBox(height: 8),
              Text(
                context.l10n.thisServerIsNotCurrentlyAccepting,
                style: TextStyle(color: context.palette.muted),
              ),
            ],
            if (app.adminRestoreSourcesLoading) ...[
              const SizedBox(height: 12),
              const LinearProgressIndicator(),
              const SizedBox(height: 7),
              Text(context.l10n.loadingEncryptedArchiveSources),
            ],
            if (app.adminRestoreSourcesError case final error?) ...[
              const SizedBox(height: 10),
              Semantics(
                label: context.l10n.unableToLoadRestoreSourcesError(error),
                liveRegion: true,
                child: Text(
                  error,
                  style: TextStyle(color: context.palette.red),
                ),
              ),
            ],
            if (page case final sourcePage?) ...[
              const SizedBox(height: 8),
              if (sources.isEmpty)
                Text(
                  context.l10n.noSupportedEncryptedArchivesAreAvailable,
                  style: TextStyle(color: context.palette.muted),
                )
              else ...[
                RadioGroup<String>(
                  groupValue:
                      selectedArchiveId == null || selectedArchiveSource == null
                      ? null
                      : '$selectedArchiveSource:$selectedArchiveId',
                  onChanged: (value) {
                    if (restoreSupported &&
                        !busy &&
                        restoreJob?.isActive != true) {
                      final source = sources
                          .where(
                            (item) =>
                                '${item.source}:${item.archiveId}' == value,
                          )
                          .firstOrNull;
                      setState(() {
                        _selectedArchiveId = source?.archiveId;
                        _selectedArchiveSource = source?.source;
                      });
                    }
                  },
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: sources
                        .map((source) {
                          final selected =
                              source.archiveId == selectedArchiveId &&
                              source.source == selectedArchiveSource;
                          final origin = source.origin == 'scheduled'
                              ? context.l10n.adminArchiveScheduled
                              : context.l10n.adminArchiveManual;
                          final sourceLabel = source.source == 'replica'
                              ? context.l10n.remoteReplica
                              : context.l10n.localArchive;
                          final createdAt = adminDate(
                            context,
                            source.createdAt,
                            time: true,
                          );
                          return RadioListTile<String>(
                            key: ValueKey(
                              'admin-restore-source-option-${source.source}-${source.archiveId}',
                            ),
                            contentPadding: EdgeInsets.zero,
                            dense: true,
                            value: '${source.source}:${source.archiveId}',
                            enabled:
                                restoreSupported &&
                                !busy &&
                                restoreJob?.isActive != true,
                            // The source UUID is an internal selection value and is
                            // intentionally omitted from the visible label.
                            title: Text(
                              '$sourceLabel · $origin · $createdAt · ${adminBytes(source.archiveBytes)}',
                            ),
                            subtitle: Text(
                              selected
                                  ? context.l10n.selectedArchive
                                  : context.l10n.encryptedArchive,
                              style: TextStyle(color: context.palette.muted),
                            ),
                          );
                        })
                        .toList(growable: false),
                  ),
                ),
              ],
              if (sourcePage.total > sourcePage.limit) ...[
                const SizedBox(height: 4),
                Wrap(
                  spacing: 7,
                  runSpacing: 7,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      restoreReplicaSupported
                          ? context.l10n.showingValuevalueValuevalue2OfTotal(
                              sourcePage.offset + 1,
                              sourcePage.offset + sourcePage.sources.length,
                              sourcePage.total,
                            )
                          : context.l10n.showingCountLocalArchivesOnThis(
                              sources.length,
                            ),
                      style: TextStyle(
                        fontSize: 12,
                        color: context.palette.muted,
                      ),
                    ),
                    OutlinedButton(
                      key: const ValueKey('admin-restore-source-previous'),
                      onPressed: busy || !sourcePage.hasPrevious
                          ? null
                          : () => unawaited(
                              app.loadAdminRestoreSources(
                                offset: (sourcePage.offset - sourcePage.limit)
                                    .clamp(0, 1000000)
                                    .toInt(),
                              ),
                            ),
                      child: Text(context.l10n.previous),
                    ),
                    OutlinedButton(
                      key: const ValueKey('admin-restore-source-next'),
                      onPressed: busy || !sourcePage.hasNext
                          ? null
                          : () => unawaited(
                              app.loadAdminRestoreSources(
                                offset: sourcePage.offset + sourcePage.limit,
                              ),
                            ),
                      child: Text(context.l10n.next),
                    ),
                  ],
                ),
              ],
            ],
            if (app.adminRestoreError case final error?) ...[
              const SizedBox(height: 9),
              Semantics(
                label: context.l10n.unableToPrepareIsolatedRestoreCopy(error),
                liveRegion: true,
                child: Text(
                  error,
                  style: TextStyle(color: context.palette.red),
                ),
              ),
              if (canRetry && restoreSupported) ...[
                const SizedBox(height: 7),
                OutlinedButton.icon(
                  key: const ValueKey('admin-restore-retry'),
                  onPressed: app.adminRestoreSubmitting
                      ? null
                      : () => unawaited(
                          app.startAdminRestoreStage(
                            archiveId: selectedArchiveId,
                            archiveSource: selectedArchiveSource,
                          ),
                        ),
                  icon: const Icon(Icons.restart_alt_rounded),
                  label: Text(context.l10n.retryRequestSafely),
                ),
              ],
            ],
            if (app.adminRestorePollingError case final error?) ...[
              const SizedBox(height: 9),
              Semantics(
                label: context.l10n.unableToRefreshRestoreStageStatus(error),
                liveRegion: true,
                child: Text(
                  error,
                  style: TextStyle(color: context.palette.orange),
                ),
              ),
            ],
            if (app.adminRestoreNotice case final notice?) ...[
              const SizedBox(height: 9),
              Semantics(
                label: notice,
                liveRegion: true,
                child: Text(
                  notice,
                  style: TextStyle(color: context.palette.lime),
                ),
              ),
            ],
            if (restoreJob case final stageJob?) ...[
              const SizedBox(height: 22),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      context.l10n.restoreStagingAdminrestorejobstatuslabel(
                        _adminRestoreJobStatusLabel(stageJob),
                      ),
                      key: const ValueKey('admin-restore-job-status'),
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                  if (app.adminRestorePolling)
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                ],
              ),
              if (stageJob.isActive) ...[
                const SizedBox(height: 10),
                const LinearProgressIndicator(),
              ],
              const SizedBox(height: 8),
              AdminLine(
                label: context.l10n.stageId,
                value: stageJob.jobId,
                id: true,
              ),
              AdminLine(
                label: context.l10n.requestedAt,
                value: adminDate(context, stageJob.requestedAt, time: true),
              ),
              if (restoreSupported || stageJob.isActive)
                OutlinedButton.icon(
                  key: const ValueKey('admin-restore-status-refresh'),
                  onPressed:
                      app.adminRestorePolling || app.adminRestoreSourcesLoading
                      ? null
                      : () => unawaited(app.refreshAdminRestoreStage()),
                  icon: const Icon(Icons.refresh_rounded),
                  label: Text(context.l10n.refreshRestoreStatus),
                ),
            ],
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  key: const ValueKey('admin-restore-submit'),
                  onPressed:
                      busy ||
                          !restoreSupported ||
                          !selectedExists ||
                          restoreJob?.isActive == true
                      ? null
                      : _confirmAndStart,
                  icon: app.adminRestoreSubmitting
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.restore_rounded),
                  label: Text(
                    app.adminRestoreSubmitting
                        ? context.l10n.adminSubmitting
                        : context.l10n.prepareIsolatedCopy,
                  ),
                ),
                if (restoreSupported)
                  OutlinedButton.icon(
                    key: const ValueKey('admin-restore-source-load'),
                    onPressed: busy || restoreJob?.isActive == true
                        ? null
                        : () =>
                              unawaited(app.loadAdminRestoreSources(offset: 0)),
                    icon: const Icon(Icons.refresh_rounded),
                    label: Text(
                      page == null
                          ? context.l10n.loadRestoreSources
                          : context.l10n.refreshRestoreSources,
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

String _adminRestoreJobStatusLabel(AdminMaintenanceJob job) {
  if (job.status == 'succeeded' ||
      (job.status == 'interrupted' &&
          const {
            'ready',
            'discarding',
            'discarded',
          }.contains(job.restoreStageStatus))) {
    return switch (job.restoreStageStatus) {
      'ready' => currentL10n.prepared,
      'discarding' => currentL10n.cleanupPending,
      'discarded' => currentL10n.discarded,
      'unverified' => currentL10n.unverified,
      _ => currentL10n.unverified,
    };
  }
  return switch (job.status) {
    'queued' => currentL10n.queued,
    'running' => currentL10n.preparingIsolatedCopy,
    'failed' => currentL10n.failed2,
    'interrupted' => currentL10n.interrupted,
    _ => currentL10n.unknown,
  };
}

String _scheduledBackupStatusLabel(String status) => switch (status) {
  'running' => currentL10n.running,
  'succeeded' => currentL10n.succeeded2,
  'failed' => currentL10n.failed2,
  'interrupted' => currentL10n.interrupted,
  _ => currentL10n.unknown,
};

class _AdminMaintenanceJobsCard extends StatelessWidget {
  const _AdminMaintenanceJobsCard({required this.app});

  final AppController app;

  @override
  Widget build(BuildContext context) {
    final page = app.adminMaintenanceJobsPage;
    final active = page?.jobs.any((job) => job.isActive) ?? false;
    final supportedActions = page?.supportedActions ?? const <String>[];
    final backupSupported = supportedActions.contains('backup');
    return AdminCard(
      title: context.l10n.instanceJobs,
      actions: [
        AdminRefreshButton(
          tooltip: page == null
              ? context.l10n.loadInstanceJobs
              : context.l10n.refreshInstanceJobs,
          busy: app.adminMaintenanceJobsLoading,
          onPressed: () => unawaited(app.refreshAdminMaintenanceJobs()),
        ),
      ],
      children: [
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.icon(
              onPressed:
                  app.adminMaintenanceJobSubmitting ||
                      app.adminBackupJobSubmitting ||
                      active
                  ? null
                  : () => unawaited(app.runAdminMaintenance()),
              icon: app.adminMaintenanceJobSubmitting
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.cleaning_services_rounded),
              label: Text(
                app.adminMaintenanceJobSubmitting
                    ? context.l10n.adminSubmitting
                    : context.l10n.runMaintenanceNow,
              ),
            ),
            if (backupSupported)
              FilledButton.tonalIcon(
                onPressed:
                    app.adminMaintenanceJobSubmitting ||
                        app.adminBackupJobSubmitting ||
                        active
                    ? null
                    : () => unawaited(app.runAdminBackup()),
                icon: app.adminBackupJobSubmitting
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.backup_outlined),
                label: Text(
                  app.adminBackupJobSubmitting
                      ? context.l10n.submittingBackup
                      : context.l10n.runEncryptedBackup,
                ),
              ),
          ],
        ),
        if (app.adminMaintenanceJobsNotice case final notice?) ...[
          const SizedBox(height: 9),
          Semantics(
            label: context.l10n.instanceMaintenanceJobSubmitted,
            child: Text(notice, style: TextStyle(color: context.palette.lime)),
          ),
        ],
        if (app.adminBackupJobNotice case final notice?) ...[
          const SizedBox(height: 9),
          Semantics(
            label: context.l10n.encryptedBackupJobSubmitted,
            child: Text(notice, style: TextStyle(color: context.palette.lime)),
          ),
        ],
        if (app.adminBackupJobError case final error?) ...[
          const SizedBox(height: 9),
          Semantics(
            label: context.l10n.couldntSubmitTheEncryptedBackupJob,
            child: Text(
              context.l10n.couldntSubmitTheEncryptedBackupJob2(error),
              style: TextStyle(color: context.palette.red),
            ),
          ),
          const SizedBox(height: 7),
          OutlinedButton.icon(
            onPressed: app.adminBackupJobSubmitting
                ? null
                : () => unawaited(app.runAdminBackup()),
            icon: const Icon(Icons.restart_alt_rounded),
            label: Text(
              app.canRetryAdminBackupSubmission
                  ? context.l10n.retryBackupRequestSafely
                  : context.l10n.submitBackupRequest,
            ),
          ),
        ],
        if (app.adminRestoreStageDiscardError case final error?) ...[
          const SizedBox(height: 9),
          Semantics(
            label: context.l10n.unableToDiscardIsolatedRestoreCopy(error),
            liveRegion: true,
            child: Text(error, style: TextStyle(color: context.palette.red)),
          ),
          if (app.adminRestoreStageDiscardRetryJobId case final jobId?)
            OutlinedButton.icon(
              key: const ValueKey('admin-restore-stage-discard-retry'),
              onPressed: app.adminRestoreStageDiscardingJobId != null
                  ? null
                  : () => unawaited(app.discardAdminRestoreStage(jobId)),
              icon: const Icon(Icons.restart_alt_rounded),
              label: Text(context.l10n.retryDiscardSafely),
            ),
        ],
        if (app.adminRestoreStageDiscardNotice case final notice?) ...[
          const SizedBox(height: 9),
          Semantics(
            label: notice,
            liveRegion: true,
            child: Text(notice, style: TextStyle(color: context.palette.lime)),
          ),
        ],
        if (app.adminMaintenanceJobsError case final error?) ...[
          const SizedBox(height: 9),
          Semantics(
            label: context.l10n.couldntReadOrSubmitInstanceJobs,
            child: Text(
              context.l10n.couldntReadOrSubmitInstanceJobs2(error),
              style: TextStyle(color: context.palette.red),
            ),
          ),
          const SizedBox(height: 7),
          OutlinedButton.icon(
            onPressed: app.adminMaintenanceJobSubmitting
                ? null
                : () => unawaited(
                    !app.canRetryAdminMaintenanceSubmission
                        ? app.refreshAdminMaintenanceJobs()
                        : app.runAdminMaintenance(),
                  ),
            icon: const Icon(Icons.restart_alt_rounded),
            label: Text(
              !app.canRetryAdminMaintenanceSubmission
                  ? context.l10n.reloadFirstPage
                  : context.l10n.retryRequestSafely,
            ),
          ),
        ] else if (app.adminMaintenanceJobsLoading && page == null) ...[
          const SizedBox(height: 12),
          const LinearProgressIndicator(),
          const SizedBox(height: 8),
          Text(context.l10n.readingInstanceJobs),
        ] else if (page case final value?) ...[
          if (value.jobs.isEmpty) ...[
            const SizedBox(height: 14),
            Text(
              context.l10n.noInstanceJobs,
              style: TextStyle(color: context.palette.muted, fontSize: 12),
            ),
          ] else ...[
            const SizedBox(height: 12),
            Text(
              context.l10n.showingValuevalueValuevalue2OfTotal(
                value.offset + 1,
                value.offset + value.jobs.length,
                value.total,
              ),
              style: TextStyle(fontSize: 12, color: context.palette.muted),
            ),
            const SizedBox(height: 12),
            AdminTable(
              columns: [
                AdminColumn(context.l10n.adminColumnType, flex: 2),
                AdminColumn(context.l10n.adminUsersColumnStatus, width: 110),
                AdminColumn(context.l10n.result, flex: 3),
                AdminColumn(context.l10n.requestedAt, width: 150),
              ],
              rows: [
                for (final job in value.jobs)
                  _adminMaintenanceJobRow(context, app, job),
              ],
            ),
          ],
          AdminPager(
            hasPrevious: value.hasPrevious,
            hasNext: value.hasNext,
            onPrevious: app.adminMaintenanceJobsLoading
                ? null
                : () => unawaited(app.previousAdminMaintenanceJobsPage()),
            onNext: app.adminMaintenanceJobsLoading
                ? null
                : () => unawaited(app.nextAdminMaintenanceJobsPage()),
          ),
        ],
      ],
    );
  }
}

String _adminMaintenanceJobTitle(
  AppLocalizations l10n,
  AdminMaintenanceJob job,
) => job.isRestore
    ? l10n.restoreStaging
    : job.isBackup
    ? l10n.encryptedBackup
    : l10n.maintenance;

String? _adminMaintenanceJobResult(
  AppLocalizations l10n,
  AdminMaintenanceJob job,
) => switch ((job.action, job.resultCode)) {
  ('backup', 'completed') => l10n.adminJobBackupCompleted,
  ('backup', 'backup_failed') => l10n.adminJobBackupFailed,
  ('backup', 'interrupted') => l10n.adminJobBackupInterrupted,
  ('restore', 'completed') => l10n.adminJobRestorePrepared,
  ('restore', 'restore_failed') => l10n.adminJobRestoreFailed,
  ('restore', 'interrupted') =>
    job.restoreStageStatus == 'ready'
        ? l10n.adminJobRestorePreparedStatusInterrupted
        : l10n.adminJobRestoreInterrupted,
  ('maintenance', 'maintenance_failed') => l10n.adminJobMaintenanceFailed,
  ('maintenance', 'interrupted') => l10n.adminJobMaintenanceInterrupted,
  (_, final code?) => l10n.adminJobResultCode(code),
  _ => null,
};

Widget _adminMaintenanceJobStatus(
  BuildContext context,
  AdminMaintenanceJob job,
) => StatusChip(
  label: switch (job.status) {
    'queued' => context.l10n.queued,
    'running' => context.l10n.running,
    'succeeded' => context.l10n.succeeded2,
    'failed' => context.l10n.failed2,
    'interrupted' => context.l10n.interrupted,
    _ => job.status,
  },
  tone: switch (job.status) {
    'succeeded' => context.palette.lime,
    'failed' => context.palette.red,
    'interrupted' => context.palette.orange,
    _ => context.palette.muted,
  },
);

AdminRow _adminMaintenanceJobRow(
  BuildContext context,
  AppController app,
  AdminMaintenanceJob job,
) {
  final l10n = context.l10n;
  final title = _adminMaintenanceJobTitle(l10n, job);
  final result = _adminMaintenanceJobResult(l10n, job) ?? '—';
  final requested = adminDate(context, job.requestedAt, time: true);
  final stageActionLabel = switch (job.restoreStageStatus) {
    'ready' => l10n.discardIsolatedCopy,
    'discarding' => l10n.retryDiscard,
    'unverified' => l10n.verifyAndDiscard,
    _ => null,
  };
  final discardable =
      job.isRestore &&
      app.adminMaintenanceJobsPage?.supportedActions.contains(
            'restore_stage_discard',
          ) ==
          true &&
      (job.status == 'succeeded' ||
          (job.status == 'interrupted' &&
              const {
                'ready',
                'discarding',
              }.contains(job.restoreStageStatus))) &&
      stageActionLabel != null;
  return AdminRow(
    key: ValueKey('admin_job_${job.jobId}'),
    onTap: () => unawaited(
      showAdminDetails(
        context: context,
        app: app,
        title: l10n.adminJobDetails,
        allowed: () => app.page == WorkspacePage.admin && app.isInstanceAdmin,
        builder: (context) => _AdminMaintenanceJobDetails(
          app: app,
          job:
              app.adminMaintenanceJobsPage?.jobs
                  .where((item) => item.jobId == job.jobId)
                  .firstOrNull ??
              job,
        ),
      ),
    ),
    action: !discardable
        ? null
        : app.adminRestoreStageDiscardingJobId == job.jobId
        ? const Center(
            child: SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          )
        : IconButton(
            key: ValueKey('admin-restore-stage-discard-${job.jobId}'),
            tooltip: stageActionLabel,
            onPressed: app.adminRestoreStageDiscardingJobId != null
                ? null
                : () => unawaited(
                    _confirmDiscardRestoreStage(context, app, job.jobId),
                  ),
            icon: const Icon(Icons.delete_outline_rounded),
          ),
    cells: [
      adminCellTitle(title),
      _adminMaintenanceJobStatus(context, job),
      adminCell(context, result),
      adminCell(context, requested, muted: true),
    ],
    compact: [
      adminCellTitle(title),
      const SizedBox(height: 5),
      _adminMaintenanceJobStatus(context, job),
      const SizedBox(height: 5),
      adminCell(context, result),
      adminCell(context, requested, muted: true),
    ],
  );
}

Future<void> _confirmDiscardRestoreStage(
  BuildContext context,
  AppController app,
  String jobId,
) async {
  final confirmed = await showAppDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(context.l10n.discardIsolatedRestoreCopy),
      content: Text(context.l10n.theServerFirstValidatesThatThis),
      actions: [
        TextButton(
          key: const ValueKey('admin-restore-stage-discard-cancel'),
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(context.l10n.cancel2),
        ),
        FilledButton(
          key: const ValueKey('admin-restore-stage-discard-confirm'),
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(context.l10n.discardIsolatedCopy),
        ),
      ],
    ),
  );
  if (context.mounted && confirmed == true) {
    await app.discardAdminRestoreStage(jobId);
  }
}

class _AdminMaintenanceJobDetails extends StatelessWidget {
  const _AdminMaintenanceJobDetails({required this.app, required this.job});

  final AppController app;
  final AdminMaintenanceJob job;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final replica =
        app.adminMaintenanceJobsPage?.supportedActions.contains(
          'restore_replica',
        ) ==
        true;
    final copy = switch (job.restoreStageStatus) {
      'ready' => l10n.prepared,
      'discarded' => l10n.discarded,
      'discarding' => l10n.cleanupPending,
      'unverified' => l10n.unverified,
      _ => null,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          _adminMaintenanceJobTitle(l10n, job),
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 6),
        _adminMaintenanceJobStatus(context, job),
        const SizedBox(height: 8),
        if (_adminMaintenanceJobResult(l10n, job) case final result?)
          AdminField(l10n.result, result),
        AdminField(
          l10n.requestedAt,
          adminDate(context, job.requestedAt, time: true),
        ),
        if (job.isRestore && (job.archiveSource != 'replica' || replica))
          AdminField(
            l10n.source,
            job.archiveSource == 'replica'
                ? l10n.remoteReplica
                : l10n.localArchive,
          ),
        if (job.isRestore && copy != null)
          AdminField(l10n.adminIsolatedCopy, copy),
        AdminField('ID', job.jobId, id: true),
      ],
    );
  }
}
