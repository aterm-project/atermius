import 'dart:ui' show Rect;

import '../../domain/models.dart' show HostProtocol;
import '../../domain/window_placement.dart';
import '../../platform/window_tab_merge.dart';
import '../../platform/window_tab_transfer_contract.dart';
import '../../terminal/live_terminal_window_contract.dart';
import '../desktop_session.dart';
import 'desktop_window_contract.dart';

bool get supportsDesktopWindows => false;
DesktopWindowLaunch? detectDesktopWindow(
  List<String> arguments, {
  Map<String, String>? environment,
}) => null;
Future<LiveTerminalWindowHandle> openDesktopWindow({
  required DesktopSession session,
  required DesktopWindowSpec spec,
  void Function()? onReady,
  WindowTabReceiver? receiver,
}) => throw UnsupportedError('Desktop windows require the desktop client.');

/// The child-window page is part of the shared application entry point. Its
/// types must remain available to the browser compiler even though native
/// child windows are never supported or detected in a browser.
abstract class MirroredDesktopSession extends DesktopSession {
  WindowTabMergeClient? get tabMerge => null;
  String get title;
  String? get hostId;
  HostProtocol? get hostProtocol;
  Future<void> get done;
  Future<void> requestUserClose();
  Rect? get viewport;
  Rect? get coverMonitor;
  void confirmReady();
}

Future<MirroredDesktopSession> connectDesktopWindow(
  DesktopWindowLaunch launch, {
  Future<void> Function(
    SavedWindowPlacement placement,
    bool Function() current,
  )?
  place,
}) async =>
    throw UnsupportedError('Desktop windows require the desktop client.');

Future<void> closeDesktopWindowClient() async {}
