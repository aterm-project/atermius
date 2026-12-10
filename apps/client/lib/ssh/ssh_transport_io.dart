import 'dart:async';

import 'package:dartssh2/dartssh2.dart';

Future<SSHSocket> connectDirect(String host, int port) async {
  final socket = await SSHSocket.connect(
    host,
    port,
    timeout: const Duration(seconds: 15),
  );
  // A reset or a failed write also fails `done`. Every user reads the stream,
  // which reports the same failure, but the desktop gateway and VNC never
  // wait on `done`: without a handler there, the zone gets the failure as an
  // unhandled error. A handler added here leaves other handlers their copy.
  unawaited(socket.done.then<void>((_) {}, onError: (Object _) {}));
  return socket;
}
