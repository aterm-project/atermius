import 'dart:async';

import 'package:dartssh2/dartssh2.dart';

import '../api/api_client.dart';
import '../domain/models.dart';
import '../l10n/l10n.dart';
import '../sync/known_host_decision_lock.dart';
import '../terminal/connect_progress.dart' show ConnectStage;
import 'known_host_trust.dart';
import 'ssh_host_key.dart';
import 'ssh_host_key_verifier.dart';
import 'ssh_route.dart';
import 'ssh_service.dart';

typedef SshConnectorForTesting = Future<SshConnection> Function({
  required HostRecord host,
  required CredentialRecord credential,
  required Future<bool> Function(String type, String fingerprint) verifyHostKey,
});

/// Jump-aware counterpart to the legacy direct-only SSH test hook.
typedef SshConnectorWithJumpForTesting = Future<SshConnection> Function({
  required HostRecord host,
  required CredentialRecord credential,
  required Future<bool> Function(String type, String fingerprint) verifyHostKey,
  required HostRecord? jumpHost,
  required CredentialRecord? jumpCredential,
  required Future<bool> Function(String type, String fingerprint)?
  verifyJumpHostKey,
});

typedef SshConnectorWithRouteForTesting = Future<SshConnection> Function({
  required HostRecord host,
  required CredentialRecord credential,
  required Future<bool> Function(String type, String fingerprint) verifyHostKey,
  required List<SshJumpHop> jumpHops,
});

/// Test connector that can drive keyboard-interactive authentication through
/// the same challenge callback used by [SshService].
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

typedef SshUserInfoPrompt = Future<List<String>?> Function(
  HostRecord host,
  SSHUserInfoRequest request,
  Future<void> cancelled,
);

/// A stopped or superseded challenge must not authenticate a later attempt.
Future<List<String>?> requestSshUserInfo({
  required HostRecord host,
  required SSHUserInfoRequest request,
  required SshUserInfoPrompt? ask,
  required bool Function() current,
  required Future<void> cancelled,
}) async {
  if (!current() || ask == null) throw const SshKeyboardInteractiveCancelled();
  final responses = await Future.any<List<String>?>([
    ask(host, request, cancelled),
    cancelled.then<List<String>?>((_) => null),
  ]);
  if (!current() ||
      responses == null ||
      responses.length != request.prompts.length) {
    throw const SshKeyboardInteractiveCancelled();
  }
  return responses;
}

typedef TerminalConnectScope = ({
  int authGeneration,
  int vaultGeneration,
  int apiGeneration,
  String? accountId,
  String? deviceId,
  String? vaultId,
});

/// Check both generations and IDs. Switching away and back invalidates an
/// attempt even when the visible account and Vault are identical again.
bool Function() captureTerminalConnectScope(
  TerminalConnectScope? Function() read,
) {
  final started = read();
  return () => started != null && read() == started;
}

class NativeSshConnection {
  const NativeSshConnection({
    required this.verifier,
    required this.decisionLock,
    required this.decisionScope,
    this.direct,
    this.jump,
    this.route,
    this.userInfo,
    this.cancellable,
  });

  final SshHostKeyVerifier verifier;
  final KnownHostDecisionLock decisionLock;
  final KnownHostDecisionScope Function() decisionScope;
  final SshConnectorForTesting? direct;
  final SshConnectorWithJumpForTesting? jump;
  final SshConnectorWithRouteForTesting? route;
  final SshConnectorWithUserInfoForTesting? userInfo;
  final SshConnectorWithCancellationForTesting? cancellable;

  bool get usesOverride =>
      direct != null ||
      jump != null ||
      route != null ||
      userInfo != null ||
      cancellable != null;

  void checkRoute(SshRoute resolved) {
    if (resolved.jumps.length > 1 &&
        (direct != null || jump != null) &&
        route == null &&
        userInfo == null &&
        cancellable == null) {
      throw StateError(currentL10n.theCurrentTestSshConnectorDoesnt2);
    }
  }

  Future<SshConnection> connect({
    required ApiClient? api,
    required String deviceId,
    required SshRoute resolved,
    required String tabId,
    required KnownHostScope scope,
    required bool Function() current,
    required void Function(ConnectStage) advance,
    required void Function(VerifiedTerminalHostKey) onVerified,
    required SshConnectCancellation cancellation,
    required Future<void> authenticationCancelled,
    required SshUserInfoPrompt? Function() prompt,
    required bool? Function() useRelay,
    required SshDirectSocketConnector? Function() socketConnector,
  }) {
    Future<List<String>?> challenge(
      HostRecord host,
      SSHUserInfoRequest request,
    ) async {
      advance(ConnectStage.awaitingUser);
      try {
        return await requestSshUserInfo(
          host: host,
          request: request,
          ask: prompt(),
          current: current,
          cancelled: authenticationCancelled,
        );
      } finally {
        advance(ConnectStage.authenticating);
      }
    }

    return verifier.connect<SshConnection>(
      reviewTabId: tabId,
      hostCount: resolved.jumps.length + 1,
      scope: scope,
      attemptCurrent: current,
      advance: advance,
      onVerified: onVerified,
      close: (connection) => connection.close(),
      connect: (verify) async {
        if (!current() || cancellation.isCancelled) {
          throw const SshConnectCancelledException();
        }
        final (:host, :credential) = resolved.target;
        Future<bool> verifyHostKey(String type, String fingerprint) =>
            verify(host, type, fingerprint);
        final hops = [
          for (final hop in resolved.jumps)
            SshJumpHop(
              host: hop.host,
              credential: hop.credential,
              verifyHostKey: (type, fingerprint) =>
                  verify(hop.host, type, fingerprint),
            ),
        ];
        if (cancellable case final connector?) {
          return connector(
            host: host,
            credential: credential,
            verifyHostKey: verifyHostKey,
            jumpHops: hops,
            cancellation: cancellation,
            onUserInfoRequest: challenge,
          );
        }
        if (userInfo case final connector?) {
          return connector(
            host: host,
            credential: credential,
            verifyHostKey: verifyHostKey,
            jumpHops: hops,
            onUserInfoRequest: challenge,
          );
        }
        if (route case final connector?) {
          return connector(
            host: host,
            credential: credential,
            verifyHostKey: verifyHostKey,
            jumpHops: hops,
          );
        }
        if (jump case final connector?) {
          final last = hops.lastOrNull;
          return connector(
            host: host,
            credential: credential,
            verifyHostKey: verifyHostKey,
            jumpHost: last?.host,
            jumpCredential: last?.credential,
            verifyJumpHostKey: last?.verifyHostKey,
          );
        }
        if (direct case final connector?) {
          if (hops.isNotEmpty) {
            throw StateError(currentL10n.theCurrentTestSshConnectorDoesnt);
          }
          return connector(
            host: host,
            credential: credential,
            verifyHostKey: verifyHostKey,
          );
        }
        // Recreate the source socket for every retry, and bind the decision
        // lock to the repository that is current for this handshake.
        return SshService(
          api: api,
          deviceId: deviceId,
          knownHostDecisionLock: decisionLock,
          useRelay: useRelay(),
          directSocketConnector: socketConnector(),
        ).connect(
          host: host,
          credential: credential,
          verifyHostKey: verifyHostKey,
          jumpHops: hops,
          knownHostDecisionScope: decisionScope(),
          cancellation: cancellation,
          onUserInfoRequest: challenge,
        );
      },
    );
  }
}
