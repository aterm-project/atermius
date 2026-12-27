import 'domain/host_sort.dart';
import 'domain/window_combination.dart';
import 'domain/open_workspace_snapshot.dart';
import 'console/local_console.dart';
import 'console/local_shell_l10n.dart';
import 'desktop/desktop_session.dart';
import 'desktop/direct/connection.dart' show DirectDesktopConnection;
import 'desktop/rdp_certificate_persistence.dart';
import 'desktop/window/desktop_tab_windows.dart';
import 'auth/session_startup.dart';

import 'dart:async';
import 'dart:convert';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:intl/intl.dart';
import 'package:sodium/sodium_sumo.dart';
import 'package:uuid/uuid.dart';
import 'package:cryptography/cryptography.dart' as cryptography;

import 'auth/account_deletion.dart';
import 'auth/account_password_change.dart';
import 'auth/account_recovery_settings.dart';
import 'auth/account_verifier.dart';
import 'auth/full_account_recovery.dart';
import 'auth/instance_trust.dart';
import 'auth/key_comparison.dart';
import 'auth/password_keyring.dart';
import 'auth/registration.dart';
import 'auth/session_credentials.dart';
import 'auth/session_refresh_lock.dart';
import 'auth/session_refresh_service.dart';
import 'auth/session_update_notifier.dart';
import 'auth/sign_in_attempt.dart';
import 'api/api_client.dart';
import 'api/insecure_server.dart';
import 'api/server_transport.dart';
import 'attachments/attachment_file_saver.dart';
import 'attachments/attachment_upload_source.dart';
import 'attachments/host_attachment_service.dart';
import 'archive/portable_vault_archive.dart';
import 'cloud/host_activity.dart';
import 'cloud/host_writeback.dart';
import 'cloud/host_editor_merge.dart';
import 'cloud/vault_reference_catalog.dart';
import 'domain/host_references.dart' as hostGraph;
import 'domain/host_credential.dart';
export 'domain/host_credential.dart' show HostCredentialResolution, HostCredentialSource;
import 'cloud/host_activity_note.dart';
import 'crypto/jcs.dart';
import 'crypto/membership_rules.dart';
import 'crypto/account_recovery_crypto.dart'
    hide decodeBase64Url, encodeBase64Url;
import 'crypto/host_attachment_crypto.dart';
import 'crypto/key_envelope_rules.dart';
import 'crypto/vault_crypto.dart';
import 'mcp/mcp_ui.dart';
import 'domain/credential_conflict_merge.dart';
import 'domain/conflict_feed.dart';
import 'domain/device_redaction_capability.dart';
import 'domain/host_security_conflict_merge.dart';
import 'domain/known_host.dart';
import 'domain/models.dart';
import 'domain/vault_managers.dart';
import 'ssh/host_operating_system_persistence.dart';
import 'ssh/port_forward_rule_change.dart';
import 'domain/record_redaction.dart';
import 'domain/shell_history_record.dart';
import 'domain/vault_preference.dart';
import 'domain/vault_wallpaper.dart';
import 'domain/sftp_entries.dart';
import 'domain/sftp_transfer.dart';
import 'domain/snippet_invocation.dart';
import 'domain/workspace_layout.dart';
import 'sftp/dart_sftp_text_file_system.dart';
import 'sftp/sftp_text_editor_service.dart';
import 'ssh/ssh_keepalive_policy.dart';
import 'ssh/ssh_service.dart';
import 'ssh/tmux_service.dart';
import 'ssh/cloud_ssh.dart';
import 'package:clock/clock.dart';
import 'terminal/session_preview.dart';
import 'terminal/terminal_join_api.dart';
import 'terminal/terminal_join_guest.dart';
import 'terminal/terminal_join_host.dart';
import 'terminal/terminal_join_tab.dart';
import 'terminal/terminal_join_trust.dart';
import 'terminal/terminal_screen_snapshot.dart';
import 'terminal/mirrored_terminal.dart';
import 'terminal/live_terminal_window.dart';
import 'terminal/moved_tab.dart';
import 'desktop/window/desktop_window.dart';
import 'terminal/terminal_output_coalescer.dart';
import 'terminal/terminal_session_reset.dart';
import 'terminal/terminal_size_follow.dart';
import 'terminal/session_log.dart';
import 'terminal/session_recovery.dart';
import 'terminal/connect_progress.dart';
import 'telnet/telnet_errors.dart';
import 'telnet/telnet_session.dart';
import 'telnet/telnet_transport.dart';
import 'platform/application_windows.dart';
import 'platform/device_name.dart';
import 'platform/server_hosted.dart';
import 'terminal/encrypted_shell_history_repository.dart';
import 'terminal/shell_integration_protocol.dart';
import 'terminal/shell_history_completion.dart';
import 'storage/client_database.dart';
import 'storage/database_quarantine.dart';
import 'storage/secure_store.dart';
import 'storage/offline_host_directory.dart';
import 'storage/offline_host_directory_cache.dart';
import 'storage/offline_vault_catalog.dart';
import 'api/browser_offline_signal.dart';
import 'storage/sync_preference_store.dart';
import 'sync/auto_sync.dart';
import 'sync/automatic_sync_preference.dart';
import 'sync/locked_receive_coordinator.dart';
import 'sync/sync_hint_dispatcher.dart';
import 'sync/sync_now.dart';
import 'sync/sync_pass_scheduler.dart';

export 'sync/automatic_sync_preference.dart' show AutomaticSyncPreferenceState;
export 'sync/sync_now.dart' show SyncNowOutcome, SyncNowResult;

import 'mobile_push/mobile_push_controller.dart';
import 'mobile_push/mobile_push_registration.dart';
import 'sync/sync_hint_client.dart';
import 'sync/sync_hint_socket_factory.dart';
import 'sync/locked_sync_receiver.dart';
import 'sync/known_host_decision_lock.dart';
import 'sync/device_redaction_capability_publisher.dart';
import 'sync/sync_repository.dart';
import 'sync/sync_repository_e2e_hook.dart';
import 'l10n/l10n.dart';
import 'remote_access/attach/attach_host.dart';
import 'remote_access/attach/desktop_attach_handler.dart';
import 'remote_access/attach/remote_pane_state.dart';
import 'remote_access/attach/remote_tab_binding.dart';
import 'remote_access/attach/serial_access.dart';
import 'remote_access/attach/session_reporter.dart';
import 'remote_access/attach/spawn_session.dart';
import 'remote_access/attach/terminal_attach_client.dart';
import 'remote_access/attach/terminal_attach_handler.dart';
import 'remote_access/attach/attachment_runtime.dart';
import 'remote_access/attach/host_requester.dart';
import 'remote_access/attach/opened_hosts.dart';
import 'remote_access/attach/session_preview.dart';
import 'remote_access/attach/session_viewer.dart';
import 'remote_access/contracts.dart';
import 'terminal/terminal_tab_session.dart';
export 'terminal/terminal_tab_session.dart'
    show
        KnownHostApprovalRequest,
        RemoteSpawnOtherQuestion,
        TerminalTabSession,
        VerifiedTerminalHostKey;
import 'remote_access/core/c1_security_suite.dart';
import 'remote_access/core/control_socket.dart' show RemoteSocketConnector;
import 'remote_access/core/inbound_host_label.dart';
import 'remote_access/core/remote_access_api.dart'
    show ApiClientRemoteAccessApi, RemoteAccessApi;
import 'remote_access/core/remote_access_controller.dart';
import 'remote_access/core/remote_access_host.dart';
import 'remote_access/core/remote_security_suite.dart';
import 'domain/connection_source.dart';
import 'domain/instance_access.dart';
import 'domain/canonical_uuid.dart';
import 'admin/accounts.dart';
import 'admin/admin_session.dart';
import 'admin/backup_policy.dart';
import 'admin/jobs.dart';
import 'admin/monitoring.dart';
import 'admin/vaults_and_audit.dart';
import 'remote_access/egress/remote_egress_socket.dart';
import 'remote_access/egress/route_tunnel.dart';
import 'remote_access/egress/server_desktop_via_remote.dart';
import 'remote_access/egress/server_source_ack.dart';
import 'remote_access/egress/source_router.dart';
// credential-visibility
import 'credential_visibility/credential_escrow_crypto.dart'
    show selectEscrowVaultKey;

export 'auth/account_recovery_settings.dart' show AccountRecoverySetupResult;
export 'auth/full_account_recovery.dart' show AccountRecoveryPreparation;
export 'auth/instance_trust.dart'
    show
        InstanceIdentityRecoveryRequiredException,
        InstanceReplacedException,
        PendingInstanceIdentityRecovery,
        PendingInstanceReplacement;
export 'auth/password_keyring.dart' show PasswordVaultKeyUnavailableException;

part 'cloud/offline_workspace.dart';
part 'remote_access/attach/app_adapters.dart';

const _uuid = Uuid();
const _emitSafeTeamLifecycleTrace = bool.fromEnvironment(
  'ATERMIUS_SAFE_TEAM_LIFECYCLE_TRACE',
  defaultValue: false,
);
String get _instanceIdentityRecoveryMessage =>
    currentL10n.theServerSigningKeyDoesntMatch2;
void _traceSafeTeamLifecycle(String phase, [Object? error]) {
  if (!_emitSafeTeamLifecycleTrace) return;
  debugPrint(
    'ATERMIUS_TEAM_TRACE:$phase${error == null ? '' : ':${error.runtimeType}'}',
  );
}

bool _isSafeTerminalSuggestion(String command) {
  if (command.trim().isEmpty) return false;
  for (final rune in command.runes) {
    if (rune < 0x20 || (rune >= 0x7f && rune <= 0x9f)) return false;
  }
  return true;
}

int get _clientDeviceCapabilityRevision =>
    supportsStreamingAttachmentSave ? 2 : 1;
int get _clientMaxRecordSchema => supportsStreamingAttachmentSave ? 2 : 1;
List<int> get _clientAttachmentManifestVersions =>
    supportsStreamingAttachmentSave ? const [1, 2] : const [1];
int get _clientMaxAttachmentBytes => maxAttachmentBytesForPlatform;
bool _isCanonicalUuid(String value) => isCanonicalUuid(value);

typedef SshConnectorForTesting = Future<SshConnection> Function({
  required HostRecord host,
  required CredentialRecord credential,
  required Future<bool> Function(String type, String fingerprint) verifyHostKey,
});

/// Jump-aware counterpart to the legacy direct-only SSH test hook.
@visibleForTesting
typedef SshConnectorWithJumpForTesting = Future<SshConnection> Function({
  required HostRecord host,
  required CredentialRecord credential,
  required Future<bool> Function(String type, String fingerprint) verifyHostKey,
  required HostRecord? jumpHost,
  required CredentialRecord? jumpCredential,
  required Future<bool> Function(String type, String fingerprint)?
  verifyJumpHostKey,
});

@visibleForTesting
typedef SshConnectorWithRouteForTesting = Future<SshConnection> Function({
  required HostRecord host,
  required CredentialRecord credential,
  required Future<bool> Function(String type, String fingerprint) verifyHostKey,
  required List<SshJumpHop> jumpHops,
});

/// Test connector that can drive keyboard-interactive authentication through
/// the same AppController callback used by [SshService].
@visibleForTesting
typedef SshConnectorWithUserInfoForTesting = Future<SshConnection> Function({
  required HostRecord host,
  required CredentialRecord credential,
  required Future<bool> Function(String type, String fingerprint) verifyHostKey,
  required List<SshJumpHop> jumpHops,
  required Future<List<String>?> Function(
    HostRecord host,
    SSHUserInfoRequest request,
  )
  onUserInfoRequest,
});

@visibleForTesting
typedef SshConnectorWithCancellationForTesting =
    Future<SshConnection> Function({
      required HostRecord host,
      required CredentialRecord credential,
      required Future<bool> Function(String type, String fingerprint)
      verifyHostKey,
      required List<SshJumpHop> jumpHops,
      required SshConnectCancellation cancellation,
      required Future<List<String>?> Function(
        HostRecord host,
        SSHUserInfoRequest request,
      )
      onUserInfoRequest,
    });

typedef _ResolvedJumpHop = ({HostRecord host, CredentialRecord credential});

@visibleForTesting
typedef KnownHostTrustStatusForTesting = Future<KnownHostTrustStatus> Function({
  required String host,
  required int port,
  required String algorithm,
  required String fingerprint,
});

class _KnownHostTrustDecision {
  const _KnownHostTrustDecision({
    required this.status,
    required this.repository,
    required this.generation,
  });

  final KnownHostTrustStatus status;
  final SyncRepository? repository;
  final int generation;
}

/// A controller operation whose captured account/server session or Vault
/// selection ended while it was awaiting. Nothing from it was applied to the
/// newer scope; key material it generated was wiped. [serverCommitted]
/// honestly reports that the server had already accepted the request (no
/// rollback is attempted or claimed).
class OperationScopeEndedException implements Exception {
  const OperationScopeEndedException({required this.serverCommitted});
  final bool serverCommitted;

  @override
  String toString() => serverCommitted
      ? currentL10n.cloudAccessErrorScopeEndedCommitted
      : currentL10n.theWorkspaceWasSwitchedTryAgain;
}

const _knownHostDecisionBudget = Duration(seconds: 45);
final TmuxService _defaultTmuxService = SshTmuxService();

enum _ServerSourceAck { acknowledged, unconfirmed, declined }

class _VerifiedTerminalHostKeyProof {
  const _VerifiedTerminalHostKeyProof({
    required this.hostKey,
    required this.repository,
    required this.generation,
    required this.accountId,
    required this.deviceId,
    required this.vaultId,
  });

  final VerifiedTerminalHostKey hostKey;
  final SyncRepository? repository;
  final int generation;
  final String? accountId;
  final String? deviceId;
  final String? vaultId;
}

class SnippetBatchTargetOutcome {
  const SnippetBatchTargetOutcome({
    required this.hostId,
    required this.hostName,
    required this.endpoint,
    this.result,
    this.error,
    this.skipped = false,
    this.completionUnknown = false,
  });

  final String hostId;
  final String hostName;
  final String endpoint;
  final SshExecResult? result;
  final String? error;
  final bool skipped;
  final bool completionUnknown;
}

class SnippetExecCompletionUnknownException implements Exception {
  const SnippetExecCompletionUnknownException();

  @override
  String toString() => currentL10n.sshExecFailedAfterDispatchRemote;
}

class _SnippetBatchPreflightCancelled implements Exception {
  const _SnippetBatchPreflightCancelled();
}

bool _sameArchiveBytes(List<int> left, List<int> right) {
  if (left.length != right.length) return false;
  var difference = 0;
  for (var index = 0; index < left.length; index++) {
    difference |= left[index] ^ right[index];
  }
  return difference == 0;
}

enum ClientStage { server, login, register, workspace }

enum WorkspacePreferenceSaveOutcome {
  savedToActiveVault,
  queuedInOriginalVault,
}

String _preferenceTupleKey(String scope, String key, String platformFamily) =>
    '$scope\u0000$key\u0000$platformFamily';

class _PreferenceTupleConflictState {
  final List<VaultPreferenceRecord> candidates = [];
  final Set<String> observedCandidateIds = {};
  bool repairRequired = false;
  bool repairBusy = false;
  bool verificationBlocked = false;
  bool markerConflictBlocked = false;
  String? retainedRecordId;
  int? observedServerViewRevision;
}

enum AuditScope { account, activeVault }

enum WorkspacePage {
  hosts,
  groups,
  credentials,
  logs,
  forwarding,
  snippets,
  savedWorkspaces,
  terminal,
  sftp,
  sync,
  audit,
  devices,
  settings,

  /// Instance administration. Only offered to and reachable by accounts whose
  /// policy marks them as an instance administrator.
  admin,
}

/// Full host-key context passed to a UI trust-confirmation dialog.
/// One host-key review in the queue of reviews shown one at a time.
class _HostKeyReviewTurn {
  /// The user answered (or the review ended without asking).
  final answered = Completer<void>();

  /// An approval given in this review is stored (or the review ended).
  final stored = Completer<void>();

  void answer() {
    if (!answered.isCompleted) answered.complete();
  }

  void finish() {
    answer();
    if (!stored.isCompleted) stored.complete();
  }
}

List<MembershipSuccession> _validateMembershipOwnerChain({
  required String vaultId,
  required List<VerifiedMembership> chain,
  required Map<String, Map<String, dynamic>> directory,
}) {
  try {
    return validateMembershipChainRules(
      chain: chain,
      signerUserId: (deviceId) => directory[deviceId]?['user_id'] as String?,
    );
  } on MembershipRuleException catch (error) {
    throw FormatException(switch (error.violation) {
      MembershipRuleViolation.noMembers =>
        currentL10n.vaultVaultidMembershipHasNoMembers(vaultId),
      MembershipRuleViolation.invalidMember =>
        currentL10n.vaultVaultidMembershipHasAnInvalid(vaultId),
      MembershipRuleViolation.ownerCount =>
        currentL10n.vaultVaultidMembershipMustContainExactly(vaultId),
      MembershipRuleViolation.signerAbsent =>
        currentL10n.vaultVaultidMembershipSignerIsAbsent(vaultId),
      MembershipRuleViolation.transferOnOwnerManifest =>
        currentL10n.vaultVaultidHasAnOwnershipTransfer(vaultId),
      MembershipRuleViolation.ownerChangedWithoutTransfer =>
        currentL10n.vaultVaultidChangedOwnerWithoutA(vaultId),
      MembershipRuleViolation.versionOrder ||
      MembershipRuleViolation.notSigned ||
      MembershipRuleViolation.managerStep ||
      MembershipRuleViolation.succession =>
        currentL10n.vaultVaultidMembershipWasNotSigned(vaultId),
      MembershipRuleViolation.transferMetadata =>
        currentL10n.vaultVaultidOwnershipTransferMetadataIs(vaultId),
      MembershipRuleViolation.transferRules =>
        currentL10n.vaultVaultidOwnershipTransferDoesNot(vaultId),
      MembershipRuleViolation.transferChangedMembers =>
        currentL10n.vaultVaultidOwnershipTransferUnexpectedlyChanged(vaultId),
      MembershipRuleViolation.transferChangedUnrelated =>
        currentL10n.vaultVaultidOwnershipTransferChangedUnrelated(vaultId),
    });
  }
}

class _VaultLoadSuperseded implements Exception {
  const _VaultLoadSuperseded();
}

enum VaultScopeFilter { all, personal, team }

typedef HomeVaultHosts = ({
  VaultDescriptor vault,
  List<HostRecord> hosts,
  List<GroupRecord> groups,
  List<CloudSshSession> sessions,
  List<CloudSshJoinable> joinable,
});

class AppController extends ChangeNotifier
    with
        AdminSession,
        AdminMonitoring,
        AdminBackupPolicy,
        AdminVaultsAndAudit,
        AdminJobs,
        AdminAccounts
    implements CloudHostWriteback {
  // Preserve the existing page-size constants for consumers of this facade.
  static const int adminVaultPageSize = AdminVaultsAndAudit.adminVaultPageSize;
  static const int adminMaintenanceJobsPageSize = AdminJobs.adminMaintenanceJobsPageSize;
  static const int adminRestoreSourcePageSize = AdminJobs.adminRestoreSourcePageSize;
  static const int adminAccountPageSize = AdminAccounts.adminAccountPageSize;
  static const int adminAccountInvitationsPageSize = AdminAccounts.adminAccountInvitationsPageSize;

  /// Cloud session logs: sanitized lifecycle rows (and opt-in output
  /// transcripts) kept in memory only, bound to server/account/device/Vault.
  /// A scope change or retirement (lock, logout, credential cleanup, dispose)
  /// discards the old book; late callbacks of old sessions cannot repopulate
  /// the new scope.
  late final ScopedSessionLogBook _sessionLogScope = ScopedSessionLogBook(
    () =>
        (api?.baseUrl, session?.accountId, identity?.deviceId, activeVault?.id),
  );
  SessionLogBook get sessionLogs => _sessionLogScope.current;

  AppController({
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
    @visibleForTesting
    RemoteSecuritySuiteFactory? remoteSecuritySuiteFactoryForTesting,
    @visibleForTesting
    RemoteAccessApi Function(RemoteAccessHost host)? remoteAccessApiForTesting,
    @visibleForTesting RemoteSocketConnector? remoteSocketConnectorForTesting,
    @visibleForTesting this.remoteEgressRequesterForTesting,
    @visibleForTesting ServerSourceAckStore? serverSourceAckStoreForTesting,
    SyncPreferenceStore? syncPreferenceStore,
  }) : crypto = VaultCrypto(sodium),
       _remoteAccessApiFactory = remoteAccessApiForTesting,
       _serverSourceAckStoreOverride = serverSourceAckStoreForTesting,
       recoveryCrypto = AccountRecoveryCrypto(sodium),
       _knownHostDecisionLock =
           knownHostDecisionLockForTesting ?? createKnownHostDecisionLock(),
       _sessionRefreshLock =
           sessionRefreshLockForTesting ?? createSessionRefreshLock(),
       _mobilePushRegistration =
           mobilePushRegistrationForTesting ??
           createPlatformMobilePushRegistration(),
       _repository = repositoryForTesting {
    _syncPreference = AutomaticSyncPreference(
      store: syncPreferenceStore,
      applyGate: (active) => _automaticSync.setUserEnabled(active),
      onChanged: notifyListeners,
    );
    if (repositoryForTesting != null &&
        shellHistoryVaultKeyForTesting != null) {
      _vaultKeys[repositoryForTesting.vaultId] = shellHistoryVaultKeyForTesting;
    }
    _automaticSync = AutoSyncCoordinator(
      isEnabled: () =>
          authenticated &&
          stage == ClientStage.workspace &&
          !databaseRecoveryRequired &&
          syncStatus != 'snapshot_too_large',
      synchronize: () =>
          mobilePushAutoSyncForTesting?.call() ?? _synchronizeAutomatically(),
      initialUserEnabled: automaticSyncActive,
    );
    _syncHints = SyncHintClient(
      fetchTicket: () async =>
          (await _requireApi().createNotificationTicket()).ticket,
      onHint: _handleSyncHint,
      onTerminalJoin: () => _terminalJoinHost?.wake(),
      refreshSession: _refreshSessionForSyncHint,
      // The hint socket goes to the account server, so it gets the same
      // development-only permission. It is scoped to that server's origin and
      // is ignored for any other address.
      connect: (uri, {required origin}) => connectSyncHintSocket(
        uri,
        origin: origin,
        insecure: api?.insecureServer,
      ),
    );
    _stopConnectivityListener = listenToBrowserConnectivity((online) {
      if (_controllerDisposed) return;
      if (online && waitingForSessionRestore) {
        unawaited(restoreLastServer());
      } else if (online && authenticated && !restoringStoredSession) {
        unawaited(_automaticSync.foregroundResumed());
      } else if (!online &&
          restoringStoredSession &&
          _restoreDeadline != null) {
        _showOfflineRestore(serverUrl);
      }
      notifyListeners();
    });
    databaseQuarantineRegistry.addListener(_onDatabaseQuarantineChanged);
    addListener(_syncHostActivity);
    addListener(_syncTerminalJoin);
    _onDatabaseQuarantineChanged();
    _sessionCredentialsObserver;
    if (syncPreferenceStore != null) {
      unawaited(_syncPreference.load());
    }
    remoteAccess = RemoteAccessController(
      host: _remoteAccessHost,
      securityFactory:
          remoteSecuritySuiteFactoryForTesting ??
          RemoteSecuritySuites.factory ??
          c1SecuritySuiteFactory(() async => sodium),
      apiFactory: remoteAccessApiForTesting,
      connector: remoteSocketConnectorForTesting,
    );
    _installRemoteAccessHandlers();
  }

  /// Remote Access core (design §21.4): requester and settings APIs.
  late final RemoteAccessController remoteAccess;
  late final _AppRemoteAccessHost _remoteAccessHost = _AppRemoteAccessHost(
    this,
  );
  final RemoteAccessApi Function(RemoteAccessHost host)?
  _remoteAccessApiFactory;

  /// Replaces [remoteAccess] as the requester of Connection Source
  /// `device:<id>` connections (directory, egress channels, server grants).
  @visibleForTesting
  final RemoteAccessRequester? remoteEgressRequesterForTesting;
  RemoteAccessRequester get _sourceRequester =>
      remoteEgressRequesterForTesting ?? remoteAccess;
  final ServerSourceAckStore? _serverSourceAckStoreOverride;
  late final ServerSourceAckStore _serverSourceAcks =
      _serverSourceAckStoreOverride ??
      ServerSourceAckStore.platform(_remoteAccessHost.storagePath);
  Future<void> _serverSourceAckSeeding = Future.value();
  final Map<String, Future<bool>> _serverSourceConfirmations = {};

  /// Asks the user, in the active pane, to send this Host's credentials to
  /// the server (shows `cloudSshTrustNotice`; design I35). Installed by the
  /// shell. Null, or a connection the user did not start (MCP, restore):
  /// an unacknowledged Server Host fails with SERVER_SOURCE_UNCONFIRMED.
  Future<bool> Function(HostRecord host)? askServerSourceConfirm;

  /// Overrides the app-support directory of the remote-access files (tests).
  @visibleForTesting
  final Future<String?> Function()? remoteAccessStoragePathForTesting;

  /// Requester-side PIN and confirmation prompts, installed by the shell
  /// (pane-scoped). Null: requester prompts fail with PIN_CANCELLED.
  Future<String?> Function(String? tabId, RemotePinRequest request)?
  askRemotePin;

  /// Target-side Allow/Deny prompt, installed by the shell. Null: approvals
  /// return null (PEER_NOT_ALLOWED, nothing persisted).
  RemoteAllowPrompt? askRemoteAllow;

  /// KDF parameters of the last successful unlock, for local password checks.
  KdfParameters? _remoteAccessKdf;

  bool get remoteAccessAvailable => remoteAccess.available;

  /// Verifies the account password locally by unwrapping the account key
  /// (I11): no server round trip when the KDF parameters are cached.
  Future<bool> verifyAccountPasswordLocally(String password) async {
    final profile = account;
    if (profile == null || password.isEmpty) return false;
    Future<bool> attempt(KdfParameters params) async {
      try {
        final key = await crypto.unwrapAccountKey(
          password: password,
          params: params,
          envelope: profile.accountKeyEnvelope,
        );
        key.fillRange(0, key.length, 0);
        return true;
      } catch (_) {
        return false;
      }
    }

    final cached = _remoteAccessKdf;
    if (cached != null && await attempt(cached)) return true;
    final client = api;
    if (_authenticatedUsername == null || client == null) return false;
    try {
      final prelogin = await preloginCurrentAccount(client);
      if (prelogin['account_id'] != profile.accountId) return false;
      final params = KdfParameters.fromJson(
        Map<String, dynamic>.from(prelogin['kdf'] as Map),
      );
      if (!await attempt(params)) return false;
      _remoteAccessKdf = params;
      return true;
    } catch (_) {
      return false;
    }
  }

  late final RemoteAttachmentRuntime _remoteAttachments;

  void _installRemoteAccessHandlers() {
    _remoteAttachments = RemoteAttachmentRuntime(
      core: remoteAccess,
      terminalHost: _AppRemoteAttachHost(this),
      desktopHost: _AppRemoteDesktopHost(this),
      reporterHost: _AppSessionReporterHost(this),
      spawnHost: _remoteOpenedHosts,
      viaOf: (id) => switch (_terminalTabs[id]?.sourceRoute) {
        RemoteSourceRoute.device => RemoteSessionVia.device,
        RemoteSourceRoute.server => RemoteSessionVia.server,
        _ => null,
      },
      onViewersChanged: () {
        if (_terminalTabs.values.any((tab) => tab.remoteOpenedFor != null)) {
          _notifyListenersIfAlive();
        }
      },
    );
    remoteAccess.addListener(_onRemoteAccessDeviceNameChanged);
    remoteSessionSpawnHandler = _remoteAttachments.spawnHandler;
    remoteDesktopAttachOpener = _remoteViewer.openRemoteDesktop;
  }

  RemoteTerminalAttachments get remoteTerminalAttachments =>
      _remoteAttachments.terminals;

  SessionReporter get remoteSessionReporter => _remoteAttachments.reporter;

  RemoteDesktopAttachOpener? remoteDesktopAttachOpener;

  RemoteDesktopAttachments get remoteDesktopAttachments =>
      _remoteAttachments.desktops;

  /// Replaces the platform's serial access for remote spawns (tests).
  @visibleForTesting
  RemoteSerialAccess? remoteSerialAccessForTesting;
  RemoteSerialAccess? _platformRemoteSerialAccess;
  RemoteSerialAccess get _remoteSerialAccess =>
      remoteSerialAccessForTesting ??
      (_platformRemoteSerialAccess ??= defaultRemoteSerialAccess());

  /// Replaces [RemoteAccessController.openChannel] for the requester-side
  /// attach methods (tests route OPENs to target handlers in-process).
  @visibleForTesting
  RemoteChannelOpener? remoteOpenChannelForTesting;

  late final _remoteViewer = RemoteSessionViewer(
    createTab: (title, protocol) {
      final tab = _addDeviceTab(
        HostRecord(
          id: _uuid.v4(),
          name: title,
          address: 'localhost',
          protocol: protocol,
        ),
      );
      // The remote device owns this session and any reconnect.
      _releaseTerminalRecovery(tab);
      return tab;
    },
    tabById: (id) => _terminalTabs[id],
    isOpen: (tab) => !_controllerDisposed && _isTerminalTabOpen(tab),
    closeTab: closeTerminalTab,
    changed: _notifyListenersIfAlive,
    applySize: _applySessionSize,
    deviceName: _remoteDeviceName,
    primaryInstance: (id) =>
        remoteAccess.directory.device(id)?.primaryInstanceId,
    openChannel: (target, open, {pinPrompt, cancel}) =>
        (remoteOpenChannelForTesting ?? remoteAccess.openChannel)(
          target,
          open,
          pinPrompt: pinPrompt,
          cancel: cancel,
        ),
    askPin: _remoteAccessHost.askRemotePin,
  );

  late final _remoteHostRequester = RemoteHostRequester(
    viewer: _remoteViewer,
    requester: _sourceRequester,
    vaultId: () => activeVault?.id,
    isSaved: (id) => hosts.any((saved) => saved.id == id),
    createTab: _addDeviceTab,
    uploadPending: (vaultId) async {
      if (await refreshPendingCountForVault(vaultId) > 0) {
        await synchronize(
          background: true,
          suppressSuccessNotice: true,
        ).timeout(const Duration(seconds: 10));
      }
    },
    openViaEgress: (host, tab, plan) =>
        _openTerminalTab(host, reuseTab: tab, sourcePlan: plan),
    deviceName: (id) => _sourceDeviceName(id) ?? _remoteDeviceName(id),
    failureMessage: _connectFailureMessage,
    noteReconnectFailure: _noteReconnectFailure,
    requestSync: _automaticSync.hintReceived,
    userInfoPrompt: () => askSshUserInfoInTab,
  );

  /// What the session reporter sees of this controller's tabs (tests).
  @visibleForTesting
  List<RemoteReportedTab> get remoteReportedTabsForTesting =>
      _AppSessionReporterHost(this).tabs.toList();

  /// The device that spawned [tabId] on this device while it is still a
  /// spawned session (for the tab's "remote" badge).
  String? remoteSpawnedBy(String tabId) =>
      remoteTerminalAttachments.spawnedBy(tabId);

  /// Whether A's tab [tab] is shown right now: its size is authoritative
  /// (I16). Shown means the active tab of the terminal page, a pane of the
  /// shown split, or a tab in its own live window.
  bool _terminalTabShown(TerminalTabSession tab) {
    if (tab.closed || workspaceLocked) return false;
    if (tab.detached) return true;
    if (page != WorkspacePage.terminal) return false;
    return _activeTerminalTabId == tab.id ||
        RemoteTerminalPanes.instance.shown(tab.id);
  }

  Future<List<RemoteSerialPort>> _localSerialPortsForRemote() async {
    final candidates = await _remoteSerialAccess.ports();
    final open = {
      for (final tab in _terminalTabs.values)
        if (!tab.closed && tab.consoleSerialPort != null) tab.consoleSerialPort!,
    };
    return [
      for (final port in candidates.take(remoteSerialPortLimit))
        RemoteSerialPort(
          port.path,
          port.label,
          available: port.available,
          busy: open.contains(port.path),
        ),
    ];
  }

  /// Target side of `spawn.console`: opens a shell ([serialPort] null) or a
  /// serial port as a new tab WITHOUT activating it, so A's active tab and
  /// page never change (I17), and tags it as spawned by [spawnedBy]. Never
  /// shows a permission prompt. Returns null when the console could not
  /// start; no tab is left behind then.
  Future<String?> openRemoteSpawnedConsole({
    String? serialPort,
    int baudRate = 115200,
    required String spawnedBy,
  }) async {
    String? id;
    try {
      id = await _openConsoleTab(
        serialPort: serialPort,
        baudRate: baudRate,
        activate: false,
        consoleOpener: serialPort == null
            ? null
            : () => _remoteSerialAccess.open(serialPort, baudRate),
      );
    } on Object {
      return null;
    }
    final tab = id == null ? null : _terminalTabs[id];
    if (tab == null) return null;
    if (tab.state != 'connected' || tab.console == null) {
      await closeTerminalTab(tab.id);
      return null;
    }
    remoteTerminalAttachments.registerSpawned(tab.id, spawnedBy);
    return tab.id;
  }

  /// The `spawn.session` handler registered with Remote Access (null on
  /// Web, which is never a target). Tests route requester OPENs to it.
  SpawnSessionHandler? remoteSessionSpawnHandler;

  // ---------------------------------------------------------------------------
  // spawn.session, target side (design §7.7a): saved Hosts this device opens
  // for another device of the account, as ordinary tabs of its own.
  // ---------------------------------------------------------------------------

  /// The connect state and prompts of tabs opened for another device, by
  /// tab id, while the tab is open.
  late final _remoteOpenedHosts = RemoteOpenedHosts(
    _AppRemoteHostWorkspace(this),
  );

  /// Shows that [deviceName] opened [hostName] here as tab [tabId] (AppShell:
  /// a top-right notice with a Show action). The tab is not selected.
  void Function(String tabId, String deviceName, String hostName)?
  onRemoteHostOpened;

  /// Asks a keyboard-interactive request inside tab [tabId]'s pane (AppShell).
  /// Used for tabs opened for another device: the request is answered there
  /// too, and it never covers what this device's user is working in.
  RemoteUserInfoPrompt? askSshUserInfoInTab;

  /// The device a remote viewer of [tabId] is attached from, when the tab
  /// was opened for that device (its remote badge).
  String? remoteOpenedForAttached(String tabId) {
    final device = _terminalTabs[tabId]?.remoteOpenedFor;
    if (device == null) return null;
    return remoteTerminalAttachments.viewerDevices(tabId).contains(device)
        ? device
        : null;
  }

  /// Open a saved Host locally for another device, without activating it.
  Future<String> openRemoteSpawnedHost(RemoteHostSpawnRequest request) =>
      _remoteOpenedHosts.openSpawnedHost(request);

  String _remoteDeviceName(String deviceId) =>
      remoteDeviceDisplayName(deviceId) ??
      (deviceId.length > 8 ? deviceId.substring(0, 8) : deviceId);

  /// The name of another device of this account in remote-access messages
  /// and badges: its advert name, else the name the handshake learnt for it
  /// as a requester of this device, else the account's device list loaded
  /// here (design §13: advert, activity, enrollment name). A requester with
  /// Remote Access off never advertises, so only the latter two name it.
  /// Null when nothing here knows its name.
  String? remoteDeviceDisplayName(String deviceId) {
    String? named(String? name) {
      final value = name?.trim();
      return value == null || value.isEmpty || value == deviceId ? null : value;
    }

    return named(remoteAccess.directory.device(deviceId)?.name) ??
        named(_sourceRequester.directory.device(deviceId)?.name) ??
        remoteAccess.requesterName(deviceId) ??
        named(deviceDisplayName(deviceId));
  }

  /// Attach to an existing session, requesting a free lease for [control].
  Future<String?> openRemoteSession(
    RemoteTargetRef target,
    RemoteSessionInfo session, {
    bool control = false,
  }) => _remoteViewer.openRemoteSession(
    target,
    session,
    control: control,
    remoteDesktopAttachOpener: remoteDesktopAttachOpener,
  );

  /// Opens [session], a tab of [host] that device [deviceId] shares, from
  /// the Home list: selects the tab of this window already showing it, else
  /// attaches a new one titled with [host]'s name. [control] asks for the
  /// controller lease, granted only while nobody else holds it (it is never
  /// taken over from here).
  Future<String?> openDeviceHostWindow(
    String deviceId,
    RemoteSessionInfo session, {
    required HostRecord host,
    required bool control,
  }) async {
    for (final tab in terminalTabs) {
      final binding = tab.remote;
      if (binding != null &&
          !tab.closed &&
          binding.deviceId == deviceId &&
          binding.sessionId == session.sessionId) {
        activateTerminalTab(tab.id);
        showWorkspacePage(WorkspacePage.terminal);
        return tab.id;
      }
    }
    return openRemoteSession(
      RemoteTargetRef(deviceId, instanceId: session.instanceId),
      session.withLabel(host.name),
      control: control,
    );
  }

  /// Replaces [RemoteAccessController.openPreviewChannel] (tests).
  @visibleForTesting
  RemotePreviewOpener? remotePreviewChannelForTesting;

  SessionPreview previewDeviceSession(
    String deviceId,
    RemoteSessionInfo session,
  ) => remoteSessionPreview(
    deviceId,
    session,
    remotePreviewChannelForTesting ?? remoteAccess.openPreviewChannel,
  );

  /// A live, view-only thumbnail of the Server Sync window [window]: it
  /// joins the window's output and never types into or resizes it.
  SessionPreview previewCloudSshSession(CloudSshSession window) {
    final api = this.api, vaultId = currentVaultId;
    if (api == null || vaultId.isEmpty || !cloudSshAvailable) {
      return SessionPreview.unavailable();
    }
    return SessionPreview.terminal((resize) async {
      final attachment = await CloudSshApi(
        api,
        vaultId,
      ).attach(window.id, onResize: resize);
      return TerminalPreviewSource(
        output: attachment.output,
        done: attachment.done,
        columns: attachment.columns,
        rows: attachment.rows,
        close: attachment.close,
      );
    });
  }

  Future<String?> openRemoteConsole(
    String deviceId, {
    String? serialPort,
    int baudRate = 115200,
  }) => _remoteViewer.openRemoteConsole(
    deviceId,
    serialPort: serialPort,
    baudRate: baudRate,
  );

  Future<List<RemoteSerialPort>> listRemoteSerialPorts(String deviceId) =>
      _remoteViewer.listRemoteSerialPorts(deviceId);

  Future<void> takeRemoteControl(String tabId, {bool takeover = false}) =>
      _remoteViewer.takeRemoteControl(tabId, takeover: takeover);

  Future<void> releaseRemoteControl(String tabId) =>
      _remoteViewer.releaseRemoteControl(tabId);

  /// Detach locally and leave the other device's session running.
  Future<void> detachRemote(String tabId) => _remoteViewer.detachRemote(tabId);

  /// End a console this device spawned, then close its local tab.
  Future<void> endRemoteSpawned(String tabId) =>
      _remoteViewer.endRemoteSpawned(tabId);

  void _showRemoteAccessNotice(String text, {required bool error}) {
    if (_controllerDisposed) return;
    if (error) {
      errorMessage = text;
      notifyListeners();
    } else {
      _setNotice(text);
    }
  }

  Future<void> _seedRemotePeerPin(
    Object? deviceId,
    Object? key,
    Object? platform,
  ) async {
    if (deviceId is! String || key is! String) return;
    try {
      await remoteAccess.peerPins.seedFromEnrollment(
        deviceId,
        key,
        platform is String ? platform : 'unknown',
      );
    } catch (_) {
      // Seeding is an optimization over first-use pinning (protocol §10.9).
    }
  }

  final SodiumSumo sodium;
  final VaultCrypto crypto;
  final AccountRecoveryCrypto recoveryCrypto;
  final KnownHostDecisionLock _knownHostDecisionLock;
  final ClientDatabase database;
  final ClientSecureStore secureStore;
  @visibleForTesting
  final DateTime Function()? nowForTesting;
  @visibleForTesting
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
  final MobilePushRegistration _mobilePushRegistration;
  @visibleForTesting
  final Future<void> Function()? mobilePushAutoSyncForTesting;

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

  ClientStage stage = ClientStage.server;
  WorkspacePage page = WorkspacePage.hosts;
  @override
  ApiClient? api;
  InstanceInfo? instance;
  late final _instanceTrust = InstanceTrust(
    crypto: crypto,
    secureStore: secureStore,
    publicKeyFingerprint: publicKeyFingerprint,
  );
  PendingInstanceIdentityRecovery? get pendingInstanceIdentityRecovery =>
      _instanceTrust.pendingInstanceIdentityRecovery;
  set pendingInstanceIdentityRecovery(PendingInstanceIdentityRecovery? value) =>
      _instanceTrust.pendingInstanceIdentityRecovery = value;
  PendingInstanceReplacement? get pendingInstanceReplacement =>
      _instanceTrust.pendingInstanceReplacement;
  set pendingInstanceReplacement(PendingInstanceReplacement? value) =>
      _instanceTrust.pendingInstanceReplacement = value;
  bool _confirmingInstanceIdentityRecovery = false;
  AuthSession? _session;
  AuthSession? get session => _session;
  set session(AuthSession? value) {
    _session = value;
    final notifier = _sessionUpdateNotifier;
    if (notifier is ScopedSessionUpdateNotifier) {
      (notifier as ScopedSessionUpdateNotifier).watchScope(
        _currentSessionScope(),
      );
    }
  }

  AccountProfile? _account;
  @override
  AccountProfile? get account => _account;

  /// Replacing the profile is the only way the instance-admin flag changes in
  /// a signed-in session. When it is lost, the admin page selection and the
  /// lists loaded as an administrator go with it: otherwise the workspace
  /// would render Hosts with no sidebar entry highlighted, jump back to the
  /// panel if the flag returned, and show lists cached before the change.
  @override
  set account(AccountProfile? value) {
    final before = instanceAccess;
    final changedAccount =
        _account != null &&
        (_account?.accountId != value?.accountId ||
            _account?.deviceId != value?.deviceId);
    _account = value;
    final after = instanceAccess;
    if (!changedAccount && !after.losesAnythingOf(before)) return;
    if (page == WorkspacePage.admin && !after.opensConsole) {
      page = WorkspacePage.hosts;
    }
    resetInstanceAdministration();
  }
  DeviceIdentity? identity;
  Uint8List? _accountKey;
  late final _recoverySettings = AccountRecoverySettings(
    crypto: crypto,
    recoveryCrypto: recoveryCrypto,
    keysForVault: (vaultId) => _vaultEpochKeys[vaultId],
  );
  String get accountRecoveryStatus => _recoverySettings.status;
  set accountRecoveryStatus(String value) => _recoverySettings.status = value;
  List<AccountRecoveryContext> get accountRecoveryRequiredContexts =>
      _recoverySettings.requiredContexts;
  set accountRecoveryRequiredContexts(List<AccountRecoveryContext> value) =>
      _recoverySettings.requiredContexts = value;
  List<AccountRecoveryContext> get accountRecoveryPresentContexts =>
      _recoverySettings.presentContexts;
  set accountRecoveryPresentContexts(List<AccountRecoveryContext> value) =>
      _recoverySettings.presentContexts = value;
  bool accountRecoveryBusy = false;
  bool? accountMfaEnabled;
  int? accountMfaRecoveryCodesRemaining;
  bool accountMfaBusy = false;
  late final _mobilePush = MobilePushController(
    registration: _mobilePushRegistration,
    secureStore: secureStore,
    current: () => (
      api: api,
      session: session,
      deviceId: identity?.deviceId,
      authenticated: authenticated,
      disposed: _controllerDisposed,
    ),
    onChanged: _notifyListenersIfAlive,
    onNotice: _setNotice,
    onSyncAvailable: () => _handleSyncHint(SyncHint(vaultId: activeVault?.id)),
  );

  bool get mobilePushEnabled => _mobilePush.enabled;
  @visibleForTesting
  set mobilePushEnabled(bool value) => _mobilePush.enabled = value;
  bool get mobilePushBusy => _mobilePush.busy;

  Future<void> setMobilePushEnabled(bool enabled) =>
      _mobilePush.setEnabled(enabled);

  VaultDescriptor? activeVault;
  final Map<String, Uint8List> _vaultKeys = {};

  /// Vaults whose latest verified membership has this account as the only
  /// (Owner) member; see [wallpaperSyncAvailability].
  final Set<String> _soloOwnedVaultIds = {};

  /// Active members per Vault, from its latest verified membership.
  final Map<String, int> _vaultActiveMembers = {};

  static int _activeMembers(Iterable<Object?> members) => members
      .where((member) => member is Map && member['state'] == 'active')
      .length;

  /// Whether [vaultId] has more than one active member.
  bool vaultIsShared(String vaultId) =>
      (_vaultActiveMembers[vaultId] ?? 0) > 1;

  @visibleForTesting
  void setVaultActiveMembersForTesting(String vaultId, int members) {
    _vaultActiveMembers[vaultId] = members;
    _notifyListenersIfAlive();
  }

  /// Who else is connected to a Host, and maintenance marks. Off without
  /// `host_activity_v1`.
  late final HostActivityService hostActivity = HostActivityService(
    scope: _hostActivityScope,
    backend: HostActivityHttpBackend(
      api: () => api,
      seal: _sealMaintenanceNote,
      open: _openMaintenanceNote,
    ),
  );

  /// Tabs seen connected to a saved Host, so they stay reported while
  /// another Vault is selected.
  final Set<String> _hostActivityTabs = {};

  HostActivityScope _hostActivityScope() {
    final account = session?.accountId, base = api?.baseUrl;
    if (account == null ||
        base == null ||
        instance?.capabilities.contains(hostActivityCapability) != true) {
      return HostActivityScope.none;
    }
    final active = !workspaceLocked && stage == ClientStage.workspace;
    final current = activeVault?.id;
    final connections = <HostActivityConnection>[];
    if (active) {
      for (final tab in _terminalTabs.values) {
        final hostId = tab.host?.id;
        final vaultId = tab.cloudVaultId ?? tab.shellHistoryVaultId;
        // Another device's session and a moved tab are reported by their
        // owners; a local console reaches no Host.
        if (tab.closed ||
            tab.state != 'connected' ||
            tab.remote != null ||
            tab.isMoved ||
            tab.console != null ||
            hostId == null ||
            vaultId == null) {
          continue;
        }
        if (vaultId == current && hosts.any((host) => host.id == hostId)) {
          _hostActivityTabs.add(tab.id);
        }
        // A quick connection is not a saved Host.
        if (!_hostActivityTabs.contains(tab.id)) continue;
        connections.add(
          HostActivityConnection(
            tabKey: '${tab.id}:${tab.connectionGeneration}',
            vaultId: vaultId,
            hostId: hostId,
            via:
                tab.cloudSession != null ||
                    tab.sourceRoute == RemoteSourceRoute.server
                ? 'server'
                : tab.sourceRoute == RemoteSourceRoute.device
                ? 'device'
                : 'direct',
          ),
        );
      }
      _hostActivityTabs.removeWhere((id) => !_terminalTabs.containsKey(id));
    }
    return HostActivityScope(
      key: '$base|$account|${session!.deviceId}',
      active: active,
      selfUserId: account,
      selfUsername: authenticatedUsername ?? '',
      currentVaultId: current,
      sharedVaults: {
        for (final vault in [..._vaultDescriptors, ?activeVault])
          if (vault.status == 'active' && vaultIsShared(vault.id)) vault.id,
      },
      connections: connections,
    );
  }

  /// Colleagues joining this window's directly connected terminals
  /// (`terminal_join_v1`). Offered only where host activity is reported too.
  TerminalJoinHost? _terminalJoinHost;
  bool _terminalJoinSyncScheduled = false;

  /// When each offered connection was first seen.
  final Map<String, DateTime> _terminalJoinStarted = {};

  bool get _terminalJoinOffered =>
      instance?.capabilities.contains(terminalJoinCapability) == true &&
      instance?.capabilities.contains(hostActivityCapability) == true;

  TerminalJoinHost _newTerminalJoinHost() => TerminalJoinHost(
    scope: _terminalJoinScope,
    context: _terminalJoinContext,
    api: () => api,
    onProblem: (problem) {
      if (_controllerDisposed || workspaceLocked) return;
      _setNotice(
        problem == TerminalJoinProblem.untrusted
            ? currentL10n.sessionJoinUnverified
            : currentL10n.sessionJoinFailed,
      );
    },
  );

  static String _terminalJoinKey(TerminalTabSession tab) =>
      '${tab.id}:${tab.connectionGeneration}';

  /// The participants of [tab] while it is shared, for either kind of session.
  SharedWindowActions? sharedWindowFor(String tabId) {
    final tab = _terminalTabs[tabId];
    if (tab == null) return null;
    return tab.cloudSsh ??
        _terminalJoinHost?.actionsFor(_terminalJoinKey(tab));
  }

  TerminalJoinContext? _terminalJoinContext(String vaultId) {
    final device = identity, account = session?.accountId, client = api;
    final membership = int.tryParse(
      [..._vaultDescriptors, ?activeVault]
              .where((vault) => vault.id == vaultId)
              .firstOrNull
              ?.membershipVersion ??
          '',
    );
    if (workspaceLocked ||
        device == null ||
        account == null ||
        client == null ||
        membership == null) {
      return null;
    }
    return TerminalJoinContext(
      api: client,
      crypto: crypto,
      identity: device,
      accountId: account,
      username: authenticatedUsername ?? '',
      vaultId: vaultId,
      membershipVersion: membership,
    );
  }

  TerminalJoinScope _terminalJoinScope() {
    final account = session?.accountId, base = api?.baseUrl;
    if (account == null || base == null || !_terminalJoinOffered) {
      return TerminalJoinScope.none;
    }
    final active = !workspaceLocked && stage == ClientStage.workspace;
    final writable = <String>{
      for (final vault in [..._vaultDescriptors, ?activeVault])
        if (vault.status == 'active' &&
            vault.canWrite &&
            vaultIsShared(vault.id))
          vault.id,
    };
    final sources = <TerminalJoinSource>[];
    final keys = <String>{};
    if (active) {
      for (final tab in _terminalTabs.values) {
        final hostId = tab.host?.id;
        final vaultId = tab.cloudVaultId ?? tab.shellHistoryVaultId;
        // Only a connection this device itself holds to a saved Host.
        if (tab.closed ||
            tab.state != 'connected' ||
            tab.remote != null ||
            tab.isMoved ||
            tab.console != null ||
            tab.cloudSession != null ||
            (tab.connection == null && tab.telnet == null) ||
            hostId == null ||
            vaultId == null ||
            !writable.contains(vaultId) ||
            !_hostActivityTabs.contains(tab.id)) {
          continue;
        }
        final key = _terminalJoinKey(tab);
        keys.add(key);
        sources.add(
          TerminalJoinTab(
            key: key,
            vaultId: vaultId,
            hostId: hostId,
            startedAt: _terminalJoinStarted.putIfAbsent(key, clock.now),
            size: () => (tab.terminal.viewWidth, tab.terminal.viewHeight),
            screen: () => terminalScreenSnapshot(tab.terminal),
            listen: (onOutput) {
              final token = tab.addOutputFanout(onOutput);
              return () => tab.removeOutputFanout(token);
            },
            input: (bytes) async {
              try {
                if (_terminalJoinKey(tab) == key && tab.state == 'connected') {
                  sendTerminalInputFor(
                    tab.id,
                    utf8.decode(bytes, allowMalformed: true),
                  );
                }
              } finally {
                bytes.fillRange(0, bytes.length, 0);
              }
            },
            follow: (size) {
              if (size != null) {
                tab.joinSized = true;
                _followViewerSize(tab, size.$1, size.$2);
                tab.sizeFollow.value = TerminalSizeFollow(size.$1, size.$2);
              } else if (tab.joinSized) {
                tab.joinSized = false;
                _endViewerSize(tab);
              }
            },
            show: (roster) {
              if (_controllerDisposed || identical(tab.cloudRoster.value, roster)) {
                return;
              }
              tab.cloudRoster.value = roster;
              // The tab's attention dot follows the waiting requests.
              _notifyListenersIfAlive();
            },
          ),
        );
      }
    }
    _terminalJoinStarted.removeWhere((key, _) => !keys.contains(key));
    return TerminalJoinScope(
      key: '$base|$account|${session!.deviceId}',
      active: active,
      sources: sources,
    );
  }

  /// After the change that asked for it, so that showing a roster can notify.
  void _syncTerminalJoin() {
    if (_controllerDisposed || _terminalJoinSyncScheduled) return;
    if (_terminalJoinHost == null && !_terminalJoinOffered) return;
    _terminalJoinSyncScheduled = true;
    scheduleMicrotask(() {
      _terminalJoinSyncScheduled = false;
      if (_controllerDisposed) return;
      (_terminalJoinHost ??= _newTerminalJoinHost()).sync();
    });
  }

  void _syncHostActivity() {
    if (_controllerDisposed) return;
    if (instance?.capabilities.contains(hostActivityCapability) != true &&
        !_hostActivityStarted) {
      return;
    }
    _hostActivityStarted = true;
    hostActivity.sync();
  }

  bool _hostActivityStarted = false;

  Future<String> _sealMaintenanceNote(
    String vaultId,
    String hostId,
    String note,
  ) async {
    final key = _vaultKeys[vaultId];
    if (key == null || workspaceLocked) {
      throw StateError(currentL10n.theWorkspaceChanged);
    }
    return sealHostMaintenanceNote(
      crypto,
      vaultKey: key,
      vaultId: vaultId,
      hostId: hostId,
      note: note,
    );
  }

  Future<String?> _openMaintenanceNote(
    String vaultId,
    String hostId,
    String envelope,
  ) async {
    if (workspaceLocked) return null;
    return openHostMaintenanceNote(
      crypto,
      vaultKeys: [?_vaultKeys[vaultId], ...?_vaultEpochKeys[vaultId]?.values],
      vaultId: vaultId,
      hostId: hostId,
      envelope: envelope,
    );
  }

  /// Manager successions in the verified chains, by Vault ID. The server only
  /// asserts that the replaced owner was disabled, so the fact is kept.
  final Map<String, List<MembershipSuccession>> _vaultSuccessions = {};
  List<MembershipSuccession> vaultSuccessions(String vaultId) =>
      List.unmodifiable(_vaultSuccessions[vaultId] ?? const []);

  /// Owner and managers of each Vault, only from its last verified signed
  /// manifest.
  final Map<String, ({String owner, Set<String> managers})> _vaultAuthority =
      {};

  bool get vaultManagersAvailable =>
      instance?.capabilities.contains('membership_roles_v2') == true;

  /// Vaults this account waits to get back into, from the last Vault list.
  List<PendingVaultAccess> get pendingVaultAccess =>
      api?.pendingVaultAccess ?? const [];

  bool isVaultManager(String vaultId, String userId) =>
      _vaultAuthority[vaultId]?.managers.contains(userId) == true;

  @visibleForTesting
  void setVaultAuthorityForTesting(
    String vaultId, {
    required String owner,
    Set<String> managers = const {},
  }) => _vaultAuthority[vaultId] = (owner: owner, managers: {...managers});

  /// This account looks after [vault]'s members as a manager, not as owner.
  bool isActingVaultManager(VaultDescriptor? vault) {
    final accountId = account?.accountId;
    return vault != null &&
        accountId != null &&
        vaultManagersAvailable &&
        vault.role == 'editor' &&
        vault.status == 'active' &&
        vault.canWrite &&
        isVaultManager(vault.id, accountId);
  }

  /// Inviting, delivering keys, changing roles and removing people. Everything
  /// else about a Vault stays with its owner.
  bool canManageVaultMembers(VaultDescriptor? vault) =>
      vault != null &&
      ((vault.role == 'owner' && vault.status == 'active' && vault.canWrite) ||
          isActingVaultManager(vault));
  final Map<String, Map<String, Uint8List>> _vaultEpochKeys = {};

  /// Copies of an open Vault's keys for reading it without selecting it:
  /// `epoch:membershipVersion` to key, `''` for the current one. Empty while
  /// locked. The caller wipes them.
  Map<String, Uint8List> vaultReadKeys(String vaultId) {
    final key = _vaultKeys[vaultId];
    if (key == null || workspaceLocked) return {};
    return {
      '': Uint8List.fromList(key),
      for (final entry in (_vaultEpochKeys[vaultId] ?? const {}).entries)
        entry.key: Uint8List.fromList(entry.value),
    };
  }
  final Map<String, String> _revisionIds = {};
  final Set<String> pendingKnownHostRecordIds = {};
  final Map<String, String> _knownNames = {};

  /// Vault ID -> organization it is attached to (team Vaults), from the
  /// latest `GET /vaults` answer of this session.
  Map<String, ({String id, String name})> _vaultOrganizations = const {};

  /// The organization a Vault belongs to, or null for a personal Vault (or
  /// a server that does not report it).
  ({String id, String name})? vaultOrganization(String vaultId) =>
      _vaultOrganizations[vaultId];

  void _rememberVaultOrganizations(
    Iterable<VaultDescriptor> remote, {
    bool notify = true,
  }) {
    final next = <String, ({String id, String name})>{
      for (final vault in remote)
        if (vault.organizationId != null)
          vault.id: (
            id: vault.organizationId!,
            name: vault.organizationName ?? '',
          ),
    };
    final same =
        next.length == _vaultOrganizations.length &&
        next.entries.every((e) => _vaultOrganizations[e.key] == e.value);
    if (same) return;
    _vaultOrganizations = next;
    if (notify) {
      _defaultHomeSource();
      notifyListeners();
    }
  }

  /// Re-reads which Vaults are attached to an organization. Best effort:
  /// labels keep their last value when the request fails or the session
  /// changed meanwhile.
  Future<void> refreshVaultOrganizations() async {
    final client = api;
    final auth = authScopeToken;
    if (client == null || client.accessToken == null) return;
    try {
      final remote = await client.vaults();
      if (!identical(api, client) || authScopeToken != auth) return;
      _rememberVaultOrganizations(remote);
    } on Object {
      // Keep the cached mapping.
    }
  }
  Future<void>? _recoverySyncFuture;
  bool _recoverySyncRequested = false;
  late final _fullRecovery = FullAccountRecovery(
    crypto: crypto,
    recoveryCrypto: recoveryCrypto,
    secureStore: secureStore,
  );
  bool get hasPreparedFullAccountRecovery => _fullRecovery.hasPending;
  final List<HostRecord> hosts = [];
  final List<CredentialRecord> credentials = [];
  final List<GroupRecord> groups = [];
  final List<SnippetRecord> snippets = [];
  final List<ShellHistoryRecord> shellHistoryRecords = [];
  final List<WorkspaceRecord> savedWorkspaces = [];

  /// Records that carry an open-workspace snapshot (see
  /// [OpenWorkspaceSnapshot]); kept out of [savedWorkspaces].
  final List<WorkspaceRecord> _openWorkspaceRecords = [];

  /// The Vault whose records are in the lists above; null until they are.
  String? vaultRecordsLoadedFor;

  /// Scopes (server, account, Vault) whose open tabs the browser client has
  /// already brought back, or decided not to, since the page was loaded.
  final Set<String> openWorkspaceRestoreHandled = {};

  /// How many tabs were closed one by one ([closeTerminalTab]), as opposed
  /// to all being dropped by a lock, a sign-out or a Vault change.
  int terminalTabClosures = 0;
  String? activeSavedWorkspaceId;
  // A saved Workspace contains layout intent only. Runtime SSH tab bindings
  // stay in memory and are cleared with their tab/Vault; they are never synced.
  final Map<String, Map<String, String>> _workspacePaneTerminalTabIds = {};
  final Map<String, TmuxAttachHandle> _tmuxAttachHandles = {};
  final Map<String, SshExecCancellation> _tmuxOperationCancellations = {};
  final Set<String> _workspaceTmuxBusyKeys = {};
  int _stagedWorkspaceSelectionGeneration = 0;
  // Reserve a pane before any asynchronous credential fingerprinting begins.
  // Otherwise rapid duplicate Connect actions can both observe an empty pane
  // binding and open independent SSH tabs for the same pane.
  final Map<({String vaultId, String workspaceId, String paneId}), Future<void>>
  _workspacePaneConnectFlights = {};
  bool _snippetExecutionInProgress = false;
  bool _shellHistorySyncEnabled = false;
  bool _shellHistorySyncEnableInProgress = false;
  int _shellHistorySyncPreferenceGeneration = 0;
  Future<void> _shellHistorySyncWriteQueue = Future<void>.value();
  final List<KnownHostRecord> knownHosts = [];
  final List<VaultPreferenceRecord> preferences = [];

  /// Account wallpaper records of the active Vault (normally at most one).
  final List<VaultWallpaperRecord> wallpaperRecords = [];
  String? preferenceError;
  final Map<String, _PreferenceTupleConflictState> _preferenceConflicts = {};
  bool _unsupportedVaultPreferencePresent = false;
  bool _preferenceRepairScanFailed = false;
  _PreferenceTupleConflictState _preferenceConflictState(
    String scope,
    String key,
    String platformFamily,
  ) => _preferenceConflicts.putIfAbsent(
    _preferenceTupleKey(scope, key, platformFamily),
    _PreferenceTupleConflictState.new,
  );

  _PreferenceTupleConflictState get _defaultSectionConflictState =>
      _preferenceConflictState(
        VaultPreferenceRecord.workspaceScope,
        VaultPreferenceRecord.defaultSectionKey,
        VaultPreferenceRecord.allPlatforms,
      );

  _PreferenceTupleConflictState get _terminalFontSizeConflictState =>
      _preferenceConflictState(
        VaultPreferenceRecord.workspaceScope,
        VaultPreferenceRecord.terminalFontSizeKey,
        VaultPreferenceRecord.allPlatforms,
      );

  _PreferenceTupleConflictState get _terminalThemeConflictState =>
      _preferenceConflictState(
        VaultPreferenceRecord.workspaceScope,
        VaultPreferenceRecord.terminalThemeKey,
        VaultPreferenceRecord.allPlatforms,
      );

  _PreferenceTupleConflictState get _terminalShortcutsConflictState =>
      _preferenceConflictState(
        VaultPreferenceRecord.workspaceScope,
        VaultPreferenceRecord.terminalShortcutsKey,
        VaultPreferenceRecord.allPlatforms,
      );

  List<VaultPreferenceRecord> get defaultSectionConflictCandidates =>
      List.unmodifiable(_defaultSectionConflictState.candidates);
  List<VaultPreferenceRecord> get terminalFontSizeConflictCandidates =>
      List.unmodifiable(_terminalFontSizeConflictState.candidates);
  List<VaultPreferenceRecord> get terminalThemeConflictCandidates =>
      List.unmodifiable(_terminalThemeConflictState.candidates);
  List<VaultPreferenceRecord> get terminalShortcutsConflictCandidates =>
      List.unmodifiable(_terminalShortcutsConflictState.candidates);
  WorkspaceRecord? get activeSavedWorkspace => activeSavedWorkspaceId == null
      ? null
      : savedWorkspaces
            .where((item) => item.id == activeSavedWorkspaceId)
            .firstOrNull;

  TerminalTabSession? workspacePaneTerminalTab(
    String workspaceId,
    String paneId,
  ) {
    final workspace = savedWorkspaces
        .where((item) => item.id == workspaceId)
        .firstOrNull;
    final pane = workspace?.panes
        .where((item) => item.paneId == paneId)
        .firstOrNull;
    if (pane == null) return null;
    final tabId = _workspacePaneTerminalTabIds[workspaceId]?[paneId];
    final tab = tabId == null ? null : _terminalTabs[tabId];
    if (tab == null || tab.closed || tab.host?.id != pane.hostId) return null;
    return tab;
  }

  WorkspaceSessionDescriptor? workspacePaneSessionDescriptor(
    String workspaceId,
    String paneId,
  ) {
    final workspace = savedWorkspaces
        .where((item) => item.id == workspaceId)
        .firstOrNull;
    final pane = workspace?.panes
        .where((item) => item.paneId == paneId)
        .firstOrNull;
    if (pane == null) return null;
    return workspace!.sessionDescriptors
        .where(
          (descriptor) =>
              descriptor.paneId == paneId && descriptor.hostId == pane.hostId,
        )
        .firstOrNull;
  }

  bool workspacePaneTmuxBusy(String workspaceId, String paneId) =>
      _workspaceTmuxBusyKeys.contains(
        _workspaceTmuxKey(activeVault?.id, workspaceId, paneId),
      );

  bool workspacePaneTmuxAttached(String workspaceId, String paneId) {
    final tab = workspacePaneTerminalTab(workspaceId, paneId);
    return tab != null && _tmuxAttachHandles.containsKey(tab.id);
  }

  bool get hasDefaultSectionPreferenceConflict =>
      _defaultSectionConflictState.repairRequired;
  bool get defaultSectionConflictRepairBusy =>
      _defaultSectionConflictState.repairBusy;
  String? get defaultSectionConflictRetainedRecordId =>
      _defaultSectionConflictState.retainedRecordId;
  bool get hasTerminalFontSizePreferenceConflict =>
      _terminalFontSizeConflictState.repairRequired;
  bool get terminalFontSizeConflictRepairBusy =>
      _terminalFontSizeConflictState.repairBusy;
  String? get terminalFontSizeConflictRetainedRecordId =>
      _terminalFontSizeConflictState.retainedRecordId;
  bool get hasTerminalThemePreferenceConflict =>
      _terminalThemeConflictState.repairRequired;
  bool get terminalThemeConflictRepairBusy =>
      _terminalThemeConflictState.repairBusy;
  String? get terminalThemeConflictRetainedRecordId =>
      _terminalThemeConflictState.retainedRecordId;
  bool get hasTerminalShortcutsPreferenceConflict =>
      _terminalShortcutsConflictState.repairRequired;
  bool get terminalShortcutsConflictRepairBusy =>
      _terminalShortcutsConflictState.repairBusy;
  String? get terminalShortcutsConflictRetainedRecordId =>
      _terminalShortcutsConflictState.retainedRecordId;
  int get terminalFontSize {
    final state = _terminalFontSizeConflictState;
    final matches = preferences
        .where((item) => item.isTerminalFontSize)
        .toList(growable: false);
    if (_preferenceRepairScanFailed ||
        state.repairRequired ||
        matches.length != 1) {
      return VaultPreferenceRecord.defaultTerminalFontSize;
    }
    return matches.single.terminalFontSizeValue;
  }

  VaultTerminalThemeChoice get terminalTheme {
    final state = _terminalThemeConflictState;
    final matches = preferences
        .where((item) => item.isTerminalTheme)
        .toList(growable: false);
    if (_preferenceRepairScanFailed ||
        state.repairRequired ||
        matches.length != 1) {
      return VaultPreferenceRecord.defaultTerminalTheme;
    }
    return matches.single.terminalThemeValue;
  }

  TerminalShortcutBindings get terminalShortcutBindings {
    final state = _terminalShortcutsConflictState;
    final matches = preferences
        .where((item) => item.isTerminalShortcuts)
        .toList(growable: false);
    if (_preferenceRepairScanFailed ||
        state.repairRequired ||
        matches.length != 1) {
      return VaultPreferenceRecord.defaultTerminalShortcuts;
    }
    return matches.single.terminalShortcutBindings;
  }

  bool get databaseRecoveryRequired =>
      databaseQuarantineRegistry.hasQuarantinedDatabase;
  bool _defaultWorkspaceAppliedForVault = false;
  int _recordsLoadGeneration = 0;
  int _vaultSelectionGeneration = 0;
  int _vaultSelectionRequestGeneration = 0;
  int _authContextGeneration = 0;
  int _apiGeneration = 0;
  final VerifiedSignerDirectoryCache _verifiedSignerDirectoryCache =
      VerifiedSignerDirectoryCache();
  int _vaultLoadGeneration = 0;
  bool _vaultLoadsBlocked = false;
  final Set<Future<void>> _vaultLoadCompletions = {};
  final Map<SyncRepository, Future<void>> _retiredRepositoryDrains = {};
  final Map<String, Set<Uint8List>> _pendingVaultKeyBufferWipes = {};
  Future<void> _groupMutationTail = Future<void>.value();
  List<Map<String, dynamic>> devices = [];
  List<Map<String, dynamic>> vaultDeviceRows = [];
  String? vaultDeviceRowsVaultId;
  bool vaultDeviceRowsLoading = false;
  String? vaultDeviceRowsError;
  int _vaultDeviceRowsRequestGeneration = 0;
  List<Map<String, dynamic>> vaultMembers = [];
  List<VaultPresenceDevice> vaultPresenceDevices = [];
  bool vaultPresenceLoading = false;
  String? vaultPresenceError;
  Timer? _vaultPresenceHeartbeatTimer;
  Timer? _deviceActivityTimer;
  ApiClient? _deviceActivityClient;
  Future<void>? _deviceActivityReport;
  // The last immediate heartbeat, so a restart right after it (workspace
  // open followed by Vault selection) does not trip the server's 5 s limit.
  ({String vaultId, Object? session, DateTime at})? _lastVaultPresenceBeat;
  final Map<String, Future<void>> _vaultPresenceRefreshRequests = {};
  int _vaultPresenceRequestGeneration = 0;
  bool vaultMembershipBusy = false;
  bool _vaultMembershipChangeActive = false;
  List<Map<String, dynamic>> openConflicts = [];
  List<ConflictFeedReviewItem> feedConflictItems = [];
  List<ConflictFeedReviewItem> _allFeedConflictItems = [];
  List<AuditEvent> auditPageEvents = [];

  /// Who the audit page can name: usernames by account ID and device rows by
  /// device ID.
  final Map<String, String> auditUserNames = {};
  final Map<String, Map<String, dynamic>> auditDeviceRows = {};
  AuditScope auditScope = AuditScope.account;
  String? auditNextCursor;
  bool auditHasMore = false;
  bool auditLoading = false;
  String? auditError;
  int auditPageIndex = 0;
  final List<String?> _auditPageCursors = [null];
  int _auditRequestGeneration = 0;
  final Map<String, TerminalTabSession> _terminalTabs = {};
  late final void Function() _stopConnectivityListener;
  bool _controllerDisposed = false;
  final List<String> _terminalTabOrder = [];
  String? _activeTerminalTabId;
  List<SftpName> _legacySftpEntries = [];
  String? serverUrl;
  String? _authenticatedUsername;
  late final _sessionRefresh = SessionRefreshService(
    lock: _sessionRefreshLock,
    updates: _sessionUpdateNotifier,
    secureStore: secureStore,
    live: () => (
      client: api,
      session: session,
      username: _authenticatedUsername,
      profileAccountId: account?.accountId,
      supportsRetry: instance?.capabilities.contains('refresh_retry_v1') == true,
    ),
    replaceSession: (value) => session = value,
    clearSession: (client, base, username, auth) => _clearLocalAuthenticatedState(
      expectedApi: client,
      expectedBase: base,
      expectedUsername: username,
      expectedSession: auth,
    ),
    setNotice: (message) => noticeMessage = message,
    onChanged: notifyListeners,
  );

  /// The signed-in account's username. [_authenticatedUsername] is what was
  /// typed at sign-in, possibly the email, and stays the name this device
  /// files its session under.
  String? get authenticatedUsername => _authenticatedUsername == null
      ? null
      : account?.username ?? _authenticatedUsername;

  bool _isCurrentAccountName(String name) =>
      name == _authenticatedUsername ||
      name == account?.username ||
      name == account?.email;

  /// Whether the server gives accounts an email beside the username.
  @override
  bool get accountEmailAvailable =>
      instance?.capabilities.contains('account_email_v1') ?? false;

  /// What [ApiClient.prelogin] answers for the signed-in account. An
  /// administrator may have renamed it since this device last asked, and the
  /// server answers a name it doesn't know with made-up parameters; the
  /// account id tells them apart.
  Future<Map<String, dynamic>> preloginCurrentAccount(ApiClient client) async {
    final name = authenticatedUsername;
    if (name == null) throw StateError(currentL10n.signInFirst);
    final accountId = session?.accountId ?? account?.accountId;
    final prelogin = await client.prelogin(name);
    final answered = prelogin['account_id'];
    if (answered == null || answered == accountId) return prelogin;
    final profile = await client.accountProfile();
    final current = profile.username;
    if (profile.accountId != accountId || current == null || current == name) {
      return prelogin;
    }
    if (account?.accountId == accountId) account = profile;
    return client.prelogin(current);
  }

  /// Root administrator. Admins and auditors are [instanceAccess].
  @override
  bool get isInstanceAdmin => account?.policy['instance_admin'] == true;
  InstanceAccess get instanceAccess =>
      InstanceAccess.fromPolicy(account?.policy);
  @override
  bool canInstance(String capability) => instanceAccess.can(capability);
  bool get instanceRolesAvailable =>
      instance?.capabilities.contains('instance_roles_v1') ?? false;
  String? get currentAccountId =>
      account?.accountId ?? _vaultPrincipal?.accountId;

  String? get hostSortScope => hostSortScopeFor(activeVault?.id);

  String? hostSortScopeFor(String? vaultId) {
    final accountId = currentAccountId;
    final server = api?.baseUrl ?? serverUrl;
    if (accountId == null || vaultId == null || server == null) return null;
    return cloudHostSortScope(server, accountId, vaultId);
  }

  void noteHostRequested(HostRecord host) {
    if (workspaceLocked) return;
    HostSortController.instance.requested(hostSortScope, [host.id]);
  }

  @override
  bool isCurrentAdminAccount(String userId) => currentAccountId == userId;

  @visibleForTesting
  set authenticatedUsernameForTesting(String? value) =>
      _authenticatedUsername = value;
  String? errorMessage;
  String? noticeMessage;
  bool busy = false;
  bool vaultLifecycleBusy = false;
  bool accountLifecycleBusy = false;
  bool accountPasswordChangeBusy = false;
  late final _passwordChange = AccountPasswordChange(
    crypto: crypto,
    requireApi: _requireApi,
    preloginCurrentAccount: preloginCurrentAccount,
    onCommitted: _applyPasswordChange,
  );
  String? accountDeletionPurgeAfter;
  bool archiveBusy = false;
  String? archiveProgress;
  String? archiveFailurePhase;
  Completer<void>? _archiveOperationDrained;
  late final _passes = SyncPassScheduler<SyncRepository>(
    synchronize: synchronize,
    now: nowForTesting,
  );
  bool get syncing => _passes.syncing;
  set syncing(bool value) => _passes.syncing = value;
  bool workspaceLocked = false;
  final _lockedReceive = LockedReceiveCoordinator();
  int get lockedInboxReceivedCount => _lockedReceive.receivedCount;
  set lockedInboxReceivedCount(int value) =>
      _lockedReceive.receivedCount = value;
  bool snapshotRecoveryActive = false;
  Future<void>? _snapshotRecoveryFuture;
  Future<void>? _membershipRefreshFuture;
  bool _membershipRefreshActive = false;
  Completer<void>? _vaultInvitationAcceptanceCompletion;
  int _knownHostDecisionGeneration = 0;
  String syncStatus = 'idle';
  int pendingCount = 0;
  int receivedCount = 0;
  int conflictCount = 0;
  int unavailableRecordCount = 0;
  final Map<String, String> _jumpHostRouteIssues = {};
  final Map<String, String> _hostGroupReferenceIssues = {};
  final Set<String> _unavailableGroupRecordIds = {};

  /// Hosts whose decrypted Jump Host chain cannot be followed safely.
  ///
  /// The diagnostic is derived from the current in-memory Vault snapshot. It
  /// never changes the encrypted records, so each device can display and repair
  /// the same malformed route independently.
  Map<String, String> get jumpHostRouteIssues {
    _rebuildJumpHostRouteIssues();
    return Map.unmodifiable(_jumpHostRouteIssues);
  }

  String? jumpHostRouteIssueForHost(String hostId) =>
      jumpHostRouteIssues[hostId];

  int get jumpHostRouteIssueCount => jumpHostRouteIssues.length;

  /// Hosts whose saved Group reference does not resolve in the latest
  /// complete, decrypted Vault projection. This is a diagnostic only: it
  /// never rewrites the encrypted Host record or its sync outbox entry.
  Map<String, String> get hostGroupReferenceIssues =>
      Map.unmodifiable(_hostGroupReferenceIssues);

  String? hostGroupReferenceIssueForHost(String hostId) =>
      _hostGroupReferenceIssues[hostId];

  int get hostGroupReferenceIssueCount => _hostGroupReferenceIssues.length;

  List<HostRecord> get hostsNeedingGroupRepair => List.unmodifiable(
    hosts.where((host) => _hostGroupReferenceIssues.containsKey(host.id)),
  );
  DateTime? lastSuccessfulSyncAt;
  String? syncCheckpointServerGeneration;

  // Local edits can change the checkpoint to 'pending' while the server is
  // still unreachable. Keep connectivity separate from that durable state.
  Object? _offlineScope;
  bool get _offline => browserReportsOffline || _offlineScope == authScopeToken;

  String _syncFailureStatus(Object error) {
    if (isConnectionFailure(error)) {
      _offlineScope = authScopeToken;
      return 'offline';
    }
    if (error is ApiException) {
      _offlineScope = null;
      return error.code.toLowerCase();
    }
    return 'retry_wait';
  }

  /// A successful transfer can still leave records this client cannot display.
  String get syncDisplayStatus {
    if (_offline &&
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
  HostRecord? selectedHost;

  /// Host snapshot associated with the active live SSH session.
  /// `selectedHost` is a UI selection and can change without reconnecting.
  HostRecord? get connectedHost => activeTerminalTab?.host;
  set connectedHost(HostRecord? value) {
    final tab = _compatibilityTerminalTab(create: value != null);
    if (tab == null) return;
    tab.host = value;
  }

  /// Backward-compatible alias for the active tab's connection.
  SshConnection? get terminalConnection => activeTerminalTab?.connection;
  set terminalConnection(SshConnection? value) {
    final tab = _compatibilityTerminalTab(create: value != null);
    if (tab == null) return;
    tab.host ??= selectedHost;
    tab.connection = value;
    tab.state = value == null ? 'disconnected' : 'connected';
  }

  List<TerminalTabSession> get terminalTabs => List.unmodifiable(
    _terminalTabOrder
        .map((id) => _terminalTabs[id])
        .whereType<TerminalTabSession>(),
  );
  String? get activeTerminalTabId => _activeTerminalTabId;
  TerminalTabSession? get activeTerminalTab =>
      _activeTerminalTabId == null ? null : _terminalTabs[_activeTerminalTabId];
  TerminalTabSession? terminalTabFor(String? id) =>
      id == null ? null : _terminalTabs[id];

  /// Starts an opt-in Bash shell-integration binding for [tabId]. The returned
  /// command is for the user to inspect and paste into the interactive shell;
  /// it is never sent over SSH by this method. Completed events are stored in
  /// the account/device's encrypted local history when that scope is present.
  String enableShellIntegrationFor(String tabId) {
    final tab = _terminalTabs[tabId];
    if (tab == null || !_isTerminalTabOpen(tab) || tab.connection == null) {
      throw StateError(currentL10n.connectThisTerminalBeforeEnablingShell);
    }
    return tab.enableShellIntegration();
  }

  void disableShellIntegrationFor(String tabId) {
    final tab = _terminalTabs[tabId];
    if (tab == null) return;
    tab.disableShellIntegration();
  }

  bool shellIntegrationActiveFor(String tabId) =>
      _terminalTabs[tabId]?.shellIntegration?.isActive ?? false;

  List<ShellIntegrationCompletedCommand> shellIntegrationHistoryFor(
    String tabId,
  ) {
    final tab = _terminalTabs[tabId];
    if (tab == null) return const <ShellIntegrationCompletedCommand>[];
    final combined = <String, ShellIntegrationCompletedCommand>{};
    for (final command in tab.shellIntegrationHistory) {
      combined[_shellHistoryEventKey(command)] = command;
    }
    final vaultId = tab.shellHistoryVaultId;
    if (vaultId != null && activeVault?.id == vaultId) {
      for (final record in shellHistoryRecords.where(
        (item) => item.hostRecordId == tab.host?.id,
      )) {
        final command = ShellIntegrationCompletedCommand(
          commandId: 0,
          command: record.command,
          exitStatus: record.exitStatus,
          startedAt: DateTime.fromMillisecondsSinceEpoch(
            record.startedAtMs,
            isUtc: true,
          ),
          completedAt: DateTime.fromMillisecondsSinceEpoch(
            record.completedAtMs,
            isUtc: true,
          ),
        );
        combined[_shellHistoryEventKey(command)] = command;
      }
    }
    final ordered = combined.values.toList()
      ..sort((left, right) {
        final time = left.completedAt.compareTo(right.completedAt);
        return time == 0 ? left.command.compareTo(right.command) : time;
      });
    if (ordered.length > maxShellIntegrationHistoryCommands) {
      return List.unmodifiable(
        ordered.skip(ordered.length - maxShellIntegrationHistoryCommands),
      );
    }
    return List.unmodifiable(ordered);
  }

  /// Returns bounded, single-line suggestions for one connected terminal.
  /// History is scoped to that tab's Host; only plain, one-line Bash Snippets
  /// are included so selection cannot submit a multi-line script or expand a
  /// Credential parameter.
  List<String> terminalCommandSuggestionsFor(String tabId, String query) {
    final tab = _terminalTabs[tabId];
    if (tab == null ||
        tab.closed ||
        tab.connection == null ||
        tab.host == null) {
      return const <String>[];
    }
    final history = shellIntegrationHistoryFor(tabId)
        .where((command) => _isSafeTerminalSuggestion(command.command))
        .map(
          (command) => ShellHistoryCompletionEntry(
            id: 'history:${command.commandId}:${command.completedAt.toUtc().microsecondsSinceEpoch}',
            command: command.command,
            completedAt: command.completedAt,
          ),
        );
    final snippetPreviews = snippets
        .where(
          (snippet) =>
              snippet.shell == 'bash' &&
              snippet.executionMode == SnippetExecutionMode.script &&
              snippet.parameters.isEmpty &&
              _isSafeTerminalSuggestion(snippet.body),
        )
        .map(
          (snippet) =>
              ShellHistorySnippetPreview(id: snippet.id, command: snippet.body),
        );
    return const ShellHistoryCompletionProvider().suggest(
      history: history,
      snippets: snippetPreviews,
      query: query,
      limit: 10,
    );
  }

  /// Inserts a still-valid suggestion into the active connected terminal.
  /// The input contains no line terminator; the user must explicitly press
  /// Enter to execute it.
  bool insertTerminalCommandSuggestionFor(String tabId, String command) {
    final tab = _terminalTabs[tabId];
    if (tab == null ||
        tab.closed ||
        tab.connection == null ||
        tab.host == null ||
        _activeTerminalTabId != tabId ||
        !_isSafeTerminalSuggestion(command) ||
        !terminalCommandSuggestionsFor(
          tabId,
          command,
        ).contains(command.trim())) {
      return false;
    }
    sendTerminalInputFor(tabId, command.trim());
    return true;
  }

  bool get shellHistorySyncEnabled => _shellHistorySyncEnabled;

  Future<void> loadShellHistorySyncPreference({
    bool Function()? isCurrent,
  }) async {
    if (isCurrent != null && !isCurrent()) return;
    final generation = ++_shellHistorySyncPreferenceGeneration;
    final vaultId = activeVault?.id;
    final currentSession = session;
    final currentIdentity = identity;
    final baseUrl = api?.baseUrl ?? serverUrl;
    if (vaultId == null ||
        currentSession == null ||
        currentIdentity == null ||
        baseUrl == null) {
      _shellHistorySyncEnabled = false;
      _shellHistorySyncEnableInProgress = false;
      return;
    }
    var enabled = false;
    try {
      enabled = await secureStore.terminalHistorySyncEnabled(
        baseUrl: baseUrl,
        accountId: currentSession.accountId,
        deviceId: currentIdentity.deviceId,
        vaultId: vaultId,
      );
    } on Object {
      // A secure-store read failure must fail closed without blocking unlock.
    }
    if (activeVault?.id != vaultId ||
        session?.accountId != currentSession.accountId ||
        identity?.deviceId != currentIdentity.deviceId ||
        (api?.baseUrl ?? serverUrl) != baseUrl ||
        generation != _shellHistorySyncPreferenceGeneration ||
        (isCurrent != null && !isCurrent())) {
      return;
    }
    _shellHistorySyncEnabled = enabled;
    _shellHistorySyncEnableInProgress = false;
    notifyListeners();
  }

  Future<void> setShellHistorySyncEnabled(bool enabled) async {
    ++_shellHistorySyncPreferenceGeneration;
    final vault = activeVault;
    final currentSession = session;
    final currentIdentity = identity;
    final baseUrl = api?.baseUrl ?? serverUrl;
    if (vault == null ||
        currentSession == null ||
        currentIdentity == null ||
        baseUrl == null) {
      throw StateError(currentL10n.chooseAndUnlockAVaultFirst);
    }
    if (enabled &&
        (!vault.canWrite ||
            vault.status != 'active' ||
            _repository?.vaultId != vault.id ||
            _repository?.canWrite != true ||
            _repository?.deletionPending == true)) {
      throw StateError(currentL10n.theCurrentVaultIsReadOnly6);
    }
    if (!enabled) {
      _shellHistorySyncEnabled = false;
      _shellHistorySyncEnableInProgress = false;
      notifyListeners();
      Object? preferenceError;
      StackTrace? preferenceStack;
      try {
        await secureStore.setTerminalHistorySyncEnabled(
          baseUrl: baseUrl,
          accountId: currentSession.accountId,
          deviceId: currentIdentity.deviceId,
          vaultId: vault.id,
          enabled: false,
        );
      } on Object catch (error, stackTrace) {
        preferenceError = error;
        preferenceStack = stackTrace;
      }
      bool sameDeviceScope() =>
          identical(identity, currentIdentity) &&
          session?.accountId == currentSession.accountId &&
          (api?.baseUrl ?? serverUrl) == baseUrl;
      if (sameDeviceScope()) {
        await _shellHistorySyncWriteQueue;
      }
      final vaultKey = _vaultKeys[vault.id];
      if (sameDeviceScope() && vaultKey != null) {
        final currentRepository = _repository;
        final pendingOperations = await database.allPendingOperations(
          vault.id,
          instanceId: currentRepository?.vaultId == vault.id
              ? currentRepository!.instanceId
              : null,
          serverSpaceId: currentRepository?.vaultId == vault.id
              ? currentRepository!.serverSpaceId
              : null,
        );
        for (final operation in pendingOperations) {
          if (!sameDeviceScope() ||
              !identical(_vaultKeys[vault.id], vaultKey)) {
            break;
          }
          if (operation.status != 'queued') continue;
          final dynamic envelope;
          try {
            envelope = jsonDecode(operation.envelopeJson);
          } on Object {
            continue;
          }
          if (envelope is! Map || envelope['header'] is! Map) continue;
          final header = envelope['header'] as Map;
          if (header['device_id'] != currentIdentity.deviceId ||
              header['operation'] != 'create' ||
              header['vault_id'] != vault.id ||
              header['record_id'] != operation.recordId) {
            continue;
          }
          final Map<String, dynamic> plaintext;
          try {
            plaintext = await crypto.decryptRecord(
              vaultKey: vaultKey,
              envelope: Map<String, dynamic>.from(envelope),
              authorPublicKey: currentIdentity.signing.publicKey,
            );
          } on Object catch (_, stackTrace) {
            preferenceError = StateError(
              currentL10n.thePendingVaultRecordsCouldntBe,
            );
            preferenceStack = stackTrace;
            break;
          }
          if (!sameDeviceScope() ||
              !identical(_vaultKeys[vault.id], vaultKey) ||
              plaintext['type'] != 'shellHistory') {
            continue;
          }
          await database.discardQueuedCreateOperationIfUncommitted(
            vaultId: vault.id,
            recordId: operation.recordId,
            instanceId: currentRepository?.vaultId == vault.id
                ? currentRepository!.instanceId
                : null,
            serverSpaceId: currentRepository?.vaultId == vault.id
                ? currentRepository!.serverSpaceId
                : null,
          );
        }
      } else if (sameDeviceScope() && preferenceError == null) {
        preferenceError = StateError(
          currentL10n.thePendingCommandHistoryCouldntBe,
        );
        preferenceStack = StackTrace.current;
      }
      if (preferenceError != null) {
        Error.throwWithStackTrace(preferenceError, preferenceStack!);
      }
      return;
    }

    final repository = _repository;
    if (repository == null || repository.vaultId != vault.id) {
      throw StateError(currentL10n.theCurrentVaultSyncRepositoryIsnt);
    }
    final localHistory = _newShellHistoryRepository();
    if (localHistory == null) {
      throw StateError(currentL10n.thisDevicesEncryptedHistoryRepositoryIsnt);
    }
    _shellHistorySyncEnableInProgress = true;
    try {
      final eligibleHostIds = hosts.map((host) => host.id).toSet();
      final entries = await localHistory.load();
      if (activeVault?.id != vault.id || !identical(_repository, repository)) {
        throw StateError(currentL10n.theVaultWasSwitchedCommandHistory);
      }
      for (final entry in entries) {
        if (!eligibleHostIds.contains(entry.hostId)) continue;
        await _enqueueShellHistoryVaultRecord(
          repository: repository,
          vaultId: vault.id,
          record: ShellHistoryRecord(
            id: entry.entryId,
            hostRecordId: entry.hostId,
            command: entry.command,
            exitStatus: entry.exitStatus,
            startedAtMs: entry.startedAt.toUtc().millisecondsSinceEpoch,
            completedAtMs: entry.completedAt.toUtc().millisecondsSinceEpoch,
            sourceDeviceId: currentIdentity.deviceId,
          ),
        );
      }
      await _shellHistorySyncWriteQueue;
      if (activeVault?.id != vault.id || !identical(_repository, repository)) {
        throw StateError(currentL10n.theVaultWasSwitchedCommandHistory);
      }
      await secureStore.setTerminalHistorySyncEnabled(
        baseUrl: baseUrl,
        accountId: currentSession.accountId,
        deviceId: currentIdentity.deviceId,
        vaultId: vault.id,
        enabled: true,
      );
      _shellHistorySyncEnabled = true;
      _shellHistorySyncEnableInProgress = false;
      await reloadRecords();
      _automaticSync.scheduleEdit();
      notifyListeners();
    } catch (_) {
      if (!_shellHistorySyncEnabled) {
        _shellHistorySyncEnableInProgress = false;
      }
      rethrow;
    } finally {
      localHistory.close();
    }
  }

  Future<void> clearTerminalShellHistoryFor(String tabId) async {
    final tab = _terminalTabs[tabId];
    if (tab == null) return;
    tab.shellHistoryRestorationGeneration++;
    final repository = tab.shellHistoryRepository;
    final hostId = tab.host?.id;
    if (repository != null && hostId != null) {
      await tab.shellHistoryPersistenceQueue;
      await repository.clear(hostId: hostId);
    }
    if (_isTerminalTabOpen(tab)) tab.clearShellIntegrationHistory();
  }

  void _clearShellIntegrationFor(
    TerminalTabSession tab, {
    bool clearHistory = false,
  }) {
    tab.disableShellIntegration(clearHistory: clearHistory);
  }

  void _notifyListenersIfAlive() {
    if (!_controllerDisposed) notifyListeners();
  }

  List<SftpName> get sftpEntries =>
      activeTerminalTab?.sftpEntries ?? _legacySftpEntries;
  set sftpEntries(List<SftpName> value) {
    final tab = activeTerminalTab;
    if (tab == null) {
      _legacySftpEntries = value;
    } else {
      tab.sftpEntries = value;
    }
  }

  String get sftpPath => activeTerminalTab?.sftpPath ?? '/';

  Future<bool> Function(String endpoint, String fingerprint)? askTrustHost;
  Future<bool> Function(KnownHostApprovalRequest request)? askTrustHostApproval;

  /// The newest host-key review that is waiting or in progress, and how many
  /// approvals given in reviews have been stored.
  _HostKeyReviewTurn? _hostKeyReview;
  int _hostKeyApprovalsStored = 0;
  Future<List<String>?> Function(
    HostRecord host,
    SSHUserInfoRequest request,
    Future<void> cancelled,
  )?
  askSshUserInfo;
  late final AutoSyncCoordinator _automaticSync;
  late final SyncHintClient _syncHints;
  final SessionRefreshLock _sessionRefreshLock;
  late final SessionUpdateNotifier _sessionUpdateNotifier =
      sessionUpdateNotifierForTesting ?? createSessionUpdateNotifier();
  late final SessionCredentialsObserver _sessionCredentialsObserver =
      SessionCredentialsObserver(
        updates: _sessionUpdateNotifier.updates,
        readLatest: _readSharedSessionCredentials,
        currentScope: _currentSessionScope,
        currentCredentials: () {
          final current = session;
          return current == null ? null : _sessionCredentialsFor(current);
        },
        apply: _sessionRefresh.applyShared,
        onExpiredSnapshot: () => unawaited(_refreshSessionForSyncHint()),
        onSessionRemoved: (expectedCredentials) => _handleRemoteSessionEnd(
          removed: true,
          expectedCredentials: expectedCredentials,
        ),
        onRefreshUnrecoverable: (expectedCredentials) =>
            _handleRemoteSessionEnd(
              removed: false,
              expectedCredentials: expectedCredentials,
            ),
      );

  // An authenticated account can temporarily have no accessible Vault (for
  // example after membership revocation or while an owner has not created a
  // replacement). Keep the account workspace available for device management
  // and Vault creation; Vault-scoped operations still require a repository.
  bool get authenticated => session != null && stage == ClientStage.workspace;
  bool get mobilePushSupported => _mobilePushRegistration.supported;
  bool get mobilePushConfigured => _mobilePushRegistration.configured;
  bool get accountPasswordChangePending => _passwordChange.hasPending;
  List<VaultDescriptor> get vaults => _vaultDescriptors;
  @visibleForTesting
  SyncRepository? get repositoryForTesting => _repository;
  @visibleForTesting
  void invalidateKnownHostDecisionProofsForTesting() {
    _knownHostDecisionGeneration++;
  }

  List<VaultDescriptor> _vaultDescriptors = [];
  String get currentVaultId => activeVault?.id ?? '';
  int get vaultSelectionGeneration => _vaultSelectionGeneration;
  String get currentVaultName =>
      _knownNames[currentVaultId] ?? currentL10n.personalVault;
  String vaultNameFor(String vaultId) =>
      _knownNames[vaultId] ??
      currentL10n.vaultSubstring(vaultId.substring(0, 8));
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
    for (final item in _allFeedConflictItems) {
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

  bool get auditHasPrevious => auditPageIndex > 0;
  bool get canReadActiveVaultAudit =>
      activeVault != null &&
      const {'owner', 'editor'}.contains(activeVault!.role);
  List<AuditEvent> get visibleAuditEvents => auditPageEvents
      .where(
        (event) => switch (auditScope) {
          AuditScope.account => event.scope == 'account',
          AuditScope.activeVault =>
            canReadActiveVaultAudit &&
                event.scope == 'vault' &&
                event.vaultId == activeVault?.id,
        },
      )
      .toList(growable: false);

  bool restoringStoredSession = false;

  /// Whether it is known if a session was saved here. It stays false when
  /// the server or this device's storage couldn't be asked.
  bool storedSessionChecked = false;

  /// The account this device was last used with when the app started.
  String? lastDeviceAccountId;

  /// Whether [lastDeviceAccountId] is still being read.
  bool readingLastDeviceAccount = false;

  /// Restoring a saved session neither waits for this nor fails with it.
  Future<void> _readLastDeviceAccount(String baseUrl) async {
    readingLastDeviceAccount = true;
    try {
      lastDeviceAccountId =
          await secureStore.deviceAccountId(baseUrl) ??
          (await secureStore.sessionResumeHint(baseUrl))?.accountId;
    } on Object {
      lastDeviceAccountId = null;
    }
    readingLastDeviceAccount = false;
    if (!_controllerDisposed) notifyListeners();
  }

  Timer? _restoreRetry;
  int _restoreRetrySeconds = 3;
  // Keep the offline view mounted while a retry is in flight. A slow
  // request can finish normally, without a second concurrent token rotation.
  Timer? _restoreDeadline;
  bool _restoreOffline = false;
  bool get waitingForSessionRestore => _restoreOffline;
  late final _offlineDirectory = OfflineHostDirectoryCache(
    secureStore,
    _sessionRefreshLock,
  );
  OfflineHostDirectory? get offlineHosts => _offlineDirectory.visible;
  late final _offlineRestore = _OfflineWorkspaceRestore(this);
  AppController? get cachedWorkspace => _offlineRestore.visible;
  OfflineVaultCatalog? get _cacheSource => null;
  bool get usingCachedWorkspace => _cacheSource != null;

  // Local Vault and SSH checks need an owner, never a bearer session.
  ({String accountId, String deviceId})? get _vaultPrincipal {
    final live = session;
    if (live != null) {
      return (accountId: live.accountId, deviceId: live.deviceId);
    }
    final hint = _cacheSource?.hint;
    if (hint == null || _controllerDisposed || workspaceLocked) return null;
    return (accountId: hint.accountId, deviceId: hint.deviceId);
  }

  Map<String, CachedVault> _verifiedVaults = {};

  void _showOfflineRestore(String? base) {
    if (_controllerDisposed) return;
    _restoreOffline = true;
    unawaited(_offlineDirectory.read(base, _notifyListenersIfAlive));
    if (session == null) unawaited(_offlineRestore.show(base));
    notifyListeners();
  }

  void _endOfflineRestore() {
    _restoreDeadline?.cancel();
    _restoreDeadline = null;
    _restoreRetry?.cancel();
    _restoreRetry = null;
    _restoreRetrySeconds = 3;
    _restoreOffline = false;
    _offlineRestore.hide();
    _offlineDirectory.hide();
  }

  void cancelSessionRestoreRetry() {
    if (restoringStoredSession) return;
    _endOfflineRestore();
    notifyListeners();
  }

  bool _serverUnavailable(Object error) =>
      isConnectionFailure(error) ||
      (error is ApiException &&
          !error.rejectsSession &&
          error.code != 'VAULT_ACCESS_REVOKED' &&
          (error.isRetryable ||
              error.statusCode == 401 ||
              error.statusCode == 403 ||
              error.code == 'INVALID_RESPONSE'));

  // Keep the sign-in form out of the way while a saved session awaits
  // verification. A retry always repeats instance pinning and the live check.
  void _waitForSessionRestore(String? base) {
    final generation = authScopeToken;
    errorMessage = currentL10n.couldntConnectToTheServer;
    _showOfflineRestore(base);
    _restoreRetry = Timer(Duration(seconds: _restoreRetrySeconds), () {
      _restoreRetry = null;
      if (!_controllerDisposed &&
          authScopeToken == generation &&
          session == null) {
        unawaited(restoreLastServer());
      }
    });
    _restoreRetrySeconds = (_restoreRetrySeconds * 2).clamp(3, 30);
  }

  Future<void> restoreLastServer() async {
    if (restoringStoredSession || _controllerDisposed || session != null) {
      return;
    }
    _restoreRetry?.cancel();
    _restoreRetry = null;
    String? resumeBase;
    restoringStoredSession = true;
    notifyListeners();
    try {
      final saved = await secureStore.lastServerSelection();
      if (_controllerDisposed) return;
      if (saved != null &&
          (!serverHostedClient ||
              serverOriginOf(saved.baseUrl) == serverHostedOrigin)) {
        resumeBase = saved.baseUrl;
        unawaited(_readLastDeviceAccount(saved.baseUrl));
      }
      if (resumeBase != null || serverHostedClient) {
        serverUrl = resumeBase ?? serverHostedOrigin;
        if (browserReportsOffline) {
          _showOfflineRestore(resumeBase);
        } else if (!_restoreOffline) {
          _restoreDeadline = Timer(const Duration(seconds: 4), () {
            if (restoringStoredSession) _showOfflineRestore(resumeBase);
          });
        }
      }
      if (serverHostedClient) {
        // The browser build signs in to the server it was served by, never
        // to an address remembered from somewhere else. A session saved for
        // another address is left alone and simply not used here.
        await configureHostedServer(showBusy: false);
        if (resumeBase != null) await _restoreStoredSessionLocked();
        storedSessionChecked = true;
        return;
      }
      serverUrl = saved?.baseUrl;
      if (saved != null) {
        // The insecure-option choice is restored only together with the exact
        // address it was saved for.
        if (saved.allowInsecure) {
          await configureInsecureServer(saved.baseUrl, showBusy: false);
        } else {
          await configureServer(saved.baseUrl, showBusy: false);
        }
        await _restoreStoredSessionLocked();
      } else {
        notifyListeners();
      }
      storedSessionChecked = true;
    } on Object catch (error) {
      if (_controllerDisposed) return;
      if (pendingInstanceIdentityRecovery != null) {
        errorMessage = _instanceIdentityRecoveryMessage;
        notifyListeners();
        return;
      }
      if (error is InstanceReplacedException) {
        // Not a storage problem: say what actually happened so the user is
        // not sent to check browser settings.
        errorMessage = error.message;
        notifyListeners();
        return;
      }
      if (session == null &&
          (resumeBase != null || serverHostedClient) &&
          _serverUnavailable(error)) {
        // An HTTP denial is not permission to display the cached directory.
        final unavailable =
            isConnectionFailure(error) ||
            (error is ApiException &&
                (error.statusCode >= 500 || error.statusCode == 408));
        _waitForSessionRestore(unavailable ? resumeBase : null);
        return;
      }
      // Keep implementation or platform details out of user-visible startup
      // errors. A storage failure should leave the server onboarding screen
      // available so the user can retry after adjusting browser settings.
      errorMessage = switch (error) {
        ApiTransportException() ||
        SyncReadTransportUnavailableException() ||
        TimeoutException() => currentL10n.couldntConnectToTheServer,
        ApiException(isRetryable: true) =>
          currentL10n.couldntConnectToTheServer,
        _ => currentL10n.couldntReadLocalSecuritySettingsCheck,
      };
      notifyListeners();
    } finally {
      _restoreDeadline?.cancel();
      _restoreDeadline = null;
      if (_restoreRetry == null) _endOfflineRestore();
      restoringStoredSession = false;
      if (!_controllerDisposed) notifyListeners();
    }
  }

  Future<void> _restoreStoredSessionLocked() async {
    final client = api;
    if (_controllerDisposed ||
        client == null ||
        stage != ClientStage.login ||
        pendingInstanceIdentityRecovery != null ||
        pendingInstanceReplacement != null ||
        session != null) {
      return;
    }
    final apiGeneration = _apiGeneration;
    final authGeneration = _authContextGeneration;
    bool isCurrent() =>
        !_controllerDisposed &&
        identical(api, client) &&
        _apiGeneration == apiGeneration &&
        _authContextGeneration == authGeneration &&
        stage == ClientStage.login &&
        session == null;
    final hint = await secureStore.sessionResumeHint(client.baseUrl);
    if (hint == null || !isCurrent()) return;
    String? checkedToken;
    AccountProfile? verifiedProfile;
    try {
      verifiedProfile = await _sessionRefresh.resume(
        client: client,
        hint: hint,
        isCurrent: isCurrent,
        onCheckedToken: (token) => checkedToken = token,
        publish: (credentials) {
          _offlineDirectory.hide();
          _authenticatedUsername = hint.username.trim().toLowerCase();
          session = AuthSession(
            accountId: credentials.accountId,
            deviceId: credentials.deviceId,
            accessToken: credentials.accessToken,
            refreshToken: credentials.refreshToken,
            expiresIn: credentials.accessExpiresAt
                .difference(DateTime.now().toUtc())
                .inSeconds
                .clamp(0, 86400),
            vaults: const [],
          );
          _sessionRefresh.recordExpiry(credentials.accessExpiresAt);
          client.accessToken = credentials.accessToken;
          workspaceLocked = true;
          _vaultLoadsBlocked = true;
          stage = ClientStage.workspace;
          errorMessage = null;
          noticeMessage = currentL10n.theSignInSessionWasRestored;
          notifyListeners();
        },
      );
    } catch (error) {
      if (!isCurrent()) {
        _sessionRefresh.restoreAccessToken(client);
        return;
      }
      client.accessToken = null;
      if (_serverUnavailable(error)) rethrow;
      // Stop showing records immediately, before the secure-store cleanup.
      _offlineRestore.hide();
      _offlineDirectory.hide();
      _notifyListenersIfAlive();
      await _offlineDirectory.discard(
        client.baseUrl,
        hint,
        checkedToken,
        isCurrent: isCurrent,
      );
      if (!isCurrent()) return;
      noticeMessage = null;
      notifyListeners();
      return;
    }
    if (verifiedProfile != null) {
      final cached = cachedWorkspace;
      final preferred = cached?.currentAccountId == hint.accountId &&
              cached?.identity?.deviceId == hint.deviceId &&
              cached?.api?.baseUrl == client.baseUrl
          ? cached?.currentVaultId
          : null;
      _offlineRestore.hide();
      if (cached != null) _notifyListenersIfAlive();
      await _offlineRestore.drained;
      if (_controllerDisposed || _authContextGeneration != authGeneration) return;
      await _restoreRememberedWorkspace(
        client,
        verifiedProfile,
        authGeneration,
        hint,
        preferred,
      );
    }
  }

  Future<Map<String, Object>?> _rememberedKeyBinding(
    AccountProfile profile,
  ) async {
    final info = instance;
    if (info == null || profile.accountId.isEmpty || profile.deviceId.isEmpty) {
      return null;
    }
    final digest = await cryptography.Sha256().hash(
      utf8.encode(canonicalJson(profile.accountKeyEnvelope)),
    );
    return {
      'instance_id': info.instanceId,
      'server_space_id': info.serverSpaceId,
      'account_id': profile.accountId,
      'device_id': profile.deviceId,
      'envelope_version': profile.accountKeyEnvelopeVersion,
      'envelope_sha256': base64Encode(digest.bytes),
    };
  }

  // Only a verified, unlocked workspace can replace the signed catalog and
  // fallback directory. Neither contains decrypted Vault records or keys.
  Future<void> _cacheOfflineHosts({bool force = false}) async {
    final client = api;
    final profile = account;
    final auth = session;
    final info = instance;
    final username = _authenticatedUsername;
    if (client == null ||
        auth == null ||
        profile == null ||
        username == null ||
        info == null ||
        info.signingPublicKey.isEmpty ||
        workspaceLocked ||
        identity?.deviceId != auth.deviceId ||
        profile.accountId != auth.accountId ||
        profile.deviceId != auth.deviceId ||
        _accountKey == null ||
        vaultRecordsLoadedFor != activeVault?.id) {
      return;
    }
    final generation = authScopeToken;
    final vault = activeVault;
    final selection = _vaultSelectionGeneration;
    final hint = SessionResumeHint(
      username: username,
      accountId: auth.accountId,
      deviceId: auth.deviceId,
    );
    final verified = _verifiedVaults;
    final descriptors = _vaultDescriptors;
    await _offlineDirectory.write(
      baseUrl: client.baseUrl,
      hint: hint,
      catalog: OfflineVaultCatalog(hint, info, {
        for (final item in descriptors)
          if (verified[item.id] case final cached? when cached.matches(item))
            item.id: cached,
      }, vault?.id),
      refreshToken: auth.refreshToken,
      signingPublicKey: info.signingPublicKey,
      scope: (generation, vault?.id, verified, descriptors),
      vaultName: currentVaultName,
      hosts: vault?.status == 'active' ? hosts : const [],
      binding: () => _rememberedKeyBinding(profile),
      isCurrent: () =>
          !_controllerDisposed &&
          authScopeToken == generation &&
          _vaultSelectionGeneration == selection &&
          identical(activeVault, vault) &&
          identical(_verifiedVaults, verified) &&
          identical(_vaultDescriptors, descriptors) &&
          identical(session, auth) &&
          identical(api, client) &&
          !workspaceLocked,
      force: force,
    );
  }

  Future<void> _rememberAccountKey() async {
    final client = api;
    final profile = account;
    final key = _accountKey;
    final auth = session;
    if (client == null ||
        profile == null ||
        key == null ||
        auth == null ||
        profile.accountId != auth.accountId ||
        profile.deviceId != auth.deviceId ||
        identity?.deviceId != auth.deviceId ||
        workspaceLocked) {
      return;
    }
    final generation = _authContextGeneration;
    final binding = await _rememberedKeyBinding(profile);
    if (binding == null) return;
    try {
      await _sessionRefreshLock.run(() async {
        if (_controllerDisposed ||
            !identical(api, client) ||
            !identical(session, auth) ||
            _authContextGeneration != generation ||
            workspaceLocked ||
            !identical(_accountKey, key)) {
          return;
        }
        final latest = await secureStore.readSessionCredentials(
          client.baseUrl,
          _authenticatedUsername ?? '',
          auth.deviceId,
        );
        if (latest?.refreshToken != auth.refreshToken) return;
        await secureStore.saveRememberedAccountKey(
          client.baseUrl,
          binding: binding,
          accountKey: key,
        );
      });
      await _cacheOfflineHosts(force: true);
    } catch (_) {
      // OS keychain availability must not prevent a successful manual unlock.
    }
  }

  Future<void> _restoreRememberedWorkspace(
    ApiClient client,
    AccountProfile profile,
    int generation,
    SessionResumeHint hint,
    String? preferredVaultId,
  ) async {
    final auth = session;
    if (auth == null) return;
    bool current() =>
        !_controllerDisposed &&
        identical(api, client) &&
        identical(session, auth) &&
        _authContextGeneration == generation &&
        workspaceLocked;
    Future<void> discardDirectory() => _offlineDirectory.discard(
      client.baseUrl,
      hint,
      auth.refreshToken,
      isCurrent: current,
    );
    var installedKey = false;
    var completed = false;
    DeviceIdentity? installedIdentity;
    Uint8List? key;
    DeviceIdentity? device;
    try {
      final binding = await _rememberedKeyBinding(profile);
      if (binding == null || !current()) return;
      key = await secureStore.rememberedAccountKey(
        client.baseUrl,
        binding: binding,
      );
      if (!current()) return;
      if (key == null) {
        await discardDirectory();
        return;
      }
      device = await secureStore.loadDevice(client.baseUrl, crypto);
      if (!current()) return;
      if (device == null || device.deviceId != auth.deviceId) {
        await discardDirectory();
        return;
      }
      // Recheck after keychain I/O under the same lock as logout and rotation.
      await _sessionRefreshLock.run(() async {
        final latest = await secureStore.readSessionCredentials(
          client.baseUrl,
          _authenticatedUsername ?? '',
          auth.deviceId,
        );
        if (!current() ||
            latest?.refreshToken != auth.refreshToken ||
            latest?.accessToken != auth.accessToken) {
          throw const SessionRecoveryRequiredException();
        }
        account = profile;
        identity?.dispose();
        identity = device;
        installedIdentity = device;
        device = null;
        _replaceAccountKey(key!);
        installedKey = true;
        key = null;
      });
      if (!current()) return;
      _vaultLoadsBlocked = false;
      await _loadVaults(auth, preferredVaultId: preferredVaultId);
      if (!current()) return;
      accountRecoveryStatus = profile.recoveryStatus;
      await _finishUnlockedWorkspace();
      completed = true;
      noticeMessage = null;
    } catch (error) {
      if (installedKey && current() && _serverUnavailable(error)) {
        // The live account check succeeded, but hydration lost the network.
        // Retire the partial workspace without deleting the saved login.
        final cleared = await _clearLocalAuthenticatedState(
          expectedSession: auth,
          expectedApi: client,
          expectedBase: client.baseUrl,
          expectedUsername: _authenticatedUsername,
          removeMobilePushEndpoint: false,
          preserveStoredSession: true,
        );
        if (cleared) rethrow;
      }
      if (current()) {
        await discardDirectory();
      }
      // A missing or stale native record leaves manual unlock available.
    } finally {
      if (installedKey &&
          !completed &&
          !_controllerDisposed &&
          identical(api, client) &&
          identical(identity, installedIdentity) &&
          _authContextGeneration == generation) {
        // Drain a partially hydrated repository before retiring its keys, but
        // never revoke credentials that another window may have just rotated.
        workspaceLocked = false;
        await _lockWorkspace(forgetRememberedKey: false);
      }
      key?.fillRange(0, key!.length, 0);
      device?.dispose();
    }
  }

  Future<void> _rememberAuthenticatedSession(
    String username,
    AuthSession auth,
    ApiClient client,
  ) async {
    bool isCurrent() =>
        !_controllerDisposed &&
        identical(api, client) &&
        session?.accountId == auth.accountId &&
        session?.deviceId == auth.deviceId;
    if (!isCurrent()) return;
    try {
      await _sessionRefreshLock.run(() async {
        if (!isCurrent()) return;
        await secureStore.saveSessionResumeHint(
          client.baseUrl,
          SessionResumeHint(
            username: username,
            accountId: auth.accountId,
            deviceId: auth.deviceId,
          ),
        );
      });
    } catch (_) {
      if (isCurrent()) noticeMessage = currentL10n.thisSignInCanContinueBut;
    }
    if (isCurrent()) await _rememberAccountKey();
  }

  /// The development-only permission of the server in use, or null. Bound to
  /// that server's origin; a different or newly configured server never
  /// inherits it.
  InsecureServerPermission? get insecureServer => api?.insecureServer;

  /// Origin shown by the persistent "insecure connection" indicator.
  String? get insecureServerOrigin => insecureServer?.origin;

  Future<void> configureServer(String value, {bool showBusy = true}) =>
      _configureServer(value, showBusy: showBusy, allowInsecure: false);

  /// As [configureServer], with the user's explicit, confirmed,
  /// development-only opt-in for exactly this server address (see
  /// [ApiClient.insecureServer]). Never call it without that confirmation.
  Future<void> configureInsecureServer(String value, {bool showBusy = true}) =>
      _configureServer(value, showBusy: showBusy, allowInsecure: true);

  /// Connects the browser build to the server its page came from (see
  /// [serverHostedClient]). A page loaded over plain `http://` from another
  /// computer is connected with the insecure option, so its warning shows.
  Future<void> configureHostedServer({bool showBusy = true}) =>
      _configureServer(
        serverHostedOrigin,
        showBusy: showBusy,
        allowInsecure: serverHostedOverPlainHttp,
      );

  Future<void> _configureServer(
    String value, {
    required bool showBusy,
    required bool allowInsecure,
  }) async {
    if (_confirmingInstanceIdentityRecovery) {
      throw StateError(currentL10n.serverIdentityConfirmationIsInProgress3);
    }
    final normalized = value.trim().replaceFirst(RegExp(r'/+$'), '');
    if (normalized.isEmpty) {
      throw FormatException(currentL10n.enterTheServerAddress);
    }
    _instanceTrust.discard();
    _setBusy(showBusy);
    ApiClient? candidate;
    try {
      _syncHints.stop();
      candidate =
          (allowInsecure
              ? insecureApiClientFactoryForTesting?.call(normalized)
              : apiClientFactoryForTesting?.call(normalized)) ??
          ApiClient(baseUrl: normalized, allowInsecure: allowInsecure);
      final candidateInfo = await candidate.fetchInstance();
      if (_controllerDisposed) {
        candidate.close();
        return;
      }
      final ServerIdentityPin? previousPin;
      try {
        previousPin = await _instanceTrust.verify(
          candidate.baseUrl,
          candidateInfo,
        );
      } on InstanceReplacedException catch (replaced) {
        final fingerprint = await publicKeyFingerprint(
          candidateInfo.signingPublicKey,
        );
        if (_controllerDisposed) {
          candidate.close();
          return;
        }
        _instanceTrust.retainReplacement(
          candidate,
          replaced.pin,
          candidateInfo,
          fingerprint,
        );
        candidate = null;
        rethrow;
      }
      if (_controllerDisposed) {
        candidate.close();
        return;
      }
      if (previousPin != null) {
        await _instanceTrust.retainRecovery(
          baseUrl: candidate.baseUrl,
          api: candidate,
          info: candidateInfo,
          pin: previousPin,
        );
        candidate = null;
        errorMessage = _instanceIdentityRecoveryMessage;
        notifyListeners();
        throw const InstanceIdentityRecoveryRequiredException();
      }
      final activatingCandidate = candidate;
      candidate = null;
      await _activateConfiguredServer(activatingCandidate, candidateInfo);
    } catch (error) {
      // Before activation starts, this method still owns the temporary client.
      // After that point _activateConfiguredServer owns its lifecycle.
      if (candidate != null && !identical(api, candidate)) candidate.close();
      errorMessage = error is InstanceIdentityRecoveryRequiredException
          ? _instanceIdentityRecoveryMessage
          : _serverConnectionError(error, allowInsecure: allowInsecure);
      rethrow;
    } finally {
      _setBusy(false);
    }
  }

  /// With the insecure option off, a refused plain-HTTP address or an
  /// untrusted certificate points at the option instead of only reporting the
  /// failure. Nothing is relaxed here.
  String _serverConnectionError(Object error, {required bool allowInsecure}) {
    if (!allowInsecure) {
      if (error is ServerUrlRequiresHttpsException) {
        return '${friendlyError(error)} ${currentL10n.insecureServerHttpHint}';
      }
      if (isUntrustedCertificateError(error)) {
        return currentL10n.insecureServerCertificateHint;
      }
    }
    return friendlyError(error);
  }

  Future<void> _activateConfiguredServer(
    ApiClient candidate,
    InstanceInfo candidateInfo,
  ) async {
    final previousApi = api;
    final previousBase = previousApi?.baseUrl;
    final previousSession = session;
    final previousUsername = _authenticatedUsername;
    final generation = ++_apiGeneration;
    var clearStarted = false;
    var clearFinished = false;
    var candidatePublished = false;

    // An ApiClient instance owns its authenticated transport state and may be
    // captured by an in-flight Vault load or repository. Fence those users
    // before awaiting anything, including when the replacement has the same
    // base URL.
    _vaultLoadsBlocked = true;
    ++_vaultLoadGeneration;
    bool activationIsCurrent() =>
        !_controllerDisposed && generation == _apiGeneration;

    try {
      await cancelPreparedAccountRecovery(
        force: true,
        clearStoredPending: false,
      );
      await _waitForVaultLoadCompletions();
      if (!activationIsCurrent() || !identical(api, previousApi)) {
        throw StateError(currentL10n.serverActivationWasSuperseded);
      }

      clearStarted = true;
      final cleared = await _clearLocalAuthenticatedState(
        expectedSession: previousSession,
        expectedApi: previousApi,
        expectedBase: previousBase,
        expectedUsername: previousUsername,
        expectedNoSession: previousSession == null,
        removeMobilePushEndpoint: false,
      );
      clearFinished = true;
      if (!cleared || !activationIsCurrent() || !identical(api, previousApi)) {
        throw StateError(currentL10n.serverActivationWasSuperseded);
      }

      // _clearLocalAuthenticatedState releases its own load fence. Keep loads
      // fenced until the candidate is installed so there is no interval where
      // an old session can start a new request against the old API.
      _vaultLoadsBlocked = true;
      await secureStore.saveLastServerSelection(
        SavedServerSelection(
          baseUrl: candidate.baseUrl,
          allowInsecure: candidate.insecureServer != null,
        ),
      );
      if (!activationIsCurrent() || !identical(api, previousApi)) {
        throw StateError(currentL10n.serverActivationWasSuperseded);
      }

      if (!identical(previousApi, candidate)) previousApi?.close();
      api = candidate;
      candidatePublished = true;
      instance = candidateInfo;
      _resetAuditState();
      serverUrl = candidate.baseUrl;
      stage = candidateInfo.setupRequired
          ? ClientStage.register
          : ClientStage.login;
      errorMessage = null;
      noticeMessage = candidateInfo.setupRequired
          ? currentL10n.thisInstanceIsntInitializedYetCreate
          : null;
      _vaultLoadsBlocked = false;
      if (!candidateInfo.setupRequired) {
        await restorePendingFullAccountRecovery();
      }
      if (!activationIsCurrent() || !identical(api, candidate)) {
        throw StateError(currentL10n.serverActivationWasSuperseded);
      }
      notifyListeners();
    } catch (_) {
      // If cleanup failed before it began, the old authenticated context is
      // still intact and may resume. Once cleanup began, fail closed instead
      // of permitting a partially retired repository or key map to be used.
      if (activationIsCurrent() &&
          !candidatePublished &&
          (!clearStarted || clearFinished)) {
        _vaultLoadsBlocked = false;
      }
      if (candidatePublished && identical(api, candidate)) {
        if (activationIsCurrent()) {
          // The old authenticated scope was already completely cleared before
          // publication. If post-publication recovery restoration fails, drop
          // this candidate instead of leaving a closed client installed.
          _vaultLoadsBlocked = true;
          ++_apiGeneration;
          ++_vaultLoadGeneration;
          await cancelPreparedAccountRecovery(
            force: true,
            clearStoredPending: false,
          );
          api = null;
          instance = null;
          serverUrl = null;
          stage = ClientStage.server;
          _vaultLoadsBlocked = false;
          candidate.close();
        }
      } else if (!candidatePublished &&
          !identical(api, candidate) &&
          !identical(previousApi, candidate)) {
        // Activation owns an unpublished candidate even if a newer request
        // superseded this one while it waited for outstanding work.
        candidate.close();
      }
      rethrow;
    }
  }

  /// Accepts the new instance now answering at a saved address: forgets the
  /// sign-in state this device kept for the previous instance, pins the new
  /// identity and continues to sign-in or first-run setup.
  Future<void> confirmPendingInstanceReplacement() async {
    if (_confirmingInstanceIdentityRecovery) {
      throw StateError(currentL10n.serverIdentityConfirmationIsInProgress);
    }
    final confirm = _instanceTrust.replacementConfirmation();
    _confirmingInstanceIdentityRecovery = true;
    _setBusy(true);
    try {
      final approved = await confirm();
      errorMessage = null;
      await _activateConfiguredServer(approved.client, approved.info);
    } catch (error) {
      errorMessage = friendlyError(error);
      rethrow;
    } finally {
      _confirmingInstanceIdentityRecovery = false;
      if (_controllerDisposed) {
        busy = false;
      } else {
        _setBusy(false);
      }
    }
  }

  Future<void> cancelPendingInstanceIdentityRecovery() async {
    if (_confirmingInstanceIdentityRecovery) {
      throw StateError(currentL10n.serverIdentityConfirmationIsInProgress2);
    }
    final hadPending =
        pendingInstanceIdentityRecovery != null ||
        pendingInstanceReplacement != null;
    _instanceTrust.discard();
    if (hadPending) errorMessage = null;
    notifyListeners();
  }

  Future<void> confirmPendingInstanceIdentityRecovery({
    required String candidateFingerprint,
  }) async {
    if (_confirmingInstanceIdentityRecovery) {
      throw StateError(currentL10n.serverIdentityConfirmationIsInProgress);
    }
    final confirm = _instanceTrust.recoveryConfirmation(candidateFingerprint);
    _confirmingInstanceIdentityRecovery = true;
    _setBusy(true);
    try {
      final approved = await confirm();
      await _activateConfiguredServer(approved.client, approved.info);
    } finally {
      _confirmingInstanceIdentityRecovery = false;
      if (_controllerDisposed) {
        busy = false;
      } else {
        _setBusy(false);
      }
    }
  }

  Future<void> register({
    required String username,
    required String password,
    String? bootstrapToken,
    String? instanceInvitationToken,
    String deviceName = 'Atermius Web',
    String vaultName = 'Personal vault',
  }) async {
    final client = _requireApi();
    final instanceInfo = instance ?? await client.fetchInstance();
    if (password.length < 12) {
      throw FormatException(currentL10n.theMasterPasswordMustBeAt2);
    }
    if (instanceInfo.setupRequired &&
        (bootstrapToken?.trim().isEmpty ?? true)) {
      throw FormatException(currentL10n.enterTheBootstrapToken);
    }
    if (!instanceInfo.setupRequired &&
        (instanceInvitationToken?.trim().isEmpty ?? true)) {
      throw FormatException(currentL10n.enterTheAccountInvitationTokenIssued);
    }
    _setBusy(true);
    noticeMessage = null;
    RegisteredAccount? registration;
    try {
      registration = await registerAccount(
        client: client,
        crypto: crypto,
        secureStore: secureStore,
        instanceInfo: instanceInfo,
        username: username,
        password: password,
        bootstrapToken: bootstrapToken,
        instanceInvitationToken: instanceInvitationToken,
        deviceName: deviceName,
        vaultName: vaultName,
      );
      final registered = registration.session;
      await _saveSessionCredentials(client.baseUrl, username, registered);
      _vaultLoadsBlocked = true;
      _verifiedSignerDirectoryCache.invalidate();
      _offlineDirectory.invalidate();
      ++_authContextGeneration;
      ++_vaultLoadGeneration;
      await _waitForVaultLoadCompletions();
      identity?.dispose();
      identity = registration.takeDevice();
      _vaultLoadsBlocked = false;
      _lockedReceive.resumeSession();
      session = registered;
      if (instanceInfo.setupRequired && identical(instance, instanceInfo)) {
        // The first account now exists. The instance answer from before
        // still said "setup required", so after a sign-out in the same
        // page the sign-in form hid its invitation link and the
        // registration form asked for a bootstrap token again.
        instance = InstanceInfo(
          instanceId: instanceInfo.instanceId,
          serverSpaceId: instanceInfo.serverSpaceId,
          generation: instanceInfo.generation,
          protocolVersion: instanceInfo.protocolVersion,
          setupRequired: false,
          capabilities: instanceInfo.capabilities,
          restoreRetentionDays: instanceInfo.restoreRetentionDays,
          limits: instanceInfo.limits,
          signingPublicKey: instanceInfo.signingPublicKey,
          signingKeyTransitions: instanceInfo.signingKeyTransitions,
          credentialVisibilityDefault:
              instanceInfo.credentialVisibilityDefault,
        );
      }
      _sessionRefresh.recordExpiry(
        _sessionCredentialsFor(registered).accessExpiresAt,
      );
      resetInstanceAdministration();
      account = await client.accountProfile();
      // Registration intentionally returns only vault identifiers and roles.
      // Load the canonical signed membership and device-addressed envelopes
      // from the authenticated Vault endpoints before treating this device as
      // able to unlock or approve access to any Vault.
      await _loadVaults(registered);
      _replaceAccountKey(registration.takeAccountKey());
      accountRecoveryStatus = account?.recoveryStatus ?? 'disabled';
      unawaited(_refreshRecoveryContextsAndUpload());
      _authenticatedUsername = username.trim().toLowerCase();
      _signalSessionUpdate(
        client.baseUrl,
        _sessionCredentialsFor(registered),
        SessionUpdateKind.updated,
      );
      await _afterUnlock(
        password,
        registration.params,
        registered,
        tryUnwrapAccountKey: false,
      );
      await _rememberAuthenticatedSession(username, registered, client);
      _setNotice(currentL10n.thePersonalVaultWasGeneratedAnd);
    } catch (error) {
      errorMessage = friendlyError(error);
      rethrow;
    } finally {
      registration?.dispose();
      _setBusy(false);
    }
  }

  Future<MfaLoginChallenge?> login({
    required String username,
    required String password,
  }) async {
    if (hasPreparedFullAccountRecovery) {
      throw StateError(currentL10n.retryThePendingAccountRecoveryCompletion);
    }
    final client = _requireApi();
    _setBusy(true);
    noticeMessage = null;
    final attempt = SignInAttempt(client, crypto, secureStore);
    var mustVerifyImportedApproval = false;
    try {
      final result = await attempt.password(
        username: username,
        password: password,
        supportsEnrollment: () =>
            instance?.capabilities.contains('password_device_enrollment') ?? false,
      );
      if (result is MfaLoginChallenge) {
        errorMessage = null;
        notifyListeners();
        return result;
      }
      final loggedIn = (result as AuthenticatedLogin).session;
      await _finishAuthenticatedLogin(
        client: client,
        username: username,
        password: password,
        attempt: attempt,
        loggedIn: loggedIn,
        pendingApprovalCallback: (pending) {
          mustVerifyImportedApproval = pending;
        },
      );
      _setNotice(currentL10n.unlockedLocallyTheServerStillStores);
      return null;
    } catch (error) {
      if (mustVerifyImportedApproval && session != null) {
        try {
          await logout();
        } catch (_) {
          // The validation error remains the user-visible failure. logout
          // clears all in-memory keys even if the server is unreachable.
        }
      }
      // On the sign-in form this code means the credentials were rejected;
      // "your session expired" would send the user in circles.
      errorMessage = error is ApiException && error.code == 'AUTH_REQUIRED'
          ? currentL10n.signInCredentialsRejected
          : friendlyError(error);
      rethrow;
    } finally {
      attempt.dispose();
      _setBusy(false);
    }
  }

  Future<void> completeMfaLogin({
    required String username,
    required String password,
    required MfaLoginChallenge challenge,
    required String code,
    required bool useRecoveryCode,
  }) async {
    if (accountLifecycleBusy) {
      throw StateError(currentL10n.anAccountStateActionIsIn);
    }
    if (code.trim().isEmpty ||
        (useRecoveryCode && !challenge.methods.contains('recovery_code')) ||
        (!useRecoveryCode && !challenge.methods.contains('totp'))) {
      throw FormatException(currentL10n.enterAnMfaCodeValidFor);
    }
    final client = _requireApi();
    _setBusy(true);
    noticeMessage = null;
    final attempt = SignInAttempt(client, crypto, secureStore);
    var mustVerifyImportedApproval = false;
    try {
      final loggedIn = await attempt.completeMfa(
        username: username,
        challenge: challenge,
        code: code,
        useRecoveryCode: useRecoveryCode,
      );
      await _finishAuthenticatedLogin(
        client: client,
        username: username,
        password: password,
        attempt: attempt,
        loggedIn: loggedIn,
        pendingApprovalCallback: (pending) {
          mustVerifyImportedApproval = pending;
        },
      );
      _setNotice(currentL10n.mfaVerifiedAndUnlockedLocallyThe);
      errorMessage = null;
    } catch (error) {
      if (mustVerifyImportedApproval && session != null) {
        try {
          await logout();
        } catch (_) {
          // Cleanup in logout clears local credentials even if the network
          // request fails; keep the original validation error for the user.
        }
      }
      errorMessage = attempt.mfaChallengeRejected
          ? friendlyMfaLoginError(error)
          : friendlyError(error);
      rethrow;
    } finally {
      attempt.dispose();
      _setBusy(false);
    }
  }

  Future<bool> _installPasswordVaultKeys(
    ApiClient client,
    AuthSession auth,
    Uint8List accountKey, {
    Set<String>? missingVaults,
    bool Function()? stillCurrent,
  }) async {
    final currentIdentity = identity!;
    bool current() => identical(api, client) &&
        identical(identity, currentIdentity) &&
        (stillCurrent?.call() ?? identical(session, auth));
    return installPasswordVaultKeys(
      client: client,
      crypto: crypto,
      auth: auth,
      accountKey: accountKey,
      currentIdentity: currentIdentity,
      missingVaults: missingVaults,
      requireCurrent: () {
        if (!current()) {
          throw const OperationScopeEndedException(serverCommitted: false);
        }
      },
    );
  }

  Future<void> _uploadPasswordVaultKeys(
    ApiClient client,
    AuthSession auth,
    Uint8List accountKey,
  ) async {
    if (instance?.capabilities.contains('password_device_enrollment') != true) {
      return;
    }
    return uploadPasswordVaultKeys(
      client: client,
      crypto: crypto,
      auth: auth,
      accountKey: accountKey,
      keysForVault: (vaultId) => _vaultEpochKeys[vaultId],
      sessionIsCurrent: () => identical(session, auth),
    );
  }

  Future<void> _finishAuthenticatedLogin({
    required ApiClient client,
    required String username,
    required String password,
    required SignInAttempt attempt,
    required AuthSession loggedIn,
    required void Function(bool pending) pendingApprovalCallback,
  }) async {
    final params = attempt.params;
    await _saveSessionCredentials(client.baseUrl, username, loggedIn);
    _vaultLoadsBlocked = true;
    _verifiedSignerDirectoryCache.invalidate();
    _offlineDirectory.invalidate();
    ++_authContextGeneration;
    ++_vaultLoadGeneration;
    await _waitForVaultLoadCompletions();
    identity?.dispose();
    identity = attempt.takeDevice();
    _vaultLoadsBlocked = false;
    _lockedReceive.resumeSession();
    session = loggedIn;
    _sessionRefresh.recordExpiry(
      _sessionCredentialsFor(loggedIn).accessExpiresAt,
    );
    resetInstanceAdministration();
    Uint8List? accountKey;
    try {
      account = await client.accountProfile();
      accountKey = await crypto.unwrapAccountKey(
        password: password,
        params: params,
        envelope: account!.accountKeyEnvelope,
      );
      _remoteAccessKdf = params;
      if (accountKey.length != 32) {
        throw FormatException(currentL10n.invalidAccountKeyLength);
      }
      if (instance?.capabilities.contains('password_device_enrollment') ??
          false) {
        await _installPasswordVaultKeys(client, loggedIn, accountKey);
      }
      final pendingApproval = await secureStore.pendingDeviceApproval(
        client.baseUrl,
      );
      pendingApprovalCallback(pendingApproval != null);
      await _loadVaults(loggedIn);
      _replaceAccountKey(accountKey);
      accountKey = null;
      accountRecoveryStatus = account?.recoveryStatus ?? 'disabled';
      accountMfaEnabled = null;
      accountMfaRecoveryCodesRemaining = null;
      unawaited(_refreshRecoveryContextsAndUpload());
      if (pendingApproval != null) {
        await _verifyImportedDeviceApproval(pendingApproval);
        pendingApprovalCallback(false);
      }
      _authenticatedUsername = username.trim().toLowerCase();
      _signalSessionUpdate(
        client.baseUrl,
        _sessionCredentialsFor(loggedIn),
        SessionUpdateKind.updated,
      );
      await _afterUnlock(
        password,
        params,
        loggedIn,
        tryUnwrapAccountKey: false,
      );
      await _rememberAuthenticatedSession(username, loggedIn, client);
    } finally {
      accountKey?.fillRange(0, accountKey.length, 0);
    }
  }

  Future<void> _afterUnlock(
    String password,
    KdfParameters params,
    AuthSession auth, {
    required bool tryUnwrapAccountKey,
  }) async {
    if (tryUnwrapAccountKey && account != null) {
      final key = await crypto.unwrapAccountKey(
        password: password,
        params: params,
        envelope: account!.accountKeyEnvelope,
      );
      key.fillRange(0, key.length, 0);
    }
    _remoteAccessKdf = params;
    await _finishUnlockedWorkspace();
    await _rememberAccountKey();
  }

  Future<void> _finishUnlockedWorkspace() async {
    workspaceLocked = false;
    _lockedReceive.receiver = null;
    _vaultLoadsBlocked = false;
    stage = ClientStage.workspace;
    page = WorkspacePage.hosts;
    _defaultWorkspaceAppliedForVault = false;
    await _buildRepository();
    if (activeVault == null) {
      _clearVaultWorkspaceProjection();
      unawaited(_cacheOfflineHosts());
    } else {
      await reloadRecords();
      await refreshSyncStatus();
    }
    _automaticSync.start();
    _startSyncHints();
    _startVaultPresenceHeartbeats();
    unawaited(_mobilePush.restore());
    notifyListeners();
  }

  // Clears only the active in-memory view. Durable encrypted rows, outbox
  // operations, and conflict history stay keyed to their original Vault IDs.
  void _clearVaultWorkspaceProjection({bool preserveSyncStatus = false}) {
    final priorSyncStatus = syncStatus;
    _shellHistorySyncEnabled = false;
    _shellHistorySyncEnableInProgress = false;
    hosts.clear();
    _jumpHostRouteIssues.clear();
    _hostGroupReferenceIssues.clear();
    _unavailableGroupRecordIds.clear();
    credentials.clear();
    groups.clear();
    snippets.clear();
    shellHistoryRecords.clear();
    savedWorkspaces.clear();
    _openWorkspaceRecords.clear();
    vaultRecordsLoadedFor = null;
    activeSavedWorkspaceId = null;
    _workspacePaneTerminalTabIds.clear();
    knownHosts.clear();
    pendingKnownHostRecordIds.clear();
    preferences.clear();
    wallpaperRecords.clear();
    preferenceError = null;
    _resetDefaultSectionConflictRepair();
    _clearVaultDeviceRows();
    selectedHost = null;
    feedConflictItems = const [];
    _allFeedConflictItems = const [];
    openConflicts = [];
    pendingCount = 0;
    receivedCount = 0;
    conflictCount = 0;
    unavailableRecordCount = 0;
    _jumpHostRouteIssues.clear();
    lastSuccessfulSyncAt = null;
    syncCheckpointServerGeneration = null;
    syncStatus = preserveSyncStatus ? priorSyncStatus : 'idle';
    _resetAuditState();
  }

  void _resetDefaultSectionConflictRepair() {
    _preferenceConflicts.clear();
    _unsupportedVaultPreferencePresent = false;
    _preferenceRepairScanFailed = false;
  }

  Future<void> _verifyImportedDeviceApproval(String approvalJson) async {
    final client = _requireApi();
    final currentIdentity = identity;
    final currentAccount = account;
    final currentInstance = instance;
    if (currentIdentity == null ||
        currentAccount == null ||
        currentInstance == null) {
      throw StateError(currentL10n.couldntVerifyTheCurrentDeviceApproval);
    }
    final decoded = jsonDecode(approvalJson);
    if (decoded is! Map<String, dynamic> ||
        decoded['format'] != 'atermius-device-approval-v1' ||
        decoded['account_id'] != currentAccount.accountId ||
        decoded['device'] is! Map ||
        decoded['vault_key_envelopes'] is! List) {
      throw FormatException(currentL10n.theDeviceApprovalFilesAccountOr);
    }
    final rawDevice = Map<String, dynamic>.from(decoded['device'] as Map);
    final card = crypto.verifyDeviceProof(
      accountId: currentAccount.accountId,
      instanceId: currentInstance.instanceId,
      device: rawDevice,
    );
    if (card.deviceId != currentIdentity.deviceId ||
        !listEquals(card.signingPublicKey, currentIdentity.signing.publicKey) ||
        !listEquals(
          card.encryptionPublicKey,
          currentIdentity.encryption.publicKey,
        )) {
      throw FormatException(currentL10n.theDeviceSelfProofInThe);
    }

    final approverId = decoded['approver_device_id'];
    final certificateText = decoded['certificate_signature'];
    if (approverId is! String || certificateText is! String) {
      throw FormatException(currentL10n.theDeviceApprovalCertificateFieldsAre);
    }
    final devices = await client.devices();
    Map<String, dynamic>? approver;
    Map<String, dynamic>? enrolledTarget;
    for (final device in devices) {
      if (device['device_id'] == approverId) approver = device;
      if (device['device_id'] == currentIdentity.deviceId) {
        enrolledTarget = device;
      }
    }
    if (approver == null || enrolledTarget == null) {
      throw FormatException(currentL10n.theApproverOrCurrentDeviceIsnt);
    }
    if (approver['user_id'] != currentAccount.accountId ||
        enrolledTarget['user_id'] != currentAccount.accountId ||
        enrolledTarget['status'] != 'active' ||
        enrolledTarget['signing_public_key'] !=
            card.device['signing_public_key'] ||
        enrolledTarget['encryption_public_key'] !=
            card.device['encryption_public_key']) {
      throw FormatException(currentL10n.theServerDeviceDirectoryDoesntMatch);
    }
    final approvedCapabilityReport = decoded['capability_report'];
    if (approvedCapabilityReport != null) {
      if (approvedCapabilityReport is! Map) {
        throw FormatException(currentL10n.theDeviceCapabilityReportInThe);
      }
      _verifyDeviceCapabilityReport(
        Map<String, dynamic>.from(approvedCapabilityReport),
        expectedAccountId: currentAccount.accountId,
        expectedDeviceId: currentIdentity.deviceId,
        signingPublicKey: card.signingPublicKey,
      );
      if (currentInstance.capabilities.contains('device_capability_reports') &&
          (enrolledTarget['capability_report'] is! Map ||
              canonicalJson(approvedCapabilityReport) !=
                  canonicalJson(enrolledTarget['capability_report']))) {
        throw FormatException(
          currentL10n.theServersDeviceCapabilityReportDoesnt,
        );
      }
    }
    final approverSigningKey = decodeBase64Url(
      approver['signing_public_key'] as String,
    );
    if (!crypto.verifyDeviceApprovalCertificate(
      accountId: currentAccount.accountId,
      approverDeviceId: approverId,
      device: rawDevice,
      signature: certificateText,
      approverSigningPublicKey: approverSigningKey,
    )) {
      throw FormatException(
        currentL10n.theApproverCertificateSignatureIsInvalid,
      );
    }
    await _seedRemotePeerPin(
      approverId,
      approver['signing_public_key'],
      approver['platform'],
    );

    final actualEnvelopes = <String, Map<String, dynamic>>{};
    for (final vault in _vaultDescriptors) {
      for (final envelope in vault.keyEnvelopes) {
        if (envelope['recipient_device_id'] != currentIdentity.deviceId) {
          continue;
        }
        final epoch = envelope['key_epoch']?.toString();
        final version = envelope['membership_version']?.toString();
        if (epoch == null || version == null) continue;
        actualEnvelopes['${vault.id}:$epoch:$version'] = envelope;
      }
    }
    // An account may have no active Vaults. In that case a trusted device
    // approval correctly carries an empty envelope list; the account/device
    // certificate still authenticates the new device.
    final approvalEnvelopes = decoded['vault_key_envelopes'] as List;
    final seen = <String>{};
    for (final rawEnvelope in approvalEnvelopes) {
      if (rawEnvelope is! Map) {
        throw FormatException(currentL10n.theVaultKeyEnvelopeInThe);
      }
      final envelope = Map<String, dynamic>.from(rawEnvelope);
      final vaultId = envelope['vault_id'];
      final recipientId = envelope['recipient_device_id'];
      final epoch = envelope['key_epoch'];
      final version = envelope['membership_version'];
      final signatureText = envelope['signature'];
      if (vaultId is! String ||
          recipientId != currentIdentity.deviceId ||
          epoch is! int ||
          version is! int ||
          signatureText is! String ||
          envelope['envelope'] is! Map) {
        throw FormatException(currentL10n.theKeyEnvelopeContextInThe);
      }
      final tuple = '$vaultId:$epoch:$version';
      if (!seen.add(tuple)) {
        throw FormatException(
          currentL10n.theDeviceApprovalContainsDuplicateVault,
        );
      }
      final signedPayload = <String, Object?>{
        'vault_id': vaultId,
        'recipient_device_id': recipientId,
        'key_epoch': epoch,
        'membership_version': version,
        'envelope': envelope['envelope'],
      };
      final signature = decodeBase64Url(signatureText);
      if (signature.length != 64 ||
          !sodium.crypto.sign.verifyDetached(
            message: Uint8List.fromList(
              utf8.encode(canonicalJson(signedPayload)),
            ),
            signature: signature,
            publicKey: approverSigningKey,
          )) {
        throw FormatException(
          currentL10n.theApprovalKeyEnvelopeSignatureFor(vaultId),
        );
      }
      final stored = actualEnvelopes[tuple];
      if (stored != null &&
          (stored['signer_device_id'] != approverId ||
              stored['signature'] != signatureText ||
              canonicalJson(stored['envelope']) !=
                  canonicalJson(envelope['envelope']))) {
        throw FormatException(
          currentL10n.theServerKeyEnvelopeForVault(vaultId),
        );
      }
      // The approval file captures the envelopes available at enrollment
      // time. While the new device is offline, the server may legitimately
      // add rotation envelopes or stop listing a Vault whose membership was
      // revoked. `_loadVaults` authenticates every currently available
      // envelope against the signed membership chain; compare the original
      // envelope only when its Vault and version are still visible.
      if (stored != null) {
        final opened = await crypto.openVaultKeyEnvelope(
          vaultId: vaultId,
          deviceId: currentIdentity.deviceId,
          identity: currentIdentity,
          keyEnvelope: envelope,
          signerPublicKey: approverSigningKey,
        );
        final expectedKey =
            _vaultEpochKeys[vaultId]?[_vaultVersionKey('$epoch', '$version')];
        final valid = expectedKey != null && listEquals(opened, expectedKey);
        opened.fillRange(0, opened.length, 0);
        if (!valid) {
          throw FormatException(
            currentL10n.theApprovedKeyForVaultVaultid(vaultId),
          );
        }
      }
    }
    await secureStore.clearPendingDeviceApproval(client.baseUrl);
    await secureStore.clearPendingDevice(client.baseUrl);
  }

  void _verifyDeviceCapabilityReport(
    Map<String, dynamic> report, {
    required String expectedAccountId,
    required String expectedDeviceId,
    required Uint8List signingPublicKey,
  }) => crypto.verifyDeviceCapabilityReport(
    report: report,
    expectedAccountId: expectedAccountId,
    expectedDeviceId: expectedDeviceId,
    signingPublicKey: signingPublicKey,
  );

  Future<void> _loadVaults(AuthSession? auth, {String? preferredVaultId}) {
    if (_controllerDisposed || _vaultLoadsBlocked) {
      return Future<void>.error(
        StateError(currentL10n.vaultKeysAreBeingCleared),
      );
    }
    final loadGeneration = ++_vaultLoadGeneration;
    final authContextGeneration = _authContextGeneration;
    final apiGeneration = _apiGeneration;
    final selectionGeneration = _vaultSelectionGeneration;
    final previousKeyBuffers = _snapshotVaultKeyBuffers();
    late final Future<void> completion;
    completion =
        _loadVaultsAndReplaceKeys(
          auth,
          preferredVaultId: preferredVaultId,
          loadGeneration: loadGeneration,
          authContextGeneration: authContextGeneration,
          apiGeneration: apiGeneration,
          selectionGeneration: selectionGeneration,
        ).whenComplete(() {
          // Register the snapshot even when descriptor verification or a later
          // selectVault step fails. If a still-published repository references an
          // old buffer, its retirement callback will retry the wipe after drain.
          _scheduleVaultKeyBufferWipeAfterDrains(previousKeyBuffers);
          _vaultLoadCompletions.remove(completion);
        });
    _vaultLoadCompletions.add(completion);
    return completion;
  }

  Future<void> _loadVaultsAndReplaceKeys(
    AuthSession? auth, {
    String? preferredVaultId,
    required int loadGeneration,
    required int authContextGeneration,
    required int apiGeneration,
    required int selectionGeneration,
  }) async {
    final client = _requireApi();
    final source = _cacheSource;
    final principal = _vaultPrincipal;
    if (principal == null ||
        (auth == null && source == null) ||
        (auth != null &&
            (auth.accountId != principal.accountId ||
                auth.deviceId != principal.deviceId))) {
      throw const _VaultLoadSuperseded();
    }
    final currentIdentity = identity;
    if (currentIdentity == null) throw const _VaultLoadSuperseded();
    bool loadIsCurrent() =>
        !_controllerDisposed &&
        !_vaultLoadsBlocked &&
        loadGeneration == _vaultLoadGeneration &&
        authContextGeneration == _authContextGeneration &&
        apiGeneration == _apiGeneration &&
        selectionGeneration == _vaultSelectionGeneration &&
        _vaultPrincipal == principal &&
        identical(identity, currentIdentity) &&
        identical(api, client);
    void requireCurrentLoad() {
      if (!loadIsCurrent()) throw const _VaultLoadSuperseded();
    }

    final verifiedVaults = <String, CachedVault>{};
    final loadedVaultKeys = <String, Uint8List>{};
    final loadedSoloOwnedVaultIds = <String>{};
    final loadedSuccessions = <String, List<MembershipSuccession>>{};
    final loadedAuthority = <String, ({String owner, Set<String> managers})>{};
    final loadedEpochKeys = <String, Map<String, Uint8List>>{};
    final loadedNames = <String, String>{};
    final loadedSignerDirectories = <String, Map<String, Uint8List>>{};
    final loadedSignerDirectoryTickets = <String, int?>{};
    final signerCacheGeneration = _verifiedSignerDirectoryCache.generation;
    final signerCacheInstance = instance;
    final openedKeyBuffers = <Uint8List>{};
    var keysTransferred = false;
    try {
      requireCurrentLoad();
      Future<List<VaultDescriptor>> listVaults() => _withVaultHydrationAuthRetry(
        () => client.vaults(),
        duringUnlock: _lockedReceive.unlocking,
        requireCurrentLoad: requireCurrentLoad,
      );
      var listed = source == null
          ? await listVaults()
          : [for (final v in source.vaults.values) v.descriptor];
      requireCurrentLoad();
      // An existing device can predate a team Vault. Restore only this
      // account's missing envelopes, then verify the normal signed chain.
      final accountKey = _accountKey;
      if (auth != null &&
          accountKey != null &&
          account?.accountId == auth.accountId &&
          (instance?.capabilities.contains('password_device_enrollment') ??
              false)) {
        final missing = <String>{
          for (final vault in listed)
            if (vault.organizationId != null && vault.status == 'active' &&
                !vault.keyEnvelopes.any((e) =>
                    e['recipient_device_id'] == currentIdentity.deviceId &&
                    e['key_epoch'].toString() == vault.activeKeyEpoch))
              vault.id,
        };
        if (missing.isNotEmpty) {
          final key = Uint8List.fromList(accountKey);
          try {
            if (await _installPasswordVaultKeys(client, auth, key,
                missingVaults: missing, stillCurrent: loadIsCurrent)) {
              requireCurrentLoad();
              listed = await listVaults();
            }
          } finally {
            key.fillRange(0, key.length, 0);
          }
          requireCurrentLoad();
        }
      }
      _rememberVaultOrganizations(listed, notify: false);
      for (final vault in listed) {
        final signerCacheScope = signerCacheInstance == null
            ? null
            : SignerDirectoryCacheScope(
                serverBaseUrl: client.baseUrl,
                serverSpaceId: signerCacheInstance.serverSpaceId,
                instanceId: signerCacheInstance.instanceId,
                accountId: principal.accountId,
                vaultId: vault.id,
              );
        if (signerCacheScope != null) {
          loadedSignerDirectoryTickets[vault.id] = _verifiedSignerDirectoryCache
              .beginRefresh(
                signerCacheScope,
                generation: signerCacheGeneration,
              );
        }
      }

      final allDevices = source != null
          ? const <Map<String, dynamic>>[]
          : await _withVaultHydrationAuthRetry(
              () => client.devices(),
              duringUnlock: _lockedReceive.unlocking,
              requireCurrentLoad: requireCurrentLoad,
            );
      requireCurrentLoad();
      final signerKeys = <String, Uint8List>{};
      for (final device in allDevices) {
        final id = device['device_id'] as String?;
        final key = device['signing_public_key'] as String?;
        if (id != null && key != null) signerKeys[id] = decodeBase64Url(key);
      }
      signerKeys[currentIdentity.deviceId] = currentIdentity.signing.publicKey;

      final opened = <VaultDescriptor>[];
      for (final vault in listed) {
        requireCurrentLoad();
        final cached = source?.vaults[vault.id];
        final vaultDevices = cached != null
            ? cached.devices
            : await _withVaultHydrationAuthRetry(
                () => client.vaultDevices(vault.id),
                duringUnlock: _lockedReceive.unlocking,
                requireCurrentLoad: requireCurrentLoad,
              );
        requireCurrentLoad();
        final vaultDirectoryRows = [...allDevices, ...vaultDevices];
        final directory = <String, Map<String, dynamic>>{};
        for (final device in vaultDirectoryRows) {
          final id = device['device_id'] as String?;
          final key = device['signing_public_key'] as String?;
          if (id == null || key == null) continue;
          directory[id] = device;
          signerKeys[id] = decodeBase64Url(key);
        }
        final membershipResponse = cached != null
            ? {'manifests': cached.memberships}
            : await _withVaultHydrationAuthRetry(
                () => client.membership(vault.id),
                duringUnlock: _lockedReceive.unlocking,
                requireCurrentLoad: requireCurrentLoad,
              );
        requireCurrentLoad();
        final rawMemberships =
            (membershipResponse['manifests'] ??
                    membershipResponse['memberships'] ??
                    membershipResponse['entries'] ??
                    membershipResponse['chain'])
                as List<dynamic>? ??
            const [];
        final memberships = rawMemberships
            .map((item) => Map<String, dynamic>.from(item as Map))
            .toList(growable: false);
        final verifiedMemberships = await crypto.verifyMembershipChain(
          vaultId: vault.id,
          entries: memberships,
          signerPublicKeys: signerKeys,
          expectedLatestVersion: int.parse(vault.membershipVersion),
        );
        requireCurrentLoad();
        loadedSuccessions[vault.id] = _validateMembershipOwnerChain(
          vaultId: vault.id,
          chain: verifiedMemberships,
          directory: directory,
        );
        try {
          loadedSignerDirectories[vault.id] = validatedSignerDirectory(
            identity: currentIdentity,
            devices: vaultDirectoryRows,
          );
          if (source == null && vault.status == 'active') {
            verifiedVaults[vault.id] = CachedVault(
              vault,
              directory.values.toList(growable: false),
              memberships,
            );
          }
        } on FormatException {
          if (source != null) rethrow;
          // A malformed directory entry that was irrelevant to membership
          // verification must not become an offline decryption authority.
          // The repository can still retry an online refresh later.
        }
        final latestMembership = verifiedMemberships.last;
        loadedAuthority[vault.id] = _signedVaultAuthority(latestMembership);
        if ((latestMembership.manifest['key_epoch'] as num?)?.toInt() !=
            int.tryParse(vault.activeKeyEpoch)) {
          throw FormatException(
            currentL10n.vaultIdLatestSignedMembershipEpoch(vault.id),
          );
        }
        final currentAccountId = account?.accountId ?? principal.accountId;
        final currentMember = (latestMembership.manifest['members'] as List)
            .any(
              (member) =>
                  member is Map &&
                  member['user_id'] == currentAccountId &&
                  member['state'] == 'active',
            );
        if (!currentMember) {
          throw FormatException(
            currentL10n.vaultIdMembershipDoesNotInclude(vault.id),
          );
        }
        // Only this account (as Owner) is or may become a member: data in it
        // reaches no other account (the account wallpaper lives here).
        final signedMembers = latestMembership.manifest['members'] as List;
        _vaultActiveMembers[vault.id] = _activeMembers(signedMembers);
        if (signedMembers.every(
              (member) =>
                  member is Map &&
                  (member['user_id'] == currentAccountId ||
                      member['state'] == 'revoked'),
            ) &&
            signedMembers.any(
              (member) =>
                  member is Map &&
                  member['user_id'] == currentAccountId &&
                  member['state'] == 'active' &&
                  member['role'] == 'owner',
            )) {
          loadedSoloOwnedVaultIds.add(vault.id);
        }
        final addressed = vault.keyEnvelopes.where(
          (item) => item['recipient_device_id'] == currentIdentity.deviceId,
        );
        if (addressed.isEmpty) {
          throw FormatException(currentL10n.vaultIdHasNoKeyEnvelope2(vault.id));
        }
        final epochKeys = <String, Uint8List>{};
        final keysByEpoch = <int, Uint8List>{};
        for (final envelope in addressed) {
          final membershipVersion =
              (envelope['membership_version'] as num?)?.toInt() ??
              int.parse(vault.membershipVersion);
          final membership = verifiedMemberships
              .where((item) => item.version == membershipVersion)
              .firstOrNull;
          if (membership == null) {
            throw FormatException(
              currentL10n.vaultIdKeyEnvelopeRefersTo(vault.id),
            );
          }
          final signerId =
              envelope['signer_device_id'] as String? ??
              membership.signerDeviceId;
          final signerDevice = directory[signerId];
          final signerUserId = signerDevice?['user_id'] as String?;
          if (signerDevice == null ||
              !mayHaveSignedKeyEnvelope(
                membership: membership,
                signerUserId: signerUserId,
                manifestSignerUserId:
                    directory[membership.signerDeviceId]?['user_id'] as String?,
                recipientUserId: currentAccountId,
              )) {
            throw FormatException(
              currentL10n.vaultIdKeyEnvelopeSignerIs(vault.id),
            );
          }
          final epoch =
              (envelope['key_epoch'] as num?)?.toInt() ??
              int.parse(vault.activeKeyEpoch);
          if ((membership.manifest['key_epoch'] as num?)?.toInt() != epoch) {
            throw FormatException(
              currentL10n.vaultIdKeyEnvelopeEpochDoes(vault.id),
            );
          }
          final signerPublicKey = signerKeys[signerId];
          if (signerPublicKey == null) {
            throw FormatException(
              currentL10n.theSigningDeviceForVaultId(vault.id),
            );
          }
          final key = await crypto.openVaultKeyEnvelope(
            vaultId: vault.id,
            deviceId: currentIdentity.deviceId,
            identity: currentIdentity,
            keyEnvelope: envelope,
            signerPublicKey: signerPublicKey,
          );
          openedKeyBuffers.add(key);
          requireCurrentLoad();
          final previousEpochKey = keysByEpoch[epoch];
          if (previousEpochKey != null &&
              !constantTimeBytesEqual(previousEpochKey, key)) {
            throw FormatException(
              currentL10n.vaultIdHasConflictingDeviceKeys(vault.id),
            );
          }
          keysByEpoch[epoch] = key;
          epochKeys[_vaultVersionKey('$epoch', '$membershipVersion')] = key;
        }
        if (epochKeys.isEmpty) continue;
        // The data key is stable for an epoch even when signed membership
        // manifests advance without rekeying. Records written under a later
        // membership version still use that epoch's existing key envelope.
        // Alias the verified epoch key for every manifest in the same epoch so
        // local records remain decryptable after a later key rotation.
        for (final membership in verifiedMemberships) {
          final epoch = (membership.manifest['key_epoch'] as num?)?.toInt();
          final key = epoch == null ? null : keysByEpoch[epoch];
          if (epoch != null && key != null) {
            epochKeys[_vaultVersionKey('$epoch', '${membership.version}')] =
                key;
          }
        }
        loadedEpochKeys[vault.id] = epochKeys;
        final exactActiveKey =
            epochKeys[_vaultVersionKey(
              vault.activeKeyEpoch,
              vault.membershipVersion,
            )];
        final activeKey =
            exactActiveKey ??
            epochKeys.entries
                .where(
                  (entry) => entry.key.startsWith('${vault.activeKeyEpoch}:'),
                )
                .map((entry) => entry.value)
                .firstOrNull;
        if (activeKey == null) {
          throw FormatException(currentL10n.vaultIdHasNoKeyEnvelope(vault.id));
        }
        loadedVaultKeys[vault.id] = activeKey;
        final signedNameEnvelope =
            latestMembership.manifest['display_name_envelope'];
        final Map<String, dynamic>? nameEnvelope;
        if (signedNameEnvelope != null) {
          if (signedNameEnvelope is! Map) {
            throw FormatException(
              currentL10n.vaultIdSignedDisplayNameEnvelope(vault.id),
            );
          }
          nameEnvelope = Map<String, dynamic>.from(signedNameEnvelope);
          loadedNames[vault.id] = await crypto.decryptVaultName(
            vaultId: vault.id,
            vaultKey: activeKey,
            envelope: nameEnvelope,
          );
          requireCurrentLoad();
        } else {
          nameEnvelope = vault.encryptedDisplayNameEnvelope;
          if (nameEnvelope != null) {
            Object? lastNameError;
            final candidates = <Uint8List>[
              activeKey,
              ...epochKeys.values.where((key) => !identical(key, activeKey)),
            ];
            for (final candidate in candidates) {
              try {
                loadedNames[vault.id] = await crypto.decryptVaultName(
                  vaultId: vault.id,
                  vaultKey: candidate,
                  envelope: nameEnvelope,
                );
                requireCurrentLoad();
                lastNameError = null;
                break;
              } catch (error) {
                requireCurrentLoad();
                lastNameError = error;
              }
            }
            if (lastNameError != null) {
              throw FormatException(
                currentL10n.vaultIdLegacyDisplayNameEnvelope(vault.id),
              );
            }
          }
        }
        opened.add(
          VaultDescriptor(
            id: vault.id,
            role: vault.role,
            activeKeyEpoch: vault.activeKeyEpoch,
            membershipVersion: vault.membershipVersion,
            encryptedDisplayNameEnvelope: nameEnvelope,
            keyEnvelopes: vault.keyEnvelopes,
            status: vault.status,
            requestedAt: vault.requestedAt,
            purgeAfter: vault.purgeAfter,
            canCancel: vault.canCancel,
            canWrite: vault.canWrite,
            adminVisible: vault.adminVisible, // credential-visibility
          ),
        );
      }
      final loadedIds = opened.map((item) => item.id).toSet();
      final nextActiveVault =
          opened.where((vault) => vault.id == preferredVaultId).firstOrNull ??
          opened.firstOrNull;
      // Stage every decrypted key until all Vaults and descriptors pass
      // verification. A later malformed envelope must not leave earlier Vault
      // keys visible in the shared maps.
      requireCurrentLoad();
      final nextKnownNames = Map<String, String>.from(_knownNames)
        ..removeWhere((vaultId, _) => !loadedIds.contains(vaultId))
        ..addAll(loadedNames);
      // Drop in-memory access to Vaults that the server no longer lists. Keep
      // encrypted Drift rows and outbox data untouched; they remain scoped to
      // their original vault_id and cannot be uploaded without a repository.
      final infoForSignerScope = signerCacheInstance;
      if (infoForSignerScope != null) {
        for (final entry in loadedSignerDirectories.entries) {
          _verifiedSignerDirectoryCache.publishHydrated(
            SignerDirectoryCacheScope(
              serverBaseUrl: client.baseUrl,
              serverSpaceId: infoForSignerScope.serverSpaceId,
              instanceId: infoForSignerScope.instanceId,
              accountId: principal.accountId,
              vaultId: entry.key,
            ),
            generation: signerCacheGeneration,
            ticket: loadedSignerDirectoryTickets[entry.key],
            signers: entry.value,
          );
        }
      }
      _vaultKeys
        ..clear()
        ..addAll(loadedVaultKeys);
      _soloOwnedVaultIds
        ..clear()
        ..addAll(loadedSoloOwnedVaultIds);
      _vaultSuccessions
        ..clear()
        ..addAll(loadedSuccessions);
      _vaultAuthority
        ..clear()
        ..addAll(loadedAuthority);
      _vaultEpochKeys
        ..clear()
        ..addAll(loadedEpochKeys);
      _knownNames
        ..clear()
        ..addAll(nextKnownNames);
      _verifiedVaults = verifiedVaults;
      _vaultDescriptors = opened;
      activeVault = nextActiveVault;
      _defaultHomeSource();
      final committedKeyBuffers = <Uint8List>{
        ...loadedVaultKeys.values,
        for (final versions in loadedEpochKeys.values) ...versions.values,
      };
      for (final key in openedKeyBuffers) {
        if (!committedKeyBuffers.contains(key)) {
          key.fillRange(0, key.length, 0);
        }
      }
      keysTransferred = true;
      await loadShellHistorySyncPreference(isCurrent: loadIsCurrent);
      requireCurrentLoad();
      _passes.recordMembershipRefresh();
      if (source == null) unawaited(_refreshRecoveryContextsAndUpload());
    } finally {
      if (!keysTransferred) {
        for (final key in openedKeyBuffers) {
          key.fillRange(0, key.length, 0);
        }
      }
    }
  }

  Future<T> _withVaultHydrationAuthRetry<T>(
    Future<T> Function() request, {
    required bool duringUnlock,
    required void Function() requireCurrentLoad,
  }) async {
    try {
      return await request();
    } on ApiException catch (error) {
      if (error.statusCode != 401 || error.code != 'AUTH_REQUIRED') rethrow;
      // Refresh rotation replaces the server's active access-token hash at
      // once. A GET that was sent with the previous bearer can therefore fail
      // even though this tab (or another tab) already has the new session.
      // Reconcile the encrypted snapshot under SessionRefreshLock and retry
      // this idempotent hydration read once with the current bearer.
      requireCurrentLoad();
      final recovered = await _refreshSessionForSyncHint(
        duringUnlock: duringUnlock,
        force: false,
      );
      if (!recovered) rethrow;
      requireCurrentLoad();
      return request();
    }
  }

  void _replaceAccountKey(Uint8List next) {
    final previous = _accountKey;
    if (previous != null) previous.fillRange(0, previous.length, 0);
    _accountKey = next;
  }

  void _clearRecoveryIdentity() => _recoverySettings.clear();

  Future<void> _refreshRecoveryContextsAndUpload() {
    if (_controllerDisposed) {
      _recoverySyncRequested = false;
      return Future<void>.value();
    }
    _recoverySyncRequested = true;
    final running = _recoverySyncFuture;
    if (running != null) return running;
    late final Future<void> future;
    future = _drainRecoveryContextRefreshes().whenComplete(() {
      if (identical(_recoverySyncFuture, future)) _recoverySyncFuture = null;
      if (_recoverySyncRequested && !_controllerDisposed) {
        unawaited(_refreshRecoveryContextsAndUpload());
      } else if (_controllerDisposed) {
        _recoverySyncRequested = false;
      }
    });
    _recoverySyncFuture = future;
    return future;
  }

  Future<void> _waitForRecoveryContextRefreshes() async {
    while (true) {
      final pending = _recoverySyncFuture;
      if (pending == null) return;
      try {
        await pending;
      } catch (_) {
        // A failed best-effort refresh has still released its key references.
      }
    }
  }

  Map<String, Set<Uint8List>> _snapshotVaultKeyBuffers() {
    final snapshot = <String, Set<Uint8List>>{};
    for (final entry in _vaultKeys.entries) {
      snapshot.putIfAbsent(entry.key, () => <Uint8List>{}).add(entry.value);
    }
    for (final vaultEntry in _vaultEpochKeys.entries) {
      snapshot
          .putIfAbsent(vaultEntry.key, () => <Uint8List>{})
          .addAll(vaultEntry.value.values);
    }
    final currentRepository = _repository;
    if (currentRepository != null) {
      final repositoryBuffers = snapshot.putIfAbsent(
        currentRepository.vaultId,
        () => <Uint8List>{},
      );
      final vaultKey = currentRepository.vaultKey;
      if (vaultKey is Uint8List) repositoryBuffers.add(vaultKey);
      for (final key in currentRepository.vaultKeysByVersion.values) {
        if (key is Uint8List) repositoryBuffers.add(key);
      }
    }
    for (final pendingEntry in _pendingVaultKeyBufferWipes.entries) {
      snapshot
          .putIfAbsent(pendingEntry.key, () => <Uint8List>{})
          .addAll(pendingEntry.value);
    }
    return snapshot;
  }

  Future<void> _waitForVaultLoadCompletions() async {
    while (_vaultLoadCompletions.isNotEmpty) {
      final pending = _vaultLoadCompletions.toList(growable: false);
      await Future.wait<void>(
        pending.map((future) => future.then<void>((_) {}, onError: (_, _) {})),
      );
    }
  }

  void _scheduleVaultKeyBufferWipeAfterDrains(
    Map<String, Set<Uint8List>> buffersByVault,
  ) {
    if (buffersByVault.isEmpty) return;
    for (final entry in buffersByVault.entries) {
      _pendingVaultKeyBufferWipes
          .putIfAbsent(entry.key, () => <Uint8List>{})
          .addAll(entry.value);
      _schedulePendingVaultKeyBufferWipe(entry.key);
    }
  }

  void _schedulePendingVaultKeyBufferWipe(String vaultId) {
    if (_pendingVaultKeyBufferWipes[vaultId]?.isEmpty ?? true) return;
    unawaited(
      _wipePendingVaultKeyBuffersAfterDrains(vaultId).catchError((Object _) {
        // If any lease cannot prove it drained, retain the buffers.
      }),
    );
  }

  Future<void> _wipePendingVaultKeyBuffersAfterDrains(String vaultId) async {
    await _waitForArchiveOperations();
    await _waitForRecoveryContextRefreshes();
    await _waitForRetiredRepositoryDrains(vaultId: vaultId);
    final pendingBuffers = _pendingVaultKeyBufferWipes[vaultId];
    if (pendingBuffers == null || pendingBuffers.isEmpty) return;
    final stillReferenced = <Uint8List>{
      ..._vaultKeys.values,
      for (final versions in _vaultEpochKeys.values) ...versions.values,
    };
    final currentRepository = _repository;
    final currentVaultKey = currentRepository?.vaultKey;
    if (currentVaultKey is Uint8List) stillReferenced.add(currentVaultKey);
    for (final key
        in currentRepository?.vaultKeysByVersion.values ?? const []) {
      if (key is Uint8List) stillReferenced.add(key);
    }
    for (final key in pendingBuffers.toList(growable: false)) {
      if (stillReferenced.contains(key)) continue;
      key.fillRange(0, key.length, 0);
      pendingBuffers.remove(key);
    }
    if (pendingBuffers.isEmpty) _pendingVaultKeyBufferWipes.remove(vaultId);
  }

  Future<void> _drainRecoveryContextRefreshes() async {
    while (_recoverySyncRequested) {
      _recoverySyncRequested = false;
      await _refreshRecoveryContextsAndUploadOnce();
    }
  }

  Future<void> _refreshRecoveryContextsAndUploadOnce() async {
    final auth = session;
    final currentApi = api;
    final currentAccount = account;
    final currentIdentity = identity;
    final currentAccountKey = _accountKey;
    if (auth == null ||
        currentApi == null ||
        currentAccount == null ||
        currentIdentity == null ||
        currentAccountKey == null ||
        auth.accountId != currentAccount.accountId ||
        auth.deviceId != currentIdentity.deviceId) {
      return;
    }
    try {
      await _uploadPasswordVaultKeys(currentApi, auth, currentAccountKey);
      await _recoverySettings.refresh(
        currentApi: currentApi,
        auth: auth,
        currentIdentity: currentIdentity,
        currentAccountKey: currentAccountKey,
        instance: () => instance,
        sessionIsCurrent: () => identical(session, auth),
        apiIsCurrent: () => identical(api, currentApi),
        onChanged: notifyListeners,
      );
    } catch (_) {
      // Recovery metadata and keybox uploads are best-effort background work.
      // They must never turn a successful login, hydration, or Vault mutation
      // into an apparent failure. A later hydration retries missing boxes.
    }
  }

  // >>> credential-visibility: escrow deposit hook
  /// A private copy of this device's Vault key for [vaultId] at [keyEpoch]
  /// (lib/credential_visibility), or null unless exactly one key value is
  /// held for that epoch. The caller must zero the returned buffer.
  Uint8List? copyVaultKeyForCredentialEscrow(String vaultId, int keyEpoch) =>
      selectEscrowVaultKey(_vaultEpochKeys[vaultId] ?? const {}, keyEpoch);

  /// Updates only the `adminVisible` flag of the cached Vault descriptors
  /// (and of [activeVault]) from a later `GET /vaults` answer keyed by Vault
  /// ID, so badges follow mode and membership changes made elsewhere. Vaults
  /// missing from [flags] keep their flag. Notifies only when a flag changed.
  void applyCredentialVisibilityVaultFlags(Map<String, bool> flags) {
    var changed = false;
    VaultDescriptor apply(VaultDescriptor vault) {
      final flag = flags[vault.id];
      if (flag == null || flag == vault.adminVisible) return vault;
      changed = true;
      return vault.withAdminVisible(flag);
    }

    final descriptors = _vaultDescriptors.map(apply).toList(growable: false);
    final active = activeVault;
    final updatedActive = active == null ? null : apply(active);
    if (!changed) return;
    _vaultDescriptors = descriptors;
    activeVault = updatedActive;
    notifyListeners();
  }
  // <<< credential-visibility

  /// Builds running right now. While one rebuilds the selected Vault's
  /// repository, [_repository] is null for a moment although nothing is
  /// locked; SSH host key decisions wait for it (see
  /// [_knownHostStateTransitionPending]).
  int _repositoryBuildsActive = 0;

  Future<void> _buildRepository({
    bool waitForPreviousRepositoryDrain = true,
    int? expectedVaultSelectionGeneration,
  }) async {
    _repositoryBuildsActive++;
    try {
      await _buildRepositoryNow(
        waitForPreviousRepositoryDrain: waitForPreviousRepositoryDrain,
        expectedVaultSelectionGeneration: expectedVaultSelectionGeneration,
      );
    } finally {
      _repositoryBuildsActive--;
    }
  }

  Future<void> _buildRepositoryNow({
    bool waitForPreviousRepositoryDrain = true,
    int? expectedVaultSelectionGeneration,
  }) async {
    final buildGeneration = ++_repositoryBuildGeneration;
    final buildSelectionGeneration = _vaultSelectionGeneration;
    final previousRepository = _repository;
    final auth = _vaultPrincipal;
    final currentIdentity = identity;
    final buildApi = api;
    final buildAuthContextGeneration = _authContextGeneration;
    final buildApiGeneration = _apiGeneration;
    if (auth == null || currentIdentity == null) {
      throw StateError(currentL10n.signInAndUnlockTheAccount2);
    }
    if (buildApi == null) throw StateError(currentL10n.connectToTheServerFirst);
    if (auth.deviceId != currentIdentity.deviceId) {
      throw StateError(currentL10n.theSignInSessionDeviceId);
    }
    bool buildIsCurrent() =>
        !_controllerDisposed &&
        buildGeneration == _repositoryBuildGeneration &&
        buildSelectionGeneration == _vaultSelectionGeneration &&
        buildAuthContextGeneration == _authContextGeneration &&
        buildApiGeneration == _apiGeneration &&
        identical(api, buildApi) &&
        _vaultPrincipal == auth &&
        identical(identity, currentIdentity) &&
        (expectedVaultSelectionGeneration == null ||
            expectedVaultSelectionGeneration == _vaultSelectionGeneration);

    final vault = activeVault;
    if (vault == null) {
      _repository = null;
      _knownHostDecisionGeneration++;
      await _retireRepositoryAndTrack(previousRepository);
      return;
    }

    // Retire the currently published repository before considering its
    // replacement. Rebuilding the same Vault must wait before creating a new
    // repository so its per-repository serial queue cannot overlap the old
    // one. A different-Vault selection may publish immediately while the old
    // repository drains in the background.
    final mustWaitForPrevious =
        waitForPreviousRepositoryDrain ||
        previousRepository?.vaultId == vault.id;
    if (previousRepository?.vaultId == vault.id) {
      _repository = null;
    }
    final previousRepositoryDrained = _retireRepositoryAndTrack(
      previousRepository,
    );
    if (identical(_repository, previousRepository)) _repository = null;
    if (mustWaitForPrevious) await previousRepositoryDrained;
    if (!buildIsCurrent()) return;

    // A Vault can be selected again while its previous repository is still
    // draining a request. Never install a second repository for that Vault
    // until every retired instance has stopped using its shared key buffers.
    await _waitForRetiredRepositoryDrains(vaultId: vault.id);
    if (!buildIsCurrent()) return;
    final info = instance ?? await buildApi.fetchInstance();
    if (!buildIsCurrent()) return;
    instance ??= info;
    final nextRepository = _vaultRepository(vault, buildApi, auth, currentIdentity, info);
    _repository = nextRepository;
    _knownHostDecisionGeneration++;
    await nextRepository.updateVaultAccess(
      canWrite: vault.canWrite,
      deletionPending: vault.status == 'deleting',
    );
  }

  SyncRepository _vaultRepository(
    VaultDescriptor vault,
    ApiClient buildApi,
    ({String accountId, String deviceId}) auth,
    DeviceIdentity currentIdentity,
    InstanceInfo info, {
    bool homeOnly = false,
  }) => SyncRepository(
    api: buildApi,
    database: database,
    crypto: crypto,
    identity: currentIdentity,
    serverSpaceId: info.serverSpaceId,
    instanceId: info.instanceId,
    trustedInstanceSigningPublicKey: info.signingPublicKey,
    accountId: auth.accountId,
    vaultId: vault.id,
    keyEpoch: vault.activeKeyEpoch,
    membershipVersion: vault.membershipVersion,
    serverGeneration: info.generation,
    vaultKey: _vaultKeys[vault.id]!,
    vaultKeysByVersion: _vaultEpochKeys[vault.id] ?? const {},
    knownHostDecisionLock: _knownHostDecisionLock,
    canWrite: vault.canWrite,
    deletionPending: vault.status == 'deleting',
    publishDeviceCapabilities: homeOnly
        ? null
        : _publishClientDeviceCapabilities,
    beforeReplaceMergedOperationForTesting:
        beforeReplaceMergedOperationForE2eTesting,
    signerDirectoryCache: _verifiedSignerDirectoryCache,
    signerDirectoryScope: SignerDirectoryCacheScope(
      serverBaseUrl: buildApi.baseUrl,
      serverSpaceId: info.serverSpaceId,
      instanceId: info.instanceId,
      accountId: auth.accountId,
      vaultId: vault.id,
    ),
  );

  /// Home is a view over the unlocked Vaults. The active repository remains
  /// the only source for edits, credentials, jump routes and connections.
  Object? _homeAccount;
  bool _homeSourceChosen = false;
  VaultScopeFilter _homeFilter = VaultScopeFilter.all;

  bool get hasHomeTeams =>
      canMixHomeVaults &&
      vaults.any(
        (v) => v.status == 'active' && vaultOrganization(v.id) != null,
      );

  VaultScopeFilter get homeFilter =>
      allHomeVaults && hasHomeTeams ? _homeFilter : VaultScopeFilter.all;

  bool homeIncludesVault(String id) => switch (homeFilter) {
    VaultScopeFilter.all => true,
    VaultScopeFilter.personal => vaultOrganization(id) == null,
    VaultScopeFilter.team => vaultOrganization(id) != null,
  };

  // Filtering reuses the unlocked catalog. It must never switch the active
  // repository, cancel another Vault's sync, or change write permissions.
  void filterHomeVaults(VaultScopeFilter filter) {
    if (!canMixHomeVaults ||
        workspaceLocked ||
        stage != ClientStage.workspace) {
      return;
    }
    _homeSourceChosen = true;
    _homeAccount = (authScopeToken, currentAccountId);
    _homeFilter = filter;
    showWorkspacePage(WorkspacePage.hosts);
  }

  void _defaultHomeSource() {
    if (!_homeSourceChosen && hasHomeTeams) {
      _homeAccount = (authScopeToken, currentAccountId);
    }
  }

  bool get canMixHomeVaults =>
      vaults.where((v) => v.status == 'active').take(2).length == 2;
  bool get allHomeVaults =>
      _homeAccount == (authScopeToken, currentAccountId) &&
      !workspaceLocked &&
      stage == ClientStage.workspace &&
      canMixHomeVaults;
  int _homeRequest = 0;
  Object? _homeRefreshScope;
  bool homeVaultsLoading = false;
  final _loadingHomeVaults = <String>{};
  bool get visibleHomeVaultsLoading =>
      !_offline &&
      homeVaultsLoading &&
      _loadingHomeVaults.any(homeIncludesVault);
  final _homeCatalog = <String, HomeVaultHosts>{};
  final homeVaultFailures = <String>{};

  Iterable<HomeVaultHosts> get otherHomeVaults sync* {
    if (!allHomeVaults) return;
    for (final vault in vaults) {
      if (vault.id == currentVaultId || vault.status != 'active') continue;
      if (!homeIncludesVault(vault.id)) continue;
      final catalog = _homeCatalog[vault.id];
      if (catalog != null && identical(catalog.vault, vault)) yield catalog;
    }
  }

  Iterable<HomeVaultHosts> get homeVaults sync* {
    final active = activeVault;
    if (active != null &&
        (!allHomeVaults ||
            (active.status == 'active' && homeIncludesVault(active.id)))) {
      yield (
        vault: active,
        hosts: hosts,
        groups: groups,
        sessions: const <CloudSshSession>[],
        joinable: const <CloudSshJoinable>[],
      );
    }
    yield* otherHomeVaults;
  }

  /// Resolve the displayed revision again after switching, before any
  /// operation can use the selected Vault's credentials or permissions.
  Future<HostRecord?> resolveHomeHost(
    VaultDescriptor vault,
    HostRecord displayed,
  ) async {
    final account = _homeAccount;
    if (!allHomeVaults ||
        !vaults.contains(vault) ||
        !homeIncludesVault(vault.id)) {
      return null;
    }
    if (currentVaultId != vault.id) {
      final token = await selectVaultForOperation(vault.id);
      if (token == null || token != vaultSelectionToken) return null;
    }
    if (!allHomeVaults ||
        account != _homeAccount ||
        !homeIncludesVault(vault.id) ||
        currentVaultId != vault.id ||
        activeVault?.status != 'active') {
      return null;
    }
    final current = hosts.where((h) => h.id == displayed.id).firstOrNull;
    if (current == null || current.revisionId != displayed.revisionId) {
      throw StateError(currentL10n.hostUnavailable);
    }
    return current;
  }

  void _clearHomeVaults() {
    _homeFilter = VaultScopeFilter.all;
    _homeSourceChosen = false;
    _homeRefreshScope = null;
    _homeAccount = null;
    _homeRequest++;
    homeVaultsLoading = false;
    _loadingHomeVaults.clear();
    homeVaultFailures.clear();
    _homeCatalog.clear();
  }

  Future<void> selectHomeVault(String? vaultId) async {
    if (vaultId == null && allHomeVaults) {
      filterHomeVaults(VaultScopeFilter.all);
      return;
    }
    _clearHomeVaults();
    _homeSourceChosen = true;
    if (vaultId != null) {
      notifyListeners();
      await selectVault(vaultId);
      return;
    }
    if (workspaceLocked || stage != ClientStage.workspace) return;
    _homeAccount = (authScopeToken, currentAccountId);
    showWorkspacePage(WorkspacePage.hosts);
  }

  Future<void> refreshHomeVaults({bool manual = false}) async {
    if (!allHomeVaults || _controllerDisposed) return;
    final auth = authScopeToken;
    final selection = vaultSelectionGeneration;
    final list = vaults;
    // A successful foreground sync can arrive while a large background
    // Vault is still loading. Let its results reach Home before refreshing.
    final scope = (auth, selection, list, currentVaultId, automaticSyncActive);
    if (!manual && homeVaultsLoading && _homeRefreshScope == scope) return;
    _homeRefreshScope = scope;
    final request = ++_homeRequest;
    bool current() =>
        !_controllerDisposed &&
        allHomeVaults &&
        stage == ClientStage.workspace &&
        authScopeToken == auth &&
        selection == vaultSelectionGeneration &&
        request == _homeRequest &&
        identical(list, vaults);
    _homeCatalog.removeWhere(
      (id, entry) => id == currentVaultId || !list.contains(entry.vault),
    );
    homeVaultFailures.clear();
    homeVaultsLoading = true;
    // A large personal import can take several minutes to catch up. Start
    // organization Vaults first, with at most two independent readers. Keep
    // the display order independent of which reader finishes first.
    final pending = [
      for (final team in [true, false])
        for (final vault in list)
          if (vault.id != currentVaultId &&
              vault.status == 'active' &&
              (vaultOrganization(vault.id) != null) == team)
            vault,
    ];
    _loadingHomeVaults
      ..clear()
      ..addAll(pending.map((vault) => vault.id));
    notifyListeners();
    var index = 0;
    Future<void> readNext() async {
      while (current() && index < pending.length) {
        final vault = pending[index++];
        try {
          final pull = manual || (automaticSyncActive && !_offline);
          HomeVaultHosts catalog;
          try {
            catalog = await loadHomeVault(vault, pull: pull);
          } catch (error) {
            // Authentication, membership and integrity errors must still drop
            // the cards. Only a transport outage can use the local projection.
            if (!current() || !pull || !isConnectionFailure(error)) rethrow;
            _offlineScope = authScopeToken;
            notifyListeners();
            catalog = await loadHomeVault(vault, pull: false);
          }
          if (!current()) return;
          _homeCatalog[vault.id] = catalog;
        } catch (_) {
          if (!current()) return;
          _homeCatalog.remove(vault.id);
          homeVaultFailures.add(vault.id);
        }
        _loadingHomeVaults.remove(vault.id);
        notifyListeners();
      }
    }

    try {
      await Future.wait([readNext(), if (pending.length > 1) readNext()]);
    } finally {
      if (request == _homeRequest && !_controllerDisposed) {
        _homeRefreshScope = null;
        _loadingHomeVaults.clear();
        homeVaultsLoading = false;
        notifyListeners();
      }
    }
  }

  Future<HomeVaultHosts> loadHomeVault(
    VaultDescriptor vault, {
    required bool pull,
  }) async {
    final scope = authScopeToken;
    final selection = vaultSelectionToken;
    final request = _homeRequest;
    await waitForMembershipRefresh();
    await _waitForRetiredRepositoryDrains(vaultId: vault.id);
    final auth = _vaultPrincipal;
    final client = api;
    final device = identity;
    final info = instance;
    if (_controllerDisposed ||
        request != _homeRequest ||
        !allHomeVaults ||
        scope != authScopeToken ||
        selection != vaultSelectionToken ||
        auth == null ||
        client == null ||
        info == null ||
        device == null ||
        device.deviceId != auth.deviceId ||
        !_vaultDescriptors.contains(vault) ||
        vault.status != 'active' ||
        !_vaultKeys.containsKey(vault.id) ||
        vault.id == currentVaultId ||
        _repository?.vaultId == vault.id ||
        _membershipRefreshActive) {
      throw StateError(currentL10n.theWorkspaceWasSwitchedTryAgain);
    }
    final reader = _vaultRepository(
      vault,
      client,
      auth,
      device,
      info,
      homeOnly: true,
    );
    final loading = reader.loadHomeRecords(pull: pull && !usingCachedWorkspace);
    // The operation already owns its lease. Seal the reader immediately so
    // selection, lock and key replacement all wait for the very same drain.
    unawaited(_retireRepositoryAndTrack(reader));
    final rows = await loading;
    final catalog = hostReferenceCatalog(rows);
    // Session discovery is optional. Failure must not hide a saved machine.
    bool current() =>
        !_controllerDisposed &&
        allHomeVaults &&
        scope == authScopeToken &&
        request == _homeRequest &&
        selection == vaultSelectionToken &&
        identical(api, client);
    List<CloudSshSession> sessions = const [];
    List<CloudSshJoinable> joinable = const [];
    if (pull &&
        current() &&
        vault.canWrite &&
        info.capabilities.contains('cloud_ssh')) {
      try {
        sessions = (await CloudSshApi(
          client,
          vault.id,
        ).list()).where((s) => s.state == 'running').toList();
      } on Exception {
        // The selected Vault's normal live poll takes over on activation.
      }
    }
    if (pull && current() && sessionJoinAvailable && vaultIsShared(vault.id)) {
      try {
        joinable = await joinableSessions(vault.id);
      } on Exception {
        // Sharing may have been disabled by the server.
      }
    }
    return (
      vault: vault,
      hosts: catalog.hosts,
      groups: catalog.groups,
      sessions: sessions,
      joinable: joinable,
    );
  }

  Future<void> _retireRepositoryAndTrack(SyncRepository? repository) {
    if (repository == null) return Future<void>.value();
    final existing = _retiredRepositoryDrains[repository];
    if (existing != null) return existing;

    final drain = repository.retireAndWaitForKeyOperations();
    _retiredRepositoryDrains[repository] = drain;
    // Consume an unawaited drain's error while retaining its failed Future in
    // the registry. Cleanup barriers then fail closed instead of wiping keys
    // before a failed drain can prove that its operations are finished.
    unawaited(
      drain.then<void>((_) {
        if (identical(_retiredRepositoryDrains[repository], drain)) {
          _retiredRepositoryDrains.remove(repository);
        }
        _schedulePendingVaultKeyBufferWipe(repository.vaultId);
      }, onError: (_, _) {}),
    );
    return drain;
  }

  Future<void> _waitForRetiredRepositoryDrains({String? vaultId}) async {
    while (true) {
      final pending = _retiredRepositoryDrains.entries
          .where((entry) => vaultId == null || entry.key.vaultId == vaultId)
          .map((entry) => entry.value)
          .toList(growable: false);
      if (pending.isEmpty) return;
      await Future.wait<void>(pending);
    }
  }

  SyncRepository? _repository;
  int _repositoryBuildGeneration = 0;
  String? _publishedDeviceCapabilitiesFor;
  String? _publishedMembershipRolesFor;
  DateTime? _deviceCapabilityRetryAfter;
  String? _publishedRedactionCapabilitiesFor;
  DateTime? _redactionCapabilityRetryAfter;
  Future<void>? _redactionCapabilityPublishInFlight;

  String? get currentSyncInstanceId {
    final repository = _repository;
    return repository?.vaultId == currentVaultId
        ? repository!.instanceId
        : null;
  }

  String? get currentSyncServerSpaceId {
    final repository = _repository;
    return repository?.vaultId == currentVaultId
        ? repository!.serverSpaceId
        : null;
  }

  Future<void> selectVault(String vaultId) async {
    final requestGeneration = ++_vaultSelectionRequestGeneration;
    bool requestIsCurrent() =>
        requestGeneration == _vaultSelectionRequestGeneration;
    if (vaultMembershipBusy || _vaultMembershipChangeActive) {
      throw StateError(currentL10n.youCantSwitchVaultsWhileThe);
    }
    if (snapshotRecoveryActive) {
      throw StateError(currentL10n.youCantSwitchVaultsDuringSnapshot);
    }
    while (_membershipRefreshActive || _membershipRefreshFuture != null) {
      final refresh = _membershipRefreshFuture;
      if (refresh != null) {
        await refresh;
      } else {
        // The active flag is set immediately before its Future is published.
        // Join the refresh once that short publication window closes.
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      if (!requestIsCurrent()) return;
    }
    if (_vaultMembershipChangeActive) {
      throw StateError(currentL10n.youCantSwitchVaultsWhileThe);
    }
    if (snapshotRecoveryActive) {
      throw StateError(currentL10n.youCantSwitchVaultsDuringSnapshot);
    }
    final next = _vaultDescriptors
        .where((item) => item.id == vaultId)
        .firstOrNull;
    if (next == null || !_vaultKeys.containsKey(vaultId)) return;
    if (activeVault?.id == vaultId && _repository?.vaultId == vaultId) return;

    // If this Vault was recently retired, keep the current projection active
    // until its outstanding operations have drained. This is the same-Vault
    // reselect fence: a fresh repository must never overlap its predecessor's
    // serial queue for the same encrypted store.
    await _waitForRetiredRepositoryDrains(vaultId: vaultId);
    if (!requestIsCurrent()) return;
    _vaultSelectionGeneration++;
    final selectionGeneration = _vaultSelectionGeneration;
    activeVault = next;
    lastSuccessfulSyncAt = null;
    syncCheckpointServerGeneration = null;
    // The selected sync gate belongs to one repository. Let a new Vault sync
    // immediately while a retired repository finishes its own request; its
    // completion will only complete its local waiter and cannot clear this
    // new pass's state.
    syncing = false;
    _passes.detach();
    syncStatus = 'idle';
    errorMessage = null;
    noticeMessage = null;
    pendingCount = 0;
    receivedCount = 0;
    conflictCount = 0;
    unavailableRecordCount = 0;
    hosts.clear();
    _jumpHostRouteIssues.clear();
    _hostGroupReferenceIssues.clear();
    _unavailableGroupRecordIds.clear();
    credentials.clear();
    groups.clear();
    snippets.clear();
    shellHistoryRecords.clear();
    savedWorkspaces.clear();
    _openWorkspaceRecords.clear();
    vaultRecordsLoadedFor = null;
    activeSavedWorkspaceId = null;
    _workspacePaneTerminalTabIds.clear();
    knownHosts.clear();
    pendingKnownHostRecordIds.clear();
    preferences.clear();
    wallpaperRecords.clear();
    preferenceError = null;
    _resetDefaultSectionConflictRepair();
    _resetAuditState();
    _stopVaultPresenceHeartbeats(clearState: true);
    _defaultWorkspaceAppliedForVault = false;
    notifyListeners();
    final repositoryBuild = _buildRepository(
      waitForPreviousRepositoryDrain: false,
      expectedVaultSelectionGeneration: selectionGeneration,
    );
    await loadShellHistorySyncPreference();
    if (!requestIsCurrent() ||
        selectionGeneration != _vaultSelectionGeneration) {
      return;
    }
    await repositoryBuild;
    if (!requestIsCurrent() ||
        selectionGeneration != _vaultSelectionGeneration) {
      return;
    }
    await reloadRecords();
    if (!requestIsCurrent() ||
        selectionGeneration != _vaultSelectionGeneration) {
      return;
    }
    await refreshSyncStatus();
    if (!requestIsCurrent() ||
        selectionGeneration != _vaultSelectionGeneration) {
      return;
    }
    _startSyncHints();
    _startVaultPresenceHeartbeats();
    if (page == WorkspacePage.audit) unawaited(loadAudit());
    notifyListeners();
  }

  Future<void> reloadRecords() async {
    final repository = _repository;
    if (repository == null) return;
    final loadedVaultId = activeVault?.id;
    final selectionGeneration = _vaultSelectionGeneration;
    final loadGeneration = ++_recordsLoadGeneration;
    _traceSafeTeamLifecycle('records.load.start');
    final rows =
        await (loadRecordsForTesting?.call(repository) ??
            repository.loadRecords());
    _traceSafeTeamLifecycle('records.load.done');
    if (!identical(_repository, repository) ||
        activeVault?.id != loadedVaultId ||
        selectionGeneration != _vaultSelectionGeneration ||
        loadGeneration != _recordsLoadGeneration) {
      return;
    }
    List<PendingDefaultPreferenceRepair> pendingPreferenceRepairs = const [];
    var preferenceRepairScanFailed = false;
    try {
      _traceSafeTeamLifecycle('records.preference_repairs.start');
      pendingPreferenceRepairs = await repository
          .unconfirmedPreferenceRepairs();
      _traceSafeTeamLifecycle('records.preference_repairs.done');
    } catch (_) {
      // An unreadable repair marker cannot certify that optimistic local
      // tombstones reached the server. Keep preference changes locked.
      preferenceRepairScanFailed = true;
    }
    if (!identical(_repository, repository) ||
        activeVault?.id != loadedVaultId ||
        selectionGeneration != _vaultSelectionGeneration ||
        loadGeneration != _recordsLoadGeneration) {
      return;
    }
    _traceSafeTeamLifecycle('records.pending_operations.start');
    final pendingRecordIds = (await repository.database.allPendingOperations(
      repository.vaultId,
      instanceId: repository.instanceId,
      serverSpaceId: repository.serverSpaceId,
    )).map((operation) => operation.recordId).toSet();
    _traceSafeTeamLifecycle('records.pending_operations.done');
    if (!identical(_repository, repository) ||
        activeVault?.id != loadedVaultId ||
        selectionGeneration != _vaultSelectionGeneration ||
        loadGeneration != _recordsLoadGeneration) {
      return;
    }
    unavailableRecordCount = repository.unavailableRecordIds.length;
    final unavailableGroupRecordIds = <String>{};
    pendingKnownHostRecordIds
      ..clear()
      ..addAll(
        rows
            .where((row) => row['type'] == 'knownHost')
            .map((row) => row['_record_id'] ?? row['id'])
            .whereType<String>()
            .where(pendingRecordIds.contains),
      );
    hosts.clear();
    _jumpHostRouteIssues.clear();
    credentials.clear();
    groups.clear();
    snippets.clear();
    shellHistoryRecords.clear();
    savedWorkspaces.clear();
    _openWorkspaceRecords.clear();
    vaultRecordsLoadedFor = null;
    knownHosts.clear();
    preferences.clear();
    wallpaperRecords.clear();
    preferenceError = null;
    _unsupportedVaultPreferencePresent = false;
    String? unsupportedPreferenceError;
    _revisionIds.clear();
    for (final row in rows) {
      final type = row['type'];
      final id = row['_record_id'] ?? row['id'];
      final revision = row['_revision_id'];
      try {
        switch (type) {
          case 'host':
            final record = HostRecord.fromJson({
              ...row,
              if (id is String) 'id': id,
              'revision_id': revision,
            });
            hosts.add(record);
            if (revision is String) _revisionIds[record.id] = revision;
          case 'credential':
            final record = CredentialRecord.fromJson({
              ...row,
              if (id is String) 'id': id,
              'revision_id': revision,
            });
            credentials.add(record);
            if (revision is String) _revisionIds[record.id] = revision;
          case 'group':
            final group = GroupRecord.fromJson(row);
            groups.add(group);
            if (revision is String) _revisionIds[group.id] = revision;
          case 'snippet':
            final record = SnippetRecord.fromJson({
              ...row,
              if (id is String) 'id': id,
              'revision_id': revision,
            });
            snippets.add(record);
            if (revision is String) _revisionIds[record.id] = revision;
          case 'knownHost':
            final record = KnownHostRecord.fromJson(row);
            knownHosts.add(record);
            if (revision is String) _revisionIds[record.id] = revision;
          case 'preference':
            final record = VaultPreferenceRecord.fromJson(row);
            preferences.add(record);
            if (revision is String) _revisionIds[record.id] = revision;
          case 'workspace':
            final record = WorkspaceRecord.fromJson(row);
            (isOpenWorkspaceRecord(record)
                    ? _openWorkspaceRecords
                    : savedWorkspaces)
                .add(record);
            if (revision is String) _revisionIds[record.id] = revision;
          case 'shellHistory':
            shellHistoryRecords.add(
              ShellHistoryRecord.fromJson({...row, if (id is String) 'id': id}),
            );
          case VaultWallpaperRecord.recordType:
            final record = VaultWallpaperRecord.fromJson(row);
            wallpaperRecords.add(record);
            if (revision is String) _revisionIds[record.id] = revision;
          default:
            // Unknown/future types remain encrypted in the repository. Make
            // their omission visible and never expose a revision for editing.
            unavailableRecordCount++;
        }
      } on FormatException {
        if (type == 'group' && id is String) {
          unavailableGroupRecordIds.add(id);
        }
        if (type == 'preference') {
          unsupportedPreferenceError ??=
              currentL10n.thisVaultContainsPreferencesThatThis;
        }
        unavailableRecordCount++;
      } on TypeError {
        if (type == 'group' && id is String) {
          unavailableGroupRecordIds.add(id);
        }
        if (type == 'preference') {
          unsupportedPreferenceError ??=
              currentL10n.thisVaultContainsPreferencesThatThis;
        }
        unavailableRecordCount++;
      }
    }
    vaultRecordsLoadedFor = loadedVaultId;
    if (activeSavedWorkspaceId != null &&
        !savedWorkspaces.any((item) => item.id == activeSavedWorkspaceId)) {
      _workspacePaneTerminalTabIds.remove(activeSavedWorkspaceId);
      activeSavedWorkspaceId = null;
    }
    final workspacePreferences = preferences
        .where((item) => item.isDefaultWorkspaceSection)
        .toList(growable: false);
    _unsupportedVaultPreferencePresent = unsupportedPreferenceError != null;
    _preferenceRepairScanFailed = preferenceRepairScanFailed;
    const supportedPreferenceTuples =
        <({String scope, String key, String platformFamily})>[
          (
            scope: VaultPreferenceRecord.workspaceScope,
            key: VaultPreferenceRecord.defaultSectionKey,
            platformFamily: VaultPreferenceRecord.allPlatforms,
          ),
          (
            scope: VaultPreferenceRecord.workspaceScope,
            key: VaultPreferenceRecord.terminalFontSizeKey,
            platformFamily: VaultPreferenceRecord.allPlatforms,
          ),
          (
            scope: VaultPreferenceRecord.workspaceScope,
            key: VaultPreferenceRecord.terminalThemeKey,
            platformFamily: VaultPreferenceRecord.allPlatforms,
          ),
          (
            scope: VaultPreferenceRecord.workspaceScope,
            key: VaultPreferenceRecord.terminalShortcutsKey,
            platformFamily: VaultPreferenceRecord.allPlatforms,
          ),
        ];
    var databasePendingCount = -1;
    for (final tuple in supportedPreferenceTuples) {
      final tupleKey = _preferenceTupleKey(
        tuple.scope,
        tuple.key,
        tuple.platformFamily,
      );
      final state = _preferenceConflicts.putIfAbsent(
        tupleKey,
        _PreferenceTupleConflictState.new,
      );
      final candidates = preferences
          .where(
            (item) =>
                item.scope == tuple.scope &&
                item.key == tuple.key &&
                item.platformFamily == tuple.platformFamily,
          )
          .toList(growable: false);
      final pendingMarkers = pendingPreferenceRepairs
          .where(
            (marker) =>
                marker.scope == tuple.scope &&
                marker.key == tuple.key &&
                marker.platformFamily == tuple.platformFamily,
          )
          .toList(growable: false);
      state.candidates
        ..clear()
        ..addAll(candidates);

      if (candidates.length > 1) {
        state.observedServerViewRevision ??=
            repository.verifiedServerViewRevision;
        state.repairRequired = true;
        state.observedCandidateIds.addAll(candidates.map((item) => item.id));
      }
      if (pendingMarkers.isNotEmpty) {
        state.observedServerViewRevision ??=
            repository.verifiedServerViewRevision;
        state.repairRequired = true;
        final retainedIds = pendingMarkers
            .map((repair) => repair.retainedRecordId)
            .toSet();
        state.retainedRecordId = retainedIds.length == 1
            ? retainedIds.single
            : null;
        if (retainedIds.length > 1) {
          // Conflicting durable repair markers need deliberate recovery. A
          // later singleton pull cannot choose the intended record.
          state.markerConflictBlocked = true;
        }
      }
      if (preferenceRepairScanFailed &&
          (state.repairRequired ||
              candidates.length > 1 ||
              pendingMarkers.isNotEmpty)) {
        state.observedServerViewRevision ??=
            repository.verifiedServerViewRevision;
        state.repairRequired = true;
        state.verificationBlocked = true;
        // A failed marker scan invalidates prior candidate observations as
        // evidence for automatic singleton recovery. Once scanning succeeds,
        // the user must explicitly choose the retained ID and complete a
        // full readback before the latch can clear.
        state.observedCandidateIds.clear();
      } else {
        state.verificationBlocked = state.markerConflictBlocked;
      }

      if (state.repairRequired &&
          !state.repairBusy &&
          !state.verificationBlocked &&
          !preferenceRepairScanFailed &&
          unsupportedPreferenceError == null &&
          pendingMarkers.isEmpty &&
          candidates.length == 1 &&
          (state.observedServerViewRevision == null ||
              repository.verifiedServerViewRevision >
                  state.observedServerViewRevision!) &&
          syncStatus == 'idle') {
        databasePendingCount = databasePendingCount < 0
            ? await database.countPending(
                loadedVaultId ?? repository.vaultId,
                instanceId: repository.instanceId,
                serverSpaceId: repository.serverSpaceId,
              )
            : databasePendingCount;
        if (databasePendingCount == 0 &&
            (state.observedCandidateIds.contains(candidates.single.id) ||
                state.retainedRecordId == candidates.single.id)) {
          // A new full pull proved this tuple has exactly one candidate and no
          // repair outbox remains. Clear only this tuple's latch.
          _preferenceConflicts.remove(tupleKey);
        }
      }
    }
    _traceSafeTeamLifecycle('records.preference_projection.done');
    final defaultConflict =
        _preferenceConflicts[_preferenceTupleKey(
          VaultPreferenceRecord.workspaceScope,
          VaultPreferenceRecord.defaultSectionKey,
          VaultPreferenceRecord.allPlatforms,
        )];
    final fontConflict =
        _preferenceConflicts[_preferenceTupleKey(
          VaultPreferenceRecord.workspaceScope,
          VaultPreferenceRecord.terminalFontSizeKey,
          VaultPreferenceRecord.allPlatforms,
        )];
    final themeConflict =
        _preferenceConflicts[_preferenceTupleKey(
          VaultPreferenceRecord.workspaceScope,
          VaultPreferenceRecord.terminalThemeKey,
          VaultPreferenceRecord.allPlatforms,
        )];
    if (unsupportedPreferenceError != null) {
      preferenceError = unsupportedPreferenceError;
    } else if (preferenceRepairScanFailed) {
      preferenceError = currentL10n.thePreferenceRepairStateCantBe;
    } else if (defaultConflict?.repairRequired == true) {
      preferenceError = currentL10n.theDefaultWorkspacePreferenceInThis;
    } else if (fontConflict?.repairRequired == true) {
      preferenceError = currentL10n.theTerminalFontSizePreferenceIn;
    } else if (themeConflict?.repairRequired == true) {
      preferenceError = currentL10n.theTerminalColorPreferenceInThis;
    } else if (_terminalShortcutsConflictState.repairRequired) {
      preferenceError = currentL10n.theTerminalShortcutPreferenceInThis;
    } else {
      preferenceError = null;
    }
    if (!_defaultWorkspaceAppliedForVault &&
        stage == ClientStage.workspace &&
        workspacePreferences.length == 1 &&
        !preferenceRepairScanFailed &&
        defaultConflict?.repairRequired != true) {
      // A newly authorized device may receive this record in its first sync,
      // after the initial unlock reload. Leave the flag clear while there is
      // no preference so that reload can apply it once it arrives. Explicit
      // navigation marks the choice as handled below.
      _defaultWorkspaceAppliedForVault = true;
      page = _workspacePageForPreference(workspacePreferences.single.value);
    }
    hosts.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    _rebuildJumpHostRouteIssues();
    _seedServerSourceAcks();
    _unavailableGroupRecordIds
      ..clear()
      ..addAll(unavailableGroupRecordIds);
    _rebuildHostGroupReferenceIssues();
    credentials.sort(
      (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
    );
    snippets.sort(
      (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
    );
    savedWorkspaces.sort(
      (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
    );
    knownHosts.sort((a, b) {
      final endpoint = a.endpoint.compareTo(b.endpoint);
      return endpoint != 0 ? endpoint : a.id.compareTo(b.id);
    });
    shellHistoryRecords.sort((a, b) {
      final time = a.completedAtMs.compareTo(b.completedAtMs);
      return time == 0 ? a.id.compareTo(b.id) : time;
    });
    _traceSafeTeamLifecycle('records.notify.start');
    unawaited(_cacheOfflineHosts());
    notifyListeners();
    _traceSafeTeamLifecycle('records.notify.done');
  }

  String get defaultWorkspaceSection {
    final matches = preferences
        .where((item) => item.isDefaultWorkspaceSection)
        .toList(growable: false);
    if (matches.length != 1) return 'hosts';
    return matches.single.value;
  }

  WorkspacePage _workspacePageForPreference(String section) =>
      switch (section) {
        'hosts' => WorkspacePage.hosts,
        'groups' => WorkspacePage.groups,
        'credentials' => WorkspacePage.credentials,
        'snippets' => WorkspacePage.snippets,
        _ => WorkspacePage.hosts,
      };

  Future<WorkspacePreferenceSaveOutcome> saveWorkspaceDefaultSection(
    String section,
  ) async {
    _assertEditsAllowed(requireWritableVault: true);
    if (hasDefaultSectionPreferenceConflict || preferenceError != null) {
      throw StateError(currentL10n.theDefaultWorkspacePreferenceNeedsAn);
    }
    if (activeVault?.canWrite != true || activeVault?.status != 'active') {
      throw StateError(currentL10n.theCurrentVaultIsReadOnly);
    }
    final targetVaultId = activeVault?.id;
    if (targetVaultId == null) throw StateError(currentL10n.chooseAVaultFirst);
    final repository = _requireRepository();
    final existing = _workspacePreferenceRecord();
    final record = VaultPreferenceRecord.defaultWorkspaceSection(
      value: section,
      id: existing?.id,
    );
    final baseRevisionId = existing == null
        ? null
        : _revisionIds[existing.id] ?? existing.revisionId;
    final envelope = await repository.saveRecord(
      recordId: record.id,
      plaintext: record.toJson(),
      baseRevisionId: baseRevisionId,
      operation: existing == null ? 'create' : 'update',
    );
    // Vault selection and logout may run while encryption/database I/O is in
    // flight. The operation remains safely queued for its captured Vault, but
    // its result must not leak into a different Vault's in-memory view.
    if (activeVault?.id != targetVaultId ||
        !identical(_repository, repository)) {
      return WorkspacePreferenceSaveOutcome.queuedInOriginalVault;
    }
    final revisionId =
        (envelope['header'] as Map<String, dynamic>)['revision_id'] as String;
    _revisionIds[record.id] = revisionId;
    final saved = record.copyWith(revisionId: revisionId);
    preferences
      ..removeWhere((item) => item.isDefaultWorkspaceSection)
      ..add(saved);
    preferenceError = null;
    _setNotice(currentL10n.defaultWorkspacePreferenceSavedEncryptedIt);
    await refreshSyncStatus();
    if (activeVault?.id != targetVaultId ||
        !identical(_repository, repository)) {
      return WorkspacePreferenceSaveOutcome.queuedInOriginalVault;
    }
    _automaticSync.scheduleEdit();
    notifyListeners();
    return WorkspacePreferenceSaveOutcome.savedToActiveVault;
  }

  Future<WorkspacePreferenceSaveOutcome> saveTerminalFontSizePreference(
    int fontSize,
  ) async {
    _assertEditsAllowed(requireWritableVault: true);
    if (hasTerminalFontSizePreferenceConflict || preferenceError != null) {
      throw StateError(currentL10n.theTerminalFontSizePreferenceNeeds);
    }
    if (activeVault?.canWrite != true || activeVault?.status != 'active') {
      throw StateError(currentL10n.theCurrentVaultIsReadOnly);
    }
    final targetVaultId = activeVault?.id;
    if (targetVaultId == null) throw StateError(currentL10n.chooseAVaultFirst);
    final repository = _requireRepository();
    final existing = _terminalFontSizePreferenceRecord();
    final record = VaultPreferenceRecord.terminalFontSize(
      fontSize: fontSize,
      id: existing?.id,
    );
    final baseRevisionId = existing == null
        ? null
        : _revisionIds[existing.id] ?? existing.revisionId;
    final envelope = await repository.saveRecord(
      recordId: record.id,
      plaintext: record.toJson(),
      baseRevisionId: baseRevisionId,
      operation: existing == null ? 'create' : 'update',
    );
    if (activeVault?.id != targetVaultId ||
        !identical(_repository, repository)) {
      return WorkspacePreferenceSaveOutcome.queuedInOriginalVault;
    }
    final revisionId =
        (envelope['header'] as Map<String, dynamic>)['revision_id'] as String;
    _revisionIds[record.id] = revisionId;
    final saved = record.copyWith(revisionId: revisionId);
    preferences
      ..removeWhere((item) => item.isTerminalFontSize)
      ..add(saved);
    preferenceError = null;
    _setNotice(currentL10n.terminalFontSizePreferenceSavedEncrypted);
    await refreshSyncStatus();
    if (activeVault?.id != targetVaultId ||
        !identical(_repository, repository)) {
      return WorkspacePreferenceSaveOutcome.queuedInOriginalVault;
    }
    _automaticSync.scheduleEdit();
    notifyListeners();
    return WorkspacePreferenceSaveOutcome.savedToActiveVault;
  }

  Future<WorkspacePreferenceSaveOutcome> saveTerminalThemePreference(
    VaultTerminalThemeChoice theme,
  ) async {
    _assertEditsAllowed(requireWritableVault: true);
    if (hasTerminalThemePreferenceConflict || preferenceError != null) {
      throw StateError(currentL10n.theTerminalColorPreferenceNeedsAn);
    }
    if (activeVault?.canWrite != true || activeVault?.status != 'active') {
      throw StateError(currentL10n.theCurrentVaultIsReadOnly);
    }
    final targetVaultId = activeVault?.id;
    if (targetVaultId == null) throw StateError(currentL10n.chooseAVaultFirst);
    final repository = _requireRepository();
    final existing = _terminalThemePreferenceRecord();
    final record = VaultPreferenceRecord.terminalTheme(
      theme: theme,
      id: existing?.id,
    );
    final baseRevisionId = existing == null
        ? null
        : _revisionIds[existing.id] ?? existing.revisionId;
    final envelope = await repository.saveRecord(
      recordId: record.id,
      plaintext: record.toJson(),
      baseRevisionId: baseRevisionId,
      operation: existing == null ? 'create' : 'update',
    );
    if (activeVault?.id != targetVaultId ||
        !identical(_repository, repository)) {
      return WorkspacePreferenceSaveOutcome.queuedInOriginalVault;
    }
    final revisionId =
        (envelope['header'] as Map<String, dynamic>)['revision_id'] as String;
    _revisionIds[record.id] = revisionId;
    final saved = record.copyWith(revisionId: revisionId);
    preferences
      ..removeWhere((item) => item.isTerminalTheme)
      ..add(saved);
    preferenceError = null;
    _setNotice(currentL10n.terminalColorPreferenceSavedEncryptedIt);
    await refreshSyncStatus();
    if (activeVault?.id != targetVaultId ||
        !identical(_repository, repository)) {
      return WorkspacePreferenceSaveOutcome.queuedInOriginalVault;
    }
    _automaticSync.scheduleEdit();
    notifyListeners();
    return WorkspacePreferenceSaveOutcome.savedToActiveVault;
  }

  // ---------------------------------------------------------------------------
  // Account wallpaper: an encrypted `wallpaper` record in a Vault only this
  // account is a member of, whose image is an encrypted attachment in that
  // Vault's object store (see lib/sync/wallpaper_sync.dart).

  /// Whether the account wallpaper can be read and saved right now.
  WallpaperSyncAvailability get wallpaperSyncAvailability {
    if (session == null || identity == null || api == null) {
      return WallpaperSyncAvailability.signedOut;
    }
    if (workspaceLocked) return WallpaperSyncAvailability.locked;
    final vault = activeVault;
    final repository = _repository;
    if (vault == null || repository == null || repository.vaultId != vault.id) {
      return WallpaperSyncAvailability.noVault;
    }
    if (vaultOrganization(vault.id) != null ||
        !_soloOwnedVaultIds.contains(vault.id)) {
      return WallpaperSyncAvailability.sharedVault;
    }
    if (!vault.canWrite ||
        vault.status != 'active' ||
        !repository.canWrite ||
        repository.deletionPending) {
      return WallpaperSyncAvailability.readOnly;
    }
    if (vaultRecordsLoadedFor != vault.id) {
      return WallpaperSyncAvailability.loading;
    }
    return WallpaperSyncAvailability.available;
  }

  /// The Vault holding the account wallpaper, while it is available.
  String? get wallpaperSyncVaultId =>
      wallpaperSyncAvailability == WallpaperSyncAvailability.available
      ? activeVault?.id
      : null;

  /// The account wallpaper record: the newest one if two devices created it
  /// at the same time.
  VaultWallpaperRecord? get accountWallpaperRecord {
    VaultWallpaperRecord? best;
    for (final record in wallpaperRecords) {
      if (best == null ||
          record.value.updatedAtMs > best.value.updatedAtMs ||
          (record.value.updatedAtMs == best.value.updatedAtMs &&
              record.id.compareTo(best.id) > 0)) {
        best = record;
      }
    }
    return best;
  }

  /// A fresh attachment cipher for the wallpaper image.
  HostAttachmentCrypto wallpaperImageCrypto() =>
      HostAttachmentCrypto(randomBytes: crypto.randomBytes);

  /// Encrypts and queues the account wallpaper record in [vaultId] (which
  /// must still be the available wallpaper Vault). Its image objects must
  /// already be uploaded: the server only accepts references to them then.
  Future<void> saveAccountWallpaper(
    VaultWallpaperValue value, {
    required String vaultId,
  }) async {
    _assertEditsAllowed(requireWritableVault: true);
    if (wallpaperSyncVaultId != vaultId) {
      throw StateError('The account wallpaper Vault is not available.');
    }
    final repository = _requireRepository();
    final existing = accountWallpaperRecord;
    final record = VaultWallpaperRecord.create(value: value, id: existing?.id);
    final baseRevisionId = existing == null
        ? null
        : _revisionIds[existing.id] ?? existing.revisionId;
    final envelope = await repository.saveRecord(
      recordId: record.id,
      plaintext: record.toJson(),
      baseRevisionId: baseRevisionId,
      operation: existing == null ? 'create' : 'update',
    );
    if (activeVault?.id != vaultId || !identical(_repository, repository)) {
      return;
    }
    final revisionId =
        (envelope['header'] as Map<String, dynamic>)['revision_id'] as String;
    _revisionIds[record.id] = revisionId;
    wallpaperRecords
      ..removeWhere((item) => item.id == record.id)
      ..add(record.copyWith(revisionId: revisionId));
    await refreshSyncStatus();
    if (activeVault?.id != vaultId || !identical(_repository, repository)) {
      return;
    }
    _automaticSync.scheduleEdit();
    notifyListeners();
  }

  List<WindowCombination> get windowCombinations {
    final matches = preferences
        .where(
          (p) =>
              p.scope == 'workspace' &&
              p.key == VaultPreferenceRecord.windowCombinationsKey &&
              p.platformFamily == 'all',
        )
        .toList();
    if (matches.length > 1) throw StateError(currentL10n.theWindowSetHasASync);
    return matches.isEmpty
        ? []
        : WindowCombination.decode(matches.single.value);
  }

  bool _savingWindowCombinations = false;
  Future<void> saveWindowCombinations(List<WindowCombination> values) async {
    if (_savingWindowCombinations) {
      throw StateError(currentL10n.theWindowSetIsBeingSaved);
    }
    _savingWindowCombinations = true;
    try {
      _assertEditsAllowed(requireWritableVault: true);
      if (preferenceError != null) {
        throw StateError(currentL10n.resolveThePreferenceReadErrorFirst);
      }
      final target = activeVault?.id;
      if (target == null ||
          activeVault?.canWrite != true ||
          activeVault?.status != 'active') {
        throw StateError(currentL10n.theCurrentVaultIsntWritable);
      }
      windowCombinations; // Refuse ambiguous duplicate tuples.
      final existing = preferences
          .where((p) => p.key == VaultPreferenceRecord.windowCombinationsKey)
          .firstOrNull;
      final record = VaultPreferenceRecord.windowCombinations(
        value: WindowCombination.encode(values),
        id: existing?.id,
      );
      final repository = _requireRepository();
      final envelope = await repository.saveRecord(
        recordId: record.id,
        plaintext: record.toJson(),
        baseRevisionId: existing == null
            ? null
            : _revisionIds[existing.id] ?? existing.revisionId,
        operation: existing == null ? 'create' : 'update',
      );
      if (activeVault?.id != target || !identical(_repository, repository))
        return;
      final revision =
          (envelope['header'] as Map<String, dynamic>)['revision_id'] as String;
      _revisionIds[record.id] = revision;
      preferences
        ..removeWhere(
          (p) => p.key == VaultPreferenceRecord.windowCombinationsKey,
        )
        ..add(record.copyWith(revisionId: revision));
      _automaticSync.scheduleEdit();
      notifyListeners();
    } finally {
      _savingWindowCombinations = false;
    }
  }

  // -- Open workspace (browser client) ---------------------------------------
  //
  // The browser client keeps the tabs it has open in one encrypted record of
  // this account and Vault, so a reload or another browser can bring them
  // back. See lib/domain/open_workspace_snapshot.dart for the record.

  String? get _ownOpenWorkspaceRecordId {
    final accountId = currentAccountId, vaultId = activeVault?.id;
    return accountId == null || vaultId == null
        ? null
        : openWorkspaceRecordId(accountId: accountId, vaultId: vaultId);
  }

  bool _carriesOpenWorkspace(String recordId) =>
      recordId == _ownOpenWorkspaceRecordId ||
      _openWorkspaceRecords.any((record) => record.id == recordId);

  /// The synced snapshot of this account's open tabs in the active Vault, as
  /// of the last record load; null when there is none.
  OpenWorkspaceSnapshot? get syncedOpenWorkspaceSnapshot {
    final id = _ownOpenWorkspaceRecordId;
    if (id == null || vaultRecordsLoadedFor != activeVault?.id) return null;
    return openWorkspaceSnapshotOf(
      _openWorkspaceRecords.where((record) => record.id == id).firstOrNull,
    );
  }

  Future<void> _openWorkspaceWrites = Future<void>.value();

  /// Stores [snapshot] as the synced copy. Returns false when it could not
  /// be stored (Vault not writable, locked, not loaded, ...): nothing is
  /// reported, and the caller simply tries again with a later snapshot.
  Future<bool> saveOpenWorkspaceSnapshot(OpenWorkspaceSnapshot snapshot) {
    final write = _openWorkspaceWrites.then(
      (_) => _saveOpenWorkspaceSnapshot(snapshot),
    );
    _openWorkspaceWrites = write.then((_) {}, onError: (Object _) {});
    return write.catchError((Object _) => false);
  }

  Future<bool> _saveOpenWorkspaceSnapshot(
    OpenWorkspaceSnapshot snapshot,
  ) async {
    if (!serverHostedClient) return false;
    final vault = activeVault, repository = _repository;
    final id = _ownOpenWorkspaceRecordId;
    if (vault == null ||
        repository == null ||
        id == null ||
        repository.vaultId != vault.id ||
        !vault.canWrite ||
        vault.status != 'active' ||
        vaultRecordsLoadedFor != vault.id) {
      return false;
    }
    _assertEditsAllowed(requireWritableVault: true);
    // The head as the local store has it now, including this browser's own
    // unsent writes, so consecutive snapshots form one chain.
    final head = await repository.database.cachedEnvelope(
      vault.id,
      id,
      instanceId: repository.instanceId,
      serverSpaceId: repository.serverSpaceId,
    );
    // Deleted (from a client that lists it as a saved workspace): the user
    // does not want it in this Vault. This browser's own copy still works.
    if (head != null && head.isDeleted) return false;
    final previous = _openWorkspaceRecords
        .where((record) => record.id == id)
        .firstOrNull;
    final record = openWorkspaceRecord(
      id: id,
      name: currentL10n.openTabsAutomaticWorkspaceName,
      snapshot: snapshot,
      previous: previous,
    );
    if (record == null) return false;
    if (workspaceLocked ||
        activeVault?.id != vault.id ||
        !identical(_repository, repository)) {
      return false;
    }
    final envelope = await repository.saveRecord(
      recordId: id,
      plaintext: record.toJson(),
      baseRevisionId: head?.revisionId,
      operation: head == null ? 'create' : 'update',
    );
    if (activeVault?.id != vault.id || !identical(_repository, repository)) {
      return true;
    }
    final revision =
        (envelope['header'] as Map<String, dynamic>)['revision_id'] as String;
    _revisionIds[id] = revision;
    _openWorkspaceRecords
      ..removeWhere((item) => item.id == id)
      ..add(record.copyWith(revisionId: revision));
    _automaticSync.scheduleEdit();
    unawaited(
      refreshPendingCountForVault(vault.id).then((_) {}, onError: (Object _) {}),
    );
    return true;
  }

  final Set<String> _openWorkspaceConflictsSettled = {};
  bool _settlingOpenWorkspaceConflicts = false;

  /// Two browsers stored a snapshot at the same time. The later one already
  /// is the record; the other branch is dropped without asking anyone.
  Future<void> _settleOpenWorkspaceConflicts(
    SyncRepository repository, {
    required Iterable<String> local,
    required Iterable<String> feed,
  }) async {
    final localIds = local.where(_openWorkspaceConflictsSettled.add).toList();
    final feedIds = feed.where(_openWorkspaceConflictsSettled.add).toList();
    if ((localIds.isEmpty && feedIds.isEmpty) ||
        _settlingOpenWorkspaceConflicts ||
        workspaceLocked ||
        activeVault?.canWrite != true) {
      return;
    }
    _settlingOpenWorkspaceConflicts = true;
    try {
      for (final id in localIds) {
        try {
          await repository.resolveConflictBranch(
            conflictId: id,
            keepLocal: false,
          );
        } on Object {
          // Left as it is: it stays out of the conflict list either way.
        }
      }
      for (final id in feedIds) {
        try {
          await repository.retainCurrentConflictHead(id);
        } on Object {
          // As above.
        }
      }
      if (identical(_repository, repository)) _automaticSync.scheduleEdit();
    } finally {
      _settlingOpenWorkspaceConflicts = false;
    }
  }

  Future<WorkspacePreferenceSaveOutcome> saveTerminalShortcutsPreference(
    TerminalShortcutBindings bindings,
  ) async {
    _assertEditsAllowed(requireWritableVault: true);
    if (hasTerminalShortcutsPreferenceConflict || preferenceError != null) {
      throw StateError(currentL10n.theTerminalShortcutPreferenceNeedsAn);
    }
    if (activeVault?.canWrite != true || activeVault?.status != 'active') {
      throw StateError(currentL10n.theCurrentVaultIsReadOnly);
    }
    final targetVaultId = activeVault?.id;
    if (targetVaultId == null) throw StateError(currentL10n.chooseAVaultFirst);
    final repository = _requireRepository();
    final existing = _terminalShortcutsPreferenceRecord();
    final record = VaultPreferenceRecord.terminalShortcuts(
      bindings: bindings,
      id: existing?.id,
    );
    final baseRevisionId = existing == null
        ? null
        : _revisionIds[existing.id] ?? existing.revisionId;
    final envelope = await repository.saveRecord(
      recordId: record.id,
      plaintext: record.toJson(),
      baseRevisionId: baseRevisionId,
      operation: existing == null ? 'create' : 'update',
    );
    if (activeVault?.id != targetVaultId ||
        !identical(_repository, repository)) {
      return WorkspacePreferenceSaveOutcome.queuedInOriginalVault;
    }
    final revisionId =
        (envelope['header'] as Map<String, dynamic>)['revision_id'] as String;
    _revisionIds[record.id] = revisionId;
    final saved = record.copyWith(revisionId: revisionId);
    preferences
      ..removeWhere((item) => item.isTerminalShortcuts)
      ..add(saved);
    preferenceError = null;
    _setNotice(currentL10n.terminalShortcutPreferenceSavedEncryptedIt);
    await refreshSyncStatus();
    if (activeVault?.id != targetVaultId ||
        !identical(_repository, repository)) {
      return WorkspacePreferenceSaveOutcome.queuedInOriginalVault;
    }
    _automaticSync.scheduleEdit();
    notifyListeners();
    return WorkspacePreferenceSaveOutcome.savedToActiveVault;
  }

  /// Resolves duplicate synced default-section records after the user chooses
  /// the record ID to keep.
  Future<void> repairDefaultWorkspaceSectionConflict({
    required String retainedRecordId,
  }) => _repairPreferenceTupleConflict(
    scope: VaultPreferenceRecord.workspaceScope,
    key: VaultPreferenceRecord.defaultSectionKey,
    platformFamily: VaultPreferenceRecord.allPlatforms,
    retainedRecordId: retainedRecordId,
  );

  /// Resolves duplicate synced terminal-font-size records by the record ID
  /// explicitly chosen by the user.
  Future<void> repairTerminalFontSizePreferenceConflict({
    required String retainedRecordId,
  }) => _repairPreferenceTupleConflict(
    scope: VaultPreferenceRecord.workspaceScope,
    key: VaultPreferenceRecord.terminalFontSizeKey,
    platformFamily: VaultPreferenceRecord.allPlatforms,
    retainedRecordId: retainedRecordId,
  );

  /// Resolves duplicate synced terminal-theme records by the record ID
  /// explicitly chosen by the user.
  Future<void> repairTerminalThemePreferenceConflict({
    required String retainedRecordId,
  }) => _repairPreferenceTupleConflict(
    scope: VaultPreferenceRecord.workspaceScope,
    key: VaultPreferenceRecord.terminalThemeKey,
    platformFamily: VaultPreferenceRecord.allPlatforms,
    retainedRecordId: retainedRecordId,
  );

  /// Resolves duplicate terminal-shortcut records by retaining the record ID
  /// chosen explicitly by the user and syncing encrypted tombstones for the
  /// other branches.
  Future<void> repairTerminalShortcutsPreferenceConflict({
    required String retainedRecordId,
  }) => _repairPreferenceTupleConflict(
    scope: VaultPreferenceRecord.workspaceScope,
    key: VaultPreferenceRecord.terminalShortcutsKey,
    platformFamily: VaultPreferenceRecord.allPlatforms,
    retainedRecordId: retainedRecordId,
  );

  Future<void> _repairPreferenceTupleConflict({
    required String scope,
    required String key,
    required String platformFamily,
    required String retainedRecordId,
  }) async {
    final tupleState = _preferenceConflictState(scope, key, platformFamily);
    final label = switch (key) {
      VaultPreferenceRecord.defaultSectionKey => currentL10n.defaultWorkspace,
      VaultPreferenceRecord.terminalThemeKey => currentL10n.terminalColors,
      VaultPreferenceRecord.terminalShortcutsKey =>
        currentL10n.terminalShortcuts,
      _ => currentL10n.terminalFontSize,
    };
    if (_preferenceConflicts.values.any((state) => state.repairBusy)) {
      throw StateError(currentL10n.aPreferenceRepairIsInProgress);
    }
    _assertEditsAllowed(requireWritableVault: true);
    final selectedVault = activeVault;
    final repository = _repository;
    final vaultId = selectedVault?.id;
    if (selectedVault == null ||
        vaultId == null ||
        selectedVault.canWrite != true ||
        selectedVault.status != 'active' ||
        repository == null ||
        repository.vaultId != vaultId ||
        !repository.canWrite ||
        repository.deletionPending) {
      throw StateError(currentL10n.theCurrentVaultIsntWritableSo(label));
    }
    if (!tupleState.repairRequired) {
      throw StateError(currentL10n.thereAreNoPendingLabelPreference(label));
    }
    if (_unsupportedVaultPreferencePresent) {
      throw StateError(
        currentL10n.thisVaultContainsUnsupportedPreferenceRecords,
      );
    }
    if (_preferenceRepairScanFailed || tupleState.verificationBlocked) {
      throw StateError(currentL10n.thePreferenceRepairStateCantBe2);
    }
    final selected = tupleState.candidates
        .where((candidate) => candidate.id == retainedRecordId)
        .firstOrNull;
    if (selected == null) {
      throw StateError(currentL10n.chooseALabelPreferenceFromThe(label));
    }
    final pinnedRetainedId = tupleState.retainedRecordId;
    if (pinnedRetainedId != null && pinnedRetainedId != retainedRecordId) {
      throw StateError(currentL10n.anExistingRepairTombstoneAlreadySpecifies);
    }
    final selectionGeneration = _vaultSelectionGeneration;
    final displayedCandidates = _preferenceCandidateState(
      tupleState.candidates,
    );
    final selectedValue = selected.value;
    tupleState.repairBusy = true;
    tupleState.retainedRecordId = retainedRecordId;
    notifyListeners();
    try {
      final markersBeforeSync = await repository.unconfirmedPreferenceRepairs();
      _ensurePreferenceRepairContext(
        repository: repository,
        vaultId: vaultId,
        selectionGeneration: selectionGeneration,
      );
      if (markersBeforeSync.any(
        (marker) =>
            _repairMarkerMatchesTuple(
              marker,
              scope: scope,
              key: key,
              platformFamily: platformFamily,
            ) &&
            marker.retainedRecordId != retainedRecordId,
      )) {
        throw StateError(currentL10n.theRecordRetainedByAnExisting);
      }

      await _verifiedPreferenceRepairSync(
        repository: repository,
        vaultId: vaultId,
        selectionGeneration: selectionGeneration,
      );
      var pendingMarkers = _matchingPreferenceRepairMarkers(
        await repository.unconfirmedPreferenceRepairs(),
        scope: scope,
        key: key,
        platformFamily: platformFamily,
      );
      if (pendingMarkers.isNotEmpty) {
        // A push happens after that pass's pull. A second complete pass must
        // observe the acknowledged tombstone through the current cursor.
        await _verifiedPreferenceRepairSync(
          repository: repository,
          vaultId: vaultId,
          selectionGeneration: selectionGeneration,
        );
        pendingMarkers = _matchingPreferenceRepairMarkers(
          await repository.unconfirmedPreferenceRepairs(),
          scope: scope,
          key: key,
          platformFamily: platformFamily,
        );
      }
      if (pendingMarkers.isNotEmpty) {
        throw StateError(currentL10n.theRepairTombstoneHasntBeenConfirmed);
      }

      final currentCandidates = _currentPreferenceRecords(
        scope: scope,
        key: key,
        platformFamily: platformFamily,
      );
      final currentState = _preferenceCandidateState(currentCandidates);
      if (!_samePreferenceCandidateState(displayedCandidates, currentState)) {
        // New rows or changed values/revisions require a fresh explicit user
        // choice. No tombstones have been written in this pass.
        throw StateError(currentL10n.theConflictCandidatesOrVersionsChanged);
      }
      if (currentCandidates.isEmpty ||
          !currentCandidates.any(
            (candidate) =>
                candidate.id == retainedRecordId &&
                candidate.value == selectedValue,
          )) {
        throw StateError(currentL10n.theSelectedRetainedRecordChangedCheck);
      }
      for (final candidate in currentCandidates) {
        final currentRevision = _revisionIds[candidate.id];
        if (candidate.revisionId == null ||
            currentRevision == null ||
            candidate.revisionId != currentRevision) {
          throw StateError(currentL10n.theCandidateRecordIsMissingA);
        }
      }

      if (currentCandidates.length == 1 &&
          currentCandidates.single.id == retainedRecordId) {
        _preferenceConflicts.remove(
          _preferenceTupleKey(scope, key, platformFamily),
        );
        _refreshPreferenceError();
        _setNotice(currentL10n.theLabelPreferenceConflictWasConfirmed(label));
        notifyListeners();
        return;
      }

      for (final candidate in currentCandidates) {
        if (candidate.id == retainedRecordId) continue;
        _ensurePreferenceRepairContext(
          repository: repository,
          vaultId: vaultId,
          selectionGeneration: selectionGeneration,
        );
        await repository.saveRecord(
          recordId: candidate.id,
          baseRevisionId: candidate.revisionId,
          operation: 'delete',
          plaintext: {
            'id': candidate.id,
            'type': 'preference',
            'deleted': true,
            'preference_conflict_repair': {
              'version': 1,
              'kind': 'duplicate_preference_tuple',
              'scope': scope,
              'key': key,
              'platform_family': platformFamily,
              'retained_record_id': retainedRecordId,
            },
          },
        );
      }

      await _verifiedPreferenceRepairSync(
        repository: repository,
        vaultId: vaultId,
        selectionGeneration: selectionGeneration,
      );
      pendingMarkers = _matchingPreferenceRepairMarkers(
        await repository.unconfirmedPreferenceRepairs(),
        scope: scope,
        key: key,
        platformFamily: platformFamily,
      );
      if (pendingMarkers.isNotEmpty) {
        await _verifiedPreferenceRepairSync(
          repository: repository,
          vaultId: vaultId,
          selectionGeneration: selectionGeneration,
        );
        pendingMarkers = _matchingPreferenceRepairMarkers(
          await repository.unconfirmedPreferenceRepairs(),
          scope: scope,
          key: key,
          platformFamily: platformFamily,
        );
      }
      if (pendingMarkers.isNotEmpty) {
        throw StateError(currentL10n.theDeletionTombstoneIsStillWaiting);
      }
      final finalCandidates = _currentPreferenceRecords(
        scope: scope,
        key: key,
        platformFamily: platformFamily,
      );
      if (finalCandidates.length != 1 ||
          finalCandidates.single.id != retainedRecordId ||
          finalCandidates.single.value != selectedValue ||
          finalCandidates.single.revisionId == null ||
          _revisionIds[retainedRecordId] != finalCandidates.single.revisionId ||
          await repository.database.countPending(
                vaultId,
                instanceId: repository.instanceId,
                serverSpaceId: repository.serverSpaceId,
              ) !=
              0 ||
          syncStatus != 'idle') {
        throw StateError(currentL10n.theServerHasntConfirmedThatOnly(label));
      }

      _preferenceConflicts.remove(
        _preferenceTupleKey(scope, key, platformFamily),
      );
      _refreshPreferenceError();
      _setNotice(currentL10n.theLabelPreferenceConflictWasRepaired(label));
      notifyListeners();
    } catch (_) {
      if (identical(_repository, repository) &&
          activeVault?.id == vaultId &&
          _vaultSelectionGeneration == selectionGeneration) {
        tupleState.observedServerViewRevision ??=
            repository.verifiedServerViewRevision;
        tupleState.repairRequired = true;
        _refreshPreferenceError();
      }
      rethrow;
    } finally {
      if (identical(_repository, repository) &&
          activeVault?.id == vaultId &&
          _vaultSelectionGeneration == selectionGeneration) {
        tupleState.repairBusy = false;
        notifyListeners();
      }
    }
  }

  List<VaultPreferenceRecord> _currentPreferenceRecords({
    required String scope,
    required String key,
    required String platformFamily,
  }) => preferences
      .where(
        (item) =>
            item.scope == scope &&
            item.key == key &&
            item.platformFamily == platformFamily,
      )
      .toList(growable: false);

  List<PendingDefaultPreferenceRepair> _matchingPreferenceRepairMarkers(
    Iterable<PendingDefaultPreferenceRepair> markers, {
    required String scope,
    required String key,
    required String platformFamily,
  }) => markers
      .where(
        (marker) => _repairMarkerMatchesTuple(
          marker,
          scope: scope,
          key: key,
          platformFamily: platformFamily,
        ),
      )
      .toList(growable: false);

  bool _repairMarkerMatchesTuple(
    PendingDefaultPreferenceRepair marker, {
    required String scope,
    required String key,
    required String platformFamily,
  }) =>
      marker.scope == scope &&
      marker.key == key &&
      marker.platformFamily == platformFamily;

  void _refreshPreferenceError() {
    if (_unsupportedVaultPreferencePresent) {
      preferenceError = currentL10n.thisVaultContainsPreferencesThatThis;
      return;
    }
    if (_preferenceRepairScanFailed) {
      preferenceError = currentL10n.thePreferenceRepairStateCantBe;
      return;
    }
    final conflict = _preferenceConflicts.entries
        .where((entry) => entry.value.repairRequired)
        .firstOrNull;
    if (conflict == null) {
      preferenceError = null;
      return;
    }
    final tuple = conflict.key.split('\u0000');
    final key = tuple.length > 1 ? tuple[1] : '';
    preferenceError = switch (key) {
      VaultPreferenceRecord.defaultSectionKey =>
        currentL10n.theDefaultWorkspacePreferenceInThis,
      VaultPreferenceRecord.terminalThemeKey =>
        currentL10n.theTerminalColorPreferenceInThis,
      VaultPreferenceRecord.terminalShortcutsKey =>
        currentL10n.theTerminalShortcutPreferenceInThis,
      _ => currentL10n.theTerminalFontSizePreferenceIn,
    };
  }

  Map<String, String> _preferenceCandidateState(
    Iterable<VaultPreferenceRecord> candidates,
  ) => {
    for (final candidate in candidates)
      candidate.id:
          '${candidate.value}\u0000${_revisionIds[candidate.id] ?? candidate.revisionId ?? ''}',
  };

  bool _samePreferenceCandidateState(
    Map<String, String> left,
    Map<String, String> right,
  ) {
    if (left.length != right.length) return false;
    for (final entry in left.entries) {
      if (right[entry.key] != entry.value) return false;
    }
    return true;
  }

  void _ensurePreferenceRepairContext({
    required SyncRepository repository,
    required String vaultId,
    required int selectionGeneration,
  }) {
    if (!identical(_repository, repository) ||
        _repository?.vaultId != vaultId ||
        activeVault?.id != vaultId ||
        _vaultSelectionGeneration != selectionGeneration) {
      throw StateError(currentL10n.theVaultWasSwitchedThePreference);
    }
  }

  Future<void> _verifiedPreferenceRepairSync({
    required SyncRepository repository,
    required String vaultId,
    required int selectionGeneration,
  }) async {
    if (syncing) {
      final active = _passes.activeCompletion;
      if (active == null) {
        throw StateError(currentL10n.aSyncIsStillRunningRetry);
      }
      await active.timeout(const Duration(seconds: 30));
    }
    if (syncing) {
      throw StateError(currentL10n.anotherSyncTaskIsStillRunning);
    }
    _ensurePreferenceRepairContext(
      repository: repository,
      vaultId: vaultId,
      selectionGeneration: selectionGeneration,
    );
    final before = repository.verifiedServerViewRevision;
    try {
      // Route repair syncs through the controller queue. An automatic pass
      // can start after the check above while the repository acquires its
      // key-operation lease; the queue coalesces that pass and waits for its
      // follow-up before returning a verified result.
      await synchronize(suppressSuccessNotice: true);
    } catch (_) {
      if (identical(_repository, repository) &&
          activeVault?.id == vaultId &&
          _vaultSelectionGeneration == selectionGeneration) {
        syncStatus = 'retry_wait';
        try {
          await reloadRecords();
          await refreshSyncStatus(keepStatus: true);
        } catch (_) {
          // Keep the conflict locked even if failure-state projection reloads
          // also fail. The encrypted outbox remains the recovery source.
        }
      }
      rethrow;
    }
    _ensurePreferenceRepairContext(
      repository: repository,
      vaultId: vaultId,
      selectionGeneration: selectionGeneration,
    );
    await reloadRecords();
    await refreshSyncStatus(keepStatus: true);
    _ensurePreferenceRepairContext(
      repository: repository,
      vaultId: vaultId,
      selectionGeneration: selectionGeneration,
    );
    notifyListeners();
    if (repository.verifiedServerViewRevision <= before ||
        syncStatus != 'idle' ||
        await repository.database.countPending(
              vaultId,
              instanceId: repository.instanceId,
              serverSpaceId: repository.serverSpaceId,
            ) !=
            0) {
      throw StateError(currentL10n.theVaultHasntFinishedFullySyncing);
    }
  }

  VaultPreferenceRecord? _workspacePreferenceRecord() {
    final matches = _currentPreferenceRecords(
      scope: VaultPreferenceRecord.workspaceScope,
      key: VaultPreferenceRecord.defaultSectionKey,
      platformFamily: VaultPreferenceRecord.allPlatforms,
    );
    return matches.length == 1 ? matches.single : null;
  }

  VaultPreferenceRecord? _terminalFontSizePreferenceRecord() {
    final matches = _currentPreferenceRecords(
      scope: VaultPreferenceRecord.workspaceScope,
      key: VaultPreferenceRecord.terminalFontSizeKey,
      platformFamily: VaultPreferenceRecord.allPlatforms,
    );
    return matches.length == 1 ? matches.single : null;
  }

  VaultPreferenceRecord? _terminalThemePreferenceRecord() {
    final matches = _currentPreferenceRecords(
      scope: VaultPreferenceRecord.workspaceScope,
      key: VaultPreferenceRecord.terminalThemeKey,
      platformFamily: VaultPreferenceRecord.allPlatforms,
    );
    return matches.length == 1 ? matches.single : null;
  }

  VaultPreferenceRecord? _terminalShortcutsPreferenceRecord() {
    final matches = _currentPreferenceRecords(
      scope: VaultPreferenceRecord.workspaceScope,
      key: VaultPreferenceRecord.terminalShortcutsKey,
      platformFamily: VaultPreferenceRecord.allPlatforms,
    );
    return matches.length == 1 ? matches.single : null;
  }

  /// Compares a presented host key against encrypted KnownHost records in the
  /// active Vault. Legacy secure-store pins are intentionally not consulted.
  Future<KnownHostTrustStatus> knownHostTrustStatus({
    required String host,
    required int port,
    required String algorithm,
    required String fingerprint,
  }) async => (await _knownHostTrustDecision(
    host: host,
    port: port,
    algorithm: algorithm,
    fingerprint: fingerprint,
  )).status;

  Future<_KnownHostTrustDecision> _knownHostTrustDecision({
    required String host,
    required int port,
    required String algorithm,
    required String fingerprint,
  }) async {
    final testing = knownHostTrustStatusForTesting;
    if (testing != null) {
      final status = await testing(
        host: host,
        port: port,
        algorithm: algorithm,
        fingerprint: fingerprint,
      );
      return _KnownHostTrustDecision(
        status: status,
        repository: _repository,
        generation: _knownHostDecisionGeneration,
      );
    }
    final deadline = Stopwatch()..start();
    final initialSession = _vaultPrincipal;
    final initialAccountId = initialSession?.accountId;
    final initialDeviceId = initialSession?.deviceId;
    final initialVaultId = activeVault?.id;

    // SSH trust belongs to the unlocked local Vault. Sync runs independently:
    // an offline, unavailable or older server must not gate a direct connection.
    while (deadline.elapsed < _knownHostDecisionBudget) {
      await _waitForKnownHostStateTransitions(deadline);
      _ensureKnownHostDecisionCurrent();
      _ensureKnownHostDecisionScopeCurrent(
        accountId: initialAccountId,
        deviceId: initialDeviceId,
        vaultId: initialVaultId,
      );
      final repository = _requireRepository();
      final generation = _knownHostDecisionGeneration;
      final cached = await repository
          .cachedKnownHostTrustSnapshot(
            host: host,
            port: port,
            algorithm: algorithm,
            fingerprint: fingerprint,
          )
          .timeout(_remainingKnownHostDecisionTime(deadline));
      if (_knownHostStateTransitionPending ||
          generation != _knownHostDecisionGeneration ||
          !identical(_repository, repository)) {
        continue;
      }
      _ensureKnownHostDecisionCurrent();
      _ensureKnownHostDecisionScopeCurrent(
        accountId: initialAccountId,
        deviceId: initialDeviceId,
        vaultId: initialVaultId,
      );
      return _KnownHostTrustDecision(
        status: cached.status,
        repository: repository,
        generation: generation,
      );
    }
    throw TimeoutException(currentL10n.theVaultIsRestoringOrChanging);
  }

  /// Saves an explicit approval locally; Vault sync uploads it independently.
  Future<KnownHostRecord> approveKnownHost({
    required String host,
    required int port,
    required String algorithm,
    required String fingerprint,
    KnownHostApprovalSource approvalSource =
        KnownHostApprovalSource.interactiveConfirmation,
  }) async {
    final initialSession = _vaultPrincipal;
    final initialAccountId = initialSession?.accountId;
    final initialDeviceId = initialSession?.deviceId;
    final initialVaultId = activeVault?.id;
    await _waitForKnownHostStateTransitions(Stopwatch()..start());
    _ensureKnownHostDecisionCurrent();
    _ensureKnownHostDecisionScopeCurrent(
      accountId: initialAccountId,
      deviceId: initialDeviceId,
      vaultId: initialVaultId,
    );
    _assertEditsAllowed(requireWritableVault: true);
    final repository = _requireRepository();
    final record = await repository.approveKnownHost(
      host: host,
      port: port,
      algorithm: algorithm,
      fingerprint: fingerprint,
      approvalSource: approvalSource,
      useCachedSignerDirectory: true,
    );
    _ensureKnownHostDecisionCurrent();
    _ensureKnownHostDecisionScopeCurrent(
      accountId: initialAccountId,
      deviceId: initialDeviceId,
      vaultId: initialVaultId,
    );
    if (!identical(_repository, repository)) {
      throw StateError(currentL10n.vaultChangedWhileSshHostKey2);
    }
    _upsertKnownHost(record);
    pendingKnownHostRecordIds.add(record.id);
    _setNotice(currentL10n.sshHostKeyTrustWasConfirmed);
    await refreshSyncStatus();
    _automaticSync.scheduleEdit();
    notifyListeners();
    return record;
  }

  /// Revokes one trust record with a signed encrypted revision. The historical
  /// record remains and a later approval receives a different record ID.
  Future<KnownHostRecord> revokeKnownHost(String recordId) async {
    _assertEditsAllowed(requireWritableVault: true);
    await _waitForKnownHostStateTransitions(Stopwatch()..start());
    _ensureKnownHostDecisionCurrent();
    final repository = _requireRepository();
    final record = await repository.revokeKnownHost(
      recordId: recordId,
      useCachedSignerDirectory: true,
    );
    _ensureKnownHostDecisionCurrent();
    if (!identical(_repository, repository)) {
      throw StateError(currentL10n.vaultChangedWhileSshHostKey4);
    }
    _upsertKnownHost(record);
    _setNotice(currentL10n.sshHostKeyTrustWasRevoked);
    await refreshSyncStatus();
    _automaticSync.scheduleEdit();
    notifyListeners();
    return record;
  }

  Duration _remainingKnownHostDecisionTime(Stopwatch deadline) {
    final remaining = _knownHostDecisionBudget - deadline.elapsed;
    if (remaining <= Duration.zero) {
      throw TimeoutException(currentL10n.theVaultIsRestoringOrChanging);
    }
    return remaining;
  }

  /// Waits for an already-running membership or snapshot refresh, then lets
  /// callers repeat their read against the state that refresh published.
  /// Failures propagate so an uncertain membership chain can never turn into
  /// an `unknown` host-key result.
  bool get _knownHostStateTransitionPending =>
      snapshotRecoveryActive ||
      _snapshotRecoveryFuture != null ||
      _membershipRefreshActive ||
      _membershipRefreshFuture != null ||
      // The periodic account refresh rebuilds the repository. A host key
      // decision that looked at that moment found none and failed the
      // connection with "The current Vault is locked".
      _repositoryBuildsActive > 0;

  Future<bool> _waitForKnownHostStateTransitions(Stopwatch deadline) async {
    var waited = false;
    while (deadline.elapsed < _knownHostDecisionBudget) {
      final recovery = _snapshotRecoveryFuture;
      final membershipRefresh = _membershipRefreshFuture;
      final pending = recovery ?? membershipRefresh;
      if (pending != null) {
        waited = true;

        await pending.timeout(_remainingKnownHostDecisionTime(deadline));
        continue;
      }
      if (snapshotRecoveryActive ||
          _membershipRefreshActive ||
          _repositoryBuildsActive > 0) {
        // An active flag can become visible just before its Future is
        // published, and a repository build has no Future of its own. Poll
        // briefly under the same decision deadline.
        waited = true;
        await Future<void>.delayed(const Duration(milliseconds: 5))
            .timeout(_remainingKnownHostDecisionTime(deadline));
        continue;
      }
      return waited;
    }
    throw TimeoutException(currentL10n.refreshingTheCurrentVaultStateTimed);
  }

  void _ensureKnownHostDecisionScopeCurrent({
    required String? accountId,
    required String? deviceId,
    required String? vaultId,
  }) {
    final currentSession = _vaultPrincipal;
    if (accountId == null ||
        deviceId == null ||
        vaultId == null ||
        currentSession?.accountId != accountId ||
        currentSession?.deviceId != deviceId ||
        activeVault?.id != vaultId) {
      throw StateError(currentL10n.theCurrentAccountOrVaultChanged);
    }
  }

  void _ensureKnownHostDecisionCurrent() {
    if (_vaultPrincipal != null &&
        stage == ClientStage.workspace &&
        _repository == null &&
        _repositoryBuildsActive > 0) {
      // Being rebuilt, not locked: say what is true, and what a retry fixes.
      throw StateError(currentL10n.theVaultIsRestoringOrChanging);
    }
    if (_vaultPrincipal == null ||
        stage != ClientStage.workspace ||
        _repository == null) {
      throw StateError(currentL10n.theCurrentVaultIsLockedSo);
    }
    if (snapshotRecoveryActive) {
      throw StateError(currentL10n.theVaultIsRestoringOrChanging);
    }
    if (_vaultMembershipChangeActive) {
      throw StateError(currentL10n.theVaultIsRestoringOrChanging);
    }
    if (_membershipRefreshActive) {
      throw StateError(currentL10n.theVaultIsRestoringOrChanging);
    }
  }

  void _upsertKnownHost(KnownHostRecord record) {
    final index = knownHosts.indexWhere((item) => item.id == record.id);
    if (index < 0) {
      knownHosts.add(record);
    } else {
      knownHosts[index] = record;
    }
    knownHosts.sort((a, b) {
      final endpoint = a.endpoint.compareTo(b.endpoint);
      return endpoint != 0 ? endpoint : a.id.compareTo(b.id);
    });
  }

  Future<void> saveHost(HostRecord host) =>
      _serializeGroupMutation(() => _saveHost(host));

  /// Replays only the fields changed from the caller's Host snapshot onto the
  /// latest authenticated local cache head. This also protects card actions
  /// such as Favorite from overwriting unrelated edits made in another tab.
  ///
  Future<void> saveHostFromEditor({
    required HostRecord original,
    required HostRecord edited,
  }) async {
    await _serializeGroupMutation(
      () => _saveHostFromEditor(original: original, edited: edited),
    );
    // Choosing Server in this device's editor acknowledges it (I35).
    if (HostConnectionSource.ofHost(edited) == HostConnectionSource.server &&
        HostConnectionSource.ofHost(original) != HostConnectionSource.server) {
      await acknowledgeServerSource(edited);
    }
  }

  static const _hostEditorRebaseAttempts = 4;

  /// With [restoreVersion], [edited] is an older version being restored:
  /// the fields the editor does not own (colour, port forwards) are taken
  /// from it as well, and nothing is written when the result equals the
  /// latest head ([_NothingToRestore]). With [restoreAttachments] its
  /// attachments and object references also replace the ones of the latest
  /// head; the caller must first have made sure the server can still serve
  /// every object they reference.
  Future<void> _saveHostFromEditor({
    required HostRecord original,
    required HostRecord edited,
    bool restoreVersion = false,
    bool restoreAttachments = false,
  }) async {
    _assertEditsAllowed(requireWritableVault: true);
    if (original.id != edited.id) {
      throw FormatException(currentL10n.hostIdentityChangedWhileTheEditor);
    }
    final targetVaultId = activeVault?.id;
    if (targetVaultId == null) throw StateError(currentL10n.chooseAVaultFirst);
    final repository = _requireRepository();

    for (var attempt = 0; attempt < _hostEditorRebaseAttempts; attempt++) {
      final latestRow = await repository.loadRecord(original.id);
      if (activeVault?.id != targetVaultId ||
          !identical(_repository, repository)) {
        throw StateError(currentL10n.theVaultWasSwitchedReopenThe);
      }
      if (repository.unavailableRecordIds.contains(original.id)) {
        throw FormatException(currentL10n.thisHostsLocalEncryptedRecordCouldnt);
      }
      if (latestRow == null) {
        throw FormatException(currentL10n.thisHostNoLongerExistsOr);
      }
      if (latestRow['type'] != 'host' ||
          (latestRow['_record_id'] ?? latestRow['id']) != original.id ||
          (latestRow['id'] is String && latestRow['id'] != original.id)) {
        throw FormatException(currentL10n.thisRecordsHostIdentityCantBe);
      }
      final latestRevisionId = latestRow['_revision_id'];
      if (latestRevisionId is! String || latestRevisionId.isEmpty) {
        throw FormatException(currentL10n.thisHostIsMissingAVerifiable);
      }
      final latest = HostRecord.fromJson({
        ...latestRow,
        'id': original.id,
        'revision_id': latestRevisionId,
      });
      var rebased = mergeHostEditorChanges(
        original: original,
        edited: edited,
        latest: latest,
        restoreVersion: restoreVersion,
      );
      if (restoreAttachments) {
        // The availability check covered the attachments the caller saw. A
        // sibling change to them is a same-field collision like any other.
        if (!HostAttachmentService.sameAttachments(
          latest.manifest,
          original.manifest,
        )) {
          throw FormatException(
            currentL10n.theHostsLabelFieldWasAlso(currentL10n.attachments),
          );
        }
        final manifest = HostAttachmentService.withAttachmentsOf(
          latest: rebased.manifest,
          version: edited.manifest,
        );
        rebased = rebased.copyWith(
          manifest: manifest,
          clearManifest: manifest == null,
        );
      }
      if (restoreVersion &&
          canonicalJson(rebased.toJson()) == canonicalJson(latest.toJson())) {
        throw const _NothingToRestore();
      }
      final jumpHostTopologyChanged = rebased.jumpHostId != latest.jumpHostId;
      final hostRelationshipChanged =
          jumpHostTopologyChanged ||
          rebased.groupId != latest.groupId ||
          !sameEndpointCredentials(rebased, latest);
      Map<String, String>? expectedVaultHeadRevisionIds;
      late final ({
        List<HostRecord> hosts,
        List<GroupRecord> groups,
        List<CredentialRecord> credentials,
      })
      catalog;
      if (hostRelationshipChanged) {
        // Relationship edits must validate against the current authenticated
        // catalog, not a possibly stale in-memory projection. Capture those
        // exact heads and compare the whole set inside the write transaction
        // so a concurrent target deletion cannot leave a dangling reference.
        final referenceSnapshot = await repository
            .loadRecordsWithHeadRevisionSnapshot();
        if (repository.unavailableRecordIds.isNotEmpty) {
          throw FormatException(currentL10n.someLocalRecordsCouldntBeVerified3);
        }
        catalog = hostReferenceCatalog(referenceSnapshot.records);
        expectedVaultHeadRevisionIds = referenceSnapshot.headRevisionIds;
        if (expectedVaultHeadRevisionIds[original.id] != latestRevisionId) {
          if (attempt + 1 == _hostEditorRebaseAttempts) {
            throw LocalRecordHeadChangedException(original.id);
          }
          continue;
        }
      } else {
        // Ordinary field edits cannot introduce a relationship edge. Keep
        // this common path bounded to the in-memory catalog and Host head CAS
        // instead of decrypting every Vault record.
        catalog = (
          hosts: [
            ...hosts.where((candidate) => candidate.id != latest.id),
            latest,
          ],
          groups: List<GroupRecord>.of(groups),
          credentials: List<CredentialRecord>.of(credentials),
        );
      }
      if (activeVault?.id != targetVaultId ||
          !identical(_repository, repository)) {
        throw StateError(currentL10n.theVaultWasSwitchedReopenThe);
      }
      final referenceIssue = hostGraph.validateHost(
        rebased,
        hosts: catalog.hosts,
        groups: catalog.groups,
        credentials: catalog.credentials,
      );
      if (referenceIssue != null) throw FormatException(referenceIssue);

      try {
        await beforeHostEditorSaveForTesting?.call();
        if (jumpHostTopologyChanged) {
          await beforeHostJumpGraphCommitForE2eTesting(
            recordId: rebased.id,
            jumpHostId: rebased.jumpHostId,
            attempt: attempt + 1,
          );
        }
        await _saveHost(
          rebased,
          baseRevisionIdOverride: latestRevisionId,
          expectedCachedHeadRevisionId: latestRevisionId,
          expectedVaultHeadRevisionIds: expectedVaultHeadRevisionIds,
          preserveOutboxChain: true,
          referenceValidator: (host) => hostGraph.validateHost(
            host,
            hosts: catalog.hosts,
            groups: catalog.groups,
            credentials: catalog.credentials,
          ),
        );
        return;
      } on LocalRecordHeadChangedException {
        // A sibling tab committed after the read. Reload and replay the user's
        // field-level intent, with same-field collisions checked each time.
        if (attempt + 1 == _hostEditorRebaseAttempts) rethrow;
      }
    }
    throw StateError(currentL10n.hostChangedRepeatedlyWhileSavingReopen);
  }

  @override
  HostWritebackScope? get hostWritebackScope {
    final vaultId = activeVault?.id;
    final accountId = session?.accountId;
    final deviceId = identity?.deviceId;
    if (_controllerDisposed ||
        workspaceLocked ||
        vaultId == null ||
        accountId == null ||
        deviceId == null) {
      return null;
    }
    return (
      vaultId: vaultId,
      token: (
        authScopeToken,
        vaultSelectionToken,
        accountId,
        deviceId,
        _lockedReceive.generation,
      ),
    );
  }

  /// Saves an edited Host only if its encrypted revision still matches the
  /// revision the caller reviewed. Bulk import and refresh previews use this
  /// to avoid applying stale decisions after another device or editor changed
  /// the Host.
  @override
  Future<void> saveHostAtRevision(
    HostRecord host, {
    required String expectedRevisionId,
    bool Function()? isCurrentContext,
  }) => _serializeGroupMutation(() {
    if (isCurrentContext != null && !isCurrentContext()) {
      throw StateError(currentL10n.theWorkspaceWasSwitchedTryAgain);
    }
    return _saveHost(
      host,
      expectedRevisionId: expectedRevisionId,
      isCurrentContext: isCurrentContext,
    );
  });

  /// Equal values mean the same signed-in context: no sign-in, sign-out,
  /// account change or server activation happened in between.
  Object get authScopeToken => (_authContextGeneration, _apiGeneration);

  /// Equal values mean no Vault selection was requested or applied in
  /// between (select-away-and-back included). Same-Vault membership refreshes
  /// keep it.
  Object get vaultSelectionToken =>
      (_vaultSelectionRequestGeneration, _vaultSelectionGeneration);

  /// Selects [vaultId] for an operation scoped to it. Returns the resulting
  /// [vaultSelectionToken] only if the Vault is selected by this request (or
  /// already was) and no newer selection request superseded it; else null.
  Future<Object?> selectVaultForOperation(String vaultId) async {
    final auth = authScopeToken;
    if (activeVault?.id == vaultId && _repository?.vaultId == vaultId) {
      return vaultSelectionToken;
    }
    final selecting = selectVault(vaultId);
    // selectVault claims its request generation synchronously.
    final request = _vaultSelectionRequestGeneration;
    await selecting;
    if (authScopeToken != auth ||
        request != _vaultSelectionRequestGeneration ||
        activeVault?.id != vaultId ||
        _repository?.vaultId != vaultId) {
      return null;
    }
    return vaultSelectionToken;
  }

  /// Completes once no Vault membership refresh is running (a realtime
  /// membership hint may start one at any time, during which local edits are
  /// refused). Refresh failures propagate. Callers must re-verify their own
  /// scope afterwards.
  Future<void> waitForMembershipRefresh() async {
    while (_membershipRefreshActive || _membershipRefreshFuture != null) {
      final refresh = _membershipRefreshFuture;
      if (refresh != null) {
        await refresh;
      } else {
        // The active flag is set immediately before its Future is published.
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    }
  }

  /// Opaque identity of the open Vault repository. Equal (identical) values
  /// mean the same account, Vault and repository lifetime; a Vault switch,
  /// lock, sign-out or repository rebuild produces a different value.
  Object? get recordWriteScope => _repository;

  void _requireRecordWriteScope(Object scope) {
    if (!identical(_repository, scope) ||
        activeVault?.canWrite != true ||
        activeVault?.status != 'active') {
      throw StateError(currentL10n.theWorkspaceWasSwitchedTryAgain);
    }
  }

  /// Creates a NEW Host only while [scope] is still the open repository. The
  /// scope is checked inside the mutation queue (after earlier queued writes
  /// finish) and again after the write; returns the created revision.
  Future<String> createHostInScope(HostRecord host, {required Object scope}) =>
      _serializeGroupMutation(() async {
        _requireRecordWriteScope(scope);
        if (_revisionIds.containsKey(host.id) ||
            hosts.any((candidate) => candidate.id == host.id)) {
          throw FormatException(currentL10n.thisHostChangedAfterThePreview);
        }
        await _saveHost(host, expectedWriteScope: scope);
        _requireRecordWriteScope(scope);
        final revision = _revisionIds[host.id];
        if (revision == null) {
          throw StateError(currentL10n.theWorkspaceWasSwitchedTryAgain);
        }
        return revision;
      });

  /// Creates a NEW Credential only while [scope] is still the open repository
  /// (checked inside the mutation queue and after the write).
  Future<String> createCredentialInScope(
    CredentialRecord credential, {
    required Object scope,
  }) => _serializeGroupMutation(() async {
    _requireRecordWriteScope(scope);
    if (_revisionIds.containsKey(credential.id) ||
        credentials.any((candidate) => candidate.id == credential.id)) {
      throw FormatException(currentL10n.thisHostChangedAfterThePreview);
    }
    await saveCredential(credential);
    _requireRecordWriteScope(scope);
    final revision = _revisionIds[credential.id];
    if (revision == null) {
      throw StateError(currentL10n.theWorkspaceWasSwitchedTryAgain);
    }
    return revision;
  });

  /// Whether [recordId] has an active authenticated head in [scope]; used to
  /// prove whether a failed create reached storage. Runs inside the queue.
  Future<bool> recordExistsInScope(String recordId, {required Object scope}) =>
      _serializeGroupMutation(() async {
        _requireRecordWriteScope(scope);
        final row = await _requireRepository().loadRecord(recordId);
        _requireRecordWriteScope(scope);
        return row != null;
      });

  /// Compensating delete for a Host, Group or Credential this client just
  /// created. It runs
  /// inside the mutation queue, only in [scope], and only while the record's
  /// authenticated head is still exactly [revisionId] and nothing references
  /// it. Otherwise it throws and leaves the record untouched.
  Future<void> deleteCreatedRecordAtRevision({
    required String recordId,
    required RecordKind kind,
    required String revisionId,
    required Object scope,
  }) => _serializeGroupMutation(() async {
    if (kind != RecordKind.host &&
        kind != RecordKind.group &&
        kind != RecordKind.credential) {
      throw ArgumentError.value(kind, 'kind');
    }
    _requireRecordWriteScope(scope);
    final repository = _requireRepository();
    final snapshot = await repository.loadRecordsWithHeadRevisionSnapshot();
    _requireRecordWriteScope(scope);
    if (repository.unavailableRecordIds.isNotEmpty) {
      throw FormatException(currentL10n.someLocalRecordsCouldntBeVerified);
    }
    if (snapshot.headRevisionIds[recordId] != revisionId ||
        _revisionIds[recordId] != revisionId) {
      throw LocalRecordHeadChangedException(recordId);
    }
    final catalog = credentialReferenceCatalog(
      snapshot.records,
    );
    final referenced = switch (kind) {
      RecordKind.host => catalog.hosts.any(
        (host) => host.id != recordId && host.jumpHostId == recordId,
      ),
      RecordKind.group =>
        catalog.hosts.any((host) => host.groupId == recordId) ||
            catalog.groups.any(
              (group) => group.id != recordId && group.parentId == recordId,
            ),
      _ =>
        catalog.hosts.any(
              (host) => host.endpoints.any(
                (endpoint) => endpoint.credentialId == recordId,
              ),
            ) ||
            catalog.groups.any(
              (group) => group.defaultCredentialId == recordId,
            ) ||
            catalog.snippets
                .expand((snippet) => snippet.parameters)
                .any((parameter) => parameter.credentialId == recordId),
    };
    if (referenced) throw LocalRecordHeadChangedException(recordId);
    await _deleteRecord(
      recordId,
      kind.name,
      cleanupAttachmentJobs: kind == RecordKind.host,
      baseRevisionIdOverride: revisionId,
      expectedCachedHeadRevisionId: revisionId,
      expectedVaultHeadRevisionIds: snapshot.headRevisionIds,
    );
  });

  /// Simulates a Vault/repository switch in controller tests.
  @visibleForTesting
  void replaceRecordScopeForTesting({
    required SyncRepository? repository,
    required VaultDescriptor? vault,
  }) {
    _repository = repository;
    activeVault = vault;
  }

  void _requirePortForwardScope(Object scope) {
    if (!identical(_repository, scope) || activeVault?.canWrite != true) {
      throw StateError(currentL10n.theVaultChangedReopenPortForwarding);
    }
  }

  /// Applies ONE forwarding rule change (see [applySshPortForwardRuleChange])
  /// to the Host as it is inside the mutation queue: the [scope] (a captured
  /// [recordWriteScope]) is checked there, after earlier queued writes, the
  /// rule is compared with [expected], and the write is a CAS on the Host
  /// revision read at that moment. Unrelated rules and Host fields stay as
  /// currently saved; a stale edit throws [SshPortForwardRuleConflict].
  Future<void> updateHostPortForwardRuleInScope({
    required String hostId,
    SshPortForwardProfile? expected,
    SshPortForwardProfile? replacement,
    required Object scope,
  }) async {
    await _serializeGroupMutation(() async {
      _requirePortForwardScope(scope);
      // Port forwards belong to the SSH endpoint, whatever the default is.
      final host = savedHostView(hostId, HostProtocol.ssh);
      if (host == null) {
        throw StateError(currentL10n.theHostNoLongerExistsResync);
      }
      final next = applySshPortForwardRuleChange(
        host.portForwardProfiles,
        expected: expected,
        replacement: replacement,
      );
      await _saveHost(
        host.copyWith(portForwardProfiles: next),
        expectedRevisionId: _revisionIds[host.id],
        expectedWriteScope: scope,
      );
    });
    // A scope switch can finish while the encrypted write is in flight.
    // Never project that old result into another workspace's live tabs.
    _requirePortForwardScope(scope);
    _refreshTabsForHost(hostId);
  }

  Future<void> saveHostPortForwardProfiles({
    required String hostId,
    required List<SshPortForwardProfile> profiles,
  }) async {
    final host = savedHostView(hostId, HostProtocol.ssh);
    if (host == null) throw StateError(currentL10n.theHostNoLongerExistsResync);
    await saveHost(host.copyWith(portForwardProfiles: profiles));
    _refreshTabsForHost(hostId);
  }

  /// The saved Host [hostId] as its view for [protocol] (same id; the
  /// protocol's port, username and login on top). Null when no such Host is
  /// saved in the open scope, or when it no longer offers [protocol].
  HostRecord? savedHostView(String hostId, HostProtocol protocol) => hosts
      .where((candidate) => candidate.id == hostId)
      .firstOrNull
      ?.tryForProtocol(protocol);

  /// The view of [host] a terminal pane opens: its default protocol when
  /// that is a terminal one, else SSH, else Telnet; a desktop-only Host is
  /// returned as given.
  static HostRecord terminalViewOf(HostRecord host) {
    if (host.protocol.isTerminal) return host;
    if (host.defaultProtocol.isTerminal) return host.canonical;
    return host.tryForProtocol(HostProtocol.ssh) ??
        host.tryForProtocol(HostProtocol.telnet) ??
        host;
  }

  /// [held] as it is saved now, for the protocol it was used with: the
  /// saved record re-projected with `tryForProtocol(held.protocol)`. Null
  /// when the Host is gone or no longer offers that protocol.
  @override
  HostRecord? savedHostFor(HostRecord held) =>
      savedHostView(held.id, held.protocol);

  void _refreshTabsForHost(String hostId) {
    final stored = hosts
        .where((candidate) => candidate.id == hostId)
        .firstOrNull;
    if (stored == null) throw StateError(currentL10n.theHostCouldntBeReadBack);
    for (final tab in terminalTabs) {
      final held = tab.host;
      if (held?.id != hostId) continue;
      // Each tab keeps the protocol it connected with.
      final view = stored.tryForProtocol(held!.protocol);
      if (view != null) tab.host = view;
    }
    notifyListeners();
  }

  Future<void> _saveHost(
    HostRecord host, {
    bool Function()? isCurrentContext,
    String? expectedRevisionId,
    Object? expectedWriteScope,
    String? baseRevisionIdOverride,
    String? expectedCachedHeadRevisionId,
    Map<String, String>? expectedVaultHeadRevisionIds,
    bool preserveOutboxChain = false,
    String? Function(HostRecord host)? referenceValidator,
  }) async {
    _assertEditsAllowed(requireWritableVault: true);
    void ensureWriteScope() {
      if (expectedWriteScope != null &&
          (!identical(_repository, expectedWriteScope) ||
              activeVault?.canWrite != true)) {
        throw StateError(currentL10n.theWorkspaceWasSwitchedTryAgain);
      }
    }
    ensureWriteScope();
    if (expectedRevisionId != null &&
        (_revisionIds[host.id] != expectedRevisionId ||
            !hosts.any((candidate) => candidate.id == host.id))) {
      throw FormatException(currentL10n.thisHostChangedAfterThePreview);
    }
    final issue = host.validate();
    if (issue != null) throw FormatException(issue);
    final repository = _requireRepository();
    var expectedHeadSnapshot = expectedVaultHeadRevisionIds;
    var validatedReference = referenceValidator;
    if (validatedReference == null) {
      final snapshot = await repository.loadRecordsWithHeadRevisionSnapshot();
      ensureWriteScope();
      if (repository.unavailableRecordIds.isNotEmpty) {
        throw FormatException(currentL10n.someLocalRecordsCouldntBeVerified3);
      }
      expectedHeadSnapshot ??= snapshot.headRevisionIds;
      final catalog = hostReferenceCatalog(snapshot.records);
      validatedReference ??= (candidate) => hostGraph.validateHost(
        candidate,
        hosts: catalog.hosts,
        groups: catalog.groups,
        credentials: catalog.credentials,
      );
    }
    // Loading the reference catalog can outlive a connection or workspace.
    if (isCurrentContext != null && !isCurrentContext()) {
      throw StateError(currentL10n.theWorkspaceWasSwitchedTryAgain);
    }
    final referenceIssue = validatedReference(host);
    if (referenceIssue != null) throw FormatException(referenceIssue);
    final targetVaultId = activeVault?.id;
    if (targetVaultId == null) throw StateError(currentL10n.chooseAVaultFirst);
    final envelope = await repository.saveRecord(
      recordId: host.id,
      plaintext: host.toJson(),
      baseRevisionId:
          baseRevisionIdOverride ?? expectedRevisionId ?? _revisionIds[host.id],
      expectedCachedHeadRevisionId:
          expectedCachedHeadRevisionId ?? expectedRevisionId,
      expectedVaultHeadRevisionIds: expectedHeadSnapshot,
      preserveOutboxChain: preserveOutboxChain,
      operation:
          (baseRevisionIdOverride ??
                  expectedRevisionId ??
                  _revisionIds[host.id]) !=
              null
          ? 'update'
          : 'create',
    );
    ensureWriteScope();
    if (activeVault?.id != targetVaultId) return;
    if (!identical(_repository, repository)) {
      await reloadRecords();
      return;
    }
    // Discard any record snapshot that started before this encrypted write;
    // its late result must not erase the newly saved Host from the UI.
    _recordsLoadGeneration++;
    _revisionIds[host.id] =
        (envelope['header'] as Map<String, dynamic>)['revision_id'] as String;
    final index = hosts.indexWhere((item) => item.id == host.id);
    // The list holds canonical records (default protocol active); a saved
    // protocol view folds back into its Host.
    final stored = host.canonical.copyWith(revisionId: _revisionIds[host.id]);
    if (index < 0) {
      hosts.add(stored);
    } else {
      hosts[index] = stored;
    }
    hosts.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    _rebuildJumpHostRouteIssues();
    _rebuildHostGroupReferenceIssues();
    // The fast edit path updates the projection without reloadRecords().
    // Refresh the directory even if no network sync can run before restart.
    unawaited(_cacheOfflineHosts());
    _automaticSync.scheduleEdit();
    notifyListeners();
    try {
      await refreshSyncStatus(keepStatus: syncing || snapshotRecoveryActive);
    } catch (_) {
      // The encrypted record and outbox entry are already durable. A derived
      // status refresh must not hide the saved Host or suppress its sync.
    }
  }

  String? validateHostReferences(HostRecord host) {
    return hostGraph.validateHost(
      host,
      hosts: hosts,
      groups: groups,
      credentials: credentials,
    );
  }

  void _rebuildJumpHostRouteIssues() {
    final hostsById = <String, HostRecord>{
      for (final host in hosts) host.id: host,
    };
    final nextIssues = <String, String>{};
    for (final source in hosts) {
      final issue = hostGraph.jumpHostIssue(source, hostsById);
      if (issue != null) nextIssues[source.id] = issue;
    }
    _jumpHostRouteIssues
      ..clear()
      ..addAll(nextIssues);
  }

  void _rebuildHostGroupReferenceIssues() {
    final activeGroupIds = groups.map((group) => group.id).toSet();
    final nextIssues = <String, String>{};
    for (final host in hosts) {
      final groupId = host.groupId;
      if (groupId != null &&
          !activeGroupIds.contains(groupId) &&
          !_unavailableGroupRecordIds.contains(groupId)) {
        nextIssues[host.id] =
            'Host references unavailable Group $groupId. Choose No group or a current Group to repair it.';
      }
    }
    _hostGroupReferenceIssues
      ..clear()
      ..addAll(nextIssues);
  }

  List<HostAttachmentSummary> hostAttachments(String hostId) {
    final host = hosts.where((item) => item.id == hostId).firstOrNull;
    if (host == null) throw StateError(currentL10n.thisHostCouldntBeFound);
    return _hostAttachmentService().list(host);
  }

  Future<void> addHostAttachmentFromSource({
    required String hostId,
    required String fileName,
    required String mediaType,
    required AttachmentUploadSource source,
  }) async {
    _assertEditsAllowed(requireWritableVault: true);
    final vaultId = activeVault?.id;
    final host = hosts.where((item) => item.id == hostId).firstOrNull;
    if (vaultId == null || host == null) {
      throw StateError(currentL10n.theCurrentHostOrVaultIs);
    }
    await _hostAttachmentService().addFromSource(
      vaultId: vaultId,
      host: host,
      fileName: fileName,
      mediaType: mediaType,
      source: source,
      commit: saveHost,
    );
    _automaticSync.scheduleEdit();
  }

  Future<List<HostAttachmentTransferSummary>> hostAttachmentTransfers(
    String hostId,
  ) async {
    final vaultId = activeVault?.id;
    final host = hosts.where((item) => item.id == hostId).firstOrNull;
    if (vaultId == null || host == null) return const [];
    return _hostAttachmentService().transfers(vaultId, host);
  }

  Future<void> resumeHostAttachmentUpload({
    required String hostId,
    required String blobId,
  }) async {
    _assertEditsAllowed(requireWritableVault: true);
    final vaultId = activeVault?.id;
    final host = hosts.where((item) => item.id == hostId).firstOrNull;
    if (vaultId == null || host == null) {
      throw StateError(currentL10n.theCurrentHostOrVaultIs);
    }
    await _hostAttachmentService().resumeUpload(
      vaultId: vaultId,
      host: host,
      blobId: blobId,
    );
    _automaticSync.scheduleEdit();
    await refreshSyncStatus();
    notifyListeners();
  }

  Future<void> discardHostAttachmentUpload({
    required String hostId,
    required String blobId,
  }) async {
    final vaultId = activeVault?.id;
    final host = hosts.where((item) => item.id == hostId).firstOrNull;
    if (vaultId == null || host == null) {
      throw StateError(currentL10n.theCurrentHostOrVaultIs);
    }
    await _hostAttachmentService().discardOrphanUpload(
      vaultId: vaultId,
      host: host,
      blobId: blobId,
    );
    notifyListeners();
  }

  Future<Uint8List> downloadHostAttachment({
    required String hostId,
    required String blobId,
  }) async {
    final vaultId = activeVault?.id;
    final host = hosts.where((item) => item.id == hostId).firstOrNull;
    if (vaultId == null || host == null) {
      throw StateError(currentL10n.theCurrentHostOrVaultIs);
    }
    return _hostAttachmentService().download(
      vaultId: vaultId,
      host: host,
      blobId: blobId,
    );
  }

  Future<void> downloadHostAttachmentToSink({
    required String hostId,
    required String blobId,
    required Future<void> Function(Uint8List plaintextChunk) onPlaintextChunk,
  }) async {
    final vaultId = activeVault?.id;
    final host = hosts.where((item) => item.id == hostId).firstOrNull;
    if (vaultId == null || host == null) {
      throw StateError(currentL10n.theCurrentHostOrVaultIs);
    }
    await _hostAttachmentService().downloadToSink(
      vaultId: vaultId,
      host: host,
      blobId: blobId,
      onPlaintextChunk: onPlaintextChunk,
    );
  }

  Future<void> removeHostAttachment({
    required String hostId,
    required String blobId,
  }) async {
    _assertEditsAllowed(requireWritableVault: true);
    final host = hosts.where((item) => item.id == hostId).firstOrNull;
    if (host == null) throw StateError(currentL10n.thisHostCouldntBeFound);
    await _hostAttachmentService().remove(
      vaultId: activeVault!.id,
      host: host,
      blobId: blobId,
      commit: saveHost,
    );
    _automaticSync.scheduleEdit();
  }

  Future<void> completeHostAttachmentDownload({
    required String hostId,
    required String blobId,
  }) async {
    final vaultId = activeVault?.id;
    if (vaultId == null) return;
    await _hostAttachmentService().completeDownload(
      vaultId: vaultId,
      recordId: hostId,
      blobId: blobId,
    );
  }

  Future<void> discardHostAttachmentDownload({
    required String hostId,
    required String blobId,
  }) async {
    final vaultId = activeVault?.id;
    if (vaultId == null) return;
    await _hostAttachmentService().completeDownload(
      vaultId: vaultId,
      recordId: hostId,
      blobId: blobId,
    );
    notifyListeners();
  }

  HostAttachmentService _hostAttachmentService() => HostAttachmentService(
    api: _requireApi(),
    crypto: HostAttachmentCrypto(randomBytes: crypto.randomBytes),
    database: database,
    instanceId: _requireRepository().instanceId,
    serverSpaceId: _requireRepository().serverSpaceId,
    ensureDeviceCapabilityReported: _publishClientDeviceCapabilities,
    verifyV2ReaderCapability: (device) {
      try {
        final report = device['capability_report'];
        final userId = device['user_id'];
        final deviceId = device['device_id'];
        final signingText = device['signing_public_key'];
        if (report is! Map ||
            userId is! String ||
            deviceId is! String ||
            signingText is! String) {
          return false;
        }
        final signingKey = decodeBase64Url(signingText);
        if (signingKey.length != 32 ||
            encodeBase64Url(signingKey) != signingText) {
          return false;
        }
        crypto.verifyDeviceCapabilityReport(
          report: Map<String, dynamic>.from(report),
          expectedAccountId: userId,
          expectedDeviceId: deviceId,
          signingPublicKey: signingKey,
        );
        return true;
      } on Object {
        return false;
      }
    },
  );

  /// Publishes a device-signed capability statement when the server supports
  /// negotiation. Only platforms with a bounded temporary-file writer report
  /// schema 2, attachment v2, and the 1 GiB ceiling.
  Future<void> _publishClientDeviceCapabilities() async {
    final currentIdentity = identity;
    final currentAccount = account;
    final currentInstance = instance;
    final client = api;
    if (currentIdentity == null ||
        currentAccount == null ||
        currentInstance == null ||
        client == null) {
      return;
    }
    Object? publicationError;
    final genericCacheKey =
        '${client.baseUrl}:${currentInstance.serverSpaceId}:${currentInstance.generation}:${currentIdentity.deviceId}';
    if (currentInstance.capabilities.contains('device_capability_reports') &&
        _publishedDeviceCapabilitiesFor != genericCacheKey) {
      final retryAfter = _deviceCapabilityRetryAfter;
      if (retryAfter == null || !DateTime.now().isBefore(retryAfter)) {
        final unsigned = <String, Object?>{
          'account_id': currentAccount.accountId,
          'device_id': currentIdentity.deviceId,
          'revision': _clientDeviceCapabilityRevision,
          'max_record_schema': _clientMaxRecordSchema,
          'host_attachment_manifest_versions':
              _clientAttachmentManifestVersions,
          'max_attachment_bytes': _clientMaxAttachmentBytes,
        };
        try {
          await client.updateDeviceCapabilities(
            _signDeviceCapabilityReport(unsigned, currentIdentity),
          );
          _publishedDeviceCapabilitiesFor = genericCacheKey;
          _deviceCapabilityRetryAfter = null;
        } on Object catch (error) {
          _deviceCapabilityRetryAfter = DateTime.now().add(
            const Duration(minutes: 2),
          );
          publicationError = error;
        }
      }
    }

    // Says this device verifies manager-signed membership. It is a statement
    // of its own because older servers and clients refuse any new field in the
    // report above. A failure is retried next time and blocks nothing.
    if (currentInstance.capabilities.contains('membership_roles_v2') &&
        _publishedMembershipRolesFor != genericCacheKey) {
      try {
        await client.put(
          '/api/v1/devices/membership-roles',
          _signDeviceCapabilityReport({
            'format': 'atermius-membership-roles-v2',
            'account_id': currentAccount.accountId,
            'device_id': currentIdentity.deviceId,
          }, currentIdentity),
        );
        _publishedMembershipRolesFor = genericCacheKey;
      } on Object {
        // Until the server has it, it cannot appoint a manager.
      }
    }

    if (currentInstance.capabilities.contains(
      'device_redaction_capability_reports',
    )) {
      try {
        await _publishClientRedactionCapability(
          client: client,
          currentInstance: currentInstance,
          currentAccountId: currentAccount.accountId,
          currentIdentity: currentIdentity,
        );
      } on Object catch (error) {
        publicationError ??= error;
      }
    }
    if (publicationError != null) throw publicationError;
  }

  Future<void> _publishClientRedactionCapability({
    required ApiClient client,
    required InstanceInfo currentInstance,
    required String currentAccountId,
    required DeviceIdentity currentIdentity,
    bool force = false,
  }) async {
    final scopeKey =
        '${client.baseUrl}:${currentInstance.instanceId}:${currentInstance.serverSpaceId}:${currentInstance.generation}:$currentAccountId:${currentIdentity.deviceId}';
    if (!force && _publishedRedactionCapabilitiesFor == scopeKey) return;
    final retryAfter = _redactionCapabilityRetryAfter;
    if (!force && retryAfter != null && DateTime.now().isBefore(retryAfter)) {
      return;
    }
    final active = _redactionCapabilityPublishInFlight;
    if (active != null) return active;

    late final Future<void> publishing;
    publishing = () async {
      final publisher = DeviceRedactionCapabilityPublisher(
        secureStore: secureStore,
        baseUrl: client.baseUrl,
        instanceId: currentInstance.instanceId,
        serverSpaceId: currentInstance.serverSpaceId,
        accountId: currentAccountId,
        deviceId: currentIdentity.deviceId,
        buildReport:
            ({required int revision, required int syncRedactionVersion}) {
              final unsigned = <String, Object?>{
                'format': 'atermius-sync-redaction-capability-v1',
                'account_id': currentAccountId,
                'device_id': currentIdentity.deviceId,
                'revision': revision,
                'sync_redaction_version': syncRedactionVersion,
              };
              return _signDeviceCapabilityReport(unsigned, currentIdentity);
            },
        sendReport: client.updateDeviceRedactionCapabilities,
      );
      try {
        await publisher.publish();
        _publishedRedactionCapabilitiesFor = scopeKey;
        _redactionCapabilityRetryAfter = null;
      } on Object {
        _redactionCapabilityRetryAfter = DateTime.now().add(
          const Duration(minutes: 2),
        );
        rethrow;
      }
    }();
    _redactionCapabilityPublishInFlight = publishing;
    try {
      await publishing;
    } finally {
      if (identical(_redactionCapabilityPublishInFlight, publishing)) {
        _redactionCapabilityPublishInFlight = null;
      }
    }
  }

  Map<String, Object?> _signDeviceCapabilityReport(
    Map<String, Object?> unsigned,
    DeviceIdentity signer,
  ) {
    final signature = sodium.crypto.sign.detached(
      message: Uint8List.fromList(utf8.encode(canonicalJson(unsigned))),
      secretKey: signer.signing.secretKey,
    );
    return {...unsigned, 'signature': encodeBase64Url(signature)};
  }

  Future<void> saveCredential(CredentialRecord credential) async {
    _assertEditsAllowed(requireWritableVault: true);
    if (credential.name.trim().isEmpty) {
      throw FormatException(currentL10n.theCredentialNameCantBeEmpty);
    }
    if (credential.username.trim().isEmpty) {
      throw FormatException(currentL10n.theCredentialUserNameCantBe);
    }
    if (credential.kind == AuthKind.password &&
        (credential.secret ?? '').isEmpty) {
      throw FormatException(currentL10n.thePasswordCantBeEmpty);
    }
    if (credential.kind == AuthKind.privateKey &&
        (credential.privateKey ?? '').isEmpty) {
      throw FormatException(currentL10n.thePrivateKeyCantBeEmpty);
    }
    final targetVaultId = activeVault?.id;
    if (targetVaultId == null) throw StateError(currentL10n.chooseAVaultFirst);
    final repository = _requireRepository();
    final envelope = await repository.saveRecord(
      recordId: credential.id,
      plaintext: credential.toJson(),
      baseRevisionId: _revisionIds[credential.id],
      operation: _revisionIds.containsKey(credential.id) ? 'update' : 'create',
    );
    if (activeVault?.id != targetVaultId) return;
    if (!identical(_repository, repository)) {
      await reloadRecords();
      return;
    }
    // A stale async Vault load must not clear this newly saved Credential.
    _recordsLoadGeneration++;
    _revisionIds[credential.id] =
        (envelope['header'] as Map<String, dynamic>)['revision_id'] as String;
    final index = credentials.indexWhere((item) => item.id == credential.id);
    if (index < 0) {
      credentials.add(credential);
    } else {
      credentials[index] = credential;
    }
    _setNotice(currentL10n.sshCredentialSavedEncryptedPlaintextIs);
    _automaticSync.scheduleEdit();
    try {
      await refreshSyncStatus();
    } catch (_) {
      // A status projection failure cannot roll back this encrypted write.
      _setNotice(currentL10n.theSshCredentialWasSavedEncrypted);
    }
    if (activeVault?.id == targetVaultId &&
        identical(_repository, repository)) {
      notifyListeners();
    }
  }

  Future<void> saveGroup(
    GroupRecord group, {
    bool Function()? isCurrentContext,
  }) => _serializeGroupMutation(
    () => _saveGroupLocked(group, isCurrentContext: isCurrentContext),
  );

  /// Creates a NEW Group only while [scope] is still the open repository
  /// (checked inside the mutation queue and after the write); returns the
  /// created revision, read inside the queue.
  Future<String> createGroupInScope(
    GroupRecord group, {
    required Object scope,
  }) => _serializeGroupMutation(() async {
    _requireRecordWriteScope(scope);
    if (_revisionIds.containsKey(group.id) ||
        groups.any((candidate) => candidate.id == group.id)) {
      throw FormatException(currentL10n.thisHostChangedAfterThePreview);
    }
    await _saveGroupLocked(
      group,
      isCurrentContext: () => identical(_repository, scope),
    );
    _requireRecordWriteScope(scope);
    final revision = _revisionIds[group.id];
    if (revision == null) {
      throw StateError(currentL10n.theWorkspaceWasSwitchedTryAgain);
    }
    return revision;
  });

  /// Body of [saveGroup]; callers must already hold the mutation queue.
  Future<void> _saveGroupLocked(
    GroupRecord group, {
    bool Function()? isCurrentContext,
  }) async {
    if (isCurrentContext != null && !isCurrentContext()) {
      throw StateError(currentL10n.theWorkspaceWasSwitchedTryAgain);
    }
    _assertEditsAllowed(requireWritableVault: true);
    if (activeVault?.canWrite != true || activeVault?.status != 'active') {
      throw StateError(currentL10n.theCurrentVaultIsReadOnly2);
    }
    final targetVaultId = activeVault?.id;
    if (targetVaultId == null) throw StateError(currentL10n.chooseAVaultFirst);
    final repository = _requireRepository();
    final referenceSnapshot = await repository
        .loadRecordsWithHeadRevisionSnapshot();
    if (activeVault?.id != targetVaultId ||
        !identical(_repository, repository)) {
      throw StateError(currentL10n.theVaultWasSwitchedReopenThe4);
    }
    if (repository.unavailableRecordIds.isNotEmpty) {
      throw FormatException(currentL10n.someLocalRecordsCouldntBeVerified);
    }
    final currentRevisionId = referenceSnapshot.headRevisionIds[group.id];
    if (currentRevisionId != _revisionIds[group.id]) {
      throw LocalRecordHeadChangedException(group.id);
    }
    final normalized = GroupRecord(
      id: group.id,
      name: group.name.trim(),
      color: group.color,
      parentId: group.parentId,
      defaultCredentialId: group.defaultCredentialId,
      manifest: group.manifest,
    );
    final catalog = credentialReferenceCatalog(
      referenceSnapshot.records,
    );
    final validationError = hostGraph.validateGroup(
      normalized,
      groups: catalog.groups,
      credentialIds: catalog.credentialsById.keys.toSet(),
    );
    if (validationError != null) throw FormatException(validationError);
    await beforeVaultReferenceWriteForTesting?.call(
      recordId: group.id,
      operation: currentRevisionId == null ? 'create' : 'update',
    );
    if (activeVault?.id != targetVaultId ||
        !identical(_repository, repository)) {
      throw StateError(currentL10n.theVaultWasSwitchedReopenThe4);
    }
    final envelope = await repository.saveRecord(
      recordId: group.id,
      plaintext: normalized.toJson(),
      baseRevisionId: currentRevisionId,
      expectedCachedHeadRevisionId: currentRevisionId,
      expectedVaultHeadRevisionIds: referenceSnapshot.headRevisionIds,
      operation: currentRevisionId == null ? 'create' : 'update',
    );
    // A Vault switch can race the local encrypted write. Keep its durable
    // outbox operation in the original repository, but never apply that
    // result to a different Vault's in-memory records.
    if (activeVault?.id != targetVaultId ||
        !identical(_repository, repository)) {
      return;
    }
    _revisionIds[group.id] =
        (envelope['header'] as Map<String, dynamic>)['revision_id'] as String;
    final index = groups.indexWhere((item) => item.id == group.id);
    if (index < 0) {
      groups.add(normalized);
    } else {
      groups[index] = normalized;
    }
    _rebuildHostGroupReferenceIssues();
    _setNotice(currentL10n.groupSavedEncryptedWaitingToSync);
    _automaticSync.scheduleEdit();
    try {
      await refreshSyncStatus();
    } catch (_) {
      // saveRecord has already committed the encrypted envelope and outbox
      // operation. A derived status refresh must not turn that durable write
      // into an apparent failure that invites a duplicate retry.
      _setNotice(currentL10n.theGroupWasSavedEncryptedAnd);
    }
    if (activeVault?.id != targetVaultId ||
        !identical(_repository, repository)) {
      return;
    }
    notifyListeners();
  }

  /// Validates a Server Vault Group against the decrypted records currently
  /// loaded for this Vault. The opaque server cannot enforce graph rules.
  String? validateGroup(GroupRecord group) => hostGraph.validateGroup(
    group,
    groups: groups,
    credentialIds: credentials.map((credential) => credential.id).toSet(),
  );

  /// Identifies parent links that became invalid after independently synced
  /// Group revisions were combined from multiple devices.
  List<GroupRecord> get groupsNeedingParentRepair => List.unmodifiable(
    groups.where((group) {
      final parentId = group.parentId;
      return parentId != null &&
          _groupParentValidationError(groupId: group.id, parentId: parentId) !=
              null;
    }),
  );

  /// Resolves an explicit Host override first, then the nearest Group default.
  /// Missing IDs and broken parent chains remain visible for repair; they do
  /// not silently fall through to a more distant credential.
  HostCredentialResolution resolveHostCredential({
    required String? groupId,
    required String? hostCredentialId,
    HostRecord? host,
  }) {
    if (host?.login != null) {
      if (_controllerDisposed ||
          workspaceLocked ||
          _vaultLoadsBlocked ||
          stage != ClientStage.workspace ||
          activeVault == null ||
          // A protocol view carries that protocol's own login.
          !hosts.any(
            (current) =>
                current.id == host!.id &&
                current.endpointFor(host.protocol)?.login == host.login,
          )) {
        throw StateError(currentL10n.unlockTheWorkspaceThatContainsThe);
      }
      final issue = host!.validate();
      if (issue != null) throw FormatException(issue);
      return HostCredentialResolution(
        source: HostCredentialSource.hostOverride,
        credentialId: host.id,
        credential: host.login!.forHost(host),
      );
    }
    return resolveCredentialReference(
      hostCredentialId: hostCredentialId,
      groupId: groupId,
      groups: groups,
      credentials: credentials,
    );
  }

  /// Whether [parentId] can be selected without creating an invalid chain.
  bool canUseGroupAsParent({
    required String groupId,
    required String parentId,
  }) =>
      _groupParentValidationError(groupId: groupId, parentId: parentId) == null;

  String? _groupParentValidationError({
    required String groupId,
    required String? parentId,
  }) => hostGraph.groupParentIssue(
    groupId: groupId,
    parentId: parentId,
    groups: groups,
  );

  Future<void> saveSnippet(SnippetRecord snippet) async {
    _assertEditsAllowed(requireWritableVault: true);
    if (snippet.title.trim().isEmpty) {
      throw FormatException(currentL10n.theSnippetTitleCantBeEmpty);
    }
    validateSnippetDefinition(snippet);
    if (snippet.executionMode == SnippetExecutionMode.script &&
        snippet.body.trim().isEmpty) {
      throw FormatException(currentL10n.theSnippetCommandCantBeEmpty);
    }
    final targetVaultId = activeVault?.id;
    if (targetVaultId == null) throw StateError(currentL10n.chooseAVaultFirst);
    final repository = _requireRepository();
    final referenceSnapshot = await repository
        .loadRecordsWithHeadRevisionSnapshot();
    if (activeVault?.id != targetVaultId ||
        !identical(_repository, repository)) {
      throw StateError(currentL10n.theVaultWasSwitchedReopenThe5);
    }
    if (repository.unavailableRecordIds.isNotEmpty) {
      throw FormatException(currentL10n.someLocalRecordsCouldntBeVerified2);
    }
    final currentRevisionId = referenceSnapshot.headRevisionIds[snippet.id];
    if (currentRevisionId != _revisionIds[snippet.id]) {
      throw LocalRecordHeadChangedException(snippet.id);
    }
    final catalog = credentialReferenceCatalog(
      referenceSnapshot.records,
    );
    for (final parameter in snippet.parameters) {
      if (parameter.type != SnippetParameterType.credentialSecret) continue;
      final credentialId = parameter.credentialId;
      final credential = credentialId == null
          ? null
          : catalog.credentialsById[credentialId];
      if (credential == null ||
          credential.kind != AuthKind.password ||
          (credential.secret ?? '').isEmpty) {
        throw FormatException(
          currentL10n.thePasswordCredentialReferencedBySnippet(parameter.name),
        );
      }
    }
    await beforeVaultReferenceWriteForTesting?.call(
      recordId: snippet.id,
      operation: currentRevisionId == null ? 'create' : 'update',
    );
    if (activeVault?.id != targetVaultId ||
        !identical(_repository, repository)) {
      throw StateError(currentL10n.theVaultWasSwitchedReopenThe5);
    }
    final envelope = await repository.saveRecord(
      recordId: snippet.id,
      plaintext: snippet.toJson(),
      baseRevisionId: currentRevisionId,
      expectedCachedHeadRevisionId: currentRevisionId,
      expectedVaultHeadRevisionIds: referenceSnapshot.headRevisionIds,
      operation: currentRevisionId == null ? 'create' : 'update',
    );
    if (activeVault?.id != targetVaultId ||
        !identical(_repository, repository)) {
      return;
    }
    _revisionIds[snippet.id] =
        (envelope['header'] as Map<String, dynamic>)['revision_id'] as String;
    final index = snippets.indexWhere((item) => item.id == snippet.id);
    if (index < 0) {
      snippets.add(snippet);
    } else {
      snippets[index] = snippet;
    }
    await refreshSyncStatus();
    _automaticSync.scheduleEdit();
    notifyListeners();
  }

  /// Saves the currently open terminal tab order as an encrypted named
  /// Workspace. Only stable Host IDs and the active pane are serialized.
  Future<void> saveCurrentWorkspace(String name) async {
    final tabs = terminalTabs;
    if (tabs.isEmpty) throw StateError(currentL10n.openAtLeastOneTerminalTab);
    final hostIds = <String>[];
    for (final tab in tabs) {
      final id = tab.host?.id;
      if (id == null || !hosts.any((host) => host.id == id)) {
        throw StateError(currentL10n.aHostReferencedByTheTerminal);
      }
      hostIds.add(id);
    }
    final activeIndex = tabs.indexWhere((tab) => tab.id == activeTerminalTabId);
    final record = WorkspaceRecord.fromHostIds(
      name: name,
      hostIds: hostIds,
      activeIndex: activeIndex < 0 ? 0 : activeIndex,
    );
    await _saveWorkspaceRecord(record);
  }

  /// Saves a disconnected two-pane split as a new encrypted Workspace.
  ///
  /// [hostIds] are ordered from the first pane to the second. The split
  /// direction and bounded divider ratio are layout intent only; this does
  /// not start SSH or Relay work.
  Future<void> saveSplitWorkspace({
    required String name,
    required List<String> hostIds,
    required WorkspaceSplitAxis axis,
    int splitRatioBasisPoints = 5000,
    int activeIndex = 0,
  }) async {
    if (hostIds.length != 2) {
      throw FormatException(currentL10n.splitWorkspacesRequireExactlyTwoHosts);
    }
    final record = WorkspaceRecord.fromSplitHostIds(
      name: name,
      hostIds: hostIds,
      axis: axis,
      splitRatioBasisPoints: splitRatioBasisPoints,
      activeIndex: activeIndex,
    );
    await _saveWorkspaceRecord(record);
  }

  /// Saves a disconnected nested split layout to the active encrypted Vault.
  ///
  /// This records Host references and geometry only. It does not create SSH
  /// sessions or contact the Relay; each terminal pane remains explicit.
  Future<void> saveWorkspaceLayout({
    required String name,
    required WorkspaceLayoutNode layoutTree,
    required String activePaneId,
  }) async {
    final record = WorkspaceRecord.fromSplitTree(
      name: name,
      layoutTree: layoutTree,
      activePaneId: activePaneId,
    );
    for (final hostId in record.hostRefs) {
      if (!hosts.any((host) => host.id == hostId)) {
        throw StateError(currentL10n.nestedWorkspacesCanOnlyReferenceExisting);
      }
    }
    await _saveWorkspaceRecord(record);
  }

  Future<void> renameWorkspace(String workspaceId, String name) async {
    final record = _requireWorkspace(workspaceId);
    await _saveWorkspaceRecord(record.copyWith(name: name));
  }

  Future<void> duplicateWorkspace(String workspaceId, String name) async {
    final source = _requireWorkspace(workspaceId);
    final copy = source.duplicateWithNewIdentity(name: name);
    await _saveWorkspaceRecord(
      copy,
      inheritedHostRefs: source.hostRefs.toSet(),
    );
  }

  Future<void> replaceWorkspaceHost(
    String workspaceId,
    String paneId,
    String replacementHostId,
  ) async {
    final record = _requireWorkspace(workspaceId);
    if (!hosts.any((host) => host.id == replacementHostId)) {
      throw StateError(currentL10n.onlyExistingHostsInTheCurrent);
    }
    final index = record.panes.indexWhere((pane) => pane.paneId == paneId);
    if (index < 0) throw StateError(currentL10n.theWorkspacePaneNoLongerExists);
    final hostIds = record.hostIds.toList();
    hostIds[index] = replacementHostId;
    await _saveWorkspaceRecord(
      record.copyWith(hostIds: hostIds, activeIndex: record.activeIndex),
    );
  }

  Future<void> removeWorkspacePane(String workspaceId, String paneId) async {
    final record = _requireWorkspace(workspaceId);
    try {
      await _saveWorkspaceRecord(record.withoutPane(paneId));
    } on FormatException catch (error) {
      throw StateError(error.message);
    }
  }

  /// Stages a saved layout in the Terminal page. It never starts SSH or Relay
  /// work; each pane is connected only by [connectWorkspacePane].
  void stageWorkspace(String workspaceId) {
    _requireWorkspace(workspaceId);
    _stagedWorkspaceSelectionGeneration++;
    activeSavedWorkspaceId = workspaceId;
    showWorkspacePage(WorkspacePage.terminal);
  }

  void clearStagedWorkspace() {
    _stagedWorkspaceSelectionGeneration++;
    activeSavedWorkspaceId = null;
    notifyListeners();
  }

  Future<void> connectWorkspacePane(String workspaceId, String paneId) {
    final expectedVaultId = activeVault?.id;
    if (expectedVaultId == null) {
      return Future<void>.error(StateError(currentL10n.chooseAVaultFirst));
    }
    final key = (
      vaultId: expectedVaultId,
      workspaceId: workspaceId,
      paneId: paneId,
    );
    final existingFlight = _workspacePaneConnectFlights[key];
    if (existingFlight != null) return existingFlight;

    final completer = Completer<void>();
    final flight = completer.future;
    _workspacePaneConnectFlights[key] = flight;
    unawaited(
      _runWorkspacePaneConnect(
        key: key,
        flight: flight,
        completer: completer,
        expectedVaultId: expectedVaultId,
        workspaceId: workspaceId,
        paneId: paneId,
      ),
    );
    return flight;
  }

  Future<void> _runWorkspacePaneConnect({
    required ({String vaultId, String workspaceId, String paneId}) key,
    required Future<void> flight,
    required Completer<void> completer,
    required String expectedVaultId,
    required String workspaceId,
    required String paneId,
  }) async {
    try {
      await _connectWorkspacePane(
        expectedVaultId: expectedVaultId,
        workspaceId: workspaceId,
        paneId: paneId,
      );
      completer.complete();
    } catch (error, stackTrace) {
      completer.completeError(error, stackTrace);
    } finally {
      if (identical(_workspacePaneConnectFlights[key], flight)) {
        _workspacePaneConnectFlights.remove(key);
      }
    }
  }

  Future<void> _connectWorkspacePane({
    required String expectedVaultId,
    required String workspaceId,
    required String paneId,
  }) async {
    final record = _requireWorkspace(workspaceId);
    final pane = record.panes
        .where((item) => item.paneId == paneId)
        .firstOrNull;
    if (pane == null) {
      throw StateError(currentL10n.theWorkspacePaneNoLongerExists);
    }
    // Resolve strictly by stable ID in the currently active Vault. Missing
    // hosts never fall back to their label, endpoint, or another Vault.
    final saved = hosts.where((item) => item.id == pane.hostId).firstOrNull;
    if (saved == null) {
      throw StateError(currentL10n.thisWorkspaceHostNoLongerExists);
    }
    // Workspace panes are terminals: a multi-protocol Host opens its
    // terminal protocol (SSH first) even when its default is a desktop.
    final host = terminalViewOf(saved);
    activeSavedWorkspaceId = workspaceId;
    page = WorkspacePage.terminal;
    final existingTab = workspacePaneTerminalTab(workspaceId, paneId);
    if (existingTab != null &&
        (existingTab.connection != null ||
            existingTab.telnet != null ||
            existingTab.state == 'connecting')) {
      activateTerminalTab(existingTab.id);
      return;
    }
    _workspacePaneTerminalTabIds.putIfAbsent(workspaceId, () => {})
      ..remove(paneId);
    // By Connection Source like every connect, but always a client-side
    // connection: Workspace panes use its SSH transport (tmux).
    await _openHostBySource(
      host,
      expectedVaultId: expectedVaultId,
      allowServerSync: false,
      onTabOpened: (tabId) {
        _workspacePaneTerminalTabIds.putIfAbsent(
          workspaceId,
          () => {},
        )[paneId] = tabId;
      },
    );
  }

  /// Starts a user-requested tmux session on one already-connected Workspace
  /// pane, then saves only its fixed-format name in the encrypted Workspace.
  /// Workspace loading and ordinary Connect never call this method.
  Future<void> startWorkspacePaneTmux(String workspaceId, String paneId) =>
      _runWorkspacePaneTmux(
        workspaceId: workspaceId,
        paneId: paneId,
        resume: false,
      );

  /// Resumes the exact encrypted tmux reference for one pane. This never
  /// creates a missing session and reuses the pane's current SSH transport.
  Future<void> resumeWorkspacePaneTmux(String workspaceId, String paneId) =>
      _runWorkspacePaneTmux(
        workspaceId: workspaceId,
        paneId: paneId,
        resume: true,
      );

  /// Removes the local encrypted reference without killing or otherwise
  /// changing the remote tmux session.
  Future<void> clearWorkspacePaneTmuxReference(
    String workspaceId,
    String paneId,
  ) async {
    final workspace = _requireWorkspace(workspaceId);
    if (workspacePaneSessionDescriptor(workspaceId, paneId) == null) return;
    try {
      await _saveWorkspaceRecord(workspace.withoutSessionDescriptor(paneId));
    } on Object {
      throw StateError(currentL10n.couldntSaveChangesToTheTmux);
    }
  }

  Future<void> _runWorkspacePaneTmux({
    required String workspaceId,
    required String paneId,
    required bool resume,
  }) async {
    final context = await _resolveWorkspaceTmuxContext(workspaceId, paneId);
    final descriptor = workspacePaneSessionDescriptor(workspaceId, paneId);
    if (resume && descriptor == null) {
      throw StateError(currentL10n.thisWorkspacePaneHasNoSaved);
    }
    if (!resume && descriptor != null) {
      throw StateError(currentL10n.thisWorkspacePaneAlreadyHasA);
    }
    if (_tmuxAttachHandles.containsKey(context.tab.id)) {
      throw StateError(currentL10n.thisWorkspacePaneIsAlreadyAttached);
    }
    final busyKey = _workspaceTmuxKey(context.vaultId, workspaceId, paneId);
    if (_workspaceTmuxBusyKeys.contains(busyKey) ||
        _tmuxOperationCancellations.containsKey(context.tab.id)) {
      throw StateError(currentL10n.thisWorkspacePaneIsRunningA);
    }
    _workspaceTmuxBusyKeys.add(busyKey);
    final cancellation = SshExecCancellation();
    _tmuxOperationCancellations[context.tab.id] = cancellation;
    notifyListeners();

    var createdByThisOperation = false;
    var createOutcomeUnknown = false;
    var descriptorCommittedToOutbox = false;
    WorkspaceSessionDescriptor? startedDescriptor;
    try {
      final service = tmuxServiceForTesting ?? _defaultTmuxService;
      final probe = await service.probe(
        context.connection,
        cancellation: cancellation,
      );
      await _verifyWorkspaceTmuxContext(
        workspaceId: workspaceId,
        paneId: paneId,
        context: context,
        expectedDescriptor: descriptor,
      );
      if (probe != TmuxProbeStatus.available) {
        throw StateError(currentL10n.tmuxIsntAvailableOnTheCurrent);
      }

      final sessionName = resume
          ? descriptor!.tmuxSessionName
          : WorkspaceSessionDescriptor.createForPane(
              paneId: paneId,
              hostId: context.pane.hostId,
            ).tmuxSessionName;
      final sessionStatus = await service.hasSession(
        context.connection,
        sessionName,
        cancellation: cancellation,
      );
      await _verifyWorkspaceTmuxContext(
        workspaceId: workspaceId,
        paneId: paneId,
        context: context,
        expectedDescriptor: descriptor,
      );
      if (sessionStatus == TmuxSessionStatus.unavailable) {
        throw StateError(currentL10n.tmuxIsntAvailableOnTheCurrent);
      }

      if (resume) {
        if (sessionStatus != TmuxSessionStatus.exists) {
          throw StateError(currentL10n.theSavedTmuxSessionNoLonger);
        }
      } else {
        // A generated name must be unused. An existing name is never attached
        // or overwritten as part of Start.
        if (sessionStatus != TmuxSessionStatus.absent) {
          throw StateError(currentL10n.couldntCreateANewTmuxSession);
        }
        startedDescriptor = WorkspaceSessionDescriptor(
          paneId: paneId,
          hostId: context.pane.hostId,
          tmuxSessionName: sessionName,
        );
        try {
          await service.createSession(
            context.connection,
            sessionName,
            cancellation: cancellation,
          );
          createdByThisOperation = true;
        } on TmuxServiceException catch (error) {
          createOutcomeUnknown = switch (error.reason) {
            TmuxServiceFailureReason.timeout ||
            TmuxServiceFailureReason.cancelled ||
            TmuxServiceFailureReason.transportFailure => true,
            TmuxServiceFailureReason.invalidSessionName ||
            TmuxServiceFailureReason.invalidTerminalSize ||
            TmuxServiceFailureReason.commandFailure => false,
          };
          rethrow;
        } on Object {
          // Injectable adapters and unexpected transport wrappers can fail
          // after the remote server has accepted the create command.
          createOutcomeUnknown = true;
          rethrow;
        }
        await _verifyWorkspaceTmuxContext(
          workspaceId: workspaceId,
          paneId: paneId,
          context: context,
          expectedDescriptor: descriptor,
        );
        final createdStatus = await service.hasSession(
          context.connection,
          sessionName,
          cancellation: cancellation,
        );
        if (createdStatus != TmuxSessionStatus.exists) {
          throw StateError(currentL10n.couldntConfirmTheTmuxSessionStarted);
        }

        final updated = context.workspace.withSessionDescriptor(
          startedDescriptor,
        );
        await _saveWorkspaceRecord(
          updated,
          onLocalCommit: () => descriptorCommittedToOutbox = true,
        );
        await _verifyWorkspaceTmuxContext(
          workspaceId: workspaceId,
          paneId: paneId,
          context: context,
          expectedDescriptor: startedDescriptor,
        );
      }

      final handle = await service.openAttach(
        context.connection,
        sessionName,
        columns: context.tab.terminal.viewWidth,
        rows: context.tab.terminal.viewHeight,
        cancellation: cancellation,
      );
      if (cancellation.isCancelled) {
        handle.close();
        throw StateError(currentL10n.theSshConnectionClosedReconnectThe);
      }
      await _verifyWorkspaceTmuxContext(
        workspaceId: workspaceId,
        paneId: paneId,
        context: context,
        expectedDescriptor: resume ? descriptor : startedDescriptor,
      );
      await _installTmuxAttach(context.tab, context.connection, handle);
      _setNotice(
        resume
            ? currentL10n.attachedToTheSavedTmuxSession
            : currentL10n.theTmuxSessionStartedAndWas,
      );
    } on Object catch (error) {
      // If the create acknowledgement was lost, reconcile the exact random
      // name before leaving an orphaned remote session. A committed reference
      // must never be left pointing at a session we killed as compensation.
      if ((createdByThisOperation || createOutcomeUnknown) &&
          !descriptorCommittedToOutbox &&
          startedDescriptor != null) {
        try {
          final cleanupService = tmuxServiceForTesting ?? _defaultTmuxService;
          final cleanupStatus = await cleanupService.hasSession(
            context.connection,
            startedDescriptor.tmuxSessionName,
          );
          if (cleanupStatus == TmuxSessionStatus.exists) {
            await cleanupService.killSession(
              context.connection,
              startedDescriptor.tmuxSessionName,
            );
          }
        } on Object {
          // The fixed, random session name is safe to leave for manual cleanup
          // if the transport or server no longer accepts the compensating kill.
        }
      }
      final message = _workspaceTmuxErrorMessage(error);
      _setError(message);
      throw StateError(message);
    } finally {
      if (identical(
        _tmuxOperationCancellations[context.tab.id],
        cancellation,
      )) {
        _tmuxOperationCancellations.remove(context.tab.id);
      }
      _workspaceTmuxBusyKeys.remove(busyKey);
      notifyListeners();
    }
  }

  Future<
    ({
      String vaultId,
      WorkspaceRecord workspace,
      WorkspacePane pane,
      TerminalTabSession tab,
      SshConnection connection,
    })
  >
  _resolveWorkspaceTmuxContext(String workspaceId, String paneId) async {
    final vaultId = activeVault?.id;
    if (vaultId == null) throw StateError(currentL10n.chooseAVaultFirst);
    final workspace = _requireWorkspace(workspaceId);
    final pane = workspace.panes
        .where((item) => item.paneId == paneId)
        .firstOrNull;
    if (pane == null) {
      throw StateError(currentL10n.theWorkspacePaneNoLongerExists);
    }
    final host = savedHostView(pane.hostId, HostProtocol.ssh);
    if (host == null) {
      throw StateError(currentL10n.thisWorkspaceHostNoLongerExists);
    }
    final tab = workspacePaneTerminalTab(workspaceId, paneId);
    final connection = tab?.connection;
    if (tab == null ||
        connection == null ||
        tab.state != 'connected' ||
        tab.host?.id != pane.hostId ||
        canonicalJson(host.toJson()) != canonicalJson(tab.host?.toJson())) {
      throw StateError(currentL10n.connectTheHostForThisWorkspace);
    }
    await _validateTerminalTabSshBinding(tab, host);
    if (activeVault?.id != vaultId ||
        !_isTerminalTabOpen(tab) ||
        !identical(tab.connection, connection) ||
        !identical(workspacePaneTerminalTab(workspaceId, paneId), tab)) {
      throw StateError(currentL10n.theVaultOrSshConnectionChanged);
    }
    return (
      vaultId: vaultId,
      workspace: workspace,
      pane: pane,
      tab: tab,
      connection: connection,
    );
  }

  Future<void> _validateTerminalTabSshBinding(
    TerminalTabSession tab,
    HostRecord targetHost,
  ) async {
    final expectedHostIds = <String>{targetHost.id};
    late final List<_ResolvedJumpHop> route;
    try {
      route = _resolveJumpHostConnection(
        targetHost,
        temporaryJumpHostId: tab.temporaryJumpHostId,
      );
    } on Object {
      throw StateError(currentL10n.theSshHostOrJumpHost);
    }
    expectedHostIds.addAll(route.map((hop) => hop.host.id));
    if (expectedHostIds.length != tab.connectionCredentialFingerprints.length ||
        !expectedHostIds.containsAll(
          tab.connectionCredentialFingerprints.keys,
        ) ||
        !tab.connectionCredentialFingerprints.keys.toSet().containsAll(
          expectedHostIds,
        )) {
      throw StateError(currentL10n.theSshHostOrJumpHost);
    }

    for (final hostId in expectedHostIds) {
      // The target and every hop are SSH connections: their SSH views.
      final currentHost = savedHostView(hostId, HostProtocol.ssh);
      final snapshot = tab.connectionHostSnapshots[hostId];
      if (currentHost == null ||
          snapshot == null ||
          canonicalJson(currentHost.toJson()) != snapshot) {
        throw StateError(currentL10n.theSshHostOrJumpHost);
      }
      final credential = resolveHostCredential(
        host: currentHost,
        groupId: currentHost.groupId,
        hostCredentialId: currentHost.credentialId,
      ).credential;
      if (credential == null) {
        throw StateError(currentL10n.theSshCredentialChangedReconnectThe);
      }
      final credentialSnapshot = canonicalJson(credential.toJson());
      final fingerprint = await _fingerprintConnectionCredential(credential);
      final latestHost = savedHostView(hostId, HostProtocol.ssh);
      final latestCredential = latestHost == null
          ? null
          : resolveHostCredential(
              host: latestHost,
              groupId: latestHost.groupId,
              hostCredentialId: latestHost.credentialId,
            ).credential;
      if (latestHost == null ||
          canonicalJson(latestHost.toJson()) != snapshot ||
          latestCredential == null ||
          canonicalJson(latestCredential.toJson()) != credentialSnapshot ||
          tab.connectionCredentialFingerprints[hostId] != fingerprint) {
        throw StateError(currentL10n.theSshCredentialOrHostSettings);
      }
    }
  }

  Future<void> _verifyWorkspaceTmuxContext({
    required String workspaceId,
    required String paneId,
    required ({
      String vaultId,
      WorkspaceRecord workspace,
      WorkspacePane pane,
      TerminalTabSession tab,
      SshConnection connection,
    })
    context,
    required WorkspaceSessionDescriptor? expectedDescriptor,
  }) async {
    if (activeVault?.id != context.vaultId ||
        !_isTerminalTabOpen(context.tab) ||
        !identical(context.tab.connection, context.connection)) {
      throw StateError(currentL10n.theVaultOrSshConnectionChanged);
    }
    final workspace = savedWorkspaces
        .where((item) => item.id == workspaceId)
        .firstOrNull;
    final pane = workspace?.panes
        .where((item) => item.paneId == paneId)
        .firstOrNull;
    if (pane == null ||
        pane.hostId != context.pane.hostId ||
        !identical(
          workspacePaneTerminalTab(workspaceId, paneId),
          context.tab,
        )) {
      throw StateError(currentL10n.theWorkspacePaneOrHostReference);
    }
    final host = savedHostView(pane.hostId, HostProtocol.ssh);
    if (host == null ||
        canonicalJson(host.toJson()) !=
            canonicalJson(context.tab.host?.toJson())) {
      throw StateError(currentL10n.theSshHostSettingsChangedReconnect);
    }
    await _validateTerminalTabSshBinding(context.tab, host);
    if (activeVault?.id != context.vaultId ||
        !_isTerminalTabOpen(context.tab) ||
        !identical(context.tab.connection, context.connection)) {
      throw StateError(currentL10n.theVaultOrSshConnectionChanged);
    }
    final currentDescriptor = workspacePaneSessionDescriptor(
      workspaceId,
      paneId,
    );
    if (expectedDescriptor == null
        ? currentDescriptor != null
        : currentDescriptor?.tmuxSessionName !=
                  expectedDescriptor.tmuxSessionName ||
              currentDescriptor?.hostId != expectedDescriptor.hostId) {
      throw StateError(currentL10n.theWorkspaceTmuxReferenceChangedReload);
    }
  }

  Future<void> _installTmuxAttach(
    TerminalTabSession tab,
    SshConnection connection,
    TmuxAttachHandle handle,
  ) async {
    tab.resetOutputCoalescer(flushPending: true);
    final previousSubscription = tab.outputSubscription;
    await previousSubscription?.cancel();
    if (!_isTerminalTabOpen(tab) || !identical(tab.connection, connection)) {
      handle.close();
      throw StateError(currentL10n.theSshConnectionClosedReconnectThe);
    }
    _tmuxAttachHandles[tab.id] = handle;
    tab.resetOutputCoalescer(flushPending: false);
    final coalescer = TerminalOutputCoalescer(
      onFlush: (batch) {
        if (!_isTerminalTabOpen(tab) ||
            !identical(tab.connection, connection) ||
            !identical(_tmuxAttachHandles[tab.id], handle)) {
          return;
        }
        tab.terminal.write(batch);
        tab.publishOutputToFanout(batch);
      },
    );
    tab.outputCoalescer = coalescer;
    tab.outputSubscription = utf8.decoder
        .bind(handle.stdout)
        .listen(
          (text) {
            if (!_isTerminalTabOpen(tab) ||
                !identical(tab.connection, connection) ||
                !identical(_tmuxAttachHandles[tab.id], handle)) {
              return;
            }
            coalescer.add(text);
          },
          onError: (Object error) {
            _handleTerminalConnectionEnded(tab, connection, error: error);
          },
          onDone: () => _handleTerminalConnectionEnded(tab, connection),
        );
    // The first shell is no longer interactive. Closing only its SSH channel
    // keeps this authenticated SSHClient (and Relay transport) available for
    // the tmux PTY, SFTP, and port forwarding.
    try {
      connection.session.close();
    } on Object {
      // Lightweight test connectors may not expose a concrete shell channel.
    }
  }

  String _workspaceTmuxErrorMessage(Object error) {
    if (error is TmuxServiceException) {
      return switch (error.reason) {
        TmuxServiceFailureReason.cancelled =>
          currentL10n.theSshConnectionClosedReconnectThe,
        TmuxServiceFailureReason.timeout =>
          currentL10n.theTmuxActionTimedOutCheck,
        TmuxServiceFailureReason.invalidSessionName ||
        TmuxServiceFailureReason.invalidTerminalSize ||
        TmuxServiceFailureReason.commandFailure ||
        TmuxServiceFailureReason.transportFailure =>
          currentL10n.couldntCompleteTheTmuxSessionAction,
      };
    }
    if (error is StateError) {
      return error.message;
    }
    return currentL10n.couldntCompleteTheTmuxSessionAction;
  }

  String _workspaceTmuxKey(
    String? vaultId,
    String workspaceId,
    String paneId,
  ) => '$vaultId|$workspaceId|$paneId';

  Future<void> deleteWorkspace(String workspaceId) async {
    _assertEditsAllowed(requireWritableVault: true);
    final workspace = _requireWorkspace(workspaceId);
    final targetVaultId = activeVault?.id;
    if (targetVaultId == null) throw StateError(currentL10n.chooseAVaultFirst);
    final repository = _requireRepository();
    await repository.saveRecord(
      recordId: workspaceId,
      plaintext: {'id': workspaceId, 'type': 'workspace', 'deleted': true},
      baseRevisionId: _revisionIds[workspaceId] ?? workspace.revisionId,
      operation: 'delete',
    );
    if (activeVault?.id != targetVaultId) return;
    if (!identical(_repository, repository)) {
      // A membership/control-plane refresh can rebuild the Repository while
      // this local encrypted write is in flight. The write still belongs to
      // this Vault, so reload through the replacement Repository instead of
      // leaving the committed Workspace out of the current UI projection.
      await reloadRecords();
      return;
    }
    _revisionIds.remove(workspaceId);
    savedWorkspaces.removeWhere((item) => item.id == workspaceId);
    _workspacePaneTerminalTabIds.remove(workspaceId);
    if (activeSavedWorkspaceId == workspaceId) activeSavedWorkspaceId = null;
    _setNotice(currentL10n.theWorkspaceDeletionWasSavedEncrypted);
    _automaticSync.scheduleEdit();
    try {
      await refreshSyncStatus();
    } catch (_) {
      _setNotice(currentL10n.theWorkspaceDeletionWasAddedTo);
    }
    notifyListeners();
  }

  WorkspaceRecord _requireWorkspace(String workspaceId) =>
      savedWorkspaces.where((item) => item.id == workspaceId).firstOrNull ??
      (throw StateError(currentL10n.theWorkspaceNoLongerExistsIn));

  Future<void> _saveWorkspaceRecord(
    WorkspaceRecord workspace, {
    Set<String> inheritedHostRefs = const {},
    void Function()? onLocalCommit,
  }) async {
    _assertEditsAllowed(requireWritableVault: true);
    final targetVaultId = activeVault?.id;
    if (targetVaultId == null) throw StateError(currentL10n.chooseAVaultFirst);
    final repository = _requireRepository();
    final existing = savedWorkspaces
        .where((item) => item.id == workspace.id)
        .firstOrNull;
    final allowedMissing = <String>{
      ...?existing?.hostRefs,
      ...inheritedHostRefs,
    };
    for (final hostId in workspace.hostRefs) {
      if (!hosts.any((host) => host.id == hostId) &&
          !allowedMissing.contains(hostId)) {
        throw StateError(currentL10n.workspacesCanOnlyAddReferencesTo);
      }
    }
    final envelope = await repository.saveRecord(
      recordId: workspace.id,
      plaintext: workspace.toJson(),
      baseRevisionId: _revisionIds[workspace.id] ?? workspace.revisionId,
      operation: existing == null ? 'create' : 'update',
    );
    // SyncRepository.saveRecord returns after the encrypted record and its
    // operation are committed locally. Track this before profile-switch early
    // returns so tmux compensation cannot invalidate a descriptor in the old
    // Vault's outbox.
    onLocalCommit?.call();
    if (activeVault?.id != targetVaultId) return;
    if (!identical(_repository, repository)) {
      // A membership/control-plane refresh can rebuild the Repository while
      // this local encrypted write is in flight. The write still belongs to
      // this Vault, so reload through the replacement Repository instead of
      // leaving the committed Workspace out of the current UI projection.
      await reloadRecords();
      return;
    }
    // Invalidate any earlier record snapshot that is still loading. Otherwise
    // an old reload could clear this newly saved Workspace after it is added
    // to the local projection.
    _recordsLoadGeneration++;
    final revisionId =
        (envelope['header'] as Map<String, dynamic>)['revision_id'] as String;
    _revisionIds[workspace.id] = revisionId;
    final saved = workspace.copyWith(revisionId: revisionId);
    final index = savedWorkspaces.indexWhere((item) => item.id == workspace.id);
    if (index < 0) {
      savedWorkspaces.add(saved);
    } else {
      savedWorkspaces[index] = saved;
    }
    _setNotice(currentL10n.workspaceSavedEncryptedWaitingToSync);
    _automaticSync.scheduleEdit();
    try {
      await refreshSyncStatus();
    } catch (_) {
      _setNotice(currentL10n.theWorkspaceWasSavedEncryptedAnd);
    }
    if (activeVault?.id == targetVaultId &&
        identical(_repository, repository)) {
      notifyListeners();
    }
  }

  Future<void> deleteHost(HostRecord host) => _serializeGroupMutation(() async {
    _assertEditsAllowed(requireWritableVault: true);
    final dependants = hosts
        .where(
          (candidate) =>
              candidate.id != host.id && candidate.jumpHostId == host.id,
        )
        .length;
    if (dependants > 0) {
      throw FormatException(currentL10n.thisHostIsStillUsedAs(dependants));
    }
    await _deleteRecord(host.id, 'host', cleanupAttachmentJobs: true);
  });
  Future<void> deleteCredential(CredentialRecord item) =>
      _serializeGroupMutation(() async {
        _assertEditsAllowed(requireWritableVault: true);
        final targetVaultId = activeVault?.id;
        if (targetVaultId == null) {
          throw StateError(currentL10n.chooseAVaultFirst);
        }
        final repository = _requireRepository();
        final referenceSnapshot = await repository
            .loadRecordsWithHeadRevisionSnapshot();
        if (activeVault?.id != targetVaultId ||
            !identical(_repository, repository)) {
          throw StateError(currentL10n.theVaultWasSwitchedReopenThe2);
        }
        if (repository.unavailableRecordIds.isNotEmpty) {
          throw FormatException(currentL10n.someLocalRecordsCouldntBeVerified4);
        }
        final catalog = credentialReferenceCatalog(
          referenceSnapshot.records,
        );
        final targetRevisionId = referenceSnapshot.headRevisionIds[item.id];
        if (!catalog.credentialsById.containsKey(item.id) ||
            targetRevisionId == null) {
          throw FormatException(currentL10n.thisSshCredentialNoLongerExists);
        }
        if (_revisionIds[item.id] != targetRevisionId) {
          throw LocalRecordHeadChangedException(item.id);
        }
        final groupCount = catalog.groups
            .where((group) => group.defaultCredentialId == item.id)
            .length;
        // Any protocol of a multi-protocol Host may use the credential.
        final hostCount = catalog.hosts
            .where(
              (host) => host.endpoints.any(
                (endpoint) => endpoint.credentialId == item.id,
              ),
            )
            .length;
        final snippetParameterCount = catalog.snippets
            .expand((snippet) => snippet.parameters)
            .where(
              (parameter) =>
                  parameter.type == SnippetParameterType.credentialSecret &&
                  parameter.credentialId == item.id,
            )
            .length;
        if (groupCount > 0 || hostCount > 0 || snippetParameterCount > 0) {
          throw FormatException(
            currentL10n.thisSshCredentialIsStillReferenced(
              groupCount,
              hostCount,
              snippetParameterCount,
            ),
          );
        }
        await beforeVaultReferenceWriteForTesting?.call(
          recordId: item.id,
          operation: 'delete',
        );
        if (activeVault?.id != targetVaultId ||
            !identical(_repository, repository)) {
          throw StateError(currentL10n.theVaultWasSwitchedReopenThe2);
        }
        await _deleteRecord(
          item.id,
          'credential',
          baseRevisionIdOverride: targetRevisionId,
          expectedCachedHeadRevisionId: targetRevisionId,
          expectedVaultHeadRevisionIds: referenceSnapshot.headRevisionIds,
        );
      });
  Future<void> deleteSnippet(SnippetRecord item) =>
      _deleteRecord(item.id, 'snippet');
  Future<void> deleteGroup(GroupRecord item) =>
      _serializeGroupMutation(() async {
        _assertEditsAllowed(requireWritableVault: true);
        if (activeVault?.canWrite != true || activeVault?.status != 'active') {
          throw StateError(currentL10n.theCurrentVaultIsReadOnly3);
        }
        final targetVaultId = activeVault?.id;
        if (targetVaultId == null) {
          throw StateError(currentL10n.chooseAVaultFirst);
        }
        final repository = _requireRepository();
        final referenceSnapshot = await repository
            .loadRecordsWithHeadRevisionSnapshot();
        if (activeVault?.id != targetVaultId ||
            !identical(_repository, repository)) {
          throw StateError(currentL10n.theVaultWasSwitchedReopenThe4);
        }
        if (repository.unavailableRecordIds.isNotEmpty) {
          throw FormatException(currentL10n.someLocalRecordsCouldntBeVerified);
        }
        final currentRevisionId = referenceSnapshot.headRevisionIds[item.id];
        if (currentRevisionId == null ||
            _revisionIds[item.id] != currentRevisionId) {
          throw LocalRecordHeadChangedException(item.id);
        }
        final catalog = credentialReferenceCatalog(
          referenceSnapshot.records,
        );
        if (!catalog.groups.any((group) => group.id == item.id)) {
          throw FormatException(currentL10n.thisGroupNoLongerExistsOr);
        }
        final hostCount = catalog.hosts
            .where((host) => host.groupId == item.id)
            .length;
        final childCount = catalog.groups
            .where((group) => group.id != item.id && group.parentId == item.id)
            .length;
        if (hostCount > 0 || childCount > 0) {
          throw FormatException(
            currentL10n.thisGroupIsStillReferencedBy(hostCount, childCount),
          );
        }
        await beforeVaultReferenceWriteForTesting?.call(
          recordId: item.id,
          operation: 'delete',
        );
        if (activeVault?.id != targetVaultId ||
            !identical(_repository, repository)) {
          throw StateError(currentL10n.theVaultWasSwitchedReopenThe4);
        }
        await repository.saveRecord(
          recordId: item.id,
          plaintext: {'id': item.id, 'type': 'group', 'deleted': true},
          baseRevisionId: currentRevisionId,
          expectedCachedHeadRevisionId: currentRevisionId,
          expectedVaultHeadRevisionIds: referenceSnapshot.headRevisionIds,
          operation: 'delete',
        );
        if (activeVault?.id != targetVaultId ||
            !identical(_repository, repository)) {
          return;
        }
        _revisionIds.remove(item.id);
        groups.removeWhere((group) => group.id == item.id);
        _rebuildHostGroupReferenceIssues();
        _setNotice(currentL10n.theGroupDeletionWasSavedEncrypted2);
        _automaticSync.scheduleEdit();
        try {
          await refreshSyncStatus();
        } catch (_) {
          _setNotice(currentL10n.theGroupDeletionWasSavedEncrypted);
        }
        if (activeVault?.id != targetVaultId ||
            !identical(_repository, repository)) {
          return;
        }
        notifyListeners();
      });

  /// Runs relationship-changing writes in order within this controller.
  /// The opaque server still cannot enforce these graph rules across devices.
  Future<T> _serializeGroupMutation<T>(Future<T> Function() action) {
    final previous = _groupMutationTail;
    final completion = Completer<void>();
    _groupMutationTail = completion.future;
    return () async {
      try {
        await previous;
        if (_membershipRefreshActive) await _membershipRefreshSettled();
        return await action();
      } finally {
        completion.complete();
      }
    }();
  }

  /// The Vault list is read again every now and then, which takes seconds on
  /// a slow network. A change made meanwhile waits for it instead of being
  /// refused, unless the refresh took the selected Vault away. With
  /// [andSync] it also waits for the pass that is running.
  Future<void> _membershipRefreshSettled({bool andSync = false}) async {
    final auth = authScopeToken;
    final vaultId = activeVault?.id;
    while (true) {
      try {
        await waitForMembershipRefresh();
      } catch (_) {
        // Whoever started the refresh reports its failure.
      }
      final sync = andSync && syncing ? _passes.activeCompletion : null;
      if (sync == null) break;
      await sync;
    }
    if (authScopeToken != auth || activeVault?.id != vaultId) {
      throw StateError(currentL10n.theWorkspaceChanged);
    }
  }

  Future<void> _deleteRecord(
    String id,
    String type, {
    bool cleanupAttachmentJobs = false,
    String? baseRevisionIdOverride,
    String? expectedCachedHeadRevisionId,
    Map<String, String>? expectedVaultHeadRevisionIds,
  }) async {
    _assertEditsAllowed(requireWritableVault: true);
    final targetVaultId = activeVault?.id;
    if (targetVaultId == null) throw StateError(currentL10n.chooseAVaultFirst);
    final repository = _requireRepository();
    final base = _revisionIds[id];
    await repository.saveRecord(
      recordId: id,
      plaintext: {'id': id, 'type': type, 'deleted': true},
      baseRevisionId: baseRevisionIdOverride ?? base,
      expectedCachedHeadRevisionId: expectedCachedHeadRevisionId,
      expectedVaultHeadRevisionIds: expectedVaultHeadRevisionIds,
      operation: 'delete',
      cleanupAttachmentJobsOnDelete: cleanupAttachmentJobs,
    );
    if (activeVault?.id != targetVaultId) return;
    if (!identical(_repository, repository)) {
      await reloadRecords();
      return;
    }
    // Prevent an in-flight pre-delete snapshot from restoring the removed row.
    _recordsLoadGeneration++;
    _revisionIds.remove(id);
    hosts.removeWhere((item) => item.id == id);
    if (type == 'host') unawaited(_cacheOfflineHosts());
    _rebuildJumpHostRouteIssues();
    credentials.removeWhere((item) => item.id == id);
    groups.removeWhere((item) => item.id == id);
    _rebuildHostGroupReferenceIssues();
    snippets.removeWhere((item) => item.id == id);
    savedWorkspaces.removeWhere((item) => item.id == id);
    _workspacePaneTerminalTabIds.remove(id);
    if (activeSavedWorkspaceId == id) activeSavedWorkspaceId = null;
    _setNotice(currentL10n.theDeletionWasSavedAsAn);
    _automaticSync.scheduleEdit();
    try {
      await refreshSyncStatus();
    } catch (_) {
      _setNotice(currentL10n.theDeletionTombstoneWasSavedEncrypted);
    }
    if (activeVault?.id == targetVaultId &&
        identical(_repository, repository)) {
      notifyListeners();
    }
  }

  Future<List<RecycleBinRecord>> loadRecycleBin() async {
    final targetVaultId = activeVault?.id;
    if (targetVaultId == null) throw StateError(currentL10n.chooseAVaultFirst);
    final repository = _requireRepository();
    if (repository.vaultId != targetVaultId) {
      throw StateError(currentL10n.theVaultWasSwitchedReopenThe3);
    }
    return repository.loadRecycleBin();
  }

  /// Whether records of this workspace have a server-side version history.
  bool get recordHistorySupported => _repository != null && activeVault != null;

  /// The versions the server keeps for one record, newest first. Entries the
  /// repository could not verify carry no content.
  Future<RecordHistory> loadRecordHistory(String recordId) async {
    final targetVaultId = activeVault?.id;
    if (targetVaultId == null) throw StateError(currentL10n.chooseAVaultFirst);
    final repository = _requireRepository();
    if (repository.vaultId != targetVaultId) {
      throw StateError(currentL10n.theVaultWasSwitchedReopenThe3);
    }
    final history = await repository.loadRecordHistory(recordId);
    await _learnRecordHistoryDeviceNames(targetVaultId, history);
    return history;
  }

  /// Names of devices seen in a record's history, kept apart from the Devices
  /// page state so opening a history never disturbs that page.
  final Map<String, String> _recordHistoryDeviceNames = {};

  /// The device lists are otherwise loaded only by the Devices page. Fetch
  /// them when a history names a device this session has not seen, so the
  /// version is attributed by name instead of by ID. Best effort: on failure
  /// the dialog falls back to the node ID.
  Future<void> _learnRecordHistoryDeviceNames(
    String vaultId,
    RecordHistory history,
  ) async {
    final unknown = history.entries
        .map((entry) => entry.deviceId)
        .whereType<String>()
        .where(
          (deviceId) =>
              deviceId != identity?.deviceId &&
              deviceDisplayName(deviceId) == null,
        )
        .toSet();
    if (unknown.isEmpty) return;
    final client = api;
    final auth = session;
    if (client == null || auth == null) return;
    void remember(List<Map<String, dynamic>> rows) {
      if (!identical(api, client) || session?.accountId != auth.accountId) {
        return;
      }
      for (final row in rows) {
        final deviceId = row['device_id'];
        final name = row['name'];
        if (deviceId is String && name is String && name.trim().isNotEmpty) {
          _recordHistoryDeviceNames[deviceId] = name.trim();
        }
      }
    }

    try {
      remember(await client.devices());
      if (unknown.every(_recordHistoryDeviceNames.containsKey)) return;
      remember(await client.vaultDevices(vaultId));
    } catch (_) {
      // The node ID stays visible; the history itself loaded fine.
    }
  }

  /// How many versions the server keeps per record, when it says so.
  int? get recordHistoryLimit => instance?.recordHistoryLimit;

  /// Display name of a device ("node") known from the account's device list
  /// or the current Vault's device directory; null when unknown.
  String? deviceDisplayName(String deviceId) {
    for (final device in [...devices, ...vaultDeviceRows]) {
      if (device['device_id'] != deviceId) continue;
      final activity = device['activity'];
      final activityName = activity is Map
          ? (activity['device_name'] as String?)?.trim()
          : null;
      final name = (device['name'] as String?)?.trim();
      if (name != null && name.isNotEmpty && name != 'Atermius') {
        return name;
      }
      if (activityName != null && activityName.isNotEmpty) {
        return activityName;
      }
      if (name != null && name.isNotEmpty) {
        return name;
      }
    }
    return _recordHistoryDeviceNames[deviceId];
  }

  /// What restoring [version] would do, asked before the user confirms.
  /// Nothing is saved.
  Future<RecordRestoreOutcome> planRecordVersionRestore({
    required String recordId,
    required RecordHistoryEntry version,
  }) async {
    _assertEditsAllowed(requireWritableVault: true);
    final json = _restorableVersionContent(recordId, version);
    if (json['type'] != 'host') {
      return _sameAsCurrentRecord(recordId, json)
          ? RecordRestoreOutcome.nothingToRestore
          : RecordRestoreOutcome.unchanged;
    }
    final current = hosts.where((host) => host.id == recordId).firstOrNull;
    if (current == null) {
      throw StateError(currentL10n.recordHistoryRecordNoLongerExists);
    }
    final edited = HostRecord.fromJson(json);
    final attachments = await _hostRestoreAttachments(current, edited);
    var restored = mergeHostEditorChanges(
      original: current,
      edited: edited,
      latest: current,
      restoreVersion: true,
    );
    if (attachments == RecordRestoreOutcome.restored) {
      final manifest = HostAttachmentService.withAttachmentsOf(
        latest: restored.manifest,
        version: edited.manifest,
      );
      restored = restored.copyWith(
        manifest: manifest,
        clearManifest: manifest == null,
      );
    }
    return canonicalJson(restored.toJson()) == canonicalJson(current.toJson())
        ? _nothingToRestore(attachments)
        : attachments;
  }

  RecordRestoreOutcome _nothingToRestore(RecordRestoreOutcome attachments) =>
      attachments == RecordRestoreOutcome.keptCurrent
      ? RecordRestoreOutcome.nothingToRestoreAttachmentsGone
      : RecordRestoreOutcome.nothingToRestore;

  /// Whether a credential, group or snippet version reads back as exactly
  /// the record this device currently shows.
  bool _sameAsCurrentRecord(String recordId, Map<String, dynamic> json) {
    final (Map<String, Object?>? current, Map<String, Object?> restored) =
        switch (json['type']) {
          'credential' => (
            credentials.where((item) => item.id == recordId).firstOrNull
                ?.toJson(),
            CredentialRecord.fromJson(json).toJson(),
          ),
          'group' => (
            groups.where((item) => item.id == recordId).firstOrNull?.toJson(),
            GroupRecord.fromJson(json).toJson(),
          ),
          'snippet' => (
            snippets.where((item) => item.id == recordId).firstOrNull
                ?.toJson(),
            SnippetRecord.fromJson(json).toJson(),
          ),
          _ => throw StateError(
            currentL10n.recordHistoryVersionCannotBeRestored,
          ),
        };
    if (current == null) {
      throw StateError(currentL10n.recordHistoryRecordNoLongerExists);
    }
    return canonicalJson(current) == canonicalJson(restored);
  }

  Map<String, dynamic> _restorableVersionContent(
    String recordId,
    RecordHistoryEntry version,
  ) {
    final plaintext = version.plaintext;
    if (!version.verified ||
        plaintext == null ||
        version.deleted ||
        plaintext['id'] != recordId) {
      throw StateError(currentL10n.recordHistoryVersionCannotBeRestored);
    }
    return Map<String, dynamic>.from(plaintext);
  }

  /// Whether the attachments of [version] can replace those of [current].
  ///
  /// A new revision may only reference objects the server still has;
  /// otherwise its push is refused with `409 OBJECT_REFERENCE_UNAVAILABLE`.
  /// The server has no object metadata route, so every object the old
  /// version references and the current one does not is probed with a
  /// one-byte ranged read. A failure other than "not found" is rethrown and
  /// nothing is restored, rather than guessing.
  Future<RecordRestoreOutcome> _hostRestoreAttachments(
    HostRecord current,
    HostRecord version,
  ) async {
    if (HostAttachmentService.sameAttachments(
      version.manifest,
      current.manifest,
    )) {
      return RecordRestoreOutcome.unchanged;
    }
    final vaultId = activeVault?.id;
    if (vaultId == null) throw StateError(currentL10n.chooseAVaultFirst);
    final currentRefs = current.manifest?['object_refs'];
    final available = await _hostAttachmentService().attachmentObjectsAvailable(
      vaultId: vaultId,
      version: version,
      alreadyReferenced: {
        if (currentRefs is List) ...currentRefs.whereType<String>(),
      },
    );
    return available
        ? RecordRestoreOutcome.restored
        : RecordRestoreOutcome.keptCurrent;
  }

  /// Saves the content of an older, verified version as a new update on top
  /// of the current head, through the same save path as an edit. The restore
  /// is therefore itself a new history entry and nothing is removed.
  ///
  /// Every field the history can list as changed is restored, a Host's
  /// colour and port forwards included. A Host's attachments are restored
  /// with it when the server still has every object they reference;
  /// otherwise the fields are restored and the current attachments stay.
  /// When the result would equal the current version, nothing is written.
  /// The outcome says which happened.
  Future<RecordRestoreOutcome> restoreRecordVersion({
    required String recordId,
    required RecordHistoryEntry version,
  }) async {
    _assertEditsAllowed(requireWritableVault: true);
    final json = _restorableVersionContent(recordId, version);
    var outcome = RecordRestoreOutcome.unchanged;
    switch (json['type']) {
      case 'host':
        final current = hosts
            .where((host) => host.id == recordId)
            .firstOrNull;
        if (current == null) {
          throw StateError(currentL10n.recordHistoryRecordNoLongerExists);
        }
        final edited = HostRecord.fromJson(json);
        final vaultId = activeVault?.id;
        outcome = await _hostRestoreAttachments(current, edited);
        final restoreAttachments = outcome == RecordRestoreOutcome.restored;
        try {
          await _serializeGroupMutation(
            () => _saveHostFromEditor(
              original: current,
              edited: edited,
              restoreVersion: true,
              restoreAttachments: restoreAttachments,
            ),
          );
        } on _NothingToRestore {
          return _nothingToRestore(outcome);
        }
        final saved = hosts.where((host) => host.id == recordId).firstOrNull;
        if (restoreAttachments &&
            saved != null &&
            vaultId != null &&
            activeVault?.id == vaultId) {
          try {
            await _hostAttachmentService().discardTransfersDroppedByRestore(
              vaultId: vaultId,
              previous: current,
              restored: saved,
            );
          } on FormatException {
            // The replaced manifest could not be parsed; it has no tasks to
            // look up and the restore itself is already saved.
          }
          // The first sync attempt may have found the record held back by a
          // transfer task that is gone now.
          _automaticSync.scheduleEdit();
        }
      case 'credential':
        if (_sameAsCurrentRecord(recordId, json)) {
          return RecordRestoreOutcome.nothingToRestore;
        }
        await saveCredential(CredentialRecord.fromJson(json));
      case 'group':
        if (_sameAsCurrentRecord(recordId, json)) {
          return RecordRestoreOutcome.nothingToRestore;
        }
        await saveGroup(GroupRecord.fromJson(json));
      case 'snippet':
        if (_sameAsCurrentRecord(recordId, json)) {
          return RecordRestoreOutcome.nothingToRestore;
        }
        await saveSnippet(SnippetRecord.fromJson(json));
      default:
        throw StateError(currentL10n.recordHistoryVersionCannotBeRestored);
    }
    return outcome;
  }

  /// Changes future-purge consent for exactly the selected tombstone.
  /// Vault owners can opt in; bounded Maintenance may purge an opted-in
  /// tombstone after its restore deadline and required checks.
  Future<void> setRecycleBinRecordAutomaticPurge(
    RecycleBinRecord entry, {
    required bool enabled,
  }) => _serializeGroupMutation(() async {
    _assertEditsAllowed(requireWritableVault: true);
    final targetVault = activeVault;
    if (targetVault == null) throw StateError(currentL10n.chooseAVaultFirst);
    if (targetVault.role != 'owner') {
      throw StateError(currentL10n.onlyTheCurrentVaultOwnerCan);
    }
    if (targetVault.status != 'active' || !targetVault.canWrite) {
      throw StateError(currentL10n.theCurrentVaultIsReadOnly4);
    }

    final repository = _requireRepository();
    if (repository.vaultId != targetVault.id) {
      throw StateError(currentL10n.theVaultWasSwitchedReopenThe3);
    }
    final currentIdentity = identity;
    final currentAccount = account;
    final currentInstance = instance;
    final currentClient = api;
    if (currentIdentity == null ||
        currentAccount == null ||
        currentInstance == null ||
        currentClient == null) {
      throw StateError(currentL10n.signInAndUnlockTheTarget);
    }

    await repository.setRecycleBinRecordAutomaticPurge(entry, enabled: enabled);
    if (activeVault?.id != targetVault.id ||
        !identical(_repository, repository) ||
        !identical(api, currentClient) ||
        !identical(identity, currentIdentity) ||
        account?.accountId != currentAccount.accountId ||
        !identical(instance, currentInstance)) {
      throw StateError(currentL10n.theVaultOrSignInSession);
    }
    notifyListeners();
  });

  Future<RecordRedactionProof> purgeRecycleBinRecord(
    RecycleBinRecord entry,
  ) => _serializeGroupMutation(() async {
    _assertEditsAllowed(requireWritableVault: true);
    final targetVault = activeVault;
    if (targetVault == null) throw StateError(currentL10n.chooseAVaultFirst);
    if (targetVault.role != 'owner') {
      throw StateError(currentL10n.onlyTheCurrentVaultOwnerCan2);
    }
    if (targetVault.status != 'active' || !targetVault.canWrite) {
      throw StateError(currentL10n.theCurrentVaultIsReadOnly5);
    }
    final restoreUntil = entry.restoreUntil;
    if (restoreUntil == null) {
      throw StateError(currentL10n.theServerDidntProvideAVerifiable);
    }
    if (DateTime.now().toUtc().isBefore(restoreUntil.toUtc())) {
      throw ApiException(
        statusCode: 409,
        code: 'RECORD_PURGE_NOT_DUE',
        message: currentL10n.theServerRestorePeriodHasNot,
        details: {'restore_until': restoreUntil.toUtc().toIso8601String()},
      );
    }

    final repository = _requireRepository();
    if (repository.vaultId != targetVault.id) {
      throw StateError(currentL10n.theVaultWasSwitchedReopenThe3);
    }
    final currentIdentity = identity;
    final currentAccount = account;
    final currentInstance = instance;
    final currentClient = api;
    if (currentIdentity == null ||
        currentAccount == null ||
        currentInstance == null ||
        currentClient == null) {
      throw StateError(currentL10n.signInAndUnlockTheTarget);
    }
    if (currentInstance.capabilities.contains(
      'device_redaction_capability_reports',
    )) {
      // Purge compatibility is a hard precondition. Unlike best-effort sync
      // discovery, a failed signed report publication must stop this request.
      await _publishClientRedactionCapability(
        client: currentClient,
        currentInstance: currentInstance,
        currentAccountId: currentAccount.accountId,
        currentIdentity: currentIdentity,
      );
    }
    if (activeVault?.id != targetVault.id ||
        !identical(_repository, repository) ||
        !identical(api, currentClient) ||
        !identical(identity, currentIdentity)) {
      throw StateError(currentL10n.theVaultOrSignInSession);
    }

    final proof = await repository.purgeRecycleBinRecord(entry);
    if (activeVault?.id != targetVault.id ||
        !identical(_repository, repository)) {
      return proof;
    }
    await reloadRecords();
    if (activeVault?.id != targetVault.id ||
        !identical(_repository, repository)) {
      return proof;
    }

    // The repository has already verified and atomically applied the proof.
    // A normal sync pulls the redaction marker and commits its cursor before
    // attempting any remaining outbox push. If catch-up is unavailable, the
    // queued sync retries under the same pull-before-push rule.
    _automaticSync.scheduleEdit();
    try {
      await synchronize(suppressSuccessNotice: true);
    } catch (_) {
      _setNotice(currentL10n.theRecordWasClearedFromThis);
    }
    if (activeVault?.id == targetVault.id &&
        identical(_repository, repository)) {
      notifyListeners();
    }
    return proof;
  });

  Future<void> restoreRecycleBinRecord(RecycleBinRecord entry) =>
      _serializeGroupMutation(() async {
        _assertEditsAllowed(requireWritableVault: true);
        final targetVaultId = activeVault?.id;
        if (targetVaultId == null) {
          throw StateError(currentL10n.chooseAVaultFirst);
        }
        final repository = _requireRepository();
        if (repository.vaultId != targetVaultId) {
          throw StateError(currentL10n.theVaultWasSwitchedReopenThe3);
        }
        await repository.restoreRecycleBinRecord(
          recordId: entry.recordId,
          expectedTombstoneRevisionId: entry.tombstoneRevisionId,
          expectedPreviousRevisionId:
              entry.previousRevisionId ??
              (throw StateError(currentL10n.thisRecordHasNoHistoricalVersion)),
          validateReferences: _validateRecycleBinRestoreReferences,
        );
        if (activeVault?.id != targetVaultId ||
            !identical(_repository, repository)) {
          return;
        }
        await reloadRecords();
        if (activeVault?.id != targetVaultId ||
            !identical(_repository, repository)) {
          return;
        }
        _setNotice(currentL10n.restoreIsEncryptedLocallyAndWaiting);
        _automaticSync.scheduleEdit();
        try {
          await synchronize(suppressSuccessNotice: true);
        } on ApiException catch (error) {
          if (error.code == 'RECORD_RESTORE_EXPIRED') {
            await reloadRecords();
            rethrow;
          }
          _setNotice(currentL10n.restoreIsSafelyQueuedOnThis);
        } catch (_) {
          _setNotice(currentL10n.restoreIsSafelyQueuedOnThis);
        }
        try {
          await refreshSyncStatus();
        } catch (_) {
          _setNotice(currentL10n.restoreIsEncryptedAndQueuedOn);
        }
        if (activeVault?.id == targetVaultId &&
            identical(_repository, repository)) {
          notifyListeners();
        }
      });

  String? _validateRecycleBinRestoreReferences(
    Map<String, Object?> candidate,
    List<Map<String, dynamic>> currentRecords,
  ) {
    final type = candidate['type'];
    final hosts = currentRecords
        .where((record) => record['type'] == RecordKind.host.name)
        .map((record) => HostRecord.fromJson(record))
        .toList(growable: false);
    final groups = currentRecords
        .where((record) => record['type'] == RecordKind.group.name)
        .map((record) => GroupRecord.fromJson(record))
        .toList(growable: false);
    final credentials = currentRecords
        .where((record) => record['type'] == RecordKind.credential.name)
        .map((record) => CredentialRecord.fromJson(record))
        .toList(growable: false);
    switch (type) {
      case 'host':
        final host = HostRecord.fromJson(Map<String, dynamic>.from(candidate));
        return host.validate() ??
            hostGraph.validateHost(
              host,
              hosts: hosts,
              groups: groups,
              credentials: credentials,
            );
      case 'group':
        final group = GroupRecord.fromJson(
          Map<String, dynamic>.from(candidate),
        );
        return hostGraph.validateGroup(
          group,
          groups: groups,
          credentialIds: credentials.map((item) => item.id).toSet(),
        );
      case 'snippet':
        final snippet = SnippetRecord.fromJson(
          Map<String, dynamic>.from(candidate),
        );
        final credentialIds = credentials.map((item) => item.id).toSet();
        if (snippet.parameters.any(
          (parameter) =>
              parameter.credentialId != null &&
              !credentialIds.contains(parameter.credentialId),
        )) {
          return currentL10n.thisSnippetReferencesACredentialThat;
        }
        return null;
      case 'workspace':
        final workspace = WorkspaceRecord.fromJson(
          Map<String, dynamic>.from(candidate),
        );
        final hostIds = hosts.map((host) => host.id).toSet();
        if (workspace.hostRefs.any((hostId) => !hostIds.contains(hostId))) {
          return currentL10n.thisWorkspaceReferencesAHostThat;
        }
        return null;
      case 'credential':
        CredentialRecord.fromJson(Map<String, dynamic>.from(candidate));
        return null;
      case 'knownHost':
        KnownHostRecord.fromJson(Map<String, dynamic>.from(candidate));
        return null;
      case 'preference':
        VaultPreferenceRecord.fromJson(Map<String, dynamic>.from(candidate));
        return null;
      case 'shellHistory':
        ShellHistoryRecord.fromJson(Map<String, dynamic>.from(candidate));
        return null;
      case VaultWallpaperRecord.recordType:
        VaultWallpaperRecord.fromJson(Map<String, dynamic>.from(candidate));
        return null;
      default:
        return currentL10n.thisRecordTypeCannotBeRestored;
    }
  }

  LockedSyncReceiver? get lockedSyncReceiverForTesting =>
      _lockedReceive.receiver;

  @visibleForTesting
  Future<void> receiveWhileLockedForTesting() =>
      _receiveWhileLocked(background: true);

  Future<void> _receiveWhileLocked({required bool background}) async {
    if (!authenticated) return;
    return _lockedReceive.receive(
      background: background,
      isLocked: () => workspaceLocked,
      resolve: (receiver) {
        if (receiver != null &&
            receiver.vaultId == activeVault?.id &&
            receiver.serverGeneration == instance?.generation &&
            identical(receiver.api, api)) {
          return receiver;
        }
        return _createLockedSyncReceiver();
      },
      onNoVault: () {
        syncStatus = 'locked_no_vault';
        notifyListeners();
      },
      onStart: () {
        syncing = true;
        syncStatus = 'locked_receiving';
        errorMessage = null;
        notifyListeners();
      },
      onReady: () {
        _offlineScope = null;
        syncStatus = 'locked_ready';
        _syncNow.recordServerResult();
      },
      onFailure: (error) {
        syncStatus = LockedReceiveCoordinator.failureStatus(
          error,
          _syncFailureStatus,
        );
        if (syncStatus == 'unlock_required') _automaticSync.stop();
        errorMessage = error is LockedSyncGenerationChangedException
            ? currentL10n.theServerSyncGenerationChangedUnlock
            : background
            ? null
            : friendlyError(error);
      },
      onFinish: () {
        syncing = false;
        if (workspaceLocked) notifyListeners();
      },
    );
  }

  Future<void> synchronize({
    bool background = false,
    bool suppressSuccessNotice = false,
  }) async {
    final automatic = _passes.takeAutomatic();
    final initialSelectionGeneration = _vaultSelectionGeneration;
    if (databaseRecoveryRequired) {
      _passes.cancelFollowUp();
      errorMessage = const DatabaseRecoveryRequiredException().toString();
      notifyListeners();
      return;
    }
    if (syncStatus == 'snapshot_too_large') {
      if (!background) {
        errorMessage = currentL10n.errorSnapshotTooLarge;
        notifyListeners();
      }
      return;
    }
    if (snapshotRecoveryActive) return;
    if (workspaceLocked) {
      await _receiveWhileLocked(background: background);
      return;
    }
    if (_membershipRefreshActive) {
      // A sync wake-up can arrive while the signed account/Vault refresh is
      // still rebuilding the repository. Wait for that state transition and
      // retry against the refreshed repository instead of treating the stale
      // Idle label as a completed sync.
      while (_membershipRefreshActive) {
        final membershipRefresh = _membershipRefreshFuture;
        try {
          if (membershipRefresh != null) {
            await membershipRefresh;
          } else {
            await Future<void>.delayed(const Duration(milliseconds: 5));
          }
        } catch (error) {
          if (initialSelectionGeneration != _vaultSelectionGeneration) return;
          if (!background) rethrow;
          if (authenticated && stage == ClientStage.workspace) {
            syncStatus = _syncFailureStatus(error);
            notifyListeners();
          }
          return;
        }
      }
      if (initialSelectionGeneration != _vaultSelectionGeneration) return;
      if (!authenticated ||
          stage != ClientStage.workspace ||
          snapshotRecoveryActive ||
          _vaultMembershipChangeActive) {
        return;
      }
      // Automatic sync may have been turned off while this trigger waited.
      if (automatic && !automaticSyncActive) return;
      await _passes.invoke(automatic: automatic, background: background);
      return;
    }
    if (_vaultMembershipChangeActive) return;
    // During a Vault transition the old repository may remain in the field
    // until its replacement is built. Never start a new pass against that old
    // repository under the newly selected Vault identity.
    if (_repository == null || _repository!.vaultId != activeVault?.id) return;
    final joined = _passes.join(
      _repository!,
      _vaultSelectionGeneration,
      automatic: automatic,
    );
    if (joined != null) {
      await joined;
      return;
    }
    if (authenticated &&
        stage == ClientStage.workspace &&
        _passes.membershipRefreshDue &&
        // The refresh waits for a Vault left behind by a switch to finish
        // its last request. While one is still draining, sync the selected
        // Vault now and leave the refresh to a later pass: otherwise this
        // Vault's sync sat on "Syncing" until another Vault's slow request
        // came back.
        _retiredRepositoryDrains.isEmpty) {
      // The signed account refresh is part of this explicit sync request.
      // Publish a non-idle state before its first await so observers cannot
      // mistake the still-visible Idle status for completed synchronization.
      final statusBeforeControlPlaneRefresh = syncStatus;
      syncStatus = 'syncing';
      errorMessage = null;
      notifyListeners();
      try {
        // This is deliberately before setting `syncing`: the membership
        // refresh waits for any active sync to finish, then rebuilds the
        // repository from the newly verified device/Vault control plane.
        await _reloadVaultsForMembershipHint();
      } catch (error) {
        if (initialSelectionGeneration != _vaultSelectionGeneration) return;
        if (authenticated && stage == ClientStage.workspace) {
          syncStatus = _syncFailureStatus(error);
          errorMessage = background ? null : friendlyError(error);
          notifyListeners();
        }
        if (!background) rethrow;
        return;
      }
      if (initialSelectionGeneration != _vaultSelectionGeneration) return;
      if (!authenticated ||
          stage != ClientStage.workspace ||
          snapshotRecoveryActive) {
        return;
      }
      // The signed refresh is control plane only. Do not start the content
      // pass for an automatic trigger that was turned off meanwhile, and do
      // not leave the provisional Syncing label behind.
      if (automatic && !automaticSyncActive) {
        if (!syncing && syncStatus == 'syncing') {
          syncStatus = statusBeforeControlPlaneRefresh;
          notifyListeners();
        }
        return;
      }
    }
    final repository = _repository;
    if (repository == null) return;
    final runSelectionGeneration = _vaultSelectionGeneration;
    if (automatic &&
        _passes.snapshotBlocked(
          runSelectionGeneration,
          repository.serverGeneration,
        )) {
      return;
    }
    final pass = _passes.begin(
      repository,
      runSelectionGeneration,
      _vaultSelectionRequestGeneration,
    );
    bool syncIsCurrent() =>
        pass.matches(_repository, _vaultSelectionGeneration) &&
        repository.vaultId == activeVault?.id;
    bool syncSelectionRequestIsCurrent() =>
        pass.request == _vaultSelectionRequestGeneration;
    syncStatus = 'syncing';
    errorMessage = null;
    var reloadMembershipAndRetry = false;
    notifyListeners();
    try {
      final result = await repository.synchronize();
      if (!syncIsCurrent()) return;
      _offlineScope = null;
      _syncNow.recordServerResult();
      if (result.status == 'resnapshot_required' &&
          syncSelectionRequestIsCurrent() &&
          authenticated &&
          !databaseRecoveryRequired &&
          !workspaceLocked &&
          !_membershipRefreshActive &&
          _membershipRefreshFuture == null &&
          !_vaultMembershipChangeActive &&
          (!automatic || automaticSyncActive)) {
        await _startSnapshotRecovery(duringSync: true);
        return;
      }
      syncStatus = result.status;
      if (result.status != 'resnapshot_required') {
        _passes.clearSnapshotBlock();
      }
      pendingCount = result.pendingCount;
      receivedCount = result.receivedCount;
      conflictCount = result.conflictCount;
      await reloadRecords();
      if (!syncIsCurrent()) return;
      await _loadConflictSummaries();
      if (!syncIsCurrent()) return;
      if (result.status == 'deletion_pending') {
        try {
          await refreshVaultLifecycle();
        } catch (_) {
          // Preserve the non-retry deletion state even if the status refresh
          // itself is temporarily unavailable.
        }
        if (!syncIsCurrent()) return;
      }
      if (result.status == 'idle' && !background && !suppressSuccessNotice) {
        _setNotice(
          unavailableRecordCount > 0
              ? currentL10n.unavailablerecordcountEncryptedRecordSCouldNot(
                  unavailableRecordCount,
                )
              : currentL10n.syncCompleteReceivedcountChangesReceived(
                  result.receivedCount,
                ),
        );
      }
    } catch (error) {
      if (!syncIsCurrent()) {
        // A different Vault has taken over the controller while this
        // repository's network operation was in flight. Ignore its result and
        // error; the old pass still drains its own key-operation lease.
      } else {
        final staleVersion =
            error is ApiException &&
            error.statusCode == 409 &&
            const {
              'KEY_EPOCH_OUTDATED',
              'MEMBERSHIP_VERSION_CONFLICT',
            }.contains(error.code);
        final missingControlPlaneEntry =
            error is SyncControlPlaneRefreshRequiredException;
        // A revoked Vault is intentionally indistinguishable from an absent one
        // on read routes. Refresh signed membership once so an offline client
        // drops access before it can retry the old Vault's encrypted outbox.
        final missingVaultAccess =
            error is ApiException &&
            error.statusCode == 404 &&
            error.code == 'NOT_FOUND';
        if ((staleVersion || missingControlPlaneEntry || missingVaultAccess) &&
            !_passes.retryingMembership) {
          // A missed membership-change hint (for example while this device was
          // offline) or a structurally valid change from a not-yet-known signer
          // can be repaired from the signed control plane before retrying. For a
          // known signer, the repository verifies the envelope before declaring
          // its key absent. Outbox rewrites still require a separate, exact
          // stale-version rejection under this refreshed current key state.
          reloadMembershipAndRetry = true;
          syncStatus = 'epoch_update_required';
          errorMessage = null;
        } else if (missingControlPlaneEntry) {
          // One verified control-plane refresh and page replay are allowed per
          // call. If the server still cannot provide this signer's key or the
          // relevant Vault epoch, stop without checkpointing or touching the
          // pending outbox and wait for the next explicit/periodic retry.
          syncStatus = 'epoch_update_required';
          errorMessage = background
              ? null
              : currentL10n.theVaultKeyStateStillCant;
        } else {
          syncStatus = _syncFailureStatus(error);
          if (background) {
            errorMessage = null;
          } else {
            errorMessage = friendlyError(error);
            rethrow;
          }
        }
      }
    } finally {
      await _passes.finish(
        pass,
        background: background,
        isCurrent: syncIsCurrent,
        refreshStatus: () => refreshSyncStatus(keepStatus: true),
        canFollowUp: (automatic) =>
            (!automatic || automaticSyncActive) &&
            syncSelectionRequestIsCurrent() &&
            authenticated &&
            stage == ClientStage.workspace,
        onFinished: notifyListeners,
      );
    }
    if (reloadMembershipAndRetry &&
        syncIsCurrent() &&
        syncSelectionRequestIsCurrent()) {
      _passes.retryingMembership = true;
      try {
        await _reloadVaultsForMembershipHint();
        if (!syncSelectionRequestIsCurrent()) return;
        // A revoked member may no longer have this Vault in the list. Keep its
        // encrypted outbox untouched and do not silently sync a different
        // selected Vault as the retry for the rejected one.
        if (activeVault?.id != repository.vaultId) {
          // If the signed roster removed the repository's Vault, mark that
          // rejected scope revoked only when the user has not requested a
          // different selection while the refresh was in flight. Never let an
          // old Vault result overwrite the status for a newly selected Vault.
          if (activeVault == null && syncSelectionRequestIsCurrent()) {
            syncStatus = 'revoked';
            errorMessage = null;
            notifyListeners();
          }
          return;
        }
        if (_repository?.vaultId != repository.vaultId) {
          syncStatus = 'revoked';
          notifyListeners();
          return;
        }
        // The retry is a new pass. An automatic pass whose trigger was turned
        // off while the membership refresh ran stops here (its outbox stays
        // queued); explicit callers keep their retry.
        if (automatic && !automaticSyncActive) return;
        await _passes.invoke(
          automatic: automatic,
          background: background,
          suppressSuccessNotice: suppressSuccessNotice,
        );
      } catch (error) {
        if (!syncSelectionRequestIsCurrent() ||
            activeVault?.id != repository.vaultId) {
          return;
        }
        if (!background) rethrow;
        errorMessage = null;
      } finally {
        _passes.retryingMembership = false;
        if (syncSelectionRequestIsCurrent() &&
            (activeVault?.id == repository.vaultId ||
                _repository?.vaultId == repository.vaultId)) {
          notifyListeners();
        }
      }
    }
  }

  /// Migration checks each staged receipt separately. Require a fresh server
  /// view here so a stale checkpoint cannot certify the target after a reset.
  Future<void> synchronizeMigrationTarget(String targetVaultId) async {
    final verified = await _passes.refreshMigrationTarget(() {
      final repository = _repository;
      if (activeVault?.id != targetVaultId ||
          repository == null ||
          repository.vaultId != targetVaultId) {
        throw StateError(currentL10n.theSyncVaultWasSwitchedMigration);
      }
      return (
        repository: repository,
        revision: repository.verifiedServerViewRevision,
        needsSnapshot: snapshotRecoveryActive ||
            syncStatus == 'resnapshot_required' ||
            syncStatus == 'snapshot_too_large',
      );
    });
    if (!verified) {
      throw StateError(currentL10n.theDestinationVaultsCurrentServerState);
    }
  }

  Future<void> onForegroundResumed() async {
    if (waitingForSessionRestore) {
      await restoreLastServer();
      return;
    }
    await _automaticSync.foregroundResumed();
    await _mobilePush.restore();
    if (SshKeepaliveController.instance.policy.probeOnResume) {
      unawaited(probeConnectedSshSessions());
    }
  }

  /// 对当前所有在线 SSH 标签并行发起即时探活，快速识别休眠/切网后的半开僵尸链路。
  Future<void> probeConnectedSshSessions({
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final probes = <Future<void>>[];
    for (final tab in terminalTabs) {
      final connection = tab.connection;
      if (connection == null || tab.state != 'connected') continue;
      probes.add(
        probeSshConnectionLiveness(connection, timeout: timeout)
            .then<void>((_) {})
            .catchError((Object _) {}),
      );
    }
    if (probes.isEmpty) return;
    await Future.wait<void>(probes);
  }

  Future<void> selectAuditScope(AuditScope value) async {
    if (auditScope == value) return;
    auditScope = value;
    _resetAuditState();
    await loadAudit();
  }

  /// Older servers only page the audit oldest first.
  @override
  bool get auditNewestFirstAvailable =>
      instance?.capabilities.contains('audit_newest_first') == true;

  Future<void> loadAudit({bool reset = false}) async {
    if (reset) _resetAuditState();
    if (auditLoading) return;
    final client = api;
    if (client == null) {
      auditError = currentL10n.connectToTheServerFirst;
      notifyListeners();
      return;
    }
    final requestGeneration = ++_auditRequestGeneration;
    final cursor = _auditPageCursors[auditPageIndex];
    auditLoading = true;
    auditError = null;
    auditPageEvents = [];
    notifyListeners();
    try {
      final pageData = await client.audit(
        cursor: cursor,
        limit: 100,
        newestFirst: auditNewestFirstAvailable,
      );
      if (requestGeneration != _auditRequestGeneration) return;
      auditPageEvents = pageData.events;
      auditNextCursor = pageData.nextCursor;
      auditHasMore = pageData.hasMore;
      if (pageData.events.isNotEmpty) {
        unawaited(_loadAuditNames(client, requestGeneration));
      }
    } catch (error) {
      if (requestGeneration != _auditRequestGeneration) return;
      auditError = error is ApiException && error.code == 'AUDIT_CURSOR_EXPIRED'
          ? currentL10n.theAuditCursorExpiredTheServer
          : friendlyError(error);
      auditHasMore = false;
    } finally {
      if (requestGeneration == _auditRequestGeneration) {
        auditLoading = false;
        notifyListeners();
      }
    }
  }

  /// Best effort: what cannot be read is left unnamed.
  Future<void> _loadAuditNames(ApiClient client, int requestGeneration) async {
    final vaultId = auditScope == AuditScope.activeVault
        ? activeVault?.id
        : null;
    final users = <String, String>{
      if ((currentAccountId, authenticatedUsername) case (
        final id?,
        final name?,
      ))
        id: name,
    };
    final rows = <String, Map<String, dynamic>>{};
    Future<void> read(
      Future<List<Map<String, dynamic>>> Function() fetch,
      void Function(Map<String, dynamic> row) add,
    ) async {
      try {
        (await fetch()).forEach(add);
      } catch (_) {}
    }

    void addDevice(Map<String, dynamic> row) {
      if (row['device_id'] case final String id) rows[id] = row;
    }

    await read(client.devices, addDevice);
    if (vaultId != null) {
      await read(() => client.vaultDevices(vaultId), addDevice);
      await read(() => client.vaultMembers(vaultId), (row) {
        if ((row['user_id'], row['username']) case (
          final String id,
          final String name,
        )) {
          users[id] = name;
        }
      });
    }
    if (requestGeneration != _auditRequestGeneration) return;
    auditUserNames.addAll(users);
    auditDeviceRows.addAll(rows);
    _notifyListenersIfAlive();
  }

  Future<void> refreshAudit() => loadAudit(reset: true);

  Future<void> nextAuditPage() async {
    if (auditLoading || !auditHasMore || auditNextCursor == null) return;
    _auditPageCursors.removeRange(auditPageIndex + 1, _auditPageCursors.length);
    _auditPageCursors.add(auditNextCursor);
    auditPageIndex++;
    await loadAudit();
  }

  Future<void> previousAuditPage() async {
    if (auditLoading || !auditHasPrevious) return;
    auditPageIndex--;
    await loadAudit();
  }

  void _resetAuditState() {
    _auditRequestGeneration++;
    auditPageEvents = [];
    auditUserNames.clear();
    auditDeviceRows.clear();
    auditNextCursor = null;
    auditHasMore = false;
    auditLoading = false;
    auditError = null;
    auditPageIndex = 0;
    _auditPageCursors
      ..clear()
      ..add(null);
  }

  void _startSyncHints() {
    if (usingCachedWorkspace) return;
    unawaited(remoteAccess.start());
    _mobilePush.reconcile();
    _startDeviceActivity();
    if (_controllerDisposed || _lockedReceive.unlocking) {
      _syncHints.stop();
      return;
    }
    final client = api;
    final info = instance;
    final auth = session;
    final currentIdentity = identity;
    final vault = activeVault;
    if (client == null ||
        info == null ||
        auth == null ||
        (currentIdentity == null && !workspaceLocked) ||
        vault == null ||
        stage != ClientStage.workspace ||
        !info.capabilities.contains('notifications')) {
      _syncHints.stop();
      return;
    }
    _syncHints.start(
      SyncHintScope(
        serverSpaceId: info.serverSpaceId,
        accountId: auth.accountId,
        deviceId: auth.deviceId,
        vaultId: vault.id,
        websocketUri: client.notificationsWebSocketUri(),
        origin: client.notificationsOrigin,
      ),
    );
  }

  void _startDeviceActivity() {
    final client = api;
    if (client == null ||
        session == null ||
        stage != ClientStage.workspace ||
        _controllerDisposed ||
        instance?.capabilities.contains('device_activity') != true) {
      _stopDeviceActivity();
      return;
    }
    if (identical(_deviceActivityClient, client)) return;
    _stopDeviceActivity();
    _deviceActivityClient = client;
    void report() {
      if (_deviceActivityReport != null) return;
      final auth = session;
      if (auth == null ||
          !identical(api, client) ||
          stage != ClientStage.workspace) {
        _stopDeviceActivity();
        return;
      }
      final flight = _reportDeviceActivity(client, auth);
      _deviceActivityReport = flight;
      unawaited(
        flight.whenComplete(() {
          if (identical(_deviceActivityReport, flight)) {
            _deviceActivityReport = null;
          }
        }),
      );
    }

    report();
    _deviceActivityTimer = Timer.periodic(
      const Duration(seconds: 15),
      (_) => report(),
    );
  }

  Future<void> _reportDeviceActivity(
    ApiClient client,
    AuthSession auth, {
    bool rename = false,
  }) async {
    // The authenticated control socket reports device activity itself (I25),
    // but only in its hello: a rename while it is up is reported here.
    if (remoteAccess.controlAuthenticated && !rename) return;
    bool isCurrent() =>
        identical(api, client) &&
        identical(_deviceActivityClient, client) &&
        identical(session, auth);

    try {
      final reported = await deviceActivityPayload();
      // The Remote Access device name (Settings), as the control hello
      // reports it, so requesters' labels never fall back to the OS name
      // while the socket is down (design §12). The server keeps no name
      // reported by a browser.
      final name = kIsWeb ? null : remoteAccess.activityDeviceName;
      final payload = {...reported, 'device_name': ?name};
      if (isCurrent()) await client.reportDeviceActivity(payload);
    } on ApiException catch (error) {
      if (isCurrent() && error.rejectsSession) {
        // Access tokens also expire normally. The coordinated refresh closes
        // this workspace only when the server rejects its login session.
        await _refreshSessionForSyncHint();
      }
    } catch (_) {
      // An offline client will retry at the next heartbeat.
    }
  }

  /// The Remote Access device name last seen, to report a rename at once.
  String? _activityDeviceName;

  void _onRemoteAccessDeviceNameChanged() {
    final name = remoteAccess.activityDeviceName;
    final previous = _activityDeviceName;
    _activityDeviceName = name;
    if (previous == null || name == null || previous == name) return;
    final client = _deviceActivityClient;
    final auth = session;
    if (client == null || auth == null || !identical(api, client)) return;
    final pending = _deviceActivityReport;
    unawaited(() async {
      // After a report still in flight, so the new name is the last one.
      await pending;
      if (!identical(_deviceActivityClient, client)) return;
      await _reportDeviceActivity(client, auth, rename: true);
    }());
  }

  void _stopDeviceActivity() {
    _deviceActivityTimer?.cancel();
    _deviceActivityTimer = null;
    _deviceActivityClient = null;
    _deviceActivityReport = null;
  }

  late final _hintDispatcher = SyncHintDispatcher(
    inWorkspace: () => authenticated && stage == ClientStage.workspace,
    isLocked: () => workspaceLocked,
    membershipBusy: () => vaultMembershipBusy || _vaultMembershipChangeActive,
    pendingInvitation: () => _vaultInvitationAcceptanceCompletion?.future,
    requireUnlock: () {
      syncStatus = 'unlock_required';
      errorMessage = currentL10n.vaultMembershipChangedUnlockToVerify;
      _automaticSync.stop();
      notifyListeners();
    },
    reloadMembership: _reloadVaultsForMembershipHint,
    restartSubscriptions: () {
      _startSyncHints();
      _startVaultPresenceHeartbeats();
    },
    requestSync: _automaticSync.hintReceived,
    onReplayError: (error) {
      _traceSafeTeamLifecycle('rotation.hint_replay.error', error);
      if (!authenticated || stage != ClientStage.workspace) return;
      syncStatus = error is ApiException
          ? error.code.toLowerCase()
          : 'retry_wait';
      errorMessage = friendlyError(error);
      notifyListeners();
    },
  );

  Future<void> _handleSyncHint(SyncHint hint) => _hintDispatcher.handle(hint);

  /// Lists the account's Vaults again after a membership change made here,
  /// the way a change from another device is; the selected Vault stays.
  Future<void> refreshVaultMemberships() => _reloadVaultsForMembershipHint();

  @visibleForTesting
  Future<void> reloadVaultsForTesting() => _reloadVaultsForMembershipHint();

  @visibleForTesting
  Future<void> loadVaultsForTesting() {
    final auth = session;
    if (auth == null) {
      return Future<void>.error(StateError(currentL10n.noAuthenticatedSession));
    }
    return _loadVaults(auth);
  }

  @visibleForTesting
  Future<void> activateConfiguredServerForTesting(
    ApiClient candidate,
    InstanceInfo candidateInfo,
  ) => _activateConfiguredServer(candidate, candidateInfo);

  @visibleForTesting
  Future<void> handleSyncHintForTesting(SyncHint hint) => _handleSyncHint(hint);

  @visibleForTesting
  Future<void> restoreMobilePushRegistrationForTesting() =>
      _mobilePush.restore();

  @visibleForTesting
  bool get membershipRefreshActiveForTesting => _membershipRefreshActive;

  @visibleForTesting
  Uint8List? vaultKeyForTesting(String vaultId) => _vaultKeys[vaultId];

  @visibleForTesting
  Future<void>? get deferredSyncHintReplayForTesting =>
      _hintDispatcher.lastReplay;

  Future<void> _reloadVaultsForMembershipHint() async {
    if (_controllerDisposed) return;
    // Member rotation performs its own direct reload after commit. A wrapper
    // refresh during the operation could read one side of the signed control
    // plane before commit and the other side after commit.
    if (vaultMembershipBusy || _vaultMembershipChangeActive) return;
    final pending = _membershipRefreshFuture;
    if (pending != null) return pending;
    final reload = _reloadVaultsForMembershipHintInternal();
    _membershipRefreshFuture = reload;
    _membershipRefreshActive = true;
    _knownHostDecisionGeneration++;
    notifyListeners();
    try {
      await reload;
    } finally {
      if (identical(_membershipRefreshFuture, reload)) {
        _membershipRefreshFuture = null;
      }
      _membershipRefreshActive = false;
      _passes.cancelFollowUp();
      if (!_controllerDisposed) notifyListeners();
    }
  }

  Future<void> _reloadVaultsForMembershipHintInternal() async {
    _traceSafeTeamLifecycle('reload.wait.start');
    await _waitForSyncAndRecovery();
    _traceSafeTeamLifecycle('reload.wait.done');
    await _waitForArchiveOperations();
    final auth = session;
    if (auth == null) return;
    final previousIdentity = identity;
    final previousApi = api;
    final previousBase = api?.baseUrl;
    final previousUsername = _authenticatedUsername;
    final previousAuthContextGeneration = _authContextGeneration;
    final expectedLoadGeneration = _vaultLoadGeneration + 1;
    bool loadScopeIsCurrent() =>
        !_controllerDisposed &&
        _vaultLoadGeneration == expectedLoadGeneration &&
        _authContextGeneration == previousAuthContextGeneration &&
        session?.accountId == auth.accountId &&
        session?.deviceId == auth.deviceId &&
        identical(identity, previousIdentity) &&
        identical(api, previousApi);
    final previousActive = activeVault;
    final previousVaultKeys = Map<String, Uint8List>.from(_vaultKeys);
    final previousEpochKeys = <String, Map<String, Uint8List>>{
      for (final entry in _vaultEpochKeys.entries)
        entry.key: Map<String, Uint8List>.from(entry.value),
    };
    try {
      _traceSafeTeamLifecycle('reload.load.start');
      // The selected Vault stays selected while the list loads. Without the
      // preference the load selected the first listed Vault until this
      // method put the previous one back, and everything that follows the
      // selection (open tabs' splits, file tabs, a reconnect finishing
      // meanwhile) saw a Vault change in between.
      await _loadVaults(auth, preferredVaultId: previousActive?.id);
      _traceSafeTeamLifecycle('reload.load.done');
      if (!loadScopeIsCurrent()) return;
    } on _VaultLoadSuperseded {
      _traceSafeTeamLifecycle('reload.load.superseded');
      return;
    } on ApiException {
      _traceSafeTeamLifecycle('reload.load.api_error');
      if (!loadScopeIsCurrent()) return;
      rethrow;
    } on ApiTransportException {
      _traceSafeTeamLifecycle('reload.load.transport_error');
      if (!loadScopeIsCurrent()) return;
      rethrow;
    } on SyncReadTransportUnavailableException {
      _traceSafeTeamLifecycle('reload.load.offline_error');
      if (!loadScopeIsCurrent()) return;
      rethrow;
    } on http.ClientException {
      _traceSafeTeamLifecycle('reload.load.transport_error');
      if (!loadScopeIsCurrent()) return;
      rethrow;
    } on TimeoutException {
      _traceSafeTeamLifecycle('reload.load.timeout');
      if (!loadScopeIsCurrent()) return;
      rethrow;
    } catch (error) {
      _traceSafeTeamLifecycle('reload.load.trust_error', error);
      if (!loadScopeIsCurrent()) return;
      // A malformed membership chain or no remaining accessible Vault is a
      // trust-boundary failure. Lock this client instead of continuing with
      // stale permissions or stale decryption keys.
      final cleared = await _clearLocalAuthenticatedState(
        expectedSession: auth,
        expectedApi: previousApi,
        expectedBase: previousBase,
        expectedUsername: previousUsername,
      );
      if (!cleared) return;
      rethrow;
    }

    final loadedIds = _vaultDescriptors.map((item) => item.id).toSet();
    if (previousActive != null && loadedIds.contains(previousActive.id)) {
      activeVault = _vaultDescriptors.firstWhere(
        (item) => item.id == previousActive.id,
      );
    }
    _knownNames.removeWhere((vaultId, _) => !loadedIds.contains(vaultId));

    _traceSafeTeamLifecycle('reload.repository.start');
    await _buildRepository();
    _traceSafeTeamLifecycle('reload.repository.done');
    final recoveryRefresh = _recoverySyncFuture;
    if (recoveryRefresh != null) {
      _traceSafeTeamLifecycle('reload.recovery.start');
      await recoveryRefresh;
      _traceSafeTeamLifecycle('reload.recovery.done');
    }
    final heldBuffers = <Uint8List>{
      ..._vaultKeys.values,
      for (final versions in _vaultEpochKeys.values) ...versions.values,
    };
    final oldBuffers = <Uint8List>{
      ...previousVaultKeys.values,
      for (final versions in previousEpochKeys.values) ...versions.values,
    };
    for (final key in oldBuffers) {
      if (!heldBuffers.contains(key)) key.fillRange(0, key.length, 0);
    }
    _repository?.authorizeStaleOutboxRewrapAfterMembershipRefresh();
    final stagedWorkspaceIdBeforeRefresh = activeSavedWorkspaceId;
    final stagedWorkspaceSelectionGeneration =
        _stagedWorkspaceSelectionGeneration;
    final stagedPaneTabIdsBeforeRefresh = stagedWorkspaceIdBeforeRefresh == null
        ? const <String, String>{}
        : Map<String, String>.of(
            _workspacePaneTerminalTabIds[stagedWorkspaceIdBeforeRefresh] ??
                const <String, String>{},
          );
    // The projection reset drops the selected host; the reload below brings
    // the same Vault's records back, so the selection follows the host id.
    final selectedHostIdBeforeRefresh = selectedHost?.id;
    _clearVaultWorkspaceProjection(preserveSyncStatus: true);
    if (activeVault == null) {
      unawaited(_cacheOfflineHosts());
    } else {
      _traceSafeTeamLifecycle('reload.records.start');
      await reloadRecords();
      _traceSafeTeamLifecycle('reload.records.done');
      if (selectedHost == null &&
          selectedHostIdBeforeRefresh != null &&
          previousActive != null &&
          activeVault?.id == previousActive.id) {
        selectedHost = hosts
            .where((host) => host.id == selectedHostIdBeforeRefresh)
            .firstOrNull;
      }
      _restoreStagedWorkspaceAfterMembershipRefresh(
        workspaceId: stagedWorkspaceIdBeforeRefresh,
        paneTabIds: stagedPaneTabIdsBeforeRefresh,
        selectionGeneration: stagedWorkspaceSelectionGeneration,
        previousVaultId: previousActive?.id,
      );
      _traceSafeTeamLifecycle('reload.status.start');
      await refreshSyncStatus(keepStatus: syncStatus == 'syncing');
      _traceSafeTeamLifecycle('reload.status.done');
    }
    _resetAuditState();
    if (page == WorkspacePage.audit) await loadAudit();
    if (page == WorkspacePage.devices && activeVault != null) {
      // Membership reload replaces the active Vault projection and clears
      // its device roster. Keep the Devices page's Vault-scoped readiness
      // view current after the replacement has finished.
      await refreshVaultDeviceRows(background: true);
    }
  }

  void _restoreStagedWorkspaceAfterMembershipRefresh({
    required String? workspaceId,
    required Map<String, String> paneTabIds,
    required int selectionGeneration,
    required String? previousVaultId,
  }) {
    if (workspaceId == null ||
        previousVaultId == null ||
        activeVault?.id != previousVaultId ||
        _stagedWorkspaceSelectionGeneration != selectionGeneration ||
        (activeSavedWorkspaceId != null &&
            activeSavedWorkspaceId != workspaceId)) {
      return;
    }
    final workspace = savedWorkspaces
        .where((item) => item.id == workspaceId)
        .firstOrNull;
    if (workspace == null) return;

    // Membership refresh replaces the encrypted Vault projection, but it
    // does not close already-authenticated SSH tabs. Rebind only the exact
    // pane IDs and still-open tab IDs from that in-memory runtime mapping;
    // never infer a replacement by Host label or endpoint.
    final paneHostIds = {
      for (final pane in workspace.panes) pane.paneId: pane.hostId,
    };
    final currentBindings =
        _workspacePaneTerminalTabIds[workspaceId] ?? const <String, String>{};
    final candidateBindings = <String, String>{
      ...paneTabIds,
      ...currentBindings,
    };
    final validBindings = <String, String>{};
    for (final entry in candidateBindings.entries) {
      if (paneHostIds[entry.key] == null) continue;
      final tab = _terminalTabs[entry.value];
      if (tab == null || tab.closed || tab.host?.id != paneHostIds[entry.key]) {
        continue;
      }
      validBindings[entry.key] = entry.value;
    }
    activeSavedWorkspaceId = workspaceId;
    if (validBindings.isEmpty) {
      _workspacePaneTerminalTabIds.remove(workspaceId);
    } else {
      _workspacePaneTerminalTabIds[workspaceId] = validBindings;
    }
  }

  Future<void> _waitForSyncAndRecovery() async {
    while (true) {
      final recovery = _snapshotRecoveryFuture;
      if (recovery != null) {
        await recovery;
        continue;
      }
      if (syncing) {
        final currentSync = _passes.activeCompletion;
        if (currentSync != null) {
          await currentSync;
        } else {
          await Future<void>.delayed(const Duration(milliseconds: 1));
        }
        continue;
      }
      // A Vault switch releases the controller's selected-sync gate before
      // the old repository's network operation necessarily finishes. Key
      // replacement and account cleanup must also wait for those retired
      // operations, which still hold references to the source key buffers.
      await _waitForRetiredRepositoryDrains();
      if (!syncing && _retiredRepositoryDrains.isEmpty) return;
    }
  }

  void _beginArchiveOperation() {
    archiveBusy = true;
    _archiveOperationDrained = Completer<void>();
  }

  void _endArchiveOperation() {
    archiveBusy = false;
    final drained = _archiveOperationDrained;
    _archiveOperationDrained = null;
    if (drained != null && !drained.isCompleted) drained.complete();
  }

  Future<void> _waitForArchiveOperations() async {
    while (archiveBusy) {
      final pendingArchive = _archiveOperationDrained?.future;
      if (pendingArchive != null) {
        await pendingArchive;
      } else {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
    }
  }

  Future<SessionSnapshotRead> _readSharedSessionCredentials() {
    final base = api?.baseUrl;
    final username = _authenticatedUsername;
    final current = session;
    if (base == null || username == null || current == null) {
      return Future<SessionSnapshotRead>.value(
        const SessionSnapshotRead.missing(),
      );
    }
    return secureStore.readSessionSnapshot(base, username, current.deviceId);
  }

  SessionScope? _currentSessionScope() {
    final base = api?.baseUrl;
    final current = session;
    if (base == null || current == null) return null;
    return SessionScope(
      serverNamespace: secureStorageNamespace(base),
      accountId: current.accountId,
      deviceId: current.deviceId,
    );
  }

  void _signalSessionUpdate(
    String baseUrl,
    SessionCredentials credentials,
    SessionUpdateKind kind,
  ) {
    _sessionUpdateNotifier.signal(
      SessionUpdateEvent(
        scope: SessionScope(
          serverNamespace: secureStorageNamespace(baseUrl),
          accountId: credentials.accountId,
          deviceId: credentials.deviceId,
        ),
        kind: kind,
      ),
    );
  }

  void _handleRemoteSessionEnd({
    required bool removed,
    required SessionCredentials expectedCredentials,
  }) {
    final current = session;
    final client = api;
    final base = client?.baseUrl;
    final username = _authenticatedUsername;
    if (current == null ||
        client == null ||
        base == null ||
        username == null ||
        current.accountId != expectedCredentials.accountId ||
        current.deviceId != expectedCredentials.deviceId ||
        current.accessToken != expectedCredentials.accessToken ||
        current.refreshToken != expectedCredentials.refreshToken) {
      return;
    }
    unawaited(() async {
      final cleared = await _clearLocalAuthenticatedState(
        signalRemoved: false,
        expectedSession: current,
        expectedApi: client,
        expectedBase: base,
        expectedUsername: username,
      );
      if (!cleared) return;
      noticeMessage = removed
          ? currentL10n.thisSessionWasSignedOutIn
          : currentL10n.thisSessionsRefreshTokenStateCant;
      notifyListeners();
    }());
  }

  SessionCredentials _sessionCredentialsFor(AuthSession auth) =>
      _sessionRefresh.credentialsFor(auth);

  Future<void> _saveSessionCredentials(
    String baseUrl,
    String username,
    AuthSession auth,
  ) => _sessionRefresh.save(baseUrl, username, auth);

  @visibleForTesting
  Future<bool> refreshSessionForTesting() => _refreshSessionForSyncHint();

  Future<bool> _refreshSessionForSyncHint({
    bool duringUnlock = false,
    bool force = true,
  }) {
    if (_lockedReceive.unlocking && !duringUnlock) {
      return Future<bool>.value(false);
    }
    return _sessionRefresh.refresh(force: force);
  }

  Future<void> recoverFromSnapshot() =>
      _startSnapshotRecovery(duringSync: false);

  Future<void> _startSnapshotRecovery({required bool duringSync}) {
    final existing = _snapshotRecoveryFuture;
    if (existing != null) return existing;
    final membershipRefresh = _membershipRefreshFuture;
    if (membershipRefresh != null) {
      final scope = _syncNowScope();
      final selectionRequest = _vaultSelectionRequestGeneration;
      return membershipRefresh.then((_) async {
        if (!_controllerDisposed &&
            scope == _syncNowScope() &&
            selectionRequest == _vaultSelectionRequestGeneration) {
          await _startSnapshotRecovery(duringSync: duringSync);
        }
      });
    }
    final recovery = _recoverFromSnapshot(duringSync: duringSync);
    _snapshotRecoveryFuture = recovery;
    return recovery.whenComplete(() {
      if (identical(_snapshotRecoveryFuture, recovery)) {
        _snapshotRecoveryFuture = null;
      }
    });
  }

  VaultArchiveContext _currentArchiveContext() {
    final vault = activeVault;
    final device = identity;
    final profile = account;
    final info = instance;
    if (vault == null || device == null || profile == null || info == null) {
      throw StateError(currentL10n.signInAndUnlockTheTarget);
    }
    return VaultArchiveContext(
      instanceId: info.instanceId,
      serverSpaceId: info.serverSpaceId,
      accountId: profile.accountId,
      device: device,
      vault: vault,
      epochKeysByVersion:
          _vaultEpochKeys[vault.id] ?? const <String, Uint8List>{},
    );
  }

  PortableVaultArchiveService _portableArchiveService() =>
      PortableVaultArchiveService(
        sodium: sodium,
        api: _requireApi(),
        database: database,
        crypto: crypto,
      );

  Future<bool> exportPortableVaultArchive(String exportPassword) async {
    if (archiveBusy ||
        syncing ||
        snapshotRecoveryActive ||
        _membershipRefreshActive ||
        _vaultMembershipChangeActive) {
      throw StateError(currentL10n.waitForTheCurrentSyncOr);
    }
    _beginArchiveOperation();
    archiveFailurePhase = null;
    archiveProgress = currentL10n.preparingExport;
    notifyListeners();
    Uint8List? bytes;
    try {
      final context = _currentArchiveContext();
      bytes = await _portableArchiveService().exportArchive(
        context: context,
        exportPassword: exportPassword,
        onProgress: (value) {
          archiveProgress = value;
          notifyListeners();
        },
      );
      return await saveAttachmentFile(
        fileName: 'atermius-${context.vault.id}.atvlt',
        mediaType: 'application/octet-stream',
        bytes: bytes,
      );
    } catch (error) {
      errorMessage = friendlyError(error);
      rethrow;
    } finally {
      bytes?.fillRange(0, bytes.length, 0);
      _endArchiveOperation();
      archiveProgress = null;
      notifyListeners();
    }
  }

  Future<StagedVaultArchive> stagePortableVaultArchive({
    required Uint8List container,
    required String exportPassword,
  }) async {
    if (archiveBusy ||
        syncing ||
        snapshotRecoveryActive ||
        _membershipRefreshActive ||
        _vaultMembershipChangeActive) {
      throw StateError(currentL10n.waitForTheCurrentSyncOr);
    }
    _beginArchiveOperation();
    archiveFailurePhase = null;
    archiveProgress = currentL10n.preparingVerification;
    var lastArchivePhase = archiveProgress!;
    notifyListeners();
    try {
      return await _portableArchiveService().stageImport(
        container: container,
        exportPassword: exportPassword,
        target: _currentArchiveContext(),
        onProgress: (value) {
          lastArchivePhase = value;
          archiveProgress = value;
          notifyListeners();
        },
      );
    } catch (error) {
      archiveFailurePhase = lastArchivePhase;
      errorMessage = friendlyError(error);
      rethrow;
    } finally {
      _endArchiveOperation();
      archiveProgress = null;
      notifyListeners();
    }
  }

  Future<void> applyPortableVaultArchive(StagedVaultArchive staged) async {
    final vault = activeVault;
    if (vault == null ||
        staged.vaultId != vault.id ||
        staged.serverSpaceId != instance?.serverSpaceId) {
      staged.dispose();
      throw StateError(currentL10n.theArchiveNoLongerCorrespondsTo);
    }
    if (archiveBusy ||
        syncing ||
        snapshotRecoveryActive ||
        _membershipRefreshActive ||
        _vaultMembershipChangeActive) {
      staged.dispose();
      throw StateError(currentL10n.waitForTheCurrentSyncOr);
    }
    final keys = _vaultEpochKeys.putIfAbsent(vault.id, () => {});
    for (final entry in staged.epochKeysByVersion.entries) {
      final existing = keys[entry.key];
      if (existing != null && !_sameArchiveBytes(existing, entry.value)) {
        staged.dispose();
        throw StateError(currentL10n.theKeyKeyInTheArchive(entry.key));
      }
    }
    _beginArchiveOperation();
    archiveProgress = currentL10n.uploadMissingEncryptedObjectsAndRestore;
    _automaticSync.stop();
    notifyListeners();
    try {
      await _portableArchiveService().applyStage(
        staged,
        instanceId: _requireRepository().instanceId,
      );
      mergeArchiveEpochKeys(current: keys, imported: staged.epochKeysByVersion);
      final activeKeyName =
          '${vault.activeKeyEpoch}:${vault.membershipVersion}';
      final currentKey =
          keys[activeKeyName] ??
          keys.entries
              .where(
                (entry) => entry.key.startsWith('${vault.activeKeyEpoch}:'),
              )
              .map((entry) => entry.value)
              .firstOrNull;
      if (currentKey != null) {
        _vaultKeys.putIfAbsent(vault.id, () => Uint8List.fromList(currentKey));
      }
      await _buildRepository();
      await reloadRecords();
      await refreshSyncStatus();
      _setNotice(currentL10n.theArchiveWasVerifiedAndRestored);
    } catch (error) {
      errorMessage = friendlyError(error);
      rethrow;
    } finally {
      staged.dispose();
      _endArchiveOperation();
      archiveProgress = null;
      _automaticSync.start();
      notifyListeners();
    }
  }

  void _adoptRecoveredGeneration(String generation) {
    final current = instance;
    if (current == null || current.generation == generation) return;
    instance = InstanceInfo(
      instanceId: current.instanceId,
      serverSpaceId: current.serverSpaceId,
      generation: generation,
      protocolVersion: current.protocolVersion,
      setupRequired: current.setupRequired,
      capabilities: current.capabilities,
      restoreRetentionDays: current.restoreRetentionDays,
      limits: current.limits,
      signingPublicKey: current.signingPublicKey,
      signingKeyTransitions: current.signingKeyTransitions,
      credentialVisibilityDefault: current.credentialVisibilityDefault,
    );
  }

  Future<void> _recoverFromSnapshot({required bool duringSync}) async {
    final repository = _repository;
    if (repository == null ||
        repository.vaultId != activeVault?.id ||
        workspaceLocked ||
        databaseRecoveryRequired ||
        vaultMembershipBusy ||
        _vaultMembershipChangeActive) {
      errorMessage = currentL10n.unlockTheVaultFirst2;
      notifyListeners();
      return;
    }
    final selectionGeneration = _vaultSelectionGeneration;
    final authGeneration = _authContextGeneration;
    bool scopeIsCurrent() =>
        !_controllerDisposed &&
        identical(_repository, repository) &&
        selectionGeneration == _vaultSelectionGeneration &&
        authGeneration == _authContextGeneration;
    final requiredForSync = duringSync ||
        const {
          'resnapshot_required',
          'snapshot_too_large',
          'redaction_restore_conflict',
        }.contains(syncStatus);
    // A sync pass already owns the gate. Restarting its coordinator here
    // would queue another pass immediately, including after a failed rebuild.
    if (!duringSync) _automaticSync.stop();
    snapshotRecoveryActive = true;
    _knownHostDecisionGeneration++;
    syncStatus = 'snapshot_recovering';
    errorMessage = null;
    notifyListeners();
    try {
      final result = await repository.recoverFromSnapshot(
        requiredForSync: requiredForSync,
      );
      if (!scopeIsCurrent()) return;
      final recoveredGeneration = result.serverGeneration;
      if (recoveredGeneration != null) {
        _adoptRecoveredGeneration(recoveredGeneration);
      }
      _passes.clearSnapshotBlock();
      _offlineScope = null;
      syncStatus = result.status;
      pendingCount = result.pendingCount;
      receivedCount = result.receivedCount;
      conflictCount = result.conflictCount;
      await reloadRecords();
      if (!scopeIsCurrent()) return;
      await refreshSyncStatus(keepStatus: true);
      if (!duringSync && scopeIsCurrent()) {
        _setNotice(
          unavailableRecordCount > 0
              ? currentL10n.unavailablerecordcountEncryptedRecordSCouldNot(
                  unavailableRecordCount,
                )
              : result.status == 'idle'
              ? currentL10n.snapshotRestoreCompleteReceivedcountRecordsVerified(
                  result.receivedCount,
                )
              : currentL10n.theSnapshotWasRestoredSafelySome,
        );
      }
    } catch (error) {
      if (!scopeIsCurrent()) return;
      if (repository.lastRecoveryCommitted) {
        // A later push or catch-up error does not undo the installed
        // checkpoint. A rebuilt repository must use its verified generation.
        _adoptRecoveredGeneration(repository.serverGeneration);
      }
      final retryable = error is ApiException && error.isRetryable;
      if (error is SnapshotRedactionResurrectionException) {
        syncStatus = 'redaction_restore_conflict';
      } else if (error is SnapshotBootstrapLimitException) {
        syncStatus = requiredForSync ? 'snapshot_too_large' : 'retry_wait';
      } else {
        syncStatus = switch (error) {
          ApiException(statusCode: 401) => 'auth_required',
          ApiException(code: 'DEVICE_REVOKED' || 'VAULT_ACCESS_REVOKED') =>
            'revoked',
          ApiException(code: 'VAULT_DELETION_PENDING') => 'deletion_pending',
          _ when isConnectionFailure(error) => _syncFailureStatus(error),
          _ when retryable ||
              repository.lastRecoveryCommitted ||
              !requiredForSync => 'retry_wait',
          _ => 'resnapshot_required',
        };
      }
      if (syncStatus == 'resnapshot_required' ||
          syncStatus == 'redaction_restore_conflict') {
        // Leave deliberate retries available without repeatedly downloading
        // a snapshot that this Vault could not verify or activate.
        _passes.blockAutomaticSnapshot(
          selectionGeneration,
          repository.serverGeneration,
        );
      }
      errorMessage = duringSync ? null : friendlyError(error);
      try {
        await refreshSyncStatus(keepStatus: true);
      } catch (_) {
        // The primary verification/network error remains visible.
      }
    } finally {
      snapshotRecoveryActive = false;
      if (scopeIsCurrent()) {
        if (syncStatus == 'snapshot_too_large' ||
            syncStatus == 'redaction_restore_conflict') {
          _automaticSync.stop();
        } else if (!duringSync) {
          _automaticSync.start();
        }
        notifyListeners();
      }
    }
  }

  /// Refreshes the active UI projection from the local database for one Vault.
  ///
  /// The Web outbox is shared by same-origin tabs through IndexedDB, so a
  /// controller's cached count may be stale even when this instance received
  /// no notification for the other tab's write.
  Future<int> refreshPendingCountForVault(String vaultId) async {
    final repository = _repository;
    final nextPendingCount = repository?.vaultId == vaultId
        ? await database.countPending(
            vaultId,
            instanceId: repository!.instanceId,
            serverSpaceId: repository.serverSpaceId,
          )
        : 0;
    if (activeVault?.id == vaultId && pendingCount != nextPendingCount) {
      pendingCount = nextPendingCount;
      notifyListeners();
    }
    return nextPendingCount;
  }

  Future<void> refreshSyncStatus({bool keepStatus = false}) async {
    final vault = activeVault;
    if (vault == null) return;
    final vaultId = vault.id;
    final repository = _repository;
    final nextPendingCount = repository?.vaultId == vaultId
        ? await database.countPending(
            vaultId,
            instanceId: repository!.instanceId,
            serverSpaceId: repository.serverSpaceId,
          )
        : 0;
    final everyFeedItem =
        await repository?.loadConflictFeedReviewItems() ??
        const <ConflictFeedReviewItem>[];
    final everyLocalRow = repository?.vaultId == vaultId
        ? await database.openConflicts(
            vaultId,
            instanceId: repository!.instanceId,
            serverSpaceId: repository.serverSpaceId,
          )
        : const <ConflictBranche>[];
    // Conflicting open-workspace snapshots are settled here, not by the user.
    final loadedFeedItems = everyFeedItem
        .where((item) => !_carriesOpenWorkspace(item.recordId))
        .toList(growable: false);
    final localRows = everyLocalRow
        .where((item) => !_carriesOpenWorkspace(item.recordId))
        .toList(growable: false);
    if (repository != null &&
        (everyLocalRow.length != localRows.length ||
            everyFeedItem.length != loadedFeedItems.length)) {
      final local = everyLocalRow
          .where((item) => _carriesOpenWorkspace(item.recordId))
          .map((item) => item.conflictId)
          .toSet();
      unawaited(
        _settleOpenWorkspaceConflicts(
          repository,
          local: local,
          feed: everyFeedItem
              .where(
                (item) =>
                    _carriesOpenWorkspace(item.recordId) &&
                    !item.isTerminal &&
                    !local.contains(item.conflictId),
              )
              .map((item) => item.conflictId),
        ),
      );
    }
    final projection = projectConflictReviewItems(
      localOpenConflictRecords: {
        for (final item in localRows) item.conflictId: item.recordId,
      },
      feedItems: loadedFeedItems,
    );
    final nextOpenConflicts = localRows
        .where((item) => projection.localConflictIds.contains(item.conflictId))
        .map(
          (item) => {
            'conflict_id': item.conflictId,
            'record_id': item.recordId,
            'kind': item.kind,
            'created_at': item.createdAt,
            'branch_envelope': jsonDecode(item.branchEnvelopeJson),
            'remote_envelope': jsonDecode(item.remoteEnvelopeJson),
            if (item.redactionProofJson != null)
              'redaction_proof': jsonDecode(item.redactionProofJson!),
          },
        )
        .toList(growable: false);
    final checkpoint = repository?.vaultId == vaultId
        ? await database.checkpoint(
            vaultId,
            instanceId: repository!.instanceId,
            serverSpaceId: repository.serverSpaceId,
          )
        : null;
    if (activeVault?.id != vaultId || !identical(repository, _repository)) {
      return;
    }
    _allFeedConflictItems = loadedFeedItems;
    feedConflictItems = projection.feedItems;
    openConflicts = nextOpenConflicts;
    pendingCount = nextPendingCount;
    conflictCount = openConflicts.length;
    lastSuccessfulSyncAt = checkpoint?.lastSuccessAt == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(
            checkpoint!.lastSuccessAt!,
            isUtc: true,
          );
    syncCheckpointServerGeneration = checkpoint?.serverGeneration;
    if (!keepStatus) {
      syncStatus =
          checkpoint?.syncStatus ?? (pendingCount > 0 ? 'pending' : 'idle');
    }
    notifyListeners();
  }

  Future<void> _loadConflictSummaries() async => refreshSyncStatus();

  Future<void> resolveConflict(
    String conflictId, {
    required bool keepLocal,
  }) async {
    _assertEditsAllowed(requireWritableVault: true);
    await _requireRepository().resolveConflictBranch(
      conflictId: conflictId,
      keepLocal: keepLocal,
    );
    await synchronize();
  }

  Future<bool> isPasswordCredentialMergeEligible({
    required String conflictId,
  }) async {
    if (activeVault == null || _repository == null) return false;
    return _repository!.isPasswordCredentialMergeEligible(
      conflictId: conflictId,
    );
  }

  Future<CredentialConflictMergePreview?> loadCredentialConflictMergePreview({
    required String conflictId,
  }) async {
    if (activeVault == null || _repository == null) return null;
    return _repository!.loadCredentialConflictMergePreview(
      conflictId: conflictId,
    );
  }

  Future<CredentialConflictMergeOutcome> mergePasswordCredentialConflict({
    required String conflictId,
    required String expectedHeadRevisionId,
    required Map<CredentialConflictMergeField, CredentialConflictMergeBranch>
    choices,
  }) async {
    _assertEditsAllowed(requireWritableVault: true);
    final targetVaultId = activeVault?.id;
    if (targetVaultId == null) {
      throw StateError(currentL10n.selectAVaultBeforeResolvingThis);
    }
    final repository = _requireRepository();
    final outcome = await repository.mergePasswordCredentialConflict(
      conflictId: conflictId,
      expectedHeadRevisionId: expectedHeadRevisionId,
      choices: choices,
    );
    if (activeVault?.id == targetVaultId &&
        identical(_repository, repository)) {
      await reloadRecords();
      await refreshSyncStatus();
      if (outcome.status == CredentialConflictMergeStatus.staged) {
        _automaticSync.scheduleEdit();
      }
    }
    return outcome;
  }

  Future<HostSecurityConflictMergePreview?>
  loadHostSecurityConflictMergePreview({required String conflictId}) async {
    if (activeVault == null || _repository == null) return null;
    return _repository!.loadHostSecurityConflictMergePreview(
      conflictId: conflictId,
    );
  }

  Future<HostSecurityConflictMergeOutcome> mergeHostSecurityConflict({
    required String conflictId,
    required String expectedHeadRevisionId,
    required HostSecurityMergeBranch choice,
  }) async {
    _assertEditsAllowed(requireWritableVault: true);
    final targetVaultId = activeVault?.id;
    if (targetVaultId == null) {
      throw StateError(currentL10n.selectAVaultBeforeResolvingThis2);
    }
    final repository = _requireRepository();
    final outcome = await repository.mergeHostSecurityConflict(
      conflictId: conflictId,
      expectedHeadRevisionId: expectedHeadRevisionId,
      choice: choice,
      validateReferences: (candidate) {
        try {
          final host = HostRecord.fromJson(
            Map<String, dynamic>.from(candidate),
          );
          return host.validate() ?? validateHostReferences(host);
        } on Object {
          return currentL10n.theMergedHostRecordIsInvalid;
        }
      },
    );
    if (activeVault?.id == targetVaultId &&
        identical(_repository, repository)) {
      await reloadRecords();
      await refreshSyncStatus();
    }
    // A membership/control-plane refresh can replace the repository while
    // this staged write is completing. The ciphertext is already durable in
    // the shared Vault database, so run sync against the current repository
    // whenever the user is still on that Vault. synchronize() coalesces with
    // any in-flight controller pass and retries after its post-sync refresh.
    // With automatic sync off the staged ciphertext stays in the outbox until
    // the user runs Sync now or turns automatic sync back on.
    if (activeVault?.id == targetVaultId &&
        outcome.status == HostSecurityMergeStatus.staged &&
        automaticSyncActive) {
      unawaited(_synchronizeAutomatically());
    }
    return outcome;
  }

  Future<void> adoptRemoteConflict(String conflictId) async {
    _assertEditsAllowed(requireWritableVault: true);
    await _requireRepository().adoptRemoteConflict(conflictId);
    await synchronize();
  }

  Future<void> retainCurrentConflictHead(String conflictId) async {
    _assertEditsAllowed(requireWritableVault: true);
    await _requireRepository().retainCurrentConflictHead(conflictId);
    await synchronize();
  }

  Future<String> saveWorkspaceConflictBranchAsNamedCopy({
    required String conflictId,
    required String copyName,
  }) async {
    _assertEditsAllowed(requireWritableVault: true);
    final targetVaultId = activeVault?.id;
    if (targetVaultId == null) throw StateError(currentL10n.chooseAVaultFirst);
    final repository = _requireRepository();
    final copyId = await repository.saveWorkspaceConflictBranchAsNamedCopy(
      conflictId: conflictId,
      copyName: copyName,
    );
    if (activeVault?.id == targetVaultId &&
        identical(_repository, repository)) {
      await reloadRecords();
      await refreshSyncStatus();
      _automaticSync.scheduleEdit();
    }
    return copyId;
  }

  String labelForRecord(String id) {
    for (final host in hosts) {
      if (host.id == id) return host.name;
    }
    for (final credential in credentials) {
      if (credential.id == id) return credential.name;
    }
    for (final snippet in snippets) {
      if (snippet.id == id) return snippet.title;
    }
    for (final workspace in savedWorkspaces) {
      if (workspace.id == id) return workspace.name;
    }
    return id;
  }

  Future<void> refreshDevices({bool background = false}) async {
    try {
      final client = _requireApi();
      final auth = session;
      await _deviceActivityReport;
      if (!identical(api, client) || (auth != null && session == null)) return;
      final rows = await client.devices();
      if (!identical(api, client) ||
          (auth != null &&
              (auth.accountId != session?.accountId ||
                  auth.deviceId != session?.deviceId))) {
        return;
      }
      devices = rows;
      notifyListeners();
    } catch (error) {
      _setError(friendlyError(error));
      if (!background) rethrow;
    }
  }

  /// Refreshes the device directory for the currently selected Vault. This
  /// includes active devices belonging to every active member, unlike the
  /// account-scoped [devices] list. The server remains authoritative for purge
  /// eligibility; these rows are only a signed, client-verified UI projection.
  Future<void> refreshVaultDeviceRows({
    String? vaultId,
    bool background = false,
    bool recoverCurrentDevice = false,
  }) async {
    final selectedVaultId = vaultId ?? activeVault?.id;
    if (selectedVaultId == null || selectedVaultId.isEmpty) {
      vaultDeviceRows = [];
      vaultDeviceRowsVaultId = null;
      vaultDeviceRowsError = null;
      vaultDeviceRowsLoading = false;
      notifyListeners();
      return;
    }

    final requestGeneration = ++_vaultDeviceRowsRequestGeneration;
    if (activeVault?.id == selectedVaultId) {
      vaultDeviceRowsLoading = true;
      vaultDeviceRowsError = null;
      // Do not present an old snapshot as current readiness if this refresh
      // later fails. The purge endpoint remains authoritative, and the UI
      // should fail closed while it cannot refresh the active Vault roster.
      vaultDeviceRows = [];
      vaultDeviceRowsVaultId = selectedVaultId;
      notifyListeners();
    }
    try {
      final client = _requireApi();
      var rows = await client.vaultDevices(selectedVaultId);
      if (recoverCurrentDevice &&
          activeVault?.id == selectedVaultId &&
          await _republishCurrentDeviceRedactionCapabilityIfNeeded(rows)) {
        // The signed report can change only after publication completes. Read
        // the Vault roster again so the readiness result reflects that update.
        rows = await client.vaultDevices(selectedVaultId);
      }
      if (requestGeneration == _vaultDeviceRowsRequestGeneration &&
          activeVault?.id == selectedVaultId) {
        vaultDeviceRows = rows;
        vaultDeviceRowsVaultId = selectedVaultId;
        vaultDeviceRowsError = null;
      }
    } catch (error) {
      if (requestGeneration == _vaultDeviceRowsRequestGeneration &&
          activeVault?.id == selectedVaultId) {
        vaultDeviceRowsError = friendlyError(error);
      }
      if (!background) rethrow;
    } finally {
      if (requestGeneration == _vaultDeviceRowsRequestGeneration &&
          activeVault?.id == selectedVaultId) {
        vaultDeviceRowsLoading = false;
        notifyListeners();
      }
    }
  }

  Future<bool> _republishCurrentDeviceRedactionCapabilityIfNeeded(
    List<Map<String, dynamic>> rows,
  ) async {
    final currentIdentity = identity;
    final currentInstance = instance;
    final client = api;
    final currentAccount = account;
    final accountId = currentAccountId;
    if (currentIdentity == null ||
        currentInstance == null ||
        client == null ||
        accountId == null ||
        !currentInstance.capabilities.contains(
          'device_redaction_capability_reports',
        )) {
      return false;
    }
    if ((currentAccount != null &&
            (currentAccount.accountId != accountId ||
                currentAccount.deviceId != currentIdentity.deviceId)) ||
        (session != null &&
            (session!.accountId != accountId ||
                session!.deviceId != currentIdentity.deviceId))) {
      return false;
    }

    Map<String, dynamic>? currentRow;
    for (final row in rows) {
      if (row['device_id'] == currentIdentity.deviceId &&
          row['user_id'] == accountId) {
        currentRow = row;
        break;
      }
    }
    if (currentRow == null ||
        currentRow['status'] != 'active' ||
        currentRow['membership_status'] != 'active') {
      return false;
    }

    final readiness = DeviceRedactionReadiness.fromVaultDeviceRow(
      currentRow,
      crypto: crypto,
    );
    final canRecover =
        readiness.status == DeviceRedactionReadinessStatus.invalidated ||
        (readiness.status == DeviceRedactionReadinessStatus.missing &&
            currentRow.containsKey('redaction_capability_report'));
    if (!canRecover) return false;

    // Explicit user refresh may bypass the automatic publication cache and
    // retry cooldown. The publisher retains its durable revision floor and
    // advances only after a server revision-conflict response.
    await _publishClientRedactionCapability(
      client: client,
      currentInstance: currentInstance,
      currentAccountId: accountId,
      currentIdentity: currentIdentity,
      force: true,
    );
    return true;
  }

  List<Map<String, dynamic>> get activeVaultDeviceRows =>
      activeVault?.id != null && vaultDeviceRowsVaultId == activeVault?.id
      ? vaultDeviceRows
      : const <Map<String, dynamic>>[];

  void _clearVaultDeviceRows() {
    _vaultDeviceRowsRequestGeneration++;
    vaultDeviceRows = [];
    vaultDeviceRowsVaultId = null;
    vaultDeviceRowsLoading = false;
    vaultDeviceRowsError = null;
  }

  Future<void> refreshVaultMembers({String? vaultId}) async {
    final selectedVaultId = vaultId ?? activeVault?.id;
    if (selectedVaultId == null || selectedVaultId.isEmpty) {
      throw StateError(currentL10n.chooseAVaultFirst);
    }
    final members = await _requireApi().vaultMembers(selectedVaultId);
    if (activeVault?.id == selectedVaultId) {
      vaultMembers = members;
      notifyListeners();
    }
    await refreshVaultPresence(vaultId: selectedVaultId);
  }

  Future<void> refreshVaultPresence({String? vaultId}) async {
    await _refreshVaultPresence(vaultId: vaultId, renewLease: true);
  }

  /// Refreshes only the minimal online-device snapshot, without touching the
  /// Vault member ACL or extending this profile's lease.
  Future<void> refreshVaultPresenceList({String? vaultId}) async {
    await _refreshVaultPresence(vaultId: vaultId, renewLease: false);
  }

  Future<void> _refreshVaultPresence({
    String? vaultId,
    required bool renewLease,
  }) async {
    final selectedVaultId = vaultId ?? activeVault?.id;
    if (selectedVaultId == null || selectedVaultId.isEmpty) {
      throw StateError(currentL10n.chooseAVaultFirst);
    }

    final existingRequest = _vaultPresenceRefreshRequests[selectedVaultId];
    if (existingRequest != null) {
      await existingRequest;
      return;
    }

    final requestGeneration = ++_vaultPresenceRequestGeneration;
    if (activeVault?.id == selectedVaultId) {
      vaultPresenceLoading = true;
      vaultPresenceError = null;
      notifyListeners();
    }

    final request = _fetchVaultPresence(
      selectedVaultId,
      requestGeneration: requestGeneration,
      renewLease: renewLease,
    );
    _vaultPresenceRefreshRequests[selectedVaultId] = request;
    try {
      await request;
    } finally {
      if (identical(_vaultPresenceRefreshRequests[selectedVaultId], request)) {
        _vaultPresenceRefreshRequests.remove(selectedVaultId);
      }
    }
  }

  Future<void> _fetchVaultPresence(
    String vaultId, {
    required int requestGeneration,
    required bool renewLease,
  }) async {
    try {
      if (renewLease && _claimVaultPresenceBeat(vaultId)) {
        try {
          // Members refreshes renew this profile before reading. A recent
          // heartbeat is a fixed 429; its existing lease remains visible, so
          // continue with GET instead of suppressing the member snapshot.
          await _requireApi().heartbeatVaultPresence(vaultId);
        } on ApiException catch (error) {
          if (error.statusCode != 429 ||
              error.code != 'PRESENCE_HEARTBEAT_RATE_LIMITED') {
            rethrow;
          }
        }
      }
      final snapshot = await _requireApi().vaultPresence(vaultId);
      if (requestGeneration == _vaultPresenceRequestGeneration &&
          activeVault?.id == vaultId) {
        vaultPresenceDevices = snapshot.devices;
        vaultPresenceError = null;
      }
    } catch (error) {
      if (requestGeneration == _vaultPresenceRequestGeneration &&
          activeVault?.id == vaultId) {
        vaultPresenceError = friendlyError(error);
      }
    } finally {
      if (requestGeneration == _vaultPresenceRequestGeneration &&
          activeVault?.id == vaultId) {
        vaultPresenceLoading = false;
        notifyListeners();
      }
    }
  }

  void _startVaultPresenceHeartbeats() {
    _vaultPresenceHeartbeatTimer?.cancel();
    _vaultPresenceHeartbeatTimer = null;
    final selectedVaultId = activeVault?.id;
    if (selectedVaultId == null ||
        !authenticated ||
        stage != ClientStage.workspace) {
      return;
    }
    if (_claimVaultPresenceBeat(selectedVaultId)) {
      unawaited(_sendVaultPresenceHeartbeat(selectedVaultId));
    }
    _vaultPresenceHeartbeatTimer = Timer.periodic(
      vaultPresenceHeartbeatIntervalForTesting,
      (_) {
        final currentVaultId = activeVault?.id;
        if (currentVaultId == null ||
            !authenticated ||
            stage != ClientStage.workspace) {
          return;
        }
        _claimVaultPresenceBeat(currentVaultId, force: true);
        unawaited(_sendVaultPresenceHeartbeat(currentVaultId));
      },
    );
  }

  @visibleForTesting
  void startVaultPresenceHeartbeatsForTesting() =>
      _startVaultPresenceHeartbeats();

  @visibleForTesting
  void stopVaultPresenceHeartbeatsForTesting() =>
      _stopVaultPresenceHeartbeats(clearState: true);

  /// Whether a heartbeat for [vaultId] may go out now; records it if so.
  /// The server rejects a second heartbeat of the same session within 5 s.
  bool _claimVaultPresenceBeat(String vaultId, {bool force = false}) {
    final last = _lastVaultPresenceBeat;
    final now = DateTime.now();
    if (!force &&
        last != null &&
        last.vaultId == vaultId &&
        identical(last.session, session) &&
        now.difference(last.at) < const Duration(seconds: 5)) {
      return false;
    }
    _lastVaultPresenceBeat = (vaultId: vaultId, session: session, at: now);
    return true;
  }

  Future<void> _sendVaultPresenceHeartbeat(String vaultId) async {
    try {
      await _requireApi().heartbeatVaultPresence(vaultId);
    } catch (_) {
      // The lease naturally expires after 90 seconds when a client is offline
      // or cannot reach the server; a later heartbeat reestablishes it.
    }
  }

  void _stopVaultPresenceHeartbeats({bool clearState = false}) {
    _vaultPresenceHeartbeatTimer?.cancel();
    _vaultPresenceHeartbeatTimer = null;
    _vaultPresenceRequestGeneration++;
    // Do not let a request from the previous Vault selection satisfy a later
    // refresh if the user switches away and back before that request returns.
    _vaultPresenceRefreshRequests.clear();
    if (clearState) {
      vaultPresenceDevices = [];
      vaultPresenceLoading = false;
      vaultPresenceError = null;
    }
  }

  String exportVaultShareRequest() {
    final currentIdentity = identity;
    final currentAccount = account;
    final currentInstance = instance;
    if (currentIdentity == null ||
        currentAccount == null ||
        currentInstance == null) {
      throw StateError(currentL10n.unlockTheAccountBeforeExportingA);
    }
    return crypto.createVaultShareRequest(
      accountId: currentAccount.accountId,
      instanceId: currentInstance.instanceId,
      identity: currentIdentity,
      name: 'Atermius Web',
    );
  }

  PublicDeviceCard verifyVaultShareRequest(String json) {
    final currentInstance = instance;
    if (currentInstance == null) {
      throw StateError(currentL10n.noServerInstanceIsConfiguredYet);
    }
    return crypto.verifyVaultShareRequest(
      json,
      expectedInstanceId: currentInstance.instanceId,
    );
  }

  Future<Map<String, dynamic>> createVaultInvitation({
    required PublicDeviceCard recipient,
    required String role,
    int expiresInSeconds = 7 * 24 * 3600,
  }) async {
    if (_membershipRefreshActive) await _membershipRefreshSettled();
    _assertEditsAllowed(requireWritableVault: true);
    if (!const {'editor', 'viewer'}.contains(role)) {
      throw FormatException(currentL10n.theInvitationRoleCanOnlyBe);
    }
    final vault = activeVault;
    final currentIdentity = identity;
    final currentAccount = account;
    if (vault == null || currentIdentity == null || currentAccount == null) {
      throw StateError(currentL10n.unlockTheVaultFirst2);
    }
    if (vault.role != 'owner' && !isActingVaultManager(vault)) {
      throw StateError(currentL10n.onlyTheVaultOwnerCanInvite);
    }
    if (recipient.instanceId != instance?.instanceId) {
      throw FormatException(currentL10n.theShareRequestComesFromA);
    }
    // The session and the selection of [vault] this invitation is created
    // for. Checked before the invitation is dispatched and again before its
    // result touches controller state.
    final client = _requireApi();
    final auth = authScopeToken;
    final selection = vaultSelectionToken;
    bool sessionIsCurrent() =>
        !_controllerDisposed &&
        identical(api, client) &&
        authScopeToken == auth &&
        account?.accountId == currentAccount.accountId &&
        identity?.deviceId == currentIdentity.deviceId;
    bool selectionIsCurrent() =>
        sessionIsCurrent() &&
        vaultSelectionToken == selection &&
        activeVault?.id == vault.id;

    // The server requires the active membership version on every new record.
    // Drain local changes before advancing the signed membership chain.
    if (syncing) throw StateError(currentL10n.theCurrentSyncHasntFinishedWait);
    _automaticSync.stop();
    try {
      await synchronize();
      await refreshSyncStatus();
      if (!selectionIsCurrent()) {
        throw const OperationScopeEndedException(serverCommitted: false);
      }
      if (pendingCount != 0) {
        throw StateError(currentL10n.thereAreUncommittedLocalChangesCreate);
      }

      final directory = <String, Map<String, dynamic>>{};
      final signingKeys = <String, Uint8List>{};
      for (final device in [
        ...await client.devices(),
        ...await client.vaultDevices(vault.id),
      ]) {
        final id = device['device_id'] as String?;
        final key = device['signing_public_key'] as String?;
        if (id == null || key == null) continue;
        directory[id] = device;
        signingKeys[id] = decodeBase64Url(key);
      }
      signingKeys[currentIdentity.deviceId] = currentIdentity.signing.publicKey;

      final membershipResponse = await client.membership(vault.id);
      final rawEntries =
          (membershipResponse['manifests'] ??
                  membershipResponse['memberships'] ??
                  membershipResponse['entries'] ??
                  membershipResponse['chain'])
              as List<dynamic>? ??
          const [];
      final entries = rawEntries
          .map((entry) => Map<String, dynamic>.from(entry as Map))
          .toList(growable: false);
      final chain = await crypto.verifyMembershipChain(
        vaultId: vault.id,
        entries: entries,
        signerPublicKeys: signingKeys,
        expectedLatestVersion: int.parse(vault.membershipVersion),
      );
      _validateMembershipOwnerChain(
        vaultId: vault.id,
        chain: chain,
        directory: directory,
      );
      final latest = chain.last;
      final members = (latest.manifest['members'] as List)
          .map((member) => Map<String, Object?>.from(member as Map))
          .toList(growable: true);
      final currentMembers = await client.vaultMembers(vault.id);
      final existingRecipient = currentMembers
          .where((member) => member['user_id'] == recipient.accountId)
          .firstOrNull;
      final targetIndex = members.indexWhere(
        (member) => member['user_id'] == recipient.accountId,
      );
      if (existingRecipient?['state'] == 'active') {
        throw StateError(currentL10n.thisAccountIsAlreadyAnActive);
      }
      final encryptionFingerprint = await cryptography.Sha256().hash(
        recipient.encryptionPublicKey,
      );
      final targetMember = <String, Object?>{
        'user_id': recipient.accountId,
        'role': role,
        'state': 'active',
        'encryption_key_fingerprint': encodeBase64Url(
          encryptionFingerprint.bytes,
        ),
      };
      if (targetIndex >= 0) {
        members[targetIndex] = targetMember;
      } else {
        members.add(targetMember);
      }

      final nextVersion = latest.version + 1;
      final epoch = int.parse(vault.activeKeyEpoch);
      final currentVaultName = _knownNames[vault.id];
      if (currentVaultName == null || currentVaultName.trim().isEmpty) {
        throw StateError(currentL10n.theVaultNameHasntBeenVerified);
      }
      final displayNameEnvelope = await crypto.encryptVaultName(
        vaultId: vault.id,
        vaultKey: _vaultKeys[vault.id]!,
        name: currentVaultName,
      );
      final manifest = <String, Object?>{
        'key_epoch': epoch,
        'display_name_envelope': displayNameEnvelope,
        'members': members,
        'signer_device_id': currentIdentity.deviceId,
      };
      _checkMembershipStep(
        chain: chain,
        manifest: manifest,
        signer: currentIdentity,
        accountId: currentAccount.accountId,
        directory: directory,
      );
      final signedMembership = crypto.createMembershipGrant(
        vaultId: vault.id,
        membershipVersion: nextVersion,
        previousDigest: latest.digest,
        manifest: manifest,
        signer: currentIdentity,
      );
      final keyEnvelope = crypto.createDeviceKeyEnvelope(
        vaultId: vault.id,
        vaultKey: _vaultKeys[vault.id]!,
        keyEpoch: epoch,
        membershipVersion: nextVersion,
        recipientDeviceId: recipient.deviceId,
        recipientEncryptionPublicKey: recipient.encryptionPublicKey,
        signer: currentIdentity,
      )..remove('vault_id');

      if (!selectionIsCurrent()) {
        throw const OperationScopeEndedException(serverCommitted: false);
      }
      final result = await client.invite(vault.id, {
        'role': role,
        'recipient_device_id': recipient.deviceId,
        'recipient_encryption_public_key': encodeBase64Url(
          recipient.encryptionPublicKey,
        ),
        'key_envelope': keyEnvelope,
        'membership': signedMembership,
        'expires_in_seconds': expiresInSeconds,
      });
      if (!selectionIsCurrent()) {
        // The invitation exists on the server, but this session or Vault
        // selection is no longer the one it was created for: do not install
        // its membership state into, or re-select it over, the newer scope.
        // A still-current session reconciles through the regular refresh.
        if (sessionIsCurrent()) unawaited(_reloadVaultsForMembershipHint());
        throw const OperationScopeEndedException(serverCommitted: true);
      }
      final committedVersion =
          (result['membership_version'] as num?)?.toInt() ?? nextVersion;
      if (committedVersion != nextVersion) {
        throw FormatException(currentL10n.theMembershipVersionReturnedByThe);
      }
      final updated = VaultDescriptor(
        id: vault.id,
        role: vault.role,
        activeKeyEpoch: vault.activeKeyEpoch,
        membershipVersion: '$committedVersion',
        encryptedDisplayNameEnvelope: displayNameEnvelope,
        keyEnvelopes: vault.keyEnvelopes,
        status: vault.status,
        requestedAt: vault.requestedAt,
        purgeAfter: vault.purgeAfter,
        canCancel: vault.canCancel,
        canWrite: vault.canWrite,
        adminVisible: vault.adminVisible, // credential-visibility
      );
      // Someone else is now invited: no longer a Vault of this account only.
      _soloOwnedVaultIds.remove(vault.id);
      _vaultActiveMembers[vault.id] = _activeMembers(members);
      _vaultDescriptors = _vaultDescriptors
          .map((item) => item.id == updated.id ? updated : item)
          .toList(growable: false);
      activeVault = updated;
      unawaited(_cacheOfflineHosts());
      await _buildRepository();
      await refreshSyncStatus();
      _setNotice(currentL10n.invitationCreatedGiveTheOneTime);
      return result;
    } finally {
      _automaticSync.start();
    }
  }

  Future<void> changeVaultMemberRole({
    required String userId,
    required String role,
  }) async {
    if (!const {'editor', 'viewer'}.contains(role)) {
      throw FormatException(currentL10n.theMemberRoleCanOnlyBe);
    }
    await _rotateVaultMembership(userId: userId, role: role, revoke: false);
  }

  Future<void> revokeVaultMember(String userId) async {
    await _rotateVaultMembership(userId: userId, revoke: true);
  }

  Future<void> transferVaultOwnership({required String newOwnerUserId}) async {
    await _rotateVaultMembership(
      userId: newOwnerUserId,
      revoke: false,
      transferOwnership: true,
    );
  }

  /// A manager replaces an owner whose account is disabled. The server alone
  /// knows that it is, so every member is told afterwards.
  Future<void> takeOverVault() async {
    final accountId = account?.accountId;
    if (accountId == null) throw StateError(currentL10n.unlockTheVaultFirst2);
    await _rotateVaultMembership(
      userId: accountId,
      revoke: false,
      succession: true,
    );
  }

  /// What the server says about the managers of [vaultId].
  Future<VaultManagersOverview> loadVaultManagers(String vaultId) async =>
      VaultManagersOverview.fromJson(
        await _requireApi().vaultManagers(vaultId),
      );

  /// Appoints or removes a manager: the owner signs the same members at the
  /// same key epoch with only the `manager` flag changed. Throws
  /// [VaultManagerDevicesNotReady] when a member device is too old.
  Future<void> setVaultManager(String userId, bool manager) async {
    if (_membershipRefreshActive || syncing) {
      await _membershipRefreshSettled(andSync: true);
    }
    _assertEditsAllowed(requireWritableVault: true);
    if (vaultMembershipBusy) {
      throw StateError(currentL10n.aVaultMemberChangeIsIn);
    }
    final vault = activeVault;
    final currentIdentity = identity;
    final currentAccount = account;
    if (vault == null || currentIdentity == null || currentAccount == null) {
      throw StateError(currentL10n.unlockTheVaultFirst2);
    }
    if (vault.role != 'owner' || !vaultManagersAvailable) {
      throw StateError(currentL10n.onlyTheVaultOwnerCanManage2);
    }
    if (vault.status != 'active' || !vault.canWrite) {
      throw StateError(currentL10n.thisVaultIsCurrentlyReadOnly);
    }
    if (syncing) {
      throw StateError(currentL10n.theCurrentSyncHasntFinishedWait2);
    }
    vaultMembershipBusy = true;
    _automaticSync.stop();
    notifyListeners();
    var reload = false;
    try {
      await synchronize();
      await refreshSyncStatus();
      if (pendingCount != 0) {
        throw StateError(currentL10n.thereAreUncommittedLocalChangesRotate);
      }
      _vaultMembershipChangeActive = true;
      final client = _requireApi();
      if (manager) {
        final overview = await loadVaultManagers(vault.id);
        if (overview.unreadyDevices.isNotEmpty) {
          throw VaultManagerDevicesNotReady(overview.unreadyDevices);
        }
      }
      final directory = <String, Map<String, dynamic>>{};
      final signerKeys = <String, Uint8List>{};
      for (final device in [
        ...await client.devices(),
        ...await client.vaultDevices(vault.id),
      ]) {
        final id = device['device_id'] as String?;
        final key = device['signing_public_key'] as String?;
        if (id == null || key == null) continue;
        directory[id] = device;
        signerKeys[id] = decodeBase64Url(key);
      }
      signerKeys[currentIdentity.deviceId] = currentIdentity.signing.publicKey;
      final response = await client.membership(vault.id);
      final entries =
          ((response['manifests'] ??
                          response['memberships'] ??
                          response['entries'] ??
                          response['chain'])
                      as List<dynamic>? ??
                  const [])
              .map((item) => Map<String, dynamic>.from(item as Map))
              .toList(growable: false);
      final chain = await crypto.verifyMembershipChain(
        vaultId: vault.id,
        entries: entries,
        signerPublicKeys: signerKeys,
        expectedLatestVersion: int.parse(vault.membershipVersion),
      );
      _validateMembershipOwnerChain(
        vaultId: vault.id,
        chain: chain,
        directory: directory,
      );
      final latest = chain.last;
      var found = false;
      final members = <Map<String, Object?>>[];
      for (final raw in latest.manifest['members'] as List) {
        final member = Map<String, Object?>.from(raw as Map);
        if (member['user_id'] == userId) {
          if ((member['manager'] == true) == manager) return;
          if (member['role'] != 'editor' || member['state'] != 'active') {
            throw StateError(currentL10n.vaultManagerStepRefused);
          }
          found = true;
          if (manager) {
            member['manager'] = true;
          } else {
            member.remove('manager');
          }
        }
        members.add(member);
      }
      if (!found) throw StateError(currentL10n.thisAccountIsntAMemberOf);
      final manifest = Map<String, Object?>.from(latest.manifest)
        ..remove('ownership_transfer')
        ..remove('succession')
        ..['members'] = members
        ..['signer_device_id'] = currentIdentity.deviceId;
      _checkMembershipStep(
        chain: chain,
        manifest: manifest,
        signer: currentIdentity,
        accountId: currentAccount.accountId,
        directory: directory,
      );
      final signed = crypto.createMembershipGrant(
        vaultId: vault.id,
        membershipVersion: latest.version + 1,
        previousDigest: latest.digest,
        manifest: manifest,
        signer: currentIdentity,
      );
      final Map<String, dynamic> result;
      reload = true;
      try {
        result = await client.putVaultManagers(vault.id, {
          'membership': signed,
        });
      } on ApiException catch (error) {
        if (error.code == 'MANAGER_LIMIT') {
          throw StateError(currentL10n.vaultManagerLimit);
        }
        if (error.code == 'MANAGER_NOT_ELIGIBLE') {
          throw StateError(currentL10n.vaultManagerNotEligible);
        }
        if (error.code != 'MANAGER_DEVICES_NOT_READY') rethrow;
        // A device was added or changed since the check above.
        throw VaultManagerDevicesNotReady(
          (await loadVaultManagers(vault.id)).unreadyDevices,
        );
      }
      if (_membershipCounter(result['membership_version']) !=
          latest.version + 1) {
        throw FormatException(currentL10n.theMembershipVersionReturnedByThe);
      }
    } finally {
      try {
        // Also after a failure: the server may have stored the step.
        if (reload) await _reloadVaultsForMembershipHintInternal();
      } finally {
        _vaultMembershipChangeActive = false;
        vaultMembershipBusy = false;
        _automaticSync.start();
        notifyListeners();
      }
    }
  }

  ({String owner, Set<String> managers}) _signedVaultAuthority(
    VerifiedMembership membership,
  ) {
    var owner = '';
    final managers = <String>{};
    for (final member in membership.manifest['members'] as List) {
      if (member is! Map || member['state'] != 'active') continue;
      if (member['role'] == 'owner') owner = '${member['user_id']}';
      if (member['role'] == 'editor' && member['manager'] == true) {
        managers.add('${member['user_id']}');
      }
    }
    return (owner: owner, managers: managers);
  }

  /// Refuses, before anything is sent, a step this or any other client would
  /// refuse to accept.
  void _checkMembershipStep({
    required List<VerifiedMembership> chain,
    required Map<String, Object?> manifest,
    required DeviceIdentity signer,
    required String accountId,
    required Map<String, Map<String, dynamic>> directory,
  }) {
    try {
      validateMembershipChainRules(
        chain: [
          ...chain,
          VerifiedMembership(
            version: chain.last.version + 1,
            digest: '',
            signerDeviceId: signer.deviceId,
            manifest: Map<String, dynamic>.from(manifest),
          ),
        ],
        signerUserId: (deviceId) => deviceId == signer.deviceId
            ? accountId
            : directory[deviceId]?['user_id'] as String?,
      );
    } on MembershipRuleException {
      throw StateError(currentL10n.vaultManagerStepRefused);
    }
  }

  Future<void> _rotateVaultMembership({
    required String userId,
    String? role,
    required bool revoke,
    bool transferOwnership = false,
    bool succession = false,
  }) async {
    if (_membershipRefreshActive || syncing) {
      await _membershipRefreshSettled(andSync: true);
    }
    _assertEditsAllowed(requireWritableVault: true);
    if (vaultMembershipBusy) {
      throw StateError(currentL10n.aVaultMemberChangeIsIn);
    }
    final vault = activeVault;
    final currentIdentity = identity;
    final currentAccount = account;
    if (vault == null || currentIdentity == null || currentAccount == null) {
      throw StateError(currentL10n.unlockTheVaultFirst2);
    }
    // Transfer is the owner's alone, succession a manager's alone.
    final actingManager = isActingVaultManager(vault);
    if (succession
        ? !actingManager
        : vault.role != 'owner' && (transferOwnership || !actingManager)) {
      throw StateError(currentL10n.onlyTheVaultOwnerCanManage2);
    }
    if (vault.status != 'active' || !vault.canWrite) {
      throw StateError(currentL10n.thisVaultIsCurrentlyReadOnly);
    }
    if (!_isCanonicalUuid(userId)) {
      throw FormatException(currentL10n.invalidMemberAccountIdFormat);
    }
    if (!succession && userId == currentAccount.accountId) {
      throw StateError(currentL10n.theCurrentVaultOwnerCantBe);
    }
    if (syncing) {
      throw StateError(currentL10n.theCurrentSyncHasntFinishedWait2);
    }

    vaultMembershipBusy = true;
    _automaticSync.stop();
    notifyListeners();
    Uint8List? nextVaultKey;
    Map<String, Object?>? nextDisplayNameEnvelope;
    String? expectedTargetRole;
    var requestSubmitted = false;
    var originalError = false;
    try {
      _traceSafeTeamLifecycle('rotation.sync.start');
      await synchronize();
      _traceSafeTeamLifecycle('rotation.sync.done');
      await refreshSyncStatus();
      _traceSafeTeamLifecycle('rotation.status.done');
      if (pendingCount != 0) {
        throw StateError(currentL10n.thereAreUncommittedLocalChangesRotate);
      }
      if (syncing) {
        throw StateError(currentL10n.aSyncIsStillRunningThe);
      }
      _vaultMembershipChangeActive = true;
      _knownHostDecisionGeneration++;

      final client = _requireApi();
      _traceSafeTeamLifecycle('rotation.members.before.start');
      final rawMembers = await client.vaultMembers(vault.id);
      _traceSafeTeamLifecycle('rotation.members.before.done');
      final membersByUser = <String, Map<String, dynamic>>{};
      for (final member in rawMembers) {
        final memberId = member['user_id'];
        final memberRole = member['role'];
        final memberState = member['state'];
        if (memberId is! String ||
            !_isCanonicalUuid(memberId) ||
            memberRole is! String ||
            !const {'owner', 'editor', 'viewer'}.contains(memberRole) ||
            memberState is! String ||
            !const {'active', 'invited', 'revoked'}.contains(memberState) ||
            membersByUser.containsKey(memberId)) {
          throw FormatException(currentL10n.theServersVaultMembershipListHas);
        }
        membersByUser[memberId] = member;
      }
      final target = membersByUser[userId];
      if (target == null) {
        throw StateError(currentL10n.thisAccountIsntAMemberOf);
      }
      final targetRole = target['role']! as String;
      final targetState = target['state']! as String;
      if (!succession && targetRole == 'owner') {
        throw StateError(currentL10n.theVaultOwnerCantBeRevoked);
      }
      if (targetState == 'revoked') {
        throw StateError(currentL10n.thisMembersAccessWasRevokedTo);
      }
      if (!revoke && targetState != 'active') {
        throw StateError(currentL10n.theRoleOfAPendingInvitation);
      }
      if (revoke && !const {'editor', 'viewer'}.contains(targetRole)) {
        throw StateError(currentL10n.theCurrentMemberRoleCantBe);
      }
      if (transferOwnership && targetState != 'active') {
        throw StateError(currentL10n.ownershipCanOnlyBeTransferredTo);
      }
      if (!succession &&
          !transferOwnership &&
          !revoke &&
          targetRole == role) {
        return;
      }
      expectedTargetRole = transferOwnership || succession
          ? 'owner'
          : revoke
          ? targetRole
          : role!;

      final allDevices = await client.devices();
      final vaultDevices = await client.vaultDevices(vault.id);
      final directory = <String, Map<String, dynamic>>{};
      final signerKeys = <String, Uint8List>{};
      for (final device in [...allDevices, ...vaultDevices]) {
        final deviceId = device['device_id'];
        final ownerId = device['user_id'];
        final signingText = device['signing_public_key'];
        if (deviceId is! String ||
            !_isCanonicalUuid(deviceId) ||
            ownerId is! String ||
            !_isCanonicalUuid(ownerId) ||
            signingText is! String) {
          throw FormatException(currentL10n.theVaultDeviceDirectoryIsMissing);
        }
        final signingKey = decodeBase64Url(signingText);
        if (signingKey.length != 32) {
          throw FormatException(
            currentL10n.theSigningPublicKeyOfDevice(deviceId),
          );
        }
        final existing = directory[deviceId];
        if (existing != null &&
            (existing['user_id'] != ownerId ||
                existing['signing_public_key'] != signingText ||
                existing['encryption_public_key'] !=
                    device['encryption_public_key'])) {
          throw FormatException(
            currentL10n.thePublicKeysForDeviceDeviceid(deviceId),
          );
        }
        directory[deviceId] = device;
        signerKeys[deviceId] = signingKey;
      }
      signerKeys[currentIdentity.deviceId] = currentIdentity.signing.publicKey;

      final membershipResponse = await client.membership(vault.id);
      final rawEntries =
          (membershipResponse['manifests'] ??
                  membershipResponse['memberships'] ??
                  membershipResponse['entries'] ??
                  membershipResponse['chain'])
              as List<dynamic>? ??
          const [];
      final entries = rawEntries
          .map((item) => Map<String, dynamic>.from(item as Map))
          .toList(growable: false);
      final currentVersion = int.tryParse(vault.membershipVersion);
      final currentEpoch = int.tryParse(vault.activeKeyEpoch);
      if (currentVersion == null || currentEpoch == null) {
        throw FormatException(currentL10n.theVaultsCurrentEpochOrMembership);
      }
      final chain = await crypto.verifyMembershipChain(
        vaultId: vault.id,
        entries: entries,
        signerPublicKeys: signerKeys,
        expectedLatestVersion: currentVersion,
      );
      _validateMembershipOwnerChain(
        vaultId: vault.id,
        chain: chain,
        directory: directory,
      );
      final latest = chain.last;
      final latestEpoch = latest.manifest['key_epoch'];
      if (latestEpoch != currentEpoch) {
        throw FormatException(currentL10n.theVaultsCurrentKeyEpochDoesnt);
      }
      final signedOwner = _signedVaultAuthority(latest).owner;
      var unavailable = const <String>{};
      if (succession) {
        final overview = await loadVaultManagers(vault.id);
        if (!overview.canSucceed) {
          throw StateError(currentL10n.vaultManagerCantTakeOver);
        }
        unavailable = overview.unavailableUserIds;
      }
      final signedMembers = latest.manifest['members'];
      if (signedMembers is! List) {
        throw FormatException(currentL10n.theSignedMembershipListDoesntMatch2);
      }
      final memberEntries = <Map<String, Object?>>[];
      final seenMembers = <String>{};
      for (final raw in signedMembers) {
        if (raw is! Map) {
          throw FormatException(currentL10n.theSignedMembershipEntryHasAn);
        }
        final signedMember = Map<String, Object?>.from(raw);
        final memberId = signedMember['user_id'];
        final memberRole = signedMember['role'];
        final memberState = signedMember['state'];
        if (memberId is! String ||
            memberRole is! String ||
            memberState is! String ||
            !seenMembers.add(memberId)) {
          throw FormatException(
            currentL10n.theSignedMembershipListContainsInvalid,
          );
        }
        // The server no longer lists purged accounts; their entries stay.
        final serverMember = membersByUser[memberId];
        if (serverMember != null &&
            (serverMember['role'] != memberRole ||
                memberState !=
                    (serverMember['state'] == 'revoked'
                        ? 'revoked'
                        : 'active'))) {
          throw FormatException(currentL10n.theSignedMembershipListDoesntMatch);
        }
        if (succession) {
          if (memberId == signedOwner) {
            signedMember['role'] = 'editor';
            signedMember['state'] = 'revoked';
            signedMember.remove('manager');
          } else if (memberId == currentAccount.accountId) {
            signedMember['role'] = 'owner';
            signedMember.remove('manager');
          }
        } else if (memberId == userId) {
          signedMember['role'] = transferOwnership
              ? 'owner'
              : revoke
              ? targetRole
              : role;
          signedMember['state'] = revoke ? 'revoked' : 'active';
          // Only an active editor can stay a Vault manager.
          if (transferOwnership || revoke || role != 'editor') {
            signedMember.remove('manager');
          }
        } else if (transferOwnership && memberId == currentAccount.accountId) {
          signedMember['role'] = 'editor';
          signedMember['state'] = 'active';
        } else if (serverMember == null &&
            !transferOwnership &&
            !actingManager) {
          signedMember['state'] = 'revoked';
          signedMember.remove('manager');
        }
        memberEntries.add(signedMember);
      }
      if (!seenMembers.containsAll(membersByUser.keys)) {
        throw FormatException(currentL10n.theSignedMembershipListIsMissing);
      }

      final nextEpoch = currentEpoch + 1;
      final nextVersion = currentVersion + 1;
      nextVaultKey = crypto.randomBytes(32);
      final currentVaultName = _knownNames[vault.id];
      if (currentVaultName == null || currentVaultName.trim().isEmpty) {
        throw StateError(currentL10n.theVaultNameHasntBeenVerified2);
      }
      nextDisplayNameEnvelope = await crypto.encryptVaultName(
        vaultId: vault.id,
        vaultKey: nextVaultKey,
        name: currentVaultName,
      );
      final nextManifest = Map<String, Object?>.from(latest.manifest)
        ..remove('ownership_transfer')
        ..remove('succession');
      // A manager's step carries only the fields every client allows in it.
      if (actingManager) nextManifest.clear();
      nextManifest
        ..['key_epoch'] = nextEpoch
        ..['display_name_envelope'] = nextDisplayNameEnvelope
        ..['members'] = memberEntries
        ..['signer_device_id'] = currentIdentity.deviceId;
      if (transferOwnership) {
        nextManifest['ownership_transfer'] = {
          'from_user_id': currentAccount.accountId,
          'to_user_id': userId,
        };
      }
      if (succession) {
        nextManifest['succession'] = {
          'from_user_id': signedOwner,
          'to_user_id': currentAccount.accountId,
        };
      }
      _checkMembershipStep(
        chain: chain,
        manifest: nextManifest,
        signer: currentIdentity,
        accountId: currentAccount.accountId,
        directory: directory,
      );
      final signedMembership = crypto.createMembershipGrant(
        vaultId: vault.id,
        membershipVersion: nextVersion,
        previousDigest: latest.digest,
        manifest: nextManifest,
        signer: currentIdentity,
      );
      final keyEnvelopes = <Map<String, Object?>>[];
      final recipientIds = <String>{};
      for (final member in memberEntries) {
        if (member['state'] != 'active') continue;
        final memberId = member['user_id']! as String;
        if (unavailable.contains(memberId)) continue;
        for (final device in directory.values) {
          if (device['user_id'] != memberId || device['status'] != 'active') {
            continue;
          }
          final deviceId = device['device_id']! as String;
          final encryptionText = device['encryption_public_key'];
          if (encryptionText is! String || !recipientIds.add(deviceId)) {
            throw FormatException(
              currentL10n.theKeyEnvelopeTargetForDevice(deviceId),
            );
          }
          final encryptionKey = decodeBase64Url(encryptionText);
          if (encryptionKey.length != 32) {
            throw FormatException(
              currentL10n.theEncryptionPublicKeyOfDevice(deviceId),
            );
          }
          final envelope = crypto.createDeviceKeyEnvelope(
            vaultId: vault.id,
            vaultKey: nextVaultKey,
            keyEpoch: nextEpoch,
            membershipVersion: nextVersion,
            recipientDeviceId: deviceId,
            recipientEncryptionPublicKey: encryptionKey,
            signer: currentIdentity,
          )..remove('vault_id');
          keyEnvelopes.add({
            ...envelope,
            'signer_device_id': currentIdentity.deviceId,
          });
        }
      }
      if (!recipientIds.contains(currentIdentity.deviceId)) {
        throw FormatException(currentL10n.theCurrentOwnerDeviceIsntIn);
      }
      if (transferOwnership &&
          !recipientIds.any(
            (deviceId) => directory[deviceId]?['user_id'] == userId,
          )) {
        throw StateError(currentL10n.theTargetMemberHasNoActive);
      }
      final pendingInvitations = membersByUser.values
          .where(
            (member) =>
                member['state'] == 'invited' &&
                (!revoke || member['user_id'] != userId),
          )
          .length;

      requestSubmitted = true;
      _traceSafeTeamLifecycle('rotation.commit.start');
      final rotationBody = <String, Object?>{
        'new_epoch': nextEpoch,
        'membership': signedMembership,
        'key_envelopes': keyEnvelopes,
      };
      final response = transferOwnership
          ? await client.transferVaultOwnership(vault.id, {
              ...rotationBody,
              'new_owner_user_id': userId,
            })
          : succession
          ? await client.succeedVaultOwner(vault.id, rotationBody)
          : await client.rotateVaultKey(vault.id, rotationBody);
      _traceSafeTeamLifecycle('rotation.commit.done');
      if (response['vault_id'] != vault.id ||
          _membershipCounter(response['active_key_epoch']) != nextEpoch ||
          _membershipCounter(response['membership_version']) != nextVersion ||
          response['owner_user_id'] !=
              (transferOwnership || succession ? userId : signedOwner)) {
        throw FormatException(currentL10n.theServerRotationResultDoesntMatch);
      }

      _traceSafeTeamLifecycle('rotation.reload.start');
      await _reloadVaultsForMembershipHintInternal();
      _traceSafeTeamLifecycle('rotation.reload.done');
      _traceSafeTeamLifecycle('rotation.members.after.start');
      await refreshVaultMembers(vaultId: vault.id);
      _traceSafeTeamLifecycle('rotation.members.after.done');
      if (!_vaultRotationIsVisible(
        vaultId: vault.id,
        userId: userId,
        targetRole: expectedTargetRole,
        targetState: revoke ? 'revoked' : 'active',
        currentActorRole: transferOwnership
            ? 'editor'
            : succession
            ? 'owner'
            : vault.role,
        epoch: nextEpoch,
        version: nextVersion,
        key: nextVaultKey,
        displayNameEnvelope: nextDisplayNameEnvelope,
      )) {
        throw FormatException(currentL10n.theServerCommittedTheMemberRotation);
      }
      errorMessage = null;
      _setNotice(
        succession
            ? currentL10n.vaultManagerTakeOverDone
            : transferOwnership
            ? currentL10n.vaultOwnershipWasTransferredThisAccount
            : revoke
            ? pendingInvitations == 0
                  ? currentL10n.memberAccessWasRevokedAndThe3
                  : currentL10n.memberAccessWasRevokedAndThe
            : pendingInvitations == 0
            ? currentL10n.theMemberRoleWasUpdatedAnd
            : currentL10n.theMemberRoleWasUpdatedAnd2,
      );
    } catch (error) {
      _traceSafeTeamLifecycle('rotation.error', error);
      originalError = true;
      if (requestSubmitted && nextVaultKey != null) {
        try {
          final remoteVault = (await _requireApi().vaults())
              .where((item) => item.id == vault.id)
              .firstOrNull;
          final oldEpoch = int.parse(vault.activeKeyEpoch);
          final oldVersion = int.parse(vault.membershipVersion);
          final remoteEpoch = int.tryParse(remoteVault?.activeKeyEpoch ?? '');
          final remoteVersion = int.tryParse(
            remoteVault?.membershipVersion ?? '',
          );
          if (remoteEpoch == oldEpoch && remoteVersion == oldVersion) {
            try {
              await refreshVaultMembers(vaultId: vault.id);
            } catch (_) {}
          } else if (remoteEpoch == oldEpoch + 1 &&
              remoteVersion == oldVersion + 1) {
            await _reloadVaultsForMembershipHintInternal();
            await refreshVaultMembers(vaultId: vault.id);
            if (!_vaultRotationIsVisible(
              vaultId: vault.id,
              userId: userId,
              targetRole: expectedTargetRole!,
              targetState: revoke ? 'revoked' : 'active',
              currentActorRole: transferOwnership
                  ? 'editor'
                  : succession
                  ? 'owner'
                  : vault.role,
              epoch: oldEpoch + 1,
              version: oldVersion + 1,
              key: nextVaultKey,
              displayNameEnvelope: nextDisplayNameEnvelope!,
            )) {
              throw FormatException(
                currentL10n.serverCommittedTheRotationButThe,
              );
            }
            errorMessage = null;
            _setNotice(
              succession
                  ? currentL10n.vaultManagerTakeOverDone
                  : transferOwnership
                  ? currentL10n.theServerCommittedTheVaultOwnership
                  : revoke
                  ? currentL10n.memberAccessWasRevokedAndThe2
                  : currentL10n.memberRoleUpdatedTheServerCommitted,
            );
            originalError = false;
          } else {
            throw FormatException(
              currentL10n.serverStateAdvancedUnexpectedlyDuringRotation,
            );
          }
        } catch (verificationError) {
          if (_serverUnavailable(verificationError)) {
            // The membership change may have committed. Retire the keys
            // until a verified reload, but retain the account session.
            await _lockWorkspace(
              forgetRememberedKey: false,
              duringRotation: true,
            );
            errorMessage = currentL10n.couldntConnectToTheServer;
            notifyListeners();
            rethrow;
          }
          await _clearLocalAuthenticatedState();
          final recoveryError = currentL10n.theMemberRotationResultCantBe;
          errorMessage = recoveryError;
          notifyListeners();
          throw StateError(recoveryError);
        }
      }
      if (originalError) {
        errorMessage = friendlyError(error);
        notifyListeners();
        rethrow;
      }
    } finally {
      _traceSafeTeamLifecycle('rotation.finally.start');
      if (nextVaultKey != null)
        nextVaultKey.fillRange(0, nextVaultKey.length, 0);
      final deferredSyncHint = _hintDispatcher.takeDeferred();
      _vaultMembershipChangeActive = false;
      vaultMembershipBusy = false;
      _automaticSync.start();
      notifyListeners();
      _hintDispatcher.replay(deferredSyncHint);
      _traceSafeTeamLifecycle('rotation.finally.done');
    }
  }

  bool _vaultRotationIsVisible({
    required String vaultId,
    required String userId,
    required String targetRole,
    required String targetState,
    required String currentActorRole,
    required int epoch,
    required int version,
    required Uint8List key,
    required Map<String, Object?> displayNameEnvelope,
  }) {
    final descriptor = _vaultDescriptors
        .where((item) => item.id == vaultId)
        .firstOrNull;
    if (descriptor == null ||
        descriptor.role != currentActorRole ||
        descriptor.activeKeyEpoch != '$epoch' ||
        descriptor.membershipVersion != '$version' ||
        descriptor.encryptedDisplayNameEnvelope == null ||
        canonicalJson(descriptor.encryptedDisplayNameEnvelope) !=
            canonicalJson(displayNameEnvelope)) {
      return false;
    }
    final loadedKey =
        _vaultEpochKeys[vaultId]?[_vaultVersionKey('$epoch', '$version')];
    if (loadedKey == null || !_sameArchiveBytes(loadedKey, key)) return false;
    final member = vaultMembers
        .where((item) => item['user_id'] == userId)
        .firstOrNull;
    return member != null &&
        member['role'] == targetRole &&
        member['state'] == targetState;
  }

  int? _membershipCounter(Object? value) {
    if (value is int && value > 0) return value;
    if (value is num && value.isFinite && value > 0 && value == value.round()) {
      return value.toInt();
    }
    return null;
  }

  Future<void> acceptVaultInvitation(String token) async {
    if (_membershipRefreshActive) await _membershipRefreshSettled();
    _assertEditsAllowed();
    final invitationToken = token.trim();
    if (invitationToken.isEmpty) {
      throw FormatException(currentL10n.enterTheInvitationToken);
    }
    if (session == null || identity == null || account == null) {
      throw StateError(currentL10n.signInAndUnlockTheAccount);
    }
    if (_vaultInvitationAcceptanceCompletion != null) {
      throw StateError(currentL10n.anotherVaultMemberInvitationIsBeing);
    }
    // Membership hints can start a sync even while AutoSync's timers are
    // stopped. Hold their handlers for the entire acceptance transaction so
    // no request can retain the old Personal Vault repository between the
    // invite response and the selected-Vault pull.
    final acceptance = Completer<void>();
    _vaultInvitationAcceptanceCompletion = acceptance;
    _automaticSync.stop();
    try {
      // Preserve pending writes before changing the active Vault. synchronize
      // serializes with a pass that was already running when acceptance began.
      await synchronize();
      final accepted = await _requireApi().acceptInvitation(
        invitationToken,
        const {},
      );
      final acceptedVaultId = accepted['vault_id'] as String?;
      if (acceptedVaultId == null || acceptedVaultId.isEmpty) {
        throw FormatException(currentL10n.theServerDidntReturnTheVault);
      }
      await _loadVaults(session!, preferredVaultId: acceptedVaultId);
      if (!_vaultDescriptors.any((vault) => vault.id == acceptedVaultId)) {
        throw StateError(currentL10n.theInvitationWasAcceptedButThis2);
      }
      await selectVault(acceptedVaultId);
      if (activeVault?.id != acceptedVaultId ||
          _repository?.vaultId != acceptedVaultId) {
        throw StateError(currentL10n.theInvitationWasAcceptedButThis);
      }
      await synchronize(background: true);
      _setNotice(currentL10n.memberInvitationAcceptedTheVaultIs);
    } finally {
      if (identical(_vaultInvitationAcceptanceCompletion, acceptance)) {
        _vaultInvitationAcceptanceCompletion = null;
      }
      if (!acceptance.isCompleted) acceptance.complete();
      _automaticSync.start();
    }
  }

  Future<String> createDeviceEnrollmentRequest({
    required String username,
    String name = 'Atermius Web',
  }) async {
    final client = _requireApi();
    if (username.trim().isEmpty) {
      throw FormatException(currentL10n.enterTheAccountEmailUserName);
    }
    final prelogin = await client.prelogin(username.trim());
    final accountId = prelogin['account_id'] as String?;
    if (accountId == null || accountId.isEmpty) {
      throw FormatException(currentL10n.theServerDidntReturnAnAccount);
    }
    final capabilityReportsSupported =
        instance?.capabilities.contains('device_capability_reports') ?? false;
    final pending = DeviceIdentity.create(sodium);
    await secureStore.savePendingDevice(
      client.baseUrl,
      pending,
      accountId: accountId,
    );
    final proof = pending.registrationProof(
      sodium,
      accountId: accountId,
      name: name.trim().isEmpty ? 'Atermius Web' : name.trim(),
    );
    final capabilityReport = capabilityReportsSupported
        ? _signDeviceCapabilityReport({
            'account_id': accountId,
            'device_id': pending.deviceId,
            'revision': _clientDeviceCapabilityRevision,
            'max_record_schema': _clientMaxRecordSchema,
            'host_attachment_manifest_versions':
                _clientAttachmentManifestVersions,
            'max_attachment_bytes': _clientMaxAttachmentBytes,
          }, pending)
        : null;
    final enrollment = {
      'format': 'atermius-device-enrollment-v1',
      'account_id': accountId,
      'device': proof,
      if (capabilityReport != null) 'capability_report': capabilityReport,
    };
    pending.dispose();
    return const JsonEncoder.withIndent('  ').convert(enrollment);
  }

  Future<String> approveDeviceEnrollment(String enrollmentJson) async {
    if (_membershipRefreshActive) await _membershipRefreshSettled();
    _assertEditsAllowed();
    if (_vaultDescriptors.any((vault) => vault.status == 'deleting')) {
      throw StateError(currentL10n.aVaultIsInItsDeletion);
    }
    final decoded = jsonDecode(enrollmentJson);
    if (decoded is! Map<String, dynamic> ||
        decoded['format'] != 'atermius-device-enrollment-v1' ||
        decoded['account_id'] != account?.accountId ||
        decoded['device'] is! Map) {
      throw FormatException(currentL10n.theDeviceRequestIsMalformedOr);
    }
    final accountId = account!.accountId;
    final currentInstanceId = instance?.instanceId;
    if (currentInstanceId == null) {
      throw StateError(currentL10n.noServerInstanceIsConfiguredYet);
    }
    final publicCard = crypto.verifyDeviceProof(
      accountId: accountId,
      instanceId: currentInstanceId,
      device: Map<String, dynamic>.from(decoded['device'] as Map),
    );
    final device = Map<String, dynamic>.from(publicCard.device);
    final rawCapabilityReport = decoded['capability_report'];
    final capabilityReport = rawCapabilityReport is Map
        ? Map<String, Object?>.from(rawCapabilityReport)
        : null;

    final certificatePayload = <String, Object?>{
      'account_id': accountId,
      'approver_device_id': identity!.deviceId,
      'device': device,
    };
    final certificate = sodium.crypto.sign.detached(
      message: Uint8List.fromList(
        utf8.encode(canonicalJson(certificatePayload)),
      ),
      secretKey: identity!.signing.secretKey,
    );
    await _seedRemotePeerPin(
      publicCard.deviceId,
      device['signing_public_key'],
      device['platform'],
    );
    final recipientId = publicCard.deviceId;
    final recipientEncryptionKey = publicCard.encryptionPublicKey;
    final envelopes = <Map<String, Object?>>[];
    var expectedEnvelopeCount = 0;
    for (final vault in _vaultDescriptors) {
      final epochKeys =
          _vaultEpochKeys[vault.id] ?? const <String, Uint8List>{};
      final heldByApprover = vault.keyEnvelopes
          .where((item) => item['recipient_device_id'] == identity!.deviceId)
          .toList(growable: false);
      if (!heldByApprover.any(
        (item) => item['key_epoch']?.toString() == vault.activeKeyEpoch,
      )) {
        throw StateError(currentL10n.theCurrentKeyEpochOfVault(vault.id));
      }
      expectedEnvelopeCount += heldByApprover.length;
      for (final heldEnvelope in heldByApprover) {
        final epoch =
            (heldEnvelope['key_epoch'] as num?)?.toInt() ??
            int.parse(vault.activeKeyEpoch);
        final membershipVersion =
            (heldEnvelope['membership_version'] as num?)?.toInt() ??
            int.parse(vault.membershipVersion);
        final key = epochKeys[_vaultVersionKey('$epoch', '$membershipVersion')];
        if (key == null) {
          throw StateError(
            currentL10n.theEpochEpochKeyForVault(vault.id, epoch),
          );
        }
        envelopes.add(
          crypto.createDeviceKeyEnvelope(
            vaultId: vault.id,
            vaultKey: key,
            keyEpoch: epoch,
            membershipVersion: membershipVersion,
            recipientDeviceId: recipientId,
            recipientEncryptionPublicKey: recipientEncryptionKey,
            signer: identity!,
          ),
        );
      }
    }
    if (envelopes.length != expectedEnvelopeCount ||
        expectedEnvelopeCount < _vaultDescriptors.length) {
      throw StateError(currentL10n.thisDeviceDoesntHaveKeysFor);
    }
    await _requireApi().registerDevice({
      'device': device,
      if (capabilityReport != null) 'capability_report': capabilityReport,
      'approver_device_id': identity!.deviceId,
      'certificate_signature': encodeBase64Url(certificate),
      'vault_key_envelopes': envelopes,
    });
    _setNotice(currentL10n.deviceAddedGiveTheApprovalResult);
    return const JsonEncoder.withIndent('  ').convert({
      'format': 'atermius-device-approval-v1',
      'account_id': accountId,
      'device': device,
      if (capabilityReport != null) 'capability_report': capabilityReport,
      'approver_device_id': identity!.deviceId,
      'certificate_signature': encodeBase64Url(certificate),
      'vault_key_envelopes': envelopes,
    });
  }

  Future<void> importDeviceApproval(String approvalJson) async {
    final decoded = jsonDecode(approvalJson);
    if (decoded is! Map<String, dynamic> ||
        decoded['format'] != 'atermius-device-approval-v1' ||
        decoded['device'] is! Map ||
        decoded['vault_key_envelopes'] is! List) {
      throw FormatException(currentL10n.theDeviceApprovalFileHasAn);
    }
    final client = _requireApi();
    final pending = await secureStore.loadPendingDevice(client.baseUrl, crypto);
    if (pending == null) {
      throw StateError(currentL10n.thisBrowserHasNoDeviceKey);
    }
    final accountId = await secureStore.pendingAccountId(client.baseUrl);
    try {
      final device = Map<String, dynamic>.from(decoded['device'] as Map);
      final instanceId = instance?.instanceId;
      if (accountId == null ||
          instanceId == null ||
          decoded['account_id'] != accountId) {
        throw FormatException(currentL10n.theApprovalFileBelongsToA);
      }
      final card = crypto.verifyDeviceProof(
        accountId: accountId,
        instanceId: instanceId,
        device: device,
      );
      if (card.deviceId != pending.deviceId ||
          !listEquals(card.signingPublicKey, pending.signing.publicKey) ||
          !listEquals(card.encryptionPublicKey, pending.encryption.publicKey)) {
        throw FormatException(currentL10n.theApprovalFileDoesntMatchThe);
      }
      final approverId = decoded['approver_device_id'];
      final certificate = decoded['certificate_signature'];
      if (approverId is! String ||
          !_isCanonicalUuid(approverId) ||
          approverId == pending.deviceId ||
          certificate is! String ||
          decodeBase64Url(certificate).length != 64) {
        throw FormatException(
          currentL10n.theApproverCertificateFieldsAreInvalid,
        );
      }
      final envelopes = decoded['vault_key_envelopes'] as List;
      final uniqueContexts = <String>{};
      for (final rawEnvelope in envelopes) {
        if (rawEnvelope is! Map) {
          throw FormatException(currentL10n.theVaultKeyEnvelopeInThe2);
        }
        final envelope = Map<String, dynamic>.from(rawEnvelope);
        final vaultId = envelope['vault_id'];
        final epoch = envelope['key_epoch'];
        final version = envelope['membership_version'];
        final signature = envelope['signature'];
        final boxed = envelope['envelope'];
        if (vaultId is! String ||
            !_isCanonicalUuid(vaultId) ||
            envelope['recipient_device_id'] != pending.deviceId ||
            epoch is! int ||
            epoch < 1 ||
            version is! int ||
            version < 1 ||
            signature is! String ||
            decodeBase64Url(signature).length != 64 ||
            boxed is! Map ||
            boxed['version'] != 1 ||
            boxed['suite'] != 'crypto_box_seal' ||
            boxed['ciphertext'] is! String) {
          throw FormatException(currentL10n.theVaultKeyEnvelopeContextIn);
        }
        if (!uniqueContexts.add('$vaultId:$epoch:$version')) {
          throw FormatException(
            currentL10n.theApprovalFileContainsDuplicateVault,
          );
        }
      }
      await secureStore.savePendingDeviceApproval(client.baseUrl, approvalJson);
      try {
        await secureStore.saveDevice(client.baseUrl, pending);
      } catch (_) {
        await secureStore.clearPendingDeviceApproval(client.baseUrl);
        rethrow;
      }
      stage = ClientStage.login;
      _setNotice(currentL10n.theApprovalFileIsStagedAfter);
    } finally {
      pending.dispose();
    }
  }

  Future<void> revokeDevice(String deviceId) async {
    if (deviceId == identity?.deviceId) {
      throw StateError(currentL10n.youCantRevokeThisDeviceFrom);
    }
    await _requireApi().revokeDevice(deviceId);
    await refreshDevices();
    if (activeVault != null) await refreshVaultDeviceRows();
    _setNotice(currentL10n.deviceRevoked2);
  }

  Future<Map<String, dynamic>> inspectCliDeviceLogin(String code) =>
      _withActiveAccountRequest(
        (api) => api.post('/api/v1/auth/cli-device/inspect', {'user_code': code}),
        allowLockedWorkspace: true,
      );

  Future<void> approveCliDeviceLogin({
    required String loginId,
    required String code,
    String? deviceName,
    String? encryptionPublicKey,
  }) async {
    Map<String, Object?>? enrollment;
    String? bundle;
    if (encryptionPublicKey != null) {
      final profile = account;
      final approver = identity;
      if (workspaceLocked || profile == null || approver == null) {
        throw StateError(currentL10n.unlockTheVaultFirst);
      }
      final recipient = decodeBase64Url(encryptionPublicKey);
      if (recipient.length != 32) {
        throw const FormatException('Invalid terminal encryption key.');
      }
      final device = DeviceIdentity.create(sodium);
      try {
        final proof = device.registrationProof(
          sodium,
          accountId: profile.accountId,
          name: deviceName ?? 'Linux CLI',
        )..remove('account_id');
        final certificate = sodium.crypto.sign.detached(
          message: Uint8List.fromList(utf8.encode(canonicalJson({
            'account_id': profile.accountId,
            'approver_device_id': approver.deviceId,
            'device': proof,
          }))),
          secretKey: approver.signing.secretKey,
        );
        final envelopes = <Map<String, Object?>>[];
        final vaults = <Map<String, Object?>>[];
        for (final vault in _vaultDescriptors.where((item) => item.status == 'active')) {
          final keys = <Map<String, Object?>>[];
          for (final held in vault.keyEnvelopes.where(
            (item) => item['recipient_device_id'] == approver.deviceId,
          )) {
            final epoch = held['key_epoch'].toString();
            final membership = held['membership_version'].toString();
            final key = _vaultEpochKeys[vault.id]?[_vaultVersionKey(epoch, membership)];
            if (key == null) throw StateError(currentL10n.thisDeviceDoesntHaveKeysFor);
            envelopes.add(crypto.createDeviceKeyEnvelope(
              vaultId: vault.id,
              vaultKey: key,
              keyEpoch: int.parse(epoch),
              membershipVersion: int.parse(membership),
              recipientDeviceId: device.deviceId,
              recipientEncryptionPublicKey: device.encryption.publicKey,
              signer: approver,
            ));
            keys.add({
              'key_epoch': epoch,
              'membership_version': membership,
              'key': encodeBase64Url(key),
            });
          }
          vaults.add({'vault_id': vault.id, 'keys': keys});
        }
        final capability = _signDeviceCapabilityReport({
          'account_id': profile.accountId,
          'device_id': device.deviceId,
          'revision': 1,
          'max_record_schema': _clientMaxRecordSchema,
          'host_attachment_manifest_versions': _clientAttachmentManifestVersions,
          'max_attachment_bytes': _clientMaxAttachmentBytes,
        }, device);
        enrollment = {
          'device': proof,
          'approver_device_id': approver.deviceId,
          'certificate_signature': encodeBase64Url(certificate),
          'vault_key_envelopes': envelopes,
          'capability_report': capability,
        };
        final clear = Uint8List.fromList(utf8.encode(canonicalJson({
          'format': 'atermius-cli-access-v1',
          'login_id': loginId,
          'account_id': profile.accountId,
          'server_space_id': instance!.serverSpaceId,
          'device': device.toStorageJson(),
          'vaults': vaults,
        })));
        try {
          bundle = encodeBase64Url(sodium.crypto.box.seal(
            message: clear,
            publicKey: recipient,
          ));
        } finally {
          clear.fillRange(0, clear.length, 0);
        }
      } finally {
        device.dispose();
      }
    }
    await _withActiveAccountRequest(
      (api) => api.post('/api/v1/auth/cli-device/approve', {
        'login_id': loginId,
        'user_code': code,
        if (enrollment != null) 'enrollment': enrollment,
        if (bundle != null) 'cli_bundle': bundle,
      }),
      allowLockedWorkspace: encryptionPublicKey == null,
    );
  }

  Future<T> withActiveAccountRequest<T>(
    Future<T> Function(ApiClient client) request, {
    bool requiresInstanceAdmin = false,
  }) => _withActiveAccountRequest(
    request,
    requiresInstanceAdmin: requiresInstanceAdmin,
  );

  Future<T> _withActiveAccountRequest<T>(
    Future<T> Function(ApiClient client) request, {
    bool requiresInstanceAdmin = false,
    bool allowLockedWorkspace = false,
  }) async {
    final client = _requireApi();
    final current = session;
    final scope = authScopeToken;
    void requireActiveAccount() {
      if (current == null ||
          !identical(api, client) ||
          authScopeToken != scope ||
          session?.accountId != current.accountId ||
          session?.deviceId != current.deviceId ||
          stage != ClientStage.workspace ||
          (workspaceLocked && !allowLockedWorkspace)) {
        throw StateError(currentL10n.theSignInStateExpiredSign);
      }
      if (requiresInstanceAdmin && !isInstanceAdmin) {
        throw StateError(currentL10n.theCurrentAccountDoesntHaveInstance);
      }
    }

    requireActiveAccount();
    late final T result;
    try {
      result = await request(client);
    } on ApiException catch (error) {
      if (error.statusCode != 401 || error.code != 'AUTH_REQUIRED') rethrow;
      requireActiveAccount();
      if (!await _refreshSessionForSyncHint(force: false)) rethrow;
      requireActiveAccount();
      final retried = await request(client);
      requireActiveAccount();
      return retried;
    }
    requireActiveAccount();
    return result;
  }

  Future<void> signOutDevice(String deviceId) async {
    await _requireApi().signOutDevice(deviceId);
    await refreshDevices();
    _setNotice(currentL10n.deviceSignedOut);
  }

  /// Checks the live destination before a LocalVault import freezes any
  /// source records. A cached sign-in alone cannot identify a rebuilt server.
  Future<bool> migrationDestinationIsCurrent(String instanceId) async {
    final expected = instance;
    if (!authenticated ||
        workspaceLocked ||
        expected == null ||
        expected.instanceId != instanceId) {
      return false;
    }
    final scope = authScopeToken;
    final actual = await _requireApi().fetchInstance();
    return authenticated &&
        !workspaceLocked &&
        authScopeToken == scope &&
        !actual.setupRequired &&
        actual.instanceId == instanceId &&
        actual.serverSpaceId == expected.serverSpaceId &&
        crypto.verifyInstanceKeyTransitions(
          instanceId: instanceId,
          pinnedPublicKey: expected.signingPublicKey,
          currentPublicKey: actual.signingPublicKey,
          transitions: actual.signingKeyTransitions,
        );
  }

  /// Creates the signed, device-encrypted payload for a migration destination
  /// without sending it to the server. The source LocalVault journal must
  /// durably stage this exact payload before [createOrResumeMigrationVault]
  /// performs the first network write.
  Future<({String vaultId, String payloadJson})> prepareMigrationVaultCreation(
    String name,
  ) async {
    _assertEditsAllowed();
    final currentAccount = account;
    final currentIdentity = identity;
    if (!authenticated || currentAccount == null || currentIdentity == null) {
      throw StateError(currentL10n.signInAndUnlockTheSync);
    }
    if (name.trim().isEmpty) {
      throw FormatException(currentL10n.enterANameForTheNew);
    }
    final material = await crypto.createInitialVault(
      accountId: currentAccount.accountId,
      name: name.trim(),
      identity: currentIdentity,
    );
    try {
      return (
        vaultId: material.vaultId,
        payloadJson: canonicalJson(material.payload),
      );
    } finally {
      material.vaultKey.fillRange(0, material.vaultKey.length, 0);
    }
  }

  /// Ensures a staged new-Vault payload exists on the server. If the create
  /// request had an uncertain response, the method lists Vaults and verifies
  /// the exact signed membership, name envelope, and this device's key
  /// envelope before accepting the existing result. It never generates a
  /// replacement Vault ID or submits different creation bytes.
  Future<void> createOrResumeMigrationVault({
    required String vaultId,
    required String payloadJson,
  }) async {
    _assertEditsAllowed();
    if (!_isCanonicalUuid(vaultId)) {
      throw FormatException(currentL10n.invalidMigrationDestinationVaultId);
    }
    final currentSession = session;
    final currentAccount = account;
    final currentIdentity = identity;
    if (!authenticated ||
        currentSession == null ||
        currentAccount == null ||
        currentIdentity == null) {
      throw StateError(currentL10n.signInAndUnlockTheSync);
    }
    final decoded = jsonDecode(payloadJson);
    if (decoded is! Map || decoded.keys.any((key) => key is! String)) {
      throw FormatException(currentL10n.theStagedVaultCreationDataHas);
    }
    final payload = Map<String, Object?>.from(decoded);
    if (payload['vault_id'] != vaultId ||
        payload['key_epoch'] != 1 ||
        payload['membership_version'] != 1 ||
        payload['name_envelope'] is! Map ||
        payload['key_envelope'] is! Map ||
        payload['membership'] is! Map) {
      throw FormatException(currentL10n.theStagedVaultCreationDataDoesnt);
    }
    final client = _requireApi();
    var exists = await _matchesStagedMigrationVault(client, vaultId, payload);
    if (!exists) {
      try {
        final response = await client.createVault(payload);
        if (response['vault_id'] != vaultId) {
          throw FormatException(
            currentL10n.theServerReturnedADifferentMigration,
          );
        }
      } on FormatException {
        rethrow;
      } on Object catch (createError, stackTrace) {
        // POST can commit even when its response is lost. Reconcile against
        // the exact signed creation material before deciding whether a retry
        // is safe. A missing Vault leaves the journal resumable; a mismatch
        // fails closed and is never overwritten.
        try {
          exists = await _matchesStagedMigrationVault(client, vaultId, payload);
        } on FormatException {
          rethrow;
        } on Object {
          throw StateError(currentL10n.theVaultCreationResultCantBe);
        }
        if (!exists) Error.throwWithStackTrace(createError, stackTrace);
      }
    }

    if (!exists) {
      exists = await _matchesStagedMigrationVault(client, vaultId, payload);
      if (!exists) {
        throw StateError(currentL10n.vaultCreationReturnedSuccessButThe);
      }
    }

    await _loadVaults(currentSession);
    final verified = _vaultDescriptors
        .where((item) => item.id == vaultId)
        .firstOrNull;
    if (verified == null ||
        verified.role != 'owner' ||
        !verified.canWrite ||
        verified.status != 'active') {
      throw StateError(currentL10n.theMigrationDestinationVaultCouldntBe);
    }
    await selectVault(vaultId);
    if (activeVault?.id != vaultId || _repository?.vaultId != vaultId) {
      throw StateError(currentL10n.theMigrationDestinationVaultCouldntBe2);
    }
  }

  Future<bool> _matchesStagedMigrationVault(
    ApiClient client,
    String vaultId,
    Map<String, Object?> payload,
  ) async {
    final listed = await client.vaults();
    final matches = listed.where((item) => item.id == vaultId).toList();
    if (matches.isEmpty) return false;
    if (matches.length != 1) {
      throw FormatException(
        currentL10n.theServerReturnedDuplicateMigrationDestination,
      );
    }
    final descriptor = matches.single;
    if (descriptor.status != 'active' ||
        descriptor.role != 'owner' ||
        !descriptor.canWrite ||
        canonicalJson(descriptor.encryptedDisplayNameEnvelope) !=
            canonicalJson(payload['name_envelope'])) {
      throw FormatException(currentL10n.aVaultWithThisIdAlready);
    }

    final expectedKey = Map<String, dynamic>.from(
      payload['key_envelope']! as Map,
    );
    final matchingKeyEnvelopes = descriptor.keyEnvelopes.where((envelope) {
      for (final field in const [
        'recipient_device_id',
        'key_epoch',
        'membership_version',
        'envelope',
        'signature',
      ]) {
        if (canonicalJson(envelope[field]) !=
            canonicalJson(expectedKey[field])) {
          return false;
        }
      }
      return true;
    });
    if (!matchingKeyEnvelopes.any(
      (envelope) => envelope['recipient_device_id'] == identity?.deviceId,
    )) {
      throw FormatException(currentL10n.theServerVaultKeyEnvelopeDoesnt);
    }

    final membershipResponse = await client.membership(vaultId);
    final rawManifests = membershipResponse['manifests'];
    if (rawManifests is! List ||
        rawManifests.isEmpty ||
        rawManifests.first is! Map) {
      throw FormatException(currentL10n.theMigrationDestinationVaultIsMissing);
    }
    final serverMembership = Map<String, dynamic>.from(
      rawManifests.first as Map,
    );
    if (serverMembership['membership_version'] != 1) {
      throw FormatException(currentL10n.theServerMembershipChainBelongsTo);
    }
    final expectedMembership = Map<String, dynamic>.from(
      payload['membership']! as Map,
    );
    final expectedManifestBody = expectedMembership['manifest'];
    final rawServerRecord = serverMembership['manifest'];
    if (expectedManifestBody is! Map ||
        expectedManifestBody.keys.any((key) => key is! String) ||
        rawServerRecord is! Map ||
        rawServerRecord.keys.any((key) => key is! String)) {
      throw FormatException(currentL10n.theServersInitialVaultMembershipRecord);
    }
    // The membership API wraps each signed record in a page row whose
    // `manifest` field is itself the signed wrapper. Compare that complete
    // inner record with the durably staged creation material; comparing the
    // outer `manifest` map directly to the raw body rejects every new Vault.
    final expectedSignedRecord = <String, Object?>{
      'vault_id': vaultId,
      'membership_version': expectedMembership['membership_version'],
      'previous_digest': expectedMembership['previous_digest'],
      'manifest': expectedManifestBody,
      'signature': expectedMembership['signature'],
    };
    final actualSignedRecord = Map<String, Object?>.from(rawServerRecord);
    if (serverMembership['membership_version'] !=
            expectedMembership['membership_version'] ||
        serverMembership['previous_digest'] !=
            expectedMembership['previous_digest'] ||
        serverMembership['signature'] != expectedMembership['signature'] ||
        serverMembership['signer_device_id'] !=
            expectedManifestBody['signer_device_id'] ||
        canonicalJson(actualSignedRecord) !=
            canonicalJson(expectedSignedRecord)) {
      throw FormatException(currentL10n.theServerVaultMembershipChainDoesnt);
    }
    return true;
  }

  /// Encrypts one local business record under the active migration target
  /// Vault. The caller must stage the returned exact envelope in the source
  /// journal before inserting it into the destination outbox.
  Future<Map<String, Object?>> encryptMigrationRecord({
    required String targetVaultId,
    required String recordId,
    required Map<String, Object?> plaintext,
  }) async {
    _assertEditsAllowed(requireWritableVault: true);
    if (activeVault?.id != targetVaultId ||
        _repository?.vaultId != targetVaultId ||
        activeVault?.status != 'active') {
      throw StateError(currentL10n.theSyncVaultWasSwitchedOr);
    }
    if (!_isCanonicalUuid(recordId)) {
      throw FormatException(currentL10n.invalidMigrationRecordId);
    }
    return _requireRepository().encryptOperation(
      recordId: recordId,
      plaintext: plaintext,
      baseRevisionId: null,
      operation: 'create',
    );
  }

  /// Replays a source-journaled exact encrypted create into the target outbox.
  /// This deliberately avoids normal saveRecord compaction and is safe to call
  /// after crashes, ambiguous network responses, or a prior successful commit.
  Future<ExactCreateOperationResult> enqueueMigrationEnvelope({
    required String targetVaultId,
    required Map<String, Object?> envelope,
  }) async {
    _assertEditsAllowed(requireWritableVault: true);
    final currentIdentity = identity;
    if (activeVault?.id != targetVaultId ||
        _repository?.vaultId != targetVaultId ||
        currentIdentity == null ||
        activeVault?.status != 'active') {
      throw StateError(currentL10n.theSyncVaultWasSwitchedOr);
    }
    final result = await database.putExactCreateOperation(
      vaultId: targetVaultId,
      deviceId: currentIdentity.deviceId,
      envelope: envelope,
      instanceId: _requireRepository().instanceId,
      serverSpaceId: _requireRepository().serverSpaceId,
    );
    await refreshSyncStatus();
    if (result != ExactCreateOperationResult.committed) {
      _automaticSync.scheduleEdit();
    }
    notifyListeners();
    return result;
  }

  Future<void> createVault(String name) async {
    await createVaultInScope(name);
  }

  /// Creates a Vault for the signed-in session that started the call and
  /// selects it unless the user requested another selection meanwhile.
  ///
  /// The client, account and device are captured before any await. If the
  /// session ends or the server/account changes before dispatch, nothing is
  /// sent; if it changes while the request is in flight, the generated key
  /// is wiped and nothing is installed into the newer session
  /// ([OperationScopeEndedException.serverCommitted] reports the created
  /// Vault honestly). `selection` is the token of this call's own selection
  /// ([vaultSelectionToken]) or null when it did not select the Vault.
  Future<({String vaultId, Object? selection})> createVaultInScope(
    String name,
  ) async {
    if (_membershipRefreshActive) await _membershipRefreshSettled();
    _assertEditsAllowed();
    if (name.trim().isEmpty) throw FormatException(currentL10n.enterAVaultName);
    final client = _requireApi();
    final currentAccount = account!;
    final currentIdentity = identity!;
    final auth = authScopeToken;
    final selectionAtStart = vaultSelectionToken;
    bool sessionIsCurrent() =>
        !_controllerDisposed &&
        identical(api, client) &&
        authScopeToken == auth &&
        account?.accountId == currentAccount.accountId &&
        identity?.deviceId == currentIdentity.deviceId;
    final material = await crypto.createInitialVault(
      accountId: currentAccount.accountId,
      name: name.trim(),
      identity: currentIdentity,
    );
    void wipe() => material.vaultKey.fillRange(0, material.vaultKey.length, 0);
    if (!sessionIsCurrent()) {
      wipe();
      throw const OperationScopeEndedException(serverCommitted: false);
    }
    try {
      await client.createVault(material.payload);
    } catch (_) {
      wipe();
      rethrow;
    }
    if (!sessionIsCurrent()) {
      wipe();
      throw const OperationScopeEndedException(serverCommitted: true);
    }
    final payload = material.payload;
    final descriptor = VaultDescriptor(
      id: material.vaultId,
      role: 'owner',
      activeKeyEpoch: '1',
      membershipVersion: '1',
      encryptedDisplayNameEnvelope: Map<String, dynamic>.from(
        payload['name_envelope'] as Map,
      ),
      keyEnvelopes: [Map<String, dynamic>.from(payload['key_envelope'] as Map)],
    );
    _vaultKeys[material.vaultId] = material.vaultKey;
    _vaultEpochKeys[material.vaultId] = {
      _vaultVersionKey('1', '1'): material.vaultKey,
    };
    _knownNames[material.vaultId] = name.trim();
    _verifiedVaults = {
      ..._verifiedVaults,
      descriptor.id: CachedVault(
        descriptor,
        [
          {
            'device_id': currentIdentity.deviceId,
            'user_id': currentAccount.accountId,
            'signing_public_key': encodeBase64Url(
              currentIdentity.signing.publicKey,
            ),
          },
        ],
        [
          {
            ...Map<String, dynamic>.from(payload['membership'] as Map),
            'signer_device_id': currentIdentity.deviceId,
          },
        ],
      ),
    };
    _vaultDescriptors = [..._vaultDescriptors, descriptor];
    unawaited(_refreshRecoveryContextsAndUpload());
    _setNotice(currentL10n.vaultCreatedItsKeyWasGenerated);
    // Never select the new Vault over a selection the user requested while
    // the Vault was being created.
    if (vaultSelectionToken != selectionAtStart) {
      return (vaultId: material.vaultId, selection: null);
    }
    return (
      vaultId: material.vaultId,
      selection: await selectVaultForOperation(material.vaultId),
    );
  }

  Future<VaultDescriptor> scheduleVaultDeletion({
    required String vaultId,
    required String username,
    required String password,
  }) => _changeVaultDeletionState(
    vaultId: vaultId,
    username: username,
    password: password,
    cancel: false,
  );

  Future<VaultDescriptor> cancelVaultDeletion({
    required String vaultId,
    required String username,
    required String password,
  }) => _changeVaultDeletionState(
    vaultId: vaultId,
    username: username,
    password: password,
    cancel: true,
  );

  Future<AccountMfaStatus> refreshAccountMfaStatus() async {
    final currentAccount = account;
    final currentSession = session;
    if (currentAccount == null ||
        currentSession == null ||
        currentAccount.accountId != currentSession.accountId) {
      throw StateError(currentL10n.signInBeforeViewingMfaSettings);
    }
    if (accountMfaBusy) {
      throw StateError(currentL10n.mfaSettingsAreBeingProcessed);
    }
    accountMfaBusy = true;
    notifyListeners();
    try {
      final status = await _requireApi().accountMfaStatus();
      accountMfaEnabled = status.enabled;
      accountMfaRecoveryCodesRemaining = status.recoveryCodesRemaining;
      return status;
    } finally {
      accountMfaBusy = false;
      notifyListeners();
    }
  }

  Future<MfaTotpSetup> beginMfaTotpSetup({required String currentPassword}) =>
      _withCurrentMfaVerifier(
        currentPassword,
        (client, verifier) => client.setupMfaTotp(verifier),
      );

  Future<MfaRecoveryCodes> confirmMfaTotp({
    required String currentPassword,
    required String totpCode,
  }) async {
    final result = await _withCurrentMfaVerifier(
      currentPassword,
      (client, verifier) => client.confirmMfaTotp(
        currentLoginVerifier: verifier,
        totpCode: totpCode,
      ),
    );
    accountMfaEnabled = true;
    accountMfaRecoveryCodesRemaining = result.codes.length;
    notifyListeners();
    return result;
  }

  Future<MfaRecoveryCodes> rotateMfaRecoveryCodes({
    required String currentPassword,
    required String totpCode,
  }) async {
    final result = await _withCurrentMfaVerifier(
      currentPassword,
      (client, verifier) => client.rotateMfaRecoveryCodes(
        currentLoginVerifier: verifier,
        totpCode: totpCode,
      ),
    );
    accountMfaEnabled = true;
    accountMfaRecoveryCodesRemaining = result.codes.length;
    notifyListeners();
    return result;
  }

  Future<void> disableMfaTotp({
    required String currentPassword,
    required String totpCode,
  }) async {
    final status = await _withCurrentMfaVerifier(
      currentPassword,
      (client, verifier) => client.disableMfaTotp(
        currentLoginVerifier: verifier,
        totpCode: totpCode,
      ),
    );
    accountMfaEnabled = status.enabled;
    accountMfaRecoveryCodesRemaining = status.recoveryCodesRemaining;
    notifyListeners();
  }

  Future<T> _withCurrentMfaVerifier<T>(
    String currentPassword,
    Future<T> Function(ApiClient client, String verifier) action,
  ) async {
    final currentAccount = account;
    final currentSession = session;
    final username = authenticatedUsername;
    if (currentAccount == null ||
        currentSession == null ||
        username == null ||
        currentAccount.accountId != currentSession.accountId) {
      throw StateError(currentL10n.signInBeforeChangingMfaSettings);
    }
    if (currentPassword.length < 12) {
      throw FormatException(currentL10n.enterTheCurrentMasterPassword);
    }
    if (accountMfaBusy || accountRecoveryBusy || accountLifecycleBusy) {
      throw StateError(currentL10n.accountSecuritySettingsAreBeingProcessed);
    }
    accountMfaBusy = true;
    errorMessage = null;
    noticeMessage = null;
    notifyListeners();
    try {
      return await withAccountVerifier(
        client: _requireApi(),
        accountId: currentAccount.accountId,
        crypto: crypto,
        password: currentPassword,
        prelogin: preloginCurrentAccount,
        action: action,
      );
    } finally {
      accountMfaBusy = false;
      notifyListeners();
    }
  }

  Future<void> changeAccountPassword({
    required String currentPassword,
    required String newPassword,
    required String confirmationPassword,
  }) async {
    if (accountPasswordChangeBusy) {
      throw StateError(currentL10n.aMasterPasswordChangeIsIn2);
    }
    if (accountPasswordChangePending) {
      throw StateError(currentL10n.aMasterPasswordChangeIsWaiting);
    }
    if (accountLifecycleBusy) {
      throw StateError(currentL10n.anAccountStateActionIsIn);
    }
    if (syncing || snapshotRecoveryActive) {
      throw StateError(currentL10n.theMasterPasswordCantBeChanged);
    }
    if (currentPassword.length < 12) {
      throw FormatException(currentL10n.theCurrentMasterPasswordMustBe);
    }
    if (newPassword.length < 12) {
      throw FormatException(currentL10n.theNewMasterPasswordMustBe);
    }
    if (newPassword != confirmationPassword) {
      throw FormatException(currentL10n.theNewMasterPasswordsDontMatch);
    }
    if (newPassword == currentPassword) {
      throw FormatException(currentL10n.theNewMasterPasswordMustDiffer);
    }

    final currentAccount = account;
    final currentSession = session;
    final username = authenticatedUsername;
    if (currentAccount == null || currentSession == null || username == null) {
      throw StateError(currentL10n.theresNoSignedInAccountWhose);
    }

    accountPasswordChangeBusy = true;
    errorMessage = null;
    noticeMessage = null;
    notifyListeners();
    try {
      await _passwordChange.change(
        currentAccount: currentAccount,
        currentSession: currentSession,
        currentPassword: currentPassword,
        newPassword: newPassword,
        onPrepared: notifyListeners,
      );
    } catch (error) {
      errorMessage = _accountPasswordChangeFriendlyError(error);
      noticeMessage = null;
      notifyListeners();
      rethrow;
    } finally {
      accountPasswordChangeBusy = false;
      notifyListeners();
    }
  }

  Future<void> retryAccountPasswordChange() async {
    if (accountPasswordChangeBusy) {
      throw StateError(currentL10n.aMasterPasswordChangeIsIn2);
    }
    final retry = _passwordChange.retryFor(account?.accountId, session?.deviceId);
    accountPasswordChangeBusy = true;
    errorMessage = null;
    noticeMessage = null;
    notifyListeners();
    try {
      await retry();
    } catch (error) {
      errorMessage = _accountPasswordChangeFriendlyError(error);
      noticeMessage = null;
      notifyListeners();
      rethrow;
    } finally {
      accountPasswordChangeBusy = false;
      notifyListeners();
    }
  }

  Future<AccountRecoveryPreparation> prepareFullAccountRecovery({
    required String username,
    required String recoveryCode,
    required String newPassword,
    required String confirmationPassword,
    required String deviceName,
  }) async {
    if (session != null) {
      throw StateError(currentL10n.signOutBeforeStartingFullAccount);
    }
    if (hasPreparedFullAccountRecovery) {
      throw StateError(currentL10n.aRecoveryConfirmationIsAlreadyPending);
    }
    final normalizedUsername = username.trim().toLowerCase();
    if (normalizedUsername.isEmpty) {
      throw FormatException(currentL10n.enterTheAccountName);
    }
    if (newPassword.length < 12) {
      throw FormatException(currentL10n.theNewMasterPasswordMustContain);
    }
    if (newPassword != confirmationPassword) {
      throw FormatException(currentL10n.theNewMasterPasswordsDoNot);
    }
    if (accountRecoveryBusy) {
      throw StateError(currentL10n.accountRecoveryIsBusy);
    }
    accountRecoveryBusy = true;
    errorMessage = null;
    noticeMessage = null;
    notifyListeners();
    try {
      return await _fullRecovery.prepare(
        client: _requireApi(),
        currentInstance: () => instance,
        normalizedUsername: normalizedUsername,
        recoveryCode: recoveryCode,
        newPassword: newPassword,
        deviceName: deviceName,
      );
    } catch (error) {
      errorMessage = friendlyError(error);
      rethrow;
    } finally {
      accountRecoveryBusy = false;
      notifyListeners();
    }
  }

  Future<void> completePreparedAccountRecovery() async {
    final complete = _fullRecovery.confirmation(
      requireApi: _requireApi,
      signedIn: session != null,
    );
    accountRecoveryBusy = true;
    notifyListeners();
    try {
      await complete();
      stage = ClientStage.login;
      accountRecoveryStatus = 'current';
      _setNotice(currentL10n.accountRecoveredSignInWithThe2);
    } finally {
      accountRecoveryBusy = false;
      notifyListeners();
    }
  }

  /// Restores only an already-submitted recovery request after restart. An
  /// unsubmitted preparation is discarded because its one-time code was
  /// intentionally never persisted and cannot be shown again.
  Future<void> restorePendingFullAccountRecovery() async {
    final currentApi = api;
    final currentInstance = instance;
    if (currentApi == null || currentInstance == null || session != null) {
      return;
    }
    final currentIdentity = identity;
    final apiGeneration = _apiGeneration;
    final authContextGeneration = _authContextGeneration;
    bool restoreScopeIsCurrent() =>
        !_controllerDisposed &&
        identical(api, currentApi) &&
        identical(instance, currentInstance) &&
        identical(identity, currentIdentity) &&
        session == null &&
        apiGeneration == _apiGeneration &&
        authContextGeneration == _authContextGeneration;

    await _fullRecovery.restore(
      currentApi: currentApi,
      currentInstance: currentInstance,
      restoreScopeIsCurrent: restoreScopeIsCurrent,
      onRestored: notifyListeners,
    );
  }

  Future<void> cancelPreparedAccountRecovery({
    bool force = false,
    bool clearStoredPending = true,
  }) => _fullRecovery.cancel(
    force: force,
    clearStoredPending: clearStoredPending,
  );

  Future<AccountRecoverySetupResult> configureAccountRecovery({
    required String currentPassword,
  }) async {
    if (accountRecoveryBusy) {
      throw StateError(currentL10n.accountRecoverySettingsAreBeingProcessed);
    }
    final currentAccount = account;
    final currentSession = session;
    final currentDevice = identity;
    final accountKey = _accountKey;
    final username = authenticatedUsername;
    final instanceInfo = instance;
    if (currentAccount == null ||
        currentSession == null ||
        currentDevice == null ||
        accountKey == null ||
        username == null ||
        instanceInfo == null ||
        currentSession.accountId != currentAccount.accountId ||
        currentSession.deviceId != currentDevice.deviceId) {
      throw StateError(currentL10n.signInToThisAccountAnd);
    }
    if (currentPassword.length < 12) {
      throw FormatException(currentL10n.enterTheCurrentMasterPassword);
    }
    accountRecoveryBusy = true;
    errorMessage = null;
    noticeMessage = null;
    notifyListeners();
    try {
      return await _recoverySettings.configure(
        client: _requireApi(),
        currentAccount: currentAccount,
        currentDevice: currentDevice,
        accountKey: accountKey,
        instanceInfo: instanceInfo,
        currentPassword: currentPassword,
        preloginCurrentAccount: preloginCurrentAccount,
        onInstalled: () {
          notifyListeners();
          unawaited(_refreshRecoveryContextsAndUpload());
        },
      );
    } catch (error) {
      errorMessage = friendlyError(error);
      notifyListeners();
      rethrow;
    } finally {
      accountRecoveryBusy = false;
      notifyListeners();
    }
  }

  Future<void> disableAccountRecovery({required String currentPassword}) async {
    if (accountRecoveryBusy) {
      throw StateError(currentL10n.accountRecoverySettingsAreBeingProcessed);
    }
    final currentAccount = account;
    final username = authenticatedUsername;
    if (currentAccount == null || username == null) {
      throw StateError(currentL10n.signInFirst);
    }
    accountRecoveryBusy = true;
    notifyListeners();
    try {
      await withAccountVerifier(
        client: _requireApi(),
        accountId: currentAccount.accountId,
        crypto: crypto,
        password: currentPassword,
        prelogin: preloginCurrentAccount,
        action: (client, verifier) => client.disableAccountRecovery({
          'operation_id': _uuid.v4().toLowerCase(),
          'current_login_verifier': verifier,
        }),
      );
      _clearRecoveryIdentity();
      notifyListeners();
    } finally {
      accountRecoveryBusy = false;
      notifyListeners();
    }
  }

  Future<void> refreshAccountRecoveryState() =>
      _refreshRecoveryContextsAndUpload();

  Future<void> _applyPasswordChange(
    ApiClient apiClient,
    AccountProfile refreshedProfile,
    PasswordChangeReceipt receipt,
  ) async {
    account = refreshedProfile;
    if (instanceAccess.role == null) resetInstanceAdministration();
    errorMessage = null;
    noticeMessage = receipt.alreadyApplied
        ? currentL10n.thePreviouslySubmittedMasterPasswordChange
        : currentL10n.masterPasswordChangedOtherSignIn;
    final currentSession = session;
    final username = _authenticatedUsername;
    if (currentSession != null && username != null) {
      try {
        await _saveSessionCredentials(
          apiClient.baseUrl,
          username,
          currentSession,
        );
        _sessionRefresh.recordExpiry(
          _sessionCredentialsFor(currentSession).accessExpiresAt,
          adopted: true,
        );
        _signalSessionUpdate(
          apiClient.baseUrl,
          _sessionCredentialsFor(currentSession),
          SessionUpdateKind.updated,
        );
      } catch (_) {
        noticeMessage = currentL10n.noticemessageThisDeviceCouldntSaveThe(
          '$noticeMessage',
        );
      }
    }
    notifyListeners();
  }

  String _accountPasswordChangeFriendlyError(Object error) {
    if (error is ApiException) {
      if (error.code == 'REAUTH_REQUIRED') {
        return currentL10n.theCurrentMasterPasswordCouldntBe;
      }
      if (error.code == 'IDEMPOTENCY_KEY_REUSED') {
        return currentL10n.thePasswordChangeOperationStateConflicts;
      }
    }
    return friendlyError(error);
  }

  Future<AccountDeletionState> scheduleAccountDeletion({
    required String username,
    required String password,
  }) async {
    if (accountLifecycleBusy) {
      throw StateError(currentL10n.anAccountStateActionIsIn);
    }
    if (accountPasswordChangeBusy) {
      throw StateError(currentL10n.aMasterPasswordChangeIsIn);
    }
    if (accountPasswordChangePending) {
      throw StateError(currentL10n.retryThePendingMasterPasswordChange);
    }
    if (syncing || snapshotRecoveryActive) {
      throw StateError(currentL10n.theAccountCantBeDeletedDuring);
    }
    final currentAccount = account;
    final currentSession = session;
    if (currentAccount == null || currentSession == null) {
      throw StateError(currentL10n.noAccountIsSignedIn);
    }
    final normalizedUsername = username.trim().toLowerCase();
    if (normalizedUsername.isEmpty || password.isEmpty) {
      throw FormatException(currentL10n.enterTheCurrentAccountNameAnd);
    }
    if (_authenticatedUsername != null &&
        !_isCurrentAccountName(normalizedUsername)) {
      throw FormatException(currentL10n.theReVerifiedAccountMustMatch);
    }
    if (password.length < 12) {
      throw FormatException(currentL10n.theMasterPasswordMustBeAt3);
    }

    accountLifecycleBusy = true;
    _automaticSync.stop();
    _syncHints.stop();
    errorMessage = null;
    noticeMessage = null;
    notifyListeners();
    final deletion = AccountDeletionRequest(crypto);
    var refreshTokenCleanupFailed = false;
    var localCleanupFailed = false;
    try {
      final lifecycle = await deletion.schedule(
        client: _requireApi(),
        normalizedUsername: normalizedUsername,
        password: password,
        accountId: currentAccount.accountId,
        prelogin: _authenticatedUsername == null ? null : preloginCurrentAccount,
      );
      accountDeletionPurgeAfter = lifecycle.purgeAfter;
      return lifecycle;
    } catch (error) {
      errorMessage = friendlyError(error);
      rethrow;
    } finally {
      try {
        if (deletion.accepted) {
          final endingSession = session;
          final endingBaseUrl = api?.baseUrl;
          if (endingSession != null && endingBaseUrl != null) {
            _signalSessionUpdate(
              endingBaseUrl,
              _sessionCredentialsFor(endingSession),
              SessionUpdateKind.removed,
            );
          }
          api?.accessToken = null;
          try {
            final baseUrl = api?.baseUrl;
            if (baseUrl != null) {
              await secureStore.deleteRefreshToken(baseUrl, normalizedUsername);
            }
          } catch (_) {
            refreshTokenCleanupFailed = true;
          }
          try {
            await _clearLocalAuthenticatedState(signalRemoved: false);
          } catch (_) {
            // The server has already revoked this session. Preserve that
            // result even if a local cleanup adapter unexpectedly fails.
            localCleanupFailed = true;
          } finally {
            // Idempotent fallback guarantees the client cannot remain in an
            // authenticated workspace after a successful server deletion.
            await _forceClearLocalAuthenticatedState();
          }
          final purge = deletion.lifecycle?.purgeAfter;
          final purgeTime = purge == null ? null : DateTime.tryParse(purge);
          final deadline = purgeTime == null
              ? purge
              : DateFormat.yMMMd(
                  currentL10n.localeName,
                ).add_jm().format(purgeTime.toLocal());
          noticeMessage = deadline == null
              ? currentL10n.theServerAcceptedTheDeletionRequest
              : currentL10n.theAccountEnteredItsDeletionGrace(
                  deadline,
                  refreshTokenCleanupFailed
                      ? currentL10n.thisDevicesSecureStorageCouldntDelete
                      : '',
                  localCleanupFailed
                      ? currentL10n.someLocalStateCleanupHitAn
                      : '',
                );
        } else if (session != null && stage == ClientStage.workspace) {
          _automaticSync.start();
          _startSyncHints();
        }
      } finally {
        // Keep the dialog and controller from remaining busy even if any
        // best-effort cleanup step above throws.
        accountLifecycleBusy = false;
        notifyListeners();
      }
    }
  }

  Future<AccountDeletionState> cancelAccountDeletion({
    required String username,
    required String password,
  }) async {
    if (accountLifecycleBusy) {
      throw StateError(currentL10n.anAccountStateActionIsIn);
    }
    if (session != null) {
      throw StateError(currentL10n.toCancelAccountDeletionSignOut);
    }
    final normalizedUsername = username.trim().toLowerCase();
    if (normalizedUsername.isEmpty || password.isEmpty) {
      throw FormatException(currentL10n.enterTheAccountNameAndMaster);
    }
    if (password.length < 12) {
      throw FormatException(currentL10n.theMasterPasswordMustBeAt3);
    }

    final client = _requireApi();
    accountLifecycleBusy = true;
    errorMessage = null;
    noticeMessage = null;
    // The cancel route is intentionally sessionless; discard any stale token
    // before prelogin so no later request can accidentally reuse it.
    client.accessToken = null;
    notifyListeners();
    final deletion = AccountDeletionRequest(crypto);
    var refreshTokenCleanupFailed = false;
    try {
      final lifecycle = await deletion.cancel(
        client: client,
        normalizedUsername: normalizedUsername,
        password: password,
      );
      try {
        await secureStore.deleteRefreshToken(
          client.baseUrl,
          normalizedUsername,
        );
      } catch (_) {
        refreshTokenCleanupFailed = true;
      }
      accountDeletionPurgeAfter = null;
      stage = ClientStage.login;
      session = null;
      account = null;
      resetInstanceAdministration();
      identity?.dispose();
      identity = null;
      _authenticatedUsername = null;
      noticeMessage = currentL10n.theAccountDeletionWasCancelledThe(
        refreshTokenCleanupFailed
            ? currentL10n.thisDevicesSecureStorageCouldntDelete
            : '',
      );
      errorMessage = null;
      notifyListeners();
      return lifecycle;
    } catch (error) {
      errorMessage = friendlyError(error);
      rethrow;
    } finally {
      if (deletion.accepted) {
        // Do not trust response shape to recreate a session after the server
        // accepted a sessionless restore request.
        _vaultLoadsBlocked = true;
        ++_authContextGeneration;
        ++_vaultLoadGeneration;
        await _waitForVaultLoadCompletions();
        session = null;
        account = null;
        resetInstanceAdministration();
        identity?.dispose();
        identity = null;
        _vaultLoadsBlocked = false;
        _authenticatedUsername = null;
        stage = ClientStage.login;
        client.accessToken = null;
        noticeMessage ??= currentL10n.theServerAcceptedTheRevocationRequest;
      }
      accountLifecycleBusy = false;
      notifyListeners();
    }
  }

  Future<void> refreshVaultLifecycle() async {
    _assertEditsAllowed();
    final remoteVaults = await _requireApi().vaults();
    _rememberVaultOrganizations(remoteVaults, notify: false);
    final remoteById = {for (final vault in remoteVaults) vault.id: vault};
    final updated = <VaultDescriptor>[];
    final currentDescriptors = _vaultDescriptors.isEmpty && activeVault != null
        ? [activeVault!]
        : _vaultDescriptors;
    for (final local in currentDescriptors) {
      final remote = remoteById[local.id];
      updated.add(
        remote == null
            ? VaultDescriptor(
                id: local.id,
                role: local.role,
                activeKeyEpoch: local.activeKeyEpoch,
                membershipVersion: local.membershipVersion,
                encryptedDisplayNameEnvelope:
                    local.encryptedDisplayNameEnvelope,
                keyEnvelopes: local.keyEnvelopes,
                status: 'unavailable',
                canCancel: false,
                canWrite: false,
              )
            : local.withLifecycleFrom(remote),
      );
    }
    _vaultDescriptors = updated;
    final selected = activeVault;
    if (selected != null) {
      activeVault = updated
          .where((vault) => vault.id == selected.id)
          .firstOrNull;
    }
    final currentVault = activeVault;
    if (currentVault != null) {
      await _repository?.updateVaultAccess(
        canWrite: currentVault.canWrite,
        deletionPending: currentVault.status == 'deleting',
      );
    }
    await _cacheOfflineHosts();
    _notifyListenersIfAlive();
  }

  Future<VaultDescriptor> _changeVaultDeletionState({
    required String vaultId,
    required String username,
    required String password,
    required bool cancel,
  }) async {
    if (_membershipRefreshActive) await _membershipRefreshSettled();
    _assertEditsAllowed();
    if (vaultLifecycleBusy) throw StateError(currentL10n.aVaultStateActionIsIn);
    final vault =
        _vaultDescriptors.where((item) => item.id == vaultId).firstOrNull ??
        (activeVault?.id == vaultId ? activeVault : null);
    if (vault == null) {
      throw StateError(currentL10n.theVaultOnThisDeviceCouldnt);
    }
    if (vault.role != 'owner') {
      throw StateError(currentL10n.onlyTheVaultOwnerCanManage);
    }
    if (cancel) {
      if (vault.status != 'deleting' || !vault.canCancel) {
        throw StateError(currentL10n.thisVaultHasNoDeletionSchedule);
      }
    } else if (vault.status != 'active' || !vault.canWrite) {
      throw StateError(currentL10n.thisVaultIsntCurrentlyInAn);
    }
    final normalizedUsername = username.trim().toLowerCase();
    if (normalizedUsername.isEmpty || password.isEmpty) {
      throw FormatException(currentL10n.enterTheCurrentAccountNameAnd);
    }
    if (_authenticatedUsername != null &&
        !_isCurrentAccountName(normalizedUsername)) {
      throw FormatException(currentL10n.theReVerifiedAccountMustMatch);
    }
    if (account == null) {
      throw StateError(currentL10n.theCurrentAccountIdentityIsUnavailable);
    }
    if (password.length < 12) {
      throw FormatException(currentL10n.theMasterPasswordMustBeAt3);
    }

    vaultLifecycleBusy = true;
    notifyListeners();
    Uint8List? verifier;
    var submittedRequest = false;
    try {
      final client = _requireApi();
      final prelogin = _authenticatedUsername == null
          ? await client.prelogin(normalizedUsername)
          : await preloginCurrentAccount(client);
      if (prelogin['account_id'] != account!.accountId) {
        throw FormatException(currentL10n.thisAccountNameDoesntMatchThe);
      }
      final params = KdfParameters.fromJson(
        Map<String, dynamic>.from(prelogin['kdf'] as Map),
      );
      verifier = await crypto.deriveLoginVerifier(password, params);
      final body = <String, Object?>{
        'login_verifier': encodeBase64Url(verifier),
      };
      submittedRequest = true;
      final response = cancel
          ? await client.cancelVaultDeletion(vaultId, body)
          : await client.deleteVault(vaultId, body);
      final updated = vault.withLifecycleResponse(response);
      if (updated.role != 'owner') {
        throw FormatException(currentL10n.theVaultOwnerStateReturnedBy);
      }
      if (cancel) {
        if (updated.status != 'active' ||
            !updated.canWrite ||
            updated.requestedAt != null ||
            updated.purgeAfter != null) {
          throw FormatException(currentL10n.theRevocationStateReturnedByThe);
        }
      } else {
        if (updated.status != 'deleting' ||
            updated.canWrite ||
            !updated.canCancel ||
            !_validRfc3339(updated.requestedAt) ||
            !_validRfc3339(updated.purgeAfter)) {
          throw FormatException(currentL10n.theServerDidntReturnAValid);
        }
      }
      _replaceVaultDescriptor(updated);
      unawaited(_cacheOfflineHosts());
      if (activeVault?.id == updated.id) {
        await _repository?.updateVaultAccess(
          canWrite: updated.canWrite,
          deletionPending: updated.status == 'deleting',
        );
        if (cancel) _automaticSync.scheduleEdit();
      }
      errorMessage = null;
      _setNotice(
        cancel
            ? currentL10n.theVaultDeletionScheduleWasCancelled
            : currentL10n.theVaultDeletionScheduleWasCreated,
      );
      return updated;
    } catch (error) {
      if (submittedRequest &&
          !(error is ApiException && error.code == 'REAUTH_REQUIRED')) {
        try {
          await refreshVaultLifecycle();
        } catch (_) {
          // The action error remains visible; a later manual refresh retries.
        }
      }
      errorMessage = friendlyError(error);
      notifyListeners();
      rethrow;
    } finally {
      verifier?.fillRange(0, verifier.length, 0);
      vaultLifecycleBusy = false;
      notifyListeners();
    }
  }

  void _replaceVaultDescriptor(VaultDescriptor updated) {
    final index = _vaultDescriptors.indexWhere((item) => item.id == updated.id);
    if (index < 0) {
      _vaultDescriptors = [..._vaultDescriptors, updated];
    } else {
      final copy = [..._vaultDescriptors];
      copy[index] = updated;
      _vaultDescriptors = copy;
    }
    if (activeVault?.id == updated.id) activeVault = updated;
  }

  bool _validRfc3339(String? value) =>
      value != null && DateTime.tryParse(value)?.isUtc == true;

  /// [temporaryJumpHostId] replaces the target's saved Jump Host for this
  /// resolution only (a tab's temporary jump host); the record is unchanged.
  List<_ResolvedJumpHop> _resolveJumpHostConnection(
    HostRecord host, {
    String? temporaryJumpHostId,
  }) {
    if (temporaryJumpHostId != null) {
      host = host.copyWith(jumpHostId: temporaryJumpHostId);
    }
    final hostsById = <String, HostRecord>{
      for (final candidate in hosts) candidate.id: candidate,
      host.id: host,
    };
    final routeIssue = hostGraph.jumpHostIssue(host, hostsById);
    if (routeIssue != null) throw StateError(routeIssue);
    final reverseRoute = <_ResolvedJumpHop>[];
    var nextId = host.jumpHostId;
    while (nextId != null) {
      // Every hop connects with SSH: its SSH view (port, login) is used
      // whatever its default protocol is (checked by the route issue above).
      final jumpHost = hostsById[nextId]!.forProtocol(HostProtocol.ssh);
      final resolution = resolveHostCredential(
        host: jumpHost,
        groupId: jumpHost.groupId,
        hostCredentialId: jumpHost.credentialId,
      );
      final jumpCredential = resolution.credential;
      if (jumpCredential == null) {
        throw StateError(
          currentL10n.couldntResolveTheSshCredentialFor(
            jumpHost.name,
            resolution.connectionError,
          ),
        );
      }
      reverseRoute.add((host: jumpHost, credential: jumpCredential));
      nextId = jumpHost.jumpHostId;
    }
    return reverseRoute.reversed.toList(growable: false);
  }

  Future<String> _fingerprintConnectionCredential(
    CredentialRecord credential,
  ) async {
    final digest = await cryptography.Sha256().hash(
      utf8.encode(canonicalJson(credential.toJson())),
    );
    return base64Url.encode(digest.bytes);
  }

  /// [activate] false adds the tab without selecting it or changing the
  /// page (a background Duplicate tab).
  TerminalTabSession _addDeviceTab(HostRecord host, {bool activate = true}) {
    if (workspaceLocked || stage != ClientStage.workspace) {
      throw StateError(currentL10n.unlockTheWorkspaceFirst);
    }
    final tab = _createTerminalTab(id: _uuid.v4(), host: host);
    _terminalTabs[tab.id] = tab;
    _terminalTabOrder.add(tab.id);
    if (activate) {
      _activeTerminalTabId = tab.id;
      selectedHost = host;
      page = WorkspacePage.terminal;
    }
    _installTerminalRecovery(tab);
    remoteSessionReporter.markChanged();
    return tab;
  }

  /// Shows a terminal tab that was moved out of another Atermius window as
  /// a tab of this workspace. The session stays in that window: this tab
  /// shows what it prints and passes on what is typed, and closing it ends
  /// the session there. When that window ends the mirror instead (its
  /// session closed, or it took the tab back) the tab leaves this tab bar.
  /// Call [LiveTerminalWindowClient.confirmReady] once the tab is on screen.
  String showMovedTerminalTab(LiveTerminalWindowClient client) {
    final tab = _addDeviceTab(
      HostRecord(id: _uuid.v4(), name: client.title, address: 'localhost'),
    );
    _releaseTerminalRecovery(tab);
    tab.moved = client;
    tab.movedHostId = client.hostId;
    // A moved terminal is SSH when it offers files; otherwise the Host's
    // terminal protocol (see [movedTabHost]).
    tab.movedHostProtocol = client.canOpenFiles ? HostProtocol.ssh : null;
    tab.console = MovedTerminalConsole(client);
    tab.state = 'connected';
    // What the session printed so far, then everything it prints.
    client.attach(tab.terminal);
    notifyListeners();
    unawaited(_closeMovedTabWhenEnded(tab, client.done));
    return tab.id;
  }

  /// As [showMovedTerminalTab], for a remote desktop tab.
  String showMovedDesktopTab(MirroredDesktopSession desktop) {
    final saved = hosts.where((host) => host.id == desktop.hostId).firstOrNull;
    final tab = _addDeviceTab(
      (saved == null ? null : _movedDesktopView(saved, desktop.hostProtocol)) ??
          HostRecord(
            id: _uuid.v4(),
            name: desktop.title,
            address: 'localhost',
            protocol: HostProtocol.rdp,
          ),
    );
    _releaseTerminalRecovery(tab);
    tab.movedHostId = desktop.hostId;
    tab.movedHostProtocol = desktop.hostProtocol;
    tab.desktop = desktop;
    tab.state = desktop.state;
    desktop.addListener(() {
      if (!_isTerminalTabOpen(tab) || !identical(tab.desktop, desktop)) return;
      tab.state = desktop.state;
      _notifyListenersIfAlive();
    });
    notifyListeners();
    unawaited(_closeMovedTabWhenEnded(tab, desktop.done));
    return tab.id;
  }

  /// The saved Host a moved tab belongs to, when this Vault has it, as its
  /// view for the protocol the moved session uses.
  HostRecord? movedTabHost(TerminalTabSession tab) {
    final id = tab.movedHostId;
    final saved = id == null
        ? null
        : hosts.where((host) => host.id == id).firstOrNull;
    if (saved == null) return null;
    if (tab.desktop != null) {
      return _movedDesktopView(saved, tab.movedHostProtocol);
    }
    final protocol = tab.movedHostProtocol;
    if (protocol != null) return saved.tryForProtocol(protocol);
    final view = terminalViewOf(saved);
    return view.protocol.isTerminal ? view : null;
  }

  /// [saved] as the desktop protocol a moved desktop uses: [protocol] when
  /// known, else the Host's first desktop protocol. Null when it offers none.
  static HostRecord? _movedDesktopView(
    HostRecord saved,
    HostProtocol? protocol,
  ) {
    if (protocol != null) return saved.tryForProtocol(protocol);
    for (final candidate in saved.protocols) {
      if (!candidate.isTerminal) return saved.forProtocol(candidate);
    }
    return null;
  }

  // The session is another window's: nothing here may reconnect it.
  void _releaseTerminalRecovery(TerminalTabSession tab) {
    tab.recovery?.dispose();
    tab.recovery = null;
  }

  Future<void> _closeMovedTabWhenEnded(
    TerminalTabSession tab,
    Future<void> ended,
  ) async {
    try {
      await ended;
      if (!_controllerDisposed && _isTerminalTabOpen(tab)) {
        await closeTerminalTab(tab.id);
      }
    } on Object {
      // Closing never reports.
    }
  }

  void _installTerminalRecovery(TerminalTabSession tab) {
    if (tab.recovery != null) return;
    final savedHostId = hosts.any((h) => h.id == tab.host?.id) ? tab.host?.id : null;
    // A multi-protocol Host keeps this tab's protocol; when an edit or a sync
    // removes it, the tab is like one whose Host was deleted.
    final savedProtocol = tab.host?.protocol;
    final authGeneration = _authContextGeneration;
    final vaultGeneration = _vaultSelectionGeneration;
    final apiGeneration = _apiGeneration;
    final accountId = session?.accountId;
    final deviceId = identity?.deviceId;
    final vaultId = activeVault?.id;
    tab.recovery = SessionRecovery(
      automatic: tab.host?.protocol.isTerminal == true,
      keepSshAlive: tab.host?.protocol == HostProtocol.ssh,
      isCurrent: () => _isTerminalTabOpen(tab) && !workspaceLocked &&
          stage == ClientStage.workspace &&
          _authContextGeneration == authGeneration &&
          _vaultSelectionGeneration == vaultGeneration &&
          _apiGeneration == apiGeneration && session?.accountId == accountId &&
          identity?.deviceId == deviceId && activeVault?.id == vaultId &&
          (savedHostId == null ||
              hosts.any(
                (h) =>
                    h.id == savedHostId &&
                    (savedProtocol == null || h.supports(savedProtocol)),
              )),
      onUserRetry: () {
        if (tab.host case final host? when host.protocol.isTerminal) {
          noteHostRequested(host);
        }
      },
      reconnect: () => reconnectTerminalTab(tab.id),
    );
  }

  void _checkSshTestConnectorRoute(List<_ResolvedJumpHop> jumpRoute) {
    if (jumpRoute.length > 1 &&
        (sshConnectorForTesting != null ||
            sshConnectorWithJumpForTesting != null) &&
        sshConnectorWithRouteForTesting == null &&
        sshConnectorWithUserInfoForTesting == null &&
        sshConnectorWithCancellationForTesting == null) {
      throw StateError(currentL10n.theCurrentTestSshConnectorDoesnt2);
    }
  }

  /// Account/device/Vault/auth scope an attempt started in. A late result is
  /// attached only while every part still matches (lock and sign-out also
  /// close the tab; a Vault switch keeps tabs but ends this attempt).
  bool Function() _captureTerminalConnectScope() {
    final authGeneration = _authContextGeneration;
    final vaultGeneration = _vaultSelectionGeneration;
    final apiGeneration = _apiGeneration;
    final accountId = session?.accountId;
    final deviceId = identity?.deviceId;
    final vaultId = activeVault?.id;
    return () =>
        !_controllerDisposed &&
        !workspaceLocked &&
        _authContextGeneration == authGeneration &&
        _vaultSelectionGeneration == vaultGeneration &&
        _apiGeneration == apiGeneration &&
        session?.accountId == accountId &&
        identity?.deviceId == deviceId &&
        activeVault?.id == vaultId;
  }

  /// Registers and selects a new SSH tab before any asynchronous work so the
  /// user sees the attempt immediately and can stop or close it. With
  /// [activate] false the tab is only added to the tab bar.
  TerminalTabSession _openPendingSshTab(
    HostRecord host,
    void Function(String tabId)? onTabOpened, {
    bool activate = true,
  }) {
    if (activate) {
      selectedHost = host;
      page = WorkspacePage.terminal;
    }
    final tab = _createTerminalTab(id: _uuid.v4(), host: host);
    tab.connectionGeneration++;
    tab.state = 'connecting';
    _terminalTabs[tab.id] = tab;
    _terminalTabOrder.add(tab.id);
    if (activate) _activeTerminalTabId = tab.id;
    _installTerminalRecovery(tab);
    tab.connectProgress.begin();
    onTabOpened?.call(tab.id);
    notifyListeners();
    return tab;
  }

  void _failTerminalConnectAttempt(
    TerminalTabSession tab,
    int? progressAttempt,
    Object error,
  ) {
    if (!_isTerminalTabOpen(tab)) return;
    tab.cancelPendingSshAuthentication();
    tab.log?.markFailed(error);
    tab.state = 'failed';
    tab.errorMessage = _connectFailureMessage(error);
    tab.recovery?.update(connected: false);
    if (progressAttempt != null) {
      tab.connectProgress.fail(progressAttempt, tab.errorMessage!);
    } else if (tab.recovery?.everConnected == true) {
      _noteReconnectFailure(
        tab,
        tab.errorMessage!,
        remoteRefusal: error is RemoteAccessException,
      );
    }
    _notifyListenersIfAlive();
  }

  /// Sanitized, localized text for a connection-attempt failure.
  String _connectFailureMessage(Object error) =>
      error is StateError ? error.message : friendlyError(error);

  /// Whether the tab's progress surface may start a new attempt: it is not
  /// loading and its sign-in/Vault/device scope (the same fence automatic
  /// recovery uses) is still current. A tab from an earlier scope never
  /// borrows the current authority; the user closes it and connects again.
  bool canRetryTerminalConnect(String id) {
    final tab = _terminalTabs[id];
    return tab != null &&
        _isTerminalTabOpen(tab) && !tab.cloudEnded &&
        tab.connectProgress.isVisible &&
        !tab.connectProgress.isLoading &&
        tab.recovery?.available == true;
  }

  /// "Stop loading": ends the tab's pending initial attempt but keeps the tab
  /// with its retry/close controls. Cancellable sockets, relay channels,
  /// desktop engines and console processes are closed now; any result that
  /// arrives later (including from requests that cannot be cancelled) is
  /// discarded by the attempt generation and never attached.
  Future<void> cancelTerminalConnect(String id) async {
    final tab = _terminalTabs[id];
    if (tab == null || !_isTerminalTabOpen(tab)) return;
    if (!tab.connectProgress.cancel()) return;
    if (tab.remoteSpawnedHost) return _remoteHostRequester.detach(tab);
    if (tab.remote != null) {
      _remoteViewer.opens.cancel(tab);
      await closeTerminalTab(id);
      return;
    }
    tab.recovery?.blockAutomatic();
    tab.connectionGeneration++;
    tab.cancelPendingSshAuthentication();
    final cancellation = tab.connectionCancellation;
    tab.connectionCancellation = null;
    tab.telnetCancellation?.cancel();
    tab.telnetCancellation = null;
    tab.resetOutputCoalescer(flushPending: false);
    _closePendingConsole(tab);
    final output = tab.outputSubscription;
    final connection = tab.connection, telnet = tab.telnet;
    final desktop = tab.desktop, console = tab.console;
    tab.outputSubscription = null;
    tab.connection = null;
    tab.telnet = null;
    tab.console = null;
    tab.log?.markClosed(SessionLogEndReason.user);
    tab.state = 'disconnected';
    tab.errorMessage = null;
    tab.recovery?.update(connected: false);
    _notifyListenersIfAlive();
    await cancellation?.cancel();
    // The desktop object stays on the tab (closed) until retry replaces it or
    // the tab closes, so its view never paints a disposed display.
    await desktop?.close();
    try {
      await console?.close();
    } catch (_) {}
    await _cleanupEndedTerminalConnection(output, connection);
    await telnet?.close();
  }

  /// "Retry" from the progress surface: a new attempt in the same tab, using
  /// the Host, credential and scope that are current now.
  Future<void> retryTerminalConnect(String id) async {
    final tab = _terminalTabs[id];
    if (tab == null || !canRetryTerminalConnect(id)) return;
    if (tab.host case final host?) noteHostRequested(host);
    try {
      if (tab.cloudVaultId != null) {
        if (tab.cloudSession != null) { await _attachCloudSsh(tab); }
        else if (tab.host case final host?) { await closeTerminalTab(id); await openCloudSshTab(host); }
        return;
      }
      if (tab.consoleShell != null || tab.consoleSerialPort != null) {
        await _openConsoleTab(
          shell: tab.consoleShell,
          serialPort: tab.consoleSerialPort,
          baudRate: tab.consoleBaudRate ?? 115200,
          reuseTab: tab,
        );
        return;
      }
      final saved = tab.host;
      if (saved == null) return;
      final host = _hostSavedNow(saved);
      if (tab.sourceErrorCode != null) {
        // Its Connection Source was unavailable: decide it again like a new
        // connect (fresh directory, Server acknowledgement prompt).
        await _openHostBySource(
          host,
          reuseTab: tab,
          sourceOverride: tab.sourceOverride,
          allowServerSync: tab.sourceAllowsServerSync,
        );
      } else if (host.protocol.isTerminal) {
        await _openTerminalTab(host, reuseTab: tab);
      } else {
        await _openDesktopTab(host, reuseTab: tab);
      }
    } on Object catch (error) {
      // Attempts report their own sanitized failure. A precondition that
      // failed before the attempt began (for example a credential removed
      // from the current Vault) is shown in the same surface.
      final message = _connectFailureMessage(error);
      final progress = tab.connectProgress;
      if (_isTerminalTabOpen(tab) &&
          progress.isVisible &&
          !progress.isLoading &&
          progress.error != message) {
        tab.state = 'failed';
        tab.errorMessage = message;
        progress.fail(progress.begin(), message);
        _notifyListenersIfAlive();
      }
    }
  }

  /// The temporary jump host of a tab, when it is still a saved Host.
  HostRecord? temporaryJumpHostFor(String id) {
    final jumpId = _terminalTabs[id]?.temporaryJumpHostId;
    if (jumpId == null) return null;
    return savedHostView(jumpId, HostProtocol.ssh);
  }

  /// Whether the failed/stopped surface of [id] may offer a temporary jump
  /// host: an SSH tab whose retry is allowed.
  bool canUseTemporaryJumpHost(String id) =>
      _terminalTabs[id]?.host?.protocol == HostProtocol.ssh &&
      // A Host that runs on another device uses that device's route.
      _terminalTabs[id]?.remoteSpawnedHost != true &&
      _terminalTabs[id]?.cloudVaultId == null && canRetryTerminalConnect(id);

  /// Retries [id] through [jumpHostId] (null: the Host's saved route again).
  /// The choice lives on the tab only; the Host record is not changed.
  Future<void> retryTerminalConnectVia(String id, String? jumpHostId) async {
    final tab = _terminalTabs[id];
    if (tab == null || !canUseTemporaryJumpHost(id)) return;
    tab.temporaryJumpHostId = jumpHostId;
    _notifyListenersIfAlive();
    await retryTerminalConnect(id);
  }

  Future<void> reconnectTerminalTab(String id) async {
    final tab = _terminalTabs[id];
    if (tab == null || tab.recovery?.available != true ||
        tab.state == 'connecting' || tab.state == 'connected') return;
    final savedHost = tab.host;
    if (savedHost == null) return;
    final host = _hostSavedNow(savedHost);
    try {
      if (tab.cloudSession != null) {
        await _attachCloudSsh(tab);
      } else if (tab.desktop != null) {
        // The latest saved Host, so mappings saved since the first connect
        // apply (the session keeps its in-session display choice).
        await tab.desktop!.reconnect(host: host);
      } else {
        await _openTerminalTab(host, reuseTab: tab);
      }
    } on SshHostKeyVerificationException {
      tab.recovery?.blockAutomatic();
      rethrow;
    } finally {
      if (_isTerminalTabOpen(tab)) {
        tab.recovery?.update(
          connected: tab.state == 'connected',
          connecting: tab.state == 'connecting',
        );
      }
    }
  }

  /// Ends the transport while retaining the tab, layout and scrollback.
  Future<void> disconnectTerminalTab(String id) async {
    final tab = _terminalTabs[id];
    if (tab == null || !_isTerminalTabOpen(tab) || workspaceLocked) return;
    if (tab.cloudSession != null) {
      tab.recovery?.blockAutomatic();
      tab.connectProgress.cancel();
      tab.connectionGeneration++;
      final cloud = tab.cloudSsh;
      final output = tab.outputSubscription;
      tab.cloudSsh = null;
      tab.outputSubscription = null;
      tab.state = 'disconnected';
      tab.recovery?.update(connected: false);
      _notifyListenersIfAlive();
      await cloud?.close();
      await output?.cancel();
      return;
    }
    if (tab.remoteSpawnedHost) return _remoteHostRequester.detach(tab);
    if (tab.console != null) return closeTerminalTab(id);
    if (tab.desktop != null) return;
    tab.recovery?.blockAutomatic();
    // A disconnect during the initial attempt is the same as stop loading.
    tab.connectProgress.cancel();
    tab.connectionGeneration++;
    tab.cancelPendingSshAuthentication();
    final cancellation = tab.connectionCancellation;
    tab.connectionCancellation = null;
    tab.telnetCancellation?.cancel();
    tab.telnetCancellation = null;
    tab.resetOutputCoalescer(flushPending: false);
    _closePendingConsole(tab);
    final connection = tab.connection, telnet = tab.telnet;
    final output = tab.outputSubscription;
    tab.outputSubscription = null;
    tab.connection = null;
    tab.telnet = null;
    tab.sftp = null;
    tab.sftpOpening = null;
    _tmuxOperationCancellations.remove(id)?.cancel();
    _tmuxAttachHandles.remove(id)?.close();
    _clearShellIntegrationFor(tab);
    tab.log?.markClosed(SessionLogEndReason.user);
    tab.state = 'disconnected';
    tab.errorMessage = null;
    tab.recovery?.update(connected: false);
    _notifyListenersIfAlive();
    await cancellation?.cancel();
    await _cleanupEndedTerminalConnection(output, connection);
    await telnet?.close();
  }

  Future<void> _openDesktopTab(
    HostRecord host, {
    void Function(String)? onTabOpened,
    TerminalTabSession? reuseTab,
    bool userStarted = true,
    bool activate = true,
    RemoteSourcePlan? sourcePlan,
    HostConnectionSource? sourceOverride,
  }) async {
    // A retry decides the source again (no plan handed in).
    final plan =
        sourcePlan ??
        _checkedSourcePlan(
          host,
          reuseTab: reuseTab,
          sourceOverride: sourceOverride,
          onTabOpened: onTabOpened,
          activate: activate,
        );
    if (plan == null) return;
    final viaDevice = plan.route == RemoteSourceRoute.device;
    final client = _requireApi();
    final deviceId = identity?.deviceId;
    if ((plan.route != RemoteSourceRoute.local ||
            !DesktopSession.supportsDirect(host.protocol)) &&
        (deviceId == null || session == null)) {
      throw StateError(currentL10n.remoteDesktopRequiresASignIn);
    }
    final issue = host.validate();
    if (issue != null) throw StateError(issue);
    // A retry replaces the never-connected desktop session of the same tab;
    // it needs the tab's scope (the recovery fence) to still be current.
    if (reuseTab != null &&
        (!_isTerminalTabOpen(reuseTab) ||
            reuseTab.recovery?.available != true)) {
      return;
    }
    final tab = reuseTab ?? _addDeviceTab(host, activate: activate);
    if (reuseTab == null) tab.sourceOverride = sourceOverride;
    tab.remoteDeviceId = plan.deviceId;
    tab.sourceRoute = plan.route;
    tab.sourceErrorCode = null;
    final previousDesktop = reuseTab?.desktop;
    final reviewedVault = activeVault?.id;
    final reviewedAccount = session?.accountId;
    final reviewedDevice = identity?.deviceId;
    bool current() =>
        _isTerminalTabOpen(tab) &&
        !workspaceLocked &&
        stage == ClientStage.workspace &&
        activeVault?.id == reviewedVault &&
        session?.accountId == reviewedAccount &&
        identity?.deviceId == reviewedDevice;
    final desktop = DesktopSession(
      serverSound: () =>
          instance?.capabilities.contains('desktop_audio_v1') ?? false,
      directConnectionForTesting: desktopConnectionForTesting,
      onUserReconnect: () => noteHostRequested(host),
      openSshTunnel: (target, cancellation) async {
        bool active() =>
            current() &&
            tab.recovery?.available == true &&
            !cancellation.isCancelled;
        if (!active()) throw const SshConnectCancelledException();
        final route = _resolveJumpHostConnection(target);
        tab.verifiedHostKeys.clear();
        tab.sshAuthenticationCancelled = Completer<void>();
        final attempt = tab.connectProgress.attempt;
        try {
          final tunnel = await _connectWithVerifiedHostKeys<DesktopSshTunnel>(
            tab: tab,
            reviewTabId: tab.id,
            hostCount: route.length,
            attemptCurrent: active,
            advance: (stage) => tab.connectProgress.advance(attempt, stage),
            initialKnownHostAccountId: reviewedAccount,
            initialKnownHostDeviceId: reviewedDevice,
            initialKnownHostVaultId: reviewedVault,
            close: (tunnel) => tunnel.close(),
            connect: (verify) =>
                SshService(
                  api: client,
                  deviceId: reviewedDevice!,
                  knownHostDecisionLock: _knownHostDecisionLock,
                  // The first jump host is dialled through the source.
                  useRelay: _sshUseRelay(plan),
                  directSocketConnector: _sourceSocketConnector(
                    plan,
                    tabId: tab.id,
                    protocol: 'ssh',
                    cancel: cancellation.whenCancelled,
                  ),
                ).openDesktopTunnel(
                  desktop: target,
                  jumpHops: [
                    for (final hop in route)
                      SshJumpHop(
                        host: hop.host,
                        credential: hop.credential,
                        verifyHostKey: (type, fingerprint) =>
                            verify(hop.host, type, fingerprint),
                      ),
                  ],
                  knownHostDecisionScope:
                      _requireRepository().knownHostDecisionScope,
                  cancellation: cancellation,
                  onUserInfoRequest: (host, request) =>
                      _requestSshUserInfo(tab, host, request),
                ),
          );
          if (active()) return tunnel;
          await tunnel.close();
          throw const SshConnectCancelledException();
        } catch (error) {
          throw StateError(_connectFailureMessage(error));
        }
      },
      // A remote client without a jump host: the route tunnel (§7.6).
      openRemoteRoute: viaDevice && !plan.desktopBridge
          ? (target, cancellation) async {
              bool active() =>
                  current() &&
                  tab.recovery?.available == true &&
                  !cancellation.isCancelled;
              if (!active()) throw const SshConnectCancelledException();
              final deviceId = plan.deviceId!;
              final RemoteRouteTunnel tunnel;
              try {
                tunnel = await openRemoteRouteTunnel(
                  openChannel: (cancel) => _openRemoteEgressChannel(
                    deviceId,
                    target.address,
                    target.port,
                    protocol: target.protocol.name,
                    tabId: tab.id,
                    cancel: Future.any([cancel, cancellation.whenCancelled]),
                  ),
                  describeError: friendlyError,
                );
              } catch (error) {
                throw StateError(friendlyError(error));
              }
              if (!active()) {
                await tunnel.close();
                throw const SshConnectCancelledException();
              }
              return DesktopSshTunnel(tunnel.port, tunnel.close, tunnel.ended);
            }
          : null,
      reconnectAllowed: () => current() && tab.recovery?.available == true,
      // "Restore connection" in the view resolves the Host saved now.
      latestHost: (id) => hosts.where((h) => h.id == id).firstOrNull,
      saveRdpCertificate: (reviewed, pin) async {
        final saved = await RdpCertificatePersistence.saveCloud(
          controller: this,
          reviewed: reviewed,
          pin: pin,
          isCurrent: current,
        );
        if (!current()) throw StateError(currentL10n.theWorkspaceChanged);
        tab.host = saved;
        return saved;
      },
      saveOperatingSystem: (connected, system) async {
        final vaultId = reviewedVault;
        if (vaultId == null) return null;
        final saved = await HostOperatingSystemPersistence.saveCloud(
          controller: this,
          connectedHost: connected,
          observation: system,
          vaultId: vaultId,
          isCurrentConnection: current,
        );
        if (saved == null || !current()) return null;
        tab.host = saved;
        _notifyListenersIfAlive();
        return saved;
      },
      // In-session display changes persist at the current Host revision and
      // only while the same vault/account/device workspace is active.
      saveDisplaySettings: (updated) async {
        final saved = await DesktopDisplayPersistence.saveCloud(
          controller: this,
          updated: updated,
          isCurrent: current,
        );
        if (!current()) throw StateError(currentL10n.theWorkspaceChanged);
        tab.host = saved;
        _notifyListenersIfAlive();
        return saved;
      },
    );
    desktop.saveDeviceSettings = (updated) async {
      final saved = await DesktopDisplayPersistence.saveCloud(
        controller: this,
        updated: updated,
        isCurrent: current,
        devices: true,
      );
      if (!current()) throw StateError(currentL10n.theWorkspaceChanged);
      tab.host = saved;
      _notifyListenersIfAlive();
      return saved;
    };
    final progressAttempt = tab.connectProgress.begin(ConnectStage.connecting);
    tab.host = host;
    tab.state = 'connecting';
    tab.errorMessage = null;
    tab.desktop = desktop;
    desktop.addListener(() {
      if (!_isTerminalTabOpen(tab) || !identical(tab.desktop, desktop)) return;
      final progress = tab.connectProgress;
      if (progress.isCurrent(progressAttempt)) {
        switch (desktop.state) {
          case 'connected':
            if (!current()) {
              // The first frame arrived after the account/Vault scope this
              // attempt was started in ended: never show it.
              unawaited(desktop.close());
              tab.state = 'failed';
              tab.errorMessage = currentL10n.theWorkspaceChanged;
              progress.fail(progressAttempt, currentL10n.theWorkspaceChanged);
              tab.recovery?.update(connected: false);
              _notifyListenersIfAlive();
              return;
            }
            progress.succeed(progressAttempt);
          case 'certificate':
            progress.advance(progressAttempt, ConnectStage.awaitingUser);
          case 'connecting':
            // Waiting for the user in an Android permission prompt.
            progress.advance(
              progressAttempt,
              desktop.awaitingPermission
                  ? ConnectStage.awaitingUser
                  : ConnectStage.connecting,
            );
          case 'disconnected':
            progress.fail(
              progressAttempt,
              desktop.error ?? currentL10n.theRemoteDesktopConnectionFailed,
            );
        }
      }
      tab.state = desktop.state;
      tab.errorMessage = desktop.error;
      tab.recovery?.update(
        connected: desktop.state == 'connected',
        connecting:
            desktop.state == 'connecting' || desktop.state == 'certificate',
      );
      _notifyListenersIfAlive();
    });
    if (previousDesktop != null) {
      // Closed now; released once the view has swapped to the new session.
      unawaited(previousDesktop.close());
      SchedulerBinding.instance.addPostFrameCallback(
        (_) => previousDesktop.dispose(),
      );
      SchedulerBinding.instance.ensureVisualUpdate();
    }
    if (reuseTab == null) onTabOpened?.call(tab.id);
    notifyListeners();
    switch (plan.route) {
      case RemoteSourceRoute.device when plan.desktopBridge:
        // Browser: the server's guacd dials through the device (§7.9b).
        await desktop.connectViaRemoteServer(
          host,
          openBridge: (target) => openServerDesktopViaRemote(
            requester: _sourceRequester,
            api:
                _remoteAccessApiFactory?.call(_remoteAccessHost) ??
                ApiClientRemoteAccessApi(_requireApi()),
            deviceId: plan.deviceId!,
            host: target,
            pinPrompt: (request) =>
                _remoteAccessHost.askRemotePin(tab.id, request),
          ),
          describeError: (error) => error is RemoteAccessException
              ? remoteSourceErrorText(
                  error,
                  deviceName: _sourceDeviceName(plan.deviceId),
                )
              : friendlyError(error),
        );
      case RemoteSourceRoute.device:
        // Native engines (and the local guacd on Linux without the engine)
        // dial the route tunnel; a jump host's first hop goes through it.
        await desktop.connectLocal(host, userStarted: userStarted);
      case RemoteSourceRoute.server:
        // The server desktop gateway (a jump host: hop 0 over the relay).
        await desktop.connect(client, deviceId!, host);
      case RemoteSourceRoute.local:
        if (DesktopSession.supportsDirect(host.protocol) ||
            (!kIsWeb && host.jumpHostId != null)) {
          await desktop.connectLocal(host, userStarted: userStarted);
        } else {
          await desktop.connect(client, deviceId!, host);
        }
    }
  }

  bool get cloudSshAvailable =>
      api != null &&
      session != null &&
      instance?.capabilities.contains('cloud_ssh') == true &&
      activeVault?.canWrite == true;

  /// Whether [host] can open in Server Sync: it offers SSH (whatever its
  /// default protocol is; its SSH view is used) and nothing in its SSH setup
  /// needs this device.
  bool canStartCloudSsh(HostRecord host) {
    if (!cloudSshAvailable) return false;
    final saved = savedHostView(host.id, HostProtocol.ssh) ??
        (hosts.any((candidate) => candidate.id == host.id)
            ? null
            : host.tryForProtocol(HostProtocol.ssh));
    if (saved == null) return false;
    return saved.protocol == HostProtocol.ssh &&
        saved.jumpHostId == null &&
        saved.portForwardProfiles.isEmpty &&
        resolveHostCredential(
          host: saved,
          groupId: saved.groupId,
          hostCredentialId: saved.credentialId,
        ).credential?.certificate == null;
  }

  Future<bool> prefersCloudSsh() async {
    final baseUrl = api?.baseUrl;
    final account = session?.accountId;
    if (baseUrl == null || account == null) return false;
    try {
      return await secureStore
          .prefersCloudSsh(baseUrl, account)
          .timeout(const Duration(seconds: 2));
    } on Object {
      return false;
    }
  }

  Future<void> setPrefersCloudSsh(bool enabled) {
    final baseUrl = api?.baseUrl;
    final account = session?.accountId;
    if (baseUrl == null || account == null || workspaceLocked) {
      throw StateError(currentL10n.theWorkspaceChanged);
    }
    return secureStore.setPrefersCloudSsh(baseUrl, account, enabled);
  }

  /// Saves [source] as the Connection Source of [host] (null: unset), as
  /// the editor would (design §13.1). Choosing Server here acknowledges it
  /// on this device (I35): the user picked it, having seen
  /// `cloudSshTrustNotice`.
  Future<void> setHostConnectionSource(
    HostRecord host,
    HostConnectionSource? source,
  ) async {
    final scopeCurrent = _captureTerminalConnectScope();
    await _serializeGroupMutation(() {
      if (!scopeCurrent()) throw StateError(currentL10n.theWorkspaceChanged);
      return _saveHostFromEditor(
        original: host,
        edited: HostConnectionSource.write(host, source),
      );
    });
    if (source == HostConnectionSource.server) {
      await acknowledgeServerSource(host);
    }
  }

  /// Whether this server offers a Server source for [protocol] (design
  /// §7.9a): Server Sync or the relay for SSH, the relay for Telnet, the
  /// desktop gateway for RDP and VNC.
  bool serverSourceAvailable(HostProtocol protocol) =>
      SourceRouter.serverTransport(
        protocol,
        instance?.capabilities ?? const <String>[],
        allowCloudSsh: activeVault?.canWrite == true,
      ) != null;

  CloudSshApi _cloudApiFor(TerminalTabSession tab) {
    if (workspaceLocked ||
        stage != ClientStage.workspace ||
        activeVault?.id != tab.cloudVaultId ||
        session?.accountId != tab.cloudAccountId ||
        api?.baseUrl != tab.cloudServerUrl) {
      throw StateError(currentL10n.theWorkspaceChanged);
    }
    return CloudSshApi(_requireApi(), tab.cloudVaultId!);
  }

  Future<void> openCloudSshTab(HostRecord host, {bool activate = true}) =>
      _openCloudSshTab(host, activate: activate);

  Future<void> openServerSyncTab(
    HostRecord host, {
    String? resumeSessionId,
    void Function(String tabId)? onTabOpened,
    bool activate = true,
  }) => _openCloudSshTab(
    host,
    activate: activate,
    reuseHost: true,
    resumeSessionId: resumeSessionId,
    onTabOpened: onTabOpened,
  );

  Future<void> _openCloudSshTab(
    HostRecord host, {
    required bool activate,
    bool reuseHost = false,
    String? resumeSessionId,
    void Function(String tabId)? onTabOpened,
  }) async {
    // Server Sync is SSH: a multi-protocol Host opens its SSH view.
    host = _hostSavedNow(host.tryForProtocol(HostProtocol.ssh) ?? host);
    if (!canStartCloudSsh(host)) {
      throw StateError(currentL10n.cloudSshUnsupported);
    }
    if (resumeSessionId == null) {
      final gate = _maintenanceGate(host);
      if (gate != null && !await gate) return;
    }
    final tab = _addDeviceTab(host, activate: activate);
    noteHostRequested(host);
    tab.cloudVaultId = activeVault!.id;
    tab.cloudAccountId = session!.accountId;
    tab.cloudServerUrl = api!.baseUrl;
    final generation = ++tab.connectionGeneration;
    final cloud = _cloudApiFor(tab);
    final progress = tab.connectProgress.begin(ConnectStage.connecting);
    final scopeCurrent = _captureTerminalConnectScope();
    bool current() =>
        _isTerminalTabOpen(tab) &&
        tab.connectionGeneration == generation &&
        scopeCurrent();
    notifyListeners();
    onTabOpened?.call(tab.id);
    try {
      final cloudId = resumeSessionId ?? (reuseHost
          ? _uuid.v5(
              Uuid.NAMESPACE_URL,
              'atermius-server-sync|${session!.accountId}|${activeVault!.id}|${host.id}',
            )
          : tab.id);
      if (reuseHost || resumeSessionId != null) {
        final windows = await cloud.list();
        if (!current()) return;
        final existing = windows.where((window) =>
          resumeSessionId != null
              ? window.id == resumeSessionId && window.hostId == host.id
              : window.hostId == host.id,
        ).firstOrNull;
        if (existing != null) {
          tab.cloudSession = existing;
          await _attachCloudSsh(tab);
          return;
        }
        if (resumeSessionId != null) {
          tab.cloudEnded = true;
          throw StateError(currentL10n.sshSessionClosed);
        }
      }
      final resolution = resolveHostCredential(
        host: host,
        groupId: host.groupId,
        hostCredentialId: host.credentialId,
      );
      final credential = resolution.credential;
      if (credential == null) throw StateError(resolution.connectionError);
      final hostSnapshot = canonicalJson(host.toJson());
      final credentialSnapshot = canonicalJson(credential.toJson());
      // The same synchronized, explicit host-key approval used by direct SSH.
      final description = await _connectWithVerifiedHostKeys<CloudSshSession>(
        tab: tab,
        reviewTabId: tab.id,
        hostCount: 1,
        attemptCurrent: current,
        advance: (stage) => tab.connectProgress.advance(progress, stage),
        initialKnownHostAccountId: tab.cloudAccountId,
        initialKnownHostDeviceId: identity?.deviceId,
        initialKnownHostVaultId: tab.cloudVaultId,
        close: (_) async {},
        connect: (verify) async {
          final key = await cloud.probe(host);
          if (!current()) throw const SshConnectCancelledException();
          final algorithm = key['algorithm'] as String;
          final fingerprint = key['fingerprint'] as String;
          if (!await verify(host, algorithm, fingerprint)) {
            throw const SshHostKeyVerificationException(
              SshHostKeyFailure.rejected,
            );
          }
          if (!current()) throw const SshConnectCancelledException();
          final latestCredential = resolveHostCredential(
            host: host,
            groupId: host.groupId,
            hostCredentialId: host.credentialId,
          ).credential;
          if (canonicalJson(_hostSavedNow(host).toJson()) != hostSnapshot ||
              latestCredential == null ||
              canonicalJson(latestCredential.toJson()) != credentialSnapshot) {
            throw StateError(currentL10n.theWorkspaceChanged);
          }
          try {
            return await cloud.start(
              id: cloudId,
              host: host,
              credential: credential,
              fingerprint: fingerprint,
              windowName:
                  '${host.name} · ${DateTime.now().toLocal().toIso8601String().substring(11, 19)}',
            );
          } on ApiException catch (error) {
            if (error.code == 'CLOUD_SSH_EXISTS') {
              final windows = await cloud.list();
              if (!current()) throw const SshConnectCancelledException();
              final existing = windows.where((window) =>
                  window.id == cloudId && window.hostId == host.id).firstOrNull;
              if (existing != null) return existing;
            }
            if (error.statusCode != 404) rethrow;
            throw StateError(currentL10n.cloudSshHostNeedsSync);
          }
        },
      );
      if (!current()) return; // The created cloud window remains discoverable.
      tab.cloudSession = description;
      await _attachCloudSsh(tab);
    } catch (error) {
      if (current()) {
        tab.state = 'failed';
        tab.errorMessage = friendlyError(error);
        tab.connectProgress.fail(progress, tab.errorMessage!);
        notifyListeners();
      }
      rethrow;
    }
  }

  Future<void> joinCloudSshSession(CloudSshSession description) async {
    if (!cloudSshAvailable || workspaceLocked) {
      throw StateError(currentL10n.theWorkspaceChanged);
    }
    for (final tab in terminalTabs) {
      if (tab.cloudSession?.id == description.id &&
          !tab.closed &&
          !tab.cloudEnded &&
          tab.cloudVaultId == activeVault?.id &&
          tab.cloudAccountId == session?.accountId &&
          tab.cloudServerUrl == api?.baseUrl) {
        activateTerminalTab(tab.id);
        showWorkspacePage(WorkspacePage.terminal);
        if (tab.cloudSsh == null && tab.state != 'connecting') {
          await _attachCloudSsh(tab);
        }
        return;
      }
    }
    // Server Sync sessions are SSH: a multi-protocol Host's SSH view.
    final host =
        savedHostView(description.hostId, HostProtocol.ssh) ??
        HostRecord(
          id: description.hostId,
          name: description.hostName,
          address: 'cloud',
        );
    final tab = _addDeviceTab(host);
    tab.cloudVaultId = activeVault!.id;
    tab.cloudAccountId = session!.accountId;
    tab.cloudServerUrl = api!.baseUrl;
    tab.cloudSession = description;
    notifyListeners();
    await _attachCloudSsh(tab);
  }

  Future<void> _attachCloudSsh(TerminalTabSession tab) async {
    final cloud = _cloudApiFor(tab);
    if (tab.cloudEnded) return;
    final generation = ++tab.connectionGeneration;
    final scopeCurrent = _captureTerminalConnectScope();
    bool tabCurrent() =>
        _isTerminalTabOpen(tab) &&
        tab.connectionGeneration == generation &&
        !workspaceLocked;
    bool current() => tabCurrent() && scopeCurrent();
    final previous = tab.cloudSsh;
    final previousOutput = tab.outputSubscription;
    tab.cloudSsh = null;
    tab.outputSubscription = null;
    tab.cloudRoster.value = null;
    tab.state = 'connecting';
    final progress = tab.connectProgress.begin(ConnectStage.connecting);
    _notifyListenersIfAlive();
    try {
      await previous?.close();
      await previousOutput?.cancel();
      if (!current()) return;
      void resized(int columns, int rows) {
        if (!tabCurrent() || tab.cloudSsh == null) return;
        _applySessionSize(tab, columns, rows);
        _cloudSizeApplied(tab, columns, rows);
      }

      final CloudSshAttachment attachment;
      if (tab.directJoin) {
        final join = _terminalJoinContext(tab.cloudVaultId!);
        if (join == null) throw StateError(currentL10n.theWorkspaceChanged);
        attachment = await TerminalJoinAttachment.attach(
          join: join,
          sessionId: tab.cloudSession!.id,
          columns: tab.terminal.viewWidth,
          rows: tab.terminal.viewHeight,
          onResize: resized,
        );
      } else {
        attachment = await cloud.attach(
          tab.cloudSession!.id,
          collaboration: cloudSshJoinSupported,
          onResize: resized,
        );
      }
      if (!current()) {
        await attachment.close();
        return;
      }
      tab.cloudSsh = attachment;
      resetTerminalForNewSession(tab.terminal);
      final snapshotSize = (attachment.columns, attachment.rows);
      if (tab.cloudGuest) {
        // A guest follows the window's size until given the keyboard.
        tab.cloudSizeDecided = true;
        tab.cloudSizeOwner = false;
      } else if (!tab.cloudSizeDecided) {
        // A window that no other device has open sizes the PTY to itself;
        // joining one that is open elsewhere keeps that device's size.
        tab.cloudSizeDecided = true;
        tab.cloudSizeOwner = (tab.cloudSession?.attachedDevices ?? 0) == 0;
      } else if (tab.cloudSizeOwner &&
          tab.cloudOwnedSize != snapshotSize &&
          !tab.cloudSizesInFlight.contains(snapshotSize)) {
        // Back after a dropped link, and another device resized the PTY
        // meanwhile: that device decides now.
        tab.cloudSizeOwner = false;
      }
      tab.cloudSizesInFlight.clear();
      tab.cloudPendingSize = null;
      _applySessionSize(tab, attachment.columns, attachment.rows);
      _cloudSizeApplied(
        tab,
        attachment.columns,
        attachment.rows,
        snapshot: true,
      );
      final grid = tab.viewGrid;
      if (tab.cloudSizeOwner && grid != null) {
        _sendCloudSize(tab, grid.$1, grid.$2);
      }
      tab.outputSubscription = attachment.output.listen((text) {
        if (!tabCurrent() || !identical(tab.cloudSsh, attachment)) return;
        tab.cloudRenderingOutput = true;
        try {
          tab.terminal.write(text);
        } finally {
          tab.cloudRenderingOutput = false;
        }
        tab.publishOutputToFanout(text);
      });
      tab.state = 'connected';
      tab.errorMessage = null;
      tab.connectProgress.succeed(progress);
      tab.recovery?.update(connected: true);
      void rosterChanged() {
        if (!tabCurrent() || !identical(tab.cloudSsh, attachment)) return;
        _cloudRosterChanged(tab, attachment.roster.value);
      }

      attachment.roster.addListener(rosterChanged);
      rosterChanged();
      _notifyListenersIfAlive();
      unawaited(
        attachment.done.then((_) {
          if (!tabCurrent() || !identical(tab.cloudSsh, attachment)) return;
          tab.cloudSsh = null;
          tab.state = 'disconnected';
          tab.cloudEnded = attachment.remoteEnded || attachment.removed;
          tab.cloudRoster.value = null;
          tab.cloudResizeDebounce?.cancel();
          final follow = tab.sizeFollow.value;
          if (follow != null && follow.canTake) {
            tab.sizeFollow.value = TerminalSizeFollow(
              follow.columns,
              follow.rows,
            );
          }
          if (tab.cloudEnded) {
            tab.sizeFollow.value = null;
            tab.recovery?.dispose();
            tab.recovery = null;
            tab.terminal.write(
              '\r\n${attachment.removed ? currentL10n.sessionJoinRemoved : currentL10n.sshSessionClosed}\r\n',
            );
          }
          tab.recovery?.update(
            connected: false,
            disconnectReason: 'transport_error',
          );
          _notifyListenersIfAlive();
        }),
      );
    } catch (error) {
      if (current()) {
        tab.state = 'disconnected';
        // The approval lapsed or the window is gone: a guest has to ask again.
        tab.errorMessage =
            tab.cloudGuest && error is ApiException && error.statusCode == 404
            ? currentL10n.sessionJoinAccessEnded
            : error is TerminalJoinUntrusted
            ? currentL10n.sessionJoinUnverified
            : friendlyError(error);
        if (error is ApiException && error.statusCode == 404) {
          tab.cloudEnded = true;
          tab.recovery?.dispose();
          tab.recovery = null;
        }
        tab.connectProgress.fail(progress, tab.errorMessage!);
        tab.recovery?.update(connected: false);
        _notifyListenersIfAlive();
      }
      rethrow;
    } finally {
      if (tabCurrent() && !scopeCurrent() && tab.connectProgress.cancel()) {
        tab.state = 'disconnected';
        _notifyListenersIfAlive();
      }
    }
  }

  /// Whether this server lets members share a running Server Sync window.
  bool get cloudSshJoinSupported =>
      instance?.capabilities.contains(remoteSourceCloudSshCapability) == true &&
      instance?.capabilities.contains(cloudSshJoinCapability) == true;

  /// Joining needs no write access: a viewer may watch.
  bool get cloudSshJoinAvailable =>
      api != null && session != null && cloudSshJoinSupported;

  /// Whether this server lets members ask into each other's directly
  /// connected terminals.
  bool get terminalJoinAvailable =>
      api != null &&
      session != null &&
      instance?.capabilities.contains(terminalJoinCapability) == true;

  /// Whether a colleague's session of either kind can be asked for.
  bool get sessionJoinAvailable =>
      cloudSshJoinAvailable || terminalJoinAvailable;

  /// The sessions of colleagues in [vaultId] that can be asked for, newest
  /// first, hosted and direct together.
  Future<List<CloudSshJoinable>> joinableSessions(String vaultId) async {
    final client = api;
    if (client == null) return const [];
    // One kind being switched off must not hide the other.
    ApiException? refused;
    var answered = false;
    Future<List<CloudSshJoinable>> read(
      Future<List<CloudSshJoinable>> Function() list,
    ) async {
      try {
        final windows = await list();
        answered = true;
        return windows;
      } on ApiException catch (error) {
        if (error.statusCode != 404 && error.statusCode != 503) rethrow;
        refused = error;
        return const [];
      }
    }

    final lists = await Future.wait([
      if (cloudSshJoinAvailable)
        read(CloudSshApi(client, vaultId).joinable),
      if (terminalJoinAvailable)
        read(TerminalJoinApi(client, vaultId).joinable),
    ]);
    if (!answered && refused != null) throw refused!;
    return CloudSshJoinable.merged(
      lists.firstOrNull ?? const [],
      lists.length > 1 ? lists[1] : const [],
    );
  }

  /// How to ask for [window].
  SharedJoinApi sessionJoinApi(String vaultId, CloudSshJoinable window) =>
      window.direct
      ? TerminalJoinApi(_requireApi(), vaultId)
      : CloudSshApi(_requireApi(), vaultId);

  /// Opens a colleague's window after its starter approved the request.
  Future<void> openGuestCloudSshTab(CloudSshJoinable window) async {
    final available = window.direct
        ? terminalJoinAvailable
        : cloudSshJoinAvailable;
    if (!available || workspaceLocked) {
      throw StateError(currentL10n.theWorkspaceChanged);
    }
    for (final tab in terminalTabs) {
      if (tab.cloudSession?.id == window.sessionId &&
          tab.cloudGuest &&
          !tab.closed &&
          tab.cloudVaultId == activeVault?.id &&
          tab.cloudAccountId == session?.accountId) {
        activateTerminalTab(tab.id);
        showWorkspacePage(WorkspacePage.terminal);
        if (tab.cloudSsh == null && tab.state != 'connecting') {
          tab.cloudEnded = false;
          await _attachCloudSsh(tab);
        }
        return;
      }
    }
    final name = currentL10n.sessionJoinWindow(window.starter);
    final host =
        savedHostView(window.hostId, HostProtocol.ssh) ??
        HostRecord(id: window.hostId, name: name, address: 'cloud');
    final tab = _addDeviceTab(host);
    tab.cloudGuest = true;
    tab.directJoin = window.direct;
    tab.cloudVaultId = activeVault!.id;
    tab.cloudAccountId = session!.accountId;
    tab.cloudServerUrl = api!.baseUrl;
    tab.cloudSession = CloudSshSession.fromJson({
      'session_id': window.sessionId,
      'host_id': window.hostId,
      'host_name': host.name,
      'window_name': name,
      'state': 'running',
      'attached_devices': 1,
    });
    notifyListeners();
    await _attachCloudSsh(tab);
  }

  /// Control decides the size: whoever has the keyboard sizes the window to
  /// their view, everybody else follows.
  void _cloudRosterChanged(TerminalTabSession tab, CloudSshRoster? next) {
    final previous = tab.cloudRoster.value;
    if (next == null) return;
    tab.cloudRoster.value = next;
    if (!next.youControl) {
      tab.cloudSizeOwner = false;
      tab.cloudSizeDecided = true;
      tab.cloudPendingSize = null;
      tab.cloudResizeDebounce?.cancel();
      final size = tab.cloudSize;
      if (size != null) {
        tab.sizeFollow.value = TerminalSizeFollow(size.$1, size.$2);
      }
    } else if (previous?.youControl == false ||
        (previous == null && tab.cloudGuest)) {
      tab.cloudSizeOwner = true;
      tab.cloudSizeDecided = true;
      tab.sizeFollow.value = null;
      final grid = tab.viewGrid;
      if (grid != null) _sendCloudSize(tab, grid.$1, grid.$2);
    }
    // The tab's attention dot follows the waiting requests.
    _notifyListenersIfAlive();
  }

  /// Asks, in the active pane, whether to connect to a Host that somebody
  /// else marked as under maintenance. Installed by the workspace.
  Future<bool> Function(HostRecord host, HostMaintenance mark)?
  askHostMaintenanceConfirm;

  static const _maintenanceAsked = #atermiusMaintenanceAsked;

  /// Null when there is nothing to ask: no screen to ask on, an automated
  /// open, no mark of somebody else, or asked already on the way here.
  Future<bool>? _maintenanceGate(HostRecord host) {
    final ask = askHostMaintenanceConfirm;
    if (ask == null ||
        McpUiGuard.active ||
        Zone.current[_maintenanceAsked] == host.id ||
        instance?.capabilities.contains(hostActivityCapability) != true) {
      return null;
    }
    hostActivity.sync();
    if (!hostActivity.available) return null;
    final current = _captureTerminalConnectScope();
    return hostActivity.maintenanceBeforeConnecting(host.id).then((mark) async {
      if (mark == null) return current();
      return await ask(host, mark) && current();
    });
  }

  Future<void> endCloudSshTab(String id) async {
    final tab = _terminalTabs[id];
    if (tab == null || !tab.canEndCloudSsh) return;
    try {
      await _cloudApiFor(tab).stop(tab.cloudSession!.id);
    } on ApiException catch (error) {
      if (error.statusCode != 404) rethrow;
    }
    tab.cloudEnded = true;
    await closeTerminalTab(id);
  }

  /// Opens a plaintext Telnet terminal tab (RFC 854) for [host].
  ///
  /// Login is interactive in the terminal: no credential is resolved, no
  /// saved password or key is sent and login prompts are never parsed.
  /// Native platforms connect directly over TCP; browsers use the
  /// authenticated server Relay (same ticket, target checks and audit policy
  /// as SSH) and fail with an explicit unsupported error without one.
  Future<void> _openTelnetTab(
    HostRecord host, {
    String? expectedVaultId,
    void Function(String tabId)? onTabOpened,
    TerminalTabSession? reuseTab,
    bool activate = true,
    required RemoteSourcePlan sourcePlan,
    HostConnectionSource? sourceOverride,
  }) async {
    final issue = host.validate();
    if (issue != null) throw StateError(issue);
    // Saved-workspace restore binds the request to the Vault it was prepared
    // for and to a Host that still exists there (same guard as SSH).
    if (expectedVaultId != null) {
      if (activeVault?.id != expectedVaultId) {
        throw StateError(currentL10n.theVaultWasSwitchedWhilePreparing);
      }
      if (savedHostFor(host) == null) {
        throw StateError(currentL10n.theWorkspaceHostWasRemovedFrom);
      }
    }
    final viaDevice = sourcePlan.route == RemoteSourceRoute.device;
    final testConnector = viaDevice ? null : telnetConnectorForTesting;
    final client = api;
    final deviceId = identity?.deviceId;
    // Server source: the relay. A remote client: its egress (any platform).
    final useRelay =
        !viaDevice &&
        testConnector == null &&
        (sourcePlan.route == RemoteSourceRoute.server ||
            !telnetDirectTcpSupported);
    if (useRelay && (client == null || deviceId == null || session == null)) {
      throw const TelnetException(TelnetFailure.unsupportedPlatform);
    }
    final tab = reuseTab ?? _addDeviceTab(host, activate: activate);
    if (reuseTab == null) tab.sourceOverride = sourceOverride;
    tab.remoteDeviceId = sourcePlan.deviceId;
    tab.sourceRoute = sourcePlan.route;
    tab.remoteEgress = null;
    tab.sourceErrorCode = null;
    final connectionGeneration = ++tab.connectionGeneration;
    tab.resetOutputCoalescer(flushPending: false);
    tab.host = host;
    tab.state = 'connecting';
    tab.errorMessage = null;
    // New tabs and retries from the progress surface show their stage; a
    // recovery reconnect of a once-connected tab keeps its own overlay.
    final progressAttempt = reuseTab == null || reuseTab.connectProgress.isVisible
        ? tab.connectProgress.begin(ConnectStage.connecting)
        : null;
    final reviewedVault = activeVault?.id;
    final reviewedAccount = session?.accountId;
    final reviewedDevice = identity?.deviceId;
    bool current() =>
        _isTerminalTabOpen(tab) &&
        tab.connectionGeneration == connectionGeneration &&
        !workspaceLocked &&
        stage == ClientStage.workspace &&
        activeVault?.id == reviewedVault &&
        session?.accountId == reviewedAccount &&
        identity?.deviceId == reviewedDevice;
    final cancellation = TelnetConnectCancellation();
    tab.telnetCancellation = cancellation;
    tab.connectionCancellation = null;
    tab.log = sessionLogs.begin(host: host, viaJump: false);
    // Once per tab (and per retry from the progress surface), not for every
    // automatic reconnect attempt of a dropped session.
    if (progressAttempt != null) {
      tab.terminal.write(telnetPlaintextTerminalNotice(host.endpoint));
    }
    onTabOpened?.call(tab.id);
    notifyListeners();
    // TelnetSession reports connector errors as "unreachable"; the remote
    // client's own reason is kept for the pane.
    RemoteAccessException? remoteFailure;
    try {
      final telnet = await TelnetSession.connect(
        host: host.address,
        port: host.port,
        connector: viaDevice
            ? (address, port) async {
                try {
                  return RelayTelnetChannel(
                    await _openRemoteEgress(
                      sourcePlan.deviceId!,
                      address,
                      port,
                      protocol: 'telnet',
                      tabId: tab.id,
                      cancel: cancellation.whenCancelled,
                    ),
                  );
                } on RemoteAccessException catch (error) {
                  remoteFailure = error;
                  rethrow;
                }
              }
            : testConnector ??
                  (useRelay
                      ? (address, port) => connectTelnetViaRelay(
                          api: client!,
                          deviceId: deviceId!,
                          host: address,
                          port: port,
                        )
                      : connectTelnetDirect),
        cancellation: cancellation,
        // A remote client may ask for its PIN first (handshake ≤ 150 s).
        timeout: viaDevice
            ? const Duration(seconds: 150)
            : const Duration(seconds: 20),
        columns: tab.terminal.viewWidth,
        rows: tab.terminal.viewHeight,
      );
      if (!current() || cancellation.isCancelled) {
        // Closed, locked or switched scope while connecting: never attach a
        // late connection to a stale or reused tab.
        await telnet.close();
        // Only this attempt may report the scope change; a stopped or newer
        // attempt already owns the tab state.
        if (_isTerminalTabOpen(tab) &&
            tab.connectionGeneration == connectionGeneration) {
          tab.telnetCancellation = null;
          tab.state = 'failed';
          tab.errorMessage = currentL10n.theWorkspaceChanged;
          if (progressAttempt != null) {
            tab.connectProgress.fail(
              progressAttempt,
              currentL10n.theWorkspaceChanged,
            );
          }
          _notifyListenersIfAlive();
        }
        return;
      }
      tab.telnet = telnet;
      tab.telnetCancellation = null;
      tab.state = 'connected';
      tab.errorMessage = null;
      if (progressAttempt != null) {
        tab.connectProgress.succeed(progressAttempt);
      }
      tab.clearReconnectFailure();
      tab.recovery?.update(connected: true);
      tab.log?.markConnected();
      // A reconnect reuses the tab's terminal; start from default modes.
      resetTerminalForNewSession(tab.terminal);
      tab.resetOutputCoalescer(flushPending: false);
      final coalescer = TerminalOutputCoalescer(
        onFlush: (batch) {
          // Queued output must not publish after the tab closed or the
          // workspace scope changed.
          if (!current() || !identical(tab.telnet, telnet)) return;
          tab.terminal.write(batch);
          tab.log?.output(batch);
          tab.publishOutputToFanout(batch);
        },
      );
      tab.outputCoalescer = coalescer;
      tab.outputSubscription = telnet.output.listen(
        (text) {
          // Queued output must not publish after the tab closed or the
          // workspace scope changed.
          if (!current() || !identical(tab.telnet, telnet)) return;
          coalescer.add(text);
        },
        onError: (Object error) =>
            _handleTelnetConnectionEnded(tab, telnet, error: error),
        onDone: () => _handleTelnetConnectionEnded(tab, telnet),
      );
      // The view may have been laid out while connecting.
      telnet.resize(tab.terminal.viewWidth, tab.terminal.viewHeight);
      _setNotice(currentL10n.telnetConnectedToEndpoint(host.endpoint));
      notifyListeners();
    } catch (caught) {
      if (!current()) return;
      final Object error = remoteFailure ?? caught;
      tab.telnetCancellation = null;
      tab.log?.markFailed(error);
      tab.state = 'failed';
      tab.errorMessage = friendlyError(error);
      tab.recovery?.update(connected: false);
      if (progressAttempt != null) {
        tab.connectProgress.fail(progressAttempt, tab.errorMessage!);
      } else if (tab.recovery?.everConnected == true) {
        _noteReconnectFailure(
          tab,
          tab.errorMessage!,
          remoteRefusal: error is RemoteAccessException,
        );
      }
      _setError(friendlyError(error));
      rethrow;
    }
  }

  void _handleTelnetConnectionEnded(
    TerminalTabSession tab,
    TelnetSession telnet, {
    Object? error,
  }) {
    if (!_isTerminalTabOpen(tab) || !identical(tab.telnet, telnet)) return;
    tab.resetOutputCoalescer(flushPending: true);
    final subscription = tab.outputSubscription;
    tab.outputSubscription = null;
    tab.telnet = null;
    tab.state = 'disconnected';
    tab.recovery?.update(
      connected: false,
      disconnectReason: error != null ? 'transport_error' : 'remote_closed',
    );
    tab.log?.markClosed(
      error == null ? SessionLogEndReason.remote : SessionLogEndReason.error,
      error: error,
    );
    if (error != null) tab.errorMessage = friendlyError(error);
    resetTerminalForNewSession(tab.terminal);
    tab.terminal.write(currentL10n.telnetConnectionClosedTerminal);
    _noteRemoteEgressRefusal(tab);
    _notifyListenersIfAlive();
    unawaited(() async {
      try {
        await subscription?.cancel();
      } catch (_) {}
      await telnet.close();
    }());
  }

  /// Test seam: replaces the native PTY / serial console opener.
  @visibleForTesting
  LocalConsole Function({
    LocalShellLaunch? shell,
    String? serialPort,
    int baudRate,
  })?
  localConsoleOpenerForTesting;

  /// Opens a local shell (no [serialPort]) or a serial Console (COM port,
  /// /dev/cu.* or Android `usb:` adapter id). The signature is kept for
  /// MCP/quick-connect callers; see [openLocalShellTab].
  Future<void> openConsoleTab({
    String? serialPort,
    int baudRate = 115200,
  }) async {
    if (serialPort == null) {
      await openLocalShellTab();
    } else {
      await _openConsoleTab(serialPort: serialPort, baudRate: baudRate);
    }
  }

  /// Starts an embedded local shell in its own PTY and returns the new tab id
  /// (null when the tab could not be created). Startup failures leave a
  /// disconnected tab with a sanitized, localized reason.
  Future<String?> openLocalShellTab({
    LocalShellLaunch launch = LocalShellLaunch.systemDefault,
  }) => _openConsoleTab(shell: launch);

  /// Opens an independent copy of a Console tab: a serial console reopens the
  /// same port/baud (never a shell), and a local shell reuses its shell
  /// kind and the shell's current (or launch) working directory. With
  /// [activate] false the copy is only added to the tab bar.
  Future<String?> duplicateConsoleTab(String id, {bool activate = true}) async {
    final source = _terminalTabs[id];
    // A remote view's console is another device's session: copying its
    // tab would start a local shell here instead.
    if (source == null ||
        source.closed ||
        source.console == null ||
        source.isMoved ||
        source.remote != null) {
      return null;
    }
    final serialPort = source.consoleSerialPort;
    if (serialPort != null) {
      return _openConsoleTab(
        serialPort: serialPort,
        baudRate: source.consoleBaudRate ?? 115200,
        activate: activate,
      );
    }
    var launch = source.consoleShell ?? LocalShellLaunch.systemDefault;
    if (source.console case final LocalConsoleWorkingDirectory probe) {
      final cwd = await probe
          .currentWorkingDirectory()
          .timeout(const Duration(seconds: 1), onTimeout: () => null)
          .catchError((Object _) => null);
      if (cwd != null && isPlausibleLocalShellWorkingDirectory(cwd)) {
        launch = launch.copyWith(workingDirectory: cwd);
      }
    }
    if (!_isTerminalTabOpen(source)) return null;
    return _openConsoleTab(shell: launch, activate: activate);
  }

  Future<String?> _openConsoleTab({
    LocalShellLaunch? shell,
    String? serialPort,
    int baudRate = 115200,
    TerminalTabSession? reuseTab,
    bool activate = true,
    LocalConsole Function()? consoleOpener,
  }) async {
    if (localConsoleOpenerForTesting == null && consoleOpener == null) {
      // Android has the serial Console (USB adapters) but never a shell.
      if (serialPort == null && !localConsoleSupported) {
        throw UnsupportedError(currentL10n.theLocalConsoleRequiresTheDesktop);
      }
      if (serialPort != null && !serialConsoleSupported) {
        throw UnsupportedError(currentL10n.theComSerialConsoleRequiresThe);
      }
    }
    final launch = serialPort == null
        ? shell ?? LocalShellLaunch.systemDefault
        : null;
    final tab = reuseTab ?? _addDeviceTab(
      HostRecord(
        id: _uuid.v4(),
        name: serialPort != null
            ? '$serialPort · $baudRate'
            : localShellTabTitle(currentL10n, launch!),
        address: 'localhost',
      ),
      activate: activate,
    );
    tab.consoleSerialPort = serialPort;
    tab.consoleBaudRate = serialPort == null ? null : baudRate;
    tab.consoleShell = launch;
    final connectionGeneration = ++tab.connectionGeneration;
    tab.resetOutputCoalescer(flushPending: false);
    final progressAttempt = tab.connectProgress.begin(
      ConnectStage.startingSession,
    );
    tab.state = 'connecting';
    tab.errorMessage = null;
    notifyListeners();
    try {
      final opener = localConsoleOpenerForTesting;
      final console = opener != null
          ? opener(shell: launch, serialPort: serialPort, baudRate: baudRate)
          : consoleOpener != null
          ? consoleOpener()
          : serialPort == null
          ? openLocalConsole(launch: launch!)
          : openSerialConsole(serialPort, baudRate: baudRate);
      if (console case final LocalConsoleStartup startup) {
        // An Android USB adapter opens after Android's USB access prompt.
        // The tab stays connecting meanwhile; Stop, disconnect and close end
        // the pending console at once (see [_closePendingConsole]).
        tab.pendingConsole = console;
        try {
          await startup.ready;
        } on LocalConsoleStartException {
          if (_isTerminalTabOpen(tab) &&
              tab.connectionGeneration == connectionGeneration) {
            unawaited(console.close().catchError((Object _) {}));
            rethrow;
          }
        } finally {
          if (identical(tab.pendingConsole, console)) tab.pendingConsole = null;
        }
      }
      if (!_isTerminalTabOpen(tab) ||
          tab.connectionGeneration != connectionGeneration) {
        // The tab was closed, stopped or reset while starting.
        unawaited(console.close().catchError((Object _) {}));
        return null;
      }
      tab.console = console;
      tab.state = 'connected';
      tab.connectProgress.succeed(progressAttempt);
      tab.resetOutputCoalescer(flushPending: false);
      final coalescer = TerminalOutputCoalescer(
        onFlush: (batch) {
          if (!_isTerminalTabOpen(tab) || !identical(tab.console, console)) {
            return;
          }
          tab.terminal.write(batch);
        },
      );
      tab.outputCoalescer = coalescer;
      var outputDone = false;
      tab.outputSubscription = console.output.listen(
        (text) {
          if (!_isTerminalTabOpen(tab) || !identical(tab.console, console)) {
            return;
          }
          coalescer.add(text);
        },
        onError: (_) {
          outputDone = true;
          if (_isTerminalTabOpen(tab) && identical(tab.console, console)) {
            tab.resetOutputCoalescer(flushPending: true);
            tab.state = 'disconnected';
            tab.errorMessage = currentL10n.theConsoleOutputStreamClosed;
            _notifyListenersIfAlive();
          }
        },
        onDone: () {
          outputDone = true;
          if (_isTerminalTabOpen(tab) && identical(tab.console, console)) {
            tab.resetOutputCoalescer(flushPending: true);
          }
        },
        cancelOnError: true,
      );
      unawaited(
        console.exitCode.then((code) {
          if (!_isTerminalTabOpen(tab) || !identical(tab.console, console)) {
            return;
          }
          if (outputDone) {
            tab.resetOutputCoalescer(flushPending: true);
          } else {
            // PTY 场景下 exitCode 可能先于 stdout 尾包与 onDone 到达：先冲刷已缓冲数据并取消定时器，
            // 保留合批器直至 onDone/onError/close，防止晚到的尾包被静默吞掉。
            coalescer.flush();
          }
          tab.state = 'disconnected';
          // A serial device keeps running whatever it was running.
          if (serialPort == null) resetTerminalForNewSession(tab.terminal);
          tab.terminal.write(currentL10n.consoleExitedCode(code));
          _notifyListenersIfAlive();
        }, onError: (Object _) {}),
      );
    } on LocalShellException catch (error) {
      if (tab.connectionGeneration != connectionGeneration) return null;
      tab.state = 'disconnected';
      tab.errorMessage = localShellIssueMessage(currentL10n, error.issue);
      tab.terminal.write('\r\n[${tab.errorMessage}]\r\n');
      tab.connectProgress.fail(progressAttempt, tab.errorMessage!);
    } on LocalConsoleStartException catch (error) {
      if (tab.connectionGeneration != connectionGeneration) return null;
      tab.state = 'disconnected';
      tab.errorMessage = error.message;
      tab.terminal.write('\r\n[${tab.errorMessage}]\r\n');
      tab.connectProgress.fail(progressAttempt, tab.errorMessage!);
    } catch (_) {
      if (tab.connectionGeneration != connectionGeneration) return null;
      tab.state = 'disconnected';
      tab.errorMessage = serialPort == null
          ? currentL10n.couldntStartTheLocalShell
          : currentL10n.theSerialConsoleFailedToStart;
      tab.terminal.write('\r\n[${tab.errorMessage}]\r\n');
      tab.connectProgress.fail(progressAttempt, tab.errorMessage!);
    }
    _notifyListenersIfAlive();
    return tab.id;
  }

  void _closePendingConsole(TerminalTabSession tab) {
    final pending = tab.pendingConsole;
    tab.pendingConsole = null;
    unawaited(pending?.close().catchError((Object _) {}));
  }

  /// Opens and connects an SSH tab through the normal credential, Jump Host
  /// and known-host flow. [onTabOpened] receives the new tab id as soon as
  /// the tab exists (before authentication), so a caller can bind follow-up
  /// work (for example a forwarding start) to exactly this tab.
  ///
  /// [activate] false adds the new tab to the tab bar without selecting it or
  /// changing the page (a background Duplicate tab).
  ///
  /// The connection is made to the Host as it is saved now. A caller may hold
  /// an older copy: a tab keeps the record it connected with (Duplicate tab
  /// and a split into a new session pass that one), while the system probe,
  /// an edit or a sync has saved a newer record since.
  ///
  /// [host] may be a protocol view of a multi-protocol Host
  /// (`host.forProtocol(p)`): the tab connects with, keeps and shows that
  /// protocol (its port, username, login, credential and certificate), and
  /// the saved record is re-read as its view for that protocol. A plain
  /// record opens its default protocol. A saved Host that no longer offers
  /// the view's protocol is refused.
  ///
  /// This is the single dispatch by Connection Source (design §13.3): the
  /// UI, MCP, Duplicate tab, restore and the Files page all connect the same
  /// Host the same way. [sourceOverride] replaces the Host's own source for
  /// this tab (and its retries). An unavailable source opens the tab in an
  /// error state and dials nothing; it never falls back to another source.
  ///
  /// A saved SSH or Telnet Host whose source is another device opens on that
  /// device, as a tab of its own, and this tab is attached to it (design
  /// §7.7a). [remoteSpawn] false keeps the connection on this device through
  /// that device's egress, for callers that need this device's own SSH
  /// connection (MCP, forwarding, files).
  Future<void> openTerminalTab(
    HostRecord host, {
    void Function(String tabId)? onTabOpened,
    bool userStarted = true,
    bool activate = true,
    HostConnectionSource? sourceOverride,
    bool remoteSpawn = true,
  }) async => _openHostBySource(
    _hostSavedNow(host),
    onTabOpened: onTabOpened,
    userStarted: userStarted,
    activate: activate,
    sourceOverride: sourceOverride,
    remoteSpawn: remoteSpawn,
  );

  /// The Files page's connect: [openTerminalTab], except that SFTP and SCP
  /// need an SSH connection on this client, so a Host that would open in
  /// Server Sync connects over the relay (Server source) or by the Local
  /// rule without Server Sync instead (design §9, I30).
  Future<void> openTerminalTabForFiles(
    HostRecord host, {
    void Function(String tabId)? onTabOpened,
    HostConnectionSource? sourceOverride,
  }) async {
    // SFTP and SCP need SSH: a multi-protocol Host connects with its SSH
    // view whatever its default protocol is.
    host = _hostSavedNow(host.tryForProtocol(HostProtocol.ssh) ?? host);
    if (!connectionSourcePlan(host, sourceOverride: sourceOverride).serverSync) {
      return openTerminalTab(
        host,
        onTabOpened: onTabOpened,
        sourceOverride: sourceOverride,
        remoteSpawn: false,
      );
    }
    return _openHostBySource(
      host,
      onTabOpened: onTabOpened,
      allowServerSync: false,
      sourceOverride: sourceOverride,
      remoteSpawn: false,
    );
  }

  /// The transport plan of [host] now (design §13.3). [allowServerSync]
  /// false keeps a client-side connection (saved Workspace panes, retries).
  RemoteSourcePlan connectionSourcePlan(
    HostRecord host, {
    HostConnectionSource? sourceOverride,
    bool allowServerSync = true,
  }) {
    final requester = _sourceRequester;
    final String? requesterUnavailable;
    if (remoteEgressRequesterForTesting != null ||
        remoteAccess.requesterAvailable) {
      requesterUnavailable = null;
    } else {
      requesterUnavailable =
          remoteAccess.unavailableReason ?? RemoteErrorCode.disabled;
    }
    return SourceRouter.plan(
      host,
      RemoteSourceContext(
        web: serverHostedClient,
        selfDeviceId: session?.deviceId ?? identity?.deviceId,
        serverCapabilities: instance?.capabilities.toSet() ?? const {},
        cloudSshStartable: canStartCloudSsh(host),
        requesterUnavailable: requesterUnavailable,
        device: requester.directory.device,
        allowServerSync: allowServerSync,
      ),
      override: sourceOverride,
    );
  }

  /// The account's remote clients as Connection Sources use them (the
  /// editor's device list, the Remote devices page).
  RemoteDirectory get remoteDirectory => _sourceRequester.directory;

  /// Device name for remote-access messages, from the directory.
  String? _sourceDeviceName(String? deviceId) => deviceId == null
      ? null
      : _sourceRequester.directory.device(deviceId)?.name;

  String _sourcePlanErrorText(
    HostRecord host,
    String code, {
    String? deviceId,
    String? deviceName,
  }) => remoteSourceErrorText(
    code,
    deviceName: deviceName ?? _sourceDeviceName(deviceId),
    hostName: host.name,
  );

  /// [reuseTab]: the retry of a tab whose source was unavailable; it is
  /// decided again like a new connect (directory, acknowledgement).
  Future<void> _openHostBySource(
    HostRecord host, {
    String? expectedVaultId,
    void Function(String tabId)? onTabOpened,
    bool userStarted = true,
    bool activate = true,
    HostConnectionSource? sourceOverride,
    bool allowServerSync = true,
    TerminalTabSession? reuseTab,
    bool remoteSpawn = true,
  }) async {
    final gate = userStarted && reuseTab == null
        ? _maintenanceGate(host)
        : null;
    if (gate != null) {
      if (!await gate) return;
      host = _hostSavedNow(host);
    }
    var plan = connectionSourcePlan(
      host,
      sourceOverride: sourceOverride,
      allowServerSync: allowServerSync,
    );
    if (plan.route == RemoteSourceRoute.device && plan.deviceId != null) {
      // Availability from a directory at most 10 s old (design §13.3).
      final directory = _sourceRequester.directory;
      final fetched = directory.fetchedAt;
      if (directory.device(plan.deviceId!) == null ||
          fetched == null ||
          DateTime.now().difference(fetched) > const Duration(seconds: 10)) {
        try {
          await directory.refresh().timeout(const Duration(seconds: 5));
        } on Object {
          // The plan below reports what is known.
        }
        if (expectedVaultId != null && activeVault?.id != expectedVaultId) {
          throw StateError(currentL10n.theVaultWasSwitchedWhilePreparing);
        }
        plan = connectionSourcePlan(
          host,
          sourceOverride: sourceOverride,
          allowServerSync: allowServerSync,
        );
      }
    }
    void fail(String code, String message, {String? deviceId}) {
      if (reuseTab != null) {
        reuseTab.remoteDeviceId = deviceId;
        _failSourceTab(reuseTab, code, message);
        return;
      }
      _openSourceErrorTab(
        host,
        code,
        message,
        onTabOpened: onTabOpened,
        activate: activate,
        sourceOverride: sourceOverride,
        deviceId: deviceId,
        allowServerSync: allowServerSync,
      );
    }

    final failure = plan.errorCode;
    if (failure != null) {
      fail(
        failure,
        _sourcePlanErrorText(
          host,
          failure,
          deviceId: plan.deviceId,
          deviceName: plan.deviceName,
        ),
        deviceId: plan.deviceId,
      );
      return;
    }
    if (plan.requiresServerAck) {
      switch (await _serverSourceAcknowledgement(host, userStarted)) {
        case _ServerSourceAck.declined:
          return;
        case _ServerSourceAck.unconfirmed:
          fail(
            RemoteErrorCode.serverSourceUnconfirmed,
            _sourcePlanErrorText(host, RemoteErrorCode.serverSourceUnconfirmed),
          );
          return;
        case _ServerSourceAck.acknowledged:
          host = _hostSavedNow(host);
      }
      if (expectedVaultId != null && activeVault?.id != expectedVaultId) {
        throw StateError(currentL10n.theVaultWasSwitchedWhilePreparing);
      }
      if (reuseTab != null && !_isTerminalTabOpen(reuseTab)) return;
    }
    if (plan.serverSync) {
      // A Server Sync window is its own kind of tab.
      if (reuseTab != null) await closeTerminalTab(reuseTab.id);
      return runZoned(
        () => openServerSyncTab(
          host,
          onTabOpened: onTabOpened,
          activate: activate,
        ),
        zoneValues: {_maintenanceAsked: host.id},
      );
    }
    if (reuseTab != null) {
      return host.protocol.isTerminal
          ? _openTerminalTab(
              host,
              reuseTab: reuseTab,
              sourcePlan: plan,
              remoteSpawn: remoteSpawn,
            )
          : _openDesktopTab(
              host,
              reuseTab: reuseTab,
              userStarted: userStarted,
              sourcePlan: plan,
            );
    }
    return _openTerminalTab(
      host,
      expectedVaultId: expectedVaultId,
      onTabOpened: onTabOpened,
      userStarted: userStarted,
      activate: activate,
      sourcePlan: plan,
      sourceOverride: sourceOverride,
      remoteSpawn: remoteSpawn,
    );
  }

  /// A tab whose Connection Source cannot be used: it shows [message] with
  /// Retry and Edit host, and nothing is dialled (design I27).
  void _openSourceErrorTab(
    HostRecord host,
    String code,
    String message, {
    void Function(String tabId)? onTabOpened,
    bool activate = true,
    HostConnectionSource? sourceOverride,
    String? deviceId,
    bool allowServerSync = true,
  }) {
    final tab = _addDeviceTab(host, activate: activate);
    tab.sourceOverride = sourceOverride;
    tab.remoteDeviceId = deviceId;
    tab.sourceAllowsServerSync = allowServerSync;
    _failSourceTab(tab, code, message);
    onTabOpened?.call(tab.id);
    notifyListeners();
  }

  void _failSourceTab(
    TerminalTabSession tab,
    String code,
    String message, {
    int? attempt,
  }) {
    tab.sourceErrorCode = code;
    tab.state = 'failed';
    tab.errorMessage = message;
    tab.recovery?.update(connected: false);
    final progress = tab.connectProgress;
    if (attempt == null &&
        !progress.isVisible &&
        tab.recovery?.everConnected == true &&
        tab.host?.protocol.isTerminal == true) {
      // A reconnect of a terminal that had connected: like any other failed
      // reconnect, its output and the Connection lost card stay, and the
      // reason is written below the output and shown on the card.
      _noteReconnectFailure(tab, message, remoteRefusal: true);
      _notifyListenersIfAlive();
      return;
    }
    progress.fail(
      attempt != null && progress.isCurrent(attempt)
          ? attempt
          : progress.begin(),
      message,
    );
    _notifyListenersIfAlive();
  }

  /// The source plan of a retry, reconnect or direct call of an existing
  /// tab (the plan is not handed in): computed again, never Server Sync.
  /// Null after [reuseTab] (or a new error tab) reported why the source is
  /// unavailable; a Server source needs an acknowledgement known already.
  RemoteSourcePlan? _checkedSourcePlan(
    HostRecord host, {
    TerminalTabSession? reuseTab,
    HostConnectionSource? sourceOverride,
    void Function(String tabId)? onTabOpened,
    bool activate = true,
  }) {
    final override = reuseTab?.sourceOverride ?? sourceOverride;
    final plan = connectionSourcePlan(
      host,
      sourceOverride: override,
      allowServerSync: false,
    );
    var code = plan.errorCode;
    if (code == null &&
        plan.requiresServerAck &&
        !_serverSourceAcknowledgedCached(host)) {
      code = RemoteErrorCode.serverSourceUnconfirmed;
    }
    if (code == null) {
      reuseTab?.sourceErrorCode = null;
      return plan;
    }
    final message = _sourcePlanErrorText(
      host,
      code,
      deviceId: plan.deviceId,
      deviceName: plan.deviceName,
    );
    if (reuseTab != null) {
      reuseTab.remoteDeviceId = plan.deviceId;
      _failSourceTab(reuseTab, code, message);
    } else {
      _openSourceErrorTab(
        host,
        code,
        message,
        onTabOpened: onTabOpened,
        activate: activate,
        sourceOverride: override,
        deviceId: plan.deviceId,
      );
    }
    return null;
  }

  /// SshService `useRelay` for [plan]: null keeps the platform default.
  bool? _sshUseRelay(RemoteSourcePlan plan) => switch (plan.route) {
    RemoteSourceRoute.local => null,
    RemoteSourceRoute.server => true,
    RemoteSourceRoute.device => false,
  };

  /// The hop-0 socket of a `device:<id>` plan: an `egress.tcp` channel
  /// through that remote client, with prompts in [tabId]'s pane.
  SshDirectSocketConnector? _sourceSocketConnector(
    RemoteSourcePlan plan, {
    required String? tabId,
    required String protocol,
    Future<void>? cancel,
  }) {
    final deviceId = plan.deviceId;
    if (plan.route != RemoteSourceRoute.device || deviceId == null) {
      return null;
    }
    return (host, port) => _openRemoteEgress(
      deviceId,
      host,
      port,
      protocol: protocol,
      tabId: tabId,
      cancel: cancel,
    );
  }

  Future<RemoteEgressSocket> _openRemoteEgress(
    String deviceId,
    String host,
    int port, {
    required String protocol,
    String? tabId,
    Future<void>? cancel,
  }) async {
    final socket = RemoteEgressSocket(
      await _openRemoteEgressChannel(
        deviceId,
        host,
        port,
        protocol: protocol,
        tabId: tabId,
        cancel: cancel,
      ),
    );
    final tab = tabId == null ? null : _terminalTabs[tabId];
    if (tab != null) tab.remoteEgress = socket;
    return socket;
  }

  Future<RemoteChannel> _openRemoteEgressChannel(
    String deviceId,
    String host,
    int port, {
    required String protocol,
    String? tabId,
    Future<void>? cancel,
  }) async {
    try {
      return await openRemoteEgressChannel(
        requester: _sourceRequester,
        deviceId: deviceId,
        host: host,
        port: port,
        protocol: protocol,
        pinPrompt: (request) => _remoteAccessHost.askRemotePin(tabId, request),
        cancel: cancel,
      );
    } on RemoteAccessException catch (error) {
      if (tabId != null && remoteSourceFinalCodes.contains(error.code)) {
        // Another automatic attempt would only be refused again.
        _terminalTabs[tabId]?.recovery?.blockAutomatic();
      }
      if (error.deviceId != null) rethrow;
      throw RemoteAccessException(
        error.code,
        retryAfter: error.retryAfter,
        attemptsLeft: error.attemptsLeft,
        deviceId: deviceId,
      );
    }
  }

  String? _serverSourceAckScopeNow() {
    final space = instance?.serverSpaceId;
    final account = session?.accountId;
    final device = session?.deviceId ?? identity?.deviceId;
    if (space == null || space.isEmpty || account == null || device == null) {
      return null;
    }
    return serverSourceAckScope(
      serverSpaceId: space,
      accountId: account,
      deviceId: device,
    );
  }

  bool _serverSourceAcknowledgedCached(HostRecord host) {
    final scope = _serverSourceAckScopeNow();
    return scope != null &&
        _serverSourceAcks.isAcknowledgedCached(scope, host.id);
  }

  /// Whether this device acknowledged the Server source of [host] (I35).
  Future<bool> isServerSourceAcknowledged(HostRecord host) async {
    final scope = _serverSourceAckScopeNow();
    if (scope == null) return false;
    try {
      await _serverSourceAckSeeding;
    } on Object {
      // Seeding failed: nothing was acknowledged by it.
    }
    try {
      return await _serverSourceAcks.isAcknowledged(scope, host.id);
    } on Object {
      return _serverSourceAcks.isAcknowledgedCached(scope, host.id);
    }
  }

  /// Records that the user chose or confirmed Server for [host] on this
  /// device (the editor, the one-time dialog, C7's source picker).
  Future<void> acknowledgeServerSource(HostRecord host) async {
    final scope = _serverSourceAckScopeNow();
    if (scope == null) return;
    try {
      await _serverSourceAcks.acknowledge(scope, host.id);
    } on Object {
      // Kept in memory for this process; asked again after a restart.
    }
  }

  Future<_ServerSourceAck> _serverSourceAcknowledgement(
    HostRecord host,
    bool userStarted,
  ) async {
    if (await isServerSourceAcknowledged(host)) {
      return _ServerSourceAck.acknowledged;
    }
    final ask = askServerSourceConfirm;
    if (!userStarted || ask == null || _serverSourceAckScopeNow() == null) {
      return _ServerSourceAck.unconfirmed;
    }
    final pending = _serverSourceConfirmations[host.id] ??= () async {
      try {
        return await ask(host);
      } finally {
        _serverSourceConfirmations.remove(host.id);
      }
    }();
    if (!await pending) return _ServerSourceAck.declined;
    await acknowledgeServerSource(host);
    return _ServerSourceAck.acknowledged;
  }

  /// The first run of this version in the scope acknowledges the Server
  /// hosts of the Vault loaded then (I35): they were Server before this
  /// version ran. The store records that first run even when the Vault has
  /// no hosts, and seeds nothing afterwards, so a later switch to Server
  /// (synced, or in a Vault first loaded later) always asks once.
  void _seedServerSourceAcks() {
    final scope = _serverSourceAckScopeNow();
    final vaultId = activeVault?.id;
    if (scope == null || vaultId == null) return;
    final serverHosts = [
      for (final host in hosts)
        if (HostConnectionSource.ofHost(host) == HostConnectionSource.server)
          host.id,
    ];
    final previous = _serverSourceAckSeeding;
    _serverSourceAckSeeding = () async {
      try {
        await previous;
      } on Object {
        // Independent of an earlier Vault's seeding.
      }
      await _serverSourceAcks.seed(scope, vaultId, serverHosts);
    }();
    _serverSourceAckSeeding.ignore();
  }

  /// [host] as it is saved in the current scope, as its view for the same
  /// protocol (a multi-protocol Host opened with a chosen protocol keeps
  /// it). A Host that is not saved there (removed since, or never saved) is
  /// used as given. A saved Host that no longer offers that protocol is
  /// refused: its connection details for it are gone.
  HostRecord _hostSavedNow(HostRecord host) {
    final saved = hosts
        .where((candidate) => candidate.id == host.id)
        .firstOrNull;
    if (saved == null) return host;
    final view = saved.tryForProtocol(host.protocol);
    if (view == null) {
      throw StateError(
        currentL10n.mpConnProtocolGone(saved.name, host.protocol.label),
      );
    }
    return view;
  }

  /// Whether the saved Host [held] belongs to no longer offers the protocol
  /// [held] uses (removed by an edit or a sync). Such a tab is handled like
  /// one whose Host was deleted: it is not reconnected.
  bool hostProtocolRemoved(HostRecord held) {
    final saved = hosts.where((candidate) => candidate.id == held.id).firstOrNull;
    return saved != null && !saved.supports(held.protocol);
  }

  /// The system probe saved what it observed on a Host ([before] became
  /// [saved]). That write is the app's own and changes nothing a connection
  /// was made with, so every open tab that held the record from just before
  /// it follows along. Otherwise the features that compare a tab with its
  /// saved Host (Snippets, Workspace tmux) would report a changed Host after
  /// every first connection. A tab that already differed, because the Host
  /// was really edited since it connected, is left alone.
  @override
  void followHostObservationSave(HostRecord before, HostRecord saved) {
    if (before.id != saved.id) return;
    final previous = canonicalJson(before.toJson());
    final current = canonicalJson(saved.toJson());
    if (previous == current) return;
    var changed = false;
    for (final tab in _terminalTabs.values) {
      final held = tab.host;
      final view = held == null ? null : saved.tryForProtocol(held.protocol);
      if (held != null &&
          view != null &&
          held.id == saved.id &&
          canonicalJson(held.toJson()) == previous) {
        // The tab keeps the protocol it uses.
        tab.host = view;
        changed = true;
      }
      // Also as a Jump Host hop of another tab's connection.
      if (tab.connectionHostSnapshots[saved.id] == previous) {
        tab.connectionHostSnapshots[saved.id] = current;
      }
    }
    if (changed) _notifyListenersIfAlive();
  }

  Future<void> _openTerminalTab(
    HostRecord host, {
    String? expectedVaultId,
    void Function(String tabId)? onTabOpened,
    TerminalTabSession? reuseTab,
    bool userStarted = true,
    bool activate = true,
    RemoteSourcePlan? sourcePlan,
    HostConnectionSource? sourceOverride,
    bool remoteSpawn = true,
  }) async {
    if (reuseTab == null && userStarted &&
        (expectedVaultId == null || expectedVaultId == activeVault?.id)) {
      noteHostRequested(host);
    }
    // Retries and reconnects decide the source again (no plan handed in).
    final plan =
        sourcePlan ??
        _checkedSourcePlan(
          host,
          reuseTab: reuseTab,
          sourceOverride: sourceOverride,
          onTabOpened: onTabOpened,
          activate: activate,
        );
    if (plan == null) return;
    if (reuseTab != null &&
        reuseTab.remoteSpawnedHost &&
        (plan.route != RemoteSourceRoute.device || !remoteSpawn)) {
      // The Host's source changed while this tab was attached to a session
      // there: it connects from here now, and the session there stays.
      _remoteHostRequester.dropLink(reuseTab);
      reuseTab.remoteSpawnedHost = false;
      reuseTab.remote = null;
    }
    // A Host whose source is another device runs on that device, in a tab
    // of its own, unless it cannot (design §7.7a): then it runs here through
    // that device's egress, and the tab says why once.
    if (plan.route == RemoteSourceRoute.device &&
        plan.deviceId != null &&
        (host.protocol == HostProtocol.ssh ||
            host.protocol == HostProtocol.telnet)) {
      final deviceId = plan.deviceId!;
      if (!remoteSpawn || reuseTab?.remoteSpawnAllowed == false) {
        if (reuseTab == null) {
          final opened = onTabOpened;
          onTabOpened = (id) {
            _terminalTabs[id]?.remoteSpawnAllowed = false;
            opened?.call(id);
          };
        } else {
          reuseTab.remoteSpawnAllowed = false;
        }
      } else {
        final fallback =
            reuseTab?.remoteSpawnFallback ??
            _remoteHostRequester.staticFallback(host, plan);
        if (fallback == null) {
          return _remoteHostRequester.open(
            host,
            plan: plan,
            expectedVaultId: expectedVaultId,
            onTabOpened: onTabOpened,
            reuseTab: reuseTab,
            activate: activate,
            sourceOverride: sourceOverride,
          );
        }
        if (reuseTab == null) {
          final opened = onTabOpened;
          onTabOpened = (id) {
            final tab = _terminalTabs[id];
            if (tab != null) {
              _remoteHostRequester.noteFallback(tab, deviceId, fallback);
            }
            opened?.call(id);
          };
        } else {
          _remoteHostRequester.noteFallback(reuseTab, deviceId, fallback);
        }
      }
    }
    final reuseGeneration = reuseTab?.connectionGeneration;
    if (host.protocol == HostProtocol.telnet) {
      return _openTelnetTab(
        host,
        expectedVaultId: expectedVaultId,
        onTabOpened: onTabOpened,
        reuseTab: reuseTab,
        activate: activate,
        sourcePlan: plan,
        sourceOverride: sourceOverride,
      );
    }
    if (host.protocol != HostProtocol.ssh) {
      return _openDesktopTab(
        host,
        onTabOpened: onTabOpened,
        reuseTab: reuseTab,
        userStarted: userStarted,
        activate: activate,
        sourcePlan: plan,
        sourceOverride: sourceOverride,
      );
    }
    final initialKnownHostAccountId = _vaultPrincipal?.accountId;
    final initialKnownHostDeviceId = identity?.deviceId;
    final initialKnownHostVaultId = activeVault?.id;
    final resolution = resolveHostCredential(
      host: host,
      groupId: host.groupId,
      hostCredentialId: host.credentialId,
    );
    final credential = resolution.credential;
    if (credential == null) throw StateError(resolution.connectionError);
    final hostSnapshot = canonicalJson(host.toJson());
    final targetCredentialSnapshot = canonicalJson(credential.toJson());
    final temporaryJumpHostId = reuseTab?.temporaryJumpHostId;
    final jumpRoute = _resolveJumpHostConnection(
      host,
      temporaryJumpHostId: temporaryJumpHostId,
    );
    final jumpRouteSnapshots = jumpRoute
        .map(
          (hop) => (
            canonicalJson(hop.host.toJson()),
            canonicalJson(hop.credential.toJson()),
          ),
        )
        .toList(growable: false);
    final hasTestConnector =
        sshConnectorForTesting != null ||
        sshConnectorWithJumpForTesting != null ||
        sshConnectorWithRouteForTesting != null ||
        sshConnectorWithUserInfoForTesting != null ||
        sshConnectorWithCancellationForTesting != null;
    // A new tab is opened and selected before any asynchronous work
    // (credential fingerprinting, relay ticket, handshake, host-key review).
    // The synchronous preconditions are checked first without throwing; when
    // one fails no tab opens early and the checks below keep their original
    // order and errors.
    bool canOpenEarly() {
      try {
        _checkSshTestConnectorRoute(jumpRoute);
        if (!hasTestConnector) _requireApi();
      } on StateError {
        return false;
      }
      return _vaultPrincipal != null && identity != null;
    }

    TerminalTabSession? earlyTab;
    int? earlyAttempt;
    if (reuseTab == null) {
      if (canOpenEarly()) {
        earlyTab = _openPendingSshTab(
          host,
          onTabOpened,
          activate: activate,
        );
        earlyTab.sourceOverride = sourceOverride;
        earlyTab.remoteDeviceId = plan.deviceId;
        earlyTab.sourceRoute = plan.route;
        earlyAttempt = earlyTab.connectProgress.attempt;
      }
    } else if (reuseTab.connectProgress.isVisible) {
      // Retry from the progress surface: show loading in the same tab now.
      earlyAttempt = reuseTab.connectProgress.begin();
    }
    final earlyGeneration = earlyTab?.connectionGeneration;
    final connectScopeCurrent = _captureTerminalConnectScope();

    late final Map<String, String> connectionCredentialFingerprints;
    late final ApiClient? client;
    try {
      connectionCredentialFingerprints = <String, String>{
        host.id: await _fingerprintConnectionCredential(credential),
        for (final hop in jumpRoute)
          hop.host.id: await _fingerprintConnectionCredential(hop.credential),
      };
      // As saved now, for the protocol this tab uses.
      final currentHost = savedHostFor(host);
      if (expectedVaultId != null && activeVault?.id != expectedVaultId) {
        throw StateError(currentL10n.theVaultWasSwitchedWhilePreparing);
      }
      if (expectedVaultId != null && currentHost == null) {
        throw StateError(currentL10n.theWorkspaceHostWasRemovedFrom);
      }
      if (currentHost != null &&
          canonicalJson(currentHost.toJson()) != hostSnapshot) {
        throw StateError(currentL10n.theHostOrJumpHostRoute);
      }
      // Resolve exactly like the snapshot above: a login stored on the host
      // itself is only found when the host is passed along.
      final currentTargetHost = currentHost ?? host;
      final currentTargetCredential = resolveHostCredential(
        host: currentTargetHost,
        groupId: currentTargetHost.groupId,
        hostCredentialId: currentTargetHost.credentialId,
      ).credential;
      if (currentTargetCredential == null ||
          canonicalJson(currentTargetCredential.toJson()) !=
              targetCredentialSnapshot) {
        throw StateError(currentL10n.theTargetHostsSshCredentialChanged);
      }
      final currentRoute = _resolveJumpHostConnection(
        currentHost ?? host,
        temporaryJumpHostId: temporaryJumpHostId,
      );
      if (currentRoute.length != jumpRoute.length) {
        throw StateError(currentL10n.theJumpHostRouteChangedWhile);
      }
      for (var index = 0; index < currentRoute.length; index++) {
        if (canonicalJson(currentRoute[index].host.toJson()) !=
                jumpRouteSnapshots[index].$1 ||
            canonicalJson(currentRoute[index].credential.toJson()) !=
                jumpRouteSnapshots[index].$2 ||
            !connectionCredentialFingerprints.containsKey(
              currentRoute[index].host.id,
            )) {
          throw StateError(currentL10n.theJumpHostRouteOrCredential);
        }
      }
      _checkSshTestConnectorRoute(jumpRoute);
      client = hasTestConnector ? api : _requireApi();
      if (_vaultPrincipal == null || identity == null) {
        throw StateError(currentL10n.unlockTheVaultFirst2);
      }
    } catch (error) {
      final pending = earlyTab;
      if (pending != null &&
          _isTerminalTabOpen(pending) &&
          pending.connectionGeneration == earlyGeneration) {
        if (expectedVaultId != null) {
          // A saved-Workspace restore never leaves a tab behind for a pane it
          // could not prepare in the reviewed Vault.
          await closeTerminalTab(pending.id);
        } else {
          _failTerminalConnectAttempt(pending, earlyAttempt, error);
        }
      } else if (reuseTab != null && earlyAttempt != null) {
        reuseTab.connectProgress.fail(
          earlyAttempt,
          _connectFailureMessage(error),
        );
      }
      rethrow;
    }
    if (reuseTab != null && (reuseTab.recovery?.available != true ||
        reuseTab.connectionGeneration != reuseGeneration)) {
      if (earlyAttempt != null) {
        reuseTab.connectProgress.fail(
          earlyAttempt,
          currentL10n.theWorkspaceChanged,
        );
      }
      return;
    }
    if (earlyTab != null) {
      // Stopped, closed or superseded while preparing: that action already
      // owns the tab state.
      if (!_isTerminalTabOpen(earlyTab) ||
          earlyTab.connectionGeneration != earlyGeneration) {
        return;
      }
      if (!connectScopeCurrent()) {
        _failTerminalConnectAttempt(
          earlyTab,
          earlyAttempt,
          StateError(currentL10n.theWorkspaceChanged),
        );
        return;
      }
    }
    // Preconditions that only became true while preparing open the tab now.
    final pendingTab = reuseTab != null
        ? null
        : earlyTab ??
              _openPendingSshTab(host, onTabOpened, activate: activate);
    final int? progressAttempt = earlyTab != null || reuseTab != null
        ? earlyAttempt
        : pendingTab!.connectProgress.attempt;
    final progressTab = reuseTab ?? pendingTab!;
    void advance(ConnectStage stage) {
      if (progressAttempt != null) {
        progressTab.connectProgress.advance(progressAttempt, stage);
      }
    }

    final id = reuseTab?.id ?? pendingTab!.id;
    final tab = reuseTab ?? pendingTab!;
    final connectionGeneration = pendingTab != null
        ? pendingTab.connectionGeneration
        : ++tab.connectionGeneration;
    bool attemptCurrent() => _isTerminalTabOpen(tab) &&
        tab.connectionGeneration == connectionGeneration;
    tab.host = host;
    tab.state = 'connecting';
    tab.errorMessage = null;
    if (reuseTab == null) tab.sourceOverride = sourceOverride;
    tab.remoteDeviceId = plan.deviceId;
    tab.sourceRoute = plan.route;
    tab.remoteEgress = null;
    tab.sourceErrorCode = null;
    tab.connectionCancellation = SshConnectCancellation();
    tab.sshAuthenticationCancelled = Completer<void>();
    tab.connectionCredentialFingerprints.clear();
    tab.connectionHostSnapshots.clear();
    tab.verifiedHostKeys.clear();
    tab.connectionCredentialFingerprints.addAll(
      connectionCredentialFingerprints,
    );
    tab.connectionHostSnapshots[host.id] = hostSnapshot;
    for (var index = 0; index < jumpRoute.length; index++) {
      tab.connectionHostSnapshots[jumpRoute[index].host.id] =
          jumpRouteSnapshots[index].$1;
    }
    // A new tab was registered, ordered and selected by _openPendingSshTab.
    _terminalTabs[id] = tab;
    _installTerminalRecovery(tab);
    tab.log = sessionLogs.begin(host: host, viaJump: jumpRoute.isNotEmpty);
    tab.shellHistoryRestoration = _restoreTerminalShellHistory(tab);
    unawaited(tab.shellHistoryRestoration);
    if (pendingTab == null) onTabOpened?.call(id);
    advance(ConnectStage.connecting);
    notifyListeners();
    Future<List<String>?> requestUserInfo(
      HostRecord challengeHost,
      SSHUserInfoRequest request,
    ) async {
      advance(ConnectStage.awaitingUser);
      try {
        return await _requestSshUserInfo(tab, challengeHost, request);
      } finally {
        advance(ConnectStage.authenticating);
      }
    }

    try {
      final connection = await _connectWithVerifiedHostKeys<SshConnection>(
        tab: tab,
        reviewTabId: id,
        hostCount: jumpRoute.length + 1,
        attemptCurrent: attemptCurrent,
        advance: advance,
        initialKnownHostAccountId: initialKnownHostAccountId,
        initialKnownHostDeviceId: initialKnownHostDeviceId,
        initialKnownHostVaultId: initialKnownHostVaultId,
        close: (connection) => connection.close(),
        connect: (trackedVerifyHostKeyFor) async {
          Future<bool> verifyHostKey(String type, String fingerprint) =>
              trackedVerifyHostKeyFor(host, type, fingerprint);
          final sshJumpHops = jumpRoute
              .map(
                (hop) => SshJumpHop(
                  host: hop.host,
                  credential: hop.credential,
                  verifyHostKey: (type, fingerprint) =>
                      trackedVerifyHostKeyFor(hop.host, type, fingerprint),
                ),
              )
              .toList(growable: false);
          Future<bool> verifyLegacyJumpHostKey(
            String type,
            String fingerprint,
          ) => jumpRoute.isEmpty
              ? Future<bool>.value(false)
              : trackedVerifyHostKeyFor(jumpRoute.last.host, type, fingerprint);

          final connector = sshConnectorForTesting;
          final jumpConnector = sshConnectorWithJumpForTesting;
          final routeConnector = sshConnectorWithRouteForTesting;
          final userInfoConnector = sshConnectorWithUserInfoForTesting;
          final cancellationConnector = sshConnectorWithCancellationForTesting;
          final connectCancellation = tab.connectionCancellation!;
          return cancellationConnector != null
              ? await cancellationConnector(
                  host: host,
                  credential: credential,
                  verifyHostKey: verifyHostKey,
                  jumpHops: sshJumpHops,
                  cancellation: connectCancellation,
                  onUserInfoRequest: requestUserInfo,
                )
              : userInfoConnector != null
              ? await userInfoConnector(
                  host: host,
                  credential: credential,
                  verifyHostKey: verifyHostKey,
                  jumpHops: sshJumpHops,
                  onUserInfoRequest: requestUserInfo,
                )
              : routeConnector != null
              ? await routeConnector(
                  host: host,
                  credential: credential,
                  verifyHostKey: verifyHostKey,
                  jumpHops: sshJumpHops,
                )
              : jumpConnector != null
              ? await jumpConnector(
                  host: host,
                  credential: credential,
                  verifyHostKey: verifyHostKey,
                  jumpHost: jumpRoute.isEmpty ? null : jumpRoute.last.host,
                  jumpCredential: jumpRoute.isEmpty
                      ? null
                      : jumpRoute.last.credential,
                  verifyJumpHostKey: jumpRoute.isEmpty
                      ? null
                      : verifyLegacyJumpHostKey,
                )
              : connector != null && jumpRoute.isEmpty
              ? await connector(
                  host: host,
                  credential: credential,
                  verifyHostKey: verifyHostKey,
                )
              : connector != null
              ? throw StateError(currentL10n.theCurrentTestSshConnectorDoesnt)
              : await SshService(
                  api: client!,
                  deviceId: identity!.deviceId,
                  knownHostDecisionLock: _knownHostDecisionLock,
                  // Local: direct (browser: relay); Server: relay; a remote
                  // client: hop 0 through its egress (design §7.6).
                  useRelay: _sshUseRelay(plan),
                  directSocketConnector: _sourceSocketConnector(
                    plan,
                    tabId: id,
                    protocol: 'ssh',
                    cancel: connectCancellation.whenCancelled,
                  ),
                ).connect(
                  host: host,
                  credential: credential,
                  verifyHostKey: verifyHostKey,
                  jumpHops: sshJumpHops,
                  knownHostDecisionScope:
                      _requireRepository().knownHostDecisionScope,
                  cancellation: connectCancellation,
                  onUserInfoRequest: requestUserInfo,
                );
        },
      );
      if (!attemptCurrent() || (reuseTab != null && tab.recovery?.available != true) ||
          !connectScopeCurrent()) {
        await connection.close();
        // Account/Vault/lock scope changed while connecting: this attempt is
        // still the tab's own, so report it instead of leaving it loading.
        if (attemptCurrent()) {
          _failTerminalConnectAttempt(
            tab,
            progressAttempt,
            StateError(currentL10n.theWorkspaceChanged),
          );
        }
        return;
      }
      tab.connection = connection;
      transferSshConnectOwnership(connection);
      tab.connectionCancellation = null;
      tab.state = 'connected';
      tab.errorMessage = null;
      if (progressAttempt != null) {
        tab.connectProgress.succeed(progressAttempt);
      }
      tab.clearReconnectFailure();
      tab.recovery?.update(connected: true);
      tab.log?.markConnected();
      // A reconnect reuses the tab's terminal; start from default modes, on
      // a line of its own.
      beginTerminalSession(tab.terminal);
      // Replacing the SSH transport does not relayout a retained terminal,
      // so onResize may never fire. Replay its current size for every new PTY.
      connection.resize(tab.terminal.viewWidth, tab.terminal.viewHeight);
      tab.resetOutputCoalescer(flushPending: false);
      final coalescer = TerminalOutputCoalescer(
        onFlush: (batch) {
          if (!attemptCurrent() || !identical(tab.connection, connection)) {
            return;
          }
          tab.terminal.write(batch);
          tab.log?.output(batch);
          tab.publishOutputToFanout(batch);
        },
      );
      tab.outputCoalescer = coalescer;
      tab.outputSubscription = connection.output.listen(
        (text) {
          if (!attemptCurrent() || !identical(tab.connection, connection)) return;
          coalescer.add(text);
        },
        onError: (Object error) {
          _handleTerminalConnectionEnded(tab, connection, error: error);
        },
        onDone: () {
          _handleTerminalConnectionEnded(tab, connection);
        },
      );
      _setNotice(currentL10n.sshConnectedToEndpoint(host.endpoint));
      notifyListeners();
    } catch (error) {
      if (!attemptCurrent()) return;
      tab.cancelPendingSshAuthentication();
      tab.log?.markFailed(error);
      tab.state = 'failed';
      tab.recovery?.update(connected: false);
      tab.errorMessage = friendlyError(error);
      if (progressAttempt != null) {
        tab.connectProgress.fail(progressAttempt, _connectFailureMessage(error));
      } else if (tab.recovery?.everConnected == true) {
        _noteReconnectFailure(
          tab,
          tab.errorMessage!,
          remoteRefusal: error is RemoteAccessException,
        );
      }
      _setError(friendlyError(error));
      rethrow;
    } finally {
      // Any exit that neither connected nor reported keeps no loading state.
      if (progressAttempt != null &&
          attemptCurrent() &&
          tab.connectProgress.isCurrent(progressAttempt)) {
        tab.connectProgress.fail(
          progressAttempt,
          tab.errorMessage ?? currentL10n.theWorkspaceChanged,
        );
      }
    }
  }

  Future<T> _connectWithVerifiedHostKeys<T extends Object>({
    required TerminalTabSession tab,
    required String reviewTabId,
    required int hostCount,
    required bool Function() attemptCurrent,
    required void Function(ConnectStage) advance,
    required String? initialKnownHostAccountId,
    required String? initialKnownHostDeviceId,
    required String? initialKnownHostVaultId,
    required Future<T> Function(
      Future<bool> Function(HostRecord, String, String),
    )
    connect,
    required Future<void> Function(T) close,
  }) async {
    KnownHostApprovalRequest? hostKeyDecisionToResolve;
    // A full SSH retry starts at the first Jump Host again. Keep each
    // endpoint proof only for this bounded route setup so a later-hop review
    // does not force already reviewed earlier hops through another Vault sync.
    // The proofs apply only to this SSH route setup.
    final verifiedHostKeyProofs = <String, _VerifiedTerminalHostKeyProof>{};
    Future<bool> verifyHostKeyFor(
      HostRecord keyHost,
      String type,
      String fingerprint,
    ) async {
      try {
        if (!attemptCurrent()) return false;
        final canonicalHost = canonicalizeKnownHost(keyHost.address);
        final presentedProof = VerifiedTerminalHostKey(
          host: canonicalHost,
          port: keyHost.port,
          algorithm: type,
          fingerprint: fingerprint,
        );
        // Reuse only a proof for this exact canonical endpoint, algorithm,
        // and fingerprint while this route setup is in progress. Recheck
        // the current account/device/Vault scope and the authenticated local
        // KnownHost projection for every handshake. An unrelated repository
        // rebuild may advance the decision generation during approval of a
        // later hop; revalidate the exact endpoint in the current repository
        // instead of forcing every earlier hop through another full route
        // restart.
        final verifiedProof = verifiedHostKeyProofs[presentedProof.proofKey];
        if (verifiedProof != null) {
          final verifiedRepository = verifiedProof.repository;
          final usingTestTrust = knownHostTrustStatusForTesting != null;
          final testProofStillCurrent =
              usingTestTrust &&
              (verifiedRepository == null ||
                  identical(_repository, verifiedRepository)) &&
              verifiedProof.generation == _knownHostDecisionGeneration;
          final scopeStillCurrent =
              verifiedProof.hostKey.proofKey == presentedProof.proofKey &&
              verifiedProof.accountId == _vaultPrincipal?.accountId &&
              verifiedProof.deviceId == identity?.deviceId &&
              verifiedProof.deviceId == _vaultPrincipal?.deviceId &&
              verifiedProof.vaultId == activeVault?.id;
          void requestFreshDecision() {
            hostKeyDecisionToResolve = KnownHostApprovalRequest(
              host: canonicalHost,
              port: keyHost.port,
              algorithm: type,
              fingerprint: fingerprint,
              previouslyRevoked: false,
              legacyAlgorithms: currentSshLegacyAlgorithms,
            );
          }

          if (!scopeStillCurrent) {
            verifiedHostKeyProofs.remove(presentedProof.proofKey);
            throw StateError(currentL10n.sshHostKeyApprovalProofAccount);
          }
          if (usingTestTrust) {
            if (!testProofStillCurrent) {
              verifiedHostKeyProofs.remove(presentedProof.proofKey);
              requestFreshDecision();
              return false;
            }
          } else {
            if (_knownHostStateTransitionPending) {
              verifiedHostKeyProofs.remove(presentedProof.proofKey);
              requestFreshDecision();
              return false;
            }
            _ensureKnownHostDecisionCurrent();
            _ensureKnownHostDecisionScopeCurrent(
              accountId: verifiedProof.accountId,
              deviceId: verifiedProof.deviceId,
              vaultId: verifiedProof.vaultId,
            );
            final currentRepository = _repository;
            if (currentRepository == null) {
              verifiedHostKeyProofs.remove(presentedProof.proofKey);
              requestFreshDecision();
              return false;
            }
            final generationBeforeTrustRead = _knownHostDecisionGeneration;
            // A route proof may be reused across hops/retries, but local
            // KnownHost state can change without rebuilding the Repository
            // (for example, a revocation queued from another route). Recheck
            // the authenticated local projection and exact outbox state
            // without holding this SSH handshake open for a network pull.
            final cachedTrust = await currentRepository
                .cachedKnownHostTrustSnapshot(
                  host: canonicalHost,
                  port: keyHost.port,
                  algorithm: type,
                  fingerprint: fingerprint,
                );
            if (verifiedProof.accountId != _vaultPrincipal?.accountId ||
                verifiedProof.deviceId != identity?.deviceId ||
                verifiedProof.deviceId != _vaultPrincipal?.deviceId ||
                verifiedProof.vaultId != activeVault?.id) {
              verifiedHostKeyProofs.remove(presentedProof.proofKey);
              throw StateError(currentL10n.sshHostKeyApprovalProofAccount);
            }
            if (!identical(_repository, currentRepository) ||
                _knownHostStateTransitionPending ||
                generationBeforeTrustRead != _knownHostDecisionGeneration) {
              verifiedHostKeyProofs.remove(presentedProof.proofKey);
              requestFreshDecision();
              return false;
            }
            if (cachedTrust.status != KnownHostTrustStatus.trusted) {
              verifiedHostKeyProofs.remove(presentedProof.proofKey);
              requestFreshDecision();
              return false;
            }
            if (!identical(verifiedRepository, currentRepository) ||
                verifiedProof.generation != generationBeforeTrustRead) {
              // The proof remains valid only because the exact current
              // endpoint/fingerprint is still trusted in the current
              // authenticated projection. Refresh its route-local binding
              // so subsequent hops do not restart this route again.
              verifiedHostKeyProofs[presentedProof.proofKey] =
                  _VerifiedTerminalHostKeyProof(
                    hostKey: presentedProof,
                    repository: currentRepository,
                    generation: generationBeforeTrustRead,
                    accountId: verifiedProof.accountId,
                    deviceId: verifiedProof.deviceId,
                    vaultId: verifiedProof.vaultId,
                  );
            }
          }
          tab.verifiedHostKeys[presentedProof.key] = presentedProof;
          return true;
        }
        // Resolve local trust and any user review outside this handshake,
        // then retry with a proof bound to the exact key and Vault scope.
        hostKeyDecisionToResolve = KnownHostApprovalRequest(
          host: canonicalHost,
          port: keyHost.port,
          algorithm: type,
          fingerprint: fingerprint,
          previouslyRevoked: false,
          legacyAlgorithms: currentSshLegacyAlgorithms,
        );
        return false;
      } catch (error) {
        rethrow;
      }
    }

    // Progress follows the real handshake: a presented key moves the tab to
    // "verifying", an accepted key to "signing in".
    Future<bool> trackedVerifyHostKeyFor(
      HostRecord keyHost,
      String type,
      String fingerprint,
    ) async {
      advance(ConnectStage.verifyingHost);
      final accepted = await verifyHostKeyFor(keyHost, type, fingerprint);
      if (accepted) advance(ConnectStage.authenticating);
      return accepted;
    }

    final maxHostKeyRestarts = hostCount * 2;
    var hostKeyRestartCount = 0;
    while (true) {
      hostKeyDecisionToResolve = null;
      advance(ConnectStage.connecting);
      T? attemptConnection;
      try {
        attemptConnection = await connect(trackedVerifyHostKeyFor);
      } catch (_) {
        if (hostKeyDecisionToResolve == null) rethrow;
      }

      final request = hostKeyDecisionToResolve;
      if (request == null) {
        return attemptConnection!;
      }
      if (attemptConnection != null) await close(attemptConnection);
      if (++hostKeyRestartCount > maxHostKeyRestarts) {
        throw StateError(currentL10n.tooManySshHostKeyChecks);
      }
      if (!attemptCurrent()) throw const SshConnectCancelledException();
      var decision = await _knownHostTrustDecision(
        host: request.host,
        port: request.port,
        algorithm: request.algorithm,
        fingerprint: request.fingerprint,
      );
      if (!attemptCurrent()) throw const SshConnectCancelledException();
      final usingTestTrust = knownHostTrustStatusForTesting != null;
      if (!usingTestTrust) {
        _ensureKnownHostDecisionScopeCurrent(
          accountId: initialKnownHostAccountId,
          deviceId: initialKnownHostDeviceId,
          vaultId: initialKnownHostVaultId,
        );
      } else if (decision.generation != _knownHostDecisionGeneration) {
        throw StateError(currentL10n.sshHostKeyTestDecisionBecame);
      }
      if (decision.status == KnownHostTrustStatus.changed ||
          decision.status == KnownHostTrustStatus.conflict) {
        throw const SshHostKeyVerificationException(SshHostKeyFailure.changed);
      }

      if (decision.status != KnownHostTrustStatus.trusted) {
        // Tabs connect independently, so several can reach an unknown host
        // key at once. Their reviews are shown one at a time, and the next
        // one starts when the previous approval is stored: a tab that
        // waited asks again first, so tabs connecting to the same new Host
        // are answered by one review. Storing takes a moment; when it is
        // held up the next review is shown anyway.
        final earlierReview = _hostKeyReview;
        final review = _hostKeyReview = _HostKeyReviewTurn();
        final storedBefore = _hostKeyApprovalsStored;
        try {
          if (earlierReview != null) {
            await earlierReview.answered.future;
            await earlierReview.stored.future.timeout(
              const Duration(seconds: 2),
              onTimeout: () {},
            );
            if (!attemptCurrent()) throw const SshConnectCancelledException();
          }
          if (_hostKeyApprovalsStored != storedBefore) {
            decision = await _knownHostTrustDecision(
              host: request.host,
              port: request.port,
              algorithm: request.algorithm,
              fingerprint: request.fingerprint,
            );
            if (!attemptCurrent()) throw const SshConnectCancelledException();
            if (!usingTestTrust) {
              _ensureKnownHostDecisionScopeCurrent(
                accountId: initialKnownHostAccountId,
                deviceId: initialKnownHostDeviceId,
                vaultId: initialKnownHostVaultId,
              );
            } else if (decision.generation != _knownHostDecisionGeneration) {
              throw StateError(currentL10n.sshHostKeyTestDecisionBecame);
            }
            if (decision.status == KnownHostTrustStatus.changed ||
                decision.status == KnownHostTrustStatus.conflict) {
              throw const SshHostKeyVerificationException(
                SshHostKeyFailure.changed,
              );
            }
          }
          if (decision.status != KnownHostTrustStatus.trusted) {
            final approvalRequest = KnownHostApprovalRequest(
              host: request.host,
              port: request.port,
              algorithm: request.algorithm,
              fingerprint: request.fingerprint,
              legacyAlgorithms: request.legacyAlgorithms,
              previouslyRevoked:
                  decision.status == KnownHostTrustStatus.revoked,
              // Reviewed inside its own tab, also for a background reconnect.
              tabId: reviewTabId,
            );
            final confirmDetailed = askTrustHostApproval;
            final confirmLegacy = askTrustHost;
            // Without a window to ask in, a tab opened for another device
            // still asks in its pane: that device answers it (§7.7a).
            final openedFor = _remoteOpenedHosts[reviewTabId] != null
                ? _terminalTabs[reviewTabId]
                : null;
            advance(ConnectStage.awaitingUser);
            final approved = confirmDetailed != null
                ? await confirmDetailed(approvalRequest)
                : openedFor != null
                ? await openedFor.connectProgress.ask(approvalRequest)
                : confirmLegacy != null
                ? await confirmLegacy(
                    endpointKey(host: request.host, port: request.port),
                    request.fingerprint,
                  )
                : false;
            review.answer();
            if (!attemptCurrent() || !approved) {
              throw const SshHostKeyVerificationException(
                SshHostKeyFailure.rejected,
              );
            }
            advance(ConnectStage.verifyingHost);
            await approveKnownHost(
              host: approvalRequest.host,
              port: approvalRequest.port,
              algorithm: approvalRequest.algorithm,
              fingerprint: approvalRequest.fingerprint,
            );
            _hostKeyApprovalsStored++;
            // Bind the route proof to the authenticated local approval. A
            // background sync or another window may have changed that state
            // while the review was open; no server acknowledgement is needed.
            try {
              decision = await _knownHostTrustDecision(
                host: approvalRequest.host,
                port: approvalRequest.port,
                algorithm: approvalRequest.algorithm,
                fingerprint: approvalRequest.fingerprint,
              );
            } on StateError {
              if (_knownHostStateTransitionPending ||
                  _vaultMembershipChangeActive) {
                continue;
              }
              rethrow;
            }
            if (decision.status == KnownHostTrustStatus.changed ||
                decision.status == KnownHostTrustStatus.conflict) {
              throw const SshHostKeyVerificationException(
                SshHostKeyFailure.changed,
              );
            }
            if (decision.status != KnownHostTrustStatus.trusted) {
              throw StateError(currentL10n.vaultSyncDidNotConfirmThe);
            }
          }
        } finally {
          if (identical(_hostKeyReview, review)) _hostKeyReview = null;
          review.finish();
        }
      }

      if (!usingTestTrust) {
        _ensureKnownHostDecisionScopeCurrent(
          accountId: initialKnownHostAccountId,
          deviceId: initialKnownHostDeviceId,
          vaultId: initialKnownHostVaultId,
        );
        // Membership and snapshot refreshes can begin after a successful
        // preflight (for example, while a reviewed approval is syncing).
        // Keep the transport closed and resolve the decision again on the
        // next bounded pass instead of failing the user's connection or
        // carrying a proof across the transition.
        if (_knownHostStateTransitionPending || _vaultMembershipChangeActive) {
          continue;
        }
        _ensureKnownHostDecisionCurrent();
      }
      if ((decision.repository != null &&
              !identical(_repository, decision.repository)) ||
          decision.generation != _knownHostDecisionGeneration) {
        if (!usingTestTrust) continue;
        throw StateError(currentL10n.sshHostKeyTestDecisionBecame);
      }
      final verifiedProof = VerifiedTerminalHostKey(
        host: request.host,
        port: request.port,
        algorithm: request.algorithm,
        fingerprint: request.fingerprint,
      );
      verifiedHostKeyProofs[verifiedProof.proofKey] =
          _VerifiedTerminalHostKeyProof(
            hostKey: verifiedProof,
            repository: decision.repository,
            generation: decision.generation,
            accountId: _vaultPrincipal?.accountId,
            deviceId: identity?.deviceId,
            vaultId: activeVault?.id,
          );
      if (!attemptCurrent()) throw const SshConnectCancelledException();
    }
  }

  void _handleTerminalConnectionEnded(
    TerminalTabSession tab,
    SshConnection connection, {
    Object? error,
  }) {
    if (!_isTerminalTabOpen(tab) || !identical(tab.connection, connection)) {
      return;
    }
    tab.resetOutputCoalescer(flushPending: true);
    final subscription = tab.outputSubscription;
    tab.outputSubscription = null;
    final tmuxHandle = _tmuxAttachHandles.remove(tab.id);
    tmuxHandle?.close();
    _tmuxOperationCancellations.remove(tab.id)?.cancel();
    _clearShellIntegrationFor(tab);
    tab.connection = null;
    tab.sftp = null;
    tab.sftpOpening = null;
    tab.state = 'disconnected';
    final disconnectReason =
        sshConnectionHealthOf(connection)?.keepaliveTimedOut == true
        ? 'keepalive_timeout'
        : error != null
        ? 'transport_error'
        : 'remote_closed';
    tab.recovery?.update(connected: false, disconnectReason: disconnectReason);
    tab.log?.markClosed(
      error == null ? SessionLogEndReason.remote : SessionLogEndReason.error,
      error: error,
    );
    if (error != null) tab.errorMessage = friendlyError(error);
    // Whatever was running can no longer restore the terminal modes it set
    // (alternate screen, mouse reporting, bracketed paste...).
    resetTerminalForNewSession(tab.terminal);
    _noteRemoteEgressRefusal(tab);
    _notifyListenersIfAlive();
    unawaited(_cleanupEndedTerminalConnection(subscription, connection));
  }

  /// The connection of [tab] went through a remote client that ended it
  /// with a reason of its own (Remote Access turned off, this device revoked
  /// or denied, its workspace locked …): the tab says so now, not only after
  /// the next attempt (design §7.3), and automatic reconnects stop after a
  /// refusal that no attempt can get past.
  void _noteRemoteEgressRefusal(TerminalTabSession tab) {
    final egress = tab.remoteEgress;
    if (egress == null) return;
    tab.remoteEgress = null;
    void note() {
      final code = egress.closeCode;
      if (!remoteEgressEndIsRefusal(code) ||
          !_isTerminalTabOpen(tab) ||
          tab.remoteEgress != null ||
          tab.state == 'connecting' ||
          tab.state == 'connected') {
        return;
      }
      final message = friendlyError(
        RemoteAccessException(code!, deviceId: tab.remoteDeviceId),
      );
      tab.errorMessage = message;
      _noteReconnectFailure(tab, message, remoteRefusal: true);
      if (remoteSourceFinalCodes.contains(code)) {
        tab.recovery?.blockAutomatic();
      }
      _notifyListenersIfAlive();
    }

    if (egress.closeCode != null) {
      note();
    } else {
      // The transport noticed the end before the channel reported its code.
      unawaited(
        egress.done
            .timeout(remoteEgressCloseGrace, onTimeout: () {})
            .then((_) => note(), onError: (Object _) {}),
      );
    }
  }

  /// A reconnect of [tab] failed with [message]: it goes below the output,
  /// and on the Connection lost card as well when the remote client the tab
  /// goes through refused it ([remoteRefusal]), which would otherwise still
  /// say how the connection ended ("Closed by remote host").
  void _noteReconnectFailure(
    TerminalTabSession tab,
    String message, {
    required bool remoteRefusal,
  }) {
    tab.noteReconnectFailure(message);
    if (remoteRefusal) tab.recovery?.noteDisconnectMessage(message);
  }

  Future<void> _cleanupEndedTerminalConnection(
    StreamSubscription<String>? subscription,
    SshConnection? connection,
  ) async {
    try {
      await subscription?.cancel();
    } catch (_) {
      // The stream has already ended; a cancellation race is harmless here.
    }
    try {
      await connection?.close();
    } catch (_) {
      // Do not turn an already-reported stream failure into an unhandled error.
    }
  }

  bool _isTerminalTabOpen(TerminalTabSession tab) =>
      !tab.closed && identical(_terminalTabs[tab.id], tab);

  Future<List<String>?> _requestSshUserInfo(
    TerminalTabSession tab,
    HostRecord host,
    SSHUserInfoRequest request,
  ) async {
    if (!_isTerminalTabOpen(tab)) {
      throw const SshKeyboardInteractiveCancelled();
    }
    final cancelled = tab.sshAuthenticationCancelled.future;
    final opened = _remoteOpenedHosts[tab.id];
    final ask = askSshUserInfo;
    if (opened == null && ask == null) {
      throw const SshKeyboardInteractiveCancelled();
    }
    final responses = await Future.any<List<String>?>([
      // A tab opened for another device asks in its own pane and on that
      // device at once (design §7.7a).
      opened != null
          ? opened.askUserInfo(host, request, cancelled)
          : ask!(host, request, cancelled),
      cancelled.then<List<String>?>((_) => null),
    ]);
    if (!_isTerminalTabOpen(tab) ||
        responses == null ||
        responses.length != request.prompts.length) {
      throw const SshKeyboardInteractiveCancelled();
    }
    return responses;
  }

  TerminalTabSession _createTerminalTab({
    required String id,
    required HostRecord? host,
  }) {
    final tab = TerminalTabSession(
      id: id,
      host: host,
      shellHistoryVaultId: activeVault?.id,
      onShellHistoryChanged: _notifyListenersIfAlive,
    );
    tab.shellHistoryRepository = _newShellHistoryRepository();
    tab.onShellCommandsCompleted = (commands) {
      tab.shellHistoryPersistenceQueue = tab.shellHistoryPersistenceQueue
          .then((_) => _persistTerminalShellHistory(tab, commands))
          .catchError((Object _) {});
    };
    tab.terminal.onOutput = (text) {
      if (!tab.cloudRenderingOutput && !tab.terminal.writing) {
        _terminalJoinHost?.typed(_terminalJoinKey(tab));
        _typedIn(tab);
      }
      sendTerminalInputFor(id, text);
    };
    tab.terminal.onResize = (columns, rows, _, _) =>
        resizeTerminalFor(id, columns, rows);
    return tab;
  }

  EncryptedShellHistoryRepository? _newShellHistoryRepository() {
    final currentSession = session;
    final currentIdentity = identity;
    final baseUrl = api?.baseUrl ?? serverUrl;
    if (currentSession == null || currentIdentity == null || baseUrl == null) {
      return null;
    }
    try {
      return EncryptedShellHistoryRepository(
        database: database,
        crypto: crypto,
        identity: currentIdentity,
        baseUrl: baseUrl,
        accountId: currentSession.accountId,
      );
    } on Object {
      // A malformed or unavailable namespace must not interrupt SSH setup.
      return null;
    }
  }

  Future<void> _restoreTerminalShellHistory(TerminalTabSession tab) async {
    final repository = tab.shellHistoryRepository;
    final hostId = tab.host?.id;
    if (repository == null || hostId == null) return;
    final restorationGeneration = tab.shellHistoryRestorationGeneration;
    try {
      final persisted = await repository.load(hostId: hostId);
      if (!_isTerminalTabOpen(tab) ||
          !identical(tab.shellHistoryRepository, repository) ||
          tab.shellHistoryRestorationGeneration != restorationGeneration) {
        return;
      }
      final combined = <String, ShellIntegrationCompletedCommand>{};
      for (final entry in persisted) {
        final command = entry.commandEvent;
        combined[_shellHistoryEventKey(command)] = command;
      }
      for (final command in tab.shellIntegrationHistory) {
        combined[_shellHistoryEventKey(command)] = command;
      }
      final ordered = combined.values.toList()
        ..sort((left, right) {
          final time = left.completedAt.compareTo(right.completedAt);
          return time == 0 ? left.command.compareTo(right.command) : time;
        });
      tab.replaceShellIntegrationHistory(ordered);
    } on Object {
      // History is a convenience feature. A corrupt local row must not block
      // an SSH connection or leak command/ciphertext details to diagnostics.
    }
  }

  Future<void> _persistTerminalShellHistory(
    TerminalTabSession tab,
    List<ShellIntegrationCompletedCommand> commands,
  ) async {
    final repository = tab.shellHistoryRepository;
    final hostId = tab.host?.id;
    final currentSession = session;
    final currentIdentity = identity;
    final currentBaseUrl = api?.baseUrl ?? serverUrl;
    if (repository == null ||
        hostId == null ||
        currentSession == null ||
        currentIdentity == null ||
        currentBaseUrl == null ||
        currentSession.accountId != repository.accountId ||
        currentIdentity.deviceId != repository.deviceId ||
        repository.serverNamespace != secureStorageNamespace(currentBaseUrl)) {
      return;
    }
    for (final command in commands) {
      try {
        final entryId = await repository.record(
          hostId: hostId,
          command: command,
        );
        final vaultId = tab.shellHistoryVaultId;
        final currentIdentity = identity;
        final currentRepository = _repository;
        if ((_shellHistorySyncEnabled || _shellHistorySyncEnableInProgress) &&
            vaultId != null &&
            activeVault?.id == vaultId &&
            currentIdentity != null &&
            currentRepository?.vaultId == vaultId) {
          await _enqueueShellHistoryVaultRecord(
            repository: currentRepository!,
            vaultId: vaultId,
            record: ShellHistoryRecord(
              id: entryId,
              hostRecordId: hostId,
              command: command.command,
              exitStatus: command.exitStatus,
              startedAtMs: command.startedAt.toUtc().millisecondsSinceEpoch,
              completedAtMs: command.completedAt.toUtc().millisecondsSinceEpoch,
              sourceDeviceId: currentIdentity.deviceId,
            ),
          );
        }
      } on Object {
        // Never log shell command contents or ciphertext. The live tab history
        // remains usable even if local persistence is temporarily unavailable.
      }
    }
  }

  Future<void> _enqueueShellHistoryVaultRecord({
    required SyncRepository repository,
    required String vaultId,
    required ShellHistoryRecord record,
  }) {
    final previous = _shellHistorySyncWriteQueue;
    final next = previous.then((_) async {
      if ((!_shellHistorySyncEnabled && !_shellHistorySyncEnableInProgress) ||
          activeVault?.id != vaultId ||
          !identical(_repository, repository) ||
          repository.vaultId != vaultId ||
          repository.canWrite != true ||
          repository.deletionPending ||
          activeVault?.canWrite != true ||
          activeVault?.status != 'active' ||
          !hosts.any((host) => host.id == record.hostRecordId)) {
        return;
      }
      final cached = await database.cachedEnvelope(
        vaultId,
        record.id,
        instanceId: repository.instanceId,
        serverSpaceId: repository.serverSpaceId,
      );
      final pending = await database.allPendingOperations(
        vaultId,
        instanceId: repository.instanceId,
        serverSpaceId: repository.serverSpaceId,
      );
      if (cached != null || pending.any((item) => item.recordId == record.id)) {
        return;
      }
      if ((!_shellHistorySyncEnabled && !_shellHistorySyncEnableInProgress) ||
          activeVault?.id != vaultId ||
          !identical(_repository, repository)) {
        return;
      }
      await repository.saveRecord(
        recordId: record.id,
        plaintext: record.toJson(),
        operation: 'create',
      );
      _automaticSync.scheduleEdit();
    });
    _shellHistorySyncWriteQueue = next.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return next;
  }

  String _shellHistoryEventKey(ShellIntegrationCompletedCommand command) =>
      canonicalJson({
        'command': command.command,
        'exit_status': command.exitStatus,
        'started_at_ms': command.startedAt.toUtc().millisecondsSinceEpoch,
        'completed_at_ms': command.completedAt.toUtc().millisecondsSinceEpoch,
      });

  TerminalTabSession? _compatibilityTerminalTab({bool create = false}) {
    final active = activeTerminalTab;
    if (active != null) return active;
    if (!create) return null;
    final id = 'legacy-${_uuid.v4()}';
    final tab = _createTerminalTab(id: id, host: selectedHost);
    tab.state = 'disconnected';
    _terminalTabs[id] = tab;
    _terminalTabOrder.add(id);
    _activeTerminalTabId = id;
    tab.shellHistoryRestoration = _restoreTerminalShellHistory(tab);
    unawaited(tab.shellHistoryRestoration);
    return tab;
  }

  List<TerminalTabSession> get visibleTerminalTabs =>
      List.unmodifiable(terminalTabs.where((tab) => !tab.detached));

  void reorderTerminalTab(String id, String? beforeId) {
    if (id == beforeId || !_terminalTabOrder.contains(id)) return;
    if (beforeId != null && !_terminalTabOrder.contains(beforeId)) return;
    _terminalTabOrder.remove(id);
    final index = beforeId == null
        ? _terminalTabOrder.length
        : _terminalTabOrder.indexOf(beforeId);
    _terminalTabOrder.insert(index, id);
    _notifyListenersIfAlive();
  }

  void markTerminalDetached(String id, bool detached) {
    final tab = _terminalTabs[id];
    if (tab == null || tab.closed) return;
    tab.detached = detached;
    // A tab A's user pulled into its own window is theirs from then on (I17);
    // it is no longer the active tab here, so focus alone would not notice.
    if (detached) remoteTerminalAttachments.convertSpawned(id);
    if (detached && _activeTerminalTabId == id) {
      _activeTerminalTabId = visibleTerminalTabs.lastOrNull?.id;
    } else if (!detached) {
      _activeTerminalTabId = id;
    }
    _notifyListenersIfAlive();
  }

  void activateTerminalTab(String id) {
    if (!_terminalTabs.containsKey(id) || _terminalTabs[id]!.closed) return;
    if (_activeTerminalTabId == id) return;
    _activeTerminalTabId = id;
    notifyListeners();
  }

  Future<void> closeTerminalTab(String id) async {
    if (_terminalTabs[id]?.desktop != null) {
      // Main and per-monitor desktop renderers end before the session.
      await DesktopTabWindows.closeAll(
        windows: ApplicationWindows.instance,
        owner: this,
        tabId: id,
      );
    } else {
      await ApplicationWindows.instance.closeSession(this, id);
    }
    final tab = _terminalTabs.remove(id);
    if (tab == null) return;
    terminalTabClosures++;
    final previousIndex = _terminalTabOrder.indexOf(id);
    _terminalTabOrder.remove(id);
    for (final workspaceId in _workspacePaneTerminalTabIds.keys.toList()) {
      final bindings = _workspacePaneTerminalTabIds[workspaceId]!;
      bindings.removeWhere((_, tabId) => tabId == id);
      if (bindings.isEmpty) _workspacePaneTerminalTabIds.remove(workspaceId);
    }
    tab.closed = true;
    tab.state = 'closed';
    tab.cancelPendingSshAuthentication();
    if (_activeTerminalTabId == id) {
      final visibleIds = visibleTerminalTabs.map((tab) => tab.id).toSet();
      _activeTerminalTabId =
          _terminalTabOrder
              .take(previousIndex)
              .where(visibleIds.contains)
              .lastOrNull ??
          _terminalTabOrder.where(visibleIds.contains).firstOrNull;
    }
    notifyListeners();
    remoteSessionReporter.markChanged();
    await _closeTerminalTabResources(tab);
  }

  Future<void> disconnectAllTerminalTabs() async {
    await ApplicationWindows.instance.closeOwner(this);
    final tabs = terminalTabs;
    _terminalTabs.clear();
    _terminalTabOrder.clear();
    _activeTerminalTabId = null;
    _workspacePaneTerminalTabIds.clear();
    _legacySftpEntries = [];
    for (final tab in tabs) {
      tab.closed = true;
      tab.state = 'closed';
      tab.cancelPendingSshAuthentication();
    }
    _notifyListenersIfAlive();
    if (!_controllerDisposed) remoteSessionReporter.markChanged();
    await Future.wait<void>(tabs.map(_closeTerminalTabResources));
  }

  Future<void> _closeTerminalTabResources(TerminalTabSession tab) async {
    // Closed tabs never show or restart an attempt again.
    tab.resetOutputCoalescer(flushPending: false);
    tab.cloudResizeDebounce?.cancel();
    _remoteOpenedHosts.close(tab.id);
    if (tab.remoteSpawnedHost) {
      _remoteHostRequester.dropLink(tab);
    } else {
      _remoteViewer.stop(tab);
    }
    tab.connectProgress.retire();
    tab.recovery?.dispose();
    tab.recovery = null;
    final cloud = tab.cloudSsh;
    tab.cloudSsh = null;
    await cloud?.close();
    tab.log?.markClosed(SessionLogEndReason.user);
    final desktop = tab.desktop;
    tab.desktop = null;
    await desktop?.close();
    desktop?.dispose();
    _closePendingConsole(tab);
    final console = tab.console;
    tab.console = null;
    await console?.close();
    tab.telnetCancellation?.cancel();
    tab.telnetCancellation = null;
    final telnet = tab.telnet;
    tab.telnet = null;
    await telnet?.close();
    _clearShellIntegrationFor(tab, clearHistory: true);
    await tab.shellHistoryPersistenceQueue.timeout(
      const Duration(seconds: 5),
      onTimeout: () {},
    );
    tab.shellHistoryRepository?.close();
    tab.shellHistoryRepository = null;
    tab.onShellCommandsCompleted = null;
    final connectCancellation = tab.connectionCancellation;
    tab.connectionCancellation = null;
    _tmuxOperationCancellations.remove(tab.id)?.cancel();
    final tmuxHandle = _tmuxAttachHandles.remove(tab.id);
    tab.resetOutputCoalescer(flushPending: false);
    final subscription = tab.outputSubscription;
    final connection = tab.connection;
    tab.outputSubscription = null;
    tab.connection = null;
    // SFTP channels are children of the SSHClient, so closing the client also
    // closes an active or still-opening SFTP channel. The opening future checks
    // the tab identity after it completes and can never reattach itself.
    tab.sftp = null;
    tab.sftpOpening = null;
    try {
      await connectCancellation?.cancel();
      if (subscription != null) await subscription.cancel();
    } finally {
      try {
        tmuxHandle?.close();
      } finally {
        try {
          if (connection != null) await connection.close();
        } finally {
          await tab.terminal.closeMirror();
        }
      }
    }
  }

  void sendTerminalInputFor(String? id, String input) {
    if (_controllerDisposed || workspaceLocked) return;
    final tmuxHandle = _tmuxAttachHandles[id];
    if (tmuxHandle != null) {
      final bytes = Uint8List.fromList(utf8.encode(input));
      unawaited(
        tmuxHandle
            .input(bytes)
            .whenComplete(() => bytes.fillRange(0, bytes.length, 0))
            .catchError((Object _) {}),
      );
      return;
    }
    final cloud = _terminalTabs[id]?.cloudSsh;
    if (cloud != null) { cloud.input(input, automatic: _terminalTabs[id]!.cloudRenderingOutput); return; }
    _terminalTabs[id]?.console?.input(input);
    if (_terminalTabs[id]?.telnet?.input(input) ==
        TelnetInputResult.tooLarge) {
      // Oversized paste: rejected whole, never sent truncated.
      _setError(currentL10n.telnetInputTooLarge);
    }
    _terminalTabs[id]?.connection?.input(input);
  }

  void resizeTerminalFor(String? id, int columns, int rows) {
    if (_controllerDisposed || workspaceLocked) return;
    final tmuxHandle = _tmuxAttachHandles[id];
    final tab = _terminalTabs[id];
    if (tmuxHandle != null) {
      tmuxHandle.resize(columns, rows);
    } else if (tab != null && !tab.applyingFollowedSize) {
      // A shared Server Sync PTY only takes the size of the window that owns
      // it, after the resize settles: a window drag would otherwise send a
      // burst of sizes, each one a full redraw of a program like Claude Code.
      if (tab.cloudSsh != null) _requestCloudSize(tab, columns, rows);
      tab.console?.resize(columns, rows);
      tab.telnet?.resize(columns, rows);
      tab.connection?.resize(columns, rows);
    }
    if (id != null) {
      if (tab != null) _terminalJoinHost?.resized(_terminalJoinKey(tab));
      // Remote viewers follow the session's size (protocol §14.2 `size`).
      remoteTerminalAttachments.sessionResized(id, columns, rows);
    }
  }

  /// The grid [id]'s view can show at its current size and font
  /// (TerminalSizeFrame). A Remote Access view asks the target for it (that
  /// applies only while this device controls the session and the target's
  /// own tab is hidden); a Server Sync window that owns the size applies it.
  void terminalViewGridChanged(String id, int columns, int rows) {
    final tab = _terminalTabs[id];
    if (tab == null ||
        !_isTerminalTabOpen(tab) ||
        _controllerDisposed ||
        columns < 1 ||
        rows < 1) {
      return;
    }
    tab.viewGrid = (columns, rows);
    if (workspaceLocked) return;
    final console = tab.console;
    if (console is RemoteAttachedConsole && tab.sizeFollow.value != null) {
      console.resize(columns, rows);
    }
    if (tab.cloudSsh != null && tab.cloudSizeOwner) {
      _requestCloudSize(tab, columns, rows);
    }
  }

  /// "Fit to this window": this window decides the shared session's size
  /// from now on; the other devices keep that grid, scaled. A Server Sync
  /// window resizes the shared PTY; a Remote Access view that holds the
  /// lease asks the target to take its size; a target's tab whose size a
  /// viewer took takes it back.
  void takeTerminalSize(String id) {
    final tab = _terminalTabs[id];
    if (tab == null ||
        !_isTerminalTabOpen(tab) ||
        _controllerDisposed ||
        workspaceLocked) {
      return;
    }
    if (tab.viewerOwnsSize) {
      remoteTerminalAttachments.localTookSize(id);
      _endViewerSize(tab);
      _notifyListenersIfAlive();
      return;
    }
    final console = tab.console;
    if (console is RemoteAttachedConsole) {
      final grid = tab.viewGrid;
      if (grid != null) console.takeSize(grid.$1, grid.$2);
      return;
    }
    if (tab.cloudSsh == null || tab.state != 'connected') return;
    // Somebody else has the keyboard, so their view decides the size.
    if (!(tab.cloudRoster.value?.youControl ?? !tab.cloudGuest)) return;
    tab.cloudSizeOwner = true;
    tab.cloudSizeDecided = true;
    tab.sizeFollow.value = null;
    final grid = tab.viewGrid;
    if (grid != null) _sendCloudSize(tab, grid.$1, grid.$2);
    _notifyListenersIfAlive();
  }

  /// Typing in a Server Sync window that follows another device's size
  /// makes this window decide it (like tmux's `window-size latest`): the
  /// device in use shows the session at its own size, the others scale it.
  /// This also recovers when the device that decided the size is gone.
  void _cloudTypedIn(TerminalTabSession tab) {
    if (tab.cloudSizeOwner || tab.sizeFollow.value?.canTake != true) return;
    takeTerminalSize(tab.id);
  }

  /// The user typed in [tab] (not a reply the terminal sent while rendering
  /// output, and not input from AI tools or a Remote Access viewer): the
  /// window in use decides the size, on every kind of shared session.
  void _typedIn(TerminalTabSession tab) {
    if (tab.viewerOwnsSize) {
      takeTerminalSize(tab.id);
      return;
    }
    final follow = tab.sizeFollow.value;
    if (tab.console is RemoteAttachedConsole) {
      final grid = tab.viewGrid;
      // Taken already when the target's size is this view's grid.
      if (follow != null &&
          follow.canTake &&
          grid != null &&
          (follow.columns, follow.rows) != grid) {
        takeTerminalSize(tab.id);
      }
      return;
    }
    _cloudTypedIn(tab);
  }

  /// Remote Access target: the controlling viewer took [tab]'s size. The
  /// session and every viewer take [columns]×[rows]; [tab] shows that grid
  /// scaled (TerminalSizeFrame) instead of resizing it back to its view.
  void _followViewerSize(TerminalTabSession tab, int columns, int rows) {
    if (!_isTerminalTabOpen(tab) || _controllerDisposed) return;
    tab.viewerOwnsSize = true;
    tab.sizeFollow.value = TerminalSizeFollow(columns, rows, canTake: true);
    if (tab.terminal.viewWidth != columns || tab.terminal.viewHeight != rows) {
      // resizeTerminalFor: the PTY, then every viewer (protocol `size`).
      tab.terminal.resize(columns, rows);
    }
  }

  /// [tab] decides its own size again: back to the grid its view shows.
  void _endViewerSize(TerminalTabSession tab) {
    if (!tab.viewerOwnsSize) return;
    tab.viewerOwnsSize = false;
    tab.sizeFollow.value = null;
    final grid = tab.viewGrid;
    if (grid == null || !_isTerminalTabOpen(tab) || _controllerDisposed) {
      return;
    }
    if (tab.terminal.viewWidth != grid.$1 ||
        tab.terminal.viewHeight != grid.$2) {
      tab.terminal.resize(grid.$1, grid.$2);
    }
  }

  static const _cloudResizeSettle = Duration(milliseconds: 150);

  void _requestCloudSize(TerminalTabSession tab, int columns, int rows) {
    if (!tab.cloudSizeOwner) return;
    tab.cloudPendingSize = (columns, rows);
    tab.cloudResizeDebounce?.cancel();
    tab.cloudResizeDebounce = Timer(_cloudResizeSettle, () {
      final size = tab.cloudPendingSize;
      tab.cloudPendingSize = null;
      if (size == null || !_isTerminalTabOpen(tab) || !tab.cloudSizeOwner) {
        return;
      }
      _sendCloudSize(tab, size.$1, size.$2);
    });
  }

  void _sendCloudSize(TerminalTabSession tab, int columns, int rows) {
    final cloud = tab.cloudSsh;
    if (cloud == null) return;
    // The same limits CloudSshAttachment.resize applies; it skips its
    // current size, so only a real change is sent (and echoed back).
    final width = columns.clamp(1, 300), height = rows.clamp(1, 200);
    if (width == cloud.columns && height == cloud.rows) return;
    tab.cloudSizesInFlight.add((width, height));
    cloud.resize(width, height);
  }

  /// The Server Sync PTY is [columns]×[rows] now: the attach snapshot, or a
  /// resize by any window. The echo of this window's own request keeps it the
  /// owner; any other size means another device resized the PTY, and this
  /// window follows that size from now on.
  void _cloudSizeApplied(
    TerminalTabSession tab,
    int columns,
    int rows, {
    bool snapshot = false,
  }) {
    final size = (columns, rows);
    final previous = tab.cloudSize;
    tab.cloudSize = size;
    final inFlight = tab.cloudSizesInFlight;
    final index = inFlight.indexOf(size);
    if (index >= 0) {
      inFlight.removeRange(0, index + 1);
      // This window's size is the newest the PTY took: every device sees
      // the resizes in the same order, so the last writer owns the size on
      // all of them, also when two windows asked for it at once.
      if (!snapshot) tab.cloudSizeOwner = true;
    } else if (!snapshot && tab.cloudSizeOwner && size != previous) {
      tab.cloudSizeOwner = false;
      tab.cloudPendingSize = null;
      tab.cloudResizeDebounce?.cancel();
    }
    if (tab.cloudSizeOwner) tab.cloudOwnedSize = size;
    tab.sizeFollow.value = tab.cloudSizeOwner
        ? null
        : TerminalSizeFollow(
            columns,
            rows,
            canTake: tab.cloudRoster.value?.youControl ?? !tab.cloudGuest,
          );
  }

  /// Puts [tab]'s terminal at the shared session's size without sending that
  /// size back to the session as this tab's own.
  void _applySessionSize(TerminalTabSession tab, int columns, int rows) {
    if (tab.terminal.viewWidth == columns && tab.terminal.viewHeight == rows) {
      return;
    }
    tab.applyingFollowedSize = true;
    try {
      tab.terminal.resize(columns, rows);
    } finally {
      tab.applyingFollowedSize = false;
    }
  }

  TerminalTabSession _sftpTab([String? id]) {
    final tab = id == null ? activeTerminalTab : _terminalTabs[id];
    if (tab == null || tab.closed || tab.connection == null) {
      throw StateError(currentL10n.connectToAnSshHostFirst);
    }
    return tab;
  }

  Future<SftpClient> _sftpClientFor(TerminalTabSession tab) async {
    if (!_isTerminalTabOpen(tab) || tab.connection == null) {
      throw StateError(currentL10n.sshSessionClosed);
    }
    final existing = tab.sftp;
    if (existing != null) return existing;
    final pending = tab.sftpOpening ??= tab.connection!.client.sftp();
    late final SftpClient sftp;
    try {
      sftp = await pending;
    } catch (_) {
      if (identical(tab.sftpOpening, pending)) tab.sftpOpening = null;
      rethrow;
    }
    if (!_isTerminalTabOpen(tab) || tab.connection == null) {
      throw StateError(currentL10n.sshSessionClosed);
    }
    tab.sftp ??= sftp;
    tab.sftpOpening = null;
    return tab.sftp!;
  }

  Future<List<SftpName>> _listSftpForTab(
    TerminalTabSession tab,
    String path,
  ) async {
    final nextPath = path.isEmpty ? '/' : path;
    final entries = visibleSftpEntries(
      await (await _sftpClientFor(tab)).listdir(nextPath),
    );
    if (!_isTerminalTabOpen(tab)) {
      throw StateError(currentL10n.sshSessionClosed);
    }
    tab.sftpEntries = entries;
    tab.sftpPath = nextPath;
    notifyListeners();
    return entries;
  }

  Future<void> makeSftpDirectory(String name, {String? sessionId}) async {
    final safeName = name.trim();
    if (!isSafeSftpBasename(safeName)) {
      throw FormatException(currentL10n.invalidFolderNameFormat);
    }
    final tab = _sftpTab(sessionId);
    final directory = tab.sftpPath;
    await (await _sftpClientFor(tab)).mkdir(sftpChildPath(directory, safeName));
    await _listSftpForTab(tab, directory);
  }

  Future<SftpTextSaveResult> saveSftpTextFile(
    SftpTextDocument document,
    String text, {
    Uint8List? expectedRemoteBytes,
    String? saveAsName,
    String? sessionId,
  }) async {
    final documentSessionId = document.sessionId;
    if (sessionId != null &&
        documentSessionId != null &&
        sessionId != documentSessionId) {
      throw StateError(currentL10n.theSftpDocumentBelongsToA);
    }
    final tab = _sftpTab(documentSessionId ?? sessionId);
    final service = await _sftpTextEditorService(tab);
    if (!_isTerminalTabOpen(tab)) {
      throw StateError(currentL10n.sshSessionClosed);
    }
    final result = saveAsName == null
        ? await service.save(
            document,
            text,
            expectedRemoteBytes: expectedRemoteBytes,
          )
        : await service.saveAs(
            sftpChildPath(tab.sftpPath, saveAsName),
            text,
            permissionBits: document.permissionBits,
          );
    if (!_isTerminalTabOpen(tab)) {
      if (result is SftpTextSaveSuccess) result.document.dispose();
      if (result is SftpTextRemoteChanged) result.latestDocument.dispose();
      throw StateError(currentL10n.sshSessionClosed);
    }
    if (result is SftpTextSaveSuccess) {
      _setNotice(
        result.permissionRestoreFailed
            ? currentL10n.savedNameButCouldntConfirmThe(result.document.name)
            : currentL10n.savedName(result.document.name),
      );
      try {
        await _listSftpForTab(tab, tab.sftpPath);
      } catch (error) {
        // The atomic remote replacement has already succeeded. Do not turn a
        // subsequent directory refresh error into a false save failure.
        _setError(currentL10n.theFileWasSavedButThe(friendlyError(error)));
      }
    }
    return result;
  }

  Future<SftpTextEditorService> _sftpTextEditorService(
    TerminalTabSession tab,
  ) async {
    final sftp = await _sftpClientFor(tab);
    final handshake = await sftp.handshake;
    if (!_isTerminalTabOpen(tab)) {
      throw StateError(currentL10n.sshSessionClosed);
    }
    if (!supportsSftpExclusiveCreate(handshake.version)) {
      throw StateError(currentL10n.theSftpServerVersionIsBelow);
    }
    final supportsAtomicReplace =
        handshake.extensions['posix-rename@openssh.com'] == '1';
    return SftpTextEditorService(
      filesystem: DartSftpTextFileSystem(
        sftp,
        supportsAtomicReplaceExtension: supportsAtomicReplace,
      ),
      sessionId: tab.id,
    );
  }

  Future<void> downloadSftpFile(
    String name, {
    String? sessionId,
    String? remotePath,
    int? maximumBytes,
  }) async {
    if (remotePath != null &&
        (remotePath.isEmpty ||
            remotePath.length > 4096 ||
            containsSftpControlCharacters(remotePath))) {
      throw FormatException(currentL10n.invalidRemoteFilePathFormat);
    }
    if (maximumBytes != null &&
        (maximumBytes < 1 || maximumBytes > 16 * 1024 * 1024)) {
      throw FormatException(currentL10n.invalidCompatibleDownloadSizeLimit);
    }
    if (!isSafeSftpBasename(name)) {
      throw FormatException(currentL10n.invalidRemoteFileNameFormat);
    }
    final tab = _sftpTab(sessionId);
    final remote = await (await _sftpClientFor(tab))
        .open(remotePath ?? sftpChildPath(tab.sftpPath, name));
    late Uint8List bytes;
    try {
      bytes = await remote.readBytes(
        length: maximumBytes == null ? null : maximumBytes + 1,
      );
    } finally {
      await remote.close();
    }
    if (maximumBytes != null && bytes.length > maximumBytes) {
      bytes.fillRange(0, bytes.length, 0);
      throw FormatException(
        currentL10n.compatibleSftpDownloadsOnlySupportFiles,
      );
    }
    if (!_isTerminalTabOpen(tab)) {
      bytes.fillRange(0, bytes.length, 0);
      throw StateError(currentL10n.sshSessionClosed);
    }
    await saveAttachmentFile(
      fileName: name,
      mediaType: 'application/octet-stream',
      bytes: bytes,
    );
  }

  PreparedSnippetExecution prepareSnippetExecution(
    SnippetRecord snippet, {
    String? terminalTabId,
  }) {
    final tab = terminalTabId == null
        ? activeTerminalTab
        : _terminalTabs[terminalTabId];
    final connection = tab?.connection;
    final host = tab?.host;
    if (tab == null ||
        tab.closed ||
        tab.state != 'connected' ||
        connection == null ||
        host == null) {
      throw StateError(currentL10n.connectToAnSshHostFirst);
    }
    validateSnippetDefinition(snippet);
    final credentialSnapshots = <String, CredentialRecord>{};
    final referencedParameterNames = snippet.arguments
        .map((argument) => argument.parameter)
        .whereType<String>()
        .toSet();
    for (final parameter in snippet.parameters) {
      if (parameter.type != SnippetParameterType.credentialSecret ||
          !referencedParameterNames.contains(parameter.name)) {
        continue;
      }
      final credential = credentials
          .where((item) => item.id == parameter.credentialId)
          .firstOrNull;
      if (credential == null ||
          credential.kind != AuthKind.password ||
          (credential.secret ?? '').isEmpty) {
        throw FormatException(
          currentL10n.credentialReferenceNameIsMissingOr(parameter.name),
        );
      }
      credentialSnapshots[credential.id] = credential;
    }
    if (snippet.executionMode == SnippetExecutionMode.script &&
        snippet.body.trim().isEmpty) {
      throw FormatException(currentL10n.snippetScriptIsEmpty);
    }
    return PreparedSnippetExecution(
      snippetId: snippet.id,
      terminalTabId: tab.id,
      connectionIdentity: connection,
      hostId: host.id,
      hostName: host.name,
      endpoint: host.endpoint,
      shell: snippet.shell,
      hostSnapshot: canonicalJson(host.toJson()),
      definitionSnapshot: canonicalJson(snippet.toJson()),
      credentialSnapshots: credentialSnapshots,
    );
  }

  SnippetInvocationPreview previewSnippetExecution(
    SnippetRecord snippet, {
    Map<String, String> values = const {},
  }) {
    final availableCredentialParameters = <String>{};
    for (final parameter in snippet.parameters) {
      if (parameter.type != SnippetParameterType.credentialSecret) continue;
      final credential = credentials
          .where((item) => item.id == parameter.credentialId)
          .firstOrNull;
      if (credential != null &&
          credential.kind == AuthKind.password &&
          (credential.secret ?? '').isNotEmpty) {
        availableCredentialParameters.add(parameter.name);
      }
    }
    return previewSnippetInvocation(
      snippet,
      values: values,
      credentialParametersAvailable: availableCredentialParameters,
    );
  }

  Future<List<SnippetBatchTargetOutcome>> executeSnippetBatch({
    required SnippetRecord snippet,
    required List<PreparedSnippetExecution> targets,
    required SnippetInvocationPreview confirmedPreview,
    Map<String, String> values = const {},
    required SshExecCancellation cancellation,
    void Function(int index, PreparedSnippetExecution target)? onTargetStarted,
  }) async {
    if (snippet.executionMode != SnippetExecutionMode.bashCommand) {
      throw StateError(currentL10n.batchExecutionIsOnlySupportedFor);
    }
    final reviewedTargets = List<PreparedSnippetExecution>.unmodifiable(
      targets,
    );
    final reviewedValues = Map<String, String>.unmodifiable(values);
    if (reviewedTargets.length < 2) {
      throw StateError(currentL10n.chooseAtLeastTwoConnectedHosts);
    }
    final tabIds = reviewedTargets
        .map((target) => target.terminalTabId)
        .toSet();
    final hostIds = reviewedTargets.map((target) => target.hostId).toSet();
    if (tabIds.length != reviewedTargets.length ||
        hostIds.length != reviewedTargets.length) {
      throw StateError(currentL10n.batchTargetsMustBeDistinctConnected);
    }
    try {
      for (final target in reviewedTargets) {
        if (cancellation.isCancelled) {
          throw const _SnippetBatchPreflightCancelled();
        }
        await _validateSnippetBatchTarget(
          snippet,
          target,
          confirmedPreview: confirmedPreview,
          values: reviewedValues,
          cancellation: cancellation,
        );
      }
    } on _SnippetBatchPreflightCancelled {
      for (final target in reviewedTargets) {
        target.discard();
      }
      return List<SnippetBatchTargetOutcome>.unmodifiable(
        reviewedTargets.map(
          (target) => _skippedSnippetBatchTarget(
            target,
            currentL10n.notStartedBecauseBatchCancellationWas,
          ),
        ),
      );
    } catch (_) {
      for (final target in reviewedTargets) {
        target.discard();
      }
      rethrow;
    }

    final outcomes = <SnippetBatchTargetOutcome>[];
    for (var index = 0; index < reviewedTargets.length; index++) {
      final target = reviewedTargets[index];
      if (cancellation.isCancelled) {
        for (final skipped in reviewedTargets.skip(index)) {
          skipped.discard();
          outcomes.add(
            _skippedSnippetBatchTarget(
              skipped,
              currentL10n.notStartedBecauseBatchCancellationWas2,
            ),
          );
        }
        break;
      }
      onTargetStarted?.call(index, target);
      var remoteDispatchStarted = false;
      try {
        await _validateSnippetBatchConnectionCredentials(target);
        final result = await executeSnippet(
          snippet,
          prepared: target,
          confirmedPreview: confirmedPreview,
          values: reviewedValues,
          cancellation: cancellation,
          onRemoteExecDispatch: () => remoteDispatchStarted = true,
        );
        if (result == null) {
          throw StateError(currentL10n.theHostDidNotReturnA);
        }
        outcomes.add(
          SnippetBatchTargetOutcome(
            hostId: target.hostId,
            hostName: target.hostName,
            endpoint: target.endpoint,
            result: result,
          ),
        );
        final completedSuccessfully =
            result.exitCode == 0 &&
            result.exitSignal == null &&
            !result.cancelled &&
            !result.timedOut &&
            !result.outputTruncated &&
            !result.bashUnavailable &&
            !result.execOpenPending;
        if (!completedSuccessfully) {
          for (final skipped in reviewedTargets.skip(index + 1)) {
            skipped.discard();
            outcomes.add(
              _skippedSnippetBatchTarget(
                skipped,
                currentL10n.notStartedBecauseThePreviousHost,
              ),
            );
          }
          break;
        }
      } catch (error) {
        target.discard();
        outcomes.add(
          SnippetBatchTargetOutcome(
            hostId: target.hostId,
            hostName: target.hostName,
            endpoint: target.endpoint,
            error: remoteDispatchStarted
                ? currentL10n.theSshExecRequestFailedAfter
                : friendlyError(error),
            completionUnknown: remoteDispatchStarted,
          ),
        );
        for (final skipped in reviewedTargets.skip(index + 1)) {
          skipped.discard();
          outcomes.add(
            _skippedSnippetBatchTarget(
              skipped,
              currentL10n.notStartedBecauseThePreviousHost2,
            ),
          );
        }
        break;
      }
    }
    return List.unmodifiable(outcomes);
  }

  SnippetBatchTargetOutcome _skippedSnippetBatchTarget(
    PreparedSnippetExecution prepared,
    String reason,
  ) => SnippetBatchTargetOutcome(
    hostId: prepared.hostId,
    hostName: prepared.hostName,
    endpoint: prepared.endpoint,
    error: reason,
    skipped: true,
  );

  Future<void> _validateSnippetBatchTarget(
    SnippetRecord snippet,
    PreparedSnippetExecution prepared, {
    required SnippetInvocationPreview confirmedPreview,
    required Map<String, String> values,
    required SshExecCancellation cancellation,
  }) async {
    void checkCancellation() {
      if (cancellation.isCancelled) {
        throw const _SnippetBatchPreflightCancelled();
      }
    }

    checkCancellation();
    final tab = _terminalTabs[prepared.terminalTabId];
    final connection = tab?.connection;
    final host = tab?.host;
    final currentSnippet = snippets
        .where((item) => item.id == prepared.snippetId)
        .firstOrNull;
    if (tab == null ||
        tab.closed ||
        tab.state != 'connected' ||
        connection == null ||
        !identical(connection, prepared.connectionIdentity) ||
        host == null ||
        host.id != prepared.hostId ||
        host.name != prepared.hostName ||
        host.endpoint != prepared.endpoint ||
        canonicalJson(host.toJson()) != prepared.hostSnapshot ||
        hosts.every((item) => item.id != prepared.hostId) ||
        canonicalJson(
              hosts.firstWhere((item) => item.id == prepared.hostId).toJson(),
            ) !=
            prepared.hostSnapshot ||
        snippet.id != prepared.snippetId ||
        currentSnippet == null ||
        canonicalJson(currentSnippet.toJson()) != prepared.definitionSnapshot ||
        canonicalJson(snippet.toJson()) != prepared.definitionSnapshot) {
      throw StateError(currentL10n.aSelectedHostConnectionOrSnippet);
    }
    if (connection.hasUnresolvedExecOpen) {
      throw StateError(
        '${prepared.hostName} has an unresolved SSH exec request. Reconnect before reviewing this batch.',
      );
    }

    await _validateSnippetBatchConnectionCredentials(prepared);
    checkCancellation();
    final requiredEndpoints = <String>{
      endpointKey(host: canonicalizeKnownHost(host.address), port: host.port),
      for (final hop in _resolveJumpHostConnection(
        host,
        temporaryJumpHostId: tab.temporaryJumpHostId,
      ))
        endpointKey(
          host: canonicalizeKnownHost(hop.host.address),
          port: hop.host.port,
        ),
    };
    final proofs = tab.verifiedHostKeys.values.toList(growable: false);
    if (requiredEndpoints.any(
      (endpoint) => proofs.every((proof) => proof.endpoint != endpoint),
    )) {
      throw StateError(
        currentL10n.sshHostKeyVerificationEvidenceIs(prepared.hostName),
      );
    }
    for (final proof in proofs) {
      final trust = await knownHostTrustStatus(
        host: proof.host,
        port: proof.port,
        algorithm: proof.algorithm,
        fingerprint: proof.fingerprint,
      );
      checkCancellation();
      if (trust != KnownHostTrustStatus.trusted) {
        throw StateError(
          currentL10n.sshHostKeyTrustChangedFor(prepared.hostName),
        );
      }
    }

    final referencedParameters = snippet.arguments
        .map((argument) => argument.parameter)
        .whereType<String>()
        .toSet();
    final availableCredentialParameters = <String>{};
    for (final parameter in snippet.parameters) {
      if (parameter.type != SnippetParameterType.credentialSecret ||
          !referencedParameters.contains(parameter.name)) {
        continue;
      }
      final credentialId = parameter.credentialId!;
      final reviewedCredential = prepared.credentialSnapshot(credentialId);
      final current = credentials
          .where((item) => item.id == credentialId)
          .firstOrNull;
      if (reviewedCredential == null ||
          current == null ||
          canonicalJson(current.toJson()) !=
              canonicalJson(reviewedCredential.toJson()) ||
          reviewedCredential.kind != AuthKind.password ||
          (reviewedCredential.secret ?? '').isEmpty) {
        throw StateError(currentL10n.aReferencedSnippetCredentialChangedAfter);
      }
      availableCredentialParameters.add(parameter.name);
    }
    final preview = previewSnippetInvocation(
      snippet,
      values: values,
      credentialParametersAvailable: availableCredentialParameters,
    );
    if (!preview.canExecute || !preview.matchesExactly(confirmedPreview)) {
      throw StateError(
        preview.blockedReason ??
            currentL10n.snippetArgumentsChangedAfterReviewReview,
      );
    }
  }

  Future<void> _validateSnippetBatchConnectionCredentials(
    PreparedSnippetExecution prepared,
  ) async {
    final tab = _terminalTabs[prepared.terminalTabId];
    final host = tab?.host;
    if (tab == null ||
        tab.closed ||
        tab.state != 'connected' ||
        tab.connection == null ||
        !identical(tab.connection, prepared.connectionIdentity) ||
        host == null ||
        host.id != prepared.hostId ||
        canonicalJson(host.toJson()) != prepared.hostSnapshot ||
        hosts.every((item) => item.id != prepared.hostId) ||
        canonicalJson(
              hosts.firstWhere((item) => item.id == prepared.hostId).toJson(),
            ) !=
            prepared.hostSnapshot) {
      throw StateError(
        currentL10n.theReviewedSshSessionForHostname(prepared.hostName),
      );
    }
    final currentCredential = resolveHostCredential(
      host: host,
      groupId: host.groupId,
      hostCredentialId: host.credentialId,
    ).credential;
    if (currentCredential == null) {
      throw StateError(
        currentL10n.sshCredentialForHostnameChangedBefore(prepared.hostName),
      );
    }
    final currentCredentialSnapshot = canonicalJson(currentCredential.toJson());
    final targetFingerprint = await _fingerprintConnectionCredential(
      currentCredential,
    );
    final jumpRoute = _resolveJumpHostConnection(
      host,
      temporaryJumpHostId: tab.temporaryJumpHostId,
    );
    final jumpRouteHostSnapshots = jumpRoute
        .map((hop) => canonicalJson(hop.host.toJson()))
        .toList(growable: false);
    final jumpRouteCredentialSnapshots = jumpRoute
        .map((hop) => canonicalJson(hop.credential.toJson()))
        .toList(growable: false);
    final jumpRouteFingerprints = <String, String>{};
    for (final hop in jumpRoute) {
      jumpRouteFingerprints[hop.host.id] =
          await _fingerprintConnectionCredential(hop.credential);
    }

    // Hashing is asynchronous. Re-resolve both effective credentials and the
    // route after every await so a credential replacement during hashing
    // cannot validate an obsolete immutable CredentialRecord instance.
    final latestTab = _terminalTabs[prepared.terminalTabId];
    final latestHost = latestTab?.host;
    if (latestTab == null ||
        latestTab.closed ||
        latestTab.state != 'connected' ||
        !identical(latestTab.connection, prepared.connectionIdentity) ||
        latestHost == null ||
        canonicalJson(latestHost.toJson()) != prepared.hostSnapshot ||
        hosts.every((item) => item.id != prepared.hostId) ||
        canonicalJson(
              hosts.firstWhere((item) => item.id == prepared.hostId).toJson(),
            ) !=
            prepared.hostSnapshot) {
      throw StateError(
        currentL10n.theReviewedSshSessionForHostname(prepared.hostName),
      );
    }
    final latestCredential = resolveHostCredential(
      host: latestHost,
      groupId: latestHost.groupId,
      hostCredentialId: latestHost.credentialId,
    ).credential;
    if (latestCredential == null ||
        canonicalJson(latestCredential.toJson()) != currentCredentialSnapshot ||
        latestTab.connectionCredentialFingerprints[latestHost.id] !=
            targetFingerprint) {
      throw StateError(
        currentL10n.sshCredentialForHostnameChangedBefore(prepared.hostName),
      );
    }
    final latestJumpResolution = _resolveJumpHostConnection(
      latestHost,
      temporaryJumpHostId: latestTab.temporaryJumpHostId,
    );
    if (latestJumpResolution.length != jumpRoute.length ||
        List<String>.generate(
              latestJumpResolution.length,
              (index) =>
                  canonicalJson(latestJumpResolution[index].host.toJson()),
            ).join('\u0000') !=
            jumpRouteHostSnapshots.join('\u0000')) {
      throw StateError(
        currentL10n.jumpHostRoutingForHostnameChanged(prepared.hostName),
      );
    }
    for (var index = 0; index < jumpRoute.length; index++) {
      final latestHop = latestJumpResolution[index];
      final latestFingerprint =
          latestTab.connectionCredentialFingerprints[latestHop.host.id];
      if (canonicalJson(latestHop.credential.toJson()) !=
              jumpRouteCredentialSnapshots[index] ||
          latestFingerprint != jumpRouteFingerprints[latestHop.host.id]) {
        throw StateError(
          currentL10n.jumpHostCredentialForHostnameChanged(prepared.hostName),
        );
      }
    }
  }

  Future<SshExecResult?> executeSnippet(
    SnippetRecord snippet, {
    required PreparedSnippetExecution prepared,
    required SnippetInvocationPreview confirmedPreview,
    Map<String, String> values = const {},
    SshExecCancellation? cancellation,
    void Function()? onRemoteExecDispatch,
  }) async {
    final tab = _terminalTabs[prepared.terminalTabId];
    final connection = tab?.connection;
    final host = tab?.host;
    if (tab == null ||
        tab.closed ||
        tab.state != 'connected' ||
        connection == null ||
        !identical(connection, prepared.connectionIdentity) ||
        host == null ||
        host.id != prepared.hostId ||
        host.name != prepared.hostName ||
        host.endpoint != prepared.endpoint ||
        canonicalJson(host.toJson()) != prepared.hostSnapshot ||
        hosts.every((item) => item.id != prepared.hostId) ||
        canonicalJson(
              hosts.firstWhere((item) => item.id == prepared.hostId).toJson(),
            ) !=
            prepared.hostSnapshot ||
        snippet.id != prepared.snippetId) {
      throw StateError(currentL10n.sshConnectionOrHostChangedAfter);
    }
    final currentSnippet = snippets
        .where((item) => item.id == prepared.snippetId)
        .firstOrNull;
    if (currentSnippet == null ||
        canonicalJson(currentSnippet.toJson()) != prepared.definitionSnapshot ||
        canonicalJson(snippet.toJson()) != prepared.definitionSnapshot) {
      throw StateError(currentL10n.snippetDefinitionChangedAfterPreviewReview);
    }
    final credentialSecrets = <String, String>{};
    Uint8List? credentialInput;
    late final String command;
    late final String bashUnavailableMarker;
    late final SnippetInvocationPreview preview;
    try {
      final referencedParameterNames = snippet.arguments
          .map((argument) => argument.parameter)
          .whereType<String>()
          .toSet();
      for (final parameter in snippet.parameters) {
        if (parameter.type != SnippetParameterType.credentialSecret ||
            !referencedParameterNames.contains(parameter.name)) {
          continue;
        }
        final credentialId = parameter.credentialId!;
        final reviewedCredential = prepared.credentialSnapshot(credentialId);
        final currentCredential = credentials
            .where((item) => item.id == credentialId)
            .firstOrNull;
        if (reviewedCredential == null ||
            currentCredential == null ||
            canonicalJson(currentCredential.toJson()) !=
                canonicalJson(reviewedCredential.toJson()) ||
            reviewedCredential.kind != AuthKind.password ||
            (reviewedCredential.secret ?? '').isEmpty) {
          throw StateError(
            currentL10n.referencedCredentialChangedAfterPreviewReview,
          );
        }
        credentialSecrets[parameter.name] = reviewedCredential.secret!;
      }
      preview = previewSnippetInvocation(
        snippet,
        values: values,
        credentialParametersAvailable: credentialSecrets.keys.toSet(),
      );
      if (!preview.matchesExactly(confirmedPreview)) {
        throw StateError(currentL10n.snippetArgumentsChangedAfterPreviewReview);
      }
      if (snippet.executionMode == SnippetExecutionMode.bashCommand &&
          connection.hasUnresolvedExecOpen) {
        throw StateError(currentL10n.aPreviousSshExecRequestIs);
      }
      if (!preview.canExecute) {
        throw StateError(
          preview.blockedReason ??
              currentL10n.commandExecutionIsUnavailableNoCommand,
        );
      }
      bashUnavailableMarker =
          '__ATERMIUS_BASH_UNAVAILABLE_${_uuid.v4().replaceAll('-', '')}__';
      command = snippet.executionMode == SnippetExecutionMode.bashCommand
          ? buildBashExecRequest(
              snippet,
              values: values,
              credentialSecrets: credentialSecrets,
              bashUnavailableMarker: bashUnavailableMarker,
            )
          : buildSnippetCommand(snippet, values: values);
      final input = buildSnippetCredentialInput(
        snippet,
        credentialSecrets: credentialSecrets,
      );
      if (input.isNotEmpty) credentialInput = input;
      if (snippet.executionMode == SnippetExecutionMode.bashCommand &&
          _snippetExecutionInProgress) {
        throw StateError(currentL10n.aCommandSnippetIsAlreadyRunning);
      }
      if (snippet.executionMode == SnippetExecutionMode.bashCommand &&
          cancellation == null) {
        throw StateError(currentL10n.bashExecutionRequiresACancellationHandle);
      }
      if (!prepared.consume()) {
        throw StateError(currentL10n.thisCommandPreviewHasAlreadyBeen);
      }
    } catch (_) {
      credentialInput?.fillRange(0, credentialInput.length, 0);
      credentialSecrets.clear();
      rethrow;
    }
    if (snippet.executionMode == SnippetExecutionMode.bashCommand) {
      final execCancellation = cancellation!;
      _snippetExecutionInProgress = true;
      try {
        notifyListeners();
        onRemoteExecDispatch?.call();
        late final SshExecResult result;
        try {
          result = await connection.executeRemoteCommand(
            command,
            cancellation: execCancellation,
            stdinData: credentialInput,
            bashUnavailableMarker: bashUnavailableMarker,
          );
        } catch (_) {
          throw const SnippetExecCompletionUnknownException();
        }
        return _redactSnippetCredentialOutput(result, credentialSecrets.values);
      } finally {
        credentialSecrets.clear();
        credentialInput?.fillRange(0, credentialInput.length, 0);
        _snippetExecutionInProgress = false;
        notifyListeners();
      }
    }
    credentialSecrets.clear();
    connection.input('$command\n');
    page = WorkspacePage.terminal;
    notifyListeners();
    return null;
  }

  SshExecResult _redactSnippetCredentialOutput(
    SshExecResult result,
    Iterable<String> secrets,
  ) {
    var stdout = result.stdout;
    var stderr = result.stderr;
    for (final secret in secrets) {
      if (secret.isEmpty) continue;
      final mask = List<String>.filled(secret.length, '*').join();
      stdout = stdout.replaceAll(secret, mask);
      stderr = stderr.replaceAll(secret, mask);
    }
    if (stdout == result.stdout && stderr == result.stderr) return result;
    return SshExecResult(
      stdout: stdout,
      stderr: stderr,
      exitCode: result.exitCode,
      exitSignal: result.exitSignal,
      cancelled: result.cancelled,
      timedOut: result.timedOut,
      outputTruncated: result.outputTruncated,
      bashUnavailable: result.bashUnavailable,
      execOpenPending: result.execOpenPending,
    );
  }

  Future<void> logout() async {
    _endOfflineRestore();
    if (vaultMembershipBusy) {
      throw StateError(currentL10n.theVaultMemberKeyRotationIs2);
    }
    if (accountPasswordChangeBusy) {
      throw StateError(currentL10n.theMasterPasswordChangeIsBeing2);
    }
    ++_authContextGeneration;
    final client = api;
    final endingSession = session;
    final endingBase = client?.baseUrl;
    final endingUsername = _authenticatedUsername;
    bool logoutScopeIsCurrent() =>
        identical(api, client) &&
        identical(session, endingSession) &&
        api?.baseUrl == endingBase &&
        _authenticatedUsername == endingUsername;
    var serverLogoutConfirmed = false;
    try {
      final recovery = _snapshotRecoveryFuture;
      if (recovery != null) await recovery;
      if (!logoutScopeIsCurrent()) return;
      // Logs of the ending session never carry into a later login (even of
      // the same account on this device).
      _sessionLogScope.retire();
      _automaticSync.stop();
      _syncHints.stop();
      _stopDeviceActivity();
      unawaited(remoteAccess.stop());
      if (client != null && endingSession != null && mobilePushSupported) {
        await _mobilePush.stopForSession(client: client, auth: endingSession);
      }
      if (!logoutScopeIsCurrent()) return;
      if (_hostActivityStarted) {
        await _terminalJoinHost?.shutdown().timeout(
          const Duration(seconds: 2),
          onTimeout: () {},
        );
        await hostActivity.shutdown().timeout(
          const Duration(seconds: 2),
          onTimeout: () {},
        );
        if (!logoutScopeIsCurrent()) return;
      }
      if (client != null) {
        await client.logout();
        serverLogoutConfirmed = true;
      }
    } finally {
      if (logoutScopeIsCurrent() && endingBase != null) {
        try {
          await _sessionRefreshLock.run(() async {
            if (!logoutScopeIsCurrent()) return;
            await secureStore.clearSessionResumeHint(
              endingBase,
              accountId: endingSession?.accountId,
              deviceId: endingSession?.deviceId,
            );
          });
        } catch (_) {
          /* Snapshot revocation below remains authoritative. */
        }
      }
      await _clearLocalAuthenticatedState(
        signalOnStorageError: serverLogoutConfirmed,
        expectedSession: endingSession,
        expectedApi: client,
        expectedBase: endingBase,
        expectedUsername: endingUsername,
        expectedNoSession: endingSession == null,
        removeMobilePushEndpoint: false,
      );
    }
  }

  Future<bool> _clearLocalAuthenticatedState({
    bool signalRemoved = true,
    bool signalOnStorageError = false,
    AuthSession? expectedSession,
    ApiClient? expectedApi,
    String? expectedBase,
    String? expectedUsername,
    bool expectedNoSession = false,
    bool removeMobilePushEndpoint = true,
    bool preserveStoredSession = false,
  }) async {
    bool expectedStateIsCurrent() {
      if (expectedNoSession) {
        return session == null &&
            identical(api, expectedApi) &&
            api?.baseUrl == expectedBase &&
            _authenticatedUsername == expectedUsername;
      }
      if (expectedSession == null) return true;
      return identical(session, expectedSession) &&
          identical(api, expectedApi) &&
          api?.baseUrl == expectedBase &&
          _authenticatedUsername == expectedUsername &&
          session?.accountId == expectedSession.accountId &&
          session?.deviceId == expectedSession.deviceId &&
          session?.refreshToken == expectedSession.refreshToken;
    }

    if (!expectedStateIsCurrent()) return false;
    final lockedReceiveStopGeneration = _lockedReceive.stop();
    void resumeLockedReceiveIfClearWasSuperseded() {
      _lockedReceive.resumeIfCurrent(lockedReceiveStopGeneration);
    }

    _verifiedSignerDirectoryCache.invalidate();
    _offlineDirectory.invalidate();
    ++_authContextGeneration;
    ++_vaultLoadGeneration;
    final endingSession = session;
    final endingBaseUrl = api?.baseUrl;
    final endingUsername = _authenticatedUsername;
    final endingApi = api;
    if (endingSession != null && endingApi != null && mobilePushSupported) {
      await _mobilePush.stopForSession(
        client: endingApi,
        auth: endingSession,
        removeServerEndpoint: removeMobilePushEndpoint,
        clearPreference: removeMobilePushEndpoint,
      );
      if (!expectedStateIsCurrent()) {
        resumeLockedReceiveIfClearWasSuperseded();
        _vaultLoadsBlocked = false;
        return false;
      }
    } else {
      await _mobilePush.invalidate();
    }
    if (!expectedStateIsCurrent()) {
      resumeLockedReceiveIfClearWasSuperseded();
      return false;
    }
    _vaultLoadsBlocked = true;
    ++_authContextGeneration;
    ++_vaultLoadGeneration;
    await _waitForVaultLoadCompletions();
    if (!expectedStateIsCurrent()) {
      resumeLockedReceiveIfClearWasSuperseded();
      _vaultLoadsBlocked = false;
      return false;
    }
    _automaticSync.stop();
    _syncHints.stop();
    await _lockedReceive.drain();
    if (!expectedStateIsCurrent()) {
      resumeLockedReceiveIfClearWasSuperseded();
      _vaultLoadsBlocked = false;
      return false;
    }
    _stopVaultPresenceHeartbeats(clearState: true);
    _stopDeviceActivity();
    unawaited(remoteAccess.stop());
    _passwordChange.clear();
    accountPasswordChangeBusy = false;
    api?.accessToken = null;
    try {
      await disconnectAllTerminalTabs();
    } catch (_) {
      // Network/terminal shutdown cannot prevent sensitive memory cleanup.
    }
    _sessionLogScope.retire();
    // A refresh failure can be delayed behind terminal shutdown. If a new
    // login or shared-tab adoption replaced the captured session meanwhile,
    // this old cleanup must not erase it.
    if (!expectedStateIsCurrent()) {
      resumeLockedReceiveIfClearWasSuperseded();
      _vaultLoadsBlocked = false;
      return false;
    }
    await _waitForVaultLoadCompletions();
    if (!expectedStateIsCurrent()) {
      resumeLockedReceiveIfClearWasSuperseded();
      _vaultLoadsBlocked = false;
      return false;
    }
    await _waitForArchiveOperations();
    final retiringRepository = _repository;
    _repository = null;
    _clearHomeVaults();
    ++_vaultSelectionRequestGeneration;
    ++_vaultSelectionGeneration;
    ++_repositoryBuildGeneration;
    syncing = false;
    _passes.detach();
    await _retireRepositoryAndTrack(retiringRepository);
    await _waitForRetiredRepositoryDrains();
    syncing = false;
    final recoveryRefresh = _recoverySyncFuture;
    if (recoveryRefresh != null) {
      try {
        await recoveryRefresh;
      } catch (_) {
        // Sensitive-state cleanup must finish even when best-effort recovery
        // metadata upload failed.
      }
    }
    if (!expectedStateIsCurrent()) {
      resumeLockedReceiveIfClearWasSuperseded();
      _vaultLoadsBlocked = false;
      return false;
    }
    final retiringVaultKeys = <Uint8List>{
      ..._vaultKeys.values,
      for (final versions in _vaultEpochKeys.values) ...versions.values,
      for (final buffers in _pendingVaultKeyBufferWipes.values) ...buffers,
    };
    for (final key in retiringVaultKeys) {
      key.fillRange(0, key.length, 0);
    }
    _verifiedVaults = {};
    _vaultKeys.clear();
    _soloOwnedVaultIds.clear();
    _vaultSuccessions.clear();
    _vaultAuthority.clear();
    _vaultEpochKeys.clear();
    _pendingVaultKeyBufferWipes.clear();
    _accountKey?.fillRange(0, _accountKey!.length, 0);
    _accountKey = null;
    _clearRecoveryIdentity();
    identity?.dispose();
    identity = null;
    session = null;
    workspaceLocked = false;
    lockedInboxReceivedCount = 0;
    _lockedReceive.receiver = null;
    _vaultLoadsBlocked = false;
    account = null;
    accountMfaEnabled = null;
    accountMfaRecoveryCodesRemaining = null;
    accountMfaBusy = false;
    resetInstanceAdministration();
    activeVault = null;
    _vaultDescriptors = [];
    _repository = null;
    _shellHistorySyncEnabled = false;
    _shellHistorySyncEnableInProgress = false;
    _defaultWorkspaceAppliedForVault = false;
    _resetDefaultSectionConflictRepair();
    _knownNames.clear();
    _vaultOrganizations = const {};
    _revisionIds.clear();
    hosts.clear();
    _jumpHostRouteIssues.clear();
    _hostGroupReferenceIssues.clear();
    _unavailableGroupRecordIds.clear();
    credentials.clear();
    groups.clear();
    snippets.clear();
    shellHistoryRecords.clear();
    savedWorkspaces.clear();
    _openWorkspaceRecords.clear();
    vaultRecordsLoadedFor = null;
    activeSavedWorkspaceId = null;
    _workspacePaneTerminalTabIds.clear();
    knownHosts.clear();
    pendingKnownHostRecordIds.clear();
    preferences.clear();
    wallpaperRecords.clear();
    preferenceError = null;
    _resetDefaultSectionConflictRepair();
    // These collections may come from immutable API/Drift snapshots. Replace
    // the references so logout/deletion cleanup works for fixed-size lists.
    devices = [];
    _recordHistoryDeviceNames.clear();
    _clearVaultDeviceRows();
    vaultMembers = [];
    openConflicts = [];
    feedConflictItems = [];
    _allFeedConflictItems = [];
    _resetAuditState();
    auditScope = AuditScope.account;
    sftpEntries = [];
    selectedHost = null;
    stage = ClientStage.login;
    _authenticatedUsername = null;
    _sessionRefresh.recordExpiry(null);
    page = WorkspacePage.hosts;
    _defaultWorkspaceAppliedForVault = false;
    syncStatus = 'idle';
    pendingCount = 0;
    receivedCount = 0;
    conflictCount = 0;
    unavailableRecordCount = 0;
    lastSuccessfulSyncAt = null;
    syncCheckpointServerGeneration = null;
    var shouldSignalRemoved = signalOnStorageError;
    if (!preserveStoredSession &&
        endingSession != null &&
        endingBaseUrl != null &&
        endingUsername != null) {
      try {
        shouldSignalRemoved = await _sessionRefreshLock.run(
          () => secureStore.deleteSessionCredentialsIfCurrent(
            endingBaseUrl,
            endingUsername,
            deviceId: endingSession.deviceId,
            expectedRefreshToken: endingSession.refreshToken,
          ),
        );
      } catch (_) {
        // Only a confirmed server logout may propagate when storage cannot
        // establish whether a newer login replaced this snapshot.
        shouldSignalRemoved = signalOnStorageError;
      }
    }
    if (signalRemoved &&
        shouldSignalRemoved &&
        endingSession != null &&
        endingBaseUrl != null) {
      _signalSessionUpdate(
        endingBaseUrl,
        _sessionCredentialsFor(endingSession),
        SessionUpdateKind.removed,
      );
    }
    notifyListeners();
    return true;
  }

  Future<void> _forceClearLocalAuthenticatedState() async {
    _lockedReceive.stop();
    _vaultLoadsBlocked = true;
    _verifiedSignerDirectoryCache.invalidate();
    _offlineDirectory.invalidate();
    ++_authContextGeneration;
    ++_vaultLoadGeneration;
    _clearHomeVaults();
    ++_vaultSelectionRequestGeneration;
    ++_vaultSelectionGeneration;
    ++_repositoryBuildGeneration;
    syncing = false;
    _passes.detach();
    unawaited(_mobilePush.invalidate());
    final terminalShutdown = disconnectAllTerminalTabs();
    _sessionLogScope.retire();
    _automaticSync.stop();
    _syncHints.stop();
    await _lockedReceive.drain();
    _stopVaultPresenceHeartbeats(clearState: true);
    _stopDeviceActivity();
    unawaited(remoteAccess.stop());
    _passwordChange.clear();
    cancelPreparedAccountRecovery(force: true);
    accountPasswordChangeBusy = false;
    api?.accessToken = null;
    final retiringRepository = _repository;
    _repository = null;
    _retireRepositoryAndTrack(retiringRepository);
    final retiringVaultKeys = <Uint8List>{
      ..._vaultKeys.values,
      for (final versions in _vaultEpochKeys.values) ...versions.values,
      for (final buffers in _pendingVaultKeyBufferWipes.values) ...buffers,
    };
    _verifiedVaults = {};
    _vaultKeys.clear();
    _soloOwnedVaultIds.clear();
    _vaultSuccessions.clear();
    _vaultAuthority.clear();
    _vaultEpochKeys.clear();
    _pendingVaultKeyBufferWipes.clear();
    final endingAccountKey = _accountKey;
    _accountKey = null;
    final endingRecoveryIdentity = _recoverySettings.detachIdentity();
    accountRecoveryRequiredContexts = const [];
    accountRecoveryPresentContexts = const [];
    accountRecoveryStatus = 'disabled';
    accountMfaEnabled = null;
    accountMfaRecoveryCodesRemaining = null;
    accountMfaBusy = false;
    final endingIdentity = identity;
    identity = null;
    workspaceLocked = false;
    lockedInboxReceivedCount = 0;
    _lockedReceive.receiver = null;
    final pendingArchive = _archiveOperationDrained?.future;
    final pendingRecoveryRefresh = _recoverySyncFuture;
    final cleanupBarriers = <Future<void>>[
      ..._retiredRepositoryDrains.values,
      ..._vaultLoadCompletions.map(
        (future) => future.then<void>((_) {}, onError: (_, _) {}),
      ),
      if (pendingArchive != null) pendingArchive,
      if (pendingRecoveryRefresh != null)
        pendingRecoveryRefresh.then<void>((_) {}, onError: (_, _) {}),
      terminalShutdown.then<void>((_) {}, onError: (_, _) {}),
    ];
    void wipeRetiredSecrets() {
      for (final key in retiringVaultKeys) {
        try {
          key.fillRange(0, key.length, 0);
        } catch (_) {}
      }
      try {
        endingAccountKey?.fillRange(0, endingAccountKey.length, 0);
      } catch (_) {}
      try {
        endingRecoveryIdentity?.dispose();
      } catch (_) {}
      try {
        endingIdentity?.dispose();
      } catch (_) {}
    }

    if (cleanupBarriers.isEmpty) {
      wipeRetiredSecrets();
    } else {
      unawaited(
        Future.wait<void>(cleanupBarriers).then<void>(
          (_) => wipeRetiredSecrets(),
          // An unresolved drain cannot certify that a repository stopped
          // reading these buffers. Preserve the secrets rather than wiping
          // memory that a live operation may still access.
          onError: (_, _) {},
        ),
      );
    }
    session = null;
    account = null;
    resetInstanceAdministration();
    activeVault = null;
    _vaultDescriptors = [];
    _repository = null;
    _shellHistorySyncEnabled = false;
    _shellHistorySyncEnableInProgress = false;
    _defaultWorkspaceAppliedForVault = false;
    stage = ClientStage.login;
    _authenticatedUsername = null;
    _sessionRefresh.recordExpiry(null);
    page = WorkspacePage.hosts;
    _knownNames.clear();
    _vaultOrganizations = const {};
    _revisionIds.clear();
    hosts.clear();
    _jumpHostRouteIssues.clear();
    _hostGroupReferenceIssues.clear();
    _unavailableGroupRecordIds.clear();
    credentials.clear();
    groups.clear();
    snippets.clear();
    shellHistoryRecords.clear();
    savedWorkspaces.clear();
    _openWorkspaceRecords.clear();
    vaultRecordsLoadedFor = null;
    activeSavedWorkspaceId = null;
    _workspacePaneTerminalTabIds.clear();
    knownHosts.clear();
    pendingKnownHostRecordIds.clear();
    preferences.clear();
    wallpaperRecords.clear();
    preferenceError = null;
    _resetDefaultSectionConflictRepair();
    devices = [];
    _recordHistoryDeviceNames.clear();
    _clearVaultDeviceRows();
    vaultMembers = [];
    openConflicts = [];
    feedConflictItems = [];
    _allFeedConflictItems = [];
    _resetAuditState();
    auditScope = AuditScope.account;
    sftpEntries = [];
    selectedHost = null;
    connectedHost = null;
    syncStatus = 'idle';
    pendingCount = 0;
    receivedCount = 0;
    conflictCount = 0;
    unavailableRecordCount = 0;
    lastSuccessfulSyncAt = null;
    syncCheckpointServerGeneration = null;
  }

  /// Whether [value] may be shown for the signed-in account. The admin panel
  /// is never exposed to accounts that are not instance administrators; the
  /// server enforces the same rule on every admin endpoint.
  bool canShowWorkspacePage(WorkspacePage value) =>
      value != WorkspacePage.admin || instanceAccess.opensConsole;

  void showWorkspacePage(WorkspacePage value) {
    if (!canShowWorkspacePage(value)) return;
    if (value == WorkspacePage.terminal &&
        activeTerminalTab?.detached == true) {
      _activeTerminalTabId = visibleTerminalTabs.lastOrNull?.id;
    }
    if (stage == ClientStage.workspace) _defaultWorkspaceAppliedForVault = true;
    page = value;
    if (value == WorkspacePage.devices) {
      unawaited(refreshDevices(background: true));
      if (activeVault != null) {
        unawaited(refreshVaultDeviceRows(background: true));
      }
    }
    if (value == WorkspacePage.audit) unawaited(loadAudit(reset: true));
    notifyListeners();
  }

  /// Puts Home back in place of a session area that has nothing left to
  /// show. This is not a navigation of the user, so unlike
  /// [showWorkspacePage] it leaves a Vault's default page to apply later.
  void leaveEmptySessionArea() {
    if (page != WorkspacePage.terminal) return;
    page = WorkspacePage.hosts;
    _notifyListenersIfAlive();
  }

  void selectHost(HostRecord? host) {
    selectedHost = host;
    notifyListeners();
  }

  void setStage(ClientStage value) {
    stage = value;
    notifyListeners();
  }

  Future<String> publicKeyFingerprint(String encodedKey) async {
    final digest = await cryptography.Sha256().hash(
      decodeBase64Url(encodedKey),
    );
    return 'SHA256:${base64Encode(digest.bytes).replaceAll('=', '')}';
  }

  /// Locks the decrypted workspace while keeping the authenticated account
  /// session available for pull-only encrypted change receipt. Use [logout]
  /// for explicit sign-out or server-side session revocation.
  Future<void> lock() => _lockWorkspace();

  Future<void> _lockWorkspace({
    bool forgetRememberedKey = true,
    bool duringRotation = false,
  }) async {
    if (workspaceLocked || session == null) return;
    if (!duringRotation &&
        (vaultMembershipBusy || _vaultMembershipChangeActive)) {
      throw StateError(currentL10n.theVaultMemberKeyRotationIs);
    }
    if (accountPasswordChangeBusy) {
      throw StateError(currentL10n.theMasterPasswordChangeIsBeing);
    }
    if (archiveBusy) {
      throw StateError(currentL10n.lockTheWorkspaceAfterTheArchive);
    }

    final recovery = _snapshotRecoveryFuture;
    if (recovery != null) await recovery;
    if (session == null || workspaceLocked) return;

    _offlineDirectory.invalidate();
    final lockingSession = session!;
    final lockingAuthGeneration = _authContextGeneration;
    _clearHomeVaults();
    workspaceLocked = true;
    resetInstanceAdministration();
    // Takes back the reported connections while the session still can.
    _syncHostActivity();
    _terminalJoinHost?.sync();
    // Remote Access goes offline before the keys are retired (I31, §7.3b).
    await remoteAccess.suspend(RemoteErrorCode.deviceLocked);
    final lockingClient = api;
    var rememberedKeyRevocationFailed = false;
    bool lockScopeIsCurrent() =>
        identical(api, lockingClient) &&
        _authContextGeneration == lockingAuthGeneration &&
        session?.accountId == lockingSession.accountId &&
        session?.deviceId == lockingSession.deviceId;
    if (forgetRememberedKey && lockingClient != null) {
      try {
        await _sessionRefreshLock.run(() async {
          final username = _authenticatedUsername;
          if (username != null) {
            try {
              final latest = await secureStore.readSessionCredentials(
                lockingClient.baseUrl,
                username,
                lockingSession.deviceId,
              );
              if (latest != null &&
                  latest.refreshToken != lockingSession.refreshToken) {
                return;
              }
            } catch (_) {
              // Still write the independent revocation veto if keychain reads
              // fail; clearRememberedAccountKey handles this failure path.
            }
          }
          if (!lockScopeIsCurrent()) return;
          await secureStore.clearRememberedAccountKey(
            lockingClient.baseUrl,
            accountId: lockingSession.accountId,
            deviceId: lockingSession.deviceId,
          );
        });
      } catch (_) {
        rememberedKeyRevocationFailed = true;
        // Complete RAM retirement before reporting a durable revocation failure.
      }
    }
    if (!lockScopeIsCurrent()) return;
    final lockGeneration = _lockedReceive.stop();
    workspaceLocked = true;
    syncStatus = 'locked_receiving';
    errorMessage = null;
    _automaticSync.stop();
    _syncHints.stop();
    _stopVaultPresenceHeartbeats();
    ++_repositoryBuildGeneration;
    ++_vaultLoadGeneration;
    _vaultLoadsBlocked = true;
    ++_knownHostDecisionGeneration;
    await _mobilePush.invalidate();

    final retiringRepository = _repository;
    _repository = null;
    _passes.detach();
    try {
      await disconnectAllTerminalTabs();
    } catch (_) {
      // Terminal shutdown cannot prevent the key cleanup below.
    }
    // Session logs follow the unlocked workspace scope.
    _sessionLogScope.retire();
    await _waitForVaultLoadCompletions();
    await _waitForArchiveOperations();
    await _retireRepositoryAndTrack(retiringRepository);
    await _waitForRetiredRepositoryDrains();
    syncing = false;
    final recoveryRefresh = _recoverySyncFuture;
    if (recoveryRefresh != null) {
      try {
        await recoveryRefresh;
      } catch (_) {
        // Recovery metadata upload is best effort; keys are still retired.
      }
    }

    final retiringKeys = <Uint8List>{
      ..._vaultKeys.values,
      for (final versions in _vaultEpochKeys.values) ...versions.values,
      for (final buffers in _pendingVaultKeyBufferWipes.values) ...buffers,
    };
    for (final key in retiringKeys) {
      key.fillRange(0, key.length, 0);
    }
    _verifiedVaults = {};
    _vaultKeys.clear();
    _soloOwnedVaultIds.clear();
    _vaultSuccessions.clear();
    _vaultAuthority.clear();
    _vaultEpochKeys.clear();
    _pendingVaultKeyBufferWipes.clear();
    final accountKey = _accountKey;
    _accountKey = null;
    accountKey?.fillRange(0, accountKey.length, 0);
    _clearRecoveryIdentity();
    identity?.dispose();
    identity = null;
    _knownNames.clear();
    _vaultOrganizations = const {};
    _clearVaultWorkspaceProjection();
    sftpEntries = [];
    selectedHost = null;
    connectedHost = null;
    if (session?.accountId != lockingSession.accountId ||
        session?.deviceId != lockingSession.deviceId ||
        _lockedReceive.generation != lockGeneration) {
      notifyListeners();
      return;
    }
    _lockedReceive.resumeIfCurrent(lockGeneration);
    lockedInboxReceivedCount = 0;
    _lockedReceive.receiver = _createLockedSyncReceiver();
    syncStatus = activeVault == null ? 'locked_no_vault' : 'locked_ready';
    _startSyncHints();
    if (activeVault != null) _automaticSync.start();
    if (rememberedKeyRevocationFailed) {
      errorMessage = currentL10n.theWorkspaceIsLockedButThis;
    }
    notifyListeners();
  }

  LockedSyncReceiver? _createLockedSyncReceiver() {
    final client = api;
    final info = instance;
    final vault = activeVault;
    if (client == null ||
        info == null ||
        vault == null ||
        workspaceLocked == false) {
      return null;
    }
    return LockedSyncReceiver(
      api: client,
      database: database,
      crypto: crypto,
      instanceId: info.instanceId,
      serverSpaceId: info.serverSpaceId,
      vaultId: vault.id,
      serverGeneration: info.generation,
      trustedInstanceSigningPublicKey: info.signingPublicKey,
    );
  }

  /// Restores local keys for the existing authenticated session after the user
  /// re-enters the account password. Unlock does not create a new login; it may
  /// safely rotate the existing refresh token when the session needs refresh.
  Future<void> unlockLockedWorkspace({required String password}) async {
    if (!workspaceLocked || session == null) {
      throw StateError(currentL10n.theWorkspaceIsntLockedRightNow);
    }
    if (password.isEmpty) {
      throw FormatException(currentL10n.enterTheAccountPassword);
    }
    final client = _requireApi();
    final username = _authenticatedUsername;
    final auth = session!;
    if (username == null) {
      throw StateError(currentL10n.theCurrentSessionIsMissingThe);
    }
    if (_lockedReceive.unlocking) return;
    _lockedReceive.unlocking = true;
    _syncHints.stop();
    final inFlightHintRefresh = _sessionRefresh.inFlight(client, username, auth);
    _automaticSync.stop();
    _setBusy(true);
    DeviceIdentity? loadedIdentity;
    KdfParameters? params;
    Uint8List? accountKey;
    try {
      await _lockedReceive.drain();
      if (session?.accountId != auth.accountId ||
          session?.deviceId != auth.deviceId ||
          !workspaceLocked) {
        throw StateError(currentL10n.theAccountSessionChangedSignIn);
      }
      final hintRefreshSucceeded = inFlightHintRefresh == null
          ? false
          : await inFlightHintRefresh;
      if (!hintRefreshSucceeded &&
          !await _refreshSessionForSyncHint(duringUnlock: true)) {
        if (session != null) {
          throw StateError(
            noticeMessage == currentL10n.thisSessionsRefreshTokenStateCant
                ? noticeMessage!
                : currentL10n.couldntConnectToTheServer,
          );
        }
        throw ApiException(
          statusCode: 401,
          code: 'AUTH_REQUIRED',
          message: currentL10n.currentAccountSessionExpired,
          details: {},
        );
      }
      final prelogin = await preloginCurrentAccount(client);
      params = KdfParameters.fromJson(
        Map<String, dynamic>.from(prelogin['kdf'] as Map),
      );
      final profile = await client.accountProfile();
      if (profile.accountId != auth.accountId) {
        throw FormatException(currentL10n.theAccountResponseDoesntMatchThe);
      }
      accountKey = await crypto.unwrapAccountKey(
        password: password,
        params: params,
        envelope: profile.accountKeyEnvelope,
      );
      if (accountKey.length != 32) {
        throw FormatException(currentL10n.invalidAccountKeyLength);
      }
      loadedIdentity = await secureStore.loadDevice(client.baseUrl, crypto);
      if (loadedIdentity == null || loadedIdentity.deviceId != auth.deviceId) {
        throw FormatException(currentL10n.theCurrentDeviceKeyIsMissing);
      }
      account = profile;
      identity?.dispose();
      identity = loadedIdentity;
      loadedIdentity = null;
      _replaceAccountKey(accountKey);
      accountKey = null;
      accountRecoveryStatus = profile.recoveryStatus;
      _vaultLoadsBlocked = false;
      _lockedReceive.receiver = null;
      await _loadVaults(auth, preferredVaultId: activeVault?.id);
      workspaceLocked = false;
      unawaited(_refreshRecoveryContextsAndUpload());
      await _afterUnlock(password, params, auth, tryUnwrapAccountKey: false);
      lockedInboxReceivedCount = 0;
      errorMessage = null;
    } catch (error) {
      final stillAuthenticated =
          session?.accountId == auth.accountId &&
          session?.deviceId == auth.deviceId;
      workspaceLocked = stillAuthenticated;
      _vaultLoadsBlocked = stillAuthenticated;
      final retiringRepository = _repository;
      _repository = null;
      await _retireRepositoryAndTrack(retiringRepository);
      await _waitForRetiredRepositoryDrains();
      final keys = <Uint8List>{
        ..._vaultKeys.values,
        for (final versions in _vaultEpochKeys.values) ...versions.values,
        for (final buffers in _pendingVaultKeyBufferWipes.values) ...buffers,
      };
      for (final key in keys) {
        key.fillRange(0, key.length, 0);
      }
      _verifiedVaults = {};
      _vaultKeys.clear();
      _soloOwnedVaultIds.clear();
      _vaultSuccessions.clear();
      _vaultAuthority.clear();
      _vaultEpochKeys.clear();
      _accountKey?.fillRange(0, _accountKey!.length, 0);
      _accountKey = null;
      identity?.dispose();
      identity = null;
      _clearVaultWorkspaceProjection();
      if (stillAuthenticated) {
        _lockedReceive.receiver ??= _createLockedSyncReceiver();
        if (activeVault != null) _automaticSync.start();
      } else {
        _lockedReceive.receiver = null;
      }
      errorMessage = friendlyError(error);
      rethrow;
    } finally {
      loadedIdentity?.dispose();
      accountKey?.fillRange(0, accountKey.length, 0);
      params?.salt.fillRange(0, params.salt.length, 0);
      _lockedReceive.unlocking = false;
      _setBusy(false);
      if (authenticated) _startSyncHints();
    }
  }

  ApiClient _requireApi() =>
      api ?? (throw StateError(currentL10n.configureTheServerAddressFirst));
  SyncRepository _requireRepository() =>
      _repository ?? (throw StateError(currentL10n.unlockTheVaultFirst));
  /// Whether [message] is in the language on screen: translated text has
  /// letters outside ASCII wherever the language is not English.
  static bool _readable(String message) =>
      currentL10n.localeName == 'en' ||
      message.codeUnits.any((unit) => unit > 0x7f);

  /// The code stays, short, for whoever helps with it.
  static String _apiErrorText(ApiException error) {
    final code = error.code;
    if (error.statusCode == 503) return currentL10n.errorServerBusy(code);
    if (error.statusCode >= 500) return currentL10n.errorServerFailed(code);
    if (_readable(error.message)) {
      return currentL10n.messageCode(error.message, code);
    }
    return switch (error.statusCode) {
      403 => currentL10n.errorForbidden(code),
      404 => currentL10n.errorNotFound(code),
      409 => currentL10n.errorConflict(code),
      413 => currentL10n.errorTooLarge(code),
      _ => currentL10n.errorRejected(code),
    };
  }

  @override
  String friendlyError(Object error) {
    if (error is RemoteAccessException) {
      return remoteSourceErrorText(
        error,
        deviceName: _sourceDeviceName(error.deviceId),
      );
    }
    if (error is PasswordVaultKeyUnavailableException) {
      return currentL10n.passwordVaultKeyNotSyncedYet;
    }
    if (error is DatabaseRecoveryRequiredException) {
      return error.toString();
    }
    if (error is SnapshotBootstrapLimitException) {
      return currentL10n.errorSnapshotTooLarge;
    }
    if (error is SnapshotRedactionResurrectionException) {
      return currentL10n.theServerSnapshotContainsRecordsThis;
    }
    final sshMessage = sshConnectionFriendlyError(error);
    if (sshMessage != null) return sshMessage;
    if (error is ApiException) {
      switch (error.code) {
        case 'CLOUD_SSH_FAILED':
          return currentL10n.cloudSshConnectionFailed;
        case 'AUTH_REQUIRED':
          return currentL10n.theSignInStateExpiredSign;
        case 'DEVICE_REVOKED':
          return currentL10n.thisDeviceWasRevokedSignIn;
        case 'VAULT_CLIENT_CAPABILITY_REQUIRED':
        case 'DEVICE_CAPABILITY_REQUIRED':
          return currentL10n.someActiveDevicesInTheVault;
        case 'REAUTH_REQUIRED':
          return currentL10n.masterPasswordVerificationFailedTheDeletion;
        case 'VAULT_DELETION_WINDOW_EXPIRED':
          return currentL10n.theVaultDeletionGracePeriodHas;
        case 'VAULT_DELETION_PENDING':
          return currentL10n.thisVaultIsInItsDeletion;
        case 'ACCOUNT_OWNS_SHARED_VAULT':
          return currentL10n.theAccountIsStillTheOwner;
        case 'ACCOUNT_LAST_ORG_OWNER':
          return currentL10n.teamKeyLastOrgOwner;
        case 'ACCOUNT_DELETION_PENDING':
          return currentL10n.theAccountAlreadyHasAPending;
        case 'ACCOUNT_DELETION_WINDOW_EXPIRED':
          return currentL10n.theAccountDeletionGracePeriodHas;
        case 'ACCOUNT_DELETION_TRANSITION_CONFLICT':
          return currentL10n.theAccountStateJustChangedSign;
        // A server without account emails takes nothing else as a username.
        case 'INVALID_USERNAME':
          return accountEmailAvailable
              ? currentL10n.accountNameInvalid
              : currentL10n.accountEmailInvalid;
        case 'INVALID_EMAIL':
          return currentL10n.accountEmailInvalid;
        case 'INVALID_ACCOUNT_NAMES':
          return currentL10n.accountNameEmailMismatch;
        case 'USERNAME_TAKEN':
          return currentL10n.accountNameTaken;
        case 'EMAIL_TAKEN':
          return currentL10n.accountEmailTaken;
        case 'ROOT_USERNAME_FIXED':
          return currentL10n.accountRootNameFixed;
        case 'SETUP_CLOSED':
          return currentL10n.theInstanceIsAlreadyInitializedFirst;
        case 'REVISION_CONFLICT':
          return currentL10n.thisRecordWasUpdatedOnAnother;
        case 'RECORD_RESTORE_EXPIRED':
          final rawDeadline =
              error.details['restore_until'] ??
              error.details['restore_expires_at'];
          final deadline = rawDeadline is String
              ? DateTime.tryParse(rawDeadline)
              : null;
          final dateText = deadline == null
              ? ''
              : currentL10n.restoreDeadlineFormat(
                  DateFormat.yMMMd(currentL10n.localeName).add_jm().format(deadline.toLocal()),
                );
          return currentL10n.thisDeletedRecordIsPastThe(dateText);
        case 'RECORD_TOMBSTONED':
          return currentL10n.thisRecordIdIsReservedBy;
        case 'CURSOR_EXPIRED':
        case 'SNAPSHOT_EXPIRED':
        case 'SERVER_GENERATION_CHANGED':
          return currentL10n.theServerSyncCursorExpiredA;
        case 'RATE_LIMITED':
          return currentL10n.tooManyRequestsTryAgainLater;
        case 'CLI_DEVICE_LOGIN_DISABLED':
          return currentL10n.instanceSecurityDeviceCodeDisabled;
        case 'NETWORK_BLOCKED':
          final seconds = error.retryAfterSeconds;
          return seconds == null
              ? currentL10n.instanceSecurityNetworkBlocked
              : currentL10n.instanceSecurityNetworkRetryAfter(seconds);
        case 'PG_ADMIN_ACTION_UNSUPPORTED':
          return currentL10n.theCurrentPostgresqlModeSupportsInstance;
      }
      return _apiErrorText(error);
    }
    if (error is ApiTransportException ||
        error is SyncReadTransportUnavailableException ||
        error is http.ClientException) {
      return currentL10n.couldntConnectToTheServer;
    }
    if (error is TimeoutException) {
      // Ours carry a translated sentence; `Future.timeout` sets a duration
      // and says "Future not completed".
      final message = error.duration == null ? error.message : null;
      return message ?? currentL10n.errorNoResponse;
    }
    if (error is FormatException) {
      // Parsers and protocol checks describe the fault in English, which
      // tells the person reading nothing.
      return error.source == null && _readable(error.message)
          ? error.message
          : currentL10n.errorUnreadableData;
    }
    // These carry a sentence written for the user; Dart's "Bad state: "
    // prefix is not part of it.
    if (error is StateError) return error.message;
    final text = error.toString();
    return text.startsWith('Exception: ') ? text.substring(11) : text;
  }

  String friendlyMfaSettingsError(Object error) {
    if (error is ApiException && error.code == 'REAUTH_REQUIRED') {
      return currentL10n.theCurrentMasterPasswordOrSix;
    }
    return friendlyError(error);
  }

  String friendlyMfaLoginError(Object error) {
    if (error is ApiException && error.code == 'AUTH_REQUIRED') {
      return currentL10n.mfaVerificationFailedTheCodeIs;
    }
    return friendlyError(error);
  }

  void _setBusy(bool value) {
    busy = value;
    _notifyListenersIfAlive();
  }

  void _assertEditsAllowed({bool requireWritableVault = false}) {
    if (workspaceLocked) {
      throw StateError(currentL10n.localChangesAreBlockedWhileThe);
    }
    if (snapshotRecoveryActive) {
      throw StateError(currentL10n.localChangesArePausedDuringSnapshot);
    }
    if (_membershipRefreshActive) {
      throw StateError(currentL10n.refreshingVaultMembershipTryChangingIt);
    }
    if (vaultMembershipBusy || _vaultMembershipChangeActive) {
      throw StateError(currentL10n.localChangesArePausedDuringThe);
    }
    if (requireWritableVault && activeVault?.canWrite == false) {
      throw StateError(currentL10n.thisVaultIsInItsDeletion2);
    }
  }

  void _setNotice(String value) {
    noticeMessage = value;
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Device-local automatic sync choice and manual "Sync now".
  // ---------------------------------------------------------------------------

  late final AutomaticSyncPreference _syncPreference;
  AutomaticSyncPreferenceState get automaticSyncPreference =>
      _syncPreference.state;
  set automaticSyncPreference(AutomaticSyncPreferenceState value) =>
      _syncPreference.state = value;
  bool get automaticSyncEnabled => _syncPreference.enabled;
  set automaticSyncEnabled(bool value) => _syncPreference.enabled = value;
  bool get automaticSyncSaving => _syncPreference.saving;
  set automaticSyncSaving(bool value) => _syncPreference.saving = value;
  bool get automaticSyncSaveFailed => _syncPreference.saveFailed;
  set automaticSyncSaveFailed(bool value) => _syncPreference.saveFailed = value;
  bool get automaticSyncActive => _syncPreference.active;

  Future<void> _synchronizeAutomatically() =>
      _passes.invoke(automatic: true, background: true);

  Future<bool> setAutomaticSyncEnabled(bool enabled) =>
      _syncPreference.setEnabled(enabled);

  Future<void> retryAutomaticSyncPreference() => _syncPreference.retry();

  Object? _syncNowScope() => (
    api,
    session?.accountId,
    identity?.deviceId,
    activeVault?.id,
    _vaultSelectionGeneration,
  );

  late final _syncNow = SyncNowCoordinator(
    readState: () => (
      scope: _syncNowScope(),
      authenticated: authenticated,
      locked: workspaceLocked,
      status: syncStatus,
      unavailableCount: unavailableRecordCount,
      pendingCount: pendingCount,
    ),
    synchronize: () => synchronize(suppressSuccessNotice: true),
    onChanged: notifyListeners,
  );
  bool get syncNowRunning => _syncNow.running;
  set syncNowRunning(bool value) => _syncNow.running = value;
  Future<SyncNowResult> syncNow() => _syncNow.syncNow();

  void _setError(String value) {
    errorMessage = value;
    notifyListeners();
  }

  void _onDatabaseQuarantineChanged() {
    if (!databaseRecoveryRequired) return;
    _automaticSync.stop();
    _syncHints.stop();
    _stopVaultPresenceHeartbeats(clearState: true);
    _passes.cancelFollowUp();
    errorMessage = const DatabaseRecoveryRequiredException().toString();
    notifyListeners();
  }

  String _vaultVersionKey(String epoch, String membershipVersion) =>
      '$epoch:$membershipVersion';

  Future<void> _disposeComplete = Future<void>.value();

  /// Stops this window's cloud activity before opening another workspace mode.
  Future<void>? _workspaceClose;
  Future<void> closeWorkspace() => _workspaceClose ??= _closeWorkspace();
  Future<void> _closeWorkspace() async {
    dispose();
    await _disposeComplete;
    await database.close();
  }

  @override
  void dispose() {
    if (_controllerDisposed) return;
    final pendingSync = _passes.activeCompletion;
    _controllerDisposed = true;
    _syncPreference.dispose();
    _syncNow.dispose();
    _stopConnectivityListener();
    _endOfflineRestore();
    _terminalJoinHost?.dispose();
    if (_hostActivityStarted) hostActivity.dispose();
    _sessionLogScope.dispose();
    _vaultLoadsBlocked = true;
    _verifiedSignerDirectoryCache.invalidate();
    _offlineDirectory.invalidate();
    ++_authContextGeneration;
    ++_vaultLoadGeneration;
    _recoverySyncRequested = false;
    _clearHomeVaults();
    ++_vaultSelectionRequestGeneration;
    ++_vaultSelectionGeneration;
    ++_repositoryBuildGeneration;
    syncing = false;
    _passes.detach();
    final pushShutdown = _mobilePush.invalidate();
    _instanceTrust.discard();
    databaseQuarantineRegistry.removeListener(_onDatabaseQuarantineChanged);
    _automaticSync.stop();
    _syncHints.stop();
    _stopDeviceActivity();
    remoteAccess.removeListener(_onRemoteAccessDeviceNameChanged);
    _remoteAttachments.dispose();
    _stopVaultPresenceHeartbeats(clearState: true);
    resetInstanceAdministration();
    final observerShutdown = _sessionCredentialsObserver.dispose();
    _sessionUpdateNotifier.dispose();
    final terminalShutdown = disconnectAllTerminalTabs();
    final recoveryShutdown = cancelPreparedAccountRecovery(
      force: true,
      clearStoredPending: false,
    );
    final retiredRepository = _repository;
    _repository = null;
    _retireRepositoryAndTrack(retiredRepository);
    final retiredVaultKeys = <Uint8List>{
      ..._vaultKeys.values,
      for (final versions in _vaultEpochKeys.values) ...versions.values,
      for (final buffers in _pendingVaultKeyBufferWipes.values) ...buffers,
    };
    _verifiedVaults = {};
    _vaultKeys.clear();
    _soloOwnedVaultIds.clear();
    _vaultSuccessions.clear();
    _vaultAuthority.clear();
    _vaultEpochKeys.clear();
    _pendingVaultKeyBufferWipes.clear();
    final retiredAccountKey = _accountKey;
    _accountKey = null;
    final retiredRecoveryIdentity = _recoverySettings.detachIdentity();
    final retiredIdentity = identity;
    identity = null;
    final activeApi = api;
    activeApi?.close();
    final pendingArchive = _archiveOperationDrained?.future;
    final pendingRecoveryRefresh = _recoverySyncFuture;
    final cleanupBarriers = <Future<void>>[
      _offlineRestore.drained,
      if (pendingSync != null)
        pendingSync.then<void>((_) {}, onError: (_, _) {}),
      pushShutdown.then<void>((_) {}, onError: (_, _) {}),
      observerShutdown.then<void>((_) {}, onError: (_, _) {}),
      recoveryShutdown.then<void>((_) {}, onError: (_, _) {}),
      ..._retiredRepositoryDrains.values,
      ..._vaultLoadCompletions.map(
        (future) => future.then<void>((_) {}, onError: (_, _) {}),
      ),
      if (pendingArchive != null) pendingArchive,
      if (pendingRecoveryRefresh != null)
        pendingRecoveryRefresh.then<void>((_) {}, onError: (_, _) {}),
      terminalShutdown.then<void>((_) {}, onError: (_, _) {}),
    ];
    void wipeDisposedSecrets() {
      for (final key in retiredVaultKeys) {
        try {
          key.fillRange(0, key.length, 0);
        } catch (_) {}
      }
      try {
        retiredAccountKey?.fillRange(0, retiredAccountKey.length, 0);
      } catch (_) {}
      try {
        retiredRecoveryIdentity?.dispose();
      } catch (_) {}
      try {
        retiredIdentity?.dispose();
      } catch (_) {}
    }

    if (cleanupBarriers.isEmpty) {
      wipeDisposedSecrets();
    } else {
      _disposeComplete = Future.wait<void>(cleanupBarriers)
          .then<void>((_) => wipeDisposedSecrets());
      // Keep disposal safe for synchronous Widget.dispose callers as well.
      unawaited(_disposeComplete.catchError((Object _) {}));
    }
    super.dispose();
  }
}

/// A version restore whose result equals the latest head; nothing to write.
class _NothingToRestore implements Exception {
  const _NothingToRestore();
}
