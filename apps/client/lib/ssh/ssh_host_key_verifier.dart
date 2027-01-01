import 'dart:async';

import '../domain/known_host.dart';
import '../domain/models.dart';
import '../l10n/l10n.dart';
import '../sync/sync_repository.dart' show KnownHostTrustStatus;
import '../terminal/connect_progress.dart' show ConnectStage;
import 'known_host_trust.dart';
import 'ssh_host_key.dart';
import 'ssh_service.dart';

typedef VerifySshHostKey = Future<bool> Function(HostRecord, String, String);

class _Review {
  final answered = Completer<void>();
  final stored = Completer<void>();

  void finish() {
    if (!answered.isCompleted) answered.complete();
    stored.complete();
  }
}

/// Shared by all routes in one workspace. Reviews are serialized, but the
/// proofs and retry budget belong to one connection only.
class SshHostKeyVerifier {
  SshHostKeyVerifier({
    required this.trust,
    required this.confirm,
    required this.approve,
  });

  final KnownHostTrust trust;
  final Future<bool> Function(KnownHostApprovalRequest) confirm;

  /// Trusts a key in place of the approvals with the given record IDs.
  final Future<void> Function(VerifiedTerminalHostKey, List<String> replacing)
  approve;
  _Review? _review;
  int _stored = 0;

  Future<T> connect<T extends Object>({
    required String reviewTabId,
    required int hostCount,
    required bool Function() attemptCurrent,
    required void Function(ConnectStage) advance,
    required KnownHostScope scope,
    required void Function(VerifiedTerminalHostKey) onVerified,
    required Future<T> Function(VerifySshHostKey) connect,
    required Future<void> Function(T) close,
  }) async {
    final proofs = <String, KnownHostDecision>{};
    VerifiedTerminalHostKey? pending;
    List<String> legacy = const [];

    Future<bool> verify(
      HostRecord host,
      String algorithm,
      String fingerprint,
    ) async {
      advance(ConnectStage.verifyingHost);
      if (!attemptCurrent()) return false;
      final key = VerifiedTerminalHostKey(
        host: canonicalizeKnownHost(host.address),
        port: host.port,
        algorithm: algorithm,
        fingerprint: fingerprint,
      );
      final proof = proofs[key.proofKey];
      final fresh = proof == null
          ? null
          : await trust.revalidate(key, proof, scope);
      if (!attemptCurrent()) return false;
      if (fresh != null && trust.canUseProof(scope, fresh)) {
        proofs[key.proofKey] = fresh;
        onVerified(key);
        advance(ConnectStage.authenticating);
        return true;
      }
      // Leave the handshake (including its decision lock) before reading
      // trust, presenting a question, or writing an approval.
      proofs.remove(key.proofKey);
      pending = key;
      legacy = currentSshLegacyAlgorithms;
      return false;
    }

    for (var restarts = 0; ; restarts++) {
      pending = null;
      advance(ConnectStage.connecting);
      T? connection;
      try {
        connection = await connect(verify);
      } catch (_) {
        if (pending == null) rethrow;
      }
      final key = pending;
      if (key == null) return connection!;
      if (connection != null) await close(connection);
      if (restarts >= hostCount * 2) {
        throw StateError(currentL10n.tooManySshHostKeyChecks);
      }
      if (!attemptCurrent()) throw const SshConnectCancelledException();
      var decision = await _decide(key, scope, attemptCurrent);
      if (decision.status != KnownHostTrustStatus.trusted) {
        final reviewed = await _reviewKey(
          key,
          decision,
          scope,
          reviewTabId,
          legacy,
          attemptCurrent,
          advance,
        );
        if (reviewed == null) continue;
        decision = reviewed;
      }
      if (!attemptCurrent()) throw const SshConnectCancelledException();
      if (!trust.canUseProof(scope, decision)) continue;
      proofs[key.proofKey] = decision;
    }
  }

  Future<KnownHostDecision> _decide(
    VerifiedTerminalHostKey key,
    KnownHostScope scope,
    bool Function() attemptCurrent,
  ) async {
    final decision = await trust.decide(key);
    if (!attemptCurrent()) throw const SshConnectCancelledException();
    trust.requireRouteScope(scope, decision);
    return decision;
  }

  Future<KnownHostDecision?> _reviewKey(
    VerifiedTerminalHostKey key,
    KnownHostDecision decision,
    KnownHostScope scope,
    String tabId,
    List<String> legacy,
    bool Function() attemptCurrent,
    void Function(ConnectStage) advance,
  ) async {
    final previous = _review;
    final review = _review = _Review();
    final storedBefore = _stored;
    try {
      if (previous != null) {
        await previous.answered.future;
        // Slow persistence must not block every other tab's question.
        await previous.stored.future.timeout(
          const Duration(seconds: 2),
          onTimeout: () {},
        );
        if (!attemptCurrent()) throw const SshConnectCancelledException();
      }
      if (_stored != storedBefore) {
        decision = await _decide(key, scope, attemptCurrent);
        if (decision.status == KnownHostTrustStatus.trusted) return decision;
      }
      trust.requireRouteScope(scope);
      advance(ConnectStage.awaitingUser);
      final changed =
          decision.status == KnownHostTrustStatus.changed ||
          decision.status == KnownHostTrustStatus.conflict;
      final approved = await confirm(
        KnownHostApprovalRequest(
          host: key.host,
          port: key.port,
          algorithm: key.algorithm,
          fingerprint: key.fingerprint,
          legacyAlgorithms: legacy,
          previouslyRevoked: decision.previouslyRevoked,
          changed: changed,
          savedKeys: [
            for (final saved in decision.trusted)
              if (!saved.matchesKey(
                algorithm: key.algorithm,
                fingerprint: key.fingerprint,
              ))
                (algorithm: saved.algorithm, fingerprint: saved.fingerprint),
          ],
          tabId: tabId,
        ),
      );
      review.answered.complete();
      if (!attemptCurrent() || !approved) {
        throw SshHostKeyVerificationException(
          changed ? SshHostKeyFailure.changed : SshHostKeyFailure.rejected,
        );
      }
      advance(ConnectStage.verifyingHost);
      trust.requireRouteScope(scope);
      await approve(key, [for (final saved in decision.trusted) saved.id]);
      _stored++;
      // Bind the proof to the authenticated local result, never just to a
      // positive answer. A concurrent refresh can require another attempt.
      try {
        decision = await _decide(key, scope, attemptCurrent);
      } on StateError {
        final current = trust.vault();
        if (current.transitionPending || current.membershipChanging) {
          return null;
        }
        rethrow;
      }
      if (decision.status != KnownHostTrustStatus.trusted) {
        throw StateError(currentL10n.vaultSyncDidNotConfirmThe);
      }
      return decision;
    } finally {
      if (identical(_review, review)) _review = null;
      review.finish();
    }
  }
}
