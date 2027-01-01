// Only native development machines may opt into their own platform-tools
// connection. A browser cannot open a localhost developer socket.
export 'platform_tools_stub.dart' if (dart.library.io) 'platform_tools_io.dart';
