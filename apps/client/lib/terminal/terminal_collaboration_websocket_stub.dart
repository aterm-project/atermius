import 'package:web_socket_channel/web_socket_channel.dart';

import '../api/insecure_server.dart';
import '../api/server_transport_io.dart';

WebSocketChannel createTerminalCollaborationWebSocketChannel(
  Uri uri, {
  InsecureServerPermission? insecure,
  String? origin,
}) => connectServerIoWebSocket(
  uri,
  insecure: insecure,
  headers: origin == null ? null : {'Origin': origin},
);

int? terminalCollaborationWebSocketBufferedAmount(WebSocketChannel channel) =>
    null;
