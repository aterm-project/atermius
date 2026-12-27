import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:sodium/sodium_sumo.dart';

import '../../admin/accounts.dart';
import '../../admin/backup_policy.dart';
import '../../admin/jobs.dart';
import '../../admin/monitoring.dart';
import '../../admin/vaults_and_audit.dart';
import '../../api/api_client.dart';
import '../../auth/session_credentials.dart';
import '../../auth/session_refresh_lock.dart';
import '../../auth/session_update_notifier.dart';
import '../../crypto/account_recovery_crypto.dart'
    hide decodeBase64Url, encodeBase64Url;
import '../../crypto/vault_crypto.dart';
import '../../desktop/direct/connection.dart' show DirectDesktopConnection;
import '../../domain/models.dart';
import '../../mobile_push/mobile_push_registration.dart';
import '../../remote_access/contracts.dart';
import '../../remote_access/egress/server_source_ack.dart';
import '../../ssh/known_host_trust.dart';
import '../../ssh/native_ssh_connection.dart';
import '../../ssh/tmux_service.dart';
import '../../storage/client_database.dart';
import '../../storage/secure_store.dart';
import '../../sync/known_host_decision_lock.dart';
import '../../sync/sync_repository.dart';
import '../../telnet/telnet_transport.dart';
import 'vault/workspace_keys.dart';
import 'workspace_context.dart';

/// Immutable collaborators and optional overrides supplied when a window is
/// created. Feature state lives with the corresponding feature controller.
abstract class WorkspaceDependencies extends WorkspaceContext
    with
        AdminMonitoring,
        AdminBackupPolicy,
        AdminVaultsAndAudit,
        AdminJobs,
        AdminAccounts {
  WorkspaceDependencies({
    required this.sodium,
    required this.database,
    required this.secureStore,
    @visibleForTesting SyncRepository? repositoryForTesting,
    @visibleForTesting Uint8List? shellHistoryVaultKeyForTesting,
    @visibleForTesting KnownHostDecisionLock? knownHostDecisionLockForTesting,
    @visibleForTesting this.loadRecordsForTesting,
    @visibleForTesting this.beforeHostEditorSaveForTesting,
    @visibleForTesting this.beforeVaultReferenceWriteForTesting,
    @visibleForTesting this.sessionUpdateNotifierForTesting,
    @visibleForTesting SessionRefreshLock? sessionRefreshLockForTesting,
    @visibleForTesting this.sshConnectorForTesting,
    @visibleForTesting this.sshConnectorWithJumpForTesting,
    @visibleForTesting this.sshConnectorWithRouteForTesting,
    @visibleForTesting this.sshConnectorWithUserInfoForTesting,
    @visibleForTesting this.sshConnectorWithCancellationForTesting,
    @visibleForTesting this.knownHostTrustStatusForTesting,
    @visibleForTesting this.tmuxServiceForTesting,
    @visibleForTesting this.nowForTesting,
    @visibleForTesting
    this.vaultPresenceHeartbeatIntervalForTesting = const Duration(seconds: 30),
    @visibleForTesting
    this.membersPresenceRefreshIntervalForTesting = const Duration(seconds: 30),
    @visibleForTesting
    this.adminRestorePollIntervalForTesting = const Duration(seconds: 5),
    @visibleForTesting this.adminRestorePollMaxAttemptsForTesting = 120,
    @visibleForTesting this.apiClientFactoryForTesting,
    @visibleForTesting this.insecureApiClientFactoryForTesting,
    @visibleForTesting MobilePushRegistration? mobilePushRegistrationForTesting,
    @visibleForTesting this.mobilePushAutoSyncForTesting,
    @visibleForTesting this.desktopConnectionForTesting,
    @visibleForTesting this.remoteAccessStoragePathForTesting,
    @visibleForTesting this.remoteEgressRequesterForTesting,
    @visibleForTesting ServerSourceAckStore? serverSourceAckStoreForTesting,
  }) : crypto = VaultCrypto(sodium),
       serverSourceAckOverride = serverSourceAckStoreForTesting,
       recoveryCrypto = AccountRecoveryCrypto(sodium),
       decisionLock =
           knownHostDecisionLockForTesting ?? createKnownHostDecisionLock(),
       sessionRefreshLock =
           sessionRefreshLockForTesting ?? createSessionRefreshLock(),
       mobilePushRegistration =
           mobilePushRegistrationForTesting ??
           createPlatformMobilePushRegistration() {
    WorkspaceKeys.of(this).repository = repositoryForTesting;
    if (repositoryForTesting != null &&
        shellHistoryVaultKeyForTesting != null) {
      WorkspaceKeys.of(this).vaults.active[repositoryForTesting.vaultId] =
          shellHistoryVaultKeyForTesting;
    }
  }

  @override
  final SodiumSumo sodium;

  @override
  final VaultCrypto crypto;

  @override
  final AccountRecoveryCrypto recoveryCrypto;

  @protected
  final KnownHostDecisionLock decisionLock;

  @override
  final ClientDatabase database;

  @override
  final ClientSecureStore secureStore;

  @visibleForTesting
  @override
  final DateTime Function()? nowForTesting;

  @visibleForTesting
  @override
  final Duration vaultPresenceHeartbeatIntervalForTesting;

  @visibleForTesting
  final Duration membersPresenceRefreshIntervalForTesting;

  Duration get membersPresenceRefreshInterval =>
      membersPresenceRefreshIntervalForTesting;

  @visibleForTesting
  @override
  final Duration adminRestorePollIntervalForTesting;

  @visibleForTesting
  @override
  final int adminRestorePollMaxAttemptsForTesting;

  @visibleForTesting
  final ApiClient Function(String baseUrl)? apiClientFactoryForTesting;

  /// As [apiClientFactoryForTesting], for a server configured with the
  /// development-only insecure option on.
  @visibleForTesting
  final ApiClient Function(String baseUrl)? insecureApiClientFactoryForTesting;

  @protected
  final MobilePushRegistration mobilePushRegistration;

  @visibleForTesting
  final Future<void> Function()? mobilePushAutoSyncForTesting;

  @protected
  Future<void> Function()? get syncOverride => mobilePushAutoSyncForTesting;

  /// Replaces the direct RDP/VNC transport of desktop tabs in tests.
  @visibleForTesting
  final DirectDesktopConnection Function(HostRecord host)?
  desktopConnectionForTesting;

  @visibleForTesting
  final Future<List<Map<String, dynamic>>> Function(SyncRepository repository)?
  loadRecordsForTesting;

  @visibleForTesting
  final Future<void> Function()? beforeHostEditorSaveForTesting;

  @visibleForTesting
  final Future<void> Function({
    required String recordId,
    required String operation,
  })?
  beforeVaultReferenceWriteForTesting;

  @visibleForTesting
  final SessionUpdateNotifier? sessionUpdateNotifierForTesting;

  @visibleForTesting
  final SshConnectorForTesting? sshConnectorForTesting;

  /// Replaces the Telnet TCP/Relay transport in tests (loopback fixtures).
  @visibleForTesting
  TelnetChannelConnector? telnetConnectorForTesting;

  @visibleForTesting
  final SshConnectorWithJumpForTesting? sshConnectorWithJumpForTesting;

  @visibleForTesting
  final SshConnectorWithRouteForTesting? sshConnectorWithRouteForTesting;

  @visibleForTesting
  final SshConnectorWithUserInfoForTesting? sshConnectorWithUserInfoForTesting;

  @visibleForTesting
  final SshConnectorWithCancellationForTesting?
  sshConnectorWithCancellationForTesting;

  @visibleForTesting
  final KnownHostTrustStatusForTesting? knownHostTrustStatusForTesting;

  @visibleForTesting
  final TmuxService? tmuxServiceForTesting;

  @protected
  @override
  final SessionRefreshLock sessionRefreshLock;

  @protected
  @override
  late final SessionUpdateNotifier sessionUpdateNotifier =
      sessionUpdateNotifierForTesting ?? createSessionUpdateNotifier();

  /// Replaces [remoteAccess] as the requester of Connection Source
  /// `device:<id>` connections (directory, egress channels, server grants).
  @visibleForTesting
  final RemoteAccessRequester? remoteEgressRequesterForTesting;

  @protected
  final ServerSourceAckStore? serverSourceAckOverride;

  /// Overrides the app-support directory of the remote-access files in tests.
  @visibleForTesting
  final Future<String?> Function()? remoteAccessStoragePathForTesting;

  @internal
  Future<String?> Function()? get remoteStorageOverride =>
      remoteAccessStoragePathForTesting;
}
