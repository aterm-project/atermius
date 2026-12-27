import 'dart:async';

import 'package:dartssh2/dartssh2.dart' show SSHUserInfoRequest;

import '../api/api_client.dart';
import '../domain/models.dart';
import '../remote_access/contracts.dart';
import '../remote_access/egress/route_tunnel.dart';
import '../remote_access/egress/source_router.dart';
import '../ssh/known_host_trust.dart';
import '../ssh/ssh_host_key_verifier.dart';
import '../ssh/ssh_route.dart';
import '../ssh/ssh_service.dart';
import '../sync/known_host_decision_lock.dart';
import '../terminal/terminal_tab_session.dart';

/// Only the first SSH hop uses the chosen source. Without a jump host a
/// native engine can dial a loopback tunnel backed by the remote device.
class DesktopTunnels {
  const DesktopTunnels({
    required this.jumps,
    required this.verifier,
    required this.decisionScope,
    required this.sshService,
    required this.requestUserInfo,
    required this.openChannel,
    required this.connectFailure,
    required this.friendlyError,
  });

  final List<ResolvedSshHop> Function(HostRecord) jumps;
  final SshHostKeyVerifier verifier;
  final KnownHostDecisionScope Function() decisionScope;
  final SshService Function(
    ApiClient client,
    String deviceId,
    RemoteSourcePlan plan,
    String tabId,
    Future<void> cancel,
  )
  sshService;
  final Future<List<String>?> Function(
    TerminalTabSession,
    HostRecord,
    SSHUserInfoRequest,
  )
  requestUserInfo;
  final Future<RemoteChannel> Function(
    String deviceId,
    String host,
    int port, {
    required String protocol,
    required String tabId,
    required Future<void> cancel,
  })
  openChannel;
  final String Function(Object) connectFailure;
  final String Function(Object) friendlyError;

  Future<DesktopSshTunnel> ssh({
    required HostRecord target,
    required SshConnectCancellation cancellation,
    required bool Function() allowed,
    required TerminalTabSession tab,
    required ApiClient client,
    required KnownHostScope scope,
    required RemoteSourcePlan plan,
  }) async {
    bool active() => allowed() && !cancellation.isCancelled;
    if (!active()) throw const SshConnectCancelledException();
    final route = jumps(target);
    tab.verifiedHostKeys.clear();
    tab.sshAuthenticationCancelled = Completer<void>();
    final attempt = tab.connectProgress.attempt;
    try {
      final tunnel = await verifier.connect<DesktopSshTunnel>(
        reviewTabId: tab.id,
        hostCount: route.length,
        attemptCurrent: active,
        advance: (stage) => tab.connectProgress.advance(attempt, stage),
        scope: scope,
        onVerified: (key) => tab.verifiedHostKeys[key.key] = key,
        close: (tunnel) => tunnel.close(),
        connect: (verify) =>
            sshService(
              client,
              scope.deviceId!,
              plan,
              tab.id,
              cancellation.whenCancelled,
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
              knownHostDecisionScope: decisionScope(),
              cancellation: cancellation,
              onUserInfoRequest: (host, request) =>
                  requestUserInfo(tab, host, request),
            ),
      );
      if (active()) return tunnel;
      await tunnel.close();
      throw const SshConnectCancelledException();
    } catch (error) {
      throw StateError(connectFailure(error));
    }
  }

  Future<DesktopSshTunnel> remote({
    required HostRecord target,
    required SshConnectCancellation cancellation,
    required bool Function() allowed,
    required String deviceId,
    required String tabId,
  }) async {
    bool active() => allowed() && !cancellation.isCancelled;
    if (!active()) throw const SshConnectCancelledException();
    final RemoteRouteTunnel tunnel;
    try {
      tunnel = await openRemoteRouteTunnel(
        openChannel: (cancel) => openChannel(
          deviceId,
          target.address,
          target.port,
          protocol: target.protocol.name,
          tabId: tabId,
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
}
