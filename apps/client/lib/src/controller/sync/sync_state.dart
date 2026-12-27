import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../admin/admin_session.dart';
import '../../../api/api_client.dart';
import '../../../api/browser_offline_signal.dart';
import '../../../domain/conflict_feed.dart';
import '../../../sync/locked_receive_coordinator.dart';
import '../../../sync/sync_pass_scheduler.dart';
import '../../../sync/sync_repository.dart';

/// Progress of sync passes, the locked inbox and scoped conflict feed.
mixin SyncState on AdminSession {
  DateTime Function()? get nowForTesting;
  Object get authScopeToken;
  Future<void> synchronize({
    bool background = false,
    bool suppressSuccessNotice = false,
  });

  List<Map<String, dynamic>> openConflicts = [];

  List<ConflictFeedReviewItem> feedConflictItems = [];

  @protected
  List<ConflictFeedReviewItem> allFeedConflictItems = [];

  bool archiveBusy = false;

  @protected
  Completer<void>? archiveOperationDrained;

  @protected
  late final syncPasses = SyncPassScheduler<SyncRepository>(
    synchronize: synchronize,
    now: nowForTesting,
  );

  bool get syncing => syncPasses.syncing;

  set syncing(bool value) => syncPasses.syncing = value;

  @protected
  final lockedReceive = LockedReceiveCoordinator();

  int get lockedInboxReceivedCount => lockedReceive.receivedCount;

  set lockedInboxReceivedCount(int value) =>
      lockedReceive.receivedCount = value;

  bool snapshotRecoveryActive = false;

  @protected
  Future<void>? snapshotRecoveryFuture;

  String syncStatus = 'idle';

  int pendingCount = 0;

  int receivedCount = 0;

  int conflictCount = 0;

  int unavailableRecordCount = 0;

  DateTime? lastSuccessfulSyncAt;

  String? syncCheckpointServerGeneration;

  // Local edits can change the checkpoint to 'pending' while the server is
  // still unreachable. Keep connectivity separate from that durable state.
  @protected
  Object? offlineScope;

  @protected
  bool get workingOffline =>
      browserReportsOffline || offlineScope == authScopeToken;

  @protected
  String syncFailureStatus(Object error) {
    if (isConnectionFailure(error)) {
      offlineScope = authScopeToken;
      return 'offline';
    }
    if (error is ApiException) {
      offlineScope = null;
      return error.code.toLowerCase();
    }
    return 'retry_wait';
  }

  /// A successful transfer can still leave records this client cannot display.
  String get syncDisplayStatus {
    if (workingOffline &&
        const {
          'idle',
          'syncing',
          'pending',
          'retry_wait',
          'offline',
          'read_only',
        }.contains(syncStatus)) {
      return 'offline';
    }
    if (snapshotRecoveryActive) return 'snapshot_recovering';
    if (syncing) return 'syncing';
    if (syncStatus == 'idle' || syncStatus == 'read_only') {
      if (unavailableRecordCount > 0) return 'records_unavailable';
      if (syncStatus == 'idle' &&
          pendingCount == 0 &&
          lastSuccessfulSyncAt == null) {
        return 'not_verified';
      }
    }
    return syncStatus;
  }

  List<ConflictFeedReviewItem> get openFeedConflictItems => feedConflictItems
      .where(
        (item) =>
            !item.isTerminal &&
            !openConflicts.any(
              (conflict) =>
                  conflict['conflict_id'] == item.conflictId &&
                  conflict['record_id'] == item.recordId,
            ),
      )
      .toList(growable: false);

  ConflictFeedReviewItem? feedConflictItemForLocalConflict(
    String conflictId,
    String recordId,
  ) {
    for (final item in allFeedConflictItems) {
      if (item.conflictId == conflictId && item.recordId == recordId) {
        return item;
      }
    }
    for (final item in feedConflictItems) {
      if (item.conflictId == conflictId && item.recordId == recordId) {
        return item;
      }
    }
    return null;
  }

  List<ConflictFeedReviewItem> get resolvedFeedConflictItems =>
      feedConflictItems
          .where((item) => item.isTerminal)
          .toList(growable: false);

  int get unresolvedConflictCount {
    final feedRecordsByConflictId = {
      for (final item in openFeedConflictItems) item.conflictId: item.recordId,
    };
    final unresolvedIdentities = <(String, String)>{};
    for (final conflict in openConflicts) {
      final conflictId = conflict['conflict_id'] as String;
      final recordId = conflict['record_id'];
      unresolvedIdentities.add((
        conflictId,
        recordId is String
            ? recordId
            : feedRecordsByConflictId[conflictId] ?? '',
      ));
    }
    unresolvedIdentities.addAll(
      openFeedConflictItems.map((item) => (item.conflictId, item.recordId)),
    );
    return unresolvedIdentities.length;
  }

  @protected
  Future<void> waitForArchiveOperations() async {
    while (archiveBusy) {
      final pendingArchive = archiveOperationDrained?.future;
      if (pendingArchive != null) {
        await pendingArchive;
      } else {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
    }
  }
}
