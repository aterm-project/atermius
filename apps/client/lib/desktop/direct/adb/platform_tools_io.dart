import 'dart:io';

import '../../../domain/models.dart';

/// Neither a Host manifest nor an MCP call can opt a machine into using
/// platform-tools. Never select by USB serial, wildcard or a default device.
String? localAdbSerial(String address, int port) {
  if (!Platform.isLinux && !Platform.isWindows && !Platform.isMacOS) {
    return null;
  }
  final configured = Platform.environment['ATERMIUS_ADB_LOCAL_SERIAL'];
  if (configured == null || InternetAddress.tryParse(address) == null) {
    return null;
  }
  return configured == displayEndpoint(address, port) ? configured : null;
}
