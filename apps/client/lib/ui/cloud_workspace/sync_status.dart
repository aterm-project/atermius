import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_controller.dart';
import '../../l10n/l10n.dart';
import '../app_theme.dart';

// AppController records the sync status and a user-facing error before it
// rethrows foreground failures. Button callbacks cannot propagate that Future
// to a caller, so contain it here after the controller has updated the UI.
Future<void> runSyncFromUi(AppController app) async {
  try {
    await app.synchronize();
  } catch (_) {
    // The sync status and the notice already surface the failure.
  }
}

IconData syncIcon(String status) => switch (status) {
  'idle' => Icons.cloud_done_outlined,
  'pending' => Icons.cloud_upload_outlined,
  'syncing' => Icons.sync_rounded,
  'not_verified' => Icons.cloud_outlined,
  'deletion_pending' || 'read_only' => Icons.lock_clock_outlined,
  'revoked' || 'auth_required' => Icons.lock_clock_outlined,
  'resnapshot_required' ||
  'records_unavailable' ||
  'snapshot_too_large' ||
  'epoch_update_required' ||
  'snapshot_recovering' => Icons.warning_amber_rounded,
  _ => Icons.cloud_off_outlined,
};

Color syncColor(BuildContext context, String status) => switch (status) {
  'idle' => context.palette.teal,
  'pending' || 'syncing' || 'snapshot_recovering' => context.palette.lime,
  'deletion_pending' => context.palette.orange,
  'snapshot_too_large' => context.palette.red,
  'not_verified' || 'read_only' => context.palette.muted,
  'revoked' || 'auth_required' || 'error' => context.palette.red,
  _ => context.palette.orange,
};

String syncStatusLabel(String status) => switch (status) {
  'idle' => currentL10n.idle,
  'not_verified' => currentL10n.syncHealthNotVerified,
  'records_unavailable' => currentL10n.syncHealthRecordsUnavailable,
  'pending' => currentL10n.pending,
  'syncing' => currentL10n.syncing,
  'deletion_pending' => currentL10n.vaultDeletionPendingReadOnly,
  'read_only' => currentL10n.readOnly,
  'snapshot_recovering' => currentL10n.rebuildingSnapshot,
  'retry_wait' => currentL10n.retryQueued,
  'resnapshot_required' => currentL10n.snapshotNeeded,
  'snapshot_too_large' => currentL10n.snapshotExceedsClientLimit,
  'epoch_update_required' => currentL10n.keyUpdateNeeded,
  'revoked' => currentL10n.deviceRevoked3,
  'auth_required' => currentL10n.signInNeeded,
  'offline' => currentL10n.offline,
  'error' => currentL10n.syncError,
  _ => currentL10n.syncError,
};

String topBarSyncLabel(String status, int pendingCount) {
  if ((status == 'idle' || status == 'pending') && pendingCount > 0) {
    return '$pendingCount pending';
  }
  return syncStatusLabel(status);
}
