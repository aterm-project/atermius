import 'dart:async';

import '../domain/known_host.dart';
import '../l10n/l10n.dart';
import '../sync/sync_repository.dart';
import 'ssh_host_key.dart';

typedef KnownHostTrustStatusForTesting = Future<KnownHostTrustStatus> Function({
  required String host,
  required int port,
  required String algorithm,
  required String fingerprint,
});

typedef KnownHostScope = ({
  String? accountId,
  String? deviceId,
  String? vaultId,
});

/// One synchronous view of the unlocked local Vault. The principal may come
/// from a cached workspace without a live account session.
class KnownHostVault {
  const KnownHostVault({
    required this.scope,
    required this.identityDeviceId,
    required this.repository,
    required this.generation,
    required this.inWorkspace,
    this.refresh,
    this.refreshing = false,
    this.rebuilding = false,
    this.membershipChanging = false,
  });

  final KnownHostScope scope;
  final String? identityDeviceId;
  final SyncRepository? repository;
  final int generation;
  final bool inWorkspace;
  final Future<void>? refresh;
  final bool refreshing;
  final bool rebuilding;
  final bool membershipChanging;

  bool get transitionPending => refresh != null || refreshing || rebuilding;

  void requireScope(KnownHostScope expected) {
    if (expected.accountId == null ||
        expected.deviceId == null ||
        expected.vaultId == null ||
        scope != expected) {
      throw StateError(currentL10n.theCurrentAccountOrVaultChanged);
    }
  }

  SyncRepository requireUnlocked() {
    final repo = repository;
    if (scope.accountId == null ||
        !inWorkspace ||
        (repo == null && !rebuilding)) {
      throw StateError(currentL10n.theCurrentVaultIsLockedSo);
    }
    if (repo == null || refreshing || membershipChanging) {
      throw StateError(currentL10n.theVaultIsRestoringOrChanging);
    }
    return repo;
  }

  bool matches(KnownHostDecision decision) =>
      generation == decision.generation &&
      identical(repository, decision.repository);
}

typedef KnownHostDecision = ({
  KnownHostTrustStatus status,

  /// Every approval in force for the endpoint, whichever key it names.
  List<KnownHostRecord> trusted,
  bool previouslyRevoked,
  SyncRepository? repository,
  int generation,
});

/// Local trust reads and signed edits never wait for a network sync. A
/// refresh already in progress must finish successfully before a decision.
class KnownHostTrust {
  KnownHostTrust({
    required this.vault,
    required this.requireWritable,
    required this.onChanged,
    this._lookupForTesting,
    this.decisionBudget = const Duration(seconds: 45),
  });

  final KnownHostVault Function() vault;
  final void Function() requireWritable;
  final Future<void> Function(List<KnownHostRecord>) onChanged;
  final KnownHostTrustStatusForTesting? _lookupForTesting;
  final Duration decisionBudget;

  Duration _remaining(Stopwatch timer) {
    final remaining = decisionBudget - timer.elapsed;
    if (remaining <= Duration.zero) {
      throw TimeoutException(currentL10n.theVaultIsRestoringOrChanging);
    }
    return remaining;
  }

  Future<void> _waitForRefresh(Stopwatch timer) async {
    while (timer.elapsed < decisionBudget) {
      final current = vault();
      if (!current.transitionPending) return;
      // An active flag can precede its Future. Repository builds have no
      // Future of their own. Poll both under the same decision deadline.
      await (current.refresh ??
              Future<void>.delayed(const Duration(milliseconds: 5)))
          .timeout(_remaining(timer));
    }
    throw TimeoutException(currentL10n.refreshingTheCurrentVaultStateTimed);
  }

  Future<KnownHostDecision> decide(VerifiedTerminalHostKey key) async {
    final lookup = _lookupForTesting;
    if (lookup != null) {
      final status = await lookup(
        host: key.host,
        port: key.port,
        algorithm: key.algorithm,
        fingerprint: key.fingerprint,
      );
      final current = vault();
      return (
        status: status,
        trusted: const <KnownHostRecord>[],
        previouslyRevoked: status == KnownHostTrustStatus.revoked,
        repository: current.repository,
        generation: current.generation,
      );
    }
    final timer = Stopwatch()..start();
    final scope = vault().scope;
    while (timer.elapsed < decisionBudget) {
      await _waitForRefresh(timer);
      final before = vault();
      final repo = before.requireUnlocked();
      before.requireScope(scope);
      final decision = await _read(
        repo,
        before.generation,
        key,
      ).timeout(_remaining(timer));
      final after = vault();
      if (after.transitionPending || !after.matches(decision)) continue;
      after.requireUnlocked();
      after.requireScope(scope);
      return decision;
    }
    throw TimeoutException(currentL10n.theVaultIsRestoringOrChanging);
  }

  Future<KnownHostDecision> _read(
    SyncRepository repository,
    int generation,
    VerifiedTerminalHostKey key,
  ) async {
    final snapshot = await repository.cachedKnownHostTrustSnapshot(
      host: key.host,
      port: key.port,
      algorithm: key.algorithm,
      fingerprint: key.fingerprint,
    );
    return (
      status: snapshot.status,
      trusted: snapshot.trusted,
      previouslyRevoked: snapshot.previouslyRevoked,
      repository: repository,
      generation: generation,
    );
  }

  /// Check the original connection scope before asking or committing an
  /// answer. Test lookups can operate without an unlocked Vault.
  void requireRouteScope(KnownHostScope scope, [KnownHostDecision? decision]) {
    final current = vault();
    if (_lookupForTesting == null) {
      current.requireScope(scope);
    } else if (decision != null && !current.matches(decision)) {
      throw StateError(currentL10n.sshHostKeyTestDecisionBecame);
    }
  }

  /// Check synchronously at the point of issuing or consuming a proof.
  /// A refresh may have started since the last asynchronous read completed.
  bool canUseProof(KnownHostScope scope, KnownHostDecision decision) {
    if (decision.status != KnownHostTrustStatus.trusted) return false;
    final current = vault();
    if (current.identityDeviceId != scope.deviceId) {
      throw StateError(currentL10n.sshHostKeyApprovalProofAccount);
    }
    if (_lookupForTesting == null) {
      current.requireScope(scope);
      if (current.transitionPending || current.membershipChanging) return false;
      current.requireUnlocked();
    }
    return current.matches(decision);
  }

  /// Called inside the handshake. Never wait for a refresh or user input
  /// here. Recheck the exact local key even for the same repository and
  /// generation, since another connection may have queued a revocation.
  Future<KnownHostDecision?> revalidate(
    VerifiedTerminalHostKey key,
    KnownHostDecision proof,
    KnownHostScope scope,
  ) async {
    final before = vault();
    if (before.scope != scope || before.identityDeviceId != scope.deviceId) {
      throw StateError(currentL10n.sshHostKeyApprovalProofAccount);
    }
    if (_lookupForTesting != null) return before.matches(proof) ? proof : null;
    if (before.transitionPending) return null;
    final repository = before.requireUnlocked();
    before.requireScope(scope);
    return _read(repository, before.generation, key);
  }

  /// [replacing] names the approvals the user agreed to give up for this key.
  /// One saved since the question was shown is not among them, and makes the
  /// approval fail instead of being replaced unseen.
  Future<KnownHostRecord> approve(
    VerifiedTerminalHostKey key,
    KnownHostApprovalSource source, {
    List<String> replacing = const [],
  }) => _edit(
    (repository) async => [
      for (final recordId in replacing)
        await repository.revokeKnownHost(
          recordId: recordId,
          useCachedSignerDirectory: true,
        ),
      await repository.approveKnownHost(
        host: key.host,
        port: key.port,
        algorithm: key.algorithm,
        fingerprint: key.fingerprint,
        approvalSource: source,
        useCachedSignerDirectory: true,
      ),
    ],
    revoked: false,
  );

  Future<KnownHostRecord> revoke(String recordId) async {
    requireWritable();
    return _edit(
      (repository) async => [
        await repository.revokeKnownHost(
          recordId: recordId,
          useCachedSignerDirectory: true,
        ),
      ],
      revoked: true,
    );
  }

  /// Completes with the last record of [write], the one it is about.
  Future<KnownHostRecord> _edit(
    Future<List<KnownHostRecord>> Function(SyncRepository) write, {
    required bool revoked,
  }) async {
    final scope = vault().scope;
    await _waitForRefresh(Stopwatch()..start());
    final before = vault();
    final repository = before.requireUnlocked();
    before.requireScope(scope);
    requireWritable();
    final records = await write(repository);
    final after = vault();
    after.requireUnlocked();
    after.requireScope(scope);
    if (!identical(after.repository, repository)) {
      throw StateError(
        revoked
            ? currentL10n.vaultChangedWhileSshHostKey4
            : currentL10n.vaultChangedWhileSshHostKey2,
      );
    }
    await onChanged(records);
    return records.last;
  }
}
