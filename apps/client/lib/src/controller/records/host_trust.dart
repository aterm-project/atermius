import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../controller/workspace_types.dart';
import '../../../domain/known_host.dart';
import '../../../domain/models.dart';
import '../../../l10n/l10n.dart';
import '../../../remote_access/attach/opened_hosts.dart';
import '../../../ssh/known_host_trust.dart';
import '../../../ssh/ssh_host_key_verifier.dart';
import '../../../ssh/ssh_route.dart';
import '../../../sync/sync_repository.dart';
import '../../../terminal/connect_progress.dart';
import '../../../terminal/terminal_tab_session.dart';
import '../terminal/connection_contracts.dart';
import '../vault/workspace_keys.dart';
import '../workspace_context.dart';

/// Host key approvals and trust persistence for a specific Vault.
mixin HostTrust on WorkspaceContext implements HostCredentials {
  @protected
  RemoteOpenedHosts get remoteOpenedHosts;
  KnownHostTrustStatusForTesting? get knownHostTrustStatusForTesting;
  @override
  HostRecord? savedHostFor(HostRecord held);

  late final _knownHostTrust = KnownHostTrust(
    vault: () {
      final principal = vaultPrincipal;
      return KnownHostVault(
        scope: (
          accountId: principal?.accountId,
          deviceId: principal?.deviceId,
          vaultId: activeVault?.id,
        ),
        identityDeviceId: identity?.deviceId,
        repository: WorkspaceKeys.of(this).repository,
        generation: knownHostDecisionGeneration,
        inWorkspace: stage == ClientStage.workspace && !workspaceLocked,
        refresh: snapshotRecoveryFuture ?? membershipRefreshFuture,
        refreshing: snapshotRecoveryActive || membershipRefreshActive,
        rebuilding: repositoryBuildsActive > 0,
        membershipChanging: vaultMembershipChangeActive,
      );
    },
    requireWritable: () => assertEditsAllowed(requireWritableVault: true),
    lookupForTesting: knownHostTrustStatusForTesting,
    onChanged: (records) async {
      records.forEach(_upsertKnownHost);
      // A replaced approval comes before the one that took its place.
      final record = records.last;
      if (record.state == KnownHostState.trusted) {
        pendingKnownHostRecordIds.add(record.id);
        showNotice(currentL10n.sshHostKeyTrustWasConfirmed);
      } else {
        showNotice(currentL10n.sshHostKeyTrustWasRevoked);
      }
      await refreshSyncStatus();
      automaticSync.scheduleEdit();
      notifyListeners();
    },
  );

  /// Compares a presented host key against the unlocked local Vault.
  Future<KnownHostTrustStatus> knownHostTrustStatus({
    required String host,
    required int port,
    required String algorithm,
    required String fingerprint,
  }) async {
    final decision = await _knownHostTrust.decide(
      VerifiedTerminalHostKey(
        host: host,
        port: port,
        algorithm: algorithm,
        fingerprint: fingerprint,
      ),
    );
    return decision.status;
  }

  /// Saves an explicit approval locally. Vault sync uploads it independently.
  Future<KnownHostRecord> approveKnownHost({
    required String host,
    required int port,
    required String algorithm,
    required String fingerprint,
    KnownHostApprovalSource approvalSource =
        KnownHostApprovalSource.interactiveConfirmation,
    List<String> replacing = const [],
  }) => _knownHostTrust.approve(
    VerifiedTerminalHostKey(
      host: host,
      port: port,
      algorithm: algorithm,
      fingerprint: fingerprint,
    ),
    approvalSource,
    replacing: replacing,
  );

  Future<KnownHostRecord> revokeKnownHost(String recordId) =>
      _knownHostTrust.revoke(recordId);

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

  @protected
  late final sshRoutes = SshRouteResolver(
    hosts: () => hosts,
    resolveCredential: (host) => resolveHostCredential(
      host: host,
      groupId: host.groupId,
      hostCredentialId: host.credentialId,
    ),
    savedHost: savedHostFor,
    vaultId: () => activeVault?.id,
  );

  @protected
  List<ResolvedSshHop> resolveJumpHostConnection(
    HostRecord host, {
    String? temporaryJumpHostId,
  }) => sshRoutes.jumps(host, temporaryJumpHostId: temporaryJumpHostId);

  @protected
  Future<String> fingerprintConnectionCredential(CredentialRecord credential) =>
      fingerprintSshCredential(credential);

  @protected
  late final sshHostKeys = SshHostKeyVerifier(
    trust: _knownHostTrust,
    confirm: (request) async {
      final detailed = askTrustHostApproval;
      if (detailed != null) return detailed(request);
      // A tab opened for another device can ask in its pane without a window.
      final id = request.tabId;
      final opened = remoteOpenedHosts[id] != null ? tabsById[id] : null;
      return await opened?.connectProgress.ask(request) ?? false;
    },
    approve: (key, replacing) async {
      await approveKnownHost(
        host: key.host,
        port: key.port,
        algorithm: key.algorithm,
        fingerprint: key.fingerprint,
        replacing: replacing,
      );
    },
  );

  @protected
  Future<T> connectWithVerifiedHostKeys<T extends Object>({
    required TerminalTabSession tab,
    required String reviewTabId,
    required int hostCount,
    required bool Function() attemptCurrent,
    required void Function(ConnectStage) advance,
    required String? initialKnownHostAccountId,
    required String? initialKnownHostDeviceId,
    required String? initialKnownHostVaultId,
    required Future<T> Function(VerifySshHostKey) connect,
    required Future<void> Function(T) close,
  }) => sshHostKeys.connect<T>(
    reviewTabId: reviewTabId,
    hostCount: hostCount,
    attemptCurrent: attemptCurrent,
    advance: advance,
    scope: (
      accountId: initialKnownHostAccountId,
      deviceId: initialKnownHostDeviceId,
      vaultId: initialKnownHostVaultId,
    ),
    onVerified: (key) => tab.verifiedHostKeys[key.key] = key,
    connect: connect,
    close: close,
  );
}
