import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../api/api_client.dart';
import '../domain/canonical_uuid.dart';
import '../l10n/l10n.dart';
import 'admin_session.dart';

const _uuid = Uuid();

mixin AdminJobs on AdminSession {
  Duration get adminRestorePollIntervalForTesting;
  int get adminRestorePollMaxAttemptsForTesting;

  static const int adminMaintenanceJobsPageSize = 50;
  AdminMaintenanceJobsPage? adminMaintenanceJobsPage;
  bool adminMaintenanceJobsLoading = false;
  bool adminMaintenanceJobSubmitting = false;
  bool adminBackupJobSubmitting = false;
  String? adminMaintenanceJobsError;
  String? adminMaintenanceJobsNotice;
  String? adminBackupJobError;
  String? adminBackupJobNotice;
  String? _adminMaintenanceRetryRequestId;
  String? _adminBackupRetryRequestId;
  int _adminMaintenanceJobsRequestGeneration = 0;
  static const int adminRestoreSourcePageSize = 50;
  InstanceAdminRestoreSourcesPage? adminRestoreSourcesPage;
  bool adminRestoreSourcesLoading = false;
  String? adminRestoreSourcesError;
  AdminMaintenanceJob? adminRestoreJob;
  bool adminRestoreSubmitting = false;
  bool adminRestorePolling = false;
  String? adminRestoreError;
  String? adminRestoreNotice;
  String? adminRestorePollingError;
  String? adminRestoreStageDiscardingJobId;
  String? adminRestoreStageDiscardError;
  String? adminRestoreStageDiscardNotice;
  String? _adminRestoreRetryRequestId;
  String? _adminRestoreRetryArchiveId;
  String? _adminRestoreRetryArchiveSource;
  String? _adminRestoreStageDiscardRetryJobId;
  String? _adminRestoreStageDiscardRetryRequestId;
  int _adminRestoreSourcesRequestGeneration = 0;
  int _adminRestorePollingGeneration = 0;
  int _adminRestorePollAttempts = 0;
  bool _adminRestorePollRequestInFlight = false;
  Timer? _adminRestorePollTimer;
  bool get canRetryAdminMaintenanceSubmission =>
      _adminMaintenanceRetryRequestId != null;
  bool get canRetryAdminBackupSubmission => _adminBackupRetryRequestId != null;

  Future<void> loadAdminMaintenanceJobs({int? offset}) async {
    if (!isInstanceAdmin) {
      _resetAdminMaintenanceJobs();
      adminMaintenanceJobsError =
          currentL10n.theCurrentAccountDoesntHaveInstance;
      notifyListeners();
      return;
    }
    if (offset != null && offset < 0) {
      throw ArgumentError.value(
        offset,
        'offset',
        currentL10n.mustNotBeNegative,
      );
    }
    final client = api;
    if (client == null) {
      adminMaintenanceJobsError = currentL10n.connectToTheServerFirst;
      notifyListeners();
      return;
    }
    final requestedOffset = offset ?? adminMaintenanceJobsPage?.offset ?? 0;
    final requestGeneration = ++_adminMaintenanceJobsRequestGeneration;
    adminMaintenanceJobsLoading = true;
    adminMaintenanceJobsError = null;
    notifyListeners();
    try {
      var page = await client.adminMaintenanceJobs(
        limit: adminMaintenanceJobsPageSize,
        offset: requestedOffset,
      );
      if (requestGeneration != _adminMaintenanceJobsRequestGeneration ||
          !isInstanceAdmin) {
        return;
      }
      if (page.limit != adminMaintenanceJobsPageSize ||
          page.offset != requestedOffset) {
        throw FormatException(
          currentL10n.invalidAdminMaintenancePaginationResponse,
        );
      }
      if (requestedOffset == 0) {
        final latestRestoreJob = page.jobs
            .where((item) => item.isRestore)
            .firstOrNull;
        if (latestRestoreJob != null) {
          final restoreJob = _mergeRestoreJobState(
            adminRestoreJob,
            latestRestoreJob,
          );
          adminRestoreJob = restoreJob;
          if (restoreJob.jobId != latestRestoreJob.jobId ||
              restoreJob != latestRestoreJob) {
            page = _replaceAdminRestoreJob(page, restoreJob);
          }
          if (restoreJob.isActive) {
            if (!adminRestorePolling) await _beginAdminRestorePolling();
          } else {
            _stopAdminRestorePolling();
            adminRestoreNotice = _adminRestoreTerminalNotice(restoreJob);
          }
        }
      }
      if (requestGeneration != _adminMaintenanceJobsRequestGeneration) return;
      adminMaintenanceJobsPage = page;
    } catch (error) {
      if (requestGeneration != _adminMaintenanceJobsRequestGeneration) return;
      adminMaintenanceJobsError = friendlyError(error);
    } finally {
      if (requestGeneration == _adminMaintenanceJobsRequestGeneration) {
        adminMaintenanceJobsLoading = false;
        notifyListeners();
      }
    }
  }

  Future<void> refreshAdminMaintenanceJobs() =>
      loadAdminMaintenanceJobs(offset: 0);

  Future<void> nextAdminMaintenanceJobsPage() async {
    final page = adminMaintenanceJobsPage;
    if (adminMaintenanceJobsLoading || page == null || !page.hasNext) return;
    await loadAdminMaintenanceJobs(offset: page.offset + page.limit);
  }

  Future<void> previousAdminMaintenanceJobsPage() async {
    final page = adminMaintenanceJobsPage;
    if (adminMaintenanceJobsLoading || page == null || !page.hasPrevious) {
      return;
    }
    final previousOffset = page.offset - page.limit;
    await loadAdminMaintenanceJobs(
      offset: previousOffset < 0 ? 0 : previousOffset,
    );
  }

  Future<bool> runAdminMaintenance() async {
    if (!isInstanceAdmin) {
      adminMaintenanceJobsError =
          currentL10n.theCurrentAccountDoesntHaveInstance;
      notifyListeners();
      return false;
    }
    final client = api;
    if (client == null) {
      adminMaintenanceJobsError = currentL10n.connectToTheServerFirst;
      notifyListeners();
      return false;
    }
    if (adminMaintenanceJobSubmitting || adminBackupJobSubmitting) return false;
    final requestId = _adminMaintenanceRetryRequestId ?? _uuid.v4();
    _adminMaintenanceRetryRequestId = requestId;
    adminMaintenanceJobSubmitting = true;
    adminMaintenanceJobsError = null;
    adminMaintenanceJobsNotice = null;
    final scope = adminScope;
    notifyListeners();
    try {
      await client.startAdminMaintenanceJob(requestId: requestId);
      if (scope != adminScope) return false;
      if (!isInstanceAdmin) return false;
      _adminMaintenanceRetryRequestId = null;
      adminMaintenanceJobsNotice =
          currentL10n.maintenanceJobSubmittedRefreshTheJob;
      await loadAdminMaintenanceJobs(offset: 0);
      if (scope != adminScope) return false;
      return true;
    } catch (error) {
      if (scope != adminScope) return false;
      adminMaintenanceJobsError = friendlyError(error);
      return false;
    } finally {
      if (scope == adminScope) {
        adminMaintenanceJobSubmitting = false;
        notifyListeners();
      }
    }
  }

  Future<bool> runAdminBackup() async {
    if (!isInstanceAdmin) {
      adminBackupJobError = currentL10n.theCurrentAccountDoesntHaveInstance;
      notifyListeners();
      return false;
    }
    final client = api;
    if (client == null) {
      adminBackupJobError = currentL10n.connectToTheServerFirst;
      notifyListeners();
      return false;
    }
    if (adminMaintenanceJobSubmitting || adminBackupJobSubmitting) {
      return false;
    }
    final requestId = _adminBackupRetryRequestId ?? _uuid.v4();
    _adminBackupRetryRequestId = requestId;
    adminBackupJobSubmitting = true;
    adminBackupJobError = null;
    adminBackupJobNotice = null;
    final scope = adminScope;
    notifyListeners();
    try {
      await client.startAdminBackupJob(requestId: requestId);
      if (scope != adminScope) return false;
      if (!isInstanceAdmin) return false;
      _adminBackupRetryRequestId = null;
      adminBackupJobNotice = currentL10n.encryptedBackupJobSubmittedItsStatus;
      await loadAdminMaintenanceJobs(offset: 0);
      if (scope != adminScope) return false;
      return true;
    } catch (error) {
      if (scope != adminScope) return false;
      adminBackupJobError =
          error is ApiException && error.code == 'BACKUP_NOT_CONFIGURED'
          ? currentL10n.theServerHasntConfiguredEncryptedBackups
          : friendlyError(error);
      return false;
    } finally {
      if (scope == adminScope) {
        adminBackupJobSubmitting = false;
        notifyListeners();
      }
    }
  }

  bool get canRetryAdminRestoreSubmission =>
      _adminRestoreRetryRequestId != null &&
      _adminRestoreRetryArchiveId != null &&
      _adminRestoreRetryArchiveSource != null;

  bool canRetryAdminRestoreFor(String archiveId, String archiveSource) =>
      _adminRestoreRetryRequestId != null &&
      _adminRestoreRetryArchiveId == archiveId &&
      _adminRestoreRetryArchiveSource == archiveSource;

  Future<void> loadAdminRestoreSources({int offset = 0}) async {
    if (!isInstanceAdmin) {
      _resetAdminRestoreStage();
      adminRestoreSourcesError =
          currentL10n.theCurrentAccountDoesntHaveInstance;
      notifyListeners();
      return;
    }
    if (offset < 0 || offset > 1000000) {
      throw ArgumentError.value(
        offset,
        'offset',
        currentL10n.mustBeBetween0And1000000,
      );
    }
    final client = api;
    if (client == null) {
      adminRestoreSourcesError = currentL10n.connectToTheServerFirst;
      notifyListeners();
      return;
    }
    final generation = ++_adminRestoreSourcesRequestGeneration;
    adminRestoreSourcesLoading = true;
    adminRestoreSourcesError = null;
    notifyListeners();
    try {
      final page = await client.instanceAdminRestoreSources(
        limit: adminRestoreSourcePageSize,
        offset: offset,
      );
      if (generation != _adminRestoreSourcesRequestGeneration ||
          !isInstanceAdmin) {
        return;
      }
      if (page.limit != adminRestoreSourcePageSize || page.offset != offset) {
        throw FormatException(currentL10n.invalidRestoreSourcePageResponse);
      }
      adminRestoreSourcesPage = page;
      if (offset == 0 && adminMaintenanceJobsPage == null) {
        await loadAdminMaintenanceJobs(offset: 0);
      }
    } catch (error) {
      if (generation != _adminRestoreSourcesRequestGeneration) return;
      adminRestoreSourcesError = _adminRestoreError(error, loading: true);
    } finally {
      if (generation == _adminRestoreSourcesRequestGeneration) {
        adminRestoreSourcesLoading = false;
        notifyListeners();
      }
    }
  }

  Future<bool> startAdminRestoreStage({
    required String archiveId,
    String archiveSource = 'local',
  }) async {
    if (!isInstanceAdmin) {
      adminRestoreError = currentL10n.theCurrentAccountDoesntHaveInstance;
      notifyListeners();
      return false;
    }
    if (!isCanonicalUuid(archiveId)) {
      adminRestoreError = currentL10n.theSelectedArchiveIsInvalidRefresh;
      notifyListeners();
      return false;
    }
    if (!const {'local', 'replica'}.contains(archiveSource)) {
      adminRestoreError = currentL10n.theSelectedArchiveSourceIsInvalid;
      notifyListeners();
      return false;
    }
    final client = api;
    if (client == null) {
      adminRestoreError = currentL10n.connectToTheServerFirst;
      notifyListeners();
      return false;
    }
    if (adminRestoreSubmitting || adminRestoreJob?.isActive == true) {
      return false;
    }
    final requestId =
        _adminRestoreRetryArchiveId == archiveId &&
            _adminRestoreRetryArchiveSource == archiveSource
        ? _adminRestoreRetryRequestId ?? _uuid.v4()
        : _uuid.v4();
    _adminRestoreRetryRequestId = requestId;
    _adminRestoreRetryArchiveId = archiveId;
    _adminRestoreRetryArchiveSource = archiveSource;
    adminRestoreSubmitting = true;
    adminRestoreError = null;
    adminRestorePollingError = null;
    adminRestoreNotice = null;
    final scope = adminScope;
    notifyListeners();
    try {
      final job = await client.startAdminRestoreJob(
        requestId: requestId,
        archiveId: archiveId,
        archiveSource: archiveSource,
      );
      if (scope != adminScope) return false;
      if (!isInstanceAdmin) return false;
      if (!job.isRestore ||
          job.archiveId != archiveId ||
          job.archiveSource != archiveSource) {
        throw FormatException(currentL10n.invalidRestoreJobReceipt);
      }
      _adminRestoreRetryRequestId = null;
      _adminRestoreRetryArchiveId = null;
      _adminRestoreRetryArchiveSource = null;
      adminRestoreJob = job;
      adminRestoreNotice = job.isActive
          ? currentL10n.theIsolatedRestoreCopyPreparationJob
          : _adminRestoreTerminalNotice(job);
      if (job.isActive) await _beginAdminRestorePolling();
      if (scope != adminScope) return false;
      return true;
    } catch (error) {
      if (scope != adminScope) return false;
      adminRestoreError = _adminRestoreError(error, submitting: true);
      return false;
    } finally {
      if (scope == adminScope) {
        adminRestoreSubmitting = false;
        notifyListeners();
      }
    }
  }

  Future<void> refreshAdminRestoreStage() async {
    final job = adminRestoreJob;
    if (!isInstanceAdmin || job == null || !job.isRestore) return;
    await _fetchAdminRestoreStage(
      job.jobId,
      _adminRestorePollingGeneration,
      manual: true,
    );
  }

  bool canRetryAdminRestoreStageDiscardFor(String restoreJobId) =>
      _adminRestoreStageDiscardRetryJobId == restoreJobId &&
      _adminRestoreStageDiscardRetryRequestId != null;

  String? get adminRestoreStageDiscardRetryJobId =>
      _adminRestoreStageDiscardRetryJobId;

  Future<bool> discardAdminRestoreStage(String restoreJobId) async {
    if (!isInstanceAdmin) {
      adminRestoreStageDiscardError =
          currentL10n.theCurrentAccountDoesntHaveInstance;
      notifyListeners();
      return false;
    }
    if (adminMaintenanceJobsPage?.supportedActions.contains(
          'restore_stage_discard',
        ) !=
        true) {
      adminRestoreStageDiscardError =
          currentL10n.theCurrentServerDoesntDeclareSupport;
      notifyListeners();
      return false;
    }
    if (!isCanonicalUuid(restoreJobId)) {
      adminRestoreStageDiscardError =
          currentL10n.theIsolatedRestoreCopyIsInvalid;
      notifyListeners();
      return false;
    }
    if (adminRestoreStageDiscardingJobId != null) return false;
    final job =
        adminMaintenanceJobsPage?.jobs
            .where((item) => item.jobId == restoreJobId)
            .firstOrNull ??
        (adminRestoreJob?.jobId == restoreJobId ? adminRestoreJob : null);
    if (job == null ||
        !job.isRestore ||
        !(job.status == 'succeeded' || job.status == 'interrupted') ||
        !const {
          'ready',
          'discarding',
          'unverified',
        }.contains(job.restoreStageStatus)) {
      adminRestoreStageDiscardError =
          currentL10n.onlyIsolatedRestoreCopiesInThe;
      notifyListeners();
      return false;
    }
    final client = api;
    if (client == null) {
      adminRestoreStageDiscardError = currentL10n.connectToTheServerFirst;
      notifyListeners();
      return false;
    }
    final requestId = _adminRestoreStageDiscardRetryJobId == restoreJobId
        ? _adminRestoreStageDiscardRetryRequestId ?? _uuid.v4()
        : _uuid.v4();
    _adminRestoreStageDiscardRetryJobId = restoreJobId;
    _adminRestoreStageDiscardRetryRequestId = requestId;
    adminRestoreStageDiscardingJobId = restoreJobId;
    adminRestoreStageDiscardError = null;
    adminRestoreStageDiscardNotice = null;
    final scope = adminScope;
    notifyListeners();
    try {
      final result = await client.discardAdminRestoreStage(
        restoreJobId: restoreJobId,
        requestId: requestId,
      );
      if (scope != adminScope) return false;
      if (!isInstanceAdmin) return false;
      if (result.restoreJobId != restoreJobId) {
        throw FormatException(currentL10n.restoreStageResponseDidNotMatch);
      }
      _adminRestoreStageDiscardRetryJobId = null;
      _adminRestoreStageDiscardRetryRequestId = null;
      _setAdminRestoreStageStatus(restoreJobId, 'discarded');
      adminRestoreStageDiscardNotice =
          currentL10n.theIsolatedRestoreCopyWasDiscarded;
      await loadAdminMaintenanceJobs(offset: 0);
      if (scope != adminScope) return false;
      return true;
    } catch (error) {
      if (scope != adminScope) return false;
      adminRestoreStageDiscardError = _adminRestoreStageDiscardErrorText(error);
      return false;
    } finally {
      if (scope == adminScope) {
        adminRestoreStageDiscardingJobId = null;
        notifyListeners();
      }
    }
  }

  void _setAdminRestoreStageStatus(String restoreJobId, String status) {
    if (adminRestoreJob?.jobId == restoreJobId) {
      adminRestoreJob = adminRestoreJob!.withRestoreStageStatus(status);
    }
    final page = adminMaintenanceJobsPage;
    if (page != null && page.jobs.any((job) => job.jobId == restoreJobId)) {
      adminMaintenanceJobsPage = AdminMaintenanceJobsPage(
        jobs: [
          for (final item in page.jobs)
            item.jobId == restoreJobId
                ? item.withRestoreStageStatus(status)
                : item,
        ],
        total: page.total,
        limit: page.limit,
        offset: page.offset,
        supportedActions: page.supportedActions,
      );
    }
  }

  String _adminRestoreStageDiscardErrorText(Object error) {
    if (error is ApiException) {
      switch (error.code) {
        case 'INSTANCE_ADMIN_REQUIRED':
          return currentL10n.theCurrentAccountDoesntHaveInstance;
        case 'AUTH_REQUIRED':
          return currentL10n.theSignInStateExpiredSign;
        case 'RESTORE_STAGE_NOT_FOUND':
        case 'RESTORE_JOB_NOT_FOUND':
        case 'NOT_FOUND':
          return currentL10n.noIsolatedRestoreCopyToDiscard;
        case 'RESTORE_STAGE_NOT_READY':
          return currentL10n.theIsolatedRestoreCopyStateChanged;
        case 'RESTORE_STAGE_UNAVAILABLE':
          return currentL10n.theIsolatedRestoreCopyFailedVerification;
        case 'RESTORE_STAGE_DISCARD_FAILED':
          return currentL10n.isolatedCopyCleanupDidntFinishYou;
        case 'MAINTENANCE_ALREADY_RUNNING':
          return currentL10n.anotherInstanceAdminJobIsRunning;
        case 'BACKUP_NOT_CONFIGURED':
          return currentL10n.theServerHasntConfiguredIsolatedRestore;
      }
    }
    return currentL10n.couldntDiscardTheIsolatedRestoreCopy;
  }

  Future<void> _beginAdminRestorePolling() async {
    _stopAdminRestorePolling();
    final generation = ++_adminRestorePollingGeneration;
    _adminRestorePollAttempts = 0;
    _adminRestorePollRequestInFlight = false;
    adminRestorePolling = true;
    _adminRestorePollTimer = Timer.periodic(
      adminRestorePollIntervalForTesting,
      (_) {
        if (_adminRestorePollAttempts >=
            adminRestorePollMaxAttemptsForTesting) {
          _stopAdminRestorePolling();
          adminRestoreNotice = currentL10n.theJobIsStillRunningAnd;
          notifyListeners();
          return;
        }
        final job = adminRestoreJob;
        if (job == null || !job.isActive || !isInstanceAdmin) {
          _stopAdminRestorePolling();
          notifyListeners();
          return;
        }
        unawaited(_fetchAdminRestoreStage(job.jobId, generation));
      },
    );
    final job = adminRestoreJob;
    if (job != null) await _fetchAdminRestoreStage(job.jobId, generation);
  }

  Future<void> _fetchAdminRestoreStage(
    String jobId,
    int generation, {
    bool manual = false,
  }) async {
    if (!isInstanceAdmin ||
        generation != _adminRestorePollingGeneration ||
        _adminRestorePollRequestInFlight) {
      return;
    }
    final client = api;
    if (client == null) {
      adminRestorePollingError = currentL10n.connectToTheServerFirst;
      notifyListeners();
      return;
    }
    _adminRestorePollRequestInFlight = true;
    _adminRestorePollAttempts++;
    try {
      final page = await client.adminMaintenanceJobs(
        limit: adminMaintenanceJobsPageSize,
        offset: 0,
      );
      if (!isInstanceAdmin || generation != _adminRestorePollingGeneration) {
        return;
      }
      final updated = page.jobs
          .where((item) => item.jobId == jobId)
          .firstOrNull;
      if (updated != null && updated.isRestore) {
        adminRestoreJob = updated;
        adminRestorePollingError = null;
        adminRestoreJobsPageUpdate(page);
        if (!updated.isActive) {
          _stopAdminRestorePolling();
          adminRestoreNotice = _adminRestoreTerminalNotice(updated);
        } else if (_adminRestorePollAttempts >=
            adminRestorePollMaxAttemptsForTesting) {
          _stopAdminRestorePolling();
          adminRestoreNotice = currentL10n.theJobIsStillRunningAnd;
        }
        notifyListeners();
      } else if (_adminRestorePollAttempts >=
          adminRestorePollMaxAttemptsForTesting) {
        _stopAdminRestorePolling();
        adminRestoreNotice = currentL10n.theJobStatusIsTemporarilyUnavailable;
      }
    } catch (_) {
      if (!isInstanceAdmin || generation != _adminRestorePollingGeneration) {
        return;
      }
      adminRestorePollingError = manual && !adminRestorePolling
          ? currentL10n.couldntReadTheRestoreJobStatus
          : currentL10n.couldntReadTheRestoreJobStatus3;
      if (_adminRestorePollAttempts >= adminRestorePollMaxAttemptsForTesting) {
        _stopAdminRestorePolling();
        adminRestoreNotice = currentL10n.automaticStatusChecksArePausedYou;
      }
    } finally {
      if (generation == _adminRestorePollingGeneration) {
        _adminRestorePollRequestInFlight = false;
        notifyListeners();
      }
    }
  }

  void adminRestoreJobsPageUpdate(AdminMaintenanceJobsPage page) {
    if (page.limit == adminMaintenanceJobsPageSize && page.offset == 0) {
      adminMaintenanceJobsPage = page;
      adminMaintenanceJobsError = null;
    }
  }

  AdminMaintenanceJob _mergeRestoreJobState(
    AdminMaintenanceJob? current,
    AdminMaintenanceJob incoming,
  ) {
    if (current == null ||
        !current.isRestore ||
        current.jobId != incoming.jobId) {
      return incoming;
    }
    final currentIsTerminal = !current.isActive;
    if (currentIsTerminal && incoming.isActive) return current;
    if (current.status == 'succeeded' && incoming.status == 'succeeded') {
      final stageRank = {
        null: 0,
        'ready': 1,
        'unverified': 2,
        'discarding': 3,
        'discarded': 4,
      };
      if ((stageRank[current.restoreStageStatus] ?? 0) >
          (stageRank[incoming.restoreStageStatus] ?? 0)) {
        return current;
      }
    }
    return incoming;
  }

  AdminMaintenanceJobsPage _replaceAdminRestoreJob(
    AdminMaintenanceJobsPage page,
    AdminMaintenanceJob restoreJob,
  ) {
    if (!page.jobs.any((job) => job.jobId == restoreJob.jobId)) return page;
    return AdminMaintenanceJobsPage(
      jobs: [
        for (final job in page.jobs)
          job.jobId == restoreJob.jobId ? restoreJob : job,
      ],
      total: page.total,
      limit: page.limit,
      offset: page.offset,
      supportedActions: page.supportedActions,
    );
  }

  String _adminRestoreTerminalNotice(AdminMaintenanceJob job) =>
      switch ((job.status, job.resultCode)) {
        ('succeeded', 'completed') when job.restoreStageStatus == 'discarded' =>
          currentL10n.theIsolatedCopyWasDiscardedYou,
        ('succeeded', 'completed') when job.restoreStageStatus == 'ready' =>
          currentL10n.theIsolatedRestoreCopyIsReady,
        ('succeeded', 'completed')
            when job.restoreStageStatus == 'discarding' =>
          currentL10n.isolatedCopyCleanupHasntFinishedYou,
        ('succeeded', 'completed')
            when job.restoreStageStatus == 'unverified' =>
          currentL10n.theIsolatedCopyIsntVerifiedYet,
        ('succeeded', 'completed') => currentL10n.theRestoreJobFinishedButThe,
        ('failed', 'restore_failed') =>
          currentL10n.couldntPrepareTheIsolatedRestoreCopy,
        ('interrupted', 'interrupted') when job.restoreStageStatus == 'ready' =>
          currentL10n.theIsolatedRestoreCopyIsReady2,
        ('interrupted', 'interrupted')
            when job.restoreStageStatus == 'discarding' =>
          currentL10n.isolatedCopyCleanupHasntFinishedYou,
        ('interrupted', 'interrupted') =>
          currentL10n.theIsolatedRestoreCopyPreparationJob3,
        _ => currentL10n.theIsolatedRestoreCopyPreparationJob2,
      };

  String _adminRestoreError(
    Object error, {
    bool loading = false,
    bool submitting = false,
  }) {
    if (error is ApiException) {
      switch (error.code) {
        case 'INSTANCE_ADMIN_REQUIRED':
          return currentL10n.theCurrentAccountDoesntHaveInstance;
        case 'AUTH_REQUIRED':
          return currentL10n.theSignInStateExpiredSign;
        case 'BACKUP_NOT_CONFIGURED':
          return currentL10n.theServersEncryptedArchiveConfigurationIs;
        case 'RESTORE_SOURCE_UNAVAILABLE':
        case 'RESTORE_SOURCE_NOT_FOUND':
          return currentL10n.theSelectedEncryptedArchiveIsUnavailable;
        case 'MAINTENANCE_ALREADY_RUNNING':
          return currentL10n.anotherInstanceAdminJobIsRunning;
        case 'INVALID_JOB_REQUEST':
          return currentL10n.theServerRejectedThisIsolatedRestore;
      }
    }
    if (loading) return currentL10n.couldntReadEncryptedArchiveSourcesTry;
    if (submitting) return currentL10n.couldntPrepareTheIsolatedRestoreCopy;
    return currentL10n.couldntReadTheRestoreJobStatus2;
  }

  void _stopAdminRestorePolling() {
    _adminRestorePollTimer?.cancel();
    _adminRestorePollTimer = null;
    adminRestorePolling = false;
    _adminRestorePollRequestInFlight = false;
    _adminRestorePollingGeneration++;
  }

  void _resetAdminRestoreStage() {
    _adminRestoreSourcesRequestGeneration++;
    _stopAdminRestorePolling();
    adminRestoreSourcesPage = null;
    adminRestoreSourcesLoading = false;
    adminRestoreSourcesError = null;
    adminRestoreJob = null;
    adminRestoreSubmitting = false;
    adminRestoreError = null;
    adminRestoreNotice = null;
    adminRestorePollingError = null;
    _adminRestoreRetryRequestId = null;
    _adminRestoreRetryArchiveId = null;
    _adminRestoreRetryArchiveSource = null;
    adminRestoreStageDiscardingJobId = null;
    adminRestoreStageDiscardError = null;
    adminRestoreStageDiscardNotice = null;
    _adminRestoreStageDiscardRetryJobId = null;
    _adminRestoreStageDiscardRetryRequestId = null;
    _adminRestorePollAttempts = 0;
    _adminRestorePollRequestInFlight = false;
  }

  @override
  @protected
  @mustCallSuper
  void resetInstanceAdministration() {
    super.resetInstanceAdministration();
    _resetAdminRestoreStage();
    _resetAdminMaintenanceJobs();
  }

  void _resetAdminMaintenanceJobs() {
    _adminMaintenanceJobsRequestGeneration++;
    adminMaintenanceJobsPage = null;
    adminMaintenanceJobsLoading = false;
    adminMaintenanceJobSubmitting = false;
    adminBackupJobSubmitting = false;
    adminMaintenanceJobsError = null;
    adminMaintenanceJobsNotice = null;
    adminBackupJobError = null;
    adminBackupJobNotice = null;
    _adminMaintenanceRetryRequestId = null;
    _adminBackupRetryRequestId = null;
    adminRestoreStageDiscardingJobId = null;
    adminRestoreStageDiscardError = null;
    adminRestoreStageDiscardNotice = null;
    _adminRestoreStageDiscardRetryJobId = null;
    _adminRestoreStageDiscardRetryRequestId = null;
  }
}
