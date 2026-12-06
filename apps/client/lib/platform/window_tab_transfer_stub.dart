import 'dart:ui';

import '../terminal/moved_tab.dart';
import 'window_tab_transfer_contract.dart';

class WindowTabTransfer {
  static final instance = WindowTabTransfer();
  VoidCallback register({
    required Object owner,
    required String? Function() scope,
    required Future<String?> Function(MovedTab) receive,
    WindowFilesReceiver? receiveFiles,
  }) => () {};
  Future<void> hover(Object owner, Offset? viewPosition) async {}
  Future<WindowTabReceiver?> destination(
    Object owner,
    Offset screenPoint,
  ) async => null;
  void clear(Object owner) {}
}
