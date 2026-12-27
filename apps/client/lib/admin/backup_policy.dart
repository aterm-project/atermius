import 'package:flutter/foundation.dart';

import '../api/api_client.dart';
import '../l10n/l10n.dart';
import 'admin_session.dart';

mixin AdminBackupPolicy on AdminSession {
  InstanceAdminBackupStatus? instanceAdminBackupStatus;
  bool instanceAdminBackupStatusLoading = false;
  String? instanceAdminBackupStatusError;
  int _instanceAdminBackupStatusRequestGeneration = 0;
  InstanceAdminBackupReplicationStatus? instanceAdminBackupReplicationStatus;
  bool instanceAdminBackupReplicationLoading = false;
  String? instanceAdminBackupReplicationError;
  int _instanceAdminBackupReplicationRequestGeneration = 0;
  bool instanceAdminBackupBucketAccessCheckLoading = false;
  String? instanceAdminBackupBucketAccessCheckError;
  String? instanceAdminBackupBucketAccessCheckNotice;
  int _instanceAdminBackupBucketAccessCheckRequestGeneration = 0;
  InstanceAdminBackupSchedule? instanceAdminBackupSchedule;
  bool instanceAdminBackupScheduleLoading = false;
  bool instanceAdminBackupScheduleSaving = false;
  String? instanceAdminBackupScheduleError;
  String? instanceAdminBackupScheduleSaveError;
  String? instanceAdminBackupScheduleNotice;
  int _instanceAdminBackupScheduleRequestGeneration = 0;
  InstanceAdminSyncPolicy? instanceAdminSyncPolicy;
  bool instanceAdminSyncPolicyLoading = false;
  bool instanceAdminSyncPolicySaving = false;
  String? instanceAdminSyncPolicyError;
  String? instanceAdminSyncPolicySaveError;
  String? instanceAdminSyncPolicyNotice;
  int _instanceAdminSyncPolicyRequestGeneration = 0;

  Future<void> loadInstanceAdminBackupStatus() async {
    if (!isInstanceAdmin) {
      _resetInstanceAdminBackupStatus();
      instanceAdminBackupStatusError =
          currentL10n.theCurrentAccountDoesntHaveInstance;
      notifyListeners();
      return;
    }
    final client = api;
    if (client == null) {
      instanceAdminBackupStatusError = currentL10n.connectToTheServerFirst;
      notifyListeners();
      return;
    }
    final requestGeneration = ++_instanceAdminBackupStatusRequestGeneration;
    instanceAdminBackupStatusLoading = true;
    instanceAdminBackupStatusError = null;
    notifyListeners();
    try {
      final status = await client.instanceAdminBackupStatus();
      if (requestGeneration != _instanceAdminBackupStatusRequestGeneration ||
          !isInstanceAdmin) {
        return;
      }
      instanceAdminBackupStatus = status;
    } catch (error) {
      if (requestGeneration != _instanceAdminBackupStatusRequestGeneration) {
        return;
      }
      instanceAdminBackupStatusError = friendlyError(error);
    } finally {
      if (requestGeneration == _instanceAdminBackupStatusRequestGeneration) {
        instanceAdminBackupStatusLoading = false;
        notifyListeners();
      }
    }
  }

  Future<void> loadInstanceAdminBackupReplicationStatus() async {
    if (!isInstanceAdmin) {
      _resetInstanceAdminBackupReplication();
      instanceAdminBackupReplicationError =
          currentL10n.theCurrentAccountDoesntHaveInstance;
      notifyListeners();
      return;
    }
    final client = api;
    if (client == null) {
      instanceAdminBackupReplicationError = currentL10n.connectToTheServerFirst;
      notifyListeners();
      return;
    }
    final generation = ++_instanceAdminBackupReplicationRequestGeneration;
    instanceAdminBackupReplicationLoading = true;
    instanceAdminBackupReplicationError = null;
    notifyListeners();
    try {
      final status = await client.instanceAdminBackupReplicationStatus();
      if (generation != _instanceAdminBackupReplicationRequestGeneration ||
          !isInstanceAdmin) {
        return;
      }
      instanceAdminBackupReplicationStatus = status;
    } catch (error) {
      if (generation != _instanceAdminBackupReplicationRequestGeneration) {
        return;
      }
      instanceAdminBackupReplicationError = friendlyError(error);
    } finally {
      if (generation == _instanceAdminBackupReplicationRequestGeneration) {
        instanceAdminBackupReplicationLoading = false;
        notifyListeners();
      }
    }
  }

  Future<void> checkInstanceAdminBackupBucketAccess() async {
    if (!isInstanceAdmin) {
      _resetInstanceAdminBackupBucketAccessCheck();
      instanceAdminBackupBucketAccessCheckError =
          currentL10n.instanceAdminAccessIsRequiredTo;
      notifyListeners();
      return;
    }
    if (instanceAdminBackupBucketAccessCheckLoading) return;
    final client = api;
    if (client == null) {
      instanceAdminBackupBucketAccessCheckError =
          currentL10n.connectToTheServerBeforeChecking;
      instanceAdminBackupBucketAccessCheckNotice = null;
      notifyListeners();
      return;
    }
    final generation = ++_instanceAdminBackupBucketAccessCheckRequestGeneration;
    instanceAdminBackupBucketAccessCheckLoading = true;
    instanceAdminBackupBucketAccessCheckError = null;
    instanceAdminBackupBucketAccessCheckNotice = null;
    notifyListeners();
    try {
      await client.instanceAdminBackupBucketAccessCheck();
      if (generation !=
              _instanceAdminBackupBucketAccessCheckRequestGeneration ||
          !isInstanceAdmin) {
        return;
      }
      instanceAdminBackupBucketAccessCheckNotice =
          currentL10n.bucketAccessVerifiedWithHeadbucketThis;
    } catch (error) {
      if (generation !=
          _instanceAdminBackupBucketAccessCheckRequestGeneration) {
        return;
      }
      instanceAdminBackupBucketAccessCheckError = _backupBucketAccessCheckError(
        error,
      );
    } finally {
      if (generation ==
          _instanceAdminBackupBucketAccessCheckRequestGeneration) {
        instanceAdminBackupBucketAccessCheckLoading = false;
        notifyListeners();
      }
    }
  }

  String _backupBucketAccessCheckError(Object error) {
    if (error is ApiException) {
      switch (error.code) {
        case 'BACKUP_REPLICATION_NOT_CONFIGURED':
          return currentL10n.noS3BackupBucketIsConfigured;
        case 'BACKUP_REPLICATION_CHECK_FAILED':
          return currentL10n.theServerCouldNotVerifyAccess;
        case 'INSTANCE_ADMIN_REQUIRED':
          return currentL10n.instanceAdminAccessIsRequiredTo;
      }
    }
    return currentL10n.theServerCouldNotVerifyAccess;
  }

  Future<void> loadInstanceAdminSyncPolicy() async {
    if (!isInstanceAdmin) {
      _resetInstanceAdminSyncPolicy();
      instanceAdminSyncPolicyError =
          currentL10n.theCurrentAccountDoesntHaveInstance;
      notifyListeners();
      return;
    }
    if (instanceAdminSyncPolicySaving) return;
    final client = api;
    if (client == null) {
      instanceAdminSyncPolicyError = currentL10n.connectToTheServerFirst;
      notifyListeners();
      return;
    }
    final requestGeneration = ++_instanceAdminSyncPolicyRequestGeneration;
    instanceAdminSyncPolicyLoading = true;
    instanceAdminSyncPolicyError = null;
    instanceAdminSyncPolicySaveError = null;
    instanceAdminSyncPolicyNotice = null;
    notifyListeners();
    try {
      final policy = await client.instanceAdminSyncPolicy();
      if (requestGeneration != _instanceAdminSyncPolicyRequestGeneration ||
          !isInstanceAdmin) {
        return;
      }
      instanceAdminSyncPolicy = policy;
    } catch (error) {
      if (requestGeneration != _instanceAdminSyncPolicyRequestGeneration) {
        return;
      }
      instanceAdminSyncPolicyError = _syncPolicyUnsupported(error)
          ? currentL10n.syncPolicyNotAvailableOnServer
          : currentL10n.syncPolicyLoadFailed;
    } finally {
      if (requestGeneration == _instanceAdminSyncPolicyRequestGeneration) {
        instanceAdminSyncPolicyLoading = false;
        notifyListeners();
      }
    }
  }

  /// Saves how many versions of each record the server keeps. When another
  /// admin changed the policy first, the latest value is loaded and the admin
  /// is told to check it before saving again.
  Future<bool> saveInstanceAdminSyncPolicy(int recordHistoryLimit) async {
    if (!isInstanceAdmin) {
      _resetInstanceAdminSyncPolicy();
      instanceAdminSyncPolicySaveError =
          currentL10n.theCurrentAccountDoesntHaveInstance;
      notifyListeners();
      return false;
    }
    final current = instanceAdminSyncPolicy;
    if (current == null) {
      instanceAdminSyncPolicySaveError = currentL10n.syncPolicyLoadBeforeSaving;
      notifyListeners();
      return false;
    }
    if (recordHistoryLimit < current.minRecordHistoryLimit ||
        recordHistoryLimit > current.maxRecordHistoryLimit) {
      instanceAdminSyncPolicySaveError = currentL10n.syncPolicyLimitOutOfRange(
        current.minRecordHistoryLimit,
        current.maxRecordHistoryLimit,
      );
      instanceAdminSyncPolicyNotice = null;
      notifyListeners();
      return false;
    }
    if (instanceAdminSyncPolicyLoading || instanceAdminSyncPolicySaving) {
      return false;
    }
    final client = api;
    if (client == null) {
      instanceAdminSyncPolicySaveError = currentL10n.connectToTheServerFirst;
      notifyListeners();
      return false;
    }
    final requestGeneration = ++_instanceAdminSyncPolicyRequestGeneration;
    instanceAdminSyncPolicySaving = true;
    instanceAdminSyncPolicyError = null;
    instanceAdminSyncPolicySaveError = null;
    instanceAdminSyncPolicyNotice = null;
    notifyListeners();
    try {
      final updated = await client.updateInstanceAdminSyncPolicy(
        expectedRevision: current.revision,
        recordHistoryLimit: recordHistoryLimit,
      );
      if (requestGeneration != _instanceAdminSyncPolicyRequestGeneration ||
          !isInstanceAdmin) {
        return false;
      }
      instanceAdminSyncPolicy = updated;
      instanceAdminSyncPolicyNotice = currentL10n.syncPolicySaved;
      return true;
    } catch (error) {
      if (requestGeneration != _instanceAdminSyncPolicyRequestGeneration) {
        return false;
      }
      if (error is ApiException && error.code == 'SYNC_POLICY_CONFLICT') {
        instanceAdminSyncPolicySaveError =
            currentL10n.syncPolicyChangedElsewhere;
        try {
          final latest = await client.instanceAdminSyncPolicy();
          if (requestGeneration != _instanceAdminSyncPolicyRequestGeneration ||
              !isInstanceAdmin) {
            return false;
          }
          instanceAdminSyncPolicy = latest;
        } catch (_) {
          if (requestGeneration != _instanceAdminSyncPolicyRequestGeneration) {
            return false;
          }
          // The stale revision can no longer be saved; require a reload.
          instanceAdminSyncPolicy = null;
          instanceAdminSyncPolicyError = currentL10n.syncPolicyLoadFailed;
        }
      } else if (error is ApiException &&
          error.code == 'INVALID_SYNC_POLICY_REQUEST') {
        instanceAdminSyncPolicySaveError = currentL10n
            .syncPolicyLimitOutOfRange(
              current.minRecordHistoryLimit,
              current.maxRecordHistoryLimit,
            );
      } else {
        instanceAdminSyncPolicySaveError = _syncPolicyUnsupported(error)
            ? currentL10n.syncPolicyNotAvailableOnServer
            : currentL10n.syncPolicySaveFailed;
      }
      return false;
    } finally {
      if (requestGeneration == _instanceAdminSyncPolicyRequestGeneration) {
        instanceAdminSyncPolicySaving = false;
        notifyListeners();
      }
    }
  }

  bool _syncPolicyUnsupported(Object error) =>
      error is ApiException && const {404, 405, 501}.contains(error.statusCode);

  Future<void> loadInstanceAdminBackupSchedule() async {
    if (!isInstanceAdmin) {
      _resetInstanceAdminBackupSchedule();
      instanceAdminBackupScheduleError =
          currentL10n.theCurrentAccountDoesntHaveInstance;
      notifyListeners();
      return;
    }
    if (instanceAdminBackupScheduleSaving) return;
    final client = api;
    if (client == null) {
      instanceAdminBackupScheduleError = currentL10n.connectToTheServerFirst;
      notifyListeners();
      return;
    }
    final requestGeneration = ++_instanceAdminBackupScheduleRequestGeneration;
    instanceAdminBackupScheduleLoading = true;
    instanceAdminBackupScheduleError = null;
    instanceAdminBackupScheduleSaveError = null;
    instanceAdminBackupScheduleNotice = null;
    notifyListeners();
    try {
      final schedule = await client.instanceAdminBackupSchedule();
      if (requestGeneration != _instanceAdminBackupScheduleRequestGeneration ||
          !isInstanceAdmin) {
        return;
      }
      instanceAdminBackupSchedule = schedule;
    } catch (error) {
      if (requestGeneration != _instanceAdminBackupScheduleRequestGeneration) {
        return;
      }
      instanceAdminBackupScheduleError = _backupScheduleError(
        error,
        saving: false,
      );
    } finally {
      if (requestGeneration == _instanceAdminBackupScheduleRequestGeneration) {
        instanceAdminBackupScheduleLoading = false;
        notifyListeners();
      }
    }
  }

  Future<bool> saveInstanceAdminBackupSchedule(int? intervalHours) async {
    if (!isInstanceAdmin) {
      _resetInstanceAdminBackupSchedule();
      instanceAdminBackupScheduleSaveError =
          currentL10n.theCurrentAccountDoesntHaveInstance;
      notifyListeners();
      return false;
    }
    if (intervalHours != null && (intervalHours < 1 || intervalHours > 720)) {
      instanceAdminBackupScheduleSaveError =
          currentL10n.theBackupIntervalMustBe1;
      instanceAdminBackupScheduleNotice = null;
      notifyListeners();
      return false;
    }
    if (instanceAdminBackupScheduleLoading ||
        instanceAdminBackupScheduleSaving) {
      return false;
    }
    final client = api;
    if (client == null) {
      instanceAdminBackupScheduleSaveError =
          currentL10n.connectToTheServerFirst;
      notifyListeners();
      return false;
    }
    final requestGeneration = ++_instanceAdminBackupScheduleRequestGeneration;
    instanceAdminBackupScheduleSaving = true;
    instanceAdminBackupScheduleError = null;
    instanceAdminBackupScheduleSaveError = null;
    instanceAdminBackupScheduleNotice = null;
    notifyListeners();
    try {
      final schedule = await client.updateInstanceAdminBackupSchedule(
        intervalHours,
      );
      if (requestGeneration != _instanceAdminBackupScheduleRequestGeneration ||
          !isInstanceAdmin) {
        return false;
      }
      instanceAdminBackupSchedule = schedule;
      instanceAdminBackupScheduleNotice = intervalHours == null
          ? currentL10n.scheduledBackupsTurnedOff
          : currentL10n.scheduledBackupSettingsSaved;
      return true;
    } catch (error) {
      if (requestGeneration != _instanceAdminBackupScheduleRequestGeneration) {
        return false;
      }
      instanceAdminBackupScheduleSaveError = _backupScheduleError(
        error,
        saving: true,
      );
      return false;
    } finally {
      if (requestGeneration == _instanceAdminBackupScheduleRequestGeneration) {
        instanceAdminBackupScheduleSaving = false;
        notifyListeners();
      }
    }
  }

  String _backupScheduleError(Object error, {required bool saving}) {
    if (error is ApiException) {
      switch (error.code) {
        case 'BACKUP_NOT_CONFIGURED':
          return currentL10n.theServerHasntConfiguredAUsable;
        case 'INVALID_BACKUP_INTERVAL':
          return currentL10n.theBackupIntervalMustBe1;
        case 'INVALID_BACKUP_SCHEDULE_REQUEST':
          return currentL10n.theServerRejectedThisBackupSchedule;
        case 'INSTANCE_ADMIN_REQUIRED':
          return currentL10n.theCurrentAccountDoesntHaveInstance;
        case 'AUTH_REQUIRED':
          return currentL10n.theSignInStateExpiredSign;
      }
    }
    return saving
        ? currentL10n.couldntSaveTheScheduledBackupSettings
        : currentL10n.couldntReadTheScheduledBackupSettings;
  }

  @override
  @protected
  @mustCallSuper
  void resetInstanceAdministration() {
    super.resetInstanceAdministration();
    _resetInstanceAdminBackupStatus();
    _resetInstanceAdminBackupReplication();
    _resetInstanceAdminBackupSchedule();
    _resetInstanceAdminSyncPolicy();
  }

  void _resetInstanceAdminBackupStatus() {
    _instanceAdminBackupStatusRequestGeneration++;
    instanceAdminBackupStatus = null;
    instanceAdminBackupStatusLoading = false;
    instanceAdminBackupStatusError = null;
  }

  void _resetInstanceAdminBackupReplication() {
    _instanceAdminBackupReplicationRequestGeneration++;
    instanceAdminBackupReplicationStatus = null;
    instanceAdminBackupReplicationLoading = false;
    instanceAdminBackupReplicationError = null;
    _resetInstanceAdminBackupBucketAccessCheck();
  }

  void _resetInstanceAdminBackupBucketAccessCheck() {
    _instanceAdminBackupBucketAccessCheckRequestGeneration++;
    instanceAdminBackupBucketAccessCheckLoading = false;
    instanceAdminBackupBucketAccessCheckError = null;
    instanceAdminBackupBucketAccessCheckNotice = null;
  }

  void _resetInstanceAdminSyncPolicy() {
    _instanceAdminSyncPolicyRequestGeneration++;
    instanceAdminSyncPolicy = null;
    instanceAdminSyncPolicyLoading = false;
    instanceAdminSyncPolicySaving = false;
    instanceAdminSyncPolicyError = null;
    instanceAdminSyncPolicySaveError = null;
    instanceAdminSyncPolicyNotice = null;
  }

  void _resetInstanceAdminBackupSchedule() {
    _instanceAdminBackupScheduleRequestGeneration++;
    instanceAdminBackupSchedule = null;
    instanceAdminBackupScheduleLoading = false;
    instanceAdminBackupScheduleSaving = false;
    instanceAdminBackupScheduleError = null;
    instanceAdminBackupScheduleSaveError = null;
    instanceAdminBackupScheduleNotice = null;
  }
}
