import '../contracts.dart';
import 'remote_egress_socket.dart';
import 'source_router.dart';

/// One dial's PIN prompt, cancellation and recovery policy. Look up the
/// requester at dial time, including when SSH holds onto the connector.
final class SourceDispatchTransport {
  const SourceDispatchTransport({
    required this.requester,
    required this.protocol,
    required this.pinPrompt,
    required this.cancel,
    required this.onSocket,
    required this.blockAutomatic,
  });

  final RemoteAccessRequester Function() requester;
  final String protocol;
  final RemotePinPrompt pinPrompt;
  final Future<void>? cancel;
  final void Function(RemoteEgressSocket) onSocket;
  final void Function() blockAutomatic;

  static bool? useRelay(RemoteSourcePlan plan) => switch (plan.route) {
    RemoteSourceRoute.local => null,
    RemoteSourceRoute.server => true,
    RemoteSourceRoute.device => false,
  };

  Future<RemoteEgressSocket> Function(String, int)? connector(
    RemoteSourcePlan plan,
  ) {
    final id = plan.deviceId;
    if (plan.route != RemoteSourceRoute.device || id == null) return null;
    return (host, port) => open(id, host, port);
  }

  Future<RemoteEgressSocket> open(
    String deviceId,
    String host,
    int port,
  ) async {
    final socket = RemoteEgressSocket(await request(deviceId, host, port));
    onSocket(socket);
    return socket;
  }

  Future<RemoteChannel> request(String deviceId, String host, int port) async {
    try {
      return await openRemoteEgressChannel(
        requester: requester(),
        deviceId: deviceId,
        host: host,
        port: port,
        protocol: protocol,
        pinPrompt: pinPrompt,
        cancel: cancel,
      );
    } on RemoteAccessException catch (error) {
      if (remoteSourceFinalCodes.contains(error.code)) blockAutomatic();
      if (error.deviceId != null) rethrow;
      throw RemoteAccessException(
        error.code,
        retryAfter: error.retryAfter,
        attemptsLeft: error.attemptsLeft,
        deviceId: deviceId,
      );
    }
  }
}
