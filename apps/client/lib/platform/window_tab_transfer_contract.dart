import '../desktop/window/desktop_window_contract.dart';
import '../terminal/live_terminal_window_contract.dart';
import 'files_window_launch.dart';

/// Delivered directly to an existing workspace, over its local authenticated
/// endpoint. Session capabilities are kept off command lines and discovery files.
class WindowTabLaunch {
  const WindowTabLaunch({this.terminal, this.desktop, this.files});
  final LiveTerminalWindowLaunch? terminal;
  final DesktopWindowLaunch? desktop;
  final FilesWindowLaunch? files;
}

typedef WindowTabReceiver = Future<bool> Function(WindowTabLaunch launch);
typedef WindowFilesReceiver = Future<String?> Function(
  FilesWindowLaunch launch,
  bool Function() current,
);
