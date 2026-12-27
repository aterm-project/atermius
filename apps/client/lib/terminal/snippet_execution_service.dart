import 'dart:typed_data';

import 'package:uuid/uuid.dart';

import '../crypto/jcs.dart';
import '../domain/known_host.dart';
import '../domain/models.dart';
import '../domain/snippet_invocation.dart';
import '../l10n/l10n.dart';
import '../ssh/ssh_host_key.dart';
import '../ssh/ssh_route.dart' show ResolvedSshHop;
import '../ssh/ssh_service.dart';
import 'snippet_review.dart';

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

/// One instance per workspace controller. Standalone and batch invocations
/// share the same in-flight guard, even across different terminal tabs.
class SnippetExecutionService {
  SnippetExecutionService({
    required this.review,
    required this.resolveCredential,
    required this.resolveRoute,
    required this.fingerprint,
    required this.isTrusted,
    required this.friendlyError,
    required this.showTerminal,
    required this.onChanged,
  });

  final SnippetReview review;
  final CredentialRecord? Function(HostRecord host) resolveCredential;
  final List<ResolvedSshHop> Function(
    HostRecord host, {
    String? temporaryJumpHostId,
  })
  resolveRoute;
  final Future<String> Function(CredentialRecord credential) fingerprint;
  final Future<bool> Function(VerifiedTerminalHostKey proof) isTrusted;
  final String Function(Object error) friendlyError;
  final void Function() showTerminal;
  final void Function() onChanged;
  bool _running = false;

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
      return List<SnippetBatchTargetOutcome>.unmodifiable(
        _skipTargets(
          reviewedTargets,
          currentL10n.notStartedBecauseBatchCancellationWas,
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
        outcomes.addAll(
          _skipTargets(
            reviewedTargets.skip(index),
            currentL10n.notStartedBecauseBatchCancellationWas2,
          ),
        );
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
          outcomes.addAll(
            _skipTargets(
              reviewedTargets.skip(index + 1),
              currentL10n.notStartedBecauseThePreviousHost,
            ),
          );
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
        outcomes.addAll(
          _skipTargets(
            reviewedTargets.skip(index + 1),
            currentL10n.notStartedBecauseThePreviousHost2,
          ),
        );
        break;
      }
    }
    return List.unmodifiable(outcomes);
  }

  Iterable<SnippetBatchTargetOutcome> _skipTargets(
    Iterable<PreparedSnippetExecution> targets,
    String reason,
  ) sync* {
    for (final target in targets) {
      target.discard();
      yield SnippetBatchTargetOutcome(
        hostId: target.hostId,
        hostName: target.hostName,
        endpoint: target.endpoint,
        error: reason,
        skipped: true,
      );
    }
  }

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

    final error = currentL10n.aSelectedHostConnectionOrSnippet;
    final initial = review.requireSession(prepared, error);
    review.requireDefinition(snippet, prepared, error);
    if (initial.hasUnresolvedExecOpen()) {
      throw StateError(
        '${prepared.hostName} has an unresolved SSH exec request. Reconnect before reviewing this batch.',
      );
    }

    await _validateSnippetBatchConnectionCredentials(prepared);
    checkCancellation();
    final session = review.requireSession(prepared, error);
    final host = session.host;
    final requiredEndpoints = <String>{
      endpointKey(host: canonicalizeKnownHost(host.address), port: host.port),
      for (final hop in resolveRoute(
        host,
        temporaryJumpHostId: session.temporaryJumpHostId,
      ))
        endpointKey(
          host: canonicalizeKnownHost(hop.host.address),
          port: hop.host.port,
        ),
    };
    final proofs = session.verifiedHostKeys.toList(growable: false);
    if (requiredEndpoints.any(
      (endpoint) => proofs.every((proof) => proof.endpoint != endpoint),
    )) {
      throw StateError(
        currentL10n.sshHostKeyVerificationEvidenceIs(prepared.hostName),
      );
    }
    for (final proof in proofs) {
      final trusted = await isTrusted(proof);
      checkCancellation();
      if (!trusted) {
        throw StateError(
          currentL10n.sshHostKeyTrustChangedFor(prepared.hostName),
        );
      }
    }
    final availableCredentialParameters = review
        .reviewedCredentials(
          snippet,
          prepared,
          currentL10n.aReferencedSnippetCredentialChangedAfter,
        )
        .map((entry) => entry.name)
        .toSet();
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
    final sessionError = currentL10n.theReviewedSshSessionForHostname(
      prepared.hostName,
    );
    final session = review.requireSession(prepared, sessionError);
    final host = session.host;
    final currentCredential = resolveCredential(host);
    if (currentCredential == null) {
      throw StateError(
        currentL10n.sshCredentialForHostnameChangedBefore(prepared.hostName),
      );
    }
    final currentCredentialSnapshot = canonicalJson(currentCredential.toJson());
    final targetFingerprint = await fingerprint(currentCredential);
    final jumpRoute = resolveRoute(
      host,
      temporaryJumpHostId: session.temporaryJumpHostId,
    );
    final jumpRouteHostSnapshots = jumpRoute
        .map((hop) => canonicalJson(hop.host.toJson()))
        .toList(growable: false);
    final jumpRouteCredentialSnapshots = jumpRoute
        .map((hop) => canonicalJson(hop.credential.toJson()))
        .toList(growable: false);
    final jumpRouteFingerprints = <String, String>{};
    for (final hop in jumpRoute) {
      jumpRouteFingerprints[hop.host.id] = await fingerprint(hop.credential);
    }

    // Re-read the route and credentials after hashing so a replacement
    // during any of the awaits cannot validate an obsolete record.
    final latest = review.requireSession(prepared, sessionError);
    final latestHost = latest.host;
    final latestCredential = resolveCredential(latestHost);
    if (latestCredential == null ||
        canonicalJson(latestCredential.toJson()) != currentCredentialSnapshot ||
        latest.credentialFingerprints[latestHost.id] != targetFingerprint) {
      throw StateError(
        currentL10n.sshCredentialForHostnameChangedBefore(prepared.hostName),
      );
    }
    final latestJumpResolution = resolveRoute(
      latestHost,
      temporaryJumpHostId: latest.temporaryJumpHostId,
    );
    if (latestJumpResolution.length != jumpRoute.length ||
        latestJumpResolution.indexed.any(
          (entry) =>
              canonicalJson(entry.$2.host.toJson()) !=
              jumpRouteHostSnapshots[entry.$1],
        )) {
      throw StateError(
        currentL10n.jumpHostRoutingForHostnameChanged(prepared.hostName),
      );
    }
    for (var index = 0; index < jumpRoute.length; index++) {
      final latestHop = latestJumpResolution[index];
      final latestFingerprint =
          latest.credentialFingerprints[latestHop.host.id];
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
    final session = review.requireSession(
      prepared,
      currentL10n.sshConnectionOrHostChangedAfter,
    );
    if (snippet.id != prepared.snippetId) {
      throw StateError(currentL10n.sshConnectionOrHostChangedAfter);
    }
    review.requireDefinition(
      snippet,
      prepared,
      currentL10n.snippetDefinitionChangedAfterPreviewReview,
    );
    final credentialSecrets = <String, String>{};
    Uint8List? credentialInput;
    late final String command;
    late final String bashUnavailableMarker;
    try {
      for (final entry in review.reviewedCredentials(
        snippet,
        prepared,
        currentL10n.referencedCredentialChangedAfterPreviewReview,
      )) {
        credentialSecrets[entry.name] = entry.credential.secret!;
      }
      final preview = previewSnippetInvocation(
        snippet,
        values: values,
        credentialParametersAvailable: credentialSecrets.keys.toSet(),
      );
      if (!preview.matchesExactly(confirmedPreview)) {
        throw StateError(currentL10n.snippetArgumentsChangedAfterPreviewReview);
      }
      if (snippet.executionMode == SnippetExecutionMode.bashCommand &&
          session.hasUnresolvedExecOpen()) {
        throw StateError(currentL10n.aPreviousSshExecRequestIs);
      }
      if (!preview.canExecute) {
        throw StateError(
          preview.blockedReason ??
              currentL10n.commandExecutionIsUnavailableNoCommand,
        );
      }
      bashUnavailableMarker =
          '__ATERMIUS_BASH_UNAVAILABLE_${const Uuid().v4().replaceAll('-', '')}__';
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
          _running) {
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
      _running = true;
      try {
        onChanged();
        onRemoteExecDispatch?.call();
        late final SshExecResult result;
        try {
          result = await session.execute(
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
        _running = false;
        onChanged();
      }
    }
    credentialSecrets.clear();
    session.input('$command\n');
    showTerminal();
    onChanged();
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
}
