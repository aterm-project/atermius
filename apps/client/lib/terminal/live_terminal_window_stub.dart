import '../ssh/scp_transfer_types.dart';

import 'package:flutter/foundation.dart';

import '../domain/window_placement.dart';
import 'live_terminal_window_contract.dart';
import 'mirrored_terminal.dart';
import '../platform/window_tab_transfer_contract.dart';

bool get supportsLiveTerminalWindows => false;
LiveTerminalWindowLaunch? detectLiveTerminalWindow(
  List<String> arguments, {
  Map<String, String>? environment,
}) => null;
Future<LiveTerminalWindowHandle> openLiveTerminalWindow({
  required MirroredTerminal terminal,
  required String title,
  VoidCallback? onReady,
  ValueChanged<LiveTerminalWindowCloseReason>? onClosed,
  ValueChanged<SshTransferProtocol>? onOpenFiles,
  SavedWindowPlacement? initialPlacement,
  String? workspace,
  String? hostId,
  WindowTabReceiver? receiver,
  Duration readyTimeout = const Duration(seconds: 30),
}) =>
    Future.error(UnsupportedError('Live terminal windows require a desktop.'));
Future<LiveTerminalWindowClient> connectLiveTerminalWindow(
  LiveTerminalWindowLaunch launch, {
  Future<void> Function(
    SavedWindowPlacement placement,
    bool Function() current,
  )?
  place,
}) =>
    Future.error(UnsupportedError('Live terminal windows require a desktop.'));
